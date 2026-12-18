import { arcNetwork } from '@/lib/chain';
import { arcDeployments, legacyDeployments } from '@/lib/deployments';
import { parseLogsRequest, type ExplorerLog } from '@/lib/eventLogs';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

// Proxies the explorer's logs API (Blockscout v1, no block-range limit) for the Arcanum contracts
// of this build's network only, so it cannot be used as an open explorer proxy.
const explorerApi = `${arcNetwork.blockExplorers.default.url.replace(/\/$/, '')}/api`;
const pageSize = 1000;
const maximumPages = 10;
const allowedAddresses = new Set(
  [...Object.values(arcDeployments), ...Object.values(legacyDeployments)]
    .filter((entry): entry is { address: `0x${string}`; blockNumber: bigint } => Boolean(entry?.address))
    .map((entry) => entry.address.toLowerCase()),
);

type ExplorerResponse = { status?: string; message?: string; result?: ExplorerLog[] | string | null };

export async function GET(request: Request) {
  const parsed = parseLogsRequest(new URL(request.url).searchParams);
  if ('error' in parsed) return Response.json({ error: parsed.error }, { status: 400 });
  if (parsed.chainId !== arcNetwork.id) return Response.json({ error: 'Unsupported chain.' }, { status: 404 });
  if (!allowedAddresses.has(parsed.address)) return Response.json({ error: 'Unsupported contract.' }, { status: 404 });

  const seen = new Set<string>();
  const logs: ExplorerLog[] = [];
  let fromBlock = parsed.fromBlock;
  try {
    for (let page = 0; page < maximumPages; page += 1) {
      const url = new URL(explorerApi);
      url.searchParams.set('module', 'logs');
      url.searchParams.set('action', 'getLogs');
      url.searchParams.set('address', parsed.address);
      url.searchParams.set('fromBlock', fromBlock.toString());
      url.searchParams.set('toBlock', 'latest');
      const present = parsed.topics.map((topic, index) => (topic ? index : -1)).filter((index) => index >= 0);
      for (const index of present) url.searchParams.set(`topic${index}`, parsed.topics[index] as string);
      for (let a = 0; a < present.length; a += 1) {
        for (let b = a + 1; b < present.length; b += 1) url.searchParams.set(`topic${present[a]}_${present[b]}_opr`, 'and');
      }
      const response = await fetch(url, {
        cache: 'no-store',
        headers: { Accept: 'application/json' },
        signal: AbortSignal.timeout(12_000),
      });
      if (!response.ok) throw new Error(`Explorer returned ${response.status}`);
      const payload = await response.json() as ExplorerResponse;
      const result = Array.isArray(payload.result) ? payload.result : [];
      if (!Array.isArray(payload.result) && payload.status !== '0') throw new Error('Unexpected explorer response');
      for (const log of result) {
        const key = `${log.transactionHash}:${log.logIndex}`;
        if (!seen.has(key)) { seen.add(key); logs.push(log); }
      }
      if (result.length < pageSize) break;
      // A full page: continue from the last block (deduplicated above).
      const last = BigInt(result[result.length - 1].blockNumber);
      if (last <= fromBlock) break;
      fromBlock = last;
    }
  } catch {
    return Response.json({ error: 'Explorer logs are temporarily unavailable.' }, { status: 502 });
  }
  return Response.json({ logs }, { headers: { 'Cache-Control': 'no-store' } });
}
