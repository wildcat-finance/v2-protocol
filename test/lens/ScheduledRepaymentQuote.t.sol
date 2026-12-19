// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // ScheduledRepaymentQuote.t
//  \ ^ /   Prefunding through the live lens and settling on production markets.
//    V
//
//  FIXTURE
//  setUp()
//  _open(...)
//  _assertClosed(...)
//
//  SCHEDULED REPAYMENT
//  test_oneAtomChangesClosure()
//  test_checkpointFeeRounding()
//  test_revolverRetainsDonationBackedPrincipal()
//  test_fundedClaimsAndSurplus()
//  test_idleExpiryPreservesFundedClaims()
//  testFuzz_repayByWithPenaltyRecovery(...)
//  test_unavailableQuotes()
// ═════

import { MockERC20 } from 'solmate/test/utils/mocks/MockERC20.sol';
import { MarketLensLive } from 'src/lens/MarketLensLive.sol';
import { IMarketLensLive } from 'src/lens/interfaces/IMarketLensLive.sol';
import { IWildcatMarketRevolving } from 'src/interfaces/IWildcatMarketRevolving.sol';
import { ProductionMatrixFixture } from '../shared/ProductionMatrixFixture.sol';

// ┌─ ScheduledRepaymentQuoteTest ──────────────────────────────────────────────
contract ScheduledRepaymentQuoteTest is ProductionMatrixFixture {
  ProductionStack internal stack;
  MarketLensLive internal lens;

  // ░░▒▒▓▓██ [ FIXTURE ] ──────────────────────────────────────────────────────

  // ┌─ setUp ─────
  function setUp() external {
    stack = _deployProductionStack();
    stack.asset = MockERC20(
      _deployCode('lib/solmate/src/test/utils/mocks/MockERC20.sol:MockERC20', abi.encode('USD', 'USD', uint8(6)))
    );
    lens = MarketLensLive(
      _deployCode('src/lens/MarketLensLive.sol:MarketLensLive', abi.encode(stack.archController, stack.standardFactory))
    );
  }

  // ┌─ _open ─────
  function _open(
    MatrixOptions memory options,
    uint256 principal,
    uint256 draw
  )
    private
    returns (MatrixCell memory cell)
  {
    cell = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 1);
    _authorize(stack, cell, MatrixAlice);
    _deposit(stack, cell, MatrixAlice, principal);
    if (draw != 0) _borrow(cell, draw);
    _approveBorrower(stack, cell, principal * 4);
  }

  // ┌─ _assertClosed ─────
  function _assertClosed(MatrixCell memory cell) private {
    vm.warp(uint256(cell.options.repaymentDate) + 1);
    cell.market.updateState();
    assertTrue(cell.market.isClosed(), 'closed at repayment');
    assertEq(cell.market.defaultedAt(), 0, 'no permanent default');
    assertTrue(cell.market.totalAssets() >= cell.market.totalDebts(), 'all claims covered');
  }

  // ░░▒▒▓▓██ [ SCHEDULED REPAYMENT ] ──────────────────────────────────────────

  // ┌─ test_oneAtomChangesClosure ─────
  function test_oneAtomChangesClosure() external {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    uint256 date = vm.getBlockTimestamp() + 365 days;
    options.repaymentDate = uint32(date);
    options.annualInterestUnits = 4_765;
    options.delinquencyFeeBips = 0;
    MatrixCell memory cell = _open(options, 25_000_000e6, 12_500_000e6);
    vm.warp(date - 14 days);
    cell.market.updateState();
    uint256 opening = vm.snapshot();
    vm.warp(date);
    uint256 idleDebt = cell.market.totalDebts();
    assertEq(idleDebt, 27_499_720_056_804);
    assertTrue(vm.revertTo(opening));

    // one extra checkpoint moves the debt across a rounding boundary.
    _repay(cell, idleDebt - cell.market.totalAssets());
    vm.warp(date - 7 days);
    cell.market.updateState();
    vm.warp(date);
    assertEq(cell.market.totalDebts(), idleDebt + 1);
    vm.warp(date + 1);
    cell.market.updateState();
    assertEq(cell.market.defaultedAt(), date);
    assertTrue(vm.revertTo(opening));

    (uint256 target, uint256 amount) = lens.getScheduledRepaymentQuote(address(cell.market), vm.getBlockTimestamp());
    assertTrue(target > idleDebt && target <= idleDebt + 10, 'conservative within ten atoms');
    assertEq(amount, target - cell.market.totalAssets());
    _repay(cell, amount);
    vm.warp(date - 7 days);
    cell.market.updateState();
    _assertClosed(cell);
  }

  // ┌─ test_checkpointFeeRounding ─────
  function test_checkpointFeeRounding() external {
    stack.standardFactory.updateHooksTemplateFees(stack.hooksTemplates[0], address(this), address(0), 0, 1_000);
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    uint256 start = vm.getBlockTimestamp();
    options.repaymentDate = uint32(start + 64);
    MatrixCell memory cell = _open(options, 1_600e6, 800e6);
    (, uint256 amount) = lens.getScheduledRepaymentQuote(address(cell.market), start);
    _repay(cell, amount);
    // each second earns just over half a fee atom. charging 64 times rounds up 64 times.
    for (uint256 i = 1; i < 64; ++i) {
      vm.warp(start + i);
      cell.market.updateState();
    }
    _assertClosed(cell);
    assertEq(cell.market.accruedProtocolFees(), 64);
  }

  // ┌─ test_revolverRetainsDonationBackedPrincipal ─────
  function test_revolverRetainsDonationBackedPrincipal() external {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Revolving);
    uint256 start = vm.getBlockTimestamp();
    options.commitmentFeeUnits = 0;
    options.repaymentDate = uint32(start + 30 days);
    MatrixCell memory cell = _open(options, 1_000e6, 800e6);
    stack.asset.mint(address(cell.market), 500e6);
    (, uint256 amount) = lens.getScheduledRepaymentQuote(address(cell.market), start + 60);
    vm.warp(start + 60);
    _repay(cell, amount);
    assertTrue(IWildcatMarketRevolving(address(cell.market)).drawnAmount() > 0);
    _assertClosed(cell);
  }

  // ┌─ test_fundedClaimsAndSurplus ─────
  function test_fundedClaimsAndSurplus() external {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    options.repaymentDate = uint32(vm.getBlockTimestamp() + 7 days);
    options.annualInterestUnits = 0;
    MatrixCell memory cell = _open(options, 100e6, 0);
    vm.prank(MatrixAlice);
    cell.market.queueWithdrawal(40e6);
    stack.asset.mint(address(cell.market), 1e6);
    (uint256 target, uint256 amount) = lens.getScheduledRepaymentQuote(address(cell.market), options.repaymentDate);
    assertEq(target, 100e6);
    assertEq(amount, 0);
    cell.market.updateState();
    _assertClosed(cell);
    vm.prank(MatrixBorrower);
    cell.market.rescueTokens(address(stack.asset));
    assertEq(cell.market.totalAssets(), 100e6, 'funded claims remain reserved');
  }

  // ┌─ test_idleExpiryPreservesFundedClaims ─────
  function test_idleExpiryPreservesFundedClaims() external {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    uint256 start = vm.getBlockTimestamp();
    options.repaymentDate = uint32(start + 30 days);
    MatrixCell memory cell = _open(options, 100e6, 0);
    vm.prank(MatrixAlice);
    cell.market.queueWithdrawal(40e6);
    vm.warp(start + 14 days);
    uint256 repayBy = vm.getBlockTimestamp() + 60;
    (uint256 target, uint256 amount) = lens.getScheduledRepaymentQuote(address(cell.market), repayBy);
    // ceil(40e6 + 60e6 * exp(0.10 * 30/365)). the expiry incurred no penalty.
    assertEq(target, 100_495_183);
    vm.warp(repayBy);
    _repay(cell, amount);
    _assertClosed(cell);
  }

  // ┌─ testFuzz_repayByWithPenaltyRecovery ─────
  /// forge-config: default.fuzz.runs = 128
  function testFuzz_repayByWithPenaltyRecovery(
    bool revolving,
    uint16 rate,
    uint16 commitment,
    uint32 delaySeed
  )
    external
  {
    MatrixMarketKind kind = revolving ? MatrixMarketKind.Revolving : MatrixMarketKind.Standard;
    _factoryFor(stack, kind).updateHooksTemplateFees(stack.hooksTemplates[0], address(this), address(0), 0, 1_000);
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, kind);
    uint256 start = vm.getBlockTimestamp();
    options.repaymentDate = uint32(start + 30 days);
    options.annualInterestUnits = uint16(bound(rate, 1, 50_000));
    options.commitmentFeeUnits = uint16(bound(commitment, 0, 50_000));
    MatrixCell memory cell = _open(options, 1_000_000e6, 800_000e6);
    vm.warp(start + 3 days);
    uint256 repayBy = vm.getBlockTimestamp() + bound(delaySeed, 0, 1 days);
    (, uint256 amount) = lens.getScheduledRepaymentQuote(address(cell.market), repayBy);
    cell.market.updateState();
    vm.warp(repayBy);
    _repay(cell, amount);
    assertFalse(cell.market.previousState().isDelinquent);
    vm.warp(start + 10 days);
    cell.market.updateState();
    _assertClosed(cell);
  }

  // ┌─ test_unavailableQuotes ─────
  function test_unavailableQuotes() external {
    MatrixOptions memory options = _defaultMatrixOptions(MatrixHooksKind.OpenTerm, MatrixMarketKind.Standard);
    uint256 start = vm.getBlockTimestamp();
    MatrixCell memory unscheduled = _deployMatrixCell(stack, options, MatrixBorrower, MatrixBorrower, 0);
    vm.expectRevert(IMarketLensLive.RepaymentQuoteUnavailable.selector);
    lens.getScheduledRepaymentQuote(address(unscheduled.market), start);
    options.repaymentDate = uint32(start + 1 days);
    MatrixCell memory cell = _open(options, 100e6, 0);
    vm.expectRevert(IMarketLensLive.RepaymentQuoteUnavailable.selector);
    lens.getScheduledRepaymentQuote(address(cell.market), start - 1);
    vm.expectRevert(IMarketLensLive.RepaymentQuoteUnavailable.selector);
    lens.getScheduledRepaymentQuote(address(cell.market), start + 1 days + 1);
    _close(cell);
    vm.expectRevert(IMarketLensLive.RepaymentQuoteUnavailable.selector);
    lens.getScheduledRepaymentQuote(address(cell.market), start);
  }
}
