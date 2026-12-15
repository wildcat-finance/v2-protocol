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

Set `FORK_RPC_URL` to the Wildcat gateway for the chosen chain, for example
`https://rpc.wildcat.finance/9746`. Start Anvil in one terminal.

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

For a new broadcast, `src/`, `lib/`, `script/DeployKYC.s.sol`, `foundry.toml`, `remappings.txt`
and `.foundry-version` must match the release commit. Local edits to the Python runner or
unrelated scripts do not block deployment. The runner checks both creation code hashes
against the [remediation build](./kyc-role-provider-v2-audit-scope.md#contracts-in-scope).
The hashes exclude constructor arguments, so check the addresses during simulation.

The chain argument selects `https://rpc.wildcat.finance/<chainId>`. You can remove
`KYC_RPC_URL` from your settings. An existing Wildcat URL works across chains because
the runner replaces its numeric suffix. It checks the returned chain ID before proceeding.
Only `rehearse` accepts a local Anvil URL.

Put the settings in `.env_kyc` at the protocol root and restrict access with
`chmod 600 .env_kyc`. The runner reads literal `NAME=value` lines, including quoted
values and optional `export` prefixes. Exported environment variables take precedence.
No shell sourcing is required. Keep the three addresses unchanged through verification.

- `KYC_DEPLOYER` signs both transactions.
- `KYC_ADMIN` is the initial administrator EOA for both contracts.
- `KYC_KEEPER` is Hydra's initial keeper EOA. Its signing key stays with Hydra.
- For authenticated gateway access, set `FOUNDRY_ETH_RPC_HEADERS` to a single-quoted JSON
  array containing the full Authorization header. The file reader does no variable expansion.

```sh
python3 script/deploy-kyc.py simulate 9746
```

Check the chain, accounts, hooks factory and predicted addresses. Set `KYC_KEYSTORE`
with the path to the Labs deployer's encrypted keystore. Use an [Etherscan V2 API key](https://docs.etherscan.io/v2-migration)
for `ETHERSCAN_API_KEY` on all four chains. Forge prompts for the password unless
`ETH_PASSWORD` points to a password file.

```sh
python3 script/deploy-kyc.py broadcast 9746
```

Before a new broadcast, the runner simulates both transactions and asks the selected
chain to estimate each constructor with `eth_estimateGas`. Forge's local gas schedule
can differ from the network's, especially for [code storage after Glamsterdam](https://eips.ethereum.org/EIPS/eip-8037).
If needed, the runner repeats the simulation with a higher gas multiplier to cover
both RPC estimates with 30% headroom. It passes the same multiplier to the broadcast.
The final per-contract lines show the network estimates and the planned gas limits.

The runner checks that confirmed and pending nonces agree with the plan and that the
deployer can cover the remaining gas limits at the higher of the RPC gas price and twice
the base fee plus the suggested tip. Fees can move before inclusion. An insufficient
balance or gas limit stops the run before the signing prompt.

Forge waits for the registry receipt before sending the factory transaction. The script
checks both receipts, then calls [`check()`](../../script/DeployKYC.s.sol) against the mined
contracts. It writes `deployments/<network>/kyc-v2.json` only after the explorer verifies
both contracts.

## Recover a partial deployment or failed verification

Forge can save a plan before the first transaction is sent. Keep `broadcast/`, `ir-cache/`,
the original build and the role settings. Keep the cache private. Check the saved run and
the gateway without signing.

```sh
python3 script/deploy-kyc.py status 9746
```

Older rehearsals could leave local RPC URLs in the live cache directory. If there is no
manifest or broadcast record and every saved cache contains only the two identical
`http://127.0.0.1:<port>` entries, use `broadcast` for a fresh deployment. The runner never
connects to those URLs. If a live cache or a timestamped broadcast survives without
`run-latest.json`, restore the missing record before continuing.

If the plan has unsent transactions, `resume` checks the saved gateway, release inputs,
bytecode, constructor arguments, receipts, nonce and remaining balance before asking Forge
to sign. It submits only the remaining transactions and runs verification afterward.
The Python runner can be updated during recovery. The Solidity scripts, libraries and
compiler settings must still match the recorded commit.

```sh
python3 script/deploy-kyc.py resume 9746
```

Forge 1.8.3 [looks up the chain ID during resume](https://github.com/foundry-rs/foundry/blob/cae51ad458f6abb64852b7709eb784352429825d/crates/script/src/build.rs#L295-L302)
without the configured RPC headers. That one request can hit Wildcat's public quota.
The runner starts a temporary listener on `127.0.0.1` for Forge's startup reads. It serves
only the chain ID, latest block and deployer nonce just read from Wildcat. It cannot forward
requests or accept transactions. Forge submits through the checked Wildcat URLs saved in
`ir-cache/` using the configured headers. No additional configuration is needed.

If a submitted hash has no receipt, wait and check `status` again. Never delete the run
to force a second broadcast.

If the registry transaction mined unsuccessfully at its gas limit, the deployer spent
that nonce. When the factory was unsent, both addresses are empty and the next nonce
is confirmed with nothing pending, `status` directs you to `broadcast` again. This
preserves the failed run's timestamped records, simulates from the next nonce and
recomputes both addresses and the factory constructor. The old predicted factory
address becomes the new registry address. Never use `--resume` on that plan.
Inspect other failed receipts, unexpected code or nonce mismatches before continuing.

If both contracts have mined, `resume` only verifies. The runner saves each accepted
Etherscan verification ID under `ir-cache/DeployKYC.s.sol/<chainId>/` by transaction hash.
It checks the queue every 15 seconds for about ten minutes per contract. If the queue
is still pending or you interrupted the wait, continue with the same ID without signing.

```sh
python3 script/deploy-kyc.py verify 9746
```

Forge skips contracts the explorer has already verified. If the explorer rejects the
source, inspect the error before retrying. The runner clears the rejected ID so the
next `verify` can submit again. Keep the broadcast records intact throughout.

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
