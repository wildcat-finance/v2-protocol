// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // KYCRoleProviderFactory.t
//  \ ^ /   Policy catalog, borrower allowances, hooks auth, and slot reclamation.
//    V
//
//  MOCKS
//  MockMarketForFactory.close()
//  MockMarketForFactory.setProjectedClosure(...)
//  MockMarketForFactory.armReentrancy(...)
//  MockMarketForFactory.updateState()
//  MockHooksForFactory.constructor(...)
//  MockHooksForFactory.setBorrower(...)
//  MockHooksForFactory.callCreateRoleProvider(...)
//  MockHooksFactoryForEntitlements.createHooks(...)
//  MockHooksFactoryForEntitlements.createMarket(...)
//  MockHooksFactoryForEntitlements.getMarketsForHooksInstanceCount(...)
//  MockHooksFactoryForEntitlements.getMarketsForHooksInstance(...)
//
//  FIXTURE
//  setUp()
//  _deployPolicy(...)
//  _deployFactory(...)
//
//  CONFIGURATION AND POLICY CATALOG
//  test_constructor_InvalidInputsRevert()
//  test_deployRoleProvider_ValidationAndDeduplication()
//  test_setProviderAttachmentEnabled_GatesOnlyNewAttachments()
//  test_setHooksFactory_RemovalIsNotRetroactive()
//
//  ALLOWANCES AND HOOKS AUTHORIZATION
//  test_authorizeHooks_ForwardAllowanceAndSoftSharedOverage()
//  test_createRoleProvider_OneTxAttachAndZeroSlotSecondPolicy()
//  test_reduceUnusedSlots_RefundsAndClearsEmptyHooks()
//  test_hooksTransfer_CannotSpendPreviousBorrowersAllowance()
//  test_migrateHooksBorrower_SelfServiceAndAdminWithActiveSlots()
//
//  CLOSED MARKET RECLAMATION
//  test_firstAuthorization_ReclaimsPreClosedMarkets()
//  test_fullyReclaimedFirstAuthorizationHasNoActiveSlot()
//  test_secondPolicyAtSameTargetReclaimsClosedSlot()
//  test_expandAuthorization_ReclaimsOverCapClosedMarket()
//  test_expandAuthorization_PartialNetStillChecksAllowance()
//  test_reclaimClosedMarket_AbsorbsOverageOnOverCapHook()
//  test_inlineReclaim_SkipsAlreadyReclaimedMarket()
//  test_reclaimClosedMarket_BlocksReentrantMarket()
//  test_reclaimClosedMarket_PerMarketWithoutHookRetirement()
//  test_reclaimClosedMarket_CommitsProjectedClosureViaUpdateState()
//  test_reclaimClosedMarket_MarketHasOutstandingSupply()
//  test_reclaimClosedMarket_GuardsAndToggle()
//  test_inlineReclaim_AuthorizeAndAttachAtCap()
//  test_batchReclaimAndFourArgAuthorizeHooks()
//  test_slotConservation_MultiBorrowerFuzz(...)
// ═════

import { Test, Vm } from 'forge-std/Test.sol';
import { ReentrancyGuard } from 'src/ReentrancyGuard.sol';
import { IManagedRoleProvider } from 'src/access/IManagedRoleProvider.sol';
import { BankPolicy } from 'src/providers/IKYCRegistry.sol';
import {
  ClosedMarketClaim,
  HooksAuthorization,
  IKYCRoleProviderFactory,
  KYCRoleProviderAttachInputs
} from 'src/providers/IKYCRoleProviderFactory.sol';
import { KYCFlags } from 'src/providers/KYCFlags.sol';
import { KYCRegistry } from 'src/providers/KYCRegistry.sol';
import { KYCRoleProviderFactory } from 'src/providers/KYCRoleProviderFactory.sol';

// ┌─ MockMarketForFactory ─────────────────────────────────────────────────────
contract MockMarketForFactory {
  bool public isClosed;
  bool public projectedClosure;
  uint256 public scaledTotalSupply;
  uint256 public updateStateCalls;
  KYCRoleProviderFactory public reenterFactory;
  address public reenterHooks;
  uint256 public reenterIndex;

  // ┌─ close ─────
  function close() external {
    isClosed = true;
  }

  // ┌─ setProjectedClosure ─────
  function setProjectedClosure(bool projected) external {
    projectedClosure = projected;
  }

  // ┌─ setScaledTotalSupply ─────
  function setScaledTotalSupply(uint256 newScaledTotalSupply) external {
    scaledTotalSupply = newScaledTotalSupply;
  }

  // ┌─ armReentrancy ─────
  function armReentrancy(KYCRoleProviderFactory factory_, address hooks_, uint256 index_) external {
    reenterFactory = factory_;
    reenterHooks = hooks_;
    reenterIndex = index_;
  }

  // ┌─ updateState ─────
  function updateState() external {
    ++updateStateCalls;
    if (projectedClosure) {
      isClosed = true;
      projectedClosure = false;
    }
    if (address(reenterFactory) != address(0)) {
      KYCRoleProviderFactory target = reenterFactory;
      reenterFactory = KYCRoleProviderFactory(address(0));
      target.reclaimClosedMarket(reenterHooks, reenterIndex);
    }
  }
}

// ┌─ MockHooksForFactory ──────────────────────────────────────────────────────
contract MockHooksForFactory {
  address public borrower;

  // ┌─ constructor ─────
  constructor(address borrower_) {
    borrower = borrower_;
  }

  // ┌─ setBorrower ─────
  function setBorrower(address newBorrower) external {
    borrower = newBorrower;
  }

  // ┌─ callCreateRoleProvider ─────
  function callCreateRoleProvider(KYCRoleProviderFactory kycFactory, bytes calldata data) external returns (address) {
    return kycFactory.createRoleProvider(data);
  }
}

// ┌─ MockHooksFactoryForEntitlements ──────────────────────────────────────────
contract MockHooksFactoryForEntitlements {
  mapping(address => bool) public isHooksInstance;
  mapping(address => address[]) internal _markets;

  // ┌─ createHooks ─────
  function createHooks(address borrower) external returns (MockHooksForFactory hooks) {
    hooks = new MockHooksForFactory(borrower);
    isHooksInstance[address(hooks)] = true;
  }

  // ┌─ createMarket ─────
  function createMarket(address hooks) external returns (MockMarketForFactory market) {
    market = new MockMarketForFactory();
    _markets[hooks].push(address(market));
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

// ┌─ KYCRoleProviderFactoryTest ───────────────────────────────────────────────
contract KYCRoleProviderFactoryTest is Test {
  address internal constant Admin = address(0xAD1);
  address internal constant Keeper = address(0xBEEF);
  address internal constant BorrowerA = address(0xB0A);
  address internal constant BorrowerB = address(0xB0B);
  address internal constant Stranger = address(0xDEAD);

  KYCRegistry internal registry;
  KYCRoleProviderFactory internal factory;
  MockHooksFactoryForEntitlements internal hooksFactory;
  MockHooksFactoryForEntitlements internal hooksFactoryV25;
  address internal providerA;
  address internal providerB;

  // ░░▒▒▓▓██ [ FIXTURE ] ──────────────────────────────────────────────────────

  // ┌─ setUp ─────
  function setUp() external {
    address[] memory keepers = new address[](1);
    keepers[0] = Keeper;
    registry = new KYCRegistry(Admin, keepers);

    hooksFactory = new MockHooksFactoryForEntitlements();
    hooksFactoryV25 = new MockHooksFactoryForEntitlements();
    address[] memory factories = new address[](2);
    factories[0] = address(hooksFactory);
    factories[1] = address(hooksFactoryV25);
    factory = new KYCRoleProviderFactory(Admin, registry, factories);

    providerA = _deployPolicy(
      'Non-US', KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS, KYCFlags.MaskAllRestrictions | KYCFlags.MaskCountryUS
    );
    providerB = _deployPolicy('Verified', KYCFlags.MaskVerified, KYCFlags.MaskAllRestrictions);
  }

  // ┌─ _deployPolicy ─────
  function _deployPolicy(string memory label, uint256 reqMask, uint256 forbMask) internal returns (address) {
    BankPolicy[] memory policies = new BankPolicy[](1);
    policies[0] = BankPolicy({ bank: KYCFlags.BankCore, requiredMask: reqMask, forbiddenMask: forbMask });

    vm.prank(Admin);
    return factory.deployRoleProvider(label, policies);
  }

  // ┌─ _deployFactory ─────
  /// @dev external sub-call prevents Forge `dynamic_test_linking` from short-circuiting constructor expects.
  function _deployFactory(
    address admin,
    KYCRegistry reg,
    address[] memory factories
  )
    external
    returns (KYCRoleProviderFactory)
  {
    return new KYCRoleProviderFactory(admin, reg, factories);
  }

  // ░░▒▒▓▓██ [ CONFIGURATION AND POLICY CATALOG ] ─────────────────────────────

  // ┌─ test_constructor_InvalidInputsRevert ─────
  function test_constructor_InvalidInputsRevert() external {
    address[] memory empty = new address[](0);
    vm.expectRevert(IManagedRoleProvider.InvalidAdministratorTransferTarget.selector);
    this._deployFactory(address(0), registry, empty);

    vm.expectRevert(IKYCRoleProviderFactory.InvalidRegistry.selector);
    this._deployFactory(Admin, KYCRegistry(address(0)), empty);

    address[] memory bad = new address[](1);
    bad[0] = address(0);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidHooksFactory.selector);
    this._deployFactory(Admin, registry, bad);

    assertTrue(factory.slotReclamationEnabled());
    assertTrue(factory.isApprovedHooksFactory(address(hooksFactory)));
    assertEq(factory.getApprovedHooksFactories().length, 2);
  }

  // ┌─ test_deployRoleProvider_ValidationAndDeduplication ─────
  function test_deployRoleProvider_ValidationAndDeduplication() external {
    BankPolicy[] memory one = new BankPolicy[](1);
    one[0] = BankPolicy(KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.MaskAllRestrictions);

    vm.prank(BorrowerA);
    vm.expectRevert(IManagedRoleProvider.CallerNotAdministrator.selector);
    factory.deployRoleProvider('x', one);

    vm.startPrank(Admin);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidPolicy.selector);
    factory.deployRoleProvider('empty', new BankPolicy[](0));

    BankPolicy[] memory emptyBank = new BankPolicy[](1);
    emptyBank[0] = BankPolicy(KYCFlags.BankCore, 0, 0);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidPolicy.selector);
    factory.deployRoleProvider('emptyBank', emptyBank);

    BankPolicy[] memory emptySecond = new BankPolicy[](2);
    emptySecond[0] = BankPolicy(KYCFlags.BankCore, KYCFlags.MaskVerified, 0);
    emptySecond[1] = BankPolicy(KYCFlags.BankCountries, 0, 0);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidPolicy.selector);
    factory.deployRoleProvider('emptySecond', emptySecond);

    BankPolicy[] memory forbidOnly = new BankPolicy[](1);
    forbidOnly[0] = BankPolicy(KYCFlags.BankCore, 0, KYCFlags.MaskAllRestrictions);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidPolicy.selector);
    factory.deployRoleProvider('forbidOnly', forbidOnly);

    BankPolicy[] memory unsorted = new BankPolicy[](2);
    unsorted[0] = BankPolicy(KYCFlags.BankCountries, KYCFlags.mask(1), 0);
    unsorted[1] = BankPolicy(KYCFlags.BankCore, KYCFlags.MaskVerified, 0);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidPolicy.selector);
    factory.deployRoleProvider('unsorted', unsorted);

    BankPolicy[] memory dupBank = new BankPolicy[](2);
    dupBank[0] = BankPolicy(KYCFlags.BankCore, KYCFlags.MaskVerified, 0);
    dupBank[1] = BankPolicy(KYCFlags.BankCore, KYCFlags.MaskCountryUS, 0);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidPolicy.selector);
    factory.deployRoleProvider('dupBank', dupBank);

    BankPolicy[] memory overlap = new BankPolicy[](1);
    overlap[0] = BankPolicy(KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.MaskVerified);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidPolicy.selector);
    factory.deployRoleProvider('overlap', overlap);

    // identical policy with a different name still collides on policyHash.
    vm.expectRevert(IKYCRoleProviderFactory.PolicyAlreadyDeployed.selector);
    factory.deployRoleProvider('Renamed Duplicate', one);
    vm.stopPrank();

    assertEq(factory.getRoleProvidersCount(), 2);
    assertEq(factory.getRoleProviders().length, 2);
    assertEq(factory.getRoleProviders(0, 1)[0], providerA);
    assertEq(factory.getRoleProviders(1, 5)[0], providerB);
    assertEq(factory.getRoleProviders(3, 5).length, 0);
    assertTrue(factory.isRoleProvider(providerA));

    vm.expectRevert(IKYCRoleProviderFactory.InvalidPaginationRange.selector);
    factory.getRoleProviders(2, 1);
  }

  // ┌─ test_setProviderAttachmentEnabled_GatesOnlyNewAttachments ─────
  function test_setProviderAttachmentEnabled_GatesOnlyNewAttachments() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks));

    vm.startPrank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);
    vm.expectRevert(IKYCRoleProviderFactory.UnknownRoleProvider.selector);
    factory.setProviderAttachmentEnabled(Stranger, false);
    factory.setProviderAttachmentEnabled(providerA, false);
    vm.stopPrank();

    assertFalse(factory.isProviderAttachmentEnabled(providerA));

    KYCRoleProviderAttachInputs memory inputs = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerA,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });

    vm.expectRevert(IKYCRoleProviderFactory.ProviderAttachmentDisabled.selector);
    hooks.callCreateRoleProvider(factory, abi.encode(inputs));

    // re-enable -> succeeds; disabling again afterward leaves live authorized hooks intact.
    vm.prank(Admin);
    factory.setProviderAttachmentEnabled(providerA, true);
    assertEq(hooks.callCreateRoleProvider(factory, abi.encode(inputs)), providerA);

    vm.prank(Admin);
    factory.setProviderAttachmentEnabled(providerA, false);
    assertTrue(factory.isHooksAuthorized(address(hooks)));
  }

  // ┌─ test_setHooksFactory_RemovalIsNotRetroactive ─────
  function test_setHooksFactory_RemovalIsNotRetroactive() external {
    MockHooksForFactory hooks1 = hooksFactory.createHooks(BorrowerA);
    MockHooksForFactory hooks2 = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks1));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 3);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 1);

    vm.prank(Admin);
    factory.setHooksFactory(address(hooksFactory), false);
    assertFalse(factory.isApprovedHooksFactory(address(hooksFactory)));

    // existing authorized hook stays live and can attach a 2nd provider at delta == 0.
    assertTrue(factory.isHooksAuthorized(address(hooks1)));
    KYCRoleProviderAttachInputs memory attachSecond = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerB,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    assertEq(hooks1.callCreateRoleProvider(factory, abi.encode(attachSecond)), providerB);

    // new authorizations and slot expansions on the removed factory revert.
    vm.startPrank(BorrowerA);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidHooksFactory.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks2), 1);

    vm.expectRevert(IKYCRoleProviderFactory.InvalidHooksFactory.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 2);
    vm.stopPrank();
  }

  // ░░▒▒▓▓██ [ ALLOWANCES AND HOOKS AUTHORIZATION ] ───────────────────────────

  // ┌─ test_authorizeHooks_ForwardAllowanceAndSoftSharedOverage ─────
  function test_authorizeHooks_ForwardAllowanceAndSoftSharedOverage() external {
    MockHooksForFactory hooks1 = hooksFactory.createHooks(BorrowerA);
    MockHooksForFactory hooks2 = hooksFactory.createHooks(BorrowerA);
    MockHooksForFactory fakeHooks = new MockHooksForFactory(BorrowerA);

    // unauthorized hooks report zero overage even with deployed markets.
    hooksFactory.createMarket(address(hooks2));
    assertFalse(factory.isHooksAuthorized(address(hooks2)));
    assertEq(factory.getHooksOverage(address(hooks2)), 0);

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);

    vm.startPrank(BorrowerA);
    vm.expectRevert(IKYCRoleProviderFactory.TargetCannotBeZero.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 0);

    vm.expectRevert(IKYCRoleProviderFactory.InvalidHooksInstance.selector);
    factory.authorizeHooks(address(hooksFactory), address(fakeHooks), 1);

    vm.expectRevert(IKYCRoleProviderFactory.InsufficientAllowance.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 3);

    // pre-allocate 1 slot on hooks1 (0 deployed -> overage 0), deploy 1 market -> authorized, overage 0.
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 1);
    vm.stopPrank();
    assertEq(factory.getHooksOverage(address(hooks1)), 0);

    hooksFactory.createMarket(address(hooks1));
    assertTrue(factory.isHooksAuthorized(address(hooks1)));
    assertEq(factory.getHooksOverage(address(hooks1)), 0);
    assertEq(factory.usedSlots(BorrowerA), 1);

    // adding extra markets onto an authorized shared hook keeps live markets running and reports exact overage.
    hooksFactory.createMarket(address(hooks1));
    hooksFactory.createMarket(address(hooks1));
    assertTrue(factory.isHooksAuthorized(address(hooks1)));
    assertEq(factory.getHooksOverage(address(hooks1)), 2);

    // cannot attach another policy via createRoleProvider or expand below deployed count until trued up.
    KYCRoleProviderAttachInputs memory attach = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerB,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    vm.expectRevert(IKYCRoleProviderFactory.TargetBelowCurrentMarkets.selector);
    hooks1.callCreateRoleProvider(factory, abi.encode(attach));

    vm.prank(BorrowerA);
    vm.expectRevert(IKYCRoleProviderFactory.TargetBelowCurrentMarkets.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 1);

    // raising allowance to 3 and topping up hooks1 clears overage back to zero.
    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 3);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 3);

    assertTrue(factory.isHooksAuthorized(address(hooks1)));
    assertEq(factory.getHooksOverage(address(hooks1)), 0);
    assertEq(factory.usedSlots(BorrowerA), 3);

    // lowering borrowerAllowance below usedSlots never breaks live hooks, only blocks new hooks.
    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);
    assertTrue(factory.isHooksAuthorized(address(hooks1)));

    vm.prank(BorrowerA);
    vm.expectRevert(IKYCRoleProviderFactory.InsufficientAllowance.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks2), 1);
    assertFalse(factory.isHooksAuthorized(address(hooks2)));
  }

  // ┌─ test_createRoleProvider_OneTxAttachAndZeroSlotSecondPolicy ─────
  function test_createRoleProvider_OneTxAttachAndZeroSlotSecondPolicy() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);

    KYCRoleProviderAttachInputs memory first = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerA,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    assertEq(hooks.callCreateRoleProvider(factory, abi.encode(first)), providerA);
    assertEq(factory.usedSlots(BorrowerA), 1);
    assertEq(factory.getBorrowerAuthorizedHooksCount(BorrowerA), 1);
    assertEq(factory.getBorrowerAuthorizedHooks(BorrowerA, 0, 5)[0], address(hooks));

    // attaching a 2nd policy to the same hooks instance consumes 0 slots and succeeds even at cap.
    KYCRoleProviderAttachInputs memory second = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerB,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    assertEq(hooks.callCreateRoleProvider(factory, abi.encode(second)), providerB);
    assertEq(factory.usedSlots(BorrowerA), 1);

    // factory mismatch or unknown provider reverts.
    KYCRoleProviderAttachInputs memory wrongFactory = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactoryV25),
      provider: providerB,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    vm.expectRevert(IKYCRoleProviderFactory.HooksFactoryMismatch.selector);
    hooks.callCreateRoleProvider(factory, abi.encode(wrongFactory));

    KYCRoleProviderAttachInputs memory unknown = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: Stranger,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    vm.expectRevert(IKYCRoleProviderFactory.UnknownRoleProvider.selector);
    hooks.callCreateRoleProvider(factory, abi.encode(unknown));
  }

  // ┌─ test_reduceUnusedSlots_RefundsAndClearsEmptyHooks ─────
  function test_reduceUnusedSlots_RefundsAndClearsEmptyHooks() external {
    MockHooksForFactory emptyHooks = hooksFactory.createHooks(BorrowerA);
    MockHooksForFactory activeHooks = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(activeHooks));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 5);

    vm.startPrank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(emptyHooks), 2);
    factory.authorizeHooks(address(hooksFactory), address(activeHooks), 3);
    assertEq(factory.usedSlots(BorrowerA), 5);

    // cannot reduce below deployed markets (1) or equal/above approved count (3).
    vm.expectRevert(IKYCRoleProviderFactory.InvalidSlotReduction.selector);
    factory.reduceUnusedSlots(address(activeHooks), 0);
    vm.expectRevert(IKYCRoleProviderFactory.InvalidSlotReduction.selector);
    factory.reduceUnusedSlots(address(activeHooks), 3);

    factory.reduceUnusedSlots(address(activeHooks), 1);
    assertEq(factory.usedSlots(BorrowerA), 3);
    assertTrue(factory.isHooksAuthorized(address(activeHooks)));

    // reducing an empty hooks instance to 0 refunds all slots and removes its record cleanly.
    factory.reduceUnusedSlots(address(emptyHooks), 0);
    vm.stopPrank();

    assertEq(factory.usedSlots(BorrowerA), 1);
    assertFalse(factory.isHooksAuthorized(address(emptyHooks)));
    assertEq(factory.getBorrowerAuthorizedHooksCount(BorrowerA), 1);

    // can cleanly re-authorize emptyHooks later.
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(emptyHooks), 1);
    assertEq(factory.usedSlots(BorrowerA), 2);
    assertTrue(factory.isHooksAuthorized(address(emptyHooks)));
  }

  // ┌─ test_hooksTransfer_CannotSpendPreviousBorrowersAllowance ─────
  function test_hooksTransfer_CannotSpendPreviousBorrowersAllowance() external {
    MockHooksForFactory hooks = hooksFactoryV25.createHooks(BorrowerA);
    MockMarketForFactory m1 = hooksFactoryV25.createMarket(address(hooks));

    vm.startPrank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 3);
    factory.setBorrowerAllowance(BorrowerB, 3);
    vm.stopPrank();

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactoryV25), address(hooks), 1);

    // simulate v2.5 hooks administrator transfer from BorrowerA -> BorrowerB.
    hooks.setBorrower(BorrowerB);

    // live market still works, and attaching another policy at delta == 0 still works.
    assertTrue(factory.isHooksAuthorized(address(hooks)));
    KYCRoleProviderAttachInputs memory attach = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactoryV25),
      provider: providerB,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    assertEq(hooks.callCreateRoleProvider(factory, abi.encode(attach)), providerB);

    // BorrowerB cannot expand approvedMarketCount using BorrowerA's allowance.
    hooksFactoryV25.createMarket(address(hooks));
    assertEq(factory.getHooksOverage(address(hooks)), 1);
    KYCRoleProviderAttachInputs memory expand = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactoryV25),
      provider: providerB,
      targetApprovedMarketCount: 2,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    vm.expectRevert(IKYCRoleProviderFactory.HooksBorrowerMismatch.selector);
    hooks.callCreateRoleProvider(factory, abi.encode(expand));

    // closing m1 while m2 is open absorbs the freed slot into m2 (approved 1->2, BorrowerA still holds 1 active slot).
    m1.close();
    factory.reclaimClosedMarket(address(hooks), 0);
    assertEq(factory.usedSlots(BorrowerA), 1);
    assertEq(factory.usedSlots(BorrowerB), 0);
    assertEq(factory.getHooksOverage(address(hooks)), 0);

    // BorrowerB self-migrates hooks borrower (moves m2's 1 active slot from A -> B), unblocking future expansions.
    vm.prank(BorrowerB);
    factory.migrateHooksBorrower(address(hooks));
    assertEq(factory.getHooksAuthorization(address(hooks)).borrower, BorrowerB);
    assertEq(factory.getBorrowerAuthorizedHooksCount(BorrowerA), 0);
    assertEq(factory.getBorrowerAuthorizedHooksCount(BorrowerB), 1);
    assertEq(factory.usedSlots(BorrowerA), 0);
    assertEq(factory.usedSlots(BorrowerB), 1);

    hooksFactoryV25.createMarket(address(hooks));
    KYCRoleProviderAttachInputs memory expandThree = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactoryV25),
      provider: providerB,
      targetApprovedMarketCount: 3,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    assertEq(hooks.callCreateRoleProvider(factory, abi.encode(expandThree)), providerB);
    assertEq(factory.usedSlots(BorrowerA), 0);
    assertEq(factory.usedSlots(BorrowerB), 2);
    assertTrue(factory.isHooksAuthorized(address(hooks)));
    assertEq(factory.getHooksOverage(address(hooks)), 0);
  }

  // ┌─ test_migrateHooksBorrower_SelfServiceAndAdminWithActiveSlots ─────
  function test_migrateHooksBorrower_SelfServiceAndAdminWithActiveSlots() external {
    MockHooksForFactory hooks = hooksFactoryV25.createHooks(BorrowerA);
    MockMarketForFactory m1 = hooksFactoryV25.createMarket(address(hooks));
    MockMarketForFactory m2 = hooksFactoryV25.createMarket(address(hooks));

    vm.startPrank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 3);
    factory.setBorrowerAllowance(BorrowerB, 1);
    vm.stopPrank();

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactoryV25), address(hooks), 2);

    // unchanged borrower reverts.
    vm.prank(Admin);
    vm.expectRevert(IKYCRoleProviderFactory.BorrowerUnchanged.selector);
    factory.migrateHooksBorrower(address(hooks));

    // rotate hooks admin to BorrowerB; stranger and old borrower cannot migrate.
    hooks.setBorrower(BorrowerB);
    vm.prank(Stranger);
    vm.expectRevert(IKYCRoleProviderFactory.CallerNotHooksBorrowerOrAdmin.selector);
    factory.migrateHooksBorrower(address(hooks));
    vm.prank(BorrowerA);
    vm.expectRevert(IKYCRoleProviderFactory.CallerNotHooksBorrowerOrAdmin.selector);
    factory.migrateHooksBorrower(address(hooks));

    // 2 active slots exceed BorrowerB's allowance of 1 -> reverts.
    vm.prank(BorrowerB);
    vm.expectRevert(IKYCRoleProviderFactory.InsufficientAllowance.selector);
    factory.migrateHooksBorrower(address(hooks));

    // close & reclaim m1 under BorrowerA -> 1 active slot remains; now BorrowerB can self-migrate.
    m1.close();
    factory.reclaimClosedMarket(address(hooks), 0);
    assertEq(factory.usedSlots(BorrowerA), 1);
    assertEq(factory.getHooksAuthorization(address(hooks)).reclaimedMarketCount, 1);

    vm.prank(BorrowerB);
    factory.migrateHooksBorrower(address(hooks));
    assertEq(factory.usedSlots(BorrowerA), 0);
    assertEq(factory.usedSlots(BorrowerB), 1);

    // closing m2 now credits BorrowerB cleanly without underflow.
    m2.close();
    factory.reclaimClosedMarket(address(hooks), 1);
    assertEq(factory.usedSlots(BorrowerB), 0);
    assertEq(factory.getHooksAuthorization(address(hooks)).reclaimedMarketCount, 2);
  }

  // ░░▒▒▓▓██ [ CLOSED MARKET RECLAMATION ] ────────────────────────────────────

  // ┌─ test_firstAuthorization_ReclaimsPreClosedMarkets ─────
  function test_firstAuthorization_ReclaimsPreClosedMarkets() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m0 = hooksFactory.createMarket(address(hooks));
    MockMarketForFactory m1 = hooksFactory.createMarket(address(hooks));
    hooksFactory.createMarket(address(hooks)); // m2 stays open

    m0.close();
    m1.close();

    // borrower has allowance 1, hooks has 3 historical markets (2 closed, 1 open).
    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);

    ClosedMarketClaim[] memory claims = new ClosedMarketClaim[](2);
    claims[0] = ClosedMarketClaim({ hooksInstance: address(hooks), marketIndex: 0 });
    claims[1] = ClosedMarketClaim({ hooksInstance: address(hooks), marketIndex: 1 });

    // disabled reclamation blocks pre-closed offset.
    vm.prank(Admin);
    factory.setSlotReclamationEnabled(false);
    KYCRoleProviderAttachInputs memory attach = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerA,
      targetApprovedMarketCount: 3,
      closedMarketsToReclaim: claims
    });
    vm.expectRevert(IKYCRoleProviderFactory.SlotReclamationDisabled.selector);
    hooks.callCreateRoleProvider(factory, abi.encode(attach));

    // re-enable: duplicate index is skipped inline (nets only 1 slot, not 2, so allowance 1 still reverts).
    vm.prank(Admin);
    factory.setSlotReclamationEnabled(true);
    ClosedMarketClaim[] memory dupClaims = new ClosedMarketClaim[](2);
    dupClaims[0] = ClosedMarketClaim({ hooksInstance: address(hooks), marketIndex: 0 });
    dupClaims[1] = ClosedMarketClaim({ hooksInstance: address(hooks), marketIndex: 0 });
    KYCRoleProviderAttachInputs memory dupAttach = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerA,
      targetApprovedMarketCount: 3,
      closedMarketsToReclaim: dupClaims
    });
    vm.expectRevert(IKYCRoleProviderFactory.InsufficientAllowance.selector);
    hooks.callCreateRoleProvider(factory, abi.encode(dupAttach));

    // valid pre-closed claims offset the 2 closed markets, charging net 1 slot in one tx.
    vm.recordLogs();
    assertEq(hooks.callCreateRoleProvider(factory, abi.encode(attach)), providerA);
    Vm.Log[] memory logs = vm.getRecordedLogs();
    assertEq(logs[0].topics[0], IKYCRoleProviderFactory.HooksAuthorized.selector);
    assertEq(logs[1].topics[0], IKYCRoleProviderFactory.ClosedMarketSlotReclaimed.selector);
    assertEq(logs[2].topics[0], IKYCRoleProviderFactory.ClosedMarketSlotReclaimed.selector);
    assertEq(factory.usedSlots(BorrowerA), 1);
    assertTrue(factory.closedMarketReclaimed(address(m0)));
    assertTrue(factory.closedMarketReclaimed(address(m1)));
    assertTrue(factory.isHooksAuthorized(address(hooks)));

    HooksAuthorization memory auth = factory.getHooksAuthorization(address(hooks));
    assertEq(auth.approvedMarketCount, 3);
    assertEq(auth.reclaimedMarketCount, 2);

    // cannot reclaim m0 a second time.
    vm.expectRevert(IKYCRoleProviderFactory.MarketAlreadyReclaimed.selector);
    factory.reclaimClosedMarket(address(hooks), 0);
  }

  // ┌─ test_fullyReclaimedFirstAuthorizationHasNoActiveSlot ─────
  function test_fullyReclaimedFirstAuthorizationHasNoActiveSlot() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory market = hooksFactory.createMarket(address(hooks));
    market.close();
    ClosedMarketClaim[] memory claims = new ClosedMarketClaim[](1);
    claims[0] = ClosedMarketClaim(address(hooks), 0);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 1, claims);
    assertTrue(factory.closedMarketReclaimed(address(market)));
    assertEq(factory.usedSlots(BorrowerA), 0);
    assertFalse(factory.isHooksAuthorized(address(hooks)));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 2);
    assertEq(factory.usedSlots(BorrowerA), 1);
    assertTrue(factory.isHooksAuthorized(address(hooks)));
  }

  // ┌─ test_secondPolicyAtSameTargetReclaimsClosedSlot ─────
  function test_secondPolicyAtSameTargetReclaimsClosedSlot() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory market = hooksFactory.createMarket(address(hooks));
    hooksFactory.createMarket(address(hooks));
    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);

    KYCRoleProviderAttachInputs memory attach = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerA,
      targetApprovedMarketCount: 2,
      closedMarketsToReclaim: new ClosedMarketClaim[](0)
    });
    assertEq(hooks.callCreateRoleProvider(factory, abi.encode(attach)), providerA);
    market.close();
    attach.provider = providerB;
    attach.closedMarketsToReclaim = new ClosedMarketClaim[](1);
    attach.closedMarketsToReclaim[0] = ClosedMarketClaim(address(hooks), 0);
    assertEq(hooks.callCreateRoleProvider(factory, abi.encode(attach)), providerB);

    HooksAuthorization memory auth = factory.getHooksAuthorization(address(hooks));
    assertEq(auth.approvedMarketCount, 2);
    assertEq(auth.reclaimedMarketCount, 1);
    assertTrue(factory.closedMarketReclaimed(address(market)));
    assertEq(factory.usedSlots(BorrowerA), 1);
    assertTrue(factory.isHooksAuthorized(address(hooks)));
  }

  // ┌─ test_expandAuthorization_ReclaimsOverCapClosedMarket ─────
  function test_expandAuthorization_ReclaimsOverCapClosedMarket() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m0 = hooksFactory.createMarket(address(hooks));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 1);
    assertTrue(factory.isHooksAuthorized(address(hooks)));
    assertEq(factory.usedSlots(BorrowerA), 1);

    // deploying m1 over cap keeps live m0 authorized while flagging overage = 1; close m1.
    MockMarketForFactory m1 = hooksFactory.createMarket(address(hooks));
    assertTrue(factory.isHooksAuthorized(address(hooks)));
    assertEq(factory.getHooksOverage(address(hooks)), 1);
    m1.close();

    // standalone reclaim above ceiling still reverts; plain expand still lacks allowance.
    vm.expectRevert(IKYCRoleProviderFactory.MarketIndexOutOfBounds.selector);
    factory.reclaimClosedMarket(address(hooks), 1);
    vm.prank(BorrowerA);
    vm.expectRevert(IKYCRoleProviderFactory.InsufficientAllowance.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 2);

    // even if admin lowers allowance below live usedSlots (1 -> 0), zero-net true-up clears overage.
    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 0);

    ClosedMarketClaim[] memory claims = new ClosedMarketClaim[](1);
    claims[0] = ClosedMarketClaim({ hooksInstance: address(hooks), marketIndex: 1 });
    vm.recordLogs();
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 2, claims);
    Vm.Log[] memory logs = vm.getRecordedLogs();
    assertEq(logs[0].topics[0], IKYCRoleProviderFactory.HooksAuthorized.selector);
    assertEq(logs[1].topics[0], IKYCRoleProviderFactory.ClosedMarketSlotReclaimed.selector);

    assertTrue(factory.isHooksAuthorized(address(hooks)));
    assertEq(factory.getHooksOverage(address(hooks)), 0);
    assertTrue(factory.closedMarketReclaimed(address(m1)));
    assertEq(factory.usedSlots(BorrowerA), 1);
    HooksAuthorization memory auth = factory.getHooksAuthorization(address(hooks));
    assertEq(auth.approvedMarketCount, 2);
    assertEq(auth.reclaimedMarketCount, 1);

    // m1 cannot be reclaimed again standalone.
    vm.expectRevert(IKYCRoleProviderFactory.MarketAlreadyReclaimed.selector);
    factory.reclaimClosedMarket(address(hooks), 1);

    // net-refund true-up (closedOnHooks > delta): deploy m2, close both m0 (old band) and m2 (new band) at allowance 0.
    MockMarketForFactory m2 = hooksFactory.createMarket(address(hooks));
    assertEq(factory.getHooksOverage(address(hooks)), 1);
    m0.close();
    m2.close();

    ClosedMarketClaim[] memory both = new ClosedMarketClaim[](2);
    both[0] = ClosedMarketClaim({ hooksInstance: address(hooks), marketIndex: 0 });
    both[1] = ClosedMarketClaim({ hooksInstance: address(hooks), marketIndex: 2 });
    vm.recordLogs();
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 3, both);
    Vm.Log[] memory refundLogs = vm.getRecordedLogs();
    assertEq(refundLogs.length, 3);
    assertEq(refundLogs[0].topics[0], IKYCRoleProviderFactory.HooksAuthorized.selector);
    assertEq(refundLogs[1].topics[0], IKYCRoleProviderFactory.ClosedMarketSlotReclaimed.selector);
    assertEq(refundLogs[2].topics[0], IKYCRoleProviderFactory.ClosedMarketSlotReclaimed.selector);

    assertEq(factory.getHooksOverage(address(hooks)), 0);
    assertEq(factory.usedSlots(BorrowerA), 0);
    auth = factory.getHooksAuthorization(address(hooks));
    assertEq(auth.approvedMarketCount, 3);
    assertEq(auth.reclaimedMarketCount, 3);
  }

  // ┌─ test_expandAuthorization_PartialNetStillChecksAllowance ─────
  function test_expandAuthorization_PartialNetStillChecksAllowance() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks)); // m0 stays open

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 1);

    // deploy two over-cap markets: close m1, leave m2 open (netDelta = 2 - 1 = 1).
    MockMarketForFactory m1 = hooksFactory.createMarket(address(hooks));
    hooksFactory.createMarket(address(hooks));
    m1.close();

    ClosedMarketClaim[] memory claims = new ClosedMarketClaim[](1);
    claims[0] = ClosedMarketClaim({ hooksInstance: address(hooks), marketIndex: 1 });

    // partial net still requires allowance for the open m2; must revert at allowance 1.
    vm.prank(BorrowerA);
    vm.expectRevert(IKYCRoleProviderFactory.InsufficientAllowance.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 3, claims);

    // bumping allowance to 2 succeeds and charges netDelta == 1 (total usedSlots = 2).
    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 3, claims);
    assertEq(factory.usedSlots(BorrowerA), 2);
    assertEq(factory.getHooksOverage(address(hooks)), 0);
    assertTrue(factory.isHooksAuthorized(address(hooks)));
  }

  // ┌─ test_reclaimClosedMarket_AbsorbsOverageOnOverCapHook ─────
  function test_reclaimClosedMarket_AbsorbsOverageOnOverCapHook() external {
    MockHooksForFactory hooks1 = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m0 = hooksFactory.createMarket(address(hooks1));
    MockMarketForFactory m1 = hooksFactory.createMarket(address(hooks1));
    MockHooksForFactory hooks2 = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks2));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 2);

    // deploy m2 over cap on hooks1 (approved 2, deployed 3, overage 1); close m0.
    MockMarketForFactory m2 = hooksFactory.createMarket(address(hooks1));
    assertEq(factory.getHooksOverage(address(hooks1)), 1);
    m0.close();

    // inline reclaim on over-cap hooks1 absorbs m0 into m2 instead of freeing a slot for hooks2.
    ClosedMarketClaim[] memory launder = new ClosedMarketClaim[](1);
    launder[0] = ClosedMarketClaim({ hooksInstance: address(hooks1), marketIndex: 0 });
    vm.prank(BorrowerA);
    vm.expectRevert(IKYCRoleProviderFactory.InsufficientAllowance.selector);
    factory.authorizeHooks(address(hooksFactory), address(hooks2), 1, launder);

    // standalone reclaim absorbs m0 into approvedMarketCount (2->3), keeps usedSlots == 2, clears overage.
    vm.recordLogs();
    factory.reclaimClosedMarket(address(hooks1), 0);
    Vm.Log[] memory logs = vm.getRecordedLogs();
    assertEq(logs.length, 2);
    assertEq(logs[0].topics[0], IKYCRoleProviderFactory.HooksAuthorized.selector);
    assertEq(logs[1].topics[0], IKYCRoleProviderFactory.ClosedMarketSlotReclaimed.selector);

    assertEq(factory.usedSlots(BorrowerA), 2);
    assertEq(factory.getHooksOverage(address(hooks1)), 0);
    HooksAuthorization memory auth = factory.getHooksAuthorization(address(hooks1));
    assertEq(auth.approvedMarketCount, 3);
    assertEq(auth.reclaimedMarketCount, 1);

    // once overage is 0, closing m1 refunds usedSlots (2 -> 1) and lets hooks2 authorize.
    m1.close();
    factory.reclaimClosedMarket(address(hooks1), 1);
    assertEq(factory.usedSlots(BorrowerA), 1);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks2), 1);
    assertEq(factory.usedSlots(BorrowerA), 2);

    // batch reclaim with overage: deploy m3 (overage 1), close m2 & m3 -> claim 1 absorbs, claim 2 refunds.
    MockMarketForFactory m3 = hooksFactory.createMarket(address(hooks1));
    assertEq(factory.getHooksOverage(address(hooks1)), 1);
    m2.close();
    m3.close();

    ClosedMarketClaim[] memory batch = new ClosedMarketClaim[](2);
    batch[0] = ClosedMarketClaim({ hooksInstance: address(hooks1), marketIndex: 2 });
    batch[1] = ClosedMarketClaim({ hooksInstance: address(hooks1), marketIndex: 3 });
    factory.reclaimClosedMarkets(batch);

    assertEq(factory.getHooksOverage(address(hooks1)), 0);
    assertEq(factory.usedSlots(BorrowerA), 1); // only hooks2 remains active
    auth = factory.getHooksAuthorization(address(hooks1));
    assertEq(auth.approvedMarketCount, 4);
    assertEq(auth.reclaimedMarketCount, 4);
    assertFalse(factory.isHooksAuthorized(address(hooks1)));
    assertTrue(factory.isHooksAuthorized(address(hooks2)));
  }

  // ┌─ test_inlineReclaim_SkipsAlreadyReclaimedMarket ─────
  function test_inlineReclaim_SkipsAlreadyReclaimedMarket() external {
    MockHooksForFactory hooks1 = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m0 = hooksFactory.createMarket(address(hooks1));
    MockHooksForFactory hooks2 = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks2));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 1);
    m0.close();

    // stranger permissionlessly reclaims m0 before borrower's inline attach lands.
    vm.prank(Stranger);
    factory.reclaimClosedMarket(address(hooks1), 0);
    assertEq(factory.usedSlots(BorrowerA), 0);

    // standalone batch reclaim still reverts on already-reclaimed market.
    ClosedMarketClaim[] memory claims = new ClosedMarketClaim[](1);
    claims[0] = ClosedMarketClaim({ hooksInstance: address(hooks1), marketIndex: 0 });
    vm.expectRevert(IKYCRoleProviderFactory.MarketAlreadyReclaimed.selector);
    factory.reclaimClosedMarkets(claims);

    // inline createRoleProvider skips the already-reclaimed claim and attaches cleanly.
    KYCRoleProviderAttachInputs memory attach = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerA,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: claims
    });
    assertEq(hooks2.callCreateRoleProvider(factory, abi.encode(attach)), providerA);
    assertEq(factory.usedSlots(BorrowerA), 1);
    assertTrue(factory.isHooksAuthorized(address(hooks2)));

    // delta == 0 expansion with a stale claim also skips cleanly.
    assertEq(hooks2.callCreateRoleProvider(factory, abi.encode(attach)), providerA);
    assertEq(factory.usedSlots(BorrowerA), 1);
  }

  // ┌─ test_reclaimClosedMarket_BlocksReentrantMarket ─────
  function test_reclaimClosedMarket_BlocksReentrantMarket() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m0 = hooksFactory.createMarket(address(hooks));
    hooksFactory.createMarket(address(hooks)); // m1 keeps usedSlots > 1 to catch double-decrement

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 2);

    m0.close();
    m0.armReentrancy(factory, address(hooks), 0);

    vm.expectRevert(ReentrancyGuard.NoReentrantCalls.selector);
    factory.reclaimClosedMarket(address(hooks), 0);

    assertEq(factory.usedSlots(BorrowerA), 2);
    assertFalse(factory.closedMarketReclaimed(address(m0)));
    assertEq(factory.getHooksAuthorization(address(hooks)).reclaimedMarketCount, 0);
  }

  // ┌─ test_reclaimClosedMarket_PerMarketWithoutHookRetirement ─────
  function test_reclaimClosedMarket_PerMarketWithoutHookRetirement() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m1 = hooksFactory.createMarket(address(hooks));
    MockMarketForFactory m2 = hooksFactory.createMarket(address(hooks));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 2);
    assertEq(factory.usedSlots(BorrowerA), 2);

    // close only m1; m2 stays open on the same hooks instance.
    m1.close();
    factory.reclaimClosedMarket(address(hooks), 0);

    assertEq(factory.usedSlots(BorrowerA), 1);
    assertTrue(factory.closedMarketReclaimed(address(m1)));
    // hooks stays authorized for m2 with approvedMarketCount still 2.
    assertTrue(factory.isHooksAuthorized(address(hooks)));
    HooksAuthorization memory auth = factory.getHooksAuthorization(address(hooks));
    assertEq(auth.approvedMarketCount, 2);

    // borrower can reuse the reclaimed slot to add m3 on the SAME hooks instance (m2 stays live throughout).
    hooksFactory.createMarket(address(hooks));
    assertTrue(factory.isHooksAuthorized(address(hooks)));
    assertEq(factory.getHooksOverage(address(hooks)), 1);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 3);
    assertTrue(factory.isHooksAuthorized(address(hooks)));
    assertEq(factory.getHooksOverage(address(hooks)), 0);
    assertEq(factory.usedSlots(BorrowerA), 2);
    assertFalse(m2.isClosed());
  }

  // ┌─ test_reclaimClosedMarket_CommitsProjectedClosureViaUpdateState ─────
  function test_reclaimClosedMarket_CommitsProjectedClosureViaUpdateState() external {
    MockHooksForFactory hooks = hooksFactoryV25.createHooks(BorrowerA);
    MockMarketForFactory m1 = hooksFactoryV25.createMarket(address(hooks));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactoryV25), address(hooks), 1);

    // simulates v2.5 projected repayment closure committed only when `updateState()` executes.
    m1.setProjectedClosure(true);
    assertFalse(m1.isClosed());

    factory.reclaimClosedMarket(address(hooks), 0);
    assertEq(m1.updateStateCalls(), 1);
    assertTrue(m1.isClosed());
    assertEq(factory.usedSlots(BorrowerA), 0);
  }

  // ┌─ test_reclaimClosedMarket_MarketHasOutstandingSupply ─────
  function test_reclaimClosedMarket_MarketHasOutstandingSupply() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory market = hooksFactory.createMarket(address(hooks));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 1);

    market.close();
    market.setScaledTotalSupply(1);
    vm.expectRevert(IKYCRoleProviderFactory.MarketHasOutstandingSupply.selector);
    factory.reclaimClosedMarket(address(hooks), 0);

    assertFalse(factory.closedMarketReclaimed(address(market)), 'mark rolled back');
    assertEq(factory.usedSlots(BorrowerA), 1, 'slot remains charged');
    assertTrue(factory.isHooksAuthorized(address(hooks)), 'credentials remain available');

    market.setScaledTotalSupply(0);
    factory.reclaimClosedMarket(address(hooks), 0);
    assertTrue(factory.closedMarketReclaimed(address(market)), 'market reclaimed');
    assertEq(factory.usedSlots(BorrowerA), 0, 'slot returned');
    assertFalse(factory.isHooksAuthorized(address(hooks)), 'last slot reclaimed');
  }

  // ┌─ test_reclaimClosedMarket_GuardsAndToggle ─────
  function test_reclaimClosedMarket_GuardsAndToggle() external {
    MockHooksForFactory hooks = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m1 = hooksFactory.createMarket(address(hooks));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks), 2);

    // open market reverts.
    vm.expectRevert(IKYCRoleProviderFactory.MarketNotClosed.selector);
    factory.reclaimClosedMarket(address(hooks), 0);

    // index within approvedMarketCount (2) but >= currentMarkets (1) reverts cleanly, no underflow.
    vm.expectRevert(IKYCRoleProviderFactory.MarketIndexOutOfBounds.selector);
    factory.reclaimClosedMarket(address(hooks), 1);

    // sneaking a 3rd unapproved market (index 2 >= approvedMarketCount 2) and closing it cannot manufacture credit.
    hooksFactory.createMarket(address(hooks));
    MockMarketForFactory snuck = hooksFactory.createMarket(address(hooks));
    snuck.close();
    vm.expectRevert(IKYCRoleProviderFactory.MarketIndexOutOfBounds.selector);
    factory.reclaimClosedMarket(address(hooks), 2);

    // admin toggle disables reclamation.
    m1.close();
    vm.prank(Admin);
    factory.setSlotReclamationEnabled(false);
    vm.expectRevert(IKYCRoleProviderFactory.SlotReclamationDisabled.selector);
    factory.reclaimClosedMarket(address(hooks), 0);

    // re-enable -> succeeds once, second attempt reverts.
    vm.prank(Admin);
    factory.setSlotReclamationEnabled(true);
    factory.reclaimClosedMarket(address(hooks), 0);
    vm.expectRevert(IKYCRoleProviderFactory.MarketAlreadyReclaimed.selector);
    factory.reclaimClosedMarket(address(hooks), 0);
  }

  // ┌─ test_inlineReclaim_AuthorizeAndAttachAtCap ─────
  function test_inlineReclaim_AuthorizeAndAttachAtCap() external {
    MockHooksForFactory hooks1 = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m1 = hooksFactory.createMarket(address(hooks1));
    MockHooksForFactory hooks2 = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks2));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 1);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 1);
    m1.close();
    m1.setScaledTotalSupply(1);

    // at cap (1/1), borrower reclaims m1 and attaches KYC to hooks2 in a single tx.
    ClosedMarketClaim[] memory claims = new ClosedMarketClaim[](1);
    claims[0] = ClosedMarketClaim({ hooksInstance: address(hooks1), marketIndex: 0 });
    KYCRoleProviderAttachInputs memory inputs = KYCRoleProviderAttachInputs({
      hooksFactory: address(hooksFactory),
      provider: providerA,
      targetApprovedMarketCount: 1,
      closedMarketsToReclaim: claims
    });

    vm.expectRevert(IKYCRoleProviderFactory.MarketHasOutstandingSupply.selector);
    hooks2.callCreateRoleProvider(factory, abi.encode(inputs));
    assertFalse(factory.closedMarketReclaimed(address(m1)));
    assertEq(factory.usedSlots(BorrowerA), 1);

    m1.setScaledTotalSupply(0);
    assertEq(hooks2.callCreateRoleProvider(factory, abi.encode(inputs)), providerA);
    assertEq(factory.usedSlots(BorrowerA), 1);
    assertTrue(factory.closedMarketReclaimed(address(m1)));
    assertTrue(factory.isHooksAuthorized(address(hooks2)));
  }

  // ┌─ test_batchReclaimAndFourArgAuthorizeHooks ─────
  function test_batchReclaimAndFourArgAuthorizeHooks() external {
    MockHooksForFactory hooks1 = hooksFactory.createHooks(BorrowerA);
    MockMarketForFactory m1 = hooksFactory.createMarket(address(hooks1));
    MockMarketForFactory m2 = hooksFactory.createMarket(address(hooks1));
    MockHooksForFactory hooks2 = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks2));
    MockHooksForFactory hooks3 = hooksFactory.createHooks(BorrowerA);
    hooksFactory.createMarket(address(hooks3));

    vm.prank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 2);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks1), 2);

    m1.close();
    m2.close();

    // 4-arg authorizeHooks reclaims m1 inline to fund hooks2.
    ClosedMarketClaim[] memory singleClaim = new ClosedMarketClaim[](1);
    singleClaim[0] = ClosedMarketClaim({ hooksInstance: address(hooks1), marketIndex: 0 });
    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks2), 1, singleClaim);
    assertEq(factory.usedSlots(BorrowerA), 2);

    // batch reclaim m2, then authorize hooks3.
    ClosedMarketClaim[] memory batchClaim = new ClosedMarketClaim[](1);
    batchClaim[0] = ClosedMarketClaim({ hooksInstance: address(hooks1), marketIndex: 1 });
    factory.reclaimClosedMarkets(batchClaim);
    assertEq(factory.usedSlots(BorrowerA), 1);

    vm.prank(BorrowerA);
    factory.authorizeHooks(address(hooksFactory), address(hooks3), 1);
    assertEq(factory.usedSlots(BorrowerA), 2);
  }

  // ┌─ test_slotConservation_MultiBorrowerFuzz ─────
  function test_slotConservation_MultiBorrowerFuzz(uint8[24] calldata actions, uint8[24] calldata targets) external {
    MockHooksForFactory[4] memory hooksList = [
      hooksFactory.createHooks(BorrowerA),
      hooksFactory.createHooks(BorrowerA),
      hooksFactory.createHooks(BorrowerB),
      hooksFactory.createHooks(BorrowerB)
    ];

    vm.startPrank(Admin);
    factory.setBorrowerAllowance(BorrowerA, 10);
    factory.setBorrowerAllowance(BorrowerB, 10);
    vm.stopPrank();

    for (uint256 step; step < 24; ++step) {
      MockHooksForFactory h = hooksList[targets[step] % 4];
      uint256 op = actions[step] % 7;

      if (op == 0) {
        hooksFactory.createMarket(address(h));
      } else if (op == 1 || op == 2) {
        HooksAuthorization memory auth = factory.getHooksAuthorization(address(h));
        uint32 deployed = uint32(hooksFactory.getMarketsForHooksInstanceCount(address(h)));
        uint32 nextTarget = (auth.approvedMarketCount > deployed ? auth.approvedMarketCount : deployed) + 1;
        address owner = h.borrower();
        if (auth.approvedMarketCount == 0 || auth.borrower == owner) {
          uint32 delta = nextTarget - auth.approvedMarketCount;
          if (uint256(factory.usedSlots(owner)) + delta <= factory.borrowerAllowance(owner)) {
            if (op == 1) {
              vm.prank(owner);
              factory.authorizeHooks(address(hooksFactory), address(h), nextTarget);
            } else {
              KYCRoleProviderAttachInputs memory inputs = KYCRoleProviderAttachInputs({
                hooksFactory: address(hooksFactory),
                provider: providerA,
                targetApprovedMarketCount: nextTarget,
                closedMarketsToReclaim: new ClosedMarketClaim[](0)
              });
              h.callCreateRoleProvider(factory, abi.encode(inputs));
            }
          }
        }
      } else if (op == 3) {
        HooksAuthorization memory auth = factory.getHooksAuthorization(address(h));
        uint32 deployed = uint32(hooksFactory.getMarketsForHooksInstanceCount(address(h)));
        if (auth.approvedMarketCount > deployed) {
          // exercises both partial reduction and full delete-to-0 on empty hooks.
          uint32 reduced = (targets[step] & 1 == 0) ? deployed : auth.approvedMarketCount - 1;
          vm.prank(auth.borrower);
          factory.reduceUnusedSlots(address(h), reduced);
        }
      } else if (op == 4) {
        HooksAuthorization memory auth = factory.getHooksAuthorization(address(h));
        uint256 deployed = hooksFactory.getMarketsForHooksInstanceCount(address(h));
        uint256 boundCount = auth.approvedMarketCount < deployed ? auth.approvedMarketCount : deployed;
        if (boundCount > 0) {
          uint256 mIdx = targets[step] % boundCount;
          address market = hooksFactory.getMarketsForHooksInstance(address(h), mIdx, mIdx + 1)[0];
          if (!factory.closedMarketReclaimed(market)) {
            MockMarketForFactory(market).close();
            factory.reclaimClosedMarket(address(h), mIdx);
          }
        }
      } else if (op == 5) {
        // rotate hooks borrower between A and B and self-migrate if destination allowance permits.
        address nextOwner = h.borrower() == BorrowerA ? BorrowerB : BorrowerA;
        h.setBorrower(nextOwner);
        HooksAuthorization memory auth = factory.getHooksAuthorization(address(h));
        if (auth.approvedMarketCount > 0 && auth.borrower != nextOwner) {
          uint32 active = auth.approvedMarketCount - auth.reclaimedMarketCount;
          if (uint256(factory.usedSlots(nextOwner)) + active <= factory.borrowerAllowance(nextOwner)) {
            vm.prank(nextOwner);
            factory.migrateHooksBorrower(address(h));
          }
        }
      } else {
        address targetBorrower = (targets[step] & 1 == 0) ? BorrowerA : BorrowerB;
        vm.prank(Admin);
        factory.setBorrowerAllowance(targetBorrower, uint32(targets[step] % 12));
      }

      uint256 expectedA;
      uint256 expectedB;
      for (uint256 i; i < 4; ++i) {
        address hookAddr = address(hooksList[i]);
        HooksAuthorization memory a = factory.getHooksAuthorization(hookAddr);
        uint256 dep = hooksFactory.getMarketsForHooksInstanceCount(hookAddr);
        assertEq(factory.isHooksAuthorized(hookAddr), a.approvedMarketCount > a.reclaimedMarketCount);
        assertEq(
          factory.getHooksOverage(hookAddr),
          a.approvedMarketCount != 0 && dep > a.approvedMarketCount ? dep - a.approvedMarketCount : 0
        );
        if (a.approvedMarketCount == 0) continue;
        uint256 active = a.approvedMarketCount - a.reclaimedMarketCount;
        if (a.borrower == BorrowerA) expectedA += active;
        else if (a.borrower == BorrowerB) expectedB += active;
      }
      assertEq(factory.usedSlots(BorrowerA), expectedA);
      assertEq(factory.usedSlots(BorrowerB), expectedB);
    }
  }
}
