# KYC role provider v2 deployment and verification

Wildcat Labs deploys two contracts per chain for existing v2.0/v2.1 hooks.
`KYCRegistry` grants Hydra keeper access at deployment. `KYCRoleProviderFactory` uses that
registry and initially approves only the chain's existing `HooksFactory`.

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

Point `KYC_RPC_URL` at an RPC that accepts transactions on the target chain. Export it
along with the public addresses `KYC_DEPLOYER` and `HYDRA_KEEPER`. The keeper's signing
key stays with Hydra.

The Labs deployer administers both contracts by default. To use a different administrator,
export `KYC_ADMIN` before simulation. Keep these settings unchanged through broadcast.

```sh
python3 script/deploy-kyc.py simulate 9746
```

Check the chain, accounts, hooks factory and predicted addresses. Export `KYC_KEYSTORE`
with the path to the Labs deployer's encrypted keystore and `ETHERSCAN_API_KEY` for
Etherscan V2 or Plasmascan. Forge prompts for the password unless `ETH_PASSWORD` points
to a password file.

```sh
python3 script/deploy-kyc.py broadcast 9746
```

Forge waits for the registry receipt before sending the factory transaction. The script
checks both receipts, then calls [`check()`](../../script/DeployKYC.s.sol) against the mined
contracts. It writes `deployments/<network>/kyc-v2.json` only after the explorer verifies
both contracts.

## Recover a partial deployment or failed verification

If the broadcast stopped partway through, check the recorded hashes and deployer nonce
before using Forge's `--resume` on the original run. Keep `ir-cache/` private because
Forge saves the RPC URL there.

Once both transactions succeed, retry verification without signing or redeploying.
Keep the original checkout, deployment settings and `broadcast/DeployKYC.s.sol/<chain-id>/run-latest.json`.

```sh
python3 script/deploy-kyc.py verify 9746
```

## Handoff

Use `deployments/<network>/kyc-v2.json` for the SDK, indexer and Hydra. It records the
contract addresses, transaction hashes, deployment blocks, roles and source commit.

Labs creates [policies and borrower allowances](../hooks/kyc-role-provider.md#policy-catalog-and-allowances)
separately. Borrowers attach a policy to their hooks.

Check that [Hydra](../hooks/kyc-role-provider.md#hydra-keeper-reconciliation) uses separate
masked updates in `syncFlags`. Soma writes (`sourceId = 2`) leave bank 0 bit 160 out of both
`setMask` and `clearMask`. Only RedStone writes (`sourceId = 3`) set or clear that sanctions
flag. A full bank replacement can erase it.
