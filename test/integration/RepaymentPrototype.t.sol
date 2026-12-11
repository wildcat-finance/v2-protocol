// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // RepaymentPrototype.t
//  \ ^ /   Repayment timeline, cure, closure, and real deployment regressions.
//    V
//
//  FIXTURE
//  setUp()
//  _cell(...)
//  _fundAndDraw(...)
//
//  PRODUCTION DEPLOYMENT
//  test_ProductionArtifactsFitActualCodeStorageAndRuntimeLimits()
//  test_AllSixFactoryCombinationsAcceptDisabledAndZeroPeriodTerms()
//
//  PARAMETER FREEZE
//  test_ParameterFreezeStartsAtRepaymentAcrossProductionMatrix()
//  test_ParametersRemainMutableWithoutRepaymentAcrossProductionMatrix()
//  test_ManualClosureFreezesHookParameters()
//  _parameterFreezeMatrix(...)
//  _checkParameterChanges(...)
//  _hookParametersHash(...)
//
//  REPAYMENT TIMELINE
//  test_AllFourAccrualIntervalsPreserveViewsAndEventChronology()
//  test_ZeroPeriodCureAfterEarlierUpdateInSameBlock()
//  _sameBlockCure(...)
//  test_OneSecondLateRepaymentClosesButRecordsMissedDeadline()
//  _lateCure(...)
//  testFuzz_InclusiveDeadline(...)
//  test_LateDonationCannotRewriteDeadlineOrEmitRepayment()
//  test_ProjectedClosureRejectsPositiveRepaymentsBeforeTransfer()
//  test_BatchRepaymentCanOverfundAnOpenMarketAtTheRepaymentDate()
//
//  PENALTY AND OBSERVED CURE
//  test_NoDatePenaltyCutoffAllowsLaterSameBlockCure()
//  test_NoDateDefaultOnlyRecordsMarkerAndKeepsEconomics()
//  test_ObservedCureRetainsDefaultProgressAndPenaltyEconomics()
//
//  WITHDRAWALS AND CLOSURE
//  test_RepaymentOpensPeriodicQueueButKeepsBatchExpiry()
//  test_AutomaticClosureAttributesRateUpdateToCaller()
//  test_AutomaticClosureLeavesFullyBackedFifoForBoundedProcessing()
//  test_PeriodicViewsObserveAutomaticClosureAndRetireProposal()
//  test_AutomaticClosureWithdrawalViewMatchesExecutionBeforeOriginalExpiry()
// ═════

import { ProductionMatrixFixture } from '../shared/ProductionMatrixFixture.sol';
import { MarketState } from 'src/libraries/MarketState.sol';
import { MathUtils, RAY } from 'src/libraries/MathUtils.sol';
import { LibStoredInitCode } from 'src/libraries/LibStoredInitCode.sol';
import { LibSplitInitCode } from 'src/libraries/LibSplitInitCode.sol';
import { Vm } from 'forge-std/Vm.sol';
import { IMarketEventsAndErrors } from 'src/interfaces/IMarketEventsAndErrors.sol';
import { IWildcatMarketRevolving } from 'src/interfaces/IWildcatMarketRevolving.sol';
import { BaseHooks } from 'src/access/BaseHooks.sol';
import { OpenTermHooks } from 'src/access/OpenTermHooks.sol';
import { FixedTermHooks } from 'src/access/FixedTermHooks.sol';
import { PeriodicTermHooks } from 'src/access/PeriodicTermHooks.sol';
import { PeriodicTermPolicy } from 'src/access/PeriodicTermPolicy.sol';
import { PendingAprChange } from 'src/access/types/PeriodicTermHookTypes.sol';
import { EmptyHooksConfig } from 'src/types/HooksConfig.sol';

// ┌─ RepaymentPrototypeTest ───────────────────────────────────────────────────
/// @dev R2-02 prototype evidence. uses the actual stored-initcode path and both factories.
contract RepaymentPrototypeTest is ProductionMatrixFixture {
  ProductionStack internal stack;

  // ░░▒▒▓▓██ [ FIXTURE ] ──────────────────────────────────────────────────────

  // ┌─ setUp ─────
  function setUp() public {
    vm.warp(1_800_000_000);
    stack = _deployProductionStack();
  }

  // ┌─ _cell ─────
  function _cell(MatrixMarketKind model, uint32 date, uint32 period) private returns (MatrixCell memory cell) {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, model);
    options.annualInterestUnits = 0;
    options.commitmentFeeUnits = 0;
    options.repaymentDate = date;
    options.repaymentPeriod = period;
    cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, uint96(1 + uint256(model)));
    _authorize(stack, cell, MatrixAlice);
    _authorize(stack, cell, MatrixBob);
    _approveBorrower(stack, cell, 1_000_000e18);
  }

  // ┌─ _fundAndDraw ─────
  function _fundAndDraw(MatrixCell memory cell) private {
    _deposit(stack, cell, MatrixAlice, 1_000e18);
    _borrow(cell, 800e18);
  }

  // ░░▒▒▓▓██ [ PRODUCTION DEPLOYMENT ] ────────────────────────────────────────

  // ┌─ test_ProductionArtifactsFitActualCodeStorageAndRuntimeLimits ─────
  function test_ProductionArtifactsFitActualCodeStorageAndRuntimeLimits() public {
    string[2] memory artifacts =
      ['src/market/WildcatMarket.sol:WildcatMarket', 'src/market/WildcatMarketRevolving.sol:WildcatMarketRevolving'];
    for (uint256 i; i < artifacts.length; i++) {
      bytes memory creation = vm.getCode(artifacts[i]);
      uint64 nonce = vm.getNonce(address(this));
      (address stored, uint256 initCodeHash) = _storeInitCode(artifacts[i]);
      assertEq(vm.getNonce(address(this)), nonce + (creation.length <= 24_575 ? 1 : 2), 'selected storage count');
      assertEq(initCodeHash, uint256(keccak256(creation)), 'original creation hash');
      assertTrue(creation.length <= 49_152, 'creation payload limit');
      assertTrue(stored.code.length <= 24_576, 'stored image must fit EIP-170');
      assertEq(
        stored.code,
        creation.length + 1 <= 24_576
          ? abi.encodePacked(hex'00', creation)
          : LibSplitInitCode.getPrimaryRuntime(creation, LibSplitInitCode.getSecondaryAddress(stored)),
        'actual stored image'
      );
      assertEq(LibStoredInitCode.getInitCode(stored), creation, 'decoded creation code');
      assertTrue(vm.getDeployedCode(artifacts[i]).length <= 24_576, 'runtime must fit EIP-170');
    }
  }

  // ┌─ test_AllSixFactoryCombinationsAcceptDisabledAndZeroPeriodTerms ─────
  function test_AllSixFactoryCombinationsAcceptDisabledAndZeroPeriodTerms() public {
    for (uint256 model; model < 2; model++) {
      for (uint256 policy; policy < 3; policy++) {
        for (uint256 enabled; enabled < 2; enabled++) {
          MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind(policy), MatrixMarketKind(model));
          options.repaymentDate = enabled == 0 ? 0 : uint32(vm.getBlockTimestamp() + 90 days);
          MatrixCell memory cell = _deployMatrixCell(
            stack, options, MatrixBorrower, MatrixBorrower, uint96(1 + model * 6 + policy * 2 + enabled)
          );
          assertEq(cell.market.repaymentDate(), options.repaymentDate, 'date');
          assertEq(cell.market.repaymentPeriod(), 0, 'zero period');
          assertEq(cell.market.repaymentDeadline(), options.repaymentDate, 'deadline');
          assertEq(cell.market.defaultedAt(), 0, 'new market');
        }
      }
    }
  }

  // ░░▒▒▓▓██ [ PARAMETER FREEZE ] ─────────────────────────────────────────────

  // ┌─ test_ParameterFreezeStartsAtRepaymentAcrossProductionMatrix ─────
  function test_ParameterFreezeStartsAtRepaymentAcrossProductionMatrix() public {
    _parameterFreezeMatrix(true);
  }

  // ┌─ test_ParametersRemainMutableWithoutRepaymentAcrossProductionMatrix ─────
  function test_ParametersRemainMutableWithoutRepaymentAcrossProductionMatrix() public {
    _parameterFreezeMatrix(false);
  }

  // ┌─ test_ManualClosureFreezesHookParameters ─────
  function test_ManualClosureFreezesHookParameters() public {
    uint32 closedAt = uint32(vm.getBlockTimestamp());
    for (uint256 i; i < 2; ++i) {
      MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.FixedTerm, MatrixMarketKind.Standard);
      options.repaymentDate = i == 0 ? 0 : closedAt + 90 days;
      MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, uint96(i + 1));
      FixedTermHooks hooks = FixedTermHooks(address(cell.hooks));
      address market = address(cell.market);
      _close(cell);
      assertEq(hooks.getHookedMarket(market).fixedTermEndTime, closedAt, 'early closure sets maturity');

      vm.startPrank(MatrixBorrower);
      vm.expectRevert(BaseHooks.HookChangeOnClosedMarket.selector);
      hooks.setMinimumDeposit(market, 1);
      vm.expectRevert(BaseHooks.HookChangeOnClosedMarket.selector);
      hooks.setFixedTermEndTime(market, closedAt - 1);
      if (options.repaymentDate != 0) {
        vm.warp(options.repaymentDate);
        vm.expectRevert(BaseHooks.MarketInRepayment.selector);
        hooks.setMinimumDeposit(market, 1);
        vm.expectRevert(BaseHooks.MarketInRepayment.selector);
        hooks.setFixedTermEndTime(market, closedAt - 1);
      }
      vm.stopPrank();
      assertEq(hooks.getHookedMarket(market).minimumDeposit, 0, 'minimum deposit at closure');
      assertEq(hooks.getHookedMarket(market).fixedTermEndTime, closedAt, 'maturity at closure');
    }
  }

  // ┌─ _parameterFreezeMatrix ─────
  function _parameterFreezeMatrix(bool enabled) private {
    for (uint256 model; model < 2; model++) {
      for (uint256 policy; policy < 3; policy++) {
        MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind(policy), MatrixMarketKind(model));
        // outside the periodic windows, after fixed maturity, and before the penalty default cutoff.
        uint32 date = uint32(vm.getBlockTimestamp() + 70 days);
        options.repaymentDate = enabled ? date : 0;
        options.minimumDeposit = 1;
        vm.prank(MatrixBorrower);
        address hooks = _factoryFor(stack, options.marketKind).deployHooksInstance(stack.hooksTemplates[policy], '');
        MatrixCell memory cell = _deployMatrixCell(
          stack,
          options,
          MatrixBorrower,
          MatrixBorrower,
          uint96(20 + model * 3 + policy),
          EmptyHooksConfig.setHooksAddress(hooks)
        );
        _fundAndDraw(cell);
        vm.warp(date - 1);
        _checkParameterChanges(cell, false);
        vm.warp(date);
        _checkParameterChanges(cell, enabled);
        vm.warp(uint256(date) + 1);
        _checkParameterChanges(cell, enabled);
        assertTrue(cell.market.hooks().useOnSetMaxTotalSupply(), 'capacity callback forced despite omitted flag');
      }
    }
  }

  // ┌─ _checkParameterChanges ─────
  function _checkParameterChanges(MatrixCell memory cell, bool frozen) private {
    address market = address(cell.market);
    bytes32 previousHookParameters = _hookParametersHash(cell);
    uint256 previousCapacity = cell.market.maxTotalSupply();
    assertFalse(cell.market.isClosed(), 'underfunded market remains open');
    vm.startPrank(MatrixBorrower);
    for (uint256 direction; direction < 2; direction++) {
      uint256 capacity = direction == 0 ? cell.options.maxTotalSupply * 2 : cell.options.maxTotalSupply / 2;
      if (frozen) vm.expectRevert(IMarketEventsAndErrors.MarketInRepayment.selector);
      cell.market.setMaxTotalSupply(capacity);
      assertEq(cell.market.maxTotalSupply(), frozen ? previousCapacity : capacity, 'capacity');
    }
    if (frozen) vm.expectRevert(IMarketEventsAndErrors.MarketInRepayment.selector);
    BaseHooks(address(cell.hooks)).setMinimumDeposit(market, uint128(vm.getBlockTimestamp()));
    if (cell.options.hooksKind == MatrixHooksKind.FixedTerm) {
      FixedTermHooks hooks = FixedTermHooks(address(cell.hooks));
      uint32 earlierMaturity = hooks.getHookedMarket(market).fixedTermEndTime - 1;
      if (frozen) vm.expectRevert(IMarketEventsAndErrors.MarketInRepayment.selector);
      hooks.setFixedTermEndTime(market, earlierMaturity);
    } else if (cell.options.hooksKind == MatrixHooksKind.PeriodicTerm) {
      if (frozen) vm.expectRevert(IMarketEventsAndErrors.MarketInRepayment.selector);
      PeriodicTermHooks(address(cell.hooks)).proposeAnnualInterestUnits(market, 4_500);
    }
    vm.stopPrank();
    if (frozen) {
      assertEq(_hookParametersHash(cell), previousHookParameters, 'hook parameters and pending proposal unchanged');
    } else {
      assertTrue(_hookParametersHash(cell) != previousHookParameters, 'hook parameters updated');
    }
  }

  // ┌─ _hookParametersHash ─────
  function _hookParametersHash(MatrixCell memory cell) private view returns (bytes32) {
    if (cell.options.hooksKind == MatrixHooksKind.OpenTerm) {
      return keccak256(abi.encode(OpenTermHooks(address(cell.hooks)).getHookedMarket(address(cell.market))));
    }
    if (cell.options.hooksKind == MatrixHooksKind.FixedTerm) {
      return keccak256(abi.encode(FixedTermHooks(address(cell.hooks)).getHookedMarket(address(cell.market))));
    }
    PeriodicTermHooks hooks = PeriodicTermHooks(address(cell.hooks));
    (PendingAprChange memory pending, uint32 start, uint32 end) = hooks.getPendingAprChange(address(cell.market));
    return keccak256(abi.encode(hooks.getHookedMarket(address(cell.market)), pending, start, end));
  }

  // ░░▒▒▓▓██ [ REPAYMENT TIMELINE ] ───────────────────────────────────────────

  // ┌─ test_AllFourAccrualIntervalsPreserveViewsAndEventChronology ─────
  function test_AllFourAccrualIntervalsPreserveViewsAndEventChronology() public {
    for (uint256 model; model < 2; ++model) {
      uint256 start = vm.getBlockTimestamp();
      MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind(model));
      options.annualInterestUnits = 0;
      options.commitmentFeeUnits = 0;
      options.withdrawalBatchDuration = 2 days;
      options.repaymentDate = uint32(start + 1 days);
      options.repaymentPeriod = 2 days;
      MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, uint96(100 + model));
      _authorize(stack, cell, MatrixAlice);
      _fundAndDraw(cell);
      vm.prank(MatrixAlice);
      uint32 expiry = cell.market.queueWithdrawal(300e18);
      assertEq(expiry, start + 2 days, 'middle boundary');
      vm.warp(start + 4 days);
      bytes32 expectedState = keccak256(abi.encode(cell.market.currentState()));
      assertEq(keccak256(abi.encode(cell.market.currentState())), expectedState, 'repeated view');
      vm.recordLogs();
      cell.market.updateState();
      Vm.Log[] memory logs = vm.getRecordedLogs();
      uint256 intervals;
      bytes32 topic = keccak256('InterestAndFeesAccrued(uint256,uint256,uint256,uint256,uint256,uint256)');
      for (uint256 i; i < logs.length; ++i) {
        if (logs[i].emitter == address(cell.market) && logs[i].topics[0] == topic) {
          (uint256 from, uint256 to,,,,) =
            abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256, uint256));
          assertEq(from, start + intervals * 1 days, 'interval start');
          assertEq(to, start + (++intervals) * 1 days, 'interval end');
        }
      }
      assertEq(intervals, 4, 'repayment, expiry, deadline, now');
      assertEq(keccak256(abi.encode(cell.market.previousState())), expectedState, 'view/write parity');
      assertEq(cell.market.defaultedAt(), start + 3 days, 'historical deadline');
    }
  }

  // ┌─ test_ZeroPeriodCureAfterEarlierUpdateInSameBlock ─────
  function test_ZeroPeriodCureAfterEarlierUpdateInSameBlock() public {
    uint32 date = uint32(vm.getBlockTimestamp() + 1 days);
    MatrixCell memory standard = _cell(MatrixMarketKind.Standard, date, 0);
    MatrixCell memory revolving = _cell(MatrixMarketKind.Revolving, date, 0);
    _fundAndDraw(standard);
    _fundAndDraw(revolving);
    vm.warp(date);
    _sameBlockCure(standard);
    _sameBlockCure(revolving);
    vm.warp(uint256(date) + 1);
    standard.market.updateState();
    revolving.market.updateState();
    assertEq(standard.market.defaultedAt(), 0, 'standard cured at cutoff');
    assertEq(revolving.market.defaultedAt(), 0, 'revolving cured at cutoff');
    assertEq(IWildcatMarketRevolving(address(revolving.market)).drawnAmount(), 0, 'closed principal');
  }

  // ┌─ _sameBlockCure ─────
  function _sameBlockCure(MatrixCell memory cell) private {
    cell.market.updateState();
    assertEq(cell.market.reserveRatioBips(), 10_000, 'repayment reserve');
    assertEq(cell.market.defaultedAt(), 0, 'inclusive date');
    cell.market.updateState();
    _repay(cell, 800e18);
    assertTrue(cell.market.isClosed(), 'full funding closes');
    assertEq(cell.market.defaultedAt(), 0, 'same-block cure');
  }

  // ┌─ test_OneSecondLateRepaymentClosesButRecordsMissedDeadline ─────
  function test_OneSecondLateRepaymentClosesButRecordsMissedDeadline() public {
    uint32 date = uint32(vm.getBlockTimestamp() + 1 days);
    MatrixCell memory standard = _cell(MatrixMarketKind.Standard, date, 0);
    MatrixCell memory revolving = _cell(MatrixMarketKind.Revolving, date, 0);
    _fundAndDraw(standard);
    _fundAndDraw(revolving);
    vm.warp(uint256(date) + 1);
    _lateCure(standard, date);
    _lateCure(revolving, date);
  }

  // ┌─ _lateCure ─────
  function _lateCure(MatrixCell memory cell, uint256 date) private {
    uint256 debts = cell.market.totalDebts();
    assertTrue(debts > 1_000e18, 'penalty from date without grace');
    _repay(cell, debts - cell.market.totalAssets());
    assertEq(cell.market.defaultedAt(), date, 'late funds do not rewrite deadline');
    assertTrue(cell.market.isClosed(), 'late funded closure');
    uint256 scale = cell.market.scaleFactor();
    vm.warp(vm.getBlockTimestamp() + 1);
    cell.market.updateState();
    assertEq(cell.market.scaleFactor(), scale, 'closed accrual frozen');
  }

  // ┌─ testFuzz_InclusiveDeadline ─────
  function testFuzz_InclusiveDeadline(uint32 rawPeriod, bool late, bool revolving) public {
    uint32 period = uint32(bound(rawPeriod, 0, 90 days));
    uint32 date = uint32(vm.getBlockTimestamp() + 1 days);
    uint256 cutoff = uint256(date) + period;
    MatrixCell memory cell = _cell(revolving ? MatrixMarketKind.Revolving : MatrixMarketKind.Standard, date, period);
    _fundAndDraw(cell);
    vm.warp(cutoff);
    cell.market.updateState();
    uint256 expectedScale = _referenceIndex(RAY, 5_000, 0, period);
    vm.assertApproxEqAbs(
      cell.market.scaleFactor(), expectedScale, expectedScale / 1e11, 'whole-balance penalty from date'
    );
    assertEq(cell.market.defaultedAt(), 0, 'cutoff is still curable');
    if (late) vm.warp(cutoff + 1);
    _repay(cell, cell.market.totalDebts() - cell.market.totalAssets());
    assertTrue(cell.market.isClosed(), 'repayment completion');
    assertEq(cell.market.defaultedAt(), late ? cutoff : 0, 'exact cutoff outcome');
    vm.warp(cutoff + 2);
    cell.market.updateState();
    assertEq(cell.market.defaultedAt(), late ? cutoff : 0, 'outcome permanent');
  }

  // ┌─ test_LateDonationCannotRewriteDeadlineOrEmitRepayment ─────
  function test_LateDonationCannotRewriteDeadlineOrEmitRepayment() public {
    uint32 date = uint32(vm.getBlockTimestamp() + 1 days);
    MatrixCell memory cell = _cell(MatrixMarketKind.Revolving, date, 0);
    _fundAndDraw(cell);
    stack.asset.mint(address(cell.market), 100e18);
    cell.market.updateState();
    assertEq(IWildcatMarketRevolving(address(cell.market)).drawnAmount(), 800e18, 'donation is not principal repayment');
    vm.warp(uint256(date) + 1);
    stack.asset.mint(address(cell.market), 1_000e18);
    uint256 borrowerBefore = stack.asset.balanceOf(MatrixBorrower);
    uint256 excess = cell.market.totalAssets() - cell.market.totalDebts();
    vm.recordLogs();
    cell.market.updateState();
    Vm.Log[] memory logs = vm.getRecordedLogs();
    for (uint256 i; i < logs.length; i++) {
      assertTrue(logs[i].topics[0] != keccak256('DebtRepaid(address,uint256)'), 'no fabricated repayment');
    }
    assertEq(cell.market.defaultedAt(), date, 'donation observed too late');
    assertTrue(cell.market.isClosed(), 'donation can back funded closure');
    assertEq(stack.asset.balanceOf(MatrixBorrower), borrowerBefore, 'automatic closure retains surplus');
    vm.prank(MatrixBorrower);
    cell.market.rescueTokens(address(stack.asset));
    assertEq(stack.asset.balanceOf(MatrixBorrower) - borrowerBefore, excess, 'surplus recovered');
    assertEq(IWildcatMarketRevolving(address(cell.market)).drawnAmount(), 0, 'closure clears drawn principal');
  }

  // ┌─ test_ProjectedClosureRejectsPositiveRepaymentsBeforeTransfer ─────
  function test_ProjectedClosureRejectsPositiveRepaymentsBeforeTransfer() public {
    uint256 amount = 1e18;
    stack.asset.mint(MatrixCaller, amount);
    for (uint256 i; i < 2; ++i) {
      uint32 date = uint32(vm.getBlockTimestamp() + 1 days);
      MatrixCell memory cell = _cell(MatrixMarketKind(i), date, 0);
      _fundAndDraw(cell);
      vm.warp(date);
      uint256 debts = cell.market.totalDebts();
      stack.asset.mint(address(cell.market), debts - cell.market.totalAssets());
      assertTrue(cell.market.isClosed(), 'funding projects closure');
      assertFalse(cell.market.previousState().isClosed, 'closure still unwritten');

      // the payer has funds but no allowance. the market must reject before it calls the token.
      vm.expectCall(
        address(stack.asset),
        abi.encodeWithSelector(stack.asset.transferFrom.selector, MatrixCaller, address(cell.market), amount),
        0
      );
      vm.startPrank(MatrixCaller);
      vm.expectRevert(IMarketEventsAndErrors.RepayToClosedMarket.selector);
      cell.market.repay(amount);
      vm.expectRevert(IMarketEventsAndErrors.RepayToClosedMarket.selector);
      cell.market.repayAndProcessUnpaidWithdrawalBatches(amount, 1);
      vm.expectRevert(IMarketEventsAndErrors.NullRepayAmount.selector);
      cell.market.repay(0);
      vm.stopPrank();
      assertEq(stack.asset.balanceOf(MatrixCaller), amount, 'payer keeps funds');
      assertEq(cell.market.totalAssets(), debts, 'market retains original funding');

      cell.market.repayAndProcessUnpaidWithdrawalBatches(0, 1);
      assertTrue(cell.market.previousState().isClosed, 'zero repayment commits closure');
    }
  }

  // ┌─ test_BatchRepaymentCanOverfundAnOpenMarketAtTheRepaymentDate ─────
  function test_BatchRepaymentCanOverfundAnOpenMarketAtTheRepaymentDate() public {
    for (uint256 i; i < 2; ++i) {
      uint32 date = uint32(vm.getBlockTimestamp() + 1 days);
      MatrixCell memory cell = _cell(MatrixMarketKind(i), date, 0);
      _fundAndDraw(cell);
      vm.warp(date);
      uint256 debts = cell.market.totalDebts();
      uint256 shortfall = debts - cell.market.totalAssets();
      assertFalse(cell.market.isClosed(), 'shortfall keeps market open');

      vm.prank(MatrixBorrower);
      cell.market.repayAndProcessUnpaidWithdrawalBatches(shortfall + 1, 1);
      assertTrue(cell.market.previousState().isClosed, 'repayment commits closure');
      assertEq(cell.market.totalAssets(), debts + 1, 'one unit of surplus');
    }
  }

  // ░░▒▒▓▓██ [ PENALTY AND OBSERVED CURE ] ────────────────────────────────────

  // ┌─ test_NoDatePenaltyCutoffAllowsLaterSameBlockCure ─────
  function test_NoDatePenaltyCutoffAllowsLaterSameBlockCure() public {
    MatrixCell memory cell = _cell(MatrixMarketKind.Standard, 0, 0);
    _fundAndDraw(cell);
    vm.prank(MatrixAlice);
    cell.market.queueFullWithdrawal();
    uint256 cutoff = vm.getBlockTimestamp() + cell.options.delinquencyGracePeriod + 90 days;
    vm.warp(cutoff);
    cell.market.updateState();
    assertEq(cell.market.defaultedAt(), 0, 'cutoff inclusive');
    _repay(cell, cell.market.coverageLiquidity() - cell.market.totalAssets());
    vm.warp(cutoff + 1);
    cell.market.updateState();
    assertEq(cell.market.defaultedAt(), 0, 'healthy interval decays the tracker');
    assertFalse(cell.market.isClosed(), 'no-date cure does not close');
  }

  // ┌─ test_NoDateDefaultOnlyRecordsMarkerAndKeepsEconomics ─────
  function test_NoDateDefaultOnlyRecordsMarkerAndKeepsEconomics() public {
    MatrixCell memory cell = _cell(MatrixMarketKind.Standard, 0, 0);
    _fundAndDraw(cell);
    vm.prank(MatrixAlice);
    cell.market.queueWithdrawal(500e18);
    uint256 cutoff = vm.getBlockTimestamp() + cell.options.delinquencyGracePeriod + 90 days;
    vm.warp(cutoff + 1);
    cell.market.updateState();
    assertEq(cell.market.defaultedAt(), cutoff, 'historical penalty cutoff');
    assertFalse(cell.market.isClosed(), 'default is a marker');
    assertEq(cell.market.reserveRatioBips(), 2_000, 'reserve unchanged');
    uint256 scale = cell.market.scaleFactor();
    vm.warp(cutoff + 2 days);
    cell.market.updateState();
    assertTrue(cell.market.scaleFactor() > scale, 'penalty continues');
    assertEq(cell.market.defaultedAt(), cutoff, 'marker permanent');
    vm.prank(MatrixAlice);
    cell.market.queueFullWithdrawal();
  }

  // ┌─ test_ObservedCureRetainsDefaultProgressAndPenaltyEconomics ─────
  function test_ObservedCureRetainsDefaultProgressAndPenaltyEconomics() public {
    uint256 start = vm.getBlockTimestamp();
    MatrixCell memory cell = _cell(MatrixMarketKind.Standard, 0, 0);
    _fundAndDraw(cell);
    vm.prank(MatrixAlice);
    cell.market.queueFullWithdrawal();
    uint256 cureAt = start + 30 days;
    vm.warp(cureAt);
    _repay(cell, cell.market.coverageLiquidity() - cell.market.totalAssets());
    uint256 timer = cell.market.previousState().timeDelinquent;
    assertTrue(timer > cell.options.delinquencyGracePeriod, 'economic timer retained');
    vm.warp(cureAt + 1);
    cell.market.updateState();
    assertEq(cell.market.previousState().timeDelinquent, timer - 1, 'normal healthy decay');
    assertTrue(cell.market.previousState().isDelinquent, 'healthy-tail fees create a new shortfall');
    vm.warp(start + cell.options.delinquencyGracePeriod + 90 days + 1);
    cell.market.updateState();
    assertEq(cell.market.defaultedAt(), 0, 'one recovered second remains');
    uint256 newCutoff = start + cell.options.delinquencyGracePeriod + 90 days + 2;
    vm.warp(newCutoff);
    cell.market.updateState();
    assertEq(cell.market.defaultedAt(), 0, 'tracker exactly at threshold');
    vm.warp(newCutoff + 1);
    cell.market.updateState();
    assertEq(cell.market.defaultedAt(), newCutoff, 'default resumes from the residual tracker');
  }

  // ░░▒▒▓▓██ [ WITHDRAWALS AND CLOSURE ] ──────────────────────────────────────

  // ┌─ test_RepaymentOpensPeriodicQueueButKeepsBatchExpiry ─────
  function test_RepaymentOpensPeriodicQueueButKeepsBatchExpiry() public {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.PeriodicTerm, MatrixMarketKind.Standard);
    options.annualInterestUnits = 0;
    options.delinquencyFeeBips = 0;
    options.repaymentDate = uint32(vm.getBlockTimestamp() + 1 days);
    options.repaymentPeriod = 7 days;
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 9);
    _authorize(stack, cell, MatrixAlice);
    _fundAndDraw(cell);
    vm.prank(MatrixAlice);
    vm.expectRevert(PeriodicTermPolicy.WithdrawOutsideWindow.selector);
    cell.market.queueFullWithdrawal();
    vm.warp(options.repaymentDate);
    assertEq(cell.market.maximumDeposit(), 0, 'dated capacity');
    assertEq(cell.market.borrowableAssets(), 0, 'dated borrowing');
    vm.prank(MatrixBorrower);
    vm.expectRevert(IMarketEventsAndErrors.MarketInRepayment.selector);
    cell.market.borrow(0);
    vm.prank(MatrixAlice);
    vm.expectRevert(IMarketEventsAndErrors.MarketInRepayment.selector);
    cell.market.depositUpTo(1);
    vm.prank(MatrixAlice);
    uint32 expiry = cell.market.queueFullWithdrawal();
    assertEq(expiry, uint256(options.repaymentDate) + options.withdrawalBatchDuration, 'normal batch duration');
    vm.expectRevert(IMarketEventsAndErrors.WithdrawalBatchNotExpired.selector);
    cell.market.executeWithdrawal(MatrixAlice, expiry);
    vm.warp(uint256(expiry) + 1);
    assertEq(cell.market.executeWithdrawal(MatrixAlice, expiry), 200e18, 'allocated claim collectible');
    assertFalse(cell.market.isClosed(), 'unpaid debt remains open');
  }

  // ┌─ test_AutomaticClosureAttributesRateUpdateToCaller ─────
  function test_AutomaticClosureAttributesRateUpdateToCaller() public {
    for (uint256 model; model < 2; ++model) {
      MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind(model));
      options.repaymentDate = uint32(vm.getBlockTimestamp() + 1 days);
      MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, uint96(1 + model));
      _authorize(stack, cell, MatrixAlice);

      // the deposit checkpoints enough surplus to cover interest through the repayment date.
      stack.asset.mint(address(cell.market), 1e18);
      _deposit(stack, cell, MatrixAlice, 1_000e18);

      vm.warp(uint256(options.repaymentDate) + 1 hours);
      assertFalse(cell.market.previousState().isClosed, 'stored market open');
      vm.expectEmit(address(cell.market));
      emit IMarketEventsAndErrors.AnnualInterestUnitsAndReserveRatioBipsUpdated(
        MatrixCaller,
        options.annualInterestUnits,
        0,
        options.reserveRatioBips,
        10_000
      );
      vm.expectEmit(address(cell.market));
      emit IMarketEventsAndErrors.MarketClosed(MatrixBorrower, options.repaymentDate);
      vm.prank(MatrixCaller);
      cell.market.updateState();
      assertTrue(cell.market.previousState().isClosed, 'closure committed');
    }
  }

  // ┌─ test_AutomaticClosureLeavesFullyBackedFifoForBoundedProcessing ─────
  function test_AutomaticClosureLeavesFullyBackedFifoForBoundedProcessing() public {
    uint256 start = vm.getBlockTimestamp();
    MatrixCell memory cell = _cell(MatrixMarketKind.Revolving, uint32(start + 4 days), 7 days);
    _deposit(stack, cell, MatrixAlice, 600e18);
    _deposit(stack, cell, MatrixBob, 400e18);
    _borrow(cell, 800e18);
    vm.prank(MatrixAlice);
    uint32 first = cell.market.queueFullWithdrawal();
    vm.warp(start + 2 days);
    vm.prank(MatrixBob);
    uint32 second = cell.market.queueFullWithdrawal();
    vm.warp(start + 4 days);
    _repay(cell, cell.market.totalDebts() - cell.market.totalAssets());
    assertTrue(cell.market.isClosed(), 'fully backed facility');
    assertEq(cell.market.getUnpaidBatchExpiries().length, 2, 'bounded close leaves FIFO');
    uint256 debts = cell.market.totalDebts();
    assertEq(cell.market.totalAssets(), debts, 'all claims backed');
    cell.market.repayAndProcessUnpaidWithdrawalBatches(0, 1);
    assertEq(cell.market.getUnpaidBatchExpiries().length, 1, 'one batch per call');
    assertEq(cell.market.getUnpaidBatchExpiries()[0], second, 'FIFO order');
    cell.market.repayAndProcessUnpaidWithdrawalBatches(0, 1);
    assertEq(cell.market.getUnpaidBatchExpiries().length, 0, 'allocation complete');
    uint256 firstPaid = cell.market.executeWithdrawal(MatrixAlice, first);
    uint256 secondPaid = cell.market.executeWithdrawal(MatrixBob, second);
    // two independently floored batch payments can leave one wei from the aggregate backing.
    // every scaled share must still settle; residual cash is not an unpaid lender claim.
    assertEq(firstPaid + secondPaid + cell.market.totalAssets(), debts, 'asset conservation');
    assertTrue(cell.market.totalAssets() <= 1, 'two-batch floor bound');
    assertEq(cell.market.totalDebts(), 0, 'no unpaid claims');
    assertEq(cell.market.scaledTotalSupply(), 0, 'no stranded scaled token');
    vm.prank(MatrixBorrower);
    vm.expectRevert(IMarketEventsAndErrors.RepayToClosedMarket.selector);
    cell.market.repayAndProcessUnpaidWithdrawalBatches(1, 1);
  }

  // ┌─ test_PeriodicViewsObserveAutomaticClosureAndRetireProposal ─────
  function test_PeriodicViewsObserveAutomaticClosureAndRetireProposal() public {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.PeriodicTerm, MatrixMarketKind.Standard);
    options.repaymentDate = uint32(vm.getBlockTimestamp() + 70 days);
    options.repaymentPeriod = 7 days;
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 9);
    _authorize(stack, cell, MatrixAlice);
    _deposit(stack, cell, MatrixAlice, 1_000e18);
    PeriodicTermHooks hooks = PeriodicTermHooks(address(cell.hooks));
    vm.prank(MatrixBorrower);
    hooks.proposeAnnualInterestUnits(address(cell.market), 2_500);
    stack.asset.mint(address(cell.market), 1_000e18);
    cell.market.updateState();
    vm.warp(options.repaymentDate);
    assertTrue(cell.market.isClosed(), 'live closure before write');
    assertTrue(hooks.getHookedMarket(address(cell.market)).isClosed, 'effective hook closure');
    assertTrue(hooks.isWithdrawalWindowOpen(address(cell.market)), 'closure opens schedule');
    (PendingAprChange memory proposal,,) = hooks.getPendingAprChange(address(cell.market));
    assertEq(proposal.proposalTimestamp, 0, 'closed proposal hidden');
    vm.prank(MatrixBorrower);
    vm.expectRevert(PeriodicTermPolicy.AprReductionProposalOnClosedMarket.selector);
    hooks.proposeAnnualInterestUnits(address(cell.market), 2_000);
    cell.market.updateState();
    assertTrue(cell.market.previousState().isClosed, 'closure committed');
    assertEq(cell.market.defaultedAt(), 0, 'funded at date');
  }

  // ┌─ test_AutomaticClosureWithdrawalViewMatchesExecutionBeforeOriginalExpiry ─────
  function test_AutomaticClosureWithdrawalViewMatchesExecutionBeforeOriginalExpiry() public {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    options.annualInterestUnits = 0;
    options.repaymentDate = uint32(vm.getBlockTimestamp() + 1 days);
    options.repaymentPeriod = 0;
    options.withdrawalBatchDuration = 3 days;
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 9);
    _authorize(stack, cell, MatrixAlice);
    _deposit(stack, cell, MatrixAlice, 1_000e18);
    vm.prank(MatrixAlice);
    uint32 expiry = cell.market.queueWithdrawal(500e18);
    vm.warp(options.repaymentDate);
    assertTrue(expiry > vm.getBlockTimestamp(), 'original expiry still in future');
    assertTrue(cell.market.isClosed(), 'fully funded closure visible before write');
    assertEq(cell.market.getAvailableWithdrawalAmount(MatrixAlice, expiry), 500e18, 'live closed claim');
    assertEq(cell.market.executeWithdrawal(MatrixAlice, expiry), 500e18, 'same claim executes');
    assertEq(cell.market.defaultedAt(), 0, 'timely completion');
    vm.prank(MatrixAlice);
    uint32 freshExpiry = cell.market.queueFullWithdrawal();
    vm.expectRevert(IMarketEventsAndErrors.WithdrawalBatchNotExpired.selector);
    cell.market.getAvailableWithdrawalAmount(MatrixAlice, freshExpiry);
    vm.expectRevert(IMarketEventsAndErrors.WithdrawalBatchNotExpired.selector);
    cell.market.executeWithdrawal(MatrixAlice, freshExpiry);
    vm.warp(uint256(freshExpiry) + 1);
    assertEq(cell.market.getAvailableWithdrawalAmount(MatrixAlice, freshExpiry), 500e18, 'fresh batch expired');
    assertEq(cell.market.executeWithdrawal(MatrixAlice, freshExpiry), 500e18, 'fresh batch collectible');
  }
}
