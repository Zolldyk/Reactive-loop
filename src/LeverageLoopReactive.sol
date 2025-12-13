// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {AbstractReactive} from "@reactive/abstract-base/AbstractReactive.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IReactive} from "@reactive/interfaces/IReactive.sol";

/**
 * @title LeverageLoopReactive
 * @notice Reactive orchestrator contract that subscribes to LoopInitiated events from Origin contract
 *         and emits callbacks to Executor contract on Sepolia for automated leverage loop execution
 * @dev Deployed on Reactive Network Lasna (Chain ID: 5318007)
 *      Listens to events from Ethereum Sepolia (Chain ID: 11155111)
 */
contract LeverageLoopReactive is AbstractReactive, Ownable {
    // ========================================
    // State Variables
    // ========================================

    /// @notice Origin contract address on Sepolia
    address public immutable ORIGIN_CONTRACT;

    /// @notice Executor contract address on Sepolia
    address public immutable EXECUTOR_CONTRACT;

    /// @notice Sepolia chain ID
    uint256 public immutable ORIGIN_CHAIN_ID = 11155111;

    /// @notice Event signature hash for LoopInitiated event
    uint256 private constant LOOP_INITIATED_TOPIC_0 = 0x939db6487e3d252712a9b5b4b034b45da9cae554457d4b675aa526fd7a165b8f;

    /// @notice RVM ID (set to deployer address)
    uint256 private rvmId;

    /// @notice Emergency pause state
    bool public paused;

    // ========================================
    // Custom Errors
    // ========================================

    /// @notice Contract is paused
    error ContractPaused();

    /// @notice Invalid event payload
    /// @param reason Description of validation failure
    error InvalidEventPayload(string reason);

    /// @notice Invalid address provided
    /// @param reason Description of validation failure
    error InvalidAddress(string reason);

    // ========================================
    // Events
    // ========================================

    /// @notice Emitted when a callback is sent to the Executor contract
    /// @param positionId Position ID from Origin contract
    /// @param iteration Loop iteration number
    /// @param amount WETH amount for this iteration
    /// @param executorAddress Executor contract address
    /// @param timestamp Block timestamp
    event CallbackEmitted(
        uint256 indexed positionId,
        uint256 iteration,
        uint256 amount,
        address indexed executorAddress,
        uint256 timestamp
    );

    /// @notice Emitted when contract is paused
    /// @param timestamp Block timestamp
    event Paused(uint256 timestamp);

    /// @notice Emitted when contract is unpaused
    /// @param timestamp Block timestamp
    event Unpaused(uint256 timestamp);

    // ========================================
    // Constructor
    // ========================================

    /**
     * @notice Initializes Reactive orchestrator with Origin and Executor addresses
     * @param _originContract Address of LeverageLoopOrigin contract on Sepolia
     * @param _executorContract Address of LeverageLoopExecutor contract on Sepolia
     * @dev Constructor must be payable (required by AbstractReactive)
     *      Subscribes to LoopInitiated events from Origin contract if not in VM mode
     */
    constructor(address _originContract, address _executorContract) payable Ownable(msg.sender) {
        // Validate addresses
        if (_originContract == address(0)) {
            revert InvalidAddress("Invalid origin");
        }
        if (_executorContract == address(0)) {
            revert InvalidAddress("Invalid executor");
        }

        ORIGIN_CONTRACT = _originContract;
        EXECUTOR_CONTRACT = _executorContract;
        rvmId = uint256(uint160(msg.sender));

        // Subscribe to LoopInitiated event from Origin contract (only in Reactive Network mode)
        if (!vm) {
            service.subscribe(
                ORIGIN_CHAIN_ID, // Sepolia chain ID
                ORIGIN_CONTRACT, // Origin contract address
                LOOP_INITIATED_TOPIC_0, // Event signature
                REACTIVE_IGNORE, // Any positionId
                REACTIVE_IGNORE, // Any user
                REACTIVE_IGNORE // Any value for topic_3
            );
        }
    }

    // ========================================
    // External Functions
    // ========================================

    /**
     * @notice React to LoopInitiated events from Origin contract
     * @param log LogRecord containing event data from Origin contract
     * @dev Called by Reactive Network's RVM when LoopInitiated event is detected
     *      Extracts event parameters and emits callback to Executor contract
     *      Only callable by authorized RVM (vmOnly modifier)
     */
    function react(IReactive.LogRecord calldata log) external vmOnly {
        // Check pause state
        if (paused) {
            revert ContractPaused();
        }

        // Validate log origin
        if (log.chain_id != ORIGIN_CHAIN_ID) {
            revert InvalidEventPayload("Invalid chain ID");
        }
        if (log._contract != ORIGIN_CONTRACT) {
            revert InvalidEventPayload("Invalid origin contract");
        }
        if (log.topic_0 != LOOP_INITIATED_TOPIC_0) {
            revert InvalidEventPayload("Invalid event signature");
        }

        // Extract indexed parameters from topics
        uint256 positionId = log.topic_1;
        address user = address(uint160(log.topic_2));

        // Decode non-indexed parameters from data
        (uint256 amount, uint256 targetLTV, uint256 maxSlippage, uint256 timestamp) =
            abi.decode(log.data, (uint256, uint256, uint256, uint256));

        // Validate decoded values
        if (positionId == 0) {
            revert InvalidEventPayload("Position ID must be > 0");
        }
        if (amount == 0) {
            revert InvalidEventPayload("Amount must be > 0");
        }
        if (targetLTV < 5000 || targetLTV > 8000) {
            revert InvalidEventPayload("Target LTV out of range");
        }

        // For MVP: Hardcode iteration = 1 (single loop iteration)
        uint256 iteration = 1;

        // Encode callback payload with RVM ID placeholder
        // Note: address(0) will be replaced by Reactive Network with actual RVM ID
        bytes memory payload = abi.encodeWithSignature(
            "executeLoop(address,uint256,uint256,uint256)", address(0), positionId, amount, iteration
        );

        // Emit callback to Executor contract
        emit Callback(
            ORIGIN_CHAIN_ID, // Destination chain ID (Sepolia)
            EXECUTOR_CONTRACT, // Destination contract
            400000, // Gas limit
            payload
        );

        // Emit CallbackEmitted event for observability
        emit CallbackEmitted(positionId, iteration, amount, EXECUTOR_CONTRACT, block.timestamp);
    }

    /**
     * @notice Returns the RVM ID (deployer address as uint256)
     * @return RVM ID
     */
    function getRvmId() external view returns (uint256) {
        return rvmId;
    }

    /**
     * @notice Pauses the contract, halting callback emission
     * @dev Only callable by contract owner
     */
    function pause() external onlyOwner {
        paused = true;
        emit Paused(block.timestamp);
    }

    /**
     * @notice Unpauses the contract, resuming callback emission
     * @dev Only callable by contract owner
     */
    function unpause() external onlyOwner {
        paused = false;
        emit Unpaused(block.timestamp);
    }
}
