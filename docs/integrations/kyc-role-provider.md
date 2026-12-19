# KYCRoleProvider

Bitmask-backed lender registry, immutable policy providers, and onchain borrower
market-slot entitlements for Wildcat hooks. Wallet addresses, flags, expiries,
and events are public onchain; keep identity records and other PII offchain.

## Shared deployments

Reuse the [existing registries, factories and policy providers](../operations/kyc-v2.md)
on Ethereum, Plasma, Sepolia and Plasma testnet. Resolve the provider by
policy hash on the target chain and check
[hooks factory approval](../operations/kyc-v2.md#hooks-factory-approvals) before
authorizing v2.5 hooks.

The [v2.5.10 Sepolia ceremony](../operations/sepolia-v2.5.10.md) used an earlier
registry and factory. That factory predates the
[zero-supply check](https://github.com/wildcat-finance/v2-protocol/pull/248).

## Architecture

```mermaid
flowchart LR
  Keeper["Hydra\n(SomaGuard + RedStone)"] -->|"syncFlags"| Registry["KYCRegistry\n(lenders + 256-bit banks)"]
  Lender["Lender"] -->|"optional register()"| Registry
  RegistryAdmin["Registry administrator"] -->|"manage keepers"| Registry
  FactoryAdmin["Factory administrator"] -->|"deploy policies,\nset allowances,\nallowlist HooksFactories"| Factory["KYCRoleProviderFactory\n(policies + entitlements)"]
  Borrower["Borrower / Hooks"] -->|"authorizeHooks() or\nhooks.createRoleProvider()"| Factory
  Factory -->|"verifies hooks &\nmarket count"| HooksFactory["Wildcat HooksFactory\n(v2.0 / v2.1 / v2.5 / ...)"]
  Hooks["Market Hooks Instance"] -->|"getCredential(lender)\nmsg.sender == hooks"| Provider["KYCRoleProvider\n(immutable policy)"]
  Provider -->|"isHooksAuthorized(hooks)"| Factory
  Provider -->|"meetsBank / meetsPolicies"| Registry
```

Three immutable contracts. No proxies, no oracles, and no runtime calls out to
upstream KYC contracts:

1. [`KYCRegistry`](../../src/providers/KYCRegistry.sol): singleton lender
   registry and paged 256-bit flag cache. Makes no external calls, so it
   survives future factory redeploys and works identically across Ethereum,
   Plasma, Ink, and future chains.
2. [`KYCRoleProviderFactory`](../../src/providers/KYCRoleProviderFactory.sol):
   singleton managing canonical policies, allowlisted `HooksFactory` contracts,
   borrower market allowances, and hooks authorization.
3. [`KYCRoleProvider`](../../src/providers/KYCRoleProvider.sol): immutable,
   ownerless, `view`-only `IRoleProvider` enforcing one `BankPolicy[]` policy.

Bit constants for Wildcat's canonical schema live in
[`KYCFlags`](../../src/providers/KYCFlags.sol). The three core contracts stay
schema-agnostic.

## `KYCRegistry`

Stores Wildcat-enrolled wallets and their active-high 256-bit flag banks. Every
bit is active-high (`1` = present, `0` = absent), so zero-initialized storage
fails closed on any policy that requires at least one bit.

### Roles and keeper trust model

- **`administrator`:** two-step handoff via
  [`ManagedRoleProvider`](../../src/providers/ManagedRoleProvider.sol)
  ([`IManagedRoleProvider`](../../src/access/IManagedRoleProvider.sol)). Manages
  `isKeeper` and can prune empty wallets.
- **`keeper`:** trusted hot key that can write flag banks and per-bit expiries
  for any wallet and tag `sourceId` on events. There's no automatic rollback or
  global pause. If a keeper key is compromised, the administrator revokes it
  with `setKeeper(keeper, false)` and a backup keeper clears invalid flags.

### Storage, banks, and sparse expiry

- Registered lenders live in an OpenZeppelin `EnumerableSet.AddressSet`, read
  via `isRegistered`, `getRegisteredLendersCount`, and half-open `[start, end)`
  `getRegisteredLenders(start, end)`.
- Flags live in `mapping(address => mapping(uint16 bank => uint256))`, giving
  65,536 banks x 256 bits (~16.7M flags) under one uniform storage model.
- Optional per-bit expiries are sparse:
  - `mapping(address => mapping(uint16 bank => uint256))` `_expiring` marks
    which bits on a bank carry an `expiresAt` (`0` for non-expiring sources
    like Soma, so no expiry `SSTORE`s run).
  - `mapping(address => mapping(uint256 bitId => uint40))` `_expiries` stores
    inclusive expiry timestamps keyed by `(uint256(bank) << 8) | uint256(bit)`.
  - Invariant: `(_expiring[account][bank] & ~_flags[account][bank]) == 0`.
    Setting a nonzero `expiresAt` requires the bit to be set (`BitNotSet`
    otherwise). Clearing bits via `replaceBank` or `updateBank` masks
    `_expiring &= newFlags`, and `getBitExpiry` returns `0` whenever the
    `_expiring` bit is `0`, so stale expiries can't revive if a bit is later
    re-granted without expiry.
- `_nonZeroBankCount[account]` tracks how many banks hold nonzero flags for O(1)
  pruning checks across all 65,536 banks.

### Registration and keeper writes

- **Registration:** lenders can opt in permissionlessly via `register()` (zero
  flags, emits `LenderRegistered`). Keepers auto-register a wallet when writing
  any nonzero bank so lenders coming through the Wildcat frontend pay no
  registration gas. Keepers or the administrator can drop empty wallets with
  `pruneUnverifiedLenders(accounts)`, which reverts `LenderHasFlags` if
  `_nonZeroBankCount[account] != 0`.
- **Whole-bank replacement:** `replaceBank` / `replaceBanks` overwrites one
  256-bit bank in a single `SSTORE` (atomic across all 256 bits; good for full
  wallet snapshots). Writing `0` to an already-zero bank won't auto-register an
  unregistered wallet. `replaceBank` keeps existing expiries on bits that stay
  set; clearing a bit drops its expiry silently (emitting `BankUpdated` without
  a separate `BitExpiryUpdated`, which indexers must mirror).
- **Masked bit updates:** `updateBank` / `updateBanks` computes
  `(prev | setMask) & ~clearMask`, reverting `OverlappingMasks` if `setMask`
  and `clearMask` share any bit.
- **Expiries and atomic sync:** `setBitExpiry` / `setBitExpiries` sets or
  clears per-bit `expiresAt` (`0` clears expiry). Use
  `syncFlags(replacements, updates, expiries)` to apply flag changes and
  expiries atomically in one transaction (`replacements`, then `updates`, then
  `expiries`).
- **Presence vs. active evaluation:**
  - `hasBit(account, bank, bit)` checks `_flags` only, ignoring expiry.
  - `hasActiveBit(account, bank, bit)` checks `_flags` and, if set in
    `_expiring`, requires `block.timestamp <= expiresAt`.
  - `meetsBank(account, bank, requiredMask, forbiddenMask)` verifies
    `(flags & requiredMask) == requiredMask` and `(flags & forbiddenMask) == 0`
    in two bitwise checks. Only if `requiredMask != 0` and
    `(_expiring & requiredMask) != 0` does it scan the set expiring required
    bits with `LibBit.ffs` and check `block.timestamp <= expiresAt`. Forbidden
    bits never check `_expiries`, so restrictions stay fail-closed until cleared
    by a keeper.
  - `meetsPolicies(account, policies)` runs `_meetsBank` across multiple banks
    in one `staticcall`.

## Canonical Wildcat bit-spec (`KYCFlags`)

`KYCRegistry` enforces no schema onchain; Wildcat's canonical bit assignments
live in [`KYCFlags.sol`](../../src/providers/KYCFlags.sol):

### Bank `0`: Core compliance flags (all active-high)

| Bits | Band | Assigned bits |
| --- | --- | --- |
| `0..31` | Hard-stop restrictions (`MaskAllRestrictions = type(uint32).max`) | `0`: `BLACKLISTED`, `1`: `LOCKED`, `2`: `PAUSED`, `3`: `UNKNOWN_RESTRICTION`, `4..31`: reserved |
| `32..63` | Verification and investor tiers | `32`: `VERIFIED`, `33`: `RETAIL`, `34`: `ACCREDITED`, `35`: `INSTITUTIONAL`, `36..63`: reserved |
| `64..127` | Macro jurisdictions and regions | `64`: `COUNTRY_US`, `65`: `COUNTRY_NON_US`, `66..127`: reserved |
| `128..159` | Source provenance | `128`: `SOURCE_SOMA`, `129`: `SOURCE_WILDCAT`, `130..159`: reserved |
| `160` | Protocol sanctions | `BitSanctioned` (`MaskSanctioned`) |
| `161..255` | Reserved extension | 95 spare bits |

### Bank `1` and beyond

- **Bank `1` (`BankCountries`):** individual ISO-3166-1 country/territory bits
  (all ~249 fit in one 256-bit word; policies that don't filter specific
  countries pay zero `SLOAD`s on Bank 1). Because deployed `KYCRoleProvider`
  masks are immutable, the exact country-to-bit assignment table must be locked
  in `KYCFlags` before the first Bank 1 policy deploys.
- **Banks `2..65535`:** reserved for future regulatory regimes, vendor-isolated
  banks, or arbitrary non-standard flags without touching any deployed contract.

### Forward-compatible restrictions and provenance

- **Reserving bits `0..31` for restrictions:** official policies deployed by
  Wildcat include `MaskAllRestrictions` (`0xFFFFFFFF` in bits `0..31`) in
  `forbiddenMask`. New restrictions in `4..31` block wallets under existing
  policies that use this mask. The factory accepts custom masks, so check
  `forbiddenMask` when publishing official policies.
- **Protocol sanctions:** bit `160` falls outside `MaskAllRestrictions`.
  A wallet can pass the deployed policies below and still be sanctioned.
- **Event sources:** `BankUpdated.sourceId` labels one write. Keepers use
  `1` for Wildcat, `2` for Soma and `3` for RedStone. The registry emits the
  supplied ID without validating it. Bank 0 bit `3` remains `BitUnknownRestriction`.
- **Canonical flags and `SOURCE_*` provenance:** Bank 0 holds merged canonical
  flags so adding Wildcat's own KYC or another vendor later works on existing
  markets with zero borrower migration. `MaskSourceSoma` / `MaskSourceWildcat`
  in Bank 0 are wallet-level provenance tags recording which vendors contributed
  data to the wallet, not per-bit attestation locks. If a borrower ever needs
  strict single-vendor attestation for specific tiers once multiple sources
  exist, isolate that vendor's flags in a dedicated bank (`2+`).

### Deployed policies

The five policies in the [deployment snapshot](../operations/kyc-v2.md#policy-providers)
each use bank 0 with `forbiddenMask = MaskAllRestrictions` (`4294967295`).

| Policy | Required flags | `requiredMask` |
| --- | --- | ---: |
| Accredited (US and Non-US) | Verified and accredited | `21474836480` |
| Non-US Institutional | Verified, institutional and non-US | `36893488186073808896` |
| US Institutional | Verified, institutional and US | `18446744112364257280` |
| Non-US | Verified and non-US | `36893488151714070528` |
| US | Verified and US | `18446744078004518912` |

The accredited policy has no country requirement. Neither country policy
forbids the opposite country bit. Adding that bit to the forbidden mask
changes the policy hash.

## Soma `SomaGuard` integration spec

Hydra reads packed wallet permissions from `SomaGuard.batchFetch` on Ethereum
mainnet. `ISOMA` at `0x0f3dc00189dbcd1d0c574e48031270cae04c4adf` identifies
the active guard. The mapping below targets `SomaGuard` v1.0.0 at
`0x5fa5fE11DfEe13fb2a3E9c64D53d679bA1EDcF20`. A zero stored word reads as
`DEFAULT_PRIVILEGES = uint256(2**64 - 1)`. Hydra checks the indices and
polarity against `GET https://whitelist.soma.finance/privileges`.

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
| `255` | Active-high (`system: true`) | `systempaused` | Apply the pause rules to this wallet |

### Deriving `BitVerified` and `BitSourceSoma` from Soma

`BitVerified` requires at least one tier (`trade | accredited | corporate`)
and exactly one jurisdiction (`countryUS ^ countryNonUS`). A wallet can
qualify and still carry a restriction. A non-default word sets
`BitSourceSoma`. Returning to the default word leaves that provenance bit set.

### Keeper arbitration and multi-chain sync

Hydra reads Soma and RedStone at a finalized Ethereum block and reconciles
each destination registry independently. It uses masked `syncFlags` updates
to preserve unrelated flags. Soma writes restrictions, tiers and jurisdiction.
RedStone sets or clears only bit `160`. A stale sanctions feed can add a
sanction, but clearing one requires a fresh negative membership check.

See the [keeper reconciliation rules](https://github.com/wildcat-finance/v2-protocol/blob/45e42af930f4dffc2603c17a4480bc826a431900/docs/hooks/kyc-role-provider.md#hydra-keeper-reconciliation)
for discovery, expiry handling and partial reads.

## `KYCRoleProvider` and policy design

Each `KYCRoleProvider` is immutable, ownerless, and `view`-only
(`isPullProvider == true`):

- Stores `policies[0]` (`_primaryBank`, `_primaryRequiredMask`,
  `_primaryForbiddenMask`) and `_hasExtraPolicies` as **`immutable`**. Single-bank
  policies make zero storage reads on `KYCRoleProvider`, calling
  `registry.meetsBank` directly. Multi-bank policies call
  `registry.meetsPolicies` in one `staticcall`.
- **`policies()`:** returns the full `BankPolicy[]` array (reconstructed from
  immutables plus `_extraPolicies`).
- **`meetsPolicy(account)`:** ungated eligibility predicate for UI/SDK previews.
- **`getCredential(account)` / `validateCredential(account, data)`:** returns
  `0` if `!factory.isHooksAuthorized(msg.sender)`; otherwise returns
  `block.timestamp.toUint32()` when `meetsPolicy(account)` is true (reverting
  instead of wrapping past `type(uint32).max`) and `0` otherwise.
- **OR-composition:** `BaseAccessControls` loops over attached pull providers
  and takes the first match. Attaching the US and Non-US institutional
  providers to the same hooks instance admits either group at no extra slot cost.

## `KYCRoleProviderFactory` and entitlements

### Entitlement boundary and billing

`KYCRoleProviderFactory` gates Wildcat's official canonical policies and tracks
borrower market-slot reservations onchain for offchain billing reconciliation.

- `KYCRegistry`, `meetsPolicy`, and `BankUpdated` events are public onchain; a
  custom `IRoleProvider` could read the registry directly outside Wildcat's UI,
  SDK, and subgraph, and outside the borrower's agreement.
- `usedSlots[borrower]` tracks unreclaimed market-slot reservations across
  authorized hooks, not historical deposit count.
- Detaching a provider leaves the slot charged. Reclaiming it requires
  permanent closure and zero scaled supply.

### Policy catalog and allowances

- **Admin-only policy deployment:** `deployRoleProvider(name, policies)`
  validates non-empty `policies`, strictly ascending `bank` IDs, non-empty
  `(requiredMask | forbiddenMask) != 0`, disjoint `(requiredMask & forbiddenMask) == 0`,
  and at least one nonzero `requiredMask` across the policy. Deduplicates by
  `keccak256(abi.encode(policies))` and deploys via CREATE2.
- **`setProviderAttachmentEnabled(provider, enabled)`:** soft deprecation gate
  on `createRoleProvider` and UI discovery. Auth stays hooks-level, so
  already-attached hooks and direct `hooks.addRoleProvider` calls on an
  authorized hook keep working.
- **Forward-looking `borrowerAllowance`:** lowering `borrowerAllowance` below
  `usedSlots[borrower]` blocks new slot allocations without touching live
  authorized hooks.
- **Allowlisted `HooksFactory` set:** `setHooksFactory(hooksFactory, allowed)`
  gates new authorizations and slot expansions (`delta > 0`); removing a factory
  never disables hooks already authorized on it.

### Hooks authorization, rotation, and closed-market reclamation

Each authorized hooks instance stores:

```solidity
struct HooksAuthorization {
  address hooksFactory;
  address borrower;            // pinned allowance account charged & credited
  uint32 approvedMarketCount;  // ceiling vs HooksFactory.getMarketsForHooksInstanceCount
  uint32 reclaimedMarketCount; // closed markets already reclaimed on this hooks instance
}
```

- `isHooksAuthorized(hooksInstance)` returns true while the hooks instance
  has an unreclaimed slot (`approvedMarketCount > reclaimedMarketCount`).
  An allowance cut or an extra market on shared hooks leaves those slots active.
  Reclaiming the last slot stops the provider from issuing fresh credentials.
  A fully reclaimed hooks instance retains its ledger history. Reserve another
  slot on it to resume issuance. `getBorrowerAuthorizedHooks` includes fully
  reclaimed records. Use `isHooksAuthorized` to check current issuance.
  Cached credentials follow the hooks' TTL.
- On a closed market, known lenders can still queue and collect their shares.
  A gated transfer to a new recipient who needs a fresh KYC credential requires
  an active slot, including during wind-down.
- `getHooksOverage(hooksInstance)` returns the number of deployed markets
  above the recorded ceiling, including after all slots have been reclaimed.
  Hooks without a record or within their ceiling report `0`.
  Because `HooksFactory.deployMarket` doesn't call
  role providers or factories, the Wildcat frontend should default KYC markets
  to their own hooks instance (or check allowance before deploying onto a shared
  KYC hook), and offchain ops/billing watches `getHooksOverage` and
  `HooksFactory` market events for any shared-hook overage.
- **`authorizeHooks` / `createRoleProvider`:**
  - `hooks.createRoleProvider(kycFactory, ttl, abi.encode(KYCRoleProviderAttachInputs))`
    authorizes `msg.sender` and returns an existing canonical policy so
    `BaseAccessControls` attaches it in one transaction without deploying
    anything.
  - When `targetApprovedMarketCount == approvedMarketCount` (`delta == 0`),
    attaching another KYC policy takes 0 slots and works even at cap (as long
    as `approvedMarketCount >= deployedMarkets`, so over-cap hooks can't attach
    new policies through `createRoleProvider` without trueing up first).
  - Pass closed markets with zero scaled supply in `closedMarketsToReclaim`.
    On first authorization or a ceiling increase, eligible markets on the
    target hooks offset the charge. Other hooks refund through their own
    records. First authorization checks `borrowerAllowance` even if the net
    charge is zero. An increase checks allowance only if it adds net slots.
  - Inline claims skip markets already reclaimed. Standalone duplicate
    claims revert with `MarketAlreadyReclaimed`.
  - First authorization and ceiling increases emit `HooksAuthorized` before
    the inline `ClosedMarketSlotReclaimed` events. An unchanged ceiling can
    process reclaims without another authorization event.
- **`reduceUnusedSlots(hooksInstance, newApprovedMarketCount)`:** refunds unused
  pre-allocated slots down to `newApprovedMarketCount >= currentMarkets`,
  clearing the record when reduced to `0` on an empty hooks instance.
- **`reclaimClosedMarket(hooksInstance, marketIndex)` / `reclaimClosedMarkets(claims)`:**
  permissionless while `slotReclamationEnabled` is true (default `true`,
  admin-toggleable). Requires `marketIndex < approvedMarketCount` and
  `marketIndex < currentMarkets`, reads the market address from `HooksFactory`,
  and marks `closedMarketReclaimed[market] = true`. After `updateState()`, the
  factory checks `isClosed()` and requires `scaledTotalSupply() == 0`. An open
  market triggers `MarketNotClosed`. Outstanding supply triggers
  `MarketHasOutstandingSupply`. Either revert rolls back the reclaim mark
  and the state update. Inline claims use the same checks.

  An unqueued balance or an unpaid withdrawal keeps the slot active. Payment
  burns the scaled tokens, so a lender can collect an already paid withdrawal
  after reclamation. If a holder never queues, the factory administrator can
  raise the borrower's allowance for a replacement market.

  A successful reclaim increments `reclaimedMarketCount`. When
  `currentMarkets <= approvedMarketCount`, it decrements `usedSlots[auth.borrower]`
  while keeping `approvedMarketCount` unchanged so other open markets on that
  hook keep running. When the hook is over-cap (`currentMarkets > approvedMarketCount`),
  it absorbs the freed slot into `approvedMarketCount` (`approvedMarketCount += 1`,
  `usedSlots` unchanged, emitting `HooksAuthorized` before `ClosedMarketSlotReclaimed`)
  so active over-cap markets can't mint spare slots for new hooks.
- **`migrateHooksBorrower(hooksInstance)`:** after a hooks-admin rotation
  changes `hooks.borrower()` from `oldBorrower` to `newBorrower`, either
  `newBorrower` or the factory administrator can rebind `auth.borrower`, moving
  only unreclaimed slots (`approvedMarketCount - reclaimedMarketCount`) from
  `oldBorrower` to `newBorrower` (checking `borrowerAllowance[newBorrower]`).

### Borrower flows

Use fresh hooks for new markets. When adding KYC to existing hooks, the first
ceiling must cover every deployed market, including closed markets with
outstanding supply.

| Flow | Transactions | Notes |
| --- | --- | --- |
| Existing market, first KYC provider | 1 tx: `hooks.createRoleProvider(kycFactory, ttl, inputs)` | Only closed markets with zero scaled supply can offset the charge through `closedMarketsToReclaim` |
| Existing market, 2nd KYC provider (e.g. Reg D + Reg S) | 1 tx: `hooks.addRoleProvider(provider2, ttl)` or `createRoleProvider` | `delta == 0`; takes 0 extra slots |
| New market via `deployMarketAndHooks` | Tx 1: `deployMarketAndHooks` with `existingProviders: [provider]`<br/>Tx 2: `kycFactory.authorizeHooks(hooksFactory, hooks, 1)` | Fail-closed until Tx 2 because the hooks constructor runs before `HooksFactory` marks `isHooksInstance` |
| Hooks-first pre-allocation | Tx 1: `deployHooksInstance`<br/>Tx 2: `hooks.createRoleProvider(...)` (`target = 1`)<br/>Tx 3: `deployMarket` | Fails fast if out of allowance; KYC is live at block 0 of the market |
| Authorized shared hook, additional market | Tx 1: `kycFactory.authorizeHooks(hooksFactory, hooks, current + 1)`<br/>Tx 2: `deployMarket` | Expand before deploying to keep `getHooksOverage == 0`; deploying first keeps live markets running and flags overage for reconciliation |
| Post-rotation v2.5 hooks admin | Tx 1: `kycFactory.migrateHooksBorrower(hooks)` (by new hooks admin or Wildcat admin) | Unblocks future slot expansions on the rotated hooks instance |

## Hook compatibility and TTL

- **TTL is enforcement and revocation latency:** `BaseAccessControls` caches a
  lender's approval per hooks instance until `credentialTimestamp + ttl`. A
  positive TTL lets an already-cached lender keep depositing across that hooks
  instance after flag removal or expiry until cache expiry. **Default the
  Wildcat frontend to `TTL = 0`** for KYC policies. At `TTL = 0`, v2.0/v2.1
  hooks still reuse an approval within the same block timestamp after revocation
  (`block.timestamp <= lastApprovalTimestamp`), whereas v2.5 hooks re-query the
  pull provider immediately even in the same block.
- **Known lenders:** under both v2.0/v2.1 and v2.5 hooks, a wallet that's
  already a known lender on a market can still receive market tokens, queue
  withdrawals, and claim under the market's rules after its flags expire or get
  cleared.
- **Sanctions:** handled separately by `WildcatSanctionsSentinel` at the market
  layer; `KYCRoleProvider` has no admin hook-revocation backdoor.

| Surface | v2.0 / v2.1 | v2.5 | Notes |
| --- | --- | --- | --- |
| `IRoleProvider` | Identical | Identical | Both call with `msg.sender == hooksInstance` |
| `HooksFactory` getters | Identical | Identical | `isHooksInstance`, `getMarketsForHooksInstanceCount`, `getMarketsForHooksInstance(hooks, start, end)` |
| `IHooks.borrower()` | Immutable borrower | Alias for `administrator` | `auth.borrower` pinned at activation; rotate via `migrateHooksBorrower` |
| `updateState()`, `isClosed()`, `scaledTotalSupply()` | Identical | Identical | Reclamation requires a closed market with zero scaled supply after the update. |

## Build and verify

The seven KYC source files match the
[standalone release](https://github.com/wildcat-finance/v2-protocol/blob/45e42af930f4dffc2603c17a4480bc826a431900/docs/releases/kyc-role-provider-v2-audit-scope.md).
The v2.5 checkout uses different compiler settings and a different `SafeCastLib`.
Use the following commands to test the local build with v2.5 hooks and markets.

```sh
export FOUNDRY_PROFILE=deploy
forge build src test/mocks
forge build --sizes \
  src/providers/KYCRegistry.sol \
  src/providers/KYCRoleProvider.sol \
  src/providers/KYCRoleProviderFactory.sol
forge test --match-path 'test/providers/KYC*.t.sol' --summary
```

To test with the shared deployment build, set `KYC_CHECKOUT` to a separate
checkout of `Lender_Registry`. The commands below compare its build inputs
with [`3f30eb6e`](https://github.com/wildcat-finance/v2-protocol/tree/3f30eb6eed3603be28084b00ccbb2d46f0f2beed),
the source commit in all four records, then compile with the standalone
`ir` profile (50,000 optimizer runs). The hooks and market tests check the
registry, factory and policy runtimes against those artifacts with their
constructor immutables applied.

```sh
(
  set -eu
  (
    cd "${KYC_CHECKOUT:?Set KYC_CHECKOUT to the standalone release checkout}"
    git submodule update --init
    git diff --exit-code 3f30eb6eed3603be28084b00ccbb2d46f0f2beed -- \
      src lib script/DeployKYC.s.sol foundry.toml remappings.txt .foundry-version
    FOUNDRY_PROFILE=ir forge build script/DeployKYC.s.sol
  )
  mkdir -p deployments/anvil/kyc-compat
  for contract in KYCRegistry KYCRoleProviderFactory KYCRoleProvider; do
    cp "$KYC_CHECKOUT/ir-out/$contract.sol/$contract.json" "deployments/anvil/kyc-compat/$contract.json"
  done
  FOUNDRY_PROFILE=deploy \
  KYC_V25_TEST_REGISTRY_ARTIFACT=deployments/anvil/kyc-compat/KYCRegistry.json \
  KYC_V25_TEST_FACTORY_ARTIFACT=deployments/anvil/kyc-compat/KYCRoleProviderFactory.json \
  KYC_V25_TEST_PROVIDER_ARTIFACT=deployments/anvil/kyc-compat/KYCRoleProvider.json \
    forge test --match-contract '^KYCRoleProvider(Hooks|MarketsV25)Test$'
)
```
