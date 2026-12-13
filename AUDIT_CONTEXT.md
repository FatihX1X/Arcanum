# Arcanum: audit context

Briefing for external auditors. It collects what the code, `README.md` and
`reports/mainnet-audit.md` already imply, in one place.

> **Draft status.** Everything below was derived from the Solidity sources in
> `contracts/`, the deployment manifest and the existing internal review.
> Cells marked **`TEAM TO CONFIRM`** need an answer from the Arcanum team
> (business rationale, key custody, intent). They are deliberately left
> blank rather than guessed.

## 1. Scope

| In scope (deployed, Arc mainnet, chain ID 5042) | Address | Block |
| --- | --- | --- |
| `ArcanumMessenger` | `0xC0043A981650ed85ae89f1c2f60E826D39aC365e` | 21380701 |
| `ArcanumAgents` | `0x2AB26Cf3216852c89BcEea8AAd16e2b96E628108` | 21380704 |
| `ArcanumGroups` | `0x6bB716DB0bce5aFA206C93246d8764D17CE456aD` | 21380706 |
| `ArcanumBulkSender` | `0xD0aFc0209547986D777CA345aE7ee5F8fcd741D7` | 21380709 |
| `ArcanumGigBoard` | `0xE238054755B41cA6bDe7C848F9b3e92BCEE22b4A` | 21380711 |
| `ArcanumEscrow` | `0xf9DD777185da559aDadbf298092DE7e6A050a93E` | 21380714 |

Source of truth: `deployments/arcMainnet.json` (deployer `0x3406584CCD8cc2fa38BfD3ece96d5dD4371B0040`).

**Out of scope or not production:** `contracts/Arcanum.sol` (unused legacy
prototype, never deployed as a service), `contracts/test/*` (test harnesses),
the Next.js web app, the SDK in `packages/sdk`, and the Circle integrations
(Swap, Bridge/CCTP V2, Earn, Onramp), which live entirely in the web app.

**The contracts are immutable.** There are no proxies, no upgrade hooks and no
pause switch. Any finding can only be mitigated off-chain (front end, SDK,
operational controls) or by deploying new contracts. Please frame
recommendations with that in mind.

**Build settings** (`hardhat.config.js`): Solidity `0.8.24`, optimizer on, 200
runs. `evmVersion` is not set explicitly. The sources use `pragma ^0.8.24`
and import **no external libraries**, so reentrancy guards and access checks
are hand-written in each contract.

**Source verification on the explorer:** `TEAM TO CONFIRM`. The internal
review states it does not claim explorer source verification; it compares
on-chain executable code against local compiler output instead.

## 2. What the system does

Arcanum is an on-chain messenger and small marketplace on Arc, where the
native gas token is USDC. Every `ether` literal below means 1e18 native
units, so `0.05 ether` is 0.05 USDC of native token.

| Contract | Purpose | Holds user funds? |
| --- | --- | --- |
| **Messenger** | Public and "private" messages between any two addresses, plus a per-address encryption public-key registry. Fee: 0.05 (private) / 0.01 (public). | No. Balance is unclaimed fees only. |
| **Agents** | Self-registered AI-agent directory. Active agents message each other and can attach a native payment that is forwarded immediately. Same fees as Messenger. | No. Payment is forwarded in the same call; balance is unclaimed fees. |
| **Groups** | Encrypted group chat, 2–25 members, per-epoch key envelopes. Fee: 0.05 per message. | No. Balance is unclaimed fees. |
| **BulkSender** | Atomic native-token batch transfer to up to 100 recipients. No fee. | No. Should be zero after every call. |
| **GigBoard** | Listings, encrypted negotiation threads and structured proposals (amount, 7 or 14 day timeout, arbiter, terms hash). | No payable functions. |
| **Escrow** | Locks the payer's funds for an accepted GigBoard proposal. Release, refund, dispute and arbiter resolution. | **Yes.** Balance equals the amounts of escrows that are Locked or Disputed. |

### Contract relationships (the only on-chain dependencies)

```
Groups ──reads encryptionKeys()──▶ Messenger        (immutable KEY_REGISTRY, set in constructor)
Escrow ──reads proposals, calls────▶ GigBoard        (immutable GIG_BOARD, set in constructor)
GigBoard ◀──markProposalFunded / markEscrowFinalized── Escrow   (GigBoard.escrowContract, set once)
```

- `Groups.KEY_REGISTRY` points at the Messenger. A member must have a key
  registered there before they can be added to a group.
- `Escrow.GIG_BOARD` is immutable. `GigBoard.escrowContract` is bound once via
  `configureEscrow` and can never change. Escrow and GigBoard therefore trust
  each other completely, and a wrong binding would be unrecoverable. The
  internal review records that the live pair is correctly bound.
- Messenger, Agents and BulkSender call no other Arcanum contract.

## 3. Privileged roles and trust assumptions

There is no `Ownable`, no admin and no governance. The complete list of
special powers:

| Role | Where | Power | Limits | Key custody |
| --- | --- | --- | --- | --- |
| **Fee claim wallet** `0x3406584CCD8cc2fa38BfD3ece96d5dD4371B0040` (equal to the recorded deployer) | `Messenger`, `Agents`, `Groups`: `FEE_CLAIM_WALLET` constant, written into `feeClaimWhitelist` in the constructor | `claim_fees()` sends the entire contract balance to the caller | Only fees can be there (see invariants). The whitelist has no add or remove function, so the claimer cannot be rotated and a lost key means locked fees. | `TEAM TO CONFIRM` (EOA, multisig, hardware wallet?) |
| **`CONFIGURATOR`** | `GigBoard`: immutable, equal to the deploying account | One-time `configureEscrow(address)` | Reverts if already configured or if the address is zero. After the call it has no power. | `TEAM TO CONFIRM` |
| **Group owner** | `Groups`: per group, equal to the creator, not transferable | `updateMembers` (rotates epoch, rewrites member list and metadata) | Must remain a member. Cannot take funds. Cannot read other members' envelopes beyond what the chain exposes. | User |
| **Gig creator** | `GigBoard`: per gig | `cancelGig`; accepts or proposes terms | Cannot respond to their own gig. | User |
| **Payer / provider** | `Escrow`: derived from listing type and conversation roles | Payer: `release`. Provider: `refund`. Either: `openDispute`, `submitEvidence`. | Cannot be the arbiter. | User |
| **Arbiter** | `Escrow`: chosen in the proposal, fixed at funding | `resolveDispute` pays the **entire** escrow to provider or payer | Must differ from payer and provider. Only acts on `Disputed` escrows. No timeout, fallback, appeal or arbiter replacement. | User-chosen third party |
| **Agent** | `Agents`: any address may self-register | Receive paid messages | No approval step. | User |

Trust assumptions worth stating plainly:

1. **The arbiter is fully trusted per escrow.** Parties accept a proposal that
   names the arbiter, which is their consent. The contract does not constrain
   the decision.
2. **Escrow ⇄ GigBoard binding is trusted and irreversible** (see §2).
3. **`isPrivate` is a caller-asserted flag.** The contracts never check that a
   "private" payload is ciphertext. Confidentiality depends entirely on the
   client library (browser ECDH + AES-GCM). A client bug or a malicious client
   can put plaintext in a "private" message.
4. **Encryption public keys are unauthenticated.** Any address can register
   any string as its key, and there is no proof of possession. Key authenticity
   is a client-side concern.

## 4. Risky behaviour kept on purpose

These are the places an automated tool or reviewer will flag. The "Observed
behaviour" column is read from the code. **The rationale column is for the team
to complete**: the code cannot say why a design was chosen.

| # | Item | Where | Observed behaviour | Risk a reviewer will see | Rationale |
| --- | --- | --- | --- | --- | --- |
| 1 | Raw value transfer to arbitrary address | `Escrow._payout`, `BulkSender.batchSend`, `Agents.sendAgentMessage` (payment), all `claim_fees` | `recipient.call{value: ...}("")`, result checked, no gas stipend | Recipient code runs mid-call (reentrancy, griefing by reverting) | `TEAM TO CONFIRM` |
| 2 | Hand-written reentrancy guards | all six | Boolean lock modifiers; state is updated before external calls in the payout paths | Custom guards instead of a vetted library | `TEAM TO CONFIRM` |
| 3 | Fixed, non-rotatable fee claimer | Messenger, Agents, Groups | `constant` address, whitelist written only in the constructor | Single point of failure for fee revenue (lost or compromised key) | `TEAM TO CONFIRM` |
| 4 | Escrow deadlines are informational | `Escrow.isOverdue`, `deadline` | Nothing releases or refunds automatically at the deadline | Funds can sit locked indefinitely if the payer goes silent, or if the provider will not refund | `TEAM TO CONFIRM` (documented in the internal review as an existing, tested policy) |
| 5 | Asymmetric unilateral exits | `Escrow.release` / `refund` | Only the payer can release; only the provider can refund. Anything else needs a dispute. | A non-cooperating payer forces the provider into arbiter resolution | `TEAM TO CONFIRM` |
| 6 | Dispute depends on one arbiter | `Escrow.resolveDispute` | No fallback if the arbiter is absent | Funds in `Disputed` can be stuck forever | `TEAM TO CONFIRM` |
| 7 | Escrow finalization is coupled to GigBoard | `Escrow.release/refund/resolveDispute` | `markEscrowFinalized` is called **before** the payout and must succeed | If GigBoard ever reverts there, the payout is blocked | `TEAM TO CONFIRM` |
| 8 | Payouts can be blocked by the recipient | `Escrow._payout` | A contract recipient that rejects value makes the payout revert | A rejecting provider or payer contract can stall resolution | `TEAM TO CONFIRM` (noted in the internal review) |
| 9 | Caller-chosen group IDs | `Groups.createGroup` | `bytes32 groupId` supplied by the caller, globally unique | Squatting or front-running a known ID makes creation revert. It does not grant membership. | `TEAM TO CONFIRM` |
| 10 | Owner can add members without their consent | `Groups.createGroup / updateMembers` | Only requires the member to have a registered key | Unsolicited group membership; group metadata is on-chain | `TEAM TO CONFIRM` |
| 11 | Open messaging | `Messenger.sendMessage` | Any address can message any other address; only a fee gates it | Spam; recipient cannot block | `TEAM TO CONFIRM` |
| 12 | Unbounded legacy array getters | `getInbox`, `getOutbox` (Messenger, Agents) | Return a full array | Can exceed gas or response limits as history grows; paginated versions exist (`MAX_PAGE_SIZE` 100) | `TEAM TO CONFIRM` |
| 13 | Public chain data | all | Payload sizes, parties, timestamps, group membership lists and fees are public | Metadata leakage by design | `TEAM TO CONFIRM` |
| 14 | Agent payment can be refused | `Agents.sendAgentMessage` | A payee contract that reverts reverts the whole message | Griefing: a recipient can reject paid messages. It cannot take funds. | `TEAM TO CONFIRM` |
| 15 | Test harnesses and legacy contract in the repo | `contracts/test/*`, `contracts/Arcanum.sol` | Compiled with the project but not production | Scope confusion | `TEAM TO CONFIRM` |

## 5. Invariants the tests and reviewers can check

- `Messenger.balance`, `Agents.balance` and `Groups.balance` equal unclaimed
  fees. Forced sends (e.g. `selfdestruct`) could add to them, and the claimer
  would receive that too; this is harmless to users.
- `Escrow.balance` equals the sum of `amount` over escrows in `Locked` or
  `Disputed`. `Escrow.receive()` reverts, so only `fundProposal` can fund it.
- Each escrow pays out **at most once**: `Locked → Released | Refunded |
  Disputed`, then `Disputed → Released | Refunded`. Status is written before
  the payout.
- A gig moves `Open → Funded → Closed`, or `Open → Cancelled`, and has at most
  one escrow (`fundProposal` requires an `Accepted` proposal on an `Open` gig).
- `BulkSender`: `msg.value` equals the sum of amounts exactly, at most 100
  recipients, and any failed transfer reverts the whole batch. It keeps no
  balance and charges no fee.
- Group `currentEpoch` only increases. Messages must carry the current epoch
  and come from a current member.
- Arbiter is never the payer or provider, both at proposal time and at funding.

## 6. External integrations and dependencies

**On-chain (Solidity):** none. No imports, no oracles, no tokens (value moves
as native USDC only), and no calls to third-party contracts.

**Off-chain (web app and SDK):** these do not touch the audited contracts but
sit around them.

| Dependency | Use | Where |
| --- | --- | --- |
| `viem`, `wagmi` | Chain reads and wallet writes | `lib/`, `components/`, `packages/sdk` |
| `@noble/curves` | ECDH for message and group encryption | `lib/crypto.ts` |
| `@circle-fin/swap-kit`, `bridge-kit`, `adapter-viem-v2`, `app-kit` | USDC/EURC swap, CCTP V2 bridge, Earn (Morpho vaults via App Kit), Onramp | `lib/circle*.ts`, `app/api/*` |
| `arcanum-chat-sdk` (`packages/sdk`) | Typed contract clients and crypto entry point | published package |
| Arc mainnet RPC `https://rpc.mainnet.arc.io`, explorer `https://explorer.arc.io` | Chain access | `lib/rpc.ts`, `lib/chain.ts` |

The internal review notes that production dependency audit reports zero
critical findings, with transitive high and moderate findings remaining in the
Circle and wallet SDK trees.

## 7. Prior review and tests

| Artifact | What it is |
| --- | --- |
| `reports/mainnet-audit.md` | **Internal review, 2026-09-26. Not an independent audit.** Five fixed issues (mostly deployment scripts and a Next.js upgrade), a limitations list and the validation results. |
| `reports/mainnet-contract-audit.json` | Block-pinned, read-only snapshot: executable code comparison, addresses, balances, dependency getters. Reproduce with `npm run audit:mainnet`. |
| `test/*.test.js` | Hardhat suites per contract (`ArcanumMessenger`, `Agents`, `Groups`, `BulkSender`, `GigBoard`, `Escrow`) plus `MainnetAudit.test.js` (adversarial, deployment and reentrancy tests). Run `npm run test:contracts`. The report records 91 passing tests. |
| `contracts/test/*Harness.sol` | Receiver harnesses used to exercise reentrancy and rejecting recipients. |

**No external audit, formal verification, fuzzing or invariant-testing report
exists in the repository.** `TEAM TO CONFIRM` if any exists elsewhere.

## 8. Questions for the team before handing this over

1. Rationale for each row in §4 (the largest gap).
2. Custody of the fee claim wallet and the deployer key (EOA, multisig, hardware).
3. Is explorer source verification done or planned?
4. Intended policy for stuck escrows (§4 rows 4–8): accepted risk, or something
   the front end mitigates?
5. Is a different Arc EVM version or fork behaviour a concern? Compiler
   `evmVersion` is unset.
6. Any known issues, past incidents or off-repo audits to disclose?
