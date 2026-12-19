// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // IMarketLensLive
//  \ ^ /   Compact accrued-state and lender query surface.
//    V
//
//  LIVE MARKET DATA
//  getMarketsLiveDataV2(...)
//  getMarketsLiveDataWithLenderStatusV2(...)
//
//  SCHEDULED REPAYMENT
//  getScheduledRepaymentQuote(...)
// ═════

import '../MarketLiveData.sol';

// ┌─ IMarketLensLive ──────────────────────────────────────────────────────────
/// @title compact live market lens reads
///
/// @notice current accounting data without the heavier static configuration and hooks metadata.
interface IMarketLensLive {
  /// @dev the market, funding window, or projected accounting is outside the supported range.
  error RepaymentQuoteUnavailable();

  // ░░▒▒▓▓██ [ LIVE MARKET DATA ] ─────────────────────────────────────────────

  // ┌─ getMarketsLiveDataV2 ─────
  /// @notice return accrued accounting, lifecycle, and liquidity for each market in input order.
  ///
  /// @dev lifecycle.defaultedAt is committed storage; accrued views do not record default.
  function getMarketsLiveDataV2(address[] calldata markets) external view returns (MarketLiveDataV2_5[] memory data);

  // ┌─ getMarketsLiveDataWithLenderStatusV2 ─────
  /// @notice return compact accrued state plus `lender` status for each market.
  function getMarketsLiveDataWithLenderStatusV2(
    address lender,
    address[] calldata markets
  )
    external
    view
    returns (MarketLiveDataWithLenderStatusV2_5[] memory data);

  // ░░▒▒▓▓██ [ SCHEDULED REPAYMENT ] ──────────────────────────────────────────

  // ┌─ getScheduledRepaymentQuote ─────
  /// @notice quote a prepayment for automatic closure at the scheduled repayment date.
  ///
  /// @dev assumes unchanged terms and no further balance changes beyond this repayment and
  ///      ordinary checkpoints. call `repay(repaymentAmount)` by `repayBy`. if zero, checkpoint
  ///      any direct transfer with `updateState()`. recover surplus after closure.
  ///
  /// @param market  open v2.5.11 market with a future repayment date.
  /// @param repayBy latest funding timestamp, from now through the repayment date inclusive.
  ///
  /// @return targetAssets    conservative total underlying balance, in asset atoms.
  /// @return repaymentAmount additional underlying to send, in asset atoms.
  function getScheduledRepaymentQuote(
    address market,
    uint256 repayBy
  )
    external
    view
    returns (uint256 targetAssets, uint256 repaymentAmount);
}
