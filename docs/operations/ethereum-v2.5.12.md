# Ethereum mainnet · Wildcat v2.5.12

**Use only the updated Foundation package.** The [periodic replacement](../../deploy-ui/README.md#mainnet-periodic-replacement)
is finalized. Discard earlier activation files and check for any pending proposal
before signing. The replacement sets a minimum period of 24 hours and a minimum
withdrawal window of 8 hours.

**Deployed and KYC-approved. Foundation activation pending.** On December 22, 2026,
Labs deployed the contracts on chain `1` and approved both new factories
for shared KYC. At finalized block [26691112](https://etherscan.io/block/26691112)
the old factory still held both registrations. Neither new factory held either
registration. The Foundation Safe already owns the ArchController.

## Files for this deployment

| Use | File |
| --- | --- |
| Foundation proposal, once Labs confirms readiness | [Instructions](../../deployments/mainnet/v2.5.12/FOUNDATION.txt) and [Transaction Builder JSON](../../deployments/mainnet/v2.5.12/wildcat-v2.5.12-ethereum-periodic-activate.json) |
| Resume the ceremony and check the batch | [Record with all seven transaction hashes](../../deployments/mainnet/v2.5.12/wildcat-v2.5.12-ethereum-periodic-record.json) |
| Stage the subgraph and SDK | [Contracts, start blocks, template hashes and fees](../../deployments/mainnet/v2.5.12/wildcat-v2.5.12-ethereum-periodic-handoff.json) and [existing KYC deployments](../../deployments/mainnet/kyc-v2.json) |
| All seven finalized receipts and 18 runtime hashes | [Updated evidence ZIP](../../deployments/mainnet/ceremony-evidence/v2.5.12-1-2026-12-23T09-06-39.158Z.zip) and [SHA-256](../../deployments/mainnet/ceremony-evidence/v2.5.12-1-2026-12-23T09-06-39.158Z.zip.sha256) |
| Original six receipts and ten source listings | [Source verification ZIP](../../deployments/mainnet/ceremony-evidence/v2.5.12-1-2026-12-22T23-53-06.402Z.zip) and [SHA-256](../../deployments/mainnet/ceremony-evidence/v2.5.12-1-2026-12-22T23-53-06.402Z.zip.sha256) |

The record and handoff match the updated archive byte for byte. The seventh
transaction installed the new periodic store. The original archive preserves
the explorer results. The updated check did not resubmit the sources.
Archive the two Safe executions separately.

Keep the current
[aliases](../../deployments/mainnet/deployments.json) and [inventory](../../deployments/mainnet/factory-inventory.json)
for production until the cutover. Reconcile them against live state when switching.

## Foundation activation

Wait for Labs to confirm a parallel subgraph is synced and the SDK and app are
staged. Load the seven-receipt record in the [ceremony](../../deploy-ui/README.md#mainnet-handoff-per-network)
and use **Check a Safe file** on the registration JSON. The check rebuilds
and simulates the proposed calls against current chain state.

- Ethereum Safe (3 of 5) · `0xC15bE5214978d1fc509ECdd4f9D5BC067C94D9Ae`
- Deployment digest · `0x766a946b216ede1c8825b4088f79c4bbea87f5eee7d0d3a898500ff21e893895`
- Activation JSON Keccak-256 · `0x7259d9ebdda43f3d74d6d153f0c43d4139c75a572dbad7bc253dfdcc17c420ea`

An [authorized proposer or owner](https://help.safe.global/articles/1671337645-proposers)
imports only the activation JSON into [Safe Transaction Builder](https://help.safe.global/articles/4180673514-transaction-builder).
Use one batch of 12 calls with zero ETH value. Rows 1–6 configure the standard
factory. Rows 7–12 repeat the sequence for the revolving factory.

| Rows | Action |
| --- | --- |
| 1, 7 | Register the factory with the ArchController. |
| 2, 8 | Have the factory register itself as a controller. |
| 3–5, 9–11 | Add open, fixed and periodic terms in that order. |
| 6, 12 | Approve the new ERC-4626 wrapper factory for nuke protection. |

Calls 5 and 11 must both select `0xb3f7E7c1Da92b57251326f4FaDBEE5c7aD83ca6F`
with creation code hash
`0x5d78b0caeb9b3301e0f83a0e9d9b710f49f71bc4825803c273b3ba660b015950`.

Each template uses a protocol fee of 500 bps of lender interest, zero origination fee and
fee recipient `0x35A5D1bd68F3139971027b92c1eE9384A0708554`.
Three owners approve the same proposal. Successful execution enables market
creation. No ownership transfer or retirement is included.

### If a check stops

- Use the record linked above. Check for five deployment hashes and both
  KYC transaction hashes under `actions`.
- If a wallet reports a Safe simulation error, reload the saved ceremony and
  use **Check a Safe file**. Mainnet resume uses the public RPC. The Safe
  [returns the result through a revert](https://docs.safe.global/reference-smart-account/transactions/simulateAndRevert).
  Require a positive batch check before continuing.
- For missing historical receipts, rerun the local verifier against an archive
  RPC. The browser uses its own endpoint. From `deploy-ui/` the command below
  checks Ethereum and writes a new evidence archive without publishing sources.

```sh
MAINNET_RPC_URL=https://rpc.hinterlight.net/1 npm run verify:deployment -- \
  ../deployments/mainnet/v2.5.12/wildcat-v2.5.12-ethereum-periodic-record.json
```

## Engineering handoff

### New contracts

| Contract | Address | Start block and receipt |
| --- | --- | ---: |
| `Wildcat4626WrapperFactory` | [`0x114323309ad851b83466860713AB6752969E0A4e`](https://etherscan.io/address/0x114323309ad851b83466860713AB6752969E0A4e#code) | [26688994](https://etherscan.io/tx/0xc6ef05518c98ab720ce2c64e2abcbf97b2932d1aaf86a1599ee9bb0c936521db) |
| `WildcatSanctionsSentinel` | [`0x7bc69a8E7B4b9564AA5BE9DcAC122aCFC7b40a37`](https://etherscan.io/address/0x7bc69a8E7B4b9564AA5BE9DcAC122aCFC7b40a37#code) | [26688996](https://etherscan.io/tx/0xcf11bf190733de3564e944969b0f8e21cf93e65297f4f6fd3b3e797e75a47351) |
| `WildcatBorrowerIdentityRegistry` | [`0x7e52e2d7394E2e4Ab5f3f5c75C94B4E17B1B19e0`](https://etherscan.io/address/0x7e52e2d7394E2e4Ab5f3f5c75C94B4E17B1B19e0#code) | [26688996](https://etherscan.io/tx/0xcf11bf190733de3564e944969b0f8e21cf93e65297f4f6fd3b3e797e75a47351) |
| `HooksFactory` | [`0x1266447cd44AA9645CCd930d380c76606f823644`](https://etherscan.io/address/0x1266447cd44AA9645CCd930d380c76606f823644#code) | [26689000](https://etherscan.io/tx/0x091ceb45eb1b1b2ded4a9c501665656e467abdf50049988291e63b6310a2fbbe) |
| `HooksFactoryRevolving` | [`0xba1B53A23167645C959C3936Ca45b22a586C25ec`](https://etherscan.io/address/0xba1B53A23167645C959C3936Ca45b22a586C25ec#code) | [26689000](https://etherscan.io/tx/0x091ceb45eb1b1b2ded4a9c501665656e467abdf50049988291e63b6310a2fbbe) |
| `AccessListRoleProviderFactory` | [`0xE08426fee46bC9e35A19667838911d1519a26209`](https://etherscan.io/address/0xE08426fee46bC9e35A19667838911d1519a26209#code) | [26689004](https://etherscan.io/tx/0xc02c94bca19ff9f572c0be0accea35d44af50e84f608947a18651217dea42bb4) |
| `MarketLensCore` | [`0xA46cb15085694dA0B48A3C257B769b3e19a2aF65`](https://etherscan.io/address/0xA46cb15085694dA0B48A3C257B769b3e19a2aF65#code) | [26689004](https://etherscan.io/tx/0xc02c94bca19ff9f572c0be0accea35d44af50e84f608947a18651217dea42bb4) |
| `MarketLensAggregator` | [`0xb5f2Ee5Ac6B1b484Ee91f63683aF6df95C10CeF1`](https://etherscan.io/address/0xb5f2Ee5Ac6B1b484Ee91f63683aF6df95C10CeF1#code) | [26689004](https://etherscan.io/tx/0xc02c94bca19ff9f572c0be0accea35d44af50e84f608947a18651217dea42bb4) |
| `MarketLensLive` | [`0x3065528e3F124881f3f13cf84eb3FE7B78D76D89`](https://etherscan.io/address/0x3065528e3F124881f3f13cf84eb3FE7B78D76D89#code) | [26689004](https://etherscan.io/tx/0xc02c94bca19ff9f572c0be0accea35d44af50e84f608947a18651217dea42bb4) |
| `MarketLens` | [`0x86b376A79D9598bAABD664C4612F5e7C0a7a4ad8`](https://etherscan.io/address/0x86b376A79D9598bAABD664C4612F5e7C0a7a4ad8#code) | [26689004](https://etherscan.io/tx/0xc02c94bca19ff9f572c0be0accea35d44af50e84f608947a18651217dea42bb4) |

All ten source listings were confirmed on Etherscan. Use `MarketLens` as the
facade. Both hooks factories pin the new sentinel and borrower identity
registry. The sentinel reads the existing KYC registry. The new wrapper
factory keeps the v1 fallback.

### Creation-code storage

| Contract | Address | Start block and receipt |
| --- | --- | ---: |
| `OpenTermHooks` | [`0xE0E8107693f9d6b0D17178f16203Ce7A029B4152`](https://etherscan.io/address/0xE0E8107693f9d6b0D17178f16203Ce7A029B4152#code) | [26688994](https://etherscan.io/tx/0xc6ef05518c98ab720ce2c64e2abcbf97b2932d1aaf86a1599ee9bb0c936521db) |
| `WildcatMarketSecondary` | [`0x663F7b71A292A1e4a8D5F2D4A5668f48B821c268`](https://etherscan.io/address/0x663F7b71A292A1e4a8D5F2D4A5668f48B821c268#code) | [26688994](https://etherscan.io/tx/0xc6ef05518c98ab720ce2c64e2abcbf97b2932d1aaf86a1599ee9bb0c936521db) |
| `WildcatMarket` | [`0x21784bC74e110251C9c6C9b928C6DF47175bC699`](https://etherscan.io/address/0x21784bC74e110251C9c6C9b928C6DF47175bC699#code) | [26688994](https://etherscan.io/tx/0xc6ef05518c98ab720ce2c64e2abcbf97b2932d1aaf86a1599ee9bb0c936521db) |
| `PeriodicTermHooks` | [`0xb3f7E7c1Da92b57251326f4FaDBEE5c7aD83ca6F`](https://etherscan.io/address/0xb3f7E7c1Da92b57251326f4FaDBEE5c7aD83ca6F#code) | [26691845](https://etherscan.io/tx/0xb5127bc3772d30e6a034ac97149c6d6423fc29e1b9047333dda5afa2c5a05432) |
| `WildcatMarketRevolvingSecondary` | [`0x24B36bd3a1aCC97EAeE355E82958bF3Ec84E6a39`](https://etherscan.io/address/0x24B36bd3a1aCC97EAeE355E82958bF3Ec84E6a39#code) | [26688996](https://etherscan.io/tx/0xcf11bf190733de3564e944969b0f8e21cf93e65297f4f6fd3b3e797e75a47351) |
| `WildcatMarketRevolving` | [`0x8aB1163d81eC0e07593eB4F06231747a49EE6Cce`](https://etherscan.io/address/0x8aB1163d81eC0e07593eB4F06231747a49EE6Cce#code) | [26688996](https://etherscan.io/tx/0xcf11bf190733de3564e944969b0f8e21cf93e65297f4f6fd3b3e797e75a47351) |
| `FixedTermHooks` | [`0x1FEFCd68D976FA282a1cF2275c8dceF1AD988AF8`](https://etherscan.io/address/0x1FEFCd68D976FA282a1cF2275c8dceF1AD988AF8#code) | [26689000](https://etherscan.io/tx/0x091ceb45eb1b1b2ded4a9c501665656e467abdf50049988291e63b6310a2fbbe) |

These seven addresses hold creation code. The market entries identify the primary
and secondary code stores for each market type. Use the template addresses and
init-code hashes from the handoff. The archive records the verified bytes by
runtime hash.

Use `PeriodicTermHooks` for indexing. The handoff retains
`SupersededPeriodicTermHooks` only to account for the unused eighth store.

### Existing sources

Keep [historical indexing ranges](https://github.com/wildcat-finance/subgraph/blob/0134f75241ca6ae8178ed081bbee858c4acb04b7/networks.json)
when adding the new sources. The two sentinels have independent overrides
and escrows. Track each by its emitting address. Keep older factory events
and support the [new rate units and event signatures](../integrations/events.md#market-creation).
The v1 controller factory `0xFd31007613C9F671df6A8D4234901324986Bfd13`
stays registered throughout both Safe rounds.

| Existing source | Address | Index from |
| --- | --- | ---: |
| ArchController | `0xfEB516d9D946dD487A9346F6fee11f40C6945eE4` | 18686645 |
| Legacy sanctions sentinel | `0x437e0551892C2C9b06d3fFd248fe60572e08CD1A` | 18686645 |
| v2 hooks factory | `0xdd7dd3b5076Cf89440d05585FF56d246386207BE` | 21788182 |
| Collateral factory | `0xBdf64bd7Ea91A534445d06736a0f0E2a33FfA47c` | 23167811 |
| v1 wrapper factory | `0xEA6DE11f8F3F83c79bD9d8Db5517fCFDf2Bb148a` | 24750455 |

| Contract | Address | Start block and receipt |
| --- | --- | ---: |
| `KYCRegistry` | [`0x7f8C54c7eF1c549582Fd5f616777cE528c30eB34`](https://etherscan.io/address/0x7f8C54c7eF1c549582Fd5f616777cE528c30eB34#code) | [26638501](https://etherscan.io/tx/0xa06b234d4dccedae585d24ae744b7bebee75717393d91f9890f57229f73409d3) |
| `KYCRoleProviderFactory` | [`0x2C985cD00C07caFc9Ba47DF872933e89c73E5c5f`](https://etherscan.io/address/0x2C985cD00C07caFc9Ba47DF872933e89c73E5c5f#code) | [26638503](https://etherscan.io/tx/0xe17ac91ffb3e5f0f8039c4b3df4d22de054229543fbef8b93a56d58df88e7748) |

Replay `RoleProviderDeployed` from the policy factory's original start block.
All five [existing policy providers](./kyc-v2.md#policy-providers) allowed new attachments
at block 26691112. Both new factories and the legacy factory were allowlisted.
Borrower-specific hooks authorizations remain separate.

| Existing policy | Provider | Deployment block and receipt |
| --- | --- | ---: |
| Accredited (US and Non-US) | `0x6F4d1D741EA16Cb9759AbAC6C6d074aBecdb1841` | [26652235](https://etherscan.io/tx/0xcc2512aa749e9d668f4ba2f7c60fb744e525ff995ecd1e49f3ca96020dd7d0b9) |
| Non-US Institutional | `0x887b4bB70459Ceac3690bee75232dac3b4bF9225` | [26652238](https://etherscan.io/tx/0xb5b4527873bc6e12921f8202e721328e9ce924a6769b710d5b6d5ca42978dfae) |
| US Institutional | `0xE3200054761DD611621364Cb5F63bB7f8F6FBEE0` | [26652240](https://etherscan.io/tx/0xa4dc5c8702c43d3c2f91c76bb93da40f71f8dc064cfd0b004473a68fe0ddad01) |
| Non-US | `0x9B22A643117CBBf98332ccD681A5e012e00dDB6d` | [26652243](https://etherscan.io/tx/0xf6560bc570fdf8c16092d7667d265d7a11adf0a2f9e2e30ff99fd23608f76fbe) |
| US | `0xEDb6bEb43DC79E3b1FF7b158c138AA45A80150B2` | [26652245](https://etherscan.io/tx/0x44d460e7ad36441668201e6f30ca034ac56f737db1d985c95d05097495f9c39b) |

## Receipt trail

The deployer and KYC administrator `0xCa7007a75296b532Ce1606d9e130eAa849800Ca7` sent all
seven transactions. All finalized by [block 26692001](https://etherscan.io/block/26692001).
They used 57,402,899 gas and cost 0.031800715633504103 ETH in total.

| Transaction | Block | Ethereum receipt |
| --- | ---: | --- |
| Wrapper, open terms and standard market code | 26688994 | [`0xc6ef0551…6521db`](https://etherscan.io/tx/0xc6ef05518c98ab720ce2c64e2abcbf97b2932d1aaf86a1599ee9bb0c936521db) |
| Sentinel, identity, original periodic store and revolving market code | 26688996 | [`0xcf11bf19…a47351`](https://etherscan.io/tx/0xcf11bf190733de3564e944969b0f8e21cf93e65297f4f6fd3b3e797e75a47351) |
| Fixed terms and both hooks factories | 26689000 | [`0x091ceb45…a2fbbe`](https://etherscan.io/tx/0x091ceb45eb1b1b2ded4a9c501665656e467abdf50049988291e63b6310a2fbbe) |
| Access lists and lens contracts | 26689004 | [`0xc02c94bc…a42bb4`](https://etherscan.io/tx/0xc02c94bca19ff9f572c0be0accea35d44af50e84f608947a18651217dea42bb4) |
| KYC approval for standard factory | 26689016 | [`0xdac5fd23…d9aef7`](https://etherscan.io/tx/0xdac5fd23c738b8c793afd5f1da3fc0a8232c21893a3a5747925e941930d9aef7) |
| KYC approval for revolving factory | 26689017 | [`0x84c06866…8cdf77`](https://etherscan.io/tx/0x84c0686662e6a89f4ea8366acf92af1d2c44b720e37247a5e11adb470a8cdf77) |
| Replacement periodic store | 26691845 | [`0xb5127bc3…a05432`](https://etherscan.io/tx/0xb5127bc3772d30e6a034ac97149c6d6423fc29e1b9047333dda5afa2c5a05432) |

[Deployment checkout](https://github.com/wildcat-finance/v2-protocol/tree/95290f5da82cfe66f2779cb8388949e713fcd66a) ·
[Evidence commit](https://github.com/wildcat-finance/v2-protocol/commit/c8f9fc0e6fef2177b41c0ae4b216c2af1191e5b9) ·
[Guardian report](../../audits/Guardian_Wildcat_v2.5_Audit.pdf)

## Returning after the Safe votes

1. Collect the mined Ethereum execution transaction hash. Recheck the network.
   Confirm both factories have both registrations, six template registrations,
   two wrapper approvals and both KYC approvals. Check the indexer through the
   execution block before switching production.
2. Verify both market types after cutover. When Labs confirms retirement,
   reopen the [live local ceremony](../../deploy-ui/README.md#live-release)
   and [return to Ethereum](http://127.0.0.1:5198/#retire/v2.5.12/1/0xCa7007a75296b532Ce1606d9e130eAa849800Ca7/0x766a946b216ede1c8825b4088f79c4bbea87f5eee7d0d3a898500ff21e893895/0xc6ef05518c98ab720ce2c64e2abcbf97b2932d1aaf86a1599ee9bb0c936521db/0xcf11bf190733de3564e944969b0f8e21cf93e65297f4f6fd3b3e797e75a47351/0x091ceb45eb1b1b2ded4a9c501665656e467abdf50049988291e63b6310a2fbbe/0xc02c94bca19ff9f572c0be0accea35d44af50e84f608947a18651217dea42bb4/0xb5127bc3772d30e6a034ac97149c6d6423fc29e1b9047333dda5afa2c5a05432/0xdac5fd23c738b8c793afd5f1da3fc0a8232c21893a3a5747925e941930d9aef7/0x84c0686662e6a89f4ea8366acf92af1d2c44b720e37247a5e11adb470a8cdf77).
   The link requires the local server on port 5198. If the origin changed,
   load the saved record instead. Generate the retirement
   file only then. The separate two-call batch removes the old hooks factory's
   controller-factory and controller registrations. Keep its market history.
3. Archive each mined execution with the [evidence verifier](../../deploy-ui/README.md#evidence-and-explorer-verification).
   Use the Ethereum transaction hash for each direct Safe execution. A Safe
   proposal hash alone cannot verify execution. Keep the original source
   verification archive alongside the later receipt archives.

From `deploy-ui/`, after activation, run the following in the same shell.

```sh
record="../deployments/mainnet/v2.5.12/wildcat-v2.5.12-ethereum-periodic-record.json"
printf 'Ethereum activation transaction hash > '
read -r activation
npm run verify:deployment -- "$record" --activation "$activation"
```

After retirement, record both executions together.

```sh
printf 'Ethereum retirement transaction hash > '
read -r retirement
npm run verify:deployment -- "$record" --activation "$activation" --retirement "$retirement"
```

Keep the ZIP and matching checksum for each round. Check `safe-executions.json`
and wait for `finality.json` to show all receipts finalized. Rerun with the same
hashes if finality is pending.

## Fork rehearsal before the periodic replacement

This rehearsal used the original periodic store. The corrected activation batch
passed a separate Safe simulation against the deployed replacement.

Anvil forked Ethereum at finalized block `26691112` on December 23, 2026 UTC.
The [rehearsal helper](../../deploy-ui/src/foundation/forkSafe.ts) used three
local `approveHash` transactions per round. The Foundation's live signing
service and wallets were outside this test.

| Check | Fork result |
| --- | --- |
| Registration JSON | Exact file match. Safe emitted `ExecutionSuccess`. Both factories registered in both roles. |
| Configuration | Six templates with matching hashes and fees, two approvals of the same wrapper factory, KYC access retained, old factory still registered. |
| Market creation | A registered borrower created open, fixed and periodic WETH markets on both factories and one wrapper per market. |
| Lens | All six reads returned 5,003 interest units and 1,000 whole bps. The three revolving markets returned 1,001 commitment fee units. The standard markets reported no commitment fee. |
| Separate retirement | Only the old v2 factory lost its two registrations. The v1 controller factory, both new factories, 91 existing markets and six test markets remained registered. The new lens still read all six test markets. |

These results describe a local rehearsal. Use the two mined Safe execution
receipts for evidence of the actual activation and retirement.
