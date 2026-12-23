import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, it, vi } from 'vitest'
import { etherscan, resumeJobs } from './etherscan.mjs'

const target = {
  name: 'HooksFactory', address: '0x1266447cd44AA9645CCd930d380c76606f823644',
  path: 'src/HooksFactory.sol', compiler: 'v0.8.25+commit.b61c2a91',
  constructorArgs: '0x00ab', sourceCode: '{"language":"Solidity"}', inputHash: '0x1234',
}
const listed = {
  SourceCode: target.sourceCode, ContractName: target.name, CompilerVersion: target.compiler,
  ConstructorArguments: '00AB', SimilarMatch: '',
}
const guid = '0123456789abcdef0123456789abcdef'
const response = (result, status = '1') => Response.json({ status, result })
const missing = () => response([{ SourceCode: '' }])
const row = (t = target) => ({ ...t, status: 'not-submitted' })
const verify = (request, wait = vi.fn()) => etherscan(1, 'test-key', request, wait, vi.fn())

it('submits the standard input, waits for the GUID and checks the final source listing', async () => {
  const request = vi.fn().mockResolvedValueOnce(missing()).mockResolvedValueOnce(response(guid))
    .mockResolvedValueOnce(response('Pending in queue', '0')).mockResolvedValueOnce(response('Pass - Verified'))
    .mockResolvedValueOnce(response([listed]))
  const entry = row()
  const saved = []
  await verify(request)([target], [entry], () => saved.push({ ...entry }))
  expect(saved[0]).toMatchObject({ status: 'submitted', guid })
  expect(saved.map(e => e.status)).toEqual(['submitted', 'indexing', 'verified'])
  const [url, options] = request.mock.calls[1]
  expect(url.origin).toBe('https://api.etherscan.io')
  expect(url.searchParams.get('chainid')).toBe('1')
  expect(url.searchParams.get('action')).toBe('verifysourcecode')
  expect(options.method).toBe('POST')
  expect(Object.fromEntries(options.body)).toMatchObject({
    constructorArguments: '00ab', codeformat: 'solidity-standard-json-input',
    contractname: 'src/HooksFactory.sol:HooksFactory', contractaddress: target.address, sourceCode: target.sourceCode,
  })
  expect(request.mock.calls[2][0].searchParams.get('guid')).toBe(guid)
})

it('skips an existing match and rejects wrong constructor data', async () => {
  const request = vi.fn().mockResolvedValueOnce(response([listed]))
    .mockResolvedValueOnce(response([{ ...listed, ConstructorArguments: '00ac' }]))
  const entry = row()
  await verify(request)([target], [entry], vi.fn())
  expect(entry.status).toBe('already-verified')
  await expect(verify(request)([target], [row()], vi.fn())).rejects.toThrow('constructor')
  expect(request).toHaveBeenCalledTimes(2)
})

it('does not count a similar listing or a failed job as verified', async () => {
  const similar = () => response([{ ...listed, SimilarMatch: target.address }])
  const request = vi.fn().mockResolvedValueOnce(similar()).mockResolvedValueOnce(response('Already Verified', '0'))
    .mockImplementation(async () => similar())
  await expect(verify(request)([target], [row()], vi.fn())).rejects.toThrow('Exact source')
  const rejected = vi.fn().mockResolvedValueOnce(missing()).mockResolvedValueOnce(response(guid))
    .mockResolvedValueOnce(response('Fail - Unable to verify', '0'))
  const entry = row()
  await expect(verify(rejected)([target], [entry], vi.fn())).rejects.toThrow('Unable to verify')
  expect(entry.status).toBe('failed')
})

it('lets later submissions finish while a slow job queues and its source indexes', async () => {
  const other = { ...target, name: 'Other', address: '0xba1B53A23167645C959C3936Ca45b22a586C25ec' }
  const entries = [row(), row(other)]
  const second = 'abcdef0123456789'
  const finished = []
  let polls = 0, reads = 0
  const request = vi.fn(async (url, options) => {
    const id = url.searchParams.get('guid')
    if (options.method === 'POST') return response(options.body.get('contractaddress') === target.address ? guid : second)
    if (id === guid) return ++polls > 31 ? response('Pass - Verified') : response('Pending in queue', '0')
    if (id === second) return response('Pass - Verified')
    if (url.searchParams.get('address') === other.address) {
      return polls ? response([{ ...listed, ContractName: other.name }]) : missing()
    }
    return polls > 31 && ++reads > 6 ? response([listed]) : missing()
  })
  const wait = vi.fn()
  await verify(request, wait)([target, other], entries, () => {
    for (const e of entries) if (e.status === 'verified' && !finished.includes(e.name)) finished.push(e.name)
  })
  expect(finished).toEqual([other.name, target.name])
  expect(request.mock.calls.slice(0, 4).map(([url]) => url.searchParams.get('action')))
    .toEqual(['getsourcecode', 'verifysourcecode', 'getsourcecode', 'verifysourcecode'])
  expect(request.mock.calls.filter(([, options]) => options.method === 'POST')).toHaveLength(2)
  expect(polls).toBe(32)
  expect(wait).toHaveBeenCalledWith(30_000)
})

it('reuses only the latest matching pending job across exports and rechecks the listing', async ({ onTestFinished }) => {
  const dir = mkdtempSync(join(tmpdir(), 'etherscan-test-'))
  onTestFinished(() => rmSync(dir, { recursive: true, force: true }))
  const report = { chainId: 1, digest: 'deployment', contracts: [row()] }
  function save(index, entry, overrides = {}) {
    const run = join(dir, 'v2.5.12-1-' + index)
    mkdirSync(run)
    writeFileSync(join(run, 'explorer.json'), JSON.stringify({ ...report, contracts: [entry], ...overrides }))
  }
  const job = { ...row(), guid, status: 'submitted' }
  save(1, { ...job, guid: 'abcdef0123456789' })
  save(2, job)
  save(3, row())
  save(4, { ...job, inputHash: 'wrong', guid: 'abcdef0123456789' })
  save(5, { ...job, constructorArgs: '0x00ac', guid: 'abcdef0123456789' })
  save(6, { ...job, guid: 'abcdef0123456789' }, { digest: 'unrelated' })
  save(7, { ...job, guid: 'abcdef0123456789' }, { chainId: 9745 })
  resumeJobs(dir, 'v2.5.12', report)
  expect(report.contracts[0]).toEqual(job)
  const request = vi.fn().mockResolvedValueOnce(missing()).mockResolvedValueOnce(response('Pass - Verified'))
    .mockResolvedValueOnce(response([listed]))
  await verify(request)([target], report.contracts, vi.fn())
  expect(request.mock.calls.map(([url]) => url.searchParams.get('action')))
    .toEqual(['getsourcecode', 'checkverifystatus', 'getsourcecode'])
  expect(request.mock.calls[1][0].searchParams.get('guid')).toBe(guid)
  expect(report.contracts[0].status).toBe('verified')
  save(8, { ...job, status: 'failed' })
  const next = { ...report, contracts: [row()] }
  resumeJobs(dir, 'v2.5.12', next)
  expect(next.contracts[0]).toEqual(row())
})

it('keeps a still-queued job after the polling limit and accepts only an exact listing on retry', async () => {
  const entry = row()
  const request = vi.fn(async url => {
    const action = url.searchParams.get('action')
    if (action === 'getsourcecode') return missing()
    if (action === 'verifysourcecode') return response(guid)
    return response('Pending in queue', '0')
  })
  await expect(verify(request)([target], [entry], vi.fn())).rejects.toThrow('Rerun with the same export')
  expect(entry).toMatchObject({ status: 'submitted', guid })
  const retry = vi.fn().mockResolvedValueOnce(response([listed]))
  await verify(retry)([target], [entry], vi.fn())
  expect(retry).toHaveBeenCalledOnce()
  expect(entry.status).toBe('already-verified')
})

it('checks the live source while indexing even if a status stays pending', async () => {
  const entries = [{ ...row(), status: 'submitted', guid }]
  let polls = 0
  const request = vi.fn(async url => {
    if (url.searchParams.get('action') === 'checkverifystatus') {
      polls++
      return response('Pending in queue', '0')
    }
    return polls ? response([listed]) : missing()
  })
  await verify(request)([target], entries, vi.fn())
  expect(entries[0].status).toBe('verified')
  expect(polls).toBe(5)
  expect(request.mock.calls.every(([, options]) => !options.method)).toBe(true)
})

it('backs off on temporary read errors without repeating an ambiguous POST', async () => {
  const wait = vi.fn()
  const request = vi.fn().mockResolvedValueOnce(new Response('', { status: 429, headers: { 'Retry-After': '12' } }))
    .mockResolvedValueOnce(response('Max rate limit reached', '0')).mockResolvedValueOnce(new Response('', { status: 503 }))
    .mockResolvedValueOnce(missing()).mockRejectedValueOnce(new Error('lost POST response?apikey=test-key'))
  await expect(verify(request, wait)([target], [row()], vi.fn())).rejects.toThrow('verifysourcecode request failed')
  expect(request).toHaveBeenCalledTimes(5)
  expect(wait.mock.calls.flat().filter(ms => ms > 1000)).toEqual([12000, 15000, 30000])
})

it('does not expose request credentials on failure', async () => {
  const transport = vi.fn().mockRejectedValue(new Error('request?apikey=test-key'))
  const invalid = vi.fn().mockResolvedValueOnce(response('Invalid API key test-key', '0'))
  for (const failure of [transport, invalid]) {
    await expect(verify(failure)([target], [row()], vi.fn())).rejects.not.toThrow('test-key')
  }
  expect(invalid).toHaveBeenCalledOnce()
  expect(() => etherscan(1, '')).toThrow('ETHERSCAN_API_KEY')
})
