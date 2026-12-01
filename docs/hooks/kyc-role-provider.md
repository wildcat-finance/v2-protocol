# KYCRoleProvider

Keepers write lender flags to a shared registry. Each policy provider checks those flags
and returns a credential only when the calling hooks have an unreclaimed market slot.
Wallet addresses, flags, expiries, and events are public. Keep identity records and other
PII offchain. The audit scope pins the feature source and the Sepolia deployment. [V2 audit scope](../releases/kyc-role-provider-v2-audit-scope.md)

## Architecture

```mermaid
flowchart LR
  Keeper["Offchain keeper"] -->|"replaceBank / updateBank / syncFlags"| Registry["KYCRegistry"]
  Lender["Lender"] -->|"register()"| Registry
  RegistryAdmin["Registry administrator"] -->|"appoint keepers"| Registry
  FactoryAdmin["Factory administrator"] -->|"deploy policies, set allowances, allowlist factories"| Factory["KYCRoleProviderFactory"]
  Borrower["Borrower / hooks"] -->|"authorizeHooks() or hooks.createRoleProvider()"| Factory
  Factory -->|"verify hooks and market count"| HooksFactory["Wildcat HooksFactory"]
  Hooks["Market hooks instance"] -->|"getCredential(lender)"| Provider["KYCRoleProvider"]
  Provider -->|"isHooksAuthorized(msg.sender)"| Factory
  Provider -->|"meetsBank / meetsPolicies"| Registry
```

The three contracts have fixed code and use no proxies. The registry makes no external
calls. Keepers reconcile upstream KYC data offchain, so a factory redeployment can reuse
the same registry. The registry uses the same storage and checks on each chain.

- The registry stores lender flags and optional expiries. [KYCRegistry](../../src/providers/KYCRegistry.sol)
- The factory deploys policies, allowlists Wildcat hooks factories, and tracks borrower
  allowances and slots reserved on each hooks instance. [KYCRoleProviderFactory](../../src/providers/KYCRoleProviderFactory.sol)
- Each ownerless provider enforces one immutable `BankPolicy[]`. Its `IRoleProvider`
  entrypoints are read-only. [KYCRoleProvider](../../src/providers/KYCRoleProvider.sol)

## `KYCRegistry`

A lender's flags are grouped into 256-bit banks. A set bit means present. A new
wallet has zero flags, so it can't meet a policy that requires even one bit.

### Roles and keeper trust model

The registry administrator appoints and removes keepers, can prune empty wallets,
and hands off control in two steps. The administrator needs a keeper grant to write
flags. [ManagedRoleProvider](../../src/providers/ManagedRoleProvider.sol) · [IManagedRoleProvider](../../src/access/IManagedRoleProvider.sol)

A keeper can write flags and expiries for any wallet and choose the `sourceId` on each
bank-update event. Revoking a compromised keeper with `setKeeper(keeper, false)` stops
new writes. There is no global pause or automatic rollback. A trusted keeper has to
correct any bad data already written.

### Storage, banks, and sparse expiry

- The registry keeps lenders in an OpenZeppelin `EnumerableSet.AddressSet`. Use
  `isRegistered`, `getRegisteredLendersCount`, or the half-open page
  `getRegisteredLenders(start, end)`.
- `_flags[account][bank]` holds a `uint256` word. A `uint16` bank ID gives each wallet
  65,536 banks of 256 flags each.
- `_expiring[account][bank]` marks the set bits that carry a timestamp. `_expiries`
  stores each inclusive `uint40` timestamp under `(uint256(bank) << 8) | uint256(bit)`
  for that wallet. A bit with no expiry, such as a Soma flag with no timestamp,
  needs no expiry write.
- `(_expiring[account][bank] & ~_flags[account][bank]) == 0`. Setting a nonzero expiry
  on an unset bit reverts with `BitNotSet`. Clearing a flag drops its marker.
  `getBitExpiry` then returns zero, even if its old timestamp is still in storage.
  A later grant can't pick up that timestamp.
- `_nonZeroBankCount[account]` lets the registry check whether the wallet can be
  pruned without scanning all its banks.

### Registration and keeper writes

A lender can call `register()` with zero flags. The first keeper write of any nonzero
bank also registers the wallet, so the lender can skip a separate transaction. Both
paths emit `LenderRegistered`. A keeper or the administrator can prune empty wallets
with `pruneUnverifiedLenders(accounts)`. One wallet with a set flag reverts the whole
batch with `LenderHasFlags`.

`replaceBank` and `replaceBanks` overwrite each bank as one 256-bit word. Writing zero
to an empty bank doesn't register the wallet. A bit that stays set keeps its expiry.
When a bit clears, an indexer must drop its expiry on `BankUpdated`. There is no
separate `BitExpiryUpdated` for that change.

`updateBank` and `updateBanks` apply `(prev | setMask) & ~clearMask`. Overlapping
masks revert with `OverlappingMasks`. `setBitExpiry` and `setBitExpiries` set an
inclusive timestamp or clear it with zero. In `syncFlags(replacements, updates, expiries)`,
replacements run first, then masked updates, then expiries. All three steps are atomic.

`hasBit` checks whether a bit is set. `hasActiveBit` also checks
`block.timestamp <= expiresAt` when the bit has an expiry. `meetsBank` requires
`(flags & requiredMask) == requiredMask` and `(flags & forbiddenMask) == 0`.
It uses `LibBit.ffs` to walk only the bits in `_expiring & requiredMask`. A forbidden
bit blocks until a keeper clears it. One call to `meetsPolicies` checks every bank.

## Canonical Wildcat bit-spec (`KYCFlags`)

Wildcat assigns the flag numbers. The registry and the policy contracts work with the
masks supplied to them. [KYCFlags](../../src/providers/KYCFlags.sol)

### Bank `0`: Core compliance flags (all active-high)

| Bits | Band | Assigned bits |
| --- | --- | --- |
| `0..31` | Hard-stop restrictions (`MaskAllRestrictions = type(uint32).max`) | `0`: `BLACKLISTED`, `1`: `LOCKED`, `2`: `PAUSED`, `3`: `UNKNOWN_RESTRICTION`, `4..31`: reserved |
| `32..63` | Verification and investor tiers | `32`: `VERIFIED`, `33`: `RETAIL`, `34`: `ACCREDITED`, `35`: `INSTITUTIONAL`, `36..63`: reserved |
| `64..127` | Macro jurisdictions and regions | `64`: `COUNTRY_US`, `65`: `COUNTRY_NON_US`, `66..127`: reserved |
| `128..159` | Source provenance | `128`: `SOURCE_SOMA`, `129`: `SOURCE_WILDCAT`, `130..159`: reserved |
| `160..255` | Reserved extension | 96 spare bits |

### Bank `1` and beyond

Bank `1` (`BankCountries`) reserves one bit per ISO 3166-1 country or territory.
The assignments fit in a 256-bit word. Set the country-to-bit table in `KYCFlags`
before deploying the first country policy. A deployed policy's masks are immutable.
Policies that don't use bank 1 never read it.

Banks `2..65535` are available for other jurisdictions, vendor-specific attestations,
and custom flags. Adding a bank doesn't require redeploying the registry.

### Forward-compatible restrictions and provenance

Wildcat's official policies include `MaskAllRestrictions` (`0xFFFFFFFF`) in the
bank 0 forbidden mask. A restriction assigned to any reserved bit in `4..31` then
applies to existing policies using that mask. The administrator needs to include it
when publishing a policy. The factory accepts custom masks.

Bank 0 combines flags from all sources. `MaskSourceSoma` and `MaskSourceWildcat`
record which sources contributed data about the wallet. Neither records who attested
to an individual tier. A policy that needs one vendor to attest to a specific tier
can require the tier in a dedicated vendor bank (`2+`). Existing policies using the
combined bank can accept a new source without a borrower migration.

### Example canonical policies

| Policy | Bank `0` `requiredMask` | Bank `0` `forbiddenMask` |
| --- | --- | --- |
| Non-US (Reg S) | `MaskVerified \| MaskCountryNonUS` | `MaskAllRestrictions \| MaskCountryUS` |
| US Accredited (Reg D) | `MaskVerified \| MaskAccredited \| MaskCountryUS` | `MaskAllRestrictions` |
| US Institutional | `MaskVerified \| MaskInstitutional \| MaskCountryUS` | `MaskAllRestrictions` |

## Soma `SomaGuard` integration spec

The keeper mapping uses `SomaGuard` v1.0.0 on Ethereum mainnet at
`0x5fa5fE11DfEe13fb2a3E9c64D53d679bA1EDcF20`. The guard has fixed code.
`ISOMA` at `0x0f3dc00189dbcd1d0c574e48031270cae04c4adf` holds the guard reference.

`SomaGuard.privileges(account)` returns a packed `bytes32`. A zero stored word reads
as `DEFAULT_PRIVILEGES = uint256(2**64 - 1)` (`0x0000...0000_ffff_ffff_ffff_ffff`).
Soma manages expiry by changing bits onchain. Neither the contract nor the API supplies
an issuance or expiry timestamp to copy into the registry.

The mapping below uses `GET https://whitelist.soma.finance/privileges` and
`GET https://whitelist.soma.finance/decode/{hex}`. The keeper checks the schema before syncing.

| Soma bit | Soma polarity | Soma key | Wildcat Bank `0` mapping |
| ---: | --- | --- | --- |
| `0` | Active-low (`0` = restricted) | `blacklisted` | `BitBlacklisted` (`0`) |
| `1` | Active-low (`0` = restricted) | `locked` | `BitLocked` (`1`) |
| `2` | Active-low (`0` = restricted) | `paused` | `BitPaused` (`2`) |
| `3..63` | Active-low (reserved, default `1`) | *(unassigned)* | Any cleared bit -> `BitUnknownRestriction` (`3`) |
| `64` | Active-high (`1` = granted) | `trade` | `BitRetail` (`33`) |
| `65` | Active-high (`1` = granted) | `accredited` | `BitAccredited` (`34`) |
| `66` | Active-high (`1` = granted) | `corporate` | `BitInstitutional` (`35`) |
| `80` | Active-high (`1` = granted) | `countryUS` | `BitCountryUS` (`64`) |
| `81` | Active-high (`1` = granted) | `countryNonUS` | `BitCountryNonUS` (`65`) |
| `124` | Active-high | `placeholder1` | Ignored |
| `125` | Active-high | `placeholder2` | Ignored |
| `126` | Active-high | `lockpartition` | Ignored (Soma partitioned-token transfer lock) |
| `255` | Active-high (`system: true`) | `systempaused` | System-wide pause. Alert ops if this bit appears on a lender wallet. |

### Deriving `BitVerified` and `BitSourceSoma` from Soma

Soma has no standalone `verified` bit. Derive the two Wildcat flags independently.

- Set `BitSourceSoma` (128) when `SomaGuard.privileges(wallet) != DEFAULT_PRIVILEGES`.
  A restriction alone is enough to mark the source.
- Set `BitVerified` (32) only when at least one tier (`trade | accredited | corporate`)
  and exactly one jurisdiction (`countryUS ^ countryNonUS`) are set. A default wallet,
  a wallet with restrictions alone, and a wallet with both country bits set all fail
  that test. A missing tier or jurisdiction also fails.

### Keeper arbitration and multi-chain sync

The offchain keeper translates Soma data for each chain's registry. These are the
keeper's rules on Ethereum, Plasma, Ink, or any other chain using the registry.

1. Before each sync, check `GET /privileges` against the expected `index` and `negation`
   for every mapped key. If the schema changes, pause new grants, keep sending
   restrictions, and alert ops.
2. On each sweep, poll `SomaGuard.paused()` and watch `Paused` and `Unpaused` on
   `SomaGuard` and `ISOMA`. `batchFetch()` still returns the wallet's word during a
   global pause, and `batchUpdate` can still add restrictions. Keep syncing restrictions
   and removals, pause new positive grants, and alert ops. Existing lenders keep their
   other flags unless ops freezes them. Resume normal sync after the pause ends.
   Alert ops if bit 255 appears on a lender wallet.
3. Subscribe to `SomaGuard.BatchUpdate` and `SomaGuard.BatchUpdateSingle`. Reconcile
   registered lenders with `SomaGuard.batchFetch(accounts)` and watch `ISOMA.SOMAUpgraded`
   for a replacement guard.
4. If `uint64(uint256(raw)) != type(uint64).max`, map cleared bits 0, 1, and 2 to
   `BLACKLISTED`, `LOCKED`, and `PAUSED` respectively. A cleared bit in `3..63` sets
   `UNKNOWN_RESTRICTION`. A locked or paused wallet can still have permission bits set.
5. Merge grants from active sources with OR. Apply restrictions from every source
   and set the corresponding `SOURCE_*` flags. If active sources disagree on
   `COUNTRY_US` and `COUNTRY_NON_US`, clear `BitVerified` and alert ops. Use `syncFlags`
   when a bit's supporting sources change. Set `expiresAt = 0` if any active source
   grants the bit without expiry. Otherwise use the latest supporting expiry.
   `replaceBank` alone keeps the previous expiry on bits that stay set.
6. Reconcile billable Soma wallets offchain. Compare `KYCRegistry.getRegisteredLenders`
   with `SomaGuard.batchFetch` and `MaskSourceSoma` to identify registered wallets
   carrying Soma data.

## `KYCRoleProvider` and policy design

Each provider is immutable, ownerless, and read-only (`isPullProvider == true`).
It stores the first bank's ID and masks and `_hasExtraPolicies` as immutables.
For a single bank, `meetsPolicy(account)` calls `registry.meetsBank` with no storage
reads on the provider. For multiple banks, it reconstructs `policies()` from those
immutables and `_extraPolicies`, then checks them in one call to `registry.meetsPolicies`.

Anyone can call `meetsPolicy` to check the lender. `getCredential(account)` and
`validateCredential(account, data)` also check `factory.isHooksAuthorized(msg.sender)`.
Both return zero for an unauthorized caller or an ineligible lender. On success they
return `block.timestamp.toUint32()`. A timestamp above `type(uint32).max` reverts.
The `data` payload doesn't affect the result.

`BaseAccessControls` accepts the first matching pull provider. To admit US accredited
lenders or non-US lenders, attach both policies to the same hooks. The second policy
uses no extra slot.

## `KYCRoleProviderFactory` and entitlements

### Entitlement boundary and billing

The factory tracks borrower market slots for Wildcat's official policies. Billing uses
that record offchain. `KYCRegistry` and `meetsPolicy` are public reads, and indexers
can read the `BankUpdated` events. A custom `IRoleProvider` can query the registry
directly outside Wildcat's UI, SDK, and subgraph. Any restriction on that use in a
borrower agreement is enforced offchain.

`usedSlots[borrower]` counts unreclaimed market reservations across that borrower's
hooks. Detaching the last KYC provider from an open market leaves the slot charged.
Closing the market makes it eligible for reclamation.

### Policy catalog and allowances

- Only the factory administrator can call `deployRoleProvider(name, policies)`.
  The provider requires a nonempty list in strictly increasing bank order. Each
  bank must test at least one bit, its masks must be disjoint, and at least one
  bank must require a bit. The factory deploys with CREATE2 and deduplicates by
  `keccak256(abi.encode(policies))`. A different name doesn't create a new policy.
- `setProviderAttachmentEnabled(provider, false)` lets clients filter the catalog
  and blocks new attachments through `createRoleProvider`. Authorized hooks can
  still use an attached policy or call `hooks.addRoleProvider` directly.
- Lowering `borrowerAllowance` below `usedSlots[borrower]` stops net new reservations.
  Hooks with unreclaimed slots can still get credentials.
- `setHooksFactory(hooksFactory, false)` blocks first authorizations and later ceiling
  increases (`delta > 0`) for that factory. It leaves existing slots active.

### Hooks authorization, rotation, and closed-market reclamation

The factory records who pays for a hooks instance and how much of its ceiling has
already been reclaimed.

```solidity
struct HooksAuthorization {
  address hooksFactory;
  address borrower;            // account charged for these slots
  uint32 approvedMarketCount;  // number of markets the hooks can cover
  uint32 reclaimedMarketCount; // closed markets already counted
}
```

**Fresh credentials.** `isHooksAuthorized(hooksInstance)` is true while
`approvedMarketCount > reclaimedMarketCount`. An allowance cut or an extra market
on shared hooks leaves existing slots active. Reclaiming the last slot stops new
credentials. The record still appears in `getBorrowerAuthorizedHooks`. Reserve another
slot to resume issuance. The hooks' TTL controls any cached credentials. After closure,
known lenders can still queue and collect their shares. A gated transfer to a new
recipient who needs a fresh credential still requires an active slot.

**Shared hooks.** `getHooksOverage(hooksInstance)` reports the number of deployed
markets above the recorded ceiling, including after all slots are reclaimed. It returns
zero for hooks with no record or within their ceiling. `HooksFactory.deployMarket`
doesn't call the KYC factory. The frontend should default to separate hooks for each
KYC market, or check allowance before deploying onto shared hooks. Ops can reconcile
shared hooks with market deployment events and `getHooksOverage`.

**Attaching a policy.** `hooks.createRoleProvider(kycFactory, ttl, abi.encode(KYCRoleProviderAttachInputs))`
authorizes the calling hooks and returns an existing policy for `BaseAccessControls`
to attach in the same transaction. Adding a second policy at the same ceiling consumes
zero slots, even at the borrower's allowance limit. The ceiling must still cover the
deployed markets. If there are more markets than slots, raise the ceiling before
attaching through the factory.

When `slotReclamationEnabled` is true, pass closed-market indices in
`closedMarketsToReclaim` with an authorization or ceiling increase. Closures on the
calling hooks offset the requested slots. A first authorization checks `borrowerAllowance`
even if every requested slot is offset. On an increase, the factory checks allowance
only if the increase adds slots after counting those closures. That lets a borrower
reconcile a shared hook after an allowance cut. A positive ceiling increase still
requires an allowlisted hooks factory.

Inline claims skip markets already reclaimed, so someone reclaiming first can't
break the attachment. A standalone duplicate claim reverts with `MarketAlreadyReclaimed`.
On first authorization or a ceiling increase, `HooksAuthorized` precedes the inline
`ClosedMarketSlotReclaimed` events. Attaching at the same ceiling can process claims
without emitting a new authorization event for the attachment.

**Unused reservations.** `reduceUnusedSlots(hooksInstance, newApprovedMarketCount)`
returns unused slots to the borrower. The ceiling can't fall below the deployed market
count. Reducing it to zero on empty hooks deletes the record.

**Closed markets.** Anyone can call `reclaimClosedMarket(hooksInstance, marketIndex)`
or `reclaimClosedMarkets(claims)` while reclamation is enabled. It starts enabled and
the factory administrator can turn it off. The index must be below both the approved
count and the deployed count. The factory gets the market address from the hooks
factory and marks `closedMarketReclaimed[market]` before calling `market.updateState()`.
That commits a v2.5 scheduled closure. If `market.isClosed()` is still false, the
transaction reverts, including the mark.

A successful claim increments `reclaimedMarketCount`. Within the approved ceiling,
it also decreases `usedSlots[auth.borrower]` by one and leaves `approvedMarketCount`
alone. Above the ceiling, the next uncovered market takes the slot. The factory raises
`approvedMarketCount` by one, leaves `usedSlots` unchanged, and emits `HooksAuthorized`
before `ClosedMarketSlotReclaimed`.

**Hooks-admin rotation.** If `hooks.borrower()` changes, the new hooks borrower or
the factory administrator can call `migrateHooksBorrower(hooksInstance)`. The factory
checks the new borrower's allowance, credits the old borrower, and charges the new one
for `approvedMarketCount - reclaimedMarketCount`. Reclaimed slots stay in the record.

### Borrower flows

| Situation | Calls in order | Slot effect |
| --- | --- | --- |
| Attach the first policy to an existing market | `hooks.createRoleProvider(kycFactory, ttl, inputs)` | Closed markets on the same hooks can offset the requested slots. Pass their indices in `closedMarketsToReclaim`. |
| Attach a second policy, such as Reg D alongside Reg S | `hooks.addRoleProvider(provider2, ttl)` or `hooks.createRoleProvider(...)` | Uses no extra slot at the same ceiling. |
| Deploy the market and hooks together | 1. `deployMarketAndHooks` with `existingProviders: [provider]`<br/>2. `kycFactory.authorizeHooks(hooksFactory, hooks, 1)` | The hooks factory registers the instance after its constructor runs. The provider returns zero until the second transaction. |
| Reserve before deploying a market | 1. `deployHooksInstance`<br/>2. `hooks.createRoleProvider(...)` with `targetApprovedMarketCount = 1`<br/>3. `deployMarket` | The second call checks allowance. If it succeeds, the provider can issue credentials from market creation. |
| Add a market to authorized shared hooks | 1. `kycFactory.authorizeHooks(hooksFactory, hooks, current + 1)`<br/>2. `deployMarket` | Raising the ceiling first keeps `getHooksOverage == 0`. Deploying first leaves live slots active, and `getHooksOverage` reports the excess. |
| Move slots after a v2.5 hooks-admin transfer | `kycFactory.migrateHooksBorrower(hooks)` | The new hooks administrator or factory administrator can move the remaining slots so the new borrower can reserve more. |

## Hook compatibility and TTL

`BaseAccessControls` caches a lender's approval on each hooks instance through
`credentialTimestamp + ttl`. With a positive TTL, a cached lender can still deposit
after a flag clears or expires, or after the hooks lose their last slot. Default the
frontend to `TTL = 0` for KYC policies. V2.0/v2.1 hooks can still reuse a zero-TTL
approval at the same block timestamp (`block.timestamp <= lastApprovalTimestamp`).
V2.5 hooks ask the pull provider again, even at the same timestamp.

A known lender can still receive market tokens, queue withdrawals, and claim under
that market's rules after losing KYC eligibility. The market checks sanctions separately
through `WildcatSanctionsSentinel`. The policy provider has no administrator who can
revoke hooks credentials.

| Surface | v2.0 / v2.1 | v2.5 |
| --- | --- | --- |
| `IRoleProvider` | The hooks instance calls the provider. | Same caller and interface. |
| `HooksFactory` | `isHooksInstance`, `getMarketsForHooksInstanceCount`, `getMarketsForHooksInstance(hooks, start, end)` | Same getters. |
| `IHooks.borrower()` | Immutable hooks borrower. | Alias for `administrator`. After rotation, use `migrateHooksBorrower` to change the account charged for slots. |
| `IWildcatMarket.updateState()` and `isClosed()` | Reclamation updates the market before checking closure. | Same calls. The update commits any projected scheduled closure. |

## Canonical build and verification

Use Foundry `v1.8.3` and Solc `0.8.25` for both builds. The v2.0/v2.1 feature
uses the `ir` profile with 50,000 optimizer runs. The Sepolia v2.5.10 release
uses its own `deploy` profile with one optimizer run. Both target Cancun and
compile via IR. The unoptimized `default` profile is for local tests.

Build the v2.0/v2.1 artifacts from the audit checkout.

```sh
FOUNDRY_PROFILE=ir forge build --sizes \
  src/providers/KYCRegistry.sol \
  src/providers/KYCRoleProvider.sol \
  src/providers/KYCRoleProviderFactory.sol
```

| Contract | v2.0/v2.1 feature runtime (`ir`) | Sepolia v2.5.10 runtime (`deploy`) |
| --- | ---: | ---: |
| `KYCRegistry` | 8,609 B | 5,736 B |
| `KYCRoleProvider` | 2,989 B | 2,037 B |
| `KYCRoleProviderFactory` | 23,492 B | 14,630 B |

Run the five KYC suites in each feature-branch profile.

```sh
FOUNDRY_PROFILE=default forge test --match-path 'test/providers/*.t.sol' --summary
FOUNDRY_PROFILE=ir forge test --match-path 'test/providers/*.t.sol' --summary
```

### Test both builds against v2.5

From the audit checkout, create a disposable worktree at the source commit
recorded for Sepolia. Supply the feature artifacts built above and the three
test fixtures. The release checkout supplies its own contracts and libraries.

```sh
V25_CHECKOUT="$(mktemp -d)/v2-protocol"
git fetch --no-tags origin release/v2.5.10
git worktree add --detach "$V25_CHECKOUT" 02955b151f19f2b6487b90e720f81cabd6e8adca
git -C "$V25_CHECKOUT" submodule update --init --recursive

cp test/providers/KYCMarketLifecycle.sol test/providers/KYCRoleProviderHooks.t.sol \
  compat/v2.5/test/providers/KYCRoleProviderMarketsV25.t.sol "$V25_CHECKOUT/test/providers/"
for contract in KYCRegistry KYCRoleProvider KYCRoleProviderFactory; do
  mkdir -p "$V25_CHECKOUT/ir-out/$contract.sol"
  cp "ir-out/$contract.sol/$contract.json" "$V25_CHECKOUT/ir-out/$contract.sol/"
done
```

Build the release artifacts and run the same eight checks against each set.
The fixtures verify the runtime bytecode and the constructor's immutable
values, then exercise standard and revolving markets, including scheduled
closure.

```sh
cd "$V25_CHECKOUT"
FOUNDRY_PROFILE=deploy forge build src/providers/KYCRegistry.sol \
  src/providers/KYCRoleProvider.sol src/providers/KYCRoleProviderFactory.sol
FOUNDRY_PROFILE=default forge build src test/mocks
for artifacts in ir-out deploy-out; do
  KYC_V25_TEST_REGISTRY_ARTIFACT="$artifacts/KYCRegistry.sol/KYCRegistry.json" \
  KYC_V25_TEST_FACTORY_ARTIFACT="$artifacts/KYCRoleProviderFactory.sol/KYCRoleProviderFactory.json" \
  KYC_V25_TEST_PROVIDER_ARTIFACT="$artifacts/KYCRoleProvider.sol/KYCRoleProvider.json" \
    FOUNDRY_PROFILE=default forge test --match-contract '^KYCRoleProvider(Hooks|MarketsV25)Test$' --summary
done
```
