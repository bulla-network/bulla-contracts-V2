# Mark Paid

## Description
Mark an open invoice or FrendLend loan as paid when the creditor was paid outside the contract. The creditor calls `markInvoiceAsPaid` on BullaInvoice (invoices) or `markLoanAsPaid` on BullaFrendLendV2 (loans). The claim's status becomes `Paid`. No tokens move, and the claim's paid amount stays where it was.

## Context
- **Repo**: bulla-contracts-v2
- **Contract**: bullaInvoice (invoices) or frendLendV2 (loans), bullaClaimV2 (underlying claim)
- **Networks**: all except RedBelly (chainId 151)

## Prerequisites
- The claim ID (from the `InvoiceCreated` event for an invoice, or the `LoanOfferAccepted` event for a loan)
- Which controller the claim belongs to: BullaInvoice or BullaFrendLendV2. Read it from `bullaClaimV2.getClaim(claimId).controller`, or from the subgraph
- The caller must be the claim's current creditor, i.e. the current owner of its claim NFT. If the NFT was transferred, the original creditor can no longer mark it paid
- The claim's status must be `Pending`, `Repaying` or `Impaired`
- No token approval and no `msg.value` are needed

## Function signatures
```solidity
// BullaInvoice (registry key: bullaInvoice)
function markInvoiceAsPaid(uint256 claimId) external;   // selector 0x0f2c513d

// BullaFrendLendV2 (registry key: frendLendV2)
function markLoanAsPaid(uint256 claimId) external;      // selector 0x88046146

// Emitted by BullaClaimV2
event ClaimMarkedAsPaid(uint256 indexed claimId);
```

### Parameters
| Name | Type | Description |
|------|------|-------------|
| `claimId` | `uint256` | The invoice's or loan's claim token ID |

## Steps
1. Find out whether the claim is an invoice or a loan (its `controller`), and check that its status is `Pending`, `Repaying` or `Impaired` and that the caller owns its NFT (`bullaClaimV2.ownerOf(claimId)`)
2. Look up the controller's address for the target chain: `registry.networks[chainId].contracts["bulla-contracts-v2"].bullaInvoice` for an invoice, `.frendLendV2` for a loan
3. Send a transaction from the creditor to that address, with value 0 and calldata `markInvoiceAsPaid(claimId)` or `markLoanAsPaid(claimId)`
4. The claim's status becomes `Paid` (status `2`) and BullaClaimV2 emits `ClaimMarkedAsPaid(claimId)`. Its paid amount and all token balances are unchanged
5. If the creditor set a paid-claim callback on the claim, it runs as part of the same transaction

## Example
```solidity
// Invoice: the creditor marks invoice 42 paid
bullaInvoice.markInvoiceAsPaid(42);

// Loan: the creditor marks loan 7 paid
frendLendV2.markLoanAsPaid(7);
```

```ts
// viem: build the unsigned transaction for an invoice on Base
import { encodeFunctionData } from "viem";
import { registry } from "@bulla/registry";
import BullaInvoice from "@bulla/registry/abis/bulla-contracts-v2/BullaInvoice.json";

const tx = {
  to: registry.networks["8453"]!.contracts["bulla-contracts-v2"]!.bullaInvoice!,
  value: 0n,
  data: encodeFunctionData({ abi: BullaInvoice, functionName: "markInvoiceAsPaid", args: [42n] }),
};
// For a loan: to = .frendLendV2, abi = BullaFrendLendV2, functionName = "markLoanAsPaid"
```

With the Bulla CLI:
```bash
# Unsigned transaction, no key or RPC needed
bulla invoice mark-paid build --chain 8453 --claim-id 42
bulla frendlend mark-paid build --chain 8453 --claim-id 7

# Sign and send as the creditor
bulla invoice mark-paid execute --chain 8453 --claim-id 42 --private-key $KEY
```

## Common Errors
- Caller is not the claim's current creditor (the debtor, anyone else, or a former creditor after the NFT was transferred): reverts with `NotCreditor()`
- Claim is already `Paid`, or is `Rejected` or `Rescinded`: reverts with `ClaimNotPending()`
- Calling the wrong controller (`markInvoiceAsPaid` on a loan, or `markLoanAsPaid` on an invoice): reverts with `NotController(address)`
- Claim ID that doesn't exist: reverts
- Contract locked by the owner: reverts with `Locked()`

## Notes
- Marking paid only changes the claim's status. It does not record how much was paid or move any funds. To pay through the contract, use `pay-invoice`
- A factoring pool won't approve or fund an invoice that was marked paid
