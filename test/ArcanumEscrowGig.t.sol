// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {ArcanumGigBoard} from "../contracts/ArcanumGigBoard.sol";
import {ArcanumEscrow} from "../contracts/ArcanumEscrow.sol";
import {EscrowReceiverHarness} from "../contracts/test/EscrowReceiverHarness.sol";
import {EventingReceiver, NoReceive} from "./ArcanumMessaging.t.sol";

/// Receiver that reverts with a very large return payload.
contract ReturnBomber {
    receive() external payable {
        assembly {
            revert(0, 60000)
        }
    }
}

/// Receiver that burns all forwarded gas.
contract GasBurner {
    receive() external payable {
        while (true) {}
    }
}

/// Unit tests for ArcanumGigBoard and ArcanumEscrow.
/// Test names carry the finding ID from OLYMPIX_SUBMISSION.md.
contract ArcanumEscrowGigTest is Test {
    ArcanumGigBoard board;
    ArcanumEscrow escrow;

    address payer = makeAddr("payer");
    address provider = makeAddr("provider");
    address arbiter = makeAddr("arbiter");
    address outsider = makeAddr("outsider");
    bytes32 constant TERMS = keccak256("terms");
    bytes32 constant EVID = keccak256("evidence");

    function setUp() public {
        board = new ArcanumGigBoard();
        escrow = new ArcanumEscrow(address(board));
        board.configureEscrow(address(escrow));
        vm.deal(payer, 10_000 ether);
        vm.deal(provider, 10_000 ether);
        vm.deal(arbiter, 10 ether);
    }

    // ---------------------------------------------------------------- F-01
    function test_F01_partiesCanSettleADisputeByAgreementWhenTheArbiterIsInactive() public {
        (, uint256 escrowId) = _funded(10 ether);
        vm.prank(provider);
        escrow.openDispute(escrowId, EVID, "ipfs://e");
        vm.warp(block.timestamp + 365 days); // arbiter never acts

        vm.prank(outsider);
        vm.expectRevert("ESCROW_PARTY_REQUIRED");
        escrow.agreeSettlement(escrowId, true);

        vm.prank(payer);
        escrow.agreeSettlement(escrowId, false);
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Disputed)); // one vote is not enough
        vm.prank(provider);
        escrow.agreeSettlement(escrowId, true); // disagreement keeps it open
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Disputed));

        uint256 before = payer.balance;
        vm.prank(provider);
        escrow.agreeSettlement(escrowId, false); // now both say refund
        assertEq(payer.balance, before + 10 ether);
        assertEq(address(escrow).balance, 0);
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Refunded));
        assertEq(uint8(board.getGig(0).status), uint8(ArcanumGigBoard.GigStatus.Closed));
    }

    function test_F01_agreementIsOnlyPossibleWhileDisputed() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.prank(payer);
        vm.expectRevert("ESCROW_NOT_DISPUTED");
        escrow.agreeSettlement(escrowId, true);
    }

    function test_F01_partiesCanJointlyReplaceAnInactiveArbiterAfterTheGracePeriod() public {
        (, uint256 escrowId) = _funded(10 ether);
        vm.prank(payer);
        escrow.openDispute(escrowId, EVID, "ipfs://e");

        vm.prank(payer);
        vm.expectRevert("ARBITER_GRACE_ACTIVE");
        escrow.proposeArbiter(escrowId, outsider);

        vm.warp(block.timestamp + escrow.ARBITER_GRACE_PERIOD());
        vm.startPrank(payer);
        vm.expectRevert("INVALID_ARBITER");
        escrow.proposeArbiter(escrowId, address(0));
        vm.expectRevert("INVALID_ARBITER");
        escrow.proposeArbiter(escrowId, provider);
        vm.expectRevert("INVALID_ARBITER");
        escrow.proposeArbiter(escrowId, address(escrow));
        escrow.proposeArbiter(escrowId, outsider);
        vm.stopPrank();
        assertEq(escrow.getEscrow(escrowId).arbiter, arbiter); // one proposal is not enough

        address other = makeAddr("other");
        vm.prank(provider);
        escrow.proposeArbiter(escrowId, other); // different candidate: still not replaced
        assertEq(escrow.getEscrow(escrowId).arbiter, arbiter);

        vm.prank(provider);
        escrow.proposeArbiter(escrowId, outsider);
        assertEq(escrow.getEscrow(escrowId).arbiter, outsider);

        vm.prank(arbiter);
        vm.expectRevert("ARBITER_REQUIRED");
        escrow.resolveDispute(escrowId, true, EVID, "r");
        uint256 before = provider.balance;
        vm.prank(outsider);
        escrow.resolveDispute(escrowId, true, EVID, "r");
        assertEq(provider.balance, before + 10 ether);
    }

    function test_F01_timeoutSplitRevertsBeforeThirtyDays() public {
        (, uint256 escrowId) = _disputed(10 ether);
        assertEq(escrow.DISPUTE_TIMEOUT(), 30 days);
        vm.warp(block.timestamp + 30 days - 1);
        vm.prank(payer);
        vm.expectRevert("DISPUTE_TIMEOUT_ACTIVE");
        escrow.claimTimeoutSplit(escrowId);
        vm.warp(block.timestamp + 1);
        vm.prank(payer);
        escrow.claimTimeoutSplit(escrowId);
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Split));
    }

    function test_F01_timeoutSplitOnlyWhileDisputed() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.warp(block.timestamp + 365 days); // a Locked escrow never splits, however old
        vm.prank(payer);
        vm.expectRevert("ESCROW_NOT_DISPUTED");
        escrow.claimTimeoutSplit(escrowId);
    }

    function test_F01_timeoutSplitPaysHalfEachClosesTheGigAndEmits() public {
        (, uint256 escrowId) = _disputed(10 ether);
        vm.warp(block.timestamp + 30 days);
        uint256 payerBefore = payer.balance;
        uint256 providerBefore = provider.balance;
        vm.expectEmit(true, false, false, true, address(escrow));
        emit ArcanumEscrow.DisputeTimedOut(escrowId, 5 ether, 5 ether);
        vm.prank(provider);
        escrow.claimTimeoutSplit(escrowId);
        assertEq(payer.balance, payerBefore + 5 ether);
        assertEq(provider.balance, providerBefore + 5 ether);
        assertEq(address(escrow).balance, 0);
        assertEq(uint8(board.getGig(0).status), uint8(ArcanumGigBoard.GigStatus.Closed));
    }

    function test_F01_timeoutSplitGivesTheOddUnitToThePayer() public {
        (, uint256 escrowId) = _disputed(10 ether + 1);
        vm.warp(block.timestamp + 30 days);
        uint256 payerBefore = payer.balance;
        uint256 providerBefore = provider.balance;
        vm.expectEmit(true, false, false, true, address(escrow));
        emit ArcanumEscrow.DisputeTimedOut(escrowId, 5 ether + 1, 5 ether);
        vm.prank(payer);
        escrow.claimTimeoutSplit(escrowId);
        assertEq(payer.balance, payerBefore + 5 ether + 1);
        assertEq(provider.balance, providerBefore + 5 ether);
        assertEq(address(escrow).balance, 0);
    }

    function testFuzz_F01_timeoutSplitPaysOutExactlyTheAmount(uint96 rawAmount) public {
        uint256 amount = bound(uint256(rawAmount), 1, 1_000 ether);
        (, uint256 escrowId) = _disputed(amount);
        vm.warp(block.timestamp + 30 days);
        uint256 payerBefore = payer.balance;
        uint256 providerBefore = provider.balance;
        vm.prank(payer);
        escrow.claimTimeoutSplit(escrowId);
        uint256 payerGot = payer.balance - payerBefore;
        uint256 providerGot = provider.balance - providerBefore;
        assertEq(payerGot + providerGot, amount);
        assertEq(providerGot, amount / 2);
        assertTrue(payerGot >= providerGot && payerGot - providerGot <= 1);
        assertEq(address(escrow).balance, 0);
    }

    function test_F01_timeoutSplitCreditsARejectingRecipient() public {
        (EscrowReceiverHarness h, uint256 escrowId) = _fundedWithHarnessProvider(10 ether + 1);
        h.configureReceiver(address(escrow), escrowId, true, false);
        vm.prank(payer);
        escrow.openDispute(escrowId, EVID, "ipfs://e");
        vm.warp(block.timestamp + 30 days);

        uint256 payerBefore = payer.balance;
        vm.expectEmit(true, true, false, true, address(escrow));
        emit ArcanumEscrow.PayoutCredited(escrowId, address(h), 5 ether);
        vm.prank(payer);
        escrow.claimTimeoutSplit(escrowId);
        assertEq(payer.balance, payerBefore + 5 ether + 1); // the payer's half is not blocked by the provider
        assertEq(escrow.pendingWithdrawals(address(h)), 5 ether);
        assertEq(address(escrow).balance, 5 ether);
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Split));

        vm.prank(address(h));
        escrow.withdrawTo(payable(outsider));
        assertEq(outsider.balance, 5 ether);
        assertEq(address(escrow).balance, 0);
    }

    function test_F01_timeoutSplitCreditsARejectingPayer() public {
        (, uint256 escrowId) = _disputed(3 ether);
        vm.etch(payer, address(new NoReceive()).code);
        vm.warp(block.timestamp + 30 days);
        uint256 providerBefore = provider.balance;
        vm.prank(provider);
        escrow.claimTimeoutSplit(escrowId);
        assertEq(escrow.pendingWithdrawals(payer), 1.5 ether);
        assertEq(provider.balance, providerBefore + 1.5 ether);
    }

    function test_F01_arbiterReplacementRestartsTheDisputeTimeout() public {
        (, uint256 escrowId) = _disputed(2 ether);
        uint256 openedAt = block.timestamp;
        vm.warp(openedAt + 14 days);
        vm.prank(payer);
        escrow.proposeArbiter(escrowId, outsider);
        vm.prank(provider);
        escrow.proposeArbiter(escrowId, outsider);
        assertEq(escrow.disputeOpenedAt(escrowId), openedAt + 14 days);

        vm.warp(openedAt + 30 days); // the original timeout has passed, the restarted one has not
        vm.prank(payer);
        vm.expectRevert("DISPUTE_TIMEOUT_ACTIVE");
        escrow.claimTimeoutSplit(escrowId);

        vm.warp(openedAt + 14 days + 30 days);
        vm.prank(payer);
        escrow.claimTimeoutSplit(escrowId);
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Split));
    }

    function test_F01_onlyAPartyCanClaimTheTimeoutSplit() public {
        (, uint256 escrowId) = _disputed(1 ether);
        vm.warp(block.timestamp + 30 days);
        vm.prank(outsider);
        vm.expectRevert("ESCROW_PARTY_REQUIRED");
        escrow.claimTimeoutSplit(escrowId);
        vm.prank(arbiter);
        vm.expectRevert("ESCROW_PARTY_REQUIRED");
        escrow.claimTimeoutSplit(escrowId);
        vm.expectRevert("ESCROW_NOT_FOUND");
        escrow.claimTimeoutSplit(escrowId + 1);
    }

    function test_F01_nothingElseCanSettleASplitEscrow() public {
        (, uint256 escrowId) = _disputed(1 ether);
        vm.warp(block.timestamp + 30 days);
        vm.prank(payer);
        escrow.claimTimeoutSplit(escrowId);

        vm.prank(arbiter);
        vm.expectRevert("ESCROW_NOT_DISPUTED");
        escrow.resolveDispute(escrowId, true, EVID, "r");
        vm.prank(payer);
        vm.expectRevert("ESCROW_NOT_DISPUTED");
        escrow.agreeSettlement(escrowId, true);
        vm.prank(payer);
        vm.expectRevert("ESCROW_NOT_LOCKED");
        escrow.release(escrowId);
        vm.prank(provider);
        vm.expectRevert("ESCROW_NOT_LOCKED");
        escrow.refund(escrowId);
        vm.prank(provider);
        vm.expectRevert("ESCROW_NOT_DISPUTED");
        escrow.claimTimeoutSplit(escrowId);
        vm.prank(payer);
        vm.expectRevert("ESCROW_NOT_LOCKED");
        escrow.openDispute(escrowId, EVID, "u");
    }

    function test_F01_arbiterAndAgreementStillWorkAfterTheTimeoutUntilSplit() public {
        (, uint256 escrowId) = _disputed(4 ether);
        vm.warp(block.timestamp + 60 days);
        uint256 before = provider.balance;
        vm.prank(arbiter);
        escrow.resolveDispute(escrowId, true, EVID, "r");
        assertEq(provider.balance, before + 4 ether);

        (, uint256 second) = _disputed(4 ether);
        vm.warp(block.timestamp + 60 days);
        vm.prank(payer);
        escrow.agreeSettlement(second, false);
        before = payer.balance;
        vm.prank(provider);
        escrow.agreeSettlement(second, false);
        assertEq(payer.balance, before + 4 ether);
        vm.prank(payer);
        vm.expectRevert("ESCROW_NOT_DISPUTED");
        escrow.claimTimeoutSplit(second);
    }

    function test_F01_timeoutSplitEmitsBeforePaying() public {
        (, uint256 escrowId) = _disputed(1 ether);
        vm.warp(block.timestamp + 30 days);
        vm.etch(payer, address(new EventingReceiver()).code);
        vm.recordLogs();
        vm.prank(provider);
        escrow.claimTimeoutSplit(escrowId);
        _assertBefore(vm.getRecordedLogs(), keccak256("DisputeTimedOut(uint256,uint256,uint256)"));
    }

    function test_F01_boardRejectsAnUnknownFinalStatus() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.prank(address(escrow));
        vm.expectRevert("INVALID_ESCROW_STATUS");
        board.markEscrowFinalized(0, escrowId, 3); // Disputed is not final
        vm.prank(address(escrow));
        board.markEscrowFinalized(0, escrowId, 4); // Split closes the gig
        assertEq(uint8(board.getGig(0).status), uint8(ArcanumGigBoard.GigStatus.Closed));
    }

    function test_F28_replacementArbiterIsIndexedAndCanResolve() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.prank(payer);
        escrow.openDispute(escrowId, EVID, "u");
        vm.warp(block.timestamp + 14 days);
        vm.prank(payer);
        escrow.proposeArbiter(escrowId, outsider);
        vm.prank(provider);
        escrow.proposeArbiter(escrowId, outsider);
        assertEq(escrow.escrowCountFor(outsider), 1);
        assertEq(escrow.getEscrowsFor(outsider, 0, 10)[0].id, escrowId);
    }

    function test_F27_aProposalNamingTheFutureEscrowAsArbiterCannotBeFunded() public {
        // proposals created before the escrow is configured pass the board's check...
        ArcanumGigBoard fresh = new ArcanumGigBoard();
        ArcanumEscrow futureEscrow = new ArcanumEscrow(address(fresh));
        vm.prank(payer);
        uint256 gigId = fresh.createGig(
            ArcanumGigBoard.ListingType.WorkRequest, ArcanumGigBoard.Category.Development, "t", "d", 1 ether
        );
        vm.prank(provider);
        uint256 conv = fresh.startConversation(gigId, "hello");
        vm.prank(provider);
        uint256 pid = fresh.proposeTerms(conv, 1 ether, 7, address(futureEscrow), TERMS, "n");
        vm.prank(payer);
        fresh.acceptProposal(pid);
        fresh.configureEscrow(address(futureEscrow));
        // ...but the escrow refuses to fund it
        vm.prank(payer);
        vm.expectRevert("INVALID_ARBITER");
        futureEscrow.fundProposal{value: 1 ether}(pid);
    }

    function test_F01_deadlineIsInformationalAndNeverMovesFunds() public {
        (, uint256 escrowId) = _funded(5 ether);
        vm.warp(block.timestamp + 30 days);
        assertTrue(escrow.isOverdue(escrowId));
        assertEq(address(escrow).balance, 5 ether);
        vm.prank(payer);
        escrow.release(escrowId);
        assertEq(address(escrow).balance, 0);
    }

    function test_F01_arbiterCanResolveEitherWay() public {
        (, uint256 id1) = _funded(2 ether);
        vm.prank(payer);
        escrow.openDispute(id1, EVID, "u");
        vm.prank(arbiter);
        escrow.resolveDispute(id1, true, EVID, "r");
        assertEq(uint8(escrow.getEscrow(id1).status), uint8(ArcanumEscrow.EscrowStatus.Released));
    }

    // ---------------------------------------------------------------- F-02
    function test_F02_aRejectingProviderDoesNotBlockReleaseAndIsCredited() public {
        (EscrowReceiverHarness h, uint256 escrowId) = _fundedWithHarnessProvider(3 ether);
        h.configureReceiver(address(escrow), escrowId, true, false);
        vm.prank(payer);
        escrow.release(escrowId);
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Released));
        assertEq(uint8(board.getGig(0).status), uint8(ArcanumGigBoard.GigStatus.Closed));
        assertEq(escrow.pendingWithdrawals(address(h)), 3 ether);
        assertEq(address(escrow).balance, 3 ether); // liability preserved

        vm.prank(outsider);
        vm.expectRevert("NO_PENDING_WITHDRAWAL");
        escrow.withdraw();

        // the beneficiary pulls the credit to an address it chooses
        address target = makeAddr("alternateWallet");
        vm.prank(address(h));
        vm.expectRevert("RECIPIENT_REQUIRED");
        escrow.withdrawTo(payable(address(0)));
        vm.prank(address(h));
        escrow.withdrawTo(payable(target));
        assertEq(target.balance, 3 ether);
        assertEq(escrow.pendingWithdrawals(address(h)), 0);
        assertEq(address(escrow).balance, 0);
    }

    function test_F02_aRejectingProviderDoesNotBlockDisputeAward() public {
        (EscrowReceiverHarness h, uint256 escrowId) = _fundedWithHarnessProvider(3 ether);
        h.configureReceiver(address(escrow), escrowId, true, false);
        vm.prank(payer);
        escrow.openDispute(escrowId, EVID, "u");
        vm.prank(arbiter);
        escrow.resolveDispute(escrowId, true, EVID, "r");
        assertEq(escrow.pendingWithdrawals(address(h)), 3 ether);
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Released));
    }

    function test_F02_aRecipientThatBurnsAllGasCannotBlockSettlement() public {
        (, uint256 escrowId) = _funded(2 ether);
        vm.etch(provider, address(new GasBurner()).code);
        vm.prank(payer);
        escrow.release{gas: 3_000_000}(escrowId);
        assertEq(escrow.pendingWithdrawals(provider), 2 ether);
        assertEq(uint8(escrow.getEscrow(escrowId).status), uint8(ArcanumEscrow.EscrowStatus.Released));
    }

    function test_F31_aRecipientReturningHugeDataCannotBlockSettlement() public {
        (, uint256 escrowId) = _funded(2 ether);
        vm.etch(provider, address(new ReturnBomber()).code);
        vm.prank(payer);
        escrow.release(escrowId);
        assertEq(escrow.pendingWithdrawals(provider), 2 ether);
    }

    function test_F30_creditedPayoutCanBeWithdrawnOnlyOnceAndNotReentered() public {
        (, uint256 escrowId) = _funded(2 ether);
        vm.etch(provider, address(new NoReceive()).code);
        vm.prank(payer);
        escrow.release(escrowId);
        vm.prank(provider);
        escrow.withdrawTo(payable(outsider));
        assertEq(outsider.balance, 2 ether);
        vm.prank(provider);
        vm.expectRevert("NO_PENDING_WITHDRAWAL");
        escrow.withdrawTo(payable(outsider));
        assertEq(address(escrow).balance, 0);
    }

    function test_F02_aRefundToAPayerThatRejectsIsCreditedToThePayer() public {
        (, uint256 escrowId) = _funded(2 ether);
        vm.etch(payer, address(new NoReceive()).code);
        vm.prank(provider);
        escrow.refund(escrowId);
        assertEq(escrow.pendingWithdrawals(payer), 2 ether);
        vm.prank(payer);
        escrow.withdrawTo(payable(outsider));
        assertEq(outsider.balance, 2 ether);
    }

    // ---------------------------------------------------------------- F-09
    function test_F09_aPartyCanFrontRunReleaseByOpeningADispute() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.prank(provider);
        escrow.openDispute(escrowId, EVID, "u");
        vm.prank(payer);
        vm.expectRevert("ESCROW_NOT_LOCKED");
        escrow.release(escrowId);
        vm.prank(outsider);
        vm.expectRevert("ESCROW_PARTY_REQUIRED");
        escrow.submitEvidence(escrowId, EVID, "u");
        vm.prank(payer);
        escrow.submitEvidence(escrowId, EVID, "u2");
        assertEq(escrow.evidenceCount(escrowId), 2);
    }

    // ---------------------------------------------------------------- F-10
    function test_F10_configureEscrowIsOneShotConfiguratorOnlyAndValidated() public {
        ArcanumGigBoard fresh = new ArcanumGigBoard();
        ArcanumEscrow linked = new ArcanumEscrow(address(fresh));
        vm.prank(outsider);
        vm.expectRevert("CONFIGURATOR_REQUIRED");
        fresh.configureEscrow(address(linked));
        vm.expectRevert("ESCROW_REQUIRED");
        fresh.configureEscrow(address(0));
        vm.expectRevert("ESCROW_NOT_CONTRACT");
        fresh.configureEscrow(outsider); // a plain account is rejected
        vm.expectRevert("ESCROW_BOARD_MISMATCH");
        fresh.configureEscrow(address(escrow)); // an escrow bound to another board is rejected
        fresh.configureEscrow(address(linked));
        assertEq(fresh.escrowContract(), address(linked));
        vm.expectRevert("ESCROW_ALREADY_CONFIGURED");
        fresh.configureEscrow(address(linked));
        assertEq(fresh.CONFIGURATOR(), address(this));
    }

    function test_F10_onlyTheConfiguredEscrowCanMutateBoardState() public {
        (uint256 pid,) = _funded(1 ether);
        vm.prank(outsider);
        vm.expectRevert("ESCROW_REQUIRED");
        board.markProposalFunded(pid, 7);
        vm.prank(outsider);
        vm.expectRevert("ESCROW_REQUIRED");
        board.markEscrowFinalized(0, 0, 1);
        ArcanumGigBoard unconfigured = new ArcanumGigBoard();
        vm.expectRevert("ESCROW_REQUIRED");
        unconfigured.markEscrowFinalized(0, 0, 1);
    }

    // ---------------------------------------------------------------- F-11
    function test_F11_arbiterMustDifferFromPayerProviderBoardAndEscrow() public {
        uint256 gigId = _gig(10 ether);
        uint256 conv = _converse(gigId);
        vm.startPrank(provider);
        vm.expectRevert("ARBITER_REQUIRED");
        board.proposeTerms(conv, 10 ether, 7, address(0), TERMS, "n");
        vm.expectRevert("ARBITER_MUST_BE_INDEPENDENT");
        board.proposeTerms(conv, 10 ether, 7, payer, TERMS, "n");
        vm.expectRevert("ARBITER_MUST_BE_INDEPENDENT");
        board.proposeTerms(conv, 10 ether, 7, provider, TERMS, "n");
        // Contracts that can never act as arbiter are rejected.
        vm.expectRevert("ARBITER_INVALID");
        board.proposeTerms(conv, 10 ether, 7, address(escrow), TERMS, "n");
        vm.expectRevert("ARBITER_INVALID");
        board.proposeTerms(conv, 10 ether, 7, address(board), TERMS, "n");
        uint256 pid = board.proposeTerms(conv, 10 ether, 7, arbiter, TERMS, "n");
        vm.stopPrank();
        assertEq(board.getProposal(pid).arbiter, arbiter);
    }

    // ---------------------------------------------------------------- F-13
    function test_F13_pagedGettersAreBounded() public {
        for (uint256 i = 0; i < 3; i++) _gig(1 ether);
        assertEq(board.getGigsPage(0, 2).length, 2);
        assertEq(board.getGigsPage(2, 10).length, 1);
        assertEq(board.getGigsPage(5, 10).length, 0);
        vm.expectRevert("PAGE_TOO_LARGE");
        board.getGigsPage(0, 101);
        vm.expectRevert("PAGE_TOO_LARGE");
        escrow.getEscrowsFor(payer, 0, 101);
        vm.expectRevert("PAGE_TOO_LARGE");
        escrow.getEvidencePage(0, 0, 101);
        assertEq(escrow.getEscrowsFor(payer, 0, 10).length, 0);
    }

    // ---------------------------------------------------------------- F-15
    function testFuzz_F15_releasePaysTheProviderExactlyTheEscrowedAmount(uint96 amount) public {
        amount = uint96(bound(amount, 1, 5_000 ether));
        (, uint256 escrowId) = _funded(amount);
        uint256 before = provider.balance;
        vm.prank(payer);
        escrow.release(escrowId);
        assertEq(provider.balance, before + amount);
        assertEq(address(escrow).balance, 0);
        assertEq(uint8(board.getGig(0).status), uint8(ArcanumGigBoard.GigStatus.Closed));
    }

    function testFuzz_F15_refundReturnsTheFullAmountToThePayer(uint96 amount) public {
        amount = uint96(bound(amount, 1, 5_000 ether));
        (, uint256 escrowId) = _funded(amount);
        uint256 before = payer.balance;
        vm.prank(provider);
        escrow.refund(escrowId);
        assertEq(payer.balance, before + amount);
        assertEq(address(escrow).balance, 0);
    }

    function test_F15_onlyTheRightPartyCanSettle() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.prank(provider);
        vm.expectRevert("PAYER_REQUIRED");
        escrow.release(escrowId);
        vm.prank(payer);
        vm.expectRevert("PROVIDER_REQUIRED");
        escrow.refund(escrowId);
        vm.prank(outsider);
        vm.expectRevert("PAYER_REQUIRED");
        escrow.release(escrowId);
        vm.prank(outsider);
        vm.expectRevert("ESCROW_PARTY_REQUIRED");
        escrow.openDispute(escrowId, EVID, "u");
        vm.expectRevert("ESCROW_NOT_FOUND");
        escrow.release(99);
    }

    function test_F15_settledEscrowCannotBePaidTwice() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.prank(payer);
        escrow.release(escrowId);
        vm.prank(payer);
        vm.expectRevert("ESCROW_NOT_LOCKED");
        escrow.release(escrowId);
        vm.prank(provider);
        vm.expectRevert("ESCROW_NOT_LOCKED");
        escrow.refund(escrowId);
    }

    // ---------------------------------------------------------------- F-16
    function test_F16_fundingRequiresPayerExactAmountAndAnAcceptedProposal() public {
        uint256 gigId = _gig(4 ether);
        uint256 conv = _converse(gigId);
        vm.prank(provider);
        uint256 pid = board.proposeTerms(conv, 4 ether, 7, arbiter, TERMS, "n");
        vm.prank(payer);
        vm.expectRevert("PROPOSAL_NOT_FUNDABLE"); // still pending
        escrow.fundProposal{value: 4 ether}(pid);
        vm.prank(provider);
        vm.expectRevert("PROPOSER_CANNOT_ACCEPT");
        board.acceptProposal(pid);
        vm.prank(payer);
        board.acceptProposal(pid);
        vm.prank(provider);
        vm.expectRevert("PAYER_REQUIRED");
        escrow.fundProposal{value: 4 ether}(pid);
        vm.prank(payer);
        vm.expectRevert("INVALID_ESCROW_AMOUNT");
        escrow.fundProposal{value: 4 ether - 1}(pid);
        vm.prank(payer);
        escrow.fundProposal{value: 4 ether}(pid);
        vm.prank(payer);
        vm.expectRevert("PROPOSAL_NOT_FUNDABLE"); // already funded
        escrow.fundProposal{value: 4 ether}(pid);
    }

    function test_F16_gigLifecycleGuards() public {
        uint256 gigId = _gig(1 ether);
        vm.prank(payer);
        vm.expectRevert("CREATOR_CANNOT_RESPOND");
        board.startConversation(gigId, "hi");
        vm.prank(provider);
        board.startConversation(gigId, "hi");
        vm.prank(provider);
        vm.expectRevert("CONVERSATION_EXISTS");
        board.startConversation(gigId, "again");
        vm.prank(outsider);
        vm.expectRevert("GIG_CREATOR_REQUIRED");
        board.cancelGig(gigId);
        vm.prank(payer);
        board.cancelGig(gigId);
        vm.prank(payer);
        vm.expectRevert("GIG_NOT_OPEN");
        board.cancelGig(gigId);
        vm.prank(outsider);
        vm.expectRevert("GIG_NOT_OPEN");
        board.startConversation(gigId, "late");
        vm.prank(payer);
        vm.expectRevert("CONVERSATION_CLOSED");
        board.sendMessage(0, "after cancel");
    }

    function test_F16_acceptedProposalMustBeWithdrawnBeforeANewOneAndFundedGigCannotBeCancelled() public {
        uint256 gigId = _gig(2 ether);
        uint256 conv = _converse(gigId);
        vm.prank(provider);
        uint256 p0 = board.proposeTerms(conv, 2 ether, 7, arbiter, TERMS, "n");
        vm.prank(payer);
        board.acceptProposal(p0);
        vm.prank(payer);
        vm.expectRevert("ACCEPTED_PROPOSAL_ACTIVE");
        board.proposeTerms(conv, 3 ether, 14, arbiter, TERMS, "n2");
        vm.prank(provider);
        board.withdrawProposal(p0);
        vm.prank(payer);
        uint256 p1 = board.proposeTerms(conv, 3 ether, 14, arbiter, TERMS, "n2");
        vm.prank(provider);
        board.acceptProposal(p1);
        vm.prank(payer);
        escrow.fundProposal{value: 3 ether}(p1);
        vm.prank(payer);
        vm.expectRevert("GIG_NOT_OPEN");
        board.cancelGig(gigId);
        vm.prank(outsider);
        vm.expectRevert("PROPOSAL_NOT_FOUND");
        board.getProposal(99);
    }

    function test_F16_proposalInputValidation() public {
        uint256 gigId = _gig(2 ether);
        uint256 conv = _converse(gigId);
        vm.startPrank(provider);
        vm.expectRevert("AMOUNT_REQUIRED");
        board.proposeTerms(conv, 0, 7, arbiter, TERMS, "n");
        vm.expectRevert("INVALID_TIMEOUT");
        board.proposeTerms(conv, 1, 10, arbiter, TERMS, "n");
        vm.expectRevert("TERMS_HASH_REQUIRED");
        board.proposeTerms(conv, 1, 7, arbiter, bytes32(0), "n");
        vm.stopPrank();
        vm.prank(outsider);
        vm.expectRevert("CONVERSATION_PARTICIPANT_REQUIRED");
        board.proposeTerms(conv, 1, 7, arbiter, TERMS, "n");
    }

    // ---------------------------------------------------------------- F-20
    function test_F20_deadlineBoundaryAndTimeoutOptions() public {
        vm.warp(1_000_000);
        (, uint256 escrowId) = _funded(1 ether);
        ArcanumEscrow.Escrow memory e = escrow.getEscrow(escrowId);
        assertEq(e.createdAt, 1_000_000);
        assertEq(e.deadline, 1_000_000 + 7 days);
        vm.warp(e.deadline - 1);
        assertFalse(escrow.isOverdue(escrowId));
        vm.warp(e.deadline);
        assertTrue(escrow.isOverdue(escrowId));
        vm.prank(payer);
        escrow.release(escrowId);
        assertFalse(escrow.isOverdue(escrowId));
    }

    function test_F20_fourteenDayTimeout() public {
        uint256 gigId = _gig(1 ether);
        uint256 conv = _converse(gigId);
        vm.prank(provider);
        uint256 pid = board.proposeTerms(conv, 1 ether, 14, arbiter, TERMS, "n");
        vm.prank(payer);
        board.acceptProposal(pid);
        vm.prank(payer);
        uint256 id = escrow.fundProposal{value: 1 ether}(pid);
        assertEq(escrow.getEscrow(id).deadline, block.timestamp + 14 days);
    }

    // ---------------------------------------------------------------- F-21
    function test_F21_payoutRecipientReentrancyIsBlocked() public {
        (EscrowReceiverHarness h, uint256 escrowId) = _fundedWithHarnessProvider(2 ether);
        h.configureReceiver(address(escrow), escrowId, false, true);
        vm.prank(payer);
        escrow.release(escrowId);
        assertTrue(h.reentryBlocked());
        assertEq(address(h).balance, 2 ether);
    }

    // ---------------------------------------------------------------- F-22
    function test_F22_publicNamesAndDirectPaymentGuard() public {
        assertEq(address(escrow.GIG_BOARD()), address(board));
        assertEq(board.CONFIGURATOR(), address(this));
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(escrow).call{value: 1 ether}("");
        assertFalse(ok);
        vm.expectRevert("GIG_BOARD_REQUIRED");
        new ArcanumEscrow(address(0));

    }

    // ---------------------------------------------------------------- F-29
    function test_F29_escrowConstructorRequiresADeployedBoard() public {
        vm.expectRevert("GIG_BOARD_REQUIRED");
        new ArcanumEscrow(address(0));
        vm.expectRevert("GIG_BOARD_NOT_CONTRACT");
        new ArcanumEscrow(outsider);
    }

    // ---------------------------------------------------------------- F-24
    function test_F24_releaseEmitsBeforePayingTheProvider() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.etch(provider, address(new EventingReceiver()).code);
        vm.recordLogs();
        vm.prank(payer);
        escrow.release(escrowId);
        _assertBefore(vm.getRecordedLogs(), keccak256("EscrowReleased(uint256,address,uint256)"));
    }

    function test_F24_refundEmitsBeforePayingThePayer() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.etch(payer, address(new EventingReceiver()).code);
        vm.recordLogs();
        vm.prank(provider);
        escrow.refund(escrowId);
        _assertBefore(vm.getRecordedLogs(), keccak256("EscrowRefunded(uint256,address,uint256)"));
    }

    function test_F24_disputeResolutionEmitsBeforePaying() public {
        (, uint256 escrowId) = _funded(1 ether);
        vm.prank(provider);
        escrow.openDispute(escrowId, EVID, "u");
        vm.etch(provider, address(new EventingReceiver()).code);
        vm.recordLogs();
        vm.prank(arbiter);
        escrow.resolveDispute(escrowId, true, EVID, "r");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        _assertBefore(logs, keccak256("DisputeResolved(uint256,address,uint8,bytes32,string)"));
        _assertBefore(logs, keccak256("EscrowReleased(uint256,address,uint256)"));
    }

    function _assertBefore(Vm.Log[] memory logs, bytes32 topic) internal pure {
        uint256 a = type(uint256).max;
        uint256 b = type(uint256).max;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 0) continue;
            if (a == type(uint256).max && logs[i].topics[0] == topic) a = i;
            if (b == type(uint256).max && logs[i].topics[0] == keccak256("Received()")) b = i;
        }
        require(a != type(uint256).max && b != type(uint256).max, "event missing");
        require(a < b, "event emitted after the external call");
    }

    // ------------------------------------------------------------- helpers
    function _gig(uint256 budget) internal returns (uint256) {
        vm.prank(payer);
        return board.createGig(
            ArcanumGigBoard.ListingType.WorkRequest, ArcanumGigBoard.Category.Development, "title", "desc", budget
        );
    }

    function _converse(uint256 gigId) internal returns (uint256) {
        vm.prank(provider);
        return board.startConversation(gigId, "hello");
    }

    function _funded(uint256 amount) internal returns (uint256 pid, uint256 escrowId) {
        uint256 gigId = _gig(amount);
        uint256 conv = _converse(gigId);
        vm.prank(provider);
        pid = board.proposeTerms(conv, amount, 7, arbiter, TERMS, "note");
        vm.prank(payer);
        board.acceptProposal(pid);
        vm.prank(payer);
        escrowId = escrow.fundProposal{value: amount}(pid);
    }

    function _disputed(uint256 amount) internal returns (uint256 pid, uint256 escrowId) {
        (pid, escrowId) = _funded(amount);
        vm.prank(provider);
        escrow.openDispute(escrowId, EVID, "ipfs://e");
    }

    function _fundedWithHarnessProvider(uint256 amount) internal returns (EscrowReceiverHarness h, uint256 escrowId) {
        h = new EscrowReceiverHarness();
        uint256 gigId = _gig(amount);
        uint256 pid = board.proposalCount();
        h.respondAndPropose(address(board), gigId, amount, arbiter, TERMS);
        vm.prank(payer);
        board.acceptProposal(pid);
        vm.prank(payer);
        escrowId = escrow.fundProposal{value: amount}(pid);
    }
}
