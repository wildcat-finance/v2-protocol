import { bytesToHex, type Hex } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'
import { batcher, buildPlan, maxBatchGas, networkFor } from './plan'

export interface BatchRequest {
  digest: Hex
  index: number
  nonce: number
  gas: bigint
  maxFeePerGas: bigint
  maxPriorityFeePerGas: bigint
}

// Only the dedicated worker imports this account. Rebuild the selected batch here so the
// worker never accepts a destination, transaction value, arbitrary calldata or message.
export function createBatchSigner(key: Uint8Array, chainId: number) {
  const account = (() => {
    try {
      if (key.byteLength !== 32) throw new Error()
      if (networkFor(chainId).labs) throw new Error()
      return privateKeyToAccount(bytesToHex(key))
    } catch {
      throw new Error('Invalid deployment key.')
    } finally {
      key.fill(0)
    }
  })()
  const plan = buildPlan(chainId, account.address)
  let previous: BatchRequest | undefined
  return {
    address: account.address,
    async sign(request: BatchRequest) {
      const { index, nonce, gas, digest, maxFeePerGas, maxPriorityFeePerGas } = request
      if (digest !== plan.digest || !Number.isSafeInteger(index) || !plan.batches[index] ||
          !Number.isSafeInteger(nonce) || nonce < 0 || gas <= 0n || gas > maxBatchGas ||
          maxFeePerGas <= 0n || maxPriorityFeePerGas < 0n || maxPriorityFeePerGas > maxFeePerGas ||
          (previous && (index !== previous.index + 1 || nonce !== previous.nonce + 1 ||
            maxFeePerGas !== previous.maxFeePerGas))) {
        throw new Error('Signing stopped. Review the deployment and fee limit again.')
      }
      previous = request
      return account.signTransaction({
        chainId, type: 'eip1559', to: batcher, value: 0n, data: plan.batches[index].data,
        nonce, gas, maxFeePerGas, maxPriorityFeePerGas,
      })
    },
  }
}
