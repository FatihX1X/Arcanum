const { expect } = require('chai');
const { ethers, network } = require('hardhat');
const { anyValue } = require('@nomicfoundation/hardhat-chai-matchers/withArgs');

const FEE_CLAIM_WALLET = '0x3406584CCD8cc2fa38BfD3ece96d5dD4371B0040';

describe('ArcanumGroups', function () {
  async function deployFixture() {
    const [owner, member, other, outsider] = await ethers.getSigners();
    const Messenger = await ethers.getContractFactory('ArcanumMessenger');
    const messenger = await Messenger.deploy();
    await messenger.waitForDeployment();

    for (const [signer, key] of [[owner, 'owner-key'], [member, 'member-key'], [other, 'other-key']]) {
      await messenger.connect(signer).registerEncryptionKey(key);
    }

    const Groups = await ethers.getContractFactory('ArcanumGroups');
    const groups = await Groups.deploy(await messenger.getAddress());
    await groups.waitForDeployment();

    return {
      groups,
      messenger,
      owner,
      member,
      other,
      outsider,
      groupId: ethers.concat([owner.address, ethers.dataSlice(ethers.keccak256(ethers.toUtf8Bytes('group-one')), 0, 12)]),
      fee: ethers.parseEther('0.05'),
    };
  }

  async function createDefaultGroup(fixture) {
    const { groups, owner, member, groupId } = fixture;
    await groups.connect(owner).createGroup(
      groupId,
      [owner.address, member.address],
      'encrypted-metadata-v1',
      ['owner-envelope-v1', 'member-envelope-v1'],
    );
  }

  async function impersonateFeeClaimer() {
    await network.provider.request({ method: 'hardhat_impersonateAccount', params: [FEE_CLAIM_WALLET] });
    await network.provider.send('hardhat_setBalance', [FEE_CLAIM_WALLET, '0x3635C9ADC5DEA00000']);
    return ethers.getSigner(FEE_CLAIM_WALLET);
  }

  it('creates an encrypted group and indexes every member', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member, groupId } = fixture;

    await expect(groups.connect(owner).createGroup(
      groupId,
      [owner.address, member.address],
      'encrypted-metadata-v1',
      ['owner-envelope-v1', 'member-envelope-v1'],
    )).to.emit(groups, 'GroupCreated').withArgs(groupId, owner.address, 1, 2);

    const group = await groups.getGroup(groupId);
    expect(group.owner).to.equal(owner.address);
    expect(group.currentEpoch).to.equal(1);
    expect(group.encryptedMetadata).to.equal('encrypted-metadata-v1');
    expect(await groups.getMembers(groupId)).to.deep.equal([owner.address, member.address]);
    expect(await groups.getGroupsFor(member.address)).to.deep.equal([groupId]);
    expect(await groups.getKeyEnvelope(groupId, 1, member.address)).to.equal('member-envelope-v1');
  });

  it('requires registered keys, unique members, an owner member, and bounded input', async function () {
    const { groups, owner, member, outsider, groupId } = await deployFixture();

    await expect(groups.connect(owner).createGroup(
      groupId,
      [owner.address, outsider.address],
      'metadata',
      ['owner-envelope', 'outsider-envelope'],
    )).to.be.revertedWith('MEMBER_KEY_REQUIRED');

    await expect(groups.connect(owner).createGroup(
      groupId,
      [owner.address, owner.address],
      'metadata',
      ['one', 'two'],
    )).to.be.revertedWith('DUPLICATE_MEMBER');

    await expect(groups.connect(owner).createGroup(
      groupId,
      [member.address, member.address],
      'metadata',
      ['one', 'two'],
    )).to.be.reverted;

    const tooMany = Array.from({ length: 26 }, () => owner.address);
    await expect(groups.connect(owner).createGroup(
      groupId,
      tooMany,
      'metadata',
      tooMany.map((_, index) => `envelope-${index}`),
    )).to.be.revertedWith('TOO_MANY_MEMBERS');
  });

  it('rotates the epoch atomically and preserves only historical envelopes for removed members', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member, other, groupId } = fixture;
    await createDefaultGroup(fixture);

    await expect(groups.connect(owner).updateMembers(
      groupId,
      [owner.address, other.address],
      'encrypted-metadata-v2',
      ['owner-envelope-v2', 'other-envelope-v2'],
    )).to.emit(groups, 'GroupMembersUpdated').withArgs(groupId, 2, 2);

    expect(await groups.isCurrentMember(groupId, member.address)).to.equal(false);
    expect(await groups.isCurrentMember(groupId, other.address)).to.equal(true);
    expect(await groups.getKeyEnvelope(groupId, 1, member.address)).to.equal('member-envelope-v1');
    expect(await groups.getKeyEnvelope(groupId, 1, other.address)).to.equal('');
    expect(await groups.getKeyEnvelope(groupId, 2, other.address)).to.equal('other-envelope-v2');
    expect(await groups.getGroupsFor(other.address)).to.deep.equal([groupId]);
  });

  it('allows only the owner to rotate membership and never allows removing the owner', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member, other, groupId } = fixture;
    await createDefaultGroup(fixture);

    await expect(groups.connect(member).updateMembers(
      groupId,
      [member.address, other.address],
      'metadata-v2',
      ['member-v2', 'other-v2'],
    )).to.be.revertedWith('GROUP_OWNER_REQUIRED');

    await expect(groups.connect(owner).updateMembers(
      groupId,
      [member.address, other.address],
      'metadata-v2',
      ['member-v2', 'other-v2'],
    )).to.be.revertedWith('OWNER_MUST_BE_MEMBER');
  });

  it('charges the private fee and rejects removed members or stale epochs', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member, other, groupId, fee } = fixture;
    await createDefaultGroup(fixture);

    await expect(groups.connect(member).sendGroupMessage(groupId, 1, 'ciphertext-one', { value: fee }))
      .to.emit(groups, 'GroupMessageSent')
      .withArgs(0, groupId, 1, member.address, anyValue);

    await expect(groups.connect(owner).sendGroupMessage(groupId, 1, 'ciphertext-two'))
      .to.be.revertedWith('INVALID_MESSAGE_FEE');

    await groups.connect(owner).updateMembers(
      groupId,
      [owner.address, other.address],
      'metadata-v2',
      ['owner-v2', 'other-v2'],
    );

    await expect(groups.connect(member).sendGroupMessage(groupId, 2, 'removed', { value: fee }))
      .to.be.revertedWith('GROUP_MEMBER_REQUIRED');
    await expect(groups.connect(other).sendGroupMessage(groupId, 1, 'stale', { value: fee }))
      .to.be.revertedWith('STALE_GROUP_EPOCH');
  });

  it('returns paginated messages and lets only the fee wallet claim fees', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member, outsider, groupId, fee } = fixture;
    const feeClaimer = await impersonateFeeClaimer();
    await createDefaultGroup(fixture);

    await groups.connect(member).sendGroupMessage(groupId, 1, 'one', { value: fee });
    await groups.connect(owner).sendGroupMessage(groupId, 1, 'two', { value: fee });
    await groups.connect(member).sendGroupMessage(groupId, 1, 'three', { value: fee });

    const page = await groups.getMessagesPage(groupId, 1, 2);
    expect(page.map((message) => message.payload)).to.deep.equal(['two', 'three']);
    expect(await groups.messageCount(groupId)).to.equal(3);
    await expect(groups.getMessagesPage(groupId, 0, 101)).to.be.revertedWith('PAGE_TOO_LARGE');
    await expect(groups.connect(outsider).claim_fees()).to.be.revertedWith('FEE_CLAIM_NOT_ALLOWED');
    await expect(groups.connect(feeClaimer).claim_fees()).to.emit(groups, 'FeesClaimed').withArgs(FEE_CLAIM_WALLET, fee * 3n);
  });

  it('binds group ids to their creator so a copied id cannot be reserved by another account', async function () {
    const { groups, owner, member, groupId } = await deployFixture();
    const members = [member.address, owner.address];
    const envelopes = ['member-envelope', 'owner-envelope'];
    await expect(groups.connect(member).createGroup(groupId, members, 'metadata', envelopes))
      .to.be.revertedWith('GROUP_ID_NOT_BOUND_TO_CREATOR');
    await expect(groups.connect(owner).createGroup(ethers.keccak256(ethers.toUtf8Bytes('unbound')), members, 'metadata', envelopes))
      .to.be.revertedWith('GROUP_ID_NOT_BOUND_TO_CREATOR');
    await groups.connect(owner).createGroup(groupId, members, 'metadata', envelopes);
    expect((await groups.getGroup(groupId)).owner).to.equal(owner.address);
  });

  it('pages a member group list', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member } = fixture;
    for (let i = 0; i < 3; i += 1) {
      const id = ethers.concat([owner.address, ethers.zeroPadValue(ethers.toBeHex(i + 1), 12)]);
      await groups.connect(owner).createGroup(id, [owner.address, member.address], 'metadata', ['a', 'b']);
    }
    expect(await groups.groupCountFor(member.address)).to.equal(3);
    expect(await groups.getGroupsPage(member.address, 1, 2)).to.have.length(2);
    expect(await groups.getGroupsPage(member.address, 3, 2)).to.have.length(0);
    await expect(groups.getGroupsPage(member.address, 0, 101)).to.be.revertedWith('PAGE_TOO_LARGE');
  });

  // BugPoCer 6.2.1: forced membership must be escapable.
  it('lets a member leave a group, dropping it from their list and from the member set', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member, other, groupId, fee } = fixture;
    await groups.connect(owner).createGroup(
      groupId,
      [owner.address, member.address, other.address],
      'metadata',
      ['a', 'b', 'c'],
    );
    const secondId = ethers.concat([owner.address, ethers.zeroPadValue('0x02', 12)]);
    await groups.connect(owner).createGroup(secondId, [owner.address, member.address], 'metadata', ['a', 'b']);
    expect(await groups.getGroupsFor(member.address)).to.deep.equal([groupId, secondId]);

    await expect(groups.connect(member).leaveGroup(groupId, false))
      .to.emit(groups, 'GroupMemberLeft').withArgs(groupId, member.address, 1);

    expect(await groups.isCurrentMember(groupId, member.address)).to.equal(false);
    expect([...(await groups.getMembers(groupId))]).to.have.members([owner.address, other.address]);
    expect(await groups.getGroupsFor(member.address)).to.deep.equal([secondId]);
    expect(await groups.groupCountFor(member.address)).to.equal(1);
    await expect(groups.connect(member).sendGroupMessage(groupId, 1, 'ciphertext', { value: fee }))
      .to.be.revertedWith('GROUP_MEMBER_REQUIRED');
    await expect(groups.connect(member).leaveGroup(groupId, false)).to.be.revertedWith('GROUP_MEMBER_REQUIRED');

    // The owner can still rotate the remaining members, and can re-add the member if not blocked.
    await groups.connect(owner).updateMembers(groupId, [owner.address, other.address, member.address], 'metadata-2', ['a', 'c', 'b']);
    expect(await groups.isCurrentMember(groupId, member.address)).to.equal(true);
    expect(await groups.groupCountFor(member.address)).to.equal(2);
  });

  it('rejects leaving for the owner, outsiders and unknown groups', async function () {
    const fixture = await deployFixture();
    const { groups, owner, outsider, groupId } = fixture;
    await createDefaultGroup(fixture);
    await expect(groups.connect(owner).leaveGroup(groupId, false)).to.be.revertedWith('OWNER_CANNOT_LEAVE');
    await expect(groups.connect(outsider).leaveGroup(groupId, false)).to.be.revertedWith('GROUP_MEMBER_REQUIRED');
    await expect(groups.connect(outsider).leaveGroup(ethers.ZeroHash, false)).to.be.revertedWith('GROUP_NOT_FOUND');
  });

  it('lets a removed member drop a stale group from their list', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member, other, groupId } = fixture;
    await createDefaultGroup(fixture);
    await groups.connect(owner).updateMembers(groupId, [owner.address, other.address], 'metadata-2', ['a', 'c']);
    expect(await groups.groupCountFor(member.address)).to.equal(1);
    await groups.connect(member).leaveGroup(groupId, false);
    expect(await groups.groupCountFor(member.address)).to.equal(0);
    expect(await groups.getMembers(groupId)).to.deep.equal([owner.address, other.address]);
  });

  it('stops a blocked owner from adding the account to any group', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member, other, groupId } = fixture;
    await createDefaultGroup(fixture);

    await expect(groups.connect(member).leaveGroup(groupId, true))
      .to.emit(groups, 'GroupOwnerBlocked').withArgs(member.address, owner.address, true);
    expect(await groups.blockedGroupOwners(member.address, owner.address)).to.equal(true);

    const newId = ethers.concat([owner.address, ethers.zeroPadValue('0x07', 12)]);
    await expect(groups.connect(owner).createGroup(newId, [owner.address, member.address], 'metadata', ['a', 'b']))
      .to.be.revertedWith('MEMBER_BLOCKED_OWNER');
    await expect(groups.connect(owner).updateMembers(groupId, [owner.address, member.address], 'metadata', ['a', 'b']))
      .to.be.revertedWith('MEMBER_BLOCKED_OWNER');

    // Other owners are unaffected, and the block can be lifted.
    const otherId = ethers.concat([other.address, ethers.zeroPadValue('0x01', 12)]);
    await groups.connect(other).createGroup(otherId, [other.address, member.address], 'metadata', ['c', 'b']);
    await expect(groups.connect(member).setGroupOwnerBlocked(owner.address, false))
      .to.emit(groups, 'GroupOwnerBlocked').withArgs(member.address, owner.address, false);
    await groups.connect(owner).createGroup(newId, [owner.address, member.address], 'metadata', ['a', 'b']);
    await expect(groups.connect(member).setGroupOwnerBlocked(member.address, true)).to.be.revertedWith('INVALID_OWNER');
    await expect(groups.connect(member).setGroupOwnerBlocked(ethers.ZeroAddress, true)).to.be.revertedWith('INVALID_OWNER');
  });

  it('keeps group list positions consistent across several leaves', async function () {
    const fixture = await deployFixture();
    const { groups, owner, member } = fixture;
    const ids = [];
    for (let i = 1; i <= 4; i += 1) {
      const id = ethers.concat([owner.address, ethers.zeroPadValue(ethers.toBeHex(i), 12)]);
      ids.push(id);
      await groups.connect(owner).createGroup(id, [owner.address, member.address], 'metadata', ['a', 'b']);
    }
    await groups.connect(member).leaveGroup(ids[0], false);
    await groups.connect(member).leaveGroup(ids[2], false);
    await groups.connect(member).leaveGroup(ids[3], false);
    expect(await groups.getGroupsFor(member.address)).to.deep.equal([ids[1]]);
    await groups.connect(member).leaveGroup(ids[1], false);
    expect(await groups.groupCountFor(member.address)).to.equal(0);
  });

  it('rotates the fee wallet in two steps and moves claim rights', async function () {
    const { groups, owner, outsider } = await deployFixture();
    const feeClaimer = await impersonateFeeClaimer();
    await expect(groups.connect(outsider).proposeFeeClaimWallet(outsider.address)).to.be.revertedWith('FEE_CLAIM_NOT_ALLOWED');
    await expect(groups.connect(feeClaimer).proposeFeeClaimWallet(ethers.ZeroAddress)).to.be.revertedWith('FEE_WALLET_REQUIRED');
    await groups.connect(feeClaimer).proposeFeeClaimWallet(outsider.address);
    await expect(groups.connect(owner).acceptFeeClaimWallet()).to.be.revertedWith('PENDING_FEE_WALLET_REQUIRED');
    await expect(groups.connect(outsider).acceptFeeClaimWallet())
      .to.emit(groups, 'FeeClaimWalletChanged')
      .withArgs(FEE_CLAIM_WALLET, outsider.address);
    expect(await groups.feeClaimWallet()).to.equal(outsider.address);
    expect(await groups.feeClaimWhitelist(FEE_CLAIM_WALLET)).to.equal(false);
    expect(await groups.feeClaimWhitelist(outsider.address)).to.equal(true);
    await expect(groups.connect(feeClaimer).claim_fees()).to.be.revertedWith('FEE_CLAIM_NOT_ALLOWED');
  });
});
