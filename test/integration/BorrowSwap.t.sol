// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
import {Vm} from "forge-std/Vm.sol";
import {LeverageLoopExecutor} from "../../src/LeverageLoopExecutor.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPool} from "@aave/contracts/interfaces/IPool.sol";
import {IWETH} from "@aave/contracts/misc/interfaces/IWETH.sol";

/**
 * @notice Interface for Aave PoolDataProvider (minimal needed functions)
 */
interface IPoolDataProvider {
    function getReserveTokensAddresses(address asset)
        external
        view
        returns (address aTokenAddress, address stableDebtTokenAddress, address variableDebtTokenAddress);
}

/**
 * @title BorrowSwapIntegrationTest
 * @notice Integration tests for LeverageLoopExecutor borrow and swap operations
 * @dev Tests full loop iteration: supply → borrow → swap → re-supply on forked Sepolia
 */
contract BorrowSwapIntegrationTest is Test {
    LeverageLoopExecutor public executor;

    // Real Sepolia addresses
    address public constant AAVE_POOL = 0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951;
    address public constant AAVE_POOL_DATA_PROVIDER = 0x3e9708d80f7B3e43118013075F7e95CE3AB31F31;
    address public constant AAVE_ORACLE = 0x2da88497588bf89281816106C7259e31AF45a663;
    address public constant UNISWAP_ROUTER = 0xC532a74256D3Db42D0Bf7a0400fEFDbad7694008;
    address public constant WETH_ADDRESS = 0x7b79995e5f793A07Bc00c21412e50Ecae098E7f9;
    address public constant USDC_ADDRESS = 0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8;

    address public rvm = address(0x1234);
    address public owner = address(this);

    // Whale addresses for token funding
    address public constant WETH_WHALE = 0x1234567890123456789012345678901234567890;

    function setUp() public {
        // Fork Sepolia testnet
        string memory sepoliaRpcUrl = vm.envOr("SEPOLIA_RPC_URL", string("https://rpc.sepolia.org"));

        // Create fork (will skip if RPC URL is not available)
        try vm.createSelectFork(sepoliaRpcUrl) {
            console.log("Forked Sepolia testnet");
        } catch {
            console.log("Warning: Could not fork Sepolia - skipping integration tests");
            return;
        }

        // Deploy executor with real Aave and Uniswap addresses
        executor = new LeverageLoopExecutor(
            AAVE_POOL,
            AAVE_POOL_DATA_PROVIDER,
            AAVE_ORACLE,
            UNISWAP_ROUTER,
            WETH_ADDRESS,
            USDC_ADDRESS,
            makeAddr("mockOrigin"), // Mock origin for integration test
            rvm
        );
    }

    /**
     * @notice Integration test for complete loop: supply, borrow, swap, re-supply
     * @dev Tests actual Aave borrow and Uniswap swap with real contracts
     */
    function test_integration_fullLoopIteration() public {
        // Skip if not on a fork
        try vm.activeFork() returns (uint256) {
            // We're on a fork, continue
        } catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 supplyAmount = 1 ether;
        uint256 targetLTV = 6666; // 66.66%
        uint256 maxSlippage = 100; // 1%

        // Fund executor with ETH and wrap to WETH
        vm.deal(address(executor), supplyAmount);
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: supplyAmount}();

        // Get initial balances
        address aTokenWETH = _getATokenAddress(WETH_ADDRESS);
        uint256 initialATokenBalance = IERC20(aTokenWETH).balanceOf(address(executor));
        uint256 initialUSDCBalance = IERC20(USDC_ADDRESS).balanceOf(address(executor));

        // Record logs
        vm.recordLogs();

        // Execute full loop iteration
        vm.prank(rvm);
        executor.executeLoop(1, 1, supplyAmount, false, targetLTV, maxSlippage);

        // Verify position tracking
        uint256 totalSupplied = executor.positionTotalSupplied(1);
        uint256 totalBorrowed = executor.positionTotalBorrowed(1);

        console.log("Total Supplied:", totalSupplied);
        console.log("Total Borrowed:", totalBorrowed);

        // Verify supplied amount increased (initial + re-supplied WETH from swap)
        assertGt(totalSupplied, supplyAmount, "Total supplied should be > initial supply");

        // Verify borrow occurred
        assertGt(totalBorrowed, 0, "Total borrowed should be > 0");

        // Verify aToken balance increased (should be > initial supply)
        uint256 finalATokenBalance = IERC20(aTokenWETH).balanceOf(address(executor));
        assertGt(
            finalATokenBalance, initialATokenBalance + supplyAmount, "aToken balance should increase beyond initial"
        );

        // Verify USDC was borrowed and swapped (balance should be back to ~0 or low)
        uint256 finalUSDCBalance = IERC20(USDC_ADDRESS).balanceOf(address(executor));
        console.log("Final USDC Balance:", finalUSDCBalance);
        // USDC balance should be minimal (borrowed and swapped)
        assertLt(finalUSDCBalance, totalBorrowed, "USDC should have been swapped");

        // Verify health factor is healthy
        (,,,,, uint256 healthFactor) = IPool(AAVE_POOL).getUserAccountData(address(executor));
        console.log("Health Factor:", healthFactor);
        assertGe(healthFactor, 1.5e18, "Health factor should be >= 1.5");

        // Verify events were emitted
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool swapCompletedFound = false;
        bool loopIterationFound = false;

        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == keccak256("SwapCompleted(uint256,uint256,uint256,uint256)")) {
                swapCompletedFound = true;
            }
            if (
                logs[i].topics[0]
                    == keccak256("LoopIterationCompleted(uint256,uint256,uint256,uint256,uint256,uint256)")
            ) {
                loopIterationFound = true;
            }
        }

        assertTrue(swapCompletedFound, "SwapCompleted event should be emitted");
        assertTrue(loopIterationFound, "LoopIterationCompleted event should be emitted");
    }

    /**
     * @notice Test actual Aave borrow operation
     * @dev Verifies USDC balance increases after borrow
     */
    function test_integration_aaveBorrow() public {
        try vm.activeFork() returns (uint256) {}
        catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 supplyAmount = 1 ether;
        uint256 targetLTV = 5000; // 50% for safer test
        uint256 maxSlippage = 100;

        // Setup
        vm.deal(address(executor), supplyAmount);
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: supplyAmount}();

        uint256 initialUSDCBalance = IERC20(USDC_ADDRESS).balanceOf(address(executor));

        // Execute loop
        vm.prank(rvm);
        executor.executeLoop(1, 1, supplyAmount, false, targetLTV, maxSlippage);

        // Verify USDC was borrowed (even if swapped, the borrow happened)
        uint256 totalBorrowed = executor.positionTotalBorrowed(1);
        assertGt(totalBorrowed, 0, "Should have borrowed USDC");

        console.log("Borrowed USDC amount:", totalBorrowed);
    }

    /**
     * @notice Test actual Uniswap swap operation
     * @dev Verifies WETH is received from USDC swap
     */
    function test_integration_uniswapSwap() public {
        try vm.activeFork() returns (uint256) {}
        catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 supplyAmount = 1 ether;
        uint256 targetLTV = 6666;
        uint256 maxSlippage = 500; // 5% to account for testnet slippage

        // Setup
        vm.deal(address(executor), supplyAmount);
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: supplyAmount}();

        uint256 initialSupplied = executor.positionTotalSupplied(1);

        // Execute loop
        vm.prank(rvm);
        executor.executeLoop(1, 1, supplyAmount, false, targetLTV, maxSlippage);

        // Verify WETH was received from swap (totalSupplied > initial supply)
        uint256 finalSupplied = executor.positionTotalSupplied(1);
        uint256 wethFromSwap = finalSupplied - supplyAmount;

        console.log("WETH received from swap:", wethFromSwap);
        assertGt(wethFromSwap, 0, "Should have received WETH from swap");
    }

    /**
     * @notice Test slippage is within tolerance
     * @dev Verifies actual slippage doesn't exceed maxSlippage parameter
     */
    function test_integration_slippageWithinTolerance() public {
        try vm.activeFork() returns (uint256) {}
        catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 supplyAmount = 1 ether;
        uint256 targetLTV = 6666;
        uint256 maxSlippage = 1000; // 10% tolerance for testnet

        // Setup
        vm.deal(address(executor), supplyAmount);
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: supplyAmount}();

        // This should succeed without reverting
        vm.prank(rvm);
        executor.executeLoop(1, 1, supplyAmount, false, targetLTV, maxSlippage);

        // If we got here, slippage was within tolerance
        assertTrue(true, "Swap completed within slippage tolerance");
    }

    /**
     * @notice Test WETH re-supply after swap
     * @dev Verifies received WETH is immediately re-supplied to Aave
     */
    function test_integration_wethReSupply() public {
        try vm.activeFork() returns (uint256) {}
        catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 supplyAmount = 1 ether;
        uint256 targetLTV = 6666;
        uint256 maxSlippage = 500;

        // Setup
        vm.deal(address(executor), supplyAmount);
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: supplyAmount}();

        address aTokenWETH = _getATokenAddress(WETH_ADDRESS);
        uint256 initialATokenBalance = IERC20(aTokenWETH).balanceOf(address(executor));

        // Execute loop
        vm.prank(rvm);
        executor.executeLoop(1, 1, supplyAmount, false, targetLTV, maxSlippage);

        // Verify aToken balance increased by more than just the initial supply
        uint256 finalATokenBalance = IERC20(aTokenWETH).balanceOf(address(executor));
        uint256 aTokenIncrease = finalATokenBalance - initialATokenBalance;

        console.log("aToken increase:", aTokenIncrease);
        console.log("Initial supply:", supplyAmount);

        // aToken increase should be > initial supply (includes re-supplied WETH)
        assertGt(aTokenIncrease, supplyAmount, "aToken increase should include re-supplied WETH");
    }

    /**
     * @notice Test health factor remains >= 1.5 throughout loop
     * @dev Checks health factor after supply, borrow, and re-supply
     */
    function test_integration_healthFactorMaintained() public {
        try vm.activeFork() returns (uint256) {}
        catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 supplyAmount = 1 ether;
        uint256 targetLTV = 6666;
        uint256 maxSlippage = 500;

        // Setup
        vm.deal(address(executor), supplyAmount);
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: supplyAmount}();

        // Execute loop
        vm.prank(rvm);
        executor.executeLoop(1, 1, supplyAmount, false, targetLTV, maxSlippage);

        // Check final health factor
        (,,,,, uint256 healthFactor) = IPool(AAVE_POOL).getUserAccountData(address(executor));

        console.log("Final Health Factor:", healthFactor);

        // Health factor should be >= 1.5e18
        assertGe(healthFactor, 1.5e18, "Health factor should be >= 1.5");

        // Log for verification
        if (healthFactor >= 2e18) {
            console.log("Health factor is very healthy (>= 2.0)");
        }
    }

    /**
     * @notice Test multiple iterations accumulate correctly
     * @dev Verifies position state updates correctly across iterations
     */
    function test_integration_multipleIterations() public {
        try vm.activeFork() returns (uint256) {}
        catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 firstSupply = 1 ether;
        uint256 secondSupply = 0.5 ether;
        uint256 targetLTV = 5000; // Conservative for multiple iterations
        uint256 maxSlippage = 500;

        // Setup with enough ETH for both iterations
        vm.deal(address(executor), 2 ether);
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: 2 ether}();

        // First iteration
        vm.prank(rvm);
        executor.executeLoop(1, 1, firstSupply, false, targetLTV, maxSlippage);

        uint256 suppliedAfterFirst = executor.positionTotalSupplied(1);
        uint256 borrowedAfterFirst = executor.positionTotalBorrowed(1);

        console.log("After iteration 1 - Supplied:", suppliedAfterFirst, "Borrowed:", borrowedAfterFirst);

        // Second iteration
        vm.prank(rvm);
        executor.executeLoop(1, 2, secondSupply, false, targetLTV, maxSlippage);

        uint256 suppliedAfterSecond = executor.positionTotalSupplied(1);
        uint256 borrowedAfterSecond = executor.positionTotalBorrowed(1);

        console.log("After iteration 2 - Supplied:", suppliedAfterSecond, "Borrowed:", borrowedAfterSecond);

        // Verify accumulation
        assertGt(suppliedAfterSecond, suppliedAfterFirst, "Supplied should accumulate");
        assertGt(borrowedAfterSecond, borrowedAfterFirst, "Borrowed should accumulate");

        // Verify health factor still healthy
        (,,,,, uint256 healthFactor) = IPool(AAVE_POOL).getUserAccountData(address(executor));
        assertGe(healthFactor, 1.5e18, "Health factor should remain >= 1.5 after multiple iterations");
    }

    /**
     * @notice Helper function to get aToken address for a given asset
     */
    function _getATokenAddress(address asset) internal view returns (address) {
        (address aTokenAddress,,) = IPoolDataProvider(AAVE_POOL_DATA_PROVIDER).getReserveTokensAddresses(asset);
        return aTokenAddress;
    }

    receive() external payable {}
}
