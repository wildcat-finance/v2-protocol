// SPDX-License-Identifier: MIT
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // IKYCRoleProviderFactory
//  \ ^ /   Policy catalog, borrower allowances, and hooks authorization.
//    V
//
//  CONFIGURATION
//  registry()
//  slotReclamationEnabled()
//  setHooksFactory(...)
//  setSlotReclamationEnabled(...)
//  setBorrowerAllowance(...)
//
//  POLICY CATALOG
//  deployRoleProvider(...)
//  setProviderAttachmentEnabled(...)
//  policyProvider(...)
//  isRoleProvider(...)
//  isProviderAttachmentEnabled(...)
//  getRoleProvidersCount()
//  getRoleProviders()
//  getRoleProviders(...)
//
//  ENTITLEMENTS
//  authorizeHooks(...)
//  authorizeHooks(...)
//  reduceUnusedSlots(...)
//  migrateHooksBorrower(...)
//  reclaimClosedMarket(...)
//  reclaimClosedMarkets(...)
//  isHooksAuthorized(...)
//  getHooksOverage(...)
//
//  QUERIES
//  isApprovedHooksFactory(...)
//  getApprovedHooksFactories()
//  borrowerAllowance(...)
//  usedSlots(...)
//  getHooksAuthorization(...)
//  getBorrowerAuthorizedHooksCount(...)
//  getBorrowerAuthorizedHooks(...)
//  closedMarketReclaimed(...)
// ═════

import '../access/IManagedRoleProvider.sol';
import '../access/IRoleProviderFactory.sol';
import './IKYCRegistry.sol';

/// @notice authorization record and market-slot ceiling for one hooks instance.
///
/// @param hooksFactory         allowlisted `HooksFactory` that deployed this hooks instance.
/// @param borrower             pinned allowance account charged for slots and credited on refunds or reclaims.
/// @param approvedMarketCount  ceiling checked against `HooksFactory.getMarketsForHooksInstanceCount`.
/// @param reclaimedMarketCount closed markets already reclaimed on this hooks instance.
struct HooksAuthorization {
  address hooksFactory;
  address borrower;
  uint32 approvedMarketCount;
  uint32 reclaimedMarketCount;
}

/// @notice closed-market target for slot reclamation.
struct ClosedMarketClaim {
  address hooksInstance;
  uint256 marketIndex;
}

/// @notice calldata payload decoded by `IRoleProviderFactory.createRoleProvider`.
///
/// @dev deploys nothing. authorizes `msg.sender` (the calling hooks instance) and returns an
///      existing admin-deployed `provider` so `BaseAccessControls` attaches it in one tx.
struct KYCRoleProviderAttachInputs {
  address hooksFactory;
  address provider;
  uint32 targetApprovedMarketCount;
  ClosedMarketClaim[] closedMarketsToReclaim;
}

// ┌─ IKYCRoleProviderFactory ──────────────────────────────────────────────────
/// @notice singleton factory for canonical KYC policies and onchain borrower market entitlements.
///
/// @dev entitlements count markets across every `KYCRoleProvider` deployed here. lowering a
///      borrower's allowance caps new slots only; live authorized hooks keep working.
interface IKYCRoleProviderFactory is IManagedRoleProvider, IRoleProviderFactory {
  // ░░▒▒▓▓██ [ EVENTS ] ───────────────────────────────────────────────────────

  /// @notice emitted when a `HooksFactory` address is added to or removed from the allowlist.
  event HooksFactoryUpdated(address indexed administrator, address indexed hooksFactory, bool allowed);

  /// @notice emitted when the administrator deploys a canonical `KYCRoleProvider` policy.
  event RoleProviderDeployed(address indexed provider, bytes32 indexed policyHash, string name, BankPolicy[] policies);

  /// @notice emitted when a policy is enabled or disabled for new `createRoleProvider` attachments.
  event ProviderAttachmentEnabledUpdated(address indexed administrator, address indexed provider, bool enabled);

  /// @notice emitted when closed-market slot reclamation is toggled.
  event SlotReclamationEnabledUpdated(address indexed administrator, bool enabled);

  /// @notice emitted when a borrower's forward-looking market allowance changes.
  event BorrowerAllowanceUpdated(
    address indexed administrator,
    address indexed borrower,
    uint32 previousAllowance,
    uint32 newAllowance
  );

  /// @notice emitted when a hooks instance is authorized or its approved market count increases.
  event HooksAuthorized(
    address indexed hooksFactory,
    address indexed hooksInstance,
    address indexed borrower,
    uint32 previousApprovedMarketCount,
    uint32 newApprovedMarketCount
  );

  /// @notice emitted when unused pre-allocated slots above deployed market count are refunded.
  event UnusedSlotsReduced(
    address indexed hooksInstance,
    address indexed borrower,
    uint32 previousApprovedMarketCount,
    uint32 newApprovedMarketCount
  );

  /// @notice emitted when a hooks instance's pinned allowance owner migrates after hooks-admin transfer.
  event HooksBorrowerMigrated(
    address indexed caller,
    address indexed hooksInstance,
    address indexed previousBorrower,
    address newBorrower,
    uint32 activeSlotsMoved
  );

  /// @notice emitted when a permanently closed market returns one slot to its borrower's allowance.
  event ClosedMarketSlotReclaimed(
    address indexed hooksInstance,
    address indexed market,
    address indexed borrower,
    uint256 marketIndex
  );

  // ░░▒▒▓▓██ [ ERRORS ] ───────────────────────────────────────────────────────

  /// @dev registry address can't be zero.
  error InvalidRegistry();

  /// @dev hooks factory is zero or not allowlisted.
  error InvalidHooksFactory();

  /// @dev hooks instance isn't registered on the supplied hooks factory.
  error InvalidHooksInstance();

  /// @dev borrower address can't be zero.
  error InvalidBorrower();

  /// @dev policy needs strictly ascending banks, non-empty disjoint masks, and at least one required bit.
  error InvalidPolicy();

  /// @dev a provider with identical bank policies already exists.
  error PolicyAlreadyDeployed();

  /// @dev provider wasn't deployed by this factory.
  error UnknownRoleProvider();

  /// @dev provider is disabled for new attachments via `createRoleProvider`.
  error ProviderAttachmentDisabled();

  /// @dev supplied hooks factory doesn't match the factory recorded for this hooks instance.
  error HooksFactoryMismatch();

  /// @dev caller is neither the hooks borrower/allowance owner nor the factory administrator.
  error CallerNotHooksBorrowerOrAdmin();

  /// @dev live `hooks.borrower()` diverged from the pinned allowance owner; migrate before expanding.
  error HooksBorrowerMismatch();

  /// @dev live `hooks.borrower()` already matches the pinned allowance owner.
  error BorrowerUnchanged();

  /// @dev target approved market count can't be zero.
  error TargetCannotBeZero();

  /// @dev target approved market count is below the markets already deployed on the hooks instance.
  error TargetBelowCurrentMarkets();

  /// @dev `authorizeHooks` doesn't shrink ceilings; use `reduceUnusedSlots`.
  error TargetBelowApprovedMarkets();

  /// @dev borrower doesn't have enough remaining allowance for the requested slots.
  error InsufficientAllowance();

  /// @dev hooks instance has no active authorization record.
  error HooksNotAuthorized();

  /// @dev reduced count must sit strictly below approved count and at least at deployed count.
  error InvalidSlotReduction();

  /// @dev closed-market slot reclamation is disabled.
  error SlotReclamationDisabled();

  /// @dev market index is outside the authorized and deployed markets on the hooks instance.
  error MarketIndexOutOfBounds();

  /// @dev closed market slot was already reclaimed.
  error MarketAlreadyReclaimed();

  /// @dev market must be permanently closed before reclaiming its slot.
  error MarketNotClosed();

  /// @dev pagination `start` exceeds `end`.
  error InvalidPaginationRange();

  // ░░▒▒▓▓██ [ CONFIGURATION ] ────────────────────────────────────────────────

  // ┌─ registry ─────
  /// @notice return the immutable `KYCRegistry` shared by all providers deployed here.
  function registry() external view returns (IKYCRegistry);

  // ┌─ slotReclamationEnabled ─────
  /// @notice report whether closed markets can return slots to borrower allowances.
  function slotReclamationEnabled() external view returns (bool);

  // ┌─ setHooksFactory ─────
  /// @notice allowlist or disallow a `HooksFactory` for future hooks authorizations.
  function setHooksFactory(address hooksFactory, bool allowed) external;

  // ┌─ setSlotReclamationEnabled ─────
  /// @notice toggle whether closed markets can return slots to borrower allowances.
  function setSlotReclamationEnabled(bool enabled) external;

  // ┌─ setBorrowerAllowance ─────
  /// @notice set a borrower's forward-looking KYC market allowance.
  ///
  /// @dev never disables already-authorized hooks even if `allowance` drops below `usedSlots`.
  function setBorrowerAllowance(address borrower, uint32 allowance) external;

  // ░░▒▒▓▓██ [ POLICY CATALOG ] ───────────────────────────────────────────────

  // ┌─ deployRoleProvider ─────
  /// @notice deploy a canonical `KYCRoleProvider` for strictly ascending, disjoint bank policies.
  function deployRoleProvider(string calldata name, BankPolicy[] calldata policies) external returns (address provider);

  // ┌─ setProviderAttachmentEnabled ─────
  /// @notice enable or disable an existing policy for new attachments via `createRoleProvider`.
  ///
  /// @dev soft deprecation gate on `createRoleProvider` and UI discovery. auth stays hook-level,
  ///      so direct `hooks.addRoleProvider` on an already-authorized hook still works.
  function setProviderAttachmentEnabled(address provider, bool enabled) external;

  // ┌─ policyProvider ─────
  /// @notice return the canonical provider deployed for `policyHash`, or zero if none exists.
  function policyProvider(bytes32 policyHash) external view returns (address);

  // ┌─ isRoleProvider ─────
  /// @notice report whether `provider` was deployed by this factory.
  function isRoleProvider(address provider) external view returns (bool);

  // ┌─ isProviderAttachmentEnabled ─────
  /// @notice report whether `provider` accepts new attachments through `createRoleProvider`.
  function isProviderAttachmentEnabled(address provider) external view returns (bool);

  // ┌─ getRoleProvidersCount ─────
  /// @notice count canonical providers deployed by this factory.
  function getRoleProvidersCount() external view returns (uint256);

  // ┌─ getRoleProviders ─────
  /// @notice return all canonical providers deployed by this factory.
  function getRoleProviders() external view returns (address[] memory);

  // ┌─ getRoleProviders ─────
  /// @notice return a half-open `[start, end)` page of deployed canonical providers.
  function getRoleProviders(uint256 start, uint256 end) external view returns (address[] memory providers);

  // ░░▒▒▓▓██ [ ENTITLEMENTS ] ─────────────────────────────────────────────────

  // ┌─ authorizeHooks ─────
  /// @notice authorize `hooksInstance` or raise its approved market count without reclaiming closed markets.
  function authorizeHooks(address hooksFactory, address hooksInstance, uint32 targetApprovedMarketCount) external;

  // ┌─ authorizeHooks ─────
  /// @notice reclaim optional closed markets, then authorize `hooksInstance` or raise its ceiling.
  ///
  /// @dev already-reclaimed inline claims are skipped so permissionless reclaims don't break
  ///      borrower attaches. closed-market claims on `hooksInstance` offset the expansion charge;
  ///      a zero-net or net-refund true-up bypasses `borrowerAllowance`.
  function authorizeHooks(
    address hooksFactory,
    address hooksInstance,
    uint32 targetApprovedMarketCount,
    ClosedMarketClaim[] calldata closedMarketsToReclaim
  )
    external;

  // ┌─ reduceUnusedSlots ─────
  /// @notice refund pre-allocated slots above the hooks instance's deployed market count.
  function reduceUnusedSlots(address hooksInstance, uint32 newApprovedMarketCount) external;

  // ┌─ migrateHooksBorrower ─────
  /// @notice rebind a hooks instance's pinned allowance owner to its current `borrower()` after rotation.
  ///
  /// @dev callable by the new `hooks.borrower()` or factory administrator. moves only unreclaimed
  ///      slots (`approvedMarketCount - reclaimedMarketCount`) to the new borrower's allowance.
  function migrateHooksBorrower(address hooksInstance) external;

  // ┌─ reclaimClosedMarket ─────
  /// @notice reclaim the slot for a permanently closed market at `marketIndex`.
  ///
  /// @dev refunds `usedSlots` when `hooksInstance` is within its approved market count. if the
  ///      hook has uncovered over-cap markets, absorbs the freed slot into `approvedMarketCount`
  ///      instead so active over-cap markets can't mint spare slots.
  function reclaimClosedMarket(address hooksInstance, uint256 marketIndex) external;

  // ┌─ reclaimClosedMarkets ─────
  /// @notice reclaim a batch of closed markets atomically.
  function reclaimClosedMarkets(ClosedMarketClaim[] calldata claims) external;

  // ┌─ isHooksAuthorized ─────
  /// @notice return whether `hooksInstance` holds an unreclaimed slot for issuing KYC credentials.
  ///
  /// @dev extra markets and allowance cuts leave existing slots in place. reclaiming the last slot ends issuance.
  function isHooksAuthorized(address hooksInstance) external view returns (bool);

  // ┌─ getHooksOverage ─────
  /// @notice return how many deployed markets on `hooksInstance` exceed its approved market count.
  ///
  /// @dev returns zero for hooks without a slot record or with a deployed count within their recorded ceiling.
  function getHooksOverage(address hooksInstance) external view returns (uint256);

  // ░░▒▒▓▓██ [ QUERIES ] ──────────────────────────────────────────────────────

  // ┌─ isApprovedHooksFactory ─────
  /// @notice report whether `hooksFactory` is allowlisted for new authorizations.
  function isApprovedHooksFactory(address hooksFactory) external view returns (bool);

  // ┌─ getApprovedHooksFactories ─────
  /// @notice return all allowlisted `HooksFactory` addresses.
  function getApprovedHooksFactories() external view returns (address[] memory);

  // ┌─ borrowerAllowance ─────
  /// @notice return `borrower`'s forward-looking market allowance.
  function borrowerAllowance(address borrower) external view returns (uint32);

  // ┌─ usedSlots ─────
  /// @notice return unreclaimed market slots reserved across all hooks for `borrower`.
  function usedSlots(address borrower) external view returns (uint32);

  // ┌─ getHooksAuthorization ─────
  /// @notice return the stored authorization record for `hooksInstance`.
  function getHooksAuthorization(address hooksInstance) external view returns (HooksAuthorization memory);

  // ┌─ getBorrowerAuthorizedHooksCount ─────
  /// @notice count hooks instances with a slot record for `borrower`, including fully reclaimed instances.
  function getBorrowerAuthorizedHooksCount(address borrower) external view returns (uint256);

  // ┌─ getBorrowerAuthorizedHooks ─────
  /// @notice return a half-open `[start, end)` page of hooks instances with a slot record for `borrower`.
  function getBorrowerAuthorizedHooks(
    address borrower,
    uint256 start,
    uint256 end
  )
    external
    view
    returns (address[] memory hooksInstances);

  // ┌─ closedMarketReclaimed ─────
  /// @notice report whether `market` has already returned its slot.
  function closedMarketReclaimed(address market) external view returns (bool);
}
