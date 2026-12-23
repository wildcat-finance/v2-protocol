# Sepolia · Wildcat v2.5.12

**Active on Sepolia, chain 11155111.** Labs completed all 18 transactions on
December 23, 2026 UTC (December 22 Pacific). Both factories were active at
[12394661](https://sepolia.etherscan.io/block/12394661). The 25 earlier factory registrations remain in place.
No further signature is required for this deployment.

## Live ceremony evidence

| Task | File |
| --- | --- |
| Resume or review the completed run | [Deployment record](../../deployments/sepolia/v2.5.12/wildcat-v2.5.12-sepolia-record.json) |
| Configure the SDK, app and subgraph | [Contracts, start blocks, template hashes and fees](../../deployments/sepolia/v2.5.12/wildcat-v2.5.12-sepolia-handoff.json) |
| Check the KYC configuration | [Shared deployment](../../deployments/sepolia/kyc-v2.json) and [five enabled policy providers](../../deployments/sepolia/v2.5.12/wildcat-v2.5.12-sepolia-kyc-providers.json) |
| Review legacy registrations | [Before and after, including all 27 factories](../../deployments/sepolia/v2.5.12/wildcat-v2.5.12-sepolia-registrations.json) |
| Check source verification | [Publication ZIP](../../deployments/sepolia/ceremony-evidence/v2.5.12-11155111-2026-12-23T06-43-59.049Z.zip) · [SHA-256](../../deployments/sepolia/ceremony-evidence/v2.5.12-11155111-2026-12-23T06-43-59.049Z.zip.sha256) |
| Check finalized receipts | [Finality ZIP](../../deployments/sepolia/ceremony-evidence/v2.5.12-11155111-2026-12-23T06-58-32.795Z.zip) · [SHA-256](../../deployments/sepolia/ceremony-evidence/v2.5.12-11155111-2026-12-23T06-58-32.795Z.zip.sha256) |

All ten Solidity listings showed **Exact Match** on Sepolia Etherscan.
The verifier also checked seven creation-code stores byte for byte.
The publication ZIP captured finalized block [12394592](https://sepolia.etherscan.io/block/12394592)
before the deployment, so its `allReceiptsFinalized` field is `false`.

The separate finality run confirmed **18 of 18 receipts finalized** at
checkpoint [12394684](https://sepolia.etherscan.io/block/12394684). It used the same record,
handoff, receipts and runtime hashes. Its `not-submitted` entries mean the
second run skipped source publication. Use `explorer.json` from the publication
ZIP for the ten verification results.

## Live configuration

| Role | Address |
| --- | --- |
| Labs deployer, KYC administrator and fee recipient | [`0xCa7007a75296b532Ce1606d9e130eAa849800Ca7`](https://sepolia.etherscan.io/address/0xCa7007a75296b532Ce1606d9e130eAa849800Ca7#code) |
| ArchController | [`0xC003f20F2642c76B81e5e1620c6D8cdEE826408f`](https://sepolia.etherscan.io/address/0xC003f20F2642c76B81e5e1620c6D8cdEE826408f#code) |
| Existing MockArchControllerOwner v2 | [`0x981f1Fb406bD7a8385f9373c08Ab4c832Ed0d508`](https://sepolia.etherscan.io/address/0x981f1Fb406bD7a8385f9373c08Ab4c832Ed0d508#code) |
| SphereX engine | [`0xCc65C2Ad8ab5b5c63489cfC77F782175E0c6A36e`](https://sepolia.etherscan.io/address/0xCc65C2Ad8ab5b5c63489cfC77F782175E0c6A36e#code) |
| Deployment batcher | [`0x9641d764fc13c8B624c04430C7356C1C7C8102e2`](https://sepolia.etherscan.io/address/0x9641d764fc13c8B624c04430C7356C1C7C8102e2#code) |

Both new factories registered as controller factories and controllers. Each
enabled open, fixed and periodic terms and approved the new wrapper factory
for nuke protection. Both use the new borrower identity registry and sanctions
sentinel. The sentinel reads the shared KYC registry. The existing owner helper
retained ownership of the ArchController and its SphereX admin and operator roles.

**All six template registrations charge 500 bps of interest and zero origination fee.**
The fixed-term `comment` in the handoff still mentions 1,000 bps. It is stale.
The numeric `protocolFeeBips` field and all six live reads agree on 500.
The archived handoff preserves the original bytes.

| Factory | Market creation code hash |
| --- | --- |
| HooksFactory | `0x16c89dbb3b663e8ed499987b16478f872a6cce292cf07dba01807e10abaa57e8` |
| HooksFactoryRevolving | `0x115940714669724786c90b00441ff6a271437c2317b2ef5489ec88431629efdd` |

## Addresses and start blocks

Use the `MarketLens` facade for reads. The deployment block links open the
creation transaction for each address.

| Contract | Address | First block |
| --- | --- | --- |
| Wildcat4626WrapperFactory | [`0xA3E98501daF81CA7E900219aF260eF9370c9bc91`](https://sepolia.etherscan.io/address/0xA3E98501daF81CA7E900219aF260eF9370c9bc91#code) | [12394632](https://sepolia.etherscan.io/tx/0x389eec80a78d2af6274e434fae0f4335bac1e249fff3a896ef2b6e035ce48204) |
| WildcatSanctionsSentinel | [`0x971592Ec86d70764097327DB56d87322EFE4D6Cf`](https://sepolia.etherscan.io/address/0x971592Ec86d70764097327DB56d87322EFE4D6Cf#code) | [12394634](https://sepolia.etherscan.io/tx/0x20434cf17d8cf550ab97b5f7a77ef1999c0484b4a1f6555b6b7b1add96f125a7) |
| WildcatBorrowerIdentityRegistry | [`0xe8B1F5c444B1E5000ed9F5f11de1846D97e924EA`](https://sepolia.etherscan.io/address/0xe8B1F5c444B1E5000ed9F5f11de1846D97e924EA#code) | [12394634](https://sepolia.etherscan.io/tx/0x20434cf17d8cf550ab97b5f7a77ef1999c0484b4a1f6555b6b7b1add96f125a7) |
| HooksFactory | [`0x390a76B321cC037762f2767D5596CB0967243D42`](https://sepolia.etherscan.io/address/0x390a76B321cC037762f2767D5596CB0967243D42#code) | [12394636](https://sepolia.etherscan.io/tx/0xcd0f1f18105d2af423c2c685656cd6fa846ba61391538045dbc97347cfbef995) |
| HooksFactoryRevolving | [`0xcd51758B17B37ec667dc204E4Ad572AA47a97100`](https://sepolia.etherscan.io/address/0xcd51758B17B37ec667dc204E4Ad572AA47a97100#code) | [12394636](https://sepolia.etherscan.io/tx/0xcd0f1f18105d2af423c2c685656cd6fa846ba61391538045dbc97347cfbef995) |
| AccessListRoleProviderFactory | [`0xD8c3b98200179c77eab851D03bC095Fdfc60e302`](https://sepolia.etherscan.io/address/0xD8c3b98200179c77eab851D03bC095Fdfc60e302#code) | [12394639](https://sepolia.etherscan.io/tx/0x905f236729a802356735003d47038a9a03c54e69c572dd125800435cbaec3c2b) |
| MarketLensCore | [`0x57d6dFAAaed9893cBa5216628CE7326095f9008b`](https://sepolia.etherscan.io/address/0x57d6dFAAaed9893cBa5216628CE7326095f9008b#code) | [12394639](https://sepolia.etherscan.io/tx/0x905f236729a802356735003d47038a9a03c54e69c572dd125800435cbaec3c2b) |
| MarketLensAggregator | [`0x9C185e25614ca9c13c39Fc46019cc8988C93Bd80`](https://sepolia.etherscan.io/address/0x9C185e25614ca9c13c39Fc46019cc8988C93Bd80#code) | [12394639](https://sepolia.etherscan.io/tx/0x905f236729a802356735003d47038a9a03c54e69c572dd125800435cbaec3c2b) |
| MarketLensLive | [`0xA6a4d0211d4f06936beb585555ECaeFF97A3a424`](https://sepolia.etherscan.io/address/0xA6a4d0211d4f06936beb585555ECaeFF97A3a424#code) | [12394639](https://sepolia.etherscan.io/tx/0x905f236729a802356735003d47038a9a03c54e69c572dd125800435cbaec3c2b) |
| MarketLens | [`0x7271b59DA69B93FA133bDca0eA0a2032e713bA01`](https://sepolia.etherscan.io/address/0x7271b59DA69B93FA133bDca0eA0a2032e713bA01#code) | [12394639](https://sepolia.etherscan.io/tx/0x905f236729a802356735003d47038a9a03c54e69c572dd125800435cbaec3c2b) |

### Creation-code stores

The factories use these stores to create markets and hooks. Each store has a runtime hash in `evidence.json`.

| Stored code | Address | First block |
| --- | --- | --- |
| OpenTermHooks | [`0x3D030D6A5B5dd26e8886a6f83806d6e7A0501E71`](https://sepolia.etherscan.io/address/0x3D030D6A5B5dd26e8886a6f83806d6e7A0501E71#code) | [12394632](https://sepolia.etherscan.io/tx/0x389eec80a78d2af6274e434fae0f4335bac1e249fff3a896ef2b6e035ce48204) |
| WildcatMarketSecondary | [`0xaA981796065ecf40f9d23Cd2A1C8fbEB76604A31`](https://sepolia.etherscan.io/address/0xaA981796065ecf40f9d23Cd2A1C8fbEB76604A31#code) | [12394632](https://sepolia.etherscan.io/tx/0x389eec80a78d2af6274e434fae0f4335bac1e249fff3a896ef2b6e035ce48204) |
| WildcatMarket | [`0x5Dfd6Db0E0d27b898841B248DB2c814474103fA3`](https://sepolia.etherscan.io/address/0x5Dfd6Db0E0d27b898841B248DB2c814474103fA3#code) | [12394632](https://sepolia.etherscan.io/tx/0x389eec80a78d2af6274e434fae0f4335bac1e249fff3a896ef2b6e035ce48204) |
| PeriodicTermHooks | [`0x515DBC494c12fCc042725B6a2781797c3FD931e3`](https://sepolia.etherscan.io/address/0x515DBC494c12fCc042725B6a2781797c3FD931e3#code) | [12394634](https://sepolia.etherscan.io/tx/0x20434cf17d8cf550ab97b5f7a77ef1999c0484b4a1f6555b6b7b1add96f125a7) |
| WildcatMarketRevolvingSecondary | [`0x0d4f53860F6A0C0D175252a126871446a258d5e0`](https://sepolia.etherscan.io/address/0x0d4f53860F6A0C0D175252a126871446a258d5e0#code) | [12394634](https://sepolia.etherscan.io/tx/0x20434cf17d8cf550ab97b5f7a77ef1999c0484b4a1f6555b6b7b1add96f125a7) |
| WildcatMarketRevolving | [`0x4BdE1dc912F7eF38e1C25B8809273a5b5D59790E`](https://sepolia.etherscan.io/address/0x4BdE1dc912F7eF38e1C25B8809273a5b5D59790E#code) | [12394634](https://sepolia.etherscan.io/tx/0x20434cf17d8cf550ab97b5f7a77ef1999c0484b4a1f6555b6b7b1add96f125a7) |
| FixedTermHooks | [`0xCfB6dEa2af9CAf80387d8E5f0908CBaA1ABB0572`](https://sepolia.etherscan.io/address/0xCfB6dEa2af9CAf80387d8E5f0908CBaA1ABB0572#code) | [12394636](https://sepolia.etherscan.io/tx/0xcd0f1f18105d2af423c2c685656cd6fa846ba61391538045dbc97347cfbef995) |

## Shared KYC deployment

The v2.5.12 factories use the standalone KYC pair below. The `hooksFactory` field
in `kyc-v2.json` identifies the original approved factory, [`0x10A64ABa0159720F8a23E1A552800CA4eb21576C`](https://sepolia.etherscan.io/address/0x10A64ABa0159720F8a23E1A552800CA4eb21576C#code).
The new pair joined it in this ceremony. The shared factory had three approvals
at block 12394661.

| Shared contract or policy provider | Address | First block |
| --- | --- | --- |
| KYCRegistry | [`0xE17f4C193818aE129D09d0e8Cb939B0d83C0E38A`](https://sepolia.etherscan.io/address/0xE17f4C193818aE129D09d0e8Cb939B0d83C0E38A#code) | [12345448](https://sepolia.etherscan.io/tx/0xd60372de18e03f6db56e1dc14c9aab825412a7cd20d1d27f5bf2b6a5fde1c3fe) |
| KYCRoleProviderFactory | [`0x47499004DB143bE8f18028446828d3A3526031C6`](https://sepolia.etherscan.io/address/0x47499004DB143bE8f18028446828d3A3526031C6#code) | [12345449](https://sepolia.etherscan.io/tx/0x00f1d2f535f2adcad702dd7a3cea17a9724da7449afe49879a83ff485b657b1d) |
| Accredited (US and Non-US) | [`0xa0DF20133B5E156B7EeC1026C706BAbCbf313519`](https://sepolia.etherscan.io/address/0xa0DF20133B5E156B7EeC1026C706BAbCbf313519#code) | [12357986](https://sepolia.etherscan.io/tx/0xad87e56cca568b32f10cbce67e158918acfe8c504ea86ef32a87e5863caff3b4) |
| Non-US Institutional | [`0xA2c2BAAFd17f45fF699Bd7f35fDBD2a316096929`](https://sepolia.etherscan.io/address/0xA2c2BAAFd17f45fF699Bd7f35fDBD2a316096929#code) | [12357989](https://sepolia.etherscan.io/tx/0x004830e257a74b3874c775942e71e2a0af3115c3581f4d7c39d149cfd1d54f5a) |
| US Institutional | [`0x18e9Eb47c8403Bb71cEf1d7DD9EE9A65E725B695`](https://sepolia.etherscan.io/address/0x18e9Eb47c8403Bb71cEf1d7DD9EE9A65E725B695#code) | [12357992](https://sepolia.etherscan.io/tx/0xe664fa1e07eacef7c6b125e187cb8c700fadda013239e7efb639ad8d4b3fb37a) |
| Non-US | [`0x2b2B454d7efc050Ece49307c1de749fA3B3633E3`](https://sepolia.etherscan.io/address/0x2b2B454d7efc050Ece49307c1de749fA3B3633E3#code) | [12357994](https://sepolia.etherscan.io/tx/0x769ea100a1ea2a41ccd6c29643f37ada9773629b9354ab9e5703863bfab85972) |
| US | [`0x7ac8928a8584AA34FE3376DCfB9DA640c5A15187`](https://sepolia.etherscan.io/address/0x7ac8928a8584AA34FE3376DCfB9DA640c5A15187#code) | [12357996](https://sepolia.etherscan.io/tx/0xefc7a8791d9d9be0309a421114504895003b66ce7f2e0a524eef9dbad367e535) |

## Indexing and legacy registrations

Keep the earlier data sources for historical events, including the previous
KYC pair, sentinel, wrappers and factories. Add the shared KYC pair from its
own deployment blocks and the new contracts from the blocks above. The
[new market events](../integrations/events.md#market-creation) carry interest
rates in 20 ppm units. Index the new event signatures alongside the old ones.
Track sanctions overrides and escrows separately for each emitting sentinel.

Selected existing start blocks come from the [v2.5.17 subgraph configuration](https://github.com/wildcat-finance/subgraph/blob/3f241081039d16c616c2308d780366817b4301d4/networks.json).
The new wrapper factory references the v1 fallback. Keep the v2.5.10 wrapper
factory as a separate historical source.

| Existing source | Address | Index from |
| --- | --- | --- |
| ArchController | [`0xC003f20F2642c76B81e5e1620c6D8cdEE826408f`](https://sepolia.etherscan.io/address/0xC003f20F2642c76B81e5e1620c6D8cdEE826408f#code) | [4796511](https://sepolia.etherscan.io/block/4796511) |
| Earlier sanctions sentinel | [`0xFBCE262eC835be5e6A458cE1722EeCe0E453316B`](https://sepolia.etherscan.io/address/0xFBCE262eC835be5e6A458cE1722EeCe0E453316B#code) | [4796511](https://sepolia.etherscan.io/block/4796511) |
| Wrapper v1 fallback | [`0x0566Fe57682164af689f1440cb3BCEedEe3bf843`](https://sepolia.etherscan.io/address/0x0566Fe57682164af689f1440cb3BCEedEe3bf843#code) | [10534112](https://sepolia.etherscan.io/block/10534112) |
| v2.5.10 wrapper | [`0x21017078c8f135b897D952d332FA4F29884dCccA`](https://sepolia.etherscan.io/address/0x21017078c8f135b897D952d332FA4F29884dCccA#code) | [12236590](https://sepolia.etherscan.io/block/12236590) |
| v2.5.10 standard | [`0xdE957747C5B2a6831C947ec0fB33031b09f9c1EA`](https://sepolia.etherscan.io/address/0xdE957747C5B2a6831C947ec0fB33031b09f9c1EA#code) | [12236595](https://sepolia.etherscan.io/block/12236595) |
| v2.5.10 revolving | [`0xbb18598f0dF5b1f039b236A6203aF640ca807893`](https://sepolia.etherscan.io/address/0xbb18598f0dF5b1f039b236A6203aF640ca807893#code) | [12236601](https://sepolia.etherscan.io/block/12236601) |
| v2.5.10 KYC registry | [`0x14CF89a3AB6D624236fc10B6c8148e5a845861D2`](https://sepolia.etherscan.io/address/0x14CF89a3AB6D624236fc10B6c8148e5a845861D2#code) | [12236617](https://sepolia.etherscan.io/block/12236617) |
| v2.5.10 KYC provider factory | [`0xA658f9c41a93BE2B2e75C0C759c6ee42777515E8`](https://sepolia.etherscan.io/address/0xA658f9c41a93BE2B2e75C0C759c6ee42777515E8#code) | [12236619](https://sepolia.etherscan.io/block/12236619) |

| On-chain count | [12394631](https://sepolia.etherscan.io/block/12394631) | [12394661](https://sepolia.etherscan.io/block/12394661) |
| --- | --- | --- |
| Controller factories | 25 | 27 |
| Controllers | 89 | 91 |
| Markets | 520 | 520 |
| Shared KYC factory approvals | 1 | 3 |

No registrations were removed. The snapshot records live flags for each
factory. One factory, [`0x2B7E815C4796c54B716F211D584D7c9DE6163Af7`](https://sepolia.etherscan.io/address/0x2B7E815C4796c54B716F211D584D7c9DE6163Af7#code), had no label in the prior
inventory. Identify it before any cleanup. Recheck current registrations
after the subgraph, SDK and app cutover before selecting any legacy addresses
for removal.

## Transaction log

The Labs EOA sent four deployment batches, two KYC approvals and twelve
registration and configuration transactions. Ten of the last twelve used
the existing owner helper. The EOA called each factory directly for its
controller registration. All 18 receipts succeeded, consuming 375,882,411 gas
and 0.019650537820820734 Sepolia ETH in total.

| Step | Block | Transaction |
| --- | --- | --- |
| Wrapper factory, open terms and standard market code | 12394632 | [`0x389eec80…e48204`](https://sepolia.etherscan.io/tx/0x389eec80a78d2af6274e434fae0f4335bac1e249fff3a896ef2b6e035ce48204) |
| Sentinel, identity registry, periodic terms and revolving code | 12394634 | [`0x20434cf1…f125a7`](https://sepolia.etherscan.io/tx/0x20434cf17d8cf550ab97b5f7a77ef1999c0484b4a1f6555b6b7b1add96f125a7) |
| Fixed terms and both hooks factories | 12394636 | [`0xcd0f1f18…bef995`](https://sepolia.etherscan.io/tx/0xcd0f1f18105d2af423c2c685656cd6fa846ba61391538045dbc97347cfbef995) |
| Access lists and lenses | 12394639 | [`0x905f2367…ec3c2b`](https://sepolia.etherscan.io/tx/0x905f236729a802356735003d47038a9a03c54e69c572dd125800435cbaec3c2b) |
| Approve KYC access · standard | 12394643 | [`0x9c7acb07…44bcba`](https://sepolia.etherscan.io/tx/0x9c7acb0701dfc20a9b8e791e711378b7267eead08af4f35a9b06cb8eb644bcba) |
| Approve KYC access · revolving | 12394645 | [`0x725c17d7…9af42b`](https://sepolia.etherscan.io/tx/0x725c17d7c9e0addd0220afb1b239d8b5265477568c35c3617289b924649af42b) |
| Register factory · standard | 12394647 | [`0xc6b64bc5…e5dce2`](https://sepolia.etherscan.io/tx/0xc6b64bc564657d441a7f7d36fa4658c43dd7d920f7931852fc968ef16ae5dce2) |
| Register controller · standard | 12394648 | [`0x813c6021…1b0767`](https://sepolia.etherscan.io/tx/0x813c6021af65e4bfcd902baf7463f9d05059597f3a81b21766ad4b4d1b1b0767) |
| Add open terms · standard | 12394649 | [`0x278da098…7d2714`](https://sepolia.etherscan.io/tx/0x278da098776780979d33d1b12703a3a15019523f3df9a837009071d1807d2714) |
| Add fixed terms · standard | 12394650 | [`0x64b63796…402508`](https://sepolia.etherscan.io/tx/0x64b63796a49881b60e7504cf36998684017df9b96cf14f5e8299f01fa9402508) |
| Add periodic terms · standard | 12394651 | [`0x15990a8c…797213`](https://sepolia.etherscan.io/tx/0x15990a8c15dc71fac7a9b4e4f3bafd62f95b6f0125110f1f67b419bb3e797213) |
| Approve wrapper protection · standard | 12394652 | [`0xebe0d136…3f2183`](https://sepolia.etherscan.io/tx/0xebe0d136476578775729ee0175e6fef6c9f2af1d4758a34149c9ef63b43f2183) |
| Register factory · revolving | 12394653 | [`0x9ed69c22…1897d3`](https://sepolia.etherscan.io/tx/0x9ed69c226f91d02cdec6d76d4dd852eaefdfaa61de580ff818e5f926661897d3) |
| Register controller · revolving | 12394654 | [`0xd85d270d…cbb42a`](https://sepolia.etherscan.io/tx/0xd85d270de7ade88cfecd3c99c041d69542595a66a668f3715221f3babdcbb42a) |
| Add open terms · revolving | 12394655 | [`0x0bb59059…5ca64a`](https://sepolia.etherscan.io/tx/0x0bb590592793f7495a512fe46e651d5daa53ae872e80203af2fc91aea45ca64a) |
| Add fixed terms · revolving | 12394657 | [`0x126ee60f…c44ce2`](https://sepolia.etherscan.io/tx/0x126ee60f584b20bef2d4192e0fbf536b63621b93af182629d94cd472c0c44ce2) |
| Add periodic terms · revolving | 12394659 | [`0x3ce15f93…1b995e`](https://sepolia.etherscan.io/tx/0x3ce15f939dd913afedc38300e0a269c044c862565376df05bb5199d5981b995e) |
| Approve wrapper protection · revolving | 12394661 | [`0x45d78880…fce258`](https://sepolia.etherscan.io/tx/0x45d788806e8a5ff7c899e00a056e702445905a2d95ba9620e55e7205d3fce258) |

## Verification details

The live checks at block 12394661 covered both registrations per factory,
the market and template hashes, template fees, KYC permissions, borrower
identity registry and wrapper approvals.

On an isolated fork of that block, all six factory and term combinations
created a market and wrapper. The checks covered registration, deployment
events, rate units, protocol fees and lens reads. The live market count
remained at 520 throughout the ceremony.

The verifier reported checkout `c8f9fc0e6fef2177b41c0ae4b216c2af1191e5b9`.
This deployment used a local change to Sepolia gas estimates for the four
deployment batches. It left the pinned release and testnet inputs unchanged.

| Input | Digest |
| --- | --- |
| Deployment record | `0x79475deb8e286dc9be483639b0a8216a0728e20e02e520883675f21629e19751` |
| release.json | `0xe39c091649c45b2d599fd26d4e58df50584cc3c4502943bb561b4a52bccdf45e` |
| testnets.json | `0x8c6abe2f1979c3789fc6b83ef6455c8273dde787d18165f3cee49129c53324cb` |

[Guardian v2.5 audit report](../../audits/Guardian_Wildcat_v2.5_Audit.pdf)

To recheck the receipts from the prepared [deployment UI](../../deploy-ui/README.md#evidence-and-explorer-verification)
checkout, run this from `deploy-ui/`. This command reads Sepolia and saves
a fresh archive locally without submitting transactions or publishing sources.

```sh
npm run verify:deployment -- ../deployments/sepolia/v2.5.12/wildcat-v2.5.12-sepolia-record.json
```
