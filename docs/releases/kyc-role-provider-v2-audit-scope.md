# KYC role provider v2 audit scope

KYC v2 replaces the v1 membership list with bitmask-backed lender flags. Keepers write flags to a
shared registry, each provider evaluates one immutable policy against it, and the factory tracks
how many market slots each borrower has reserved.

Seven Solidity files (767 nSLOC) are in scope. For the full design and operational details, see
the [provider spec](../hooks/kyc-role-provider.md).

- **Audit branch:** `audit/kyc-role-provider-v2` (branched from `feat/kyc-v2` at `02e527322eb067feddd12c4e836ab7140d791ac5`)
- **Remediation branch:** `audit/kyc-role-provider-v2-remediations` (branched from the audit target at `5ce5f1d671e8c8a7f7f9e900dd68f9f4088fb504`)
- **Feature diff:** [`develop` (`91ce3715`) -> `feat/kyc-v2` (`02e52732`)](https://github.com/wildcat-finance/v2-protocol/compare/91ce3715de0bc622f390a469199db39cbf0013a7...02e527322eb067feddd12c4e836ab7140d791ac5)
- **Report target:** pin the final report to the full remediation-branch commit SHA you reviewed

## Contracts in scope

| File | Role | Lines | Physical SLOC | nSLOC |
| --- | --- | ---: | ---: | ---: |
| [IKYCRegistry.sol](../../src/providers/IKYCRegistry.sol) | Registry interface and bank types | 262 | 91 | 56 |
| [IKYCRoleProvider.sol](../../src/providers/IKYCRoleProvider.sol) | Policy provider interface | 65 | 14 | 9 |
| [IKYCRoleProviderFactory.sol](../../src/providers/IKYCRoleProviderFactory.sol) | Factory interface and slot types | 375 | 125 | 82 |
| [KYCFlags.sol](../../src/providers/KYCFlags.sol) | Flag schema and bit identifiers | 85 | 38 | 38 |
| [KYCRegistry.sol](../../src/providers/KYCRegistry.sol) | Lender flags and expiries | 376 | 216 | 189 |
| [KYCRoleProvider.sol](../../src/providers/KYCRoleProvider.sol) | Policy checks and credentials | 130 | 69 | 69 |
| [KYCRoleProviderFactory.sol](../../src/providers/KYCRoleProviderFactory.sol) | Policy deployment, hooks auth, and slot accounting | 689 | 426 | 324 |
| **Total** | **7 files, 3 deployable contracts** | **1,982** | **979** | **767** |

V2 reuses the `KYCRoleProvider` filename; the other six files are new. `KYCRegistry` and
`KYCRoleProviderFactory` inherit two-step admin handoff from `ManagedRoleProvider` and
`IManagedRoleProvider`, which haven't changed since the
[v1 audit scope](https://github.com/wildcat-finance/v2-protocol/blob/25c94d78e1ce13f4b02404d6099828a273f53d81/docs/releases/kyc-role-provider-audit-scope.md).

Physical SLOC drops blanks and comments. `solidity-code-metrics@0.0.28` (same tool as v1) also
collapses multiline headers for nSLOC; line wrapping accounts for the difference between the feature
commit (757) and this checkout (767):

```sh
npx --yes --package solidity-code-metrics@0.0.28 solidity-code-metrics src/providers/*KYC*.sol
```

## Review focus

### Lender flags (`KYCRegistry`)

- Self-registration via `register()` grants no flags; only keepers can write flags or set expiries.
- Required bits stay valid through their expiry timestamp (`block.timestamp <= expiresAt`).
  Forbidden bits ignore expiry and keep blocking until a keeper clears them.
- Clearing a flag drops its expiry marker so a later grant can't revive an old timestamp.
- A wallet can only be pruned once every bank is empty.

### Policies (`KYCRoleProvider`, `KYCRoleProviderFactory`)

- Bank IDs must be strictly increasing, each bank must test at least one bit with disjoint required
  and forbidden masks, and the policy needs at least one required bit overall.
- Policies deduplicate on `keccak256(abi.encode(policies))`, so changing the display name won't
  deploy a second contract.
- A lender must pass every bank inside one provider. On hooks with two providers attached, either
  provider can approve the lender.

### Credentials (`KYCRoleProvider`)

- Anyone can call `meetsPolicy(account)`.
- `getCredential` and `validateCredential` return zero unless the lender qualifies and the calling
  hooks instance has an unreclaimed slot (`approvedMarketCount > reclaimedMarketCount`).
- Valid lookups return `block.timestamp` as a checked `uint32` (reverting past `type(uint32).max`).
- Reclaiming the last slot stops new credentials only after each reclaimed market has zero scaled
  supply. A first authorization fully offset by such markets grants none.

### Borrower allowances (`KYCRoleProviderFactory`)

- New hooks are verified through an allowlisted hooks factory, and the factory pins the borrower
  paying for those slots.
- Across each borrower's hooks, `usedSlots` must equal the sum of
  `approvedMarketCount - reclaimedMarketCount`.
- Multiple policies attached to the same hooks share one slot ceiling.
- Migrating a hooks borrower moves only the unreclaimed slots and checks the new borrower's
  allowance.

### Closed markets and reclamation (`KYCRoleProviderFactory`)

- Reclamation looks up the market by index, calls `updateState()`, checks `isClosed()`, then requires
  `scaledTotalSupply() == 0`. Each market can only be reclaimed once.
- Paid-but-unclaimed withdrawals do not pin a slot: payment burns the scaled supply, and later claim
  execution is not credential-gated. A holder who never queues can pin it; the administrator can
  grant additional borrower allowance for a replacement market.
- When deployed markets exceed the ceiling, a standalone reclaim rolls that slot onto the next
  uncovered market and leaves `usedSlots` unchanged; `getHooksOverage` reports the excess.
- Cutting an allowance or removing a hooks factory leaves existing slots active. Disabling a policy
  only blocks new attachments through `createRoleProvider`.

## Trust and integration boundaries

### Roles and public data

- **Separate admins:** the registry and factory have independent administrators. The registry admin
  appoints keepers, but still needs a keeper grant to write flags.
- **Trusted keepers:** a keeper can modify any lender's flags and picks the `sourceId` emitted on
  `BankUpdated`.
- **Public state:** wallet addresses, flags, expiries, and events are all public onchain. Identity
  records, upstream attestations, keeper services, and billing are outside this review.

### Hook caching and known lenders

- The hooks borrower or admin chooses which providers to attach and what TTL to set. A positive TTL
  lets a cached approval outlive a cleared flag or a reclaimed last slot.
- At zero TTL, v2.0/v2.1 hooks can still reuse an approval within the same block timestamp; v2.5
  hooks re-query the provider every time.
- Once a lender is known on a market, losing KYC doesn't block receiving market tokens, queueing
  withdrawals, or claiming under that market's rules. Sanctions stay separate on the market. See
  [hook compatibility and TTL](../hooks/kyc-role-provider.md#hook-compatibility-and-ttl).

### Out of scope

- **Custom providers:** the factory only tracks slots for its own providers; any custom provider
  can read `KYCRegistry` directly.
- **Trusted Wildcat dependencies:** the factory trusts allowlisted hooks factories to identify
  their hooks and markets, and trusts each market to report closure and scaled supply accurately
  after `updateState()`.
- **Everything outside the seven files:** existing protocol contracts, shared libraries, third-party
  dependencies, tests, deploy tooling, and apps are out of scope.

## Pre-remediation Sepolia deployment

These immutable Sepolia contracts predate the zero-supply reclaim gate. They remain useful for
bytecode provenance but must not be promoted as the remediated production artifact.

| Contract | Sepolia address | Deployment block |
| --- | --- | ---: |
| `KYCRegistry` | `0x14CF89a3AB6D624236fc10B6c8148e5a845861D2` | 12,236,617 |
| `KYCRoleProviderFactory` | `0xA658f9c41a93BE2B2e75C0C759c6ee42777515E8` | 12,236,619 |
| `KYCRoleProvider` (first policy) | `0x22dD0601025292623e6bf3A98C5F3c82F3c02793` | 12,241,817 |

- **Reproducing the build:** check out release commit `02955b151f19f2b6487b90e720f81cabd6e8adca`
  and compile with its `deploy` profile
  ([compiler settings](https://github.com/wildcat-finance/v2-protocol/blob/02955b151f19f2b6487b90e720f81cabd6e8adca/foundry.toml),
  [deployment inventory](https://github.com/wildcat-finance/v2-protocol/blob/576741f4bd6cb4eb5fc32a286d77fd0c2e259650/deployments/sepolia/v2.5.10.json)).
- **Remediated source:** the audit checkout and the v2.5 release source now intentionally differ
  from this deployment. Apply
  [`compat/v2.5/zero-supply-reclaim.patch`](../../compat/v2.5/zero-supply-reclaim.patch) to the
  pinned release checkout before building the v2.5 artifact.
- **Dependency gotcha:** don't just copy the optimizer settings onto this checkout. The feature
  branch uses a different `SafeCastLib`, which changes provider and factory bytecode.
- **Onchain match:** the registry and factory creation transactions in the
  [release receipts](https://github.com/wildcat-finance/v2-protocol/blob/576741f4bd6cb4eb5fc32a286d77fd0c2e259650/deployments/sepolia/receipts-v2.5.10.json)
  match the release bytecode and constructor args; the factory deployed the
  [first policy](https://sepolia.etherscan.io/tx/0x012ac16530891699a2c51717ed309a71c794c671e0f409b1c811a99b050a5ab9)
  later. At each deployment block, onchain runtime matches the release build with its constructor
  immutables filled in.

## Build and test

Requires Foundry `v1.8.3` and Solc `0.8.25` (see [Foundry setup](../../TESTS.md)). From the audit
checkout, initialize submodules and run the KYC suites in both profiles:

```sh
git submodule update --init --recursive
FOUNDRY_PROFILE=default forge test --match-path 'test/providers/*.t.sol' --summary
FOUNDRY_PROFILE=ir forge test --match-path 'test/providers/*.t.sol' --summary
```

| Suite | Coverage | Passed per profile |
| --- | --- | ---: |
| [KYCRegistryTest](../../test/providers/KYCRegistry.t.sol) | Keeper writes, bank updates, expiry, and pruning | 15 |
| [KYCRoleProviderTest](../../test/providers/KYCRoleProvider.t.sol) | Policy validation, eligibility, and caller-gated credentials | 9 |
| [KYCRoleProviderFactoryTest](../../test/providers/KYCRoleProviderFactory.t.sol) | Catalog, authorization, slot accounting, migration, and reclamation | 24 |
| [KYCRoleProviderHooksTest](../../test/providers/KYCRoleProviderHooks.t.sol) | Hook attachment, multiple policies, caching, and allowances | 5 |
| [KYCRoleProviderMarketsTest](../../test/providers/KYCRoleProviderMarkets.t.sol) | v2.0/v2.1 open- and fixed-term markets and slot reuse | 4 |
| **Total** | **No failures or skips in either profile** | **57** |

### v2.5 compatibility

Five hooks tests and three
[v2.5 market tests](../../compat/v2.5/test/providers/KYCRoleProviderMarketsV25.t.sol) run against the
patched v2.5.10 release source in a local EVM, covering standard and revolving markets. All eight
passed with the feature `ir` artifacts and again with the patched release `deploy` artifacts; see the
[reproduction steps](../hooks/kyc-role-provider.md#test-both-builds-against-v25) to run both sets.
