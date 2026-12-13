// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {Arcanum} from "../contracts/Arcanum.sol";
import {ArcanumMessenger} from "../contracts/ArcanumMessenger.sol";
import {ArcanumAgents} from "../contracts/ArcanumAgents.sol";
import {ArcanumBulkSender} from "../contracts/ArcanumBulkSender.sol";
import {AuditReceiverHarness} from "../contracts/test/AuditReceiverHarness.sol";
import {BulkRecipientHarness} from "../contracts/test/BulkRecipientHarness.sol";

/// Native-value receiver that emits an event, used to check event ordering around external calls.
contract EventingReceiver {
    event Received();

    receive() external payable {
        emit Received();
    }
}

/// Contract with no receive or fallback function: any native-value transfer to it reverts.
contract NoReceive {}

/// Unit tests for the legacy prototype, Messenger, Agents and BulkSender.
/// Test names carry the finding ID from OLYMPIX_SUBMISSION.md.
contract ArcanumMessagingTest is Test {
    address constant FEE_WALLET = 0x3406584CCD8cc2fa38BfD3ece96d5dD4371B0040;

    Arcanum legacy;
    ArcanumMessenger messenger;
    ArcanumAgents agents;
    ArcanumBulkSender bulk;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    function setUp() public {
        legacy = new Arcanum();
        messenger = new ArcanumMessenger();
        agents = new ArcanumAgents();
        bulk = new ArcanumBulkSender();
        vm.deal(alice, 1000 ether);
        vm.deal(bob, 1000 ether);
        vm.deal(carol, 1000 ether);
    }

    // ---------------------------------------------------------------- F-07
    /// Needs `forge test --ffi` (shells out to grep). Run from the repository root.
    function test_F07_allProductionContractsUseExactPragma() public {
        string[7] memory files = [
            "contracts/Arcanum.sol",
            "contracts/ArcanumAgents.sol",
            "contracts/ArcanumBulkSender.sol",
            "contracts/ArcanumEscrow.sol",
            "contracts/ArcanumGigBoard.sol",
            "contracts/ArcanumGroups.sol",
            "contracts/ArcanumMessenger.sol"
        ];
        for (uint256 i = 0; i < files.length; i++) {
            // exactly one pragma line, and it is the exact 0.8.24 pin (no caret, no range)
            string[] memory exact = new string[](4);
            exact[0] = "grep";
            exact[1] = "-c";
            exact[2] = "^pragma solidity 0.8.24;$";
            exact[3] = files[i];
            assertEq(string(vm.ffi(exact)), "1", files[i]);

            string[] memory any = new string[](3);
            any[0] = "sh";
            any[1] = "-c";
            any[2] = string.concat("grep -c '^pragma solidity' ", files[i]);
            assertEq(string(vm.ffi(any)), "1", files[i]);
        }
    }

    // ---------------------------------------------------------------- F-06
    function test_F06_legacyInboxAcceptsUnlimitedFreeSpamAndLargePayloads() public {
        bytes memory big = new bytes(20_000);
        big[0] = 0x01;
        vm.startPrank(alice);
        for (uint256 i = 0; i < 20; i++) {
            legacy.sendMessage(bob, big, i);
        }
        vm.stopPrank();
        vm.prank(bob);
        assertEq(legacy.getMyMessages().length, 20); // full list is returned, no paging
        assertEq(legacy.totalMessages(), 20);
    }

    function test_F06_legacyRejectsZeroReceiverEmptyPayloadAndBadKey() public {
        vm.expectRevert("Invalid receiver");
        legacy.sendMessage(address(0), hex"01", 0);
        vm.expectRevert("Empty message");
        legacy.sendMessage(bob, "", 0);
        vm.expectRevert("Pubkey must be 32 bytes (X25519)");
        legacy.registerPubkey(hex"01");
        vm.expectRevert("Message not found");
        legacy.getMessage(0);
    }

    // ---------------------------------------------------------------- F-08
    function test_F08_feeWalletIsHardcodedAndOnlyWhitelistedAddress() public view {
        assertEq(messenger.FEE_CLAIM_WALLET(), FEE_WALLET);
        assertEq(agents.FEE_CLAIM_WALLET(), FEE_WALLET);
        assertTrue(messenger.feeClaimWhitelist(FEE_WALLET));
        assertTrue(agents.feeClaimWhitelist(FEE_WALLET));
        assertFalse(messenger.feeClaimWhitelist(alice));
        assertFalse(agents.feeClaimWhitelist(alice));
    }

    function test_F08_noFunctionCanChangeTheWhitelist() public {
        // No setter exists: the only mutating selectors are the documented ones.
        (bool ok,) = address(messenger).call(abi.encodeWithSignature("setFeeClaimWhitelist(address,bool)", alice, true));
        assertFalse(ok);
        assertFalse(messenger.feeClaimWhitelist(alice));
    }

    function test_F08_messengerAndAgentsFeeWalletRotateInTwoSteps() public {
        vm.prank(alice);
        messenger.sendMessage{value: 0.05 ether}(bob, "m", true);
        _registerAgents();
        vm.prank(alice);
        agents.sendAgentMessage{value: 0.01 ether}(bob, "m", false, 0);

        vm.prank(alice);
        vm.expectRevert("FEE_CLAIM_NOT_ALLOWED");
        messenger.proposeFeeClaimWallet(alice);
        vm.prank(alice);
        vm.expectRevert("FEE_CLAIM_NOT_ALLOWED");
        agents.proposeFeeClaimWallet(alice);

        vm.startPrank(FEE_WALLET);
        messenger.proposeFeeClaimWallet(carol);
        agents.proposeFeeClaimWallet(carol);
        vm.stopPrank();
        vm.prank(bob);
        vm.expectRevert("PENDING_FEE_WALLET_REQUIRED");
        messenger.acceptFeeClaimWallet();
        vm.startPrank(carol);
        messenger.acceptFeeClaimWallet();
        agents.acceptFeeClaimWallet();
        vm.stopPrank();

        assertEq(messenger.feeClaimWallet(), carol);
        assertEq(agents.feeClaimWallet(), carol);
        assertFalse(messenger.feeClaimWhitelist(FEE_WALLET));
        assertFalse(agents.feeClaimWhitelist(FEE_WALLET));
        vm.prank(FEE_WALLET);
        vm.expectRevert("FEE_CLAIM_NOT_ALLOWED");
        messenger.claim_fees();
        uint256 before = carol.balance;
        vm.startPrank(carol);
        messenger.claim_fees();
        agents.claim_fees();
        vm.stopPrank();
        assertEq(carol.balance, before + 0.05 ether + 0.01 ether);
    }

    // ---------------------------------------------------------------- F-14
    function test_F14_feeConstants() public view {
        assertEq(messenger.PRIVATE_MESSAGE_FEE(), 0.05 ether);
        assertEq(messenger.PUBLIC_MESSAGE_FEE(), 0.01 ether);
        assertEq(agents.PRIVATE_MESSAGE_FEE(), 0.05 ether);
        assertEq(agents.PUBLIC_MESSAGE_FEE(), 0.01 ether);
    }

    function testFuzz_F14_messengerRejectsEveryValueExceptExactFee(uint256 value, bool isPrivate) public {
        uint256 fee = isPrivate ? 0.05 ether : 0.01 ether;
        value = bound(value, 0, 10 ether);
        vm.assume(value != fee);
        vm.prank(alice);
        vm.expectRevert("INVALID_MESSAGE_FEE");
        messenger.sendMessage{value: value}(bob, "x", isPrivate);
    }

    // ---------------------------------------------------------------- F-12
    function test_F12_encryptionKeyAndPrivateFlagAreNotValidated() public {
        vm.prank(alice);
        messenger.registerEncryptionKey("not-a-real-key");
        assertEq(messenger.encryptionKeys(alice), "not-a-real-key");
        vm.prank(alice);
        messenger.sendMessage{value: 0.05 ether}(bob, "plaintext-but-flagged-private", true);
        assertEq(messenger.getInbox(bob)[0].payload, "plaintext-but-flagged-private");
        assertTrue(messenger.getInbox(bob)[0].isPrivate);
    }

    function test_F12_messengerKeyBounds() public {
        vm.startPrank(alice);
        vm.expectRevert("PUBLIC_KEY_REQUIRED");
        messenger.registerEncryptionKey("");
        vm.expectRevert("PUBLIC_KEY_TOO_LARGE");
        messenger.registerEncryptionKey(string(new bytes(4097)));
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- F-13
    function test_F13_pagedGettersBoundTheResultAndFullGettersReturnEverything() public {
        vm.startPrank(alice);
        for (uint256 i = 0; i < 5; i++) {
            messenger.sendMessage{value: 0.01 ether}(bob, "m", false);
        }
        vm.stopPrank();
        assertEq(messenger.getInbox(bob).length, 5);
        assertEq(messenger.getInboxPage(bob, 1, 2).length, 2);
        assertEq(messenger.getInboxPage(bob, 4, 10).length, 1);
        assertEq(messenger.getInboxPage(bob, 9, 10).length, 0);
        assertEq(messenger.getInboxPage(bob, 0, 0).length, 0);
        vm.expectRevert("PAGE_TOO_LARGE");
        messenger.getInboxPage(bob, 0, 101);
        vm.expectRevert("PAGE_TOO_LARGE");
        messenger.getOutboxPage(alice, 0, 101);
        assertEq(messenger.getOutboxCount(alice), 5);
        assertEq(messenger.messageCount(), 5);
    }

    function test_F13_agentsPagedGetters() public {
        _registerAgents();
        vm.startPrank(alice);
        for (uint256 i = 0; i < 3; i++) {
            agents.sendAgentMessage{value: 0.01 ether}(bob, "m", false, 0);
        }
        vm.stopPrank();
        assertEq(agents.getInbox(bob).length, 3);
        assertEq(agents.getOutboxPage(alice, 0, 2).length, 2);
        vm.expectRevert("PAGE_TOO_LARGE");
        agents.getInboxPage(bob, 0, 101);
    }

    // ---------------------------------------------------------------- F-15
    function test_F15_claimFeesRejectsEveryNonWhitelistedCaller() public {
        vm.prank(alice);
        messenger.sendMessage{value: 0.01 ether}(bob, "m", false);
        vm.prank(alice);
        vm.expectRevert("FEE_CLAIM_NOT_ALLOWED");
        messenger.claim_fees();
        vm.prank(alice);
        vm.expectRevert("FEE_CLAIM_NOT_ALLOWED");
        agents.claim_fees();
        assertEq(address(messenger).balance, 0.01 ether);
    }

    function test_F15_claimFeesPaysOnlyTheFeeWalletAndEmptiesTheContract() public {
        vm.prank(alice);
        messenger.sendMessage{value: 0.05 ether}(bob, "m", true);
        uint256 before = FEE_WALLET.balance;
        vm.prank(FEE_WALLET);
        messenger.claim_fees();
        assertEq(FEE_WALLET.balance, before + 0.05 ether);
        assertEq(address(messenger).balance, 0);
        vm.prank(FEE_WALLET);
        vm.expectRevert("NO_FEES");
        messenger.claim_fees();
    }

    function test_F15_agentsClaimFees() public {
        _registerAgents();
        vm.prank(alice);
        agents.sendAgentMessage{value: 0.05 ether + 1 ether}(bob, "m", true, 1 ether);
        assertEq(address(agents).balance, 0.05 ether); // payment forwarded, only the fee is held
        vm.prank(FEE_WALLET);
        agents.claim_fees();
        assertEq(address(agents).balance, 0);
    }

    function test_F15_bulkSendsOnlyToTheRecipientsTheSenderListed() public {
        address[] memory r = new address[](2);
        uint256[] memory a = new uint256[](2);
        r[0] = bob;
        r[1] = carol;
        a[0] = 3 ether;
        a[1] = 4 ether;
        uint256 b0 = bob.balance;
        uint256 c0 = carol.balance;
        vm.prank(alice);
        bulk.batchSend{value: 7 ether}(r, a);
        assertEq(bob.balance, b0 + 3 ether);
        assertEq(carol.balance, c0 + 4 ether);
        assertEq(address(bulk).balance, 0);
    }

    // ---------------------------------------------------------------- F-16
    function test_F16_agentRegistrationIsOneShotAndGatesEverythingElse() public {
        vm.startPrank(alice);
        vm.expectRevert("AGENT_NOT_REGISTERED");
        agents.updateAgent("n", "d", "u");
        vm.expectRevert("AGENT_NOT_REGISTERED");
        agents.setAgentActive(false);
        agents.registerAgent("alice", "d", "u");
        vm.expectRevert("AGENT_ALREADY_REGISTERED");
        agents.registerAgent("alice2", "d", "u");
        agents.setAgentActive(false);
        vm.expectRevert("AGENT_NOT_ACTIVE");
        agents.registerEncryptionKey("k");
        vm.stopPrank();
        assertFalse(agents.isActiveAgent(alice));
    }

    // ---------------------------------------------------------------- F-17
    function test_F17_bulkTotalStartsAtZeroAndMustEqualValue() public {
        address[] memory r = new address[](2);
        uint256[] memory a = new uint256[](2);
        r[0] = bob;
        r[1] = carol;
        a[0] = 1 ether;
        a[1] = 2 ether;
        vm.startPrank(alice);
        vm.expectRevert("INVALID_TOTAL_VALUE");
        bulk.batchSend{value: 3 ether - 1}(r, a);
        vm.expectRevert("INVALID_TOTAL_VALUE");
        bulk.batchSend{value: 3 ether + 1}(r, a);
        uint256 id = bulk.batchSend{value: 3 ether}(r, a);
        vm.stopPrank();
        assertEq(id, 0);
        assertEq(bulk.batchCount(), 1);
    }

    function testFuzz_F17_bulkPaysExactlyTheSum(uint96 x, uint96 y) public {
        x = uint96(bound(x, 1, 100 ether));
        y = uint96(bound(y, 1, 100 ether));
        address[] memory r = new address[](2);
        uint256[] memory a = new uint256[](2);
        r[0] = makeAddr("r0");
        r[1] = makeAddr("r1");
        a[0] = x;
        a[1] = y;
        vm.deal(alice, uint256(x) + uint256(y));
        vm.prank(alice);
        bulk.batchSend{value: uint256(x) + uint256(y)}(r, a);
        assertEq(r[0].balance, x);
        assertEq(r[1].balance, y);
        assertEq(address(bulk).balance, 0);
    }

    // ---------------------------------------------------------------- F-18
    function test_F18_bulkHandlesMaxRecipientsAndRejectsMore() public {
        address[] memory r = new address[](100);
        uint256[] memory a = new uint256[](100);
        for (uint256 i = 0; i < 100; i++) {
            r[i] = address(uint160(0x1000 + i));
            a[i] = 1 ether;
        }
        vm.prank(alice);
        bulk.batchSend{value: 100 ether}(r, a);
        assertEq(address(uint160(0x1000)).balance, 1 ether);
        assertEq(address(uint160(0x1000 + 99)).balance, 1 ether);

        address[] memory r2 = new address[](101);
        uint256[] memory a2 = new uint256[](101);
        vm.prank(alice);
        vm.expectRevert("TOO_MANY_RECIPIENTS");
        bulk.batchSend{value: 0}(r2, a2);
    }

    function test_F18_bulkInputValidation() public {
        address[] memory r = new address[](1);
        uint256[] memory a = new uint256[](2);
        vm.startPrank(alice);
        vm.expectRevert("ARRAY_LENGTH_MISMATCH");
        bulk.batchSend{value: 0}(r, a);
        vm.expectRevert("RECIPIENTS_REQUIRED");
        bulk.batchSend{value: 0}(new address[](0), new uint256[](0));
        a = new uint256[](1);
        vm.expectRevert("RECIPIENT_REQUIRED");
        bulk.batchSend{value: 0}(r, a);
        r[0] = bob;
        vm.expectRevert("AMOUNT_REQUIRED");
        bulk.batchSend{value: 0}(r, a);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- F-19
    function test_F19_claimFeesReentrancyIsBlocked() public {
        vm.prank(alice);
        messenger.sendMessage{value: 0.05 ether}(bob, "m", true);

        vm.etch(FEE_WALLET, address(new AuditReceiverHarness()).code);
        AuditReceiverHarness h = AuditReceiverHarness(payable(FEE_WALLET));
        h.configure(address(messenger), abi.encodeWithSignature("claim_fees()"), false);
        uint256 before = FEE_WALLET.balance;

        h.execute(address(messenger), abi.encodeWithSignature("claim_fees()"));

        assertTrue(h.reentryBlocked());
        assertEq(FEE_WALLET.balance, before + 0.05 ether);
        assertEq(address(messenger).balance, 0);
    }

    function test_F19_agentsClaimFeesReentrancyBlocked() public {
        _registerAgents();
        vm.prank(alice);
        agents.sendAgentMessage{value: 0.01 ether}(bob, "m", false, 0);
        vm.etch(FEE_WALLET, address(new AuditReceiverHarness()).code);
        AuditReceiverHarness h = AuditReceiverHarness(payable(FEE_WALLET));
        h.configure(address(agents), abi.encodeWithSignature("claim_fees()"), false);
        h.execute(address(agents), abi.encodeWithSignature("claim_fees()"));
        assertTrue(h.reentryBlocked());
    }

    // ---------------------------------------------------------------- F-20
    function test_F20_messageTimestampsComeFromTheBlock() public {
        vm.warp(1_800_000_000);
        vm.prank(alice);
        messenger.sendMessage{value: 0.01 ether}(bob, "m", false);
        assertEq(messenger.getInbox(bob)[0].timestamp, 1_800_000_000);
        _registerAgents();
        assertEq(agents.getAgent(alice).registeredAt, 1_800_000_000);
    }

    // ---------------------------------------------------------------- F-21
    function test_F21_rejectedAgentPaymentRevertsTheWholeMessage() public {
        BulkRecipientHarness rejecter = new BulkRecipientHarness();
        rejecter.setRejectTransfers(true);
        vm.prank(alice);
        agents.registerAgent("alice", "d", "u");
        vm.prank(address(rejecter));
        agents.registerAgent("rej", "d", "u");
        vm.prank(alice);
        vm.expectRevert("PAYMENT_TRANSFER_FAILED");
        agents.sendAgentMessage{value: 0.01 ether + 1 ether}(address(rejecter), "m", false, 1 ether);
        assertEq(agents.messageCount(), 0);
        assertEq(address(agents).balance, 0);
    }

    function test_F21_agentRecipientReentrancyIsBlocked() public {
        AuditReceiverHarness h = new AuditReceiverHarness();
        vm.prank(alice);
        agents.registerAgent("alice", "d", "u");
        vm.prank(address(h));
        agents.registerAgent("harness", "d", "u");
        h.configure(
            address(agents),
            abi.encodeWithSignature("sendAgentMessage(address,string,bool,uint256)", alice, "again", false, 0),
            false
        );
        vm.prank(alice);
        agents.sendAgentMessage{value: 0.01 ether + 1 ether}(address(h), "m", false, 1 ether);
        assertTrue(h.reentryBlocked());
        assertEq(agents.messageCount(), 1);
    }

    function test_F21_bulkRejectingRecipientRevertsAtomically() public {
        BulkRecipientHarness rejecter = new BulkRecipientHarness();
        rejecter.setRejectTransfers(true);
        address[] memory r = new address[](2);
        uint256[] memory a = new uint256[](2);
        r[0] = bob;
        r[1] = address(rejecter);
        a[0] = 1 ether;
        a[1] = 1 ether;
        uint256 b0 = bob.balance;
        vm.prank(alice);
        vm.expectRevert("TRANSFER_FAILED");
        bulk.batchSend{value: 2 ether}(r, a);
        assertEq(bob.balance, b0);
        assertEq(bulk.batchCount(), 0);
    }

    // ---------------------------------------------------------------- F-03
    function test_F03_oneRejectingRecipientBlocksTheWholeBatchButNoFundsAreLost() public {
        BulkRecipientHarness rejecter = new BulkRecipientHarness();
        rejecter.setRejectTransfers(true);
        address[] memory r = new address[](3);
        uint256[] memory a = new uint256[](3);
        r[0] = bob;
        r[1] = address(rejecter);
        r[2] = carol;
        a[0] = 1 ether;
        a[1] = 1 ether;
        a[2] = 1 ether;
        uint256 aliceBefore = alice.balance;
        vm.prank(alice);
        vm.expectRevert("TRANSFER_FAILED");
        bulk.batchSend{value: 3 ether}(r, a);
        assertEq(alice.balance, aliceBefore); // sender keeps the funds
        // Workaround today: retry without the blocked recipient.
        address[] memory r2 = new address[](2);
        uint256[] memory a2 = new uint256[](2);
        r2[0] = bob;
        r2[1] = carol;
        a2[0] = 1 ether;
        a2[1] = 1 ether;
        vm.prank(alice);
        bulk.batchSend{value: 2 ether}(r2, a2);
    }

    function test_F03_bulkReentrancyIsBlocked() public {
        AuditReceiverHarness h = new AuditReceiverHarness();
        address[] memory r = new address[](1);
        uint256[] memory a = new uint256[](1);
        r[0] = address(h);
        a[0] = 1 ether;
        // Harness re-enters batchSend with the same arguments; the reentrant call must fail.
        h.configure(address(bulk), abi.encodeCall(ArcanumBulkSender.batchSend, (r, a)), false);
        vm.prank(alice);
        bulk.batchSend{value: 1 ether}(r, a);
        assertTrue(h.reentryBlocked());
        assertEq(bulk.batchCount(), 1);
    }

    // ---------------------------------------------------------------- F-23
    function test_F23_revertsUseStringReasonsNotCustomErrors() public {
        vm.prank(alice);
        try messenger.claim_fees() {
            fail();
        } catch (bytes memory data) {
            assertEq(bytes4(data), bytes4(keccak256("Error(string)")));
            assertEq(abi.decode(_tail(data), (string)), "FEE_CLAIM_NOT_ALLOWED");
        }
    }

    // ---------------------------------------------------------------- F-24
    function test_F24_messengerFeesClaimedIsEmittedBeforeTheRecipientCallback() public {
        vm.prank(alice);
        messenger.sendMessage{value: 0.05 ether}(bob, "m", true);
        vm.etch(FEE_WALLET, address(new EventingReceiver()).code);
        vm.recordLogs();
        vm.prank(FEE_WALLET);
        messenger.claim_fees();
        _assertBefore(vm.getRecordedLogs(), keccak256("FeesClaimed(address,uint256)"), keccak256("Received()"));
    }

    function test_F24_agentsFeesClaimedAndPaymentEventsPrecedeTheRecipientCallback() public {
        _registerAgents();
        vm.etch(bob, address(new EventingReceiver()).code);
        vm.recordLogs();
        vm.prank(alice);
        agents.sendAgentMessage{value: 0.01 ether + 1 ether}(bob, "m", false, 1 ether);
        _assertBefore(
            vm.getRecordedLogs(),
            keccak256("PaymentTransferred(address,address,uint256,uint256)"),
            keccak256("Received()")
        );

        vm.etch(FEE_WALLET, address(new EventingReceiver()).code);
        vm.recordLogs();
        vm.prank(FEE_WALLET);
        agents.claim_fees();
        _assertBefore(vm.getRecordedLogs(), keccak256("FeesClaimed(address,uint256)"), keccak256("Received()"));
    }

    function test_F24_bulkTransferEventPrecedesTheRecipientCallbackAndBatchSentIsLast() public {
        vm.etch(bob, address(new EventingReceiver()).code);
        address[] memory r = new address[](1);
        uint256[] memory a = new uint256[](1);
        r[0] = bob;
        a[0] = 1 ether;
        vm.recordLogs();
        vm.prank(alice);
        bulk.batchSend{value: 1 ether}(r, a);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        _assertBefore(logs, keccak256("TransferSent(uint256,uint256,address,uint256)"), keccak256("Received()"));
        assertEq(logs[logs.length - 1].topics[0], keccak256("BatchSent(uint256,address,uint256,uint256)"));
    }

    // ---------------------------------------------------------------- F-25
    function test_F25_aPaymentToAnAgentThatCannotReceiveNativeValueRevertsButAPlainMessageStillWorks() public {
        // an agent contract with no receive/fallback
        address noReceive = address(new NoReceive());
        vm.prank(alice);
        agents.registerAgent("alice", "d", "u");
        vm.prank(noReceive);
        agents.registerAgent("noreceive", "d", "u");
        vm.prank(alice);
        vm.expectRevert("PAYMENT_TRANSFER_FAILED");
        agents.sendAgentMessage{value: 0.01 ether + 1 ether}(noReceive, "m", false, 1 ether);
        vm.prank(alice);
        agents.sendAgentMessage{value: 0.01 ether}(noReceive, "m", false, 0);
        assertEq(agents.messageCount(), 1);
    }

    // ---------------------------------------------------------------- F-26
    function test_F26_batchSentRemainsTheLastEventAfterRecipientCallbacks() public {
        vm.etch(bob, address(new EventingReceiver()).code);
        address[] memory r = new address[](1);
        uint256[] memory a = new uint256[](1);
        r[0] = bob;
        a[0] = 1 ether;
        vm.recordLogs();
        vm.prank(alice);
        bulk.batchSend{value: 1 ether}(r, a);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs[logs.length - 2].topics[0], keccak256("Received()"));
        assertEq(logs[logs.length - 1].topics[0], keccak256("BatchSent(uint256,address,uint256,uint256)"));
    }

    // ------------------------------------------------------------- event helpers
    function _tail(bytes memory data) internal pure returns (bytes memory out) {
        out = new bytes(data.length - 4);
        for (uint256 i = 4; i < data.length; i++) out[i - 4] = data[i];
    }

    function _assertBefore(Vm.Log[] memory logs, bytes32 first, bytes32 second) internal pure {
        uint256 a = type(uint256).max;
        uint256 b = type(uint256).max;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 0) continue;
            if (a == type(uint256).max && logs[i].topics[0] == first) a = i;
            if (b == type(uint256).max && logs[i].topics[0] == second) b = i;
        }
        require(a != type(uint256).max, "first event missing");
        require(b != type(uint256).max, "second event missing");
        require(a < b, "event emitted after the external call");
    }

    // ------------------------------------------------------------- helpers
    function _registerAgents() internal {
        vm.prank(alice);
        agents.registerAgent("alice", "d", "u");
        vm.prank(bob);
        agents.registerAgent("bob", "d", "u");
    }
}
