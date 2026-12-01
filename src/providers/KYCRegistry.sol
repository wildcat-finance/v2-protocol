// SPDX-License-Identifier: Apache-2.0 WITH LicenseRef-Commons-Clause-1.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // KYCRegistry
//  \ ^ /   Lender registration and paged 256-bit KYC flag cache.
//    V
//
//  SETUP
//  constructor(...)
//
//  KEEPERS
//  onlyKeeper()
//  onlyKeeperOrAdministrator()
//  setKeeper(...)
//  _setKeeper(...)
//
//  REGISTRATION
//  register()
//  pruneUnverifiedLenders(...)
//
//  FLAGS AND EXPIRIES
//  replaceBank(...)
//  replaceBanks(...)
//  updateBank(...)
//  updateBanks(...)
//  _updateBank(...)
//  _writeBank(...)
//  setBitExpiry(...)
//  setBitExpiries(...)
//  _setBitExpiry(...)
//  syncFlags(...)
//
//  QUERIES
//  isRegistered(...)
//  getRegisteredLendersCount()
//  getRegisteredLenders(...)
//  getFlags(...)
//  getExpiringMask(...)
//  getBitExpiry(...)
//  getNonZeroBankCount(...)
//  hasBit(...)
//  hasActiveBit(...)
//  meetsBank(...)
//  meetsPolicies(...)
//  _meetsBank(...)
// ═════

import { EnumerableSet } from 'openzeppelin/contracts/utils/structs/EnumerableSet.sol';
import { LibBit } from 'solady/utils/LibBit.sol';
import { BankPolicy, BankReplacement, BankUpdate, BitExpiryInput, IKYCRegistry } from './IKYCRegistry.sol';
import { ManagedRoleProvider } from './ManagedRoleProvider.sol';

// ┌─ KYCRegistry ──────────────────────────────────────────────────────────────
/// @notice store registered lenders and their 256-bit KYC flag banks.
///
/// @dev makes no external calls; offchain keepers reconcile upstream KYC data here. a set bit
///      means present. non-expiring flags skip expiry writes, and policy checks only read
///      `_expiries` for expiring required bits; forbidden bits block until a keeper clears them.
contract KYCRegistry is IKYCRegistry, ManagedRoleProvider {
  using EnumerableSet for EnumerableSet.AddressSet;

  mapping(address keeper => bool allowed) public override isKeeper;

  EnumerableSet.AddressSet internal _registeredLenders;

  mapping(address account => mapping(uint16 bank => uint256 flags)) internal _flags;
  mapping(address account => mapping(uint16 bank => uint256 expiringMask)) internal _expiring;
  mapping(address account => mapping(uint256 bitId => uint40 expiresAt)) internal _expiries;
  mapping(address account => uint256 count) internal _nonZeroBankCount;

  // ░░▒▒▓▓██ [ SETUP ] ────────────────────────────────────────────────────────

  // ┌─ constructor ─────
  /// @param administrator_ initial nonzero authority over keeper management and admin transfers.
  /// @param initialKeepers initial nonzero keeper addresses authorized to sync flags.
  constructor(address administrator_, address[] memory initialKeepers) ManagedRoleProvider(administrator_) {
    for (uint256 i; i < initialKeepers.length; ++i) {
      _setKeeper(initialKeepers[i], true);
    }
  }

  // ░░▒▒▓▓██ [ KEEPERS ] ──────────────────────────────────────────────────────

  // ┌─ onlyKeeper ─────
  modifier onlyKeeper() {
    if (!isKeeper[msg.sender]) revert CallerNotKeeper();
    _;
  }

  // ┌─ onlyKeeperOrAdministrator ─────
  modifier onlyKeeperOrAdministrator() {
    if (!isKeeper[msg.sender] && msg.sender != administrator) revert CallerNotKeeperOrAdministrator();
    _;
  }

  // ┌─ setKeeper ─────
  /// @notice grant or revoke keeper authority over lender flag writes.
  function setKeeper(address keeper, bool allowed) external override onlyAdministrator {
    _setKeeper(keeper, allowed);
  }

  // ┌─ _setKeeper ─────
  function _setKeeper(address keeper, bool allowed) internal {
    if (keeper == address(0)) revert InvalidKeeper();
    isKeeper[keeper] = allowed;
    emit KeeperUpdated(administrator, keeper, allowed);
  }

  // ░░▒▒▓▓██ [ REGISTRATION ] ─────────────────────────────────────────────────

  // ┌─ register ─────
  /// @notice enroll `msg.sender` into the registered lender set with zero flags.
  ///
  /// @dev reverts if `msg.sender` is already registered. only keepers can write flags.
  function register() external override {
    if (!_registeredLenders.add(msg.sender)) revert AlreadyRegistered();
    emit LenderRegistered(msg.sender);
  }

  // ┌─ pruneUnverifiedLenders ─────
  /// @notice remove registered wallets whose banks are all zero.
  ///
  /// @dev one unregistered wallet or one set flag reverts the whole batch.
  function pruneUnverifiedLenders(address[] calldata accounts) external override onlyKeeperOrAdministrator {
    for (uint256 i; i < accounts.length; ++i) {
      address account = accounts[i];
      if (!_registeredLenders.contains(account)) revert LenderNotRegistered();
      if (_nonZeroBankCount[account] != 0) revert LenderHasFlags();

      _registeredLenders.remove(account);
      emit LenderRemoved(msg.sender, account);
    }
  }

  // ░░▒▒▓▓██ [ FLAGS AND EXPIRIES ] ───────────────────────────────────────────

  // ┌─ replaceBank ─────
  /// @notice overwrite one lender's 256-bit bank, auto-registering if nonzero.
  function replaceBank(BankReplacement calldata input) external override onlyKeeper {
    _writeBank(input.account, input.bank, input.flags, input.sourceId);
  }

  // ┌─ replaceBanks ─────
  /// @notice overwrite a batch of lender banks; any invalid entry reverts the whole call.
  function replaceBanks(BankReplacement[] calldata inputs) external override onlyKeeper {
    for (uint256 i; i < inputs.length; ++i) {
      BankReplacement calldata input = inputs[i];
      _writeBank(input.account, input.bank, input.flags, input.sourceId);
    }
  }

  // ┌─ updateBank ─────
  /// @notice set and clear disjoint bitmasks on one lender's bank.
  function updateBank(BankUpdate calldata input) external override onlyKeeper {
    _updateBank(input);
  }

  // ┌─ updateBanks ─────
  /// @notice apply a batch of masked bank updates; any invalid entry reverts the whole call.
  function updateBanks(BankUpdate[] calldata inputs) external override onlyKeeper {
    for (uint256 i; i < inputs.length; ++i) {
      _updateBank(inputs[i]);
    }
  }

  // ┌─ _updateBank ─────
  function _updateBank(BankUpdate calldata input) internal {
    if ((input.setMask & input.clearMask) != 0) revert OverlappingMasks();
    uint256 nextFlags = (_flags[input.account][input.bank] | input.setMask) & ~input.clearMask;
    _writeBank(input.account, input.bank, nextFlags, input.sourceId);
  }

  // ┌─ _writeBank ─────
  function _writeBank(address account, uint16 bank, uint256 newFlags, uint8 sourceId) internal {
    if (account == address(0)) revert InvalidAccount();

    uint256 prevFlags = _flags[account][bank];
    if (prevFlags != newFlags) {
      if (prevFlags == 0) {
        if (_registeredLenders.add(account)) emit LenderRegistered(account);
        ++_nonZeroBankCount[account];
      } else if (newFlags == 0) {
        --_nonZeroBankCount[account];
      }

      _flags[account][bank] = newFlags;

      // clearing a flag leaves its old timestamp in `_expiries`; drop the marker so a later grant can't revive it.
      uint256 prevExpiring = _expiring[account][bank];
      uint256 nextExpiring = prevExpiring & newFlags;
      if (nextExpiring != prevExpiring) _expiring[account][bank] = nextExpiring;
    }

    emit BankUpdated(msg.sender, account, bank, prevFlags, newFlags, sourceId);
  }

  // ┌─ setBitExpiry ─────
  /// @notice set or clear an inclusive `expiresAt` timestamp on one lender bit.
  function setBitExpiry(BitExpiryInput calldata input) external override onlyKeeper {
    _setBitExpiry(input);
  }

  // ┌─ setBitExpiries ─────
  /// @notice set or clear a batch of per-bit expiries; any invalid entry reverts the whole call.
  function setBitExpiries(BitExpiryInput[] calldata inputs) external override onlyKeeper {
    for (uint256 i; i < inputs.length; ++i) {
      _setBitExpiry(inputs[i]);
    }
  }

  // ┌─ _setBitExpiry ─────
  function _setBitExpiry(BitExpiryInput calldata input) internal {
    if (input.account == address(0)) revert InvalidAccount();

    uint256 bitMask = uint256(1) << input.bit;
    uint256 key = (uint256(input.bank) << 8) | uint256(input.bit);

    if (input.expiresAt != 0) {
      // keep `_expiring` a subset of `_flags` so an unset bit can't carry a latent expiry.
      if ((_flags[input.account][input.bank] & bitMask) == 0) revert BitNotSet();
      _expiring[input.account][input.bank] |= bitMask;
      _expiries[input.account][key] = input.expiresAt;
    } else {
      uint256 prevExpiring = _expiring[input.account][input.bank];
      if ((prevExpiring & bitMask) != 0) {
        _expiring[input.account][input.bank] = prevExpiring & ~bitMask;
        delete _expiries[input.account][key];
      }
    }

    emit BitExpiryUpdated(msg.sender, input.account, input.bank, input.bit, input.expiresAt);
  }

  // ┌─ syncFlags ─────
  /// @notice apply bank replacements, masked bank updates, and per-bit expiries in one call.
  ///
  /// @dev runs replacements, then masked updates, then expiries, so a keeper can grant a bit
  ///      and set its expiry in the same transaction.
  function syncFlags(
    BankReplacement[] calldata replacements,
    BankUpdate[] calldata updates,
    BitExpiryInput[] calldata expiries
  )
    external
    override
    onlyKeeper
  {
    for (uint256 i; i < replacements.length; ++i) {
      BankReplacement calldata r = replacements[i];
      _writeBank(r.account, r.bank, r.flags, r.sourceId);
    }
    for (uint256 i; i < updates.length; ++i) {
      _updateBank(updates[i]);
    }
    for (uint256 i; i < expiries.length; ++i) {
      _setBitExpiry(expiries[i]);
    }
  }

  // ░░▒▒▓▓██ [ QUERIES ] ──────────────────────────────────────────────────────

  // ┌─ isRegistered ─────
  function isRegistered(address account) external view override returns (bool) {
    return _registeredLenders.contains(account);
  }

  // ┌─ getRegisteredLendersCount ─────
  function getRegisteredLendersCount() external view override returns (uint256) {
    return _registeredLenders.length();
  }

  // ┌─ getRegisteredLenders ─────
  function getRegisteredLenders(uint256 start, uint256 end) external view override returns (address[] memory lenders) {
    if (start > end) revert InvalidPaginationRange();
    uint256 total = _registeredLenders.length();
    if (end > total) end = total;
    if (start >= end) return new address[](0);

    lenders = new address[](end - start);
    for (uint256 i; i < lenders.length; ++i) {
      lenders[i] = _registeredLenders.at(start + i);
    }
  }

  // ┌─ getFlags ─────
  function getFlags(address account, uint16 bank) external view override returns (uint256) {
    return _flags[account][bank];
  }

  // ┌─ getExpiringMask ─────
  function getExpiringMask(address account, uint16 bank) external view override returns (uint256) {
    return _expiring[account][bank];
  }

  // ┌─ getBitExpiry ─────
  /// @dev clearing a flag leaves its old timestamp in `_expiries`; gate reads on `_expiring`.
  function getBitExpiry(address account, uint16 bank, uint8 bit) external view override returns (uint40) {
    if ((_expiring[account][bank] & (uint256(1) << bit)) == 0) return 0;
    return _expiries[account][(uint256(bank) << 8) | uint256(bit)];
  }

  // ┌─ getNonZeroBankCount ─────
  function getNonZeroBankCount(address account) external view override returns (uint256) {
    return _nonZeroBankCount[account];
  }

  // ┌─ hasBit ─────
  /// @dev ignores expiry, so expired restrictions still read as set until a keeper clears them.
  function hasBit(address account, uint16 bank, uint8 bit) external view override returns (bool) {
    return (_flags[account][bank] & (uint256(1) << bit)) != 0;
  }

  // ┌─ hasActiveBit ─────
  function hasActiveBit(address account, uint16 bank, uint8 bit) external view override returns (bool) {
    uint256 bitMask = uint256(1) << bit;
    if ((_flags[account][bank] & bitMask) == 0) return false;
    if ((_expiring[account][bank] & bitMask) == 0) return true;
    return block.timestamp <= _expiries[account][(uint256(bank) << 8) | uint256(bit)];
  }

  // ┌─ meetsBank ─────
  function meetsBank(
    address account,
    uint16 bank,
    uint256 requiredMask,
    uint256 forbiddenMask
  )
    external
    view
    override
    returns (bool)
  {
    return _meetsBank(account, bank, requiredMask, forbiddenMask);
  }

  // ┌─ meetsPolicies ─────
  function meetsPolicies(address account, BankPolicy[] calldata policies) external view override returns (bool) {
    for (uint256 i; i < policies.length; ++i) {
      if (!_meetsBank(account, policies[i].bank, policies[i].requiredMask, policies[i].forbiddenMask)) {
        return false;
      }
    }
    return true;
  }

  // ┌─ _meetsBank ─────
  function _meetsBank(
    address account,
    uint16 bank,
    uint256 requiredMask,
    uint256 forbiddenMask
  )
    internal
    view
    returns (bool)
  {
    uint256 flags = _flags[account][bank];
    if ((flags & requiredMask) != requiredMask) return false;
    if ((flags & forbiddenMask) != 0) return false;
    if (requiredMask == 0) return true;

    // only required bits expire; forbidden bits were already checked raw above.
    uint256 expiringRequired = _expiring[account][bank] & requiredMask;
    if (expiringRequired == 0) return true;

    mapping(uint256 => uint40) storage expiries = _expiries[account];
    uint256 bankPrefix = uint256(bank) << 8;
    while (expiringRequired != 0) {
      uint256 bit = LibBit.ffs(expiringRequired);
      if (block.timestamp > expiries[bankPrefix | bit]) return false;
      expiringRequired &= expiringRequired - 1;
    }
    return true;
  }
}
