import { arcMainnetDeployments, arcMainnetLegacyDeployments } from 'arcanum-chat-sdk/contracts';
import arcTestnetManifest from '../deployments/arcTestnet.json';
import { selectLegacyDeployments, type LegacyContractKey } from './legacy';
import { isArcTestnet } from './network';

export const zeroAddress = '0x0000000000000000000000000000000000000000' as const;

type DeploymentEntry = { address: `0x${string}`; blockNumber: bigint };
type ManifestEntry = { address: string; blockNumber: number };

function entry(value: ManifestEntry): DeploymentEntry {
  if (!/^0x[0-9a-fA-F]{40}$/.test(value.address)) throw new Error(`Invalid testnet deployment address ${value.address}`);
  return { address: value.address as `0x${string}`, blockNumber: BigInt(value.blockNumber) };
}

/** Testnet suite, from deployments/arcTestnet.json (written by `deploy:all`). Used only by a testnet preview build. */
export const arcTestnetDeployments = {
  chainId: arcTestnetManifest.chainId,
  messenger: entry(arcTestnetManifest.messenger),
  agents: entry(arcTestnetManifest.agents),
  groups: entry(arcTestnetManifest.groups),
  bulkSender: entry(arcTestnetManifest.bulkSender),
  gigBoard: entry(arcTestnetManifest.gigBoard),
  escrow: entry(arcTestnetManifest.escrow),
};

const arcTestnetLegacyDeployments = (arcTestnetManifest as { legacy?: Partial<Record<LegacyContractKey, ManifestEntry>> }).legacy;

export { arcMainnetDeployments };

/** The live suite for the network this build targets (mainnet unless NEXT_PUBLIC_ARCANUM_NETWORK=testnet). */
export const arcDeployments: Record<LegacyContractKey, DeploymentEntry> = isArcTestnet ? arcTestnetDeployments : arcMainnetDeployments;

/** Earlier suite read for history only; empty until a redeploy replaces a live address. */
export const legacyDeployments = selectLegacyDeployments(
  arcDeployments,
  isArcTestnet ? arcTestnetLegacyDeployments : arcMainnetLegacyDeployments,
);
