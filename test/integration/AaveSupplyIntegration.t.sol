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
 * @title AaveSupplyIntegrationTest
 * @notice Integration tests for LeverageLoopExecutor with real Aave V3 contracts on forked Sepolia
 * @dev These tests fork Sepolia testnet and interact with actual deployed Aave contracts
 */
contract AaveSupplyIntegrationTest is Test {
    LeverageLoopExecutor public executor;

    // Real Sepolia addresses
    address public constant AAVE_POOL = 0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951;
    address public constant AAVE_POOL_DATA_PROVIDER = 0x3e9708d80f7B3e43118013075F7e95CE3AB31F31;
    address public constant WETH_ADDRESS = 0x7b79995e5f793A07Bc00c21412e50Ecae098E7f9;
    address public constant USDC_ADDRESS = 0x94a9D9AC8a22534E3FaCa9F4e7F2E2cf85d5E4C8;

    address public rvm = address(0x1234);
    address public owner = address(this);

    function setUp() public {
        // Fork Sepolia testnet
        // Note: You need to set SEPOLIA_RPC_URL in your .env file
        string memory sepoliaRpcUrl = vm.envOr("SEPOLIA_RPC_URL", string("https://rpc.sepolia.org"));

        // Create fork (will skip if RPC URL is not available)
        try vm.createSelectFork(sepoliaRpcUrl) {
            console.log("Forked Sepolia testnet");
        } catch {
            console.log("Warning: Could not fork Sepolia - using local mock");
            return;
        }

        // Real Aave Oracle and Uniswap Router addresses
        address AAVE_ORACLE = 0x2da88497588bf89281816106C7259e31AF45a663;
        address UNISWAP_ROUTER = 0xC532a74256D3Db42D0Bf7a0400fEFDbad7694008;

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
     * @notice Integration test for full Aave supply flow with real contracts
     * @dev Tests WETH supply to Aave V3, verifies aToken balance and health factor
     */
    function test_integration_aaveSupplyWithRealContracts() public {
        // Skip if not on a fork
        try vm.activeFork() returns (uint256) {
            // We're on a fork, continue
        } catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 supplyAmount = 1 ether;

        // Deal WETH to executor using vm.deal for ETH, then wrap it
        vm.deal(address(executor), supplyAmount);

        // Wrap ETH to WETH manually (since executor will do this in executeLoop)
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: supplyAmount}();

        // Verify WETH balance
        uint256 wethBalance = IERC20(WETH_ADDRESS).balanceOf(address(executor));
        assertGe(wethBalance, supplyAmount, "Executor should have WETH");

        // Get initial aToken address for WETH
        address aTokenAddress = _getATokenAddress(WETH_ADDRESS);
        uint256 initialATokenBalance = IERC20(aTokenAddress).balanceOf(address(executor));

        // Record logs to capture Aave's Supply event
        vm.recordLogs();

        // Execute loop - full iteration with borrow and swap
        vm.prank(rvm);
        executor.executeLoop(1, 1, supplyAmount, false, 5000, 500); // 50% LTV, 5% slippage for testnet

        // Verify Aave's Supply event was emitted
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool supplyEventFound = false;

        for (uint256 i = 0; i < logs.length; i++) {
            // Aave Supply event signature: Supply(address,address,address,uint256,uint16)
            if (logs[i].topics[0] == keccak256("Supply(address,address,address,uint256,uint16)")) {
                supplyEventFound = true;
                break;
            }
        }
        assertTrue(supplyEventFound, "Aave Supply event should be emitted");

        // Verify aToken balance increased
        uint256 finalATokenBalance = IERC20(aTokenAddress).balanceOf(address(executor));
        assertGt(finalATokenBalance, initialATokenBalance, "aToken balance should increase");

        // Allow small rounding difference due to Aave's interest accrual
        assertApproxEqRel(finalATokenBalance, initialATokenBalance + supplyAmount, 0.01e18, "aToken balance incorrect");

        // Verify health factor using getUserAccountData
        (
            uint256 totalCollateralBase,
            uint256 totalDebtBase,
            ,
            uint256 currentLiquidationThreshold,
            ,
            uint256 healthFactor
        ) = IPool(AAVE_POOL).getUserAccountData(address(executor));

        console.log("Total Collateral Base:", totalCollateralBase);
        console.log("Total Debt Base:", totalDebtBase);
        console.log("Liquidation Threshold:", currentLiquidationThreshold);
        console.log("Health Factor:", healthFactor);

        // Since we only supplied (no borrow), health factor should be max uint256 or very high
        // When there's no debt, Aave returns healthFactor = type(uint256).max
        assertGt(healthFactor, 1.5e18, "Health factor should be above minimum");

        // Verify position tracking updated correctly
        assertEq(executor.positionTotalSupplied(1), supplyAmount, "Position total supplied incorrect");

        // Log gas consumption
        console.log("Gas used for supply operation: see test output");
    }

    /**
     * @notice Test multiple sequential supply operations
     */
    function test_integration_multipleSupplyOperations() public {
        // Skip if not on a fork
        try vm.activeFork() returns (uint256) {
            // We're on a fork, continue
        } catch {
            console.log("Skipping integration test - not on fork");
            return;
        }

        uint256 firstSupply = 0.5 ether;
        uint256 secondSupply = 0.3 ether;

        // Setup: Provide WETH to executor
        vm.deal(address(executor), 1 ether);
        vm.prank(address(executor));
        IWETH(WETH_ADDRESS).deposit{value: 1 ether}();

        address aTokenAddress = _getATokenAddress(WETH_ADDRESS);
        uint256 initialATokenBalance = IERC20(aTokenAddress).balanceOf(address(executor));

        // First supply
        vm.prank(rvm);
        executor.executeLoop(1, 1, firstSupply, false, 5000, 500);

        // Verify first supply (will be > firstSupply due to swap re-supply)
        assertGt(executor.positionTotalSupplied(1), firstSupply, "First supply should be tracked");

        // Second supply
        vm.prank(rvm);
        executor.executeLoop(1, 2, secondSupply, false, 5000, 500);

        // Verify cumulative supply (will be > firstSupply + secondSupply due to swap re-supplies)
        assertGt(executor.positionTotalSupplied(1), firstSupply + secondSupply, "Cumulative supply should accumulate");

        // Verify total aToken balance
        uint256 finalATokenBalance = IERC20(aTokenAddress).balanceOf(address(executor));
        assertGt(finalATokenBalance, initialATokenBalance, "aToken balance should increase");
    }

    /**
     * @notice Helper function to get aToken address for a given asset
     * @dev Queries Aave PoolDataProvider for the aToken address
     */
    function _getATokenAddress(address asset) internal view returns (address) {
        // IPoolDataProvider interface (minimal)
        (address aTokenAddress,,) = IPoolDataProvider(AAVE_POOL_DATA_PROVIDER).getReserveTokensAddresses(asset);
        return aTokenAddress;
    }
}
