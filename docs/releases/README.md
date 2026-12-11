# Releases

These pages describe contract changes and integration compatibility between
versions. Addresses, factory lifecycle, and transaction receipts are recorded
in [`deployments/`](https://github.com/wildcat-finance/v2-protocol/tree/bfe1412141f263ba6b056c60c3f4654a461598dd/deployments).

The [audit scope](./v2.5-audit-scope.md) and [manifest](./v2.5-audit-manifest.json)
record the original v2.5 review boundary and source inventory.
The retained October 5 verification artifacts describe the initial snapshot,
before the subsequent contract changes.

## v2.5.11 (unreleased)

The review baseline is the [Guardian remediation branch](./v2.5-remediations.md)
at `02100dcd`. The APR and market-size changes come from
`release/v2.5.11` (`3911d659..29d925fa`). The sanctions integration uses the
registry ABI and flag schema from `audit/kyc-role-provider-v2` at `5ce5f1d6`.

The sentinel reads bank 0 bit 160 from its immutable `kycRegistry()`.
`isSanctioned(address)` replaces `isFlaggedByChainalysis(address)` for raw
borrower checks. Lender checks and escrow release keep the borrower-scoped
`isSanctioned(address,address)` call. See
[Sanctions](../protocol/markets.md#token-transfers-and-sanctions).

New markets compound lender interest over idle periods and calculate when
required reserves first exceed recorded cash. For performing standard markets,
the largest one-year quote shortfall across the idle and irregular schedules
tested was 0.543651 basis points. Nominal annual rates use 20 ppm per unit
(five units per basis point). See
[Interest and fees](../protocol/accounting.md#interest-and-fees).

Use the v2.5.11 lens for new markets. The v2.5.10 lens accepts their state
tuple and reports nominal rates five times too high. Both generations report
`"2.5"`. Direct readers can probe `annualInterestUnits()` to distinguish
the encodings. See
[Lens compatibility](../integrations/lenses.md#accounting-tuple-compatibility).

| Deployment call | Standard factory | Revolving factory |
| --- | --- | --- |
| `deployMarket` | `0xbe9a259d` | `0x4c9c98dd` |
| `deployMarketAndHooks` | `0xada40685` | `0x9f5328f1` |

- `DeployMarketInputs` ends with `uint16 annualInterestUnits`. The mandatory
  `onCreateMarket` hook selector is `0x6c3a6eaa`. Revolving factories take
  `abi.encode(uint8(2), uint16(commitmentFeeUnits))`. Read the rate from the
  resulting market with `commitmentFeeUnits()`. See
  [Hooks](../integrations/hooks.md).
- `acceptBorrowerTransferWithLimits(uint256,uint256,uint256)` (`0x31f504e2`)
  takes the rate ceiling in exact units. Use `setAnnualInterestUnitsAndReserveRatioBips`
  to change the rate and `proposeAnnualInterestUnits` for a periodic proposal.
  The full v2.5.11 lens read exposes `pendingAnnualInterestUnits`. See
  [Borrower handover](../protocol/borrower-identity.md).
- Subscribe to the new `MarketDeploymentConfig` topic
  `0x07316a01f219c4674a36afee4644684f0bba73544bb3faef28bfc0265e10f1ef`
  and `RevolvingMarketDeployed` topic
  `0xf3baf1a2a3e285840ce0a591efd1cb8801e4272acbb1ef67dd2fb49a6f4ddb95`.
  Rate changes emit `AnnualInterestUnitsAndReserveRatioBipsUpdated`. Periodic
  proposals, cancellations, and executions use the
  `AnnualInterestUnitsReduction*` events. Keep the earlier topics for historical
  markets. See [Events](../integrations/events.md#market-creation).

## v2.5.8

v2.5.8 extends [nuke protection](../integrations/nuke-protection.md) to approved
integration contracts, keeps those contracts operational when sanctioned, and
derives [delinquency default](../protocol/repayment-and-default.md#grace-tracker-default)
from the decaying Grace Tracker. Wrapper deployment remains optional, and the
repayment deadline remains an independent default trigger.

Grace Tracker default replaces the earlier consecutive-delinquency clock
without changing the public ABI, hook-state tuples, or event payloads.

## v2.5

[v2.5](./v2.5.md) adds revolving markets, repayment scheduling and default
tracking, periodic-term hooks, borrower transfers, and expanded wrapper and
lens interfaces. The release notes describe changes from v2.1 and the ABI
updates required by integrators.

## v2.1

[v2.1](./v2.1.md) adds the first canonical ERC-4626 wrapper and wrapper factory.
It does not change the v2.0 core market or hook source.

- Tag: [`v2.1.0`](https://github.com/wildcat-finance/v2-protocol/tree/v2.1.0)
- Commit: `c7be4039f8f383a9dda4e45f63331c17d63f9ed9`

## v2.0

[v2.0](./v2.0.md) is the baseline for this repository's release history.

- Tag: [`v2.0.0`](https://github.com/wildcat-finance/v2-protocol/tree/v2.0.0)
- Commit: `a70f297fbd1b1ab597e0e9a3458a2d13a34b4657`

Completed external reviews are indexed in [`audits/`](../../audits/README.md).
A later tag does not extend an earlier review's source scope.

## v2.5 review material

- [Audit scope](./v2.5-audit-scope.md): current review boundary,
  security properties, exclusions, and test accounting.
- [Scope manifest](./v2.5-audit-manifest.json): current source hashes, normalized
  and physical line counts, artifact identities, and supporting-file inventory.
- [v2.1-to-v2.5 comparison](./v2.1-to-v2.5-change-summary.md): October 15
  comparison of `audit/v2.5@16521eb` with the v2.1 baseline, covering retained
  code, refactoring, and material changes. The [comparison record](./v2.1-to-v2.5-comparison.json)
  contains per-file counts, AST hashes, exact function matches, and compiled
  ABI/storage comparisons.
- [October 5 verification receipt](./v2.5-audit-verification.json): historical
  checks of the initial pruned snapshot, including source and artifact comparisons.
- [2026-10-05 release test review](./test-review-2026-10-05.json): historical
  full-provider-suite results and partial coverage. Its 958-test total predates
  this package's provider exclusions.

The earlier audit packet and deployment evidence are available at the
[release base](https://github.com/wildcat-finance/v2-protocol/tree/bfe1412141f263ba6b056c60c3f4654a461598dd).
Their source boundaries and measurements do not override this package's scope.
Recheck the manifest and refresh verification against the final committed
audit snapshot when preparing the quote package.
