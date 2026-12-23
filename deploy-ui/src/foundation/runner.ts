import {
  getAddress, isHash, type Address, type Hex, type PublicClient, type TransactionReceipt, type WalletClient,
} from 'viem'
import { sepolia } from 'viem/chains'
import { batcher, maxBatchGas, type Plan } from './plan'
import { submitLocal, type LocalApproval } from './localSigner'
import { readRecord, record, safeFile, type ActionHashes, type Phase } from './files'
import { checkChain, requireMatch } from './checks'
import { testnetActions, testnetAuthority, walletActions, type Action } from './authority'
import { checkBatch, checkLegacy, checkTransaction, pendingKyc, preflight, simulate, stage, testnetSetup } from './verify'

export type Run = { plan: Plan; hashes: Hex[]; actions?: ActionHashes }
type ProgressStorage = Pick<Storage, 'getItem' | 'setItem'>
type Update = (run: Run, message: string, verified: number) => void
export type State = 'deploy' | 'migrate' | 'accept' | 'setup' | 'waiting' | 'finish' | Awaited<ReturnType<typeof stage>>['state']
export type Review = {
  state: State
  blocks: string[]
  receipts: Record<Hex, TransactionReceipt>
  runtimeHashes: Record<string, Hex>
  price: bigint
  balance: bigint
  actions: Action[]
  unlockAt?: number
}

export const storagePrefix = __REHEARSAL_SESSION__ ? 'rehearsal:' + __REHEARSAL_SESSION__ + ':' : 'wildcat-foundation:'

export function storageKey(plan: Plan) {
  return storagePrefix + plan.digest
}

export function localRun(plan: Plan, storage: ProgressStorage): Run {
  const saved = storage.getItem(storageKey(plan))
  if (!saved) return { plan, hashes: [] }
  const run = readRecord(saved)
  if (run.plan.digest !== plan.digest) throw new Error('The saved record belongs to a different deployment.')
  return run
}

function save(run: Run, storage: ProgressStorage) {
  storage.setItem(storageKey(run.plan), JSON.stringify(record(run.plan, run.hashes, run.actions)))
}

function checkSaved(run: Run, storage: ProgressStorage) {
  const saved = localRun(run.plan, storage)
  if (saved.hashes.some((h, i) => h !== run.hashes[i]) ||
      Object.entries(saved.actions ?? {}).some(([label, h]) => h !== run.actions?.[label])) {
    throw new Error('A newer or conflicting deployment record exists in this browser. Reconnect before continuing.')
  }
}

// Never replace a newer receipt journal with an earlier review from another tab.
export function saveReviewedRun(run: Run, storage: ProgressStorage) {
  checkSaved(run, storage)
  save(run, storage)
}

export async function inspect(client: PublicClient, { plan, hashes, actions }: Run): Promise<Review> {
  const authority = await preflight(client, plan)
  const blocks: string[] = []
  const receipts: Review['receipts'] = {}
  const runtimeHashes: Review['runtimeHashes'] = {}
  const base = { blocks, receipts, runtimeHashes, price: 0n, balance: 0n, actions: [] as Action[], unlockAt: authority?.unlockAt }
  const steps = authority && testnetActions(plan)
  if (actions) {
    const all = walletActions(plan)
    for (const [label, hash] of Object.entries(actions)) {
      const expected = all.find(a => a.label === label)
      requireMatch(expected, 'Unknown wallet operation.')
      receipts[hash] = await checkTransaction(client, plan, hash, expected)
    }
  }
  if (authority && steps && authority.cursor < 7) {
    requireMatch(!hashes.length, 'Testnet authority changed during deployment.')
    const old = authority.cursor < 5
    return { ...base, state: old ? 'migrate' : 'accept', actions: steps.authority.slice(authority.cursor, old ? 5 : 7) }
  }
  for (const [i, hash] of hashes.entries()) {
    const verified = await checkBatch(client, plan, i, hash)
    receipts[hash] = verified.receipt
    Object.assign(runtimeHashes, verified.runtimeHashes)
    blocks.push(String(verified.receipt.blockNumber))
  }
  const next = plan.batches[hashes.length]
  if (next) {
    await checkLegacy(client, plan)
    const codes = await Promise.all(next.contracts.map(c => client.getCode({ address: c.address })))
    if (codes.some(c => c && c !== '0x')) {
      throw new Error('Contracts already exist for the next batch. Load the latest deployment record before continuing.')
    }
    const [price, balance] = await Promise.all([client.getGasPrice(), client.getBalance({ address: plan.deployer })])
    return { ...base, state: 'deploy', price, balance }
  }
  if (authority && steps) {
    const remaining = await testnetSetup(client, plan)
    await checkChain(client, plan)
    if (remaining.length) return { ...base, state: 'setup', actions: remaining }
    if (authority.cursor === 10) return { ...base, state: 'complete' }
    if (authority.unlockAt && (await client.getBlock()).timestamp <= BigInt(authority.unlockAt)) {
      return { ...base, state: 'waiting' }
    }
    return { ...base, state: 'finish', actions: steps.authority.slice(authority.cursor) }
  }
  const result = await stage(client, plan)
  await checkChain(client, plan)
  return { ...base, ...result }
}

export async function verifiedFile(client: PublicClient, run: Run, phase: Phase, rolloutConfirmed: boolean) {
  if (phase === 'retire' && !rolloutConfirmed) throw new Error('Wait for Labs to confirm the rollout.')
  const review = await inspect(client, run)
  return reproduceBatch(client, run, phase, review)
}

export async function reproduceBatch(client: PublicClient, run: Run, phase: Phase, review: Review) {
  if (review.state !== phase) throw new Error('The rollout has changed. Recheck the network before exporting.')
  await simulate(client, run.plan, phase)
  // Anchor the timestamp to a receipt so other reviewers can reproduce the exact file.
  const last = await client.getBlock({ blockNumber: BigInt(review.blocks.at(-1)!) })
  await checkChain(client, run.plan)
  return safeFile(run.plan, phase, Number(last.timestamp * 1000n))
}

export async function assertOperator(wallet: WalletClient, deployer: Address) {
  const [current] = await wallet.getAddresses()
  if (!current || getAddress(current) !== deployer) throw new Error('Connect the required account ' + deployer + '.')
}

// On Glamsterdam the 2^24 execution gas cap excludes the state gas for depositing
// code. Only Sepolia's four deployment groups need a larger total gas budget.
const sepoliaDeploymentCap = 200_000_000n

export async function transactionGas(client: PublicClient, chainId: number, deployment: boolean, estimate: bigint) {
  let cap = maxBatchGas
  if (chainId === sepolia.id && deployment) {
    const { gasLimit } = await client.getBlock({ blockTag: 'latest' })
    requireMatch(gasLimit > 0n, 'Missing Sepolia block gas limit.')
    cap = gasLimit < sepoliaDeploymentCap ? gasLimit : sepoliaDeploymentCap
  }
  const gas = (estimate * 110n + 99n) / 100n
  requireMatch(gas > 0n && gas <= cap, 'Gas estimate with 10% margin exceeds the limit or is invalid.')
  return gas
}

// Quote the remaining Sepolia groups for the review screen. Re-estimate each
// transaction immediately before handing it to the wallet, including on resume.
export async function deploymentGas(client: PublicClient, { plan, hashes }: Run) {
  const remaining = plan.batches.slice(hashes.length)
  if (plan.network.id !== sepolia.id) return 13_500_000n * BigInt(remaining.length)
  let total = 0n
  for (const { data } of remaining) {
    total += await client.estimateGas({ account: plan.deployer, to: batcher, value: 0n, data })
  }
  return total
}

// A submitted hash is recorded before waiting. A missing, replaced or uncertain
// receipt never authorizes a retry. Only an observed revert removes the pending hash.
async function submit(
  client: PublicClient, sender: WalletClient | LocalApproval, run: Run, storage: ProgressStorage,
  update: Update, action: Action, batchIndex?: number,
) {
  const { plan } = run
  const batch = batchIndex !== undefined
  const name = batch ? 'deployment ' + (batchIndex + 1) + ' of ' + plan.batches.length : action.label
  update(run, 'Checking ' + name + '…', run.hashes.length)
  await checkChain(client, plan)
  if (!('signer' in sender)) await assertOperator(sender, action.account)
  const request = { account: action.account, to: action.to, value: 0n, data: action.data }
  const estimate = await client.estimateGas(request)
  const gas = await transactionGas(client, plan.network.id, batch, estimate)
  const [price, balance] = await Promise.all([client.getGasPrice(), client.getBalance({ address: action.account })])
  const local = 'signer' in sender
  const limit = local ? sender.maxFeePerGas : price
  if (price > limit) throw new Error('Network fees exceeded the approved limit. Review again.')
  if (balance < limit * gas) throw new Error('Fund the wallet for gas before continuing.')
  if (!local) await assertOperator(sender, action.account)
  else requireMatch(batch && !plan.network.labs, 'Testnet and administrative calls require a connected wallet.')
  await checkChain(client, plan)
  checkSaved(run, storage)
  update(run, local ? 'Signing ' + name + '…' : 'Confirm ' + name + ' in your wallet.', run.hashes.length)
  const hash = local
    ? await submitLocal(client, sender, plan, batchIndex!, gas)
    : await sender.sendTransaction({ ...request, gas, chain: plan.network.chain })
  if (!isHash(hash)) throw new Error('The wallet returned an invalid transaction hash.')
  const submitted = batch ? { ...run, hashes: [...run.hashes, hash] }
    : { ...run, actions: { ...run.actions, [action.label]: hash } }
  update(submitted, 'Waiting for ' + name + ' to confirm…', run.hashes.length)
  save(submitted, storage)
  const receipt = await client.waitForTransactionReceipt({ hash, timeout: 180_000 })
  if (receipt.transactionHash !== hash) throw new Error('The transaction was replaced. Review the wallet history.')
  if (receipt.status === 'reverted') {
    save(run, storage)
    update(run, 'Transaction reverted.', run.hashes.length)
    throw new Error(name + ' reverted. Review ' + hash + ' before retrying.')
  }
  await checkChain(client, plan)
  if (batch) await checkBatch(client, plan, batchIndex, hash)
  else await checkTransaction(client, plan, hash, action)
  return submitted
}

export async function deploy(client: PublicClient, sender: WalletClient | LocalApproval,
  initial: Run, storage: ProgressStorage, update: Update) {
  const { plan } = initial
  let run = initial
  checkSaved(run, storage)
  const review = await inspect(client, run)
  if (review.state !== 'deploy') throw new Error('Recheck the deployment phase.')
  save(run, storage)
  for (let i = run.hashes.length; i < plan.batches.length; i++) {
    const { data, label } = plan.batches[i]
    run = await submit(client, sender, run, storage, update, { to: batcher, account: plan.deployer, data, label }, i)
  }
  return run
}

// Mainnet wallet calls after deployment are limited to the shared KYC factory.
// Only testnets also use the connected wallet for registration.
export async function runWalletSteps(client: PublicClient, wallet: WalletClient, initial: Run,
  storage: ProgressStorage, update: Update, expected: State) {
  const { plan } = initial
  requireMatch(plan.network.labs || expected === 'kyc' || expected === 'restoreKyc',
    'Use the Foundation Safe for mainnet activation and retirement.')
  let run = initial
  let review = await inspect(client, run)
  requireMatch(review.state === expected, 'The rollout has changed. Recheck the network.')
  checkSaved(run, storage)
  if (review.state === 'deploy') {
    run = await deploy(client, wallet, run, storage, update)
    review = await inspect(client, run)
    requireMatch(review.state === 'setup', 'Unexpected state after deploying the contracts.')
  }
  requireMatch(review.actions.length > 0, 'No wallet calls to send.')
  save(run, storage)
  for (const action of review.actions) {
    const kyc = action.to === plan.network.kycFactory && action.account === plan.network.kycAdmin
    requireMatch(plan.network.labs || kyc, 'Unexpected mainnet wallet call.')
    requireMatch(!run.actions?.[action.label], 'A recorded transaction did not produce its expected result.')
    run = await submit(client, wallet, run, storage, update, action)
    if (kyc) {
      const pending = await pendingKyc(client, plan)
      requireMatch(!pending.some(tx => tx.label === action.label), 'KYC approval did not take effect.')
    } else if (review.state !== 'setup') {
      // Never move ownership or revoke the previous operator before checking each prerequisite.
      const { cursor } = await testnetAuthority(client, plan)
      requireMatch(testnetActions(plan).authority[cursor - 1]?.label === action.label, 'Unexpected authority state.')
    }
  }
  if (review.state === 'setup') {
    requireMatch((await testnetSetup(client, plan)).length === 0, 'Incomplete testnet setup.')
  }
  return run
}
