// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // KYCRoleProviderHooks.t
//  \ ^ /   Shared KYC policies, entitlement gating, and OR-composition on hooks.
//    V
//
//  MOCKS
//  MockHooksFactoryForHooksTest.registerHooks(...)
//  MockHooksFactoryForHooksTest.addMarket(...)
//  MockHooksFactoryForHooksTest.getMarketsForHooksInstanceCount(...)
//  MockHooksFactoryForHooksTest.getMarketsForHooksInstance(...)
//
//  HOOK FIXTURE
//  setUp()
//  _createHooks(...)
//  _attachViaFactory(...)
//  _deposit(...)
//  _setFlags(...)
//
//  HOOK ACCESS
//  test_unapprovedHooks_FailsClosedUntilAuthorized()
//  test_sharedPolicies_OrCompositionZeroExtraSlots()
//  test_restrictionFlag_EachHookKeepsItsOwnCache()
//  test_extraMarketOnSharedHook_KeepsLiveMarketsAndReportsOverage()
//  test_newHookAtCap_BlocksOnlyNewHookWhileLiveHooksKeepRunning()
// ═════

import { Test } from 'forge-std/Test.sol';
import { BaseAccessControls } from 'src/access/BaseAccessControls.sol';
import { IHooks } from 'src/access/IHooks.sol';
import { IRoleProvider } from 'src/access/IRoleProvider.sol';
import { DeployMarketInputs } from 'src/interfaces/WildcatStructsAndEnums.sol';
import { MarketState } from 'src/libraries/MarketState.sol';
import { BankPolicy, BankReplacement, IKYCRegistry } from 'src/providers/IKYCRegistry.sol';
import {
  ClosedMarketClaim,
  IKYCRoleProviderFactory,
  KYCRoleProviderAttachInputs
} from 'src/providers/IKYCRoleProviderFactory.sol';
import { IKYCRoleProvider } from 'src/providers/IKYCRoleProvider.sol';
import { KYCFlags } from 'src/providers/KYCFlags.sol';
import { EmptyHooksConfig, Bit_Enabled_Deposit } from 'src/types/HooksConfig.sol';
import { LenderStatus } from 'src/types/LenderStatus.sol';
import { KYCMarketLifecycle } from 'test/providers/KYCMarketLifecycle.sol';

// ┌─ MockHooksFactoryForHooksTest ─────────────────────────────────────────────
contract MockHooksFactoryForHooksTest {
  mapping(address => bool) public isHooksInstance;
  mapping(address => address[]) internal _markets;

  // ┌─ registerHooks ─────
  function registerHooks(address hooks, address initialMarket) external {
    isHooksInstance[hooks] = true;
    if (initialMarket != address(0)) _markets[hooks].push(initialMarket);
  }

  // ┌─ addMarket ─────
  function addMarket(address hooks, address market) external {
    _markets[hooks].push(market);
  }

  // ┌─ getMarketsForHooksInstanceCount ─────
  function getMarketsForHooksInstanceCount(address hooks) external view returns (uint256) {
    return _markets[hooks].length;
  }

  // ┌─ getMarketsForHooksInstance ─────
  function getMarketsForHooksInstance(
    address hooks,
    uint256 start,
    uint256 end
  )
    external
    view
    returns (address[] memory arr)
  {
    address[] storage list = _markets[hooks];
    if (end > list.length) end = list.length;
    arr = new address[](end - start);
    for (uint256 i; i < arr.length; ++i) {
      arr[i] = list[start + i];
    }
  }
}

// ┌─ KYCRoleProviderHooksTest ─────────────────────────────────────────────────
contract KYCRoleProviderHooksTest is Test {
  string internal constant LegacyOpenTemplate =
    'deployments/mainnet/OpenTermHooks-0x4c62b4844c8371f321541e8d564a4b3896cecec7/output.json';
  string internal constant LegacyFixedTemplate =
    'deployments/mainnet/FixedTermHooks-0x7e49caba6fb53cdc70cd98829731a2b8d76dfc36/output.json';

  uint40 internal constant Start = 1_760_000_000;
  address internal constant NonUSLender = address(0xA11CE);
  address internal constant USAccreditedLender = address(0xB0B);
  address internal constant USRetailLender = address(0xCA201);
  address internal constant SecondNonUSLender = address(0xD00D);
  address internal constant OpenBorrower = address(0xB01);
  address internal constant FixedBorrower = address(0xB02);
  address internal constant OpenMarket = address(0xC01);
  address internal constant FixedMarket = address(0xC02);

  uint256 internal constant NonUSReq = KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS;
  uint256 internal constant NonUSForb = KYCFlags.MaskAllRestrictions | KYCFlags.MaskCountryUS;
  uint256 internal constant USAccReq = KYCFlags.MaskVerified | KYCFlags.MaskAccredited | KYCFlags.MaskCountryUS;

  IKYCRegistry internal registry;
  IKYCRoleProviderFactory internal factory;
  MockHooksFactoryForHooksTest internal hooksFactory;
  IKYCRoleProvider internal nonUSProvider;
  IKYCRoleProvider internal usAccreditedProvider;
  IHooks internal openHooks;
  IHooks internal fixedHooks;
  bool internal testingV25;

  // ░░▒▒▓▓██ [ HOOK FIXTURE ] ─────────────────────────────────────────────────

  // ┌─ setUp ─────
  function setUp() external {
    vm.warp(Start);
    address[] memory keepers = new address[](1);
    keepers[0] = address(this);

    hooksFactory = new MockHooksFactoryForHooksTest();
    address[] memory factories = new address[](1);
    factories[0] = address(hooksFactory);

    BankPolicy[] memory nonUSPolicy = new BankPolicy[](1);
    nonUSPolicy[0] = BankPolicy(KYCFlags.BankCore, NonUSReq, NonUSForb);

    // v2.5 runs deploy canonical IR-built artifacts and verify their runtime bytecode.
    string memory registryArtifact = vm.envOr('KYC_V25_TEST_REGISTRY_ARTIFACT', string(''));
    testingV25 = bytes(registryArtifact).length != 0;
    if (testingV25) {
      string memory factoryArtifact = vm.envString('KYC_V25_TEST_FACTORY_ARTIFACT');
      string memory providerArtifact = vm.envString('KYC_V25_TEST_PROVIDER_ARTIFACT');

      registry = IKYCRegistry(deployCode(registryArtifact, abi.encode(address(this), keepers)));
      KYCMarketLifecycle.assertRuntimeMatchesArtifact(vm, address(registry), registryArtifact, new bytes32[](0));

      factory =
        IKYCRoleProviderFactory(deployCode(factoryArtifact, abi.encode(address(this), address(registry), factories)));
      bytes32[] memory factoryImmutables = new bytes32[](1);
      factoryImmutables[0] = bytes32(uint256(uint160(address(registry))));
      KYCMarketLifecycle.assertRuntimeMatchesArtifact(vm, address(factory), factoryArtifact, factoryImmutables);

      nonUSProvider = IKYCRoleProvider(factory.deployRoleProvider('Non-US', nonUSPolicy));
      bytes32[] memory providerImmutables = new bytes32[](6);
      providerImmutables[0] = bytes32(uint256(uint160(address(registry))));
      providerImmutables[1] = bytes32(uint256(uint160(address(factory))));
      providerImmutables[2] = bytes32(uint256(KYCFlags.BankCore));
      providerImmutables[3] = bytes32(NonUSReq);
      providerImmutables[4] = bytes32(NonUSForb);
      providerImmutables[5] = bytes32(0);
      KYCMarketLifecycle.assertRuntimeMatchesArtifact(vm, address(nonUSProvider), providerArtifact, providerImmutables);
    } else {
      registry = IKYCRegistry(
        deployCode('src/providers/KYCRegistry.sol:KYCRegistry', abi.encode(address(this), keepers))
      );
      factory = IKYCRoleProviderFactory(
        deployCode(
          'src/providers/KYCRoleProviderFactory.sol:KYCRoleProviderFactory',
          abi.encode(address(this), address(registry), factories)
        )
      );
      nonUSProvider = IKYCRoleProvider(factory.deployRoleProvider('Non-US', nonUSPolicy));
    }

    BankPolicy[] memory usAccPolicy = new BankPolicy[](1);
    usAccPolicy[0] = BankPolicy(KYCFlags.BankCore, USAccReq, KYCFlags.MaskAllRestrictions);
    usAccreditedProvider = IKYCRoleProvider(factory.deployRoleProvider('US Accredited', usAccPolicy));

    factory.setBorrowerAllowance(OpenBorrower, 2);
    factory.setBorrowerAllowance(FixedBorrower, 2);

    openHooks = _createHooks(
      testingV25 ? 'src/access/OpenTermHooks.sol:OpenTermHooks' : LegacyOpenTemplate, OpenBorrower, OpenMarket, ''
    );
    fixedHooks = _createHooks(
      testingV25 ? 'src/access/FixedTermHooks.sol:FixedTermHooks' : LegacyFixedTemplate,
      FixedBorrower,
      FixedMarket,
      abi.encode(Start + 7 days)
    );
    hooksFactory.registerHooks(address(openHooks), OpenMarket);
    hooksFactory.registerHooks(address(fixedHooks), FixedMarket);
  }

  // ┌─ _createHooks ─────
  function _createHooks(
    string memory artifact,
    address borrower,
    address market,
    bytes memory terms
  )
    internal
    returns (IHooks hooks)
  {
    hooks = IHooks(deployCode(artifact, abi.encode(borrower, bytes(''))));
    DeployMarketInputs memory inputs;
    inputs.hooks = EmptyHooksConfig.setHooksAddress(address(hooks)).setFlag(Bit_Enabled_Deposit);
    hooks.onCreateMarket(borrower, market, inputs, terms);
  }

  // ┌─ _attachViaFactory ─────
  function _attachViaFactory(
    IHooks hooks,
    address borrower,
    address provider,
    uint32 ttl,
    uint32 targetCount
  )
    internal
  {
    KYCRoleProviderAttachInputs memory inputs = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: provider,
      targetApprovedMarketCount: targetCount,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    vm.prank(borrower);
    BaseAccessControls(address(hooks)).createRoleProvider(address(factory), ttl, abi.encode(inputs));
  }

  // ┌─ _deposit ─────
  function _deposit(IHooks hooks, address market, address lender, bytes memory data) internal {
    MarketState memory state;
    vm.prank(market);
    hooks.onDeposit(lender, 1, state, data);
  }

  // ┌─ _setFlags ─────
  function _setFlags(address lender, uint256 flags) internal {
    registry.replaceBank(BankReplacement(lender, KYCFlags.BankCore, flags, KYCFlags.SourceSoma));
  }

  // ░░▒▒▓▓██ [ HOOK ACCESS ] ──────────────────────────────────────────────────

  // ┌─ test_unapprovedHooks_FailsClosedUntilAuthorized ─────
  function test_unapprovedHooks_FailsClosedUntilAuthorized() external {
    _setFlags(NonUSLender, NonUSReq);

    // borrower attaches shared provider directly without authorizing hooks -> still blocked.
    vm.prank(OpenBorrower);
    BaseAccessControls(address(openHooks)).addRoleProvider(address(nonUSProvider), 1 hours);

    vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    _deposit(openHooks, OpenMarket, NonUSLender, '');

    // once authorized, the already-attached provider immediately starts returning credentials.
    vm.prank(OpenBorrower);
    factory.authorizeHooks(address(hooksFactory), address(openHooks), 1);

    vm.expectCall(address(nonUSProvider), abi.encodeCall(IRoleProvider.getCredential, (NonUSLender)));
    _deposit(openHooks, OpenMarket, NonUSLender, '');
  }

  // ┌─ test_sharedPolicies_OrCompositionZeroExtraSlots ─────
  function test_sharedPolicies_OrCompositionZeroExtraSlots() external {
    _setFlags(NonUSLender, NonUSReq | KYCFlags.MaskSourceSoma);
    _setFlags(USAccreditedLender, USAccReq | KYCFlags.MaskSourceSoma);
    _setFlags(USRetailLender, KYCFlags.MaskVerified | KYCFlags.MaskRetail | KYCFlags.MaskCountryUS);

    // attach both Reg S (Non-US) and Reg D (US Accredited) to one hooks instance -> 1 slot total.
    _attachViaFactory(openHooks, OpenBorrower, address(nonUSProvider), 0, 1);
    _attachViaFactory(openHooks, OpenBorrower, address(usAccreditedProvider), 0, 1);
    assertEq(factory.usedSlots(OpenBorrower), 1);

    // Non-US and US Accredited both pass via BaseAccessControls' pull-provider loop; US Retail fails.
    _deposit(openHooks, OpenMarket, NonUSLender, '');
    _deposit(openHooks, OpenMarket, USAccreditedLender, '');
    vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    _deposit(openHooks, OpenMarket, USRetailLender, '');

    // fixedHooks hasn't opted in yet, so Non-US cannot deposit there.
    vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    _deposit(fixedHooks, FixedMarket, NonUSLender, '');

    // explicit validateCredential calldata path on fixedHooks.
    _attachViaFactory(fixedHooks, FixedBorrower, address(nonUSProvider), 1 days, 1);
    bytes memory payload = abi.encode(uint256(7));
    vm.expectCall(address(nonUSProvider), abi.encodeCall(IRoleProvider.validateCredential, (NonUSLender, payload)));
    _deposit(fixedHooks, FixedMarket, NonUSLender, abi.encodePacked(address(nonUSProvider), payload));

    LenderStatus memory status = BaseAccessControls(address(fixedHooks)).getPreviousLenderStatus(NonUSLender);
    assertEq(status.lastProvider, address(nonUSProvider));
    assertEq(status.lastApprovalTimestamp, Start);
  }

  // ┌─ test_restrictionFlag_EachHookKeepsItsOwnCache ─────
  function test_restrictionFlag_EachHookKeepsItsOwnCache() external {
    _attachViaFactory(openHooks, OpenBorrower, address(nonUSProvider), 0, 1);
    _attachViaFactory(fixedHooks, FixedBorrower, address(nonUSProvider), 1 days, 1);
    _setFlags(NonUSLender, NonUSReq);

    _deposit(openHooks, OpenMarket, NonUSLender, '');
    _deposit(fixedHooks, FixedMarket, NonUSLender, '');

    // setting Soma's Paused restriction revokes eligibility even though permission bits remain set.
    _setFlags(NonUSLender, NonUSReq | KYCFlags.MaskPaused);
    assertFalse(nonUSProvider.meetsPolicy(NonUSLender));

    // at zero TTL, legacy hooks reuse same-timestamp cache; v2.5 checks the provider again.
    if (testingV25) vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    _deposit(openHooks, OpenMarket, NonUSLender, '');

    vm.warp(Start + 1);
    vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    _deposit(openHooks, OpenMarket, NonUSLender, '');

    vm.warp(Start + 1 days);
    _deposit(fixedHooks, FixedMarket, NonUSLender, '');

    vm.warp(Start + 1 days + 1);
    vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    _deposit(fixedHooks, FixedMarket, NonUSLender, '');
  }

  // ┌─ test_extraMarketOnSharedHook_KeepsLiveMarketsAndReportsOverage ─────
  function test_extraMarketOnSharedHook_KeepsLiveMarketsAndReportsOverage() external {
    _setFlags(NonUSLender, NonUSReq);
    _setFlags(SecondNonUSLender, NonUSReq);
    _attachViaFactory(openHooks, OpenBorrower, address(nonUSProvider), 0, 1);
    _deposit(openHooks, OpenMarket, NonUSLender, '');
    assertEq(factory.getHooksOverage(address(openHooks)), 0);

    // adding a 2nd market onto openHooks never freezes existing live markets, but reports overage = 1.
    hooksFactory.addMarket(address(openHooks), address(0xC99));
    assertEq(factory.getHooksOverage(address(openHooks)), 1);
    vm.warp(Start + 1);
    _deposit(openHooks, OpenMarket, NonUSLender, '');
    _deposit(openHooks, OpenMarket, SecondNonUSLender, '');

    // topping up openHooks clears overage back to zero.
    vm.prank(OpenBorrower);
    factory.authorizeHooks(address(hooksFactory), address(openHooks), 2);
    assertEq(factory.getHooksOverage(address(openHooks)), 0);
    assertEq(factory.usedSlots(OpenBorrower), 2);
  }

  // ┌─ test_newHookAtCap_BlocksOnlyNewHookWhileLiveHooksKeepRunning ─────
  function test_newHookAtCap_BlocksOnlyNewHookWhileLiveHooksKeepRunning() external {
    _setFlags(NonUSLender, NonUSReq);
    factory.setBorrowerAllowance(OpenBorrower, 1);
    _attachViaFactory(openHooks, OpenBorrower, address(nonUSProvider), 0, 1);
    _deposit(openHooks, OpenMarket, NonUSLender, '');

    // deploying a 2nd hooks instance over cap blocks only the new hook; openHooks stays live.
    address secondMarket = address(0xC99);
    IHooks secondHooks = _createHooks(
      testingV25 ? 'src/access/OpenTermHooks.sol:OpenTermHooks' : LegacyOpenTemplate, OpenBorrower, secondMarket, ''
    );
    hooksFactory.registerHooks(address(secondHooks), secondMarket);

    KYCRoleProviderAttachInputs memory attach = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: address(nonUSProvider),
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    vm.prank(OpenBorrower);
    vm.expectRevert(IKYCRoleProviderFactory.InsufficientAllowance.selector);
    BaseAccessControls(address(secondHooks)).createRoleProvider(address(factory), 0, abi.encode(attach));

    // direct attachment on unauthorized secondHooks still fails closed; openHooks keeps accepting deposits.
    vm.prank(OpenBorrower);
    BaseAccessControls(address(secondHooks)).addRoleProvider(address(nonUSProvider), 0);
    vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    _deposit(secondHooks, secondMarket, NonUSLender, '');

    vm.warp(Start + 1);
    _deposit(openHooks, OpenMarket, NonUSLender, '');
  }
}
