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

/// @notice Payments across every numberOfPeriodsPerYear setting: 0 (simple, a period is a day)
///         and 1..365 (compounding). Checked against a reference computed here.
contract TestInterestPeriodsPayments is Test {
    uint256 constant PRINCIPAL = 10_000 ether;
    uint16 constant RATE_BPS = 1000;
    uint256 constant ONE = 1e18;

    BullaClaimV2 bullaClaim;
    BullaFrendLendV2 frendLend;
    BullaInvoice bullaInvoice;
    MockERC20 token;
    address creditor = address(0xC1);
    address debtor = address(0xD1);

    function setUp() public {
        token = new MockERC20("Dai", "DAI", 18);
        DeployContracts.DeploymentResult memory r =
            (new DeployContracts()).deployForTest(address(this), LockState.Unlocked, 0, 0, 0, 0, address(this));
        bullaClaim = BullaClaimV2(r.bullaClaim);
        frendLend = BullaFrendLendV2(r.bullaFrendLend);
        bullaInvoice = BullaInvoice(r.bullaInvoice);
        token.mint(creditor, 1_000_000 ether);
        token.mint(debtor, 1_000_000 ether);
        vm.prank(creditor);
        token.approve(address(frendLend), type(uint256).max);
        vm.startPrank(debtor);
        token.approve(address(frendLend), type(uint256).max);
        token.approve(address(bullaInvoice), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(creditor);
        bullaClaim.approvalRegistry()
            .approveCreateClaim(address(bullaInvoice), CreateClaimApprovalType.Approved, type(uint64).max, true);
        vm.stopPrank();
        vm.startPrank(debtor);
        bullaClaim.approvalRegistry()
            .approveCreateClaim(address(frendLend), CreateClaimApprovalType.Approved, type(uint64).max, true);
        vm.stopPrank();
    }

    // ---- reference model -------------------------------------------------

    function _secondsPerPeriod(uint16 n) internal pure returns (uint256) {
        return n == 0 ? 1 days : uint256(31536000) / n;
    }

    /// interest on `balance` after `periods` complete periods with nothing paid in between
    function _expectedInterest(uint256 balance, uint16 n, uint256 periods) internal pure returns (uint256) {
        if (n == 0) return balance * RATE_BPS * periods / (10_000 * 365);
        uint256 factor = ONE + uint256(RATE_BPS) * ONE / (uint256(n) * 10_000);
        uint256 total = balance;
        for (uint256 i; i < periods; ++i) {
            total = total * factor / ONE;
        }
        return total - balance;
    }

    function _close(uint256 a, uint256 b, string memory what) internal pure {
        assertApproxEqAbs(a, b, b / 1e9 + 1e6, what); // 1 part in a billion, plus dust
    }

    // ---- loans -----------------------------------------------------------

    function _acceptLoan(uint16 n) internal returns (uint256 claimId, uint256 acceptedAt) {
        LoanRequestParams memory offer = new LoanRequestParamsBuilder()
            .withCreditor(creditor)
            .withDebtor(debtor)
            .withToken(address(token))
            .withLoanAmount(PRINCIPAL)
            .withTermLength(3650 days)
            .withInterestRateBps(RATE_BPS)
            .withNumberOfPeriodsPerYear(n)
            .build();
        vm.prank(creditor);
        uint256 offerId = frendLend.offerLoan(offer);
        vm.prank(debtor);
        claimId = frendLend.acceptLoan(offerId);
        acceptedAt = frendLend.getLoan(claimId).acceptedAt;
    }

    function _payLoan(uint256 claimId, uint256 amount) internal returns (uint256 taken) {
        uint256 before = token.balanceOf(debtor);
        vm.prank(debtor);
        frendLend.payLoan(claimId, amount);
        taken = before - token.balanceOf(debtor);
    }

    function _due(uint256 claimId) internal view returns (uint256) {
        return frendLend.getLoan(claimId).interestComputationState.accruedInterest;
    }

    /// Pay all interest and part of the principal after `k1` periods, then pay off `k2` periods later.
    function _loanScenario(uint16 n, uint256 k1, uint256 k2, uint256 principalPart) internal {
        (uint256 claimId, uint256 acceptedAt) = _acceptLoan(n);
        uint256 spp = _secondsPerPeriod(n);

        vm.warp(acceptedAt + k1 * spp);
        uint256 due1 = _due(claimId);
        _close(due1, _expectedInterest(PRINCIPAL, n, k1), "interest before any payment");

        _payLoan(claimId, due1 + principalPart);
        Loan memory loan = frendLend.getLoan(claimId);
        assertEq(loan.interestComputationState.accruedInterest, 0, "paid interest stays paid");
        assertEq(loan.paidAmount, principalPart, "the rest of the payment is principal");
        assertEq(loan.interestComputationState.totalGrossInterestPaid, due1);

        uint256 balance = PRINCIPAL - principalPart;
        vm.warp(acceptedAt + (k1 + k2) * spp);
        uint256 due2 = _due(claimId);
        _close(due2, _expectedInterest(balance, n, k2), "interest after the payment is on the new balance");

        assertEq(_payLoan(claimId, 1_000_000 ether), balance + due2, "payoff");
        loan = frendLend.getLoan(claimId);
        assertTrue(loan.status == Status.Paid);
        assertEq(loan.interestComputationState.totalGrossInterestPaid, due1 + due2);
    }

    function testFuzz_loan_compounding(uint16 n, uint256 k1, uint256 k2, uint256 principalPart) public {
        n = uint16(bound(n, 1, 365));
        k1 = bound(k1, 1, uint256(n) * 2);
        k2 = bound(k2, 0, uint256(n) * 2);
        principalPart = bound(principalPart, 0, 9_000 ether);
        _loanScenario(n, k1, k2, principalPart);
    }

    function testFuzz_loan_simple(uint256 k1, uint256 k2, uint256 principalPart) public {
        k1 = bound(k1, 1, 730);
        k2 = bound(k2, 0, 730);
        principalPart = bound(principalPart, 0, 9_000 ether);
        _loanScenario(0, k1, k2, principalPart);
    }

    function test_loan_commonPeriods() public {
        uint16[7] memory periods = [uint16(0), 1, 2, 4, 12, 52, 365];
        for (uint256 i; i < periods.length; ++i) {
            uint16 n = periods[i];
            uint256 perYear = n == 0 ? 365 : n;
            _loanScenario(n, perYear, perYear, 5_000 ether); // pay at year 1, pay off at year 2
        }
    }

    // ---- invoice late fees ----------------------------------------------

    function _invoiceScenario(uint16 n, uint256 k1, uint256 k2, uint256 principalPart) internal {
        uint256 dueBy = vm.getBlockTimestamp() + 30 days;
        CreateInvoiceParams memory params = new CreateInvoiceParamsBuilder()
            .withDebtor(debtor)
            .withCreditor(creditor)
            .withClaimAmount(PRINCIPAL)
            .withToken(address(token))
            .withDueBy(dueBy)
            .withLateFeeConfig(InterestConfig({interestRateBps: RATE_BPS, numberOfPeriodsPerYear: n}))
            .build();
        vm.prank(creditor);
        uint256 claimId = bullaInvoice.createInvoice(params);
        uint256 spp = _secondsPerPeriod(n);

        vm.warp(dueBy + k1 * spp);
        uint256 due1 = bullaInvoice.getInvoice(claimId).interestComputationState.accruedInterest;
        _close(due1, _expectedInterest(PRINCIPAL, n, k1), "late fee before any payment");

        vm.prank(debtor);
        bullaInvoice.payInvoice(claimId, due1 + principalPart);
        Invoice memory invoice = bullaInvoice.getInvoice(claimId);
        assertEq(invoice.interestComputationState.accruedInterest, 0, "paid late fee stays paid");
        assertEq(invoice.paidAmount, principalPart);

        uint256 balance = PRINCIPAL - principalPart;
        vm.warp(dueBy + (k1 + k2) * spp);
        uint256 due2 = bullaInvoice.getInvoice(claimId).interestComputationState.accruedInterest;
        _close(due2, _expectedInterest(balance, n, k2), "late fee after the payment is on the new balance");

        uint256 before = token.balanceOf(debtor);
        vm.prank(debtor);
        bullaInvoice.payInvoice(claimId, 1_000_000 ether);
        assertEq(before - token.balanceOf(debtor), balance + due2, "payoff");
        assertTrue(bullaInvoice.getInvoice(claimId).status == Status.Paid);
    }

    function testFuzz_invoice_compounding(uint16 n, uint256 k1, uint256 k2, uint256 principalPart) public {
        n = uint16(bound(n, 1, 365));
        k1 = bound(k1, 1, uint256(n) * 2);
        k2 = bound(k2, 0, uint256(n) * 2);
        principalPart = bound(principalPart, 0, 9_000 ether);
        _invoiceScenario(n, k1, k2, principalPart);
    }

    function testFuzz_invoice_simple(uint256 k1, uint256 k2, uint256 principalPart) public {
        k1 = bound(k1, 1, 730);
        k2 = bound(k2, 0, 730);
        principalPart = bound(principalPart, 0, 9_000 ether);
        _invoiceScenario(0, k1, k2, principalPart);
    }
}
