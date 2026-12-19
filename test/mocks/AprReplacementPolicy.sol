// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // AprReplacementPolicy
//  \ ^ /   Test-only alternative APR selection and recording.
//    V
//
//  APR SELECTION
//  _selectAprUpdate(...)
// ═════

import { AprValidationPolicy } from './AprValidationPolicy.sol';

// ┌─ AprReplacementPolicy ─────────────────────────────────────────────────────
/// @dev test-only replacement calculation. term routing and APR bounds belong to the assembly.
abstract contract AprReplacementPolicy is AprValidationPolicy {
  event AprDefaultSelected(address indexed market, uint16 annualInterestUnits, uint16 reserveRatioBips);

  mapping(address => uint16) public lastSelectedApr;

  // ░░▒▒▓▓██ [ APR SELECTION ] ────────────────────────────────────────────────

  // ┌─ _selectAprUpdate ─────
  function _selectAprUpdate(uint16 annualInterestUnits)
    internal
    returns (uint16 effectiveApr, uint16 effectiveReserve)
  {
    // deliberately differs from the temporary-reserve calculation. don't call that default first.
    lastSelectedApr[msg.sender] = annualInterestUnits;
    emit AprDefaultSelected(msg.sender, annualInterestUnits, 3_333);
    return (annualInterestUnits, 3_333);
  }
}
