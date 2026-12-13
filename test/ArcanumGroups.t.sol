// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {ArcanumMessenger} from "../contracts/ArcanumMessenger.sol";
import {ArcanumGroups} from "../contracts/ArcanumGroups.sol";
import {AuditReceiverHarness} from "../contracts/test/AuditReceiverHarness.sol";
import {EventingReceiver} from "./ArcanumMessaging.t.sol";

/// Unit tests for ArcanumGroups. Test names carry the finding ID from OLYMPIX_SUBMISSION.md.
contract ArcanumGroupsTest is Test {
    address constant FEE_WALLET = 0x3406584CCD8cc2fa38BfD3ece96d5dD4371B0040;

    ArcanumMessenger registry;
    ArcanumGroups groups;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");
    address mallory = makeAddr("mallory");

    function setUp() public {
        registry = new ArcanumMessenger();
        groups = new ArcanumGroups(address(registry));
        address[4] memory users = [alice, bob, carol, mallory];
        for (uint256 i = 0; i < users.length; i++) {
            vm.deal(users[i], 1000 ether);
            vm.prank(users[i]);
            registry.registerEncryptionKey("pk");
        }
    }

    // ---------------------------------------------------------------- F-04
    function test_F04_aCopiedGroupIdCannotBeReservedByAnotherAccount() public {
        bytes32 id = _id(alice, "victim-chosen-id");
        // Mallory copies the pending id from the mempool: it is bound to alice, so her creation fails.
        vm.prank(mallory);
        vm.expectRevert("GROUP_ID_NOT_BOUND_TO_CREATOR");
        groups.createGroup(id, _two(mallory, bob), "meta", _env(2));
        // Alice's intended creation succeeds.
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        assertEq(groups.getGroup(id).owner, alice);
    }

    function test_F04_idsWithoutTheCreatorPrefixAreRejected() public {
        vm.prank(alice);
        vm.expectRevert("GROUP_ID_NOT_BOUND_TO_CREATOR");
        groups.createGroup(keccak256("random"), _two(alice, bob), "meta", _env(2));
    }

    function test_F04_existingGroupCannotBeTakenOver() public {
        bytes32 id = _id(alice, "g");
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        vm.prank(alice);
        vm.expectRevert("GROUP_ALREADY_EXISTS");
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        vm.prank(mallory);
        vm.expectRevert("GROUP_OWNER_REQUIRED");
        groups.updateMembers(id, _two(mallory, bob), "meta", _env(2));
        vm.prank(mallory);
        vm.expectRevert("GROUP_MEMBER_REQUIRED");
        groups.sendGroupMessage{value: 0.05 ether}(id, 1, "hi");
    }

    // ---------------------------------------------------------------- F-05
    function test_F05_creatorCanAddAVictimToManyGroupsWithoutConsentAndTheFullListGrows() public {
        for (uint256 i = 0; i < 30; i++) {
            vm.prank(mallory);
            groups.createGroup(_id(mallory, vm.toString(i)), _two(mallory, bob), "meta", _env(2));
        }
        assertEq(groups.getGroupsFor(bob).length, 30); // bob never consented (still by design)
        // ...but discovery has a bounded, paged read path
        assertEq(groups.groupCountFor(bob), 30);
        assertEq(groups.getGroupsPage(bob, 0, 10).length, 10);
        assertEq(groups.getGroupsPage(bob, 25, 10).length, 5);
        assertEq(groups.getGroupsPage(bob, 40, 10).length, 0);
        assertEq(groups.getGroupsPage(bob, 0, 0).length, 0);
        assertEq(groups.getGroupsPage(bob, 3, 1)[0], _id(mallory, "3"));
        vm.expectRevert("PAGE_TOO_LARGE");
        groups.getGroupsPage(bob, 0, 101);
    }

    function test_F05_aMemberWithoutARegisteredKeyCannotBeAdded() public {
        address stranger = makeAddr("stranger");
        address[] memory m = new address[](2);
        m[0] = alice;
        m[1] = stranger;
        vm.prank(alice);
        vm.expectRevert("MEMBER_KEY_REQUIRED");
        groups.createGroup(_id(alice, "x"), m, "meta", _env(2));
    }

    // ---------------------------------------------------------------- F-08
    function test_F08_groupsFeeWalletIsHardcodedAndOnlyClaimer() public {
        assertEq(groups.FEE_CLAIM_WALLET(), FEE_WALLET);
        assertTrue(groups.feeClaimWhitelist(FEE_WALLET));
        assertFalse(groups.feeClaimWhitelist(alice));
        bytes32 id = _id(alice, "g");
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        vm.prank(bob);
        groups.sendGroupMessage{value: 0.05 ether}(id, 1, "hi");
        vm.prank(alice);
        vm.expectRevert("FEE_CLAIM_NOT_ALLOWED");
        groups.claim_fees();
        uint256 before = FEE_WALLET.balance;
        vm.prank(FEE_WALLET);
        groups.claim_fees();
        assertEq(FEE_WALLET.balance, before + 0.05 ether);
        vm.prank(FEE_WALLET);
        vm.expectRevert("NO_FEES");
        groups.claim_fees();
    }

    function test_F08_groupsFeeWalletRotatesInTwoSteps() public {
        bytes32 id = _id(alice, "g");
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        vm.prank(bob);
        groups.sendGroupMessage{value: 0.05 ether}(id, 1, "hi");

        vm.prank(alice);
        vm.expectRevert("FEE_CLAIM_NOT_ALLOWED");
        groups.proposeFeeClaimWallet(alice);
        vm.prank(FEE_WALLET);
        vm.expectRevert("FEE_WALLET_REQUIRED");
        groups.proposeFeeClaimWallet(address(0));
        vm.prank(FEE_WALLET);
        groups.proposeFeeClaimWallet(carol);
        vm.prank(bob);
        vm.expectRevert("PENDING_FEE_WALLET_REQUIRED");
        groups.acceptFeeClaimWallet();
        vm.prank(carol);
        groups.acceptFeeClaimWallet();

        assertEq(groups.feeClaimWallet(), carol);
        assertEq(groups.pendingFeeClaimWallet(), address(0));
        assertFalse(groups.feeClaimWhitelist(FEE_WALLET));
        assertTrue(groups.feeClaimWhitelist(carol));
        vm.prank(FEE_WALLET);
        vm.expectRevert("FEE_CLAIM_NOT_ALLOWED");
        groups.claim_fees();
        uint256 before = carol.balance;
        vm.prank(carol);
        groups.claim_fees();
        assertEq(carol.balance, before + 0.05 ether);
    }

    // ---------------------------------------------------------------- F-14
    function test_F14_groupMessageFeeIsExact() public {
        assertEq(groups.GROUP_MESSAGE_FEE(), 0.05 ether);
        bytes32 id = _id(alice, "g");
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        vm.startPrank(bob);
        vm.expectRevert("INVALID_MESSAGE_FEE");
        groups.sendGroupMessage{value: 0.05 ether - 1}(id, 1, "hi");
        vm.expectRevert("INVALID_MESSAGE_FEE");
        groups.sendGroupMessage{value: 0.05 ether + 1}(id, 1, "hi");
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- F-16
    function test_F16_membershipAndEpochRotation() public {
        bytes32 id = _id(alice, "g");
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        assertEq(groups.getGroup(id).currentEpoch, 1);

        // rotate: bob removed, carol added
        vm.prank(alice);
        uint64 epoch = groups.updateMembers(id, _two(alice, carol), "meta2", _env(2));
        assertEq(epoch, 2);
        assertFalse(groups.isCurrentMember(id, bob));
        assertTrue(groups.isCurrentMember(id, carol));

        // removed member can no longer post; stale epoch is rejected
        vm.prank(bob);
        vm.expectRevert("GROUP_MEMBER_REQUIRED");
        groups.sendGroupMessage{value: 0.05 ether}(id, 2, "hi");
        vm.prank(carol);
        vm.expectRevert("STALE_GROUP_EPOCH");
        groups.sendGroupMessage{value: 0.05 ether}(id, 1, "hi");
        vm.prank(carol);
        groups.sendGroupMessage{value: 0.05 ether}(id, 2, "hi");
        assertEq(groups.messageCount(id), 1);
        // removed member keeps the group in their discovery list (documented in F-05)
        assertEq(groups.getGroupsFor(bob).length, 1);
    }

    function test_F16_ownerMustStayAMemberAndInputIsValidated() public {
        bytes32 id = _id(alice, "g");
        vm.startPrank(alice);
        vm.expectRevert("OWNER_MUST_BE_MEMBER");
        groups.createGroup(id, _two(bob, carol), "meta", _env(2));
        vm.expectRevert("GROUP_ID_REQUIRED");
        groups.createGroup(bytes32(0), _two(alice, bob), "meta", _env(2));
        vm.expectRevert("TWO_MEMBERS_REQUIRED");
        groups.createGroup(id, new address[](1), "meta", _env(1));
        vm.expectRevert("ENVELOPE_COUNT_MISMATCH");
        groups.createGroup(id, _two(alice, bob), "meta", _env(1));
        vm.expectRevert("METADATA_REQUIRED");
        groups.createGroup(id, _two(alice, bob), "", _env(2));
        vm.expectRevert("DUPLICATE_MEMBER");
        groups.createGroup(id, _two(alice, alice), "meta", _env(2));
        vm.expectRevert("MEMBER_REQUIRED");
        groups.createGroup(id, _two(alice, address(0)), "meta", _env(2));
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- F-18
    function test_F18_maxMembersAreAcceptedAndOneMoreIsRejected() public {
        address[] memory m = new address[](25);
        string[] memory e = _env(25);
        m[0] = alice;
        for (uint256 i = 1; i < 25; i++) {
            m[i] = address(uint160(0x5000 + i));
            vm.prank(m[i]);
            registry.registerEncryptionKey("pk");
        }
        vm.prank(alice);
        groups.createGroup(_id(alice, "big"), m, "meta", e);
        assertEq(groups.getMembers(_id(alice, "big")).length, 25);

        address[] memory tooMany = new address[](26);
        vm.prank(alice);
        vm.expectRevert("TOO_MANY_MEMBERS");
        groups.createGroup(_id(alice, "bigger"), tooMany, "meta", _env(26));
    }

    function test_F29_constructorRejectsZeroAndNonContractRegistry() public {
        vm.expectRevert("KEY_REGISTRY_REQUIRED");
        new ArcanumGroups(address(0));
        vm.expectRevert("KEY_REGISTRY_NOT_CONTRACT");
        new ArcanumGroups(makeAddr("eoa"));
    }

    // ---------------------------------------------------------------- F-19
    function test_F19_groupClaimFeesReentrancyBlocked() public {
        bytes32 id = _id(alice, "g");
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        vm.prank(bob);
        groups.sendGroupMessage{value: 0.05 ether}(id, 1, "hi");
        vm.etch(FEE_WALLET, address(new AuditReceiverHarness()).code);
        AuditReceiverHarness h = AuditReceiverHarness(payable(FEE_WALLET));
        h.configure(address(groups), abi.encodeWithSignature("claim_fees()"), false);
        h.execute(address(groups), abi.encodeWithSignature("claim_fees()"));
        assertTrue(h.reentryBlocked());
        assertEq(address(groups).balance, 0);
    }

    // ---------------------------------------------------------------- F-20
    function test_F20_groupMessagePagingAndTimestamps() public {
        bytes32 id = _id(alice, "g");
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        vm.warp(1_900_000_000);
        for (uint256 i = 0; i < 5; i++) {
            vm.prank(bob);
            groups.sendGroupMessage{value: 0.05 ether}(id, 1, "m");
        }
        assertEq(groups.getMessagesPage(id, 0, 3).length, 3);
        assertEq(groups.getMessagesPage(id, 3, 10).length, 2);
        assertEq(groups.getMessagesPage(id, 9, 10).length, 0);
        assertEq(groups.getMessagesPage(id, 0, 3)[0].timestamp, 1_900_000_000);
        vm.expectRevert("PAGE_TOO_LARGE");
        groups.getMessagesPage(id, 0, 101);
    }

    // ---------------------------------------------------------------- F-24
    function test_F24_groupsFeesClaimedIsEmittedBeforeTheRecipientCallback() public {
        bytes32 id = _id(alice, "g");
        vm.prank(alice);
        groups.createGroup(id, _two(alice, bob), "meta", _env(2));
        vm.prank(bob);
        groups.sendGroupMessage{value: 0.05 ether}(id, 1, "hi");
        vm.etch(FEE_WALLET, address(new EventingReceiver()).code);
        vm.recordLogs();
        vm.prank(FEE_WALLET);
        groups.claim_fees();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 fees = type(uint256).max;
        uint256 recv = type(uint256).max;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == keccak256("FeesClaimed(address,uint256)")) fees = i;
            if (logs[i].topics[0] == keccak256("Received()")) recv = i;
        }
        assertTrue(fees < recv);
    }

    // ------------------------------------------------------------- helpers
    function _id(address creator, string memory salt) internal pure returns (bytes32) {
        return bytes32(bytes.concat(bytes20(creator), bytes12(keccak256(bytes(salt)))));
    }

    function _two(address a, address b) internal pure returns (address[] memory m) {
        m = new address[](2);
        m[0] = a;
        m[1] = b;
    }

    function _env(uint256 n) internal pure returns (string[] memory e) {
        e = new string[](n);
        for (uint256 i = 0; i < n; i++) e[i] = "env";
    }
}
