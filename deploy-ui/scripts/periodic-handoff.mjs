import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { basename, dirname, resolve } from 'node:path'
import { keccak256, stringToHex } from 'viem'

const json = v => JSON.stringify(v, (_, x) => typeof x === 'bigint' ? String(x) : x, 2) + '\n'
const sha = bytes => createHash('sha256').update(bytes).digest('hex')

// These are the two finalized Labs archives, including explorer verification.
// Earlier attempts in the evidence directories may have incomplete receipts.
export function originalEvidence(dir, chainId) {
  const file = {
    1: 'v2.5.12-1-2026-12-22T23-53-06.402Z.zip',
    9745: 'v2.5.12-9745-2026-12-23T06-20-27.684Z.zip',
  }[chainId]
  const path = resolve(dir, 'ceremony-evidence', file)
  const bytes = readFileSync(path)
  const checksum = readFileSync(path + '.sha256', 'utf8')
  if (checksum.trim() !== sha(bytes) + '  ' + file) throw Error('Check the original evidence checksum for ' + file)
  const raw = execFileSync('unzip', ['-p', path, 'record.json'], { encoding: 'utf8', maxBuffer: 65536 })
  return { file, bytes, checksum, raw }
}

// Assemble under a temporary name. Leave existing evidence and any previously
// delivered package untouched, including on an interrupted run.
export function savePeriodicHandoff(destination, name, prefix, dir, result) {
  if (!result.finalized) throw Error('Wait for the replacement receipt to finalize.')
  if (existsSync(destination)) throw Error('Preserving the existing folder. Check its SHA256SUMS before use: ' + destination)
  const { batch, link, snapshot, checkpoint } = result
  const { record, handoff } = snapshot
  const prior = originalEvidence(dir, record.chainId)
  const updated = handoff.contracts.PeriodicTermHooks
  const file = prefix + '-periodic-activate.json'
  const archive = basename(destination) + '-Foundation.zip'
  const parent = dirname(destination)
  mkdirSync(parent, { recursive: true })
  const work = mkdtempSync(resolve(parent, '.wildcat-periodic-'))
  try {
    mkdirSync(resolve(work, 'Foundation'))
    mkdirSync(resolve(work, 'Labs'))
    const sums = []
    const save = (path, bytes) => {
      writeFileSync(resolve(work, path), bytes, { flag: 'wx' })
      sums.push(sha(bytes) + '  ' + path)
    }
    const hash = keccak256(stringToHex(json(batch)))
    save('Foundation/' + file, json(batch))
    save('Foundation/START-HERE.txt', `Wildcat v2.5.12  |  ${name} mainnet  |  Chain ${record.chainId}

Use this updated package only. Discard the earlier registration file.
Wait for Labs to confirm the rollout. If a previous proposal is pending,
stop and contact Labs before signing.

1. Open your usual Safe app on ${name} mainnet. Check the Safe address.
   ${record.safe}

2. A Safe owner or authorized proposer opens New transaction, then
   Transaction Builder. Import the one JSON file in this folder.
   ${file}

3. Review one batch of 12 calls. Each sends zero native currency.
   Calls 1–6 configure the standard factory. Calls 7–12 configure the
   revolving factory. Each group registers the factory and controller,
   adds three templates and approves the wrapper factory.

   Controller   ${handoff.archController}
   Standard     ${handoff.standardFactory}
   Revolving    ${handoff.revolvingFactory}

   Calls 5 and 11 must both register PeriodicTermHooks at
   ${updated.address}
   with this creation code hash
   ${handoff.templates[2].hash}
   The minimum period is 24 hours and the minimum window is 8 hours.
   All templates use a 500 bps protocol fee and zero origination fee.

4. If the details match and simulation succeeds, propose once.
   Three of five owners approve the same proposal. A proposer who signs
   as an owner counts toward the three. One executor submits it, pays
   gas and sends the transaction link to Labs. Execution enables both
   factories. The old factory stays registered.

Stop if Safe reports any mismatch or warning. No private key is needed.
`)
    save('Labs/' + prefix + '-periodic-record.json', json(record))
    save('Labs/' + prefix + '-periodic-handoff.json', json(handoff))
    save('Labs/' + prefix + '-periodic-evidence.json', json(snapshot))
    save('Labs/' + prior.file, prior.bytes)
    save('Labs/' + prior.file + '.sha256', prior.checksum)
    save('Labs/kyc-v2.json', readFileSync(resolve(dir, 'kyc-v2.json')))
    save('Labs/return-to-' + name.toLowerCase() + '.txt', 'http://127.0.0.1:5198/' + link + '\n')
    save('README.md', `# Wildcat v2.5.12 on ${name} mainnet

Labs verified the replacement through finalized block ${checkpoint}.
Activation still requires the Foundation Safe. Check for an earlier
proposal before submitting the updated batch. Share only
[${archive}](${archive}) once the subgraph, SDK and app are ready.

- Updated deployment digest \`${record.digest}\`
- Safe JSON Keccak-256 \`${hash}\`
- New periodic store \`${updated.address}\` at block ${updated.startBlock}
- Creation code hash \`${handoff.templates[2].hash}\`
- Deployment transaction \`${updated.transactionHash}\`

Use [the updated handoff](Labs/${prefix}-periodic-handoff.json) for
integration. Index \`PeriodicTermHooks\`. Keep \`SupersededPeriodicTermHooks\`
for deployment history only. The other addresses, roles and approvals are
unchanged. The [original evidence archive](Labs/${prior.file}) preserves
the first six receipts and explorer verification. Use the updated files
for activation and indexing.

Load [the updated record](Labs/${prefix}-periodic-record.json) in the
updated ceremony to check the Safe file or review activation. Use the same
record with \`npm run verify:deployment\` and the mined Safe execution hash.
Retirement is a separate step after cutover.
`)
    const zip = execFileSync('zip', ['-q', '-X', '-', 'START-HERE.txt', file], { cwd: resolve(work, 'Foundation') })
    save(archive, zip)
    writeFileSync(resolve(work, 'SHA256SUMS'), sums.sort().join('\n') + '\n')
    renameSync(work, destination)
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
}
