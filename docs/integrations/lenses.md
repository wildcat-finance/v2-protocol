# Market lenses

[`MarketLens`](../../src/lens/MarketLens.sol) forwards reads to separate
[core](../../src/lens/MarketLensCore.sol),
[aggregation](../../src/lens/MarketLensAggregator.sol), and
[live-data](../../src/lens/MarketLensLive.sol) helpers. Deploy the facade and
helpers from the same source and compiler configuration. The facade forwards
their exact return bytes; it does not translate between ABI generations.

Use the ABI for the deployed lens address. These return tuples include new
nested fields even where the input selector is unchanged. Regenerate SDK and
application decoders when adopting this lens deployment. Reading older
contracts does not make its return ABI compatible with an older lens ABI.

This includes the common `getMarketData` result used for v2.0/v2.1 markets:
its nested `MarketHooksData` changed too. Common market arrays, lender-paired
results, and aggregation results containing these types need the new decoder,
as do hook-instance and template metadata. Regenerate the lens bindings as a
whole, including integrations that only read older markets. Previously deployed
lenses retain their own ABIs.

## Accounting tuple compatibility

The current market source appends a `uint128 withdrawalRemainder` to
`MarketState` and a `uint128 paymentRemainder` to `WithdrawalBatch`. State
responses grow from fourteen to fifteen words; batch responses grow from three
to four. Getter selectors do not change.

`MarketAccountingReader` adds a zero remainder only when the response matches
the legacy tuple length. It then decodes the current tuple. Other short
responses and invalid field encodings revert. The lens uses the remainders for
debt and withdrawal estimates without exposing them as separate fields.

The common `annualInterestBips` and `originalAnnualInterestBips` fields expose
whole nominal basis points, rounded down. Full and live v2.5 reads expose the
exact `annualInterestUnits`. The lens probes the market's `annualInterestUnits()`
getter to identify the encoding. It multiplies whole-bip rates by five for
v2.0/v2.1 markets and for v2.5.10 markets with fifteen-word state. The same
conversion applies to a temporary reserve record, pending proposal, or legacy
revolver commitment fee. All versions use the index returned by the market.
Use `getMarketData` for a v2.0/v2.1 full read.

Use the v2.5.11 lens for v2.5.11 markets. A v2.5.10 lens can read the new
market successfully and display 5,000 rate units (10% nominal) as 5,000 bips
(50%). Direct readers of `currentState()` or `previousState()` must identify
the units through the `annualInterestUnits()` getter or the originating factory.
Both generations return `"2.5"` from `version()` and have the same state tuple.

Full and live reads call `coverageLiquidity()` on the market. V2.0 and V2.1
markets apply the reserve ratio to scaled shares before converting to underlying
units. Using V2.5 math on a padded legacy tuple can quote too little to clear
delinquency. If the getter reverts or returns fewer than 32 bytes, the lens
read reverts.

v2.0/v2.1 and v2.5 hook callbacks carrying `MarketState` have different
selectors because v2.5 adds the withdrawal remainder. v2.5.11 retains those
tuple widths. Its mandatory `onCreateMarket` callback takes the new deployment
inputs. Markets using carry accounting require matching hook implementations.
SDK and subgraph debt calculations must also account for the remainder: the old
`supply + funded claims + fees` formula can understate debt. Use the
[current debt formula](../protocol/accounting.md#total-debt-and-withdrawal-fractions)
and retain each market's deployment provenance. Existing markets and hooks do
not acquire this accounting from a lens update.

## Choosing a read

| Need                                                                                                 | Interface                                                                                                     |
| ---------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| Full v2.5 configuration, hook metadata, borrower identity, canonical wrapper, and current accounting | `getMarketDataV2` or `getMarketsDataV2`                                                                       |
| Frequent accounting, repayment/default, and available-liquidity refreshes                            | `getMarketsLiveDataV2`                                                                                        |
| The same compact data with lender balances and access status                                         | `getMarketsLiveDataWithLenderStatusV2`                                                                        |
| Prefunding a v2.5.11 market for closure at its repayment date                                         | [`getScheduledRepaymentQuote`](#scheduled-repayment-quote)                                                      |
| v2.5 markets discovered by template                                                                  | `getAllMarketsDataV2ForHooksTemplate`, its paginated form, or `getAggregatedAllMarketsDataV2ForHooksTemplate` |
| Lender batch claims and amounts currently collectible                                                | `getWithdrawalBatchDataWithLenderStatus` and its batch/lender array forms                                     |
| Template commitments and fees with factory provenance                                                | `getAggregatedHooksTemplatesForBorrowerWithFactory` or an explicit-factory template query                     |

The common `getMarketData` tuple and its lender-paired variants remain for
markets with the common v2 interfaces. Use the v2.5 full or live routes for
`lifecycle` and `liquidity`; the common tuple does not contain those additions.
Strict batch reads preserve input order and revert if any required read fails.
Cross-factory discovery retains its existing failure-isolation and
deduplication behavior.

## Token labels and denominations

`TokenMetadata` keeps its existing fields and ABI. The lens reads token names
and symbols independently as best-effort cosmetic metadata. Valid dynamic
strings, including empty strings, and legacy `bytes32` labels are accepted.
Each label call receives at most 50,000 gas; dynamic text is limited to 256
bytes and the complete response to 320 bytes. Failed, malformed, oversized or
gas-limited reads produce an empty string, without discarding readable market
accounting or other tokens in the batch. Text is never silently truncated.

An empty label can mean genuinely empty text or unavailable metadata; this
tuple does not distinguish those cases. Display an address-based fallback and
identify tokens by chain and address. Labels are opaque bytes on-chain: the
lens does not validate UTF-8 or sanitize Unicode, control characters or
confusables. Client decoding and rendering still need their own handling.
The optional `isMock` probe is also gas-bounded; only a successful, complete
32-byte true word sets the marker.

Decimals remain a strict read. Missing, malformed or failed decimals still
revert token and full market reads; the lens does not guess 18. Market-token
decimals are cached at creation, while underlying-token decimals come from
the current underlying metadata. A mismatch must be handled explicitly before
using display units or normalized token conversions. Cosmetic fallbacks do
not mask required accounting or known-hook failures.

The factory uses the strict metadata decoder. It now accepts canonical empty
strings, but still rejects missing or malformed names/symbols and requires
prefix plus underlying label to fit the market's 63-byte representation.
Best-effort lens labels do not relax deployment checks.

## Repayment and default

Both full and live v2.5 results contain the same `MarketLifecycleData`:

| Field               | Meaning                                                                                                                                                             |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `isPresent`         | All four lifecycle getters returned complete words. False means the data is unavailable, including on older markets; it does not mean there are no repayment terms. |
| `repaymentDate`     | Immutable date from the market; zero disables scheduled repayment.                                                                                                  |
| `repaymentPeriod`   | Immutable period in seconds. Zero is valid with a nonzero date.                                                                                                     |
| `repaymentDeadline` | The market's inclusive deadline, or zero without repayment terms.                                                                                                   |
| `defaultedAt`       | Permanent timestamp already recorded by a market state update. Zero means no default has been recorded yet.                                                         |
| `isInRepayment`     | The date has arrived and accrued market state is not closed. Closing ends this phase without erasing the terms or default marker.                                   |

These fields deliberately mix immutable terms, a committed marker, and a
current phase view. After an unpaid deadline passes, `defaultedAt` can still
be zero until the next state update records it. The lens does not recreate
historical default logic or treat zero as proof that the deadline was met.
Likewise, `isClosed` can already be true in an accrued view before closure has
been written. Default itself does not imply closure.

Markets without repayment terms still return `isPresent == true` when these
getters exist. They can record a default when the decaying Grace Tracker exceeds
the configured grace plus 90 days.
See [repayment and default](../protocol/repayment-and-default.md) for inclusive
cutoffs, observed funding and automatic closure.

## Scheduled repayment quote

Call `MarketLens.getScheduledRepaymentQuote(market, repayBy)` before the
repayment date. The live helper returns two amounts in underlying atomic units.

- `targetAssets` is the conservative balance needed for automatic closure.
- `repaymentAmount` is the additional amount to send, after subtracting the
  market's current cash and flooring the difference at zero.

Choose a short transaction inclusion window. `repayBy` is the latest timestamp
at which the market will record the payment. It must fall between the current
block timestamp and `repaymentDate`, inclusive. The quote assumes fixed rates
and no other cash or position changes. Additional `updateState()` calls and
the existing batch's expiry are covered. Refresh the quote if the window
passes, a rate changes, or someone deposits, draws, repays or queues a withdrawal.

Call `repay(repaymentAmount)` by `repayBy`. If the amount is zero, use
`updateState()` to record any direct transfers. A plain token transfer leaves
revolving principal outstanding. Check closure at the repayment date. The
borrower can recover any excess afterward with `rescueTokens(asset)`.

For atomic execution, pass `block.timestamp` and repay in the same transaction.
This uses the accrued state. A later funding window starts from the last
stored checkpoint because reading the lens does not commit the projection.
On a long-idle market, calling `updateState()` before requesting a delayed
quote can reduce the surplus.

The estimate keeps all opening shares earning, allows for the drawn spread
until repayment and any residual draw afterward, and includes the penalty
while the Grace Tracker recovers. It bounds exponential growth by
`(1 - x / 2^32)^(-2^32)` with upward rounding. When fees apply, it allows
for [fee rounding](../security/known-issues.md#protocol-fees) once per second.
The margin depends on the market and funding window.

The quote requires an open market with a future repayment date and the
v2.5.11 rate encoding. Unsupported markets, invalid windows and estimates
outside the index or fee storage range revert with `RepaymentQuoteUnavailable()`.
The quote cannot prevent a separate Grace Tracker default before payment.

## Capacity and surplus

`MarketLiquidityData` is also shared by the full and live results:

- `maximumDeposit`, `borrowableAssets`, and `totalDebts` come directly from the
  market. Markets built from this source have zero deposit and borrowing
  capacity once they close or reach their repayment date. `maximumDeposit` also
  returns zero when the remaining room under the supply cap can't mint one
  scaled share. `totalDebts` includes all lender claims and accrued protocol fees.
- `recoverableUnderlying` is assets above `totalDebts` when accrued state is
  closed, and zero otherwise. It matches the accounting amount available to
  the borrower's underlying-asset `rescueTokens` call; paid but uncollected
  withdrawal claims remain protected.

Amounts are denominated in underlying-asset units. They describe accounting
capacity, not permission: borrower authority, lender access, sanctions, hook
validation, and token transfers can still prevent an action. In particular,
the lens does not promise that a surplus transfer will succeed.

The full tuple's `registeredWrapper` is the market's canonical
[ERC-4626 wrapper](./erc-4626-wrapper.md). It is not a tranche-vault address.
Existing APR, reserve, commitment-fee, drawn-principal, and borrower-identity
fields remain available. Senior APR, tranche floors, shares, and waterfall
state belong to later v2.6 contracts and are not inferred here.

## Hook policies and artifact commitments

Known hook families expose their existing access and term settings through
`market.hooksConfig`. Periodic hooks additionally expose
`periodicWithdrawalWindowOpen` and `pendingAprChange`:

- `pendingAprChange.isPresent` identifies support for the four-word proposal
  getter. `proposalTimestamp == 0` means there is no proposal.
- `annualInterestBips`, `proposalTimestamp`, `responseWindowStart`, and
  `responseWindowEnd` come from `getPendingAprChange`. The compatibility field
  rounds the nominal rate down to whole bips. Full v2.5 lens reads expose
  the exact rate in `pendingAnnualInterestUnits`. The bounds are fixed at
  proposal creation. An expired proposal can remain readable.
- Older hooks without that getter return an absent proposal bundle. The lens
  does not reconstruct historical bounds from the current schedule.
- The withdrawal-window and closure values come from the hook's current
  queries, including repayment-date behavior. A window being open does not
  prove lender authorization.

`market.hooks.constraints` supports both the original ten-word constraints
and the current twelve-word constraints. `repaymentConstraintsAvailable` is
true only for the latter. Older hooks retain their original bounds, with zero
in the two new slots; check the flag before interpreting those zeros as limits.
Incomplete tuples and out-of-range integer encodings revert. Unknown hook
families keep their typed configuration empty.

`HooksTemplateData.initCodeHash` contains the factory-registered commitment to
the **decoded creation code before instance constructor arguments**, with an
`isPresent` flag for getter support.
This is distinct from a store's runtime hash or a deployed hook instance's
runtime hash. Check `exists` and `enabled` separately: support for the getter
does not prove that a template is registered or enabled.

The same template address can have different records at different factories.
Use factory-scoped results when retaining commitments and fees. Deduplicated
results still select the first record encountered; they are not a consensus
across factories. A version string alone does not identify verified code.

## Withdrawal reads

`normalizedAmountOwed` reports the lender's outstanding batch claim, including
unpaid amounts. `availableWithdrawalAmount` reports the already funded portion
that can currently be collected under the market's timing rules. It is zero
while the batch is pending, even if assets have been reserved for it.

When automatic closure fully funds and releases a batch early, the lens reports
`Complete` and shows the collectible amount before the next state update.
A batch queued after closure stays `Pending` through its own expiry timestamp,
even if fully funded. Its funded claims become collectible once
`block.timestamp > expiry`.

On an open market, `Expired` means the expiry has passed and the market still
records that batch as pending. An older partially funded batch is `Unpaid`.
An unknown key returns an empty batch and a zero claim.

These are amounts owed to the lender. Sanctions may redirect collection into
escrow. Reading a collectible amount does not guarantee that an arbitrary
asset's transfer succeeds. See [withdrawals](../protocol/withdrawals.md).

### Withdrawal compatibility

If a v2.0 or v2.1 market reopens a batch, rounding can put a lender's share
below `normalizedAmountWithdrawn`. The lens preserves that recorded amount
and floors each remaining quote at zero. If only the funded share falls short,
`normalizedAmountOwed` still includes the lender's unpaid claim.

The active market ABI declares cumulative scaled withdrawal counters as
`uint128`; v2.0/v2.1 and earlier v2.5 builds declare `uint104`. Queue admission
caps successful scaled values at `uint104.max`, so they remain representable in
the older fields. That does not make the entire ABI or accounting model
interchangeable. The lens exposes `uint256` amounts and retains full-precision
multiplication as defensive handling for wider compatible responses.

Adopt a carry-aware lens and update SDK consumers with the protocol rollout.
Regenerate direct market getter bindings for the extended tuples described
under [accounting compatibility](#accounting-tuple-compatibility). The counter
width alone is not the compatibility boundary; the added fractions affect
debt, reserves, and withdrawal estimates.

Withdrawal events are unchanged and already expose amounts as `uint256`.
Indexers using those events and arbitrary-precision amounts need no new event
family or narrower-to-wider data migration. Refresh their market ABI artifacts
when adopting the source, and preserve historical market provenance.

## Tests

- [`MarketAccountingReader.t.sol`](../../test/lens/MarketAccountingReader.t.sol):
  legacy and extended state/batch tuples, retained fractions, malformed values,
  and dependency reverts
- [`LegacyMarketCoverage.t.sol`](../../test/lens/LegacyMarketCoverage.t.sol):
  checks full and live coverage against the original V2.0/V2.1 markets during
  repayment, withdrawals, and closure. It also tests getter reverts and short responses.
- [`MarketLensDeployment.t.sol`](../../test/lens/MarketLensDeployment.t.sol):
  a small harness that deploys all four lens contracts and checks forwarding
  against both real market families with `--code-size-limit 24576`
- [`MarketLensLifecycle.t.sol`](../../test/lens/MarketLensLifecycle.t.sol):
  both real factories and all three term templates, repayment/default
  boundaries, zero periods, automatic closure, protected surplus, periodic
  proposals, and full/live/aggregation/facade propagation
- [`ScheduledRepaymentQuote.t.sol`](../../test/lens/ScheduledRepaymentQuote.t.sol):
  one-atom funding shortfall, checkpoint rounding, delayed repayment, penalty
  recovery, outstanding revolving principal and reserved withdrawal claims
- [`MarketLensOptionalData.t.sol`](../../test/lens/MarketLensOptionalData.t.sol):
  legacy constraint tuples, malformed responses, integer-width validation,
  missing lifecycle/proposal getters, and valid zeros
- [`MarketLensCore.t.sol`](../../test/lens/MarketLensCore.t.sol),
  [`MarketLensAggregator.t.sol`](../../test/lens/MarketLensAggregator.t.sol), and
  [`MarketLensFacade.t.sol`](../../test/lens/MarketLensFacade.t.sol): common
  reads, lender accounts, discovery, factory-scoped commitments, optional
  probes, and forwarding behavior
