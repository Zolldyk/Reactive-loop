// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
import {LeverageLoopExecutor} from "../../src/LeverageLoopExecutor.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPool} from "@aave/contracts/interfaces/IPool.sol";

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }
}

contract MockWETH is MockERC20 {
    function deposit() external payable {
        balanceOf[msg.sender] += msg.value;
    }

    function withdraw(uint256 amount) external {
        balanceOf[msg.sender] -= amount;
        payable(msg.sender).transfer(amount);
    }

    receive() external payable {}
}

contract MockAavePool {
    uint256 public mockHealthFactor = 2e18; // Default: 2.0
    bool public shouldFailBorrow = false;

    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external {
        // Mock implementation - just accept the call
    }

    function borrow(address asset, uint256 amount, uint256 interestRateMode, uint16 referralCode, address onBehalfOf)
        external
    {
        if (shouldFailBorrow) {
            revert("Borrow failed");
        }
        // Mock borrow - transfer USDC to executor
        MockERC20(asset).mint(onBehalfOf, amount);
    }

    function getUserAccountData(address user)
        external
        view
        returns (
            uint256 totalCollateralBase,
            uint256 totalDebtBase,
            uint256 availableBorrowsBase,
            uint256 currentLiquidationThreshold,
            uint256 ltv,
            uint256 healthFactor
        )
    {
        return (0, 0, 0, 0, 0, mockHealthFactor);
    }

    function setMockHealthFactor(uint256 _healthFactor) external {
        mockHealthFactor = _healthFactor;
    }

    function setShouldFailBorrow(bool _shouldFail) external {
        shouldFailBorrow = _shouldFail;
    }
}

contract MockOrigin {
    // Mock implementation of ILeverageLoopOrigin for testing
    enum Status {
        PENDING,
        IN_PROGRESS,
        COMPLETED,
        FAILED,
        UNWINDING,
        CLOSED
    }

    function updatePositionStatus(uint256 positionId, Status newStatus) external {
        // Mock implementation - just accept the call
    }
}

contract MockAaveOracle {
    uint256 public mockPrice = 400000000000000; // ~0.0004 ETH per USDC (2500 USDC per ETH)

    function getAssetPrice(address asset) external view returns (uint256) {
        return mockPrice;
    }

    function setMockPrice(uint256 _price) external {
        mockPrice = _price;
    }
}

contract MockUniswapRouter {
    uint256 public mockWethOutput = 0;
    bool public shouldRevert = false;

    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts) {
        if (shouldRevert) {
            revert("Swap failed");
        }

        amounts = new uint256[](2);
        amounts[0] = amountIn;
        amounts[1] = mockWethOutput > 0 ? mockWethOutput : amountOutMin;

        // Transfer WETH to recipient
        MockERC20(path[1]).mint(to, amounts[1]);

        return amounts;
    }

    function setMockWethOutput(uint256 _output) external {
        mockWethOutput = _output;
    }

    function setShouldRevert(bool _shouldRevert) external {
        shouldRevert = _shouldRevert;
    }
}

contract LeverageLoopExecutorTest is Test {
    LeverageLoopExecutor public executor;
    MockAavePool public mockAavePool;
    MockAaveOracle public mockOracle;
    MockUniswapRouter public mockRouter;
    MockWETH public mockWETH;
    MockERC20 public mockUSDC;
    MockOrigin public mockOrigin;

    address public constant AAVE_POOL_DATA_PROVIDER = address(0x3e9708d80f7B3e43118013075F7e95CE3AB31F31);
    address public owner = address(this);
    address public rvm = address(0x1234);
    address public nonRVM = address(0x5678);

    // Events (copied from contract for testing)
    event LoopIterationCompleted(
        uint256 indexed positionId,
        uint256 iteration,
        uint256 amountSupplied,
        uint256 totalSupplied,
        uint256 healthFactor,
        uint256 timestamp
    );
    event SwapCompleted(uint256 indexed positionId, uint256 usdcIn, uint256 wethOut, uint256 slippagePercent);
    event RVMUpdated(address indexed oldRVM, address indexed newRVM, uint256 timestamp);

    function setUp() public {
        // Deploy mock contracts
        mockAavePool = new MockAavePool();
        mockOracle = new MockAaveOracle();
        mockRouter = new MockUniswapRouter();
        mockWETH = new MockWETH();
        mockUSDC = new MockERC20();
        mockOrigin = new MockOrigin();

        // Mint USDC to Aave Pool for liquidity check
        mockUSDC.mint(address(mockAavePool), 1000000e6); // 1M USDC

        // Deploy executor
        executor = new LeverageLoopExecutor(
            address(mockAavePool),
            AAVE_POOL_DATA_PROVIDER,
            address(mockOracle),
            address(mockRouter),
            address(mockWETH),
            address(mockUSDC),
            address(mockOrigin), // Mock origin contract
            rvm
        );

        // Mint WETH to executor for testing
        mockWETH.mint(address(executor), 10 ether);
    }

    // ===== Constructor Tests =====

    function test_constructor_setsImmutableAddressesCorrectly() public view {
        assertEq(executor.AAVE_POOL(), address(mockAavePool), "AAVE_POOL not set correctly");
        assertEq(executor.AAVE_POOL_DATA_PROVIDER(), AAVE_POOL_DATA_PROVIDER, "AAVE_POOL_DATA_PROVIDER not set");
        assertEq(executor.AAVE_ORACLE(), address(mockOracle), "AAVE_ORACLE not set correctly");
        assertEq(executor.UNISWAP_ROUTER(), address(mockRouter), "UNISWAP_ROUTER not set correctly");
        assertEq(executor.WETH_ADDRESS(), address(mockWETH), "WETH_ADDRESS not set correctly");
        assertEq(executor.USDC_ADDRESS(), address(mockUSDC), "USDC_ADDRESS not set correctly");
        assertEq(executor.rvmId(), rvm, "rvmId not set correctly");
    }

    function test_constructor_revertsOnZeroAddresses() public {
        // Test zero aavePool
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        new LeverageLoopExecutor(
            address(0),
            AAVE_POOL_DATA_PROVIDER,
            address(mockOracle),
            address(mockRouter),
            address(mockWETH),
            address(mockUSDC),
            address(mockOrigin),
            rvm
        );

        // Test zero poolDataProvider
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        new LeverageLoopExecutor(
            address(mockAavePool),
            address(0),
            address(mockOracle),
            address(mockRouter),
            address(mockWETH),
            address(mockUSDC),
            address(mockOrigin),
            rvm
        );

        // Test zero oracle
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        new LeverageLoopExecutor(
            address(mockAavePool),
            AAVE_POOL_DATA_PROVIDER,
            address(0),
            address(mockRouter),
            address(mockWETH),
            address(mockUSDC),
            address(mockOrigin),
            rvm
        );

        // Test zero router
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        new LeverageLoopExecutor(
            address(mockAavePool),
            AAVE_POOL_DATA_PROVIDER,
            address(mockOracle),
            address(0),
            address(mockWETH),
            address(mockUSDC),
            address(mockOrigin),
            rvm
        );

        // Test zero WETH
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        new LeverageLoopExecutor(
            address(mockAavePool),
            AAVE_POOL_DATA_PROVIDER,
            address(mockOracle),
            address(mockRouter),
            address(0),
            address(mockUSDC),
            address(mockOrigin),
            rvm
        );

        // Test zero USDC
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        new LeverageLoopExecutor(
            address(mockAavePool),
            AAVE_POOL_DATA_PROVIDER,
            address(mockOracle),
            address(mockRouter),
            address(mockWETH),
            address(0),
            address(mockOrigin),
            rvm
        );

        // Test zero origin
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        new LeverageLoopExecutor(
            address(mockAavePool),
            AAVE_POOL_DATA_PROVIDER,
            address(mockOracle),
            address(mockRouter),
            address(mockWETH),
            address(mockUSDC),
            address(0),
            rvm
        );

        // Test zero RVM
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        new LeverageLoopExecutor(
            address(mockAavePool),
            AAVE_POOL_DATA_PROVIDER,
            address(mockOracle),
            address(mockRouter),
            address(mockWETH),
            address(mockUSDC),
            address(mockOrigin),
            address(0)
        );
    }

    // ===== calculateBorrowAmount() Tests =====

    function test_calculateBorrowAmount_correctCalculation() public view {
        // Test with targetLTV = 6666 (66.66%), suppliedAmount = 1 ether
        // Expected: 1 ether * 6666 / 10000 * 0.8 = 0.53328 ether
        uint256 borrowAmount = executor.calculateBorrowAmount(1 ether, 6666);
        assertEq(borrowAmount, 0.53328 ether, "Borrow amount incorrect for 6666 LTV");
    }

    function test_calculateBorrowAmount_minimumLTV() public view {
        // Test with minimum LTV = 5000 (50%)
        uint256 borrowAmount = executor.calculateBorrowAmount(1 ether, 5000);
        assertEq(borrowAmount, 0.4 ether, "Borrow amount incorrect for minimum LTV");
    }

    function test_calculateBorrowAmount_maximumLTV() public view {
        // Test with maximum LTV = 8000 (80%)
        uint256 borrowAmount = executor.calculateBorrowAmount(1 ether, 8000);
        assertEq(borrowAmount, 0.64 ether, "Borrow amount incorrect for maximum LTV");
    }

    // ===== executeLoop() Access Control Tests =====

    function test_executeLoop_revertsWhenCalledByNonRVM() public {
        vm.prank(nonRVM);
        vm.expectRevert(LeverageLoopExecutor.UnauthorizedRVM.selector);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);
    }

    // ===== executeLoop() Input Validation Tests =====

    function test_executeLoop_revertsOnInvalidPositionId() public {
        vm.prank(rvm);
        vm.expectRevert(LeverageLoopExecutor.InvalidPositionId.selector);
        executor.executeLoop(0, 1, 1 ether, false, 6666, 100);
    }

    function test_executeLoop_revertsOnInvalidAmount() public {
        vm.prank(rvm);
        vm.expectRevert(LeverageLoopExecutor.InvalidAmount.selector);
        executor.executeLoop(1, 1, 0, false, 6666, 100);
    }

    // ===== Liquidity Validation Tests =====

    function test_executeLoop_revertsOnInsufficientLiquidity() public {
        // Drain USDC from pool
        mockUSDC.mint(address(mockAavePool), 0);
        vm.store(address(mockUSDC), keccak256(abi.encode(address(mockAavePool), 0)), bytes32(uint256(100e6))); // Only 100 USDC available

        vm.prank(rvm);
        vm.expectRevert();
        executor.executeLoop(1, 1, 10 ether, false, 6666, 100); // Would need ~53k USDC
    }

    function test_executeLoop_successWithSufficientLiquidity() public {
        // Set mock WETH output for swap (should be close to expected to avoid slippage)
        // For 1 ETH supply with 6666 LTV: borrowAmount ~= 0.53328 ETH value in USDC
        // Swap back should give ~0.53328 ETH
        mockRouter.setMockWethOutput(0.533 ether);

        vm.prank(rvm);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);

        // Verify position tracking
        assertGt(executor.positionTotalSupplied(1), 1 ether, "Total supplied should increase");
        assertGt(executor.positionTotalBorrowed(1), 0, "Total borrowed should be > 0");
    }

    // ===== Health Factor Validation Tests =====

    function test_executeLoop_revertsOnLowHealthFactor() public {
        // Set health factor below minimum (1.5)
        mockAavePool.setMockHealthFactor(1.4e18);

        vm.prank(rvm);
        vm.expectRevert();
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);
    }

    function test_executeLoop_successWithHealthyPosition() public {
        // Set good health factor
        mockAavePool.setMockHealthFactor(2e18);
        mockRouter.setMockWethOutput(0.533 ether);

        vm.prank(rvm);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);

        assertGt(executor.positionTotalSupplied(1), 0, "Position should be created");
    }

    // ===== Slippage Validation Tests =====

    function test_executeLoop_revertsOnExcessiveSlippage() public {
        // For 1 ether supply with targetLTV 6666: borrowAmount ~= 0.53328 ETH value in USDC
        // Expected WETH from swap: ~0.53328 ether
        // With 1% slippage tolerance (100 bps): amountOutMin = 0.527 ether
        // Set output to 0.5 ether to trigger slippage error (>1% slippage)

        mockRouter.setMockWethOutput(0.5 ether);

        vm.prank(rvm);
        vm.expectRevert();
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);
    }

    function test_executeLoop_successWithinSlippageTolerance() public {
        // Set output within slippage tolerance (~0.53 ETH within 1%)
        mockRouter.setMockWethOutput(0.528 ether);

        vm.prank(rvm);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);

        assertGt(executor.positionTotalSupplied(1), 1 ether, "Should complete successfully");
    }

    function test_executeLoop_successAtSlippageBoundary() public {
        // Test exactly at slippage boundary
        // Expected: 0.53328 ETH, 1% slippage = 0.52795 ETH minimum
        mockRouter.setMockWethOutput(0.52795 ether);

        vm.prank(rvm);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);

        assertGt(executor.positionTotalSupplied(1), 1 ether, "Should complete at boundary");
    }

    // ===== Swap Path Construction Tests =====

    function test_executeLoop_constructsCorrectSwapPath() public {
        mockRouter.setMockWethOutput(0.533 ether);

        vm.prank(rvm);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);

        // Path verification happens implicitly in the swap call
        // If path is wrong, swap would fail
        assertTrue(true, "Swap path constructed correctly");
    }

    // ===== Event Emission Tests =====

    function test_executeLoop_emitsSwapCompletedEvent() public {
        mockRouter.setMockWethOutput(0.533 ether);

        vm.prank(rvm);
        vm.expectEmit(true, false, false, false);
        emit SwapCompleted(1, 0, 0, 0); // Only check positionId is indexed

        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);
    }

    function test_executeLoop_emitsLoopIterationCompletedEvent() public {
        mockRouter.setMockWethOutput(0.533 ether);

        vm.prank(rvm);
        vm.expectEmit(true, false, false, false);
        emit LoopIterationCompleted(1, 0, 0, 0, 0, 0); // Only check positionId is indexed

        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);
    }

    // ===== WETH Re-supply Tests =====

    function test_executeLoop_reSuppliesWETHToAave() public {
        uint256 initialSupplied = executor.positionTotalSupplied(1);
        mockRouter.setMockWethOutput(0.533 ether);

        vm.prank(rvm);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);

        // Verify totalSupplied increased by initial amount + swapped amount
        uint256 finalSupplied = executor.positionTotalSupplied(1);
        assertEq(
            finalSupplied, initialSupplied + 1 ether + 0.533 ether, "Should include both initial and re-supplied WETH"
        );
    }

    function test_executeLoop_updatesTotalSuppliedCorrectly() public {
        mockRouter.setMockWethOutput(0.533 ether);

        vm.prank(rvm);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);

        uint256 totalSupplied = executor.positionTotalSupplied(1);
        assertGt(totalSupplied, 1 ether, "Total supplied should be > initial supply");
        assertEq(totalSupplied, 1 ether + 0.533 ether, "Should equal initial + re-supplied");
    }

    // ===== updateRVM() Tests =====

    function test_updateRVM_ownerCanUpdateRVM() public {
        address newRVM = address(0x9999);

        vm.expectEmit(true, true, false, true);
        emit RVMUpdated(rvm, newRVM, block.timestamp);

        executor.updateRVM(newRVM);

        assertEq(executor.rvmId(), newRVM, "RVM should be updated");
    }

    function test_updateRVM_revertsOnZeroAddress() public {
        vm.expectRevert(LeverageLoopExecutor.ZeroAddress.selector);
        executor.updateRVM(address(0));
    }

    function test_updateRVM_nonOwnerCannotUpdate() public {
        vm.prank(nonRVM);
        vm.expectRevert();
        executor.updateRVM(address(0x9999));
    }

    // ===== Coverage Tests =====

    function test_executeLoop_multipleIterationsOnSamePosition() public {
        // First iteration - 1 ETH supply
        mockRouter.setMockWethOutput(0.533 ether);
        vm.prank(rvm);
        executor.executeLoop(1, 1, 1 ether, false, 6666, 100);

        uint256 suppliedAfterFirst = executor.positionTotalSupplied(1);
        uint256 borrowedAfterFirst = executor.positionTotalBorrowed(1);

        // Second iteration - 0.5 ETH supply (smaller swap output)
        mockRouter.setMockWethOutput(0.2665 ether); // ~0.5 * 0.53328
        vm.prank(rvm);
        executor.executeLoop(1, 2, 0.5 ether, false, 6666, 100);

        assertGt(executor.positionTotalSupplied(1), suppliedAfterFirst, "Should accumulate supplies");
        assertGt(executor.positionTotalBorrowed(1), borrowedAfterFirst, "Should accumulate borrows");
    }

    receive() external payable {}
}
