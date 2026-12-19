// SPDX-License-Identifier: Apache-2.0 WITH LicenseRef-Commons-Clause-1.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // KYCRoleProvider
//  \ ^ /   Immutable, bitmask-backed KYC policy provider for v2.x hooks.
//    V
//
//  SETUP
//  constructor(...)
//
//  POLICY
//  policies()
//  meetsPolicy(...)
//
//  CREDENTIALS
//  getCredential(...)
//  validateCredential(...)
// ═════

import { SafeCastLib } from '../libraries/SafeCastLib.sol';
import { BankPolicy, IKYCRegistry } from './IKYCRegistry.sol';
import { IKYCRoleProvider } from './IKYCRoleProvider.sol';
import { IKYCRoleProviderFactory } from './IKYCRoleProviderFactory.sol';

// ┌─ KYCRoleProvider ──────────────────────────────────────────────────────────
/// @notice immutable, ownerless KYC policy provider shared across authorized Wildcat hooks.
///
/// @dev the first bank and `_hasExtraPolicies` are immutable, so checking a single-bank policy
///      needs no storage reads on this provider. issuing a credential also requires
///      `factory.isHooksAuthorized(msg.sender)`.
contract KYCRoleProvider is IKYCRoleProvider {
  using SafeCastLib for uint256;

  bool public constant override isPullProvider = true;

  IKYCRegistry public immutable override registry;
  IKYCRoleProviderFactory public immutable override factory;
  uint16 internal immutable _primaryBank;
  uint256 internal immutable _primaryRequiredMask;
  uint256 internal immutable _primaryForbiddenMask;
  bool internal immutable _hasExtraPolicies;

  string public override name;

  BankPolicy[] internal _extraPolicies;

  // ░░▒▒▓▓██ [ SETUP ] ────────────────────────────────────────────────────────

  // ┌─ constructor ─────
  /// @param registry_ shared `KYCRegistry` holding lender flag banks.
  /// @param factory_  factory that checks whether the calling hooks instance has an unreclaimed slot.
  /// @param name_     human-readable policy label.
  /// @param policies_ strictly ascending bank entries with disjoint, non-empty masks and at least one required bit.
  constructor(
    IKYCRegistry registry_,
    IKYCRoleProviderFactory factory_,
    string memory name_,
    BankPolicy[] memory policies_
  ) {
    if (address(registry_) == address(0)) revert InvalidRegistry();
    if (address(factory_) == address(0)) revert InvalidFactory();

    uint256 len = policies_.length;
    if (len == 0) revert InvalidPolicy();

    bool hasRequired;
    for (uint256 i; i < len; ++i) {
      BankPolicy memory p = policies_[i];
      if (i != 0 && p.bank <= policies_[i - 1].bank) revert InvalidPolicy();
      if ((p.requiredMask | p.forbiddenMask) == 0) revert InvalidPolicy();
      if ((p.requiredMask & p.forbiddenMask) != 0) revert InvalidPolicy();
      if (p.requiredMask != 0) hasRequired = true;
    }
    if (!hasRequired) revert InvalidPolicy();

    registry = registry_;
    factory = factory_;
    name = name_;
    _primaryBank = policies_[0].bank;
    _primaryRequiredMask = policies_[0].requiredMask;
    _primaryForbiddenMask = policies_[0].forbiddenMask;
    _hasExtraPolicies = len > 1;

    for (uint256 i = 1; i < len; ++i) {
      _extraPolicies.push(policies_[i]);
    }
  }

  // ░░▒▒▓▓██ [ POLICY ] ───────────────────────────────────────────────────────

  // ┌─ policies ─────
  /// @notice return every bank policy enforced by this provider, ordered by ascending bank index.
  function policies() public view override returns (BankPolicy[] memory result) {
    uint256 extraLen = _extraPolicies.length;
    result = new BankPolicy[](extraLen + 1);
    result[0] =
      BankPolicy({ bank: _primaryBank, requiredMask: _primaryRequiredMask, forbiddenMask: _primaryForbiddenMask });
    for (uint256 i; i < extraLen; ++i) {
      result[i + 1] = _extraPolicies[i];
    }
  }

  // ┌─ meetsPolicy ─────
  /// @notice report whether `account` meets this policy. anyone can check.
  function meetsPolicy(address account) public view override returns (bool) {
    if (!_hasExtraPolicies) {
      return registry.meetsBank(account, _primaryBank, _primaryRequiredMask, _primaryForbiddenMask);
    }
    return registry.meetsPolicies(account, policies());
  }

  // ░░▒▒▓▓██ [ CREDENTIALS ] ──────────────────────────────────────────────────

  // ┌─ getCredential ─────
  /// @notice return the current block timestamp for an eligible wallet on an authorized hooks instance.
  ///
  /// @dev an unauthorized caller or an ineligible wallet gets zero. issuing a credential past
  ///      `type(uint32).max` reverts.
  function getCredential(address account) public view override returns (uint32) {
    if (!factory.isHooksAuthorized(msg.sender)) return 0;
    return meetsPolicy(account) ? block.timestamp.toUint32() : 0;
  }

  // ┌─ validateCredential ─────
  /// @dev same result as `getCredential(account)` for any payload, empty or not.
  function validateCredential(address account, bytes calldata) external view override returns (uint32) {
    return getCredential(account);
  }
}
