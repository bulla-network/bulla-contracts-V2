// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "contracts/types/Types.sol";
import {BullaClaimV2} from "contracts/BullaClaimV2.sol";
import {BullaFrendLendV2, LoanRequestParams, Loan} from "contracts/BullaFrendLendV2.sol";
import {BullaInvoice, CreateInvoiceParams, Invoice} from "contracts/BullaInvoice.sol";
import {MockERC20} from "contracts/mocks/MockERC20.sol";
import {DeployContracts} from "script/DeployContracts.s.sol";
import {LoanRequestParamsBuilder} from "test/foundry/BullaFrendLend/LoanRequestParamsBuilder.t.sol";
import {CreateInvoiceParamsBuilder} from "test/foundry/BullaInvoice/CreateInvoiceParamsBuilder.sol";
import {InterestConfig} from "contracts/libraries/CompoundInterestLib.sol";

/// @notice Simple interest (numberOfPeriodsPerYear = 0) across more than one payment.
///         Interest that was paid must stay paid, and interest after a principal payment
///         must accrue on the new balance from the payment onwards.
contract TestSimpleInterestPayments is Test {
    uint256 constant PRINCIPAL = 10_000 ether;
    uint16 constant RATE_BPS = 1000; // 10% a year, so 1 000 a year on 10 000

    BullaClaimV2 bullaClaim;
    BullaFrendLendV2 frendLend;
    BullaInvoice bullaInvoice;
    MockERC20 token;
    address creditor = address(0xC1);
    address debtor = address(0xD1);

    function setUp() public {
        token = new MockERC20("Dai", "DAI", 18);
        // every protocol fee is 0, so interest paid is interest received
        DeployContracts.DeploymentResult memory r =
            (new DeployContracts()).deployForTest(address(this), LockState.Unlocked, 0, 0, 0, 0, address(this));
        bullaClaim = BullaClaimV2(r.bullaClaim);
        frendLend = BullaFrendLendV2(r.bullaFrendLend);
        bullaInvoice = BullaInvoice(r.bullaInvoice);

        token.mint(creditor, 100_000 ether);
        token.mint(debtor, 100_000 ether);
        vm.prank(creditor);
        token.approve(address(frendLend), type(uint256).max);
        vm.startPrank(debtor);
        token.approve(address(frendLend), type(uint256).max);
        token.approve(address(bullaInvoice), type(uint256).max);
        vm.stopPrank();
    }

    function _acceptLoan() internal returns (uint256 claimId, uint256 acceptedAt) {
        LoanRequestParams memory offer = new LoanRequestParamsBuilder()
            .withCreditor(creditor)
            .withDebtor(debtor)
            .withToken(address(token))
            .withLoanAmount(PRINCIPAL)
            .withTermLength(3650 days)
            .withInterestRateBps(RATE_BPS)
            .withNumberOfPeriodsPerYear(0)
            .build();
        vm.prank(creditor);
        uint256 offerId = frendLend.offerLoan(offer);

        vm.startPrank(debtor);
        bullaClaim.approvalRegistry().approveCreateClaim(address(frendLend), CreateClaimApprovalType.Approved, 1, true);
        claimId = frendLend.acceptLoan(offerId);
        vm.stopPrank();
        acceptedAt = frendLend.getLoan(claimId).acceptedAt;
    }

    function _createInvoice() internal returns (uint256 claimId, uint256 dueBy) {
        dueBy = block.timestamp + 30 days;
        CreateInvoiceParams memory params = new CreateInvoiceParamsBuilder()
            .withDebtor(debtor)
            .withCreditor(creditor)
            .withClaimAmount(PRINCIPAL)
            .withToken(address(token))
            .withDueBy(dueBy)
            .withLateFeeConfig(InterestConfig({interestRateBps: RATE_BPS, numberOfPeriodsPerYear: 0}))
            .build();
        vm.startPrank(creditor);
        bullaClaim.approvalRegistry()
            .approveCreateClaim(address(bullaInvoice), CreateClaimApprovalType.Approved, 1, true);
        claimId = bullaInvoice.createInvoice(params);
        vm.stopPrank();
    }

    function _payLoan(uint256 claimId, uint256 amount) internal returns (uint256 taken) {
        uint256 before = token.balanceOf(debtor);
        vm.prank(debtor);
        frendLend.payLoan(claimId, amount);
        taken = before - token.balanceOf(debtor);
    }

    function _loanInterestDue(uint256 claimId) internal view returns (uint256) {
        return frendLend.getLoan(claimId).interestComputationState.accruedInterest;
    }

    function testLoan_paidInterestStaysPaid() public {
        (uint256 claimId, uint256 acceptedAt) = _acceptLoan();

        vm.warp(acceptedAt + 365 days);
        assertEq(_loanInterestDue(claimId), 1_000 ether, "one year of interest");

        _payLoan(claimId, 1_000 ether);
        assertEq(_loanInterestDue(claimId), 0, "nothing due right after paying the interest");

        vm.warp(acceptedAt + 366 days);
        assertApproxEqAbs(_loanInterestDue(claimId), PRINCIPAL / 10 / 365, 1e4, "one more day of interest");
    }

    function testLoan_paymentAfterInterestIsPaidReducesPrincipal() public {
        (uint256 claimId, uint256 acceptedAt) = _acceptLoan();
        vm.warp(acceptedAt + 365 days);

        _payLoan(claimId, 1_000 ether);
        _payLoan(claimId, 1_000 ether);

        Loan memory loan = frendLend.getLoan(claimId);
        assertEq(loan.paidAmount, 1_000 ether, "the second payment is principal");
        assertEq(loan.interestComputationState.totalGrossInterestPaid, 1_000 ether, "interest is charged once");
    }

    function testLoan_interestAfterPrincipalPaymentAccruesOnNewBalance() public {
        (uint256 claimId, uint256 acceptedAt) = _acceptLoan();

        // Year 1: 1 000 of interest and 5 000 of principal
        vm.warp(acceptedAt + 365 days);
        _payLoan(claimId, 6_000 ether);
        assertEq(frendLend.getLoan(claimId).paidAmount, 5_000 ether);
        assertEq(_loanInterestDue(claimId), 0, "nothing due right after the payment");

        // Year 2: 5 000 outstanding for one year
        vm.warp(acceptedAt + 730 days);
        assertEq(_loanInterestDue(claimId), 500 ether, "year 2 interest is on 5 000");

        assertEq(_payLoan(claimId, 50_000 ether), 5_500 ether, "payoff");
        Loan memory loan = frendLend.getLoan(claimId);
        assertTrue(loan.status == Status.Paid);
        assertEq(loan.interestComputationState.totalGrossInterestPaid, 1_500 ether, "1 000 + 500");
    }

    function testLoan_singlePayoffIsUnchanged() public {
        (uint256 claimId, uint256 acceptedAt) = _acceptLoan();
        vm.warp(acceptedAt + 365 days);

        assertEq(_payLoan(claimId, 50_000 ether), 11_000 ether);
        assertTrue(frendLend.getLoan(claimId).status == Status.Paid);
    }

    /// @dev Paying the interest on day `firstDay` must not change what the loan costs by day `lastDay`.
    function testFuzz_loan_payingInterestEarlyDoesNotChangeTotalInterest(uint256 firstDay, uint256 lastDay) public {
        firstDay = bound(firstDay, 1, 1500);
        lastDay = bound(lastDay, firstDay, 3000);
        (uint256 claimId, uint256 acceptedAt) = _acceptLoan();

        vm.warp(acceptedAt + firstDay * 1 days);
        _payLoan(claimId, _loanInterestDue(claimId));

        vm.warp(acceptedAt + lastDay * 1 days);
        _payLoan(claimId, 50_000 ether);

        Loan memory loan = frendLend.getLoan(claimId);
        assertTrue(loan.status == Status.Paid);
        assertApproxEqAbs(
            loan.interestComputationState.totalGrossInterestPaid,
            PRINCIPAL * RATE_BPS * lastDay / (10_000 * 365),
            1e4,
            "principal x rate x days, whatever the payment schedule"
        );
    }

    function testInvoice_paidLateFeeStaysPaid() public {
        (uint256 claimId, uint256 dueBy) = _createInvoice();

        vm.warp(dueBy + 365 days);
        assertEq(bullaInvoice.getInvoice(claimId).interestComputationState.accruedInterest, 1_000 ether);

        vm.prank(debtor);
        bullaInvoice.payInvoice(claimId, 1_000 ether);
        assertEq(
            bullaInvoice.getInvoice(claimId).interestComputationState.accruedInterest,
            0,
            "nothing due right after paying the late fee"
        );

        uint256 before = token.balanceOf(debtor);
        vm.prank(debtor);
        bullaInvoice.payInvoice(claimId, 50_000 ether);
        assertEq(before - token.balanceOf(debtor), PRINCIPAL, "only the principal is left");

        Invoice memory invoice = bullaInvoice.getInvoice(claimId);
        assertTrue(invoice.status == Status.Paid);
        assertEq(invoice.interestComputationState.totalGrossInterestPaid, 1_000 ether, "late fee is charged once");
    }

    function testInvoice_lateFeeAfterPrincipalPaymentAccruesOnNewBalance() public {
        (uint256 claimId, uint256 dueBy) = _createInvoice();

        vm.warp(dueBy + 365 days);
        vm.prank(debtor);
        bullaInvoice.payInvoice(claimId, 6_000 ether);

        vm.warp(dueBy + 730 days);
        assertEq(
            bullaInvoice.getInvoice(claimId).interestComputationState.accruedInterest,
            500 ether,
            "year 2 late fee is on 5 000"
        );
    }
}
