import { Fragment, useEffect, useRef, useState } from 'react'
import { decodeFunctionData, getAddress, keccak256, parseAbi, stringToHex, type Address } from 'viem'
import { forkSafe, type ForkProposal } from './forkSafe'
import { forkClients, withForkAccount } from './rehearsal'
import { storageKey, type Run } from './runner'
import { safe, type Call, type Plan } from './plan'
import { requireMatch } from './checks'
import type { Phase } from './files'
import type { SafeView } from './resume'
import './safeRehearsal.css'

type Props = {
  run: Run
  phase: Phase
  file: string
  initial?: ForkProposal
  confirmed: boolean
  confirm: (value: boolean) => void
  remember: (view: SafeView) => void
  download: (name: string, text: string) => void
  close: (execution?: string) => void
}

const steps = ['Import', 'Propose', 'Confirm', 'Execute']
const shorten = (address: string) => address.slice(0, 8) + '…' + address.slice(-6)
const abi = parseAbi([
  'function registerControllerFactory(address factory)',
  'function registerWithArchController()',
  'function addHooksTemplate(address hooksTemplate, string name, address feeRecipient, address originationFeeAsset, uint80 originationFeeAmount, uint16 protocolFeeBips, bytes32 initCodeHash)',
  'function setNukeProtectionFactoryApproval(address featureFactory, bool approved)',
  'function removeControllerFactory(address factory)',
  'function removeController(address controller)',
])

function CallDetails({ tx, label }: { tx: Call; label: string }) {
  const { functionName, args } = decodeFunctionData({ abi, data: tx.data })
  const { inputs } = abi.find(fn => fn.name === functionName)!
  return <details>
    <summary>{label}</summary>
    <div className="foundation-info">
      <span>To</span><code>{tx.to}</code>
      <span>Function</span><code>{functionName}</code>
      {inputs.map(({ name }, i) => <Fragment key={name}>
        <span>{name}</span><code>{String(args?.[i])}</code>
      </Fragment>)}
    </div>
  </details>
}

function descriptions(plan: Plan, phase: Phase) {
  if (phase === 'retire') return [
    'Remove the v2 factory registration for ' + shorten(plan.network.legacy),
    'Remove the v2 controller registration for ' + shorten(plan.network.legacy),
  ]
  return ['Standard', 'Revolving'].flatMap((kind, i) => [
    kind + ' · Register factory ' + shorten(plan.factories[i]),
    kind + ' · Register as controller',
    ...plan.policies.map(p => kind + ' · Add ' + p.name + ' with ' + p.protocolFeeBips / 100 + '% protocol fee'),
    kind + ' · Approve wrapper protection for ' + shorten(plan.wrapper),
  ])
}

function nextOwner(round: ForkProposal, last?: Address) {
  return round.approvals.length >= round.threshold
    ? last ?? round.approvals.at(-1)!
    : round.owners.find(owner => !round.approvals.includes(owner))!
}

export default function SafeRehearsal({ run, phase, file, initial, confirmed, confirm, remember, download, close }: Props) {
  const { plan } = run
  const { network } = plan
  const key = storageKey(plan) + ':delegate:' + phase
  const [proposal, setProposal] = useState(initial)
  const [resumed] = useState(!confirmed)
  const [actor, setActor] = useState<string>(() => initial ? nextOwner(initial) : '')
  const [delegated, setDelegated] = useState(() => !!initial && localStorage.getItem(key) === initial.hash)
  const [progress, setProgress] = useState('')
  const [error, setError] = useState('')
  const active = useRef(false)
  const picker = useRef<HTMLInputElement>(null)
  const page = useRef<HTMLElement>(null)
  const title = phase === 'activate' ? 'Registration' : 'Retirement'
  const labels = descriptions(plan, phase)
  const count = proposal?.approvals.length ?? 0
  const ready = proposal && count >= proposal.threshold
  const step = !proposal ? 0 : ready ? 3 : count || delegated ? 2 : 1
  const busy = !!progress
  const locked = busy || !confirmed
  const filename = 'rehearsal-' + network.id + '-' + phase + '.json'
  const verifiedFileHash = keccak256(stringToHex(file))
  // Keep the raw Safe calls out of the practice download.
  const packet = JSON.stringify({
    rehearsal: __REHEARSAL_SESSION__, chainId: network.id, phase, safe, deployment: plan.digest,
    calls: labels, verifiedFileHash,
  }, null, 2) + '\n'

  useEffect(() => { page.current?.scrollTo(0, 0) }, [step, error])

  function update(round: ForkProposal, last?: Address) {
    setProposal(round)
    setDelegated(localStorage.getItem(key) === round.hash)
    setActor(nextOwner(round, last))
    remember({ phase, fileHash: verifiedFileHash, proposal: round.hash })
  }

  async function act(action: 'import' | 'refresh' | 'approve' | 'execute' | 'both', received?: File) {
    if (active.current || !confirmed) return
    active.current = true
    setProgress('Checking the Safe, deployment and batch on this fork…')
    setError('')
    try {
      if (received) {
        requireMatch(received.size < 64 * 1024 && await received.text() === packet,
          'This rehearsal file does not match the current network, deployment and round.')
      }
      const { client } = forkClients(network.id)
      const queue = forkSafe(client, run, phase, confirmed, (owner, tx) =>
        withForkAccount(network.id, owner, async wallet => {
          const hash = await wallet.sendTransaction({ account: owner, chain: null, ...tx })
          return client.waitForTransactionReceipt({ hash, timeout: 60_000 })
        }))
      if (action === 'import' || action === 'refresh') {
        update(await queue.review(proposal?.hash, file))
        return
      }
      requireMatch(proposal, 'Import the verified batch first.')
      if (actor === 'delegate') {
        requireMatch(step === 1 && action === 'approve', 'Only an owner can approve this transaction.')
        const current = await queue.review(proposal.hash, file)
        localStorage.setItem(key, current.hash)
        update(current)
        return
      }
      const owner = getAddress(actor)
      if (action !== 'execute') {
        setProgress('Recording this owner’s approval on the local Safe…')
        update(await queue.approve(proposal.hash, owner), owner)
      }
      if (action !== 'approve') {
        setProgress('Executing one batch and checking the Safe receipt…')
        const receipt = await queue.execute(proposal.hash, owner)
        localStorage.removeItem(key)
        close(title + ' executed on the local Safe in block ' + receipt.blockNumber +
          '. Safe nonce ' + proposal.nonce + ' → ' + (proposal.nonce + 1n) + '. Gas used ' +
          receipt.gasUsed.toLocaleString('en-US') + '. Transaction ' + receipt.transactionHash)
      }
    } catch (err) {
      setError((err instanceof Error ? err.message : 'Recheck this fork.').slice(0, 260))
    } finally {
      active.current = false
      setProgress('')
    }
  }

  return <main ref={page} className="briefing foundation safe-rehearsal" aria-busy={busy}>
    <div className="briefing-inner">
      <header className="briefing-header">
        <span className="brand">WILDCAT <em>SAFE REHEARSAL</em></span>
        <span className="briefing-release">{network.label} · Chain {network.id} · {title}</span>
      </header>
      <div className="foundation-title">
        <h1>{['Hand off to the Foundation', 'Review and propose', 'Collect confirmations', 'Ready to execute'][step]}</h1>
        <button className="ghost" disabled={busy} onClick={() => close()}>Back to ceremony</button>
      </div>
      <ol className="fork-steps" aria-label="Safe transaction progress">
        {steps.map((label, i) => <li key={label} aria-current={i === step ? 'step' : undefined}
          className={i < step ? 'done' : ''}>0{i + 1} {label}</li>)}
      </ol>
      <div className="foundation-info">
        <span>Foundation Safe</span><code>{safe}</code>
        <span>Batch</span><strong>{title} · {labels.length} calls · 0 {network.symbol}</strong>
        {!proposal ? <><span>Verified file hash</span><code>{verifiedFileHash}</code></> : <>
          <span>Safe nonce</span><code>{proposal.nonce.toString()}</code>
          <span>Safe transaction hash</span><code>{proposal.hash}</code>
        </>}
      </div>
      {progress && <p role="status" className="foundation-notice">{progress}</p>}
      {error && <p role="alert" className="foundation-error">{error}</p>}
      {resumed && <label className="foundation-check foundation-notice">
        <input type="checkbox" checked={confirmed} disabled={busy} onChange={e => confirm(e.target.checked)} />
        Simulate confirmation to continue. Labs has {phase === 'activate'
          ? 'synced the subgraph and staged the SDK and app'
          : 'confirmed the subgraph, SDK and app are live'} on {network.name}.
      </label>}
      {!proposal ? <>
        <h2>Transaction Builder</h2>
        <p>Labs verified the batch. In Safe, the proposer chooses <strong>New transaction → Transaction Builder</strong>,
          imports the JSON and reviews the network, Safe and calls.</p>
        <p>Practice the file handoff here or import the prepared batch directly.
          The rehearsal file only works in this local session.</p>
        <div className="foundation-actions">
          <button className="primary" disabled={locked} onClick={() => act('import')}>Import prepared batch</button>
          <button className="ghost" disabled={locked} onClick={() => download(filename, packet)}>Download rehearsal file</button>
          <button className="ghost" disabled={locked} onClick={() => picker.current?.click()}>Import rehearsal file</button>
          <input hidden ref={picker} type="file" accept=".json" onChange={e => {
            const received = e.target.files?.[0]
            e.target.value = ''
            if (received) void act('import', received)
          }} />
        </div>
      </> : <>
        <section className="fork-queue">
          <div className="fork-count" aria-live="polite"><strong>{count} / {proposal.threshold}</strong>
            <span>{ready ? 'Threshold met' : step === 1 ? 'Draft' : 'In queue'}</span></div>
          <div className="fork-signers">
            {proposal.owners.map((owner, i) => <div key={owner} title={owner}>
              <span>Owner {i + 1}</span><code>{shorten(owner)}</code>
              {proposal.approvals.includes(owner) ? <strong>Confirmed</strong> : <span>Unsigned</span>}
            </div>)}
          </div>
        </section>
        <details className="fork-calls" open={step === 1}>
          <summary>Review all {labels.length} calls</summary>
          <ol>
            {plan[phase].map((tx, i) => <li key={labels[i]}>
              <CallDetails tx={tx} label={labels[i]} />
            </li>)}
          </ol>
        </details>
        <p>{step === 1
          ? 'An owner proposes and adds the first signature. An authorized non-owner can propose with zero signatures.'
          : ready
            ? 'The batch is still pending. The executor submits one transaction and pays gas. Only successful execution changes the protocol.'
            : 'In Safe, the next owner opens Transactions → Queue, checks the network, nonce, hash and calls, then confirms.'}</p>
        <label className="fork-actor">{ready ? 'Executor' : step === 1 ? 'Proposer' : 'Signing as'}
          <select value={actor} disabled={locked} onChange={e => setActor(e.target.value)}>
            {proposal.owners.map((owner, i) => <option key={owner} value={owner}
              disabled={!ready && proposal.approvals.includes(owner)}>Owner {i + 1} · {shorten(owner)}</option>)}
            {step === 1 && <option value="delegate">Authorized proposer · non-owner</option>}
          </select>
        </label>
        <div className="foundation-actions">
          <button className="primary" disabled={locked} onClick={() => act(ready ? 'execute' : 'approve')}>
            {ready ? 'Execute on fork' : step === 1 ? actor === 'delegate' ? 'Propose without signing' : 'Propose and sign' : 'Confirm signature'}
          </button>
          {count === proposal.threshold - 1 && <button className="ghost" disabled={locked} onClick={() => act('both')}>Confirm and execute</button>}
          <button className="ghost" disabled={locked} onClick={() => act('refresh')}>Refresh queue</button>
        </div>
        <p className="foundation-note">This queue is simulated. Each signature records an approval on the fork.
          In Safe, owners normally sign offchain. No live proposal or signature is created.</p>
      </>}
    </div>
  </main>
}
