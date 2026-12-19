// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // PeriodicAprMarketMock
//  \ ^ /   Mutable APR response for periodic hook tests.
//    V
//
//  APR CONFIGURATION
//  constructor(...)
//  setAnnualInterestUnits(...)
// ═════

// ┌─ PeriodicAprMarketMock ────────────────────────────────────────────────────
contract PeriodicAprMarketMock {
  uint256 public annualInterestUnits;

  // ░░▒▒▓▓██ [ APR CONFIGURATION ] ────────────────────────────────────────────

  // ┌─ constructor ─────
  constructor(uint256 initialAnnualInterestUnits) {
    annualInterestUnits = initialAnnualInterestUnits;
  }

  // ┌─ setAnnualInterestUnits ─────
  function setAnnualInterestUnits(uint256 newAnnualInterestUnits) external {
    annualInterestUnits = newAnnualInterestUnits;
  }
}
