import { expect, it, vi } from 'vitest'
import { etherscan } from './etherscan.mjs'

const target = {
  name: 'HooksFactory', address: '0x1266447cd44AA9645CCd930d380c76606f823644',
  path: 'src/HooksFactory.sol', compiler: 'v0.8.25+commit.b61c2a91',
  constructorArgs: '0x00ab', sourceCode: '{"language":"Solidity"}',
}
const listed = {
  SourceCode: target.sourceCode, ContractName: target.name, CompilerVersion: target.compiler,
  ConstructorArguments: '00AB', SimilarMatch: '',
}
const guid = '0123456789abcdef0123456789abcdef'
const response = (result, status = '1') => Response.json({ status, result })
const missing = () => response([{ SourceCode: '' }])
const verify = request => etherscan(1, 'test-key', request, async () => {})

it('submits the standard input, waits for the GUID and checks the final source listing', async () => {
  const request = vi.fn().mockResolvedValueOnce(missing()).mockResolvedValueOnce(response(guid))
    .mockResolvedValueOnce(response('Pending in queue', '0')).mockResolvedValueOnce(response('Pass - Verified'))
    .mockResolvedValueOnce(response([listed]))
  const saved = vi.fn()
  await expect(verify(request)(target, saved)).resolves.toBe('verified')
  expect(saved).toHaveBeenCalledWith(guid)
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
  await expect(verify(request)(target)).resolves.toBe('already-verified')
  await expect(verify(request)(target)).rejects.toThrow('constructor')
  expect(request).toHaveBeenCalledTimes(2)
})

it('does not count a similar listing or a failed job as verified', async () => {
  const similar = () => response([{ ...listed, SimilarMatch: target.address }])
  const request = vi.fn().mockResolvedValueOnce(similar()).mockResolvedValueOnce(response('Already Verified', '0'))
    .mockImplementation(async () => similar())
  await expect(verify(request)(target)).rejects.toThrow('Exact source')
  const rejected = vi.fn().mockResolvedValueOnce(missing()).mockResolvedValueOnce(response(guid))
    .mockResolvedValueOnce(response('Fail - Unable to verify', '0'))
  await expect(verify(rejected)(target, vi.fn())).rejects.toThrow('Unable to verify')
})

it('does not expose request credentials on failure', async () => {
  const failure = vi.fn().mockRejectedValueOnce(new Error('request?apikey=test-key'))
    .mockResolvedValueOnce(response('Invalid API key test-key', '0'))
  for (let i = 0; i < 2; i++) await expect(verify(failure)(target)).rejects.not.toThrow('test-key')
  expect(() => etherscan(1, '')).toThrow('ETHERSCAN_API_KEY')
})
