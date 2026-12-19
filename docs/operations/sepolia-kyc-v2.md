# Sepolia v2.5.10 KYC demo

This demo uses the earlier Sepolia registry and factory. For v2.5.12, use
the [shared deployments](./kyc-v2.md). The shared Non-US policy has a
different forbidden mask and policy hash from the one in this demo.

Use the registry, KYC factory and two approved hooks factory addresses from
the [v2.5.10 handoff](./sepolia-v2.5.10.md) to reproduce this demo.
One provider can serve multiple hooks instances across both factories.

For a demo on an existing v2.5.9 hooks instance, the KYC factory administrator
must first enable its originating hooks factory with `setHooksFactory(factory, true)`.

## Activate a demo market

Use a deposit-gated hooks instance whose only deployed market is open. Use a
fresh lender wallet and a keeper authorized to write its flags. The demo
policy must be the lender's only route to deposit access.

1. The registry administrator checks `registry.isKeeper(keeper)`. If it returns
   false, call `setKeeper(keeper, true)`.
2. Look up the verified non-US policy by its hash. Bank `0` requires the verified
   and non-US bits and rejects the US and restriction bits.

   ```sh
   POLICIES='[(0,36893488151714070528,18446744078004518911)]'
   POLICY_HASH=$(cast keccak "$(cast abi-encode 'policy((uint16,uint256,uint256)[])' "$POLICIES")")
   cast call "$KYC_FACTORY" 'policyProvider(bytes32)(address)' "$POLICY_HASH" --rpc-url "$RPC_URL"
   ```

   If the result is zero, the factory administrator calls
   `deployRoleProvider(name, policies)` and takes the address from
   `RoleProviderDeployed`. Otherwise, use the returned address. Confirm
   `isProviderAttachmentEnabled(provider)` before attaching it.
3. Confirm `hooksFactory.isHooksInstance(hooks)` and read `hooks.borrower()`.
   Read `getHooksAuthorization(hooks)` and `isHooksAuthorized(hooks)`.
   For this one-market demo, set `TARGET_MARKET_COUNT` to the recorded
   `approvedMarketCount` if issuance is active, or to `1` for fresh hooks.
   If that extra slot would exceed
   `borrowerAllowance(borrower)`, the factory administrator raises the total
   allowance to `usedSlots(borrower) + 1`.
4. If `hooks.getRoleProvider(provider)` returns zero, the hooks administrator
   calls `hooks.createRoleProvider(kycFactory, 0, data)`. The zero TTL rechecks
   the policy on each gated deposit on v2.5. Encode `data` with the factory
   that created the hooks and the policy address from step 2.

   ```sh
   cast abi-encode 'attach((address,address,uint32,(address,uint256)[]))' \
     "($HOOKS_FACTORY,$POLICY_PROVIDER,$TARGET_MARKET_COUNT,[])"
   ```

   If the provider is already attached and issuance is inactive, the hooks
   borrower or factory administrator calls
   `authorizeHooks(hooksFactory, hooks, TARGET_MARKET_COUNT)` to reserve the slot.
   Confirm `isHooksAuthorized(hooks)` before testing deposits.

5. Fund the demo lender with the market asset and approve the market. With an
   empty bank, `meetsPolicy(lender)` returns false and the deposit reverts.
   The keeper calls `replaceBank((lender, 0, 36893488151714070528, 1))`.
   The lender can now deposit. Clearing the demo wallet's bank blocks the next
   deposit. Existing withdrawal claims remain payable.

For hooks shared by multiple markets, the target must cover both
`getMarketsForHooksInstanceCount(hooks)` and the existing `approvedMarketCount`.
If all slots were reclaimed, the target must also exceed `reclaimedMarketCount`
to resume issuance. This can authorize a fresh recipient for a transfer of
closed-market shares. Deposits require an open market.
Check the borrower's available slots before increasing the target.
[KYC role provider](../integrations/kyc-role-provider.md)
