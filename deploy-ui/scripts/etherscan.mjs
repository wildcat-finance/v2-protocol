import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'

const jobId = /^[a-z0-9]{16,100}$/i
const identity = ['address', 'name', 'path', 'compiler', 'inputHash', 'constructorArgs']
const maxRounds = 60

// Old reports can supply a job ID. Only a fresh exact listing can establish success.
export function resumeJobs(base, release, report) {
  const prefix = release + '-' + report.chainId + '-'
  const dirs = readdirSync(base, { withFileTypes: true })
    .filter(d => d.isDirectory() && d.name.startsWith(prefix)).map(d => d.name).sort().reverse()
  const missing = new Set(report.contracts)
  for (const dir of dirs) {
    if (!missing.size) break
    let old
    try {
      old = JSON.parse(readFileSync(join(base, dir, 'explorer.json'), 'utf8'))
    } catch (error) {
      if (error.code === 'ENOENT' || error instanceof SyntaxError) continue
      throw error
    }
    if (old?.chainId !== report.chainId || old.digest !== report.digest || !Array.isArray(old.contracts)) continue
    for (const entry of missing) {
      const prev = old.contracts.find(c => c && identity.every(k => c[k] === entry[k]))
      // Receipt-only runs and interrupted runs can leave untouched rows.
      if (!prev || prev.status === 'not-submitted') continue
      missing.delete(entry)
      const hasId = typeof prev.guid === 'string' && jobId.test(prev.guid)
      if (prev.status !== 'indexing' && !(prev.status === 'submitted' && hasId)) continue
      entry.status = prev.status
      if (hasId) entry.guid = prev.guid
    }
  }
}

// The API key is only used by this Node client. Never log a request URL,
// transport exception, or unfiltered response that might contain it.
export function etherscan(chainId, key, request = fetch, wait = sleep, log = console.log) {
  if (!key?.trim()) throw new Error('Set ETHERSCAN_API_KEY locally before publishing.')

  async function api(action, fields, post = false) {
    const url = new URL('https://api.etherscan.io/v2/api')
    url.search = new URLSearchParams({ chainid: String(chainId), apikey: key, module: 'contract', action })
    if (!post) for (const [k, v] of Object.entries(fields)) url.searchParams.set(k, v)
    const delays = [5, 15, 30]
    for (let attempt = 0; ; attempt++) {
      await wait(1000)
      let reply, body
      try {
        reply = await request(url, {
          ...(post && { method: 'POST', body: new URLSearchParams(fields) }),
          signal: AbortSignal.timeout(45_000), redirect: 'error',
        })
        if (reply.ok) body = await reply.json()
      } catch { /* A lost response doesn't tell us whether the POST was accepted. */ }
      const throttled = reply?.status === 429 || (body?.status === '0' && /max rate limit/i.test(body.result))
      const transient = !reply || reply.status >= 500 || (reply.ok && !body) ||
        (body?.status === '0' && /server too busy|query timeout/i.test(body.result))
      if (attempt < delays.length && (throttled || (!post && transient))) {
        const retryAfter = Number(reply?.headers?.get('Retry-After'))
        const delay = Math.max(delays[attempt], Number.isFinite(retryAfter) ? retryAfter : 0)
        if (delay > 300) throw new Error('Etherscan requested a long pause. Rerun later to resume.')
        log('Retrying', action, 'in', delay, 'seconds.')
        await wait(delay * 1000)
        continue
      }
      if (!body) throw new Error('Etherscan ' + action + ' request failed. Rerun to check existing results.')
      return body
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

  async function submit(target) {
    const { status, result } = await api('verifysourcecode', {
      contractaddress: target.address, contractname: target.path + ':' + target.name,
      sourceCode: target.sourceCode, codeformat: 'solidity-standard-json-input',
      compilerversion: target.compiler, constructorArguments: target.constructorArgs.slice(2),
      optimizationUsed: '1', runs: '1', evmVersion: 'cancun',
    }, true)
    if (status === '1') {
      if (typeof result !== 'string' || !jobId.test(result)) failed(result)
      return result
    }
    if (!/already verified/i.test(result)) failed(result)
  }

  return async function verify(targets, entries, save) {
    function update(entry, status) {
      entry.status = status
      entry.checkedAt = new Date().toISOString()
      save()
      log(entry.name, status)
    }

    // Send one request at a time. A queued build shouldn't hold up unrelated contracts.
    const pending = new Map()
    for (const [i, target] of targets.entries()) {
      const entry = entries[i]
      log('Checking explorer', entry.name, entry.address)
      if (await published(target)) {
        update(entry, 'already-verified')
        continue
      }
      if (entry.status === 'not-submitted') {
        entry.guid = await submit(target)
        update(entry, entry.guid ? 'submitted' : 'indexing')
      } else {
        log(entry.name, entry.guid ? 'resuming saved job' : 'waiting for source listing')
      }
      pending.set(entry, target)
    }

    for (let round = 1; pending.size && round <= maxRounds; round++) {
      const seconds = Math.min(30, round * 10)
      log(targets.length - pending.size + '/' + targets.length, 'confirmed. Poll', round + '/' + maxRounds, 'in', seconds, 'seconds.')
      await wait(seconds * 1000)
      for (const [entry, target] of pending) {
        if (entry.status === 'submitted') {
          const { status, result } = await api('checkverifystatus', { guid: entry.guid })
          if (/pending in queue/i.test(result)) {
            // The address can be indexed before the job status catches up.
            if (round % 5 !== 0 && round !== maxRounds) continue
          } else if ((status === '1' && result === 'Pass - Verified') || /already verified/i.test(result)) {
            update(entry, 'indexing')
          } else {
            if (/^fail\b|invalid guid/i.test(result)) update(entry, 'failed')
            failed(result)
          }
        }
        if (await published(target)) {
          update(entry, 'verified')
          pending.delete(entry)
        }
      }
    }
    if (pending.size) {
      const names = [...pending.keys()].map(e => e.name).join(', ')
      throw new Error('Exact source still pending for ' + names + '. Rerun with the same export to resume.')
    }
  }
}
