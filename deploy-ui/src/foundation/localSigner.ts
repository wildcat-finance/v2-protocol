import {
  createPublicClient, hexToBytes, http, isAddress, isHex, keccak256,
  type Address, type Hex, type PublicClient,
} from 'viem'
import { sendRawTransaction } from 'viem/actions'
import type { BatchRequest } from './signing'
import type { Plan } from './plan'
import { endpoints } from './endpoints'

export function publicRpc(chainId: number): PublicClient {
  const endpoint = endpoints[chainId]
  if (!endpoint) throw new Error('Unsupported network.')
  return createPublicClient({
    transport: http(endpoint, { retryCount: 0, fetchOptions: { credentials: 'omit', referrerPolicy: 'no-referrer' } }),
    cacheTime: 0, ccipRead: false,
  })
}

type Reply = { address?: Address; signed?: Hex; failed?: boolean }

// Transfer the key bytes exactly once. No account or key goes into React state or the RPC client.
export class LocalSigner {
  private worker?: Worker
  private cancel?: () => void

  private request(data: BatchRequest | { key: Uint8Array<ArrayBuffer>; chainId: number }): Promise<Reply> {
    return new Promise((resolve, reject) => {
      const worker = this.worker
      const fail = () => reject(new Error('Signing stopped. Review the deployment and re-enter the key.'))
      if (!worker || this.cancel) return fail()
      this.cancel = fail
      worker.onerror = event => {
        event.preventDefault()
        this.close()
      }
      worker.onmessageerror = () => this.close()
      worker.onmessage = ({ data: response }: MessageEvent<Reply>) => {
        this.cancel = undefined
        worker.onmessage = null
        resolve(response)
      }
      worker.postMessage(data, 'key' in data ? [data.key.buffer] : [])
    })
  }

  async open(input: HTMLInputElement, chainId: number) {
    let raw = input.value.trim()
    input.value = ''
    if (!/^(0x)?[a-fA-F0-9]{64}$/.test(raw)) throw new Error('Enter a 64-digit hexadecimal private key.')
    const key = hexToBytes(('0x' + raw.slice(-64)) as Hex) as Uint8Array<ArrayBuffer>
    raw = ''
    try {
      this.worker = new Worker(new URL('./deployer.worker.ts', import.meta.url), { type: 'module' })
      const { address } = await this.request({ key, chainId })
      if (!address || !isAddress(address)) throw new Error('Invalid deployment key.')
      return address
    } finally {
      if (key.byteLength) key.fill(0)
    }
  }

  async signBatch(request: BatchRequest) {
    const { signed } = await this.request(request)
    if (!signed || !isHex(signed)) throw new Error('Signing stopped. Check the account, nonce and fee limit.')
    return signed
  }

  close() {
    this.worker?.terminate()
    this.worker = undefined
    this.cancel?.()
    this.cancel = undefined
  }
}

export type LocalApproval = {
  signer: Pick<LocalSigner, 'signBatch'>
  maxFeePerGas: bigint
}

export async function submitLocal(
  client: PublicClient, approval: LocalApproval, plan: Plan, index: number, gas: bigint,
) {
  const { maxFeePerGas, signer } = approval
  const [nonce, pending, tip] = await Promise.all([
    client.getTransactionCount({ address: plan.deployer, blockTag: 'latest' }),
    client.getTransactionCount({ address: plan.deployer, blockTag: 'pending' }),
    client.estimateMaxPriorityFeePerGas(),
  ])
  if (nonce !== pending) throw new Error('Wait for pending transactions on this deployment wallet to settle.')
  if (tip > maxFeePerGas) throw new Error('Network fees exceeded the approved limit. Review again.')
  const signed = await signer.signBatch({
    digest: plan.digest, index, nonce, gas, maxFeePerGas, maxPriorityFeePerGas: tip,
  })
  const hash = keccak256(signed)
  try {
    const submitted = await sendRawTransaction(client, { serializedTransaction: signed })
    if (submitted !== hash) throw new Error()
  } catch {
    // Do not print a transport error containing the signed payload.
    throw new Error('Broadcast unconfirmed. Check this transaction before retrying: ' + hash)
  }
  return hash
}
