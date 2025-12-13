// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title ILeverageLoopOrigin
 * @notice Interface for LeverageLoopOrigin contract
 * @dev Used by LeverageLoopExecutor to update position status
 */
interface ILeverageLoopOrigin {
    /// @notice Position lifecycle states
    enum Status {
        PENDING, // Position created, waiting for Reactive callback
        IN_PROGRESS, // Loop iterations executing
        COMPLETED, // All iterations finished, target leverage achieved
        FAILED, // Position failed (see failureReason)
        UNWINDING, // Emergency exit initiated
        CLOSED // Position fully closed

    }

    /// @notice Update position status with validation
    /// @dev Only callable by authorized contracts (Executor or Owner)
    /// @param positionId Position identifier to update
    /// @param newStatus New status to transition to
    function updatePositionStatus(uint256 positionId, Status newStatus) external;
}
