// End-to-end check of the 30-day dispute timeout split (claimTimeoutSplit) with a controllable clock.
//
// Arc testnet cannot fast-forward 30 days, so this runs on a local Hardhat chain only:
//
//   1. Real testnet state (recommended after the testnet deploy): fork Arc testnet and split a
//      dispute that was opened on testnet through the app.
//        npx hardhat node --fork https://rpc.testnet.arc.io
//        ESCROW_ID=<id> npx hardhat run scripts/e2e-timeout-split.js --network localhost
//      The escrow address comes from deployments/arcTestnet.json (override with ESCROW_ADDRESS).
//      The caller (payer by default, ESCROW_CALLER=provider for the other side) is impersonated on
//      the fork: no private key is needed and nothing is sent to the real testnet.
//
//   2. Self-contained: without ESCROW_ID the script deploys a fresh suite on the local chain,
//      creates a gig, accepts a proposal, funds it and opens a dispute itself.
//        npx hardhat run scripts/e2e-timeout-split.js
//
// The script refuses to run on arcMainnet or arcTestnet.

const fs = require('fs');
const path = require('path');
const hre = require('hardhat');

const { ethers, network } = hre;
const STATUS_DISPUTED = 3n;
const STATUS_SPLIT = 4n;
const GIG_CLOSED = 2n;

function check(condition, message) {
  if (!condition) throw new Error(`FAILED: ${message}`);
  console.log(`  ok  ${message}`);
}

async function increaseTime(seconds) {
  if (seconds > 0) await network.provider.send('evm_increaseTime', [seconds]);
  await network.provider.send('evm_mine');
}

async function latestTimestamp() {
  return BigInt((await ethers.provider.getBlock('latest')).timestamp);
}

async function impersonate(address) {
  await network.provider.send('hardhat_impersonateAccount', [address]);
  await network.provider.send('hardhat_setBalance', [address, '0x56BC75E2D63100000']); // 100 USDC for gas
  return ethers.getSigner(address);
}

async function freshDispute() {
  const [creator, responder, arbiter] = await ethers.getSigners();
  const board = await (await ethers.getContractFactory('ArcanumGigBoard')).deploy();
  await board.waitForDeployment();
  const escrow = await (await ethers.getContractFactory('ArcanumEscrow')).deploy(await board.getAddress());
  await escrow.waitForDeployment();
  await (await board.configureEscrow(await escrow.getAddress())).wait();

  // An odd amount, so the payer must receive the extra unit.
  const amount = ethers.parseEther('3') + 1n;
  const termsHash = ethers.id('e2e timeout split terms');
  await (await board.connect(creator).createGig(0, 0, 'E2E split', 'Timeout split end-to-end check.', amount)).wait();
  const gigId = (await board.gigCount()) - 1n;
  await (await board.connect(responder).startConversation(gigId, 'hello')).wait();
  const conversationId = (await board.conversationCount()) - 1n;
  await (await board.connect(responder).proposeTerms(conversationId, amount, 7, arbiter.address, termsHash, 'note')).wait();
  const proposalId = (await board.proposalCount()) - 1n;
  await (await board.connect(creator).acceptProposal(proposalId)).wait();
  await (await escrow.connect(creator).fundProposal(proposalId, { value: amount })).wait();
  const escrowId = (await escrow.escrowCount()) - 1n;
  await (await escrow.connect(responder).openDispute(escrowId, ethers.id('evidence'), 'ipfs://evidence')).wait();
  console.log(`Deployed a local suite: board ${await board.getAddress()}, escrow ${await escrow.getAddress()}, escrow #${escrowId} disputed.`);
  return { escrow, board, escrowId };
}

async function forkedDispute() {
  const escrowId = BigInt(process.env.ESCROW_ID);
  let address = process.env.ESCROW_ADDRESS;
  if (!address) {
    const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'deployments', 'arcTestnet.json'), 'utf8'));
    address = manifest.escrow.address;
  }
  if ((await ethers.provider.getCode(address)) === '0x') {
    throw new Error(`No contract at ${address}. Start the node with --fork https://rpc.testnet.arc.io and pass --network localhost.`);
  }
  const escrow = await ethers.getContractAt('ArcanumEscrow', address);
  const board = await ethers.getContractAt('ArcanumGigBoard', await escrow.GIG_BOARD());
  console.log(`Using escrow ${address} (board ${await board.getAddress()}), escrow #${escrowId}.`);
  return { escrow, board, escrowId };
}

async function main() {
  if (['arcMainnet', 'arcTestnet'].includes(network.name)) {
    throw new Error('Run this on a local Hardhat chain (hardhat or localhost); it moves the clock with evm_increaseTime.');
  }

  // A fresh fork of Arc testnet answers calls only after one block is mined on top of it
  // ("No known hardfork for execution on historical block").
  if (process.env.ESCROW_ID) await network.provider.send('evm_mine');
  const { escrow, board, escrowId } = process.env.ESCROW_ID ? await forkedDispute() : await freshDispute();
  const item = await escrow.getEscrow(escrowId);
  check(item.status === STATUS_DISPUTED, `escrow #${escrowId} is Disputed`);

  const callerRole = process.env.ESCROW_CALLER === 'provider' ? 'provider' : 'payer';
  const caller = await impersonate(item[callerRole]);
  const timeout = await escrow.DISPUTE_TIMEOUT();
  check(timeout === 30n * 24n * 60n * 60n, 'DISPUTE_TIMEOUT is 30 days');

  const openedAt = BigInt(await escrow.disputeOpenedAt(escrowId));
  const expiresAt = openedAt + timeout;
  const now = await latestTimestamp();
  if (now + 1n < expiresAt) {
    await increaseTime(Number(expiresAt - now - 5n));
    let reverted = false;
    try {
      await escrow.connect(caller).claimTimeoutSplit.staticCall(escrowId);
    } catch (error) {
      reverted = String(error.message).includes('DISPUTE_TIMEOUT_ACTIVE');
    }
    check(reverted, 'claimTimeoutSplit reverts with DISPUTE_TIMEOUT_ACTIVE just before 30 days');
  }
  await increaseTime(Number(expiresAt > (await latestTimestamp()) ? expiresAt - (await latestTimestamp()) : 0n));

  const providerShare = item.amount / 2n;
  const payerShare = item.amount - providerShare;
  const before = {
    payer: await ethers.provider.getBalance(item.payer),
    provider: await ethers.provider.getBalance(item.provider),
    payerPending: await escrow.pendingWithdrawals(item.payer),
    providerPending: await escrow.pendingWithdrawals(item.provider),
  };

  const tx = await escrow.connect(caller).claimTimeoutSplit(escrowId);
  const receipt = await tx.wait();
  const gas = receipt.gasUsed * receipt.gasPrice;
  console.log(`claimTimeoutSplit by the ${callerRole}: tx ${receipt.hash}, gas ${receipt.gasUsed}`);

  const received = async (who) => {
    const delta = (await ethers.provider.getBalance(item[who])) - before[who];
    const credited = (await escrow.pendingWithdrawals(item[who])) - before[`${who}Pending`];
    return delta + (who === callerRole ? gas : 0n) + credited;
  };

  check((await escrow.getEscrow(escrowId)).status === STATUS_SPLIT, 'escrow status is Split (4)');
  check(await received('payer') === payerShare, `payer received ${ethers.formatEther(payerShare)} USDC (paid or credited)`);
  check(await received('provider') === providerShare, `provider received ${ethers.formatEther(providerShare)} USDC (paid or credited)`);
  check((await board.getGig(item.gigId)).status === GIG_CLOSED, `gig #${item.gigId} is closed`);

  const event = receipt.logs.map((log) => {
    try { return escrow.interface.parseLog(log); } catch { return null; }
  }).find((parsed) => parsed?.name === 'DisputeTimedOut');
  check(Boolean(event) && event.args.payerAmount === payerShare && event.args.providerAmount === providerShare,
    'DisputeTimedOut(escrowId, payerAmount, providerAmount) emitted');

  let settledAgain = false;
  try {
    await escrow.connect(caller).claimTimeoutSplit.staticCall(escrowId);
    settledAgain = true;
  } catch {
    // expected: the escrow is no longer disputed
  }
  check(!settledAgain, 'a second split is impossible');
  console.log('Timeout split end-to-end check passed.');
}

main().catch((error) => {
  console.error(error.message || error);
  process.exitCode = 1;
});
