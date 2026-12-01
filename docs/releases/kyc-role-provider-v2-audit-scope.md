# KYC role provider v2 audit scope

KYC v2 replaces the membership list. Keepers set lender flags, each provider checks one
immutable policy, and the factory tracks how many market slots a borrower has reserved.
The review covers seven Solidity files.

`audit/kyc-role-provider-v2` starts at `feat/kyc-v2` commit `02e527322eb067feddd12c4e836ab7140d791ac5`.
The feature diff starts at `develop` commit `91ce3715de0bc622f390a469199db39cbf0013a7`.
Pin the final report to the full audit-branch SHA you reviewed. [Feature diff](https://github.com/wildcat-finance/v2-protocol/compare/91ce3715de0bc622f390a469199db39cbf0013a7...02e527322eb067feddd12c4e836ab7140d791ac5)

## Contracts in scope

| File | Role | Lines | Physical SLOC | nSLOC |
| --- | --- | ---: | ---: | ---: |
| [IKYCRegistry.sol](../../src/providers/IKYCRegistry.sol) | Registry interface and bank types | 262 | 91 | 56 |
| [IKYCRoleProvider.sol](../../src/providers/IKYCRoleProvider.sol) | Policy provider interface | 65 | 14 | 9 |
| [IKYCRoleProviderFactory.sol](../../src/providers/IKYCRoleProviderFactory.sol) | Factory interface and slot types | 371 | 123 | 81 |
| [KYCFlags.sol](../../src/providers/KYCFlags.sol) | Flag schema and bit identifiers | 85 | 38 | 38 |
| [KYCRegistry.sol](../../src/providers/KYCRegistry.sol) | Lender flags and expiries | 376 | 216 | 189 |
| [KYCRoleProvider.sol](../../src/providers/KYCRoleProvider.sol) | Policy checks and credentials | 130 | 69 | 69 |
| [KYCRoleProviderFactory.sol](../../src/providers/KYCRoleProviderFactory.sol) | Policy deployment, hooks authorization, and slot accounting | 683 | 424 | 323 |
| **Total** | **7 files, 3 deployable contracts** | **1,972** | **975** | **765** |

V2 reuses the `KYCRoleProvider` name. The other six files are new. The registry and factory
inherit the two-step admin handoff from `ManagedRoleProvider` and `IManagedRoleProvider`.
Those two files are identical to their v1 versions. [V1 audit scope](https://github.com/wildcat-finance/v2-protocol/blob/25c94d78e1ce13f4b02404d6099828a273f53d81/docs/releases/kyc-role-provider-audit-scope.md)

Physical SLOC excludes blank lines and comments. The v1 counting tool also collapses multiline
headers for nSLOC. Line wrapping accounts for the difference between the feature commit
(757 nSLOC) and this checkout (765). Run the count from the repository root.

```sh
npx --yes --package solidity-code-metrics@0.0.28 solidity-code-metrics src/providers/*KYC*.sol
```

## Review focus

- **Lender flags.** Self-registration grants no flags. Only keepers can write them or set expiries.
  A required bit stays valid through its expiry timestamp. A forbidden bit blocks until a keeper clears it.
  Clearing a flag drops its expiry marker, so a later grant can't revive the old timestamp.
  A wallet can be pruned only when every bank is empty.
- **Policies.** Bank IDs must increase. Each bank must test at least one bit, and its required and
  forbidden masks can't overlap. The policy must require at least one bit overall. Its ID is
  `keccak256(abi.encode(policies))`, so changing the display name doesn't create a second policy.
  A lender must pass every bank in one provider. On hooks with two providers, either provider can approve the lender.
- **Credentials.** Anyone can call `meetsPolicy(account)`. Both credential entrypoints return zero
  unless the lender qualifies and the calling hooks have `approvedMarketCount > reclaimedMarketCount`.
  A successful lookup returns the current timestamp as a checked `uint32`. Reclaiming the last slot
  stops new credentials. A first authorization fully offset by closed markets grants none.
- **Borrower allowances.** The factory verifies new hooks through an allowlisted hooks factory and
  records the borrower who pays for the slots. Across that borrower's hooks, `usedSlots` must equal
  the sum of approved slots minus reclaimed slots. Multiple policies share the same ceiling.
  A migration moves only the unreclaimed slots and checks the new borrower's allowance.
- **Closed markets.** The factory looks up the market by index, calls `updateState()`, then checks
  `isClosed()`. Each market can be reclaimed once. If the hooks exceed their ceiling, a standalone
  reclaim covers the next excess market and leaves the borrower's `usedSlots` unchanged.
  `getHooksOverage` reports the excess. An allowance cut or removal of a hooks factory leaves
  existing slots active. Disabling a policy blocks new attachments through `createRoleProvider`.

## Trust and integration boundaries

The registry and factory each have their own administrator. The registry administrator appoints
keepers and needs a keeper grant to write flags. A keeper can change any lender's flags and
chooses the `sourceId` recorded in the event. Addresses, flags, expiries, and updates are public.
Identity records, upstream attestations, keeper software, and billing are outside this review.

The hooks borrower or administrator chooses providers and their credential TTLs. A positive TTL
can keep a cached approval valid after a lender loses a flag or the hooks lose their last slot.
With zero TTL, v2.0/v2.1 hooks can reuse an approval at the same block timestamp. V2.5 hooks
ask the provider again. Known lenders can still receive market tokens, queue withdrawals, and
claim under that market's rules. The market handles sanctions separately. [Hook compatibility and TTL](../hooks/kyc-role-provider.md#hook-compatibility-and-ttl)

The factory counts slots for its own providers. Other providers can read the public registry
directly. The factory trusts allowlisted Wildcat hooks factories to identify their hooks and
markets, and each market to report closure after updating its state. These existing contracts,
shared libraries, third-party dependencies, tests, deployment tooling, and apps are outside the seven-file scope.

## Sepolia deployment

To reproduce Sepolia, use release commit `02955b151f19f2b6487b90e720f81cabd6e8adca` and
its `deploy` profile. The seven audit files differ from the feature and release sources only in
comments and line wrapping. Compiling them with the release's pinned dependencies and settings
reproduces the creation and runtime bytecode of all three contracts.
The feature checkout uses a different `SafeCastLib`, so copying the optimizer settings alone
produces different provider and factory bytecode. [Release compiler settings](https://github.com/wildcat-finance/v2-protocol/blob/02955b151f19f2b6487b90e720f81cabd6e8adca/foundry.toml) · [Deployment inventory](https://github.com/wildcat-finance/v2-protocol/blob/576741f4bd6cb4eb5fc32a286d77fd0c2e259650/deployments/sepolia/v2.5.10.json)

| Contract | Sepolia address | Deployment block |
| --- | --- | ---: |
| `KYCRegistry` | `0x14CF89a3AB6D624236fc10B6c8148e5a845861D2` | 12,236,617 |
| `KYCRoleProviderFactory` | `0xA658f9c41a93BE2B2e75C0C759c6ee42777515E8` | 12,236,619 |
| `KYCRoleProvider` (first policy) | `0x22dD0601025292623e6bf3A98C5F3c82F3c02793` | 12,241,817 |

The registry and factory creation transactions match the release bytecode and encoded constructor
arguments. The factory deployed the first policy later. At each deployment block, the onchain
runtime matches the release build with its constructor immutables filled in. [Release receipts](https://github.com/wildcat-finance/v2-protocol/blob/576741f4bd6cb4eb5fc32a286d77fd0c2e259650/deployments/sepolia/receipts-v2.5.10.json) · [First policy transaction](https://sepolia.etherscan.io/tx/0x012ac16530891699a2c51717ed309a71c794c671e0f409b1c811a99b050a5ab9)

## Build and test

Use Foundry `v1.8.3` and Solc `0.8.25`. From the audit checkout, initialize the pinned dependencies and run the KYC suites in both profiles. [Foundry setup](../../TESTS.md)

```sh
git submodule update --init --recursive
FOUNDRY_PROFILE=default forge test --match-path 'test/providers/*.t.sol' --summary
FOUNDRY_PROFILE=ir forge test --match-path 'test/providers/*.t.sol' --summary
```

| Suite | Coverage | Passed per profile |
| --- | --- | ---: |
| [KYCRegistryTest](../../test/providers/KYCRegistry.t.sol) | Keeper writes, bank updates, expiry, and pruning | 15 |
| [KYCRoleProviderTest](../../test/providers/KYCRoleProvider.t.sol) | Policy validation, eligibility, and caller-gated credentials | 9 |
| [KYCRoleProviderFactoryTest](../../test/providers/KYCRoleProviderFactory.t.sol) | Catalog, authorization, slot accounting, migration, and reclamation | 23 |
| [KYCRoleProviderHooksTest](../../test/providers/KYCRoleProviderHooks.t.sol) | Hook attachment, multiple policies, caching, and allowances | 5 |
| [KYCRoleProviderMarketsTest](../../test/providers/KYCRoleProviderMarkets.t.sol) | v2.0/v2.1 open- and fixed-term markets and slot reuse | 4 |
| **Total** | **No failures or skips in either profile** | **56** |

The v2.5 run uses the Sepolia release source in a local EVM. Five hooks tests and three market
tests exercise standard and revolving markets. All eight passed with the feature `ir` artifacts
and again with the release `deploy` artifacts. [Reproduction steps](../hooks/kyc-role-provider.md#test-both-builds-against-v25) · [v2.5 market tests](../../compat/v2.5/test/providers/KYCRoleProviderMarketsV25.t.sol)
