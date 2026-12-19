# Accounting and state updates

Wildcat markets use scaled balances so lender interest can accrue without
updating every account. [Scaling and rounding](./scaling-and-rounding.md) covers
the conversion rules.

## Total debt and withdrawal fractions

`totalSupply()` reports the normalized value of live scaled shares. It does
not include the fractions retained between withdrawal payments.

Each batch carries a `paymentRemainder` below `RAY`. The market's
`withdrawalRemainder` is the sum of retained batch fractions. They remain debt,
but no longer earn interest after the corresponding shares burn. Debt accounting
combines live shares and these fractions before rounding:

```text
lenderDebt = (scaledTotalSupply * scaleFactor + withdrawalRemainder + RAY / 2) / RAY
totalDebts = lenderDebt + normalizedUnclaimedWithdrawals + accruedProtocolFees
```

These formulas use integer division and `RAY = 1e27`. Use `totalDebts()` for
funding and surplus calculations; adding plain `totalSupply()` to funded claims
and fees omits the retained fractions. See
[withdrawal payments](./withdrawals.md#payment-and-execution) for accumulation
and final release.

## Collateral obligation

The market must hold enough underlying assets to cover:

- 100% of market tokens in the current withdrawal batch;
- 100% of market tokens in expired, unpaid batches;
- the configured reserve ratio for every other market token; and
- accrued protocol fees.

Tokens outside a withdrawal batch make up the market's _outstanding supply_.
Paid but unclaimed withdrawals remain fully reserved until execution. Neither
that balance nor accrued protocol fees earns lender interest. Retained payment
fractions are included with pending withdrawals before normalization.

`state.liquidityRequired()` is the sum of:

- normalized pending withdrawals;
- normalized unclaimed withdrawals;
- the reserve ratio applied to outstanding supply; and
- accrued protocol fees.

```solidity
uint256 normalizedPendingWithdrawals =
  state.normalizeWithRemainder(state.scaledPendingWithdrawals, state.withdrawalRemainder);
uint256 normalizedLenderDebt =
  state.normalizeWithRemainder(state.scaledTotalSupply, state.withdrawalRemainder);
uint256 normalizedOutstandingSupply = normalizedLenderDebt - normalizedPendingWithdrawals;

normalizedPendingWithdrawals
+ normalizedOutstandingSupply.bipMul(state.reserveRatioBips)
+ state.normalizedUnclaimedWithdrawals
+ state.accruedProtocolFees
```

Outstanding supply and pending withdrawals use the same rounding domain. Their
sum is exactly the carry-aware lender debt, not plain `state.totalSupply()`.
At a 100% reserve ratio, `liquidityRequired()` equals `totalDebts()`. See
[`MarketState.liquidityRequired`](../../src/libraries/MarketState.sol).

## Delinquency

A market is delinquent when its underlying balance is below
`state.liquidityRequired()`.

- While delinquent, `state.timeDelinquent` increases once per second.
- While healthy, it decreases toward zero.

The delinquency fee applies to time above `delinquencyGracePeriod`. The timer
decays instead of resetting. Once it passes the grace period, the borrower pays
the penalty while the timer rises and while the excess later decays.

At an enabled repayment date, underfunded intervals incur penalty immediately;
unused grace no longer delays the fee. Automatic default uses the same decaying
Grace Tracker and requires it to exceed the configured grace plus 90 days.
There is no separate clock that resets on a healthy write. See
[repayment and default](./repayment-and-default.md#grace-tracker-default).

Between market actions, the market uses the last recorded asset balance. It
finds the first second when accrued reserves and fees exceed that balance.
The delinquency timer starts there. The current balance determines coverage
at the time of a view or action. A direct transfer first counts toward
historical recovery when a market action records it. To start recovery in
the same block, use `repay()` or follow the transfer with `updateState()`.
A view can already show adequate cash while the timer still reflects the
previously recorded balance.

Views can project accrued state, but only a successful state write commits
accounting, default records and events.

## Interest and fees

Accrual uses two lender rates and one protocol-fee fraction:

- `annualInterestUnits` is the base annual rate paid to lenders;
- `delinquencyFeeBips` is added while the market is in penalized delinquency;
  and
- `protocolFeeBips` is the protocol's fraction of base interest, charged on top
  of lender interest.

During a penalty, the protocol earns its fee on the base-rate share of growth
on the entire lender balance, including earlier capitalized penalties. The
penalty-rate share of current growth is excluded. On a revolver the fixed
draw spread is also fully fee-bearing. The commitment rate determines the
base share of growth on supply.

Base interest and delinquency fees increase `scaleFactor`. Protocol fees are
calculated from base interest and added to `accruedProtocolFees`. They do not
increase the lender scale factor.

For each elapsed lifecycle interval, a v2.5.11 market passes its checkpoint,
recorded cash and rate terms to its deploying factory's pure `calculateMarketAccrual`
function. Views and writes use the same result. The market commits state and
emits events on a write. Accrual remains available after factory retirement.
[MarketAccrual](../../src/market/MarketAccrual.sol)

Each accrual interval rounds its protocol fee to the underlying asset's atomic
unit. Fractional remainders do not carry into the next update. More frequent
updates can therefore change the aggregate protocol fee through repeated
rounding. Fees enter required reserves, so near a reserve boundary a difference
of one underlying atom can also move the start of delinquency.

For a standard market, a borrower-entered APY `y` (10% = 0.10) encodes as
`floor(50_000 × ln(1 + y))` nominal rate units. Each unit is 20 ppm (0.2 bips).
A 10.00% quote encodes as 4,765 units, or 9.5300% nominal APR. The reference
index after `t` 365-day years is `openingIndex × exp(t × nominalUnits / 50_000)`.
The supported nominal range is 0 through 50,000 units (100%), with a maximum
standard performing APY of `exp(1) − 1` (about 171.82818%). The index rounds
down. Individual lender balances round to the underlying token's precision.

The decimal reference checks every rate interval after one idle year and after
an irregular series of updates over that year. The largest shortfall is
0.543651 bp, within the 1 bp quote budget, with zero index overshoot. Additional
checks sample intervals from one second through ten years. Long idle periods
remain subject to the scale factor's storage ceiling. See
[quote reference](../../test/reference/quoted_apy_16bit.py).

During a revolving interval, commitment and any active delinquency rate apply
to the growing supply. The utilization spread applies to the lesser of drawn
principal and current supply. Once supply exceeds drawn principal, the draw
continues to earn simple spread. The lender interest it generates enters the
supply. Accrual splits when reserves cross recorded cash, penalties start or
stop, or supply reaches drawn principal. Each piece uses the cubic approximation
to `(exp(x) − 1) / x` with argument halving for long intervals.

## State updates

State-changing market functions advance prior accounting before giving their
own economic effect to an elapsed interval. Repayment assets may be transferred
first so one transaction can also process withdrawals, but an unprocessed
expiry or repayment boundary uses the asset balance from the preceding
checkpoint. Interest and fees only advance when the timestamp changes.
Later calls in the same timestamp do not accrue the interval again.

Without an intervening expiry or repayment boundary, an update:

1. accrues base interest, delinquency fees, and protocol fees;
2. advances or decays the delinquency timer; and
3. applies available liquidity to the current withdrawal batch.

If the current batch expired between updates, the market accrues to expiry and
processes the batch. Accrual continues while the market stays open. At the current
timestamp, the market applies available liquidity to any remaining current batch.

The borrower does not pay interest on assets after they could have been reserved
for the expiring withdrawal.

Scheduled markets also split at the repayment date and inclusive deadline.
The same transition calculation serves views and state updates. Coincident
boundaries apply the date, then judge the deadline, then process batch expiry;
the default marker is not recorded at the cutoff timestamp itself. A scheduled
market can close at its repayment date or at a batch expiry during repayment
when checkpointed assets cover the debt at that boundary. Interest stops at
the effective closure timestamp.

The final write recalculates delinquency from the updated liquidity requirement
and current underlying balance. See
[`WildcatMarketBase._getUpdatedState`](../../src/market/WildcatMarketBase.sol)
and [Withdrawals](./withdrawals.md).
