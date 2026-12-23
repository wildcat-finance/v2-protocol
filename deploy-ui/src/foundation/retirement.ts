import { getAddress, isHash } from 'viem'
import { kycActions } from './authority'
import { requireMatch } from './checks'
import { readRecord, type ActionHashes } from './files'
import { needsPeriodicReplacement, planForRecord, release } from './plan'
import { storageKey, storagePrefix, type Run } from './runner'

// A bookmark identifies public receipts only. Rebuild the calls from this release
// and inspect the chain on every visit, even when the same browser saved the run.
const prefix = '#retire/' + (__REHEARSAL_SESSION__ ?? release) + '/'
const invalid = 'Invalid retirement link for this release or session. Load the original deployment record.'

export function retirementHash({ plan, hashes, actions }: Run) {
  requireMatch(!plan.network.labs && hashes.length === plan.batches.length, invalid)
  const approvals = kycActions(plan).map(a => actions?.[a.label] ?? '-')
  requireMatch(!plan.replacePeriodic || !approvals.includes('-'), invalid)
  return prefix + [plan.network.id, plan.deployer, plan.digest, ...hashes, ...approvals].join('/')
}

export function retirementRun(hash: string): Run {
  requireMatch(hash.length < 1024 && hash.startsWith(prefix), invalid)
  const [chain, deployer, digest, ...receipts] = hash.slice(prefix.length).split('/')
  requireMatch(chain === '1' || chain === '9745', invalid)
  const plan = planForRecord(Number(chain), getAddress(deployer), digest)
  const kyc = kycActions(plan)
  requireMatch(digest === plan.digest && receipts.length === plan.batches.length + kyc.length, invalid)
  const hashes = receipts.slice(0, plan.batches.length)
  const actions: ActionHashes = {}
  const seen = new Set(hashes)
  requireMatch(hashes.every(h => isHash(h)) && seen.size === hashes.length, invalid)
  for (const [i, action] of kyc.entries()) {
    const receipt = receipts[hashes.length + i]
    if (receipt === '-' && !plan.replacePeriodic) continue
    requireMatch(isHash(receipt) && !seen.has(receipt), invalid)
    seen.add(receipt)
    actions[action.label] = receipt
  }
  return { plan, hashes, actions }
}

export function savedMainnets(storage: Pick<Storage, 'length' | 'key' | 'getItem'>): Run[] {
  const runs: Run[] = []
  for (let i = 0; i < storage.length; i++) {
    const key = storage.key(i)
    if (!key?.startsWith(storagePrefix) || !isHash(key.slice(storagePrefix.length))) continue
    const text = storage.getItem(key)
    if (!text || text.length > 65536) continue
    try {
      const run = readRecord(text)
      if (!__REHEARSAL_SESSION__ && needsPeriodicReplacement(run.plan)) continue
      if (key === storageKey(run.plan) && !run.plan.network.labs && run.hashes.length === run.plan.batches.length) {
        runs.push(run)
      }
    } catch {
      // An older or damaged record must not hide other deployments.
    }
  }
  return runs.sort((a, b) => a.plan.network.id - b.plan.network.id)
}
