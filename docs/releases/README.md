# Releases

These pages describe contract changes and integration compatibility between
versions. Addresses, factory lifecycle, and transaction receipts are recorded
in [`deployments/`](../../deployments/).

Generated [contract inventories](./inventory/README.md) pin each first-party
source unit and ABI-bearing declaration to a release commit.

## v2.5.12 (unreleased)

Use the [existing KYC registry, factory and policy providers](../operations/kyc-v2.md)
on each chain. The seven KYC source files match the `Lender_Registry` release.
The factory [requires zero scaled supply](https://github.com/wildcat-finance/v2-protocol/pull/248)
before reclaiming a closed market's slot. Paid withdrawals can still be
collected after reclamation. Bank 0 reserves bit `160` for sanctions and
RedStone writes use event source ID `3`.

The [sanctions sentinel](../protocol/markets.md#token-transfers-and-sanctions)
now exposes `kycRegistry()` and `isSanctioned(address)` in place of
`chainalysisSanctionsList()` and `isFlaggedByChainalysis(address)`.
The two-argument `isSanctioned(address,address)` still applies the
principal's override. Both new hooks factories must use the registry-backed
sentinel. Existing markets keep their original sentinel.

GA-28 now loads the checkpointed withdrawal batch into the transition's
existing memory, matching the [Guardian consolidation](https://github.com/wildcat-finance/v2-protocol/pull/245).
Hook callbacks see the same checkpoint and the market ABI is unchanged.

## v2.5.11 (unreleased)

This version includes GA-25 through GA-28. New markets compound lender
interest over idle periods and calculate when reserves first fall short of
recorded cash. For performing standard markets, the largest one-year quote
shortfall across the idle and irregular schedules tested was 0.543651 basis points.
Nominal annual rates use 20 ppm per unit (five units per basis point).
[Interest and fees](../protocol/accounting.md#interest-and-fees)

Use the v2.5.11 lens for new markets. The v2.5.10 lens accepts their state
tuple and reports nominal rates five times too high. Both generations report
`"2.5"`. Direct readers can probe `annualInterestUnits()` to distinguish
the encodings. [Lens compatibility](../integrations/lenses.md#accounting-tuple-compatibility)

| Deployment call | Standard factory | Revolving factory |
| --- | --- | --- |
| `deployMarket` | `0xbe9a259d` | `0x4c9c98dd` |
| `deployMarketAndHooks` | `0xada40685` | `0x9f5328f1` |

- `DeployMarketInputs` ends with `uint16 annualInterestUnits`. The mandatory
  `onCreateMarket` hook selector is `0x6c3a6eaa`. Revolving factories take
  `abi.encode(uint8(2), uint16(commitmentFeeUnits))`. Read the rate from the
  resulting market with `commitmentFeeUnits()`. [Hooks](../integrations/hooks.md)
- `acceptBorrowerTransferWithLimits(uint256,uint256,uint256)` (`0x31f504e2`)
  takes the rate ceiling in exact units. Use `setAnnualInterestUnitsAndReserveRatioBips`
  to change the rate and `proposeAnnualInterestUnits` for a periodic proposal.
  The full v2.5.11 lens read exposes `pendingAnnualInterestUnits`.
  [Borrower handover](../protocol/borrower-identity.md)
- Subscribe to the new `MarketDeploymentConfig` topic
  `0x07316a01f219c4674a36afee4644684f0bba73544bb3faef28bfc0265e10f1ef`
  and `RevolvingMarketDeployed` topic
  `0xf3baf1a2a3e285840ce0a591efd1cb8801e4272acbb1ef67dd2fb49a6f4ddb95`.
  Rate changes emit `AnnualInterestUnitsAndReserveRatioBipsUpdated`. Periodic
  proposals, cancellations and executions use the `AnnualInterestUnitsReduction*`
  events. Keep the earlier topics for historical markets. [Events](../integrations/events.md#market-creation)

## v2.5.10

v2.5.10 carries forward the v2.5.9 remediation rounds and adds GA-13 through
GA-23. GA-16 documents how to commit automatic closure after a direct asset
transfer. The Sepolia activation deploys both hooks factories with new market
bytecode and registers three hook templates on each. It also deploys the
wrapper factory and lenses. Existing markets use their original contracts.
[Sepolia activation](../operations/sepolia-v2.5.10.md)

- For a borrower handover, use `acceptBorrowerTransferWithLimits(uint16,uint256,uint256)`
  to bound the APR in basis points, net debt and total debt at acceptance.
  The two debt limits use underlying asset units. Exceeding any limit reverts
  with `BorrowerTransferLimitsExceeded()`. [Borrower identity](../protocol/borrower-identity.md)
- New fixed-term markets support maturities up to 730 days from creation.
  [Fixed-term hooks](../integrations/fixed-term-hooks.md)
- KYC v2 uses `KYCRegistry` and `KYCRoleProviderFactory`. Each policy has its
  own provider address. A hooks instance needs an unreclaimed slot to receive
  fresh KYC credentials. [KYC policy integration](../integrations/kyc-role-provider.md)

## v2.5.9

The deployed v2.5.9 contracts include GA-1, GA-2, GA-3 and GA-5 from the
first remediation round. The second round added GA-7, GA-8, GA-10 and GA-11
for closed-market hook setters, the market lifecycle ABI, transfer recipient
readiness and revolving principal at closure. The shared KYC provider in this
handoff is the v1 pilot. [v2.5.9 deployment evidence](../operations/sepolia-v2.5.9.md#live-ceremony-evidence)

## v2.5.8

The initial v2.5.8 release port extends [nuke protection](../integrations/nuke-protection.md)
to approved integration contracts and derives [delinquency default](../protocol/repayment-and-default.md#grace-tracker-default)
from the decaying Grace Tracker. Wrapper deployment remains optional, and the
repayment deadline remains an independent default trigger.

The [audit snapshot at `b695926c`](https://github.com/wildcat-finance/v2-protocol/blob/b695926cd1fe2141f0b9c737a27fafccc64a4b6c/docs/releases/v2.5-audit-scope.md)
also exempts protected accounts from lender sanctions checks in the market and
canonical wrapper. The release branch adds four fixes to that snapshot. They
cover canonical wrapper share recovery (GA-1), closed-market deposit capacity
(GA-2), native market coverage for legacy quotes (GA-3), and withdrawal timing
after closure (GA-5).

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

The [audit freeze manifest](https://github.com/wildcat-finance/v2-protocol/blob/b695926cd1fe2141f0b9c737a27fafccc64a4b6c/docs/releases/v2.5-audit-manifest.json)
lists the 102 source files at `b695926c`. [#245](https://github.com/wildcat-finance/v2-protocol/pull/245)
consolidates 23 Guardian remediation PRs through GA-28. The
[remediation walkthrough](https://github.com/wildcat-finance/v2-protocol/blob/02100dcd40486b0c7caec3117df3310ea79e896b/docs/releases/v2.5-remediations.md)
maps each finding to its original PR and tests.

[#246](https://github.com/wildcat-finance/v2-protocol/pull/246) adds the APR
changes and the KYC registry sentinel. The release retains the additional
`SourceRedStone` event ID in `KYCFlags.sol` from the standalone KYC release.
The [updated audit scope](https://github.com/wildcat-finance/v2-protocol/tree/09a2b514abd82d05cc9233bfb17330ed528cbab7)
excludes other providers and deployment tooling that remain in the release.

### Earlier review material

- [Quote-package guide](./v2.5-audit-quote-package.md): the starting document in
  [Wildcat v2.5 Audit Quote Package.zip](<../Wildcat v2.5 Audit Quote Package.zip>),
  which bundles the quote, scope, comparison, and supporting records.
- The [October 5 audit quote](./v2.5-audit-quote.md) records the scope and terms
  for 100 files at `529f2db55d656b89db4b17ecf6685b7589d5d7dd`.
- [V2.1-to-V2.5 source comparison](./v2.1-to-v2.5-change-summary.md): retained
  code, mechanical changes, and substantive changes against the V2.1 `main`
  snapshot, with a [per-file comparison record](./v2.1-to-v2.5-comparison.json).
- [Earlier audit scope](./v2.5-audit-scope.md): the prior source freeze, subsequent
  review delta, and requirements for a new audit packet.
- [Contract inventory](./inventory/v2.5.json): the prior `7fad3de` audit source.
- [Pre-freeze verification](./v2.5-verification.md): results for an earlier
  candidate, using that candidate's compiler settings.
- [2026-10-05 test review](./test-review-2026-10-05.json): canonical test results,
  compilation timing, partial coverage, Slither compatibility, and the
  subsequent test-maintenance checks.

The release retains the provider contracts and deployment tooling excluded
from the audit package.
