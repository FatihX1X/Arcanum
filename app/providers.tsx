'use client';

import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { useState, type ReactNode } from 'react';
import type { Chain } from 'viem';
import { WagmiProvider, createConfig, http } from 'wagmi';
import { injected } from 'wagmi/connectors';
import { bridgeWagmiChains } from '../lib/bridgeChains';
import { arcNetwork } from '../lib/chain';
import { isArcTestnet } from '../lib/network';
import { rpcTransportUrl } from '../lib/rpcProxy';

// A testnet preview build adds Arc testnet; the bridge chain list only carries Arc mainnet.
const wagmiChains: [Chain, ...Chain[]] = bridgeWagmiChains.some((chain) => chain.id === arcNetwork.id)
  ? bridgeWagmiChains
  : [arcNetwork, ...bridgeWagmiChains];

const config = createConfig({
  ssr: true,
  chains: wagmiChains,
  connectors: [
    injected({
      shimDisconnect: true,
    }),
  ],
  transports: Object.fromEntries(wagmiChains.map((chain) => [
    chain.id,
    http(rpcTransportUrl(chain.id, chain.rpcUrls.default.http[0]), {
      batch: { batchSize: 20, wait: 16 },
      retryCount: 4,
      retryDelay: 500,
    }),
  ])),
});

export function Providers({ children }: { children: ReactNode }) {
  const [queryClient] = useState(() => new QueryClient({
    defaultOptions: {
      queries: {
        refetchOnWindowFocus: false,
        staleTime: 15_000,
      },
    },
  }));

  return (
    <WagmiProvider config={config}>
      <QueryClientProvider client={queryClient}>
        {isArcTestnet ? (
          <div role="status" className="sticky top-0 z-50 bg-amber-400 px-3 py-1 text-center text-xs font-semibold text-black">
            Arc Testnet preview: test contracts and test USDC only.
          </div>
        ) : null}
        {children}
      </QueryClientProvider>
    </WagmiProvider>
  );
}
