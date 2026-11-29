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
/// @dev `getCredential` and `validateCredential` require `msg.sender` to be an authorized hooks
///      instance on `factory`. `meetsPolicy` stays ungated for offchain previews.
interface IKYCRoleProvider is IRoleProvider {
  // ░░▒▒▓▓██ [ ERRORS ] ───────────────────────────────────────────────────────

  /// @dev registry address can't be zero.
  error InvalidRegistry();

  /// @dev factory address can't be zero.
  error InvalidFactory();

  /// @dev policy needs strictly ascending banks, non-empty disjoint masks, and at least one required bit.
  error InvalidPolicy();

  // ░░▒▒▓▓██ [ CONFIGURATION ] ────────────────────────────────────────────────

  // ┌─ registry ─────
  /// @notice return the flag registry queried by this policy.
  function registry() external view returns (IKYCRegistry);

  // ┌─ factory ─────
  /// @notice return the entitlement factory checked before issuing credentials.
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
