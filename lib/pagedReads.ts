'use client';

import { useQuery } from '@tanstack/react-query';
import { toFunctionSelector, type Abi, type PublicClient } from 'viem';
import { usePublicClient } from 'wagmi';
import { arcNetwork } from './chain';
import { withRpcRetry } from './rpc';

// Mailbox and group lists grow without bound onchain, and anyone can append to another account's
// inbox (for the message fee) or group list. Reading them with the unpaginated getters
// (getInbox/getOutbox/getGroupsFor) lets a spammer push that single eth_call past RPC gas limits.
// These helpers read the count first and then only the newest items, in small pages.
// Olympix BugPoCer report, findings 6.2.1 and 6.2.2.

/** Items per eth_call. Messages can be 4096 bytes each, so pages stay small to keep each call's gas low. */
export const MAILBOX_PAGE_SIZE = 25n;
/** Newest messages loaded per mailbox (inbox or outbox). */
export const MAX_RECENT_MESSAGES = 200n;
/** Newest groups loaded per account. */
export const MAX_RECENT_GROUPS = 50n;

type ReadContractParams = Parameters<PublicClient['readContract']>[0];

export type RecentPagedRead = {
  address: `0x${string}`;
  abi: Abi | readonly unknown[];
  account: `0x${string}`;
  countFunction: string;
  pageFunction: string;
  max?: bigint;
  pageSize?: bigint;
};

async function read<T>(client: PublicClient, address: `0x${string}`, abi: RecentPagedRead['abi'], functionName: string, args: readonly unknown[]) {
  return withRpcRetry(() => client.readContract({ address, abi, functionName, args } as unknown as ReadContractParams)) as Promise<T>;
}

/** Returns the newest `max` items (oldest first) of a list exposed as `count(account)` + `page(account, offset, limit)`. */
export async function readRecentPaged<T>(client: PublicClient, options: RecentPagedRead): Promise<T[]> {
  const { address, abi, account, countFunction, pageFunction } = options;
  const max = options.max ?? MAX_RECENT_MESSAGES;
  const pageSize = options.pageSize ?? MAILBOX_PAGE_SIZE;

  const count = await read<bigint>(client, address, abi, countFunction, [account]);
  if (count === 0n || max === 0n) return [];

  const start = count > max ? count - max : 0n;
  const offsets: bigint[] = [];
  for (let offset = start; offset < count; offset += pageSize) offsets.push(offset);

  const pages = await Promise.all(offsets.map((offset) => {
    const remaining = count - offset;
    const limit = remaining < pageSize ? remaining : pageSize;
    return read<readonly T[]>(client, address, abi, pageFunction, [account, offset, limit]);
  }));
  return pages.flatMap((page) => [...page]);
}

export type MailboxContract = { address: `0x${string}`; abi: RecentPagedRead['abi'] };

/** Inbox and outbox of a Messenger-style contract (ArcanumMessenger, ArcanumAgents), read with the paged getters. */
export async function readRecentMailbox<T>(client: PublicClient, contract: MailboxContract, account: `0x${string}`) {
  const [inbox, outbox] = await Promise.all([
    readRecentPaged<T>(client, { ...contract, account, countFunction: 'getInboxCount', pageFunction: 'getInboxPage' }),
    readRecentPaged<T>(client, { ...contract, account, countFunction: 'getOutboxCount', pageFunction: 'getOutboxPage' }),
  ]);
  return { inbox, outbox };
}

/**
 * Drop-in replacement for two `useReadContract` calls on getInbox/getOutbox.
 * Returns the same `{ data, refetch, isFetching }` shape for each mailbox.
 */
export function useRecentMailbox<T>(contract: MailboxContract, account: `0x${string}` | undefined, enabled: boolean) {
  const client = usePublicClient({ chainId: arcNetwork.id });
  const query = useQuery({
    queryKey: ['arcanum-mailbox', contract.address, account],
    enabled: Boolean(enabled && client && account),
    queryFn: () => readRecentMailbox<T>(client as PublicClient, contract, account as `0x${string}`),
  });
  const refetch = query.refetch;
  return {
    inbox: { data: query.data?.inbox, refetch, isFetching: query.isFetching },
    outbox: { data: query.data?.outbox, refetch, isFetching: query.isFetching },
  };
}

/**
 * True when the deployed bytecode dispatches the given function. Solidity's dispatcher compares the call's selector
 * with a PUSH4 of each external function's selector, so a missing selector means the function does not exist.
 */
export async function contractHasFunction(client: PublicClient, address: `0x${string}`, signature: string) {
  const code = await withRpcRetry(() => client.getCode({ address }));
  if (!code || code === '0x') throw new Error(`No contract deployed at ${address}`);
  const selector = toFunctionSelector(signature).slice(2).toLowerCase();
  return code.toLowerCase().includes(`63${selector}`);
}

/**
 * Newest group ids for an account. Uses groupCountFor/getGroupsPage when the deployed ArcanumGroups has them,
 * and falls back to getGroupsFor on the older deployment that predates them.
 * `paged` tells which path was used.
 */
export async function readRecentGroupIds(
  client: PublicClient,
  contract: MailboxContract,
  account: `0x${string}`,
): Promise<{ ids: `0x${string}`[]; paged: boolean }> {
  const paged = await contractHasFunction(client, contract.address, 'groupCountFor(address)');
  if (paged) {
    const ids = await readRecentPaged<`0x${string}`>(client, {
      ...contract,
      account,
      countFunction: 'groupCountFor',
      pageFunction: 'getGroupsPage',
      max: MAX_RECENT_GROUPS,
      pageSize: MAX_RECENT_GROUPS,
    });
    return { ids, paged };
  }
  // Older deployment: only the unbounded getter exists. Redeploying ArcanumGroups removes this path.
  const ids = await read<readonly `0x${string}`[]>(client, contract.address, contract.abi, 'getGroupsFor', [account]);
  return { ids: ids.slice(-Number(MAX_RECENT_GROUPS)), paged };
}
