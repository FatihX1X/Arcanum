// Read-only access to an earlier Arcanum suite. After a redeploy the old Messenger, Agents, Groups,
// BulkSender, GigBoard and Escrow keep their history; the app reads it with the current ABIs (every
// read function it uses exists on both suites) and labels it as the old version. Nothing is written there.

export type LegacyContractKey = 'messenger' | 'agents' | 'groups' | 'bulkSender' | 'gigBoard' | 'escrow';
export type LegacyEntry = { address: `0x${string}`; blockNumber: bigint };
type ManifestEntry = { readonly address: string; readonly blockNumber: bigint | number };

const addressPattern = /^0x[0-9a-fA-F]{40}$/;

/**
 * Legacy entries the app should read: valid addresses that differ from the live contract of the same key.
 * An entry that still equals the live address (the manifest before a redeploy) is skipped, so the same
 * contract is never read twice. An empty legacy section leaves the app exactly as it was.
 */
export function selectLegacyDeployments(
  current: Partial<Record<LegacyContractKey, ManifestEntry>>,
  legacy: Partial<Record<LegacyContractKey, ManifestEntry>> | undefined,
): Partial<Record<LegacyContractKey, LegacyEntry>> {
  const selected: Partial<Record<LegacyContractKey, LegacyEntry>> = {};
  for (const [key, entry] of Object.entries(legacy ?? {}) as Array<[LegacyContractKey, ManifestEntry | undefined]>) {
    if (!entry || !addressPattern.test(entry.address)) continue;
    const live = current[key]?.address;
    if (live && live.toLowerCase() === entry.address.toLowerCase()) continue;
    selected[key] = { address: entry.address as `0x${string}`, blockNumber: BigInt(entry.blockNumber) };
  }
  return selected;
}

/** Stable React key and history id for an item that may come from the live or the legacy suite. */
export function sourceKey(legacy: boolean | undefined, id: bigint | string) {
  return `${legacy ? 'legacy' : 'live'}-${id.toString()}`;
}
