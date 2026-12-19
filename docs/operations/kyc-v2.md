# KYC v2 deployments

Use the existing registry, KYC factory and policy providers for v2.5. The
[`Lender_Registry` release](https://github.com/wildcat-finance/v2-protocol/tree/45e42af930f4dffc2603c17a4480bc826a431900)
records the registry and factory deployments. The network links below give
the source commit, initial roles and transaction hashes.

## Registry and factory

| Network | Chain ID | Registry | KYC factory |
| --- | ---: | --- | --- |
| [Ethereum](../../deployments/mainnet/kyc-v2.json) | 1 | `0x7f8C54c7eF1c549582Fd5f616777cE528c30eB34` | `0x2C985cD00C07caFc9Ba47DF872933e89c73E5c5f` |
| [Plasma](../../deployments/plasma-mainnet/kyc-v2.json) | 9745 | `0x5F82bfF12Dff736055A0E1841996e31A7a6b5Fc3` | `0x95A68702fE2e413a2E007B7CD79BE0680eCC2fc8` |
| [Sepolia](../../deployments/sepolia/kyc-v2.json) | 11155111 | `0xE17f4C193818aE129D09d0e8Cb939B0d83C0E38A` | `0x47499004DB143bE8f18028446828d3A3526031C6` |
| [Plasma testnet](../../deployments/plasma-testnet/kyc-v2.json) | 9746 | `0x5F82bfF12Dff736055A0E1841996e31A7a6b5Fc3` | `0x95A68702fE2e413a2E007B7CD79BE0680eCC2fc8` |

## Policy providers

This snapshot groups providers by [policy masks](../integrations/kyc-role-provider.md#deployed-policies)
at the blocks below on 2026-12-19 UTC. The factory lists providers in
deployment order. Names can differ and testnet instances can change.
[Look up the current provider](#look-up-a-policy) before attaching a policy.

### Ethereum block 26662912 and Plasma block 40688744

| Policy | Ethereum | Plasma |
| --- | --- | --- |
| Accredited (US and Non-US) | `0x6F4d1D741EA16Cb9759AbAC6C6d074aBecdb1841` | `0xA8c8654d80075488b9875BeFd2917447e81936C9` |
| Non-US Institutional | `0x887b4bB70459Ceac3690bee75232dac3b4bF9225` | `0x8F0768Dd21c80ddE204BFd627Fce3707F75D67A0` |
| US Institutional | `0xE3200054761DD611621364Cb5F63bB7f8F6FBEE0` | `0x3131A2505440Ea3f1158c358242015355587C2ae` |
| Non-US | `0x9B22A643117CBBf98332ccD681A5e012e00dDB6d` | `0x772B038cf3E0612d6E161260B0e267931c5C3D8f` |
| US | `0xEDb6bEb43DC79E3b1FF7b158c138AA45A80150B2` | `0xC3Fe61f3e0472CB4a21cEb1D4478813c58aF5D0a` |

### Sepolia block 12368113 and Plasma testnet block 41827385

| Policy | Sepolia | Plasma testnet |
| --- | --- | --- |
| Accredited (US and Non-US) | `0xa0DF20133B5E156B7EeC1026C706BAbCbf313519` | `0xA8c8654d80075488b9875BeFd2917447e81936C9` |
| Non-US Institutional | `0xA2c2BAAFd17f45fF699Bd7f35fDBD2a316096929` | `0x8F0768Dd21c80ddE204BFd627Fce3707F75D67A0` |
| US Institutional | `0x18e9Eb47c8403Bb71cEf1d7DD9EE9A65E725B695` | `0x3131A2505440Ea3f1158c358242015355587C2ae` |
| Non-US | `0x2b2B454d7efc050Ece49307c1de749fA3B3633E3` | `0x746364F7E186f46CF74c033819BD4E9dB1368ba0` |
| US | `0x7ac8928a8584AA34FE3376DCfB9DA640c5A15187` | `0x6BCa7BB19bA6D2219ccEC9D8b5735e471aBf730B` |

Plasma testnet used the labels `Non-US Verified` and `US Verified` for the
Non-US and US policies. At these blocks, `isProviderAttachmentEnabled`
returned true for all 20 instances.

## Look up a policy

Call `getRoleProviders()` on the chain's KYC factory for the current catalog.
Each provider exposes `policies()`. Hash the ABI-encoded array with
`keccak256(abi.encode(policies))` and resolve it with `policyProvider(hash)`.
A zero address means that factory has no provider for those masks.

For example, to resolve the Non-US policy, set `ETH_RPC_URL` to the target
chain's RPC endpoint and select its record. Run from the protocol root.

```sh
(
  set -eu
  record=deployments/mainnet/kyc-v2.json
  test "$(cast chain-id)" = "$(jq -r .chainId "$record")"
  factory=$(jq -r .contracts.KYCRoleProviderFactory.address "$record")
  policy='[(0,36893488151714070528,4294967295)]'
  hash=$(cast keccak "$(cast abi-encode 'policy((uint16,uint256,uint256)[])' "$policy")")
  provider=$(cast call "$factory" 'policyProvider(bytes32)(address)' "$hash")
  test "$provider" != 0x0000000000000000000000000000000000000000
  test "$(cast call "$factory" 'isProviderAttachmentEnabled(address)(bool)' "$provider")" = true
  echo "$provider"
)
```

## Hooks factory approvals

At the snapshot blocks, each KYC factory's `getApprovedHooksFactories()`
returned only the v2.0/v2.1 hooks factory in that chain's deployment record.
Check the standard and revolving v2.5 factories separately with
`isApprovedHooksFactory(factory)`. The KYC factory administrator calls
`setHooksFactory(factory, true)` for each missing approval. A borrower still
needs [an active slot](../integrations/kyc-role-provider.md#hooks-authorization-rotation-and-closed-market-reclamation)
for the hooks instance to receive credentials.

The [standalone deployment guide](https://github.com/wildcat-finance/v2-protocol/blob/45e42af930f4dffc2603c17a4480bc826a431900/docs/releases/kyc-role-provider-v2-deployment.md)
describes how the registry and factory were deployed and verified. The
[Sepolia v2.5.10 demo](./sepolia-kyc-v2.md) uses an earlier pair.
