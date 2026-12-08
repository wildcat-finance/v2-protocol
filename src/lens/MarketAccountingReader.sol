// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // MarketAccountingReader
//  \ ^ /   Strict accounting reads with exact legacy-tuple padding.
//    V
//
//  ACCOUNTING QUERIES
//  currentState(...)
//  rateScale(...)
//  previousState(...)
//  withdrawalBatch(...)
//
//  LEGACY DECODING
//  _padLegacy(...)
//  _read(...)
// ═════

import '../market/WildcatMarket.sol';
import './OptionalData.sol';

// ┌─ MarketAccountingReader ───────────────────────────────────────────────────
/// @dev older markets return one fewer word for state and batch tuples. pad only the
///      exact legacy shape; normal ABI decoding still rejects truncated or dirty values.
library MarketAccountingReader {
  // ░░▒▒▓▓██ [ ACCOUNTING QUERIES ] ───────────────────────────────────────────

  // ┌─ currentState ─────
  function currentState(WildcatMarket market) internal view returns (MarketState memory) {
    bytes memory data = _read(address(market), abi.encodeWithSelector(market.currentState.selector));
    return abi.decode(_padLegacy(data, 0x1c0), (MarketState));
  }

  // ┌─ rateScale ─────
  /// @dev both state readers return the market's raw rate. some whole-bip markets also return fifteen words.
  function rateScale(WildcatMarket market) internal view returns (uint256) {
    (bool usesUnits,) =
      OptionalDataLib.readWord(address(market), abi.encodeWithSelector(market.annualInterestUnits.selector));
    return usesUnits ? 1 : RATE_UNITS_PER_BIP;
  }

  // ┌─ previousState ─────
  function previousState(WildcatMarket market) internal view returns (MarketState memory) {
    bytes memory data = _read(address(market), abi.encodeWithSelector(market.previousState.selector));
    return abi.decode(_padLegacy(data, 0x1c0), (MarketState));
  }

  // ┌─ withdrawalBatch ─────
  function withdrawalBatch(WildcatMarket market, uint32 expiry) internal view returns (WithdrawalBatch memory) {
    return abi.decode(
      _padLegacy(_read(address(market), abi.encodeWithSelector(market.getWithdrawalBatch.selector, expiry)), 0x60),
      (WithdrawalBatch)
    );
  }

  // ░░▒▒▓▓██ [ LEGACY DECODING ] ──────────────────────────────────────────────

  // ┌─ _padLegacy ─────
  function _padLegacy(bytes memory data, uint256 legacySize) private pure returns (bytes memory) {
    return data.length == legacySize ? bytes.concat(data, bytes32(0)) : data;
  }

  // ┌─ _read ─────
  function _read(address market, bytes memory input) private view returns (bytes memory data) {
    bool success;
    (success, data) = market.staticcall(input);
    if (!success) {
      assembly ('memory-safe') {
        revert(add(data, 0x20), mload(data))
      }
    }
  }
}
