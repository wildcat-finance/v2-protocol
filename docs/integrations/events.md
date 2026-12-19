# Events

v2.5 changes several factory, market, access-control, and authority event ABIs.
Historical v2.0 and v2.1 deployments keep their original ABI families.

Choose an ABI from the emitting address and its deployment generation. Do not
infer it from a package version, template name, or apparent contract shape.

This is a curated integration reference. It covers events whose signature,
emitter, or order matters when reconstructing v2.5 state. It is not a complete
catalogue. Generate the full catalogue from the final release ABIs and pin it to
the release source commit.

## Log identity and ordering

Always retain the emitting address. Apply logs in this order:

1. Block number.
2. Transaction index.
3. Log index.

A matching signature from an unknown emitter proves nothing about its contract
family or deployment generation.

A reverted transaction leaves no durable logs. Successful market creation runs
in this order:

1. The hook may emit initialization events before the market exists.
2. The factory deploys the market.
3. The ArchController registers it and emits
   `WildcatArchController.MarketAdded`.
4. The factory writes its associations and emits the market deployment bundle.

Optional wrapper creation is a separate permissionless call. It can happen
after the market has been funded. The market emits `NukeProtectionRegistered`,
followed by the market factory's `NukeProtectionRequested`, the market's
`WrapperRegistered`, and the wrapper factory's `WrapperDeployed`.

`MarketAdded` proves registration. It does not contain enough data to initialize
a market entity. Upsert the address, then finish initialization from the later
factory events in the same transaction.

## Hook instance creation

The factory emits these events after deploying and indexing a hook instance:

```solidity
event HooksInstanceDeployed(
  address indexed hooksInstance,
  address indexed hooksTemplate,
  address indexed administrator,
  address deployer,
  string name,
  string version
);
event HooksInstanceRoleProviders(
  address indexed hooksInstance,
  bool metadataAvailable,
  RoleProvider[] pullProviders,
  RoleProvider[] pushProviders
);
```

The fields have distinct meanings:

- `administrator` is the registered principal resolved by the factory.
- `deployer` is the immediate factory caller.
- `hooksTemplate` identifies the implementation. Its display name and version
  string do not.

Constructor-time `RoleProviderAdded` events may come before factory discovery.
`HooksInstanceRoleProviders` supplies the initial provider snapshot.

If `metadataAvailable` is false, empty arrays mean the metadata is unknown.
They do not prove the provider set is empty.

Optional metadata reads are bounded and cannot block an otherwise valid
deployment:

- Names and versions must fit within 4,096 bytes.
- Each provider array is limited to 256 entries.
- Provider arrays are read with a one-million-gas static call.
- Failed optional reads leave the metadata unavailable.

See [`IHooksFactory.sol`](../../src/IHooksFactory.sol) for the event ABI and
bounded metadata readers.

## Market creation

For new v2.5.11 factories, `annualInterestUnits` and `commitmentFeeUnits` are
nominal annual rates in units of 20 ppm. The two deployment events encode these
fields as `uint16`, giving each a distinct topic from its whole-bip predecessor.
Indexers following both generations should subscribe to both sets of topics.

Standard market creation ends with this factory event bundle:

```solidity
event MarketDeployed(
  address indexed hooksTemplate,
  address indexed hooksInstance,
  address indexed market,
  address borrower,
  address borrowerPrincipal,
  address borrowerIdentityRegistry,
  string name,
  string symbol,
  address asset,
  HooksConfig requestedHooks,
  HooksConfig hooks
);
event MarketDeploymentConfig(
  address indexed market,
  uint256 maxTotalSupply,
  uint16 annualInterestUnits,
  uint256 delinquencyFeeBips,
  uint256 withdrawalBatchDuration,
  uint256 reserveRatioBips,
  uint256 delinquencyGracePeriod,
  address feeRecipient,
  uint256 protocolFeeBips,
  address originationFeeAsset,
  uint256 originationFeeAmount
);
event MarketHooksData(address indexed market, bytes hooksData);
```

Revolving factories additionally emit:

```solidity
event RevolvingMarketDeployed(
  address indexed market,
  uint16 commitmentFeeUnits
);
```

Both factories finish the bundle with:

```solidity
event MarketRepaymentTerms(
  address indexed market,
  uint256 repaymentDate,
  uint256 repaymentPeriod
);
```

The standard order is `MarketDeployed`, `MarketDeploymentConfig`,
`MarketHooksData`, then `MarketRepaymentTerms`. Revolving inserts
`RevolvingMarketDeployed` immediately before `MarketRepaymentTerms`.

The events split the initial state:

- `MarketDeployed` records deployment identity and the installed hook
  configuration.
- `MarketDeploymentConfig` records the initial economic configuration.
- `MarketHooksData` records the opaque payload accepted by `onCreateMarket`.
- `RevolvingMarketDeployed` identifies the revolving market family and records
  its initial commitment fee.
- `MarketRepaymentTerms` records the immutable date and period, including
  `(0, 0)` for a market without scheduled repayment. It does not mark closure.

Decode `hooksData` only against the exact approved hook template revision.

**`OpenTermHooks`**

```solidity
(uint128 minimumDeposit, bool transfersDisabled)
```

Both words are optional.

**`FixedTermHooks`**

```solidity
(
  uint32 fixedTermEndTime,
  uint128 minimumDeposit,
  bool transfersDisabled,
  bool allowClosureBeforeTerm,
  bool allowTermReduction
)
```

Only the first word is required.

**`PeriodicTermHooks`**

```solidity
(
  uint32 firstWithdrawalWindowStart,
  uint32 periodDuration,
  uint32 withdrawalWindowDuration,
  uint96 minimumDeposit,
  bool transfersDisabled
)
```

The first three words are required.

These hooks use word-based manual readers:

- Missing optional words read as zero.
- Booleans use the low bit of their word.
- `abi.decode` may reject payloads the hook accepts.

Preserve both hook configurations. `requestedHooks` is the borrower-selected
address and flags passed to `onCreateMarket`. `hooks` is the final address and
callback set installed on the market.

Also preserve the factory's `borrowerIdentityRegistry`. Do not infer it from
the current borrower or principal.

See [`HooksFactory.sol`](../../src/HooksFactory.sol) and
[`HooksFactoryRevolving.sol`](../../src/HooksFactoryRevolving.sol) for the
ordering and payload emitters.

## Authority and access history

Use these event families for authority and hook state:

- Template admission and fees: `HooksTemplateAdded`, `HooksTemplateDisabled`,
  and `HooksTemplateFeesUpdated`.
- Template artifact identity: `HooksTemplateInitCodeHashRecorded`, emitted with
  admission. It records the indexed template address and its immutable
  `initCodeHash`, also readable through `getHooksTemplateInitCodeHash(address)`.
  The hash covers original creation code before instance constructor arguments.
- Hook administration: the hook's request, cancellation, and completion events,
  followed by `HooksInstanceAdministratorTransferred` from the factory.
- Built-in hook state: `MinimumDepositUpdated`, `FixedTermUpdated`,
  `PeriodicTermUpdated`, and `PeriodicTermClosed`.
- APR and reserve overrides: the three `AnnualInterestUnitsReduction*` events and
  four `TemporaryExcessReserveRatio*` events.

These state events belong to the current OpenTerm, FixedTerm, and PeriodicTerm
template families.

Shared events may now be declared in `BaseHooks` or a term policy. They are
still emitted by the concrete hooks instance. Declaration ownership does not
change their topics, indexed fields, payloads, or factory provenance. Solidity
source references may need the declaring owner; indexers should continue to
use the concrete implementation ABI and emitter.

Market borrower transfer uses these integration-critical events:

```solidity
event BorrowerTransferRequested(
  address indexed borrower,
  address indexed previousPendingBorrower,
  address indexed pendingBorrower,
  address borrowerPrincipal,
  address previousPendingBorrowerPrincipal,
  address pendingBorrowerPrincipal
);
event BorrowerTransferCancelled(
  address indexed borrower,
  address indexed cancelledPendingBorrower,
  address borrowerPrincipal,
  address cancelledPendingBorrowerPrincipal
);
event BorrowerTransferred(
  address indexed previousBorrower,
  address indexed newBorrower,
  address previousBorrowerPrincipal,
  address indexed newBorrowerPrincipal
);
```

A pending borrower has no market authority. Keep the operational borrower and
legal principal in separate fields. See
[`borrower-identity.md`](../protocol/borrower-identity.md) for the state machine.
Borrower-account factory and principal-transfer events exist in source for
forward compatibility. No account factory is part of the current v2.5 release
surface.

Hook access state is reconstructed from three related families:

- `RoleProviderAdded`, `RoleProviderUpdated`, and `RoleProviderRemoved` own
  attachment, TTL, and pull/push indexes.
- `AccountAccessGranted` and `AccountAccessRevoked` own stored credentials.
- `AccountBlockedFromDeposits`, `AccountUnblockedFromDeposits`, and
  `AccountMadeFirstDeposit` own hook-local lender state.

On v2.5 hooks, `RoleProviderRemoved` voids grants cached from that attachment
without emitting a revocation per lender. After re-attachment, count only
`AccountAccessGranted` logs that follow the new `RoleProviderAdded` in log
order. `RoleProviderUpdated` keeps the attachment. Apply the current TTL,
credential timestamp, and hook-local block when deriving access.

For v2.5, only `AccessListRoleProviderFactory` is part of the supported
provider-factory surface:

```solidity
event AccessListRoleProviderDeployed(
  address indexed provider,
  address indexed administrator,
  address indexed deployer,
  bytes32 salt,
  address[] initialMembers
);
event MemberAdded(address indexed administrator, address indexed account);
event MemberRemoved(address indexed administrator, address indexed account);
```

The deployment event is the initial membership snapshot. Later membership
events supersede it in log order.

Classify a provider only when the event and its known factory emitter both
match. A provider without trusted factory provenance is still valid protocol
input. Its type is unknown.

Other provider factories exist in source, but are not scheduled or supported in
the current v2.5 release surface. They are intentionally omitted here. Their
source status belongs in [`role-providers.md`](./role-providers.md).

## Market accounting and configuration

The relevant market state families are:

- `Deposit`, `Borrow`, and `DebtRepaid` record asset and debt movement.
- `MaxTotalSupplyUpdated`, `ProtocolFeeBipsUpdated`, and
  `AnnualInterestUnitsAndReserveRatioBipsUpdated` record mutable configuration with
  previous and new values.
- `InterestAndFeesAccrued` and `StateUpdated` record accrual and its persisted
  scale factor and delinquency state.
- `FeesCollected` and `MarketClosed` record fee withdrawal and closure.
- `DrawnAmountUpdated` records revolving drawn-principal changes.

APR and reserve ratio form one transition because a hook may transform both.
Closing sets APR to zero and the reserve ratio to 10,000, then emits
`MarketClosed`.

These events have separate jobs:

- `InterestAndFeesAccrued` records time-based accrual.
- `StateUpdated` records the persisted scale factor and delinquency flag.
- `FeesCollected` records asset transfer from the market.

`Borrow` records proceeds. Revolving markets separately emit
`DrawnAmountUpdated` when drawn principal changes. The two are deliberately
independent:

- A borrow after over-repayment may transfer assets without increasing drawn
  principal.
- An interest-only repayment may emit `DebtRepaid` without reducing drawn
  principal.

See [`IMarketEventsAndErrors.sol`](../../src/interfaces/IMarketEventsAndErrors.sol)
and [`IWildcatMarketRevolving.sol`](../../src/interfaces/IWildcatMarketRevolving.sol).

## Repayment, default, and closure

Markets emit these lifecycle events:

```solidity
event RepaymentDateReached(uint256 effectiveTimestamp);
event DefaultRecorded(uint256 effectiveTimestamp);
event MarketClosed(address indexed borrower, uint256 timestamp);
```

`RepaymentDateReached` records activation of the scheduled 100% reserve
requirement and repayment restrictions. It is emitted on a successful state
update, not autonomously at the date, and not for a market already closed
before the date. Do not require a borrower reserve-update event to detect it.

`DefaultRecorded` records the permanent `defaultedAt` cutoff once. It has no
reason field and does not mean the market closed. Neither a repayment-date
event nor a default event replaces the existing withdrawal-batch events.

`MarketClosed` serves both manual and automatic closure. For automatic closure,
its timestamp can be the repayment date or a batch expiry during repayment if
checkpointed assets covered all debts at that boundary. Preserve event timestamps
separately from the emitting block time, and continue applying logs in their
original order. A reverting action records no event, even if its state calculation
reached a boundary.

Scheduled automatic closure does not call the hook. In particular, periodic
hook closure/cancellation events need not accompany the market's event;
periodic public views use the core market's effective closure state.

Surplus recovered through `rescueTokens(asset)` produces the underlying
token's transfer to the operational borrower. It has no dedicated market
recovery event and is not a `Borrow` operation. See
[repayment and default](../protocol/repayment-and-default.md) for the state rules.

## Wrappers, withdrawals, and sanctions

Canonical v2.5 wrapper creation emits:

1. `NukeProtectionRegistered(account)` from the market.
2. `NukeProtectionRequested(market, account, featureFactory)` from the market factory.
3. `WrapperRegistered` from the market.
4. `WrapperDeployed` from the wrapper factory.

The market factory separately emits
`NukeProtectionFactoryApproval(featureFactory, approved)` when eligibility for
future registrations changes. Removal of approval never removes existing
market protection. These events also support other approved feature factories;
see [nuke protection](./nuke-protection.md).

Standard ERC-20 and ERC-4626 `Transfer`, `Approval`, `Deposit`, and `Withdraw`
events remain part of the wrapper ABI. See
[`erc-4626-wrapper.md`](./erc-4626-wrapper.md).

The market withdrawal family includes:

- `WithdrawalBatchCreated` and `WithdrawalQueued`.
- `WithdrawalBatchPayment` and `WithdrawalBatchExpired`.
- `WithdrawalBatchClosed` and `WithdrawalExecuted`.

`queueWithdrawalScaled` uses this existing family. It adds no event or indexer
state.

Carry accounting adds no remainder event. Existing payment logs still report
whole assets reserved and scaled shares burned; they do not expose each batch's
retained fraction or the market-wide sum. An indexer calculating debts or
reserves must reproduce the carry and release rules or read the matching market
getters. Plain supply plus funded claims and fees is no longer sufficient. See
[accounting](../protocol/accounting.md#total-debt-and-withdrawal-fractions).

Withdrawal and wrapper quarantine may also emit:

- `SanctionedAccountAssetsQueuedForWithdrawal`.
- `SanctionedAccountWithdrawalSentToEscrow`.
- `SanctionedAccountSharesSentToEscrow`.
- `NewSanctionsEscrow` and `EscrowReleased`.

Retain the emitter. Market-token escrow, underlying-asset escrow, and
wrapper-share escrow hold different assets and represent different transitions.

## Indexer rules

1. Resolve the ABI family from known deployment provenance and retain the
   emitter on every record.
2. Initialize hooks and markets from their factory bundles, then apply later
   component events in log order.
3. Decode hook deployment data only for an exact known template revision;
   preserve unknown payloads unchanged.
4. Classify providers only from trusted factory provenance; keep arbitrary
   attached providers visible as unknown.
5. Keep operational borrower separate from legal principal, and revolving
   borrow proceeds separate from drawn principal.
6. Keep repayment terms, committed default and closure as separate state;
   retain effective lifecycle timestamps as well as transaction provenance.
