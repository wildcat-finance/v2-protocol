// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // ProductionEconomics.t
//  \ ^ /   Production delinquency and standard-versus-revolving economics.
//    V
//
//  DELINQUENCY LIFECYCLE
//  test_largeBalanceDelinquencyLifecycleMatchesOracleAcrossMarketTypes()
//  _runDelinquencyLifecycle(...)
//  test_zeroPenaltyGraceDoesNotSplitFees()
//  test_repaymentPenaltyOverrideDoesNotSplitFees()
//  _checkFeesAcrossGrace(...)
//
//  COMPOUNDING AND REVOLVING
//  test_accrualAfterFactoryRetirement()
//  test_standardYearEndAndIrregularUpdatesMeetQuotedApy()
//  testFuzz_standardYearEndBalanceAgainstExponential(...)
//  _checkQuotedYear(...)
//  test_idleRevolverCrossesReservesAndGraceWithoutKeeper()
//  _checkRevolverYear(...)
//  testFuzz_revolverOnsetAndPenaltyAgainstClosedForm(...)
//  test_longIdleRevolverReachesDrawCapThenEarnsFixedSpread()
//  test_revolvingSpreadUsesExactSupplyAtAssetPrecision()
//
//  YIELD CROSSOVER
//  test_largeBalanceYieldCrossoverPinsStandardAndRevolvingEconomics()
//  _assertYieldOrdering(...)
//
//  ECONOMIC CONFIGURATION
//  _productionOptions(...)
// ═════

import { MarketState } from 'src/libraries/MarketState.sol';
import { MockERC20 } from 'solmate/test/utils/mocks/MockERC20.sol';
import { ProductionMatrixFixture } from '../shared/ProductionMatrixFixture.sol';

// ┌─ ProductionEconomicsTest ──────────────────────────────────────────────────
contract ProductionEconomicsTest is ProductionMatrixFixture {
  uint256 internal constant ProductionCapacity = 130_000_000e18;
  uint256 internal constant ProductionDraw = 70_000_000e18;

  // ░░▒▒▓▓██ [ DELINQUENCY LIFECYCLE ] ────────────────────────────────────────

  // ┌─ test_largeBalanceDelinquencyLifecycleMatchesOracleAcrossMarketTypes ─────
  function test_largeBalanceDelinquencyLifecycleMatchesOracleAcrossMarketTypes() external {
    ProductionStack memory stack = _deployProductionStack();

    for (uint256 marketKind; marketKind < 2; marketKind++) {
      _runDelinquencyLifecycle(stack, MatrixMarketKind(marketKind), uint96(200 + marketKind));
    }
  }

  // ┌─ _runDelinquencyLifecycle ─────
  function _runDelinquencyLifecycle(ProductionStack memory stack, MatrixMarketKind marketKind, uint96 nonce) private {
    MatrixOptions memory options = _productionOptions(marketKind);
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, nonce);
    _authorize(stack, cell, MatrixAlice);
    _authorize(stack, cell, MatrixBob);
    _deposit(stack, cell, MatrixAlice, 80_000_000e18);
    _deposit(stack, cell, MatrixBob, 50_000_000e18);
    _approveBorrower(stack, cell, options.maxTotalSupply);
    _borrow(cell, ProductionDraw);

    assertEq(cell.market.maxTotalSupply(), ProductionCapacity, 'production capacity');
    assertEq(cell.market.annualInterestUnits(), 4_250, 'production APR');
    assertEq(cell.market.reserveRatioBips(), 2_000, 'production reserve ratio');

    _accrueAndCheck(cell, 30 days);
    assertFalse(cell.market.previousState().isDelinquent, 'quiet month delinquency');

    uint256 remaining = cell.market.borrowableAssets();
    assertTrue(remaining > 0, 'remaining draw');
    _borrow(cell, remaining);
    _accrueAndCheck(cell, 12 hours);
    assertTrue(cell.market.previousState().isDelinquent, 'full draw delinquency');

    _accrueAndCheck(cell, 24 hours);
    MarketState memory graceState = cell.market.previousState();
    assertEq(graceState.timeDelinquent, 36 hours - 1, 'grace clock');

    uint256 scaleBeforePenalty = graceState.scaleFactor;
    _accrueAndCheck(cell, 5 days);
    MarketState memory penaltyState = cell.market.previousState();
    assertEq(penaltyState.timeDelinquent, 6 days + 12 hours - 1, 'penalty clock');
    assertTrue(penaltyState.scaleFactor > scaleBeforePenalty, 'penalty accrual');

    uint256 debts = cell.market.totalDebts();
    uint256 assets = stack.asset.balanceOf(address(cell.market));
    assertTrue(debts > assets, 'debt shortfall');
    _repay(cell, debts - assets);
    assertFalse(cell.market.previousState().isDelinquent, 'repayment recovery');

    _accrueAndCheck(cell, 24 hours);
    assertEq(cell.market.previousState().timeDelinquent, 5 days + 12 hours - 1, 'recovery decay');
    _accrueAndCheck(cell, 7 days);
    assertFalse(cell.market.previousState().isDelinquent, 'recovered delinquency');
    assertEq(cell.market.previousState().timeDelinquent, 0, 'recovered clock');
  }

  // ┌─ test_zeroPenaltyGraceDoesNotSplitFees ─────
  function test_zeroPenaltyGraceDoesNotSplitFees() external {
    _checkFeesAcrossGrace(false, 15_000e6, 12_379_572);
  }

  // ┌─ test_repaymentPenaltyOverrideDoesNotSplitFees ─────
  function test_repaymentPenaltyOverrideDoesNotSplitFees() external {
    _checkFeesAcrossGrace(true, 10_000e6, 8_306_478);
  }

  // ┌─ _checkFeesAcrossGrace ─────
  /// @dev over the 30 days the annual rate r is constant (0.10 or 0.25). the independent fee
  ///      in atoms is round(openingSupply * (exp(r * 30/365) - 1) * 0.01/r).
  function _checkFeesAcrossGrace(bool scheduled, uint256 principal, uint256 expectedFee) private {
    ProductionStack memory stack = _deployProductionStack();
    stack.asset = MockERC20(
      _deployCode('lib/solmate/src/test/utils/mocks/MockERC20.sol:MockERC20', abi.encode('USD', 'USD', uint8(6)))
    );
    stack.standardFactory.updateHooksTemplateFees(stack.hooksTemplates[0], address(this), address(0), 0, 1_000);
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    options.delinquencyGracePeriod = 7 days;
    options.reserveRatioBips = scheduled ? 0 : 5_000;
    options.delinquencyFeeBips = scheduled ? 1_500 : 0;
    uint256 onset = vm.getBlockTimestamp() + (scheduled ? 1 days : 1);
    if (scheduled) {
      options.repaymentDate = uint32(onset);
      options.repaymentPeriod = 60 days;
    }
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 225);
    _authorize(stack, cell, MatrixAlice);
    _deposit(stack, cell, MatrixAlice, principal);
    _borrow(cell, principal / 2);
    vm.warp(onset);
    cell.market.updateState();
    MarketState memory opening = cell.market.previousState();
    assertTrue(opening.isDelinquent);
    assertEq(opening.timeDelinquent, 0);
    vm.warp(onset + 30 days);
    MarketState memory projected = cell.market.currentState();
    assertEq(projected.accruedProtocolFees - opening.accruedProtocolFees, expectedFee, 'fee on one unchanged rate');
    assertEq(projected.timeDelinquent, 30 days);
    cell.market.updateState();
    assertEq(abi.encode(cell.market.previousState()), abi.encode(projected));
  }

  // ░░▒▒▓▓██ [ COMPOUNDING AND REVOLVING ] ────────────────────────────────────

  // ┌─ test_accrualAfterFactoryRetirement ─────
  function test_accrualAfterFactoryRetirement() external {
    ProductionStack memory stack = _deployProductionStack();
    for (uint256 kind; kind < 2; ++kind) {
      MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind(kind));
      MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, uint96(kind + 1));
      _authorize(stack, cell, MatrixAlice);
      _deposit(stack, cell, MatrixAlice, 1_000e18);

      address factory = cell.market.factory();
      stack.archController.removeControllerFactory(factory);
      stack.archController.removeController(factory);
      vm.warp(vm.getBlockTimestamp() + 365 days);
      uint256 balance = cell.market.balanceOf(MatrixAlice);
      assertTrue(balance > 1_000e18, 'retired factory accrues lender interest');
      MarketState memory projected = cell.market.currentState();
      cell.market.updateState();
      assertEq(abi.encode(cell.market.previousState()), abi.encode(projected));
      assertEq(cell.market.balanceOf(MatrixAlice), balance);
    }
  }

  // ┌─ test_standardYearEndAndIrregularUpdatesMeetQuotedApy ─────
  /// @dev SDK inputs are floor(50_000 * ln(1+APY)). independent Decimal balances below
  ///      are floor(1,000e18 * exp(encodedRate/50_000)).
  function test_standardYearEndAndIrregularUpdatesMeetQuotedApy() external {
    ProductionStack memory stack = _deployProductionStack();
    _checkQuotedYear(stack, 4_078, 850, 1_084_978_314_329_937_565_691, 214);
    _checkQuotedYear(stack, 4_765, 1000, 1_099_988_802_272_238_089_401, 216);
    _checkQuotedYear(stack, 4_774, 1002, 1_100_186_818_077_534_926_298, 218);
  }

  // ┌─ testFuzz_standardYearEndBalanceAgainstExponential ─────
  /// forge-config: default.fuzz.runs = 128
  function testFuzz_standardYearEndBalanceAgainstExponential(
    uint16 rateSeed,
    uint32 firstSeed,
    uint32 secondSeed
  )
    external
  {
    ProductionStack memory stack = _deployProductionStack();
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    options.annualInterestUnits = uint16(bound(rateSeed, 0, 50_000));
    options.reserveRatioBips = 0;
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 220);
    _authorize(stack, cell, MatrixAlice);
    uint256 principal = 1_000e18;
    _deposit(stack, cell, MatrixAlice, principal);

    uint256 start = vm.getBlockTimestamp();
    uint256 opening = vm.snapshot();
    vm.warp(start + 365 days);
    cell.market.updateState();
    uint256 idle = cell.market.balanceOf(MatrixAlice);
    assertTrue(vm.revertTo(opening));

    uint256 first = bound(firstSeed, 0, 365 days);
    uint256 second = bound(secondSeed, first, 365 days);
    vm.warp(start + first);
    cell.market.updateState();
    vm.warp(start + second);
    cell.market.updateState();
    vm.warp(start + 365 days);
    uint256 active = cell.market.balanceOf(MatrixAlice);
    cell.market.updateState();
    assertEq(cell.market.balanceOf(MatrixAlice), active);

    // expWad returns 18 decimal places. at this principal the oracle's last place is 1,000 atoms.
    uint256 expected = _referenceIndex(principal, options.annualInterestUnits, 0, 365 days);
    assertTrue(idle <= expected + 1_000 && active <= expected + 1_000, 'exponential upper bound');
    vm.assertApproxEqAbs(idle, expected, 1e10, 'idle year');
    vm.assertApproxEqAbs(active, expected, 1e10, 'partitioned year');
  }

  // ┌─ _checkQuotedYear ─────
  function _checkQuotedYear(
    ProductionStack memory stack,
    uint16 nominalUnits,
    uint256 apyBips,
    uint256 referenceBalance,
    uint96 nonce
  )
    private
  {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    options.annualInterestUnits = nominalUnits;
    options.reserveRatioBips = 0;
    MatrixCell memory idle = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, nonce);
    MatrixCell memory active = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, nonce + 1);
    _authorize(stack, idle, MatrixAlice);
    _authorize(stack, active, MatrixAlice);
    _deposit(stack, idle, MatrixAlice, 1_000e18);
    _deposit(stack, active, MatrixAlice, 1_000e18);
    uint256 start = vm.getBlockTimestamp();
    uint256[5] memory checkpoints = [uint256(1), 13 days, 118 days, 119 days, 324 days];
    for (uint256 i; i < checkpoints.length; ++i) {
      vm.warp(start + checkpoints[i]);
      active.market.updateState();
    }
    vm.warp(start + 365 days);
    for (uint256 i; i < 2; ++i) {
      MatrixCell memory cell = i == 0 ? idle : active;
      uint256 balance = cell.market.balanceOf(MatrixAlice);
      vm.assertApproxEqAbs(balance, referenceBalance, 1e11);
      uint256 quote = 1_000e18 + apyBips * 0.1e18;
      assertTrue(balance >= quote - 0.1e18 && balance <= quote, 'borrower APY within one bp');
      MarketState memory projected = cell.market.currentState();
      cell.market.updateState();
      assertEq(abi.encode(cell.market.previousState()), abi.encode(projected));
      assertEq(cell.market.balanceOf(MatrixAlice), balance);
    }
  }

  // ┌─ test_idleRevolverCrossesReservesAndGraceWithoutKeeper ─────
  /// @dev independent decimal reference with 1,000 tokens, 600 drawn, and 400 cash.
  ///      S(t) = (S0 + 72/k) exp(kt) - 72/k. k is 0.02 before penalty and 0.17 after.
  ///      fees are 10% of [72t + (0.02/k)(S(t)-S0-72t)]. the first integer second
  ///      where 0.38 S(t) + fees > 400 is 14,218,311. grace is seven more days.
  function test_idleRevolverCrossesReservesAndGraceWithoutKeeper() external {
    ProductionStack memory stack = _deployProductionStack();
    stack.revolvingFactory.updateHooksTemplateFees(stack.hooksTemplates[0], address(this), address(0), 0, 1_000);
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Revolving);
    options.reserveRatioBips = 3_800;
    options.annualInterestUnits = 6_000;
    options.delinquencyFeeBips = 1_500;
    options.delinquencyGracePeriod = 7 days;
    MatrixCell memory idle = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 221);
    MatrixCell memory active = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 222);
    _authorize(stack, idle, MatrixAlice);
    _authorize(stack, active, MatrixAlice);
    _deposit(stack, idle, MatrixAlice, 1_000e18);
    _deposit(stack, active, MatrixAlice, 1_000e18);
    _borrow(idle, 600e18);
    _borrow(active, 600e18);

    uint256 start = vm.getBlockTimestamp();
    uint256 onset = 14_218_311;
    uint256[7] memory checkpoints = [uint256(1), 19 days, onset - 1, onset + 1, 181 days, 244 days, 351 days];
    for (uint256 i; i < checkpoints.length; ++i) {
      vm.warp(start + checkpoints[i]);
      active.market.updateState();
      if (checkpoints[i] == onset - 1) assertFalse(idle.market.currentState().isDelinquent);
      if (checkpoints[i] == onset + 1) assertEq(idle.market.currentState().timeDelinquent, 1);
    }

    vm.warp(start + 365 days);
    _checkRevolverYear(idle, start, onset);
    _checkRevolverYear(active, start, onset);
  }

  // ┌─ _checkRevolverYear ─────
  function _checkRevolverYear(MatrixCell memory cell, uint256 start, uint256 onset) private {
    MarketState memory projected = cell.market.currentState();
    uint256 balance = cell.market.balanceOf(MatrixAlice);
    vm.assertApproxEqAbs(balance, 1_181_749076055571143198, 1e11, 'independent lender balance');
    vm.assertApproxEqAbs(projected.accruedProtocolFees, 9_338635108585427403, 1e10, 'independent base fees');
    assertTrue(projected.isDelinquent);
    assertEq(projected.timeDelinquent, 365 days - onset);
    cell.market.updateState();
    assertEq(abi.encode(cell.market.previousState()), abi.encode(projected));
    assertEq(cell.market.balanceOf(MatrixAlice), balance);
    assertEq(cell.market.defaultedAt(), start + onset + 97 days);
    cell.market.updateState();
    assertEq(abi.encode(cell.market.previousState()), abi.encode(projected));
  }

  // ┌─ testFuzz_revolverOnsetAndPenaltyAgainstClosedForm ─────
  /// forge-config: default.fuzz.runs = 128
  function testFuzz_revolverOnsetAndPenaltyAgainstClosedForm(
    uint16 spreadSeed,
    uint16 penaltySeed,
    uint32 onsetSeed,
    uint32 checkpointSeed
  )
    external
  {
    ProductionStack memory stack = _deployProductionStack();
    stack.revolvingFactory.updateHooksTemplateFees(stack.hooksTemplates[0], address(this), address(0), 0, 1_000);
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Revolving);
    options.reserveRatioBips = 4_000;
    options.annualInterestUnits = uint16(bound(spreadSeed, 0, 50_000));
    options.delinquencyFeeBips = uint16(bound(penaltySeed, 1, 10_000));
    options.delinquencyGracePeriod = 7 days;
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 226);
    _authorize(stack, cell, MatrixAlice);
    uint256 principal = 1_000e18;
    uint256 draw = 600e18;
    _deposit(stack, cell, MatrixAlice, principal);
    _borrow(cell, draw);

    uint256 fixedSpread = draw * options.annualInterestUnits / 50_000;
    uint256 onset = bound(onsetSeed, 1 days, 180 days);
    uint256 commitment = options.commitmentFeeUnits;
    uint256 before = _referenceIndex(principal, commitment, fixedSpread, onset - 1);
    uint256 at = _referenceIndex(principal, commitment, fixedSpread, onset);
    // the draw leaves cash exactly at the 40% reserve. before penalty, each unit of
    // growth requires 40% reserves plus a 10% fee. set cash halfway between the two seconds.
    stack.asset.mint(address(cell.market), ((before - principal) + (at - principal)) / 4);
    cell.market.updateState();

    uint256 penaltyStart = onset + options.delinquencyGracePeriod;
    uint256 penalizedRate = commitment + uint256(options.delinquencyFeeBips) * 5;
    uint256 supplyAtPenalty = _referenceIndex(principal, commitment, fixedSpread, penaltyStart);
    uint256 penalizedTime = 365 days - penaltyStart;
    uint256 expectedBalance = _referenceIndex(supplyAtPenalty, penalizedRate, fixedSpread, penalizedTime);
    // during penalty the draw earns simple spread. the commitment rate earns its share
    // of the remaining growth, including growth on interest already capitalized.
    uint256 drawInterest = fixedSpread * penalizedTime / 365 days;
    uint256 commitmentInterest = (expectedBalance - supplyAtPenalty - drawInterest) * commitment / penalizedRate;
    uint256 expectedFees = (supplyAtPenalty - principal + drawInterest + commitmentInterest) / 10;

    uint256 start = vm.getBlockTimestamp();
    uint256 checkpoint = bound(checkpointSeed, 1, 365 days - 1);
    uint256 opening = vm.snapshot();
    for (uint256 i; i < 2; ++i) {
      if (i == 1) {
        assertTrue(vm.revertTo(opening));
        vm.warp(start + checkpoint);
        cell.market.updateState();
      }
      vm.warp(start + 365 days);
      cell.market.updateState();
      MarketState memory state = cell.market.previousState();
      assertEq(state.timeDelinquent, 365 days - onset, 'reserve crossing');
      assertEq(cell.market.defaultedAt(), start + penaltyStart + 90 days, 'default time');
      vm.assertApproxEqAbs(cell.market.balanceOf(MatrixAlice), expectedBalance, 1e11, 'lender balance');
      vm.assertApproxEqAbs(state.accruedProtocolFees, expectedFees, 1e10, 'base-rate fee');
    }
  }

  // ┌─ test_longIdleRevolverReachesDrawCapThenEarnsFixedSpread ─────
  /// @dev with 400 live shares and 1,000 drawn, supply compounds at 100% until it reaches
  ///      1,000 after ln(2.5) years. the fixed draw then earns exactly 1,000 per year.
  function test_longIdleRevolverReachesDrawCapThenEarnsFixedSpread() external {
    ProductionStack memory stack = _deployProductionStack();
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Revolving);
    options.annualInterestUnits = 50_000;
    options.commitmentFeeUnits = 0;
    options.delinquencyFeeBips = 0;
    options.reserveRatioBips = 0;
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 223);
    _authorize(stack, cell, MatrixAlice);
    _deposit(stack, cell, MatrixAlice, 1_000e18);
    _borrow(cell, 1_000e18);
    stack.asset.mint(address(cell.market), 600e18);
    vm.prank(MatrixAlice);
    cell.market.queueWithdrawalScaled(600e18);
    assertEq(cell.market.totalSupply(), 400e18);
    vm.warp(vm.getBlockTimestamp() + 20 * 365 days);
    uint256 expected = 20_083_709268125844934816;
    vm.assertApproxEqAbs(cell.market.balanceOf(MatrixAlice), expected, 1e11);
    cell.market.updateState();
    vm.assertApproxEqAbs(cell.market.totalSupply(), expected, 1e11);
  }

  // ┌─ test_revolvingSpreadUsesExactSupplyAtAssetPrecision ─────
  function test_revolvingSpreadUsesExactSupplyAtAssetPrecision() external {
    ProductionStack memory stack = _deployProductionStack();
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Revolving);
    options.annualInterestUnits = 50_000;
    options.commitmentFeeUnits = 0;
    options.delinquencyFeeBips = 0;
    options.reserveRatioBips = 0;
    MatrixCell memory cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 224);
    _authorize(stack, cell, MatrixAlice);
    _deposit(stack, cell, MatrixAlice, 1_000e6);
    _borrow(cell, 600e6);
    uint256 start = vm.getBlockTimestamp();
    // supply has a 0.4916-atom fraction here. rounding the divisor would overpay the fixed spread.
    vm.warp(start + 19);
    cell.market.updateState();
    uint256 duration = 5 * 365 days + 19;
    vm.warp(start + duration);
    uint256 expectedIndex = 1e27 + 6e26 * duration / 365 days;
    uint256 index = cell.market.scaleFactor();
    assertTrue(index <= expectedIndex);
    vm.assertApproxEqAbs(index, expectedIndex, 10);
    assertEq(cell.market.balanceOf(MatrixAlice), (1_000e6 * expectedIndex + 5e26) / 1e27);
  }

  // ░░▒▒▓▓██ [ YIELD CROSSOVER ] ──────────────────────────────────────────────

  // ┌─ test_largeBalanceYieldCrossoverPinsStandardAndRevolvingEconomics ─────
  function test_largeBalanceYieldCrossoverPinsStandardAndRevolvingEconomics() external {
    ProductionStack memory stack = _deployProductionStack();

    _assertYieldOrdering(stack, 13_000_000e18, false, 210);
    _assertYieldOrdering(stack, ProductionDraw, true, 211);
    _assertYieldOrdering(stack, 123_500_000e18, true, 212);
  }

  // ┌─ _assertYieldOrdering ─────
  function _assertYieldOrdering(ProductionStack memory stack, uint256 draw, bool revolvingWins, uint96 nonce) private {
    MatrixOptions memory standardOptions = _productionOptions(MatrixMarketKind.Standard);
    MatrixOptions memory revolvingOptions = _productionOptions(MatrixMarketKind.Revolving);
    standardOptions.reserveRatioBips = 0;
    revolvingOptions.reserveRatioBips = 0;
    standardOptions.delinquencyFeeBips = 0;
    revolvingOptions.delinquencyFeeBips = 0;

    MatrixCell memory standard = _deployMatrixCell(stack, standardOptions, MatrixBorrower, MatrixBorrower, nonce);
    MatrixCell memory revolving = _deployMatrixCell(stack, revolvingOptions, MatrixBorrower, MatrixBorrower, nonce);
    _authorize(stack, standard, MatrixAlice);
    _authorize(stack, revolving, MatrixAlice);
    _deposit(stack, standard, MatrixAlice, ProductionCapacity);
    _deposit(stack, revolving, MatrixAlice, ProductionCapacity);
    _approveBorrower(stack, standard, ProductionCapacity);
    _approveBorrower(stack, revolving, ProductionCapacity);
    _borrow(standard, draw);
    _borrow(revolving, draw);

    uint256 target = vm.getBlockTimestamp() + 30 days;
    uint256 expectedStandard = _expectedScaleFactorAt(standard, target);
    uint256 expectedRevolving = _expectedScaleFactorAt(revolving, target);
    vm.warp(target);
    standard.market.updateState();
    revolving.market.updateState();
    vm.assertApproxEqAbs(
      standard.market.scaleFactor(), expectedStandard, expectedStandard / 1e11, 'standard yield oracle'
    );
    vm.assertApproxEqAbs(
      revolving.market.scaleFactor(), expectedRevolving, expectedRevolving / 1e11, 'revolving yield oracle'
    );

    if (revolvingWins) {
      assertTrue(expectedRevolving > expectedStandard, 'revolving should win');
    } else {
      assertTrue(expectedRevolving < expectedStandard, 'standard should win');
    }
  }

  // ░░▒▒▓▓██ [ ECONOMIC CONFIGURATION ] ───────────────────────────────────────

  // ┌─ _productionOptions ─────
  function _productionOptions(MatrixMarketKind marketKind) private pure returns (MatrixOptions memory options) {
    options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, marketKind);
    options.maxTotalSupply = uint128(ProductionCapacity);
    options.annualInterestUnits = 4_250;
    options.delinquencyFeeBips = 500;
    options.delinquencyGracePeriod = 48 hours;
    options.withdrawalBatchDuration = 24 hours;
    options.reserveRatioBips = 2_000;
    options.commitmentFeeUnits = 2_000;
  }
}
