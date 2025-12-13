// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../../src/LeverageLoopOrigin.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Mock WETH token for testing
contract MockWETH is ERC20 {
    constructor() ERC20("Wrapped Ether", "WETH") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @title LeverageLoopOrigin Unit Tests
contract LeverageLoopOriginTest is Test {
    LeverageLoopOrigin public origin;
    MockWETH public weth;

    address public user1 = address(0x1);
    address public user2 = address(0x2);

    // Test constants
    uint256 constant INITIAL_BALANCE = 100 ether;
    uint256 constant DEPOSIT_AMOUNT = 1 ether;
    uint256 constant VALID_LTV = 6666; // 66.66% ≈ 3x leverage
    uint256 constant VALID_SLIPPAGE = 100; // 1%

    // Events (copied from LeverageLoopOrigin for testing)
    event LoopInitiated(
        uint256 indexed positionId,
        address indexed user,
        uint256 amount,
        uint256 targetLTV,
        uint256 maxSlippage,
        uint256 timestamp
    );

    function setUp() public {
        // Deploy mock WETH
        weth = new MockWETH();

        // Deploy LeverageLoopOrigin contract
        origin = new LeverageLoopOrigin(address(weth));

        // Mint WETH to test users
        weth.mint(user1, INITIAL_BALANCE);
        weth.mint(user2, INITIAL_BALANCE);

        // Label addresses for better trace output
        vm.label(user1, "User1");
        vm.label(user2, "User2");
        vm.label(address(origin), "LeverageLoopOrigin");
        vm.label(address(weth), "WETH");
    }

    // ========================================
    // Valid Position Creation Tests
    // ========================================

    function test_initiateLoop_createsPositionWithCorrectData() public {
        vm.startPrank(user1);

        // Approve Origin contract to spend WETH
        weth.approve(address(origin), DEPOSIT_AMOUNT);

        // Initiate loop
        uint256 positionId = origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);

        // Get position data
        LeverageLoopOrigin.Position memory position = origin.getPosition(positionId);

        // Assert position data is correct
        assertEq(positionId, 1, "Position ID should be 1");
        assertEq(position.positionId, 1, "Position struct positionId should be 1");
        assertEq(position.owner, user1, "Owner should be user1");
        assertEq(uint8(position.status), uint8(LeverageLoopOrigin.Status.PENDING), "Status should be PENDING");
        assertEq(
            uint8(position.failureReason), uint8(LeverageLoopOrigin.FailureReason.NONE), "FailureReason should be NONE"
        );
        assertEq(position.initialDeposit, DEPOSIT_AMOUNT, "Initial deposit should match");
        assertEq(position.targetLTV, VALID_LTV, "Target LTV should match");
        assertEq(position.achievedLTV, 0, "Achieved LTV should be 0");
        assertEq(position.maxSlippage, VALID_SLIPPAGE, "Max slippage should match");
        assertEq(position.totalSupplied, 0, "Total supplied should be 0");
        assertEq(position.totalBorrowed, 0, "Total borrowed should be 0");
        assertEq(position.currentIteration, 0, "Current iteration should be 0");
        assertEq(position.totalIterations, 0, "Total iterations should be 0");
        assertEq(position.healthFactor, 0, "Health factor should be 0");
        assertEq(position.createdAt, block.timestamp, "Created at should be current timestamp");
        assertEq(position.completedAt, 0, "Completed at should be 0");

        vm.stopPrank();
    }

    function test_initiateLoop_incrementsPositionId() public {
        vm.startPrank(user1);

        // Approve Origin contract to spend WETH
        weth.approve(address(origin), INITIAL_BALANCE);

        // Create first position
        uint256 positionId1 = origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);

        // Create second position
        uint256 positionId2 = origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);

        // Assert IDs increment
        assertEq(positionId1, 1, "First position ID should be 1");
        assertEq(positionId2, 2, "Second position ID should be 2");

        vm.stopPrank();
    }

    function test_initiateLoop_transfersWETH() public {
        vm.startPrank(user1);

        // Record balances before
        uint256 userBalanceBefore = weth.balanceOf(user1);
        uint256 contractBalanceBefore = weth.balanceOf(address(origin));

        // Approve and initiate loop
        weth.approve(address(origin), DEPOSIT_AMOUNT);
        origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);

        // Record balances after
        uint256 userBalanceAfter = weth.balanceOf(user1);
        uint256 contractBalanceAfter = weth.balanceOf(address(origin));

        // Assert WETH transferred
        assertEq(userBalanceBefore - userBalanceAfter, DEPOSIT_AMOUNT, "User balance should decrease by deposit amount");
        assertEq(
            contractBalanceAfter - contractBalanceBefore,
            DEPOSIT_AMOUNT,
            "Contract balance should increase by deposit amount"
        );

        vm.stopPrank();
    }

    // ========================================
    // Parameter Validation Tests
    // ========================================

    function test_initiateLoop_revertsWhenAmountIsZero() public {
        vm.startPrank(user1);

        vm.expectRevert(LeverageLoopOrigin.InvalidAmount.selector);
        origin.initiateLoop(0, VALID_LTV, VALID_SLIPPAGE);

        vm.stopPrank();
    }

    function test_initiateLoop_revertsWhenLTVTooLow() public {
        vm.startPrank(user1);

        weth.approve(address(origin), DEPOSIT_AMOUNT);

        vm.expectRevert(abi.encodeWithSelector(LeverageLoopOrigin.InvalidLTV.selector, 4999, 5000, 8000));
        origin.initiateLoop(DEPOSIT_AMOUNT, 4999, VALID_SLIPPAGE);

        vm.stopPrank();
    }

    function test_initiateLoop_revertsWhenLTVTooHigh() public {
        vm.startPrank(user1);

        weth.approve(address(origin), DEPOSIT_AMOUNT);

        vm.expectRevert(abi.encodeWithSelector(LeverageLoopOrigin.InvalidLTV.selector, 8001, 5000, 8000));
        origin.initiateLoop(DEPOSIT_AMOUNT, 8001, VALID_SLIPPAGE);

        vm.stopPrank();
    }

    function test_initiateLoop_revertsWhenSlippageTooHigh() public {
        vm.startPrank(user1);

        weth.approve(address(origin), DEPOSIT_AMOUNT);

        vm.expectRevert(abi.encodeWithSelector(LeverageLoopOrigin.InvalidSlippage.selector, 1001, 1000));
        origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, 1001);

        vm.stopPrank();
    }

    function test_initiateLoop_acceptsMinLTV() public {
        vm.startPrank(user1);

        weth.approve(address(origin), DEPOSIT_AMOUNT);
        uint256 positionId = origin.initiateLoop(DEPOSIT_AMOUNT, 5000, VALID_SLIPPAGE);

        assertEq(positionId, 1, "Should accept LTV of 5000");

        vm.stopPrank();
    }

    function test_initiateLoop_acceptsMaxLTV() public {
        vm.startPrank(user1);

        weth.approve(address(origin), DEPOSIT_AMOUNT);
        uint256 positionId = origin.initiateLoop(DEPOSIT_AMOUNT, 8000, VALID_SLIPPAGE);

        assertEq(positionId, 1, "Should accept LTV of 8000");

        vm.stopPrank();
    }

    function test_initiateLoop_acceptsMaxSlippage() public {
        vm.startPrank(user1);

        weth.approve(address(origin), DEPOSIT_AMOUNT);
        uint256 positionId = origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, 1000);

        assertEq(positionId, 1, "Should accept slippage of 1000");

        vm.stopPrank();
    }

    function test_initiateLoop_revertsWhenInsufficientAllowance() public {
        vm.startPrank(user1);

        // Do not approve WETH

        // Expect ERC20 transfer failure (InsufficientAllowance)
        vm.expectRevert();
        origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);

        vm.stopPrank();
    }

    // ========================================
    // Event Emission Tests
    // ========================================

    function test_initiateLoop_emitsLoopInitiatedEvent() public {
        vm.startPrank(user1);

        weth.approve(address(origin), DEPOSIT_AMOUNT);

        // Expect LoopInitiated event
        vm.expectEmit(true, true, false, true);
        emit LoopInitiated(1, user1, DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE, block.timestamp);

        origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);

        vm.stopPrank();
    }

    // ========================================
    // Access Control Tests
    // ========================================

    function test_getPosition_revertsForNonexistentPosition() public {
        vm.expectRevert(abi.encodeWithSelector(LeverageLoopOrigin.PositionNotFound.selector, 999));
        origin.getPosition(999);
    }

    function test_getUserPositions_returnsEmptyArrayForNewUser() public {
        uint256[] memory positions = origin.getUserPositions(address(0x123));
        assertEq(positions.length, 0, "Should return empty array for new user");
    }

    function test_getUserPositions_returnsAllUserPositions() public {
        vm.startPrank(user1);

        // Approve WETH for multiple positions
        weth.approve(address(origin), INITIAL_BALANCE);

        // Create 3 positions
        uint256 pos1 = origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);
        uint256 pos2 = origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);
        uint256 pos3 = origin.initiateLoop(DEPOSIT_AMOUNT, VALID_LTV, VALID_SLIPPAGE);

        // Get user positions
        uint256[] memory positions = origin.getUserPositions(user1);

        // Assert all positions returned
        assertEq(positions.length, 3, "Should return 3 positions");
        assertEq(positions[0], pos1, "First position should be pos1");
        assertEq(positions[1], pos2, "Second position should be pos2");
        assertEq(positions[2], pos3, "Third position should be pos3");

        vm.stopPrank();
    }
}
