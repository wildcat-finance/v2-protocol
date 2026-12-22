import { createPublicClient, createTestClient, createWalletClient, custom, http, type Address, type WalletClient, type TestClient, type PublicClient } from 'viem'
import { requireMatch } from './checks'

function endpoint(chainId: number) {
  requireMatch(__REHEARSAL_SESSION__ && location.origin === 'http://127.0.0.1:5199', 'Start the local rehearsal server.')
  return location.origin + '/fork/' + chainId
}

export async function forkControl(chainId: number, method: 'rehearsal_info' | 'rehearsal_reset') {
  const response = await fetch(endpoint(chainId), {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ id: 1, jsonrpc: '2.0', method, params: [] }),
  })
  const reply = await response.json()
  requireMatch(Number.isSafeInteger(reply.result), reply.error?.message || 'Local fork unavailable.')
  return Number(reply.result)
}

export function forkClients(chainId: number): { test: TestClient; wallet: WalletClient; client: PublicClient } {
  const transport = http(endpoint(chainId), { retryCount: 0, timeout: 75_000 })
  return {
    test: createTestClient({ mode: 'anvil', transport }),
    client: createPublicClient({ transport, cacheTime: 0, pollingInterval: 250, ccipRead: false }),
    wallet: createWalletClient({ transport }),
  }
}

export async function withForkAccount<T>(chainId: number, account: Address, action: (wallet: WalletClient) => Promise<T>) {
  const { test, client } = forkClients(chainId)
  const wallet = createWalletClient({ transport: custom({
    request({ method, params }) {
      if (method === 'eth_accounts') return Promise.resolve([account])
      return client.request({ method, params })
    },
  }, { retryCount: 0 }) })
  await test.impersonateAccount({ address: account })
  try {
    await test.setBalance({ address: account, value: 10n ** 20n })
    return await action(wallet)
  } finally {
    await test.stopImpersonatingAccount({ address: account })
  }
}
