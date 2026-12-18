# Arcanum: Olympix pre-audit security review

## 1. Summary

- **Project:** Arcanum (https://github.com/FatihX1X/Arcanum, reviewed at commit `9a844fe`)
- **Date:** 2026-12-13
- **Review level:** max (Critical, High, Medium, Low), plus Slither static analysis and Foundry unit tests. Two fix rounds: first the behavior-preserving fixes, then the fixes that change behavior (approved for building by the project owner). Each round was followed by a re-review.
- **Solidity compiler:** 0.8.24 (the `pragma` is pinned to exactly `0.8.24`, matching `hardhat.config.js`, optimizer on with 200 runs, Hardhat's default `paris` EVM target). Foundry tests and the final Slither run use solc 0.8.24, optimizer 200 runs, `paris`.
- **Scope:** the seven production contracts below. Test harnesses (`contracts/test/*.sol`) and deploy scripts were not reviewed. Application code outside the contracts was changed only where the contract changes required it (see below).
- **Nothing was deployed.** The Arc mainnet contracts listed in `deployments/arcMainnet.json` are immutable and keep their old code until you redeploy.

| File | SHA-256 before the review | SHA-256 after the fixes |
| --- | --- | --- |
| `contracts/Arcanum.sol` | `877e6b38b782564bcb57983c1b8a4ef22c524d9a3999a258ea7bad8a9510739f` | `04cbbb20971821fd50b045f4835aff7a0af46cbddc0ab3b69016a6f22fdc0e16` |
| `contracts/ArcanumAgents.sol` | `58c0f18777c3234041ab80dfa664b83ec8790c029c7062739906713325fd1411` | `dd460513c1f7ea7e7513632da71516feb62ec5e435c4d2d93b4eee541cdf07bf` |
| `contracts/ArcanumBulkSender.sol` | `550f8b3186010e56e47a5705540dbd0c6473547458ffa1ca8c2713e94f4bae64` | `fce3fd7995a70ffb065a831f9d39e6a2da9798a86d6578592e105c0a94fa58f2` |
| `contracts/ArcanumEscrow.sol` | `f0568df34b92b437170abd82c779ea29ddff00409a9a36777013b08e09a90deb` | `99611ce6be3c9f558a81e5aa065bdc3669e26318335d83367294cc8250b513e9` |
| `contracts/ArcanumGigBoard.sol` | `055b96b4c8f8e03d69edbd501f74393f86d8204029098ef9f0200c08329aaef6` | `2455f11bbf4e934707183b0311caad02104931267c21049a723c4aabef2ded5a` |
| `contracts/ArcanumGroups.sol` | `4bf627d5c01cc1c678fa7b2fc09bf25056d8a7b84c849d41514fb18b2e5e8268` | `1ea5c693086bca4d20064bee3399ef67c5cd4dd353948f08c0afa6eac4ac62e6` |
| `contracts/ArcanumMessenger.sol` | `083479055ac48358d35dc70f638f287abc8b7c75e8e0ab17e632eca871586e3a` | `ad03baea939f3a01192c270079c4e35b404f9760acd5a7fc63104d04ec3c6358` |

**Behavior changes made by the fixes**

Contracts (all need a redeploy to take effect on mainnet):

1. **Escrow, disputes (F-01):** new `agreeSettlement(escrowId, releaseToProvider)`: when both parties pick the same outcome on a disputed escrow it settles with no arbiter. New `proposeArbiter(escrowId, newArbiter)`: after `ARBITER_GRACE_PERIOD` (14 days) of a dispute, both parties naming the same new arbiter replaces the arbiter. `getEscrowsFor` now lists the escrow for the new arbiter. New `claimTimeoutSplit(escrowId)` (added after the review, see F-01): once a dispute is `DISPUTE_TIMEOUT` (30 days) old, the payer or the provider alone can end it. The amount is split, `provider = amount / 2` and `payer = amount - provider` (the odd unit goes to the payer); both shares go through the same gas-capped payout, and a failed share is credited to `pendingWithdrawals`. The escrow ends in the new status `Split` (enum value 4, appended so the existing values keep their numbers), event `DisputeTimedOut(escrowId, payerAmount, providerAmount)`. Replacing the arbiter resets `disputeOpenedAt`, so both the grace period and the timeout start again. Until someone calls the split, the arbiter can still resolve and the parties can still agree. The GigBoard closes the gig for `Split`, and `markEscrowFinalized` now rejects any final status other than Released, Refunded or Split (`INVALID_ESCROW_STATUS`).
2. **Escrow, payouts (F-02, F-31):** a payout is tried once with a 100,000 gas cap and no return data copied. If it fails, the amount is credited to the beneficiary (`pendingWithdrawals`, event `PayoutCredited`) and settlement still completes. The beneficiary pulls it with `withdraw()` or `withdrawTo(address)`. Before, a rejecting recipient made the whole settlement revert with `PAYOUT_FAILED`.
3. **Escrow, validation (F-27, F-29):** the arbiter cannot be the escrow or the board (also checked at funding time); the constructor requires the board address to have code. Revert reasons: `INVALID_ARBITER`, `GIG_BOARD_NOT_CONTRACT`.
4. **GigBoard (F-10, F-11):** `configureEscrow` now requires a contract whose `GIG_BOARD()` is this board (`ESCROW_NOT_CONTRACT`, `ESCROW_BOARD_MISMATCH`). A proposal's arbiter cannot be the board or the configured escrow (`ARBITER_INVALID`).
5. **Groups (F-04, F-05, F-29):** `createGroup` requires the first 20 bytes of the group id to be the creator address (`GROUP_ID_NOT_BOUND_TO_CREATOR`). New `groupCountFor` and `getGroupsPage`. The constructor requires the key registry to have code.
6. **Messenger, Agents, Groups (F-08):** the fee wallet can be rotated: new `feeClaimWallet`, `pendingFeeClaimWallet`, `proposeFeeClaimWallet`, `acceptFeeClaimWallet`. The initial wallet is still the constant `FEE_CLAIM_WALLET`.
7. **Event order (F-19, F-24):** events are emitted before the native-value call that follows them. State changes, access control and amounts are unchanged.
8. **Pragma and comments (F-07):** pinned to `0.8.24`; review-note comments above each contract. Runtime bytecode identical to the original for these two changes alone.

Application and test code changed to match (no new features):

- `packages/sdk/src/crypto.ts` and `components/GroupMessages.tsx`: `createRandomGroupId(creator)` now builds an id from the creator address plus a random salt (existing mainnet contracts accept these ids too).
- `packages/sdk/src/generated/contracts.ts`: regenerated from the compiled contracts (`node scripts/generate-sdk-contracts.js`).
- `test/ArcanumEscrow.test.js`, `test/ArcanumGigBoard.test.js`, `test/ArcanumGroups.test.js`, `packages/sdk/test/crypto.test.ts`: updated for the new behavior and extended.

Consequence for Arc mainnet: `scripts/audit-mainnet.js` compares deployed executable code with the compiled contracts and will report a mismatch for every contract except the legacy `Arcanum.sol` until you redeploy the suite. The deploy scripts already deploy the board, then the escrow, then call `configureEscrow`, which satisfies the new check. Existing groups on mainnet keep working, and new group ids from the updated client are valid on the old contracts too.

## 2. Findings

Severity is my reconciliation of the reviewers' ratings (they differed for F-01 Medium to Critical, F-02 Medium to Critical, F-03 Medium to High, F-04 Medium to High, F-08 Medium to High, F-27 High). Line numbers refer to the files as they are after the fixes.

| ID | Severity | Source | Title | File and line | Status | Fix, or why it is open |
| --- | --- | --- | --- | --- | --- | --- |
| F-01 | High | review | Disputed escrow funds stay locked if the arbiter never acts; the deadline is never enforced | contracts/ArcanumEscrow.sol:193-305; contracts/ArcanumGigBoard.sol:275-288 | Fixed | Parties can settle by agreement (`agreeSettlement`) or jointly replace the arbiter after 14 days (`proposeArbiter`). If nobody settles within `DISPUTE_TIMEOUT` (30 days from the dispute, restarted when the arbiter is replaced), either party alone can call `claimTimeoutSplit`: half to the provider, the rest (odd unit included) to the payer, each share credited if its transfer fails. One party can no longer lock the funds. The arbiter and the agreement path keep working until the split is called. The `deadline` of a Locked escrow stays informational (unchanged, owner's decision) |
| F-02 | High | review | A payout recipient that rejects native value (or is restricted on Arc) blocks release, refund and dispute resolution | contracts/ArcanumEscrow.sol:168-230, 355-370 | Fixed | Failed payouts are credited to the beneficiary and pulled with `withdraw`/`withdrawTo` |
| F-03 | Medium | review | One rejecting or restricted recipient reverts the entire bulk batch | contracts/ArcanumBulkSender.sol:21-48 | Accepted risk | Atomic batches are intended and covered by existing tests; funds return to the sender and the batch can be retried without that recipient |
| F-04 | Medium | review | Group IDs are caller-chosen, so a copied pending ID can be reserved first and the creator's transaction reverts | contracts/ArcanumGroups.sol:85-110 | Fixed | The id must start with the creator address; a copied id is rejected for anyone else |
| F-05 | Low | review | Anyone can add an account with a registered key to groups without consent, and `getGroupsFor` returns the whole unbounded list | contracts/ArcanumGroups.sol:176-205 | Fixed | Added `groupCountFor` and `getGroupsPage` (bounded reads). Adding a registered user to a group without an accept step remains by design |
| F-06 | Low | review | Legacy `Arcanum` has an unbounded inbox, no payload size limit and no sender cost | contracts/Arcanum.sol:43-74 | Accepted risk | Marked legacy and not part of the deployment suite; do not deploy it |
| F-07 | Low | review | Floating pragma `^0.8.24` in all production contracts | all seven files, line 2 | Fixed | Pinned to `pragma solidity 0.8.24;` |
| F-08 | Medium | review | Fee wallet is a hardcoded constant with no rotation, and its control is unverified | contracts/ArcanumMessenger.sol:13, 128-145; contracts/ArcanumAgents.sol:14, 201-218; contracts/ArcanumGroups.sol:18, 237-254 | Open | Rotation added (two-step `proposeFeeClaimWallet`/`acceptFeeClaimWallet`). You still need to confirm that `0x3406584CCD8cc2fa38BfD3ece96d5dD4371B0040` is the wallet you control, because the first rotation must come from it |
| F-09 | Low | review | Either party can open a dispute while the escrow is Locked, which blocks the other party's release or refund | contracts/ArcanumEscrow.sol:188-200 | Accepted risk | Part of the dispute design; the arbiter, or both parties together, decide the outcome |
| F-10 | Low | review | `configureEscrow` is one-shot and only checked for a non-zero address | contracts/ArcanumGigBoard.sol:132-140 | Fixed | Requires contract code and a matching `GIG_BOARD()` back-reference; existing Hardhat test updated |
| F-11 | Informational | review | The arbiter is chosen by the proposer and could be a contract that can never act | contracts/ArcanumGigBoard.sol:399-400; contracts/ArcanumEscrow.sol:128-137 | Fixed | The board and the escrow are rejected as arbiter. The accepting party still has to trust the arbiter the proposer names |
| F-12 | Informational | review | Encryption keys and the `isPrivate` flag are not validated onchain, so confidentiality depends on client-side encryption | contracts/ArcanumMessenger.sol:59-64, 66-92; contracts/ArcanumAgents.sol:117-124 | Accepted risk | Onchain validation of ciphertext is not possible |
| F-13 | Low | review | `getInbox` and `getOutbox` copy the entire mailbox | contracts/ArcanumMessenger.sol:94-100; contracts/ArcanumAgents.sol:167-173 | Accepted risk | Paged getters already exist; clients should use them |
| F-14 | Informational | review | Message fees are fixed constants (0.05 and 0.01 in the 18-decimal native unit, which is USDC on Arc) and cannot be changed | contracts/ArcanumMessenger.sol:9-10; contracts/ArcanumAgents.sol:9-10; contracts/ArcanumGroups.sol:13 | Accepted risk | Intended; correct only on a chain whose native unit is 18-decimal USDC |
| F-15 | High | Slither | arbitrary-send-eth (3 sites: `claim_fees` in Messenger and Agents, `batchSend`) | ArcanumMessenger.sol:145; ArcanumAgents.sol:218; ArcanumBulkSender.sol:21 | False positive | Claims go only to the whitelisted fee wallet; batch recipients are the sender's own list. The escrow payout, flagged in the first run, no longer is |
| F-16 | Medium | Slither | incorrect-equality (3 sites) | ArcanumAgents.sol:80; ArcanumGigBoard.sol:230, 451 | False positive | Comparisons against zero or enum states, not balances |
| F-17 | Medium | Slither | uninitialized-local `totalAmount` | contracts/ArcanumBulkSender.sol:29 | False positive | Solidity zero-initializes locals; covered by a test |
| F-18 | Low | Slither | calls-loop (3 sites) | ArcanumBulkSender.sol:42; ArcanumGroups.sol:276 (createGroup and updateMembers) | Accepted risk | Loops are capped (100 recipients, 25 members); the Groups call is a read-only call to the key registry |
| F-19 | Low | Slither | reentrancy-events in `claim_fees` (event after the transfer) | contracts/ArcanumMessenger.sol:145-153 (same pattern fixed in Agents and Groups) | Fixed | `FeesClaimed` is now emitted before the transfer; reentrancy guard was already in place |
| F-20 | Low | Slither | timestamp (22 sites) | Arcanum.sol, ArcanumAgents.sol, ArcanumEscrow.sol, ArcanumGigBoard.sol, ArcanumGroups.sol | False positive | Flagged comparisons are on array lengths and enum states; the real time uses are the escrow deadline (`isOverdue`, a view), the 14-day arbiter grace period and the 30-day dispute timeout (F-32) |
| F-21 | Informational | Slither | low-level-calls (6 sites) and assembly (1 site) | Agents (2), BulkSender, Escrow, Groups, Messenger | Accepted risk | Needed to send native value; return values are checked. The one assembly block is the gas-capped payout call |
| F-22 | Informational | Slither | naming-convention (7 sites: `claim_fees` x3, `GIG_BOARD` (Escrow and the board's link interface), `CONFIGURATOR`, `KEY_REGISTRY`) | Messenger, Agents, Groups, Escrow, GigBoard | Accepted risk | Renaming would change the public interface |
| F-23 | Informational | review | String revert reasons instead of custom errors in all contracts | all seven files | Accepted risk | Gas and diagnostics only; changing it would change revert data that clients and tests match on |
| F-24 | Low | review | Events were emitted after native-value calls (log-ordering weakness) | Escrow, BulkSender, Agents, Messenger, Groups | Fixed | Events moved before the call; no state change |
| F-25 | Low | review | An agent payment to a recipient that cannot receive native value reverts the whole message | contracts/ArcanumAgents.sol:130-175 | Accepted risk | Existing tests treat rollback as intended; the sender can resend without a payment |
| F-26 | Low | review | `BatchSent` is still emitted after the recipient calls, and Escrow events still follow the calls into the trusted GigBoard | contracts/ArcanumBulkSender.sol:46; contracts/ArcanumEscrow.sol:169, 178-179, 188-189, 225-232, 252-257, 300-301 | Accepted risk | Summary event stays last on purpose; GigBoard has no callback path |
| F-27 | High | review | A proposal made before `configureEscrow` could name the future escrow as arbiter and still be funded | contracts/ArcanumEscrow.sol:128-137 | Fixed | `fundProposal` rejects the escrow and the board as arbiter |
| F-28 | Medium | review | A replacement arbiter was not indexed, so `getEscrowsFor` hid its disputes | contracts/ArcanumEscrow.sol:258-282 | Fixed | The new arbiter is added to the escrow index on replacement |
| F-29 | Medium | review | Constructors accepted dependency addresses without code (`GIG_BOARD`, `KEY_REGISTRY`) | contracts/ArcanumEscrow.sol:111-115; contracts/ArcanumGroups.sol:77-82 | Fixed | Both constructors require deployed code |
| F-30 | Low | Slither | reentrancy-benign: credit written after the payout call (5 sites in Escrow: release, refund, resolveDispute, agreeSettlement, claimTimeoutSplit) | contracts/ArcanumEscrow.sol:377-390 | False positive | Every caller is `nonReentrant` and status is finalized before the call; the credit can be withdrawn only once |
| F-31 | Low | Slither | return-bomb: payout call copied unbounded return data | contracts/ArcanumEscrow.sol:377-390 | Fixed | The payout uses an assembly `call` with zero output size and a gas cap |
| F-32 | Low | Slither | timestamp: `claimTimeoutSplit` compares `block.timestamp` with `disputeOpenedAt + DISPUTE_TIMEOUT` (new site from the F-01 fix) | contracts/ArcanumEscrow.sol:291-305 | Accepted risk | A real use of time, like the 14-day arbiter grace period. A block producer can shift the timestamp by seconds, which is irrelevant against 30 days; the split pays exactly the escrowed amount whatever the time. Reentrancy: the status is `Split` before the board call and both payouts, and the function is `nonReentrant` (also part of F-30) |

Slither counts: first run (solc 0.8.28, no optimizer) 43 results; run after the first fixes 42; run after the fixes (solc 0.8.24, optimizer 200 runs) 48. The additions come from the new escrow code: reentrancy-benign (F-30), the assembly note (F-21) and a few more timestamp and naming sites. Final run after the F-01 timeout split (same settings, Slither 0.11.6): 51 results, 3 Highs (F-15), 4 Mediums (F-16, F-17), 30 Lows, 14 Informational. The same Slither version on the code before the timeout split reports 49; the two new results are both in `claimTimeoutSplit`: one more reentrancy-benign site (F-30) and one timestamp site (F-32, also counted in F-20). No Slither High or Medium result is a real vulnerability.

## 3. Tests

**Foundry command** (run from the repository root `Arcanum/`; `forge-std` was taken from the review environment, replace the remapping with your own `lib/forge-std/src/`):

```
forge test --root . --contracts contracts --out /tmp/fout --cache-path /tmp/fcache --use 0.8.24 --optimize --optimizer-runs 200 --evm-version paris --remappings forge-std/=/home/user/app/lib/forge-std/src/ --ffi --fuzz-runs 256 -vv
```

**Hardhat (existing suite, updated):** `npx hardhat test`

**Test files:** `test/ArcanumMessaging.t.sol` (35 tests), `test/ArcanumGroups.t.sol` (15 tests), `test/ArcanumEscrowGig.t.sol` (47 tests), plus the updated Hardhat files `test/ArcanumEscrow.test.js`, `test/ArcanumGigBoard.test.js`, `test/ArcanumGroups.test.js` and the SDK test `packages/sdk/test/crypto.test.ts`.

**Results:**
- Foundry: 97 passed, 0 failed, 0 skipped (3 suites, fuzz tests 256 cases each).
- Hardhat: 137 passing, 0 failing (whole repository suite).
- SDK unit tests: 14 passed; `sdk:typecheck`, `sdk:check-generated` and `sdk:smoke` pass. `tsc --noEmit`, `eslint --max-warnings=0` and `next build` clean.

Every finding F-01 to F-31 has at least one test named `test_Fxx_...`; F-32 is covered by the F-01 timeout tests. Tests for findings that are still open assert the behavior as it is today, so they need updating when you resolve those findings. `test_F01_deadlineIsInformationalAndNeverMovesFunds` still holds after the F-01 fix: only a disputed escrow can time out. `test_F07` needs `--ffi` (it runs `grep` on the contract files).

| Finding | Tests | Test names |
| --- | --- | --- |
| F-01 | 18 | `test_F01_agreementIsOnlyPossibleWhileDisputed`, `test_F01_arbiterCanResolveEitherWay`, `test_F01_deadlineIsInformationalAndNeverMovesFunds`, `test_F01_partiesCanJointlyReplaceAnInactiveArbiterAfterTheGracePeriod`, `test_F01_partiesCanSettleADisputeByAgreementWhenTheArbiterIsInactive`, `test_F01_timeoutSplitRevertsBeforeThirtyDays`, `test_F01_timeoutSplitOnlyWhileDisputed`, `test_F01_timeoutSplitPaysHalfEachClosesTheGigAndEmits`, `test_F01_timeoutSplitGivesTheOddUnitToThePayer`, `testFuzz_F01_timeoutSplitPaysOutExactlyTheAmount`, `test_F01_timeoutSplitCreditsARejectingRecipient`, `test_F01_timeoutSplitCreditsARejectingPayer`, `test_F01_arbiterReplacementRestartsTheDisputeTimeout`, `test_F01_onlyAPartyCanClaimTheTimeoutSplit`, `test_F01_nothingElseCanSettleASplitEscrow`, `test_F01_arbiterAndAgreementStillWorkAfterTheTimeoutUntilSplit`, `test_F01_timeoutSplitEmitsBeforePaying`, `test_F01_boardRejectsAnUnknownFinalStatus`; Hardhat: `dispute timeout split (F-01)` in `test/ArcanumEscrow.test.js` (8 tests) |
| F-02 | 4 | `test_F02_aRecipientThatBurnsAllGasCannotBlockSettlement`, `test_F02_aRefundToAPayerThatRejectsIsCreditedToThePayer`, `test_F02_aRejectingProviderDoesNotBlockDisputeAward`, `test_F02_aRejectingProviderDoesNotBlockReleaseAndIsCredited` |
| F-03 | 2 | `test_F03_bulkReentrancyIsBlocked`, `test_F03_oneRejectingRecipientBlocksTheWholeBatchButNoFundsAreLost` |
| F-04 | 3 | `test_F04_aCopiedGroupIdCannotBeReservedByAnotherAccount`, `test_F04_existingGroupCannotBeTakenOver`, `test_F04_idsWithoutTheCreatorPrefixAreRejected` |
| F-05 | 2 | `test_F05_aMemberWithoutARegisteredKeyCannotBeAdded`, `test_F05_creatorCanAddAVictimToManyGroupsWithoutConsentAndTheFullListGrows` |
| F-06 | 2 | `test_F06_legacyInboxAcceptsUnlimitedFreeSpamAndLargePayloads`, `test_F06_legacyRejectsZeroReceiverEmptyPayloadAndBadKey` |
| F-07 | 1 | `test_F07_allProductionContractsUseExactPragma` |
| F-08 | 5 | `test_F08_groupsFeeWalletIsHardcodedAndOnlyClaimer`, `test_F08_groupsFeeWalletRotatesInTwoSteps`, `test_F08_feeWalletIsHardcodedAndOnlyWhitelistedAddress`, `test_F08_messengerAndAgentsFeeWalletRotateInTwoSteps`, `test_F08_noFunctionCanChangeTheWhitelist` |
| F-09 | 1 | `test_F09_aPartyCanFrontRunReleaseByOpeningADispute` |
| F-10 | 2 | `test_F10_configureEscrowIsOneShotConfiguratorOnlyAndValidated`, `test_F10_onlyTheConfiguredEscrowCanMutateBoardState` |
| F-11 | 1 | `test_F11_arbiterMustDifferFromPayerProviderBoardAndEscrow` |
| F-12 | 2 | `test_F12_encryptionKeyAndPrivateFlagAreNotValidated`, `test_F12_messengerKeyBounds` |
| F-13 | 3 | `test_F13_agentsPagedGetters`, `test_F13_pagedGettersBoundTheResultAndFullGettersReturnEverything`, `test_F13_pagedGettersAreBounded` |
| F-14 | 3 | `test_F14_groupMessageFeeIsExact`, `testFuzz_F14_messengerRejectsEveryValueExceptExactFee`, `test_F14_feeConstants` |
| F-15 | 8 | `test_F15_agentsClaimFees`, `test_F15_bulkSendsOnlyToTheRecipientsTheSenderListed`, `test_F15_claimFeesPaysOnlyTheFeeWalletAndEmptiesTheContract`, `test_F15_claimFeesRejectsEveryNonWhitelistedCaller`, `testFuzz_F15_refundReturnsTheFullAmountToThePayer`, `testFuzz_F15_releasePaysTheProviderExactlyTheEscrowedAmount`, `test_F15_onlyTheRightPartyCanSettle`, `test_F15_settledEscrowCannotBePaidTwice` |
| F-16 | 7 | `test_F16_membershipAndEpochRotation`, `test_F16_ownerMustStayAMemberAndInputIsValidated`, `test_F16_agentRegistrationIsOneShotAndGatesEverythingElse`, `test_F16_acceptedProposalMustBeWithdrawnBeforeANewOneAndFundedGigCannotBeCancelled`, `test_F16_fundingRequiresPayerExactAmountAndAnAcceptedProposal`, `test_F16_gigLifecycleGuards`, `test_F16_proposalInputValidation` |
| F-17 | 2 | `testFuzz_F17_bulkPaysExactlyTheSum`, `test_F17_bulkTotalStartsAtZeroAndMustEqualValue` |
| F-18 | 3 | `test_F18_maxMembersAreAcceptedAndOneMoreIsRejected`, `test_F18_bulkHandlesMaxRecipientsAndRejectsMore`, `test_F18_bulkInputValidation` |
| F-19 | 3 | `test_F19_groupClaimFeesReentrancyBlocked`, `test_F19_agentsClaimFeesReentrancyBlocked`, `test_F19_claimFeesReentrancyIsBlocked` |
| F-20 | 4 | `test_F20_groupMessagePagingAndTimestamps`, `test_F20_messageTimestampsComeFromTheBlock`, `test_F20_deadlineBoundaryAndTimeoutOptions`, `test_F20_fourteenDayTimeout` |
| F-21 | 4 | `test_F21_agentRecipientReentrancyIsBlocked`, `test_F21_bulkRejectingRecipientRevertsAtomically`, `test_F21_rejectedAgentPaymentRevertsTheWholeMessage`, `test_F21_payoutRecipientReentrancyIsBlocked` |
| F-22 | 1 | `test_F22_publicNamesAndDirectPaymentGuard` |
| F-23 | 1 | `test_F23_revertsUseStringReasonsNotCustomErrors` |
| F-24 | 7 | `test_F24_groupsFeesClaimedIsEmittedBeforeTheRecipientCallback`, `test_F24_agentsFeesClaimedAndPaymentEventsPrecedeTheRecipientCallback`, `test_F24_bulkTransferEventPrecedesTheRecipientCallbackAndBatchSentIsLast`, `test_F24_messengerFeesClaimedIsEmittedBeforeTheRecipientCallback`, `test_F24_disputeResolutionEmitsBeforePaying`, `test_F24_refundEmitsBeforePayingThePayer`, `test_F24_releaseEmitsBeforePayingTheProvider` |
| F-25 | 1 | `test_F25_aPaymentToAnAgentThatCannotReceiveNativeValueRevertsButAPlainMessageStillWorks` |
| F-26 | 1 | `test_F26_batchSentRemainsTheLastEventAfterRecipientCallbacks` |
| F-27 | 1 | `test_F27_aProposalNamingTheFutureEscrowAsArbiterCannotBeFunded` |
| F-28 | 1 | `test_F28_replacementArbiterIsIndexedAndCanResolve` |
| F-29 | 2 | `test_F29_constructorRejectsZeroAndNonContractRegistry`, `test_F29_escrowConstructorRequiresADeployedBoard` |
| F-30 | 1 | `test_F30_creditedPayoutCanBeWithdrawnOnlyOnceAndNotReentered` |
| F-31 | 1 | `test_F31_aRecipientReturningHugeDataCannotBlockSettlement` |

Tests covering F-24 also cover the Slither reentrancy-events item F-19 (event order in `claim_fees`).

## 4. Open items

These are the findings not marked Fixed. One needs a decision from you.

**Needs your decision**

| ID | Risk in plain language | What you need to decide |
| --- | --- | --- |
| F-08 | Fees can be collected only by `0x3406584CCD8cc2fa38BfD3ece96d5dD4371B0040` until it rotates. If you do not control that key, the fees and the rotation right are stuck. It matches the deployer in `deployments/arcMainnet.json`, but I could not verify who controls it. | Confirm you control that address on Arc before deploying. |

**Accepted risk or false positive (no action required unless you disagree)**

| ID | Status | Risk in plain language |
| --- | --- | --- |
| F-03 | Accepted risk | One bad recipient makes the whole bulk batch fail; nothing is lost, the sender retries without that recipient. |
| F-06 | Accepted risk | The legacy contract can be spammed and its full-inbox read can become unusable. It is marked as not for deployment. |
| F-09 | Accepted risk | A party can force arbitration by opening a dispute before the other releases or refunds. |
| F-12 | Accepted risk | The chain cannot check that data marked private is actually encrypted. This depends on the client. |
| F-13 | Accepted risk | Full-mailbox reads get expensive for very large mailboxes. Paged getters exist. |
| F-14 | Accepted risk | Fees cannot be changed. They are correct only on chains where the native unit has 18 decimals and is USDC (Arc). |
| F-15 | False positive | Slither warns about sending ETH to arbitrary addresses; each send is gated by authorization or by the sender's own list. |
| F-16 | False positive | Strict-equality warnings on enum and zero checks. |
| F-17 | False positive | The local counter starts at zero by language rule. |
| F-18 | Accepted risk | External calls in loops are capped (100 recipients, 25 members). |
| F-20 | False positive | Timestamp warnings are on array and enum comparisons. |
| F-21 | Accepted risk | Low-level calls and one assembly block are required to send native value safely. |
| F-22 | Accepted risk | Renaming `claim_fees` and the constants would break the public interface. |
| F-23 | Accepted risk | Revert strings cost a little more gas than custom errors; changing them breaks clients and tests that match on the text. |
| F-25 | Accepted risk | Paying an agent that cannot receive native value fails; the sender can resend without payment. |
| F-26 | Accepted risk | Two events still come after external calls on purpose (batch summary, and calls into the trusted GigBoard). |
| F-30 | False positive | The credit is written after a gas-capped call, but every entry point is guarded and the escrow is already finalized. |

## 5. Audit Provenance

Four review rounds, each run by both reviewers. Tables are copied exactly as the reviewers produced them. Rounds 1 to 3 covered the first fix pass; round 4 is the final re-review after the behavior-changing fixes (an earlier review of that code, run before the last three small fixes, listed F-27 to F-29).

Round 1 (initial review):

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 7 | arc-native-value-transfer-reverts-blocklist-zero-address-precompile, no-corpus-rule, unbounded-gas-consumption-in-arraylist-operations |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 7 | — |

Round 2 (re-review after the pragma and comment fixes):

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 7 | missing-withdrawal-mechanism-for-deposited-funds, eth-send-to-reverting-receiver-reverts-caller, external-calls-inside-loops-batch-revert-griefing, user-growable-array-o-n-iteration-without-cap-or-pagination, replace-require-strings-with-custom-errors, configuration-setting-without-prerequisites-validation, unbounded-gas-consumption-in-arraylist-operations, emit-events-before-external-calls |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 7 | — |

Round 3 (re-review after the event-ordering fix):

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 7 | eth-send-to-reverting-receiver-reverts-caller, external-calls-inside-loops-batch-revert-griefing, user-growable-array-o-n-iteration-without-cap-or-pagination, replace-require-strings-with-custom-errors, configuration-setting-without-prerequisites-validation, unbounded-gas-consumption-in-arraylist-operations, emit-events-before-external-calls |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 7 | — |

Round 4a (review after the behavior-changing fixes):

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 7 | external-calls-inside-loops-batch-revert-griefing, eth-send-to-reverting-receiver-reverts-caller, insufficient-constructor-parameter-validation, replace-require-strings-with-custom-errors, unbounded-gas-consumption-in-arraylist-operations |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 7 | — |

Round 4b (final re-review after the last fixes F-27 to F-31):

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| solidity-auditor | yes | 7 | external-calls-inside-loops-batch-revert-griefing, user-growable-array-o-n-iteration-without-cap-or-pagination |

| Subagent | Dispatched | Files audited | Corpus rules cited |
|---|---|---|---|
| functional-auditor | yes | 7 | — |
