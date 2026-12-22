import { StrictMode, useMemo, useState, useSyncExternalStore } from 'react'
import { createRoot } from 'react-dom/client'
import { CeremonyStart } from '../CeremonyStart'
import { Foundation } from './Foundation'
import { retirementHash, retirementRun, savedMainnets } from './retirement'
import { lastVisit, type Visit } from './resume'
import '../fonts/fonts.css'
import '../styles.css'
import './foundation.css'

function subscribe(update: () => void) {
  window.addEventListener('hashchange', update)
  return () => window.removeEventListener('hashchange', update)
}

function SavedMainnets({ invalid }: { invalid: boolean }) {
  const [saved] = useState(() => {
    try { return savedMainnets(localStorage) } catch { return [] }
  })
  if (!saved.length && !invalid) return null
  return <section className="retirement-shortcuts" aria-label="Resume retirement">
    {invalid && <p role="alert">This retirement link is invalid or belongs to a different release or session.
      Continue to review and load the original deployment record.</p>}
    {!!saved.length && <>
      <strong>Returning for retirement?</strong>
      <p>Recheck a saved deployment without connecting a wallet.</p>
      {saved.map(run => <a className="ghost" key={run.plan.digest} href={retirementHash(run)}>
        Resume {run.plan.network.name} retirement
        <code>{run.plan.deployer.slice(0, 8)}…{run.plan.deployer.slice(-6)}</code>
      </a>)}
    </>}
  </section>
}

function destination(hash: string): Visit | null | undefined {
  if (hash && !hash.startsWith('#retire')) return
  try { return lastVisit(localStorage, sessionStorage, hash) } catch {
    // Explicit links still work with browser storage disabled.
    if (!hash) return
    try { return { run: retirementRun(hash), retirement: true } } catch { return null }
  }
}

function Ceremony() {
  const hash = useSyncExternalStore(subscribe, () => location.hash)
  const visit = useMemo(() => destination(hash), [hash])
  if (visit) return <Foundation key={hash} resume={visit} />
  return <CeremonyStart foundation preview={false} resume={<SavedMainnets invalid={visit === null} />}>
    <Foundation />
  </CeremonyStart>
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    {__REHEARSAL_SESSION__ && <div className="rehearsal-banner">
      <strong>Local rehearsal</strong> Forks only. No real wallet, funds or signatures.
    </div>}
    <Ceremony />
  </StrictMode>,
)
