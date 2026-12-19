// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // MarketLiveData
//  \ ^ /   Compact accrued accounting and optional lender status.
//    V
//
//  LIVE MARKET DATA
//  fill(...)
//  fill(...)
// ═════

import './MarketAccountingReader.sol';

import '../market/WildcatMarket.sol';
import './LenderAccountData.sol';
import './MarketData.sol';

using MarketLiveDataLib for MarketLiveDataV2_5 global;
using MarketLiveDataLib for MarketLiveDataWithLenderStatusV2_5 global;

/// @notice compact current accounting state for a v2.5 market.
///
/// @dev omits expensive static configuration, hook metadata, and unpaid-batch enumeration.
struct MarketLiveDataV2_5 {
  address market;
  bool isClosed;
  uint256 protocolFeeBips;
  uint256 reserveRatioBips;
  uint256 annualInterestBips;
  uint256 scaleFactor;
  uint256 totalSupply;
  uint256 maxTotalSupply;
  uint256 scaledTotalSupply;
  uint256 totalAssets;

  /// @dev uncollected accrued protocol fees. the field name is retained for ABI stability.
  uint256 lastAccruedProtocolFees;
  uint256 normalizedUnclaimedWithdrawals;
  uint256 scaledPendingWithdrawals;

  /// @dev current batch key, or a stored batch fully released by the accrued view before a write.
  uint256 pendingWithdrawalExpiry;
  bool isDelinquent;
  uint256 timeDelinquent;
  uint256 lastInterestAccruedTimestamp;
  uint256 coverageLiquidity;
  OptionalUintDataV2_5 commitmentFeeUnits;
  OptionalUintDataV2_5 drawnAmount;
  MarketLifecycleData lifecycle;
  MarketLiquidityData liquidity;
  uint256 annualInterestUnits;
}

/// @notice compact market state paired with one lender's current status.
struct MarketLiveDataWithLenderStatusV2_5 {
  MarketLiveDataV2_5 market;
  LenderAccountData lenderStatus;
}

// ┌─ MarketLiveDataLib ────────────────────────────────────────────────────────
/// @notice fillers for compact live market reads.
library MarketLiveDataLib {
  // ░░▒▒▓▓██ [ LIVE MARKET DATA ] ─────────────────────────────────────────────

  // ┌─ fill ─────
  /// @notice fill accounting state using the market's accrued `currentState()` view.
  function fill(MarketLiveDataV2_5 memory data, WildcatMarket market) internal view {
    data.market = address(market);

    MarketState memory state = MarketAccountingReader.currentState(market);
    uint256 rateScale = MarketAccountingReader.rateScale(market);
    data.isClosed = state.isClosed;
    data.protocolFeeBips = state.protocolFeeBips;
    data.reserveRatioBips = state.reserveRatioBips;
    data.annualInterestUnits = state.annualInterestUnits * rateScale;
    data.annualInterestBips = data.annualInterestUnits / RATE_UNITS_PER_BIP;
    data.scaleFactor = state.scaleFactor;
    data.totalSupply = state.totalSupply();
    data.maxTotalSupply = state.maxTotalSupply;
    data.scaledTotalSupply = state.scaledTotalSupply;
    data.totalAssets = market.totalAssets();
    data.lastAccruedProtocolFees = state.accruedProtocolFees;
    data.normalizedUnclaimedWithdrawals = state.normalizedUnclaimedWithdrawals;
    data.scaledPendingWithdrawals = state.scaledPendingWithdrawals;
    data.pendingWithdrawalExpiry = state.pendingWithdrawalExpiry;
    data.isDelinquent = state.isDelinquent;
    data.timeDelinquent = state.timeDelinquent;
    data.lastInterestAccruedTimestamp = state.lastInterestAccruedTimestamp;

    if (state.pendingWithdrawalExpiry == 0) {
      uint32 expiredBatchExpiry = MarketAccountingReader.previousState(market).pendingWithdrawalExpiry;
      if (expiredBatchExpiry > 0) {
        WithdrawalBatch memory expiredBatch = MarketAccountingReader.withdrawalBatch(market, expiredBatchExpiry);
        if (expiredBatch.scaledTotalAmount == expiredBatch.scaledAmountBurned) {
          data.pendingWithdrawalExpiry = expiredBatchExpiry;
        }
      }
    }

    // preserve the target generation's accounting and rounding rules.
    data.coverageLiquidity = market.coverageLiquidity();
    MarketDataLib.fillCommitmentFee(data.commitmentFeeUnits, market, rateScale);
    MarketDataLib._tryFillOptionalUint(data.drawnAmount, address(market), MarketDataLib._DRAWN_AMOUNT_SELECTOR);
    // stored principal is cleared when a market write commits the projected closure.
    if (data.isClosed) data.drawnAmount.value = 0;
    data.lifecycle.fill(market, data.isClosed);
    data.liquidity.fill(market, data.isClosed, data.totalAssets);
  }

  // ┌─ fill ─────
  function fill(MarketLiveDataWithLenderStatusV2_5 memory data, WildcatMarket market, address lender) internal view {
    data.market.fill(market);
    data.lenderStatus.fill(market, lender);
  }
}
