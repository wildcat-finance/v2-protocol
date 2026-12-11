# Hooks

Hooks are external contracts bound to a market at deployment. An enabled
callback can inspect intermediate market state, reject an action, and, in a few
specific cases, constrain values before the market applies them.

The market uses ordinary external calls, not `delegatecall`. A hook cannot write
market storage or bypass market authorization. If it reverts, the entire market
action reverts.

Core interfaces:

- [`IHooks`](../../src/access/IHooks.sol): creation and ordinary callbacks
- [`HooksConfig`](../../src/types/HooksConfig.sol): hook address and enabled
  callback flags
- [`IHooksFactory`](../../src/IHooksFactory.sol): template, instance, and market
  provenance

The original templates share [`BaseHooks`](../../src/access/BaseHooks.sol) and
reuse their open, fixed, or periodic term policy. Each remains one deployed
contract with its existing public configuration. See
[Hook development](./hook-development.md) for source composition and overrides.

Callbacks carrying `MarketState` use its current fifteen-word tuple, including
`withdrawalRemainder`. Earlier fourteen-word inputs produce different selectors.
In v2.5.11 the last field of `DeployMarketInputs` is `annualInterestUnits`.
This changes both deployment selectors and the mandatory `onCreateMarket`
callback. Standard and revolving factories require hooks built for these units.
Select a hook implementation that matches the market's tuple; family names and
callback flags alone do not establish compatibility. See
[accounting tuple compatibility](./lenses.md#accounting-tuple-compatibility).

## Template, instance, and market

The hook lifecycle has three layers:

1. A **template** is approved stored creation code, its original artifact hash,
   and its name and fee configuration. Fitting artifacts use `STOP || initcode`;
   oversized artifacts use two storage contracts behind one primary address.
   The factory recovers and hashes the creation code before deploying it.
2. A **hooks instance** is a contract deployed from one template. It holds its
   own configuration and can serve several markets.
3. A **market binding** is the instance address and callback flags stored in the
   market's immutable `HooksConfig`.

A caller deploying an instance or market must resolve to a registered borrower
principal. The factory indexes instances under that principal.

During market creation, the factory:

1. resolves the caller's principal;
2. computes the future market address;
3. calls `onCreateMarket` before code exists at that address;
4. receives the final `HooksConfig`; and
5. deploys and registers the market.

The administered templates require the resolved principal to match their
administrator. `onCreateMarket` validates deployment parameters and initializes
market-specific hook state.

Disabling a template blocks new instances. It does not disable existing
instances or markets, and an existing instance can still be attached to a new
market. Template disabling is not a kill switch.

`addHooksTemplate` requires the original `initCodeHash`. That commitment is
checked at registration and before every instance deployment. It excludes
instance constructor arguments. See [stored creation code](https://github.com/wildcat-finance/v2-protocol/blob/bfe1412141f263ba6b056c60c3f4654a461598dd/docs/operations/deployment.md#stored-creation-code)
for preparation and verification of both storage contracts.

## Callback flags

Each template returns optional and required flags from `config()`:

- Required flags are always enabled.
- Optional flags are enabled when requested or required by the instance's
  market configuration.
- `onCreateMarket` returns the final flags stored by the market.

The hook address and enabled flags are immutable after market deployment. The
hook's own state and administration can still change if its implementation
allows it. Reusing an instance means sharing its state and authority domain
across markets.

Callback dispatch and credential requirements are separate. A positive minimum
forces deposit dispatch without requiring deposit credentials. Fixed/periodic
hooks require queue callbacks even when withdrawal access is optional, but
the market bypasses them from an enabled repayment date.
Use the template's stored access fields rather than inferring access from every
enabled bit. A feature must declare the callbacks it requires at construction.

## Callback surface

### Lender and token actions

- `deposit` and `depositUpTo` call `onDeposit` with the lender and scaled mint
  amount.
- `queueWithdrawal`, `queueWithdrawalScaled`, and `queueFullWithdrawal` call
  `onQueueWithdrawal` with the lender, batch expiry, and scaled amount until
  an enabled repayment date. After that date, queueing skips the hook.
- `executeWithdrawal` and `executeWithdrawals` have no hook callback. New v2.5
  markets reject `useOnExecuteWithdrawal` during construction. The historical
  callback remains in the shared interface and encoding library.
- `transfer` and `transferFrom` call `onTransfer` with the caller, sender,
  recipient, and scaled amount.

### Credit and lifecycle actions

- `borrow` calls `onBorrow` with the normalized amount.
- `repay` and `repayAndProcessUnpaidWithdrawalBatches` call `onRepay` when the
  repayment amount is nonzero.
- `closeMarket` calls `onCloseMarket`. If closure needs a final repayment, it
  calls `onRepay` first. Scheduled automatic closure calls neither closure nor
  synthetic repayment hooks; an actual repayment still runs its own callback.
- `nukeFromOrbit` calls `onNukeFromOrbit`, then queues the sanctioned lender's
  balance through `onQueueWithdrawal`. Term and withdrawal-window policy can
  therefore delay quarantine before an enabled repayment date. The nuke
  callback itself remains enabled according to the market's configuration.

### Parameter changes

- `setMaxTotalSupply` calls `onSetMaxTotalSupply` before applying the cap.
  All three supplied templates require this callback and reject changes from
  an enabled repayment date. Custom templates must enable the callback to
  enforce the same capacity freeze.
- `setAnnualInterestUnitsAndReserveRatioBips` calls
  `onSetAnnualInterestAndReserveRatioBips`. It retains the v2.5 callback
  selector. On v2.5.11 markets the APR input and output use 20 ppm per unit.
  The reserve ratio stays in basis points.
- `setProtocolFeeBips` calls `onSetProtocolFeeBips` before the factory-supplied
  fee takes effect.
- `executePendingAnnualInterestBipsReduction` uses a separate flag and calls
  the periodic hook directly. The hook returns the pending APR. The market only
  applies it if it is below the current APR.

The pending-reduction path comes from
[`IPeriodicTermAprReductionHooks`](../../src/market/WildcatMarketConfig.sol).
It is not an `IHooks.on*` callback.

## Built-in parameter constraints

`OpenTermHooks`, `FixedTermHooks`, and `PeriodicTermHooks` share these creation
bounds:

```text
annualInterestUnits         0 .. 50_000
delinquencyFeeBips          0 .. 10_000
withdrawalBatchDuration     0 .. 365 days
reserveRatioBips            0 .. 10_000
delinquencyGracePeriod      0 .. 90 days
repaymentPeriod             0 .. 90 days
```

`getParameterConstraints()` returns twelve static words, including
`maximumRepaymentPeriod` and `maximumRepaymentDateDelay`. Open and periodic
templates cap the date delay at 730 days. Fixed-term policy reports
`type(uint32).max` for that bound and separately requires repayment on or after
maturity. Core timestamp checks apply to every template. See
[repayment terms](../protocol/repayment-and-default.md#repayment-terms).

For ordinary APR updates, built-in hooks ignore the borrower-supplied reserve
ratio. They keep the current ratio unless the APR reduction policy below
replaces it.

The first APR reduction starts a two-week update period anchored to the
original APR and reserve ratio.

- A relative reduction of 25% or less keeps the original reserve ratio.
- A larger reduction uses:

```text
max(original reserve ratio, min(100%, 2 * relative APR reduction))
```

- Another reduction starts a fresh two-week period.
- A partial recovery below the original APR keeps the current expiry.
- Returning to or above the original APR cancels the period and restores the
  original reserve ratio.
- At or after expiry, a non-decreasing update expires the period and restores
  the original ratio. Another reduction starts a new period from the stored
  original values.

Fixed-term hooks reject reductions before maturity, then use this policy.
Periodic-term hooks use their proposal path for reductions and preserve the
current reserve ratio. Unchanged APRs and increases still use the shared path.

## Intermediate-state ordering

The market usually accrues interest and fees and processes expired withdrawal
state before it calls a hook. The `MarketState` passed to the hook is a snapshot
from before the primary action's own accounting changes.

Important boundaries:

- `onQueueWithdrawal` sees a new `pendingWithdrawalExpiry`, but not the new
  amount in the account, batch, or market totals.
- `onDeposit` can read `maximumDeposit()` before the market mints the new shares.
- Repayment assets arrive before `onRepay`. If they fully fund a market in
  scheduled repayment, `isClosed()` already returns true in the hook.
  Repayment accounting finishes after the hook returns.
- `onSetAnnualInterestAndReserveRatioBips` can replace its two proposed values.
  Ordinary callbacks can reject an action but cannot replace arguments.
- The periodic APR-reduction path returns one APR. The market keeps its current
  reserve ratio.

Callbacks are not a complete accounting feed. Partial withdrawal-batch payments
and scheduled automatic closure have no callback, and collection is hook-free.
A hook that needs exact pending or unpaid withdrawal state
must read the market and apply its accounting rules.

## `extraData`

Most hooked entrypoints accept an implicit raw calldata suffix. The suffix is
not part of the Solidity signature. Callers append bytes directly after the
canonical ABI calldata, with no extra offset, length, or padding word. The
market passes those bytes to the callback as `bytes extraData`.

Each hook decides how to decode it. Access-control hooks use `extraData` for
provider selection and credentials. Other templates may use another encoding.

Exceptions and edge cases:

- Withdrawal execution supplies no callback data because the market no longer
  dispatches an execution hook.
- `nukeFromOrbit` accepts a suffix.
- `executePendingAnnualInterestBipsReduction` has no `extraData`.
- Market creation uses the factory's explicit `hooksData` argument instead of a
  suffix.
- The factory-only `setProtocolFeeBips` callback has the same ABI, but the
  supported factory path sends no extra data.

## Integration boundaries

Hooks can reject enabled actions, keep external state, and coordinate several
markets. They cannot replace a transfer recipient, force a withdrawal, or
write market storage. Their authority is limited to enabled callbacks and any
mutable state their implementation exposes.

Indexers should identify instances through known factory events and retain the
template-to-instance-to-market relationship. A display name or `version()`
string is metadata, not implementation identity. See
[Events](./events.md) for ordering and provenance.

The lens classifies the exact original family strings and decodes each family's
`getHookedMarket` tuple. Periodic `templateVersion()` remains 2. Shared inherited
getters provide provider, constraint, and administrator data for all three
families. A completed hook-administrator transfer updates factory discovery;
it does not transfer the attached markets. New feature templates need explicit
decoder support for any new identity or public format.

See [market lenses](./lenses.md) for repayment-bound availability, periodic
proposal views, and factory-scoped creation-code commitments. New nested fields
require the ABI for the deployed lens, even when its input selectors match an
older lens.

See [role providers](./role-providers.md) for credentials, then
[access control](./access-control.md),
[fixed-term hooks](./fixed-term-hooks.md), and
[periodic-term hooks](./periodic-term-hooks.md) for template behavior.

## Tests

- [`HooksConfig.t.sol`](../../test/types/HooksConfig.t.sol): flag packing,
  optional and required merging, and callback encoding
- [`MarketConstraintHooks.t.sol`](../../test/access/MarketConstraintHooks.t.sol):
  creation bounds and APR/reserve-ratio transitions
- [`BaseHooks.t.sol`](../../test/access/BaseHooks.t.sol): shared initialization,
  action defaults, requested access, and forced dispatch
- [`HooksFactories.t.sol`](../../test/factories/HooksFactories.t.sol): templates,
  instances, identity resolution, market binding, and provenance
- [`WildcatMarket.t.sol`](../../test/market/WildcatMarket.t.sol): callback
  dispatch and action ordering
- [`ProductionMatrixScenarios.t.sol`](../../test/integration/ProductionMatrixScenarios.t.sol):
  real factory-to-lens reads, administrator discovery, wrappers, and composed
  operations across all three terms and both market implementations
