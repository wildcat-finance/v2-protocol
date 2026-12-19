// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.25;

// ═════════════════════════════════════════════════════════════════════════════
//  |\ /|   WILDCAT v2.5 // ProductionMatrixFixture
//  \ ^ /   Production deployment matrices and lifecycle assertions.
//    V
//
//  PRODUCTION STACK
//  _deployProductionStack()
//  _deployProductionStack(...)
//  _deployProductionDependencies()
//  _deployStandardFactory(...)
//  _deployRevolvingFactory(...)
//  _deployAndRegisterTemplates(...)
//  _storeInitCode(...)
//
//  MATRIX MARKETS
//  _deployMatrixCell(...)
//  _deployMatrixCell(...)
//  _deployMatrixCell(...)
//  _defaultMatrixOptions(...)
//  _factoryFor(...)
//  _marketInputs(...)
//  _hooksData(...)
//  _marketSalt(...)
//  _templateVersion(...)
//
//  LENDER OPERATIONS
//  _authorize(...)
//  _deposit(...)
//  _fundAndApprove(...)
//  _warpToWithdrawalAccess(...)
//
//  BORROWER OPERATIONS
//  _approveBorrower(...)
//  _borrow(...)
//  _repay(...)
//  _close(...)
//
//  ACCRUAL ASSERTIONS
//  _accrueAndCheck(...)
//  _expectedScaleFactorAt(...)
//  _referenceIndex(...)
//  _expectedPenaltyTime(...)
// ═════

import { HooksFactory } from 'src/HooksFactory.sol';
import { HooksFactoryRevolving } from 'src/HooksFactoryRevolving.sol';
import { IHooksFactory } from 'src/IHooksFactory.sol';
import { WildcatArchController } from 'src/WildcatArchController.sol';
import { WildcatBorrowerIdentityRegistry } from 'src/WildcatBorrowerIdentityRegistry.sol';
import { WildcatSanctionsSentinel } from 'src/WildcatSanctionsSentinel.sol';
import { BaseAccessControls } from 'src/access/BaseAccessControls.sol';
import { FixedTermHooks } from 'src/access/FixedTermHooks.sol';
import { IHooks } from 'src/access/IHooks.sol';
import { OpenTermHooks } from 'src/access/OpenTermHooks.sol';
import { PeriodicTermHooks } from 'src/access/PeriodicTermHooks.sol';
import { IWildcatMarketRevolving } from 'src/interfaces/IWildcatMarketRevolving.sol';
import { DeployMarketInputs } from 'src/interfaces/WildcatStructsAndEnums.sol';
import { LibStoredInitCode } from 'src/libraries/LibStoredInitCode.sol';
import { LibSplitInitCode } from 'src/libraries/LibSplitInitCode.sol';
import { MarketState } from 'src/libraries/MarketState.sol';
import { MathUtils, RAY } from 'src/libraries/MathUtils.sol';
import { WildcatMarket } from 'src/market/WildcatMarket.sol';
import { HooksConfig } from 'src/types/HooksConfig.sol';
import { HooksDeploymentConfig } from 'src/types/HooksConfig.sol';
import { Wildcat4626WrapperFactory } from 'src/vault/Wildcat4626WrapperFactory.sol';
import { FixedPointMathLib } from 'solady/utils/FixedPointMathLib.sol';
import { MockERC20 } from 'solmate/test/utils/mocks/MockERC20.sol';
import { MockRoleProvider } from '../mocks/MockRoleProvider.sol';
import { SanctionsListMock } from '../mocks/SanctionsMocks.sol';
import { TestKernel } from './TestKernel.sol';

// ┌─ ProductionMatrixFixture ──────────────────────────────────────────────────
abstract contract ProductionMatrixFixture is TestKernel {
  using MathUtils for uint256;

  enum MatrixHooksKind {
    OpenTerm,
    FixedTerm,
    PeriodicTerm
  }

  enum MatrixMarketKind {
    Standard,
    Revolving
  }

  struct MatrixOptions {
    MatrixHooksKind hooksKind;
    MatrixMarketKind marketKind;
    uint128 maxTotalSupply;
    uint16 annualInterestUnits;
    uint16 reserveRatioBips;
    uint16 delinquencyFeeBips;
    uint32 delinquencyGracePeriod;
    uint32 withdrawalBatchDuration;
    uint128 minimumDeposit;
    bool transfersDisabled;
    uint16 commitmentFeeUnits;
    uint32 fixedTermDuration;
    uint32 firstWindowDelay;
    uint32 periodDuration;
    uint32 withdrawalWindowDuration;
    uint32 repaymentDate;
    uint32 repaymentPeriod;
  }

  struct ProductionStack {
    WildcatArchController archController;
    WildcatBorrowerIdentityRegistry registry;
    WildcatSanctionsSentinel sentinel;
    SanctionsListMock sanctionsList;
    Wildcat4626WrapperFactory wrapperFactory;
    HooksFactory standardFactory;
    HooksFactoryRevolving revolvingFactory;
    MockERC20 asset;
    MockRoleProvider roleProvider;
    address[3] hooksTemplates;
  }

  struct MatrixCell {
    MatrixOptions options;
    WildcatMarket market;
    BaseAccessControls hooks;
    address hooksTemplate;
    address operationalBorrower;
    address borrowerPrincipal;
    uint256 deployedAt;
  }

  address internal constant MatrixBorrower = address(0xB04405E4);
  address internal constant MatrixAlice = address(0xA11CE);
  address internal constant MatrixBob = address(0xB0B);
  address internal constant MatrixCaller = address(0xCA11E2);
  uint256 internal constant MatrixDust = 1e4;

  // ░░▒▒▓▓██ [ PRODUCTION STACK ] ─────────────────────────────────────────────

  // ┌─ _deployProductionStack ─────
  function _deployProductionStack() internal returns (ProductionStack memory stack) {
    return _deployProductionStack(
      [
        'src/access/OpenTermHooks.sol:OpenTermHooks',
        'src/access/FixedTermHooks.sol:FixedTermHooks',
        'src/access/PeriodicTermHooks.sol:PeriodicTermHooks'
      ]
    );
  }

  // ┌─ _deployProductionStack ─────
  function _deployProductionStack(string[3] memory hooksArtifacts) internal returns (ProductionStack memory stack) {
    stack = _deployProductionDependencies();
    stack.archController.registerBorrower(MatrixBorrower);
    stack.standardFactory = _deployStandardFactory(stack);
    stack.revolvingFactory = _deployRevolvingFactory(stack);
    _deployAndRegisterTemplates(stack, hooksArtifacts);
  }

  // keep dependency-deployment locals out of the factory/template setup; the full matrix hits
  // the Yul stack limit when all of these deployment encodings share one function.
  // ┌─ _deployProductionDependencies ─────
  function _deployProductionDependencies() private returns (ProductionStack memory stack) {
    stack.archController = WildcatArchController(_deployCode('src/WildcatArchController.sol:WildcatArchController'));
    stack.registry = WildcatBorrowerIdentityRegistry(
      _deployCode(
        'src/WildcatBorrowerIdentityRegistry.sol:WildcatBorrowerIdentityRegistry',
        abi.encode(address(stack.archController))
      )
    );
    stack.sanctionsList = SanctionsListMock(_deployCode('test/mocks/SanctionsMocks.sol:SanctionsListMock'));
    stack.sentinel = WildcatSanctionsSentinel(
      _deployCode(
        'src/WildcatSanctionsSentinel.sol:WildcatSanctionsSentinel',
        abi.encode(address(stack.archController), address(stack.sanctionsList))
      )
    );
    stack.wrapperFactory = Wildcat4626WrapperFactory(
      _deployCode(
        'src/vault/Wildcat4626WrapperFactory.sol:Wildcat4626WrapperFactory',
        abi.encode(address(stack.archController), address(0))
      )
    );
    stack.asset = MockERC20(
      _deployCode(
        'lib/solmate/src/test/utils/mocks/MockERC20.sol:MockERC20', abi.encode('Matrix Token', 'MTRX', uint8(18))
      )
    );
    stack.roleProvider = MockRoleProvider(_deployCode('test/mocks/MockRoleProvider.sol:MockRoleProvider'));
  }

  // ┌─ _deployStandardFactory ─────
  function _deployStandardFactory(ProductionStack memory stack) private returns (HooksFactory factory) {
    (address marketStorage, uint256 marketHash) = _storeInitCode('src/market/WildcatMarket.sol:WildcatMarket');
    factory = HooksFactory(
      _deployCode(
        'src/HooksFactory.sol:HooksFactory',
        abi.encode(
          address(stack.archController),
          address(stack.sentinel),
          address(stack.wrapperFactory),
          marketStorage,
          marketHash,
          address(stack.registry)
        )
      )
    );
    stack.archController.registerControllerFactory(address(factory));
    factory.registerWithArchController();
    factory.setNukeProtectionFactoryApproval(address(stack.wrapperFactory), true);
  }

  // ┌─ _deployRevolvingFactory ─────
  function _deployRevolvingFactory(ProductionStack memory stack) private returns (HooksFactoryRevolving factory) {
    (address marketStorage, uint256 marketHash) =
      _storeInitCode('src/market/WildcatMarketRevolving.sol:WildcatMarketRevolving');
    factory = HooksFactoryRevolving(
      _deployCode(
        'src/HooksFactoryRevolving.sol:HooksFactoryRevolving',
        abi.encode(
          address(stack.archController),
          address(stack.sentinel),
          address(stack.wrapperFactory),
          marketStorage,
          marketHash,
          address(stack.registry)
        )
      )
    );
    stack.archController.registerControllerFactory(address(factory));
    factory.registerWithArchController();
    factory.setNukeProtectionFactoryApproval(address(stack.wrapperFactory), true);
  }

  // ┌─ _deployAndRegisterTemplates ─────
  function _deployAndRegisterTemplates(ProductionStack memory stack, string[3] memory hooksArtifacts) private {
    for (uint256 i; i < stack.hooksTemplates.length; i++) {
      uint256 initCodeHash;
      (stack.hooksTemplates[i], initCodeHash) = _storeInitCode(hooksArtifacts[i]);
      string memory name = i == uint256(MatrixHooksKind.OpenTerm)
        ? 'Open Term'
        : i == uint256(MatrixHooksKind.FixedTerm) ? 'Fixed Term' : 'Periodic Term';
      stack.standardFactory
        .addHooksTemplate(stack.hooksTemplates[i], name, address(0), address(0), 0, 0, bytes32(initCodeHash));
      stack.revolvingFactory
        .addHooksTemplate(stack.hooksTemplates[i], name, address(0), address(0), 0, 0, bytes32(initCodeHash));
    }
  }

  // ┌─ _storeInitCode ─────
  function _storeInitCode(string memory artifact)
    internal
    virtual
    returns (address storageContract, uint256 initCodeHash)
  {
    bytes memory initCode = vm.getCode(artifact);
    // match deployment tooling: keep fitting artifacts raw, split oversized initcode.
    if (initCode.length <= 24_575) {
      storageContract = LibStoredInitCode.deployInitCode(initCode);
    } else {
      (storageContract,) = LibSplitInitCode.deployInitCode(initCode);
    }
    initCodeHash = uint256(keccak256(initCode));
  }

  // ░░▒▒▓▓██ [ MATRIX MARKETS ] ───────────────────────────────────────────────

  // ┌─ _deployMatrixCell ─────
  function _deployMatrixCell(
    ProductionStack memory stack,
    MatrixOptions memory options,
    address operationalBorrower,
    address borrowerPrincipal,
    uint96 nonce
  )
    internal
    returns (MatrixCell memory cell)
  {
    IHooksFactory factory = _factoryFor(stack, options.marketKind);
    vm.prank(operationalBorrower);
    address hooks = factory.deployHooksInstance(stack.hooksTemplates[uint256(options.hooksKind)], '');

    HooksDeploymentConfig deploymentConfig = IHooks(hooks).config();
    HooksConfig requestedHooks =
      deploymentConfig.optionalFlags().setHooksAddress(hooks).mergeAllFlags(deploymentConfig.requiredFlags());
    cell = _deployMatrixCell(stack, options, operationalBorrower, borrowerPrincipal, nonce, requestedHooks);

    vm.prank(borrowerPrincipal);
    cell.hooks.addRoleProvider(address(stack.roleProvider), type(uint32).max);
  }

  // ┌─ _deployMatrixCell ─────
  /// @dev use an existing instance and the caller's exact flags, including omitted callbacks.
  function _deployMatrixCell(
    ProductionStack memory stack,
    MatrixOptions memory options,
    address operationalBorrower,
    address borrowerPrincipal,
    uint96 nonce,
    HooksConfig requestedHooks
  )
    internal
    returns (MatrixCell memory cell)
  {
    return _deployMatrixCell(
      stack,
      options,
      operationalBorrower,
      borrowerPrincipal,
      nonce,
      requestedHooks,
      _hooksData(options, vm.getBlockTimestamp())
    );
  }

  // ┌─ _deployMatrixCell ─────
  /// @dev explicit creation data lets lifecycle tests select term permissions independently.
  function _deployMatrixCell(
    ProductionStack memory stack,
    MatrixOptions memory options,
    address operationalBorrower,
    address borrowerPrincipal,
    uint96 nonce,
    HooksConfig requestedHooks,
    bytes memory hooksData
  )
    internal
    returns (MatrixCell memory cell)
  {
    cell.options = options;
    cell.operationalBorrower = operationalBorrower;
    cell.borrowerPrincipal = borrowerPrincipal;
    cell.deployedAt = vm.getBlockTimestamp();
    cell.hooksTemplate = stack.hooksTemplates[uint256(options.hooksKind)];
    cell.hooks = BaseAccessControls(requestedHooks.hooksAddress());
    DeployMarketInputs memory inputs = _marketInputs(stack, options, requestedHooks);
    bytes32 salt = _marketSalt(operationalBorrower, nonce);

    vm.prank(operationalBorrower);
    if (options.marketKind == MatrixMarketKind.Standard) {
      cell.market = WildcatMarket(stack.standardFactory.deployMarket(inputs, hooksData, salt, address(0), 0));
    } else {
      cell.market = WildcatMarket(
        stack.revolvingFactory
          .deployMarket(inputs, hooksData, abi.encode(uint8(2), options.commitmentFeeUnits), salt, address(0), 0)
      );
    }
  }

  // ┌─ _defaultMatrixOptions ─────
  function _defaultMatrixOptions(
    MatrixHooksKind hooksKind,
    MatrixMarketKind marketKind
  )
    internal
    pure
    returns (MatrixOptions memory options)
  {
    options.hooksKind = hooksKind;
    options.marketKind = marketKind;
    options.maxTotalSupply = 1_000_000e18;
    options.annualInterestUnits = 5_000;
    options.reserveRatioBips = 2_000;
    options.delinquencyFeeBips = 1_000;
    options.delinquencyGracePeriod = 1 days;
    options.withdrawalBatchDuration = 1 days;
    options.commitmentFeeUnits = 1_000;
    options.fixedTermDuration = 60 days;
    options.firstWindowDelay = 30 days;
    options.periodDuration = 30 days;
    options.withdrawalWindowDuration = 7 days;
  }

  // ┌─ _factoryFor ─────
  function _factoryFor(
    ProductionStack memory stack,
    MatrixMarketKind kind
  )
    internal
    pure
    returns (IHooksFactory factory)
  {
    factory = IHooksFactory(
      kind == MatrixMarketKind.Standard ? address(stack.standardFactory) : address(stack.revolvingFactory)
    );
  }

  // ┌─ _marketInputs ─────
  function _marketInputs(
    ProductionStack memory stack,
    MatrixOptions memory options,
    HooksConfig hooks
  )
    internal
    pure
    returns (DeployMarketInputs memory inputs)
  {
    inputs.asset = address(stack.asset);
    inputs.namePrefix = 'Wildcat ';
    inputs.symbolPrefix = 'wc';
    inputs.maxTotalSupply = options.maxTotalSupply;
    inputs.annualInterestUnits = options.annualInterestUnits;
    inputs.delinquencyFeeBips = options.delinquencyFeeBips;
    inputs.withdrawalBatchDuration = options.withdrawalBatchDuration;
    inputs.reserveRatioBips = options.reserveRatioBips;
    inputs.delinquencyGracePeriod = options.delinquencyGracePeriod;
    inputs.hooks = hooks;
    inputs.repaymentDate = options.repaymentDate;
    inputs.repaymentPeriod = options.repaymentPeriod;
  }

  // ┌─ _hooksData ─────
  function _hooksData(MatrixOptions memory options, uint256 deployedAt) internal pure returns (bytes memory) {
    if (options.hooksKind == MatrixHooksKind.OpenTerm) {
      return abi.encode(options.minimumDeposit, options.transfersDisabled);
    }
    if (options.hooksKind == MatrixHooksKind.FixedTerm) {
      return abi.encode(
        uint32(deployedAt + options.fixedTermDuration), options.minimumDeposit, options.transfersDisabled, true, true
      );
    }
    return abi.encode(
      uint32(deployedAt + options.firstWindowDelay),
      options.periodDuration,
      options.withdrawalWindowDuration,
      options.minimumDeposit,
      options.transfersDisabled
    );
  }

  // ┌─ _marketSalt ─────
  function _marketSalt(address deployer, uint96 nonce) internal pure returns (bytes32) {
    return bytes32((uint256(uint160(deployer)) << 96) | uint256(nonce));
  }

  // ┌─ _templateVersion ─────
  function _templateVersion(MatrixHooksKind kind) internal pure returns (string memory) {
    if (kind == MatrixHooksKind.OpenTerm) return 'OpenTermHooks';
    if (kind == MatrixHooksKind.FixedTerm) return 'FixedTermHooks';
    return 'PeriodicTermHooks';
  }

  // ░░▒▒▓▓██ [ LENDER OPERATIONS ] ────────────────────────────────────────────

  // ┌─ _authorize ─────
  function _authorize(ProductionStack memory stack, MatrixCell memory cell, address account) internal {
    vm.prank(address(stack.roleProvider));
    cell.hooks.grantRole(account, uint32(vm.getBlockTimestamp()));
  }

  // ┌─ _deposit ─────
  function _deposit(ProductionStack memory stack, MatrixCell memory cell, address account, uint256 amount) internal {
    _fundAndApprove(stack, cell, account, amount);
    vm.prank(account);
    cell.market.depositUpTo(amount);
  }

  // ┌─ _fundAndApprove ─────
  function _fundAndApprove(
    ProductionStack memory stack,
    MatrixCell memory cell,
    address account,
    uint256 amount
  )
    internal
  {
    stack.asset.mint(account, amount);
    vm.prank(account);
    stack.asset.approve(address(cell.market), type(uint256).max);
  }

  // ┌─ _warpToWithdrawalAccess ─────
  function _warpToWithdrawalAccess(MatrixCell memory cell) internal {
    if (cell.options.hooksKind == MatrixHooksKind.FixedTerm) {
      uint256 termEnd = cell.deployedAt + cell.options.fixedTermDuration;
      if (vm.getBlockTimestamp() < termEnd) vm.warp(termEnd);
    } else if (cell.options.hooksKind == MatrixHooksKind.PeriodicTerm) {
      PeriodicTermHooks hooks = PeriodicTermHooks(address(cell.hooks));
      if (hooks.isWithdrawalWindowOpen(address(cell.market))) return;
      uint256 windowStart = cell.deployedAt + cell.options.firstWindowDelay;
      if (vm.getBlockTimestamp() >= windowStart) {
        uint256 periodsElapsed = (vm.getBlockTimestamp() - windowStart) / cell.options.periodDuration;
        windowStart += (periodsElapsed + 1) * cell.options.periodDuration;
      }
      vm.warp(windowStart);
    }
  }

  // ░░▒▒▓▓██ [ BORROWER OPERATIONS ] ──────────────────────────────────────────

  // ┌─ _approveBorrower ─────
  function _approveBorrower(ProductionStack memory stack, MatrixCell memory cell, uint256 amount) internal {
    stack.asset.mint(cell.operationalBorrower, amount);
    vm.prank(cell.operationalBorrower);
    stack.asset.approve(address(cell.market), type(uint256).max);
  }

  // ┌─ _borrow ─────
  function _borrow(MatrixCell memory cell, uint256 amount) internal {
    vm.prank(cell.operationalBorrower);
    cell.market.borrow(amount);
  }

  // ┌─ _repay ─────
  function _repay(MatrixCell memory cell, uint256 amount) internal {
    vm.prank(cell.operationalBorrower);
    cell.market.repay(amount);
  }

  // ┌─ _close ─────
  function _close(MatrixCell memory cell) internal {
    vm.prank(cell.operationalBorrower);
    cell.market.closeMarket();
  }

  // ░░▒▒▓▓██ [ ACCRUAL ASSERTIONS ] ───────────────────────────────────────────

  // ┌─ _accrueAndCheck ─────
  function _accrueAndCheck(MatrixCell memory cell, uint256 elapsed) internal {
    uint256 target = vm.getBlockTimestamp() + elapsed;
    uint256 expected = _expectedScaleFactorAt(cell, target);
    vm.warp(target);
    cell.market.updateState();
    vm.assertApproxEqAbs(cell.market.scaleFactor(), expected, expected / 1e11, 'matrix scale factor');
  }

  // ┌─ _expectedScaleFactorAt ─────
  function _expectedScaleFactorAt(
    MatrixCell memory cell,
    uint256 timestamp
  )
    internal
    view
    returns (uint256 expectedScaleFactor)
  {
    MarketState memory state = cell.market.previousState();
    require(
      state.pendingWithdrawalExpiry == 0 || state.pendingWithdrawalExpiry >= timestamp, 'oracle crosses batch expiry'
    );
    uint256 elapsed = timestamp - state.lastInterestAccruedTimestamp;
    uint256 base = state.annualInterestUnits;
    uint256 fixedDraw;
    if (cell.options.marketKind == MatrixMarketKind.Revolving) {
      base = cell.options.commitmentFeeUnits;
      if (state.scaledTotalSupply == 0 || state.isClosed) return state.scaleFactor;
      uint256 drawn = IWildcatMarketRevolving(address(cell.market)).drawnAmount();
      fixedDraw = MathUtils.mulDiv(
        uint256(state.annualInterestUnits).rateUnitsToRay(),
        MathUtils.min(drawn, state.totalSupply()),
        state.scaledTotalSupply
      );
    }
    uint256 penaltyTime = _expectedPenaltyTime(cell.options, state, elapsed);
    uint256 withPenalty = base + uint256(cell.options.delinquencyFeeBips) * 5;
    if (state.isDelinquent) {
      expectedScaleFactor = _referenceIndex(state.scaleFactor, base, fixedDraw, elapsed - penaltyTime);
      return _referenceIndex(expectedScaleFactor, withPenalty, fixedDraw, penaltyTime);
    }
    expectedScaleFactor = _referenceIndex(state.scaleFactor, withPenalty, fixedDraw, penaltyTime);
    return _referenceIndex(expectedScaleFactor, base, fixedDraw, elapsed - penaltyTime);
  }

  // ┌─ _referenceIndex ─────
  /// @dev independent exponential solution of I' = rate * I + fixedDraw. used for
  ///      fixture intervals with known penalty duration and no change to principal.
  function _referenceIndex(
    uint256 index,
    uint256 rateUnits,
    uint256 fixedDraw,
    uint256 elapsed
  )
    internal
    pure
    returns (uint256)
  {
    if (rateUnits == 0) return index + fixedDraw * elapsed / 365 days;
    uint256 x = rateUnits * 2e13 * elapsed / 365 days;
    uint256 growth = uint256(FixedPointMathLib.expWad(int256(x))) - 1e18;
    return index + MathUtils.mulDiv(index + fixedDraw * 50_000 / rateUnits, growth, 1e18);
  }

  // ┌─ _expectedPenaltyTime ─────
  function _expectedPenaltyTime(
    MatrixOptions memory options,
    MarketState memory state,
    uint256 elapsed
  )
    private
    pure
    returns (uint256)
  {
    if (state.isDelinquent) {
      return elapsed.satSub(uint256(options.delinquencyGracePeriod).satSub(uint256(state.timeDelinquent)));
    }
    return MathUtils.min(uint256(state.timeDelinquent).satSub(options.delinquencyGracePeriod), elapsed);
  }
}
