const fs = require('fs');
const path = require('path');

async function deploymentContext(hre) {
  const expected = { arcMainnet: 5042, arcTestnet: 5042002, hardhat: 31337, localhost: 31337 }[hre.network.name];
  const actual = Number((await hre.ethers.provider.getNetwork()).chainId);
  if (!expected || expected !== actual) throw new Error(`Unexpected deployment network: ${hre.network.name} / ${actual}`);
  const file = path.join(__dirname, '..', 'deployments', `${hre.network.name}.json`);
  const manifest = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : null;
  if (manifest && manifest.chainId !== actual) throw new Error('Deployment manifest chain mismatch');
  return { chainId: actual, manifest };
}

function sameAddress(a, b) {
  return typeof a === 'string' && typeof b === 'string' && a.toLowerCase() === b.toLowerCase();
}

// A recorded contract may be replaced only when the manifest already archives it under `legacy`
// (so the app keeps reading its history) and the operator opts in with ARCANUM_REDEPLOY=1.
async function requireMissing(hre, keys) {
  const context = await deploymentContext(hre);
  const redeploy = process.env.ARCANUM_REDEPLOY === '1';
  for (const key of keys) {
    const entry = context.manifest?.[key];
    if (!entry) continue;
    const code = await hre.ethers.provider.getCode(entry.address);
    if (code === '0x') throw new Error(`${key} is recorded at ${entry.address} but has no code; investigate before deploying`);
    const archived = sameAddress(context.manifest?.legacy?.[key]?.address, entry.address);
    if (archived && redeploy) {
      console.log(`${key} at ${entry.address} is archived as legacy; deploying its replacement.`);
      continue;
    }
    if (archived) throw new Error(`${key} already deployed at ${entry.address} (archived as legacy); refusing duplicate deployment unless ARCANUM_REDEPLOY=1`);
    throw new Error(`${key} already deployed at ${entry.address}; refusing duplicate deployment`);
  }
  return context;
}

async function groupRegistry(hre) {
  const { manifest } = await deploymentContext(hre);
  const address = process.env.NEXT_PUBLIC_CONTRACT_ADDRESS || manifest?.messenger?.address;
  if (!address || !hre.ethers.isAddress(address)) throw new Error('A valid Messenger address on the selected chain is required');
  const { verifyCode } = require('./audit-mainnet');
  await verifyCode(hre.ethers.provider, hre.artifacts, 'ArcanumMessenger', address);
  return address;
}

module.exports = { deploymentContext, requireMissing, groupRegistry };
