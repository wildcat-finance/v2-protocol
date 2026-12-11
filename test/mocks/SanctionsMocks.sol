// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // SanctionsMocks
//  \ ^ /   KYC flag banks for sanctions tests.
//    V
//
//  SANCTIONS STATUS
//  hasBit(...)
//  setFlags(...)
//  sanction(...)
//  unsanction(...)
// ═════

import { KYCFlags } from 'src/providers/KYCFlags.sol';

// ┌─ SanctionsListMock ────────────────────────────────────────────────────────
contract SanctionsListMock {
  mapping(address account => mapping(uint16 bank => uint256 flags)) internal _flags;

  // ░░▒▒▓▓██ [ SANCTIONS STATUS ] ─────────────────────────────────────────────

  // ┌─ hasBit ─────
  function hasBit(address account, uint16 bank, uint8 bit) external view returns (bool) {
    return (_flags[account][bank] & (uint256(1) << bit)) != 0;
  }

  // ┌─ setFlags ─────
  function setFlags(address account, uint16 bank, uint256 flags) external {
    _flags[account][bank] = flags;
  }

  // ┌─ sanction ─────
  function sanction(address account) external {
    _flags[account][KYCFlags.BankCore] |= KYCFlags.MaskSanctioned;
  }

  // ┌─ unsanction ─────
  function unsanction(address account) external {
    _flags[account][KYCFlags.BankCore] &= ~KYCFlags.MaskSanctioned;
  }
}
