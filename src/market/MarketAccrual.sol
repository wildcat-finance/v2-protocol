// SPDX-License-Identifier: Apache-2.0 WITH LicenseRef-Commons-Clause-1.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // MarketAccrual
//  \ ^ /   Factory calculation of interest, fees, and delinquency over one interval.
//    V
//
//  MARKET ACCRUAL
//  calculateMarketAccrual(...)
//  _nextAccrualEnd(...)
//  _crossedBoundary(...)
//  _updateScaleFactorAndFees(...)
//  _accruedInterest(...)
// ═════

import { FixedPointMathLib } from 'solady/utils/FixedPointMathLib.sol';
import '../libraries/MarketLifecycle.sol';

// ┌─ MarketAccrual ────────────────────────────────────────────────────────────
/// @notice pure interval calculation shared by the standard and revolving factories.
///
/// @dev markets supply their checkpoint and terms. accrual stays callable after factory retirement.
abstract contract MarketAccrual {
  using MathUtils for uint256;
  using SafeCastLib for uint256;
  using MarketLifecycleLib for MarketLifecycle;

  struct AccrualTerms {
    uint256 supplyRateRay;
    uint256 drawn;
    uint256 delinquencyGracePeriod;
    uint256 delinquencyFeeBips;
    uint256 repaymentDate;
  }

  // ░░▒▒▓▓██ [ MARKET ACCRUAL ] ───────────────────────────────────────────────

  // ┌─ calculateMarketAccrual ─────
  /// @notice project interest, fees, and delinquency through one market lifecycle interval.
  ///
  /// @dev cash and rate terms stay fixed until the next market action or lifecycle boundary.
  ///      interest components are relative to the opening scale factor for the market's accrual event.
  function calculateMarketAccrual(
    MarketState memory state,
    MarketLifecycle memory lifecycle,
    uint32 timestamp,
    uint256 assets,
    AccrualTerms memory terms
  )
    external
    pure
    returns (
      uint128 accruedProtocolFees,
      bool isDelinquent,
      uint32 timeDelinquent,
      uint32 defaultedAt,
      uint112 scaleFactor,
      uint256 baseInterestRay,
      uint256 delinquencyFeeRay,
      uint256 protocolFee
    )
  {
    uint256 openingScale = state.scaleFactor;
    while (state.lastInterestAccruedTimestamp < timestamp) {
      (uint256 end, AccrualRates memory rates) = _nextAccrualEnd(state, timestamp, assets, terms);
      lifecycle.accrueGraceTrackerDefault(state, end, terms.delinquencyGracePeriod);
      state.updateTimeDelinquentAndGetPenaltyTime(
        terms.delinquencyGracePeriod, end - state.lastInterestAccruedTimestamp
      );
      uint256 scale = state.scaleFactor;
      (uint256 interest, uint256 lateFee, uint256 fee) = _updateScaleFactorAndFees(state, end, rates);
      baseInterestRay += MathUtils.mulDiv(scale, interest, openingScale);
      delinquencyFeeRay += MathUtils.mulDiv(scale, lateFee, openingScale);
      protocolFee += fee;
      state.isDelinquent = state.liquidityRequired() > assets;
    }
    return (
      state.accruedProtocolFees,
      state.isDelinquent,
      state.timeDelinquent,
      lifecycle.defaultedAt,
      state.scaleFactor,
      baseInterestRay,
      delinquencyFeeRay,
      protocolFee
    );
  }

  struct AccrualRates {
    uint256 base;
    uint256 spread;
    uint256 drawnRay;
    uint256 supplyRay;
    uint256 penalty;
  }

  // ┌─ _nextAccrualEnd ─────
  function _nextAccrualEnd(
    MarketState memory state,
    uint256 timestamp,
    uint256 assets,
    AccrualTerms memory terms
  )
    private
    pure
    returns (uint256 end, AccrualRates memory rates)
  {
    end = timestamp;
    if (terms.delinquencyFeeBips != 0) {
      uint256 grace = terms.delinquencyGracePeriod;
      uint256 untilSwitch =
        state.isDelinquent ? grace.satSub(state.timeDelinquent) : uint256(state.timeDelinquent).satSub(grace);
      if (state.isDelinquent && untilSwitch != 0) {
        // repayment already applies the penalty throughout an underfunded interval.
        uint256 date = terms.repaymentDate;
        if (date != 0 && state.lastInterestAccruedTimestamp >= date) untilSwitch = 0;
      }
      if (untilSwitch != 0) end = MathUtils.min(end, state.lastInterestAccruedTimestamp + untilSwitch);
      if (state.isDelinquent ? untilSwitch == 0 : untilSwitch != 0) {
        rates.penalty = terms.delinquencyFeeBips.bipToRay();
      }
    }

    uint256 drawn = terms.drawn;
    // compare integer principal to the exact supply, before rounding to underlying atoms.
    uint256 supplyRay = uint256(state.scaledTotalSupply) * state.scaleFactor;
    bool drawCapped = drawn > supplyRay / RAY && state.annualInterestUnits != 0;
    rates.base = terms.supplyRateRay;
    if (drawCapped) {
      // while supply is below drawn principal, the spread applies to every lender share.
      rates.base += uint256(state.annualInterestUnits).rateUnitsToRay();
    } else if (drawn != 0 && state.annualInterestUnits != 0) {
      rates.spread = uint256(state.annualInterestUnits).rateUnitsToRay();
      rates.drawnRay = drawn * RAY; // bounded by supplyRay on this branch
      rates.supplyRay = supplyRay;
    }
    uint256 cap = drawCapped ? drawn : 0;
    if ((!state.isDelinquent || drawCapped) && _crossedBoundary(state, end, assets, cap, rates)) {
      // with fixed cash and rates, supply and required reserves grow monotonically.
      uint256 low = uint256(state.lastInterestAccruedTimestamp) + 1;
      while (low < end) {
        uint256 mid = (low + end) / 2;
        if (_crossedBoundary(state, mid, assets, cap, rates)) end = mid;
        else low = mid + 1;
      }
    }
  }

  // ┌─ _crossedBoundary ─────
  function _crossedBoundary(
    MarketState memory state,
    uint256 end,
    uint256 assets,
    uint256 cap,
    AccrualRates memory rates
  )
    private
    pure
    returns (bool)
  {
    if (cap == 0 && (state.scaledTotalSupply == 0 || rates.base + rates.spread + rates.penalty == 0)) return false;
    uint256 elapsed = end - state.lastInterestAccruedTimestamp;
    // above the draw cap, the initial all-supply rate can overstate a long interval.
    // exp(16) already exceeds the uint112 index range from its initial value of one ray.
    if (cap != 0 && (rates.base + rates.penalty) * elapsed >= 16 * RAY * SECONDS_IN_365_DAYS) return true;
    (uint256 scale, uint256 base,) = _accruedInterest(state.scaleFactor, elapsed, rates);
    if (cap != 0 && (scale > type(uint112).max || uint256(state.scaledTotalSupply) * scale / RAY >= cap)) return true;
    if (state.isDelinquent) return false;
    // only fees and index affect the projected reserve requirement. restore both after each probe.
    uint112 openingScale = state.scaleFactor;
    uint128 openingFees = state.accruedProtocolFees;
    if (state.protocolFeeBips != 0) state.applyProtocolFee(base);
    state.scaleFactor = scale.toUint112();
    bool crossed = state.liquidityRequired() > assets;
    state.scaleFactor = openingScale;
    state.accruedProtocolFees = openingFees;
    return crossed;
  }

  // ┌─ _updateScaleFactorAndFees ─────
  function _updateScaleFactorAndFees(
    MarketState memory state,
    uint256 timestamp,
    AccrualRates memory rates
  )
    private
    pure
    returns (uint256 baseInterestRay, uint256 delinquencyFeeRay, uint256 protocolFee)
  {
    uint256 scale;
    (scale, baseInterestRay, delinquencyFeeRay) =
      _accruedInterest(state.scaleFactor, timestamp - state.lastInterestAccruedTimestamp, rates);
    if (state.protocolFeeBips != 0) protocolFee = state.applyProtocolFee(baseInterestRay);
    state.scaleFactor = scale.toUint112();
    state.lastInterestAccruedTimestamp = timestamp.toUint32();
  }

  // ┌─ _accruedInterest ─────
  function _accruedInterest(
    uint256 openingScale,
    uint256 elapsed,
    AccrualRates memory rates
  )
    private
    pure
    returns (uint256 scale, uint256 baseInterestRay, uint256 delinquencyFeeRay)
  {
    uint256 rate = rates.base + rates.penalty;
    uint256 x = rate * elapsed / SECONDS_IN_365_DAYS;
    uint256 fixedInterest;
    if (rates.drawnRay != 0) {
      // keep the interval rounding before weighting by utilization. either ray product can exceed 128 bits.
      fixedInterest =
        FixedPointMathLib.fullMulDiv(rates.spread * elapsed / SECONDS_IN_365_DAYS, rates.drawnRay, rates.supplyRay);
    }
    uint256 growth = MathUtils.mulDiv(x + fixedInterest, MathUtils.compoundingMultiplier(x), RAY);
    // the fixed draw earns simple spread. only the base share of subsequent supply interest is fee-bearing.
    baseInterestRay =
      rates.penalty == 0 ? growth : fixedInterest + MathUtils.mulDiv(growth - fixedInterest, rates.base, rate);
    delinquencyFeeRay = growth - baseInterestRay;
    scale = openingScale + MathUtils.mulDiv(openingScale, growth, RAY);
  }
}
