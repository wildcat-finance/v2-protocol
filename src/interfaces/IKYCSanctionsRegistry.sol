// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // IKYCSanctionsRegistry
//  \ ^ /   KYC registry flag lookup for the sanctions sentinel.
//    V
//
//  FLAGS
//  hasBit(...)
// ═════

// ┌─ IKYCSanctionsRegistry ────────────────────────────────────────────────────
/// @notice KYCRegistry read used by the sanctions sentinel.
interface IKYCSanctionsRegistry {
  // ░░▒▒▓▓██ [ FLAGS ] ────────────────────────────────────────────────────────

  // ┌─ hasBit ─────
  /// @notice return whether the bit is set, regardless of its expiry.
  function hasBit(address account, uint16 bank, uint8 bit) external view returns (bool);
}
