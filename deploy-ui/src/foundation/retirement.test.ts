import { getAddress, type Hex } from 'viem'
import { expect, it } from 'vitest'
import { kycActions } from './authority'
import { record } from './files'
import { buildPlan, networkFor } from './plan'
import { retirementHash, retirementRun, savedMainnets } from './retirement'
import { storageKey } from './runner'

const operator = getAddress('0x1111111111111111111111111111111111111111')
const hashes = [1, 2, 3, 4].map(i => ('0x' + String(i).repeat(64)) as Hex)
const plan = buildPlan(1, operator)

it.each([1, 9745])('restores only the deployment and available KYC receipts on %i', chain => {
  const plan = buildPlan(chain, operator)
  const actions = { [kycActions(plan)[1].label]: plan.digest }
  const link = retirementHash({ plan, hashes, actions })
  expect(retirementRun(link)).toEqual({ plan, hashes, actions })
  expect(link).not.toContain(plan.retire[0].data)
  expect(retirementRun(retirementHash({ plan, hashes })).actions).toEqual({})
})

it('rejects incomplete, mixed, repeated or foreign retirement references', () => {
  const link = retirementHash({ plan, hashes })
  expect(() => retirementHash({ plan, hashes: hashes.slice(1) })).toThrow()
  for (const changed of [
    link.replace('/1/', '/9745/'), link.replace('/1/', '/9746/'),
    link.replace(operator, plan.network.legacy), link.replace(plan.digest, hashes[0]),
    link.replace(hashes[1], hashes[0]), link.replace(hashes[0], 'invalid'),
    link.replace('/-/-', '/-/' + hashes[0]), link + '/extra',
    link.replace(/^#retire\/[^/]+/, '#retire/another-session'),
  ]) expect(() => retirementRun(changed)).toThrow()
})

it('lists complete mainnet records from this browser and ignores unrelated or invalid entries', () => {
  const plasma = buildPlan(9745, operator)
  const sepolia = buildPlan(11155111, networkFor(11155111).kycAdmin)
  const partial = buildPlan(1, plan.network.legacy)
  const entries = new Map([
    [storageKey(plasma), JSON.stringify(record(plasma, hashes))],
    [storageKey(partial), JSON.stringify(record(partial, hashes.slice(0, 3)))],
    [storageKey(sepolia), JSON.stringify(record(sepolia, hashes))],
    [storageKey(plan).replace(plan.digest, hashes[0]), '{'],
    [storageKey(plan), JSON.stringify(record(plan, hashes))],
    ['another-session:' + plan.digest, JSON.stringify(record(plan, hashes))],
  ])
  const saved = savedMainnets({
    length: entries.size, key: i => [...entries.keys()][i], getItem: key => entries.get(key) ?? null,
  })
  expect(saved.map(r => r.plan.network.id)).toEqual([1, 9745])
})
