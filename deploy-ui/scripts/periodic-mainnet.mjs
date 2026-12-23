// One Labs transaction per mainnet. Keep the public source record and the
// original release package intact. Only cast opens a wallet.
import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { resolve } from 'node:path'
import { parseArgs } from 'node:util'
import { createPublicClient, formatEther, http, isHash } from 'viem'
import { runnerImport } from 'vite'
import networks from '../src/foundation/forks.json' with { type: 'json' }
import { verificationInputs } from './verification-inputs.mjs'
import { originalEvidence, savePeriodicHandoff } from './periodic-handoff.mjs'

const root = resolve(import.meta.dirname, '..')
const targets = {
  ethereum: { id: 1, folder: 'mainnet', name: 'Ethereum', symbol: 'ETH' },
  plasma: { id: 9745, folder: 'plasma-mainnet', name: 'Plasma', symbol: 'XPL' },
}

// Disable terminal echo before displaying any signing prompt. The key stays
// in Foundry even if input arrives as soon as the first prompt is printed.
function signAndSend({ request, gas, nonce, cap, id, rpc, account, journal }) {
  if (!process.stdin.isTTY) throw Error('Use an interactive terminal to sign.')
  const signer = account ? ['--account', account] : ['--interactive']
  const env = { HOME: process.env.HOME, PATH: process.env.PATH, TERM: process.env.TERM, ETH_RPC_URL: rpc }
  execFileSync('cast', ['--version'], { env })
  const tty = args => execFileSync('stty', args, { stdio: ['inherit', 'pipe', 'inherit'], encoding: 'utf8' })
  const mode = tty(['-g']).trim()
  // Reserve the journal before signing. An interrupted send is ambiguous.
  writeFileSync(journal, '', { flag: 'wx', mode: 0o600 })
  try {
    tty(['-echo'])
    console.log('One deployment. Wait for the Foundry ' + (account ? 'keystore' : 'private key') + ' prompt.')
    const result = spawnSync('cast', ['send', request.to, '--data', request.data,
      '--chain', String(id), '--from', request.account, '--nonce', String(nonce),
      '--gas-limit', String(gas), '--gas-price', String(cap), '--async', ...signer], {
      env, stdio: ['inherit', 'pipe', 'inherit'], encoding: 'utf8',
    })
    const hash = result.stdout?.trim().match(/0x[0-9a-fA-F]{64}$/)?.[0]
    if (result.status !== 0 || !hash) throw Error('Check the wallet before retrying. Journal: ' + journal)
    writeFileSync(journal, hash + '\n', { mode: 0o600, flush: true })
    return hash
  } finally {
    tty([mode])
  }
}

async function main() {
  const { values, positionals } = parseArgs({
    options: { send: { type: 'boolean' }, account: { type: 'string' }, receipt: { type: 'string' } },
    allowPositionals: true,
  })
  const [key] = positionals
  if (positionals.length !== 1 || !Object.hasOwn(targets, key) ||
      (values.account !== undefined && (!values.send || !/^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$/.test(values.account))) ||
      (values.receipt !== undefined && (values.send || !isHash(values.receipt)))) {
    throw Error('Usage: npm run periodic -- ethereum|plasma [--send [--account NAME] | --receipt HASH]')
  }
  const { id, name, folder, symbol } = targets[key]
  const dir = resolve(root, '../deployments', folder)
  const prefix = 'wildcat-v2.5.12-' + key
  const { raw: original } = originalEvidence(dir, id)
  const journal = resolve(dir, 'ceremony-evidence', prefix + '-periodic.tx')
  const { env, url } = networks[id]
  const rpc = process.env[env] || url
  const client = createPublicClient({ transport: http(rpc, { timeout: 30000, retryCount: 2 }), ccipRead: false, cacheTime: 0 })
  const { module: { preparePeriodic, checkPeriodic } } = await runnerImport('./src/foundation/periodic.ts', {
    root, configFile: false, envDir: false, define: { __REHEARSAL_SESSION__: 'null' },
  })
  verificationInputs()
  const saved = existsSync(journal) ? readFileSync(journal, 'utf8').trim() : undefined
  if (saved !== undefined && values.send) throw Error('A send attempt is recorded. Recheck without --send.')
  if (saved && values.receipt && saved !== values.receipt) throw Error('The supplied hash conflicts with ' + journal)
  let hash = values.receipt ?? saved
  if (hash !== undefined && !isHash(hash)) {
    throw Error('An earlier signing attempt has no saved hash. Check the Labs wallet and recover with --receipt HASH. Journal: ' + journal)
  }
  console.log(name + ' mainnet · chain ' + id)
  if (!hash) {
    const { request, gas, balance, price, nonce, address, digest } = await preparePeriodic(client, id, original)
    const cap = price * 2n
    console.log('Labs wallet', request.account, 'nonce', nonce)
    console.log('New periodic store', address, '· 24 h period / 8 h window minimums')
    console.log('Revised plan', digest)
    console.log('Gas limit', String(gas), '· maximum cost', formatEther(gas * cap), symbol, '· balance', formatEther(balance), symbol)
    if (price <= 0n || gas * cap > balance) throw Error('Check network gas prices and the Labs wallet balance.')
    if (!values.send) return console.log('Preflight passed. No transaction sent.')
    mkdirSync(resolve(dir, 'ceremony-evidence'), { recursive: true })
    hash = signAndSend({ request, gas, nonce, cap, id, rpc, account: values.account, journal })
    console.log('Submitted', hash)
    await client.waitForTransactionReceipt({ hash, timeout: 180000 })
  }
  console.log('Checking', hash)
  const result = await checkPeriodic(client, id, original, hash)
  if (!saved) {
    mkdirSync(resolve(dir, 'ceremony-evidence'), { recursive: true })
    writeFileSync(journal, hash + '\n', { mode: 0o600 })
  }
  if (!result.finalized) {
    return console.log('Receipt verified. Waiting for finality. Recheck with npm run periodic -- ' + key)
  }
  const destination = resolve(homedir(), 'Downloads', 'Wildcat-v2.5.12-' + name + '-Periodic')
  savePeriodicHandoff(destination, name, prefix, dir, result)
  console.log('Finalized and simulated. Updated handoff:', destination)
}

main().catch(error => {
  console.error(error.shortMessage ?? error.message?.split('\n')[0] ?? 'Periodic verification failed.')
  process.exitCode = 1
})
