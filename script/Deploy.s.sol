// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LeverageLoopOrigin} from "../src/LeverageLoopOrigin.sol";
import {LeverageLoopReactive} from "../src/LeverageLoopReactive.sol";
import {LeverageLoopExecutor} from "../src/LeverageLoopExecutor.sol";

/**
 * @title Deploy
 * @notice Multi-chain deployment script for LeverageLoop contracts
 * @dev Deploys Origin and Executor to Sepolia, Reactive to Reactive Lasna
 *      Deployment sequence:
 *      1. Deploy Origin (Sepolia)
 *      2. Deploy Executor (Sepolia)
 *      3. Deploy Reactive (Reactive Lasna)
 *      4. Configure Executor with RVM authorization
 */
contract Deploy is Script {
    // ========================================
    // Configuration Struct
    // ========================================

    struct DeploymentConfig {
        // Sepolia protocol addresses
        address weth;
        address usdc;
        address aavePool;
        address aavePoolDataProvider;
        address aaveOracle;
        address uniswapRouter;
        // Network RPCs
        string sepoliaRpc;
        string reactiveRpc;
        // Chain IDs
        uint256 sepoliaChainId;
        uint256 reactiveChainId;
    }

    // ========================================
    // State Variables
    // ========================================

    DeploymentConfig private config;

    LeverageLoopOrigin private origin;
    LeverageLoopExecutor private executor;
    LeverageLoopReactive private reactive;
    address private rvmAddress;

    // Fork IDs for multi-chain deployment
    uint256 private sepoliaForkId;
    uint256 private reactiveForkId;

    // ========================================
    // Setup Function
    // ========================================

    /**
     * @notice Initializes deployment configuration with testnet addresses
     * @dev Loads RPC URLs from environment (no private key needed - use --account flag)
     */
    function setUp() public {
        // Load RPC URLs from environment
        config.sepoliaRpc = vm.envString("SEPOLIA_RPC_URL");
        config.reactiveRpc = vm.envString("REACTIVE_RPC_URL");

        // Set chain IDs
        config.sepoliaChainId = 11155111;
        config.reactiveChainId = 5318007;

        // Sepolia testnet addresses (hardcoded for reliability)
        config.weth = 0x7b79995e5f793A07Bc00c21412e50Ecae098E7f9;
        config.usdc = 0x98C23E9d8f34FEFb1B7BD6a91B7FF122F4e16F5c;
        config.aavePool = 0x6Ae43d3271ff6888e7Fc43Fd7321a503ff738951;
        config.aavePoolDataProvider = 0x3e9708d80f7B3e43118013075F7e95CE3AB31F31;
        config.aaveOracle = 0x2da88497588bf89281816106C7259e31AF45a663;
        config.uniswapRouter = 0xC532a74256D3Db42D0Bf7a0400fEFDbad7694008;
    }

    // ========================================
    // Main Deployment Function
    // ========================================

    /**
     * @notice Main deployment function executing multi-chain deployment sequence
     * @dev Deployment order (CRITICAL):
     *      1. Deploy Origin to Sepolia (no dependencies)
     *      2. Deploy Executor to Sepolia (needs Origin address + Aave/Uniswap addresses)
     *      3. Configure Origin with Executor address (authorize status updates)
     *      4. Deploy Reactive to Reactive Lasna (needs Origin and Executor addresses)
     *      5. Configure Executor with RVM authorization (needs Reactive deployer address)
     */
    function run() public {
        console.log("========================================");
        console.log("LeverageLoop Multi-Chain Deployment");
        console.log("========================================");
        console.log("");

        // Get deployer address (from --account flag)
        address deployer = msg.sender;
        console.log("Deployer address:", deployer);
        console.log("");

        // ========================================
        // STEP 1 & 2: Deploy to Sepolia
        // ========================================

        console.log("========================================");
        console.log("STEP 1 & 2: Deploying to Sepolia...");
        console.log("========================================");
        console.log("Network:", config.sepoliaRpc);
        console.log("Chain ID:", config.sepoliaChainId);
        console.log("");

        sepoliaForkId = vm.createSelectFork(config.sepoliaRpc);
        console.log("Sepolia fork ID:", sepoliaForkId);
        console.log("");

        vm.startBroadcast();

        // Deploy LeverageLoopOrigin
        console.log("Deploying LeverageLoopOrigin...");
        origin = new LeverageLoopOrigin(config.weth);
        console.log("LeverageLoopOrigin deployed at:", address(origin));
        console.log("");

        // Deploy LeverageLoopExecutor with Origin address and placeholder RVM
        console.log("Deploying LeverageLoopExecutor...");
        executor = new LeverageLoopExecutor(
            config.aavePool,
            config.aavePoolDataProvider,
            config.aaveOracle,
            config.uniswapRouter,
            config.weth,
            config.usdc,
            address(origin), // Origin contract address (for status updates)
            deployer // Temporary RVM ID (will be updated after Reactive deployment)
        );
        console.log("LeverageLoopExecutor deployed at:", address(executor));
        console.log("");

        // Configure Origin with Executor address (authorize status updates)
        console.log("Configuring Origin with Executor address...");
        origin.setExecutorContract(address(executor));
        console.log("Origin configured: Executor authorized for status updates");
        console.log("");

        vm.stopBroadcast();

        // ========================================
        // STEP 3: Deploy to Reactive Lasna
        // ========================================

        console.log("========================================");
        console.log("STEP 3: Deploying to Reactive Lasna...");
        console.log("========================================");
        console.log("Network:", config.reactiveRpc);
        console.log("Chain ID:", config.reactiveChainId);
        console.log("");

        reactiveForkId = vm.createSelectFork(config.reactiveRpc);
        console.log("Reactive fork ID:", reactiveForkId);
        console.log("");

        // Mock Reactive Network system contracts for fork simulation
        // Service contract at 0x64 - etch bytecode that returns successfully for any call
        // This is only for simulation; actual deployment will use real Reactive Network contracts
        address serviceContract = 0x0000000000000000000000000000000000000064;
        // Bytecode: fallback() { return true; }
        // 0x6001 (PUSH1 1), 0x6000 (PUSH1 0), 0x52 (MSTORE), 0x6020 (PUSH1 32), 0x6000 (PUSH1 0), 0xf3 (RETURN)
        vm.etch(serviceContract, hex"600160005260206000f3");

        vm.startBroadcast();

        // Deploy LeverageLoopReactive (payable constructor)
        // Send 0.01 ETH for Reactive Network subscription fee
        console.log("Deploying LeverageLoopReactive...");
        uint256 subscriptionFee = 0.01 ether;
        reactive = new LeverageLoopReactive{value: subscriptionFee}(address(origin), address(executor));
        console.log("Subscription fee paid:", subscriptionFee);
        console.log("LeverageLoopReactive deployed at:", address(reactive));

        // Get RVM ID (deployer address on Reactive Network)
        rvmAddress = deployer;
        console.log("RVM ID (deployer):", rvmAddress);
        console.log("");

        vm.stopBroadcast();

        // ========================================
        // STEP 4: Configure Executor with RVM
        // ========================================

        console.log("========================================");
        console.log("STEP 4: Configuring Executor with RVM...");
        console.log("========================================");

        // Switch back to Sepolia fork (use existing fork, don't create new one)
        vm.selectFork(sepoliaForkId);
        console.log("Switched to Sepolia fork ID:", sepoliaForkId);
        console.log("");

        vm.startBroadcast();

        console.log("Updating RVM in Executor contract...");
        executor.updateRVM(rvmAddress);
        console.log("RVM updated successfully");
        console.log("");

        vm.stopBroadcast();

        // ========================================
        // STEP 5: Save Deployment Addresses
        // ========================================

        console.log("========================================");
        console.log("STEP 5: Saving deployment addresses...");
        console.log("========================================");

        _saveDeployment();

        // ========================================
        // DEPLOYMENT SUMMARY
        // ========================================

        console.log("========================================");
        console.log("DEPLOYMENT SUMMARY");
        console.log("========================================");
        console.log("Sepolia (Chain ID: 11155111):");
        console.log("  Origin:", address(origin));
        console.log("  Executor:", address(executor));
        console.log("");
        console.log("Reactive Lasna (Chain ID: 5318007):");
        console.log("  Reactive:", address(reactive));
        console.log("");
        console.log("RVM Configuration:");
        console.log("  RVM ID:", rvmAddress);
        console.log("");
        console.log("Deployment addresses saved to: deployments.json");
        console.log("========================================");
    }

    // ========================================
    // Helper Functions
    // ========================================

    /**
     * @notice Saves deployment addresses to deployments.json file
     * @dev Creates JSON structure with network-specific deployment data
     */
    function _saveDeployment() internal {
        string memory json = "deployment";

        // Sepolia data
        vm.serializeUint(json, "chainId", config.sepoliaChainId);
        vm.serializeString(json, "origin", vm.toString(address(origin)));
        vm.serializeString(json, "executor", vm.toString(address(executor)));
        vm.serializeString(json, "executorOriginLink", "Executor authorized in Origin via setExecutorContract()");
        string memory sepoliaJson = vm.serializeString(json, "rvmId", vm.toString(rvmAddress));

        // Reactive data
        string memory reactiveJson = "reactive";
        vm.serializeUint(reactiveJson, "chainId", config.reactiveChainId);
        string memory reactiveData = vm.serializeString(reactiveJson, "reactive", vm.toString(address(reactive)));

        // Combine into root JSON
        string memory rootKey = "root";
        vm.serializeString(rootKey, "sepolia", sepoliaJson);
        string memory finalJson = vm.serializeString(rootKey, "reactive", reactiveData);

        // Write to file (use absolute path for forge permissions)
        string memory projectRoot = vm.projectRoot();
        string memory path = string.concat(projectRoot, "/deployments.json");
        vm.writeJson(finalJson, path);
        console.log("Deployment data saved to deployments.json");
    }
}
