import { setTimeout as sleep } from 'node:timers/promises'

// The API key is only used by this Node client. Never log a request URL,
// transport exception, or unfiltered response that might contain it.
export function etherscan(chainId, key, request = fetch, wait = sleep) {
  if (!key?.trim()) throw new Error('Set ETHERSCAN_API_KEY locally before publishing.')

  async function api(action, fields, post = false) {
    const url = new URL('https://api.etherscan.io/v2/api')
    url.search = new URLSearchParams({ chainid: String(chainId), apikey: key, module: 'contract', action })
    if (!post) for (const [k, v] of Object.entries(fields)) url.searchParams.set(k, v)
    await wait(500)
    try {
      const reply = await request(url, {
        ...(post && { method: 'POST', body: new URLSearchParams(fields) }),
        signal: AbortSignal.timeout(45_000), redirect: 'error',
      })
      if (!reply.ok) throw new Error()
      return await reply.json()
    } catch {
      throw new Error('Etherscan ' + action + ' request failed. Rerun to check existing results.')
    }
  }

  function failed(result) {
    const reason = typeof result === 'string' ? result.replaceAll(key, '[redacted]').slice(0, 240) : 'unexpected response'
    throw new Error('Etherscan verification failed. ' + reason)
  }

  async function published(target) {
    const { status, result } = await api('getsourcecode', { address: target.address })
    if (status !== '1' || !Array.isArray(result) || result.length !== 1) failed(result)
    const source = result[0]
    if (!source?.SourceCode || source.SimilarMatch) return false
    const args = (source.ConstructorArguments ?? '').replace(/^0x/i, '').toLowerCase()
    if (source.ContractName !== target.name || source.CompilerVersion !== target.compiler ||
        args !== target.constructorArgs.slice(2).toLowerCase()) {
      throw new Error('Published name, compiler or constructor arguments differ from the release.')
    }
    return true
  }

  return async function verify(target, submitted) {
    if (await published(target)) return 'already-verified'
    const { status, result } = await api('verifysourcecode', {
      contractaddress: target.address, contractname: target.path + ':' + target.name,
      sourceCode: target.sourceCode, codeformat: 'solidity-standard-json-input',
      compilerversion: target.compiler, constructorArguments: target.constructorArgs.slice(2),
      optimizationUsed: '1', runs: '1', evmVersion: 'cancun',
    }, true)
    if (status === '1') {
      if (typeof result !== 'string' || !/^[a-z0-9]{16,100}$/i.test(result)) failed(result)
      submitted(result)
      for (let i = 0; i < 30; i++) {
        await wait(4000)
        const reply = await api('checkverifystatus', { guid: result })
        if (reply.status === '1' && reply.result === 'Pass - Verified') break
        if (!/pending in queue/i.test(reply.result)) failed(reply.result)
        if (i === 29) throw new Error('Verification still queued. Check the saved GUID and retry later.')
      }
    } else if (!/already verified/i.test(result)) failed(result)
    // A GUID is only an acknowledgement. Even a successful job must have
    // a directly published source at this address, not a similar match.
    for (let i = 0; i < 5; i++) {
      if (await published(target)) return 'verified'
      await wait(2500)
    }
    throw new Error('Exact source is not visible at this address yet. Recheck after indexing.')
  }
}
