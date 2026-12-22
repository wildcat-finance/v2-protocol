import { isHash, type Hex } from 'viem'
import { readRecord, type Phase } from './files'
import { release } from './plan'
import { retirementHash, retirementRun, savedMainnets } from './retirement'
import { saveReviewedRun, storagePrefix, type Run } from './runner'

type Store = Pick<Storage, 'getItem' | 'setItem'>
export type SafeView = { phase: Phase; fileHash: Hex; proposal?: Hex }
export type Visit = { run: Run; retirement: boolean; safe?: SafeView }
const key = storagePrefix + 'visit:' + release

// Store a pointer to the receipt journal. A transaction submitted after this
// screen was shown must still be checked before offering the next action.
export function remember(visit: Visit, browser: Store, tab: Store) {
  const { run, retirement, safe } = visit
  if (!retirement) saveReviewedRun(run, browser)
  const target = retirement ? retirementHash(run) : run.plan.digest
  const value = JSON.stringify({ target, safe: __REHEARSAL_SESSION__ ? safe : undefined })
  tab.setItem(key, value)
  browser.setItem(key, value)
}

export function lastVisit(browser: Store & Pick<Storage, 'length' | 'key'>, tab: Store, link = ''): Visit | undefined {
  // A specific link takes precedence. An open tab keeps its own network.
  const text = tab.getItem(key) ?? browser.getItem(key)
  // The previous build saved deployment receipts without recording the last tab.
  if (!link && text === null) {
    const saved = savedMainnets(browser)
    return saved.length === 1 ? { run: saved[0], retirement: false } : undefined
  }
  let saved
  try { saved = text && JSON.parse(text) } catch { /* Ignore damaged navigation data. */ }
  const target = link || saved?.target
  if (typeof target !== 'string') return
  const retirement = target.startsWith('#retire/')
  let run: Run
  if (retirement) {
    run = retirementRun(target)
  } else {
    if (link || !isHash(target)) return
    const raw = browser.getItem(storagePrefix + target)
    if (!raw || raw.length > 65536) return
    run = readRecord(raw)
    if (run.plan.digest !== target) return
  }
  const view = saved?.safe
  if (__REHEARSAL_SESSION__ && (saved?.target === target || saved?.target === run.plan.digest) && !run.plan.network.labs &&
      (view?.phase === 'retire' || (!retirement && view?.phase === 'activate')) &&
      isHash(view.fileHash) && (view.proposal === undefined || isHash(view.proposal))) {
    return { run, retirement, safe: view }
  }
  return { run, retirement }
}

export function leaveVisit(browser: Store, tab: Store) {
  if (browser.getItem(key) === tab.getItem(key)) browser.setItem(key, '')
  tab.setItem(key, '')
}
