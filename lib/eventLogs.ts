import { encodeEventTopics, parseEventLogs, type Abi, type Hex, type PublicClient } from 'viem';
import { withRpcRetry } from './rpc';

// Event history for the Arcanum contracts.
//
// Arc RPC nodes refuse eth_getLogs over more than a few thousand blocks, and Arc produces about
// 170k blocks a day, so scanning from a contract's deployment block over RPC is not possible.
// The explorer's logs API has no range limit: it is tried first, through /api/history/logs.
// When the explorer is unavailable, the RPC is scanned in small windows over the most recent
// blocks only, and the result is marked incomplete so the UI can say older activity may be missing.

/** Largest block span per eth_getLogs call (the Arc RPC limit is between 5,000 and 10,000). */
export const RPC_LOG_WINDOW = 4_000n;
/** RPC fallback depth: 40 windows ≈ 160k blocks ≈ the last day on Arc. */
export const RPC_FALLBACK_WINDOWS = 40;

export type ExplorerLog = {
  address: string;
  blockNumber: string;
  data: string;
  logIndex: string;
  topics: (string | null)[];
  transactionHash: string;
  transactionIndex?: string;
};

export type EventQuery = {
  address: `0x${string}`;
  abi: Abi;
  eventName: string;
  args?: Record<string, unknown>;
  fromBlock: bigint;
};

export type DecodedEventLog = {
  eventName: string;
  args: Record<string, unknown>;
  address: `0x${string}`;
  blockNumber: bigint;
  logIndex: number;
  transactionHash: `0x${string}`;
};

export type EventLogResult = { logs: DecodedEventLog[]; complete: boolean };

const hex = /^0x[0-9a-fA-F]*$/;

function toBigInt(value: string) {
  return BigInt(value.startsWith('0x') ? value : `0x${BigInt(value).toString(16)}`);
}

/** Block windows of at most `window` blocks that end at `latest`, newest last, capped at `maxWindows`. */
export function rpcWindows(fromBlock: bigint, latest: bigint, window = RPC_LOG_WINDOW, maxWindows = RPC_FALLBACK_WINDOWS) {
  if (latest < fromBlock) return { windows: [] as Array<[bigint, bigint]>, complete: true };
  const earliest = latest - window * BigInt(maxWindows) + 1n;
  const start = fromBlock > earliest ? fromBlock : earliest;
  const windows: Array<[bigint, bigint]> = [];
  for (let from = start; from <= latest; from += window) {
    const to = from + window - 1n < latest ? from + window - 1n : latest;
    windows.push([from, to]);
  }
  return { windows, complete: start === fromBlock };
}

/** Converts an explorer (Blockscout v1) log to the RPC log shape viem decodes. */
export function normalizeExplorerLog(log: ExplorerLog) {
  return {
    address: log.address.toLowerCase() as `0x${string}`,
    blockHash: null,
    blockNumber: toBigInt(log.blockNumber),
    data: (log.data && log.data !== '0x' ? log.data : '0x') as Hex,
    logIndex: Number(toBigInt(log.logIndex || '0x0')),
    removed: false,
    topics: log.topics.filter((topic): topic is string => typeof topic === 'string' && topic.length > 0) as [Hex, ...Hex[]],
    transactionHash: log.transactionHash as `0x${string}`,
    transactionIndex: Number(toBigInt(log.transactionIndex || '0x0')),
  };
}

/** Validated parameters of a /api/history/logs request, or an error message. */
export function parseLogsRequest(params: URLSearchParams) {
  const chainId = Number(params.get('chainId'));
  const address = params.get('address') ?? '';
  const fromBlock = params.get('fromBlock') ?? '0';
  const topics = [0, 1, 2, 3].map((index) => params.get(`topic${index}`));
  if (!Number.isSafeInteger(chainId) || chainId <= 0) return { error: 'Invalid chain ID.' } as const;
  if (!/^0x[0-9a-fA-F]{40}$/.test(address)) return { error: 'Invalid address.' } as const;
  if (!/^\d+$/.test(fromBlock)) return { error: 'Invalid fromBlock.' } as const;
  if (!topics[0]) return { error: 'topic0 is required.' } as const;
  if (topics.some((topic) => topic !== null && !(hex.test(topic) && topic.length === 66))) return { error: 'Invalid topic.' } as const;
  return { chainId, address: address.toLowerCase(), fromBlock: BigInt(fromBlock), topics } as const;
}

function decode(query: EventQuery, logs: ReturnType<typeof normalizeExplorerLog>[]): DecodedEventLog[] {
  const parsed = parseEventLogs({ abi: query.abi, logs, eventName: query.eventName as never, strict: false }) as unknown as Array<DecodedEventLog & { args: Record<string, unknown> | readonly unknown[] }>;
  return parsed.map((log) => ({
    eventName: log.eventName,
    args: (log.args ?? {}) as Record<string, unknown>,
    address: log.address,
    blockNumber: log.blockNumber,
    logIndex: log.logIndex,
    transactionHash: log.transactionHash,
  }));
}

async function fromExplorer(chainId: number, query: EventQuery, topics: (Hex | null)[]) {
  const params = new URLSearchParams({ chainId: String(chainId), address: query.address, fromBlock: query.fromBlock.toString() });
  topics.forEach((topic, index) => { if (topic) params.set(`topic${index}`, topic); });
  const response = await fetch(`/api/history/logs?${params}`, { cache: 'no-store' });
  if (!response.ok) throw new Error(`Explorer logs unavailable (${response.status})`);
  const payload = await response.json() as { logs?: ExplorerLog[] };
  return decode(query, (payload.logs ?? []).map(normalizeExplorerLog));
}

async function fromRpc(client: PublicClient, query: EventQuery): Promise<EventLogResult> {
  const latest = await withRpcRetry(() => client.getBlockNumber());
  const { windows, complete } = rpcWindows(query.fromBlock, latest);
  const logs: DecodedEventLog[] = [];
  for (let index = 0; index < windows.length; index += 3) {
    const batch = await Promise.all(windows.slice(index, index + 3).map(([fromBlock, toBlock]) => withRpcRetry(() => client.getContractEvents({
      address: query.address,
      abi: query.abi,
      eventName: query.eventName as never,
      args: query.args as never,
      fromBlock,
      toBlock,
    }))));
    for (const items of batch) {
      for (const log of items as unknown as DecodedEventLog[]) {
        logs.push({
          eventName: log.eventName,
          args: (log.args ?? {}) as Record<string, unknown>,
          address: log.address,
          blockNumber: log.blockNumber,
          logIndex: log.logIndex,
          transactionHash: log.transactionHash,
        });
      }
    }
  }
  return { logs, complete };
}

/**
 * Every `eventName` log of `query.address` from `query.fromBlock`, filtered by indexed `args`.
 * Explorer first (complete history); RPC over the most recent blocks when the explorer fails.
 */
export async function fetchEventLogs(client: PublicClient, chainId: number, query: EventQuery): Promise<EventLogResult> {
  const topics = encodeEventTopics({ abi: query.abi, eventName: query.eventName as never, args: query.args as never }) as (Hex | Hex[] | null)[];
  if (!topics.some((topic) => Array.isArray(topic))) {
    try {
      return { logs: await fromExplorer(chainId, query, topics as (Hex | null)[]), complete: true };
    } catch {
      // explorer down, rate limited or behind a challenge page: fall back to recent RPC windows
    }
  }
  return fromRpc(client, query);
}
