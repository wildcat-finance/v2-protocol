// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // LifecycleOracle
//  \ ^ /   Independent observed-cash lifecycle and withdrawal accounting model.
//    V
//
//  LIFECYCLE PREVIEW
//  preview(...)
//  _accrue(...)
//  _shortAt(...)
//  _accrueKnownStatus(...)
//  _grow(...)
//  _reachesDraw(...)
//  _growSegment(...)
//
//  BATCH FUNDING
//  _payBatch(...)
//  _releaseFraction(...)
//
//  MODEL CLOSURE
//  _close(...)
//
//  REFERENCE CALL BOUNDARY
//  preview(...)
// ═════

import { FixedPointMathLib } from 'solady/utils/FixedPointMathLib.sol';
import { MarketState } from 'src/libraries/MarketState.sol';
import { MathUtils, RAY, HALF_RAY } from 'src/libraries/MathUtils.sol';
import { WithdrawalBatch } from 'src/libraries/Withdrawal.sol';

// ┌─ LifecycleOracle ──────────────────────────────────────────────────────────
/// @dev test model, not a call into MarketLifecycleLib. sort the observed boundaries, then
///      accrue and judge each one against the last written cash balance. live cash is only
///      available at the current timestamp. donations don't get to travel backwards in time.
library LifecycleOracle {
  using MathUtils for uint256;

  struct Terms {
    uint256 date;
    uint256 period;
    uint256 grace;
    uint256 penaltyBips;
    uint256 commitmentUnits;
    bool revolving;
  }

  struct Observation {
    MarketState state;
    WithdrawalBatch batch;
    uint256 cash;
    uint256 defaultedAt;
    uint256 drawn;
  }

  struct Preview {
    MarketState state;
    WithdrawalBatch batch;
    uint256 defaultedAt;
    uint256 closedAt;
    uint256 fees;
    bool dateReached;
  }

  // ░░▒▒▓▓██ [ LIFECYCLE PREVIEW ] ────────────────────────────────────────────

  // ┌─ preview ─────
  function preview(
    Observation memory old,
    Terms memory terms,
    uint256 timestamp,
    uint256 liveCash
  )
    internal
    pure
    returns (Preview memory p)
  {
    uint256 initialFees = old.state.accruedProtocolFees;
    p.state = old.state;
    p.batch = old.batch;
    p.defaultedAt = old.defaultedAt;
    uint256 from = p.state.lastInterestAccruedTimestamp;
    uint256 expiry = p.state.pendingWithdrawalExpiry;
    uint256 deadline = terms.date + terms.period;
    bool crossesDate = terms.date > from && terms.date <= timestamp;
    bool crossesDeadline = terms.date != 0 && deadline >= from && deadline < timestamp;
    bool expires = expiry != 0 && expiry < timestamp;

    uint256[4] memory boundaries = [
      crossesDate ? terms.date : timestamp,
      crossesDeadline ? deadline : timestamp,
      expires ? expiry : timestamp,
      timestamp
    ];
    for (uint256 i = 1; i < 4; ++i) {
      uint256 value = boundaries[i];
      uint256 j = i;
      while (j != 0 && boundaries[j - 1] > value) {
        boundaries[j] = boundaries[j - 1];
        --j;
      }
      boundaries[j] = value;
    }

    for (uint256 i; i < 4; ++i) {
      uint256 at = boundaries[i];
      if (i != 0 && at == boundaries[i - 1]) continue;
      _accrue(p, terms, old.drawn, at, old.cash);
      if (crossesDate && at == terms.date && !p.state.isClosed) {
        p.dateReached = true;
        p.state.reserveRatioBips = 10_000;
        p.state.isDelinquent = p.state.liquidityRequired() > old.cash;
        if (old.cash >= p.state.totalDebts()) _close(p, old.cash, at);
      }
      if (crossesDeadline && at == deadline && !p.state.isClosed) {
        if (p.defaultedAt == 0 && old.cash < p.state.totalDebts()) p.defaultedAt = deadline;
      }
      if (expires && at == expiry && p.state.pendingWithdrawalExpiry != 0) {
        _payBatch(p, old.cash);
        _releaseFraction(p);
        p.state.pendingWithdrawalExpiry = 0;
        p.state.isDelinquent = p.state.liquidityRequired() > old.cash;
        if (terms.date != 0 && expiry >= terms.date && !p.state.isClosed && old.cash >= p.state.totalDebts()) {
          _close(p, old.cash, expiry);
        }
      }
      if (p.closedAt != 0) break;
    }
    p.state.lastInterestAccruedTimestamp = uint32(timestamp);
    if (p.state.pendingWithdrawalExpiry != 0) _payBatch(p, liveCash);
    if (terms.date != 0 && timestamp >= terms.date && !p.state.isClosed) {
      if (liveCash >= p.state.totalDebts()) _close(p, liveCash, timestamp);
    }
    p.state.isDelinquent = p.state.liquidityRequired() > liveCash;
    p.fees = p.state.accruedProtocolFees - initialFees;
  }

  // ┌─ _accrue ─────
  function _accrue(Preview memory p, Terms memory t, uint256 drawn, uint256 at, uint256 cash) private pure {
    MarketState memory s = p.state;
    if (at == s.lastInterestAccruedTimestamp) return;
    if (!s.isDelinquent && _shortAt(s, t, drawn, at, cash)) {
      uint256 low = uint256(s.lastInterestAccruedTimestamp) + 1;
      uint256 high = at;
      while (low < high) {
        uint256 mid = (low + high) / 2;
        if (_shortAt(s, t, drawn, mid, cash)) high = mid;
        else low = mid + 1;
      }
      _accrueKnownStatus(p, t, drawn, low);
      s.isDelinquent = true;
    }
    _accrueKnownStatus(p, t, drawn, at);
  }

  // ┌─ _shortAt ─────
  function _shortAt(
    MarketState memory s,
    Terms memory t,
    uint256 drawn,
    uint256 at,
    uint256 cash
  )
    private
    pure
    returns (bool)
  {
    Preview memory trial;
    trial.state = abi.decode(abi.encode(s), (MarketState));
    _accrueKnownStatus(trial, t, drawn, at);
    return trial.state.liquidityRequired() > cash;
  }

  // ┌─ _accrueKnownStatus ─────
  function _accrueKnownStatus(Preview memory p, Terms memory t, uint256 drawn, uint256 at) private pure {
    MarketState memory s = p.state;
    uint256 from = s.lastInterestAccruedTimestamp;
    uint256 elapsed = at - from;
    if (elapsed == 0) return;
    uint256 active;
    if (s.isDelinquent) {
      if (t.penaltyBips != 0) {
        active = t.date != 0 && from >= t.date ? elapsed : elapsed.satSub(t.grace.satSub(s.timeDelinquent));
      }
      s.timeDelinquent += uint32(elapsed);
      uint256 threshold = t.grace + 90 days;
      if (!s.isClosed && p.defaultedAt == 0 && s.timeDelinquent > threshold) {
        p.defaultedAt = at - (s.timeDelinquent - threshold);
      }
      _grow(s, t, drawn, elapsed - active, 0);
      _grow(s, t, drawn, active, t.penaltyBips);
    } else {
      if (t.penaltyBips != 0) active = MathUtils.min(elapsed, uint256(s.timeDelinquent).satSub(t.grace));
      s.timeDelinquent = uint32(uint256(s.timeDelinquent).satSub(elapsed));
      _grow(s, t, drawn, active, t.penaltyBips);
      _grow(s, t, drawn, elapsed - active, 0);
    }
    s.lastInterestAccruedTimestamp = uint32(at);
  }

  // ┌─ _grow ─────
  function _grow(
    MarketState memory s,
    Terms memory t,
    uint256 drawn,
    uint256 secondsElapsed,
    uint256 penaltyBips
  )
    internal
    pure
  {
    if (secondsElapsed == 0) return;
    uint256 supply = uint256(s.scaledTotalSupply) * s.scaleFactor / RAY;
    if (t.revolving && !s.isClosed && supply != 0 && drawn > supply && s.annualInterestUnits != 0) {
      // invert the capped growth curve before applying the fixed-principal portion.
      uint256 rate = (t.commitmentUnits + s.annualInterestUnits + penaltyBips * 5).rateUnitsToRay();
      uint256 end = secondsElapsed;
      if (_reachesDraw(s, rate, end, drawn)) {
        uint256 low = 1;
        while (low < end) {
          uint256 mid = (low + end) / 2;
          if (_reachesDraw(s, rate, mid, drawn)) end = mid;
          else low = mid + 1;
        }
      }
      _growSegment(s, t, drawn, end, penaltyBips);
      secondsElapsed -= end;
    }
    if (secondsElapsed != 0) _growSegment(s, t, drawn, secondsElapsed, penaltyBips);
  }

  // ┌─ _reachesDraw ─────
  function _reachesDraw(MarketState memory s, uint256 rate, uint256 elapsed, uint256 drawn)
    private
    pure
    returns (bool)
  {
    uint256 x = rate * elapsed / 365 days;
    if (x >= 16 * RAY) return true;
    uint256 growth = MathUtils.mulDiv(x, MathUtils.compoundingMultiplier(x), RAY);
    uint256 index = s.scaleFactor + MathUtils.mulDiv(s.scaleFactor, growth, RAY);
    return index > type(uint112).max || uint256(s.scaledTotalSupply) * index / RAY >= drawn;
  }

  // ┌─ _growSegment ─────
  function _growSegment(
    MarketState memory s,
    Terms memory t,
    uint256 drawn,
    uint256 secondsElapsed,
    uint256 penaltyBips
  )
    private
    pure
  {
    uint256 baseUnits = s.annualInterestUnits;
    uint256 fixedInterest;
    if (t.revolving) {
      uint256 supply = uint256(s.scaledTotalSupply) * s.scaleFactor / RAY;
      baseUnits = s.isClosed || supply == 0 ? 0 : t.commitmentUnits;
      if (supply != 0 && !s.isClosed) {
        if (drawn > supply) {
          baseUnits += s.annualInterestUnits;
        } else {
          uint256 intervalSpread = uint256(s.annualInterestUnits).rateUnitsToRay() * secondsElapsed / 365 days;
          fixedInterest =
            FixedPointMathLib.fullMulDiv(intervalSpread, drawn * RAY, uint256(s.scaledTotalSupply) * s.scaleFactor);
        }
      }
    }
    uint256 totalRate = baseUnits + penaltyBips * 5;
    uint256 x = totalRate.rateUnitsToRay() * secondsElapsed / 365 days;
    uint256 interest = MathUtils.mulDiv(x + fixedInterest, MathUtils.compoundingMultiplier(x), RAY);
    uint256 feeBearing = interest;
    if (penaltyBips != 0) {
      feeBearing = fixedInterest + MathUtils.mulDiv(interest - fixedInterest, baseUnits, totalRate);
    }
    uint256 feeRay = uint256(s.protocolFeeBips).bipMul(feeBearing);
    s.accruedProtocolFees += uint128(uint256(s.scaledTotalSupply).rayMul(uint256(s.scaleFactor).rayMul(feeRay)));
    s.scaleFactor += uint112(MathUtils.mulDiv(s.scaleFactor, interest, RAY));
  }

  // ░░▒▒▓▓██ [ BATCH FUNDING ] ────────────────────────────────────────────────

  // ┌─ _payBatch ─────
  function _payBatch(Preview memory p, uint256 cash) private pure {
    MarketState memory s = p.state;
    WithdrawalBatch memory b = p.batch;
    uint256 owed = b.scaledTotalAmount - b.scaledAmountBurned;
    uint256 prior = s.scaledPendingWithdrawals - owed;
    uint256 protected = (prior * s.scaleFactor + s.withdrawalRemainder - b.paymentRemainder + HALF_RAY) / RAY;
    uint256 available = cash.satSub(s.normalizedUnclaimedWithdrawals + protected + s.accruedProtocolFees);
    // solve the affordability inequality directly, independently of the production
    // helper's floor-price capacity and one-share correction.
    uint256 burn = owed;
    if ((burn * s.scaleFactor + b.paymentRemainder) / RAY > available) {
      burn = ((available + 1) * RAY - 1 - b.paymentRemainder) / s.scaleFactor;
    }
    uint256 numerator = burn * s.scaleFactor + b.paymentRemainder;
    uint256 paid = numerator / RAY;
    s.withdrawalRemainder = uint128(uint256(s.withdrawalRemainder) - b.paymentRemainder + (numerator % RAY));
    b.paymentRemainder = uint128(numerator % RAY);
    b.scaledAmountBurned += uint128(burn);
    b.normalizedAmountPaid += uint128(paid);
    s.scaledPendingWithdrawals -= uint104(burn);
    s.scaledTotalSupply -= uint104(burn);
    s.normalizedUnclaimedWithdrawals += uint128(paid);
  }

  // ┌─ _releaseFraction ─────
  function _releaseFraction(Preview memory p) private pure {
    if (p.batch.scaledAmountBurned == p.batch.scaledTotalAmount) {
      p.state.withdrawalRemainder -= p.batch.paymentRemainder;
      p.batch.paymentRemainder = 0;
    }
  }

  // ░░▒▒▓▓██ [ MODEL CLOSURE ] ────────────────────────────────────────────────

  // ┌─ _close ─────
  function _close(Preview memory p, uint256 cash, uint256 at) private pure {
    if (p.state.pendingWithdrawalExpiry != 0) {
      _payBatch(p, cash);
      _releaseFraction(p);
    }
    p.state.pendingWithdrawalExpiry = 0;
    p.state.isClosed = true;
    p.state.isDelinquent = false;
    p.state.timeDelinquent = 0;
    p.state.annualInterestUnits = 0;
    p.state.reserveRatioBips = 10_000;
    p.closedAt = at;
  }
}

// ┌─ LifecycleReference ───────────────────────────────────────────────────────
/// @dev keep this oracle behind a staticcall so solc doesn't inline the whole model into
///      every inherited action. this is a test-only boundary, with no protocol dependency.
contract LifecycleReference {
  // ░░▒▒▓▓██ [ REFERENCE CALL BOUNDARY ] ──────────────────────────────────────

  // ┌─ preview ─────
  function preview(
    LifecycleOracle.Observation memory old,
    LifecycleOracle.Terms memory terms,
    uint256 timestamp,
    uint256 liveCash
  )
    external
    pure
    returns (LifecycleOracle.Preview memory)
  {
    return LifecycleOracle.preview(old, terms, timestamp, liveCash);
  }
}
