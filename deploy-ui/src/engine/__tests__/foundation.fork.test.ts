import { createPublicClient, createTestClient, createWalletClient, custom, hexToBytes, http, type Address } from 'viem'
import { generatePrivateKey } from 'viem/accounts'
import { expect, it } from 'vitest'
import { buildPlan, networkFor, oldExecutor, safe, type Call } from '../../foundation/plan'
import { forkSafe } from '../../foundation/forkSafe'
import { checkPeriodic, preparePeriodic } from '../../foundation/periodic'
import { deploy, inspect, localRun, runWalletSteps, verifiedFile } from '../../foundation/runner'
import { kycActions } from '../../foundation/authority'
import { expectRead } from '../../foundation/checks'
import { readRecord, record } from '../../foundation/files'
import { evidence, json, readExport, recheckEvidence, safeExecution } from '../../foundation/evidence'
import { createBatchSigner } from '../../foundation/signing'
import { startAnvil, stopAnvil } from './forkHelpers'

import networks from '../../foundation/forks.json'

const forks = [1, 9745].map(chainId => {
  const { block, env, url } = networks[chainId as 1 | 9745]
  return { chainId, block, url: process.env[env] || url }
})

const cases = forks.flatMap(f => ['wallet', 'key'].map(method => ({ ...f, method })))
it.each(cases)('rehearses the $method handoff on chain $chainId', async (fork) => {
  const anvil = await startAnvil(fork.url, 19559, fork)
  try {
    const transport = http(anvil.url, { retryCount: 0, timeout: 60_000 })
    const client = createPublicClient({ transport, pollingInterval: 200, cacheTime: 0 })
    const test = createTestClient({ transport, mode: 'anvil' })
    const wallet = createWalletClient({ transport })
    const signing = fork.method === 'key' ? createBatchSigner(hexToBytes(generatePrivateKey()), fork.chainId) : null
    const admin = networkFor(fork.chainId).kycAdmin
    const adminWallet = createWalletClient({ transport: custom({
      async request({ method, params }) {
        if (method === 'eth_accounts') return [admin]
        return transport({}).request({ method, params })
      },
    }, { retryCount: 0 }) })
    await test.impersonateAccount({ address: admin })
    await test.setBalance({ address: admin, value: 10n ** 20n })
    const account = signing?.address ?? admin
    if (signing) await test.setBalance({ address: account, value: 10n ** 20n })
    const sender = signing
      ? { signer: { signBatch: signing.sign }, maxFeePerGas: 2n * await client.getGasPrice() }
      : adminWallet
    const plan = buildPlan(fork.chainId, account)
    const data = new Map<string, string>()
    const storage = {
      getItem: (key: string) => data.get(key) ?? null,
      setItem: (key: string, value: string) => data.set(key, value),
    }
    let submitted = 0
    const initial = localRun(plan, storage)
    await expect(deploy(client, sender, initial, storage, (r, message) => {
      if (r.hashes.length === 1 && message.startsWith('Checking')) throw new Error('Interrupted')
      submitted = r.hashes.length
    })).rejects.toThrow('Interrupted')
    expect(submitted).toBe(1)
    const run = await deploy(client, sender, localRun(plan, storage), storage, () => {})
    expect(run.hashes).toHaveLength(4)
    const exported = readRecord(JSON.stringify(record(plan, run.hashes)))
    const review = await inspect(client, exported)
    expect(review.state).toBe('kyc')
    expect(review.actions).toEqual(kycActions(plan))
    await expect(verifiedFile(client, exported, 'activate', true)).rejects.toThrow('rollout has changed')
    await expect(runWalletSteps(client, wallet, exported, storage, () => {}, 'kyc')).rejects.toThrow('required account')
    await expect(inspect(client, { ...run, hashes: [...run.hashes].reverse() })).rejects.toThrow('does not match')

    // The connected deployer can also be the KYC admin. The key path always hands off.
    try {
      await expect(runWalletSteps(client, adminWallet, exported, storage, (_, message) => {
        if (message.startsWith('Checking ' + review.actions[1].label)) throw new Error('Interrupted')
      }, 'kyc')).rejects.toThrow('Interrupted')
      const partial = localRun(plan, storage)
      expect((await inspect(client, partial)).actions).toEqual(review.actions.slice(1))
      await expect(verifiedFile(client, partial, 'activate', true)).rejects.toThrow('rollout has changed')
      await runWalletSteps(client, adminWallet, partial, storage, () => {}, 'kyc')
    } finally {
      await test.stopImpersonatingAccount({ address: admin })
    }
    let prepared = localRun(plan, storage)
    expect(Object.keys(prepared.actions!)).toHaveLength(2)
    for (const f of plan.factories) {
      await expectRead(client, plan.network.kycFactory, 'isApprovedHooksFactory(address) view returns (bool)', true, f)
      await expectRead(client, plan.network.controller, 'isRegisteredControllerFactory(address) view returns (bool)', false, f)
      await expectRead(client, plan.network.controller, 'isRegisteredController(address) view returns (bool)', false, f)
    }
    const snapshot = await recheckEvidence(client, prepared)
    expect(snapshot.nextStep).toBe('activate')
    expect(Object.keys(snapshot.receipts)).toHaveLength(6)
    expect(snapshot.contracts.filter(c => c.verification === 'storage-image')).toHaveLength(7)
    expect(snapshot.contracts.filter(c => c.verification === 'bytecode')).toHaveLength(10)
    expect(readExport(json(snapshot)).plan.digest).toBe(plan.digest)
    expect(() => evidence(prepared, review)).toThrow('Recheck')
    await expect(runWalletSteps(client, adminWallet, prepared, storage, () => {}, 'activate')).rejects.toThrow('Safe')
    // The Labs deployments require the fifth receipt before Safe export.
    if (!signing) {
      await expect(verifiedFile(client, prepared, 'activate', true)).rejects.toThrow('predates')
      const raw = json(snapshot)
      const { request, gas } = await preparePeriodic(client, fork.chainId, raw)
      await test.impersonateAccount({ address: admin })
      try {
        const hash = await wallet.sendTransaction({ chain: null, ...request, gas })
        await client.waitForTransactionReceipt({ hash })
        await test.mine({ blocks: 96 })
        await expect(preparePeriodic(client, fork.chainId, raw)).rejects.toThrow('already exists')
        const result = await checkPeriodic(client, fork.chainId, raw, hash)
        if (!result.finalized) throw new Error('Missing fork finality')
        prepared = readExport(json(result.snapshot))
        expect(prepared.plan.factories).toEqual(plan.factories)
        expect(prepared.hashes).toEqual([...run.hashes, hash])
        expect(result.batch).toEqual(await verifiedFile(client, prepared, 'activate', true))
      } finally {
        await test.stopImpersonatingAccount({ address: admin })
      }
    }
    const activation = await verifiedFile(client, prepared, 'activate', true)
    expect(activation.transactions).toHaveLength(12)
    if (signing) expect(await verifiedFile(client, exported, 'activate', true)).toEqual(activation)
    await expect(verifiedFile(client, prepared, 'retire', true)).rejects.toThrow('rollout has changed')

    async function send(account: Address, tx: Call) {
      expect(tx.to).toBe(safe)
      await test.impersonateAccount({ address: account })
      await test.setBalance({ address: account, value: 10n ** 20n })
      try {
        const hash = await wallet.sendTransaction({ chain: null, account, ...tx })
        return await client.waitForTransactionReceipt({ hash, timeout: 30_000 })
      } finally {
        await test.stopImpersonatingAccount({ address: account })
      }
    }
    const activationSafe = forkSafe(client, prepared, 'activate', true, send)
    const registration = await activationSafe.review(undefined, JSON.stringify(activation, null, 2) + '\n')
    const [a, b, c, d, e] = registration.owners
    expect(registration.approvals).toEqual([])
    await expect(activationSafe.approve(registration.hash, account)).rejects.toThrow('Select a Safe owner')
    await expect(activationSafe.approve(plan.digest, a)).rejects.toThrow('transaction changed')
    expect((await activationSafe.approve(registration.hash, c)).approvals).toEqual([c])
    await expect(activationSafe.approve(registration.hash, c)).rejects.toThrow('already confirmed')
    await activationSafe.approve(registration.hash, a)
    await expect(activationSafe.execute(registration.hash, a)).rejects.toThrow('Three different')
    const quorum = await activationSafe.approve(registration.hash, e)
    expect(quorum.approvals).toEqual([a, c, e])
    expect((await inspect(client, prepared)).state).toBe('activate')
    const activated = await activationSafe.execute(registration.hash, d)
    expect((await safeExecution(client, prepared.plan, 'activate', activated.transactionHash)).safeTxHash).toBe(registration.hash)
    await expect(safeExecution(client, prepared.plan, 'retire', activated.transactionHash)).rejects.toThrow('differs')
    expect((await inspect(client, prepared)).state).toBe('retire')
    await expectRead(client, plan.network.controller, 'isRegisteredControllerFactory(address) view returns (bool)', true, plan.network.legacy)
    await expect(verifiedFile(client, prepared, 'retire', false)).rejects.toThrow('Wait for Labs')
    const retirement = await verifiedFile(client, prepared, 'retire', true)
    expect(retirement.transactions).toHaveLength(2)
    const retirementSafe = forkSafe(client, prepared, 'retire', true, send)
    const removal = await retirementSafe.review()
    expect(removal.nonce).toBe(registration.nonce + 1n)
    expect(removal.approvals).toEqual([])
    await expect(retirementSafe.approve(registration.hash, a)).rejects.toThrow('transaction changed')
    for (const owner of [d, b, c]) await retirementSafe.approve(removal.hash, owner)
    expect((await inspect(client, prepared)).state).toBe('retire')
    const retired = await retirementSafe.execute(removal.hash, c)
    expect((await safeExecution(client, prepared.plan, 'retire', retired.transactionHash)).safeTxHash).toBe(removal.hash)
    expect((await inspect(client, prepared)).state).toBe('complete')
  } finally {
    await stopAnvil(anvil.process)
  }
}, 180_000)

it.each([11155111, 9746] as const)('rehearses the Labs rotation on %i', async chainId => {
  const { block, env, url } = networks[chainId]
  const anvil = await startAnvil(process.env[env] || url, 19558, { chainId, block })
  try {
    const transport = http(anvil.url, { retryCount: 0, timeout: 60_000 })
    const client = createPublicClient({ transport, cacheTime: 0, pollingInterval: 200 })
    const test = createTestClient({ transport, mode: 'anvil' })
    const plan = buildPlan(chainId, networkFor(chainId).kycAdmin)
    const controller = plan.network.controller
    const factories = () => client.readContract({ address: controller, functionName: 'getRegisteredControllerFactories',
      abi: [{ type: 'function', name: 'getRegisteredControllerFactories', stateMutability: 'view', inputs: [],
        outputs: [{ type: 'address[]' }] }] })
    const previous = await factories()
    const data = new Map<string, string>()
    const storage = { getItem: (k: string) => data.get(k) ?? null,
      setItem: (k: string, v: string) => data.set(k, v) }
    const saved = () => localRun(plan, storage)
    const inspectRun = () => inspect(client, saved())
    let active = plan.deployer
    const wallet = createWalletClient({ transport: custom({
      async request({ method, params }) {
        if (method === 'eth_accounts') return [active]
        const result = await transport({}).request({ method, params })
        // Avoid polling the upstream provider while Anvil is still mining a local transaction.
        if (method === 'eth_sendTransaction') await new Promise(resolve => setTimeout(resolve, 300))
        return result
      },
    }, { retryCount: 0 }) })
    for (const address of [oldExecutor, plan.deployer]) {
      await test.impersonateAccount({ address })
      await test.setBalance({ address, value: 10n ** 20n })
    }
    const run = async () => runWalletSteps(client, wallet, saved(), storage, () => {}, (await inspectRun()).state)
    if (chainId === 9746) {
      expect((await inspectRun()).state).toBe('migrate')
      await expect(run()).rejects.toThrow('required account')
      active = oldExecutor
      await run()
      expect((await inspectRun()).state).toBe('accept')
      active = plan.deployer
      await run()
    }
    expect((await inspectRun()).state).toBe('deploy')
    await expect(runWalletSteps(client, wallet, saved(), storage, (r, message) => {
      if (r.actions?.['Register factory · standard'] && message.startsWith('Checking Register controller')) {
        throw new Error('Declined next prompt')
      }
    }, 'deploy')).rejects.toThrow('Declined next prompt')
    expect(saved().hashes).toHaveLength(4)
    const remaining = (await inspectRun()).actions
    expect(remaining).toHaveLength(11)
    expect(remaining[0].label).toBe('Register controller · standard')
    for (const f of plan.factories) {
      await expectRead(client, plan.network.kycFactory, 'isApprovedHooksFactory(address) view returns (bool)', true, f)
    }
    await run()
    if (chainId === 9746) {
      const review = await inspectRun()
      expect(review.state).toBe('waiting')
      await test.setNextBlockTimestamp({ timestamp: BigInt(review.unlockAt!) + 1n })
      await test.mine({ blocks: 1 })
      expect((await inspectRun()).state).toBe('finish')
      await run()
    }
    const snapshot = evidence(saved(), await inspectRun())
    expect(snapshot.nextStep).toBe('complete')
    expect(Object.keys(snapshot.receipts)).toHaveLength(chainId === 9746 ? 28 : 18)
    expect(readExport(json(snapshot)).actions).toEqual(saved().actions)
    expect(new Set(await factories())).toEqual(new Set([...previous, ...plan.factories]))
    expect(Object.keys(saved().actions!)).toHaveLength(chainId === 9746 ? 24 : 14)
  } finally {
    await stopAnvil(anvil.process)
  }
}, 300_000)
