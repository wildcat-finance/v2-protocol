import { getAddress, isHash, type Hex, type PublicClient } from 'viem'
import { checkChain, read, requireMatch } from './checks'
import { evidence, readExport } from './evidence'
import { record, readRecord } from './files'
import { batcher, buildPlan, needsPeriodicReplacement } from './plan'
import { retirementHash } from './retirement'
import { inspect, reproduceBatch, transactionGas, type Run } from './runner'

// Upgrade only the exact pre-activation deployment, without changing its four
// historical transactions, fee recipients, KYC approvals or retirement calls.
export function periodicRun(chainId: number, raw: string, receipt?: Hex): Run {
  const original = readExport(raw)
  const { plan, hashes, actions } = original
  requireMatch(plan.network.id === chainId && needsPeriodicReplacement(plan) &&
    hashes.length === 4 && Object.keys(actions ?? {}).length === 2,
  'Use the original mainnet record with four deployment and two KYC receipts.')
  const updated = buildPlan(chainId, plan.deployer, true)
  requireMatch(updated.batches.length === 5 && plan.batches.every((b, i) => b.data === updated.batches[i].data) &&
    updated.activate.length === 12 && updated.activate.every((call, i) =>
      call.to === plan.activate[i].to && (call.data !== plan.activate[i].data) === (i === 4 || i === 10)),
  'Unexpected change to the mainnet deployment or Safe calls.')
  if (!receipt) return { ...original, plan: updated }
  requireMatch(isHash(receipt), 'Expected a replacement transaction hash.')
  return readRecord(JSON.stringify(record(updated, [...hashes, receipt], actions)))
}

async function checkVacant(client: PublicClient, run: Run) {
  for (const factory of run.plan.factories) {
    const templates = await read(client, factory, 'getHooksTemplates() view returns (address[])')
    requireMatch(Array.isArray(templates) && templates.length === 0, 'A factory already has registered templates.')
  }
}

export async function preparePeriodic(client: PublicClient, chainId: number, raw: string) {
  const run = periodicRun(chainId, raw)
  const { plan } = run
  const before = await inspect(client, readExport(raw))
  requireMatch(before.state === 'activate', 'Expected two unregistered factories with KYC access.')
  await checkVacant(client, run)
  const batch = plan.batches[4]
  const [store] = batch.contracts
  requireMatch(batch.contracts.length === 1 && store.address === plan.policies[2].address &&
    !await client.getCode({ address: store.address }),
  'The replacement store already exists. Verify its receipt instead of sending again.')
  const request = { account: plan.deployer, to: batcher, value: 0n, data: batch.data }
  const [estimate, price, balance, pending, mined] = await Promise.all([
    client.estimateGas(request), client.getGasPrice(), client.getBalance({ address: plan.deployer }),
    client.getTransactionCount({ address: plan.deployer, blockTag: 'pending' }),
    client.getTransactionCount({ address: plan.deployer, blockTag: 'latest' }),
  ])
  requireMatch(pending === mined, 'The Labs wallet has a pending transaction. Check it before continuing.')
  const gas = await transactionGas(client, chainId, true, estimate)
  await checkChain(client, plan)
  return { request, gas, balance, price, nonce: mined, address: store.address, digest: plan.digest }
}

export async function checkPeriodic(client: PublicClient, chainId: number, raw: string, hash: Hex) {
  const run = periodicRun(chainId, raw, hash)
  const review = await inspect(client, run)
  requireMatch(review.state === 'activate', 'The network is no longer awaiting activation.')
  await checkVacant(client, run)
  const snapshot = evidence(run, review)
  const receipt = review.receipts[hash]
  requireMatch(getAddress(receipt.from) === run.plan.deployer, 'Wrong periodic deployer.')
  await Promise.all(Object.values(review.receipts).map(async tx => {
    const block = await client.getBlock({ blockNumber: tx.blockNumber })
    requireMatch(block.hash === tx.blockHash && tx.blockNumber <= receipt.blockNumber,
      'A receipt changed or postdates the replacement. Check the chain again.')
  }))
  const finalized = await client.getBlock({ blockTag: 'finalized' })
  if (finalized.number < receipt.blockNumber) return { snapshot, finalized: false as const }
  const batch = await reproduceBatch(client, run, 'activate', review)
  return { snapshot, finalized: true as const, batch, link: retirementHash(run), checkpoint: finalized.number }
}
