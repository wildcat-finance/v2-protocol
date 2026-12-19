# Markets

Markets track lender ownership in scaled shares and report rebasing balances
in underlying-asset units. See [scaling and rounding](./scaling-and-rounding.md)
for the conversion rules.

## Market configuration

Markets are configured with the following values:

- `asset`: the market's underlying asset
- `name`: borrower-provided prefix plus the asset name
- `symbol`: borrower-provided prefix plus the asset symbol
- `borrower`: the operational address that can borrow and change market
  parameters. In supported v2.5 markets, it is always equal to
  `borrowerPrincipal`.
- `borrowerPrincipal`: the registered legal principal for the market and its
  lender-facing sanctions namespace. Separate storage supports the account-aware
  identity model planned for v2.6.
- `borrowerIdentityRegistry`: resolves and validates borrower transfer targets.
  v2.5 supports direct registered principals. Account resolution exists in
  source but is not supported until v2.6.
- `feeRecipient`: the immutable recipient of protocol fees. A market with a zero
  recipient cannot adopt a positive protocol fee later.
- `sentinel`: the contract that reads the KYC registry's sanctions flag and
  applies principal-specific overrides
- `maxTotalSupply`: the cap on normalized market-token supply. It limits new
  deposits, not withdrawals.
- `protocolFeeBips`: the protocol's fraction of base lender interest, charged
  on top. The revolving market's base includes its commitment fee; delinquency
  fees are excluded.
- `annualInterestUnits`: the borrower-set base interest rate paid to lenders
- `delinquencyFeeBips`: the additional lender rate charged after the delinquency
  grace period, or immediately during underfunded scheduled repayment
- `withdrawalBatchDuration`: the length of a withdrawal cycle
- `reserveRatioBips`: the share of outstanding debt the borrower must keep in
  liquid reserves
- `delinquencyGracePeriod`: how long a market may remain delinquent before the
  penalty rate begins
- `repaymentDate`: the optional, immutable start of full repayment; zero disables it
- `repaymentPeriod`: seconds from that date through the inclusive repayment deadline;
  zero is valid with an enabled date
- `archController`: the registry for factories, controllers, and markets
- `sphereXEngine`: the SphereX transaction-checking engine
- `hooks`: the market's hook policy and hook instance address

## Market types

v2.5 has two market implementations sharing the behavior described here:

### Standard

`WildcatMarket` accrues `annualInterestUnits` on the full supply.

### Revolving

`WildcatMarketRevolving` supports revolving credit facilities. Lenders earn:

```text
commitmentFeeUnits
+ annualInterestUnits * min(drawnAmount, totalSupply) / totalSupply
```

Both coefficients use 20 ppm per unit over a 365-day year. The commitment fee
is fixed at deployment and applies to the full supply. APR applies to the
drawn portion.

Borrows and explicit repayments reconcile `drawnAmount` against outstanding
debt. A raw underlying transfer is a donation. It adds liquidity but does not
repay drawn principal. Later borrows cannot count donated or previously
over-repaid liquidity as a new draw.

A revolving market accrues no interest while it is closed or empty.

Collateral obligations, delinquency, withdrawals, and closure work the same in
both implementations.

v2.5 uses explicit rounding directions for every scaled and normalized
conversion. See [Rounding](./scaling-and-rounding.md#rounding).

## Token transfers and sanctions

The v2.5.12 sentinel reads the [shared KYC registry](../operations/kyc-v2.md)
on its chain. `isSanctioned(account)` calls `hasBit(account, 0, 160)`. Hydra
mirrors RedStone's sanctions status into that bit. An unset bit reads clear.
A set bit stays effective until a keeper clears it, even if it has an expiry.
The [deployed KYC policies](../integrations/kyc-role-provider.md#deployed-policies)
forbid bits 0–31. Bit 160 alone leaves credential eligibility unchanged.

Borrowing and borrower handover check the raw flag for the operational
borrower and principal. Lender checks and escrow release use
`isSanctioned(principal, account)`, which applies that principal's override.

Market-token transfers check the sender and recipient against the sanctions
sentinel in the current borrower principal's namespace. As of v2.5.7,
`transferFrom` also checks the caller, including callers with an existing finite
or unlimited approval. A rejected transfer preserves balances and allowance.
The principal's sanctions overrides still apply. Registered
[protected integrations](../integrations/nuke-protection.md) are exempt from
lender sanctions checks on this market; ordinary lenders remain subject to them.

## Closure

`closeMarket()`:

1. accrues the market through the closure timestamp;
2. settles the remaining debt from or to the borrower;
3. sets APR to zero and the reserve ratio to 100%;
4. clears the delinquency timer; and
5. marks the market closed.

Interest and delinquency fees stop at closure.

Manual closure also pays the current batch and walks every unpaid withdrawal batch.
Markets with long unpaid queues should process them incrementally before
closure; see [Withdrawals](./withdrawals.md#closing-a-market).

Markets with repayment terms close automatically once their repayment date has
been reached and their assets fully cover `totalDebts()`. Automatic closure
pays the current batch; older unpaid batches can finish in bounded calls to
`repayAndProcessUnpaidWithdrawalBatches(0, count)`.

If a direct transfer fully funds a market in repayment, `closeMarket()` reverts
with `MarketAlreadyClosed` even while `previousState().isClosed` is false.
Anyone can record the closure with `updateState()`. The update must succeed
by the repayment deadline for the transfer to count as timely funding.

Automatic closure retains surplus assets in the market. After closure, the
operational borrower can call `rescueTokens(asset)` to collect only
`totalAssets() - totalDebts()`, including later donations. This preserves live
shares, unpaid batches and their retained payment fractions, paid unclaimed
withdrawals, and protocol fees. A token that rejects payment to the borrower can
prevent that recovery call from succeeding, but it cannot block lender actions
through automatic closure.
Unrelated tokens remain recoverable by the borrower, and the market token
itself cannot be rescued.

Automatic closure bypasses the closure hook. Manual closure retains its hook
checks and surplus transfer. A permanent `defaultedAt` marker is independent
of either closure path. See [repayment and default](./repayment-and-default.md)
for dated funding, Grace Tracker default and the distinction between stored
and accrued lifecycle state.

## Borrower identity and transfer

v2.5 stores the operational borrower separately from the registered principal.
Supported factories and deployments keep `borrower == borrowerPrincipal` at
origination and after a transfer.

The source also contains an account-aware path. It lets a recognized contract
account operate a market for a separately recorded principal. That path is
planned for v2.6 and is not supported in v2.5.

Only the operational borrower can call borrower-only market functions. A
Borrower Account can enforce its own delegate policy before calling the market;
the market does not need its own delegate system.

Borrower changes use a two-step flow:

1. The current borrower requests or cancels a transfer.
2. Only the pending target can accept it.

Both steps resolve the target through the borrower identity registry and apply
current registration and raw sanctions checks. Acceptance changes borrower
identity. It does not change market accounting or lifecycle state.

The canonical ERC-4626 wrapper follows the market's live borrower and principal.
Hooks and role providers do not transfer implicitly because they may be shared
across markets and have separate authority domains.

See [borrower identity and transfers](./borrower-identity.md) for the full state
model, transfer cases, events, and integration requirements.

## Related mechanics

- [Accounting and state updates](./accounting.md): collateral obligations,
  interest, fees, delinquency, and state transitions.
- [Withdrawals](./withdrawals.md): batch ownership, payment priority, and
  execution.
