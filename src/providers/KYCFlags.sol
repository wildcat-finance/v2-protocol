// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // KYCFlags
//  \ ^ /   Canonical Wildcat bit-bank layout and mask helpers for KYCRegistry.
//    V
//
//  HELPERS
//  mask(...)
//  bitId(...)
// ═════

// ┌─ KYCFlags ─────────────────────────────────────────────────────────────────
/// @notice canonical Wildcat bit-bank constants for `KYCRegistry` and policy deployment.
///
/// @dev active-high: a set bit means present, and the registry leaves each bit's meaning to the
///      policy. `BankCore` reserves bits `0..31` for restrictions, so any policy forbidding
///      `MaskAllRestrictions` blocks new restrictions added in that range later.
library KYCFlags {
  // ░░▒▒▓▓██ [ BANKS ] ────────────────────────────────────────────────────────

  uint16 internal constant BankCore = 0;
  uint16 internal constant BankCountries = 1;

  // ░░▒▒▓▓██ [ BANK 0: RESTRICTIONS (0..31) ] ─────────────────────────────────

  uint8 internal constant BitBlacklisted = 0;
  uint8 internal constant BitLocked = 1;
  uint8 internal constant BitPaused = 2;
  uint8 internal constant BitUnknownRestriction = 3;

  uint256 internal constant MaskBlacklisted = 1 << BitBlacklisted;
  uint256 internal constant MaskLocked = 1 << BitLocked;
  uint256 internal constant MaskPaused = 1 << BitPaused;
  uint256 internal constant MaskUnknownRestriction = 1 << BitUnknownRestriction;
  uint256 internal constant MaskAllRestrictions = type(uint32).max;

  // ░░▒▒▓▓██ [ BANK 0: VERIFICATION AND TIERS (32..63) ] ──────────────────────

  uint8 internal constant BitVerified = 32;
  uint8 internal constant BitRetail = 33;
  uint8 internal constant BitAccredited = 34;
  uint8 internal constant BitInstitutional = 35;

  uint256 internal constant MaskVerified = 1 << BitVerified;
  uint256 internal constant MaskRetail = 1 << BitRetail;
  uint256 internal constant MaskAccredited = 1 << BitAccredited;
  uint256 internal constant MaskInstitutional = 1 << BitInstitutional;

  // ░░▒▒▓▓██ [ BANK 0: MACRO JURISDICTIONS (64..127) ] ────────────────────────

  uint8 internal constant BitCountryUS = 64;
  uint8 internal constant BitCountryNonUS = 65;

  uint256 internal constant MaskCountryUS = 1 << BitCountryUS;
  uint256 internal constant MaskCountryNonUS = 1 << BitCountryNonUS;

  // ░░▒▒▓▓██ [ BANK 0: SOURCE PROVENANCE (128..159) ] ─────────────────────────

  uint8 internal constant BitSourceSoma = 128;
  uint8 internal constant BitSourceWildcat = 129;

  uint256 internal constant MaskSourceSoma = 1 << BitSourceSoma;
  uint256 internal constant MaskSourceWildcat = 1 << BitSourceWildcat;

  // ░░▒▒▓▓██ [ BANK 0: PROTOCOL SANCTIONS ] ───────────────────────────────────

  /// @dev outside MaskAllRestrictions so a borrower can override the sentinel check independently of KYC policy.
  uint8 internal constant BitSanctioned = 160;
  uint256 internal constant MaskSanctioned = 1 << BitSanctioned;

  // ░░▒▒▓▓██ [ EVENT SOURCE IDS ] ─────────────────────────────────────────────

  uint8 internal constant SourceWildcat = 1;
  uint8 internal constant SourceSoma = 2;

  // ░░▒▒▓▓██ [ HELPERS ] ──────────────────────────────────────────────────────

  // ┌─ mask ─────
  /// @notice return the single-bit mask for `bit` inside a 256-bit bank.
  function mask(uint8 bit) internal pure returns (uint256) {
    return uint256(1) << bit;
  }

  // ┌─ bitId ─────
  /// @notice pack `(bank, bit)` into the storage key used for per-bit expiries.
  function bitId(uint16 bank, uint8 bit) internal pure returns (uint256) {
    return (uint256(bank) << 8) | uint256(bit);
  }
}
