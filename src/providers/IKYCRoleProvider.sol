// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // IKYCRoleProvider
//  \ ^ /   Immutable, bitmask-backed KYC role provider interface.
//    V
//
//  CONFIGURATION
//  registry()
//  factory()
//  name()
//  policies()
//
//  POLICY
//  meetsPolicy(...)
// ═════

import '../access/IRoleProvider.sol';
import './IKYCRegistry.sol';
import './IKYCRoleProviderFactory.sol';

// ┌─ IKYCRoleProvider ─────────────────────────────────────────────────────────
/// @notice read-only, ownerless policy provider backed by `IKYCRegistry` and gated by
///         `IKYCRoleProviderFactory`.
///
/// @dev anyone can call `meetsPolicy`. `getCredential` and `validateCredential` return zero
///      unless the calling hooks instance has an unreclaimed slot on `factory`.
interface IKYCRoleProvider is IRoleProvider {
  // ░░▒▒▓▓██ [ ERRORS ] ───────────────────────────────────────────────────────

  /// @dev registry address can't be zero.
  error InvalidRegistry();

  /// @dev factory address can't be zero.
  error InvalidFactory();

  /// @dev bank IDs must be strictly increasing. each bank must test at least one bit with disjoint
  ///      masks, and the policy must require at least one bit across all banks.
  error InvalidPolicy();

  // ░░▒▒▓▓██ [ CONFIGURATION ] ────────────────────────────────────────────────

  // ┌─ registry ─────
  /// @notice return the flag registry queried by this policy.
  function registry() external view returns (IKYCRegistry);

  // ┌─ factory ─────
  /// @notice return the factory that gates calling hooks instances on an unreclaimed slot.
  function factory() external view returns (IKYCRoleProviderFactory);

  // ┌─ name ─────
  /// @notice return the human-readable label for this policy.
  function name() external view returns (string memory);

  // ┌─ policies ─────
  /// @notice return every `(bank, requiredMask, forbiddenMask)` constraint enforced by this policy.
  function policies() external view returns (BankPolicy[] memory);

  // ░░▒▒▓▓██ [ POLICY ] ───────────────────────────────────────────────────────

  // ┌─ meetsPolicy ─────
  /// @notice report whether `account` satisfies all bank masks in this policy.
  function meetsPolicy(address account) external view returns (bool);
}
