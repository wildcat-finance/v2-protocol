// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // KYCRegistry.t
//  \ ^ /   Lender registration, 256-bit banks, sparse expiry, and pruning.
//    V
//
//  FIXTURE
//  setUp()
//  _deployRegistry(...)
//
//  ADMIN AND KEEPERS
//  test_constructor_InvalidInputsRevert()
//  test_setKeeper_OnlyAdministratorAndNonZero()
//  test_keeperWrites_RejectNonKeepers()
//  test_handoff_AdministratorTransfer()
//
//  REGISTRATION AND PRUNING
//  test_register_PermissionlessAndPaginated()
//  test_pruneUnverifiedLenders_AtomicAndMultiBankGuarded()
//
//  BANKS AND SPARSE EXPIRY
//  test_replaceBanks_AutoRegistersAndClearsStaleExpiries()
//  test_writeBank_KeepsExpiryOnBitsThatStaySet()
//  test_updateBanks_DisjointMasksAndRevertOnOverlap()
//  test_updateBank_RedStoneSanctionsPreserveSomaFlags()
//  test_syncFlags_AtomicMultiBankAndExpiries()
//  test_syncFlags_AppliesReplacementsThenUpdatesThenExpiries()
//  test_bitExpiry_ActiveExpiresWhilePresenceFailsClosed()
//  test_meetsBank_ChecksEveryExpiringRequiredBit()
//  test_meetsPolicies_MultiBankAndForbidOnlyBank()
//  test_meetsBank_Fuzz(...)
// ═════

import { Test } from 'forge-std/Test.sol';
import { IManagedRoleProvider } from 'src/access/IManagedRoleProvider.sol';
import { BankPolicy, BankReplacement, BankUpdate, BitExpiryInput, IKYCRegistry } from 'src/providers/IKYCRegistry.sol';
import { KYCFlags } from 'src/providers/KYCFlags.sol';
import { KYCRegistry } from 'src/providers/KYCRegistry.sol';

// ┌─ KYCRegistryTest ──────────────────────────────────────────────────────────
contract KYCRegistryTest is Test {
  address internal constant Admin = address(0xAD1);
  address internal constant NextAdmin = address(0xAD2);
  address internal constant Keeper = address(0xBEEF);
  address internal constant Keeper2 = address(0xCAFE);
  address internal constant Alice = address(0xA11CE);
  address internal constant Bob = address(0xB0B);
  address internal constant Carol = address(0xCA201);

  uint40 internal constant Start = 1_760_000_000;

  KYCRegistry internal registry;

  // ░░▒▒▓▓██ [ FIXTURE ] ──────────────────────────────────────────────────────

  // ┌─ setUp ─────
  function setUp() external {
    vm.warp(Start);
    address[] memory keepers = new address[](1);
    keepers[0] = Keeper;
    registry = new KYCRegistry(Admin, keepers);
  }

  // ┌─ _deployRegistry ─────
  /// @dev external sub-call prevents Forge `dynamic_test_linking` from short-circuiting constructor expects.
  function _deployRegistry(address admin, address[] memory keepers) external returns (KYCRegistry) {
    return new KYCRegistry(admin, keepers);
  }

  // ░░▒▒▓▓██ [ ADMIN AND KEEPERS ] ────────────────────────────────────────────

  // ┌─ test_constructor_InvalidInputsRevert ─────
  function test_constructor_InvalidInputsRevert() external {
    address[] memory emptyKeepers = new address[](0);
    vm.expectRevert(IManagedRoleProvider.InvalidAdministratorTransferTarget.selector);
    this._deployRegistry(address(0), emptyKeepers);

    address[] memory badKeepers = new address[](1);
    badKeepers[0] = address(0);
    vm.expectRevert(IKYCRegistry.InvalidKeeper.selector);
    this._deployRegistry(Admin, badKeepers);

    // valid deploy at the end proves every expectation above ran.
    KYCRegistry fresh = this._deployRegistry(Admin, emptyKeepers);
    assertEq(fresh.administrator(), Admin);
  }

  // ┌─ test_setKeeper_OnlyAdministratorAndNonZero ─────
  function test_setKeeper_OnlyAdministratorAndNonZero() external {
    assertTrue(registry.isKeeper(Keeper));
    assertFalse(registry.isKeeper(Keeper2));

    vm.prank(Keeper);
    vm.expectRevert(IManagedRoleProvider.CallerNotAdministrator.selector);
    registry.setKeeper(Keeper2, true);

    vm.startPrank(Admin);
    vm.expectRevert(IKYCRegistry.InvalidKeeper.selector);
    registry.setKeeper(address(0), true);

    vm.expectEmit(true, true, false, true, address(registry));
    emit IKYCRegistry.KeeperUpdated(Admin, Keeper2, true);
    registry.setKeeper(Keeper2, true);
    assertTrue(registry.isKeeper(Keeper2));

    vm.expectEmit(true, true, false, true, address(registry));
    emit IKYCRegistry.KeeperUpdated(Admin, Keeper2, false);
    registry.setKeeper(Keeper2, false);
    assertFalse(registry.isKeeper(Keeper2));
    vm.stopPrank();
  }

  // ┌─ test_keeperWrites_RejectNonKeepers ─────
  function test_keeperWrites_RejectNonKeepers() external {
    BankReplacement memory rep = BankReplacement(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.SourceSoma);
    BankReplacement[] memory reps = new BankReplacement[](1);
    reps[0] = rep;
    BankUpdate memory upd = BankUpdate(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified, 0, KYCFlags.SourceSoma);
    BankUpdate[] memory upds = new BankUpdate[](1);
    upds[0] = upd;
    BitExpiryInput memory exp = BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitVerified, Start + 1 days);
    BitExpiryInput[] memory exps = new BitExpiryInput[](1);
    exps[0] = exp;

    address[2] memory callers = [Admin, Alice];
    for (uint256 i; i < callers.length; ++i) {
      vm.startPrank(callers[i]);
      vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
      registry.replaceBank(rep);
      vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
      registry.replaceBanks(reps);
      vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
      registry.updateBank(upd);
      vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
      registry.updateBanks(upds);
      vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
      registry.setBitExpiry(exp);
      vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
      registry.setBitExpiries(exps);
      vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
      registry.syncFlags(reps, upds, exps);
      vm.stopPrank();
    }
  }

  // ┌─ test_handoff_AdministratorTransfer ─────
  function test_handoff_AdministratorTransfer() external {
    vm.prank(Admin);
    registry.requestAdministratorTransfer(NextAdmin);
    assertEq(registry.administrator(), Admin);
    assertEq(registry.pendingAdministrator(), NextAdmin);

    vm.prank(NextAdmin);
    registry.acceptAdministratorTransfer();
    assertEq(registry.administrator(), NextAdmin);
    assertEq(registry.pendingAdministrator(), address(0));

    vm.prank(Admin);
    vm.expectRevert(IManagedRoleProvider.CallerNotAdministrator.selector);
    registry.setKeeper(Keeper2, true);

    vm.prank(NextAdmin);
    registry.setKeeper(Keeper2, true);
    assertTrue(registry.isKeeper(Keeper2));
  }

  // ░░▒▒▓▓██ [ REGISTRATION AND PRUNING ] ─────────────────────────────────────

  // ┌─ test_register_PermissionlessAndPaginated ─────
  function test_register_PermissionlessAndPaginated() external {
    vm.expectEmit(true, false, false, true, address(registry));
    emit IKYCRegistry.LenderRegistered(Alice);
    vm.prank(Alice);
    registry.register();

    vm.prank(Alice);
    vm.expectRevert(IKYCRegistry.AlreadyRegistered.selector);
    registry.register();

    vm.prank(Bob);
    registry.register();
    vm.prank(Carol);
    registry.register();

    assertTrue(registry.isRegistered(Alice));
    assertEq(registry.getRegisteredLendersCount(), 3);

    address[] memory page = registry.getRegisteredLenders(0, 2);
    assertEq(page.length, 2);
    assertEq(page[0], Alice);
    assertEq(page[1], Bob);

    address[] memory tail = registry.getRegisteredLenders(2, 10);
    assertEq(tail.length, 1);
    assertEq(tail[0], Carol);

    assertEq(registry.getRegisteredLenders(5, 10).length, 0);
    assertEq(registry.getRegisteredLenders(2, 2).length, 0);

    vm.expectRevert(IKYCRegistry.InvalidPaginationRange.selector);
    registry.getRegisteredLenders(3, 2);
  }

  // ┌─ test_pruneUnverifiedLenders_AtomicAndMultiBankGuarded ─────
  function test_pruneUnverifiedLenders_AtomicAndMultiBankGuarded() external {
    vm.prank(Alice);
    registry.register();
    vm.prank(Bob);
    registry.register();

    vm.startPrank(Keeper);
    registry.replaceBank(BankReplacement(Bob, KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.SourceSoma));
    registry.replaceBank(BankReplacement(Bob, KYCFlags.BankCountries, KYCFlags.mask(12), KYCFlags.SourceSoma));
    vm.stopPrank();
    assertEq(registry.getNonZeroBankCount(Bob), 2);

    address[] memory pair = new address[](2);
    pair[0] = Alice;
    pair[1] = Bob;

    vm.prank(Alice);
    vm.expectRevert(IKYCRegistry.CallerNotKeeperOrAdministrator.selector);
    registry.pruneUnverifiedLenders(pair);

    // second entry has nonzero banks, so the whole batch rolls back.
    vm.prank(Keeper);
    vm.expectRevert(IKYCRegistry.LenderHasFlags.selector);
    registry.pruneUnverifiedLenders(pair);
    assertTrue(registry.isRegistered(Alice));

    // clearing only BankCore still leaves BankCountries nonzero -> pruning Bob stays blocked.
    vm.prank(Keeper);
    registry.replaceBank(BankReplacement(Bob, KYCFlags.BankCore, 0, KYCFlags.SourceSoma));
    assertEq(registry.getNonZeroBankCount(Bob), 1);

    address[] memory bobOnly = new address[](1);
    bobOnly[0] = Bob;
    vm.prank(Admin);
    vm.expectRevert(IKYCRegistry.LenderHasFlags.selector);
    registry.pruneUnverifiedLenders(bobOnly);

    // clearing BankCountries drops count to 0 -> Bob can now be pruned.
    vm.prank(Keeper);
    registry.replaceBank(BankReplacement(Bob, KYCFlags.BankCountries, 0, KYCFlags.SourceSoma));
    assertEq(registry.getNonZeroBankCount(Bob), 0);

    address[] memory missing = new address[](1);
    missing[0] = Carol;
    vm.prank(Admin);
    vm.expectRevert(IKYCRegistry.LenderNotRegistered.selector);
    registry.pruneUnverifiedLenders(missing);

    vm.expectEmit(true, true, false, true, address(registry));
    emit IKYCRegistry.LenderRemoved(Admin, Alice);
    vm.prank(Admin);
    registry.pruneUnverifiedLenders(pair);

    assertFalse(registry.isRegistered(Alice));
    assertFalse(registry.isRegistered(Bob));
    assertEq(registry.getRegisteredLendersCount(), 0);
  }

  // ░░▒▒▓▓██ [ BANKS AND SPARSE EXPIRY ] ──────────────────────────────────────

  // ┌─ test_replaceBanks_AutoRegistersAndClearsStaleExpiries ─────
  function test_replaceBanks_AutoRegistersAndClearsStaleExpiries() external {
    // non-keeper reverts; zero account reverts.
    vm.prank(Admin);
    vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.SourceSoma));

    vm.startPrank(Keeper);
    vm.expectRevert(IKYCRegistry.InvalidAccount.selector);
    registry.replaceBank(BankReplacement(address(0), KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.SourceSoma));

    // writing 0 to an unregistered wallet must not pollute the registered lender set.
    registry.replaceBank(BankReplacement(Carol, KYCFlags.BankCore, 0, KYCFlags.SourceSoma));
    assertFalse(registry.isRegistered(Carol));
    assertEq(registry.getNonZeroBankCount(Carol), 0);

    uint256 aliceFlags =
      KYCFlags.MaskVerified | KYCFlags.MaskAccredited | KYCFlags.MaskCountryUS | KYCFlags.MaskSourceSoma;
    BankReplacement[] memory batch = new BankReplacement[](2);
    batch[0] = BankReplacement(Alice, KYCFlags.BankCore, aliceFlags, KYCFlags.SourceSoma);
    batch[1] =
      BankReplacement(Bob, KYCFlags.BankCore, KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS, KYCFlags.SourceSoma);
    registry.replaceBanks(batch);

    assertTrue(registry.isRegistered(Alice));
    assertTrue(registry.isRegistered(Bob));
    assertEq(registry.getFlags(Alice, KYCFlags.BankCore), aliceFlags);
    assertEq(registry.getExpiringMask(Alice, KYCFlags.BankCore), 0);

    // attach an expiry to Accredited, then clear Accredited via replaceBank.
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited, Start + 30 days));
    assertEq(registry.getExpiringMask(Alice, KYCFlags.BankCore), KYCFlags.MaskAccredited);
    assertEq(registry.getBitExpiry(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited), Start + 30 days);

    registry.replaceBank(
      BankReplacement(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified | KYCFlags.MaskCountryUS, KYCFlags.SourceSoma)
    );
    assertEq(registry.getExpiringMask(Alice, KYCFlags.BankCore), 0);
    assertEq(registry.getBitExpiry(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited), 0);

    // re-granting Accredited without expiry after the old expiry passed must stay active (no stale expiry revival).
    vm.warp(Start + 31 days);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, aliceFlags, KYCFlags.SourceSoma));
    vm.stopPrank();

    assertEq(registry.getBitExpiry(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited), 0);
    assertTrue(registry.hasActiveBit(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited));
  }

  // ┌─ test_writeBank_KeepsExpiryOnBitsThatStaySet ─────
  function test_writeBank_KeepsExpiryOnBitsThatStaySet() external {
    uint256 baseFlags = KYCFlags.MaskVerified | KYCFlags.MaskAccredited | KYCFlags.MaskCountryUS;
    vm.startPrank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, baseFlags, KYCFlags.SourceWildcat));
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited, Start + 90 days));

    // adding Retail via replaceBank and Institutional via updateBank both keep Accredited's expiry intact.
    registry.replaceBank(
      BankReplacement(Alice, KYCFlags.BankCore, baseFlags | KYCFlags.MaskRetail, KYCFlags.SourceWildcat)
    );
    registry.updateBank(
      BankUpdate(Alice, KYCFlags.BankCore, KYCFlags.MaskInstitutional, KYCFlags.MaskRetail, KYCFlags.SourceWildcat)
    );
    vm.stopPrank();

    assertEq(registry.getExpiringMask(Alice, KYCFlags.BankCore), KYCFlags.MaskAccredited);
    assertEq(registry.getBitExpiry(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited), Start + 90 days);

    vm.warp(Start + 90 days + 1);
    assertFalse(registry.hasActiveBit(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited));
    assertFalse(registry.meetsBank(Alice, KYCFlags.BankCore, baseFlags, 0));
  }

  // ┌─ test_updateBanks_DisjointMasksAndRevertOnOverlap ─────
  function test_updateBanks_DisjointMasksAndRevertOnOverlap() external {
    vm.startPrank(Keeper);
    vm.expectRevert(IKYCRegistry.OverlappingMasks.selector);
    registry.updateBank(
      BankUpdate(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.MaskVerified, KYCFlags.SourceSoma)
    );

    uint256 initial = KYCFlags.MaskVerified | KYCFlags.MaskCountryUS | KYCFlags.MaskSourceSoma;
    registry.updateBank(BankUpdate(Alice, KYCFlags.BankCore, initial, 0, KYCFlags.SourceSoma));
    assertTrue(registry.isRegistered(Alice));
    assertEq(registry.getFlags(Alice, KYCFlags.BankCore), initial);

    // set Paused and swap US -> Non-US atomically.
    BankUpdate[] memory updates = new BankUpdate[](1);
    updates[0] = BankUpdate(
      Alice,
      KYCFlags.BankCore,
      KYCFlags.MaskPaused | KYCFlags.MaskCountryNonUS,
      KYCFlags.MaskCountryUS,
      KYCFlags.SourceSoma
    );
    registry.updateBanks(updates);
    vm.stopPrank();

    uint256 expected = KYCFlags.MaskVerified | KYCFlags.MaskCountryNonUS | KYCFlags.MaskPaused | KYCFlags.MaskSourceSoma;
    assertEq(registry.getFlags(Alice, KYCFlags.BankCore), expected);
    assertTrue(registry.hasBit(Alice, KYCFlags.BankCore, KYCFlags.BitPaused));
    assertFalse(registry.hasBit(Alice, KYCFlags.BankCore, KYCFlags.BitCountryUS));
  }

  // ┌─ test_updateBank_RedStoneSanctionsPreserveSomaFlags ─────
  function test_updateBank_RedStoneSanctionsPreserveSomaFlags() external {
    uint256 soma = KYCFlags.MaskSourceSoma | KYCFlags.MaskUnknownRestriction;
    vm.startPrank(Keeper);
    registry.updateBank(BankUpdate(Alice, KYCFlags.BankCore, soma, 0, KYCFlags.SourceSoma));

    // RedStone uses event ID 3 and only changes bit 160. bit 3 remains `BitUnknownRestriction`.
    vm.expectEmit(true, true, true, true, address(registry));
    emit IKYCRegistry.BankUpdated(Keeper, Alice, 0, soma, soma | (1 << 160), 3);
    registry.updateBank(BankUpdate(Alice, KYCFlags.BankCore, KYCFlags.MaskSanctioned, 0, KYCFlags.SourceRedStone));
    assertTrue(registry.hasBit(Alice, KYCFlags.BankCore, KYCFlags.BitSanctioned));

    registry.updateBank(BankUpdate(Alice, KYCFlags.BankCore, 0, KYCFlags.MaskSanctioned, KYCFlags.SourceRedStone));
    vm.stopPrank();
    assertEq(registry.getFlags(Alice, KYCFlags.BankCore), (1 << 128) | (1 << 3));
  }

  // ┌─ test_syncFlags_AtomicMultiBankAndExpiries ─────
  function test_syncFlags_AtomicMultiBankAndExpiries() external {
    BankReplacement[] memory replacements = new BankReplacement[](1);
    uint256 aliceSyncFlags = KYCFlags.MaskVerified | KYCFlags.MaskAccredited | KYCFlags.MaskCountryUS;
    replacements[0] = BankReplacement(Alice, KYCFlags.BankCore, aliceSyncFlags, KYCFlags.SourceWildcat);
    BankUpdate[] memory updates = new BankUpdate[](1);
    updates[0] = BankUpdate(Alice, KYCFlags.BankCountries, KYCFlags.mask(1), 0, KYCFlags.SourceWildcat);
    BitExpiryInput[] memory expiries = new BitExpiryInput[](1);
    expiries[0] = BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited, Start + 90 days);

    vm.prank(Admin);
    vm.expectRevert(IKYCRegistry.CallerNotKeeper.selector);
    registry.syncFlags(replacements, updates, expiries);

    vm.prank(Keeper);
    registry.syncFlags(replacements, updates, expiries);

    assertEq(registry.getNonZeroBankCount(Alice), 2);
    assertTrue(registry.hasActiveBit(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited));
    assertEq(registry.getBitExpiry(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited), Start + 90 days);
    assertTrue(registry.hasActiveBit(Alice, KYCFlags.BankCountries, 1));

    // bad expiry in batch rolls back the bank update too.
    BankUpdate[] memory rollbackUpdate = new BankUpdate[](1);
    rollbackUpdate[0] = BankUpdate(Alice, KYCFlags.BankCore, KYCFlags.MaskInstitutional, 0, KYCFlags.SourceWildcat);
    BitExpiryInput[] memory badExpiries = new BitExpiryInput[](1);
    badExpiries[0] = BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitRetail, Start + 10 days);

    vm.prank(Keeper);
    vm.expectRevert(IKYCRegistry.BitNotSet.selector);
    registry.syncFlags(new BankReplacement[](0), rollbackUpdate, badExpiries);
    assertFalse(registry.hasBit(Alice, KYCFlags.BankCore, KYCFlags.BitInstitutional));
  }

  // ┌─ test_syncFlags_AppliesReplacementsThenUpdatesThenExpiries ─────
  function test_syncFlags_AppliesReplacementsThenUpdatesThenExpiries() external {
    // all three arrays touch (Alice, BankCore): replacement sets Retail, update swaps Retail -> Accredited,
    // then expiry attaches to Accredited. any other order either reverts `BitNotSet` or leaves wrong flags.
    BankReplacement[] memory replacements = new BankReplacement[](1);
    replacements[0] =
      BankReplacement(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified | KYCFlags.MaskRetail, KYCFlags.SourceWildcat);
    BankUpdate[] memory updates = new BankUpdate[](1);
    updates[0] =
      BankUpdate(Alice, KYCFlags.BankCore, KYCFlags.MaskAccredited, KYCFlags.MaskRetail, KYCFlags.SourceWildcat);
    BitExpiryInput[] memory expiries = new BitExpiryInput[](1);
    expiries[0] = BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited, Start + 30 days);

    vm.prank(Keeper);
    registry.syncFlags(replacements, updates, expiries);

    assertEq(registry.getFlags(Alice, KYCFlags.BankCore), KYCFlags.MaskVerified | KYCFlags.MaskAccredited);
    assertEq(registry.getExpiringMask(Alice, KYCFlags.BankCore), KYCFlags.MaskAccredited);
    assertEq(registry.getBitExpiry(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited), Start + 30 days);
  }

  // ┌─ test_bitExpiry_ActiveExpiresWhilePresenceFailsClosed ─────
  function test_bitExpiry_ActiveExpiresWhilePresenceFailsClosed() external {
    uint40 expiry = Start + 30 days;

    vm.startPrank(Keeper);
    vm.expectRevert(IKYCRegistry.InvalidAccount.selector);
    registry.setBitExpiry(BitExpiryInput(address(0), KYCFlags.BankCore, KYCFlags.BitPaused, expiry));

    vm.expectRevert(IKYCRegistry.BitNotSet.selector);
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitPaused, expiry));

    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, KYCFlags.MaskPaused, KYCFlags.SourceSoma));
    BitExpiryInput[] memory expBatch = new BitExpiryInput[](1);
    expBatch[0] = BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitPaused, expiry);
    registry.setBitExpiries(expBatch);
    vm.stopPrank();

    vm.warp(expiry);
    assertTrue(registry.hasActiveBit(Alice, KYCFlags.BankCore, KYCFlags.BitPaused));
    assertTrue(registry.hasBit(Alice, KYCFlags.BankCore, KYCFlags.BitPaused));

    vm.warp(expiry + 1);
    assertFalse(registry.hasActiveBit(Alice, KYCFlags.BankCore, KYCFlags.BitPaused));
    // forbidden checks read `hasBit` / raw flags, staying blocked past expiry until cleared.
    assertTrue(registry.hasBit(Alice, KYCFlags.BankCore, KYCFlags.BitPaused));

    // explicitly clearing expiry (`expiresAt == 0`) makes the bit non-expiring again.
    vm.prank(Keeper);
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitPaused, 0));
    assertEq(registry.getExpiringMask(Alice, KYCFlags.BankCore), 0);
    assertEq(registry.getBitExpiry(Alice, KYCFlags.BankCore, KYCFlags.BitPaused), 0);
    assertTrue(registry.hasActiveBit(Alice, KYCFlags.BankCore, KYCFlags.BitPaused));
  }

  // ┌─ test_meetsBank_ChecksEveryExpiringRequiredBit ─────
  function test_meetsBank_ChecksEveryExpiringRequiredBit() external {
    uint256 flags = KYCFlags.MaskVerified | KYCFlags.MaskRetail | KYCFlags.MaskAccredited;
    vm.startPrank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, flags, KYCFlags.SourceWildcat));
    // lowest required bit (Verified, bit 32) lives longer; higher required bit (Accredited, bit 34) expires sooner;
    // unrequired bit (Retail, bit 33) expires earliest and must not block a policy that doesn't require it.
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitVerified, Start + 90 days));
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitRetail, Start + 10 days));
    registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, KYCFlags.BitAccredited, Start + 30 days));
    vm.stopPrank();

    uint256 req = KYCFlags.MaskVerified | KYCFlags.MaskAccredited;

    // after Retail expires (day 11), policy requiring only Verified + Accredited must still pass.
    vm.warp(Start + 10 days + 1);
    assertTrue(registry.meetsBank(Alice, KYCFlags.BankCore, req, 0));

    // after Accredited expires (day 31), policy must fail even though lower bit Verified is still valid.
    vm.warp(Start + 30 days + 1);
    assertFalse(registry.meetsBank(Alice, KYCFlags.BankCore, req, 0));
  }

  // ┌─ test_meetsPolicies_MultiBankAndForbidOnlyBank ─────
  function test_meetsPolicies_MultiBankAndForbidOnlyBank() external {
    uint16 customBank = 42;
    uint256 allowCountry = KYCFlags.mask(7);
    uint256 blockedCountry = KYCFlags.mask(99);
    uint256 customBit = KYCFlags.mask(255);

    vm.startPrank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.SourceWildcat));
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCountries, allowCountry, KYCFlags.SourceWildcat));
    registry.replaceBank(BankReplacement(Alice, customBank, customBit, KYCFlags.SourceWildcat));
    registry.setBitExpiry(BitExpiryInput(Alice, customBank, 255, Start + 10 days));
    vm.stopPrank();

    BankPolicy[] memory policies = new BankPolicy[](3);
    policies[0] = BankPolicy(KYCFlags.BankCore, KYCFlags.MaskVerified, KYCFlags.MaskAllRestrictions);
    policies[1] = BankPolicy(KYCFlags.BankCountries, 0, blockedCountry); // forbid-only extra bank
    policies[2] = BankPolicy(customBank, customBit, 0);

    assertTrue(registry.meetsPolicies(Alice, policies));

    // setting blockedCountry on Bank 1 fails the forbid-only bank check immediately.
    vm.prank(Keeper);
    registry.updateBank(BankUpdate(Alice, KYCFlags.BankCountries, blockedCountry, 0, KYCFlags.SourceWildcat));
    assertFalse(registry.meetsPolicies(Alice, policies));

    // clearing blockedCountry restores eligibility; expiring bit 255 on customBank blocks at expiry + 1.
    vm.prank(Keeper);
    registry.updateBank(BankUpdate(Alice, KYCFlags.BankCountries, 0, blockedCountry, KYCFlags.SourceWildcat));
    assertTrue(registry.meetsPolicies(Alice, policies));

    vm.warp(Start + 10 days + 1);
    assertFalse(registry.meetsPolicies(Alice, policies));
  }

  // ┌─ test_meetsBank_Fuzz ─────
  function test_meetsBank_Fuzz(
    uint256 flags,
    uint256 reqMask,
    uint256 forbMask,
    uint40 bit0Expiry,
    uint40 nowTs
  )
    external
  {
    // force disjoint masks with bit 0 and bit 255 exercised when set.
    forbMask &= ~reqMask;
    bit0Expiry = uint40(bound(bit0Expiry, Start, Start + 365 days));
    nowTs = uint40(bound(nowTs, Start, Start + 400 days));

    vm.startPrank(Keeper);
    registry.replaceBank(BankReplacement(Alice, KYCFlags.BankCore, flags, KYCFlags.SourceWildcat));
    if ((flags & 1) != 0) {
      registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, 0, bit0Expiry));
    }
    if ((flags & (uint256(1) << 255)) != 0) {
      registry.setBitExpiry(BitExpiryInput(Alice, KYCFlags.BankCore, 255, bit0Expiry));
    }
    vm.stopPrank();

    vm.warp(nowTs);
    bool expected = ((flags & reqMask) == reqMask) && ((flags & forbMask) == 0);
    if (expected && ((reqMask & 1) != 0 || (reqMask & (uint256(1) << 255)) != 0)) {
      expected = nowTs <= bit0Expiry;
    }
    assertEq(registry.meetsBank(Alice, KYCFlags.BankCore, reqMask, forbMask), expected);
  }
}
