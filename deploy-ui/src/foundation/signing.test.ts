import { describe, expect, it, vi } from 'vitest'
import { hexToBytes, parseTransaction, recoverTransactionAddress, type PublicClient } from 'viem'
import { generatePrivateKey } from 'viem/accounts'
import { createBatchSigner } from './signing'
import { batcher, buildPlan, maxBatchGas } from './plan'
import { submitLocal } from './localSigner'

function setup() {
  const key = hexToBytes(generatePrivateKey())
  const signer = createBatchSigner(key, 1)
  const plan = buildPlan(1, signer.address)
  const request = {
    digest: plan.digest, index: 1, gas: 14_000_000n, nonce: 7,
    maxFeePerGas: 100n, maxPriorityFeePerGas: 2n,
  }
  return { key, signer, plan, request }
}

describe('browser signing', () => {
  it('clears input bytes even when key validation fails', () => {
    const invalid = new Uint8Array(32).fill(255)
    expect(() => createBatchSigner(invalid, 1)).toThrow(/^Invalid deployment key\.$/)
    expect(invalid.every(byte => !byte)).toBe(true)
  })

  it('signs only the requested zero-value deployment for the selected network and account', async () => {
    const { key, signer, plan, request } = setup()
    expect(key.every(byte => !byte)).toBe(true)
    const raw = await signer.sign(request)
    const tx = parseTransaction(raw)
    expect(raw.startsWith('0x02')).toBe(true)
    expect(await recoverTransactionAddress({ serializedTransaction: raw as `0x02${string}` })).toBe(plan.deployer)
    expect(tx.to?.toLowerCase()).toBe(batcher.toLowerCase())
    expect(tx.value ?? 0n).toBe(0n)
    expect(tx.data?.toLowerCase()).toBe(plan.batches[1].data.toLowerCase())
    expect(tx).toMatchObject({ chainId: 1, nonce: 7, gas: 14_000_000n, maxFeePerGas: 100n })
    const next = { ...request, index: 2, nonce: 8 }
    await expect(signer.sign(request)).rejects.toThrow('Signing stopped')
    await expect(signer.sign({ ...next, maxFeePerGas: 101n })).rejects.toThrow('Signing stopped')
    await expect(signer.sign({ ...next, nonce: 10 })).rejects.toThrow('Signing stopped')
    await expect(signer.sign(next)).resolves.toMatch(/^0x02/)
  })

  it('refuses an unrelated plan, invalid batch, or excessive gas', async () => {
    const { signer, request } = setup()
    const other = buildPlan(9745, signer.address)
    for (const patch of [{ digest: other.digest }, { index: 4 }, { nonce: -1 },
      { gas: maxBatchGas + 1n }, { maxPriorityFeePerGas: 101n }]) {
      await expect(signer.sign({ ...request, ...patch })).rejects.toThrow('Signing stopped')
    }
  })

  it('stops before signing with a pending nonce or a priority fee above the reviewed cap', async () => {
    const { plan } = setup()
    const signBatch = vi.fn()
    const approval = { maxFeePerGas: 100n, signer: { signBatch } }
    const client = {
      getTransactionCount: vi.fn().mockResolvedValueOnce(1).mockResolvedValue(2),
      estimateMaxPriorityFeePerGas: vi.fn().mockResolvedValue(101n),
    } as unknown as PublicClient
    await expect(submitLocal(client, approval, plan, 0, 123n)).rejects.toThrow('pending')
    await expect(submitLocal(client, approval, plan, 0, 123n)).rejects.toThrow('approved limit')
    expect(signBatch).not.toHaveBeenCalled()
  })
})
