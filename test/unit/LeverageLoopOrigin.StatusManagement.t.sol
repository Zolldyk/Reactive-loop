// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
import {LeverageLoopOrigin} from "../../src/LeverageLoopOrigin.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title Mock WETH for testing
 */
contract MockWETH {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "Insufficient balance");
        require(allowance[from][msg.sender] >= amount, "Insufficient allowance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        allowance[from][msg.sender] -= amount;
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }
}

/**
 * @title LeverageLoopOrigin Status Management Tests
 * @notice Unit tests for position status management functionality
 * @dev Tests status transitions, access control, filtering, and event emissions
 */
contract LeverageLoopOriginStatusManagementTest is Test {
    LeverageLoopOrigin public origin;
    MockWETH public mockWETH;

    // Test accounts
    address public owner;
    address public user;
    address public executor;
    address public unauthorized;

    // Events to test
    event PositionStatusUpdated(
        uint256 indexed positionId,
        LeverageLoopOrigin.Status oldStatus,
        LeverageLoopOrigin.Status newStatus,
        uint256 timestamp
    );

    function setUp() public {
        // Set up test accounts
        owner = address(this);
        user = makeAddr("user");
        executor = makeAddr("executor");
        unauthorized = makeAddr("unauthorized");

        // Deploy mock WETH
        mockWETH = new MockWETH();

        // Deploy Origin contract
        origin = new LeverageLoopOrigin(address(mockWETH));

        // Configure executor as authorized
        origin.setExecutorContract(executor);

        // Fund user with WETH for position creation
        mockWETH.mint(user, 100 ether);

        // Approve Origin to spend user's WETH
        vm.prank(user);
        mockWETH.approve(address(origin), type(uint256).max);
    }

    // ========================================
    // Helper Functions
    // ========================================

    function _createPosition(address _user) internal returns (uint256) {
        vm.prank(_user);
        return origin.initiateLoop(1 ether, 6000, 100);
    }

    // ========================================
    // Valid Status Transition Tests
    // ========================================

    function test_updatePositionStatus_validTransition_PENDING_to_IN_PROGRESS() public {
        // Create position (status = PENDING)
        uint256 positionId = _createPosition(user);

        // Verify initial status
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(
            uint256(position.status), uint256(LeverageLoopOrigin.Status.PENDING), "Initial status should be PENDING"
        );

        // Expect event
        vm.expectEmit(true, false, false, true);
        emit PositionStatusUpdated(
            positionId, LeverageLoopOrigin.Status.PENDING, LeverageLoopOrigin.Status.IN_PROGRESS, block.timestamp
        );

        // Update status from executor
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Verify status updated
        position = origin.getPosition(positionId);
        assertEq(
            uint256(position.status), uint256(LeverageLoopOrigin.Status.IN_PROGRESS), "Status should be IN_PROGRESS"
        );
    }

    function test_updatePositionStatus_validTransition_IN_PROGRESS_to_COMPLETED() public {
        // Create position and update to IN_PROGRESS
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Expect event
        vm.expectEmit(true, false, false, true);
        emit PositionStatusUpdated(
            positionId, LeverageLoopOrigin.Status.IN_PROGRESS, LeverageLoopOrigin.Status.COMPLETED, block.timestamp
        );

        // Update to COMPLETED
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.COMPLETED);

        // Verify status and completedAt timestamp
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(uint256(position.status), uint256(LeverageLoopOrigin.Status.COMPLETED), "Status should be COMPLETED");
        assertEq(position.completedAt, block.timestamp, "completedAt should be set");
    }

    function test_updatePositionStatus_validTransition_IN_PROGRESS_to_FAILED() public {
        // Create position and update to IN_PROGRESS
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Update to FAILED
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.FAILED);

        // Verify status
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(uint256(position.status), uint256(LeverageLoopOrigin.Status.FAILED), "Status should be FAILED");
    }

    function test_updatePositionStatus_validTransition_COMPLETED_to_UNWINDING() public {
        // Create position and update to COMPLETED
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.COMPLETED);

        // Update to UNWINDING
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.UNWINDING);

        // Verify status
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(uint256(position.status), uint256(LeverageLoopOrigin.Status.UNWINDING), "Status should be UNWINDING");
    }

    function test_updatePositionStatus_validTransition_FAILED_to_UNWINDING() public {
        // Create position and update to FAILED
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.FAILED);

        // Update to UNWINDING
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.UNWINDING);

        // Verify status
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(uint256(position.status), uint256(LeverageLoopOrigin.Status.UNWINDING), "Status should be UNWINDING");
    }

    function test_updatePositionStatus_validTransition_UNWINDING_to_CLOSED() public {
        // Create position and update to UNWINDING
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.COMPLETED);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.UNWINDING);

        // Update to CLOSED
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.CLOSED);

        // Verify status and completedAt timestamp
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(uint256(position.status), uint256(LeverageLoopOrigin.Status.CLOSED), "Status should be CLOSED");
        assertEq(position.completedAt, block.timestamp, "completedAt should be set");
    }

    // ========================================
    // Invalid Status Transition Tests
    // ========================================

    function test_updatePositionStatus_invalidTransition_PENDING_to_COMPLETED_reverts() public {
        // Create position (status = PENDING)
        uint256 positionId = _createPosition(user);

        // Expect revert with InvalidStatusTransition error
        vm.expectRevert(
            abi.encodeWithSelector(
                LeverageLoopOrigin.InvalidStatusTransition.selector,
                LeverageLoopOrigin.Status.PENDING,
                LeverageLoopOrigin.Status.COMPLETED
            )
        );

        // Attempt invalid transition
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.COMPLETED);
    }

    function test_updatePositionStatus_invalidTransition_backward_reverts() public {
        // Create position and update to COMPLETED
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.COMPLETED);

        // Expect revert for backward transition
        vm.expectRevert(
            abi.encodeWithSelector(
                LeverageLoopOrigin.InvalidStatusTransition.selector,
                LeverageLoopOrigin.Status.COMPLETED,
                LeverageLoopOrigin.Status.IN_PROGRESS
            )
        );

        // Attempt backward transition
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);
    }

    function test_updatePositionStatus_invalidTransition_CLOSED_to_any_reverts() public {
        // Create position and update to CLOSED
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.COMPLETED);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.UNWINDING);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.CLOSED);

        // Expect revert for any transition from CLOSED (terminal state)
        vm.expectRevert(
            abi.encodeWithSelector(
                LeverageLoopOrigin.InvalidStatusTransition.selector,
                LeverageLoopOrigin.Status.CLOSED,
                LeverageLoopOrigin.Status.PENDING
            )
        );

        // Attempt transition from CLOSED
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.PENDING);
    }

    // ========================================
    // Access Control Tests
    // ========================================

    function test_updatePositionStatus_unauthorizedCaller_reverts() public {
        // Create position
        uint256 positionId = _createPosition(user);

        // Expect revert with UnauthorizedStatusUpdate error
        vm.expectRevert(abi.encodeWithSelector(LeverageLoopOrigin.UnauthorizedStatusUpdate.selector, unauthorized));

        // Attempt status update from unauthorized address
        vm.prank(unauthorized);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);
    }

    function test_updatePositionStatus_executorCanUpdate() public {
        // Create position
        uint256 positionId = _createPosition(user);

        // Executor should be able to update
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Verify status updated
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(
            uint256(position.status), uint256(LeverageLoopOrigin.Status.IN_PROGRESS), "Status should be IN_PROGRESS"
        );
    }

    function test_updatePositionStatus_ownerCanUpdate() public {
        // Create position
        uint256 positionId = _createPosition(user);

        // Owner should be able to update
        vm.prank(owner);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Verify status updated
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(
            uint256(position.status), uint256(LeverageLoopOrigin.Status.IN_PROGRESS), "Status should be IN_PROGRESS"
        );
    }

    // ========================================
    // Position Filtering Tests
    // ========================================

    function test_getPendingPositions_filtersCorrectly() public {
        // Create 3 positions for user
        uint256 positionId1 = _createPosition(user);
        uint256 positionId2 = _createPosition(user);
        uint256 positionId3 = _createPosition(user);

        // Update position 2 to IN_PROGRESS
        vm.prank(executor);
        origin.updatePositionStatus(positionId2, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Update position 3 to IN_PROGRESS and then COMPLETED
        vm.prank(executor);
        origin.updatePositionStatus(positionId3, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId3, LeverageLoopOrigin.Status.COMPLETED);

        // Get pending positions
        uint256[] memory pendingPositions = origin.getPendingPositions(user);

        // Verify only position 1 is pending
        assertEq(pendingPositions.length, 1, "Should have 1 pending position");
        assertEq(pendingPositions[0], positionId1, "Pending position should be position 1");
    }

    function test_getInProgressPositions_filtersCorrectly() public {
        // Create 3 positions
        uint256 positionId1 = _createPosition(user);
        uint256 positionId2 = _createPosition(user);
        uint256 positionId3 = _createPosition(user);

        // Update positions 1 and 2 to IN_PROGRESS
        vm.prank(executor);
        origin.updatePositionStatus(positionId1, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId2, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Get in-progress positions
        uint256[] memory inProgressPositions = origin.getInProgressPositions(user);

        // Verify 2 positions are in progress
        assertEq(inProgressPositions.length, 2, "Should have 2 in-progress positions");
        assertEq(inProgressPositions[0], positionId1, "First in-progress should be position 1");
        assertEq(inProgressPositions[1], positionId2, "Second in-progress should be position 2");
    }

    function test_getCompletedPositions_filtersCorrectly() public {
        // Create 3 positions
        uint256 positionId1 = _createPosition(user);
        uint256 positionId2 = _createPosition(user);
        uint256 positionId3 = _createPosition(user);

        // Update position 2 to COMPLETED
        vm.prank(executor);
        origin.updatePositionStatus(positionId2, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId2, LeverageLoopOrigin.Status.COMPLETED);

        // Get completed positions
        uint256[] memory completedPositions = origin.getCompletedPositions(user);

        // Verify only position 2 is completed
        assertEq(completedPositions.length, 1, "Should have 1 completed position");
        assertEq(completedPositions[0], positionId2, "Completed position should be position 2");
    }

    function test_getPendingPositions_emptyWhenNoMatches() public {
        // Create position and update to IN_PROGRESS
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Get pending positions
        uint256[] memory pendingPositions = origin.getPendingPositions(user);

        // Verify empty array
        assertEq(pendingPositions.length, 0, "Should have no pending positions");
    }

    // ========================================
    // Timestamp Tests
    // ========================================

    function test_completedAt_setWhenStatusBecomesCompleted() public {
        // Create position
        uint256 positionId = _createPosition(user);

        // Verify completedAt is 0 initially
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(position.completedAt, 0, "completedAt should be 0 initially");

        // Update to IN_PROGRESS
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);

        // Verify completedAt is still 0
        position = origin.getPosition(positionId);
        assertEq(position.completedAt, 0, "completedAt should remain 0 for IN_PROGRESS");

        // Update to COMPLETED
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.COMPLETED);

        // Verify completedAt is set
        position = origin.getPosition(positionId);
        assertEq(position.completedAt, block.timestamp, "completedAt should be set for COMPLETED");
    }

    function test_completedAt_setWhenStatusBecomesClosed() public {
        // Create position and update to CLOSED
        uint256 positionId = _createPosition(user);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.IN_PROGRESS);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.COMPLETED);
        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.UNWINDING);

        // Verify completedAt before CLOSED
        uint256 timestampBeforeClosed = block.timestamp;

        vm.prank(executor);
        origin.updatePositionStatus(positionId, LeverageLoopOrigin.Status.CLOSED);

        // Verify completedAt is updated to CLOSED timestamp
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);
        assertEq(position.completedAt, timestampBeforeClosed, "completedAt should be set for CLOSED");
    }
}
