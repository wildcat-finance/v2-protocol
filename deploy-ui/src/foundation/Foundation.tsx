import { lazy, Suspense, useCallback, useEffect, useRef, useState } from 'react'
import {
  createPublicClient, createWalletClient, custom, formatEther, getAddress, keccak256, stringToHex, zeroAddress,
} from 'viem'
import { injectedProvider } from '../walletTransport'
import { checkSafeFile, handoff, record, type Phase } from './files'
import { evidence, json, readExport } from './evidence'
import { batcher, buildPlan, maxBatchGas, needsPeriodicReplacement, networkFor, packageHash, release, safe } from './plan'
import { LocalSigner, publicRpc } from './localSigner'
import { deploy, deploymentGas, inspect, localRun, reproduceBatch, runWalletSteps, storageKey, verifiedFile, type Review, type Run } from './runner'
import { LabsSteps } from './Labs'
import { forkClients, forkControl, withForkAccount } from './rehearsal'
import { retirementHash } from './retirement'
import { leaveVisit, remember, type SafeView, type Visit } from './resume'
import type { ForkProposal } from './forkSafe'

const rehearsal = !!__REHEARSAL_SESSION__
const SafeRehearsal = __REHEARSAL_SESSION__ ? lazy(() => import('./SafeRehearsal')) : null

function walletClients(chainId: number) {
  if (rehearsal) return forkClients(chainId)
  const transport = custom(injectedProvider(), { retryCount: 0 })
  return {
    client: createPublicClient({ transport, cacheTime: 0 }),
    wallet: createWalletClient({ transport }),
  }
}

function reader(chainId: number, useKey: boolean) {
  return useKey && !rehearsal ? publicRpc(chainId) : walletClients(chainId).client
}

function download(name: string, text: string) {
  const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }))
  const link = document.createElement('a')
  link.href = url
  link.download = name
  link.click()
  window.setTimeout(() => URL.revokeObjectURL(url), 10_000)
}

function units(value: bigint) {
  return Number(formatEther(value)).toLocaleString('en-US', { maximumSignificantDigits: 5 })
}

const titles = {
  deploy: 'Deploy and verify',
  migrate: 'Replace the testnet helper',
  accept: 'Accept controller roles',
  setup: 'Finish testnet setup',
  waiting: 'Deployment verified',
  finish: 'Finish the SphereX transfer',
  kyc: 'Approve KYC access',
  restoreKyc: 'Check missing KYC access',
  activate: 'Prepare for activation',
  pending: 'Waiting for activation',
  retire: 'v2.5 is active',
  complete: 'Rollout complete',
}

function RetirementLink({ run }: { run: Run }) {
  const [status, setStatus] = useState<'copied' | 'manual'>()
  const link = location.origin + location.pathname + retirementHash(run)
  async function copy() {
    try {
      await navigator.clipboard.writeText(link)
      setStatus('copied')
    } catch {
      setStatus('manual')
    }
  }
  return <section className="retirement-link">
    <button type="button" className="ghost" onClick={copy}>Copy retirement link</button>
    {status === 'manual' && <input aria-label="Retirement link" readOnly value={link} onFocus={e => e.target.select()} />}
    <p className="foundation-note" role="status">
      {status === 'copied' && 'Link copied. '}{status === 'manual' && 'Copy the link above. '}
      Return after cutover without the deployment wallet.
      {rehearsal ? ' Keep this local fork running.' : ' The link also works in another browser.'}
    </p>
  </section>
}

export function Foundation({ resume }: { resume?: Visit }) {
  const retirement = !!resume?.retirement
  const [chainId, setChainId] = useState(resume?.run.plan.network.id ?? 1)
  const [forkBlock, setForkBlock] = useState<number>()
  const [connectedAccount, setConnectedAccount] = useState<string>()
  const [run, setRun] = useState<Run | undefined>(resume?.run)
  const [review, setReview] = useState<Review & { deploymentGas: bigint }>()
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const [confirmed, setConfirmed] = useState<Phase>()
  const [fileHash, setFileHash] = useState('')
  const [handoffView, setHandoffView] = useState<{ file: string; proposal?: ForkProposal }>()
  const [resumeWarning, setResumeWarning] = useState(false)
  const [publicReview, setPublicReview] = useState(!!resume && !resume.run.plan.network.labs)
  const [execution, setExecution] = useState('')
  const [compared, setCompared] = useState(false)
  const [verified, setVerified] = useState(0)
  const [useKey, setUseKey] = useState(false)
  const [ready, setReady] = useState(false)
  const page = useRef<HTMLElement>(null)
  const input = useRef<HTMLInputElement>(null)
  const signer = useRef<LocalSigner | null>(null)
  const expiry = useRef<number | undefined>(undefined)
  const file = useRef<HTMLInputElement>(null)
  const safeInput = useRef<HTMLInputElement>(null)
  const active = useRef(false)
  const network = networkFor(chainId)
  const plan = run?.plan
  const state = retirement && review?.state === 'activate' ? 'pending' : review?.state
  const labs = network.labs
  const approving = state === 'kyc' || state === 'restoreKyc'
  const requiredAccount = review?.actions[0]?.account ?? plan?.deployer
  const superseded = !rehearsal && plan && needsPeriodicReplacement(plan)
  const prefix = (rehearsal ? 'rehearsal-' : '') + 'wildcat-' + release + '-' + network.name.toLowerCase().replace(' ', '-') +
    (plan?.replacePeriodic ? '-periodic' : '')
  const partial = approving || state === 'setup' || state === 'waiting' || state === 'finish'
  const evidenceName = prefix + (partial ? '-partial' : '') + '-evidence.json'
  const feeLimit = (review?.price ?? 0n) * 2n
  const remaining = (plan?.batches.length ?? 0) - (review?.blocks.length ?? 0)
  const canUseKey = !rehearsal && !labs && typeof window !== 'undefined' && window.isSecureContext && window.top === window.self

  // Bring the next account and step into view after a long list of prompts.
  useEffect(() => {
    if (state || error) page.current?.scrollTo(0, 0)
  }, [state, error])

  const forget = useCallback(() => {
    window.clearTimeout(expiry.current)
    if (input.current) input.current.value = ''
    signer.current?.close()
    signer.current = null
    setReady(false)
  }, [])

  useEffect(() => {
    window.addEventListener('pagehide', forget)
    return () => {
      window.removeEventListener('pagehide', forget)
      forget()
    }
  }, [forget])

  function expireIdleKey() {
    window.clearTimeout(expiry.current)
    expiry.current = window.setTimeout(forget, 180_000)
  }

  async function task(label: string, action: () => Promise<unknown>) {
    if (active.current) return
    active.current = true
    setBusy(true)
    setMessage(label)
    setFileHash('')
    setCompared(false)
    setError('')
    try {
      await action()
    } catch (err) {
      forget()
      setReview(undefined)
      const e = err as { shortMessage?: string; message?: string }
      setError((e?.shortMessage || e?.message || 'Check your wallet and network.').slice(0, 280))
    } finally {
      active.current = false
      setBusy(false)
      setMessage('')
    }
  }

  function bookmark(current: Run, safe?: SafeView) {
    try {
      remember({ run: current, retirement, safe }, localStorage, sessionStorage)
      setResumeWarning(false)
    } catch {
      setResumeWarning(true)
    }
  }

  function leave() {
    try { leaveVisit(localStorage, sessionStorage) } catch { /* Storage may be disabled. */ }
  }

  // A visit only selects receipts to inspect. Never restore a wallet or consent.
  useEffect(() => {
    if (resume) void task('Rechecking your last step…', () => refresh(resume.run, false, resume.safe))
  }, [resume])

  async function refresh(current: Run, local = useKey, view?: SafeView) {
    setRun(current)
    setChainId(current.plan.network.id)
    setReview(undefined)
    setConfirmed(undefined)
    setMessage('Checking contracts and transaction receipts…')
    if (rehearsal) setForkBlock(await forkControl(current.plan.network.id, 'rehearsal_info'))
    const client = reader(current.plan.network.id, publicReview || local)
    const result = await inspect(client, current)
    const gas = result.state === 'deploy' ? await deploymentGas(client, current) : 0n
    if (retirement && !['activate', 'retire', 'complete'].includes(result.state)) {
      throw new Error('Retirement is blocked. Check factory registration and KYC access with Labs.')
    }
    if (current.plan.network.labs && !rehearsal) {
      const [active] = await walletClients(current.plan.network.id).wallet.getAddresses()
      setConnectedAccount(active && getAddress(active))
    }
    if (result.state !== 'deploy') forget()
    if (__REHEARSAL_SESSION__ && view && view.phase === result.state) {
      const file = json(await reproduceBatch(client, current, view.phase, result))
      if (keccak256(stringToHex(file)) !== view.fileHash) throw new Error('The rehearsal batch changed. Check it again.')
      const proposal = view.proposal
        ? await (await import('./forkSafe')).readForkProposal(client, current.plan, view.phase, view.proposal)
        : undefined
      setHandoffView({ file, proposal })
      bookmark(current, view)
    } else {
      bookmark(current)
    }
    setVerified(result.blocks.length)
    setReview({ ...result, deploymentGas: gas })
    return result
  }

  function connect() {
    return task(rehearsal ? 'Starting local fork…' : 'Connect the deployment wallet…', async () => {
      if (rehearsal) await forkControl(chainId, 'rehearsal_info')
      const { wallet } = walletClients(chainId)
      if (!rehearsal && await wallet.getChainId() !== chainId) await wallet.switchChain({ id: chainId })
      const [account] = rehearsal ? await wallet.getAddresses() : await wallet.requestAddresses()
      if (!account) throw new Error('No deployment wallet connected.')
      const current = buildPlan(chainId, labs || rehearsal ? network.kycAdmin : getAddress(account))
      await refresh(localRun(current, localStorage), false)
    })
  }

  function unlock() {
    return task('Checking the deployment address…', async () => {
      if (!input.current || !canUseKey) {
        throw new Error('Open the reviewed site directly over HTTPS or localhost.')
      }
      window.clearTimeout(expiry.current)
      const worker = new LocalSigner()
      signer.current = worker
      const address = await worker.open(input.current, chainId)
      if (plan && address !== plan.deployer) throw new Error('Use the original deployment wallet for this record.')
      const current = run ?? localRun(buildPlan(chainId, address), localStorage)
      const result = await refresh(current, true)
      if (result.state === 'deploy' && signer.current === worker) {
        setReady(true)
        expireIdleKey()
      }
    })
  }

  function restore(input: File) {
    forget()
    return task('Reading deployment record…', async () => {
      if (input.size > 2 * 1024 * 1024) throw new Error('This file is too large to be a deployment export.')
      const current = readExport(await input.text())
      const local = !rehearsal && !current.plan.network.labs && (useKey || !('ethereum' in window))
      setUseKey(local)
      await refresh(current, local)
    })
  }

  function start(current: Run) {
    return task(approving ? 'Checking the KYC administrator wallet…' : 'Checking the deployment wallet…', async () => {
      if (!review) throw new Error('Recheck the network.')
      // Even the same account must use a connected wallet for KYC.
      const connected = useKey && !approving ? undefined : walletClients(chainId)
      if (connected && approving && !rehearsal && await connected.wallet.getChainId() !== chainId) {
        await connected.wallet.switchChain({ id: chainId })
      }
      if (connected && !rehearsal && !(await connected.wallet.getAddresses()).length) await connected.wallet.requestAddresses()
      const client = connected?.client ?? publicRpc(chainId)
      const update = (next: Run, progress: string, count: number) => {
        setRun(next)
        setVerified(count)
        setMessage(rehearsal && progress.startsWith('Confirm ') ? 'Local fork • ' + progress.slice(8).replace(' in your wallet.', '') : progress)
      }
      if (labs || approving) {
        if (!connected) throw new Error('Connect the required wallet.')
        const runSteps = (wallet: typeof connected.wallet) =>
          runWalletSteps(client, wallet, current, localStorage, update, review.state)
        const required = review.actions[0]?.account ?? current.plan.deployer
        const finished = rehearsal ? await withForkAccount(chainId, required, runSteps) : await runSteps(connected.wallet)
        setUseKey(false)
        await refresh(finished, false)
        return
      }
      const sender = connected?.wallet ?? (ready && signer.current && { signer: signer.current, maxFeePerGas: feeLimit })
      if (!sender) throw new Error('Enter the deployment key again.')
      window.clearTimeout(expiry.current)
      const finished = rehearsal
        ? await withForkAccount(chainId, current.plan.deployer, wallet => deploy(client, wallet, current, localStorage, update))
        : await deploy(client, sender, current, localStorage, update)
      forget()
      await refresh(finished)
    })
  }

  function advance(run: Run) {
    return task('Checking the local fork…', async () => {
      if (!rehearsal || !review) throw new Error('Local rehearsals only.')
      const { state } = review
      if (state === 'waiting' && review.unlockAt) {
        const { test } = forkClients(chainId)
        await test.setNextBlockTimestamp({ timestamp: BigInt(review.unlockAt) + 1n })
        await test.mine({ blocks: 1 })
      }
      await refresh(run, false)
    })
  }

  function restart(run: Run) {
    return task('Resetting the local network…', async () => {
      await forkControl(chainId, 'rehearsal_reset')
      localStorage.removeItem(storageKey(run.plan))
      reset()
    })
  }

  function prepare(current: Run, phase: Phase, received?: File) {
    return task('Rechecking the release and simulating the Safe transaction…', async () => {
      if (received && received.size > 64 * 1024) throw new Error('Choose the original Safe JSON file.')
      if (!received && confirmed !== phase) throw new Error('Confirm the release status for this network.')
      const result = await verifiedFile(reader(current.plan.network.id, publicReview || useKey), current, phase, confirmed === phase)
      const text = json(result)
      if (received) {
        checkSafeFile(result, await received.text())
        setCompared(true)
      } else if (rehearsal) {
        bookmark(current, { phase, fileHash: keccak256(stringToHex(text)) })
        setHandoffView({ file: text })
        return
      } else {
        download(prefix + '-' + phase + '.json', text)
      }
      setFileHash(keccak256(stringToHex(text)))
    })
  }

  function reset() {
    forget()
    leave()
    setPublicReview(false)
    setResumeWarning(false)
    setUseKey(false)
    setRun(undefined)
    setForkBlock(undefined)
    setConnectedAccount(undefined)
    setReview(undefined)
    setConfirmed(undefined)
    setFileHash('')
    setHandoffView(undefined)
    setExecution('')
    setError('')
  }

  function select(id: number) {
    forget()
    setUseKey(false)
    setChainId(id)
    setError('')
    setForkBlock(undefined)
  }

  function changeMethod(local: boolean) {
    forget()
    setUseKey(local)
    setError('')
  }

  const exportHandoff = run && review && review.blocks.length === run.plan.batches.length && (
    <button className="ghost" disabled={busy} onClick={() => download(prefix + '-handoff.json',
      json(handoff(run.plan, run.hashes, review.blocks, run.actions)))}>Export addresses and start blocks</button>
  )

  const keyEntry = (
    <section className="foundation-key" aria-label="Private key signing">
      <h2>Sign in this browser</h2>
      <p>Use a dedicated wallet funded only for gas. Never paste a Safe owner or administrator key.
        The page can read your key. Only use a build you trust.</p>
      {canUseKey ? <>
        <label htmlFor="deployment-key">Deployment private key</label>
        <input ref={input} id="deployment-key" type="password" autoComplete="off" spellCheck={false}
          autoCorrect="off" autoCapitalize="off" disabled={busy} onInput={expireIdleKey} />
        <p className="foundation-note">Reviewing clears the field and shows your address and fee limit.
          Signing starts only when you approve deployment.</p>
        <div className="foundation-actions">
          <button className="primary" disabled={busy} onClick={unlock}>Review deployment</button>
          <button className="ghost" disabled={busy} onClick={() => changeMethod(false)}>Use connected wallet</button>
        </div>
      </> : <>
        <p>Open the reviewed site directly over HTTPS or localhost to use a private key.</p>
        <button className="ghost" onClick={() => changeMethod(false)}>Use connected wallet</button>
      </>}
    </section>
  )

  if (SafeRehearsal && handoffView && run && (state === 'activate' || state === 'retire')) {
    return <Suspense fallback={<p role="status">Opening local Safe rehearsal…</p>}>
      <SafeRehearsal run={run} phase={state} file={handoffView.file} initial={handoffView.proposal}
        confirmed={confirmed === state} confirm={value => setConfirmed(value ? state : undefined)}
        remember={view => bookmark(run, view)} download={download}
        close={result => {
          setHandoffView(undefined)
          bookmark(run)
          if (result) setExecution(result)
          void task('Rechecking the fork…', () => refresh(run, false))
        }} />
    </Suspense>
  }

  return (
    <main ref={page} className="briefing foundation" aria-busy={busy}>
      <div className="briefing-inner">
        <header className="briefing-header">
          <span className="brand">WILDCAT <em>DEPLOY CEREMONY</em></span>
          <span className="briefing-release">
            {run ? network.label : 'Ethereum & Plasma'} <span>{release}</span>
          </span>
        </header>
        <div className="foundation-title">
          <h1>{state ? (labs && state === 'complete' ? 'Testnet deployment complete' : titles[state]) : run ? 'Review deployment' : 'Choose a network'}</h1>
          {retirement ? <button className="ghost" disabled={busy} onClick={() => {
            leave()
            if (location.hash) location.hash = ''
            else location.reload()
          }}>Back to ceremony</button>
            : run ? <button className="ghost" disabled={busy} onClick={reset}>{rehearsal ? 'Change network' : 'Change wallet or network'}</button>
              : <button className="ghost" disabled={busy} onClick={() => {
                leave()
                location.reload()
              }}>Back to overview</button>}
        </div>
        {message && <p className="foundation-notice" role="status">{message}</p>}
        {resumeWarning && <p className="foundation-note">This browser could not save your place. Save the deployment record before leaving.</p>}
        {rehearsal && execution && <p className="foundation-notice">{execution}</p>}
        {error && <p className="foundation-error" role="alert">{error} {run && 'Recheck the network before continuing.'}</p>}
        {!run || !plan ? (
          <>
            <div className="network-kind" role="group" aria-label="Network type">
              <button disabled={busy} aria-pressed={!labs} onClick={() => select(1)}>Mainnets</button>
              <button disabled={busy} aria-pressed={!!labs} onClick={() => select(11155111)}>Testnets</button>
            </div>
            {labs ? <p>Labs deploys four groups, approves KYC access and registers both factories.
              Previous factories remain active. {rehearsal ? 'The fork supplies both test accounts.' : 'Confirm each transaction in your wallet.'}</p>
              : <p>Labs deploys 17 contracts in four transactions. The KYC administrator approves both
                factories before the Foundation activates them in Safe. Deployment grants no additional authority.</p>}
            <div className="foundation-networks" role="group" aria-label="Network">
              {(labs ? [11155111, 9746] : [1, 9745]).map(id => (
                <button key={id} aria-pressed={chainId === id} disabled={busy} onClick={() => select(id)}>
                  {networkFor(id).label} <span>{networkFor(id).symbol}</span>
                </button>
              ))}
            </div>
            <p className="foundation-note">{labs
              ? labs.migration
                ? 'Plasma testnet needs both executors to replace MockArchControllerOwner. Deploy during the one-hour SphereX delay, then return to finish the transfer.'
                : 'Sepolia already uses MockArchControllerOwner v2. Use the Labs wallet for all 18 transactions. Keep both v2.5.10 factories registered.'
              : network.id === 1
                ? 'Ethereum keeps the existing v1 controller factory and routes legacy wrappers through the v1 wrapper factory.'
                : 'Plasma mainnet has no legacy wrapper factory. Both new factories use the existing ArchController and SphereX engine.'}</p>
            {!rehearsal && !labs && <p className="foundation-note">Connect the Labs deployment wallet{' '}
              <code>{network.kycAdmin}</code> It also administers KYC. Never paste its private key.</p>}
            {!useKey ? <div className="foundation-actions">
              <button className="primary" disabled={busy} onClick={connect}>{rehearsal ? 'Use rehearsal wallet' : 'Connect wallet'}</button>
              {!labs && !rehearsal && <button className="ghost" disabled={busy} onClick={() => changeMethod(true)}>Use a private key</button>}
            </div> : keyEntry}
            <details className="foundation-details">
              <summary>Resume or review an existing deployment</summary>
              <p className="foundation-note">Choose the latest saved record or evidence file for your network.
                You can review it without a key or signature.</p>
              <div className="foundation-actions">
                <button className="ghost" disabled={busy} onClick={() => file.current?.click()}>Load deployment record</button>
                <input ref={file} type="file" hidden accept=".json,application/json" onChange={event => {
                  const input = event.target.files?.[0]
                  event.target.value = ''
                  if (input) void restore(input)
                }} />
              </div>
            </details>
          </>
        ) : (
          <>
            <div className="foundation-info">
              {rehearsal && <><span>Local fork block</span><strong>{forkBlock}</strong></>}
              <span>{labs ? 'Required wallet' : 'Deployment wallet'}</span><code>{labs ? requiredAccount : plan.deployer}</code>
              <span>{labs ? 'Testnet helper' : 'Foundation Safe'}</span><code>{labs?.helper ?? safe}</code>
              {approving && <>
                <span>KYC administrator</span><code>{network.kycAdmin}</code>
                <span>KYC policy factory</span><code>{network.kycFactory}</code>
              </>}
              {state === 'deploy' && review && <>
                <span>Wallet balance</span><strong>{units(review.balance)} {network.symbol}</strong>
                <span>Deployment gas</span><strong>≈ {units(review.price * review.deploymentGas)} {network.symbol} at the current gas price</strong>
                {useKey && <><span>Maximum gas cost</span><strong>{formatEther(feeLimit * maxBatchGas * BigInt(remaining))} {network.symbol} in total</strong></>}
              </>}
            </div>
            {!labs && !rehearsal && state === 'deploy' && plan.deployer !== network.kycAdmin &&
              <p className="foundation-notice">This is a different wallet from the planned Labs deployer.
                It produces different contract addresses. Confirm the change before deploying.</p>}
            {labs && !rehearsal && review && connectedAccount !== requiredAccount && !busy &&
              state !== 'complete' && state !== 'waiting' && <p className="foundation-notice">
                Switch to the required wallet, then select <strong>Recheck network</strong> to confirm the account.
              </p>}
            {labs && review && <LabsSteps plan={plan} review={review} busy={busy}
              start={() => start(run)} advance={() => advance(run)} />}
            {state === 'deploy' && <>
              {labs ? <p>After deployment, confirm two KYC approvals and 12 registration and configuration calls.
                The gas estimate covers deployment only.</p>
                : <p>The Foundation Safe already owns the ArchController. Both factories use that owner
                  for administration. No ownership transfer is required.</p>}
              <p>{rehearsal ? 'The fork approves transactions automatically.' : useKey ? 'One approval signs and sends all remaining groups in order.' : 'One wallet confirmation per group.'}
                {' '}Each transaction sends zero {network.symbol} and costs gas.
                Keep this tab open while the ceremony checks receipts and bytecode.</p>
              <ol className="foundation-steps">
                {plan.batches.map((batch, i) => (
                  <li key={batch.label}>
                    <span>0{i + 1}</span>{batch.label}
                    <strong>{i < verified ? 'Verified' : run.hashes[i] ? 'Submitted' : batch.contracts.length + ' contracts'}</strong>
                  </li>
                ))}
              </ol>
              {useKey && !ready ? keyEntry : <div className="foundation-actions">
                <button className="primary" disabled={busy} onClick={() => start(run)}>
                  {useKey ? 'Sign and deploy' : run.hashes.length ? 'Resume deployment' : 'Deploy contracts'}
                </button>
                {useKey && <button className="ghost" onClick={forget}>{busy ? 'Stop signing' : 'Forget key'}</button>}
                {!labs && !rehearsal && !useKey && (publicReview || run.hashes.length > 0) && <button className="ghost" disabled={busy} onClick={() => changeMethod(true)}>Use a private key</button>}
              </div>}
            </>}
            {approving && review && <>
              <p>{state === 'kyc'
                ? 'All 17 bytecode checks passed. Both factories are still unregistered. Save the deployment record and export the addresses for indexing.'
                : 'Both factories are already active. Check with the KYC administrator before restoring missing access.'}</p>
              <ol className="foundation-steps">
                {plan.factories.map((address, i) => <li key={address}>
                  <span>{i ? 'Revolving' : 'Standard'}</span><code>{address}</code>
                  <strong>{review.actions.some(a => a.data === plan.approveKyc[i].data) ? 'Pending' : 'Approved'}</strong>
                </li>)}
              </ol>
              <p>{rehearsal ? 'The fork supplies the KYC administrator.' : plan.deployer === network.kycAdmin
                ? 'The deployment account also administers KYC. Use the same connected wallet.'
                : 'Switch to the KYC administrator in your wallet, or send the deployment record to the administrator to load in this ceremony.'}
                {' '}One transaction per pending factory. These approvals allow shared KYC policies.</p>
              <button className="primary" disabled={busy} onClick={() => start(run)}>
                {rehearsal ? 'Simulate KYC approvals' : 'Approve KYC access'}
              </button>
            </>}
            {state === 'activate' && superseded && <p role="alert">This record uses the original periodic template.
              Load the updated deployment record from Labs before creating or checking a Safe batch.</p>}
            {state === 'activate' && !superseded && <>
              {plan.replacePeriodic && <p>Both factories will register the updated periodic template with an
                eight-hour minimum withdrawal window and a 24-hour minimum period.</p>}
              <p>Both factories have KYC access. Use the exported addresses and start blocks to sync the
                new subgraph alongside production. Stage the SDK and app before handing off to the Foundation.</p>
              <label className="foundation-check">
                <input type="checkbox" checked={confirmed === 'activate'} disabled={busy}
                  onChange={e => setConfirmed(e.target.checked ? 'activate' : undefined)} />
                {rehearsal && 'Simulate confirmation. '}Labs has synced the subgraph and staged the SDK and app for {network.name}.
              </label>
              <p>{rehearsal ? 'Verify the 12 calls, then rehearse the handoff, proposal, signatures and execution on this fork.' :
                'Share the verified activation package with the Foundation. A Safe owner or authorized proposer imports the 12 calls as one batch in Safe Transaction Builder.'}
                {' '}Three owners approve. Execution enables market creation on {network.name}.</p>
              <button className="primary" disabled={busy || confirmed !== 'activate'} onClick={() => prepare(run, 'activate')}>{rehearsal ? 'Verify registration batch' : 'Verify and download registration'}</button>
            </>}
            {state === 'pending' && <p>Waiting for the Foundation to execute registration on {network.name}.
              Choose <strong>Recheck network</strong> after execution, or reopen this link after cutover.</p>}
            {state === 'retire' && <>
              <p>Both new factories are registered, configured and approved for KYC. Check that the subgraph
                has indexed all six template registrations and both wrapper approvals. Switch production to
                the prepared SDK and app, then verify market creation.</p>
              <h2>Retire the old v2 factory</h2>
              <p>Keep the old factory active until Labs confirms the rollout.
                Retirement removes both registration roles. Existing markets stay active.</p>
              <label className="foundation-check">
                <input type="checkbox" checked={confirmed === 'retire'} disabled={busy}
                  onChange={e => setConfirmed(e.target.checked ? 'retire' : undefined)} />
                {rehearsal && 'Simulate confirmation. '}Labs has confirmed the subgraph, SDK and app are live on {network.name}.
              </label>
              <p>{rehearsal ? 'Verify both calls and rehearse a second Safe proposal with new approvals.' :
                'Import the two calls into Safe Transaction Builder. Three of five owners approve, then execute the batch in Safe.'}</p>
              <button className="primary" disabled={busy || confirmed !== 'retire'} onClick={() => prepare(run, 'retire')}>{rehearsal ? 'Verify retirement batch' : 'Verify and download retirement'}</button>
            </>}
            {!labs && state === 'complete' && <p>Both new factories are registered and the old v2 factory has been retired.</p>}
            {!rehearsal && !superseded && (state === 'activate' || state === 'retire') && <>
              <button className="ghost compare-file" disabled={busy || (state === 'retire' && confirmed !== 'retire')}
                onClick={() => safeInput.current?.click()}>Check a Safe file</button>
              <input ref={safeInput} type="file" hidden accept=".json,application/json" onChange={event => {
                const input = event.target.files?.[0]
                event.target.value = ''
                if (input) void prepare(run, state, input)
              }} />
            </>}
            {fileHash && <div role="status" className="foundation-notice">
              {compared ? 'The file matches the simulated Safe batch.' : 'Safe simulation passed.'} File hash (Keccak-256)
              <code>{fileHash}</code>
            </div>}
            {!superseded && (state === 'activate' || state === 'retire') && <RetirementLink run={run} />}
            {exportHandoff && review && <section className="foundation-evidence">
              <h2>Deployment evidence</h2>
              <p>Save the record, addresses, start blocks, runtime hashes and checked wallet receipts together.
                {rehearsal ? ' Rehearsal evidence stays separate from live verification.' :
                  ' Save again after the last wallet approval.'}</p>
              <button className="ghost" disabled={busy} onClick={() =>
                download(evidenceName, json(evidence(run, review)))}>Save deployment evidence</button>
              {!rehearsal && <details className="foundation-details">
                <summary>Publish contract source from Labs</summary>
                <p>The browser checks bytecode only. Run this in deploy-ui with ETHERSCAN_API_KEY set locally.
                  Use the actual path of the saved file. Omit --publish for a read-only check.</p>
                <code>npm run verify:deployment -- ~/Downloads/{evidenceName} --publish</code>
              </details>}
            </section>}
            <div className="foundation-actions">
              {rehearsal && !retirement && <button className="ghost" disabled={busy} onClick={() => restart(run)}>Restart this rehearsal</button>}
              <button className="ghost" disabled={retirement ? !review : !run.hashes.length && !Object.keys(run.actions ?? {}).length}
                onClick={() => download(prefix + '-record.json', json(record(plan, run.hashes, run.actions)))}>Save deployment record</button>
              {exportHandoff}
              <button className="ghost" disabled={busy} onClick={() => task('Refreshing…', () => refresh(run))}>Recheck network</button>
            </div>
          </>
        )}
        <details className="foundation-details">
          <summary>Release details and addresses</summary>
          <div className="foundation-info">
            <span>Package hash</span><code>{packageHash}</code>
            <span>ArchController</span><code>{network.controller}</code>
            <span>Previous factory</span><code>{network.legacy}</code>
            {labs?.revolving && <><span>Previous revolving</span><code>{labs.revolving}</code></>}
            <span>Legacy wrapper</span><code>{network.v1Wrapper === zeroAddress ? 'None' : network.v1Wrapper}</code>
            <span>Fee recipient</span><code>{network.feeRecipient}</code>
            <span>KYC registry</span><code>{network.registry}</code>
            <span>Batch contract</span><code>{batcher}</code>
            {plan && <><span>Deployment hash</span><code>{plan.digest}</code></>}
          </div>
          {plan && <p>Both factories use open, fixed and periodic terms with a {plan.policies[0].protocolFeeBips / 100}% protocol fee and zero origination fee.</p>}
          {plan?.batches.map((batch, i) => (
            <section key={batch.label}>
              <h2>{i + 1}. {batch.label}</h2>
              <code>{run?.hashes[i] || 'Expected addresses'}</code>
              {review?.blocks[i] && <p>Verified in block {review.blocks[i]}</p>}
              {batch.contracts.map(c => <div key={c.name}>{c.name}<code>{c.address}</code></div>)}
            </section>
          ))}
        </details>
      </div>
    </main>
  )
}
