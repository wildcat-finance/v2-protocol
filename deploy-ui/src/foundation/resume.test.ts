import { getAddress, type Hex } from 'viem'
import { expect, it } from 'vitest'
import { record } from './files'
import { buildPlan } from './plan'
import { lastVisit, leaveVisit, remember } from './resume'
import { retirementHash } from './retirement'
import { storageKey } from './runner'

function storage() {
  const data = new Map<string, string>()
  return {
    get length() { return data.size },
    key: (i: number) => [...data.keys()][i] ?? null,
    getItem: (key: string) => data.get(key) ?? null,
    setItem: (key: string, value: string) => { data.set(key, value) },
    removeItem: (key: string) => { data.delete(key) },
  }
}

const account = getAddress('0x1111111111111111111111111111111111111111')
const hashes = [1, 2, 3, 4].map(i => ('0x' + String(i).repeat(64)) as Hex)
const eth = { plan: buildPlan(1, account), hashes }
const plasma = { plan: buildPlan(9745, account), hashes }

it('can pick up an older deployment without guessing between multiple networks', () => {
  const browser = storage(), tab = storage()
  browser.setItem(storageKey(eth.plan), JSON.stringify(record(eth.plan, hashes)))
  expect(lastVisit(browser, tab)?.run.plan.network.id).toBe(1)
  browser.setItem(storageKey(plasma.plan), JSON.stringify(record(plasma.plan, hashes)))
  expect(lastVisit(browser, tab)).toBeUndefined()
})

it('keeps each tab on its network and opens the latest visit in a new tab', () => {
  const browser = storage(), first = storage(), second = storage()
  expect(lastVisit(browser, first)).toBeUndefined()
  remember({ run: eth, retirement: false }, browser, first)
  remember({ run: plasma, retirement: false }, browser, second)
  expect(lastVisit(browser, first)?.run.plan.network.id).toBe(1)
  expect(lastVisit(browser, storage())?.run.plan.network.id).toBe(9745)
  leaveVisit(browser, first)
  expect(lastVisit(browser, first)).toBeUndefined()
  expect(lastVisit(browser, second)?.run.plan.network.id).toBe(9745)
  leaveVisit(browser, second)
  expect(lastVisit(browser, storage())).toBeUndefined()
})

it('reads the latest submitted hash and never overwrites it with a stale review', () => {
  const browser = storage(), tab = storage()
  const initial = { run: { plan: eth.plan, hashes: [] }, retirement: false }
  remember(initial, browser, tab)
  const key = storageKey(eth.plan)
  browser.setItem(key, JSON.stringify(record(eth.plan, hashes.slice(0, 1))))
  expect(() => remember(initial, browser, tab)).toThrow('newer or conflicting')
  expect(lastVisit(browser, tab)?.run.hashes).toEqual(hashes.slice(0, 1))
  browser.setItem(key, JSON.stringify(record(plasma.plan, hashes)))
  expect(lastVisit(browser, tab)).toBeUndefined()
  browser.removeItem(key)
  expect(lastVisit(browser, tab)).toBeUndefined()
})

it('keeps explicit retirement links review-only and excludes rehearsal state in live mode', () => {
  const browser = storage(), tab = storage()
  remember({ run: eth, retirement: false, safe: { phase: 'activate', fileHash: eth.plan.digest } }, browser, tab)
  expect(lastVisit(browser, tab)?.safe).toBeUndefined()
  const linked = lastVisit(browser, tab, retirementHash(plasma))!
  expect(linked.retirement).toBe(true)
  expect(linked.run.plan.network.id).toBe(9745)
  remember(linked, browser, tab)
  expect(browser.getItem(storageKey(plasma.plan))).toBeNull()
  expect(lastVisit(browser, storage())?.retirement).toBe(true)
  expect(() => lastVisit(browser, tab, '#retire/expired')).toThrow()
})
