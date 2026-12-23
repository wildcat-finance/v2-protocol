import { decodeFunctionData, keccak256, parseAbi, stringToHex } from 'viem'
import { expect, it } from 'vitest'
import { kycActions } from './authority'
import { json } from './evidence'
import { handoff, readRecord, record, safeFile } from './files'
import { periodicRun } from './periodic'
import { buildPlan, networkFor, periodicMainnetHash } from './plan'
import { retirementHash, retirementRun, savedMainnets } from './retirement'
import { storageKey } from './runner'

const hashes = Array.from({ length: 7 }, (_, i) => keccak256(stringToHex('receipt ' + i)))
const abi = parseAbi(['function addHooksTemplate(address,string,address,address,uint80,uint16,bytes32)'])

function original(chain: number) {
  const plan = buildPlan(chain, networkFor(chain).kycAdmin)
  const actions = Object.fromEntries(kycActions(plan).map((a, i) => [a.label, hashes[4 + i]]))
  return { plan, raw: json(record(plan, hashes.slice(0, 4), actions)) }
}

it.each([
  [1, '0xb3f7E7c1Da92b57251326f4FaDBEE5c7aD83ca6F'],
  [9745, '0x49dF75b83eFe5c15c62B62Fc4493306dBd2428F5'],
] as const)('replaces only the two periodic registrations on %i', (chain, address) => {
  const { plan: old, raw } = original(chain)
  expect(() => safeFile(old, 'activate', 1)).toThrow('predates')
  const run = periodicRun(chain, raw, hashes[6])
  const { plan, actions } = run
  expect(plan.batches.slice(0, 4).map(b => b.data)).toEqual(old.batches.map(b => b.data))
  expect(plan.batches[4].contracts).toHaveLength(1)
  expect(plan.batches[4].contracts[0].address).toBe(address)
  expect(plan.approveKyc).toEqual(old.approveKyc)
  expect(plan.retire).toEqual(old.retire)
  const batch = safeFile(plan, 'activate', 1)
  expect(batch.transactions).toHaveLength(12)
  for (const [i, { to, data, value }] of batch.transactions.entries()) {
    expect(to).toBe(old.activate[i].to)
    expect(value).toBe('0')
    if (i === 4 || i === 10) {
      const { args } = decodeFunctionData({ abi, data })
      const before = decodeFunctionData({ abi, data: old.activate[i].data }).args
      expect(args).toEqual([address, ...before.slice(1, 6), periodicMainnetHash])
    } else expect(data).toBe(old.activate[i].data)
  }
  const inventory = handoff(plan, run.hashes, ['100', '101', '102', '103', '110'], actions)
  expect(inventory.contracts.PeriodicTermHooks).toEqual({ address, startBlock: 110, transactionHash: hashes[6] })
  expect(inventory.contracts.SupersededPeriodicTermHooks.address).toBe(old.policies[2].address)
  expect(retirementRun(retirementHash(run))).toEqual(run)
  const saved = new Map([[storageKey(old), raw], [storageKey(plan), json(record(plan, run.hashes, actions))]])
  expect(savedMainnets({
    length: saved.size, key: i => [...saved.keys()][i], getItem: key => saved.get(key) ?? null,
  })).toEqual([run])
})

it('requires the original chain, a distinct replacement receipt and both KYC receipts', () => {
  const { plan: old, raw } = original(1)
  expect(() => periodicRun(9745, raw)).toThrow()
  expect(() => periodicRun(1, json(record(old, hashes.slice(0, 4))))).toThrow()
  expect(() => periodicRun(1, raw, hashes[0])).toThrow()
  expect(() => periodicRun(1, raw, hashes[5])).toThrow()
  const run = periodicRun(1, raw, hashes[6])
  expect(() => readRecord(json(record(run.plan, run.hashes.slice(0, 4), run.actions)))).toThrow()
  expect(() => readRecord(json(record(run.plan, run.hashes)))).toThrow()
  expect(() => retirementRun(retirementHash(run).replace(hashes[4], '-'))).toThrow()
  expect(() => periodicRun(1, json(record(run.plan, run.hashes, run.actions)))).toThrow()
})

it.each([
  [11155111, '0x79475deb8e286dc9be483639b0a8216a0728e20e02e520883675f21629e19751'],
  [9746, '0x13d36508a48aa0e37dfb8fac65ea87f7626d3a93d8c55a1d0c541d074bf7d65b'],
] as const)('preserves the original testnet package on %i', (chain, digest) => {
  const sender = networkFor(chain).kycAdmin
  expect(buildPlan(chain, sender).digest).toBe(digest)
  expect(() => buildPlan(chain, sender, true)).toThrow('mainnet')
})
