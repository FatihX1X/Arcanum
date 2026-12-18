const { expect } = require('chai');
const fs = require('fs');
const Module = require('module');
const path = require('path');
const ts = require('typescript');

// Read-only access to the previous contract suite after a redeploy.

// Lets a loaded module import its sibling .ts files (lib/eventLogs.ts imports ./rpc).
if (!require.extensions['.ts']) {
  require.extensions['.ts'] = function compileTypeScript(mod, filename) {
    const output = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, esModuleInterop: true },
    }).outputText;
    mod._compile(output, filename);
  };
}

function loadTs(relative) {
  const filename = path.join(__dirname, '..', relative);
  const output = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, esModuleInterop: true },
  }).outputText;
  const mod = new Module(filename, module);
  mod.filename = filename;
  mod.paths = Module._nodeModulePaths(path.dirname(filename));
  mod._compile(output, filename);
  return mod.exports;
}

const { selectLegacyDeployments, sourceKey } = loadTs('lib/legacy.ts');

const live = {
  messenger: { address: '0x1111111111111111111111111111111111111111', blockNumber: 10n },
  agents: { address: '0x2222222222222222222222222222222222222222', blockNumber: 11n },
  groups: { address: '0x3333333333333333333333333333333333333333', blockNumber: 12n },
};

describe('Legacy contract suite', function () {
  it('keeps everything as before when the legacy section is empty or missing', function () {
    expect(selectLegacyDeployments(live, undefined)).to.deep.equal({});
    expect(selectLegacyDeployments(live, {})).to.deep.equal({});
  });

  it('skips legacy entries that still equal the live address (manifest before the redeploy)', function () {
    const legacy = {
      messenger: { address: live.messenger.address.toUpperCase().replace('0X', '0x'), blockNumber: 1 },
      agents: { address: '0x4444444444444444444444444444444444444444', blockNumber: 2 },
    };
    expect(selectLegacyDeployments(live, legacy)).to.deep.equal({
      agents: { address: '0x4444444444444444444444444444444444444444', blockNumber: 2n },
    });
  });

  it('ignores malformed addresses and keeps the deployment block for event scans', function () {
    const selected = selectLegacyDeployments(live, {
      groups: { address: 'not-an-address', blockNumber: 1 },
      escrow: { address: '0x5555555555555555555555555555555555555555', blockNumber: 21380714 },
    });
    expect(selected).to.deep.equal({ escrow: { address: '0x5555555555555555555555555555555555555555', blockNumber: 21380714n } });
  });

  it('builds distinct keys for live and legacy items with the same id', function () {
    expect(sourceKey(true, 7n)).to.not.equal(sourceKey(false, 7n));
    expect(sourceKey(undefined, 7n)).to.equal(sourceKey(false, 7n));
  });

  it('lists the six contracts of the previous mainnet suite in the manifest and the SDK bindings', function () {
    const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'deployments', 'arcMainnet.json'), 'utf8'));
    const keys = ['messenger', 'agents', 'groups', 'bulkSender', 'gigBoard', 'escrow'];
    expect(Object.keys(manifest.legacy)).to.have.members(keys);
    const generated = fs.readFileSync(path.join(__dirname, '..', 'packages', 'sdk', 'src', 'generated', 'contracts.ts'), 'utf8');
    for (const key of keys) {
      const entry = manifest.legacy[key];
      expect(entry.address).to.match(/^0x[0-9a-fA-F]{40}$/);
      expect(entry.blockNumber).to.be.a('number').and.to.be.greaterThan(0);
      expect(generated).to.include(`${key}: { address: '${entry.address}', blockNumber: ${entry.blockNumber}n }`);
    }
  });
});

describe('Testnet preview network', function () {
  const { resolveArcanumNetwork } = loadTs('lib/network.ts');
  const manifest = require('../deployments/arcTestnet.json');
  const keys = ['messenger', 'agents', 'groups', 'bulkSender', 'gigBoard', 'escrow'];
  const isAddress = (value) => /^0x[0-9a-fA-F]{40}$/.test(value);

  it('targets mainnet unless NEXT_PUBLIC_ARCANUM_NETWORK is exactly testnet', function () {
    expect(resolveArcanumNetwork(undefined)).to.equal('mainnet');
    expect(resolveArcanumNetwork('')).to.equal('mainnet');
    expect(resolveArcanumNetwork('mainnet')).to.equal('mainnet');
    expect(resolveArcanumNetwork('arcTestnet')).to.equal('mainnet');
    expect(resolveArcanumNetwork(' Testnet ')).to.equal('testnet');
  });

  it('has a complete testnet manifest whose legacy section the app can read', function () {
    expect(manifest.chainId).to.equal(5042002);
    for (const key of keys) {
      expect(isAddress(manifest[key].address), key).to.equal(true);
      expect(Number.isInteger(manifest[key].blockNumber), key).to.equal(true);
    }
    const { selectLegacyDeployments } = loadTs('lib/legacy.ts');
    for (const [key, entry] of Object.entries(manifest.legacy ?? {})) {
      expect(keys, key).to.include(key);
      expect(isAddress(entry.address), key).to.equal(true);
    }
    // Before the testnet redeploy the legacy section equals the live suite, so nothing is read twice.
    const selected = selectLegacyDeployments(manifest, manifest.legacy);
    for (const key of Object.keys(selected)) {
      expect(selected[key].address.toLowerCase()).to.not.equal(manifest[key].address.toLowerCase());
    }
  });

  it('never shares an address between the testnet and mainnet manifests', function () {
    const mainnet = require('../deployments/arcMainnet.json');
    const mainnetAddresses = new Set(keys.map((key) => mainnet[key].address.toLowerCase()));
    for (const key of keys) expect(mainnetAddresses.has(manifest[key].address.toLowerCase()), key).to.equal(false);
  });
});

describe('Event log fetching (explorer first, bounded RPC fallback)', function () {
  const { rpcWindows, normalizeExplorerLog, parseLogsRequest, RPC_LOG_WINDOW } = loadTs('lib/eventLogs.ts');

  it('scans only recent windows no wider than the RPC limit and reports a shortened scan', function () {
    const { windows, complete } = rpcWindows(0n, 1_000_000n, 4_000n, 3);
    expect(windows).to.deep.equal([[988_001n, 992_000n], [992_001n, 996_000n], [996_001n, 1_000_000n]]);
    expect(complete).to.equal(false);
    for (const [from, to] of rpcWindows(0n, 1_000_000n).windows) expect(to - from + 1n <= RPC_LOG_WINDOW).to.equal(true);
  });

  it('covers a short range from the deployment block completely', function () {
    const { windows, complete } = rpcWindows(995_000n, 1_000_000n, 4_000n, 40);
    expect(windows).to.deep.equal([[995_000n, 998_999n], [999_000n, 1_000_000n]]);
    expect(complete).to.equal(true);
    expect(rpcWindows(10n, 5n).windows).to.deep.equal([]);
  });

  it('turns an explorer log into the RPC shape', function () {
    const log = normalizeExplorerLog({
      address: '0x92E8F5D1F061342F5A52AC31EF49FA844812417C',
      blockNumber: '0x4a5754d',
      data: '0x',
      logIndex: '0x1',
      topics: ['0xbb477c64087d5a701077f4d7b256e40cb7c7276498a958187499347e9c9e8f22', null, null],
      transactionHash: '0x4c74477feb7bad1664029ab21ec26c6d0cb5d1f9d7f5fc8d06c4d2f2ac0e3229',
    });
    expect(log.blockNumber).to.equal(0x4a5754dn);
    expect(log.logIndex).to.equal(1);
    expect(log.topics).to.have.length(1);
    expect(log.address).to.equal('0x92e8f5d1f061342f5a52ac31ef49fa844812417c');
  });

  it('validates log proxy requests', function () {
    const topic = `0x${'ab'.repeat(32)}`;
    const ok = parseLogsRequest(new URLSearchParams({ chainId: '5042', address: `0x${'11'.repeat(20)}`, fromBlock: '12', topic0: topic }));
    expect(ok.error).to.equal(undefined);
    expect(ok.fromBlock).to.equal(12n);
    expect(parseLogsRequest(new URLSearchParams({ chainId: '5042', address: 'nope', topic0: topic })).error).to.be.a('string');
    expect(parseLogsRequest(new URLSearchParams({ chainId: '5042', address: `0x${'11'.repeat(20)}` })).error).to.be.a('string');
    expect(parseLogsRequest(new URLSearchParams({ chainId: '5042', address: `0x${'11'.repeat(20)}`, topic0: '0x12' })).error).to.be.a('string');
    expect(parseLogsRequest(new URLSearchParams({ chainId: '5042', address: `0x${'11'.repeat(20)}`, fromBlock: '-1', topic0: topic })).error).to.be.a('string');
  });
});
