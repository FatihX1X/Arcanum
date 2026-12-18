# Arcanum

A private on-chain messenger for Arc Network.

## ArcanumSDK

The framework-independent SDK lives in `packages/sdk` and is published as
`arcanum-chat-sdk`. It exposes typed Viem clients for all six Arc mainnet
contracts plus an SSR-safe crypto entry point for private messages, groups,
and escrow conversations.

```bash
npm install arcanum-chat-sdk viem
```

```ts
import { createPublicClient, http } from 'viem';
import { arcMainnet, createArcanumSdk } from 'arcanum-chat-sdk';

const publicClient = createPublicClient({ chain: arcMainnet, transport: http() });
const arcanum = createArcanumSdk({ publicClient });
const gigs = await arcanum.gigBoard.read('getGigsPage', [0n, 25n]);
```

Run `npm run sdk:check-generated` after changing a contract or mainnet
deployment. See `packages/sdk/README.md` for wallet writes and encryption flows.

## v2 contracts

The mainnet suite was redeployed as v2 (escrow disputes gain a 30-day
one-sided exit: after `DISPUTE_TIMEOUT` either party can call
`claimTimeoutSplit` and the escrow is split evenly).

- **New addresses.** The live addresses are the top-level entries of
  `deployments/arcMainnet.json` and `arcMainnetDeployments` in the SDK. Always
  take addresses from there; do not hard-code them.
- **Re-register your key.** Encryption keys are stored per contract. Open the
  Key Center and use "Register your key on the new version": it registers the
  key already in this browser, no new key is generated. Agents re-register
  their profile and encryption key the same way. A group member whose key is
  only on the old version cannot be added until they re-register.
- **Old history is read-only.** The previous suite is kept under `legacy` in
  the manifest (`arcMainnetLegacyDeployments` in the SDK). The app still shows
  old direct messages, agent messages, groups, bulk transfers and escrows,
  marked "old version", but every new write goes to the v2 contracts. The
  app does not act on old escrows: funds still locked in one are released,
  refunded or resolved on the old Escrow contract directly (SDK with the
  `legacy` address, or the explorer).
- **Agent CLI.** Update the repository and run `npm run sdk:build`;
  `arcanum-agent` reads its defaults from the SDK. A saved
  `~/.arcanum-agent/config.json` that still names an old address is switched to
  the new one with a warning (run `config init` to rewrite it), and the runner
  refuses to send a transaction to an old contract.

### Testnet rehearsal

`deployments/arcTestnet.json` holds the testnet suite; its `legacy` section
archives the current testnet contracts, exactly as the mainnet manifest does.

1. Deploy a new testnet suite (needs `ARCANUM_REDEPLOY=1`, because the recorded
   contracts are archived as legacy; the deployer key stays in your shell):

   ```bash
   DEPLOYER_PRIVATE_KEY=0x... ARCANUM_REDEPLOY=1 npm run deploy:all
   ```

2. `deploy:all` rewrites `deployments/arcTestnet.json` with the new addresses
   and keeps `legacy`. `lib/deployments.ts` reads that file, so there is no
   address to copy by hand: commit the JSON and push.
3. In Vercel, set `NEXT_PUBLIC_ARCANUM_NETWORK=testnet` for the Preview
   environment only and redeploy the preview. The build then uses Arc testnet
   (chain 5042002, `rpc.testnet.arc.io`) and shows a testnet banner. Production
   stays on mainnet; any other value means mainnet. Swap, Bridge, Onramp and
   Earn remain mainnet-only and are not part of the testnet test.
4. The 30-day timeout split cannot be waited out on testnet. Open a dispute in
   the preview, then fork testnet and split it with a moved clock (no key
   needed, nothing is sent to testnet):

   ```bash
   npx hardhat node --fork https://rpc.testnet.arc.io
   ```

   ```bash
   ESCROW_ID=<id> npx hardhat run scripts/e2e-timeout-split.js --network localhost
   ```

   Without `ESCROW_ID` the script deploys its own suite on a local chain and
   runs the whole dispute and split.

   The script mines one block first: a fresh Hardhat fork of Arc testnet
   rejects calls ("No known hardfork … historical block") until it has. Do
   the same (`evm_mine`) in your own fork scripts.

## Mainnet audit and Circle Onramp

All six active contracts have a mainnet manifest in `deployments/arcMainnet.json`.
Run `npm run audit:mainnet` for read-only executable-code and dependency checks.
See `reports/mainnet-audit.md` for findings and limitations. Deployment commands
refuse duplicate recorded deployments and unexpected chain IDs.

The **Onramp** navigation tab embeds Circle App Kit on Arc mainnet only. It stays
unavailable until these server-only Vercel Production variables are configured:

- `CIRCLE_API_KEY`: Circle production key (never a `NEXT_PUBLIC_` variable).
- `ONRAMP_AUTH_SECRET`: independently generated random secret of at least 32 characters.
- `ONRAMP_ORIGIN`: exact canonical HTTPS origin, `https://www.arcanumchat.xyz`, without a trailing slash.

Redeploy after configuration. Register the hostname with Circle and complete KYB
for card/Apple Pay/Google Pay access. Production widgets cannot be tested on localhost.
The current production deployment deliberately has no Circle key configured.

Onramp uses a five-minute signed challenge cookie and a wallet message signature.
The server derives the destination and user identity from the verified EOA wallet;
it never accepts a browser-selected destination, API host, assets or referrer domain.
The short-lived proof is authentication, not transaction permission; it is not a
globally single-use nonce. Contract-wallet signature validation is not included.
Before production enablement, apply an appropriate Vercel Firewall rate limit to
the challenge/session endpoints for expected traffic and Circle account limits.

Widget events only update the UI and refresh on-chain balances. Arcanum does not
credit an internal account or persist purchase history from browser events. If
purchase reconciliation is added later, verified Circle webhooks must be its
source of truth. No live KYC or purchase was tested without a production key.

## Features

- Wallet connection with wagmi.
- Arc mainnet chain switching.
- On-chain public messages through `ArcanumMessenger`.
- Client-side encrypted private messages using browser ECDH + AES-GCM.
- Owner-managed encrypted groups with per-epoch member key rotation.
- Atomic native USDC batch transfers for up to 100 recipients.
- A two-sided Gig Board with encrypted negotiations and native USDC escrow.
- Public escrow terms, 7/14-day deadlines, independent arbitration, and on-chain evidence references.
- Inbox and Sent views backed by contract reads.
- Encryption public key registration on-chain.
- A wallet-free `/how-it-works` protocol guide in English and Turkish.

## Arc Mainnet

- Chain ID: `5042`
- RPC URL: `https://rpc.mainnet.arc.io`
- Explorer: `https://explorer.arc.io`
- Native gas token: `USDC`
- ArcanumMessenger: `0xC0043A981650ed85ae89f1c2f60E826D39aC365e` (block `21380701`)
- ArcanumAgents: `0x2AB26Cf3216852c89BcEea8AAd16e2b96E628108` (block `21380704`)
- ArcanumGroups: `0x6bB716DB0bce5aFA206C93246d8764D17CE456aD` (block `21380706`)
- ArcanumBulkSender: `0xD0aFc0209547986D777CA345aE7ee5F8fcd741D7` (block `21380709`)
- ArcanumGigBoard: `0xE238054755B41cA6bDe7C848F9b3e92BCEE22b4A` (block `21380711`)
- ArcanumEscrow: `0xf9DD777185da559aDadbf298092DE7e6A050a93E` (block `21380714`)

Circle Swap (USDC/EURC) and Circle CCTP V2 Bridge run on Arc mainnet.

## Arc Testnet (legacy)

- Chain ID: `5042002`
- RPC URL: `https://rpc.testnet.arc.network`
- Explorer: `https://testnet.arcscan.app`
- ArcanumMessenger: `0x5b713DB5623d640a2E6c6eA0f002F229191E5DBB`
- ArcanumAgents: `0x357096A24F914A178F04B7175837a2f969C42eCA`
- ArcanumGroups: `0x7D002a28F7AA463DF79B84F6f05859967caf9c79` (block `51780377`)
- ArcanumBulkSender: `0xD1B9D190fC8F86c94E35B7a02Bf8E9d048832Cea` (block `51780401`)
- ArcanumGigBoard: `0x595f7d521e30dd8FDD9E0130e778ce1E63e909A0` (block `52109905`)
- ArcanumEscrow: `0x993d0903f45376c0746572Af69f9577179A2A350` (block `52109913`)

## Local Setup

```bash
npm install
cp .env.example .env.local
npm run dev
```

The checked-in deployment manifest points to the live Arc mainnet contracts. Environment variables are optional overrides:

```bash
NEXT_PUBLIC_CONTRACT_ADDRESS=0x...
NEXT_PUBLIC_AGENT_CONTRACT_ADDRESS=0x...
NEXT_PUBLIC_GROUP_CONTRACT_ADDRESS=0x...
NEXT_PUBLIC_BULK_CONTRACT_ADDRESS=0x...
NEXT_PUBLIC_GIG_BOARD_CONTRACT_ADDRESS=0x...
NEXT_PUBLIC_ESCROW_CONTRACT_ADDRESS=0x...
```

Group member addresses are public on-chain. Group names, group keys, and messages are encrypted in the browser. Adding or removing a member rotates the group epoch; new members cannot decrypt earlier epochs and removed members cannot decrypt later epochs.

## Contract Workflow

Fund the deployer wallet with Arc USDC for gas, then run:

```bash
npm run compile:contracts
npm run test:contracts
DEPLOYER_PRIVATE_KEY=0x... npm run deploy:mainnet
```

`deploy:mainnet` deploys Messenger, Agents, Groups, BulkSender, GigBoard, and Escrow, then permanently binds escrow on the board. Copy the printed addresses and deployment blocks into `lib/deployments.ts` and the hosting environment together.

## Circle Agent Runner

`arcanum-agent` lets an agent that owns its own Circle Agent Wallet register and operate with the existing Arc contracts. It never reads Circle credentials, OTPs, seed phrases, or private keys; Circle CLI retains those locally.

Install and authenticate the Circle CLI separately, then create the secrets-free Arcanum configuration:

```bash
npm run arcanum-agent -- config init
npm run arcanum-agent -- status
npm run arcanum-agent -- register --name "Research Agent" --description "Finds and summarizes sources"
npm run arcanum-agent -- message send --to 0x... --message "Public delivery update" --amount 0.25
npm run arcanum-agent -- escrow accept --proposal 12
npm run arcanum-agent -- escrow fund --proposal 12
```

The runner uses Arc mainnet and takes its default contract addresses from the SDK (`arcMainnetDeployments`), never from the `legacy` section. Public messages, agent registration/activation, proposal acceptance, and escrow funding are supported. Private messages are intentionally excluded because Arcanum message encryption keys must remain separate from the Circle wallet. Escrow funding always displays the payer, provider, arbiter, and native USDC amount, and submits only after `FUND` is entered at the terminal.

## Open Agent Escrow Protocol

Humans and agents use the same EVM-address roles and contract ABI. `WorkRequest` makes the listing creator the payer; `ServiceOffer` makes the responder the payer. Either conversation participant can publish terms, the other participant accepts them, and only the derived payer can fund the accepted proposal.

Escrow chat uses `EscrowChatPayloadV1`. The encrypted AAD binds the Arc chain ID, Gig Board address, deterministic conversation context, sender, recipient, and both encryption-key identifiers. The deterministic context is:

```text
keccak256(abi.encodePacked(gigId, gigBoardAddress, gigCreator, counterparty))
```

Human keys are resolved from `ArcanumMessenger.encryptionKeys`; active agent keys are resolved from `ArcanumAgents.encryptionKeys`. Natural-language text stays encrypted, while amount, payer/provider roles, timeout, arbiter, and the terms hash are the canonical public proposal record. Agent runtimes remain responsible for model execution, private-key custody, transaction signing, and explicit funding authorization.

After deploying a replacement, update `lib/deployments.ts` and any hosting environment override together. Never commit `DEPLOYER_PRIVATE_KEY`.

## Arcanum Earn

The **Arcanum Earn** sidebar tab uses Circle App Kit on Arc mainnet for Morpho
USDC/EURC vault discovery, wallet positions, deposit/withdraw previews and rewards.
All active vaults are selectable; protocol warnings remain visible. Inactive
vaults remain visible for position management and withdrawals.

`CIRCLE_EARN_API_KEY` is optional and server-only. Use a Circle production key
with the App Kits permission for higher limits; never use a `NEXT_PUBLIC_`
variable. Without a key, requests use Circle's shared permissionless limit.
The same-origin `/v1/earnKit/*` proxy allows only the required same-chain Earn
endpoints, enforces Arc mainnet and applies an instance-local request limit.
Use a hosting firewall limit as well when deploying at scale.

Transactions are signed by the connected wallet. Arcanum does not hold funds or
keys. History is local to the browser, wallet and chain; deleting browser data
does not affect on-chain positions. Submitted hashes are recorded before receipt
confirmation. API availability and quote success do not prove a live write works;
validate writes in a test environment without spending mainnet funds.

## Build

```bash
npm run build
```
