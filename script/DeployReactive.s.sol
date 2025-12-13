// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LeverageLoopReactive} from "../src/LeverageLoopReactive.sol";

/**
 * @title DeployReactive
 * @notice Standalone deployment script for Reactive contract only
 * @dev Use this to deploy to Reactive Network independently after Sepolia deployment
 */
contract DeployReactive is Script {
    function run() public {
        console.log("========================================");
        console.log("Deploying LeverageLoopReactive");
        console.log("========================================");
        console.log("");

        // Load addresses from environment or use from previous deployment
        address originAddress = vm.envOr("ORIGIN_ADDRESS", address(0xf51Bf63Aa5B916BD811cf78511fd88b86Fe19EBB));
        address executorAddress = vm.envOr("EXECUTOR_ADDRESS", address(0x7dc2443bf0ac1a74DE95B2729D579ed79dB620aA));

        console.log("Origin Address (Sepolia):", originAddress);
        console.log("Executor Address (Sepolia):", executorAddress);
        console.log("Deployer:", msg.sender);
        console.log("");

        vm.startBroadcast();

        // Deploy with subscription fee
        uint256 subscriptionFee = 0.01 ether;
        console.log("Deploying with subscription fee:", subscriptionFee);

        LeverageLoopReactive reactive = new LeverageLoopReactive{value: subscriptionFee}(originAddress, executorAddress);

        console.log("");
        console.log("========================================");
        console.log("Deployment Complete!");
        console.log("========================================");
        console.log("Reactive Contract:", address(reactive));
        console.log("RVM ID:", msg.sender);
        console.log("========================================");

        vm.stopBroadcast();
    }
}
