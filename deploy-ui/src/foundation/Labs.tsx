import type { Plan } from './plan'
import type { Review } from './runner'

const prompts = {
  migrate: 'Start ownership transfer',
  accept: 'Accept controller roles',
  setup: 'Continue testnet setup',
  finish: 'Finish SphereX transfer',
}

export function LabsSteps({ plan, review, busy, start, advance }: {
  plan: Plan
  review: Review
  busy: boolean
  start: () => void
  advance: () => void
}) {
  const { state, actions, unlockAt } = review
  const time = unlockAt ? new Date(unlockAt * 1000).toLocaleString() : ''
  const old = state === 'migrate'
  return <>
    {old && <p>The previous executor deploys MockArchControllerOwner v2, takes back controller ownership, transfers it
      to the helper and starts both SphereX admin transfers. Finish the remaining prompts before switching accounts.</p>}
    {state === 'accept' && <p>Switch to the Labs wallet. Accept the controller admin role through the new
      helper and assign its operator role. Deployment can proceed while the engine transfer is pending.</p>}
    {state === 'setup' && <p>All 17 bytecode checks passed. Continue from the first unfinished call.
      Earlier factories stay registered.</p>}
    {state === 'waiting' && <>
      <p>Both new factories are registered and have KYC access. The deployment handoff is ready for indexing.
        Return after <strong>{time}</strong> and recheck the network to finish the SphereX transfer.</p>
      {__REHEARSAL_SESSION__ && <button className="primary" disabled={busy} onClick={advance}>
        Advance fork past the delay
      </button>}
    </>}
    {state === 'finish' && <p>Accept the engine admin role and move operator privileges to the helper.
      The previous executor retains access through the helper.</p>}
    {state === 'complete' && <p>Both new factories are registered and have KYC access. The helper holds
      controller ownership and SphereX administration. Previous factories remain registered.</p>}
    {actions.length > 0 && <>
      <ol className="foundation-steps">
        {actions.map((step, i) => <li key={step.label}>
          <span>{String(i + 1).padStart(2, '0')}</span>{step.label}
          <strong>{step.to.slice(0, 6)}…{step.to.slice(-4)}</strong>
        </li>)}
      </ol>
      <p className="foundation-note">
        {__REHEARSAL_SESSION__ ? 'The fork supplies the required account.' : 'Confirm each zero-value call in your wallet.'}
        {' '}Check the destination for each call on {plan.network.label}.
      </p>
      {state in prompts && <button className="primary" disabled={busy} onClick={start}>{prompts[state as keyof typeof prompts]}</button>}
    </>}
  </>
}
