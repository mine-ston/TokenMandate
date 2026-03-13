# TokenMandate

Token-weighted governance engine for DeFi protocols, L1 networks, and cross-chain DAOs.

TokenMandate is a Clarity smart contract that implements on-chain governance where voting power is proportional to staked tokens. It supports proposal creation, token-weighted voting, quorum enforcement, delegation, and on-chain execution of approved proposals.

---

## Table of Contents

- [Features](#features)
- [Governance Parameters](#governance-parameters)
- [Architecture](#architecture)
- [Contract Functions](#contract-functions)
  - [Admin](#admin)
  - [Token Operations](#token-operations)
  - [Staking](#staking)
  - [Delegation](#delegation)
  - [Proposals](#proposals)
  - [Proposal Finalization](#proposal-finalization)
  - [Read-Only](#read-only)
- [Error Codes](#error-codes)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Proposal Lifecycle](#proposal-lifecycle)
- [License](#license)

---

## Features

- **Token-weighted voting** -- Voting power scales with the number of governance tokens a participant has staked.
- **Staking** -- Users lock governance tokens into the contract to gain voting weight.
- **Delegation** -- Token holders can delegate their voting power to another principal without transferring tokens. Loop detection prevents circular delegation.
- **Quorum enforcement** -- Proposals must meet a minimum participation threshold (20% of total staked supply) to pass.
- **Approval threshold** -- A simple majority of 51% of votes cast must be in favor for a proposal to be approved.
- **Execution delay and window** -- Passed proposals enter a mandatory grace period before execution, and must be executed within a defined window or they expire.
- **Proposal cancellation** -- The original proposer or the contract owner can cancel an active proposal.
- **Supply snapshots** -- Each proposal records the total staked supply at creation time, preventing manipulation of quorum after the fact.

---

## Governance Parameters

| Parameter | Value | Description |
|---|---|---|
| `PROPOSAL-DURATION` | 1440 blocks | Voting period (~10 days) |
| `QUORUM-THRESHOLD` | 2000 (20.00%) | Minimum participation as a percentage of staked supply (basis points) |
| `APPROVAL-THRESHOLD` | 5100 (51.00%) | Minimum approval as a percentage of votes cast (basis points) |
| `MIN-PROPOSAL-STAKE` | 1,000,000 micro-tokens | Minimum staked tokens required to create a proposal |
| `EXECUTION-DELAY` | 144 blocks | Grace period after voting ends before execution is allowed (~1 day) |
| `EXECUTION-WINDOW` | 1440 blocks | Window after the delay in which a passed proposal can be executed (~10 days) |

---

## Architecture

```
+------------------+       +------------------+       +--------------------+
|  Token Holders   | ----> |     Staking      | ----> |   Voting Power     |
+------------------+       +------------------+       +--------------------+
        |                                                      |
        v                                                      v
+------------------+       +------------------+       +--------------------+
|   Delegation     | ----> | Delegated Power  | ----> | Proposal Voting    |
+------------------+       +------------------+       +--------------------+
                                                               |
                                                               v
                                                      +--------------------+
                                                      |   Finalization &   |
                                                      |    Execution       |
                                                      +--------------------+
```

**Voting power** is calculated as:

- If a principal has **not** delegated: `own stake + delegated power received`
- If a principal **has** delegated: `delegated power received` only (own stake is counted under the delegate)

---

## Contract Functions

### Admin

#### `initialize`

```clarity
(define-public (initialize (initial-supply uint)) -> (response uint uint))
```

One-time contract setup. Mints the initial governance token supply to the contract deployer.

| Parameter | Type | Description |
|---|---|---|
| `initial-supply` | `uint` | Number of micro-tokens to mint |

**Access:** Contract owner only. Fails if already initialized or if `initial-supply` is zero.

---

### Token Operations

#### `transfer`

```clarity
(define-public (transfer (amount uint) (sender principal) (recipient principal)) -> (response bool uint))
```

Transfers governance tokens between principals. The caller must be the sender.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Number of micro-tokens to transfer |
| `sender` | `principal` | Token sender (must equal `tx-sender`) |
| `recipient` | `principal` | Token recipient |

#### `mint`

```clarity
(define-public (mint (amount uint) (recipient principal)) -> (response bool uint))
```

Mints additional governance tokens to a recipient address. Intended for treasury funding or reward distribution.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Number of micro-tokens to mint |
| `recipient` | `principal` | Address to receive the minted tokens |

**Access:** Contract owner only.

---

### Staking

#### `stake`

```clarity
(define-public (stake (amount uint)) -> (response uint uint))
```

Locks governance tokens into the contract. Staked tokens grant voting power. Returns the caller's new total stake.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Number of micro-tokens to stake |

#### `unstake`

```clarity
(define-public (unstake (amount uint)) -> (response uint uint))
```

Withdraws staked tokens back to the caller. Reduces voting power accordingly. If the caller has an active delegation, the delegate's power is reduced proportionally. Returns the caller's new total stake.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Number of micro-tokens to unstake |

---

### Delegation

#### `delegate-to`

```clarity
(define-public (delegate-to (to principal)) -> (response principal uint))
```

Delegates the caller's staked voting power to another principal. The delegate receives the caller's stake as additional voting power. The caller's own effective power becomes zero (plus any power delegated to them by others).

| Parameter | Type | Description |
|---|---|---|
| `to` | `principal` | Address to receive delegated power |

**Constraints:**

- Cannot delegate to yourself (`ERR-SELF-DELEGATION`).
- Two-hop circular delegation is detected and prevented (`ERR-DELEGATION-LOOP`).
- Caller must have a non-zero stake (`ERR-NO-STAKE`).
- If a previous delegation exists, it is automatically revoked before the new one is applied.

#### `revoke-delegation`

```clarity
(define-public (revoke-delegation) -> (response bool uint))
```

Removes the caller's delegation and reclaims their own voting power. The former delegate's power is reduced by the caller's stake.

---

### Proposals

#### `create-proposal`

```clarity
(define-public (create-proposal (title (string-ascii 256)) (description (string-ascii 1024))) -> (response uint uint))
```

Creates a new governance proposal. The caller must have at least `MIN-PROPOSAL-STAKE` (1,000,000 micro-tokens) staked. A snapshot of the total staked supply is recorded at creation time for quorum calculation. Returns the new proposal ID.

| Parameter | Type | Description |
|---|---|---|
| `title` | `string-ascii 256` | Proposal title (must be non-empty) |
| `description` | `string-ascii 1024` | Proposal description |

#### `vote`

```clarity
(define-public (vote (proposal-id uint) (support bool)) -> (response uint uint))
```

Casts a vote on an active proposal. Voting power is determined by the caller's effective voting power at the time of the vote. Each address may vote only once per proposal. Returns the voting power applied.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to vote on |
| `support` | `bool` | `true` to vote in favor, `false` to vote against |

---

### Proposal Finalization

#### `finalize-proposal`

```clarity
(define-public (finalize-proposal (proposal-id uint)) -> (response uint uint))
```

Finalizes a proposal after its voting period has ended. Evaluates quorum and approval thresholds, then sets the status to either `STATUS-PASSED` (2) or `STATUS-REJECTED` (3). Can be called by anyone.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to finalize |

#### `execute-proposal`

```clarity
(define-public (execute-proposal (proposal-id uint)) -> (response bool uint))
```

Marks a passed proposal as executed. Enforces the execution delay (144 blocks after voting ends) and the execution window (1440 blocks after the delay). Can be called by anyone.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to execute |

#### `cancel-proposal`

```clarity
(define-public (cancel-proposal (proposal-id uint)) -> (response bool uint))
```

Cancels an active proposal. Sets its status to `STATUS-CANCELLED` (6).

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to cancel |

**Access:** Proposal creator or contract owner only.

---

### Read-Only

| Function | Returns | Description |
|---|---|---|
| `get-proposal (proposal-id uint)` | `optional {proposer, title, description, start-block, end-block, votes-for, votes-against, status, total-supply-snapshot, executed}` | Full proposal record |
| `get-proposal-count` | `uint` | Total number of proposals created |
| `get-vote (proposal-id uint) (voter principal)` | `optional {amount, support}` | A specific voter's record on a proposal |
| `get-voter-power (who principal)` | `uint` | Effective voting power (own stake + delegated, minus delegated-away) |
| `get-staked-balance (who principal)` | `uint` | Raw staked token balance |
| `get-total-staked` | `uint` | Total tokens staked across all participants |
| `get-token-balance (who principal)` | `uint` | Liquid (unstaked) governance token balance |
| `get-delegation (who principal)` | `optional {delegate}` | Current delegation target |
| `get-delegated-power-for (who principal)` | `uint` | Total voting power delegated to a principal by others |
| `is-initialized` | `bool` | Whether the contract has been initialized |
| `get-governance-parameters` | `{proposal-duration, quorum-threshold, approval-threshold, min-proposal-stake, execution-delay, execution-window}` | All governance configuration values |

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| `u1000` | `ERR-NOT-AUTHORIZED` | Caller is not permitted to perform this action |
| `u1001` | `ERR-ALREADY-INITIALIZED` | Contract has already been initialized |
| `u1002` | `ERR-NOT-INITIALIZED` | Contract has not been initialized |
| `u2000` | `ERR-INSUFFICIENT-STAKE` | Caller does not have enough staked tokens |
| `u2001` | `ERR-PROPOSAL-NOT-FOUND` | No proposal exists with the given ID |
| `u2002` | `ERR-PROPOSAL-NOT-ACTIVE` | Proposal is not in active status |
| `u2003` | `ERR-PROPOSAL-EXPIRED` | Voting period for the proposal has ended |
| `u2004` | `ERR-ALREADY-VOTED` | Caller has already voted on this proposal |
| `u2005` | `ERR-NO-VOTING-POWER` | Caller has zero effective voting power |
| `u2006` | `ERR-PROPOSAL-STILL-ACTIVE` | Voting period has not ended yet |
| `u2007` | `ERR-NOT-PASSED` | Proposal did not pass (cannot execute) |
| `u2008` | `ERR-ALREADY-EXECUTED` | Proposal has already been executed |
| `u2009` | `ERR-EXECUTION-DELAY-NOT-MET` | Execution delay has not elapsed |
| `u2010` | `ERR-EXECUTION-WINDOW-EXPIRED` | Execution window has passed |
| `u3000` | `ERR-NO-STAKE` | Caller has no staked tokens |
| `u3001` | `ERR-INSUFFICIENT-BALANCE` | Insufficient token balance |
| `u4000` | `ERR-SELF-DELEGATION` | Cannot delegate to yourself |
| `u4001` | `ERR-DELEGATION-LOOP` | Delegation would create a circular loop |
| `u5000` | `ERR-INVALID-INPUT` | Input validation failed |
| `u5001` | `ERR-ZERO-AMOUNT` | Amount must be greater than zero |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) (v2.0 or later)
- [Stacks CLI](https://docs.stacks.co/) (for mainnet/testnet deployment)

### Project Setup

1. Create a new Clarinet project:

```bash
clarinet new token-mandate
cd token-mandate
```

2. Add the contract file:

```bash
cp TokenMandate.clar contracts/TokenMandate.clar
```

3. Register the contract in `Clarinet.toml`:

```toml
[contracts.TokenMandate]
path = "contracts/TokenMandate.clar"
clarity_version = 2
epoch = 2.5
```

4. Validate the contract syntax:

```bash
clarinet check
```

---

## Testing

### Console Testing

Launch the Clarinet console for interactive testing:

```bash
clarinet console
```

Example session:

```clarity
;; Initialize with 10 billion micro-tokens
(contract-call? .TokenMandate initialize u10000000000)

;; Stake 5 million micro-tokens
(contract-call? .TokenMandate stake u5000000)

;; Create a proposal
(contract-call? .TokenMandate create-proposal "Increase treasury allocation" "Proposal to increase quarterly treasury allocation by 15%")

;; Vote in favor of proposal 1
(contract-call? .TokenMandate vote u1 true)

;; Check proposal details
(contract-call? .TokenMandate get-proposal u1)

;; Check voting power
(contract-call? .TokenMandate get-voter-power tx-sender)
```

### Unit Tests

Place test files in the `tests/` directory. Run tests with:

```bash
clarinet test
```

Example test file (`tests/token-mandate_test.ts`):

```typescript
import { Clarinet, Tx, Chain, Account, types } from "https://deno.land/x/clarinet/index.ts";
import { assertEquals } from "https://deno.land/std/testing/asserts.ts";

Clarinet.test({
  name: "can initialize contract with initial supply",
  fn(chain: Chain, accounts: Map<string, Account>) {
    const deployer = accounts.get("deployer")!;
    const block = chain.mineBlock([
      Tx.contractCall("TokenMandate", "initialize", [types.uint(10000000000)], deployer.address),
    ]);
    block.receipts[0].result.expectOk().expectUint(10000000000);
  },
});

Clarinet.test({
  name: "cannot initialize twice",
  fn(chain: Chain, accounts: Map<string, Account>) {
    const deployer = accounts.get("deployer")!;
    const block = chain.mineBlock([
      Tx.contractCall("TokenMandate", "initialize", [types.uint(10000000000)], deployer.address),
      Tx.contractCall("TokenMandate", "initialize", [types.uint(10000000000)], deployer.address),
    ]);
    block.receipts[0].result.expectOk();
    block.receipts[1].result.expectErr().expectUint(1001);
  },
});
```

---

## Deployment

### Testnet

1. Configure your deployment plan in `settings/Devnet.toml` or generate a testnet deployment plan:

```bash
clarinet deployments generate --testnet
```

2. Review and edit the generated deployment plan in `deployments/`:

```toml
[[TransactionsBatch]]
id = 1
[[TransactionsBatch.transactions]]
contract = "TokenMandate"
path = "contracts/TokenMandate.clar"
anchor-block-only = true
```

3. Deploy to testnet:

```bash
clarinet deployments apply --testnet
```

### Mainnet

1. Generate a mainnet deployment plan:

```bash
clarinet deployments generate --mainnet
```

2. Review the plan carefully, then apply:

```bash
clarinet deployments apply --mainnet
```

### Post-Deployment

After deployment, initialize the contract by calling:

```clarity
(contract-call? '<deployer-address>.TokenMandate initialize u<initial-supply>)
```

Replace `<deployer-address>` with your Stacks address and `<initial-supply>` with the desired token supply in micro-tokens.

---

## Proposal Lifecycle

```
1. CREATE          2. VOTE              3. FINALIZE          4. EXECUTE
   create-proposal    vote (for/against)   finalize-proposal    execute-proposal
   [STATUS-ACTIVE]    [STATUS-ACTIVE]      [STATUS-PASSED or    [STATUS-EXECUTED]
                                            STATUS-REJECTED]
        |                  |                      |                    |
        |--- PROPOSAL-DURATION (1440 blocks) ---->|                    |
                                                  |-- DELAY (144) --->|
                                                                      |-- WINDOW (1440) -->|
                                                                                        (expires)
```

**Alternative paths:**

- **Cancellation:** The proposer or contract owner can cancel an active proposal at any time, setting its status to `STATUS-CANCELLED`.
- **Expiration:** If a passed proposal is not executed within the execution window, it can no longer be executed.

---

## License

This project is unlicensed. Specify a license before using in production.