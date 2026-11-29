// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // KYCRoleProvider.t
//  \ ^ /   Policy evaluation, forward-compatible restrictions, and hooks gating.
//    V
//
//  MOCKS
//  MockHooksFactoryForProvider.registerHooks(...)
//  MockHooksFactoryForProvider.addMarket(...)
//  MockHooksFactoryForProvider.getMarketsForHooksInstanceCount(...)
//  MockHooksFactoryForProvider.getMarketsForHooksInstance(...)
//  MockHooksStub.constructor(...)
//
//  FIXTURE
//  setUp()
//  _singleBank(...)
//  _deployProvider(...)
//
//  CONSTRUCTION AND METADATA
//  test_constructor_InvalidInputsRevert()
//  test_metadata_GettersMatchDeployment()
//
//  POLICY AND CREDENTIALS
//  test_credentials_RequireAuthorizedHooksAndPolicy(...)
//  test_policy_FutureRestrictionBitBlocksAutomatically()
//  test_policy_ExpiredForbiddenBitStaysBlocked()
//  test_policy_RequiredExpiryAndReissue()
//  test_policy_TwoBankPolicyEnforcesSecondBank()
//  test_policy_MultiBankCountryAndCustomBank()
//  test_credentials_TimestampDoesNotWrap()
// ═════

import { Test } from 'forge-std/Test.sol';
import { IRoleProvider } from 'src/access/IRoleProvider.sol';
import {
  BankPolicy,
  BankReplacement,
  BankUpdate,
  BitExpiryInput,
  IKYCRegistry
} from 'src/providers/IKYCRegistry.sol';
import { IKYCRoleProvider } from 'src/providers/IKYCRoleProvider.sol';
import { IKYCRoleProviderFactory } from 'src/providers/IKYCRoleProviderFactory.sol';
import { KYCFlags } from 'src/providers/KYCFlags.sol';
import { KYCRegistry } from 'src/providers/KYCRegistry.sol';
import { KYCRoleProvider } from 'src/providers/KYCRoleProvider.sol';
import { KYCRoleProviderFactory } from 'src/providers/KYCRoleProviderFactory.sol';

// ┌─ MockHooksFactoryForProvider ──────────────────────────────────────────────
contract MockHooksFactoryForProvider {
  mapping(address => bool) public isHooksInstance;
  mapping(address => address[]) internal _markets;

  // ┌─ registerHooks ─────
  function registerHooks(address hooks) external {
    isHooksInstance[hooks] = true;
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

// ┌─ MockHooksStub ────────────────────────────────────────────────────────────
contract MockHooksStub {
  address public borrower;

  // ┌─ constructor ─────
  constructor(address borrower_) {
    borrower = borrower_;
  }
}

// ┌─ KYCRoleProviderTest ──────────────────────────────────────────────────────
contract KYCRoleProviderTest is Test {
  address internal constant Admin = address(0xAD1);
  address internal constant Keeper = address(0xBEEF);
  address internal constant Borrower = address(0xB01);
  address internal constant Alice = address(0xA11CE);
  address internal constant Bob = address(0xB0B);

  uint40 internal constant Start = 1_760_000_000;

  KYCRegistry internal registry;
  KYCRoleProviderFactory internal factory;
  MockHooksFactoryForProvider internal hooksFactory;
  MockHooksStub internal authorizedHooks;
  MockHooksStub internal unauthorizedHooks;
  KYCRoleProvider internal nonUSProvider;
  KYCRoleProvider internal usAccreditedProvider;

  // ░░▒▒▓▓██ [ FIXTURE ] ──────────────────────────────────────────────────────

  // ┌─ setUp ─────
  function setUp() external {
    vm.warp(Start);
    address[] memory keepers = new address[](1);
    keepers[0] = Keeper;
    registry = new KYCRegistry(Admin, keepers);

    hooksFactory = new MockHooksFactoryForProvider();
    address[] memory factories = new address[](1);
    factories[0] = address(hooksFactory);
    factory = new KYCRoleProviderFactory(Admin, registry, factories);

    authorizedHooks = new MockHooksStub(Borrower);
    unauthorizedHooks = new MockHooksStub(Borrower);
    hooksFactory.registerHooks(address(authorizedHooks));
    hooksFactory.registerHooks(address(unauthorizedHooks));

    BankPolicy[] memory nonUSPolicy = _singleBank(
      KYCFlags.BankCore,
      KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS,
      KYCFlags.MaskAllRestrictions | KYCFlags.MaskCountryUS
    );
    BankPolicy[] memory usAccPolicy = _singleBank(
      KYCFlags.BankCore,
      KYCFlags.MaskVerified | KYCFlags.MaskAccredited | KYCFlags.MaskCountryUS,
      KYCFlags.MaskAllRestrictions
    );

    vm.startPrank(Admin);
    nonUSProvider = KYCRoleProvider(factory.deployRoleProvider('Non-US KYC', nonUSPolicy));
    usAccreditedProvider = KYCRoleProvider(factory.deployRoleProvider('US Accredited', usAccPolicy));
    factory.setBorrowerAllowance(Borrower, 2);
    vm.stopPrank();

    vm.prank(Borrower);
    factory.authorizeHooks(address(hooksFactory), address(authorizedHooks), 1);
  }

  // ┌─ _singleBank ─────
  function _singleBank(uint16 bank, uint256 req, uint256 forb) internal pure returns (BankPolicy[] memory arr) {
    arr = new BankPolicy[](1);
    arr[0] = BankPolicy({ bank: bank, requiredMask: req, forbiddenMask: forb });
  }

  // ┌─ _deployProvider ─────
  /// @dev external sub-call prevents Forge `dynamic_test_linking` from short-circuiting constructor expects.
  function _deployProvider(
    IKYCRegistry reg,
    IKYCRoleProviderFactory fac,
    string memory label,
    BankPolicy[] memory pols
  )
    external
    returns (KYCRoleProvider)
  {
    return new KYCRoleProvider(reg, fac, label, pols);
  }

  // ░░▒▒▓▓██ [ CONSTRUCTION AND METADATA ] ────────────────────────────────────

  // ┌─ test_constructor_InvalidInputsRevert ─────
  function test_constructor_InvalidInputsRevert() external {
    BankPolicy[] memory valid = _singleBank(KYCFlags.BankCore, KYCFlags.MaskVerified, 0);

    vm.expectRevert(IKYCRoleProvider.InvalidRegistry.selector);
    this._deployProvider(IKYCRegistry(address(0)), factory, 'x', valid);

    vm.expectRevert(IKYCRoleProvider.InvalidFactory.selector);
    this._deployProvider(registry, IKYCRoleProviderFactory(address(0)), 'x', valid);

    vm.expectRevert(IKYCRoleProvider.InvalidPolicy.selector);
    this._deployProvider(registry, factory, 'x', new BankPolicy[](0));

    // forbid-only policy with zero required bits must revert so empty wallets can't qualify.
    vm.expectRevert(IKYCRoleProvider.InvalidPolicy.selector);
    this._deployProvider(registry, factory, 'x', _singleBank(KYCFlags.BankCore, 0, KYCFlags.MaskAllRestrictions));

    // overlapping masks must revert.
    BankPolicy[] memory overlap = _singleBank(KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.MaskVerified);
    vm.expectRevert(IKYCRoleProvider.InvalidPolicy.selector);
    this._deployProvider(registry, factory, 'x', overlap);

    // empty bank entry must revert (single-bank and alongside a valid bank with required bits).
    vm.expectRevert(IKYCRoleProvider.InvalidPolicy.selector);
    this._deployProvider(registry, factory, 'x', _singleBank(KYCFlags.BankCore, 0, 0));

    BankPolicy[] memory emptySecond = new BankPolicy[](2);
    emptySecond[0] = BankPolicy(KYCFlags.BankCore, KYCFlags.MaskVerified, 0);
    emptySecond[1] = BankPolicy(KYCFlags.BankCountries, 0, 0);
    vm.expectRevert(IKYCRoleProvider.InvalidPolicy.selector);
    this._deployProvider(registry, factory, 'x', emptySecond);

    // unsorted bank indices must revert.
    BankPolicy[] memory unsorted = new BankPolicy[](2);
    unsorted[0] = BankPolicy(1, KYCFlags.MaskVerified, 0);
    unsorted[1] = BankPolicy(0, KYCFlags.MaskVerified, 0);
    vm.expectRevert(IKYCRoleProvider.InvalidPolicy.selector);
    this._deployProvider(registry, factory, 'x', unsorted);

    // duplicate bank indices must revert.
    BankPolicy[] memory dup = new BankPolicy[](2);
    dup[0] = BankPolicy(0, KYCFlags.MaskVerified, 0);
    dup[1] = BankPolicy(0, KYCFlags.MaskCountryUS, 0);
    vm.expectRevert(IKYCRoleProvider.InvalidPolicy.selector);
    this._deployProvider(registry, factory, 'x', dup);

    // valid deploy at the end proves every expectation above ran.
    KYCRoleProvider fresh = this._deployProvider(registry, factory, 'ok', valid);
    assertEq(fresh.name(), 'ok');
  }

  // ┌─ test_metadata_GettersMatchDeployment ─────
  function test_metadata_GettersMatchDeployment() external view {
    assertTrue(nonUSProvider.isPullProvider());
    assertEq(address(nonUSProvider.registry()), address(registry));
    assertEq(address(nonUSProvider.factory()), address(factory));
    assertEq(nonUSProvider.name(), 'Non-US KYC');

    BankPolicy[] memory pols = nonUSProvider.policies();
    assertEq(pols.length, 1);
    assertEq(pols[0].bank, KYCFlags.BankCore);
    assertEq(pols[0].requiredMask, KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS);
    assertEq(pols[0].forbiddenMask, KYCFlags.MaskAllRestrictions | KYCFlags.MaskCountryUS);
  }

  // ░░▒▒▓▓██ [ POLICY AND CREDENTIALS ] ───────────────────────────────────────

  // ┌─ test_credentials_RequireAuthorizedHooksAndPolicy ─────
  function test_credentials_RequireAuthorizedHooksAndPolicy(bytes calldata payload) external {
    // unknown jurisdiction (only Verified, no countryNonUS) fails closed on Non-US policy.
    vm.prank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.SourceSoma));
    assertFalse(nonUSProvider.meetsPolicy(Alice));

    vm.prank(Keeper);
    registry.replaceBank(
      BankReplacement(
        Alice, KYCFlags.BankCore, KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS, KYCFlags.SourceSoma
      )
    );
    assertTrue(nonUSProvider.meetsPolicy(Alice));
    assertFalse(usAccreditedProvider.meetsPolicy(Alice));

    // direct EOA or unauthorized hooks instance gets zero even when the wallet meets policy.
    assertEq(nonUSProvider.getCredential(Alice), 0);
    vm.prank(address(unauthorizedHooks));
    assertEq(nonUSProvider.getCredential(Alice), 0);
    vm.prank(address(unauthorizedHooks));
    assertEq(nonUSProvider.validateCredential(Alice, payload), 0);

    // authorized hooks instance gets current block timestamp for eligible wallets.
    vm.warp(Start + 5 days);
    vm.startPrank(address(authorizedHooks));
    assertEq(IRoleProvider(nonUSProvider).getCredential(Alice), Start + 5 days);
    assertEq(IRoleProvider(nonUSProvider).validateCredential(Alice, payload), Start + 5 days);
    assertEq(IRoleProvider(usAccreditedProvider).getCredential(Alice), 0);
    vm.stopPrank();
  }

  // ┌─ test_policy_FutureRestrictionBitBlocksAutomatically ─────
  function test_policy_FutureRestrictionBitBlocksAutomatically() external {
    vm.prank(Keeper);
    registry.replaceBank(
      BankReplacement(
        Alice, KYCFlags.BankCore, KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS, KYCFlags.SourceSoma
      )
    );
    assertTrue(nonUSProvider.meetsPolicy(Alice));

    // a future restriction bit (e.g. bit 7 in 0..31) blocks already-deployed policies automatically.
    vm.prank(Keeper);
    registry.updateBank(BankUpdate(Alice, KYCFlags.BankCore, KYCFlags.mask(7), 0, KYCFlags.SourceWildcat));
    assertFalse(nonUSProvider.meetsPolicy(Alice));
    vm.prank(address(authorizedHooks));
    assertEq(nonUSProvider.getCredential(Alice), 0);
  }

  // ┌─ test_policy_ExpiredForbiddenBitStaysBlocked ─────
  function test_policy_ExpiredForbiddenBitStaysBlocked() external {
    vm.startPrank(Keeper);
    registry.replaceBank(
      BankReplacement(
        Alice,
        KYCFlags.BankCore,
        KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS | KYCFlags.MaskPaused,
        KYCFlags.SourceSoma
      )
    );
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitPaused, Start + 30 days));
    vm.stopPrank();

    assertFalse(nonUSProvider.meetsPolicy(Alice));

    // Paused bit expires, but forbidden checks ignore expiry so Alice stays blocked until keeper clears it.
    vm.warp(Start + 31 days);
    assertFalse(nonUSProvider.meetsPolicy(Alice));
    vm.prank(address(authorizedHooks));
    assertEq(nonUSProvider.getCredential(Alice), 0);

    vm.prank(Keeper);
    registry.updateBank(BankUpdate(Alice, KYCFlags.BankCore, 0, KYCFlags.MaskPaused, KYCFlags.SourceSoma));
    assertTrue(nonUSProvider.meetsPolicy(Alice));
    vm.prank(address(authorizedHooks));
    assertEq(nonUSProvider.getCredential(Alice), Start + 31 days);
  }

  // ┌─ test_policy_RequiredExpiryAndReissue ─────
  function test_policy_RequiredExpiryAndReissue() external {
    uint256 usAccFlags = KYCFlags.MaskVerified | KYCFlags.MaskAccredited | KYCFlags.MaskCountryUS;
    vm.startPrank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, usAccFlags, KYCFlags.SourceWildcat));
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited, Start + 90 days));
    vm.stopPrank();

    vm.warp(Start + 90 days);
    vm.prank(address(authorizedHooks));
    assertEq(usAccreditedProvider.getCredential(Alice), Start + 90 days);

    vm.warp(Start + 90 days + 1);
    vm.prank(address(authorizedHooks));
    assertEq(usAccreditedProvider.getCredential(Alice), 0);

    // keeper refreshes Accredited expiry -> credentials resume immediately.
    vm.prank(Keeper);
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited, Start + 180 days));
    vm.prank(address(authorizedHooks));
    assertEq(usAccreditedProvider.getCredential(Alice), Start + 90 days + 1);
  }

  // ┌─ test_policy_TwoBankPolicyEnforcesSecondBank ─────
  function test_policy_TwoBankPolicyEnforcesSecondBank() external {
    uint256 sgMask = KYCFlags.mask(15);
    uint256 nonUSFlags = KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS;
    BankPolicy[] memory twoBank = new BankPolicy[](2);
    twoBank[0] = BankPolicy(KYCFlags.BankCore, nonUSFlags, KYCFlags.MaskAllRestrictions);
    twoBank[1] = BankPolicy(KYCFlags.BankCountries, sgMask, 0);

    vm.prank(Admin);
    KYCRoleProvider sgProvider = KYCRoleProvider(factory.deployRoleProvider('Non-US SG', twoBank));
    assertEq(sgProvider.policies().length, 2);

    // passing BankCore without BankCountries must still fail closed.
    vm.prank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, nonUSFlags, KYCFlags.SourceWildcat));
    assertFalse(sgProvider.meetsPolicy(Alice));
    vm.prank(address(authorizedHooks));
    assertEq(sgProvider.getCredential(Alice), 0);

    // setting BankCountries passes both meetsPolicy and getCredential.
    vm.prank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCountries, sgMask, KYCFlags.SourceWildcat));
    assertTrue(sgProvider.meetsPolicy(Alice));
    vm.prank(address(authorizedHooks));
    assertEq(sgProvider.getCredential(Alice), Start);
  }

  // ┌─ test_policy_MultiBankCountryAndCustomBank ─────
  function test_policy_MultiBankCountryAndCustomBank() external {
    uint16 customBank = 7;
    uint256 sgMask = KYCFlags.mask(15);
    uint256 blockedMask = KYCFlags.mask(20);
    uint256 customNdaMask = KYCFlags.mask(0);

    uint256 nonUSFlags = KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS;
    BankPolicy[] memory multi = new BankPolicy[](3);
    multi[0] = BankPolicy(KYCFlags.BankCore, nonUSFlags, KYCFlags.MaskAllRestrictions);
    multi[1] = BankPolicy(KYCFlags.BankCountries, sgMask, blockedMask);
    multi[2] = BankPolicy(customBank, customNdaMask, 0);

    vm.prank(Admin);
    KYCRoleProvider multiProvider = KYCRoleProvider(factory.deployRoleProvider('SG + Custom NDA', multi));
    assertEq(multiProvider.policies().length, 3);

    vm.startPrank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, nonUSFlags, KYCFlags.SourceWildcat));
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCountries, sgMask, KYCFlags.SourceWildcat));
    vm.stopPrank();

    // missing customBank NDA bit -> fails.
    assertFalse(multiProvider.meetsPolicy(Alice));

    vm.prank(Keeper);
    registry.replaceBank(BankReplacement(Alice, customBank, customNdaMask, KYCFlags.SourceWildcat));
    assertTrue(multiProvider.meetsPolicy(Alice));

    vm.prank(address(authorizedHooks));
    assertEq(multiProvider.getCredential(Alice), Start);
  }

  // ┌─ test_credentials_TimestampDoesNotWrap ─────
  function test_credentials_TimestampDoesNotWrap() external {
    vm.prank(Keeper);
    registry.replaceBank(
      BankReplacement(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS, KYCFlags.SourceSoma)
    );

    vm.warp(type(uint32).max);
    vm.prank(address(authorizedHooks));
    assertEq(nonUSProvider.getCredential(Alice), type(uint32).max);

    vm.warp(uint256(type(uint32).max) + 1);
    vm.prank(address(authorizedHooks));
    vm.expectRevert(abi.encodeWithSignature('Panic(uint256)', 0x11));
    nonUSProvider.getCredential(Alice);

    // ineligible wallet and unauthorized hooks still return zero cleanly past uint32 max.
    vm.prank(address(authorizedHooks));
    assertEq(nonUSProvider.getCredential(Bob), 0);
    vm.prank(address(unauthorizedHooks));
    assertEq(nonUSProvider.getCredential(Alice), 0);
  }
}
