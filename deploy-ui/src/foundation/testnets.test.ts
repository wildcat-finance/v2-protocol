import { describe, expect, it } from 'vitest'
import { decodeFunctionData, getAddress, parseAbi, toFunctionSelector } from 'viem'
import { completed, kycActions, testnetActions } from './authority'
import { handoff, readRecord, record, safeFile } from './files'
import { buildPlan, networkFor, oldExecutor } from './plan'
import { createBatchSigner } from './signing'

const forward = parseAbi(['function executeProtocolAction(address target,bytes data)'])
const labPlan = (id: number) => buildPlan(id, networkFor(id).kycAdmin)

describe('Labs testnets', () => {
  it.each([11155111, 9746])('limits %i to the pinned executor and helper', id => {
    const p = labPlan(id)
    expect(() => buildPlan(id, oldExecutor)).toThrow('Labs')
    expect(() => safeFile(p, 'activate', 0)).toThrow('helper')
    expect(p.retire).toEqual([])
    const bytes = new Uint8Array(32).fill(1)
    expect(() => createBatchSigner(bytes, id)).toThrow('Invalid deployment key')
    expect(bytes.every(b => b === 0)).toBe(true)
    const { setup } = testnetActions(p)
    expect(setup).toHaveLength(12)
    expect(setup.every(tx => tx.account === p.deployer)).toBe(true)
    expect(kycActions(p).map(tx => tx.to)).toEqual([p.network.kycFactory, p.network.kycFactory])
    for (const [i, tx] of p.activate.entries()) {
      const factory = p.factories[Math.floor(i / 6)]
      if (i % 6 === 1) {
        expect(tx).toEqual({ to: factory, data: toFunctionSelector('registerWithArchController()') })
      } else {
        expect(tx.to).toBe(p.network.labs?.helper)
        const { args: [target] } = decodeFunctionData({ abi: forward, data: tx.data })
        expect(target).toBe(i % 6 === 0 ? p.network.controller : factory)
      }
    }
  })

  it('uses the v2.5.10 pair on Sepolia and only migrates Plasma', () => {
    const sep = labPlan(11155111)
    expect(sep.network.legacy).toBe('0xdE957747C5B2a6831C947ec0fB33031b09f9c1EA')
    expect(sep.network.labs?.revolving).toBe('0xbb18598f0dF5b1f039b236A6203aF640ca807893')
    expect(testnetActions(sep).authority).toHaveLength(0)
    const plasma = labPlan(9746)
    const { authority } = testnetActions(plasma)
    expect(authority).toHaveLength(10)
    expect(authority.slice(0, 5).every(op => op.account === oldExecutor)).toBe(true)
    expect(authority.slice(5).every(op => op.account === plasma.deployer)).toBe(true)
    expect(getAddress('0x' + authority[2].data.slice(-40))).toBe(plasma.network.labs?.helper)
  })

  it('rejects nonsequential authority and template state', () => {
    expect(completed([true, true, false])).toBe(2)
    expect(() => completed([true, false, true])).toThrow('order')
  })

  it('keeps transaction evidence scoped to its phase, network and session', () => {
    const p = labPlan(9746)
    const label = testnetActions(p).authority[0].label
    const saved = record(p, [], { [label]: p.digest })
    expect(readRecord(JSON.stringify(saved)).actions).toEqual({ [label]: p.digest })
    for (const patch of [{ rehearsal: 'from a fork' }, { actions: { unknown: p.digest } },
      { hashes: [p.digest] }, { helper: p.deployer }, { chainId: 1 }]) {
      expect(() => readRecord(JSON.stringify({ ...saved, ...patch }))).toThrow()
    }
    expect(() => handoff(p, [], [])).toThrow('receipts')
    const hashes = [1, 2, 3, 4].map(n => ('0x' + String(n).repeat(64)) as `0x${string}`)
    const file = handoff(p, hashes, ['5', '6', '7', '8'])
    expect(Object.keys(file.contracts)).toHaveLength(17)
    expect(file.contracts.HooksFactory).toMatchObject({ address: p.factories[0], startBlock: 7, transactionHash: hashes[2] })
    expect(() => readRecord(JSON.stringify(file))).toThrow()
  })
})
