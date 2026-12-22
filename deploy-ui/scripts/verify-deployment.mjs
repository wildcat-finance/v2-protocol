import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdirSync, readFileSync, renameSync, statSync, writeFileSync } from 'node:fs'
import { basename, resolve } from 'node:path'
import { parseArgs } from 'node:util'
import { createPublicClient, http } from 'viem'
import { runnerImport } from 'vite'
import networks from '../src/foundation/forks.json' with { type: 'json' }
import { verificationInputs, verificationTargets } from './verification-inputs.mjs'
import { etherscan } from './etherscan.mjs'

const folders = { 1: 'mainnet', 11155111: 'sepolia', 9745: 'plasma-mainnet', 9746: 'plasma-testnet' }
const root = resolve(import.meta.dirname, '../..')

function archive(dir, files) {
  const bytes = execFileSync('zip', ['-q', '-X', '-', ...files], { cwd: dir, maxBuffer: 8 * 1024 * 1024 })
  const path = dir + '.zip'
  writeFileSync(path, bytes, { flag: 'wx' })
  const digest = createHash('sha256').update(bytes).digest('hex')
  writeFileSync(path + '.sha256', digest + '  ' + basename(path) + '\n', { flag: 'wx' })
  console.log('Saved archive and SHA-256 checksum', path)
}

async function checkpoint(client, receipts) {
  const head = await client.getBlock({ blockTag: 'finalized' }).catch(() => null)
  for (const receipt of receipts) {
    const block = await client.getBlock({ blockNumber: receipt.blockNumber })
    if (block.hash !== receipt.blockHash) throw new Error('Receipt block changed. Recheck after the chain settles.')
  }
  return {
    finalizedCheckpoint: head && { blockNumber: head.number, blockHash: head.hash },
    allReceiptsFinalized: !!head && receipts.every(r => r.blockNumber <= head.number),
  }
}

async function main() {
  const { values, positionals } = parseArgs({
    options: {
      prepare: { type: 'boolean' }, publish: { type: 'boolean' }, out: { type: 'string' },
      activation: { type: 'string' }, retirement: { type: 'string' },
    },
    allowPositionals: true,
  })
  if (values.prepare ? positionals.length || Object.keys(values).length !== 1 : positionals.length !== 1) {
    throw new Error('Use --prepare or provide a record or evidence file with optional --publish and --out DIRECTORY.')
  }
  if (values.prepare) {
    const inputs = verificationInputs()
    for (const input of inputs.values()) console.log(input.name, input.inputHash)
    console.log('Source inputs match the release artifacts. No RPC or explorer calls made.')
    return
  }

  const [file] = positionals
  if (statSync(file).size > 2 * 1024 * 1024) throw new Error('Deployment export too large.')
  const { module: { readExport, recheckEvidence, safeExecution, json } } = await runnerImport('./src/foundation/evidence.ts', {
    root: resolve(root, 'deploy-ui'), configFile: false, envDir: false, define: { __REHEARSAL_SESSION__: 'null' },
  })
  const run = readExport(readFileSync(file, 'utf8'))
  const { network } = run.plan
  const { env, url } = networks[network.id]
  const client = createPublicClient({
    transport: http(process.env[env] || url, { retryCount: 2, timeout: 30_000 }), cacheTime: 0, ccipRead: false,
  })
  console.log('Checking', network.label, run.plan.deployer, run.plan.digest)
  const snapshot = await recheckEvidence(client, run)
  if (snapshot.unrecordedWalletCalls.length) {
    console.warn('Wallet calls without receipts in this export:', snapshot.unrecordedWalletCalls.join(', '))
  }
  const executions = {}
  if (values.activation) executions.activation = await safeExecution(client, run.plan, 'activate', values.activation)
  if (values.retirement) executions.retirement = await safeExecution(client, run.plan, 'retire', values.retirement)
  const finality = await checkpoint(client, [
    ...Object.values(snapshot.receipts), ...Object.values(executions).map(e => e.receipt),
  ])
  if (!finality.allReceiptsFinalized) console.warn('Finality unconfirmed. Rerun later for a finalized archive.')
  const base = values.out || resolve(root, 'deployments', folders[network.id], 'ceremony-evidence')
  const dir = resolve(base, snapshot.record.release + '-' + network.id + '-' + snapshot.recordedAt.replaceAll(':', '-'))
  mkdirSync(base, { recursive: true })
  mkdirSync(dir)
  const files = new Set()
  const write = (name, value) => {
    const path = resolve(dir, name)
    writeFileSync(path + '.tmp', json(value), { mode: 0o600 })
    renameSync(path + '.tmp', path)
    files.add(name)
  }
  write('evidence.json', snapshot)
  write('record.json', snapshot.record)
  write('handoff.json', snapshot.handoff)
  write('finality.json', finality)
  if (Object.keys(executions).length) write('safe-executions.json', executions)
  console.log('Saved', Object.keys(snapshot.receipts).length, 'checked wallet receipts and', snapshot.contracts.length,
    'runtime hashes to', dir)

  try {
    await checkSources(run, snapshot, write, values.publish)
  } finally {
    archive(dir, files)
  }
}

async function checkSources(run, snapshot, write, publish) {
  const { network } = run.plan
  const targets = verificationTargets(verificationInputs(), run.plan, snapshot)
  const report = {
    chainId: network.id, digest: run.plan.digest,
    checkout: execFileSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' }).trim(),
    contracts: targets.map(({ name, address, path, compiler, inputHash, constructorArgs }) =>
      ({ name, address, path, compiler, inputHash, constructorArgs, status: 'not-submitted' })),
  }
  const save = () => write('explorer.json', report)
  save()
  if (!publish) {
    console.log('Prepared', targets.length, 'source verification requests. No explorer calls made.')
    return
  }
  const verify = etherscan(network.id, process.env.ETHERSCAN_API_KEY)
  for (const [i, target] of targets.entries()) {
    const entry = report.contracts[i]
    console.log('Checking explorer', entry.name, entry.address)
    entry.status = await verify(target, guid => {
      entry.guid = guid
      entry.status = 'submitted'
      save()
    })
    entry.checkedAt = new Date().toISOString()
    save()
    console.log(entry.name, entry.status)
  }
  console.log('Confirmed', targets.length, 'source listings. Storage images are documented in evidence.json.')
}

main().catch(error => {
  // viem's long error includes the RPC URL and can include provider credentials.
  console.error(error.shortMessage || error.message)
  process.exitCode = 1
})
