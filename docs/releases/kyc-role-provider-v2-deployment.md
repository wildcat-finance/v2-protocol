# KYC role provider v2 deployment and verification

Wildcat Labs deploys two contracts per chain for new v2.0/v2.1 and v2.5 markets.
`KYCRegistry` grants Hydra keeper access at deployment. `KYCRoleProviderFactory` uses that
registry and initially approves only the chain's v2.0/v2.1 `HooksFactory`. Before onboarding
v2.5 markets, the administrator must approve the v2.5 factory with `setHooksFactory(factory, true)`.

| Network | Chain ID | Initial HooksFactory |
| --- | ---: | --- |
| Ethereum | 1 | `0xdd7dd3b5076Cf89440d05585FF56d246386207BE` |
| Plasma | 9745 | `0xB46bae25AC6D23148531ed1853a8881FD842E517` |
| Plasma testnet | 9746 | `0x5Ad00b665eA71E27628D75102B1497CC75E531FB` |
| Sepolia | 11155111 | `0x10A64ABa0159720F8a23E1A552800CA4eb21576C` |

Sepolia's [existing factory](./kyc-role-provider-v2-audit-scope.md#pre-remediation-sepolia-deployment)
predates the zero-supply check on slot reclamation. Rehearse on a fork. A live broadcast creates
a new registry and factory.

## Rehearse on an Anvil fork

Use Python 3 and the Foundry version in `.foundry-version`. Run `git submodule update --init --recursive`
from the protocol root. The [deployment script](../../script/deploy-kyc.py) selects the
[audited `ir` profile](../hooks/kyc-role-provider.md#canonical-build-and-verification).

Set `FORK_RPC_URL` to the upstream RPC for the chosen chain. Start Anvil in one terminal.

```sh
anvil --silent --fork-url "$FORK_RPC_URL" --fork-state-by-number
```

In a second terminal, pass the fork's chain ID. The examples use Plasma testnet (`9746`).

```sh
KYC_RPC_URL=http://127.0.0.1:8545 python3 script/deploy-kyc.py rehearse 9746
```

The first three Anvil accounts act as deployer, administrator and keeper, in that order.
The script checks both receipts and the onchain configuration, compares each contract's
creation code against the local build and generates the verification inputs locally.
It saves fork receipts under `broadcast/kyc-rehearsal/` and skips explorer submission.

## Deploy and verify

Use the release commit with clean build inputs and deployment scripts. Before broadcasting,
the script checks both creation code hashes against the [remediation build](./kyc-role-provider-v2-audit-scope.md#contracts-in-scope).
The hashes exclude constructor arguments, so check the addresses during simulation.

Export `KYC_RPC_URL` for the target chain and three public addresses. Keep them unchanged
through verification.

- `KYC_DEPLOYER` signs both transactions.
- `KYC_ADMIN` is the initial administrator EOA for both contracts.
- `KYC_KEEPER` is Hydra's initial keeper EOA. Its signing key stays with Hydra.

```sh
python3 script/deploy-kyc.py simulate 9746
```

Check the chain, accounts, hooks factory and predicted addresses. Export `KYC_KEYSTORE`
with the path to the Labs deployer's encrypted keystore. Use an [Etherscan V2 API key](https://docs.etherscan.io/v2-migration)
for `ETHERSCAN_API_KEY` on all four chains. Forge prompts for the password unless
`ETH_PASSWORD` points to a password file.

```sh
python3 script/deploy-kyc.py broadcast 9746
```

Forge waits for the registry receipt before sending the factory transaction. The script
checks both receipts, then calls [`check()`](../../script/DeployKYC.s.sol) against the mined
contracts. It writes `deployments/<network>/kyc-v2.json` only after the explorer verifies
both contracts.

## Recover a partial deployment or failed verification

Keep the original commit, settings, `broadcast/` and `ir-cache/`. Keep the cache private
because Forge saves the RPC URL there. If a transaction is missing, check the recorded hashes
and confirm the deployer nonce matches the next unsent transaction. Forge's
[`--resume`](https://www.getfoundry.sh/forge/scripting-internals) reuses the saved run without
simulating it again. For Plasma testnet, run the following and enter the keystore password
when prompted. On other chains, substitute the original chain ID.

```sh
env -u ETH_PASSWORD -u ETH_KEYSTORE -u ETH_KEYSTORE_ACCOUNT \
  FOUNDRY_PROFILE=ir FOUNDRY_OUT=ir-out FOUNDRY_BROADCAST=broadcast KYC_CHAIN_ID=9746 \
  forge script script/DeployKYC.s.sol:DeployKYC --rpc-url "$KYC_RPC_URL" \
  --sender "$KYC_DEPLOYER" --keystore "$KYC_KEYSTORE" --broadcast --slow --resume
```

Once both transactions succeed, retry verification without signing or redeploying.

```sh
python3 script/deploy-kyc.py verify 9746
```

## Handoff

Use `deployments/<network>/kyc-v2.json` for the SDK, indexer and Hydra. It records the
contract addresses, transaction hashes, deployment blocks, roles and source commit.

Labs creates [policies and borrower allowances](../hooks/kyc-role-provider.md#policy-catalog-and-allowances)
separately. Use [fresh hooks for new markets](../hooks/kyc-role-provider.md#borrower-flows).

The administrator can add keepers with `registry.setKeeper(keeper, true)`. For the later
multisig handoff, call `requestAdministratorTransfer(multisig)` on both contracts. The
multisig then calls `acceptAdministratorTransfer()` on each. Confirm both `administrator()`
values match the multisig.

Check that [Hydra](../hooks/kyc-role-provider.md#hydra-keeper-reconciliation) uses separate
masked updates in `syncFlags`. Soma writes (`sourceId = 2`) leave bank 0 bit 160 out of both
`setMask` and `clearMask`. Only RedStone writes (`sourceId = 3`) set or clear that sanctions
flag. A full bank replacement can erase it.
