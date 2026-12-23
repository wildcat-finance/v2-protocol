import { useState, type ReactNode } from 'react'
import type { DeploymentPlan } from './engine/types'
import './ceremonyStart.css'

const release = 'v2.5.12'
const networks: Partial<Record<number, string>> = { 1: 'Ethereum mainnet', 9745: 'Plasma mainnet' }
const signers = 'Foundation Safe owners'

const steps = [
  {
    title: 'Deploy and verify',
    role: 'Labs operator',
    action: 'Confirm four transactions in the Labs wallet. Check all 17 deployments and save the evidence.',
  },
  {
    title: 'Approve KYC access',
    role: 'Labs KYC administrator',
    action: 'Approve both new factories with the same Labs wallet. Save updated evidence. Neither factory can create markets yet.',
  },
  {
    title: 'Prepare the release',
    role: 'Labs engineering',
    action: 'Publish contract sources, sync the new subgraph and stage the SDK and app. Send the registration file to the Foundation.',
  },
  {
    title: 'Activate v2.5',
    role: signers,
    action: 'Import one batch into Safe. Three owners approve, then execute it. Execution enables market creation on that network.',
  },
  {
    title: 'Switch production',
    role: 'Labs engineering',
    action: 'Check the indexed registrations, switch the SDK and app to the new factories and confirm the rollout.',
  },
  {
    title: 'Retire the v2 factory',
    role: signers,
    action: 'After Labs confirms, approve and execute the second batch. The old v2 factory stops creating markets. Existing markets stay active.',
  },
]

interface CeremonyStartProps {
  plan?: Pick<DeploymentPlan, 'chainId' | 'release'>
  preview: boolean
  foundation?: boolean
  resume?: ReactNode
  children: ReactNode
}

// Keep the wallet provider and execution console unmounted until the briefing is dismissed.
export function CeremonyStart({ plan, preview, foundation = false, resume, children }: CeremonyStartProps) {
  const [started, setStarted] = useState(false)
  const network = plan && networks[plan.chainId]
  const retirement = plan?.release === `${release}-retirement`
  const showBriefing = plan ? network && (plan.release === release || retirement) : preview || foundation
  if (started || !showBriefing) return children

  return (
    <main className="briefing" aria-labelledby="briefing-title">
      <div className="briefing-inner">
        <header className="briefing-header">
          <span className="brand">WILDCAT <em>DEPLOY CEREMONY</em></span>
          <span className="briefing-release">
            {network ?? 'Ethereum & Plasma'} <span>{release}</span>
            {!plan && !foundation && <span className="briefing-preview">Preview</span>}
          </span>
        </header>
        <div className="briefing-intro">
          <div>
            <h1 id="briefing-title">{retirement ? 'Before retiring the old factories' : 'Before you begin'}</h1>
            <p>
              {retirement
                ? 'This is the second Safe signing round. Wait for Labs to confirm the subgraph, SDK and app are live before signing.'
                : 'Labs prepares each mainnet in advance. The Foundation uses its existing Safe twice per network, first to activate v2.5 and later to retire the old factory.'}
            </p>
          </div>
          <div className="briefing-quorum">
            <strong>3 <span>of</span> 5</strong>
            <span>Foundation Safe owners needed per round</span>
          </div>
        </div>
        {resume}
        <div className="briefing-plan">
          <div className="briefing-head" aria-hidden="true">
            <span>Step</span><span>Who handles it</span><span>What happens</span>
          </div>
          <ol aria-label="Deployment steps">
            {steps.map(({ title, role, action }, index) => (
              <li key={title}>
                <h2><span aria-hidden="true">0{index + 1}</span>{title}</h2>
                <strong className={role === signers ? 'briefing-sign' : undefined}>{role}</strong>
                <p>{action}</p>
              </li>
            ))}
          </ol>
        </div>
        <footer className="briefing-footer">
          <p>{foundation ? 'Choose a mainnet or a Labs testnet next. ' : ''}Continuing does not sign or send a transaction.</p>
          <button className="primary" type="button" onClick={() => setStarted(true)}>
            {plan || foundation ? 'Continue to review' : 'Open developer console'}
            <svg width="18" height="18" viewBox="0 0 18 18" fill="none" aria-hidden="true">
              <path d="M2 9h13m-6-6 6 6-6 6" stroke="currentColor" strokeWidth="1.7" />
            </svg>
          </button>
        </footer>
      </div>
    </main>
  )
}
