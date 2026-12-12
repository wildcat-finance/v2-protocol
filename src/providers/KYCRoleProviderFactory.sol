// SPDX-License-Identifier: Apache-2.0 WITH LicenseRef-Commons-Clause-1.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // KYCRoleProviderFactory
//  \ ^ /   Canonical KYC policies, borrower allowances, and hooks authorization.
//    V
//
//  EXTERNAL INTERFACES
//  IKYCHooksFactory.isHooksInstance(...)
//  IKYCHooksFactory.getMarketsForHooksInstanceCount(...)
//  IKYCHooksFactory.getMarketsForHooksInstance(...)
//  IKYCHooksInstance.borrower()
//  IKYCMarket.updateState()
//  IKYCMarket.isClosed()
//  IKYCMarket.scaledTotalSupply()
//
//  SETUP
//  constructor(...)
//
//  CONFIGURATION
//  setHooksFactory(...)
//  _setHooksFactory(...)
//  setSlotReclamationEnabled(...)
//  setBorrowerAllowance(...)
//
//  POLICY CATALOG
//  deployRoleProvider(...)
//  setProviderAttachmentEnabled(...)
//  isRoleProvider(...)
//  getRoleProvidersCount()
//  getRoleProviders()
//  getRoleProviders(...)
//
//  ENTITLEMENTS
//  createRoleProvider(...)
//  authorizeHooks(...)
//  authorizeHooks(...)
//  _authorizeHooks(...)
//  _authorizeNewHooks(...)
//  _expandHooksAuthorization(...)
//  _reclaimInlineMarkets(...)
//  reduceUnusedSlots(...)
//  migrateHooksBorrower(...)
//  reclaimClosedMarket(...)
//  reclaimClosedMarkets(...)
//  _reclaimClosedMarket(...)
//  _verifyAndMarkClosedMarket(...)
//  isHooksAuthorized(...)
//  getHooksOverage(...)
//
//  QUERIES
//  isApprovedHooksFactory(...)
//  getApprovedHooksFactories()
//  getHooksAuthorization(...)
//  getBorrowerAuthorizedHooksCount(...)
//  getBorrowerAuthorizedHooks(...)
//  _paginate(...)
// ═════

import { EnumerableSet } from 'openzeppelin/contracts/utils/structs/EnumerableSet.sol';
import { ReentrancyGuard } from '../ReentrancyGuard.sol';
import { SafeCastLib } from '../libraries/SafeCastLib.sol';
import { BankPolicy, IKYCRegistry } from './IKYCRegistry.sol';
import {
  ClosedMarketClaim,
  HooksAuthorization,
  IKYCRoleProviderFactory,
  KYCRoleProviderAttachInputs
} from './IKYCRoleProviderFactory.sol';
import { KYCRoleProvider } from './KYCRoleProvider.sol';
import { ManagedRoleProvider } from './ManagedRoleProvider.sol';

// ┌─ IKYCHooksFactory ─────────────────────────────────────────────────────────
/// @dev minimal `HooksFactory` read surface shared by v2.0/v2.1 and v2.5 factories.
interface IKYCHooksFactory {
  // ┌─ isHooksInstance ─────
  function isHooksInstance(address hooksInstance) external view returns (bool);

  // ┌─ getMarketsForHooksInstanceCount ─────
  function getMarketsForHooksInstanceCount(address hooksInstance) external view returns (uint256);

  // ┌─ getMarketsForHooksInstance ─────
  function getMarketsForHooksInstance(
    address hooksInstance,
    uint256 start,
    uint256 end
  )
    external
    view
    returns (address[] memory);
}

// ┌─ IKYCHooksInstance ────────────────────────────────────────────────────────
/// @dev v2.0/v2.1 hooks expose their borrower here; v2.5 hooks alias `borrower()` to `administrator`.
interface IKYCHooksInstance {
  // ┌─ borrower ─────
  function borrower() external view returns (address);
}

// ┌─ IKYCMarket ───────────────────────────────────────────────────────────────
/// @dev minimal reclamation surface shared by v2.0/v2.1 and v2.5 markets.
interface IKYCMarket {
  // ┌─ updateState ─────
  function updateState() external;

  // ┌─ isClosed ─────
  function isClosed() external view returns (bool);

  // ┌─ scaledTotalSupply ─────
  function scaledTotalSupply() external view returns (uint256);
}

// ┌─ KYCRoleProviderFactory ───────────────────────────────────────────────────
/// @notice deploy Wildcat KYC policies and track each borrower's market slots.
///
/// @dev attaching another policy to the same hooks uses no extra slot. cutting `borrowerAllowance`
///      only caps new slots; hooks with an unreclaimed slot can still get credentials.
contract KYCRoleProviderFactory is IKYCRoleProviderFactory, ManagedRoleProvider, ReentrancyGuard {
  using EnumerableSet for EnumerableSet.AddressSet;
  using SafeCastLib for uint256;

  IKYCRegistry public immutable override registry;

  bool public override slotReclamationEnabled;

  EnumerableSet.AddressSet internal _approvedHooksFactories;
  EnumerableSet.AddressSet internal _roleProviders;

  mapping(bytes32 policyHash => address provider) public override policyProvider;
  mapping(address provider => bool enabled) public override isProviderAttachmentEnabled;

  mapping(address borrower => uint32 allowance) public override borrowerAllowance;
  mapping(address borrower => uint32 used) public override usedSlots;

  mapping(address hooksInstance => HooksAuthorization) internal _hooksAuthorizations;
  mapping(address borrower => EnumerableSet.AddressSet) internal _borrowerAuthorizedHooks;
  mapping(address market => bool reclaimed) public override closedMarketReclaimed;

  // ░░▒▒▓▓██ [ SETUP ] ────────────────────────────────────────────────────────

  // ┌─ constructor ─────
  /// @param administrator_        initial nonzero authority over policies, factories, and allowances.
  /// @param registry_             immutable `KYCRegistry` backing all policies deployed here.
  /// @param initialHooksFactories initial allowlisted `HooksFactory` addresses (v2.0/v2.1, v2.5, etc.).
  constructor(
    address administrator_,
    IKYCRegistry registry_,
    address[] memory initialHooksFactories
  )
    ManagedRoleProvider(administrator_)
  {
    if (address(registry_) == address(0)) revert InvalidRegistry();

    registry = registry_;
    slotReclamationEnabled = true;

    for (uint256 i; i < initialHooksFactories.length; ++i) {
      _setHooksFactory(initialHooksFactories[i], true);
    }
  }

  // ░░▒▒▓▓██ [ CONFIGURATION ] ────────────────────────────────────────────────

  // ┌─ setHooksFactory ─────
  /// @notice add or remove a `HooksFactory` from the allowlist for future allocations.
  ///
  /// @dev removing a factory never disables hooks already authorized on it.
  function setHooksFactory(address hooksFactory, bool allowed) external override onlyAdministrator {
    _setHooksFactory(hooksFactory, allowed);
  }

  // ┌─ _setHooksFactory ─────
  function _setHooksFactory(address hooksFactory, bool allowed) internal {
    if (hooksFactory == address(0)) revert InvalidHooksFactory();
    if (allowed) {
      _approvedHooksFactories.add(hooksFactory);
    } else {
      _approvedHooksFactories.remove(hooksFactory);
    }
    emit HooksFactoryUpdated(administrator, hooksFactory, allowed);
  }

  // ┌─ setSlotReclamationEnabled ─────
  /// @notice toggle whether closed markets can return slots to their borrower's allowance.
  function setSlotReclamationEnabled(bool enabled) external override onlyAdministrator {
    slotReclamationEnabled = enabled;
    emit SlotReclamationEnabledUpdated(administrator, enabled);
  }

  // ┌─ setBorrowerAllowance ─────
  /// @notice set how many market slots `borrower` can reserve across all KYC policies.
  ///
  /// @dev lowering below `usedSlots[borrower]` blocks new slots without touching live hooks.
  function setBorrowerAllowance(address borrower, uint32 allowance) external override onlyAdministrator {
    if (borrower == address(0)) revert InvalidBorrower();

    uint32 previousAllowance = borrowerAllowance[borrower];
    borrowerAllowance[borrower] = allowance;
    emit BorrowerAllowanceUpdated(administrator, borrower, previousAllowance, allowance);
  }

  // ░░▒▒▓▓██ [ POLICY CATALOG ] ───────────────────────────────────────────────

  // ┌─ deployRoleProvider ─────
  /// @notice deploy one canonical `KYCRoleProvider` for strictly ascending, disjoint bank policies.
  ///
  /// @dev the provider constructor rejects invalid masks or bank order with `InvalidPolicy()`.
  ///      a duplicate `BankPolicy[]` reverts with `PolicyAlreadyDeployed()`, even under a different name.
  function deployRoleProvider(
    string calldata name,
    BankPolicy[] calldata policies
  )
    external
    override
    onlyAdministrator
    returns (address provider)
  {
    bytes32 policyHash = keccak256(abi.encode(policies));
    if (policyProvider[policyHash] != address(0)) revert PolicyAlreadyDeployed();

    provider = address(new KYCRoleProvider{ salt: policyHash }(registry, this, name, policies));
    policyProvider[policyHash] = provider;
    _roleProviders.add(provider);
    isProviderAttachmentEnabled[provider] = true;

    emit RoleProviderDeployed(provider, policyHash, name, policies);
  }

  // ┌─ setProviderAttachmentEnabled ─────
  /// @notice enable or disable a deployed policy for new attachments via `createRoleProvider`.
  ///
  /// @dev disabling attachment gates `createRoleProvider`. authorized hooks can still use
  ///      an attached policy or call `hooks.addRoleProvider` directly.
  function setProviderAttachmentEnabled(address provider, bool enabled) external override onlyAdministrator {
    if (!_roleProviders.contains(provider)) revert UnknownRoleProvider();
    isProviderAttachmentEnabled[provider] = enabled;
    emit ProviderAttachmentEnabledUpdated(administrator, provider, enabled);
  }

  // ┌─ isRoleProvider ─────
  function isRoleProvider(address provider) external view override returns (bool) {
    return _roleProviders.contains(provider);
  }

  // ┌─ getRoleProvidersCount ─────
  function getRoleProvidersCount() external view override returns (uint256) {
    return _roleProviders.length();
  }

  // ┌─ getRoleProviders ─────
  function getRoleProviders() external view override returns (address[] memory) {
    return _roleProviders.values();
  }

  // ┌─ getRoleProviders ─────
  function getRoleProviders(uint256 start, uint256 end) external view override returns (address[] memory providers) {
    return _paginate(_roleProviders, start, end);
  }

  // ░░▒▒▓▓██ [ ENTITLEMENTS ] ─────────────────────────────────────────────────

  // ┌─ createRoleProvider ─────
  /// @notice authorize `msg.sender` and return an existing canonical policy for `BaseAccessControls`
  ///         to attach in one transaction.
  ///
  /// @dev deploys nothing; trusts the calling hooks instance to have already gated its borrower or admin.
  function createRoleProvider(bytes calldata data) external override nonReentrant returns (address provider) {
    KYCRoleProviderAttachInputs memory inputs = abi.decode(data, (KYCRoleProviderAttachInputs));
    if (!_roleProviders.contains(inputs.provider)) revert UnknownRoleProvider();
    if (!isProviderAttachmentEnabled[inputs.provider]) revert ProviderAttachmentDisabled();

    _authorizeHooks(
      inputs.hooksFactory, msg.sender, inputs.targetApprovedMarketCount, inputs.closedMarketsToReclaim, true
    );
    return inputs.provider;
  }

  // ┌─ authorizeHooks ─────
  /// @notice authorize `hooksInstance` or raise its approved market count without reclaiming slots.
  function authorizeHooks(
    address hooksFactory,
    address hooksInstance,
    uint32 targetApprovedMarketCount
  )
    external
    override
    nonReentrant
  {
    _authorizeHooks(hooksFactory, hooksInstance, targetApprovedMarketCount, new ClosedMarketClaim[](0), false);
  }

  // ┌─ authorizeHooks ─────
  /// @notice reclaim optional closed markets, then authorize `hooksInstance` or raise its ceiling.
  ///
  /// @dev skips claims already reclaimed. closures on these hooks offset the slot charge.
  ///      first authorization checks borrower allowance even at zero net slots; an expansion
  ///      only checks allowance when net slots increase after those closures.
  function authorizeHooks(
    address hooksFactory,
    address hooksInstance,
    uint32 targetApprovedMarketCount,
    ClosedMarketClaim[] calldata closedMarketsToReclaim
  )
    external
    override
    nonReentrant
  {
    _authorizeHooks(hooksFactory, hooksInstance, targetApprovedMarketCount, closedMarketsToReclaim, false);
  }

  // ┌─ _authorizeHooks ─────
  function _authorizeHooks(
    address hooksFactory,
    address hooksInstance,
    uint32 targetApprovedMarketCount,
    ClosedMarketClaim[] memory closedMarketsToReclaim,
    bool viaHooksCallback
  )
    internal
  {
    if (targetApprovedMarketCount == 0) revert TargetCannotBeZero();

    HooksAuthorization memory auth = _hooksAuthorizations[hooksInstance];
    if (auth.approvedMarketCount == 0) {
      _authorizeNewHooks(
        hooksFactory, hooksInstance, targetApprovedMarketCount, closedMarketsToReclaim, viaHooksCallback
      );
    } else {
      _expandHooksAuthorization(
        auth, hooksFactory, hooksInstance, targetApprovedMarketCount, closedMarketsToReclaim, viaHooksCallback
      );
    }
  }

  // ┌─ _authorizeNewHooks ─────
  function _authorizeNewHooks(
    address hooksFactory,
    address hooksInstance,
    uint32 targetApprovedMarketCount,
    ClosedMarketClaim[] memory closedMarketsToReclaim,
    bool viaHooksCallback
  )
    internal
  {
    if (!_approvedHooksFactories.contains(hooksFactory)) revert InvalidHooksFactory();
    if (!IKYCHooksFactory(hooksFactory).isHooksInstance(hooksInstance)) revert InvalidHooksInstance();

    address borrower = IKYCHooksInstance(hooksInstance).borrower();
    if (borrower == address(0)) revert InvalidBorrower();
    if (!viaHooksCallback && msg.sender != borrower && msg.sender != administrator) {
      revert CallerNotHooksBorrowerOrAdmin();
    }

    uint256 currentMarkets = IKYCHooksFactory(hooksFactory).getMarketsForHooksInstanceCount(hooksInstance);
    if (targetApprovedMarketCount < currentMarkets) revert TargetBelowCurrentMarkets();

    // indexers need the hooks record before they can apply its reclaim events.
    emit HooksAuthorized(hooksFactory, hooksInstance, borrower, 0, targetApprovedMarketCount);

    // closures on these hooks offset their first charge; other hooks go through their own slot records.
    uint32 preClosedCount =
      _reclaimInlineMarkets(hooksFactory, hooksInstance, borrower, currentMarkets, closedMarketsToReclaim);

    uint32 netSlots = targetApprovedMarketCount - preClosedCount;
    uint256 newUsed = uint256(usedSlots[borrower]) + netSlots;
    if (newUsed > borrowerAllowance[borrower]) revert InsufficientAllowance();

    usedSlots[borrower] = newUsed.toUint32();
    _hooksAuthorizations[hooksInstance] = HooksAuthorization({
      hooksFactory: hooksFactory,
      borrower: borrower,
      approvedMarketCount: targetApprovedMarketCount,
      reclaimedMarketCount: preClosedCount
    });
    _borrowerAuthorizedHooks[borrower].add(hooksInstance);
  }

  // ┌─ _expandHooksAuthorization ─────
  function _expandHooksAuthorization(
    HooksAuthorization memory auth,
    address hooksFactory,
    address hooksInstance,
    uint32 targetApprovedMarketCount,
    ClosedMarketClaim[] memory closedMarketsToReclaim,
    bool viaHooksCallback
  )
    internal
  {
    if (auth.hooksFactory != hooksFactory) revert HooksFactoryMismatch();
    if (targetApprovedMarketCount < auth.approvedMarketCount) revert TargetBelowApprovedMarkets();

    uint256 deployedMarkets = IKYCHooksFactory(hooksFactory).getMarketsForHooksInstanceCount(hooksInstance);
    if (targetApprovedMarketCount < deployedMarkets) revert TargetBelowCurrentMarkets();

    address currentHooksBorrower = IKYCHooksInstance(hooksInstance).borrower();
    uint32 delta = targetApprovedMarketCount - auth.approvedMarketCount;
    if (delta == 0) {
      // ceiling isn't changing, so skip factory and allowance checks; still process any closed-market claims.
      if (
        !viaHooksCallback && msg.sender != currentHooksBorrower && msg.sender != auth.borrower
          && msg.sender != administrator
      ) {
        revert CallerNotHooksBorrowerOrAdmin();
      }
      for (uint256 i; i < closedMarketsToReclaim.length; ++i) {
        _reclaimClosedMarket(closedMarketsToReclaim[i].hooksInstance, closedMarketsToReclaim[i].marketIndex, false);
      }
      return;
    }

    if (!_approvedHooksFactories.contains(hooksFactory)) revert InvalidHooksFactory();

    // don't let a rotated hooks admin spend the previous borrower's allowance.
    if (currentHooksBorrower != auth.borrower) revert HooksBorrowerMismatch();
    if (!viaHooksCallback && msg.sender != auth.borrower && msg.sender != administrator) {
      revert CallerNotHooksBorrowerOrAdmin();
    }

    // indexers need the new ceiling before they can apply its reclaim events.
    emit HooksAuthorized(
      hooksFactory,
      hooksInstance,
      auth.borrower,
      auth.approvedMarketCount,
      targetApprovedMarketCount
    );

    // only closures on these hooks offset delta directly; other hooks refund through their own records.
    uint32 closedOnHooks =
      _reclaimInlineMarkets(hooksFactory, hooksInstance, auth.borrower, deployedMarkets, closedMarketsToReclaim);

    if (closedOnHooks >= delta) {
      // the borrower gains no active slots here, so an allowance cut can't block the reclaim.
      uint32 netRefund = closedOnHooks - delta;
      if (netRefund != 0) usedSlots[auth.borrower] -= netRefund;
    } else {
      uint32 netDelta = delta - closedOnHooks;
      uint256 expandedUsed = uint256(usedSlots[auth.borrower]) + netDelta;
      if (expandedUsed > borrowerAllowance[auth.borrower]) revert InsufficientAllowance();
      usedSlots[auth.borrower] = expandedUsed.toUint32();
    }

    _hooksAuthorizations[hooksInstance].approvedMarketCount = targetApprovedMarketCount;
    if (closedOnHooks != 0) _hooksAuthorizations[hooksInstance].reclaimedMarketCount += closedOnHooks;
  }

  // ┌─ _reclaimInlineMarkets ─────
  function _reclaimInlineMarkets(
    address hooksFactory,
    address hooksInstance,
    address borrower,
    uint256 currentMarkets,
    ClosedMarketClaim[] memory claims
  )
    internal
    returns (uint32 closedOnHooks)
  {
    for (uint256 i; i < claims.length; ++i) {
      ClosedMarketClaim memory claim = claims[i];
      if (claim.hooksInstance != hooksInstance) {
        _reclaimClosedMarket(claim.hooksInstance, claim.marketIndex, false);
        continue;
      }

      address market = _verifyAndMarkClosedMarket(
        hooksFactory,
        hooksInstance,
        claim.marketIndex,
        currentMarkets,
        false // inline claims skip markets someone already reclaimed.
      );
      if (market == address(0)) continue;

      ++closedOnHooks;
      emit ClosedMarketSlotReclaimed(hooksInstance, market, borrower, claim.marketIndex);
    }
  }

  // ┌─ reduceUnusedSlots ─────
  /// @notice refund pre-allocated slots above the hooks instance's deployed market count.
  ///
  /// @dev can't drop below `getMarketsForHooksInstanceCount`, so deployed and reclaimed markets stay
  ///      inside `approvedMarketCount`. reducing to zero clears the record on empty hooks.
  function reduceUnusedSlots(address hooksInstance, uint32 newApprovedMarketCount) external override nonReentrant {
    HooksAuthorization memory auth = _hooksAuthorizations[hooksInstance];
    if (auth.approvedMarketCount == 0) revert HooksNotAuthorized();
    if (msg.sender != auth.borrower && msg.sender != administrator) revert CallerNotHooksBorrowerOrAdmin();

    uint256 currentMarkets = IKYCHooksFactory(auth.hooksFactory).getMarketsForHooksInstanceCount(hooksInstance);
    if (newApprovedMarketCount >= auth.approvedMarketCount || newApprovedMarketCount < currentMarkets) {
      revert InvalidSlotReduction();
    }

    uint32 refund = auth.approvedMarketCount - newApprovedMarketCount;
    usedSlots[auth.borrower] -= refund;
    if (newApprovedMarketCount == 0) {
      delete _hooksAuthorizations[hooksInstance];
      _borrowerAuthorizedHooks[auth.borrower].remove(hooksInstance);
    } else {
      _hooksAuthorizations[hooksInstance].approvedMarketCount = newApprovedMarketCount;
    }

    emit UnusedSlotsReduced(hooksInstance, auth.borrower, auth.approvedMarketCount, newApprovedMarketCount);
  }

  // ┌─ migrateHooksBorrower ─────
  /// @notice rebind a hooks instance's pinned allowance owner to its current `borrower()` after rotation.
  ///
  /// @dev callable by the new `hooks.borrower()` or factory administrator. credits the old borrower
  ///      and charges the new one only for unreclaimed slots (`approvedMarketCount - reclaimedMarketCount`).
  function migrateHooksBorrower(address hooksInstance) external override nonReentrant {
    HooksAuthorization memory auth = _hooksAuthorizations[hooksInstance];
    if (auth.approvedMarketCount == 0) revert HooksNotAuthorized();

    address newBorrower = IKYCHooksInstance(hooksInstance).borrower();
    if (newBorrower == address(0)) revert InvalidBorrower();
    if (newBorrower == auth.borrower) revert BorrowerUnchanged();
    if (msg.sender != newBorrower && msg.sender != administrator) revert CallerNotHooksBorrowerOrAdmin();

    uint32 activeSlots = auth.approvedMarketCount - auth.reclaimedMarketCount;
    uint256 newBorrowerUsed = uint256(usedSlots[newBorrower]) + activeSlots;
    if (newBorrowerUsed > borrowerAllowance[newBorrower]) revert InsufficientAllowance();

    usedSlots[auth.borrower] -= activeSlots;
    usedSlots[newBorrower] = newBorrowerUsed.toUint32();
    _borrowerAuthorizedHooks[auth.borrower].remove(hooksInstance);
    _borrowerAuthorizedHooks[newBorrower].add(hooksInstance);
    _hooksAuthorizations[hooksInstance].borrower = newBorrower;

    emit HooksBorrowerMigrated(msg.sender, hooksInstance, auth.borrower, newBorrower, activeSlots);
  }

  // ┌─ reclaimClosedMarket ─────
  /// @notice reclaim the slot for a permanently closed market with no outstanding market-token supply.
  ///
  /// @dev refunds `usedSlots` when deployed markets are within `approvedMarketCount`. if the hooks
  ///      are over their ceiling, raises `approvedMarketCount` by one to cover the next market and
  ///      leaves `usedSlots` unchanged.
  function reclaimClosedMarket(address hooksInstance, uint256 marketIndex) external override nonReentrant {
    _reclaimClosedMarket(hooksInstance, marketIndex, true);
  }

  // ┌─ reclaimClosedMarkets ─────
  /// @notice reclaim a batch of closed markets; any invalid claim reverts the whole call.
  function reclaimClosedMarkets(ClosedMarketClaim[] calldata claims) external override nonReentrant {
    for (uint256 i; i < claims.length; ++i) {
      _reclaimClosedMarket(claims[i].hooksInstance, claims[i].marketIndex, true);
    }
  }

  // ┌─ _reclaimClosedMarket ─────
  function _reclaimClosedMarket(address hooksInstance, uint256 marketIndex, bool revertIfAlreadyReclaimed) internal {
    if (!slotReclamationEnabled) revert SlotReclamationDisabled();

    HooksAuthorization memory auth = _hooksAuthorizations[hooksInstance];
    if (auth.approvedMarketCount == 0) revert HooksNotAuthorized();

    // a market outside the paid ceiling has no slot to reclaim.
    if (marketIndex >= auth.approvedMarketCount) revert MarketIndexOutOfBounds();

    uint256 currentMarkets = IKYCHooksFactory(auth.hooksFactory).getMarketsForHooksInstanceCount(hooksInstance);
    address market = _verifyAndMarkClosedMarket(
      auth.hooksFactory, hooksInstance, marketIndex, currentMarkets, revertIfAlreadyReclaimed
    );
    if (market == address(0)) return;

    ++_hooksAuthorizations[hooksInstance].reclaimedMarketCount;
    if (currentMarkets > auth.approvedMarketCount) {
      // the next uncovered market absorbs this slot, so `usedSlots` stays unchanged.
      uint32 nextApproved = auth.approvedMarketCount + 1;
      _hooksAuthorizations[hooksInstance].approvedMarketCount = nextApproved;
      emit HooksAuthorized(auth.hooksFactory, hooksInstance, auth.borrower, auth.approvedMarketCount, nextApproved);
    } else {
      usedSlots[auth.borrower] -= 1;
    }
    emit ClosedMarketSlotReclaimed(hooksInstance, market, auth.borrower, marketIndex);
  }

  // ┌─ _verifyAndMarkClosedMarket ─────
  function _verifyAndMarkClosedMarket(
    address hooksFactory,
    address hooksInstance,
    uint256 marketIndex,
    uint256 currentMarkets,
    bool revertIfAlreadyReclaimed
  )
    internal
    returns (address market)
  {
    if (!slotReclamationEnabled) revert SlotReclamationDisabled();
    if (marketIndex >= currentMarkets) revert MarketIndexOutOfBounds();

    address[] memory markets =
      IKYCHooksFactory(hooksFactory).getMarketsForHooksInstance(hooksInstance, marketIndex, marketIndex + 1);
    if (markets.length == 0) revert MarketIndexOutOfBounds();

    market = markets[0];
    if (closedMarketReclaimed[market]) {
      if (revertIfAlreadyReclaimed) revert MarketAlreadyReclaimed();
      return address(0);
    }

    // mark before calling the market so a callback can't reclaim twice; an open market reverts the mark.
    closedMarketReclaimed[market] = true;

    // v2.5 can project a scheduled closure before it's stored; commit it before crediting the slot.
    IKYCMarket(market).updateState();
    if (!IKYCMarket(market).isClosed()) revert MarketNotClosed();
    if (IKYCMarket(market).scaledTotalSupply() != 0) revert MarketHasOutstandingSupply();
  }

  // ┌─ isHooksAuthorized ─────
  /// @notice return whether `hooksInstance` holds an unreclaimed slot for issuing KYC credentials.
  ///
  /// @dev extra markets and allowance cuts leave existing slots in place. reclaiming the last slot ends issuance.
  function isHooksAuthorized(address hooksInstance) external view override returns (bool) {
    HooksAuthorization storage auth = _hooksAuthorizations[hooksInstance];
    return auth.approvedMarketCount > auth.reclaimedMarketCount;
  }

  // ┌─ getHooksOverage ─────
  /// @notice return how many deployed markets on `hooksInstance` exceed its approved market count.
  ///
  /// @dev returns zero if the hooks have no slot record or deployed markets don't exceed the ceiling.
  function getHooksOverage(address hooksInstance) external view override returns (uint256) {
    HooksAuthorization memory auth = _hooksAuthorizations[hooksInstance];
    if (auth.approvedMarketCount == 0) return 0;
    uint256 deployedMarkets = IKYCHooksFactory(auth.hooksFactory).getMarketsForHooksInstanceCount(hooksInstance);
    return deployedMarkets > auth.approvedMarketCount ? deployedMarkets - auth.approvedMarketCount : 0;
  }

  // ░░▒▒▓▓██ [ QUERIES ] ──────────────────────────────────────────────────────

  // ┌─ isApprovedHooksFactory ─────
  function isApprovedHooksFactory(address hooksFactory) external view override returns (bool) {
    return _approvedHooksFactories.contains(hooksFactory);
  }

  // ┌─ getApprovedHooksFactories ─────
  function getApprovedHooksFactories() external view override returns (address[] memory) {
    return _approvedHooksFactories.values();
  }

  // ┌─ getHooksAuthorization ─────
  function getHooksAuthorization(address hooksInstance) external view override returns (HooksAuthorization memory) {
    return _hooksAuthorizations[hooksInstance];
  }

  // ┌─ getBorrowerAuthorizedHooksCount ─────
  function getBorrowerAuthorizedHooksCount(address borrower) external view override returns (uint256) {
    return _borrowerAuthorizedHooks[borrower].length();
  }

  // ┌─ getBorrowerAuthorizedHooks ─────
  function getBorrowerAuthorizedHooks(
    address borrower,
    uint256 start,
    uint256 end
  )
    external
    view
    override
    returns (address[] memory hooksInstances)
  {
    return _paginate(_borrowerAuthorizedHooks[borrower], start, end);
  }

  // ┌─ _paginate ─────
  function _paginate(
    EnumerableSet.AddressSet storage set,
    uint256 start,
    uint256 end
  )
    internal
    view
    returns (address[] memory items)
  {
    if (start > end) revert InvalidPaginationRange();
    uint256 total = set.length();
    if (end > total) end = total;
    if (start >= end) return new address[](0);

    items = new address[](end - start);
    for (uint256 i; i < items.length; ++i) {
      items[i] = set.at(start + i);
    }
  }
}
