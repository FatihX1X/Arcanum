const { expect } = require('chai');
const fs = require('fs');
const Module = require('module');
const path = require('path');
const ts = require('typescript');

// Read-only access to the previous contract suite after a redeploy.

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
