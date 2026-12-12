# Repayment and default

New v2.5 standard and revolving markets support optional scheduled repayment
and a permanent default marker. Fixed maturity and periodic withdrawal windows
remain hook policies. They do not set the market's repayment date.

Repayment requires full funding and ends in automatic closure. Default records
an unmet obligation; it does not itself close a market, accelerate repayment,
change rates, or open withdrawals.

## Repayment terms

Both factories accept `uint32 repaymentDate` and `uint32 repaymentPeriod` in
`DeployMarketInputs`. The hook receives them during `onCreateMarket`, before
market code exists. The market stores them immutably and exposes:

| Getter                | Meaning                                                                                       |
| --------------------- | --------------------------------------------------------------------------------------------- |
| `repaymentDate()`     | Unix timestamp at which full repayment begins; zero disables scheduled repayment.             |
| `repaymentPeriod()`   | Seconds from that date through the inclusive deadline.                                        |
| `repaymentDeadline()` | Date plus period, or zero when disabled.                                                      |
| `defaultedAt()`       | The permanent default timestamp already recorded by a state update; zero means none recorded. |

These getters can be read during hook callbacks. Borrower and hook-administrator
transfers cannot change the terms.

The market constructor enforces:

- A zero date requires a zero period.
- A nonzero date must be strictly in the future.
- Date plus period must fit a `uint32` timestamp.

A nonzero date with a zero period is valid. Its deadline is the date itself,
so funding must be observed no later than that timestamp. Interfaces should
explain that there is no additional repayment interval.

The supplied hooks impose further creation limits through
`getParameterConstraints()`:

| Policy            | Maximum period | Repayment-date limit                                                                          |
| ----------------- | -------------: | --------------------------------------------------------------------------------------------- |
| Open and periodic |        90 days | At most 730 days after creation.                                                              |
| Fixed             |        90 days | On or after fixed maturity; no additional date-delay cap beyond the market's timestamp bound. |

These are the current template limits. A registered template's
`_getParameterConstraints()` controls both discovery and enforcement. Limits
are not chosen through arbitrary borrower constructor data. Final network
parameters belong to the [deployment preparation](https://github.com/wildcat-finance/v2-protocol/blob/bfe1412141f263ba6b056c60c3f4654a461598dd/docs/operations/deployment.md#release-workflow).

## Reaching the date

From `repaymentDate`, an open market:

1. Requires 100% reserves without a borrower setter call or prior funding.
2. Applies the delinquency rate immediately while underfunded, with no remaining
   grace period. The configured penalty rate and its full-balance basis are unchanged.
3. Rejects deposits and borrowing. `maximumDeposit()` and `borrowableAssets()`
   return zero.
4. Skips `onQueueWithdrawal`, including its access and term restrictions.
   Market sanctions checks still apply.

The configured batch duration, pro-rata allocation and FIFO priority continue
during repayment. Reaching the date does not shorten an existing batch or make
unfunded claims collectible. See [withdrawals](./withdrawals.md).

Neither APR path can restore a lower reserve ratio. While the market is
underfunded, its funding check prevents APR updates; once fully funded,
automatic closure prevents them. Scheduled repayment does not reset the Grace
Tracker or change the configured grace used by the tracker-based default trigger.

The supplied hook templates also freeze maximum supply, minimum deposit,
fixed-term maturity changes, and new periodic APR-reduction proposals from an
enabled repayment date. These checks use the date directly and need no prior
market state update. Markets without repayment terms retain their existing
parameter-change rules.

## Funding and the inclusive deadline

Full funding means underlying assets cover `totalDebts()`. That getter combines
live scaled shares and retained withdrawal-payment fractions before rounding,
then adds paid but unclaimed withdrawals and accrued protocol fees. Plain
`totalSupply() + normalizedUnclaimedWithdrawals + accruedProtocolFees` omits
the retained fractions; see [the debt formula](./accounting.md#total-debt-and-withdrawal-fractions).

Live supply includes unpaid withdrawal shares. Lenders do not have to collect
every claim before the obligation is funded.

For early funding, use the [scheduled repayment quote](../integrations/lenses.md#scheduled-repayment-quote).
An extra checkpoint can change the rounded debt by one atomic unit. Even that
shortfall prevents automatic closure, so the full live supply keeps earning
interest. With a zero repayment period, missing the date also misses the
deadline. The quote leaves room for rounding without changing what lenders
are owed or how the market tests full funding.

Funding observed by a successful market state write at the exact deadline
counts, including a later transaction with the same block timestamp. An
unfunded deadline is recorded as default only at a later timestamp. A late
repayment can fund and close the market but cannot erase the missed deadline.

When no transaction occurs at a boundary, the market replays it on the next
update using the last asset balance checkpointed at or before it. A repayment
transfers assets before updating state; those newly arrived assets cannot
retroactively satisfy an earlier deadline. A direct token transfer is a
donation, not an explicit principal repayment. It must be followed by a market
state write by the deadline to count as observed funding then.

If the repayment date, deadline and batch expiry coincide, accounting handles
the date first, then the deadline, then expiry. Deadline failure is judged only
when the current timestamp is strictly later. This also makes a zero-period
market's deadline inclusive.

## Grace Tracker default

Every new v2.5 market uses its Grace Tracker, `state.timeDelinquent`, to trigger
default when it exceeds `delinquencyGracePeriod + 90 days`.

The tracker increases by one second per second of delinquency and decreases by
one second per healthy second, stopping at zero. Clearing a reserve shortfall
does not reset it. If delinquency resumes, the tracker grows from its remaining
value. Only actual healthy time restores the remaining allowance. For example,
a one-second cure followed by renewed delinquency postpones the original
cutoff by two seconds: one second without growth and one second of decay.

- Exact equality is not default. A cure at the threshold can start recovery;
  renewed delinquency must still exceed the threshold before default is recorded.
- Partial repayment that leaves a shortfall earns no recovery time.
- Neither a withdrawal request nor a nonzero `delinquencyFeeBips` is required.
- Scheduled repayment can charge penalty fees immediately, but the tracker
  still uses the configured Grace Period. Its separate repayment-deadline
  trigger can record an earlier default.
- A cure observed only after the tracker exceeded its threshold cannot erase
  that historical crossing. Accrual resolves it before applying current funding.

The first qualifying cutoff sets `defaultedAt` once. The timestamp identifies
the threshold boundary, even though recording requires a strictly later time.
There is no administrative setter, clearing function, or reason field. Later
recovery, repayment, authority changes, closure, or another trigger do not
replace that timestamp. The market stores no separate default countdown.

Off-chain predictions must use the decaying tracker rather than a consecutive
delinquency run. Older immutable markets retain their original terms and
default behavior.

## Automatic closure and collection

At or after the repayment date, full funding closes the market permanently.
If checkpointed assets were already sufficient at the date, closure is effective
then, even when the next transaction arrives later. During repayment, a fully
paid batch can release its final fraction at expiry and lower rounded debt by
one underlying atomic unit. If checkpointed assets cover the remaining debt,
the market closes at expiry. Funds first observed later can close the market at
the later update. Full funding before the date, or without repayment terms, does
not trigger automatic closure.

Closure sets APR to zero, keeps 100% reserves, stops accrual, clears the
delinquency timer and closes the current batch. Older unpaid batches remain
fully backed and can be allocated in bounded calls to
`repayAndProcessUnpaidWithdrawalBatches(0, maxBatches)`. Lenders can continue
queueing and collecting. Deposits and borrowing never resume.

Automatic closure does not call `onCloseMarket` or transfer surplus to the
borrower. The borrower separately recovers assets above all debts with
`rescueTokens(asset)`. A failed surplus transfer affects only that call.
See [market closure](./markets.md#closure) for the manual path and surplus rules.

A positive repayment reverts with `RepayToClosedMarket` if `isClosed()` is true
before the transfer. This includes a direct transfer that already covered the
shortfall during scheduled repayment and a closure found at an earlier boundary.
If the market still has a shortfall, a repayment can cover it and leave a surplus.
Use `updateState()` to commit a projected closure, or
`repayAndProcessUnpaidWithdrawalBatches(0, maxBatches)` to commit it and fund
older batches from existing assets.

Withdrawal execution never calls a hook in new v2.5 markets, with or without
repayment terms. Funding, batch accounting and sanctions escrow still govern
collection. The constructor rejects the execution-hook flag.

## Reads and events

`currentState()` and `isClosed()` project accrued state without writing it.
`previousState()`, stored APR/reserve getters and `defaultedAt()` report
committed values. A zero default marker is not proof that an unprocessed
deadline was met. A reverting transaction commits no transitions or events.

Factories emit `MarketRepaymentTerms` at deployment. Markets emit
`RepaymentDateReached` and `DefaultRecorded` when their updates commit the
respective transition. Effective timestamps can precede the emitting block.
Use the [event guide](../integrations/events.md#repayment-default-and-closure)
and [lens guide](../integrations/lenses.md#repayment-and-default) when indexing
or displaying lifecycle state.

## Tests

- [`RepaymentPrototype.t.sol`](../../test/integration/RepaymentPrototype.t.sol):
  creation limits, both market types and all supplied term policies.
- [`LifecycleScenarios.t.sol`](../../test/invariants/LifecycleScenarios.t.sol):
  inclusive deadlines, unobserved donations, boundary ordering and closure.
- [`PenaltyLifecycleScenarios.t.sol`](../../test/invariants/PenaltyLifecycleScenarios.t.sol):
  exact-cutoff cures, recovery, and resumed delinquency across all six market/hook combinations.
- [`GraceTrackerDefault.t.sol`](../../test/integration/GraceTrackerDefault.t.sol):
  repeated brief cures, same-timestamp relapse, recovery through grace and zero,
  zero penalty APR, no withdrawal requests, and scheduled-repayment interaction.
- [`RepaymentLifecycleInvariant.t.sol`](../../test/invariants/RepaymentLifecycleInvariant.t.sol)
  and [`PenaltyLifecycleInvariant.t.sol`](../../test/invariants/PenaltyLifecycleInvariant.t.sol):
  stateful checks against independent lifecycle models.
- [`MarketSurplus.t.sol`](../../test/market/MarketSurplus.t.sol): protected
  liabilities, failed borrower transfers and post-closure batch processing.
