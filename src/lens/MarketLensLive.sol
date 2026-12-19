// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // MarketLensLive
//  \ ^ /   Compact accrued-state and lender queries.
//    V
//
//  SETUP
//  constructor(...)
//
//  LIVE MARKET DATA
//  getMarketsLiveDataV2(...)
//  getMarketsLiveDataWithLenderStatusV2(...)
//
//  SCHEDULED REPAYMENT
//  getScheduledRepaymentQuote(...)
//  _baseRateSeconds(...)
//  _penaltySeconds(...)
//  _growthFactor(...)
//  _feeBound(...)
// ═════

import '../IHooksFactory.sol';
import '../interfaces/IWildcatMarketRevolving.sol';
import '../libraries/MathUtils.sol';
import '../market/WildcatMarket.sol';
import './MarketLiveData.sol';
import './interfaces/IMarketLensLive.sol';

// ┌─ MarketLensLive ───────────────────────────────────────────────────────────
/// @title compact live market lens helper
///
/// @notice return accrued accounting state without building the full hooks and configuration
///         tuple.
contract MarketLensLive is IMarketLensLive {
  using MathUtils for uint256;

  /// @notice ArchController configured for this helper.
  WildcatArchController public immutable archController;

  /// @notice default hooks factory configured for this helper.
  IHooksFactory public immutable hooksFactory;

  // ░░▒▒▓▓██ [ SETUP ] ────────────────────────────────────────────────────────

  // ┌─ constructor ─────
  constructor(address _archController, address _hooksFactory) {
    archController = WildcatArchController(_archController);
    hooksFactory = IHooksFactory(_hooksFactory);
  }

  // ░░▒▒▓▓██ [ LIVE MARKET DATA ] ─────────────────────────────────────────────

  // ┌─ getMarketsLiveDataV2 ─────
  function getMarketsLiveDataV2(address[] calldata markets) external view returns (MarketLiveDataV2_5[] memory data) {
    data = new MarketLiveDataV2_5[](markets.length);
    for (uint256 i; i < markets.length; i++) {
      data[i].fill(WildcatMarket(markets[i]));
    }
  }

  // ┌─ getMarketsLiveDataWithLenderStatusV2 ─────
  function getMarketsLiveDataWithLenderStatusV2(
    address lender,
    address[] calldata markets
  )
    external
    view
    returns (MarketLiveDataWithLenderStatusV2_5[] memory data)
  {
    data = new MarketLiveDataWithLenderStatusV2_5[](markets.length);
    for (uint256 i; i < markets.length; i++) {
      data[i].fill(WildcatMarket(markets[i]), lender);
    }
  }

  // ░░▒▒▓▓██ [ SCHEDULED REPAYMENT ] ──────────────────────────────────────────

  // ┌─ getScheduledRepaymentQuote ─────
  /// @inheritdoc IMarketLensLive
  function getScheduledRepaymentQuote(
    address market,
    uint256 repayBy
  )
    external
    view
    returns (uint256 targetAssets, uint256 repaymentAmount)
  {
    WildcatMarket target = WildcatMarket(market);
    if (MarketAccountingReader.rateScale(target) != 1) revert RepaymentQuoteUnavailable();
    uint256 date = target.repaymentDate();
    if (date <= block.timestamp || repayBy < block.timestamp || repayBy > date) revert RepaymentQuoteUnavailable();

    // a same-block repayment uses the accrued state. a later one replays from the last
    // write, including any batch the view would already pay.
    MarketState memory state = repayBy == block.timestamp ? target.currentState() : target.previousState();
    if (state.isClosed) revert RepaymentQuoteUnavailable();
    uint256 assets = target.totalAssets();
    targetAssets = state.totalDebts();
    uint256 supply = uint256(state.scaledTotalSupply).mulDivUp(state.scaleFactor, RAY);
    if (supply != 0) {
      uint256 term = date - state.lastInterestAccruedTimestamp;
      uint256 base = _baseRateSeconds(target, state, supply, targetAssets.satSub(assets), term, date - repayBy);
      uint256 rateSeconds = base;
      uint256 penalty = target.delinquencyFeeBips() * RATE_UNITS_PER_BIP;
      // without interest a healthy market with a clear tracker can't fall behind.
      if (penalty != 0 && (base != 0 || state.isDelinquent || state.timeDelinquent != 0)) {
        rateSeconds += penalty * _penaltySeconds(target, state, repayBy, date);
      }
      uint256 factor = _growthFactor(rateSeconds);
      if (uint256(state.scaleFactor).mulDivUp(factor, RAY) > type(uint112).max) revert RepaymentQuoteUnavailable();

      // only live shares earn interest. totalDebts already includes the withdrawal carry,
      // funded claims and accrued fees. settling shares can only reduce future interest.
      uint256 interest = supply.mulDivUp(factor - RAY, RAY);
      targetAssets += interest;
      if (base != 0 && state.protocolFeeBips != 0) targetAssets += _feeBound(state, term, supply, interest);
    }
    repaymentAmount = targetAssets.satSub(assets);
  }

  // ┌─ _baseRateSeconds ─────
  /// @dev bound the integrated nominal rate in 20 ppm units times seconds. keep all opening
  ///      shares earning. on that supply, utilization can only fall without new draws.
  function _baseRateSeconds(
    WildcatMarket market,
    MarketState memory state,
    uint256 supply,
    uint256 shortfall,
    uint256 term,
    uint256 fundedTime
  )
    private
    view
    returns (uint256)
  {
    (bool revolving, uint256 commitment) = OptionalDataLib.readWord(
      address(market), abi.encodeWithSelector(IWildcatMarketRevolving.commitmentFeeUnits.selector)
    );
    uint256 rate = state.annualInterestUnits;
    if (!revolving) return rate * term;

    uint256 drawn = IWildcatMarketRevolving(address(market)).drawnAmount();
    // full funding pays off the draw unless donations already covered some debt. those
    // donations never reduced principal, so allow the remaining spread through maturity.
    uint256 residual = drawn.satSub(shortfall);
    return commitment * term + (rate * (term - fundedTime)).mulDivUp(drawn.min(supply), supply)
      + (rate * fundedTime).mulDivUp(residual.min(supply), supply);
  }

  // ┌─ _penaltySeconds ─────
  function _penaltySeconds(
    WildcatMarket market,
    MarketState memory state,
    uint256 repayBy,
    uint256 date
  )
    private
    view
    returns (uint256)
  {
    uint256 grace = market.delinquencyGracePeriod();
    uint256 elapsed = block.timestamp - state.lastInterestAccruedTimestamp;
    uint256 timer = elapsed == 0 ? state.timeDelinquent : market.currentState().timeDelinquent;
    // with fixed cash the tracker can decay then rise. excess at the two ends covers
    // both stretches. an expiry can cure a shortfall and split the interval in two.
    uint256 opening = state.timeDelinquent;
    uint256 past = opening.satSub(grace) + timer.satSub(grace);
    if (state.hasPendingExpiredBatch()) {
      // the timer at expiry is an endpoint on both sides. it moves at most one per second.
      uint256 expiry = state.pendingWithdrawalExpiry;
      uint256 peak = (opening + expiry - state.lastInterestAccruedTimestamp).min(timer + block.timestamp - expiry);
      past += 2 * peak.satSub(grace);
    }
    // allow delinquency until funding, then charge the whole remaining penalty tail.
    uint256 delay = repayBy - block.timestamp;
    uint256 excess = (timer + delay).satSub(grace);
    return elapsed.min(past) + delay.min(excess) + (date - repayBy).min(excess);
  }

  // ┌─ _growthFactor ─────
  /// @dev (1 - x/n)^(-n) bounds exp(x) from above. round up at each step. 32 squarings
  ///      keep the bound tight without depending on the market's checkpoint schedule.
  function _growthFactor(uint256 rateSeconds) private pure returns (uint256 factor) {
    if (rateSeconds == 0) return RAY;
    uint256 year = RATE_SCALE * SECONDS_IN_365_DAYS;
    if (rateSeconds >= 16 * year) revert RepaymentQuoteUnavailable();
    uint256 step = rateSeconds.mulDivUp(RAY, year << 32);
    factor = RAY.mulDivUp(RAY, RAY - step);
    for (uint256 i; i < 32; ++i) {
      factor = factor.mulDivUp(factor, RAY);
    }
  }

  // ┌─ _feeBound ─────
  function _feeBound(
    MarketState memory state,
    uint256 term,
    uint256 supply,
    uint256 interest
  )
    private
    pure
    returns (uint256 fees)
  {
    // allow a half ray unit in each inner product and a half asset atom in the final
    // product per segment. at most one positive segment fits per second. rounding to
    // the nearest atom also can't more than double a fee, even on tiny markets.
    fees = interest.mulDivUp(state.protocolFeeBips, BIP);
    fees += term.mulDivUp(uint256(state.scaledTotalSupply) + supply + interest, 2 * RAY);
    fees += fees.min((term + 1) / 2);
    if (fees + state.accruedProtocolFees > type(uint128).max) revert RepaymentQuoteUnavailable();
  }
}
