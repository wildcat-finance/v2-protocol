// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // DeployKYC
//  \ ^ /   KYC registry and policy factory deployment for v2.0/v2.1 hooks.
//    V
//
//  DEPLOYMENT
//  run()
//
//  CONFIGURATION CHECKS
//  check(...)
//  _hooksFactory()
// ═════

import { Script } from 'forge-std/Script.sol';
import { console2 } from 'forge-std/console2.sol';
import { IHooksFactory } from 'src/IHooksFactory.sol';
import { IWildcatArchController } from 'src/interfaces/IWildcatArchController.sol';
import { KYCRegistry } from 'src/providers/KYCRegistry.sol';
import { KYCRoleProviderFactory } from 'src/providers/KYCRoleProviderFactory.sol';

// ┌─ DeployKYC ────────────────────────────────────────────────────────────────
/// @notice deploy the shared KYC registry and policy factory for existing v2.0/v2.1 hooks.
///
/// @dev run through `script/deploy-kyc.py` to use the audited `ir` profile.
contract DeployKYC is Script {
  // ░░▒▒▓▓██ [ DEPLOYMENT ] ───────────────────────────────────────────────────

  // ┌─ run ─────
  /// @notice deploy both contracts with `KYC_ADMIN` as their administrator.
  ///
  /// @dev `KYC_DEPLOYER` signs both transactions. `KYC_ADMIN` can be a different account.
  ///
  /// @return registry new registry with Hydra as its initial keeper.
  /// @return factory  policy factory bound to `registry` and initialized with the chain's existing `HooksFactory`.
  function run() external returns (KYCRegistry registry, KYCRoleProviderFactory factory) {
    address deployer = vm.envAddress('KYC_DEPLOYER');
    require(msg.sender == deployer && deployer != address(0), 'Wrong signer');

    address administrator = vm.envAddress('KYC_ADMIN');
    address[] memory keepers = new address[](1);
    keepers[0] = vm.envAddress('HYDRA_KEEPER');
    address[] memory hooksFactories = new address[](1);
    hooksFactories[0] = _hooksFactory();

    console2.log('Chain', block.chainid);
    console2.log('Deployer', deployer);
    console2.log('Administrator', administrator);
    console2.log('Hydra keeper', keepers[0]);
    console2.log('HooksFactory', hooksFactories[0]);

    vm.startBroadcast(deployer);
    registry = new KYCRegistry(administrator, keepers);
    factory = new KYCRoleProviderFactory(administrator, registry, hooksFactories);
    vm.stopBroadcast();

    check(registry, factory);
  }

  // ░░▒▒▓▓██ [ CONFIGURATION CHECKS ] ─────────────────────────────────────────

  // ┌─ check ─────
  /// @notice revert if the roles, registry address or approved hooks factory differ from the deployment inputs.
  ///
  /// @dev `run()` checks simulated state. the runner calls `check()` again with the addresses from the mined receipts.
  ///
  /// @param registry registry that grants `HYDRA_KEEPER` write access.
  /// @param factory  policy factory that must use `registry` and approve only this chain's `HooksFactory`.
  function check(KYCRegistry registry, KYCRoleProviderFactory factory) public view {
    address administrator = vm.envAddress('KYC_ADMIN');
    require(registry.administrator() == administrator, 'Wrong registry administrator');
    require(registry.isKeeper(vm.envAddress('HYDRA_KEEPER')), 'Missing Hydra keeper');
    require(factory.administrator() == administrator, 'Wrong factory administrator');
    require(address(factory.registry()) == address(registry), 'Wrong registry');

    address[] memory approved = factory.getApprovedHooksFactories();
    require(approved.length == 1 && approved[0] == _hooksFactory(), 'Wrong hooks factory');

    console2.log('KYCRegistry', address(registry));
    console2.log('KYCRoleProviderFactory', address(factory));
  }

  // ┌─ _hooksFactory ─────
  /// @dev the factory must point to the expected controller and still be registered there.
  ///
  /// @return hooksFactory existing `HooksFactory` on the requested chain.
  function _hooksFactory() internal view returns (address hooksFactory) {
    require(block.chainid == vm.envUint('KYC_CHAIN_ID'), 'Wrong chain');

    address controller;
    if (block.chainid == 1) {
      controller = 0xfEB516d9D946dD487A9346F6fee11f40C6945eE4;
      hooksFactory = 0xdd7dd3b5076Cf89440d05585FF56d246386207BE;
    } else if (block.chainid == 9745) {
      controller = 0xdb2e0DE97d6d96aa56754635704a4273E0F348ae;
      hooksFactory = 0xB46bae25AC6D23148531ed1853a8881FD842E517;
    } else if (block.chainid == 11155111) {
      controller = 0xC003f20F2642c76B81e5e1620c6D8cdEE826408f;
      hooksFactory = 0x10A64ABa0159720F8a23E1A552800CA4eb21576C;
    } else if (block.chainid == 9746) {
      controller = 0x1EeBC079aE1e7dCDe31C74A7EF48fA8737673A6a;
      hooksFactory = 0x5Ad00b665eA71E27628D75102B1497CC75E531FB;
    } else {
      revert('Unsupported KYC chain');
    }

    require(IHooksFactory(hooksFactory).archController() == controller, 'Wrong arch controller');
    require(IWildcatArchController(controller).isRegisteredControllerFactory(hooksFactory), 'Unregistered factory');
  }
}
