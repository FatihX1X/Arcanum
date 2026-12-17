const { expect } = require('chai');
const fs = require('fs');
const Module = require('module');
const path = require('path');
const ts = require('typescript');
const { ethers, network } = require('hardhat');
const { createPublicClient, custom } = require('viem');

// BugPoCer 6.2.1 / 6.2.2: the app must read mailboxes and group lists in bounded pages.

function loadTs(relative, stubs) {
  const filename = path.join(__dirname, '..', relative);
  const output = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, esModuleInterop: true },
  }).outputText;
  const mod = new Module(filename, module);
  mod.filename = filename;
  mod.paths = Module._nodeModulePaths(path.dirname(filename));
  const originalRequire = mod.require.bind(mod);
  mod.require = (request) => (request in stubs ? stubs[request] : originalRequire(request));
  mod._compile(output, filename);
  return mod.exports;
}

const rpc = loadTs('lib/rpc.ts', {});
const paged = loadTs('lib/pagedReads.ts', {
  '@tanstack/react-query': { useQuery: () => ({}) },
  wagmi: { usePublicClient: () => undefined },
  './chain': { arcNetwork: { id: 31337 } },
  './rpc': rpc,
});

function artifactAbi(name) {
  return require(path.join(__dirname, '..', 'artifacts', 'contracts', `${name}.sol`, `${name}.json`)).abi;
}

describe('Paged mailbox and group reads', function () {
  const client = createPublicClient({ transport: custom(network.provider) });

  it('reads only the newest messages, oldest first, in small pages', async function () {
    const [sender, victim] = await ethers.getSigners();
    const messenger = await (await ethers.getContractFactory('ArcanumMessenger')).deploy();
    const fee = await messenger.PUBLIC_MESSAGE_FEE();
    for (let i = 0; i < 60; i += 1) {
      await messenger.connect(sender).sendMessage(victim.address, `spam-${i}`, false, { value: fee });
    }
    const contract = { address: await messenger.getAddress(), abi: artifactAbi('ArcanumMessenger') };

    const all = await paged.readRecentMailbox(client, contract, victim.address);
    expect(all.inbox).to.have.length(60);
    expect(all.inbox[0].payload).to.equal('spam-0');
    expect(all.inbox[59].payload).to.equal('spam-59');
    expect(all.outbox).to.have.length(0);

    const newest = await paged.readRecentPaged(client, {
      ...contract, account: victim.address, countFunction: 'getInboxCount', pageFunction: 'getInboxPage', max: 30n, pageSize: 7n,
    });
    expect(newest.map((m) => m.payload)).to.deep.equal(Array.from({ length: 30 }, (_, i) => `spam-${i + 30}`));

    const sent = await paged.readRecentMailbox(client, contract, sender.address);
    expect(sent.outbox).to.have.length(60);
  });

  it('pages group ids on the current contract and reports leave support', async function () {
    const [owner, member] = await ethers.getSigners();
    const messenger = await (await ethers.getContractFactory('ArcanumMessenger')).deploy();
    await messenger.connect(owner).registerEncryptionKey('owner-key');
    await messenger.connect(member).registerEncryptionKey('member-key');
    const groups = await (await ethers.getContractFactory('ArcanumGroups')).deploy(await messenger.getAddress());
    const ids = [];
    for (let i = 1; i <= 3; i += 1) {
      const id = ethers.concat([owner.address, ethers.zeroPadValue(ethers.toBeHex(i), 12)]);
      ids.push(id.toLowerCase());
      await groups.connect(owner).createGroup(id, [owner.address, member.address], 'metadata', ['a', 'b']);
    }
    const result = await paged.readRecentGroupIds(client, { address: await groups.getAddress(), abi: artifactAbi('ArcanumGroups') }, member.address);
    expect(result.paged).to.equal(true);
    expect(result.ids.map((id) => id.toLowerCase())).to.deep.equal(ids);
  });

  it('falls back to getGroupsFor on the older groups deployment', async function () {
    const [account] = await ethers.getSigners();
    const legacy = await (await ethers.getContractFactory('LegacyGroupsHarness')).deploy();
    const id = ethers.zeroPadValue('0x01', 32);
    await legacy.addGroup(account.address, id);
    const result = await paged.readRecentGroupIds(client, { address: await legacy.getAddress(), abi: artifactAbi('ArcanumGroups') }, account.address);
    expect(result.paged).to.equal(false);
    expect(result.ids).to.deep.equal([id]);
  });

  it('does not hide other read errors behind the fallback', async function () {
    const [account] = await ethers.getSigners();
    const notAContract = ethers.Wallet.createRandom().address;
    let failed = false;
    try {
      await paged.readRecentGroupIds(client, { address: notAContract, abi: artifactAbi('ArcanumGroups') }, account.address);
    } catch {
      failed = true;
    }
    expect(failed).to.equal(true);
  });
});
