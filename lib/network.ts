// Which Arc network the app talks to. Production is always mainnet; a Vercel preview can set
// NEXT_PUBLIC_ARCANUM_NETWORK=testnet (Preview scope only) to run the whole app against the
// testnet suite in deployments/arcTestnet.json. Read at build time: changing it needs a redeploy.

export type ArcanumNetwork = 'mainnet' | 'testnet';

export function resolveArcanumNetwork(value: string | undefined): ArcanumNetwork {
  return value?.trim().toLowerCase() === 'testnet' ? 'testnet' : 'mainnet';
}

export const arcanumNetwork: ArcanumNetwork = resolveArcanumNetwork(process.env.NEXT_PUBLIC_ARCANUM_NETWORK);
export const isArcTestnet = arcanumNetwork === 'testnet';
