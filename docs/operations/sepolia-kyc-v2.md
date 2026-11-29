# Sepolia KYC v2

## Prepare the wallet packet

From the v2.5.10 protocol checkout, build the two deployments for Sepolia
(chain ID `11155111`). The packet uses the standard and revolving hooks factories
recorded in the [v2.5.9 handoff](../../deployments/sepolia/handoff-v2.5.9.json).

```sh
export FOUNDRY_PROFILE=deploy
PLAN=deployments/sepolia/plan-v2.5.10-kyc.json
PACKAGE="$PWD/deployments/sepolia/ceremony-v2.5.10-kyc-eoa.json"
forge build src/providers/KYCRegistry.sol src/providers/KYCRoleProviderFactory.sol
node scripts/plan.js assemble --network sepolia --release v2.5.10-kyc --entries plan-entries-v2.5.10-kyc
node scripts/plan.js validate --plan "$PLAN"
node scripts/plan.js ceremony-package --plan "$PLAN" --mode eoa --out "$PACKAGE"
CEREMONY_PACKAGE="$PACKAGE" npm --prefix deploy-ui run build
```

The first card deploys `KYCRegistry`. The second deploys
`KYCRoleProviderFactory` against that registry and allowlists both hooks
factories. Both contracts name the v2.5.9 Sepolia executor
(`0xCa7007a75296b532Ce1606d9e130eAa849800Ca7`) as administrator. The
registry starts with an empty keeper list. Only a keeper can write lender flags.

## Rehearse on a Sepolia fork

Set `SEPOLIA_RPC_URL` to your RPC and `FORK_BLOCK` to a finalized Sepolia
block. Start Anvil in a separate terminal.

```sh
anvil --fork-url "$SEPOLIA_RPC_URL" --fork-block-number "$FORK_BLOCK" --chain-id 31337
```

From the same protocol checkout, prepare the fork packet. The rehearsal uses
the live packet's executor, constructor arguments, and postconditions.

```sh
export FOUNDRY_PROFILE=deploy
node <<'JS'
const fs = require('node:fs');
const { buildRehearsalPlan, assertRehearsalPlan } = require('./scripts/sepolia-v2-5-fix-rotation');
const live = require('./deployments/sepolia/plan-v2.5.10-kyc.json');
const fork = buildRehearsalPlan(live);
assertRehearsalPlan(fork, live);
fs.mkdirSync('deployments/anvil', { recursive: true });
fs.writeFileSync('deployments/anvil/plan-v2.5.10-kyc-rehearsal.json', JSON.stringify(fork, null, 2) + '\n');
JS
FORK_PACKAGE="$PWD/deployments/anvil/ceremony-v2.5.10-kyc-rehearsal-eoa.json"
node scripts/plan.js ceremony-package --plan deployments/anvil/plan-v2.5.10-kyc-rehearsal.json \
  --mode eoa --out "$FORK_PACKAGE"
CEREMONY_PACKAGE="$FORK_PACKAGE" npm --prefix deploy-ui run build
```

Serve `deploy-ui/dist/` and connect the executor wallet to the local fork on
chain `31337`. After the rehearsal, build the UI with the Sepolia packet for
chain `11155111`. Record the live registry and factory addresses from the
receipts. Confirm `factory.registry()`, `factory.getApprovedHooksFactories()`,
and both `administrator()` values. The new per-policy address comes from the
policy factory. [Release workflow](./deployment.md#release-workflow)

## Activate a demo market

Use a fresh deposit-gated hooks instance with one market and a lender wallet
whose access depends on this KYC policy. A second provider that approves the
same lender would also authorize its deposit.

1. The registry administrator calls `setKeeper(keeper, true)` for the demo
   keeper. Confirm `registry.isKeeper(keeper)`.
2. The factory administrator calls `deployRoleProvider(name, policies)`. For
   the verified non-US example, pass one bank policy with bank `0`,
   `requiredMask = 36893488151714070528`, and
   `forbiddenMask = 18446744078004518911`. This requires verified and non-US
   flags and rejects US or restricted wallets. Take `provider` from the
   factory's `RoleProviderDeployed` event and confirm `factory.isRoleProvider(provider)`.
3. Read `hooks.borrower()`. The factory administrator calls
   `setBorrowerAllowance(borrower, 1)` for that address. The hooks administrator
   calls `hooks.createRoleProvider(kycFactory, 0, data)`. A zero TTL rechecks
   the policy on every gated deposit. Generate `data` using the hooks factory
   that created the instance and the new policy provider.

   ```sh
   cast abi-encode 'attach((address,address,uint32,(address,uint256)[]))' \
     "($HOOKS_FACTORY,$POLICY_PROVIDER,1,[])"
   ```

4. Fund the demo lender with the market asset and approve the market. With an
   empty bank, `meetsPolicy(lender)` is false and a deposit reverts. The keeper
   calls `replaceBank((lender, 0, 36893488151714070528, 1))` on the registry
   for this test wallet. The policy now passes and the lender can deposit.
   Clearing that bank blocks the next deposit. Existing withdrawal claims stay
   payable under the market's normal terms.

Each additional hooks instance or market can consume borrower allowance. For a
shared hooks instance, read `getMarketsForHooksInstanceCount(hooks)` before
choosing the approved market count. [KYC role provider](../integrations/kyc-role-provider.md)
