# KYCRoleProvider

Bitmask-backed lender registry, immutable policy providers, and onchain borrower
market-slot entitlements for Wildcat hooks. Wallet addresses, flags, expiries,
and events are public onchain; keep identity records and other PII offchain.

## Architecture

```mermaid
flowchart LR
  Keeper["Offchain Keeper\n(reconciles SomaGuard + API)"] -->|"replaceBank / updateBank /\nsyncFlags"| Registry["KYCRegistry\n(lenders + 256-bit banks)"]
  Lender["Lender"] -->|"optional register()"| Registry
  Admin["Wildcat Admin"] -->|"manage keepers"| Registry
  Admin -->|"deploy policies,\nset allowances,\nallowlist HooksFactories"| Factory["KYCRoleProviderFactory\n(policies + entitlements)"]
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
| `160..255` | Reserved extension | 96 spare bits |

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
  `forbiddenMask`. Any future restriction bit allocated in `4..31` (e.g.
  `OFAC_SANCTIONED` or `COURT_FREEZE`) automatically blocks wallets across every
  immutable `KYCRoleProvider` deployed with `MaskAllRestrictions`, with zero
  borrower hook changes. `KYCRoleProviderFactory` stays schema-agnostic, so the
  deployment ceremony (tracked separately) must enforce `MaskAllRestrictions`
  when publishing official policies.
- **Canonical flags and `SOURCE_*` provenance:** Bank 0 holds merged canonical
  flags so adding Wildcat's own KYC or another vendor later works on existing
  markets with zero borrower migration. `MaskSourceSoma` / `MaskSourceWildcat`
  in Bank 0 are wallet-level provenance tags recording which vendors contributed
  data to the wallet, not per-bit attestation locks. If a borrower ever needs
  strict single-vendor attestation for specific tiers once multiple sources
  exist, isolate that vendor's flags in a dedicated bank (`2+`).

### Example canonical policies

| Policy | Bank `0` `requiredMask` | Bank `0` `forbiddenMask` |
| --- | --- | --- |
| Non-US (Reg S) | `MaskVerified \| MaskCountryNonUS` | `MaskAllRestrictions \| MaskCountryUS` |
| US Accredited (Reg D) | `MaskVerified \| MaskAccredited \| MaskCountryUS` | `MaskAllRestrictions` |
| US Institutional | `MaskVerified \| MaskInstitutional \| MaskCountryUS` | `MaskAllRestrictions` |

## Soma `SomaGuard` integration spec

Soma stores packed wallet permissions on Ethereum Mainnet in `SomaGuard` v1.0.0
at `0x5fa5fE11DfEe13fb2a3E9c64D53d679bA1EDcF20` (immutable; referenced via
`ISOMA` at `0x0f3dc00189dbcd1d0c574e48031270cae04c4adf`).

- `SomaGuard.privileges(account)` returns `bytes32`: `_privileges[account] == 0 ? DEFAULT_PRIVILEGES : _privileges[account]`, where `DEFAULT_PRIVILEGES = uint256(2**64 - 1)` (`0x0000...0000_ffff_ffff_ffff_ffff`).
- Soma doesn't expose issuance or expiry timestamps onchain or via API; Soma
  manages expiry internally and flips bits onchain.
- Verified live bit map from `GET https://whitelist.soma.finance/privileges`
  and `GET https://whitelist.soma.finance/decode/{hex}`:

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
| `255` | Active-high (`system: true`) | `systempaused` | Token/engine pause (never assigned to users); alert ops if ever seen on a lender wallet |

### Deriving `BitVerified` and `BitSourceSoma` from Soma

Soma's schema has no standalone `verified` bit, so the keeper derives Wildcat's
markers deterministically from the raw `SomaGuard` word:

- **`BitSourceSoma` (`128`):** set iff `SomaGuard.privileges(wallet) != DEFAULT_PRIVILEGES`
  (any Soma permission or restriction bit is active on the wallet).
- **`BitVerified` (`32`, from Soma):** set iff the wallet holds **at least one
  Soma tier bit (`trade | accredited | corporate`) AND exactly one jurisdiction
  bit (`countryUS ^ countryNonUS`)**. Default wallets (`DEFAULT_PRIVILEGES`),
  restriction-only wallets, wallets missing a tier or jurisdiction, and wallets
  with both country bits set stay `BitVerified = 0`.

### Keeper arbitration and multi-chain sync

Because Soma doesn't guarantee permanent bit stability and Wildcat deploys
registries across multiple chains (Ethereum, Plasma, Ink, etc.), the offchain
keeper is authoritative for translating Soma state into each chain's
`KYCRegistry`:

1. **Schema check:** before syncing, fetch `GET /privileges` and assert every
   mapped key keeps its expected `index` and `negation`. If anything drifted,
   halt positive grants and alert ops while still pushing restrictions.
2. **Global pause check:** `SomaGuard.batchFetch()` returns wallet words
   unchanged when `SomaGuard` or `ISOMA` pauses, and `SomaGuard.batchUpdate`
   has no pause gate so Soma can still blacklist or restrict wallets during a
   pause. Poll `SomaGuard.paused()` and watch `Paused` / `Unpaused` events on
   `SomaGuard` and `ISOMA` on every sweep. While globally paused, keep syncing
   restrictions and removals (so newly blacklisted wallets block immediately),
   halt new positive Soma grants, and alert ops; unaffected mirrored lenders
   stay live unless ops explicitly triggers a freeze, and normal syncing
   resumes once unpaused. If bit `255` ever shows up on a lender wallet, treat
   it as an anomaly and alert ops.
3. **Event + sweep ingestion:** subscribe to `SomaGuard.BatchUpdate` and
   `SomaGuard.BatchUpdateSingle`, reconcile registered Wildcat wallets via
   `SomaGuard.batchFetch(accounts)`, and watch `ISOMA.SOMAUpgraded` for any
   future `SomaGuard` replacement.
4. **Fail-closed restriction mapping:** if `uint64(uint256(raw)) != type(uint64).max`,
   map cleared bits `0..2` to `BLACKLISTED`/`LOCKED`/`PAUSED` and any cleared
   bit in `3..63` to `UNKNOWN_RESTRICTION`. Don't assume Soma clears permission
   bits when pausing or locking a wallet.
5. **Multi-source flag and expiry merging:** if a wallet is attested by both
   Soma and a future Wildcat KYC source, the keeper ORs positive flags across
   active sources, ORs restrictions across all sources (so any vendor's block
   wins), and sets the applicable `SOURCE_*` bits. If active sources disagree on
   `COUNTRY_US` vs. `COUNTRY_NON_US`, fail closed (`BitVerified = 0`) and alert
   ops instead of keeping conflicting jurisdictions active. Because
   `replaceBank` keeps existing expiries on bits that stay set, the keeper must
   use `syncFlags` whenever a bit's supporting sources change: set
   `expiresAt = 0` if any active supporting source is non-expiring, otherwise
   set `expiresAt` to the latest expiry across active supporting sources.
6. **Billing reconciliation:** billable Soma wallets are computed offchain by
   diffing `KYCRegistry.getRegisteredLenders` against wallets carrying Soma data
   (`SomaGuard.batchFetch` / `MaskSourceSoma`).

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
  and takes the first match. To allow *US Accredited OR Non-US*, attach both
  canonical providers to the same hooks instance (0 extra market slots).

## `KYCRoleProviderFactory` and entitlements

### Entitlement boundary and billing

`KYCRoleProviderFactory` gates Wildcat's official canonical policies and tracks
borrower market-slot reservations onchain for offchain billing reconciliation.

- `KYCRegistry`, `meetsPolicy`, and `BankUpdated` events are public onchain; a
  custom `IRoleProvider` could read the registry directly outside Wildcat's UI,
  SDK, and subgraph, and outside the borrower's agreement.
- `usedSlots[borrower]` tracks unreclaimed market-slot reservations across
  authorized hooks, not historical deposit count.
- Detaching the last `KYCRoleProvider` from an open market leaves its slot
  charged until the market permanently closes (`isClosed()`), preventing
  slot-recycling across live markets.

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
  - On first authorization or ceiling expansion of a shared hook with closed
    markets on `hooksInstance`, pass those indices in `closedMarketsToReclaim`
    (while `slotReclamationEnabled` is true) to offset the charge and pay only
    for net open or pre-allocated slots. A zero-net or net-refund expansion
    (`closedOnHooks >= delta`) bypasses `borrowerAllowance` so a borrower can
    still true up a shared hook after closing markets even if the admin cut
    their allowance below `usedSlots` (first authorization still checks
    `borrowerAllowance`, and a removed `HooksFactory` still blocks `delta > 0`).
  - Already-reclaimed markets in inline claim lists are skipped so
    permissionless reclaims don't break borrower attaches; standalone
    `reclaimClosedMarket(s)` still reverts `MarketAlreadyReclaimed`.
  - `HooksAuthorized` always emits before any inline `ClosedMarketSlotReclaimed`
    logs so indexers see the authorization record and raised ceiling first.
- **`reduceUnusedSlots(hooksInstance, newApprovedMarketCount)`:** refunds unused
  pre-allocated slots down to `newApprovedMarketCount >= currentMarkets`,
  clearing the record when reduced to `0` on an empty hooks instance.
- **`reclaimClosedMarket(hooksInstance, marketIndex)` / `reclaimClosedMarkets(claims)`:**
  permissionless while `slotReclamationEnabled` is true (default `true`,
  admin-toggleable). Requires `marketIndex < approvedMarketCount` and
  `marketIndex < currentMarkets`, reads the market address from `HooksFactory`,
  marks `closedMarketReclaimed[market] = true`, calls `market.updateState()` so
  any v2.5 projected scheduled closure commits permanently before checking
  `market.isClosed()`, and increments `reclaimedMarketCount`. When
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

| Flow | Transactions | Notes |
| --- | --- | --- |
| Existing market, first KYC provider | 1 tx: `hooks.createRoleProvider(kycFactory, ttl, inputs)` | Pass pre-closed market indices on the same hook in `closedMarketsToReclaim` to pay only net open slots |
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
| `IWildcatMarket.updateState()` / `isClosed()` | Identical | Identical | Calling `updateState()` before `isClosed()` commits v2.5 scheduled closure permanently |

## Canonical build and verification

Production deployment uses **`FOUNDRY_PROFILE=ir`** (`via_ir = true`,
`optimizer = true`, `optimizer_runs = 50_000`, Solc `0.8.25`, EVM `cancun`,
`bytecode_hash = 'none'`). Unoptimized `profile.default` is for local test runs
only (`KYCRoleProviderFactory` exceeds EIP-170 without the optimizer, same as
`WildcatMarket`).

Check runtime sizes against EIP-170 (24,576 B):

```sh
FOUNDRY_PROFILE=ir forge build --sizes \
  src/providers/KYCRegistry.sol \
  src/providers/KYCRoleProvider.sol \
  src/providers/KYCRoleProviderFactory.sol
```

| Contract | Runtime size | EIP-170 margin |
| --- | ---: | ---: |
| `KYCRegistry` | 8,609 B | +15,967 B |
| `KYCRoleProvider` | 2,989 B | +21,587 B |
| `KYCRoleProviderFactory` | 23,492 B | +1,084 B |

Run the 56 KYC tests across five suites in both profiles:

```sh
FOUNDRY_PROFILE=default forge test --match-path 'test/providers/*.t.sol' --summary
FOUNDRY_PROFILE=ir forge test --match-path 'test/providers/*.t.sol' --summary
```

Run the artifact-pinned v2.5 compatibility suites against a disposable checkout
of `release/v2.5` (with submodules initialized) to check exact runtime bytecode
(outside compiler-reported `immutableReferences`) of the canonical IR build:

```sh
FOUNDRY_PROFILE=ir forge build \
  src/providers/KYCRegistry.sol \
  src/providers/KYCRoleProvider.sol \
  src/providers/KYCRoleProviderFactory.sol

cp src/providers/KYCFlags.sol src/providers/IKYCRegistry.sol \
  src/providers/IKYCRoleProvider.sol src/providers/IKYCRoleProviderFactory.sol \
  "$V25_CHECKOUT/src/providers/"
cp test/providers/KYCMarketLifecycle.sol test/providers/KYCRoleProviderHooks.t.sol \
  compat/v2.5/test/providers/KYCRoleProviderMarketsV25.t.sol "$V25_CHECKOUT/test/providers/"
cp ir-out/KYCRegistry.sol/KYCRegistry.json "$V25_CHECKOUT/deployments/KYCRegistry.ir.json"
cp ir-out/KYCRoleProviderFactory.sol/KYCRoleProviderFactory.json "$V25_CHECKOUT/deployments/KYCRoleProviderFactory.ir.json"
cp ir-out/KYCRoleProvider.sol/KYCRoleProvider.json "$V25_CHECKOUT/deployments/KYCRoleProvider.ir.json"

cd "$V25_CHECKOUT"
forge build src test/mocks
KYC_V25_TEST_REGISTRY_ARTIFACT=deployments/KYCRegistry.ir.json \
KYC_V25_TEST_FACTORY_ARTIFACT=deployments/KYCRoleProviderFactory.ir.json \
KYC_V25_TEST_PROVIDER_ARTIFACT=deployments/KYCRoleProvider.ir.json \
  forge test --match-contract '^KYCRoleProvider(Hooks|MarketsV25)Test$'
```
