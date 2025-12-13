// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title LeverageLoopOrigin
 * @notice User-facing contract for initiating leveraged loop positions on Aave V3
 * @dev This contract serves as the entry point for users to deposit WETH and specify
 * their target leverage ratio. It manages position lifecycle, access control, and
 * coordinates with the Reactive Network for automated loop execution.
 *
 * Key responsibilities:
 * - Accept user WETH deposits and create position records
 * - Validate input parameters (amount, targetLTV, maxSlippage)
 * - Emit events for Reactive Network monitoring
 * - Provide position query interfaces
 * - Enforce position ownership access control
 */
contract LeverageLoopOrigin is ReentrancyGuard, Ownable {
    // ========================================
    // Custom Errors
    // ========================================

    /// @notice Thrown when deposit amount is zero
    error InvalidAmount();

    /// @notice Thrown when target LTV is outside valid range [5000, 8000]
    /// @param provided The invalid LTV value provided
    /// @param min Minimum allowed LTV (5000 = 50% = 2x leverage)
    /// @param max Maximum allowed LTV (8000 = 80% = 5x leverage)
    error InvalidLTV(uint256 provided, uint256 min, uint256 max);

    /// @notice Thrown when slippage exceeds maximum allowed
    /// @param provided The invalid slippage value provided
    /// @param max Maximum allowed slippage (1000 = 10%)
    error InvalidSlippage(uint256 provided, uint256 max);

    /// @notice Thrown when caller is not the position owner
    /// @param positionId The position being accessed
    /// @param caller The unauthorized caller address
    error UnauthorizedAccess(uint256 positionId, address caller);

    /// @notice Thrown when position ID does not exist
    /// @param positionId The invalid position ID
    error PositionNotFound(uint256 positionId);

    /// @notice Thrown when zero address is provided for WETH
    error InvalidWETHAddress();

    /// @notice Thrown when attempting an invalid status transition
    /// @param currentStatus The current position status
    /// @param newStatus The attempted new status
    error InvalidStatusTransition(Status currentStatus, Status newStatus);

    /// @notice Thrown when unauthorized caller attempts to update position status
    /// @param caller The unauthorized caller address
    error UnauthorizedStatusUpdate(address caller);

    // ========================================
    // Enums and Structs
    // ========================================

    /// @notice Position lifecycle states
    enum Status {
        PENDING, // Position created, waiting for Reactive callback
        IN_PROGRESS, // Loop iterations executing
        COMPLETED, // All iterations finished, target leverage achieved
        FAILED, // Position failed (see failureReason)
        UNWINDING, // Emergency exit initiated
        CLOSED // Position fully closed

    }

    /// @notice Failure reason diagnostics for failed positions
    enum FailureReason {
        NONE, // No failure
        HEALTH_FACTOR, // Would violate min health factor (1.5)
        SLIPPAGE, // DEX swap exceeded max slippage
        LIQUIDITY, // Insufficient Aave pool liquidity
        BORROW_CAP, // Exceeded Aave borrow cap
        OTHER // Unspecified failure

    }

    /// @notice Complete position data structure
    struct Position {
        uint256 positionId; // Unique identifier
        address owner; // Position owner address
        Status status; // Current state
        FailureReason failureReason; // Reason if failed
        uint256 initialDeposit; // Original WETH deposited
        uint256 targetLTV; // Target LTV in basis points
        uint256 achievedLTV; // Actual LTV achieved
        uint256 maxSlippage; // Max slippage in basis points
        uint256 totalSupplied; // Cumulative WETH supplied
        uint256 totalBorrowed; // Cumulative USDC borrowed
        uint256 currentIteration; // Current loop iteration
        uint256 totalIterations; // Total planned iterations
        uint256 healthFactor; // Current health factor (1e18 = 1.0)
        uint256 createdAt; // Creation timestamp
        uint256 completedAt; // Completion timestamp
    }

    /// @notice WETH token address
    address public immutable WETH;

    /// @notice Authorized Executor contract address (can update position status)
    address public executorContract;

    /// @notice Position storage by ID
    mapping(uint256 => Position) public positions;

    /// @notice User position index (user address => position IDs)
    mapping(address => uint256[]) private userPositionIds;

    /// @notice Position ID counter (starts at 1, position 0 is invalid)
    uint256 private nextPositionId = 1;

    // ========================================
    // Events
    // ========================================

    /// @notice Emitted when a new leverage loop position is initiated
    /// @param positionId Unique position identifier
    /// @param user Address of the position owner
    /// @param amount WETH amount deposited
    /// @param targetLTV Target loan-to-value ratio in basis points
    /// @param maxSlippage Maximum allowed slippage in basis points
    /// @param timestamp Block timestamp of position creation
    event LoopInitiated(
        uint256 indexed positionId,
        address indexed user,
        uint256 amount,
        uint256 targetLTV,
        uint256 maxSlippage,
        uint256 timestamp
    );

    /// @notice Emitted when a position's status changes
    /// @param positionId Position identifier
    /// @param oldStatus Previous status
    /// @param newStatus New status
    /// @param timestamp Block timestamp of status change
    event PositionStatusUpdated(uint256 indexed positionId, Status oldStatus, Status newStatus, uint256 timestamp);

    // ========================================
    // Constructor
    // ========================================

    /// @notice Initialize the contract with WETH address
    /// @param _weth Address of the WETH token contract
    constructor(address _weth) Ownable(msg.sender) {
        if (_weth == address(0)) revert InvalidWETHAddress();
        WETH = _weth;
    }

    // ========================================
    // Modifiers
    // ========================================

    /// @notice Ensures caller is the position owner
    /// @param positionId Position identifier to check ownership
    modifier onlyPositionOwner(uint256 positionId) {
        if (positions[positionId].owner == address(0)) revert PositionNotFound(positionId);
        if (positions[positionId].owner != msg.sender) revert UnauthorizedAccess(positionId, msg.sender);
        _;
    }

    /// @notice Ensures caller is authorized to update position status (Executor or Owner)
    modifier onlyAuthorizedStatusUpdater() {
        if (msg.sender != executorContract && msg.sender != owner()) {
            revert UnauthorizedStatusUpdate(msg.sender);
        }
        _;
    }

    // ========================================
    // External Functions
    // ========================================

    /// @notice Initiate a new leveraged loop position
    /// @dev Transfers WETH from caller and creates a position record with PENDING status
    /// @param amount Amount of WETH to deposit (must be > 0)
    /// @param targetLTV Target loan-to-value ratio in basis points (5000-8000 = 2x-5x leverage)
    /// @param maxSlippage Maximum allowed slippage in basis points (max 1000 = 10%)
    /// @return positionId Unique identifier for the created position
    function initiateLoop(uint256 amount, uint256 targetLTV, uint256 maxSlippage)
        external
        nonReentrant
        returns (uint256 positionId)
    {
        // Checks: Validate input parameters
        if (amount == 0) revert InvalidAmount();
        if (targetLTV < 5000 || targetLTV > 8000) revert InvalidLTV(targetLTV, 5000, 8000);
        if (maxSlippage > 1000) revert InvalidSlippage(maxSlippage, 1000);

        // Effects: Create position and update state
        positionId = nextPositionId++;

        positions[positionId] = Position({
            positionId: positionId,
            owner: msg.sender,
            status: Status.PENDING,
            failureReason: FailureReason.NONE,
            initialDeposit: amount,
            targetLTV: targetLTV,
            achievedLTV: 0,
            maxSlippage: maxSlippage,
            totalSupplied: 0,
            totalBorrowed: 0,
            currentIteration: 0,
            totalIterations: 0,
            healthFactor: 0,
            createdAt: block.timestamp,
            completedAt: 0
        });

        userPositionIds[msg.sender].push(positionId);

        emit LoopInitiated(positionId, msg.sender, amount, targetLTV, maxSlippage, block.timestamp);

        // Interactions: Transfer WETH from user to contract
        IERC20(WETH).transferFrom(msg.sender, address(this), amount);
    }

    /// @notice Set the authorized Executor contract address
    /// @dev Only callable by contract owner
    /// @param _executor Address of the LeverageLoopExecutor contract
    function setExecutorContract(address _executor) external onlyOwner {
        executorContract = _executor;
    }

    /// @notice Update position status with validation
    /// @dev Only callable by authorized contracts (Executor or Owner)
    /// @param positionId Position identifier to update
    /// @param newStatus New status to transition to
    function updatePositionStatus(uint256 positionId, Status newStatus) external onlyAuthorizedStatusUpdater {
        _updatePositionStatus(positionId, newStatus);
    }

    // ========================================
    // Internal Functions
    // ========================================

    /// @notice Internal function to update position status
    /// @dev Validates position exists, validates state transition, emits event
    /// @param positionId Position identifier to update
    /// @param newStatus New status to transition to
    function _updatePositionStatus(uint256 positionId, Status newStatus) internal {
        // Validate position exists
        if (positionId == 0 || positionId >= nextPositionId) revert PositionNotFound(positionId);

        // Load current status
        Status currentStatus = positions[positionId].status;

        // Validate state transition
        if (!_isValidTransition(currentStatus, newStatus)) {
            revert InvalidStatusTransition(currentStatus, newStatus);
        }

        // Update status
        positions[positionId].status = newStatus;

        // Set completedAt timestamp for terminal states
        if (newStatus == Status.COMPLETED || newStatus == Status.CLOSED) {
            positions[positionId].completedAt = block.timestamp;
        }

        // Emit event
        emit PositionStatusUpdated(positionId, currentStatus, newStatus, block.timestamp);
    }

    /// @notice Validate if a status transition is allowed
    /// @dev Implements state machine rules for position status transitions
    /// @param current Current position status
    /// @param newStatus Attempted new status
    /// @return bool True if transition is valid, reverts otherwise
    function _isValidTransition(Status current, Status newStatus) internal pure returns (bool) {
        // PENDING can only transition to IN_PROGRESS
        if (current == Status.PENDING) {
            return newStatus == Status.IN_PROGRESS;
        }

        // IN_PROGRESS can transition to COMPLETED or FAILED
        if (current == Status.IN_PROGRESS) {
            return newStatus == Status.COMPLETED || newStatus == Status.FAILED;
        }

        // COMPLETED can transition to UNWINDING (user closing position)
        if (current == Status.COMPLETED) {
            return newStatus == Status.UNWINDING;
        }

        // FAILED can transition to UNWINDING (user closing failed position)
        if (current == Status.FAILED) {
            return newStatus == Status.UNWINDING;
        }

        // UNWINDING can transition to CLOSED
        if (current == Status.UNWINDING) {
            return newStatus == Status.CLOSED;
        }

        // CLOSED is terminal state, no transitions allowed
        return false;
    }

    // ========================================
    // View Functions
    // ========================================

    /// @notice Retrieve complete position data by position ID
    /// @param positionId Unique position identifier
    /// @return Position struct containing all position data
    function getPosition(uint256 positionId) external view returns (Position memory) {
        if (positions[positionId].owner == address(0)) revert PositionNotFound(positionId);
        return positions[positionId];
    }

    /// @notice Retrieve all position IDs owned by a user
    /// @param user Address of the user
    /// @return Array of position IDs owned by the user
    function getUserPositions(address user) external view returns (uint256[] memory) {
        return userPositionIds[user];
    }

    /// @notice Retrieve all pending positions for a user
    /// @param user Address of the user
    /// @return Array of position IDs with PENDING status
    function getPendingPositions(address user) external view returns (uint256[] memory) {
        return _filterPositionsByStatus(user, Status.PENDING);
    }

    /// @notice Retrieve all in-progress positions for a user
    /// @param user Address of the user
    /// @return Array of position IDs with IN_PROGRESS status
    function getInProgressPositions(address user) external view returns (uint256[] memory) {
        return _filterPositionsByStatus(user, Status.IN_PROGRESS);
    }

    /// @notice Retrieve all completed positions for a user
    /// @param user Address of the user
    /// @return Array of position IDs with COMPLETED status
    function getCompletedPositions(address user) external view returns (uint256[] memory) {
        return _filterPositionsByStatus(user, Status.COMPLETED);
    }

    /// @notice Internal helper to filter positions by status
    /// @dev Uses two-pass approach: count matches, then populate result array
    /// @param user Address of the user
    /// @param status Status to filter by
    /// @return Array of position IDs matching the specified status
    function _filterPositionsByStatus(address user, Status status) private view returns (uint256[] memory) {
        uint256[] memory userPositions = userPositionIds[user];
        uint256 count = 0;

        // First pass: count matching positions
        for (uint256 i = 0; i < userPositions.length; i++) {
            if (positions[userPositions[i]].status == status) {
                count++;
            }
        }

        // Allocate result array
        uint256[] memory result = new uint256[](count);
        uint256 index = 0;

        // Second pass: populate result array
        for (uint256 i = 0; i < userPositions.length; i++) {
            if (positions[userPositions[i]].status == status) {
                result[index++] = userPositions[i];
            }
        }

        return result;
    }
}
