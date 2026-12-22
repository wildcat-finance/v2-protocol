import { describe, expect, it, vi } from 'vitest'
import { createPublicClient, decodeFunctionData, getAddress, http, parseAbi, toFunctionSelector, type PublicClient } from 'viem'
import { checkSafeFile, handoff, readRecord, record, safeFile } from './files'
import { forkSafe } from './forkSafe'
import { kycActions, walletActions } from './authority'
import { buildPlan, networkFor, safe } from './plan'
import { json, readExport } from './evidence'
import inputs from './release.json'
import { pendingKyc, simulate } from './verify'
import { CREATE_CALL, CREATE_CALL_ABI } from '../engine/safeCompiler'

const account = getAddress('0x1111111111111111111111111111111111111111')
const plan = buildPlan(1, account)
const parsed = parseAbi(['function multiSend(bytes transactions)'])

describe('v2.5.12 Foundation handoff', () => {
  it.each([1, 11155111, 9745, 9746])('binds verification to the planned Labs transactions on %i', id => {
    const p = buildPlan(id, networkFor(id).kycAdmin)
    expect(p.deployer).toBe('0xCa7007a75296b532Ce1606d9e130eAa849800Ca7')
    expect(p.policies.map(policy => policy.protocolFeeBips)).toEqual([500, 500, 500])
    for (const c of p.batches.flatMap(b => b.contracts)) {
      const { args } = decodeFunctionData({ abi: CREATE_CALL_ABI, data: c.create.data })
      expect(args[1]).toBe(inputs.creation[c.artifact].bytecode + c.constructorArgs.slice(2))
    }
    const data = record(p, [p.digest])
    const snapshot = { format: 'wildcat-ceremony-evidence-v1', record: data, contracts: [{ address: safe }] }
    expect(readExport(json(snapshot)).plan.factories).toEqual(p.factories)
    expect(() => readExport(json({ ...snapshot, record: { ...data, rehearsal: 'fork' } }))).toThrow()
  })

  it('blocks the Safe rehearsal outside loopback or before confirmation', () => {
    const remote = createPublicClient({ transport: http('https://rpc.example.invalid') })
    const local = createPublicClient({ transport: http('http://127.0.0.1:5199/fork/1') })
    const run = { plan, hashes: [] }
    const send = vi.fn()
    expect(() => forkSafe(remote, run, 'activate', true, send)).toThrow('local fork')
    expect(() => forkSafe(local, run, 'retire', false, send)).toThrow('Confirm')
    expect(send).not.toHaveBeenCalled()
  })

  it('binds every deployment to its chain and operator, independent of nonce', () => {
    const addresses = (p: typeof plan) => p.batches.flatMap(b => b.contracts.map(c => c.address))
    const all = addresses(plan)
    expect(plan.batches.map(b => b.contracts.length)).toEqual([4, 5, 3, 5])
    expect(new Set(all).size).toBe(17)
    expect(addresses(buildPlan(1, account))).toEqual(all)
    const changedChain = addresses(buildPlan(9745, account))
    const changedWallet = addresses(buildPlan(1, plan.network.feeRecipient))
    expect([...changedChain, ...changedWallet].some(a => all.includes(a))).toBe(false)
    expect(() => buildPlan(11155111, account)).toThrow('Labs')
    for (const b of plan.batches) {
      const { args: [bytes] } = decodeFunctionData({ abi: parsed, data: b.data })
      let rest = bytes.slice(2)
      for (const c of b.contracts) {
        expect(rest.slice(0, 2)).toBe('00')
        expect(getAddress('0x' + rest.slice(2, 42))).toBe(CREATE_CALL)
        expect(BigInt('0x' + rest.slice(42, 106))).toBe(0n)
        const length = parseInt(rest.slice(106, 170), 16)
        expect('0x' + rest.slice(170, 170 + length * 2)).toBe(c.create.data)
        rest = rest.slice(170 + length * 2)
      }
      expect(rest).toBe('')
    }
  })

  it.each([1, 9745])('separates registration, KYC and retirement on %i', chainId => {
    const p = buildPlan(chainId, account)
    const f = safeFile(p, 'activate', 123456789)
    expect(f.chainId).toBe(String(chainId))
    expect(f.meta.createdFromSafeAddress).toBe(safe)
    expect(f.transactions.every(t => t.value === '0')).toBe(true)
    expect(f.transactions.map(t => t.to)).toEqual(p.factories.flatMap(a =>
      [p.network.controller, a, a, a, a, a]))
    expect(f.transactions.map(t => t.data.slice(0, 10))).toEqual(p.factories.flatMap(() => [
      'registerControllerFactory(address)', 'registerWithArchController()',
      ...Array(3).fill('addHooksTemplate(address,string,address,address,uint80,uint16,bytes32)'),
      'setNukeProtectionFactoryApproval(address,bool)',
    ].map(sig => toFunctionSelector(sig))))
    expect(p.approveKyc.map(t => t.to)).toEqual([p.network.kycFactory, p.network.kycFactory])
    expect(p.retire).toHaveLength(2)
    for (const t of p.retire) {
      expect(t.to).toBe(p.network.controller)
      expect(getAddress('0x' + t.data.slice(-40))).toBe(p.network.legacy)
    }
  })

  it('rebuilds a record and rejects changed recipients, identities and repeated hashes', () => {
    const data = record(plan, [plan.digest])
    expect(readRecord(JSON.stringify(data)).plan.digest).toBe(plan.digest)
    for (const change of [
      { safe: account }, { chainId: 9745 }, { deployer: plan.network.legacy },
      { hashes: [plan.digest, plan.digest] }, { hashes: ['0x00'] }, { kycApprovals: [] },
    ]) expect(() => readRecord(JSON.stringify({ ...data, ...change }))).toThrow()
  })

  it.each([1, 9745])('keeps the mainnet wallet limited to approvals after deployment on %i', async chainId => {
    const p = buildPlan(chainId, account)
    const approvals = kycActions(p)
    expect(walletActions(p)).toEqual(approvals)
    expect(approvals).toHaveLength(2)
    for (const [i, tx] of approvals.entries()) {
      expect(tx.account).toBe(p.network.kycAdmin)
      expect(tx.account).not.toBe(p.deployer)
      expect(tx.to).toBe(p.network.kycFactory)
      const args = decodeFunctionData({ abi: parseAbi(['function setHooksFactory(address,bool)']), data: tx.data }).args
      expect(args).toEqual([p.factories[i], true])
    }
    // An independent approval of the revolving factory must leave only standard pending.
    const client = { call: vi.fn().mockResolvedValueOnce({ data: '0x' + '0'.repeat(64) })
      .mockResolvedValueOnce({ data: '0x' + '0'.repeat(63) + '1' }) } as unknown as PublicClient
    expect(await pendingKyc(client, p)).toEqual(approvals.slice(0, 1))
    const hashes = [1, 2, 3, 4].map(n => ('0x' + String(n).repeat(64)) as `0x${string}`)
    const actions = { [approvals[0].label]: p.digest }
    const saved = record(p, hashes, actions)
    expect(readRecord(JSON.stringify(saved)).actions).toEqual(actions)
    expect(handoff(p, hashes, ['1', '2', '3', '4']).kycApprovals).toEqual(p.approveKyc)
    for (const invalid of [record(p, [], actions), record(p, hashes, { 'Register controller': p.digest }),
      record(p, hashes, { [approvals[0].label]: hashes[1] })]) {
      expect(() => readRecord(JSON.stringify(invalid))).toThrow()
    }
  })

  it('accepts an original deployment record only if the KYC calls still match', () => {
    const { kycApprovals, ...data } = record(plan, [plan.digest])
    const old = { ...data, kycApprovalsAfterRegistration: kycApprovals }
    expect(readRecord(JSON.stringify(old)).plan.digest).toBe(plan.digest)
    expect(() => readRecord(JSON.stringify({ ...old, kycApprovalsAfterRegistration: [] }))).toThrow()
  })

  it('compares the complete Safe file, including call order and metadata', () => {
    const f = safeFile(plan, 'activate', 123456789)
    const serialize = (file: unknown) => JSON.stringify(file, null, 2) + '\n'
    const original = serialize(f)
    expect(() => checkSafeFile(f, original)).not.toThrow()
    expect(() => checkSafeFile(f, serialize({ ...f, transactions: [...f.transactions].reverse() }))).toThrow()
    expect(() => checkSafeFile(f, original.replace(safe, account))).toThrow()
  })

  it('requires the actual inner success result from Safe simulation', async () => {
    const request = vi.fn()
    const client = { request } as unknown as PublicClient
    request.mockResolvedValueOnce('0x').mockRejectedValueOnce({ data: '0x' + '00'.repeat(64) })
    for (let i = 0; i < 2; i++) await expect(simulate(client, plan, 'activate')).rejects.toThrow('simulation failed')
    request.mockRejectedValueOnce({ cause: { data: '0x' + '00'.repeat(31) + '01' + '00'.repeat(32) } })
    await expect(simulate(client, plan, 'activate')).resolves.toBeUndefined()
  })
})
