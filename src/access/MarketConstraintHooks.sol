// SPDX-License-Identifier: Apache-2.0 WITH LicenseRef-Commons-Clause-1.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // MarketConstraintHooks
//  \ ^ /   Market bounds and temporary reserves for APR reductions.
//    V
//
//  CLOSURE QUERY
//  isClosed()
//
//  MARKET SETUP
//  _onCreateMarket(...)
//  enforceParameterConstraints(...)
//  getParameterConstraints()
//  _getParameterConstraints()
//  assertValueInRange(...)
//
//  INTEREST AND RESERVES
//  _applyDefaultAprUpdate(...)
//  _calculateTemporaryReserveRatioBips(...)
//  _isMarketInRepayment(...)
// ═════

import './IHooks.sol';
import '../libraries/BoolUtils.sol';

/// @dev original market terms retained while an APR reduction can require excess reserves.
struct TemporaryReserveRatio {
  uint16 originalAnnualInterestUnits;
  uint16 originalReserveRatioBips;
  uint32 expiry;
}

// ┌─ IMarketLifecycleView ─────────────────────────────────────────────────────
/// @dev callback-safe market closure query for scheduled completion.
interface IMarketLifecycleView {
  // ░░▒▒▓▓██ [ CLOSURE QUERY ] ────────────────────────────────────────────────

  // ┌─ isClosed ─────
  function isClosed() external view returns (bool);
}

// ┌─ MarketConstraintHooks ────────────────────────────────────────────────────
/// @notice shared market-parameter bounds and default APR-reduction reserve policy.
///
/// @dev OpenTerm and FixedTerm use the reduction policy; PeriodicTerm overrides reductions with its
///      proposal flow. ordinary updates ignore the borrower-supplied reserve ratio. reductions may
///      apply a temporary ratio derived from the original APR and reserve ratio; cancellation or a
///      later update that expires the period restores that original ratio.
abstract contract MarketConstraintHooks is IHooks {
  using BoolUtils for bool;

  // ░░▒▒▓▓██ [ ERRORS ] ───────────────────────────────────────────────────────

  /// @dev the delinquency grace period is outside this template's inclusive bounds.
  error DelinquencyGracePeriodOutOfBounds();

  /// @dev the reserve ratio is outside this template's inclusive bounds.
  error ReserveRatioBipsOutOfBounds();

  /// @dev the delinquency fee is outside this template's inclusive bounds.
  error DelinquencyFeeBipsOutOfBounds();

  /// @dev the withdrawal-batch duration is outside this template's inclusive bounds.
  error WithdrawalBatchDurationOutOfBounds();

  /// @dev the annual lender APR is outside this template's inclusive bounds.
  error AnnualInterestUnitsOutOfBounds();
  error RepaymentPeriodOutOfBounds();
  error RepaymentDateOutOfBounds();

  // ░░▒▒▓▓██ [ REPAYMENT STATE ] ──────────────────────────────────────────────

  // terms are immutable in the core. retain the date here for callback policy checks.
  mapping(address => uint32) internal _marketRepaymentDates;

  // ░░▒▒▓▓██ [ EVENTS ] ───────────────────────────────────────────────────────

  /// @notice emitted when an APR reduction starts a temporary excess-reserve period.
  event TemporaryExcessReserveRatioActivated(
    address indexed market,
    uint256 originalReserveRatioBips,
    uint256 temporaryReserveRatioBips,
    uint256 temporaryReserveRatioExpiry
  );

  /// @notice emitted when another APR update changes an active temporary ratio.
  event TemporaryExcessReserveRatioUpdated(
    address indexed market,
    uint256 originalReserveRatioBips,
    uint256 temporaryReserveRatioBips,
    uint256 temporaryReserveRatioExpiry
  );

  /// @notice emitted when a later APR update cancels the temporary ratio.
  event TemporaryExcessReserveRatioCanceled(address indexed market);

  /// @notice emitted when a later update restores an expired temporary ratio.
  event TemporaryExcessReserveRatioExpired(address indexed market);

  // ░░▒▒▓▓██ [ PARAMETER LIMITS ] ─────────────────────────────────────────────

  uint32 internal constant MinimumDelinquencyGracePeriod = 0;
  uint32 internal constant MaximumDelinquencyGracePeriod = 90 days;

  uint16 internal constant MinimumReserveRatioBips = 0;
  uint16 internal constant MaximumReserveRatioBips = 10_000;

  uint16 internal constant MinimumDelinquencyFeeBips = 0;
  uint16 internal constant MaximumDelinquencyFeeBips = 10_000;

  uint32 internal constant MinimumWithdrawalBatchDuration = 0;
  uint32 internal constant MaximumWithdrawalBatchDuration = 365 days;

  uint16 internal constant MinimumAnnualInterestUnits = 0;
  uint16 internal constant MaximumAnnualInterestUnits = RATE_SCALE;

  // ░░▒▒▓▓██ [ TEMPORARY RESERVES ] ───────────────────────────────────────────

  /// @notice stored APR-reduction baseline and expiry for each market.
  ///
  /// @dev time passing does not clear an expired entry; a qualifying later update does.
  mapping(address => TemporaryReserveRatio) public temporaryExcessReserveRatio;

  // ░░▒▒▓▓██ [ MARKET SETUP ] ─────────────────────────────────────────────────

  // ┌─ _onCreateMarket ─────
  function _onCreateMarket(
    address,
    /* administrator */
    address marketAddress,
    DeployMarketInputs calldata parameters,
    bytes calldata /* extraData */
  )
    internal
    virtual
    override
    returns (HooksConfig)
  {
    enforceParameterConstraints(
      parameters.annualInterestUnits,
      parameters.delinquencyFeeBips,
      parameters.withdrawalBatchDuration,
      parameters.reserveRatioBips,
      parameters.delinquencyGracePeriod
    );
    MarketParameterConstraints memory limits = _getParameterConstraints();
    if (parameters.repaymentPeriod > limits.maximumRepaymentPeriod) {
      revert RepaymentPeriodOutOfBounds();
    }
    if (parameters.repaymentDate != 0) {
      if (parameters.repaymentDate > block.timestamp + limits.maximumRepaymentDateDelay) {
        revert RepaymentDateOutOfBounds();
      }
      _marketRepaymentDates[marketAddress] = parameters.repaymentDate;
    }
  }

  // ┌─ enforceParameterConstraints ─────
  /// @dev applies this template's inclusive parameter bounds during market creation.
  function enforceParameterConstraints(
    uint16 annualInterestUnits,
    uint16 delinquencyFeeBips,
    uint32 withdrawalBatchDuration,
    uint16 reserveRatioBips,
    uint32 delinquencyGracePeriod
  )
    internal
    view
    virtual
  {
    MarketParameterConstraints memory limits = _getParameterConstraints();
    assertValueInRange(
      annualInterestUnits,
      uint256(limits.minimumAnnualInterestBips) * RATE_UNITS_PER_BIP,
      uint256(limits.maximumAnnualInterestBips) * RATE_UNITS_PER_BIP,
      AnnualInterestUnitsOutOfBounds.selector
    );
    assertValueInRange(
      delinquencyFeeBips,
      limits.minimumDelinquencyFeeBips,
      limits.maximumDelinquencyFeeBips,
      DelinquencyFeeBipsOutOfBounds.selector
    );
    assertValueInRange(
      withdrawalBatchDuration,
      limits.minimumWithdrawalBatchDuration,
      limits.maximumWithdrawalBatchDuration,
      WithdrawalBatchDurationOutOfBounds.selector
    );
    assertValueInRange(
      reserveRatioBips,
      limits.minimumReserveRatioBips,
      limits.maximumReserveRatioBips,
      ReserveRatioBipsOutOfBounds.selector
    );
    assertValueInRange(
      delinquencyGracePeriod,
      limits.minimumDelinquencyGracePeriod,
      limits.maximumDelinquencyGracePeriod,
      DelinquencyGracePeriodOutOfBounds.selector
    );
  }

  // ┌─ getParameterConstraints ─────
  /// @notice return the parameter bounds enforced by this template during market creation.
  function getParameterConstraints() external view returns (MarketParameterConstraints memory constraints) {
    return _getParameterConstraints();
  }

  // ┌─ _getParameterConstraints ─────
  /// @dev override this once to change both discovery and enforcement for a registered template.
  function _getParameterConstraints() internal view virtual returns (MarketParameterConstraints memory constraints) {
    constraints.minimumDelinquencyGracePeriod = MinimumDelinquencyGracePeriod;
    constraints.maximumDelinquencyGracePeriod = MaximumDelinquencyGracePeriod;
    constraints.minimumReserveRatioBips = MinimumReserveRatioBips;
    constraints.maximumReserveRatioBips = MaximumReserveRatioBips;
    constraints.minimumDelinquencyFeeBips = MinimumDelinquencyFeeBips;
    constraints.maximumDelinquencyFeeBips = MaximumDelinquencyFeeBips;
    constraints.minimumWithdrawalBatchDuration = MinimumWithdrawalBatchDuration;
    constraints.maximumWithdrawalBatchDuration = MaximumWithdrawalBatchDuration;
    constraints.minimumAnnualInterestBips = MinimumAnnualInterestUnits / RATE_UNITS_PER_BIP;
    constraints.maximumAnnualInterestBips = MaximumAnnualInterestUnits / RATE_UNITS_PER_BIP;
    constraints.maximumRepaymentPeriod = 90 days;
    constraints.maximumRepaymentDateDelay = 730 days;
  }

  // ┌─ assertValueInRange ─────
  /// @dev revert with `errorSelector` when `value` falls outside the inclusive range.
  function assertValueInRange(uint256 value, uint256 min, uint256 max, bytes4 errorSelector) internal pure {
    assembly {
      if or(lt(value, min), gt(value, max)) {
        mstore(0, errorSelector)
        revert(0, 4)
      }
    }
  }

  // ░░▒▒▓▓██ [ INTEREST AND RESERVES ] ────────────────────────────────────────

  // ┌─ _applyDefaultAprUpdate ─────
  /// @notice apply the shared APR-reduction reserve policy.
  ///
  /// @dev overriding `_applyDefaultAprUpdate` replaces this calculation while keeping the
  ///      surrounding term checks in `_applyAprUpdate`.
  ///      the first reduction anchors a two-week period to the market's current APR and reserve
  ///      ratio. further reductions restart it; a partial recovery keeps its expiry. returning to
  ///      the original APR cancels the period, while a non-decreasing update at expiry ends it.
  ///      the caller's proposed reserve ratio is deliberately ignored.
  ///
  /// @param annualInterestUnits APR proposed by the borrower, in units of 20 ppm.
  /// @param intermediateState   current market state before the parameter update.
  ///
  /// @return newAnnualInterestUnits APR the market should apply; always the proposed APR.
  /// @return newReserveRatioBips    current, temporary, or restored original reserve ratio.
  function _applyDefaultAprUpdate(
    uint16 annualInterestUnits,
    MarketState calldata intermediateState
  )
    internal
    virtual
    returns (uint16 newAnnualInterestUnits, uint16 newReserveRatioBips)
  {
    (newAnnualInterestUnits, newReserveRatioBips) = (annualInterestUnits, intermediateState.reserveRatioBips);
    address market = msg.sender;

    assertValueInRange(
      annualInterestUnits,
      MinimumAnnualInterestUnits,
      MaximumAnnualInterestUnits,
      AnnualInterestUnitsOutOfBounds.selector
    );

    // keep the original APR and reserve ratio across updates in the same temporary period.
    TemporaryReserveRatio memory tmp = temporaryExcessReserveRatio[market];
    // don't restore a pre-repayment reserve ratio. the effective validator must see 100% too.
    if (_isMarketInRepayment(market)) {
      if (tmp.expiry != 0) {
        delete temporaryExcessReserveRatio[market];
        emit TemporaryExcessReserveRatioCanceled(market);
      }
      return (annualInterestUnits, 10_000);
    }

    if (tmp.expiry > 0) {
      bool canExpire = (annualInterestUnits >= intermediateState.annualInterestUnits).and(block.timestamp >= tmp.expiry);
      bool canCancel = annualInterestUnits >= tmp.originalAnnualInterestUnits;
      if (canExpire.or(canCancel)) {
        // `canExpire` requires `tmp.expiry` to have passed and no further APR reduction.
        // `canCancel` requires restoring at least `tmp.originalAnnualInterestUnits`.
        // either clears the period and restores `tmp.originalReserveRatioBips`;
        // emit TemporaryExcessReserveRatioExpired if both conditions apply.
        if (canExpire) {
          emit TemporaryExcessReserveRatioExpired(market);
        } else {
          emit TemporaryExcessReserveRatioCanceled(market);
        }
        delete temporaryExcessReserveRatio[market];
        return (newAnnualInterestUnits, tmp.originalReserveRatioBips);
      }
    }

    // `tmp.expiry == 0` starts from `intermediateState`; otherwise keep the stored originals.
    (uint16 originalAnnualInterestUnits, uint16 originalReserveRatioBips) = tmp.expiry == 0
      ? (intermediateState.annualInterestUnits, intermediateState.reserveRatioBips)
      : (tmp.originalAnnualInterestUnits, tmp.originalReserveRatioBips);

    if (annualInterestUnits < originalAnnualInterestUnits) {
      // measure the reduction from the original APR, not the last update:
      // relativeReduction <= 0.25 ? originalReserveRatio :
      // max(originalReserveRatio, min(2 * relativeReduction, 100%))
      uint16 temporaryReserveRatioBips =
        _calculateTemporaryReserveRatioBips(annualInterestUnits, originalAnnualInterestUnits, originalReserveRatioBips);
      uint32 expiry = uint32(block.timestamp + 2 weeks);
      if (tmp.expiry == 0) {
        // no existing temporary reserve period. store `originalAnnualInterestUnits` and
        // `originalReserveRatioBips` so later updates use the same starting values.
        emit TemporaryExcessReserveRatioActivated(market, originalReserveRatioBips, temporaryReserveRatioBips, expiry);
        tmp.originalAnnualInterestUnits = originalAnnualInterestUnits;
        tmp.originalReserveRatioBips = originalReserveRatioBips;
      } else {
        // if `annualInterestUnits` is at least `intermediateState.annualInterestUnits`, update the
        // reserve ratio but keep `tmp.expiry`. a further APR reduction restarts a two-week period.
        if (annualInterestUnits >= intermediateState.annualInterestUnits) {
          expiry = tmp.expiry;
        }
        emit TemporaryExcessReserveRatioUpdated(market, originalReserveRatioBips, temporaryReserveRatioBips, expiry);
      }
      tmp.expiry = expiry;
      temporaryExcessReserveRatio[market] = tmp;
      newReserveRatioBips = temporaryReserveRatioBips;
    }
  }

  // ┌─ _calculateTemporaryReserveRatioBips ─────
  /// @dev keep the original reserve ratio for an APR reduction of 25% or less. above that, return
  ///      the greater of the original ratio and twice the relative APR reduction, capped at 100%.
  function _calculateTemporaryReserveRatioBips(
    uint256 annualInterestUnits,
    uint256 originalAnnualInterestUnits,
    uint256 originalReserveRatioBips
  )
    internal
    pure
    returns (uint16 temporaryReserveRatioBips)
  {
    uint256 reduction = originalAnnualInterestUnits - annualInterestUnits;

    // compare before converting to bips. if we floor first, a reduction just over
    // 25% looks like exactly 25% and skips the temporary reserve requirement.
    if (reduction * BIP <= originalAnnualInterestUnits * 2500) {
      return uint16(originalReserveRatioBips);
    }

    // multiply before dividing so the temporary reserve ratio only rounds once.
    uint256 boundRelativeDiff = MathUtils.min(BIP, MathUtils.mulDiv(2 * BIP, reduction, originalAnnualInterestUnits));

    // don't let this calculation lower the reserve ratio that's already set.
    temporaryReserveRatioBips = uint16(MathUtils.max(boundRelativeDiff, originalReserveRatioBips));
  }

  // ┌─ _isMarketInRepayment ─────
  function _isMarketInRepayment(address market) internal view returns (bool) {
    uint256 date = _marketRepaymentDates[market];
    return (date != 0).and(block.timestamp >= date);
  }
}
