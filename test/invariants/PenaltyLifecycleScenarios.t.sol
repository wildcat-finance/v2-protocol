// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // PenaltyLifecycleScenarios.t
//  \ ^ /   Penalty cutoff, observed cure, allocation, and closure scenarios.
//    V
//
//  FIXTURE
//  setUp()
//
//  PENALTY TIMELINE
//  testFuzz_penaltyCureAtCutoffAndOneSecondLate(...)
//  testFuzz_observedCureOnlyDelaysDefaultByRecoveredTime(...)
//
//  QUEUE ALLOCATION AND DRAIN
//  test_idleQueueAllocationMatchesOracle()
//  test_donationAndPendingPaymentCanDrainAfterScheduledClosure()
// ═════

import { PenaltyLifecycleFixture } from './LifecycleFixture.sol';
import { WildcatMarket } from 'src/market/WildcatMarket.sol';
import { MarketState } from 'src/libraries/MarketState.sol';

// ┌─ PenaltyLifecycleScenariosTest ────────────────────────────────────────────
contract PenaltyLifecycleScenariosTest is PenaltyLifecycleFixture {
  // ░░▒▒▓▓██ [ FIXTURE ] ──────────────────────────────────────────────────────

  // ┌─ setUp ─────
  function setUp() external {
    _setupPenaltyLifecycle();
  }

  // ░░▒▒▓▓██ [ PENALTY TIMELINE ] ─────────────────────────────────────────────

  // ┌─ testFuzz_penaltyCureAtCutoffAndOneSecondLate ─────
  function testFuzz_penaltyCureAtCutoffAndOneSecondLate(uint8 cell, bool late, bool process) external {
    uint256 i = uint256(cell) % MatrixSize;
    WildcatMarket market = WildcatMarket(lifecycle.marketAt(i));
    uint256 cutoff = lifecycle.penaltyCutoff(i);
    assertTrue(cutoff > vm.getBlockTimestamp(), 'active penalty run');
    vm.warp(cutoff + (late ? 1 : 0));
    lifecycle.checkpoint(i);
    lifecycle.fund(i, 4, 1, process);
    assertEq(market.defaultedAt(), late ? cutoff : 0, 'inclusive penalty cutoff');
    assertFalse(market.previousState().isClosed, 'default does not close');
    assertEq(market.reserveRatioBips(), 2_000, 'no accelerated repayment');
    assertEq(market.annualInterestUnits(), 5_000, 'no rate change');
    lifecycle.queueWithdrawal(0, 1e18);
    _assertLifecycle();
  }

  // ┌─ testFuzz_observedCureOnlyDelaysDefaultByRecoveredTime ─────
  function testFuzz_observedCureOnlyDelaysDefaultByRecoveredTime(uint8 cell) external {
    uint256 i = uint256(cell) % MatrixSize;
    WildcatMarket market = WildcatMarket(lifecycle.marketAt(i));
    uint256 oldCutoff = lifecycle.penaltyCutoff(i);
    vm.warp(oldCutoff);
    lifecycle.checkpoint(i);
    uint256 economicTimer = market.previousState().timeDelinquent;
    lifecycle.fund(i, 4, 0, false);
    assertEq(market.previousState().timeDelinquent, economicTimer, 'economic timer retained');
    assertEq(lifecycle.penaltyCutoff(i), 0, 'healthy tracker is decaying');
    vm.warp(oldCutoff + 1);
    lifecycle.checkpoint(i);
    assertTrue(market.previousState().isDelinquent, 'interest creates a new shortfall');
    uint256 newCutoff = lifecycle.penaltyCutoff(i);
    assertEq(market.previousState().timeDelinquent, economicTimer - 1, 'one second of recovery');
    assertEq(newCutoff, oldCutoff + 2, 'one healthy second decays instead of accruing');
    assertEq(market.defaultedAt(), 0, 'recovered second has not been used yet');
    vm.warp(newCutoff);
    lifecycle.checkpoint(i);
    assertEq(market.defaultedAt(), 0, 'exact tracker threshold is inclusive');
    vm.warp(newCutoff + 1);
    lifecycle.checkpoint(i);
    assertEq(market.defaultedAt(), newCutoff, 'resumed tracker default');
    lifecycle.fund(i, 1, 1, false);
    assertEq(market.defaultedAt(), newCutoff, 'cure cannot clear default');
    assertFalse(market.isClosed(), 'fully funded before date or without terms');
    _assertLifecycle();
  }

  // ░░▒▒▓▓██ [ QUEUE ALLOCATION AND DRAIN ] ───────────────────────────────────

  // ┌─ test_idleQueueAllocationMatchesOracle ─────
  function test_idleQueueAllocationMatchesOracle() external {
    lifecycle.advance(13367, 13832, 31);
    lifecycle.queueFullWithdrawal(10360);
    for (uint256 i; i < MatrixSize; ++i) {
      (MarketState memory expected, MarketState memory actual) = lifecycle.viewStates(i);
      assertEq(expected.scaledTotalSupply, actual.scaledTotalSupply, 'scaled supply preview');
      assertEq(expected.scaledPendingWithdrawals, actual.scaledPendingWithdrawals, 'pending preview');
      assertEq(expected.normalizedUnclaimedWithdrawals, actual.normalizedUnclaimedWithdrawals, 'allocated preview');
      assertEq(abi.encode(expected), abi.encode(actual), 'full preview');
    }
    _assertLifecycle();
  }

  // ┌─ test_donationAndPendingPaymentCanDrainAfterScheduledClosure ─────
  function test_donationAndPendingPaymentCanDrainAfterScheduledClosure() external {
    lifecycle.advance(5, 0, 1);
    lifecycle.advance(3, 3, 14 days);
    lifecycle.sanctionLender(0);
    lifecycle.nukeFromOrbit(0);
    lifecycle.donate(2, 2, 86);
    _assertLifecycle();
    uint256 snapshot = vm.snapshot();
    lifecycle.fund(2, 1, 0, false);
    WildcatMarket market = WildcatMarket(lifecycle.marketAt(2));
    MarketState memory state = market.previousState();
    assertTrue(state.isClosed, 'carry makes the debt quote sufficient for closure');
    assertTrue(market.totalAssets() >= state.totalDebts(), 'every remaining liability is backed');
    _assertLifecycle();
    assertTrue(vm.revertTo(snapshot), 'restore the liveness regression');
    _finishLifecycle('donation-rounding-regression');
  }
}
