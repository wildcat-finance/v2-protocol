# Periodic-term hooks

[`PeriodicTermHooks`](../../src/access/PeriodicTermHooks.sol) adds recurring
withdrawal windows and advance notice for APR reductions. It uses the
credential and lender policy described in [Access control](./access-control.md).

[`PeriodicTermPolicy`](../../src/access/PeriodicTermPolicy.sol) owns the reusable
schedule and proposal implementation. The concrete template supplies its flags,
family/revision metadata, and public configuration getters. See
[Hook development](./hook-development.md) for additional policies.

## Withdrawal schedule

### Configuration

Market creation supplies three required ABI words and up to two optional words:

```text
uint32 firstWithdrawalWindowStart
uint32 periodDuration
uint32 withdrawalWindowDuration
uint96 minimumDeposit       // optional; defaults to zero
bool transfersDisabled      // optional; defaults to false
```

`firstWithdrawalWindowStart` anchors the schedule. It can be in the past. A
future start cannot be more than `MaximumInitialWithdrawalWindowDelay` after
market creation.

Current bounds:

| Parameter                             |     Value |
| ------------------------------------- | --------: |
| `MinimumPeriodDuration`               |  24 hours |
| `MaximumPeriodDuration`               |  365 days |
| `MinimumWithdrawalWindowDuration`     |   8 hours |
| `MaximumInitialWithdrawalWindowDelay` |  365 days |

The window must be shorter than the period. At both minimums, the first
window opens at the configured start time and repeats every 24 hours.
Each period has eight hours open for queueing and sixteen hours closed.

These limits belong to the compiled template. The original v2.5.12 template
used on Sepolia has a six-minute minimum period and a one-minute minimum
window. Read the duration getters on the hooks instance for its bounds.

### Queueing and execution

Before scheduled repayment, an open market is inside a withdrawal window when:

```text
timestamp >= anchor && (timestamp - anchor) % periodDuration < windowDuration
```

The start is inclusive; the end is exclusive. `queueWithdrawal`,
`queueWithdrawalScaled`, and `queueFullWithdrawal` revert with
`WithdrawOutsideWindow` at every other time.

The schedule only gates queueing:

- Existing batches keep the market's immutable `withdrawalBatchDuration`.
- Withdrawal execution is not window-gated.
- Manual closure removes the queueing restriction and cancels any pending
  APR-reduction proposal.

From an enabled repayment date, the market bypasses the queue hook and
`isWithdrawalWindowOpen` returns true. Batch duration is unchanged while the
market remains open. Automatic funded closure also releases the current batch.
Neither a default marker nor delinquency alone changes the schedule. See
[repayment and default](../protocol/repayment-and-default.md).

### Sanctioned accounts

`nukeFromOrbit` sends a sanctioned account's balance through the ordinary
queueing path. On an open periodic market, it reverts outside a withdrawal
window before an enabled repayment date. It can succeed when a window opens,
after that date, or after closure, subject to the remaining sanctions and nuke
checks.

This is the current policy. `nukeFromOrbit` is not an administrative bypass of
the term schedule.

## APR reductions

The hooks administrator can propose a reduction. The market's stored APR stays
unchanged until execution.

1. **Propose:** The market must be open, and the call must happen outside a
   withdrawal window. The proposed APR must be in range and below the current
   APR. The hook stores the next scheduled window as the lender response window.
   A new proposal replaces the old one.
2. **Respond:** Lenders can queue withdrawals during that response window while
   the old APR remains active.
3. **Execute:** Execution opens when the response window ends and closes when
   the next window begins. The applied APR must match the exact proposal. It
   must still be below the current APR, and `scaledPendingWithdrawals` must be
   zero.

With `AprReductionProposalValidityPeriods == 1`, execution is available during:

```text
[responseWindowEnd, responseWindowStart + periodDuration)
```

Either of these paths can execute:

- anyone calls `executePendingAnnualInterestBipsReduction`; or
- the borrower calls `setAnnualInterestUnitsAndReserveRatioBips` with the exact
  proposed APR.

Both paths keep the current reserve ratio. The borrower path ignores any new
reserve-ratio value supplied with the reduction.

Both routes run `_checkAprChange` against the effective APR and reserve ratio.
The dedicated route provides empty callback data and cannot change reserves.
`_checkPeriodicProposal` can add a proposal restriction, but execution rechecks
applicable constraints against current state. Creation and closure remain
separate from these APR-update checks; see
[APR strategy and validation](./hook-development.md#apr-strategy-and-effective-value-validation).

Other proposal transitions:

- An APR increase cancels a pending reduction and needs no proposal.
- Setting the APR to its current value does not cancel a proposal.
- Manual closure cancels a proposal. Automatic closure bypasses `onCloseMarket`:
  the proposal queries return empty results from the market's effective closed
  state, without writing a cancellation or emitting hook-closure events.
- Expiry blocks execution but does not clear storage. The expired proposal
  remains readable until another transition clears or replaces it.

During scheduled repayment, market funding checks prevent an APR change while
underfunded, and automatic closure prevents it when funded. The hook proposal
does not override those market rules.

### Lender-facing state

A pending proposal adds no deposit or transfer restriction. Ordinary access,
minimum-deposit, transfer, and capacity rules still apply. A lender entering
after the proposal gets no separate response window.

Interfaces should show:

- current APR;
- proposed APR; and
- stored response-window bounds.

After the response window ends, an executable proposed APR should be treated as
the effective entry rate even though the stored market APR changes only on
execution.

`pendingAprChanges(market)` keeps the first template revision's two-value ABI.
`getPendingAprChange(market)` also returns the response-window bounds.
`templateVersion()` returns `2`; `version()` remains `'PeriodicTermHooks'` for
integration compatibility.

`getHookedMarket` and `getHookedMarkets` include effective scheduled closure by
reading the market. The hook's stored schedule alone cannot establish whether
automatic closure has occurred.

## Other market policy

`minimumDeposit` is stored as `uint96`. The existing
`setMinimumDeposit(address,uint128)` input is checked before downcasting.

A positive initial minimum enables the deposit callback. A market created with
a zero minimum and no deposit callback cannot add a positive minimum later. The
hook compares the minimum and tendered amount after flooring both to scaled
units. Independent nonzero-mint, supply-cap, balance, and allowance checks still
apply.

Withdrawal access requires deposit access and either transfer access or
disabled transfers. See [Access control](./access-control.md) for credentials,
known-lender state, deposit blocks, and transfer policy.

## Tests

- [`PeriodicTermHooks.t.sol`](../../test/access/PeriodicTermHooks.t.sol): schedule
  boundaries, configuration, proposal transitions, and hook policy
- [`ProductionMatrixScenarios.t.sol`](../../test/integration/ProductionMatrixScenarios.t.sol):
  standard and revolving market deployments using this template
