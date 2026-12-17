import {
  arcMainnet,
  transactionUrl as explorerTransactionUrl,
} from 'arcanum-chat-sdk';
import { defineChain } from 'viem';
import { isArcTestnet } from './network';

export const arcTestnet = defineChain({
  id: 5042002,
  name: 'Arc Testnet',
  nativeCurrency: { decimals: 18, name: 'USDC', symbol: 'USDC' },
  rpcUrls: {
    default: { http: ['https://rpc.testnet.arc.io'] },
    public: { http: ['https://rpc.testnet.arc.io'] },
  },
  blockExplorers: { default: { name: 'ArcScan', url: 'https://explorer.testnet.arc.io' } },
  testnet: true,
});

/** The chain the app reads and writes on: Arc mainnet, or Arc testnet in a testnet preview build. */
export const arcNetwork = isArcTestnet ? arcTestnet : arcMainnet;

export function arcAddEthereumChainParams() {
  return {
    chainId: `0x${arcNetwork.id.toString(16)}`,
    chainName: arcNetwork.name,
    nativeCurrency: arcNetwork.nativeCurrency,
    rpcUrls: [...arcNetwork.rpcUrls.default.http],
    blockExplorerUrls: [arcNetwork.blockExplorers.default.url],
  };
}

export function transactionUrl(
  hash: string,
  chain: { blockExplorers?: { default: { url: string } } } = arcNetwork,
) {
  return explorerTransactionUrl(hash, chain);
}
