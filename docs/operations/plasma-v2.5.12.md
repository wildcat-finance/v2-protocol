# Plasma mainnet · Wildcat v2.5.12

**Use only the updated Foundation package.** The [periodic replacement](../../deploy-ui/README.md#mainnet-periodic-replacement)
is finalized. Discard earlier activation files and check for any pending proposal
before signing. The replacement sets a minimum period of 24 hours and a minimum
withdrawal window of 8 hours.

**Deployed and KYC-approved. Foundation activation pending.** Labs deployed
on December 23, 2026 UTC (December 22 Pacific). At finalized block
[41030388](https://plasmascan.to/block/41030388) the Foundation Safe owned the ArchController,
the legacy factory held both registrations and neither new factory was registered.
All ten source listings matched on Plasmascan.

## Files for this deployment

| Use | File |
| --- | --- |
| Foundation proposal after Labs confirms readiness | [Instructions](../../deployments/plasma-mainnet/v2.5.12/FOUNDATION.txt) and [Transaction Builder JSON](../../deployments/plasma-mainnet/v2.5.12/wildcat-v2.5.12-plasma-periodic-activate.json) |
| Resume the ceremony and check the batch | [Record with all seven transaction hashes](../../deployments/plasma-mainnet/v2.5.12/wildcat-v2.5.12-plasma-periodic-record.json) |
| Stage the subgraph and SDK | [Contracts, start blocks, template hashes and fees](../../deployments/plasma-mainnet/v2.5.12/wildcat-v2.5.12-plasma-periodic-handoff.json) and [existing KYC deployments](../../deployments/plasma-mainnet/kyc-v2.json) |
| All seven finalized receipts and 18 runtime hashes | [Updated evidence ZIP](../../deployments/plasma-mainnet/ceremony-evidence/v2.5.12-9745-2026-12-23T09-06-47.885Z.zip) and [SHA-256](../../deployments/plasma-mainnet/ceremony-evidence/v2.5.12-9745-2026-12-23T09-06-47.885Z.zip.sha256) |
| Original six receipts and ten source listings | [Source verification ZIP](../../deployments/plasma-mainnet/ceremony-evidence/v2.5.12-9745-2026-12-23T06-20-27.684Z.zip) and [SHA-256](../../deployments/plasma-mainnet/ceremony-evidence/v2.5.12-9745-2026-12-23T06-20-27.684Z.zip.sha256) |

The record and handoff match the updated archive byte for byte. The seventh
transaction installed the new periodic store. The original archive preserves
the explorer results. The updated check did not resubmit the sources.
Archive the two Safe executions separately.

## Foundation activation

Confirm the parallel Plasma subgraph is synced and the SDK and app are staged.
Choose **Mainnets → Plasma mainnet** in the [ceremony](../../deploy-ui/README.md#mainnet-handoff-per-network).
Load the seven-receipt record, then use **Check a Safe file** on the activation
JSON. Recheck the network and exact file before proposal.

- Plasma mainnet · chain `9745` · gas in XPL
- Foundation Safe (3 of 5) · `0xC15bE5214978d1fc509ECdd4f9D5BC067C94D9Ae`
- Deployment digest · `0xce06a53433b45f8131c124851cd912e2918c842489a2db5a78982788020a61a5`
- Activation JSON Keccak-256 · `0x2e53635ec132904712710b1621cf3b6e876bb89d7b71f90ca9b64ae7adebb1be`

The Safe has the same address on Ethereum. Confirm **Plasma** in Safe and
chain `9745` in the JSON. An [owner or authorized proposer](https://help.safe.global/articles/1671337645-proposers)
imports only the activation file into [Safe Transaction Builder](https://help.safe.global/articles/4180673514-transaction-builder).
Submit all 12 calls as one batch with zero XPL value. Calls 1–6 configure the
standard factory. Calls 7–12 configure the revolving factory.

| Calls | Action |
| --- | --- |
| 1, 7 | Register each factory with the ArchController. |
| 2, 8 | Have each factory register itself as a controller. |
| 3–5, 9–11 | Add open, fixed and periodic templates in order. |
| 6, 12 | Approve the shared ERC-4626 wrapper factory for nuke protection. |

Calls 5 and 11 must both select `0x49dF75b83eFe5c15c62B62Fc4493306dBd2428F5`
with creation code hash
`0x5d78b0caeb9b3301e0f83a0e9d9b710f49f71bc4825803c273b3ba660b015950`.

Each template charges 500 bps of lender interest and zero origination fee.
The Plasma fee recipient is `0x437e0551892C2C9b06d3fFd248fe60572e08CD1A`.
Three owners approve the same proposal. Successful execution enables market
creation. The old factory stays registered. No ownership transfer is needed.

### If a check stops

The Plasma public RPC returned HTTP 429 during browser review. Wait before
retrying **Recheck network**. An RPC failure during review requires a fresh
read. Do not repeat a deployment or KYC approval to fix it. The Safe
[returns simulation data through a revert](https://docs.safe.global/reference-smart-account/transactions/simulateAndRevert).
Require a successful check of the exact file before proceeding.

To recheck receipts and deployed code from `deploy-ui/`, run the command below.
Set `PLASMA_RPC_URL` in the shell to use another Plasma mainnet endpoint for
this command. The browser uses its own endpoint. This receipt check writes a
new archive without publishing sources or submitting a transaction.

```sh
npm run verify:deployment -- "../deployments/plasma-mainnet/v2.5.12/wildcat-v2.5.12-plasma-periodic-record.json"
```

## Engineering handoff

### New contracts

| Contract | Address | Start block and receipt |
| --- | --- | ---: |
| `Wildcat4626WrapperFactory` | [`0x120D39a2E3749e233E58870EB78a2d2Cd0F090C4`](https://plasmascan.to/address/0x120D39a2E3749e233E58870EB78a2d2Cd0F090C4#code) | [41030065](https://plasmascan.to/tx/0x3c304ddf9836eaa6dd3586be8dc89d100ecb2776b12be1455f868b7424363f35) |
| `WildcatSanctionsSentinel` | [`0x00D5104E474B1280fDA53984B5341645c1307749`](https://plasmascan.to/address/0x00D5104E474B1280fDA53984B5341645c1307749#code) | [41030075](https://plasmascan.to/tx/0x30c273485db0376938264656eb7a25c941ca7f9c5f42d595297affb966d11b45) |
| `WildcatBorrowerIdentityRegistry` | [`0xED4c5E2C812919dEaF2600269f30574570098857`](https://plasmascan.to/address/0xED4c5E2C812919dEaF2600269f30574570098857#code) | [41030075](https://plasmascan.to/tx/0x30c273485db0376938264656eb7a25c941ca7f9c5f42d595297affb966d11b45) |
| `HooksFactory` | [`0xC614b543A77437807BDF3aF73694cFa4F8799e2C`](https://plasmascan.to/address/0xC614b543A77437807BDF3aF73694cFa4F8799e2C#code) | [41030084](https://plasmascan.to/tx/0x3dea52787683ea68d43a2f95dd31ca9e7dfbd6258f6fec4dfba93821e4093aeb) |
| `HooksFactoryRevolving` | [`0x724029b71b59530E6114A32E6b295fa1954B8C12`](https://plasmascan.to/address/0x724029b71b59530E6114A32E6b295fa1954B8C12#code) | [41030084](https://plasmascan.to/tx/0x3dea52787683ea68d43a2f95dd31ca9e7dfbd6258f6fec4dfba93821e4093aeb) |
| `AccessListRoleProviderFactory` | [`0x5987b1cdD6991ADC12f59B0B0B62F5ffC108c80c`](https://plasmascan.to/address/0x5987b1cdD6991ADC12f59B0B0B62F5ffC108c80c#code) | [41030096](https://plasmascan.to/tx/0x9c47d5af95408c054f27bbdd17ad3198ae8a154aadebd3d8ffb72bb3c4603948) |
| `MarketLensCore` | [`0x9669db74a5a7f3741DDff1Bc7D3aaf5EfEa3AEE1`](https://plasmascan.to/address/0x9669db74a5a7f3741DDff1Bc7D3aaf5EfEa3AEE1#code) | [41030096](https://plasmascan.to/tx/0x9c47d5af95408c054f27bbdd17ad3198ae8a154aadebd3d8ffb72bb3c4603948) |
| `MarketLensAggregator` | [`0x75CaBF763F1436D43147e99710BfB4EaC38Ac7EE`](https://plasmascan.to/address/0x75CaBF763F1436D43147e99710BfB4EaC38Ac7EE#code) | [41030096](https://plasmascan.to/tx/0x9c47d5af95408c054f27bbdd17ad3198ae8a154aadebd3d8ffb72bb3c4603948) |
| `MarketLensLive` | [`0x5eC0cFCC5984802c9ec02C31236f6cf84C0a1cA0`](https://plasmascan.to/address/0x5eC0cFCC5984802c9ec02C31236f6cf84C0a1cA0#code) | [41030096](https://plasmascan.to/tx/0x9c47d5af95408c054f27bbdd17ad3198ae8a154aadebd3d8ffb72bb3c4603948) |
| `MarketLens` | [`0x01CC4C9255bc3648afc0AA88F0e69c15b4BcB13b`](https://plasmascan.to/address/0x01CC4C9255bc3648afc0AA88F0e69c15b4BcB13b#code) | [41030096](https://plasmascan.to/tx/0x9c47d5af95408c054f27bbdd17ad3198ae8a154aadebd3d8ffb72bb3c4603948) |

Use `MarketLens` as the facade. Both hooks factories use the new sentinel and
borrower identity registry. The new sentinel reads the existing KYC registry.
Plasma has no earlier wrapper factory. The new factory's `v1Factory()` is zero.
The existing ArchController and SphereX engine remain in place.

### Creation-code storage

| Contract | Address | Start block and receipt |
| --- | --- | ---: |
| `OpenTermHooks` | [`0x4D4Fd5AA99bD5A8C03797C772A1a4ef4be7Cc3B8`](https://plasmascan.to/address/0x4D4Fd5AA99bD5A8C03797C772A1a4ef4be7Cc3B8#code) | [41030065](https://plasmascan.to/tx/0x3c304ddf9836eaa6dd3586be8dc89d100ecb2776b12be1455f868b7424363f35) |
| `WildcatMarketSecondary` | [`0xe3e7B4acBafF9Aa580EE18d9520b329b4e51fa2b`](https://plasmascan.to/address/0xe3e7B4acBafF9Aa580EE18d9520b329b4e51fa2b#code) | [41030065](https://plasmascan.to/tx/0x3c304ddf9836eaa6dd3586be8dc89d100ecb2776b12be1455f868b7424363f35) |
| `WildcatMarket` | [`0xB8526B9e3b2701847DEc2E8ef63c403D4caD3106`](https://plasmascan.to/address/0xB8526B9e3b2701847DEc2E8ef63c403D4caD3106#code) | [41030065](https://plasmascan.to/tx/0x3c304ddf9836eaa6dd3586be8dc89d100ecb2776b12be1455f868b7424363f35) |
| `PeriodicTermHooks` | [`0x49dF75b83eFe5c15c62B62Fc4493306dBd2428F5`](https://plasmascan.to/address/0x49dF75b83eFe5c15c62B62Fc4493306dBd2428F5#code) | [41037377](https://plasmascan.to/tx/0xa61169840aac4eb325e028af35b61ba545d5ef3f90d32ec5bd1ea1221deed4af) |
| `WildcatMarketRevolvingSecondary` | [`0xC9Ce0770637569f0F0BB1E5e807683f20791ACD7`](https://plasmascan.to/address/0xC9Ce0770637569f0F0BB1E5e807683f20791ACD7#code) | [41030075](https://plasmascan.to/tx/0x30c273485db0376938264656eb7a25c941ca7f9c5f42d595297affb966d11b45) |
| `WildcatMarketRevolving` | [`0x76Dc37816cF0D52d025C470396bd0E7bA473D48f`](https://plasmascan.to/address/0x76Dc37816cF0D52d025C470396bd0E7bA473D48f#code) | [41030075](https://plasmascan.to/tx/0x30c273485db0376938264656eb7a25c941ca7f9c5f42d595297affb966d11b45) |
| `FixedTermHooks` | [`0x10d7fc969d6fFEf01A0B3394C0932f3F944c1054`](https://plasmascan.to/address/0x10d7fc969d6fFEf01A0B3394C0932f3F944c1054#code) | [41030084](https://plasmascan.to/tx/0x3dea52787683ea68d43a2f95dd31ca9e7dfbd6258f6fec4dfba93821e4093aeb) |

These seven addresses hold creation code. The market entries identify the primary
and secondary stores for each market type. The handoff includes template addresses
and init-code hashes. The evidence records each verified runtime hash.

Use `PeriodicTermHooks` for indexing. The handoff retains
`SupersededPeriodicTermHooks` only to account for the unused eighth store.

### Existing sources

Retain the [historical start blocks](https://github.com/wildcat-finance/subgraph/blob/3f241081039d16c616c2308d780366817b4301d4/networks.json) when adding the new sources.
Keep the legacy factory and its markets indexed after retirement. Track both
sentinels by emitting address for independent overrides and escrows. Support
the [new rate units and event signatures](../integrations/events.md#market-creation)
alongside the historical events.

| Existing source | Address | Index from |
| --- | --- | ---: |
| ArchController | `0xdb2e0DE97d6d96aa56754635704a4273E0F348ae` | 1989721 |
| Legacy sanctions sentinel | `0x37064895ba2C1e269EAF7FF32564818d08903f5B` | 1989725 |
| Legacy v2 hooks factory | `0xB46bae25AC6D23148531ed1853a8881FD842E517` | 1989742 |

| Contract | Address | Start block and receipt |
| --- | --- | ---: |
| `KYCRegistry` | [`0x5F82bfF12Dff736055A0E1841996e31A7a6b5Fc3`](https://plasmascan.to/address/0x5F82bfF12Dff736055A0E1841996e31A7a6b5Fc3#code) | [40393631](https://plasmascan.to/tx/0xe727ec91c11fd91e8f71dc4626591f24bf3ed982b5e82af1c1ea82ee21b74135) |
| `KYCRoleProviderFactory` | [`0x95A68702fE2e413a2E007B7CD79BE0680eCC2fc8`](https://plasmascan.to/address/0x95A68702fE2e413a2E007B7CD79BE0680eCC2fc8#code) | [40393635](https://plasmascan.to/tx/0x01634bc1c31815f108cb282e43abaf434b0d3d4e1a4d6da38e2fcd157aa56ae0) |

Replay `RoleProviderDeployed` from block 40393635. The public Plasma RPC limited
log queries to 10,000 blocks per request during verification. At block 41030388
all five [policy providers](./kyc-v2.md#policy-providers) allowed new attachments.
The factory allowlist contained the old factory and both new factories.
Borrower-specific hooks authorizations remain separate.

| Existing policy | Provider | Deployment block and receipt |
| --- | --- | ---: |
| Accredited (US and Non-US) | `0xA8c8654d80075488b9875BeFd2917447e81936C9` | [40559157](https://plasmascan.to/tx/0x0ba8a07bc1c8b2e6d3f475ce799e24b23d9033ec1f73fb0d3ecca1761f5f4a91) |
| Non-US Institutional | `0x8F0768Dd21c80ddE204BFd627Fce3707F75D67A0` | [40559198](https://plasmascan.to/tx/0x4f71100798c4a6259cd79f7103addcadf295660215a7f972ec449842baeab81c) |
| US Institutional | `0x3131A2505440Ea3f1158c358242015355587C2ae` | [40559223](https://plasmascan.to/tx/0x67c3a391c6f6bf7dd828386288855466b6752134eaebf325a190b7b386a926da) |
| Non-US | `0x772B038cf3E0612d6E161260B0e267931c5C3D8f` | [40559251](https://plasmascan.to/tx/0x445c651ae7f65e3dc03623c6fe6a53dc992d5cf612c9765f76569a5503b10f3d) |
| US | `0xC3Fe61f3e0472CB4a21cEb1D4478813c58aF5D0a` | [40559268](https://plasmascan.to/tx/0x2f4a46382e593300d8d1e1f01d36d62e637807bfc48f5ce47b8887639ab2f33d) |

## Receipt trail

The deployer and KYC administrator `0xCa7007a75296b532Ce1606d9e130eAa849800Ca7` sent all
seven transactions. All finalized by [block 41040299](https://plasmascan.to/block/41040299).
They used 57,396,655 gas and cost 0.000000000568872906 XPL in total.

| Transaction | Block | Plasma receipt |
| --- | ---: | --- |
| Wrapper, open terms and standard market code | 41030065 | [`0x3c304ddf…363f35`](https://plasmascan.to/tx/0x3c304ddf9836eaa6dd3586be8dc89d100ecb2776b12be1455f868b7424363f35) |
| Sentinel, identity, original periodic store and revolving market code | 41030075 | [`0x30c27348…d11b45`](https://plasmascan.to/tx/0x30c273485db0376938264656eb7a25c941ca7f9c5f42d595297affb966d11b45) |
| Fixed terms and both hooks factories | 41030084 | [`0x3dea5278…093aeb`](https://plasmascan.to/tx/0x3dea52787683ea68d43a2f95dd31ca9e7dfbd6258f6fec4dfba93821e4093aeb) |
| Access lists and lens contracts | 41030096 | [`0x9c47d5af…603948`](https://plasmascan.to/tx/0x9c47d5af95408c054f27bbdd17ad3198ae8a154aadebd3d8ffb72bb3c4603948) |
| KYC approval for standard factory | 41030159 | [`0xabe52c5a…2c46e4`](https://plasmascan.to/tx/0xabe52c5a0085a07abf352210da35003c7cf459cc679db8c9f7217712e62c46e4) |
| KYC approval for revolving factory | 41030178 | [`0xacda8d80…b4ed5d`](https://plasmascan.to/tx/0xacda8d8013e1dadbdf6e8df12252cd315470fef80e17b6e6d6eba695eeb4ed5d) |
| Replacement periodic store | 41037377 | [`0xa6116984…eed4af`](https://plasmascan.to/tx/0xa61169840aac4eb325e028af35b61ba545d5ef3f90d32ec5bd1ea1221deed4af) |

[Verification checkout](https://github.com/wildcat-finance/v2-protocol/tree/c8f9fc0e6fef2177b41c0ae4b216c2af1191e5b9) ·
[Guardian report](../../audits/Guardian_Wildcat_v2.5_Audit.pdf)

## Returning after the Safe votes

1. Collect the mined Plasma transaction hash after activation. Recheck both
   factory and controller registrations, all six templates, both wrapper
   approvals and both KYC approvals. Confirm the indexer has passed the
   activation block before switching production.
2. Check both market types after cutover. Once Labs confirms retirement,
   open the [live local ceremony](../../deploy-ui/README.md#live-release) and
   [return to Plasma](http://127.0.0.1:5198/#retire/v2.5.12/9745/0xCa7007a75296b532Ce1606d9e130eAa849800Ca7/0xce06a53433b45f8131c124851cd912e2918c842489a2db5a78982788020a61a5/0x3c304ddf9836eaa6dd3586be8dc89d100ecb2776b12be1455f868b7424363f35/0x30c273485db0376938264656eb7a25c941ca7f9c5f42d595297affb966d11b45/0x3dea52787683ea68d43a2f95dd31ca9e7dfbd6258f6fec4dfba93821e4093aeb/0x9c47d5af95408c054f27bbdd17ad3198ae8a154aadebd3d8ffb72bb3c4603948/0xa61169840aac4eb325e028af35b61ba545d5ef3f90d32ec5bd1ea1221deed4af/0xabe52c5a0085a07abf352210da35003c7cf459cc679db8c9f7217712e62c46e4/0xacda8d8013e1dadbdf6e8df12252cd315470fef80e17b6e6d6eba695eeb4ed5d). This link needs the server on port 5198.
   If the origin changes, load the record instead. The link rechecks live state.
   Generate the separate two-call retirement file only after cutover. It removes
   the legacy v2 factory's controller-factory and controller registrations.
3. Use the [evidence verifier](../../deploy-ui/README.md#evidence-and-explorer-verification)
   with the mined transaction hash for each direct Safe execution. A proposal
   hash alone cannot verify execution. Retain the original Plasmascan archive.

From `deploy-ui/`, after activation, run the following in the same shell.

```sh
record="../deployments/plasma-mainnet/v2.5.12/wildcat-v2.5.12-plasma-periodic-record.json"
printf 'Plasma activation transaction hash > '
read -r activation
npm run verify:deployment -- "$record" --activation "$activation"
```

After retirement, record both executions together.

```sh
printf 'Plasma retirement transaction hash > '
read -r retirement
npm run verify:deployment -- "$record" --activation "$activation" --retirement "$retirement"
```

Keep each ZIP and checksum. Check `safe-executions.json` and confirm
`allReceiptsFinalized` is true in `finality.json`. Rerun with the same
transaction hashes if finality is pending.

## Fork rehearsal before the periodic replacement

This rehearsal used the original periodic store. The corrected activation batch
passed a separate Safe simulation against the deployed replacement.

Anvil forked Plasma at finalized block `41030388` on December 23, 2026 UTC.
The [rehearsal helper](../../deploy-ui/src/foundation/forkSafe.ts) used three local
`approveHash` transactions per round. The Foundation's live signing service and
wallets were outside this test.

| Check | Fork result |
| --- | --- |
| Activation | The exact JSON produced `ExecutionSuccess`. Both factories registered in both roles. |
| Configuration | Six templates with matching hashes and fees, two approvals of the same wrapper factory, KYC access retained and legacy factory still registered. |
| Market creation | A registered borrower created open, fixed and periodic USDT0 markets on both factories and one wrapper per market. |
| Lens | All six reads returned 5,003 interest units and 1,000 whole bps. The three revolving markets returned 1,001 commitment fee units. The standard markets reported no commitment fee. |
| Separate retirement | Only the legacy factory lost its two registrations. Four existing markets and all six test markets remained registered. The new lens still read the six test markets. |

Use mined Safe execution receipts to establish live activation and retirement.
