# Bulla Protocol V2

`under construction 🏗`

## Clone Repo

```bash
    git clone https://github.com/bulla-network/bulla-protocol-contracts.git
    cd bulla-protocol-contracts
    yarn
```

## Foundry Install

```bash
    curl -L https://foundry.paradigm.xyz | bash
```

- Reload your terminal window then run

```bash
    foundryup
```

## Developing

Run tests in verbose watch mode by running

```bash
    yarn dev
```

## Branches and deploys

- `release/2.1` is the release branch. Its contracts are the last audited source (tag `v2.6.0`, LPHAC report of 2025-12-24), and every production deployment is made from it.
- `main` is the development branch. It carries contract changes made after the audit, so it is not deployed to a production network.
- The deploy scripts enforce this (`script/audited-source.js`): they refuse to deploy unless `src/` and the pinned libraries in `lib/` are identical to the audited tag. On a test network (`sepolia`, `base-sepolia`) the check can be skipped with `ALLOW_UNAUDITED_DEPLOY=1`. On every other network it cannot be skipped. Running `forge script` by hand bypasses the check, so deploy with the `yarn deploy:*` scripts.
- Deploy tooling, deployment records and registry addresses land on `release/2.1` first. Then `release/2.1` is merged forward into `main` with a merge commit (not a squash). `main` is never merged into `release/2.1`.
- After a new audit, the audited commit is tagged, `AUDITED_SOURCE_REF` in `script/audited-source.js` is changed to that tag, and the release branch moves to the audited source.

## Deploying

Bash arguments - these can either go in a .env or placed in the cli:

1. `LOCK_STATE` - the contract is deployable in a lock state: (0 = unlocked, 1 = no new claims, 2 = completely locked to EOA transactions)
2. `RPC_URL` - the contract is deployable in a lock state: (0 = unlocked, 1 = no new claims, 2 = completely locked to EOA transactions)
3. `PRIVATE_KEY` - the private key of the deployer address (see forge's --ledger or --trezor wallet options for hardware wallet deployment details)

Notice: The deployer address will be the owner of the contract

Example:

```bash
anvil
source .env.development # for a local anvil server # $ source .env for prod
yarn deploy:sepolia
```

## Security

### Audits

All smart contract audits were conducted by LPHAC (`0xleastwood` & `kamensec`):

-   **2025-12-24 (Core V2 / Factoring V2.1 — latest):** [`audits/report-2025-12-24.pdf`](audits/report-2025-12-24.pdf) (`070653f` → `530521d`) — post-V2 changelog in [`audits/AUDIT_CHANGELOG_POST_V2.md`](audits/AUDIT_CHANGELOG_POST_V2.md)
-   **2025-09-04 (Core V2 / Factoring V2):** [`audits/report-2025-09-04.pdf`](audits/report-2025-09-04.pdf) (`256561d` → `070653f`) — scope in [`audit_scope.md`](audit_scope.md)
