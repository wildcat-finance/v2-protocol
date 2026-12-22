// server-render smoke test for the console UI. without CEREMONY_PACKAGE it covers the
// dev loader screen; with CEREMONY_PACKAGE=<package.json> (same variable the release build
// uses) it covers the full embedded-plan render: top bar, rail groups, and the step pane.
import { renderToString } from 'react-dom/server'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { WagmiProvider } from 'wagmi'
import { describe, expect, it } from 'vitest'
import miniPlanJson from '../../scripts/__fixtures__/plan/mini-plan.json'
import App, {
  CeremonyHaltScreen,
  CeremonyProgress,
  ExecutionIdentity,
  friendlyLabel,
  transactionValueLabel,
} from './App'
import { assertCeremonyPackage } from './artifacts'
import { CeremonyStart } from './CeremonyStart'
import type { DeploymentPlan } from './engine/types'
import { wagmiConfig } from './wagmi'

const miniPlan = miniPlanJson as DeploymentPlan

function renderApp(): string {
  return renderToString(
    <WagmiProvider config={wagmiConfig}>
      <QueryClientProvider client={new QueryClient()}>
        <App />
      </QueryClientProvider>
    </WagmiProvider>,
  ).replaceAll('<!-- -->', '')
}

describe('Foundation ceremony start', () => {
  function start(plan?: Pick<DeploymentPlan, 'chainId' | 'release'>, preview = false) {
    return renderToString(
      <CeremonyStart plan={plan} preview={preview}>
        <button>Connect wallet</button>
      </CeremonyStart>,
    ).replaceAll('<!-- -->', '')
  }

  it.each([[1, 'Ethereum'], [9745, 'Plasma']] as const)(
    'briefs chain %i before mounting wallet controls',
    (chainId, network) => {
      const html = start({ chainId, release: 'v2.5.12' })
      expect(html).toContain(`${network} mainnet`)
      expect(html).toContain('Continue to review')
      expect(html).not.toContain('Connect wallet')
      expect(html).not.toContain('Preview')
      const text = html.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ')
      expect(text).toContain('3 of 5 Foundation Safe owners needed per round')
      expect(text).toContain('The Foundation uses its existing Safe twice per network')
      const steps = text.split(/\b0[1-6] /).slice(1)
      expect(steps).toEqual([
        expect.stringContaining('Deploy and verify Labs operator'),
        expect.stringContaining('Approve KYC access Labs KYC administrator'),
        expect.stringContaining('Prepare the release Labs engineering'),
        expect.stringContaining('Activate v2.5 Foundation Safe owners'),
        expect.stringContaining('Switch production Labs engineering'),
        expect.stringContaining('Retire the v2 factory Foundation Safe owners'),
      ])
      expect(steps[3]).toContain('Execution enables market creation')
      expect(steps[5]).toContain('Existing markets stay active')
    },
  )

  it('identifies the later signing round and its prerequisite', () => {
    const html = start({ chainId: 1, release: 'v2.5.12-retirement' })
    expect(html).toContain('second Safe signing round')
    expect(html).toContain('Wait for Labs to confirm the subgraph, SDK and app are live before signing.')
    expect(html).not.toContain('Connect wallet')
  })

  it('only previews on an empty developer start, never in place of an error or an explicit plan', () => {
    expect(start(undefined, true)).toContain('Open developer console')
    expect(start()).toContain('Connect wallet')
    expect(start({ chainId: 1, release: 'v2.5.10' })).toContain('Connect wallet')
    for (const chainId of [11155111, 31337, 9746]) {
      expect(start({ chainId, release: 'v2.5.12' })).toContain('Connect wallet')
    }
  })
})

describe('App server-render smoke', () => {
  it('presents EOA and Safe execution as first-class ceremony identities', () => {
    const eoa = renderToString(
      <ExecutionIdentity
        mode="eoa"
        actionCount={38}
        bundleCount={0}
        expectedExecutor={miniPlan.expectedExecutor}
      />,
    )
    const safe = renderToString(
      <ExecutionIdentity
        mode="safe"
        actionCount={24}
        bundleCount={3}
        expectedExecutor={miniPlan.expectedExecutor}
        safeVersion="1.4.1"
      />,
    )
    expect(eoa).toContain('EOA')
    expect(eoa).toContain('38 individual transactions')
    expect(safe).toContain('SAFE')
    expect(safe).toContain('3 bundles')
    expect(safe).toContain('24 actions')
    expect(safe).toContain('v1.4.1')
  })

  it('uses mode-specific transaction and Safe-bundle progress', () => {
    const eoa = renderToString(
      <CeremonyProgress
        mode="eoa"
        activeEoaIndex={12}
        actionCount={38}
        verifiedActions={12}
        bundleCount={0}
        completedBundles={0}
        signatureProgress={null}
        safeThreshold={null}
      />,
    ).replaceAll('<!-- -->', '')
    const safe = renderToString(
      <CeremonyProgress
        mode="safe"
        activeEoaIndex={0}
        actionCount={24}
        verifiedActions={8}
        bundleCount={3}
        completedBundles={1}
        signatureProgress={{
          safeTxHash: `0x${'11'.repeat(32)}`,
          confirmations: 2,
          threshold: 3,
          executed: false,
          executionTxHash: null,
        }}
        safeThreshold={3}
      />,
    ).replaceAll('<!-- -->', '')
    expect(eoa).toContain('TX')
    expect(eoa).toContain('<b>13</b>/38')
    expect(eoa).toContain('12/38 checks')
    expect(safe).toContain('BUNDLE')
    expect(safe).toContain('<b>2</b>/3')
    expect(safe).toContain('2/3 signatures')
    expect(safe).toContain('8/24 checks')
  })

  it('keeps evidence export available on a fatal halt', () => {
    const html = renderToString(
      <CeremonyHaltScreen
        message="Predicate mismatch."
        plan={miniPlan}
        mode="eoa"
        callFingerprint="ABCD-1234-EF56"
        runState={{
          [miniPlan.transactions[0].id]: {
            txHash: `0x${'22'.repeat(32)}`,
            status: 'verified',
          },
        }}
        compensationId="restore-ownership"
      />,
    )
    expect(html).toContain('CEREMONY HALTED')
    expect(html).toContain('FP ABCD-1234-EF56')
    expect(html).toContain('Export run state')
    expect(html).toContain('ceremony executor')
    expect(html).not.toContain('Export run state</button><span>No completed')
  })

  it('shortens retirement rows and derives displayed ETH value', () => {
    const address = '0xE3e4B7C9E0Ab4ccbC70e0583Dca7B4Db9B4CFD88'
    expect(
      friendlyLabel(
        `Prevent the superseded hooks factory at ${address} from re-registering as a controller.`,
        'remove-superseded-controller-factory-01',
      ),
    ).toBe('Block factory 0xE3e4B7C9…4CFD88')
    expect(
      friendlyLabel(
        `Prevent the superseded hooks controller at ${address} from registering new markets.`,
        'remove-superseded-controller-01',
      ),
    ).toBe('Block new markets 0xE3e4B7C9…4CFD88')
    expect(transactionValueLabel('0')).toBe('0 ETH')
    expect(transactionValueLabel('1000000000000000000')).toBe('1 ETH')
  })

  if (__CEREMONY_PACKAGE__ === null) {
    it('renders the dev loader when no package is embedded', () => {
      const html = renderApp()
      expect(html).toContain('DEPLOY CEREMONY')
      expect(html).toContain('Load ceremony artifacts')
      expect(html).toContain('Deployment plan')
    })
    return
  }

  it('renders the full console for the embedded plan', () => {
    const embedded = assertCeremonyPackage(__CEREMONY_PACKAGE__)
    const html = renderApp()
    const plainPane = html.split('<section class="pane">')[1]?.split('<details class="tech">')[0] ?? ''
    // top bar identity
    expect(html).toContain('DEPLOY CEREMONY')
    expect(html).toContain(embedded.plan.value.release)
    expect(html).toContain(embedded.plan.value.network)
    expect(html).toContain('FP ')
    expect(html).toContain(embedded.mode === 'eoa' ? 'EOA' : 'SAFE')
    expect((html.match(/class="row /g) ?? []).length).toBe(
      embedded.plan.value.transactions.length,
    )
    if (embedded.mode === 'eoa') {
      const first = embedded.plan.value.transactions[0]
      if (first.kind === 'call') {
        expect(plainPane).not.toContain(first.functionSignature.split('(')[0])
      }
    } else {
      expect(html).toContain(`${embedded.manifests.length} bundle`)
      expect(html).toContain('executed atomically')
      expect(html).toContain('compare before you approve')
      const firstAddress = embedded.manifests[0].value.innerTransactions[0]?.precomputedAddress
      if (firstAddress) expect(plainPane).not.toContain(firstAddress)
    }
    // shared pane hierarchy and halt policy.
    expect(html).toContain('expected result')
    expect(html).toContain('technical details')
    const firstPredicate = embedded.plan.value.transactions[0].predicate
    expect(html).toContain(
      firstPredicate.type === 'codePresent'
        ? 'code present at'
        : firstPredicate.type === 'codeHash' ? 'code hash at'
        : firstPredicate.type === 'splitCodeHash' ? 'unlinked primary code hash at'
        : `${firstPredicate.call.sig.split('(')[0]}()`,
    )
    expect(html).toContain('Any failed on-chain check halts the ceremony')
    // fine print
    expect(html).toContain('Any failed check halts')
    expect(html).toContain('ceremony digest')
  })
})
