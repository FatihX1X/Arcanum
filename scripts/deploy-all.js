const fs = require('fs');
const path = require('path');
const hre = require('hardhat');

async function deploy(name, ...args) {
  const Factory = await hre.ethers.getContractFactory(name);
  const contract = await Factory.deploy(...args);
  await contract.waitForDeployment();

  const address = await contract.getAddress();
  const receipt = await contract.deploymentTransaction().wait();
  console.log(`${name} deployed to ${address} (block ${receipt.blockNumber})`);
  return { contract, address, blockNumber: receipt.blockNumber };
}

async function main() {
  const { manifest } = await require('./deployment-safety').requireMissing(hre, ['messenger', 'agents', 'groups', 'bulkSender', 'gigBoard', 'escrow']);
  const [deployer] = await hre.ethers.getSigners();
  if (!deployer) {
    throw new Error('DEPLOYER_PRIVATE_KEY is required');
  }

  const network = await hre.ethers.provider.getNetwork();
  const chainId = Number(network.chainId);
  const balance = await hre.ethers.provider.getBalance(deployer.address);

  console.log(`Deploying Arcanum suite to ${hre.network.name} (chain ${chainId})`);
  console.log(`Deployer: ${deployer.address}`);
  console.log(`Balance: ${hre.ethers.formatEther(balance)} USDC`);

  const messenger = await deploy('ArcanumMessenger');
  const agents = await deploy('ArcanumAgents');
  const groups = await deploy('ArcanumGroups', messenger.address);
  const bulkSender = await deploy('ArcanumBulkSender');
  const gigBoard = await deploy('ArcanumGigBoard');
  const escrow = await deploy('ArcanumEscrow', gigBoard.address);

  const configureTx = await gigBoard.contract.configureEscrow(escrow.address);
  const configureReceipt = await configureTx.wait();
  console.log(`Gig Board escrow binding: ${await gigBoard.contract.escrowContract()} (tx ${configureReceipt.hash})`);

  const deployments = {
    chainId,
    network: hre.network.name,
    deployer: deployer.address,
    messenger: { address: messenger.address, blockNumber: messenger.blockNumber },
    agents: { address: agents.address, blockNumber: agents.blockNumber },
    groups: { address: groups.address, blockNumber: groups.blockNumber },
    bulkSender: { address: bulkSender.address, blockNumber: bulkSender.blockNumber },
    gigBoard: { address: gigBoard.address, blockNumber: gigBoard.blockNumber },
    escrow: { address: escrow.address, blockNumber: escrow.blockNumber },
    // The earlier suite stays readable in the app (history only); never drop it on redeploy.
    ...(manifest?.legacy ? { legacy: manifest.legacy } : {}),
  };

  const outDir = path.join(__dirname, '..', 'deployments');
  fs.mkdirSync(outDir, { recursive: true });
  const outFile = path.join(outDir, `${hre.network.name}.json`);
  fs.writeFileSync(outFile, `${JSON.stringify(deployments, null, 2)}\n`);

  console.log(`Wrote ${outFile}`);
  console.log('');
  console.log('Next steps:');
  console.log(`- Commit deployments/${hre.network.name}.json (the legacy section is kept).`);
  if (hre.network.name === 'arcTestnet') {
    console.log('- lib/deployments.ts reads deployments/arcTestnet.json; a build with NEXT_PUBLIC_ARCANUM_NETWORK=testnet uses it.');
  } else if (hre.network.name === 'arcMainnet') {
    console.log('- Run npm run sdk:generate, then npm run sdk:check-generated, and commit packages/sdk/src/generated/contracts.ts.');
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
