// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// Test-only stand-in for the ArcanumGroups deployment that predates groupCountFor/getGroupsPage.
contract LegacyGroupsHarness {
    mapping(address => bytes32[]) private userGroups;

    function addGroup(address account, bytes32 groupId) external {
        userGroups[account].push(groupId);
    }

    function getGroupsFor(address account) external view returns (bytes32[] memory) {
        return userGroups[account];
    }
}
