// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

interface IArcanumEncryptionKeyRegistry {
    function encryptionKeys(address account) external view returns (string memory);
}

/// @dev Review notes (see OLYMPIX_SUBMISSION.md):
///  - F-04 group ids are bound to their creator: the first 20 bytes of the id must be the creator address (the other 12 bytes are a salt).
///  - F-05 any account can still be added to a group by its creator (if a key is registered); use getGroupsPage/groupCountFor instead of the unbounded getGroupsFor.
///  - BugPoCer 6.2.1 a member can leave a group (leaveGroup), which also drops it from their group list, and can block
///    a group owner (setGroupOwnerBlocked) so that owner can no longer add them to any group.
///  - F-08 the initial fee wallet is a constant, but it can be rotated with proposeFeeClaimWallet/acceptFeeClaimWallet.
contract ArcanumGroups {
    uint256 public constant GROUP_MESSAGE_FEE = 0.05 ether;
    uint256 public constant MAX_MEMBERS = 25;
    uint256 public constant MAX_PAYLOAD_BYTES = 4096;
    uint256 public constant MAX_ENVELOPE_BYTES = 2048;
    uint256 public constant MAX_PAGE_SIZE = 100;
    address public constant FEE_CLAIM_WALLET = 0x3406584CCD8cc2fa38BfD3ece96d5dD4371B0040;

    address public immutable KEY_REGISTRY;

    struct Group {
        bytes32 id;
        address owner;
        uint64 currentEpoch;
        uint64 createdAt;
        string encryptedMetadata;
    }

    struct GroupMessage {
        uint256 id;
        bytes32 groupId;
        uint64 epoch;
        address sender;
        string payload;
        uint64 timestamp;
    }

    mapping(bytes32 => Group) private groups;
    mapping(bytes32 => address[]) private groupMembers;
    mapping(bytes32 => mapping(address => bool)) private currentMembers;
    mapping(bytes32 => mapping(address => bool)) private knownMembers;
    mapping(address => bytes32[]) private userGroups;
    /// 1-based position of a group id in userGroups[account]; 0 when absent.
    mapping(address => mapping(bytes32 => uint256)) private userGroupIndex;
    /// account => group owner => blocked. A blocked owner cannot add the account to any group.
    mapping(address => mapping(address => bool)) public blockedGroupOwners;
    mapping(bytes32 => mapping(uint64 => mapping(address => string))) private keyEnvelopes;
    mapping(bytes32 => GroupMessage[]) private groupMessages;
    mapping(address => bool) public feeClaimWhitelist;
    address public feeClaimWallet;
    address public pendingFeeClaimWallet;
    bool private locked;

    event GroupCreated(bytes32 indexed groupId, address indexed owner, uint64 indexed epoch, uint256 memberCount);
    event GroupMembersUpdated(bytes32 indexed groupId, uint64 indexed epoch, uint256 memberCount);
    event GroupMessageSent(
        uint256 indexed id,
        bytes32 indexed groupId,
        uint64 indexed epoch,
        address sender,
        uint64 timestamp
    );
    event GroupMemberLeft(bytes32 indexed groupId, address indexed member, uint64 indexed epoch);
    event GroupOwnerBlocked(address indexed account, address indexed owner, bool blocked);
    event FeePaid(address indexed sender, bytes32 indexed groupId, uint256 indexed messageId, uint256 amount);
    event FeesClaimed(address indexed claimer, uint256 amount);
    event FeeClaimWalletProposed(address indexed currentWallet, address indexed pendingWallet);
    event FeeClaimWalletChanged(address indexed previousWallet, address indexed newWallet);

    modifier onlyGroupOwner(bytes32 groupId) {
        require(groups[groupId].owner == msg.sender, "GROUP_OWNER_REQUIRED");
        _;
    }

    modifier nonReentrant() {
        require(!locked, "REENTRANT_CALL");
        locked = true;
        _;
        locked = false;
    }

    constructor(address keyRegistry) {
        require(keyRegistry != address(0), "KEY_REGISTRY_REQUIRED");
        require(keyRegistry.code.length > 0, "KEY_REGISTRY_NOT_CONTRACT");
        KEY_REGISTRY = keyRegistry;
        feeClaimWhitelist[FEE_CLAIM_WALLET] = true;
        feeClaimWallet = FEE_CLAIM_WALLET;
    }

    function createGroup(
        bytes32 groupId,
        address[] calldata members,
        string calldata encryptedMetadata,
        string[] calldata envelopes
    ) external returns (bytes32) {
        require(groupId != bytes32(0), "GROUP_ID_REQUIRED");
        require(address(bytes20(groupId)) == msg.sender, "GROUP_ID_NOT_BOUND_TO_CREATOR");
        require(groups[groupId].owner == address(0), "GROUP_ALREADY_EXISTS");
        _validateGroupInput(members, encryptedMetadata, envelopes);

        groups[groupId] = Group({
            id: groupId,
            owner: msg.sender,
            currentEpoch: 1,
            createdAt: uint64(block.timestamp),
            encryptedMetadata: encryptedMetadata
        });

        bool ownerIncluded = _setMembers(groupId, 1, members, envelopes, msg.sender);
        require(ownerIncluded, "OWNER_MUST_BE_MEMBER");

        emit GroupCreated(groupId, msg.sender, 1, members.length);
        return groupId;
    }

    function updateMembers(
        bytes32 groupId,
        address[] calldata members,
        string calldata encryptedMetadata,
        string[] calldata envelopes
    ) external onlyGroupOwner(groupId) returns (uint64) {
        _validateGroupInput(members, encryptedMetadata, envelopes);

        address[] storage previousMembers = groupMembers[groupId];
        for (uint256 i = 0; i < previousMembers.length; i++) {
            currentMembers[groupId][previousMembers[i]] = false;
        }
        delete groupMembers[groupId];

        uint64 nextEpoch = groups[groupId].currentEpoch + 1;
        bool ownerIncluded = _setMembers(groupId, nextEpoch, members, envelopes, msg.sender);
        require(ownerIncluded, "OWNER_MUST_BE_MEMBER");

        groups[groupId].currentEpoch = nextEpoch;
        groups[groupId].encryptedMetadata = encryptedMetadata;

        emit GroupMembersUpdated(groupId, nextEpoch, members.length);
        return nextEpoch;
    }

    function sendGroupMessage(
        bytes32 groupId,
        uint64 epoch,
        string calldata payload
    ) external payable nonReentrant returns (uint256) {
        Group storage group = groups[groupId];
        require(group.owner != address(0), "GROUP_NOT_FOUND");
        require(currentMembers[groupId][msg.sender], "GROUP_MEMBER_REQUIRED");
        require(epoch == group.currentEpoch, "STALE_GROUP_EPOCH");
        require(bytes(payload).length > 0, "PAYLOAD_REQUIRED");
        require(bytes(payload).length <= MAX_PAYLOAD_BYTES, "PAYLOAD_TOO_LARGE");
        require(msg.value == GROUP_MESSAGE_FEE, "INVALID_MESSAGE_FEE");

        uint256 id = groupMessages[groupId].length;
        groupMessages[groupId].push(GroupMessage({
            id: id,
            groupId: groupId,
            epoch: epoch,
            sender: msg.sender,
            payload: payload,
            timestamp: uint64(block.timestamp)
        }));

        emit GroupMessageSent(id, groupId, epoch, msg.sender, uint64(block.timestamp));
        emit FeePaid(msg.sender, groupId, id, msg.value);
        return id;
    }

    /// A member other than the owner leaves a group and removes it from their group list (BugPoCer 6.2.1).
    /// Also works for a former member who was removed but still has the group listed.
    /// The leaver still holds the current epoch key: the owner should call updateMembers to rotate it.
    /// With blockOwner, the group owner can no longer add the caller to any group.
    function leaveGroup(bytes32 groupId, bool blockOwner) external {
        Group storage group = groups[groupId];
        require(group.owner != address(0), "GROUP_NOT_FOUND");
        require(msg.sender != group.owner, "OWNER_CANNOT_LEAVE");
        require(knownMembers[groupId][msg.sender], "GROUP_MEMBER_REQUIRED");

        if (currentMembers[groupId][msg.sender]) {
            currentMembers[groupId][msg.sender] = false;
            _removeGroupMember(groupId, msg.sender);
        }
        knownMembers[groupId][msg.sender] = false;
        _removeUserGroup(msg.sender, groupId);

        emit GroupMemberLeft(groupId, msg.sender, group.currentEpoch);
        if (blockOwner) {
            _setGroupOwnerBlocked(group.owner, true);
        }
    }

    /// Blocks or unblocks a group owner from adding the caller to groups (BugPoCer 6.2.1).
    function setGroupOwnerBlocked(address owner, bool blocked) external {
        require(owner != address(0) && owner != msg.sender, "INVALID_OWNER");
        _setGroupOwnerBlocked(owner, blocked);
    }

    function getGroup(bytes32 groupId) external view returns (Group memory) {
        return groups[groupId];
    }

    function getMembers(bytes32 groupId) external view returns (address[] memory) {
        return groupMembers[groupId];
    }

    function isCurrentMember(bytes32 groupId, address account) external view returns (bool) {
        return currentMembers[groupId][account];
    }

    function getGroupsFor(address account) external view returns (bytes32[] memory) {
        return userGroups[account];
    }

    function groupCountFor(address account) external view returns (uint256) {
        return userGroups[account].length;
    }

    function getGroupsPage(address account, uint256 offset, uint256 limit) external view returns (bytes32[] memory) {
        require(limit <= MAX_PAGE_SIZE, "PAGE_TOO_LARGE");

        bytes32[] storage ids = userGroups[account];
        if (offset >= ids.length || limit == 0) {
            return new bytes32[](0);
        }

        uint256 end = offset + limit;
        if (end > ids.length) {
            end = ids.length;
        }

        bytes32[] memory result = new bytes32[](end - offset);
        for (uint256 i = offset; i < end; i++) {
            result[i - offset] = ids[i];
        }
        return result;
    }

    function getKeyEnvelope(bytes32 groupId, uint64 epoch, address account) external view returns (string memory) {
        return keyEnvelopes[groupId][epoch][account];
    }

    function messageCount(bytes32 groupId) external view returns (uint256) {
        return groupMessages[groupId].length;
    }

    function getMessagesPage(
        bytes32 groupId,
        uint256 offset,
        uint256 limit
    ) external view returns (GroupMessage[] memory) {
        require(limit <= MAX_PAGE_SIZE, "PAGE_TOO_LARGE");

        GroupMessage[] storage messages = groupMessages[groupId];
        if (offset >= messages.length || limit == 0) {
            return new GroupMessage[](0);
        }

        uint256 end = offset + limit;
        if (end > messages.length) {
            end = messages.length;
        }

        GroupMessage[] memory result = new GroupMessage[](end - offset);
        for (uint256 i = offset; i < end; i++) {
            result[i - offset] = messages[i];
        }
        return result;
    }

    /// Current fee wallet nominates a replacement; the replacement must accept (F-08).
    function proposeFeeClaimWallet(address newWallet) external {
        require(msg.sender == feeClaimWallet, "FEE_CLAIM_NOT_ALLOWED");
        require(newWallet != address(0), "FEE_WALLET_REQUIRED");
        pendingFeeClaimWallet = newWallet;
        emit FeeClaimWalletProposed(msg.sender, newWallet);
    }

    function acceptFeeClaimWallet() external {
        require(msg.sender == pendingFeeClaimWallet, "PENDING_FEE_WALLET_REQUIRED");
        address previous = feeClaimWallet;
        feeClaimWhitelist[previous] = false;
        feeClaimWhitelist[msg.sender] = true;
        feeClaimWallet = msg.sender;
        pendingFeeClaimWallet = address(0);
        emit FeeClaimWalletChanged(previous, msg.sender);
    }

    function claim_fees() external nonReentrant {
        require(feeClaimWhitelist[msg.sender], "FEE_CLAIM_NOT_ALLOWED");
        uint256 balance = address(this).balance;
        require(balance > 0, "NO_FEES");

        emit FeesClaimed(msg.sender, balance);
        (bool sent, ) = msg.sender.call{value: balance}("");
        require(sent, "CLAIM_FAILED");
    }

    function _setGroupOwnerBlocked(address owner, bool blocked) private {
        blockedGroupOwners[msg.sender][owner] = blocked;
        emit GroupOwnerBlocked(msg.sender, owner, blocked);
    }

    /// groupMembers is capped at MAX_MEMBERS, so this loop is bounded.
    function _removeGroupMember(bytes32 groupId, address member) private {
        address[] storage members = groupMembers[groupId];
        uint256 last = members.length - 1;
        for (uint256 i = 0; i <= last; i++) {
            if (members[i] == member) {
                members[i] = members[last];
                members.pop();
                return;
            }
        }
    }

    function _removeUserGroup(address account, bytes32 groupId) private {
        uint256 position = userGroupIndex[account][groupId];
        if (position == 0) return;
        bytes32[] storage ids = userGroups[account];
        bytes32 lastId = ids[ids.length - 1];
        ids[position - 1] = lastId;
        userGroupIndex[account][lastId] = position;
        ids.pop();
        delete userGroupIndex[account][groupId];
    }

    function _validateGroupInput(
        address[] calldata members,
        string calldata encryptedMetadata,
        string[] calldata envelopes
    ) private pure {
        require(members.length >= 2, "TWO_MEMBERS_REQUIRED");
        require(members.length <= MAX_MEMBERS, "TOO_MANY_MEMBERS");
        require(members.length == envelopes.length, "ENVELOPE_COUNT_MISMATCH");
        require(bytes(encryptedMetadata).length > 0, "METADATA_REQUIRED");
        require(bytes(encryptedMetadata).length <= MAX_PAYLOAD_BYTES, "METADATA_TOO_LARGE");
    }

    function _setMembers(
        bytes32 groupId,
        uint64 epoch,
        address[] calldata members,
        string[] calldata envelopes,
        address owner
    ) private returns (bool ownerIncluded) {
        IArcanumEncryptionKeyRegistry registry = IArcanumEncryptionKeyRegistry(KEY_REGISTRY);

        for (uint256 i = 0; i < members.length; i++) {
            address member = members[i];
            require(member != address(0), "MEMBER_REQUIRED");
            require(!currentMembers[groupId][member], "DUPLICATE_MEMBER");
            require(!blockedGroupOwners[member][owner], "MEMBER_BLOCKED_OWNER");
            require(bytes(registry.encryptionKeys(member)).length > 0, "MEMBER_KEY_REQUIRED");
            require(bytes(envelopes[i]).length > 0, "KEY_ENVELOPE_REQUIRED");
            require(bytes(envelopes[i]).length <= MAX_ENVELOPE_BYTES, "KEY_ENVELOPE_TOO_LARGE");

            currentMembers[groupId][member] = true;
            groupMembers[groupId].push(member);
            keyEnvelopes[groupId][epoch][member] = envelopes[i];

            if (!knownMembers[groupId][member]) {
                knownMembers[groupId][member] = true;
                userGroups[member].push(groupId);
                userGroupIndex[member][groupId] = userGroups[member].length;
            }
            if (member == owner) {
                ownerIncluded = true;
            }
        }
    }
}
