// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // IKYCRegistry
//  \ ^ /   Lender registration and paged 256-bit KYC flag cache.
//    V
//
//  KEEPERS
//  isKeeper(...)
//  setKeeper(...)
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
//  setBitExpiry(...)
//  setBitExpiries(...)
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
// ═════

import '../access/IManagedRoleProvider.sol';

/// @notice required and forbidden active-high bitmasks for one 256-bit register bank.
///
/// @param bank          16-bit bank index (`0` = core, `1` = countries, `2+` = extensions).
/// @param requiredMask  bits that must all be set and unexpired.
/// @param forbiddenMask bits that must all be clear, ignoring expiry.
struct BankPolicy {
  uint16 bank;
  uint256 requiredMask;
  uint256 forbiddenMask;
}

/// @notice full-word replacement for one lender register bank.
struct BankReplacement {
  address account;
  uint16 bank;
  uint256 flags;
  uint8 sourceId;
}

/// @notice masked set/clear update for one lender register bank.
struct BankUpdate {
  address account;
  uint16 bank;
  uint256 setMask;
  uint256 clearMask;
  uint8 sourceId;
}

/// @notice optional inclusive per-bit expiry (`expiresAt == 0` removes expiry).
struct BitExpiryInput {
  address account;
  uint16 bank;
  uint8 bit;
  uint40 expiresAt;
}

// ┌─ IKYCRegistry ─────────────────────────────────────────────────────────────
/// @notice Wildcat-owned lender registry and paged 256-bit KYC flag cache.
///
/// @dev schema-agnostic and external-call-free. every bit is active-high (`1` = present, `0` =
///      absent). required bits enforce optional per-bit `expiresAt`; forbidden bits ignore expiry
///      so restrictions stay blocking until a keeper clears them.
interface IKYCRegistry is IManagedRoleProvider {
  // ░░▒▒▓▓██ [ EVENTS ] ───────────────────────────────────────────────────────

  /// @notice emitted when the administrator grants or revokes keeper authority.
  event KeeperUpdated(address indexed administrator, address indexed keeper, bool allowed);

  /// @notice emitted when a wallet enters the registered lender set.
  event LenderRegistered(address indexed account);

  /// @notice emitted when an empty wallet is pruned from the registered lender set.
  event LenderRemoved(address indexed caller, address indexed account);

  /// @notice emitted when a keeper writes a lender's 256-bit register bank.
  event BankUpdated(
    address indexed keeper,
    address indexed account,
    uint16 indexed bank,
    uint256 previousFlags,
    uint256 newFlags,
    uint8 sourceId
  );

  /// @notice emitted when a keeper sets or clears an optional per-bit expiry timestamp.
  event BitExpiryUpdated(
    address indexed keeper,
    address indexed account,
    uint16 indexed bank,
    uint8 bit,
    uint40 expiresAt
  );

  // ░░▒▒▓▓██ [ ERRORS ] ───────────────────────────────────────────────────────

  /// @dev caller isn't an authorized keeper.
  error CallerNotKeeper();

  /// @dev caller is neither an authorized keeper nor the registry administrator.
  error CallerNotKeeperOrAdministrator();

  /// @dev lender account can't be zero.
  error InvalidAccount();

  /// @dev keeper address can't be zero.
  error InvalidKeeper();

  /// @dev `setMask` and `clearMask` can't share bits.
  error OverlappingMasks();

  /// @dev can't attach a nonzero `expiresAt` to a bit that isn't currently set.
  error BitNotSet();

  /// @dev wallet is already in the registered lender set.
  error AlreadyRegistered();

  /// @dev wallet isn't in the registered lender set.
  error LenderNotRegistered();

  /// @dev can't prune a wallet that still has nonzero flags in any bank.
  error LenderHasFlags();

  /// @dev pagination `start` exceeds `end`.
  error InvalidPaginationRange();

  // ░░▒▒▓▓██ [ KEEPERS ] ──────────────────────────────────────────────────────

  // ┌─ isKeeper ─────
  /// @notice report whether `keeper` can write lender flags and expiries.
  function isKeeper(address keeper) external view returns (bool);

  // ┌─ setKeeper ─────
  /// @notice grant or revoke keeper authority over flag updates.
  function setKeeper(address keeper, bool allowed) external;

  // ░░▒▒▓▓██ [ REGISTRATION ] ─────────────────────────────────────────────────

  // ┌─ register ─────
  /// @notice enroll `msg.sender` into the registered lender set with zero flags.
  function register() external;

  // ┌─ pruneUnverifiedLenders ─────
  /// @notice remove registered wallets whose banks are all zero.
  ///
  /// @dev atomic batch: any unregistered wallet or wallet with nonzero flags reverts the call.
  function pruneUnverifiedLenders(address[] calldata accounts) external;

  // ░░▒▒▓▓██ [ FLAGS AND EXPIRIES ] ───────────────────────────────────────────

  // ┌─ replaceBank ─────
  /// @notice overwrite one lender's 256-bit bank atomically, auto-registering if nonzero.
  function replaceBank(BankReplacement calldata input) external;

  // ┌─ replaceBanks ─────
  /// @notice overwrite a batch of lender register banks atomically.
  function replaceBanks(BankReplacement[] calldata inputs) external;

  // ┌─ updateBank ─────
  /// @notice set and clear disjoint bitmasks on one lender's bank atomically.
  function updateBank(BankUpdate calldata input) external;

  // ┌─ updateBanks ─────
  /// @notice apply a batch of masked bank updates atomically.
  function updateBanks(BankUpdate[] calldata inputs) external;

  // ┌─ setBitExpiry ─────
  /// @notice set or clear an inclusive `expiresAt` timestamp on one lender bit.
  function setBitExpiry(BitExpiryInput calldata input) external;

  // ┌─ setBitExpiries ─────
  /// @notice set or clear a batch of per-bit expiries atomically.
  function setBitExpiries(BitExpiryInput[] calldata inputs) external;

  // ┌─ syncFlags ─────
  /// @notice apply bank replacements, masked bank updates, and per-bit expiries atomically.
  ///
  /// @dev runs `replacements`, then `updates`, then `expiries`, so newly set bits can receive
  ///      expiries in the same transaction without an unguarded block in between.
  function syncFlags(
    BankReplacement[] calldata replacements,
    BankUpdate[] calldata updates,
    BitExpiryInput[] calldata expiries
  )
    external;

  // ░░▒▒▓▓██ [ QUERIES ] ──────────────────────────────────────────────────────

  // ┌─ isRegistered ─────
  /// @notice report whether `account` is in the registered lender set.
  function isRegistered(address account) external view returns (bool);

  // ┌─ getRegisteredLendersCount ─────
  /// @notice count wallets in the registered lender set.
  function getRegisteredLendersCount() external view returns (uint256);

  // ┌─ getRegisteredLenders ─────
  /// @notice return a half-open `[start, end)` page of registered lenders.
  ///
  /// @dev clamps `end` to the set length. ordering shifts when wallets are pruned.
  function getRegisteredLenders(uint256 start, uint256 end) external view returns (address[] memory lenders);

  // ┌─ getFlags ─────
  /// @notice return the active-high 256-bit flag word stored for `(account, bank)`.
  function getFlags(address account, uint16 bank) external view returns (uint256);

  // ┌─ getExpiringMask ─────
  /// @notice return the bitmask of set flags on `(account, bank)` that carry a nonzero expiry.
  function getExpiringMask(address account, uint16 bank) external view returns (uint256);

  // ┌─ getBitExpiry ─────
  /// @notice return the active `expiresAt` for `(account, bank, bit)`, or zero if non-expiring or unset.
  function getBitExpiry(address account, uint16 bank, uint8 bit) external view returns (uint40);

  // ┌─ getNonZeroBankCount ─────
  /// @notice count banks currently holding nonzero flags for `account`.
  function getNonZeroBankCount(address account) external view returns (uint256);

  // ┌─ hasBit ─────
  /// @notice report whether `(bank, bit)` is set on `account`, ignoring expiry.
  function hasBit(address account, uint16 bank, uint8 bit) external view returns (bool);

  // ┌─ hasActiveBit ─────
  /// @notice report whether `(bank, bit)` is set on `account` and unexpired at `block.timestamp`.
  function hasActiveBit(address account, uint16 bank, uint8 bit) external view returns (bool);

  // ┌─ meetsBank ─────
  /// @notice report whether `account` satisfies `requiredMask` (active) and `forbiddenMask` (absent) on `bank`.
  function meetsBank(
    address account,
    uint16 bank,
    uint256 requiredMask,
    uint256 forbiddenMask
  )
    external
    view
    returns (bool);

  // ┌─ meetsPolicies ─────
  /// @notice report whether `account` satisfies every `BankPolicy` entry in `policies`.
  function meetsPolicies(address account, BankPolicy[] calldata policies) external view returns (bool);
}
