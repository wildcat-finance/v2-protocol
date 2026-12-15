# KYCRoleProvider

Keepers write lender flags to a shared registry, and each policy provider checks those flags and
only returns a credential when the calling hooks instance still has an unreclaimed market slot.
Wallet addresses, flags, expiries, and events are all public onchain, so keep identity records and
other PII offchain. For the pinned feature source, seven-file review scope, and Sepolia deployment,
see the [v2 audit scope](../releases/kyc-role-provider-v2-audit-scope.md).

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

None of the three contracts are upgradeable or behind proxies, and the registry makes no external
calls. Keepers reconcile upstream KYC data offchain, so redeploying the factory doesn't require
replacing the registry, and the registry runs the same storage layout and checks on every chain.

- [`KYCRegistry`](../../src/providers/KYCRegistry.sol) stores lender flags and optional expiries.
- [`KYCRoleProviderFactory`](../../src/providers/KYCRoleProviderFactory.sol) deploys policies,
  allowlists Wildcat hooks factories, and tracks borrower allowances and per-hooks slot ceilings.
- [`KYCRoleProvider`](../../src/providers/KYCRoleProvider.sol) is an ownerless, read-only
  `IRoleProvider` enforcing one immutable `BankPolicy[]`.

## `KYCRegistry`

A lender's flags live in 256-bit banks where a set bit means present. A fresh wallet starts at zero,
so it can't satisfy any policy that requires a bit.

### Roles and keeper trust model

The registry administrator appoints and removes keepers, can prune empty wallets, and hands off
control in two steps via [`ManagedRoleProvider`](../../src/providers/ManagedRoleProvider.sol)
([`IManagedRoleProvider`](../../src/access/IManagedRoleProvider.sol)). The administrator still needs
a keeper grant to write flags.

A keeper can write flags and expiries for any wallet and set whatever `sourceId` it wants on each
`BankUpdated` event. Revoking a compromised keeper with `setKeeper(keeper, false)` stops new writes,
but there's no global pause or automatic rollback; a trusted keeper has to overwrite any bad data
already onchain.

### Storage, banks, and sparse expiry

- Registered lenders live in an OpenZeppelin `EnumerableSet.AddressSet`, readable via
  `isRegistered`, `getRegisteredLendersCount`, or the half-open page
  `getRegisteredLenders(start, end)`.
- `_flags[account][bank]` holds one `uint256` word per `uint16` bank ID, giving each wallet 65,536
  banks of 256 flags.
- `_expiring[account][bank]` marks the set bits that carry a timestamp, and `_expiries` stores each
  inclusive `uint40` timestamp under `(uint256(bank) << 8) | uint256(bit)` for that wallet. A new
  flag with no expiry needs no timestamp write.
- `_expiring` stays a subset of `_flags`: `(_expiring[account][bank] & ~_flags[account][bank]) == 0`.
  Setting a nonzero expiry on an unset bit reverts with `BitNotSet`. Clearing a flag drops its
  expiry marker so `getBitExpiry` returns zero even though the old timestamp may still sit in
  storage, and a later grant can't revive it.
- `_nonZeroBankCount[account]` lets the registry check whether a wallet is safe to prune without
  scanning its banks.

### Registration and keeper writes

A lender can opt in with `register()` at zero flags, or skip that transaction: the first keeper
write of any nonzero bank auto-registers the wallet. Both paths emit `LenderRegistered`. A keeper
or the administrator can prune empty wallets with `pruneUnverifiedLenders(accounts)`, though one
unregistered wallet or one wallet with any flag still set reverts the whole batch
(`LenderNotRegistered` or `LenderHasFlags`).

`replaceBank` and `replaceBanks` overwrite each bank as one 256-bit word, and writing zero to an
empty bank doesn't register the wallet. Bits that stay set keep their expiry. When a bit clears,
there's no separate `BitExpiryUpdated` event; indexers should drop that bit's expiry when handling
`BankUpdated`.

`updateBank` and `updateBanks` compute `(prev | setMask) & ~clearMask` and revert with
`OverlappingMasks` if the two masks share a bit. `setBitExpiry` and `setBitExpiries` write an
inclusive expiry timestamp or clear it with zero. In `syncFlags(replacements, updates, expiries)`,
replacements run first, then masked updates, then expiries, all atomically in one call.

`hasBit` checks raw bit presence, while `hasActiveBit` also checks `block.timestamp <= expiresAt`
when the bit is marked expiring. `meetsBank` requires `(flags & requiredMask) == requiredMask` and
`(flags & forbiddenMask) == 0`, then uses `LibBit.ffs` to walk only the bits in
`_expiring & requiredMask`; forbidden bits ignore expiry and keep blocking until a keeper clears
them. `meetsPolicies` evaluates every bank in one call.

## Canonical Wildcat bit-spec (`KYCFlags`)

[`KYCFlags`](../../src/providers/KYCFlags.sol) defines the KYC masks and the RedStone protocol
sanctions bit (`[0][160]`) for this release. The registry and policy contracts evaluate masks
without assigning meaning to individual bits.

### Bank `0`: Core compliance flags (all active-high)

| Bits | Band | Assigned bits |
| --- | --- | --- |
| `0..31` | Hard-stop restrictions (`MaskAllRestrictions = type(uint32).max`) | `0`: `BLACKLISTED`, `1`: `LOCKED`, `2`: `PAUSED`, `3`: `UNKNOWN_RESTRICTION`, `4..31`: reserved |
| `32..63` | Verification and investor tiers | `32`: `VERIFIED`, `33`: `RETAIL`, `34`: `ACCREDITED`, `35`: `INSTITUTIONAL`, `36..63`: reserved |
| `64..127` | Macro jurisdictions and regions | `64`: `COUNTRY_US`, `65`: `COUNTRY_NON_US`, `66..127`: reserved |
| `128..159` | Source provenance | `128`: `SOURCE_SOMA`, `129`: `SOURCE_WILDCAT`, `130..159`: reserved |
| `160` | Protocol sanctions | `SANCTIONED` (RedStone) |
| `161..255` | Reserved extension | 95 spare bits |

### Bank `1` and beyond

Bank `1` (`BankCountries`) reserves one bit per ISO 3166-1 country or territory inside a single
256-bit word. Lock in the country-to-bit table in `KYCFlags` before deploying the first country
policy, because a deployed policy's masks can't change. Policies that don't reference bank 1 never
read it.

Banks `2..65535` are open for other jurisdictions, vendor-specific attestations, and custom flags.
Adding a bank doesn't require redeploying the registry.

### Restrictions and sanctions

Wildcat's official policies put `MaskAllRestrictions` (`0xFFFFFFFF`) in bank 0's forbidden mask,
so any restriction assigned to reserved bits `4..31` later automatically blocks wallets under
existing policies. The factory also accepts custom masks. The sanctions flag at `[0][160]` falls
outside `MaskAllRestrictions`. The policies below leave sanctions enforcement to the market.

### Provenance and event source IDs

Provenance bits record which sources have supplied data for a wallet. `BankUpdated.sourceId`
labels a single write. The registry emits the keeper's chosen ID without validating it or saving
it in contract storage.

| Source | Provenance bit `[bank][bit]` | `BankUpdated.sourceId` |
| --- | --- | ---: |
| Wildcat | `[0][129]` | `1` |
| Soma | `[0][128]` | `2` |
| RedStone | None | `3` |

Hydra uses ID `3` (`SourceRedStone`) for both setting and clearing `[0][160]` (`MaskSanctioned`).
This convention is pending SDK support. `[0][3]` remains `BitUnknownRestriction`.

Hydra leaves provenance bits set after revocation. A source bit alone can't establish current
coverage or identify who attested a particular tier. Use a dedicated vendor bank (`2+`) if a
policy needs that distinction.

### Example canonical policies

| Policy | Bank `0` `requiredMask` | Bank `0` `forbiddenMask` |
| --- | --- | --- |
| Non-US (Reg S) | `MaskVerified \| MaskCountryNonUS` | `MaskAllRestrictions \| MaskCountryUS` |
| US Accredited (Reg D) | `MaskVerified \| MaskAccredited \| MaskCountryUS` | `MaskAllRestrictions` |
| US Institutional | `MaskVerified \| MaskInstitutional \| MaskCountryUS` | `MaskAllRestrictions` |

## Soma `SomaGuard` integration spec

The keeper mapping targets `SomaGuard` v1.0.0 on Ethereum mainnet at
`0x5fa5fE11DfEe13fb2a3E9c64D53d679bA1EDcF20`. That guard contract isn't upgradeable; `ISOMA` at
`0x0f3dc00189dbcd1d0c574e48031270cae04c4adf` holds the active guard reference.

Hydra reads packed `bytes32` words with `SomaGuard.batchFetch(accounts)`. A zero stored word reads
as `DEFAULT_PRIVILEGES = uint256(2**64 - 1)` (`0x0000...0000_ffff_ffff_ffff_ffff`). Soma reports
changes through these flags and supplies no per-attribute expiry.

Each sweep checks the mapped indices and polarity against `GET https://whitelist.soma.finance/privileges`.
Hydra decodes the words locally. The schema request sends no wallet addresses.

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
| `255` | Active-high (`system: true`) | `systempaused` | Apply the pause rules to this wallet and report `system-paused`. |

### Deriving `BitVerified` and `BitSourceSoma` from Soma

Any non-default word sets `BitSourceSoma` (128), even if it carries only a restriction. Returning
to the default word leaves the bit set. Hydra's `somaRecords` counts non-default words observed
in the current sweep.

`BitVerified` (32) requires at least one tier (`trade | accredited | corporate`) and exactly one
jurisdiction (`countryUS ^ countryNonUS`). Both country bits together trigger `country-conflict`
and fail verification. A wallet can have a valid tier and still carry a restriction.

## Hydra keeper reconciliation

The [KYC keeper](https://github.com/wildcat-finance/hydra/blob/090368c51611da57087fe7b3d48ee1589ad25fd8/docs/kyc.md)
polls finalized Ethereum mainnet state once per sweep. By default it waits 300 seconds between
the end of one sweep and the start of the next. It checks the active guard, default word,
`ISOMA.paused()` and `SomaGuard.paused()`, then reads wallet words without subscribing to Soma events.

Hydra combines wallets that signed the onboarding form for the configured chains, registered
lenders on each reachable destination and addresses discovered from RedStone addition and removal
logs. Incomplete discovery still lets Hydra check known wallets. It confirms sanctions with
`areSanctioned` and checks freshness with `getLastUpdateBlockTimestamp`. Only a fresh negative
membership check clears a sanction.

Each destination reconciles independently against the same Ethereum snapshot. In live mode Hydra
re-reads bank 0 before sending `syncFlags([], updates, expiries)`. It sends only changes and uses
separate masked updates for each source.

- Soma is the sole source for restrictions `0..3`, verification and tiers `32..35`, and jurisdiction
  `64..65`. A healthy sweep can overwrite manual edits to those fields. It resets old expiries on
  retained grants to `0` and sets bit `128` for non-default words.
- RedStone controls only bit `160`. Soma updates leave it untouched. Hydra preserves all other
  flags and banks.

### Incomplete or stale inputs

| Condition | Keeper behavior |
| --- | --- |
| Missing, stale or reorged Ethereum snapshot | Skip writes from that snapshot. |
| Failed Soma read, unexpected guard or changed default word | Skip Soma updates. RedStone can still sync. |
| Missing or mismatched Soma schema | Limit Soma writes to adding restrictions and provenance, even during a pause. |
| Soma or guard paused, or wallet bit `255` set | Allow restriction additions, provenance and grant revocations. Hold new grants, restriction removals and expiry resets. Bit `255` affects only that wallet. |
| Stale or unreadable RedStone data | Apply the same pause rules to Soma. Stale RedStone data permits sanction additions only. A failed read leaves sanctions unchanged. |

## `KYCRoleProvider` and policy design

Each provider is immutable, ownerless, and read-only (`isPullProvider == true`). It stores the first
bank's ID and masks along with `_hasExtraPolicies` as immutables, so single-bank `meetsPolicy(account)`
calls go straight to `registry.meetsBank` with zero storage reads on the provider. Multi-bank policies
reconstruct `policies()` from those immutables plus `_extraPolicies` and check them in one call to
`registry.meetsPolicies`.

Anyone can call `meetsPolicy` to preview lender eligibility. `getCredential(account)` and
`validateCredential(account, data)` also check `factory.isHooksAuthorized(msg.sender)`, returning
zero for an unauthorized caller or an ineligible lender, and `block.timestamp.toUint32()` on success
(reverting past `type(uint32).max`). `data` doesn't affect the result.

Because `BaseAccessControls` accepts the first pull provider that returns a valid credential,
admitting either US accredited lenders or non-US lenders is just attaching both policies to the same
hooks instance. The second policy costs no extra slot.

## `KYCRoleProviderFactory` and entitlements

### Entitlement boundary and billing

The factory tracks borrower market slots for Wildcat's official policies, and billing reads that
record offchain. `KYCRegistry` and `meetsPolicy` are public reads and `BankUpdated` events are
public too, so a custom `IRoleProvider` could read the registry directly outside Wildcat's UI, SDK,
and subgraph; any restriction against doing that sits in the borrower agreement offchain.

`usedSlots[borrower]` counts unreclaimed market reservations across all of that borrower's hooks.
Detaching the last KYC provider from an open market leaves the slot charged until the market closes
with no outstanding market-token supply and gets reclaimed.

### Policy catalog and allowances

- Only the factory administrator can call `deployRoleProvider(name, policies)`. Policies must be
  non-empty with strictly increasing bank IDs; each bank must test at least one bit with disjoint
  masks, and at least one bank must require a bit. Deployment uses CREATE2 and deduplicates on
  `keccak256(abi.encode(policies))`, so renaming an existing policy won't deploy a second one.
- `setProviderAttachmentEnabled(provider, false)` lets clients filter the catalog and blocks new
  attachments through `createRoleProvider`, while authorized hooks can still use an already-attached
  policy or call `hooks.addRoleProvider` directly.
- Lowering `borrowerAllowance` below `usedSlots[borrower]` stops net new reservations without
  disrupting hooks that already hold an unreclaimed slot.
- `setHooksFactory(hooksFactory, false)` blocks first authorizations and requests to raise the
  ceiling (`delta > 0`) for that factory, leaving existing slots active.

### Hooks authorization, rotation, and closed-market reclamation

The factory records who pays for a hooks instance and how much of its ceiling has already been
reclaimed:

```solidity
struct HooksAuthorization {
  address hooksFactory;
  address borrower;            // account charged for these slots
  uint32 approvedMarketCount;  // number of markets the hooks can cover
  uint32 reclaimedMarketCount; // closed markets already counted
}
```

**Fresh credentials.** `isHooksAuthorized(hooksInstance)` stays true while
`approvedMarketCount > reclaimedMarketCount`. An allowance cut or an extra market deployed onto
shared hooks won't break existing slots, but reclaiming the last slot stops new credentials (the
record stays in `getBorrowerAuthorizedHooks`, and reserving another slot resumes issuance). The
hooks' TTL governs any cached credentials. Reclamation is blocked while any covered closed market
has outstanding market-token supply, so an unknown holder can still obtain the credential needed
to queue. Once every market token has been paid and burned, the withdrawal can be claimed after
reclamation because execution isn't credential-gated.

**Shared hooks.** `getHooksOverage(hooksInstance)` reports how many deployed markets exceed the
recorded ceiling, even after all slots are reclaimed; it returns zero if there's no record or
deployed markets are within the ceiling. Because `HooksFactory.deployMarket` doesn't call the KYC
factory, the frontend should default to separate hooks per KYC market or check allowance before
deploying onto shared hooks. Ops can reconcile shared hooks from market deployment events and
`getHooksOverage`.

**Attaching a policy.** `hooks.createRoleProvider(kycFactory, ttl, abi.encode(KYCRoleProviderAttachInputs))`
authorizes the calling hooks and returns an existing policy for `BaseAccessControls` to attach in
the same transaction. Adding a second policy at the same ceiling uses zero slots even when the
borrower is at their allowance cap, as long as the ceiling still covers every deployed market; if
deployed markets exceed the ceiling, raise it before attaching through the factory.

While `slotReclamationEnabled` is true, you can pass `closedMarketsToReclaim` with an authorization
or ceiling increase. Closures on the target hooks instance offset the requested slots directly, and
closures on other hooks refund through their own records. First authorization still checks
`borrowerAllowance` even when every requested slot is offset; an expansion only checks allowance if
it adds net slots after those closures, so a borrower can reconcile an over-cap shared hooks
instance even after an allowance cut. The hooks factory must still be allowlisted for a requested
ceiling increase.

Inline claims skip markets that were already reclaimed. A standalone duplicate reverts with
`MarketAlreadyReclaimed`. If the deployed markets fit the current ceiling, a standalone reclaim
on the same hooks refunds the slot. That claim can no longer offset a later ceiling increase
inline. After an allowance cut, the increase can revert with `InsufficientAllowance` even though
combining it with the reclaim would have succeeded.

On first authorization or a requested ceiling increase, the factory emits `HooksAuthorized` before
the inline `ClosedMarketSlotReclaimed` events. Attaching at the same ceiling can still process
claims without a new `HooksAuthorized` for the target hooks.

**Unused reservations.** `reduceUnusedSlots(hooksInstance, newApprovedMarketCount)` refunds unused
slots above the deployed market count. The ceiling can't drop below the deployed count, and reducing
an empty hooks instance to zero deletes its record.

**Closed markets.** Anyone can call `reclaimClosedMarket(hooksInstance, marketIndex)` or
`reclaimClosedMarkets(claims)` while reclamation is enabled (it starts enabled and the factory
administrator can toggle it off). `marketIndex` must sit below both `approvedMarketCount` and the
deployed market count. The factory looks up the market from the hooks factory, marks
`closedMarketReclaimed[market]` before calling `market.updateState()` (which commits a v2.5
scheduled closure), then checks `market.isClosed()` and `market.scaledTotalSupply()`. An open market
reverts with `MarketNotClosed`; nonzero supply reverts with `MarketHasOutstandingSupply`. Either
revert rolls back the reclaim mark and `updateState()`.

The zero-supply gate does not wait for withdrawal claims. Market-token supply is burned when queued
withdrawals are paid, so `normalizedUnclaimedWithdrawals` may remain after
`scaledTotalSupply() == 0`; executing those claims does not call the KYC hook. A holder who never
queues, or whose queue remains unpaid, keeps the slot charged. If that blocks a replacement market,
the factory administrator can raise the borrower's allowance instead of stranding the holder.

A successful reclaim increments `reclaimedMarketCount`. When deployed markets are within the
ceiling, it decrements `usedSlots[auth.borrower]` by one and leaves `approvedMarketCount` alone.
When deployed markets exceed the ceiling, the next uncovered market absorbs that slot: the factory
raises `approvedMarketCount` by one, leaves `usedSlots` unchanged, and emits `HooksAuthorized`
before `ClosedMarketSlotReclaimed`.

**Hooks-admin rotation.** If `hooks.borrower()` changes, the new hooks borrower or the factory
administrator can call `migrateHooksBorrower(hooksInstance)`. The factory checks the new borrower's
allowance, credits the old borrower, and charges the new one for the unreclaimed slots
(`approvedMarketCount - reclaimedMarketCount`); reclaimed slots stay on the record.

### Borrower flows

Use fresh hooks for new v2.0/v2.1 and v2.5 markets. Adding KYC to existing markets is
discouraged. Discuss slot accounting with Labs first because the initial ceiling must cover
every market on those hooks, including closed markets with outstanding supply.

| Situation | Calls in order | Slot effect |
| --- | --- | --- |
| Deploy market and hooks together | 1. `deployMarketAndHooks` with `existingProviders: [provider]`<br/>2. `kycFactory.authorizeHooks(hooksFactory, hooks, 1)` | The hooks factory registers the instance after its constructor runs, so the provider returns zero until step 2. |
| Reserve before deploying a market | 1. `deployHooksInstance`<br/>2. `hooks.createRoleProvider(...)` with `targetApprovedMarketCount = 1`<br/>3. `deployMarket` | Step 2 checks allowance; if it succeeds, the provider can issue credentials from market creation. |
| Attach a second policy (e.g. Reg D alongside Reg S) | `hooks.addRoleProvider(provider2, ttl)` or `hooks.createRoleProvider(...)` | Uses no extra slot at the same ceiling. |
| Add a market to authorized shared hooks | 1. `kycFactory.authorizeHooks(hooksFactory, hooks, current + 1)`<br/>2. `deployMarket` | Raising the ceiling first keeps `getHooksOverage == 0`. Deploying first leaves live slots active and reports the excess in `getHooksOverage`. |
| Move slots after a v2.5 hooks-admin transfer | `kycFactory.migrateHooksBorrower(hooks)` | The new hooks admin or factory admin moves remaining slots so the new borrower can reserve more. |

## Hook compatibility and TTL

`BaseAccessControls` caches a lender's approval on each hooks instance through
`credentialTimestamp + ttl`, so a positive TTL can let a cached lender keep depositing after a flag
clears or expires, or after the hooks lose their last slot. Default the frontend to `TTL = 0` for
KYC policies. Even at zero TTL, v2.0/v2.1 hooks can reuse an approval at the same block timestamp
(`block.timestamp <= lastApprovalTimestamp`), while v2.5 hooks ask the pull provider again every
time.

Once a wallet is a known lender on a market, losing KYC eligibility doesn't stop it from receiving
market tokens, queueing withdrawals, or claiming under that market's rules. Sanctions stay separate
in `WildcatSanctionsSentinel`, and because policy providers are ownerless, no provider admin can
revoke cached hooks credentials.

| Surface | v2.0 / v2.1 | v2.5 |
| --- | --- | --- |
| `IRoleProvider` | The hooks instance calls the provider. | Same caller and interface. |
| `HooksFactory` | `isHooksInstance`, `getMarketsForHooksInstanceCount`, `getMarketsForHooksInstance(hooks, start, end)` | Same getters. |
| `IHooks.borrower()` | Immutable hooks borrower. | Alias for `administrator`. After rotation, call `migrateHooksBorrower` to move slot accounting. |
| `IWildcatMarket.updateState()`, `isClosed()`, and `scaledTotalSupply()` | Reclamation updates the market, checks permanent closure, then requires zero scaled supply. | Same calls; `updateState()` commits any projected scheduled closure. |

## Canonical build and verification

The [deployment script](../../script/deploy-kyc.py) uses this checkout's
`ir` profile with Foundry `v1.8.3`, Solc `0.8.25`, Cancun, `--via-ir` and 50,000 optimizer runs.
Use the unoptimized `default` profile for local tests only.

```sh
FOUNDRY_PROFILE=ir forge build --sizes \
  src/providers/KYCRegistry.sol \
  src/providers/KYCRoleProvider.sol \
  src/providers/KYCRoleProviderFactory.sol
```

| Contract | Runtime (`ir`) |
| --- | ---: |
| `KYCRegistry` | 8,609 B |
| `KYCRoleProvider` | 2,989 B |
| `KYCRoleProviderFactory` | 23,295 B |

Run the five KYC suites in both profiles.

```sh
FOUNDRY_PROFILE=default forge test --match-path 'test/providers/*.t.sol' --summary
FOUNDRY_PROFILE=ir forge test --match-path 'test/providers/*.t.sol' --summary
```

### Test the KYC release against v2.5

The v2.5 audit checkout supplies the markets and hooks. The KYC release supplies the interfaces,
flag definitions, test fixtures and compiled contracts. After building the `ir` artifacts above,
run these commands from the KYC release root.

```sh
V25_CHECKOUT="$(mktemp -d)/v2-protocol"
git fetch --no-tags origin audit/v2.5
git worktree add --detach "$V25_CHECKOUT" b695926cd1fe2141f0b9c737a27fafccc64a4b6c
git -C "$V25_CHECKOUT" submodule update --init --recursive

cp src/providers/IKYC*.sol src/providers/KYCFlags.sol "$V25_CHECKOUT/src/providers/"
cp test/providers/KYCMarketLifecycle.sol test/providers/KYCRoleProviderHooks.t.sol \
  compat/v2.5/test/providers/KYCRoleProviderMarketsV25.t.sol "$V25_CHECKOUT/test/providers/"
for contract in KYCRegistry KYCRoleProvider KYCRoleProviderFactory; do
  mkdir -p "$V25_CHECKOUT/ir-out/$contract.sol"
  cp "ir-out/$contract.sol/$contract.json" "$V25_CHECKOUT/ir-out/$contract.sol/"
done
```

The eight tests check the KYC runtime bytecode and constructor immutables, then exercise standard
and revolving markets, including slot reclamation after scheduled closure.

```sh
cd "$V25_CHECKOUT"
FOUNDRY_PROFILE=default forge build src test/mocks
KYC_V25_TEST_REGISTRY_ARTIFACT="ir-out/KYCRegistry.sol/KYCRegistry.json" \
KYC_V25_TEST_FACTORY_ARTIFACT="ir-out/KYCRoleProviderFactory.sol/KYCRoleProviderFactory.json" \
KYC_V25_TEST_PROVIDER_ARTIFACT="ir-out/KYCRoleProvider.sol/KYCRoleProvider.json" \
  FOUNDRY_PROFILE=default forge test --match-contract '^KYCRoleProvider(Hooks|MarketsV25)Test$' --summary
```
