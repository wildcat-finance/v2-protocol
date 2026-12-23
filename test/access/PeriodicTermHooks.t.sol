// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // PeriodicTermHooks.t
//  \ ^ /   Periodic withdrawal windows and APR proposal lifecycle tests.
//    V
//
//  FIXTURE
//  setUp()
//  _newHooks(...)
//  _newHooks(...)
//  _newAprMarket(...)
//  _newProposalHooks()
//  _createMarket(...)
//  _createMarket(...)
//  _hooksData()
//  _hooksData(...)
//  _requestedConfig(...)
//  _addPullProvider(...)
//
//  MARKET CREATION
//  test_metadata_IsCanonical()
//  test_onCreateMarket_RequiresPeriodicData()
//  test_onCreateMarket_ValidatesScheduleBounds()
//  test_onCreateMarket_PreservesScheduleDecodeAndMinimumFailureOrder()
//  test_onCreateMarket_PreservesScheduleAndBatchReads()
//  test_onCreateMarket_PreservesPastAndCurrentSchedules()
//
//  ADMINISTRATOR HANDOFF
//  test_administratorTransfer_PreservesConfigurationAndMovesAuthority()
//  archController()
//  isRegisteredBorrower(...)
//  onHooksAdministratorTransferred(...)
//
//  WITHDRAWAL WINDOWS
//  test_withdrawalWindow_TracksEveryBoundaryAndRecurringPeriod(...)
//  _expectedWindowOpen(...)
//  _expectedNextWindowStart(...)
//  test_onQueueWithdrawal_EnforcesWindowClosedStateAndRequestedAccess(...)
//  test_onQueueWithdrawal_ChecksWindowBeforeAccessAndRetainsAccessAfterClosure()
//
//  APR PROPOSALS
//  test_proposeAnnualInterestUnits_AuthenticatesAndRejectsInvalidReductions()
//  test_proposeAnnualInterestUnits_EnforcesStrictReduction(...)
//  test_proposalTiming_UsesNextScheduledWindowAndOverwriteEvents(...)
//  test_proposalExtension_AcceptsCreationAndReplacement()
//  test_proposalExtension_RejectsCreationBelowAprFloor()
//  test_proposalExtension_RejectsReplacementAndKeepsPriorWindow()
//  test_proposalExtension_ChecksExactResponseWindow(...)
//  test_proposalExtension_PreservesNativeGuardPriority()
//  test_proposalExtension_PreservesResponseWindowWidthChecks()
//  _assertPendingAprChange(...)
//  _assertNoPendingAprChange(...)
//
//  APR REDUCTION EXECUTION
//  test_aprReduction_EnforcesExecutionStateMachine()
//  test_executePendingAnnualInterestBipsReduction_UsesTheSameGates()
//  _assertReductionWithoutProposalReverts()
//  _assertMismatchedReductionReverts()
//  _assertEarlyReductionReverts()
//  _assertUnpaidWithdrawalReductionReverts()
//  _assertExpiredReductionReverts()
//  _assertReductionAtLastValidSecondExecutes()
//
//  APR CANCELLATION AND CLOSURE
//  test_onSetAnnualInterestUnits_IncreasesAndEqualityDelegateAndCancelPrecisely()
//  _assertNoCancelledEventRecorded()
//  test_onCloseMarket_OpensWithdrawalsAndHandlesProposalLifecycle()
// ═════

import { BaseHooks } from 'src/access/BaseHooks.sol';
import { Vm } from 'forge-std/Vm.sol';
import { BaseAccessControls } from 'src/access/BaseAccessControls.sol';
import { HookedMarket } from 'src/access/PeriodicTermHooks.sol';
import { PendingAprChange } from 'src/access/PeriodicTermHooks.sol';
import { PeriodicTermHooks } from 'src/access/PeriodicTermHooks.sol';
import { PeriodicTermPolicy } from 'src/access/PeriodicTermPolicy.sol';
import { NameAndProviderInputs } from 'src/access/ProviderStructs.sol';
import { DeployMarketInputs } from 'src/interfaces/WildcatStructsAndEnums.sol';
import { MarketState } from 'src/libraries/MarketState.sol';
import { Bit_Enabled_Deposit } from 'src/types/HooksConfig.sol';
import { Bit_Enabled_QueueWithdrawal } from 'src/types/HooksConfig.sol';
import { Bit_Enabled_Transfer } from 'src/types/HooksConfig.sol';
import { EmptyHooksConfig } from 'src/types/HooksConfig.sol';
import { HooksConfig } from 'src/types/HooksConfig.sol';
import { MockRoleProvider } from '../mocks/MockRoleProvider.sol';
import { AprValidationHooks } from '../mocks/AprValidationHooks.sol';
import { AprValidationPolicy } from '../mocks/AprValidationPolicy.sol';
import { PeriodicAprMarketMock } from '../mocks/PeriodicAprMarketMock.sol';
import { PeriodicProposalHooks } from '../mocks/PeriodicProposalHooks.sol';
import { TestKernel } from '../shared/TestKernel.sol';

// ┌─ PeriodicTermHooksTest ────────────────────────────────────────────────────
contract PeriodicTermHooksTest is TestKernel {
  address internal constant MarketA = address(0x3001);
  address internal constant MarketB = address(0x3002);
  address internal constant MarketC = address(0x3003);
  address internal constant MarketD = address(0x3004);
  address internal constant Lender = address(0xA11CE);
  address internal constant SecondLender = address(0xB0B);
  address internal constant ThirdLender = address(0xCA401);
  address internal constant NewAdministrator = address(0xAD011);

  uint32 internal constant PeriodStart = 1_724_284_800;
  uint32 internal constant PeriodDuration = 30 days;
  uint32 internal constant WithdrawalWindowDuration = 3 days;
  uint32 internal constant FirstWithdrawalWindowStart = PeriodStart + PeriodDuration - WithdrawalWindowDuration;
  bytes4 internal constant PanicSelector = 0x4e487b71;
  uint256 internal constant PanicArithmetic = 0x11;
  bytes32 internal constant ProposalCancelledTopic =
    keccak256('AnnualInterestUnitsReductionProposalCancelled(address)');

  PeriodicTermHooks internal hooks;
  MockRoleProvider internal provider1;
  MockRoleProvider internal provider2;
  mapping(address account => bool registered) internal registeredBorrowers;
  address internal callbackPreviousAdministrator;
  address internal callbackNewAdministrator;

  // ░░▒▒▓▓██ [ FIXTURE ] ──────────────────────────────────────────────────────

  // ┌─ setUp ─────
  function setUp() external {
    vm.warp(PeriodStart);
    registeredBorrowers[address(this)] = true;
    provider1 = MockRoleProvider(_deployCode('test/mocks/MockRoleProvider.sol:MockRoleProvider'));
    provider2 = MockRoleProvider(_deployCode('test/mocks/MockRoleProvider.sol:MockRoleProvider'));
    hooks = _newHooks(address(this));
  }

  // ┌─ _newHooks ─────
  function _newHooks(address administrator) internal returns (PeriodicTermHooks deployed) {
    deployed = PeriodicTermHooks(
      _deployCode('src/access/PeriodicTermHooks.sol:PeriodicTermHooks', abi.encode(administrator, bytes('')))
    );
  }

  // ┌─ _newHooks ─────
  function _newHooks(
    address administrator,
    NameAndProviderInputs memory inputs
  )
    internal
    returns (PeriodicTermHooks deployed)
  {
    deployed = PeriodicTermHooks(
      _deployCode('src/access/PeriodicTermHooks.sol:PeriodicTermHooks', abi.encode(administrator, abi.encode(inputs)))
    );
  }

  // ┌─ _newAprMarket ─────
  function _newAprMarket(uint16 annualInterestUnits) internal returns (address market) {
    market = _deployCode(
      'test/mocks/PeriodicAprMarketMock.sol:PeriodicAprMarketMock', abi.encode(uint256(annualInterestUnits))
    );
  }

  // ┌─ _newProposalHooks ─────
  function _newProposalHooks() internal returns (PeriodicProposalHooks target) {
    target = PeriodicProposalHooks(
      _deployCode('test/mocks/PeriodicProposalHooks.sol:PeriodicProposalHooks', abi.encode(address(this)))
    );
    hooks = target;
  }

  // ┌─ _createMarket ─────
  function _createMarket(
    PeriodicTermHooks target,
    address market,
    HooksConfig requestedConfig,
    bytes memory hooksData
  )
    internal
    returns (HooksConfig effectiveConfig)
  {
    DeployMarketInputs memory inputs;
    inputs.hooks = requestedConfig;
    effectiveConfig = target.onCreateMarket(address(this), market, inputs, hooksData);
  }

  // ┌─ _createMarket ─────
  function _createMarket(address market) internal returns (HooksConfig effectiveConfig) {
    return _createMarket(hooks, market, _requestedConfig(hooks, false, false, false), _hooksData());
  }

  // ┌─ _hooksData ─────
  function _hooksData() internal pure returns (bytes memory) {
    return abi.encode(FirstWithdrawalWindowStart, PeriodDuration, WithdrawalWindowDuration);
  }

  // ┌─ _hooksData ─────
  function _hooksData(uint96 minimumDeposit, bool transfersDisabled) internal pure returns (bytes memory) {
    return abi.encode(
      FirstWithdrawalWindowStart, PeriodDuration, WithdrawalWindowDuration, minimumDeposit, transfersDisabled
    );
  }

  // ┌─ _requestedConfig ─────
  function _requestedConfig(
    PeriodicTermHooks target,
    bool deposit,
    bool queueWithdrawal,
    bool transfer
  )
    internal
    pure
    returns (HooksConfig config)
  {
    config = EmptyHooksConfig.setHooksAddress(address(target));
    if (deposit) config = config.setFlag(Bit_Enabled_Deposit);
    if (queueWithdrawal) config = config.setFlag(Bit_Enabled_QueueWithdrawal);
    if (transfer) config = config.setFlag(Bit_Enabled_Transfer);
  }

  // ┌─ _addPullProvider ─────
  function _addPullProvider(PeriodicTermHooks target) internal {
    provider1.setIsPullProvider(true);
    target.addRoleProvider(address(provider1), type(uint32).max);
  }

  // ░░▒▒▓▓██ [ MARKET CREATION ] ──────────────────────────────────────────────

  // ┌─ test_metadata_IsCanonical ─────
  function test_metadata_IsCanonical() external view {
    assertEq(hooks.version(), 'PeriodicTermHooks', 'version');
    assertEq(hooks.templateVersion(), 2, 'template version');
    assertEq(hooks.MinimumPeriodDuration(), 1 days, 'minimum period');
    assertEq(hooks.MaximumPeriodDuration(), 365 days, 'maximum period');
    assertEq(hooks.MinimumWithdrawalWindowDuration(), 8 hours, 'minimum window');
    assertEq(hooks.MaximumInitialWithdrawalWindowDelay(), 365 days, 'maximum delay');
    assertEq(hooks.AprReductionProposalValidityPeriods(), 1, 'proposal periods');
    (uint16 pendingApr, uint32 pendingTimestamp) = hooks.pendingAprChanges(MarketA);
    assertEq(pendingApr, 0, 'initial pending APR');
    assertEq(pendingTimestamp, 0, 'initial pending timestamp');
  }

  // ┌─ test_onCreateMarket_RequiresPeriodicData ─────
  function test_onCreateMarket_RequiresPeriodicData() external {
    DeployMarketInputs memory inputs;
    vm.expectRevert(PeriodicTermPolicy.PeriodicWindowNotProvided.selector);
    hooks.onCreateMarket(address(this), MarketA, inputs, abi.encode(FirstWithdrawalWindowStart, PeriodDuration));
  }

  // ┌─ test_onCreateMarket_ValidatesScheduleBounds ─────
  function test_onCreateMarket_ValidatesScheduleBounds() external {
    DeployMarketInputs memory inputs;
    uint32 minimumPeriod = hooks.MinimumPeriodDuration();
    uint32 maximumPeriod = hooks.MaximumPeriodDuration();
    uint32 minimumWindow = hooks.MinimumWithdrawalWindowDuration();
    uint32 maximumDelay = hooks.MaximumInitialWithdrawalWindowDelay();

    hooks.onCreateMarket(
      address(this), MarketA, inputs, abi.encode(PeriodStart + maximumDelay, minimumPeriod, minimumWindow)
    );
    hooks.onCreateMarket(
      address(this), MarketB, inputs, abi.encode(PeriodStart - maximumPeriod, maximumPeriod, maximumPeriod - 1)
    );

    vm.expectRevert(PeriodicTermPolicy.InitialWithdrawalWindowTooFarInFuture.selector);
    hooks.onCreateMarket(
      address(this),
      MarketC,
      inputs,
      abi.encode(PeriodStart + maximumDelay + 1, PeriodDuration, WithdrawalWindowDuration)
    );
    vm.expectRevert(PeriodicTermPolicy.PeriodDurationOutOfBounds.selector);
    hooks.onCreateMarket(
      address(this), MarketC, inputs, abi.encode(FirstWithdrawalWindowStart, minimumPeriod - 1, minimumWindow)
    );
    vm.expectRevert(PeriodicTermPolicy.PeriodDurationOutOfBounds.selector);
    hooks.onCreateMarket(
      address(this), MarketC, inputs, abi.encode(FirstWithdrawalWindowStart, maximumPeriod + 1, minimumWindow)
    );
    vm.expectRevert(PeriodicTermPolicy.WithdrawalWindowDurationOutOfBounds.selector);
    hooks.onCreateMarket(
      address(this), MarketC, inputs, abi.encode(FirstWithdrawalWindowStart, PeriodDuration, minimumWindow - 1)
    );
    vm.expectRevert(PeriodicTermPolicy.WithdrawalWindowDurationOutOfBounds.selector);
    hooks.onCreateMarket(
      address(this), MarketC, inputs, abi.encode(FirstWithdrawalWindowStart, PeriodDuration, PeriodDuration)
    );
  }

  // ┌─ test_onCreateMarket_PreservesScheduleDecodeAndMinimumFailureOrder ─────
  function test_onCreateMarket_PreservesScheduleDecodeAndMinimumFailureOrder() external {
    DeployMarketInputs memory inputs;
    vm.expectRevert(PeriodicTermPolicy.PeriodicWindowNotProvided.selector);
    hooks.onCreateMarket(address(this), MarketA, inputs, new bytes(95));
    vm.expectRevert(PeriodicTermPolicy.PeriodDurationOutOfBounds.selector);
    hooks.onCreateMarket(
      address(this),
      MarketA,
      inputs,
      abi.encode(FirstWithdrawalWindowStart, uint256(0), WithdrawalWindowDuration, uint256(type(uint96).max) + 1)
    );
    vm.expectRevert(abi.encodePacked(PanicSelector, PanicArithmetic));
    hooks.onCreateMarket(
      address(this),
      MarketA,
      inputs,
      abi.encode(
        FirstWithdrawalWindowStart,
        uint256(type(uint32).max) + 1,
        WithdrawalWindowDuration,
        uint256(type(uint96).max) + 1
      )
    );
  }

  // ┌─ test_onCreateMarket_PreservesScheduleAndBatchReads ─────
  function test_onCreateMarket_PreservesScheduleAndBatchReads() external {
    _createMarket(hooks, MarketA, _requestedConfig(hooks, false, false, false), _hooksData(100, false));
    _createMarket(hooks, MarketB, _requestedConfig(hooks, false, false, false), _hooksData(200, true));

    HookedMarket memory config = hooks.getHookedMarket(MarketA);
    assertEq(config.firstWithdrawalWindowStart, FirstWithdrawalWindowStart, 'first window');
    assertEq(config.periodDuration, PeriodDuration, 'period duration');
    assertEq(config.withdrawalWindowDuration, WithdrawalWindowDuration, 'window duration');
    assertFalse(config.isClosed, 'initial closed state');

    address[] memory markets = new address[](3);
    markets[0] = MarketA;
    markets[1] = MarketB;
    markets[2] = MarketC;
    HookedMarket[] memory configs = hooks.getHookedMarkets(markets);
    assertEq(configs.length, 3, 'market count');
    assertEq(configs[0].minimumDeposit, 100, 'first minimum');
    assertEq(configs[1].minimumDeposit, 200, 'second minimum');
    assertTrue(configs[1].transfersDisabled, 'second transfers');
    HookedMarket memory empty;
    assertEq(abi.encode(configs[2]), abi.encode(empty), 'unknown batch configuration');
    assertEq(abi.encode(hooks.getHookedMarket(MarketC)), abi.encode(empty), 'unknown single configuration');
  }

  // ┌─ test_onCreateMarket_PreservesPastAndCurrentSchedules ─────
  function test_onCreateMarket_PreservesPastAndCurrentSchedules() external {
    vm.warp(FirstWithdrawalWindowStart + PeriodDuration * 3 - 1);
    _createMarket(MarketA);
    assertFalse(hooks.isWithdrawalWindowOpen(MarketA), 'before recurring window');
    vm.warp(FirstWithdrawalWindowStart + PeriodDuration * 3);
    assertTrue(hooks.isWithdrawalWindowOpen(MarketA), 'recurring window');

    vm.warp(FirstWithdrawalWindowStart + PeriodDuration * 4 + 1);
    _createMarket(MarketB);
    assertTrue(hooks.isWithdrawalWindowOpen(MarketB), 'deployed during recurring window');
  }

  // ░░▒▒▓▓██ [ ADMINISTRATOR HANDOFF ] ────────────────────────────────────────

  // ┌─ test_administratorTransfer_PreservesConfigurationAndMovesAuthority ─────
  function test_administratorTransfer_PreservesConfigurationAndMovesAuthority() external {
    _createMarket(hooks, MarketA, _requestedConfig(hooks, false, false, false), _hooksData(100, true));
    bytes32 configBefore = keccak256(abi.encode(hooks.getHookedMarket(MarketA)));
    registeredBorrowers[NewAdministrator] = true;
    hooks.requestAdministratorTransfer(NewAdministrator);
    vm.prank(NewAdministrator);
    hooks.acceptAdministratorTransfer();

    assertEq(hooks.administrator(), NewAdministrator, 'administrator');
    assertEq(callbackPreviousAdministrator, address(this), 'previous administrator');
    assertEq(callbackNewAdministrator, NewAdministrator, 'new administrator');
    assertEq(keccak256(abi.encode(hooks.getHookedMarket(MarketA))), configBefore, 'market config');
    vm.expectRevert(BaseAccessControls.CallerNotAdministrator.selector);
    hooks.setMinimumDeposit(MarketA, 200);
    vm.prank(NewAdministrator);
    hooks.setMinimumDeposit(MarketA, 200);
    assertEq(hooks.getHookedMarket(MarketA).minimumDeposit, 200, 'updated minimum');
  }

  // ┌─ archController ─────
  function archController() external view returns (address) {
    return address(this);
  }

  // ┌─ isRegisteredBorrower ─────
  function isRegisteredBorrower(address account) external view returns (bool) {
    return registeredBorrowers[account];
  }

  // ┌─ onHooksAdministratorTransferred ─────
  function onHooksAdministratorTransferred(address previousAdministrator, address newAdministrator) external {
    assertEq(msg.sender, address(hooks), 'callback caller');
    callbackPreviousAdministrator = previousAdministrator;
    callbackNewAdministrator = newAdministrator;
  }

  // ░░▒▒▓▓██ [ WITHDRAWAL WINDOWS ] ───────────────────────────────────────────

  // ┌─ test_withdrawalWindow_TracksEveryBoundaryAndRecurringPeriod ─────
  function test_withdrawalWindow_TracksEveryBoundaryAndRecurringPeriod(
    uint256 periodIndex,
    uint256 offsetInPeriod
  )
    external
  {
    periodIndex = bound(periodIndex, 0, 900);
    offsetInPeriod = bound(offsetInPeriod, 0, PeriodDuration - 1);
    _createMarket(MarketA);

    vm.warp(FirstWithdrawalWindowStart - 1);
    assertFalse(hooks.isWithdrawalWindowOpen(MarketA), 'before first window');
    vm.warp(FirstWithdrawalWindowStart);
    assertTrue(hooks.isWithdrawalWindowOpen(MarketA), 'window start');
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration - 1);
    assertTrue(hooks.isWithdrawalWindowOpen(MarketA), 'last open second');
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration);
    assertFalse(hooks.isWithdrawalWindowOpen(MarketA), 'window end');

    uint256 timestamp = FirstWithdrawalWindowStart + periodIndex * PeriodDuration + offsetInPeriod;
    vm.warp(timestamp);
    assertEq(hooks.isWithdrawalWindowOpen(MarketA), _expectedWindowOpen(timestamp), 'window oracle');

    vm.expectRevert(BaseHooks.NotHookedMarket.selector);
    hooks.isWithdrawalWindowOpen(MarketB);
  }

  // ┌─ _expectedWindowOpen ─────
  function _expectedWindowOpen(uint256 timestamp) internal pure returns (bool) {
    if (timestamp < FirstWithdrawalWindowStart) return false;
    return (timestamp - FirstWithdrawalWindowStart) % PeriodDuration < WithdrawalWindowDuration;
  }

  // ┌─ _expectedNextWindowStart ─────
  function _expectedNextWindowStart(uint256 timestamp) internal pure returns (uint256) {
    if (timestamp < FirstWithdrawalWindowStart) return FirstWithdrawalWindowStart;
    uint256 periodsElapsed = (timestamp - FirstWithdrawalWindowStart) / PeriodDuration;
    return FirstWithdrawalWindowStart + ((periodsElapsed + 1) * PeriodDuration);
  }

  // ┌─ test_onQueueWithdrawal_EnforcesWindowClosedStateAndRequestedAccess ─────
  function test_onQueueWithdrawal_EnforcesWindowClosedStateAndRequestedAccess(
    uint256 periodIndex,
    uint256 offsetInPeriod,
    bool stateIsClosed
  )
    external
  {
    periodIndex = bound(periodIndex, 0, 900);
    offsetInPeriod = bound(offsetInPeriod, 0, PeriodDuration - 1);
    _createMarket(MarketA);
    MarketState memory state;
    state.isClosed = stateIsClosed;
    uint256 timestamp = FirstWithdrawalWindowStart + periodIndex * PeriodDuration + offsetInPeriod;
    vm.warp(timestamp);

    bool shouldAllow = stateIsClosed || _expectedWindowOpen(timestamp);
    vm.prank(MarketA);
    if (!shouldAllow) vm.expectRevert(PeriodicTermPolicy.WithdrawOutsideWindow.selector);
    hooks.onQueueWithdrawal(Lender, 0, 1, state, '');
  }

  // ┌─ test_onQueueWithdrawal_ChecksWindowBeforeAccessAndRetainsAccessAfterClosure ─────
  function test_onQueueWithdrawal_ChecksWindowBeforeAccessAndRetainsAccessAfterClosure() external {
    _createMarket(hooks, MarketA, _requestedConfig(hooks, true, true, true), _hooksData());
    _addPullProvider(hooks);
    vm.prank(address(provider1));
    hooks.grantRole(Lender, uint32(vm.getBlockTimestamp()));
    MarketState memory state;
    vm.prank(MarketA);
    hooks.onDeposit(Lender, 1, state, '');
    hooks.blockFromDeposits(Lender);

    vm.prank(MarketA);
    vm.expectRevert(PeriodicTermPolicy.WithdrawOutsideWindow.selector);
    hooks.onQueueWithdrawal(Lender, 0, 1, state, '');
    vm.prank(MarketA);
    vm.expectRevert(PeriodicTermPolicy.WithdrawOutsideWindow.selector);
    hooks.onQueueWithdrawal(SecondLender, 0, 1, state, '');
    state.isClosed = true;
    vm.prank(MarketA);
    hooks.onQueueWithdrawal(Lender, 0, 1, state, '');
    vm.prank(MarketA);
    vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    hooks.onQueueWithdrawal(SecondLender, 0, 1, state, '');

    state.isClosed = false;
    vm.warp(FirstWithdrawalWindowStart);
    vm.prank(MarketA);
    hooks.onQueueWithdrawal(Lender, 0, 1, state, '');
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration);
    vm.prank(MarketA);
    vm.expectRevert(PeriodicTermPolicy.WithdrawOutsideWindow.selector);
    hooks.onQueueWithdrawal(Lender, 0, 1, state, '');
    vm.prank(MarketA);
    hooks.onCloseMarket(state, '');
    vm.prank(MarketA);
    hooks.onQueueWithdrawal(Lender, 0, 1, state, '');
    vm.prank(MarketA);
    vm.expectRevert(BaseAccessControls.NotApprovedLender.selector);
    hooks.onQueueWithdrawal(SecondLender, 0, 1, state, '');
  }

  // ░░▒▒▓▓██ [ APR PROPOSALS ] ────────────────────────────────────────────────

  // ┌─ test_proposeAnnualInterestUnits_AuthenticatesAndRejectsInvalidReductions ─────
  function test_proposeAnnualInterestUnits_AuthenticatesAndRejectsInvalidReductions() external {
    address market = _newAprMarket(5_000);
    _createMarket(market);

    vm.prank(address(0xBAD));
    vm.expectRevert(BaseAccessControls.CallerNotAdministrator.selector);
    hooks.proposeAnnualInterestUnits(market, 4_500);

    address unknownMarket = _newAprMarket(5_000);
    vm.expectRevert(BaseHooks.NotHookedMarket.selector);
    hooks.proposeAnnualInterestUnits(unknownMarket, 4_500);

    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalNotReduction.selector);
    hooks.proposeAnnualInterestUnits(market, 5_000);
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalNotReduction.selector);
    hooks.proposeAnnualInterestUnits(market, 5_005);

    address highAprMarket = _newAprMarket(type(uint16).max);
    _createMarket(highAprMarket);
    vm.expectRevert(bytes4(keccak256('AnnualInterestUnitsOutOfBounds()')));
    hooks.proposeAnnualInterestUnits(highAprMarket, 50_005);

    vm.warp(FirstWithdrawalWindowStart);
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalDuringWithdrawalWindow.selector);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration - 1);
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalDuringWithdrawalWindow.selector);
    hooks.proposeAnnualInterestUnits(market, 4_500);

    vm.expectRevert(BaseHooks.NotHookedMarket.selector);
    hooks.getPendingAprChange(MarketA);
  }

  // ┌─ test_proposeAnnualInterestUnits_EnforcesStrictReduction ─────
  function test_proposeAnnualInterestUnits_EnforcesStrictReduction(
    uint16 currentAnnualInterestUnits,
    uint16 proposedAnnualInterestUnits
  )
    external
  {
    currentAnnualInterestUnits = uint16(bound(currentAnnualInterestUnits, 0, 50_000));
    proposedAnnualInterestUnits = uint16(bound(proposedAnnualInterestUnits, 0, 50_000));
    address market = _newAprMarket(currentAnnualInterestUnits);
    _createMarket(market);

    if (proposedAnnualInterestUnits < currentAnnualInterestUnits) {
      hooks.proposeAnnualInterestUnits(market, proposedAnnualInterestUnits);
      _assertPendingAprChange(
        market,
        proposedAnnualInterestUnits,
        PeriodStart,
        FirstWithdrawalWindowStart,
        FirstWithdrawalWindowStart + WithdrawalWindowDuration
      );
    } else {
      vm.expectRevert(PeriodicTermPolicy.AprReductionProposalNotReduction.selector);
      hooks.proposeAnnualInterestUnits(market, proposedAnnualInterestUnits);
    }
  }

  // ┌─ test_proposalTiming_UsesNextScheduledWindowAndOverwriteEvents ─────
  function test_proposalTiming_UsesNextScheduledWindowAndOverwriteEvents(
    uint256 periodIndex,
    uint256 offsetAfterWindow
  )
    external
  {
    periodIndex = bound(periodIndex, 0, 900);
    offsetAfterWindow = bound(offsetAfterWindow, WithdrawalWindowDuration, PeriodDuration - 1);
    address market = _newAprMarket(5_000);
    _createMarket(market);

    vm.recordLogs();
    hooks.proposeAnnualInterestUnits(market, 4_500);
    _assertNoCancelledEventRecorded();
    _assertPendingAprChange(
      market, 4_500, PeriodStart, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );
    (uint16 getterApr, uint32 getterTimestamp) = hooks.pendingAprChanges(market);
    assertEq(getterApr, 4_500, 'mapping getter APR');
    assertEq(getterTimestamp, PeriodStart, 'mapping getter timestamp');

    uint256 proposalTimestamp = FirstWithdrawalWindowStart + periodIndex * PeriodDuration + offsetAfterWindow;
    uint256 responseWindowStart = _expectedNextWindowStart(proposalTimestamp);
    uint256 responseWindowEnd = responseWindowStart + WithdrawalWindowDuration;
    vm.warp(proposalTimestamp);
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionProposalCancelled(market);
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionProposed(
      market,
      4_000,
      uint32(proposalTimestamp),
      uint32(responseWindowStart),
      uint32(responseWindowEnd)
    );
    hooks.proposeAnnualInterestUnits(market, 4_000);
    _assertPendingAprChange(
      market, 4_000, uint32(proposalTimestamp), uint32(responseWindowStart), uint32(responseWindowEnd)
    );
  }

  // ┌─ test_proposalExtension_AcceptsCreationAndReplacement ─────
  function test_proposalExtension_AcceptsCreationAndReplacement() external {
    PeriodicProposalHooks target = _newProposalHooks();
    address market = _newAprMarket(5_000);
    _createMarket(market);
    target.setValidationBounds(4_500, 10_000);
    target.setProposalWindow(market, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration);

    vm.recordLogs();
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionProposed(
      market,
      4_500,
      PeriodStart,
      FirstWithdrawalWindowStart,
      FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );
    hooks.proposeAnnualInterestUnits(market, 4_500);
    _assertNoCancelledEventRecorded();
    _assertPendingAprChange(
      market, 4_500, PeriodStart, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );

    uint32 replacementTime = FirstWithdrawalWindowStart + WithdrawalWindowDuration;
    uint32 responseStart = FirstWithdrawalWindowStart + PeriodDuration;
    uint32 responseEnd = responseStart + WithdrawalWindowDuration;
    vm.warp(replacementTime);
    target.setValidationBounds(4_000, 10_000);
    target.setProposalWindow(market, responseStart, responseEnd);
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionProposalCancelled(market);
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionProposed(
      market,
      4_000,
      replacementTime,
      responseStart,
      responseEnd
    );
    hooks.proposeAnnualInterestUnits(market, 4_000);
    _assertPendingAprChange(market, 4_000, replacementTime, responseStart, responseEnd);
  }

  // ┌─ test_proposalExtension_RejectsCreationBelowAprFloor ─────
  function test_proposalExtension_RejectsCreationBelowAprFloor() external {
    PeriodicProposalHooks target = _newProposalHooks();
    address market = _newAprMarket(5_000);
    _createMarket(market);
    target.setValidationBounds(4_500, 10_000);
    target.setProposalWindow(market, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration);

    vm.recordLogs();
    vm.expectRevert(abi.encodeWithSelector(AprValidationPolicy.AprBelowFloor.selector, 4_495));
    hooks.proposeAnnualInterestUnits(market, 4_495);
    assertEq(vm.getRecordedLogs().length, 0, 'no proposal effects before validation');
    _assertNoPendingAprChange(market);
  }

  // ┌─ test_proposalExtension_RejectsReplacementAndKeepsPriorWindow ─────
  function test_proposalExtension_RejectsReplacementAndKeepsPriorWindow() external {
    PeriodicProposalHooks target = _newProposalHooks();
    address market = _newAprMarket(5_000);
    _createMarket(market);
    target.setValidationBounds(4_500, 10_000);
    target.setProposalWindow(market, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration);
    hooks.proposeAnnualInterestUnits(market, 4_500);

    // the replacement would move the response window forward. rejection must keep the old bounds.
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration);
    uint32 responseStart = FirstWithdrawalWindowStart + PeriodDuration;
    uint32 responseEnd = responseStart + WithdrawalWindowDuration;
    target.setProposalWindow(market, responseStart, responseEnd);
    vm.recordLogs();
    vm.expectRevert(abi.encodeWithSelector(AprValidationPolicy.AprBelowFloor.selector, 4_495));
    hooks.proposeAnnualInterestUnits(market, 4_495);
    assertEq(vm.getRecordedLogs().length, 0, 'no cancellation or replacement events');
    _assertPendingAprChange(
      market, 4_500, PeriodStart, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );
    (uint16 getterApr, uint32 getterTimestamp) = hooks.pendingAprChanges(market);
    assertEq(getterApr, 4_500, 'legacy getter retains APR');
    assertEq(getterTimestamp, PeriodStart, 'legacy getter retains timestamp');
  }

  // ┌─ test_proposalExtension_ChecksExactResponseWindow ─────
  function test_proposalExtension_ChecksExactResponseWindow(uint256 periodIndex, uint256 offsetAfterWindow) external {
    periodIndex = bound(periodIndex, 0, 900);
    offsetAfterWindow = bound(offsetAfterWindow, WithdrawalWindowDuration, PeriodDuration - 1);
    PeriodicProposalHooks target = _newProposalHooks();
    address market = _newAprMarket(5_000);
    _createMarket(market);
    target.setValidationBounds(4_500, 10_000);
    uint256 proposalTimestamp = FirstWithdrawalWindowStart + periodIndex * PeriodDuration + offsetAfterWindow;
    vm.warp(proposalTimestamp);
    uint32 responseStart = uint32(_expectedNextWindowStart(proposalTimestamp));
    uint32 responseEnd = responseStart + WithdrawalWindowDuration;
    bytes memory windowError = abi.encodeWithSelector(
      PeriodicProposalHooks.InvalidProposalWindow.selector, market, responseStart, responseEnd
    );

    target.setProposalWindow(market, responseStart + 1, responseEnd);
    vm.expectRevert(windowError);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    _assertNoPendingAprChange(market);

    target.setProposalWindow(market, responseStart, responseEnd - 1);
    vm.expectRevert(windowError);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    _assertNoPendingAprChange(market);

    target.setProposalWindow(market, responseStart, responseEnd);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    _assertPendingAprChange(market, 4_500, uint32(proposalTimestamp), responseStart, responseEnd);
  }

  // ┌─ test_proposalExtension_PreservesNativeGuardPriority ─────
  function test_proposalExtension_PreservesNativeGuardPriority() external {
    PeriodicProposalHooks target = _newProposalHooks();
    address market = _newAprMarket(5_000);
    _createMarket(market);
    // every call below would fail the feature's APR floor if it reached `_checkPeriodicProposal`.
    target.setValidationBounds(type(uint16).max, 10_000);

    vm.prank(address(0xBAD));
    vm.expectRevert(BaseAccessControls.CallerNotAdministrator.selector);
    hooks.proposeAnnualInterestUnits(market, 4_500);

    vm.expectRevert(BaseHooks.NotHookedMarket.selector);
    hooks.proposeAnnualInterestUnits(MarketA, 4_500);

    vm.expectRevert(bytes4(keccak256('AnnualInterestUnitsOutOfBounds()')));
    hooks.proposeAnnualInterestUnits(market, 50_005);
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalNotReduction.selector);
    hooks.proposeAnnualInterestUnits(market, 5_000);

    vm.warp(FirstWithdrawalWindowStart);
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalDuringWithdrawalWindow.selector);
    hooks.proposeAnnualInterestUnits(market, 4_500);

    MarketState memory state;
    vm.prank(market);
    hooks.onCloseMarket(state, '');
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalOnClosedMarket.selector);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    _assertNoPendingAprChange(market);
  }

  // ┌─ test_proposalExtension_PreservesResponseWindowWidthChecks ─────
  function test_proposalExtension_PreservesResponseWindowWidthChecks() external {
    PeriodicProposalHooks target = _newProposalHooks();
    target.setValidationBounds(4_500, 10_000);
    address endOverflowMarket = _newAprMarket(5_000);
    address startOverflowMarket = _newAprMarket(5_000);
    uint32 maxTimestamp = type(uint32).max;
    uint32 period = hooks.MinimumPeriodDuration();
    uint32 window = hooks.MinimumWithdrawalWindowDuration();
    vm.warp(maxTimestamp - period);
    _createMarket(
      hooks,
      endOverflowMarket,
      _requestedConfig(hooks, false, false, false),
      abi.encode(maxTimestamp - window + 1, period, window)
    );
    _createMarket(
      hooks,
      startOverflowMarket,
      _requestedConfig(hooks, false, false, false),
      abi.encode(maxTimestamp - period + 1, period, window)
    );

    // responseWindowEnd overflows before the feature can reject the proposed APR of 800.
    vm.expectRevert(abi.encodeWithSelector(PanicSelector, PanicArithmetic));
    hooks.proposeAnnualInterestUnits(endOverflowMarket, 4_000);
    _assertNoPendingAprChange(endOverflowMarket);

    // responseWindowStart no longer fits in uint32, though proposalTimestamp still does.
    vm.warp(maxTimestamp - 1);
    vm.expectRevert(abi.encodeWithSelector(PanicSelector, PanicArithmetic));
    hooks.proposeAnnualInterestUnits(startOverflowMarket, 4_000);
    _assertNoPendingAprChange(startOverflowMarket);

    // the next window opens at maxTimestamp + 1. once it closes, proposalTimestamp itself is too large.
    vm.warp(uint256(maxTimestamp) + 1 + window);
    vm.expectRevert(abi.encodeWithSelector(PanicSelector, PanicArithmetic));
    hooks.proposeAnnualInterestUnits(startOverflowMarket, 4_000);
    _assertNoPendingAprChange(startOverflowMarket);
  }

  // ┌─ _assertPendingAprChange ─────
  function _assertPendingAprChange(
    address market,
    uint16 annualInterestUnits,
    uint32 proposalTimestamp,
    uint32 responseWindowStart,
    uint32 responseWindowEnd
  )
    internal
    view
  {
    (PendingAprChange memory pending, uint32 actualResponseWindowStart, uint32 actualResponseWindowEnd) =
      hooks.getPendingAprChange(market);
    assertEq(pending.annualInterestUnits, annualInterestUnits, 'pending APR');
    assertEq(pending.proposalTimestamp, proposalTimestamp, 'proposal timestamp');
    assertEq(actualResponseWindowStart, responseWindowStart, 'response window start');
    assertEq(actualResponseWindowEnd, responseWindowEnd, 'response window end');
  }

  // ┌─ _assertNoPendingAprChange ─────
  function _assertNoPendingAprChange(address market) internal view {
    _assertPendingAprChange(market, 0, 0, 0, 0);
    (uint16 annualInterestUnits, uint32 proposalTimestamp) = hooks.pendingAprChanges(market);
    assertEq(annualInterestUnits, 0, 'getter APR');
    assertEq(proposalTimestamp, 0, 'getter timestamp');
  }

  // ░░▒▒▓▓██ [ APR REDUCTION EXECUTION ] ──────────────────────────────────────

  // ┌─ test_aprReduction_EnforcesExecutionStateMachine ─────
  function test_aprReduction_EnforcesExecutionStateMachine() external {
    _assertReductionWithoutProposalReverts();
    _assertMismatchedReductionReverts();
    _assertEarlyReductionReverts();
    _assertUnpaidWithdrawalReductionReverts();
    _assertExpiredReductionReverts();
    _assertReductionAtLastValidSecondExecutes();
  }

  // ┌─ test_executePendingAnnualInterestBipsReduction_UsesTheSameGates ─────
  function test_executePendingAnnualInterestBipsReduction_UsesTheSameGates() external {
    vm.warp(PeriodStart);
    address market = _newAprMarket(5_000);
    _createMarket(market);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    MarketState memory state;
    state.annualInterestUnits = 5_000;

    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration - 1);
    vm.prank(market);
    vm.expectRevert(PeriodicTermPolicy.AprChangeNotReady.selector);
    hooks.executePendingAnnualInterestBipsReduction(state);

    state.annualInterestUnits = 4_500;
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration);
    vm.prank(market);
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalNotReduction.selector);
    hooks.executePendingAnnualInterestBipsReduction(state);

    state.annualInterestUnits = 5_000;
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionExecuted(market, 4_500);
    vm.prank(market);
    uint16 annualInterestUnits = hooks.executePendingAnnualInterestBipsReduction(state);
    assertEq(annualInterestUnits, 4_500, 'executed APR');
    _assertNoPendingAprChange(market);

    vm.prank(market);
    vm.expectRevert(PeriodicTermPolicy.NoPendingAprChange.selector);
    hooks.executePendingAnnualInterestBipsReduction(state);
    vm.expectRevert(BaseHooks.NotHookedMarket.selector);
    hooks.executePendingAnnualInterestBipsReduction(state);
  }

  // ┌─ _assertReductionWithoutProposalReverts ─────
  function _assertReductionWithoutProposalReverts() internal {
    vm.warp(PeriodStart);
    _createMarket(MarketA);
    MarketState memory state;
    state.annualInterestUnits = 5_000;
    vm.prank(MarketA);
    vm.expectRevert(PeriodicTermPolicy.NoPendingAprChange.selector);
    hooks.onSetAnnualInterestAndReserveRatioBips(4_500, 0, state, '');
  }

  // ┌─ _assertMismatchedReductionReverts ─────
  function _assertMismatchedReductionReverts() internal {
    vm.warp(PeriodStart);
    address market = _newAprMarket(5_000);
    _createMarket(market);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    MarketState memory state;
    state.annualInterestUnits = 5_000;
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration);
    vm.prank(market);
    vm.expectRevert(PeriodicTermPolicy.AprChangeDoesNotMatchProposal.selector);
    hooks.onSetAnnualInterestAndReserveRatioBips(4_495, 0, state, '');
    _assertPendingAprChange(
      market, 4_500, PeriodStart, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );
  }

  // ┌─ _assertEarlyReductionReverts ─────
  function _assertEarlyReductionReverts() internal {
    vm.warp(PeriodStart);
    address market = _newAprMarket(5_000);
    _createMarket(market);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    MarketState memory state;
    state.annualInterestUnits = 5_000;
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration - 1);
    vm.prank(market);
    vm.expectRevert(PeriodicTermPolicy.AprChangeNotReady.selector);
    hooks.onSetAnnualInterestAndReserveRatioBips(4_500, 0, state, '');
    _assertPendingAprChange(
      market, 4_500, PeriodStart, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );
  }

  // ┌─ _assertUnpaidWithdrawalReductionReverts ─────
  function _assertUnpaidWithdrawalReductionReverts() internal {
    vm.warp(PeriodStart);
    address market = _newAprMarket(5_000);
    _createMarket(market);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    MarketState memory state;
    state.annualInterestUnits = 5_000;
    state.scaledPendingWithdrawals = 1;
    vm.warp(FirstWithdrawalWindowStart + WithdrawalWindowDuration);
    vm.prank(market);
    vm.expectRevert(PeriodicTermPolicy.UnpaidWithdrawalsExist.selector);
    hooks.onSetAnnualInterestAndReserveRatioBips(4_500, 0, state, '');
    _assertPendingAprChange(
      market, 4_500, PeriodStart, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );
  }

  // ┌─ _assertExpiredReductionReverts ─────
  function _assertExpiredReductionReverts() internal {
    vm.warp(PeriodStart);
    address market = _newAprMarket(5_000);
    _createMarket(market);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    MarketState memory state;
    state.annualInterestUnits = 5_000;
    uint256 expiry = FirstWithdrawalWindowStart + uint256(PeriodDuration) * hooks.AprReductionProposalValidityPeriods();
    vm.warp(expiry);
    vm.prank(market);
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalExpired.selector);
    hooks.onSetAnnualInterestAndReserveRatioBips(4_500, 0, state, '');
    _assertPendingAprChange(
      market, 4_500, PeriodStart, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );
  }

  // ┌─ _assertReductionAtLastValidSecondExecutes ─────
  function _assertReductionAtLastValidSecondExecutes() internal {
    vm.warp(PeriodStart);
    address market = _newAprMarket(5_000);
    _createMarket(market);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    MarketState memory state;
    state.annualInterestUnits = 5_000;
    state.reserveRatioBips = 1_000;
    uint256 expiry = FirstWithdrawalWindowStart + uint256(PeriodDuration) * hooks.AprReductionProposalValidityPeriods();
    vm.warp(expiry - 1);
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionExecuted(market, 4_500);
    vm.prank(market);
    (uint16 annualInterestUnits, uint16 reserveRatioBips) =
      hooks.onSetAnnualInterestAndReserveRatioBips(4_500, 0, state, '');
    assertEq(annualInterestUnits, 4_500, 'executed APR');
    assertEq(reserveRatioBips, 1_000, 'preserved reserve ratio');
    _assertNoPendingAprChange(market);
    (uint16 originalApr, uint16 originalReserve, uint32 temporaryExpiry) = hooks.temporaryExcessReserveRatio(market);
    assertEq(originalApr, 0, 'temporary original APR');
    assertEq(originalReserve, 0, 'temporary original reserve');
    assertEq(temporaryExpiry, 0, 'temporary expiry');
  }

  // ░░▒▒▓▓██ [ APR CANCELLATION AND CLOSURE ] ─────────────────────────────────

  // ┌─ test_onSetAnnualInterestUnits_IncreasesAndEqualityDelegateAndCancelPrecisely ─────
  function test_onSetAnnualInterestUnits_IncreasesAndEqualityDelegateAndCancelPrecisely() external {
    address market = _newAprMarket(5_000);
    _createMarket(market);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    MarketState memory state;
    state.annualInterestUnits = 5_000;
    state.reserveRatioBips = 1_000;

    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionProposalCancelled(market);
    vm.prank(market);
    (uint16 annualInterestUnits, uint16 reserveRatioBips) =
      hooks.onSetAnnualInterestAndReserveRatioBips(5_005, 500, state, '');
    assertEq(annualInterestUnits, 5_005, 'increased APR');
    assertEq(reserveRatioBips, 1_000, 'increased reserve ratio');
    _assertNoPendingAprChange(market);

    vm.recordLogs();
    vm.prank(market);
    (annualInterestUnits, reserveRatioBips) = hooks.onSetAnnualInterestAndReserveRatioBips(5_005, 500, state, '');
    _assertNoCancelledEventRecorded();
    assertEq(annualInterestUnits, 5_005, 'second increased APR');
    assertEq(reserveRatioBips, 1_000, 'second reserve ratio');

    hooks.proposeAnnualInterestUnits(market, 4_500);
    vm.prank(market);
    (annualInterestUnits, reserveRatioBips) = hooks.onSetAnnualInterestAndReserveRatioBips(5_000, 500, state, '');
    assertEq(annualInterestUnits, 5_000, 'unchanged APR');
    assertEq(reserveRatioBips, 1_000, 'unchanged reserve ratio');
    _assertPendingAprChange(
      market, 4_500, PeriodStart, FirstWithdrawalWindowStart, FirstWithdrawalWindowStart + WithdrawalWindowDuration
    );

    vm.expectRevert(BaseHooks.NotHookedMarket.selector);
    hooks.onSetAnnualInterestAndReserveRatioBips(4_995, 0, state, '');
  }

  // ┌─ _assertNoCancelledEventRecorded ─────
  function _assertNoCancelledEventRecorded() internal {
    Vm.Log[] memory logs = vm.getRecordedLogs();
    for (uint256 i; i < logs.length; i++) {
      assertTrue(logs[i].topics[0] != ProposalCancelledTopic, 'unexpected cancellation event');
    }
  }

  // ┌─ test_onCloseMarket_OpensWithdrawalsAndHandlesProposalLifecycle ─────
  function test_onCloseMarket_OpensWithdrawalsAndHandlesProposalLifecycle() external {
    address market = _newAprMarket(5_000);
    _createMarket(market);
    hooks.proposeAnnualInterestUnits(market, 4_500);
    assertFalse(hooks.isWithdrawalWindowOpen(market), 'window before close');

    MarketState memory state;
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.AnnualInterestUnitsReductionProposalCancelled(market);
    vm.expectEmit(address(hooks));
    emit PeriodicTermPolicy.PeriodicTermClosed(market);
    vm.prank(market);
    hooks.onCloseMarket(state, '');
    assertTrue(hooks.getHookedMarket(market).isClosed, 'hook state closed');
    assertTrue(hooks.isWithdrawalWindowOpen(market), 'withdrawals open');
    _assertNoPendingAprChange(market);

    vm.prank(market);
    hooks.onQueueWithdrawal(Lender, 0, 1, state, '');
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalOnClosedMarket.selector);
    hooks.proposeAnnualInterestUnits(market, 4_000);

    _createMarket(MarketA);
    vm.recordLogs();
    vm.prank(MarketA);
    hooks.onCloseMarket(state, '');
    _assertNoCancelledEventRecorded();

    vm.expectRevert(BaseHooks.NotHookedMarket.selector);
    hooks.onCloseMarket(state, '');
  }
}
