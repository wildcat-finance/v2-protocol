// SPDX-License-Identifier: MIT
pragma solidity >=0.8.20;

import '../BaseMarketTest.sol';
import { SphereXEngine as OriginalSphereXEngine } from 'src/spherex-engine/SphereXEngine.sol';
import { SphereXEngineSanctions } from 'src/spherex-engine/SphereXEngineSanctions.sol';

/// @dev Stands in for the replacement sanctions list. It is separate from the list the
///      market's sentinel reads, so an account can be flagged on one and not the other.
contract MockSanctionsOracle {
  mapping(address => bool) public isSanctioned;

  function set(address account, bool sanctioned) external {
    isSanctioned[account] = sanctioned;
  }
}

contract RevertingSanctionsOracle {
  function isSanctioned(address) external pure returns (bool) {
    revert('oracle down');
  }
}

/// @dev The management functions shared by both engines, used to install either one.
interface IEngineAdmin {
  function grantSenderAdderRole(address newSenderAdder) external;

  function addAllowedPatterns(uint216[] calldata patterns) external;

  function removeAllowedSender(address[] calldata senders) external;

  function configureRules(bytes8 rules) external;
}

/**
 * @dev Runs a real `WildcatMarket` against `SphereXEngineSanctions`, installed through the
 *      arch controller the way it would be in production.
 *
 *      Every guarded market function is called through the market's Solidity interface,
 *      first as a normal transaction that must succeed and then with a flagged account in
 *      each position, which must revert where that position is screened and succeed where
 *      it is not. Raw calldata is only used in the section on non-standard encodings.
 *
 *      "Flagged" means flagged by the engine's oracle only. The sentinel's own list is left
 *      alone unless a test says otherwise, so the market itself would let these calls through.
 */
contract SphereXEngineSanctionsTest is BaseMarketTest {
  SphereXEngineSanctions internal engine;
  MockSanctionsOracle internal oracle;

  address internal constant overrider = address(0x0fe44);
  address internal constant carol = address(0xca401);
  address internal constant dave = address(0xda7e);
  /// @dev A lender with a balance, flagged by the oracle part way through each test.
  address internal constant sam = address(0x5a4c);

  uint256 internal constant DEPOSIT = 1_000e18;

  function setUp() public override {
    super.setUp();
    oracle = new MockSanctionsOracle();
    engine = new SphereXEngineSanctions(address(oracle), overrider);
    _installEngine(address(engine));

    _fund(alice);
    _fund(carol);
    _fund(sam);
  }

  // ========================================================================== //
  //                                   Helpers                                  //
  // ========================================================================== //

  /// @dev Points the arch controller, the hooks factory and the market at `newEngine`.
  function _installEngine(address newEngine) internal {
    IEngineAdmin(newEngine).grantSenderAdderRole(address(archController));
    SphereXEngine = newEngine;

    address[] memory factories = new address[](1);
    factories[0] = address(hooksFactory);
    address[] memory controllers = new address[](0);
    address[] memory markets = new address[](1);
    markets[0] = address(market);

    startPrank(SphereXOperator);
    archController.changeSphereXEngine(newEngine);
    archController.updateSphereXEngineOnRegisteredContracts(factories, controllers, markets);
    stopPrank();

    assertEq(market.sphereXEngine(), newEngine, 'market engine');
    assertEq(hooksFactory.sphereXEngine(), newEngine, 'factory engine');
  }

  /// @dev Gives `account` lender access, underlying tokens and a deposit.
  function _fund(address account) internal {
    if (account != alice) _authorizeLender(account);
    asset.mint(account, 10 * DEPOSIT);
    startPrank(account);
    asset.approve(address(market), type(uint256).max);
    market.deposit(DEPOSIT);
    stopPrank();
  }

  function _flag(address account) internal {
    oracle.set(account, true);
  }

  function _expectBlocked(address account) internal {
    vm.expectRevert(
      abi.encodeWithSelector(SphereXEngineSanctions.SanctionedAccount.selector, account)
    );
  }

  /// @dev Queues a withdrawal for each account in one batch and moves past its expiry.
  function _queueAndExpire(
    address a,
    address b,
    address c
  ) internal returns (uint32 expiry) {
    address[3] memory accounts = [a, b, c];
    for (uint256 i; i < accounts.length; i++) {
      if (accounts[i] == address(0)) continue;
      vm.prank(accounts[i]);
      expiry = market.queueWithdrawal(DEPOSIT / 2);
    }
    fastForward(parameters.withdrawalBatchDuration + 1);
  }

  function _pair(address a, address b) internal pure returns (address[] memory arr) {
    arr = new address[](2);
    arr[0] = a;
    arr[1] = b;
  }

  function _expiries(uint32 expiry, uint256 count) internal pure returns (uint32[] memory arr) {
    arr = new uint32[](count);
    for (uint256 i; i < count; i++) arr[i] = expiry;
  }

  // ========================================================================== //
  //                                   Deposit                                  //
  // ========================================================================== //

  function test_deposit() external {
    uint256 balance = market.balanceOf(alice);
    vm.prank(alice);
    market.deposit(DEPOSIT);
    assertEq(market.balanceOf(alice), balance + DEPOSIT);
  }

  function test_deposit_FlaggedSender() external {
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(sam);
    market.deposit(DEPOSIT);
  }

  function test_depositUpTo() external {
    uint256 balance = market.balanceOf(alice);
    vm.prank(alice);
    uint256 deposited = market.depositUpTo(DEPOSIT);
    assertEq(deposited, DEPOSIT);
    assertEq(market.balanceOf(alice), balance + DEPOSIT);
  }

  function test_depositUpTo_FlaggedSender() external {
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(sam);
    market.depositUpTo(DEPOSIT);
  }

  // ========================================================================== //
  //                              Queue withdrawal                              //
  // ========================================================================== //

  function test_queueWithdrawal() external {
    vm.prank(alice);
    uint32 expiry = market.queueWithdrawal(DEPOSIT / 2);
    assertEq(market.balanceOf(alice), DEPOSIT / 2);
    assertEq(market.getAccountWithdrawalStatus(alice, expiry).scaledAmount, DEPOSIT / 2);
  }

  function test_queueWithdrawal_FlaggedSender() external {
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(sam);
    market.queueWithdrawal(DEPOSIT / 2);
  }

  function test_queueFullWithdrawal() external {
    vm.prank(alice);
    uint32 expiry = market.queueFullWithdrawal();
    assertEq(market.balanceOf(alice), 0);
    assertEq(market.getAccountWithdrawalStatus(alice, expiry).scaledAmount, DEPOSIT);
  }

  function test_queueFullWithdrawal_FlaggedSender() external {
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(sam);
    market.queueFullWithdrawal();
  }

  // ========================================================================== //
  //                                  Transfer                                  //
  // ========================================================================== //

  function test_transfer() external {
    vm.prank(alice);
    market.transfer(carol, 100e18);
    assertEq(market.balanceOf(alice), DEPOSIT - 100e18);
    assertEq(market.balanceOf(carol), DEPOSIT + 100e18);
  }

  function test_transfer_FlaggedSender() external {
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(sam);
    market.transfer(carol, 100e18);
  }

  function test_transfer_FlaggedRecipient() external {
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(alice);
    market.transfer(sam, 100e18);
  }

  function test_transferFrom() external {
    vm.prank(alice);
    market.approve(dave, 100e18);
    vm.prank(dave);
    market.transferFrom(alice, carol, 100e18);
    assertEq(market.balanceOf(alice), DEPOSIT - 100e18);
    assertEq(market.balanceOf(carol), DEPOSIT + 100e18);
  }

  function test_transferFrom_FlaggedSpender() external {
    vm.prank(alice);
    market.approve(sam, 100e18);
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(sam);
    market.transferFrom(alice, carol, 100e18);
  }

  function test_transferFrom_FlaggedFrom() external {
    vm.prank(sam);
    market.approve(dave, 100e18);
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(dave);
    market.transferFrom(sam, carol, 100e18);
  }

  function test_transferFrom_FlaggedTo() external {
    vm.prank(alice);
    market.approve(dave, 100e18);
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(dave);
    market.transferFrom(alice, sam, 100e18);
  }

  /// @dev `approve` is not screened, for either party.
  function test_approve_FlaggedOwnerAndSpender() external {
    _flag(sam);
    vm.prank(sam);
    market.approve(dave, 100e18);
    assertEq(market.allowance(sam, dave), 100e18);

    vm.prank(alice);
    market.approve(sam, 100e18);
    assertEq(market.allowance(alice, sam), 100e18);
  }

  // ========================================================================== //
  //                             Execute withdrawal                             //
  // ========================================================================== //

  function test_executeWithdrawal() external {
    uint32 expiry = _queueAndExpire(alice, address(0), address(0));
    uint256 balance = asset.balanceOf(alice);
    vm.prank(dave);
    uint256 paid = market.executeWithdrawal(alice, expiry);
    assertEq(paid, DEPOSIT / 2);
    assertEq(asset.balanceOf(alice), balance + DEPOSIT / 2);
  }

  function test_executeWithdrawal_FlaggedAccount() external {
    uint32 expiry = _queueAndExpire(sam, address(0), address(0));
    _flag(sam);

    // Whoever calls, including the account itself.
    _expectBlocked(sam);
    vm.prank(dave);
    market.executeWithdrawal(sam, expiry);

    _expectBlocked(sam);
    vm.prank(sam);
    market.executeWithdrawal(sam, expiry);
  }

  /// @dev The caller is not a party to the withdrawal and is not screened.
  function test_executeWithdrawal_FlaggedCaller() external {
    uint32 expiry = _queueAndExpire(alice, address(0), address(0));
    _flag(sam);
    uint256 balance = asset.balanceOf(alice);
    vm.prank(sam);
    market.executeWithdrawal(alice, expiry);
    assertEq(asset.balanceOf(alice), balance + DEPOSIT / 2);
  }

  function test_executeWithdrawals() external {
    uint32 expiry = _queueAndExpire(alice, carol, address(0));
    uint256 aliceBalance = asset.balanceOf(alice);
    uint256 carolBalance = asset.balanceOf(carol);
    vm.prank(dave);
    uint256[] memory paid = market.executeWithdrawals(_pair(alice, carol), _expiries(expiry, 2));
    assertEq(paid[0], DEPOSIT / 2);
    assertEq(paid[1], DEPOSIT / 2);
    assertEq(asset.balanceOf(alice), aliceBalance + DEPOSIT / 2);
    assertEq(asset.balanceOf(carol), carolBalance + DEPOSIT / 2);
  }

  function test_executeWithdrawals_FlaggedFirstAccount() external {
    uint32 expiry = _queueAndExpire(alice, sam, address(0));
    _flag(sam);
    _expectBlocked(sam);
    vm.prank(dave);
    market.executeWithdrawals(_pair(sam, alice), _expiries(expiry, 2));
  }

  function test_executeWithdrawals_FlaggedLastAccount() external {
    uint32 expiry = _queueAndExpire(alice, sam, address(0));
    _flag(sam);
    uint256 balance = asset.balanceOf(alice);
    _expectBlocked(sam);
    vm.prank(dave);
    market.executeWithdrawals(_pair(alice, sam), _expiries(expiry, 2));
    // The whole batch reverted, so the clean account was not paid either.
    assertEq(asset.balanceOf(alice), balance);
  }

  function test_executeWithdrawals_FlaggedCaller() external {
    uint32 expiry = _queueAndExpire(alice, carol, address(0));
    _flag(sam);
    uint256 balance = asset.balanceOf(alice);
    vm.prank(sam);
    market.executeWithdrawals(_pair(alice, carol), _expiries(expiry, 2));
    assertEq(asset.balanceOf(alice), balance + DEPOSIT / 2);
  }

  // ========================================================================== //
  //                                   Borrow                                   //
  // ========================================================================== //

  function test_borrow() external {
    vm.prank(borrower);
    market.borrow(100e18);
    assertEq(asset.balanceOf(borrower), 100e18);
  }

  function test_borrow_FlaggedBorrower() external {
    _flag(borrower);
    _expectBlocked(borrower);
    vm.prank(borrower);
    market.borrow(100e18);
  }

  /// @dev The borrower can set the sentinel override for their own address, so it must
  ///      not unblock borrowing. It does unblock them on the lender-side functions.
  function test_borrow_SentinelSelfOverrideIgnored() external {
    _flag(borrower);
    vm.prank(borrower);
    sanctionsSentinel.overrideSanction(borrower);

    _expectBlocked(borrower);
    vm.prank(borrower);
    market.borrow(100e18);

    assertTrue(engine.isBlockedBorrower(borrower));
    assertFalse(engine.isBlockedLender(address(market), borrower));
  }

  function test_borrow_EngineOverride() external {
    _flag(borrower);
    vm.prank(overrider);
    engine.setSanctionsOverride(borrower, true);

    vm.prank(borrower);
    market.borrow(100e18);
    assertEq(asset.balanceOf(borrower), 100e18);
  }

  // ========================================================================== //
  //                    Functions that are not screened at all                  //
  // ========================================================================== //

  function test_repay_FlaggedSender() external {
    vm.prank(borrower);
    market.borrow(100e18);
    _flag(sam);
    uint256 assets = market.totalAssets();
    vm.prank(sam);
    market.repay(100e18);
    assertEq(market.totalAssets(), assets + 100e18);
  }

  function test_repayAndProcessUnpaidWithdrawalBatches_FlaggedSender() external {
    vm.prank(borrower);
    market.borrow(100e18);
    _flag(sam);
    uint256 assets = market.totalAssets();
    vm.prank(sam);
    market.repayAndProcessUnpaidWithdrawalBatches(100e18, 1);
    assertEq(market.totalAssets(), assets + 100e18);
  }

  function test_updateState_FlaggedSender() external {
    fastForward(1 days);
    _flag(sam);
    vm.prank(sam);
    market.updateState();
    assertEq(market.previousState().lastInterestAccruedTimestamp, block.timestamp);
  }

  function test_collectFees_FlaggedSender() external {
    fastForward(30 days);
    _flag(sam);
    vm.prank(sam);
    market.collectFees();
    assertGt(asset.balanceOf(feeRecipient), 0);
  }

  function test_closeMarket_FlaggedBorrower() external {
    _flag(borrower);
    asset.mint(borrower, DEPOSIT);
    startPrank(borrower);
    asset.approve(address(market), type(uint256).max);
    market.closeMarket();
    stopPrank();
    assertTrue(market.isClosed());
  }

  function test_setMaxTotalSupply_FlaggedBorrower() external {
    _flag(borrower);
    vm.prank(borrower);
    market.setMaxTotalSupply(10_000e18);
    assertEq(market.maxTotalSupply(), 10_000e18);
  }

  function test_setAnnualInterestAndReserveRatioBips_FlaggedBorrower() external {
    _flag(borrower);
    vm.prank(borrower);
    market.setAnnualInterestAndReserveRatioBips(DefaultInterest + 100, DefaultReserveRatio);
    assertEq(market.annualInterestBips(), DefaultInterest + 100);
  }

  function test_setProtocolFeeBips() external {
    hooksFactory.updateHooksTemplateFees(
      parameters.hooksTemplate,
      feeRecipient,
      address(0),
      0,
      500
    );
    _flag(sam);
    vm.prank(sam);
    hooksFactory.pushProtocolFeeBipsUpdates(parameters.hooksTemplate);
    assertEq(market.previousState().protocolFeeBips, 500);
  }

  // ========================================================================== //
  //             The market's own sanctions handling is left in place           //
  // ========================================================================== //

  /// @dev `nukeFromOrbit` needs its target to be flagged by the sentinel. The engine does
  ///      not screen it, whether or not the target or the caller is flagged by the oracle.
  function test_nukeFromOrbit() external {
    sanctionsSentinel.sanction(sam);
    _flag(sam);
    _flag(dave);
    vm.prank(dave);
    market.nukeFromOrbit(sam);
    assertEq(market.balanceOf(sam), 0, 'balance should be queued for withdrawal');
  }

  /// @dev An account flagged by the oracle only can not be nuked: the market reads its sentinel.
  function test_nukeFromOrbit_FlaggedByOracleOnly() external {
    _flag(sam);
    vm.expectRevert(IMarketEventsAndErrors.BadLaunchCode.selector);
    market.nukeFromOrbit(sam);
  }

  /// @dev An account flagged by the sentinel only is still rejected by the market itself.
  function test_sentinelFlagged_StillBlockedByMarket() external {
    sanctionsSentinel.sanction(sam);
    assertFalse(engine.isBlockedLender(address(market), sam));

    vm.expectRevert(IMarketEventsAndErrors.AccountBlocked.selector);
    vm.prank(sam);
    market.deposit(DEPOSIT);

    vm.expectRevert(IMarketEventsAndErrors.AccountBlocked.selector);
    vm.prank(alice);
    market.transfer(sam, 100e18);
  }

  /// @dev An account flagged by the sentinel only still has its withdrawal sent to escrow.
  function test_sentinelFlagged_WithdrawalStillEscrowed() external {
    uint32 expiry = _queueAndExpire(sam, address(0), address(0));
    sanctionsSentinel.sanction(sam);
    address escrow = sanctionsSentinel.getEscrowAddress(borrower, sam, address(asset));
    uint256 balance = asset.balanceOf(sam);

    market.executeWithdrawal(sam, expiry);
    assertEq(asset.balanceOf(escrow), DEPOSIT / 2);
    assertEq(asset.balanceOf(sam), balance);
  }

  // ========================================================================== //
  //                                  Overrides                                 //
  // ========================================================================== //

  function test_engineOverride() external {
    _flag(sam);
    vm.prank(overrider);
    engine.setSanctionsOverride(sam, true);
    assertTrue(engine.sanctionsOverrides(sam));
    assertFalse(engine.isBlockedLender(address(market), sam));

    vm.prank(sam);
    market.transfer(carol, 100e18);
    vm.prank(alice);
    market.transfer(sam, 100e18);
    vm.prank(sam);
    market.deposit(DEPOSIT);

    vm.prank(overrider);
    engine.setSanctionsOverride(sam, false);
    assertTrue(engine.isBlockedLender(address(market), sam));

    _expectBlocked(sam);
    vm.prank(sam);
    market.transfer(carol, 100e18);
  }

  function test_engineOverride_Batch() external {
    _flag(sam);
    _flag(carol);

    vm.prank(overrider);
    engine.setSanctionsOverrides(_pair(sam, carol), true);
    vm.prank(sam);
    market.transfer(carol, 100e18);

    vm.prank(overrider);
    engine.setSanctionsOverrides(_pair(sam, carol), false);
    _expectBlocked(sam);
    vm.prank(sam);
    market.transfer(alice, 100e18);
    _expectBlocked(carol);
    vm.prank(alice);
    market.transfer(carol, 100e18);
  }

  function test_sentinelOverride() external {
    uint32 expiry = _queueAndExpire(sam, alice, address(0));
    _flag(sam);
    vm.prank(borrower);
    sanctionsSentinel.overrideSanction(sam);
    assertFalse(engine.isBlockedLender(address(market), sam));

    vm.prank(sam);
    market.transfer(carol, 100e18);
    uint256 balance = asset.balanceOf(sam);
    market.executeWithdrawals(_pair(alice, sam), _expiries(expiry, 2));
    assertEq(asset.balanceOf(sam), balance + DEPOSIT / 2);

    vm.prank(borrower);
    sanctionsSentinel.removeSanctionOverride(sam);

    _expectBlocked(sam);
    vm.prank(sam);
    market.transfer(carol, 100e18);
  }

  /// @dev Only an override set by the market's own borrower counts.
  function test_sentinelOverride_NotTheBorrower() external {
    _flag(sam);
    vm.prank(alice);
    sanctionsSentinel.overrideSanction(sam);
    vm.prank(sam);
    sanctionsSentinel.overrideSanction(sam);

    _expectBlocked(sam);
    vm.prank(sam);
    market.transfer(carol, 100e18);
  }

  function test_setSanctionsOverride_RequiresRole() external {
    // Not even the operator and default admin can set overrides without the role.
    vm.expectRevert();
    engine.setSanctionsOverride(sam, true);

    vm.expectRevert();
    engine.setSanctionsOverrides(_pair(sam, carol), true);

    vm.prank(borrower);
    vm.expectRevert();
    engine.setSanctionsOverride(sam, true);
  }

  // ========================================================================== //
  //                                   Oracle                                   //
  // ========================================================================== //

  function test_constructor() external {
    assertEq(engine.sanctionsOracle(), address(oracle));
    assertTrue(engine.hasRole(engine.SANCTIONS_OVERRIDE_ROLE(), overrider));
    assertTrue(engine.hasRole(engine.OPERATOR_ROLE(), address(this)));
    assertFalse(engine.hasRole(engine.SANCTIONS_OVERRIDE_ROLE(), address(this)));
    assertEq(engine.defaultAdmin(), address(this));

    vm.expectRevert(SphereXEngineSanctions.SanctionsOracleIsZeroAddress.selector);
    new SphereXEngineSanctions(address(0), overrider);

    SphereXEngineSanctions noOverrider = new SphereXEngineSanctions(address(oracle), address(0));
    assertFalse(noOverrider.hasRole(noOverrider.SANCTIONS_OVERRIDE_ROLE(), address(0)));
  }

  function test_setSanctionsOracle() external {
    _flag(sam);
    MockSanctionsOracle other = new MockSanctionsOracle();
    engine.setSanctionsOracle(address(other));
    assertEq(engine.sanctionsOracle(), address(other));

    // `sam` is not on the new list.
    vm.prank(sam);
    market.transfer(carol, 100e18);

    other.set(carol, true);
    _expectBlocked(carol);
    vm.prank(sam);
    market.transfer(carol, 100e18);
  }

  function test_setSanctionsOracle_RequiresOperator() external {
    vm.prank(overrider);
    vm.expectRevert('SphereX error: operator required');
    engine.setSanctionsOracle(address(1));
  }

  function test_setSanctionsOracle_ZeroDisablesScreening() external {
    _flag(sam);
    engine.setSanctionsOracle(address(0));
    assertFalse(engine.isBlockedLender(address(market), sam));
    assertFalse(engine.isBlockedBorrower(sam));

    vm.prank(sam);
    market.transfer(carol, 100e18);
    vm.prank(alice);
    market.transfer(sam, 100e18);
  }

  function test_oracleReverts_FailClosed() external {
    engine.setSanctionsOracle(address(new RevertingSanctionsOracle()));

    vm.expectRevert('oracle down');
    vm.prank(alice);
    market.transfer(carol, 100e18);

    // Functions that are not screened keep working.
    market.updateState();

    engine.setSanctionsOracle(address(oracle));
    vm.prank(alice);
    market.transfer(carol, 100e18);
  }

  function test_oracleNotAContract_FailClosed() external {
    engine.setSanctionsOracle(address(0xdead));
    vm.expectRevert();
    vm.prank(alice);
    market.transfer(carol, 100e18);
  }

  // ========================================================================== //
  //                       Interaction with the engine rules                    //
  // ========================================================================== //

  function _transferPattern() internal pure returns (uint216[] memory patterns) {
    int256 num = int256(uint256(uint32(WildcatMarketToken.transfer.selector)));
    uint216 pattern = uint216(bytes27(keccak256(abi.encode(num, uint216(1)))));
    patterns = new uint216[](1);
    patterns[0] = uint216(bytes27(keccak256(abi.encode(-num, pattern))));
  }

  /// @dev Every test above runs with the rules deactivated, the engine's default.
  ///      Screening must work the same once they are activated.
  function test_screensWhileRulesActivated() external {
    engine.addAllowedPatterns(_transferPattern());
    engine.configureRules(bytes8(uint64(1)));

    vm.prank(alice);
    market.transfer(carol, 100e18);

    _flag(sam);
    _expectBlocked(sam);
    vm.prank(sam);
    market.transfer(carol, 100e18);

    _expectBlocked(sam);
    vm.prank(alice);
    market.transfer(sam, 100e18);
  }

  /// @dev As in the original engine, a sender that is not allowed passes while the rules
  ///      are deactivated. It is not screened.
  function test_disallowedSender_RulesDeactivated() external {
    address[] memory senders = new address[](1);
    senders[0] = address(market);
    engine.removeAllowedSender(senders);

    _flag(sam);
    vm.prank(sam);
    market.transfer(carol, 100e18);
  }

  function test_disallowedSender_RulesActivated() external {
    address[] memory senders = new address[](1);
    senders[0] = address(market);
    engine.removeAllowedSender(senders);
    engine.configureRules(bytes8(uint64(1)));

    vm.expectRevert('SphereX error: disallowed sender');
    vm.prank(alice);
    market.transfer(carol, 100e18);
  }

  /// @dev Runs the same market calls against the original engine and the sanctions engine
  ///      with the same configuration, and expects the same call-flow outcome from both.
  function test_callFlow_MatchesOriginalEngine() external {
    address[2] memory engines = [address(new OriginalSphereXEngine()), address(engine)];
    for (uint256 i; i < engines.length; i++) {
      if (engines[i] != address(engine)) _installEngine(engines[i]);
      IEngineAdmin(engines[i]).addAllowedPatterns(_transferPattern());
      IEngineAdmin(engines[i]).configureRules(bytes8(uint64(1)));

      // A flow with an allowed pattern passes, repeatedly.
      vm.prank(alice);
      market.transfer(carol, 100e18);
      vm.prank(alice);
      market.transfer(carol, 100e18);

      // A flow with no allowed pattern is rejected.
      vm.expectRevert('SphereX error: disallowed tx pattern');
      vm.prank(alice);
      market.deposit(DEPOSIT);
    }
  }

  function test_storageLayout_MatchesOriginalEngine() external {
    address original = address(new OriginalSphereXEngine());
    uint216[] memory patterns = new uint216[](1);
    patterns[0] = 12345;
    address[] memory senders = new address[](1);
    senders[0] = address(market);

    bytes32 senderSlot = keccak256(abi.encode(address(market), uint256(4)));
    bytes32 patternSlot = keccak256(abi.encode(uint216(12345), uint256(5)));
    address[2] memory engines = [original, address(engine)];
    for (uint256 i; i < engines.length; i++) {
      SphereXEngineSanctions(engines[i]).addAllowedSender(senders);
      IEngineAdmin(engines[i]).addAllowedPatterns(patterns);
      IEngineAdmin(engines[i]).configureRules(bytes8(uint64(1)));
      assertEq(vm.load(engines[i], bytes32(uint256(3))), bytes32(uint256(1)), 'rules slot');
      assertEq(vm.load(engines[i], senderSlot), bytes32(uint256(1)), 'sender slot');
      assertEq(vm.load(engines[i], patternSlot), bytes32(uint256(1)), 'pattern slot');
    }
  }

  // ========================================================================== //
  //                           Non-standard encodings                           //
  // ========================================================================== //
  // The only tests that build calldata by hand. A market accepts bytes appended to the
  // encoded arguments, and accepts `executeWithdrawals` arrays laid out in any order, so
  // the engine has to read the same accounts the market does in each case.

  bytes internal constant EXTRA_DATA = hex'000000000000000000000000000000000000000000000000000000000000002a';

  function _call(address from, bytes memory data) internal returns (bool success) {
    vm.prank(from);
    (success, ) = address(market).call(data);
  }

  /// @dev A market forwards anything after the arguments to its hooks.
  function test_trailingData() external {
    uint32 expiry = _queueAndExpire(alice, sam, address(0));

    bytes memory transferData = abi.encodeCall(market.transfer, (carol, 100e18));
    uint256 carolBalance = market.balanceOf(carol);
    assertTrue(_call(alice, bytes.concat(transferData, EXTRA_DATA)), 'transfer');
    assertApproxEqAbs(market.balanceOf(carol), carolBalance + 100e18, 1);

    bytes memory executeData = abi.encodeCall(market.executeWithdrawal, (alice, expiry));
    uint256 balance = asset.balanceOf(alice);
    assertTrue(_call(dave, bytes.concat(executeData, EXTRA_DATA)), 'executeWithdrawal');
    assertEq(asset.balanceOf(alice), balance + DEPOSIT / 2);

    _flag(sam);

    _expectBlocked(sam);
    _call(sam, bytes.concat(transferData, EXTRA_DATA));

    _expectBlocked(sam);
    _call(alice, bytes.concat(abi.encodeCall(market.transfer, (sam, 100e18)), EXTRA_DATA));

    _expectBlocked(sam);
    _call(dave, bytes.concat(abi.encodeCall(market.executeWithdrawal, (sam, expiry)), EXTRA_DATA));

    _expectBlocked(sam);
    _call(sam, bytes.concat(abi.encodeCall(market.queueFullWithdrawal, ()), EXTRA_DATA));
  }

  /// @dev `executeWithdrawals(accounts, expiries)` with the expiries placed first in the
  ///      tail and the accounts after them. A standard encoding puts the accounts first.
  function _swappedTails(address account, uint32 expiry) internal pure returns (bytes memory) {
    return
      abi.encodePacked(
        WildcatMarketWithdrawals.executeWithdrawals.selector,
        uint256(0x80), // head: offset of accounts, after the expiries
        uint256(0x40), // head: offset of expiries
        uint256(1), // expiries.length
        uint256(expiry), // expiries[0]
        uint256(1), // accounts.length
        uint256(uint160(account)) // accounts[0]
      );
  }

  /// @dev `executeWithdrawals(accounts, expiries)` with an unused array of addresses where
  ///      a standard encoding puts the accounts, and the real accounts at the end.
  function _decoyThenAccounts(
    address decoy,
    address account,
    uint32 expiry
  ) internal pure returns (bytes memory) {
    return
      abi.encodePacked(
        WildcatMarketWithdrawals.executeWithdrawals.selector,
        uint256(0xc0), // head: offset of accounts, the last array
        uint256(0x80), // head: offset of expiries
        uint256(1), // unused.length
        uint256(uint160(decoy)), // unused[0]
        uint256(1), // expiries.length
        uint256(expiry), // expiries[0]
        uint256(1), // accounts.length
        uint256(uint160(account)) // accounts[0]
      );
  }

  function test_executeWithdrawals_SwappedTails() external {
    uint32 expiry = _queueAndExpire(alice, sam, address(0));
    uint256 balance = asset.balanceOf(alice);
    assertTrue(_call(dave, _swappedTails(alice, expiry)));
    assertEq(asset.balanceOf(alice), balance + DEPOSIT / 2, 'market paid the account');

    _flag(sam);
    _expectBlocked(sam);
    _call(dave, _swappedTails(sam, expiry));
  }

  /// @dev The account the market pays is the one the head offset points at, so that is the
  ///      one that must be screened, not the address sitting where the accounts usually are.
  function test_executeWithdrawals_DecoyArray() external {
    uint32 expiry = _queueAndExpire(alice, sam, address(0));
    _flag(sam);

    // Flagged address in the unused array, clean account actually paid: allowed.
    uint256 aliceBalance = asset.balanceOf(alice);
    uint256 samBalance = asset.balanceOf(sam);
    assertTrue(_call(dave, _decoyThenAccounts(sam, alice, expiry)));
    assertEq(asset.balanceOf(alice), aliceBalance + DEPOSIT / 2, 'market paid the account');
    assertEq(asset.balanceOf(sam), samBalance, 'market did not pay the unused address');

    // Clean address in the unused array, flagged account actually paid: blocked.
    _expectBlocked(sam);
    _call(dave, _decoyThenAccounts(carol, sam, expiry));
  }

  /// @dev Both head offsets pointing at the same array.
  function test_executeWithdrawals_SharedTail() external {
    _flag(sam);
    bytes memory data = abi.encodePacked(
      WildcatMarketWithdrawals.executeWithdrawals.selector,
      uint256(0x40), // head: offset of accounts
      uint256(0x40), // head: offset of expiries, the same array
      uint256(1), // length
      uint256(uint160(sam)) // accounts[0]
    );
    _expectBlocked(sam);
    _call(dave, data);
  }
}
