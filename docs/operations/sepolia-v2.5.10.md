# Sepolia v2.5.10 activation

## Live ceremony evidence

On November 29, 2026, the executor deployed 16 contracts and made 12 registration
and approval calls on Sepolia (chain `11155111`). The transactions span blocks
`12236590` through `12236644`.

| KYC contract | Sepolia address | Deployment block |
| --- | --- | ---: |
| `KYCRegistry` | `0x14CF89a3AB6D624236fc10B6c8148e5a845861D2` | `12236617` |
| `KYCRoleProviderFactory` | `0xA658f9c41a93BE2B2e75C0C759c6ee42777515E8` | `12236619` |

- The live archive preserves the original wallet export, locked packet, preflight
  and post-activation reports, reconciled inventory and release handoff.
  [Live ceremony ZIP](../../deployments/sepolia/ceremony-evidence/wildcat-v2.5.10-sepolia-live-ceremony-evidence-2026-11-29.zip) · [SHA-256](../../deployments/sepolia/ceremony-evidence/wildcat-v2.5.10-sepolia-live-ceremony-evidence-2026-11-29.zip.sha256)
- Sepolia finalized all 28 transactions by block `12236645`. The receipts
  include block hashes and event logs in plan order.
  [Transaction receipts](../../deployments/sepolia/receipts-v2.5.10.json)
- The wallet rehearsal archive contains the wallet export for all 28 Anvil
  transactions, the rehearsal packet and its acceptance record. The fork was
  pinned at Sepolia block `12236555`. [Wallet rehearsal ZIP](../../deployments/sepolia/ceremony-evidence/wildcat-v2.5.10-sepolia-fork-wallet-rehearsal-2026-11-29.zip) · [SHA-256](../../deployments/sepolia/ceremony-evidence/wildcat-v2.5.10-sepolia-fork-wallet-rehearsal-2026-11-29.zip.sha256)

The handoff records the canonical factory and lens addresses, their start
blocks and both hooks factories approved by the KYC factory at deployment.
[Release handoff](../../deployments/sepolia/handoff-v2.5.10.md) · [Handoff JSON](../../deployments/sepolia/handoff-v2.5.10.json)

## Start the rehearsal

From the v2.5.10 protocol checkout, select the release config in the terminal
you'll use for the ceremony.

```sh
export SEPOLIA_REPLACEMENT_CONFIG=deployments/sepolia/v2.5.10.json
jq -er '.release' "$SEPOLIA_REPLACEMENT_CONFIG"
```

Confirm `v2.5.10`, then start at **Run the checks** in the ceremony checklist.
It covers the wallet rehearsal on a pinned Sepolia fork, live signing, receipt
verification and inventory finalization. The executor for both packets is
`0xCa7007a75296b532Ce1606d9e130eAa849800Ca7`.
[Ceremony checklist](../../script/deploy/CEREMONY_CHECKLIST.md#2-run-the-checks)

| Wallet packet | Chain ID | Cards | Fingerprint |
| --- | ---: | ---: | --- |
| Anvil fork | 31337 | 28 | `3F4D-BF31-8E6E` |
| Sepolia | 11155111 | 28 | `4257-60B9-95B8` |

The Sepolia digest is recorded alongside the packet.
[Live packet](../../deployments/sepolia/ceremony-v2.5.10-eoa.json) · [Digest](../../deployments/sepolia/ceremony-v2.5.10-eoa.digest.txt)

## Deployment scope

The baseline is the finalized v2.5.9 inventory and receipts. The v2.5.10
contracts are built from `02955b151f19f2b6487b90e720f81cabd6e8adca` with the
`deploy` profile. The plan keeps the existing ArchController, authority helper,
sanctions sentinel, borrower identity registry, access-list provider factory
and legacy wrapper fallback.
[v2.5.9 handoff](../../deployments/sepolia/handoff-v2.5.9.json) · [Receipts](../../deployments/sepolia/receipts-v2.5.9.json) · [Release config](../../deployments/sepolia/v2.5.10.json)

The new factory generation includes both Guardian remediation rounds deployed
in v2.5.9 and the GA-13 through GA-23 changes in v2.5.10.
[Release changes](../releases/README.md)

The first 16 cards deploy the wrapper factory, four bytecode stores for the two
market implementations, both hooks factories, three hook template stores, the
lens and its three helpers, then `KYCRegistry` and `KYCRoleProviderFactory`.
The registry starts with no keepers. The policy factory receives the new registry
and both new hooks factory addresses from the preceding receipts. The executor
is the initial administrator of both KYC contracts.

The last 12 cards register the two hooks factories as factories and controllers,
add the open, fixed and periodic templates to each, and approve the new wrapper
factory for nuke protection on both. Ten calls go through the existing authority
helper. Each hooks factory registers itself as a controller through its own
`registerWithArchController()` call. Existing factory generations retain
their registration and indexing status. For a wrapper already deployed on a
v2.5.9 market, read `registeredWrapper()` on that market or query its original
wrapper factory.
[Activation plan](../../deployments/sepolia/plan-v2.5.10.json) · [Impact report](../../deployments/sepolia/impact-v2.5.10.json)

## Finalize and activate policies

After live signing, run `stage finalize-activation` and `stage finalize-inventory`
from the checklist. Finalization checks the KYC administrators, registry binding
and both approved hooks factories. The handoff records the registry and factory
addresses, deployment transactions and start blocks for downstream consumers.
The v2.5.9 membership pilot keeps its versioned address in the deployment history.

After finalization the factory administrator can deploy or reuse a policy
provider. The hooks administrator attaches it when a market needs that policy,
and an authorized keeper writes the lender's flags.
[Demo market setup](./sepolia-kyc-v2.md#activate-a-demo-market)

## Rebuild the packet

From the checkout and terminal above, rebuild and validate both packets.

```sh
export FOUNDRY_PROFILE=deploy
node scripts/sepolia-v2-5-fix-rotation.js generate
node scripts/sepolia-v2-5-fix-rotation.js validate
node scripts/sepolia-v2-5-fix-rotation.js generate-rehearsal
```
