// SPDX-License-Identifier: UNLICENSED
// (c) SphereX 2023 Terms&Conditions

pragma solidity ^0.8.17;

import {
    AccessControlDefaultAdminRules
} from "openzeppelin/contracts/access/AccessControlDefaultAdminRules.sol";
import {ISphereXEngine} from "./ISphereXEngine.sol";

/// @dev Chainalysis-style sanctions list, as implemented by the RedStone sanctions registry.
interface ISanctionsOracle {
    function isSanctioned(address account) external view returns (bool);
}

/// @dev The subset of `WildcatSanctionsSentinel` read by the engine.
interface ISanctionsSentinelOverrides {
    function sanctionOverrides(address borrower, address account) external view returns (bool);
}

/// @dev The subset of `WildcatMarket` read by the engine. Both getters are immutables on
///      every deployed market version, so they can be read while the market holds its
///      reentrancy lock.
interface ISanctionsCheckedMarket {
    function borrower() external view returns (address);

    function sentinel() external view returns (address);
}

/**
 * @title SphereX Engine with sanctions screening
 * @notice Gathers information about an ongoing transaction and reverts if it seems malicious,
 *         or if it involves an account flagged by the configured sanctions oracle.
 *
 * @dev This is `SphereXEngine` with one addition: before the call-flow logic runs,
 *      `sphereXValidatePre` screens the accounts involved in the protected contract's call.
 *      Everything else is unchanged from `SphereXEngine.sol`.
 *
 *      Wildcat markets check sanctions through a sentinel whose oracle address can not be
 *      changed. This engine lets a second, replaceable oracle be enforced on those markets.
 *      It can only add restrictions: an account blocked by the market's own check stays
 *      blocked whatever this engine decides.
 *
 *      An account is blocked when the oracle flags it and neither of these overrides is set:
 *      - the engine's own override, set by `SANCTIONS_OVERRIDE_ROLE`
 *      - the override set by the market's borrower on the market's sentinel
 *
 *      For `borrow`, only the engine's override is honoured, because a borrower can set the
 *      sentinel override for their own address.
 */
contract SphereXEngineSanctions is ISphereXEngine, AccessControlDefaultAdminRules {
    struct FlowConfiguration {
        uint16 depth;
        // Represent bytes3(keccak256(abi.encode(block.number, tx.origin, block.difficulty, block.timestamp)))
        bytes3 txBoundaryHash;
        uint216 pattern;
    }

    bytes8 internal _engineRules; // By default the contract will be deployed with no guarding rules activated
    mapping(address => bool) internal _allowedSenders;
    mapping(uint216 => bool) internal _allowedPatterns;

    FlowConfiguration internal _flowConfig = FlowConfiguration(DEPTH_START, bytes3(uint24(1)), PATTERN_START);

    // We initialize the next variables to 1 and not 0 to save gas costs on future transactions
    uint216 internal constant PATTERN_START = 1;
    uint16 internal constant DEPTH_START = 1;
    bytes32 internal constant DEACTIVATED = bytes32(0);
    uint64 internal constant RULES_1_AND_2_TOGETHER = 3;

    // the index of the addAllowedSenderOnChain in the call flow
    int256 internal constant ADD_ALLOWED_SENDER_ONCHAIN_INDEX = int256(uint256(keccak256("factory.allowed.sender")));

    bytes32 public constant OPERATOR_ROLE = keccak256("OPERATOR_ROLE");
    bytes32 public constant SENDER_ADDER_ROLE = keccak256("SENDER_ADDER_ROLE");
    bytes32 public constant SANCTIONS_OVERRIDE_ROLE = keccak256("SANCTIONS_OVERRIDE_ROLE");

    // ============ Sanctions storage ============
    // Declared after the original engine's storage so that the slots of `_engineRules`,
    // `_allowedSenders`, `_allowedPatterns` and `_flowConfig` match the original engine.

    /// @dev Sanctions list queried for every screened account. Screening is off when zero.
    address internal _sanctionsOracle;

    /// @dev Accounts the engine treats as not sanctioned, whatever the oracle reports.
    mapping(address => bool) internal _sanctionsOverrides;

    // Selectors of the market functions whose accounts are screened.
    bytes4 internal constant DEPOSIT_SELECTOR = bytes4(keccak256("deposit(uint256)"));
    bytes4 internal constant DEPOSIT_UP_TO_SELECTOR = bytes4(keccak256("depositUpTo(uint256)"));
    bytes4 internal constant QUEUE_WITHDRAWAL_SELECTOR = bytes4(keccak256("queueWithdrawal(uint256)"));
    bytes4 internal constant QUEUE_FULL_WITHDRAWAL_SELECTOR = bytes4(keccak256("queueFullWithdrawal()"));
    bytes4 internal constant TRANSFER_SELECTOR = bytes4(keccak256("transfer(address,uint256)"));
    bytes4 internal constant TRANSFER_FROM_SELECTOR = bytes4(keccak256("transferFrom(address,address,uint256)"));
    bytes4 internal constant EXECUTE_WITHDRAWAL_SELECTOR = bytes4(keccak256("executeWithdrawal(address,uint32)"));
    bytes4 internal constant EXECUTE_WITHDRAWALS_SELECTOR =
        bytes4(keccak256("executeWithdrawals(address[],uint32[])"));
    bytes4 internal constant BORROW_SELECTOR = bytes4(keccak256("borrow(uint256)"));

    error SanctionedAccount(address account);
    error SanctionsOracleIsZeroAddress();

    event SanctionsOracleUpdated(address oldOracle, address newOracle);
    event SanctionsOverrideUpdated(address indexed account, bool overridden);

    /**
     * @param sanctionsOracle_ sanctions list to screen accounts against, must not be zero
     * @param sanctionsOverrider account granted SANCTIONS_OVERRIDE_ROLE, skipped if zero
     */
    constructor(address sanctionsOracle_, address sanctionsOverrider) AccessControlDefaultAdminRules(1 hours, msg.sender) {
        grantRole(OPERATOR_ROLE, msg.sender);
        if (sanctionsOracle_ == address(0)) {
            revert SanctionsOracleIsZeroAddress();
        }
        _sanctionsOracle = sanctionsOracle_;
        emit SanctionsOracleUpdated(address(0), sanctionsOracle_);
        if (sanctionsOverrider != address(0)) {
            _grantRole(SANCTIONS_OVERRIDE_ROLE, sanctionsOverrider);
        }
    }

    modifier onlyOperator() {
        require(hasRole(OPERATOR_ROLE, msg.sender), "SphereX error: operator required");
        _;
    }

    modifier onlySenderAdderRole() {
        require(hasRole(SENDER_ADDER_ROLE, msg.sender), "SphereX error: sender adder required");
        _;
    }

    event TxStartedAtIrregularDepth();
    event ConfigureRules(bytes8 oldRules, bytes8 newRules);
    event AddedAllowedSenders(address[] senders);
    event AddedAllowedSenderOnchain(address sender);
    event RemovedAllowedSenders(address[] senders);
    event AddedAllowedPatterns(uint216[] patterns);
    event RemovedAllowedPatterns(uint216[] patterns);

    modifier returnsIfNotActivated() {
        if (_engineRules == DEACTIVATED) {
            return;
        }

        _;
    }

    modifier onlyApprovedSenders() {
        require(_allowedSenders[msg.sender], "SphereX error: disallowed sender");
        _;
    }

    // ============ Management ============

    function supportsInterface(bytes4 interfaceId)
        public
        view
        virtual
        override(AccessControlDefaultAdminRules, ISphereXEngine)
        returns (bool)
    {
        return interfaceId == type(ISphereXEngine).interfaceId || super.supportsInterface(interfaceId);
    }

    /**
     * Activate the guardian rules
     * @param rules bytes8 representing the new rules to activate.
     */
    function configureRules(bytes8 rules) external onlyOperator {
        require(
            RULES_1_AND_2_TOGETHER & uint64(rules) != RULES_1_AND_2_TOGETHER, "SphereX error: illegal rules combination"
        );
        bytes8 oldRules = _engineRules;
        _engineRules = rules;
        emit ConfigureRules(oldRules, _engineRules);
    }

    /**
     * Deactivates the engine, the calls will return without being checked
     */
    function deactivateAllRules() external onlyOperator {
        bytes8 oldRules = _engineRules;
        _engineRules = bytes8(uint64(0));
        emit ConfigureRules(oldRules, 0);
    }

    /**
     * Adds addresses that will be served by this engine. An address that was never added will get a revert if it tries to call the engine.
     * @param senders list of address to add to the set of allowed addresses
     */
    function addAllowedSender(address[] calldata senders) external onlyOperator {
        for (uint256 i = 0; i < senders.length; ++i) {
            _allowedSenders[senders[i]] = true;
        }
        emit AddedAllowedSenders(senders);
    }

    /**
     * Adds address that will be served by this engine. An address that was never added will get a revert if it tries to call the engine.
     * @param sender address to add to the set of allowed addresses
     * @notice This function adds elements to the current pattern in order to guard itself from unwanted calls.
     * Lets say the client has a contract with SENDER_ADDER role and we approve only function indexed 1 to call addAllowedSenderOnChain.
     * We will allow the pattern [1, addAllowedSenderOnChain, -addAllowedSenderOnChain ,-1] and by doing so we guarantee no other function
     * will call addAllowedSenderOnChain.
     */
    function addAllowedSenderOnChain(address sender) external onlySenderAdderRole {
        _allowedSenders[sender] = true;
        emit AddedAllowedSenderOnchain(sender);
    }

    /**
     * Removes address so that they will not get served when calling the engine. Transaction from these addresses will get reverted.
     * @param senders list of address to stop service.
     */
    function removeAllowedSender(address[] calldata senders) external onlyOperator {
        for (uint256 i = 0; i < senders.length; ++i) {
            _allowedSenders[senders[i]] = false;
        }
        emit RemovedAllowedSenders(senders);
    }

    /**
     * Add allowed patterns - these are representation of allowed flows of transactions, and prefixes of these flows
     * @param patterns list of flows to allow as valid and non-malicious flows
     */
    function addAllowedPatterns(uint216[] calldata patterns) external onlyOperator {
        for (uint256 i = 0; i < patterns.length; ++i) {
            _allowedPatterns[patterns[i]] = true;
        }
        emit AddedAllowedPatterns(patterns);
    }

    /**
     * Remove allowed patterns - these are representation flows of transactions, and prefixes of these flows,
     * that are no longer considered valid and benign
     * @param patterns list of flows that no longer considered valid and non-malicious
     */
    function removeAllowedPatterns(uint216[] calldata patterns) external onlyOperator {
        for (uint256 i = 0; i < patterns.length; ++i) {
            _allowedPatterns[patterns[i]] = false;
        }
        emit RemovedAllowedPatterns(patterns);
    }

    function grantSenderAdderRole(address newSenderAdder) external onlyOperator {
        _grantRole(SENDER_ADDER_ROLE, newSenderAdder);
    }

    // ============ Sanctions management ============

    /**
     * Returns the sanctions list accounts are screened against. Zero when screening is off.
     */
    function sanctionsOracle() external view returns (address) {
        return _sanctionsOracle;
    }

    /**
     * Returns whether the engine treats `account` as not sanctioned whatever the oracle reports.
     */
    function sanctionsOverrides(address account) external view returns (bool) {
        return _sanctionsOverrides[account];
    }

    /**
     * Replaces the sanctions list accounts are screened against.
     * @param newOracle the new list. Setting the zero address turns screening off entirely.
     * @notice A call to the oracle that reverts makes every screened market function revert,
     * so this is also how the engine is recovered if the oracle stops working.
     */
    function setSanctionsOracle(address newOracle) external onlyOperator {
        address oldOracle = _sanctionsOracle;
        _sanctionsOracle = newOracle;
        emit SanctionsOracleUpdated(oldOracle, newOracle);
    }

    /**
     * Sets or clears the engine's override for an account wrongly flagged by the oracle.
     * @param account account to update
     * @param overridden true to treat the account as not sanctioned, false to defer to the oracle again
     */
    function setSanctionsOverride(address account, bool overridden) external onlyRole(SANCTIONS_OVERRIDE_ROLE) {
        _setSanctionsOverride(account, overridden);
    }

    /**
     * Sets or clears the engine's override for several accounts.
     */
    function setSanctionsOverrides(address[] calldata accounts, bool overridden)
        external
        onlyRole(SANCTIONS_OVERRIDE_ROLE)
    {
        for (uint256 i = 0; i < accounts.length; ++i) {
            _setSanctionsOverride(accounts[i], overridden);
        }
    }

    function _setSanctionsOverride(address account, bool overridden) internal {
        _sanctionsOverrides[account] = overridden;
        emit SanctionsOverrideUpdated(account, overridden);
    }

    // ============ Sanctions screening ============

    /**
     * Returns whether `account` would be blocked from the lender-side functions of `market`:
     * flagged by the oracle, not overridden in the engine, and not overridden by the market's
     * borrower on the market's sentinel.
     */
    function isBlockedLender(address market, address account) external view returns (bool) {
        address oracle = _sanctionsOracle;
        return oracle != address(0) && _isBlockedLender(oracle, market, account);
    }

    /**
     * Returns whether `account` would be blocked from borrowing: flagged by the oracle and not
     * overridden in the engine. The sentinel override is ignored, see the contract notice.
     */
    function isBlockedBorrower(address account) external view returns (bool) {
        address oracle = _sanctionsOracle;
        return oracle != address(0) && _isBlockedBorrower(oracle, account);
    }

    function _isBlockedBorrower(address oracle, address account) internal view returns (bool) {
        return ISanctionsOracle(oracle).isSanctioned(account) && !_sanctionsOverrides[account];
    }

    function _isBlockedLender(address oracle, address market, address account) internal view returns (bool) {
        // The overrides are only read for flagged accounts, so the common case costs one call.
        if (!_isBlockedBorrower(oracle, account)) {
            return false;
        }
        address sentinel = ISanctionsCheckedMarket(market).sentinel();
        address borrower = ISanctionsCheckedMarket(market).borrower();
        // Read the override mapping directly. `sentinel.isSanctioned` also requires the
        // account to be flagged by the sentinel's own oracle, so it can not be used here.
        return !ISanctionsSentinelOverrides(sentinel).sanctionOverrides(borrower, account);
    }

    function _requireNotBlockedLender(address oracle, address market, address account) internal view {
        if (_isBlockedLender(oracle, market, account)) {
            revert SanctionedAccount(account);
        }
    }

    /**
     * Screens the accounts involved in a call to a protected market and reverts if any is blocked.
     * @param market the protected contract, i.e. the caller of the engine
     * @param sender `msg.sender` of the call to the market
     * @param data complete calldata of the call to the market
     * @dev Arguments are decoded by position and anything after them is ignored, because
     * markets accept (and forward to their hooks) data appended to the encoded arguments.
     * Selectors not listed here are not screened.
     */
    function _checkSanctions(address market, address sender, bytes calldata data) internal view {
        address oracle = _sanctionsOracle;
        if (oracle == address(0) || data.length < 4) {
            return;
        }
        bytes4 selector = bytes4(data[:4]);

        if (
            selector == DEPOSIT_SELECTOR || selector == DEPOSIT_UP_TO_SELECTOR
                || selector == QUEUE_WITHDRAWAL_SELECTOR || selector == QUEUE_FULL_WITHDRAWAL_SELECTOR
        ) {
            _requireNotBlockedLender(oracle, market, sender);
        } else if (selector == TRANSFER_SELECTOR) {
            address to = abi.decode(data[4:], (address));
            _requireNotBlockedLender(oracle, market, sender);
            _requireNotBlockedLender(oracle, market, to);
        } else if (selector == TRANSFER_FROM_SELECTOR) {
            (address from, address to) = abi.decode(data[4:], (address, address));
            _requireNotBlockedLender(oracle, market, sender);
            _requireNotBlockedLender(oracle, market, from);
            _requireNotBlockedLender(oracle, market, to);
        } else if (selector == EXECUTE_WITHDRAWAL_SELECTOR) {
            address account = abi.decode(data[4:], (address));
            _requireNotBlockedLender(oracle, market, account);
        } else if (selector == EXECUTE_WITHDRAWALS_SELECTOR) {
            // Decoding the first parameter on its own follows its head offset exactly as the
            // market does, so the accounts screened are the accounts the market pays out even
            // when the calldata is not canonically encoded.
            address[] memory accounts = abi.decode(data[4:], (address[]));
            for (uint256 i = 0; i < accounts.length; ++i) {
                _requireNotBlockedLender(oracle, market, accounts[i]);
            }
        } else if (selector == BORROW_SELECTOR) {
            address borrower = ISanctionsCheckedMarket(market).borrower();
            if (_isBlockedBorrower(oracle, borrower)) {
                revert SanctionedAccount(borrower);
            }
        }
    }

    // ============ CF ============

    /**
     * Checks if rule1 is activated.
     */
    function _isRule1Activated() internal view returns (bool) {
        return (_engineRules & bytes8(uint64(1))) > 0;
    }

    /**
     * update the current CF pattern with a new positive number (signifying function entry),
     * @param num element to add to the flow.
     */
    function _addCfElementFunctionEntry(int256 num) internal {
        require(num > 0, "SphereX error: expected positive num");
        FlowConfiguration memory flowConfig = _flowConfig;

        // Upon entry to a new function we should check if we are at the same transaction
        // or a new one. in case of a new one we need to reinit the currentPattern, and save
        // the new transaction "boundry" (block.number+tx.origin+block.timestamp+block.difficulty)
        bytes3 currentTxBoundaryHash =
            bytes3(keccak256(abi.encode(block.number, tx.origin, block.timestamp, block.difficulty)));
        if (currentTxBoundaryHash != flowConfig.txBoundaryHash) {
            flowConfig.pattern = PATTERN_START;
            flowConfig.txBoundaryHash = currentTxBoundaryHash;
            if (flowConfig.depth != DEPTH_START) {
                // This is an edge case we (and the client) should be able to monitor easily.
                emit TxStartedAtIrregularDepth();
                flowConfig.depth = DEPTH_START;
            }
        }

        flowConfig.pattern = uint216(bytes27(keccak256(abi.encode(num, flowConfig.pattern))));
        ++flowConfig.depth;

        _flowConfig = flowConfig;
    }

    /**
     * update the current CF pattern with a new negative number (signfying function exit),
     * under some conditions, this will also check the validity of the pattern.
     * @param num element to add to the flow. should be negative.
     * @param forceCheck force the check of the current pattern, even if normal test conditions don't exist.
     */
    function _addCfElementFunctionExit(int256 num, bool forceCheck) internal {
        require(num < 0, "SphereX error: expected negative num");
        FlowConfiguration memory flowConfig = _flowConfig;

        flowConfig.pattern = uint216(bytes27(keccak256(abi.encode(num, flowConfig.pattern))));
        --flowConfig.depth;

        if ((forceCheck) || (flowConfig.depth == DEPTH_START)) {
            _checkCallFlow(flowConfig.pattern);
        }

        // If we are configured to CF then if we reach depth == DEPTH_START we should reinit the
        // currentPattern
        if (flowConfig.depth == DEPTH_START && _isRule1Activated()) {
            flowConfig.pattern = PATTERN_START;
        }

        _flowConfig = flowConfig;
    }

    /**
     * Check if the current call flow pattern (that is, the result of the rolling hash) is an allowed pattern.
     */
    function _checkCallFlow(uint216 pattern) internal view {
        require(_allowedPatterns[pattern], "SphereX error: disallowed tx pattern");
    }

    /**
     * This is the function that is actually called by the modifier of the protected contract before the body of the function.
     * This is used only for external call functions.
     * @param num id of function to add. Should be positive
     * @param sender msg.sender of the call to the protected contract, screened for sanctions
     * @param data calldata of the call to the protected contract, screened for sanctions
     * @return result in the future will return instruction on what storage slots to gather, but not used for now
     * @dev Sanctions screening runs for every allowed sender whether or not the guarding rules
     * are activated. As in the original engine, a sender that is not allowed is only rejected
     * while the rules are activated; it is never screened, because its arguments are not trusted.
     */
    function sphereXValidatePre(int256 num, address sender, bytes calldata data)
        external
        override
        returns (bytes32[] memory result)
    {
        bool isAllowedSender = _allowedSenders[msg.sender];
        if (isAllowedSender) {
            _checkSanctions(msg.sender, sender, data);
        }
        if (_engineRules == DEACTIVATED) {
            // may return empty bytes32[]
            return result;
        }
        require(isAllowedSender, "SphereX error: disallowed sender");
        _addCfElementFunctionEntry(num);
        return result;
    }

    /**
     * This is the function that is actually called by the modifier of the protected contract after the body of the function.
     * This is used only for external call functions (that is, external, and public when called outside the contract).
     * @param num id of function to add. Should be negative
     * @param valuesBefore For future use
     * @param valuesAfter For future use
     */
    function sphereXValidatePost(
        int256 num,
        uint256 gas,
        bytes32[] calldata valuesBefore,
        bytes32[] calldata valuesAfter
    ) external override returnsIfNotActivated onlyApprovedSenders {
        _addCfElementFunctionExit(num, true);
    }

    /**
     * This is the function that is actually called by the modifier of the protected contract before and after the body of the function.
     * This is used only for internal function calls (internal and private functions).
     * @param num id of function to add.
     */
    function sphereXValidateInternalPre(int256 num)
        external
        override
        returnsIfNotActivated
        onlyApprovedSenders
        returns (bytes32[] memory result)
    {
        _addCfElementFunctionEntry(num);
    }

    /**
     * This is the function that is actually called by the modifier of the protected contract before and after the body of the function.
     * This is used only for internal function calls (internal and private functions).
     * @param num id of function to add.
     */
    function sphereXValidateInternalPost(
        int256 num,
        uint256 gas,
        bytes32[] calldata valuesBefore,
        bytes32[] calldata valuesAfter
    ) external override returnsIfNotActivated onlyApprovedSenders {
        _addCfElementFunctionExit(num, false);
    }
}