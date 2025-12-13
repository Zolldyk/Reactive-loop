// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {LeverageLoopReactive} from "../../src/LeverageLoopReactive.sol";
import {IReactive} from "@reactive/interfaces/IReactive.sol";

contract ReactiveFlowTest is Test {
    LeverageLoopReactive public reactive;

    address public constant ORIGIN_CONTRACT = address(0x1111);
    address public constant EXECUTOR_CONTRACT = address(0x2222);
    address public constant USER = address(0x3333);
    address public constant RVM_ADDRESS = address(0x4444);

    uint256 private constant LOOP_INITIATED_TOPIC_0 = 0x939db6487e3d252712a9b5b4b034b45da9cae554457d4b675aa526fd7a165b8f;
    uint256 private constant ORIGIN_CHAIN_ID = 11155111;

    event Callback(uint256 indexed chain_id, address indexed _contract, uint64 indexed gas_limit, bytes payload);

    event CallbackEmitted(
        uint256 indexed positionId,
        uint256 iteration,
        uint256 amount,
        address indexed executorAddress,
        uint256 timestamp
    );

    function setUp() public {
        reactive = new LeverageLoopReactive{value: 0}(ORIGIN_CONTRACT, EXECUTOR_CONTRACT);
    }

    /**
     * @notice Integration test verifying full flow from event receipt to callback emission
     * @dev Tests the complete reactive flow: LoopInitiated event → react() → Callback emission
     */
    function test_integration_fullFlowFromEventToCallback() public {
        // Setup test parameters
        uint256 positionId = 1;
        address user = USER;
        uint256 amount = 1 ether;
        uint256 targetLTV = 6666;
        uint256 maxSlippage = 100;

        // Create LogRecord struct simulating LoopInitiated event from Origin contract
        IReactive.LogRecord memory logRecord = IReactive.LogRecord({
            chain_id: ORIGIN_CHAIN_ID,
            _contract: ORIGIN_CONTRACT,
            topic_0: LOOP_INITIATED_TOPIC_0,
            topic_1: positionId,
            topic_2: uint256(uint160(user)),
            topic_3: 0,
            data: abi.encode(amount, targetLTV, maxSlippage, block.timestamp),
            block_number: block.number,
            op_code: 2, // LOG2 (two indexed topics)
            block_hash: uint256(blockhash(block.number - 1)),
            tx_hash: uint256(1),
            log_index: 0
        });

        // Expected callback payload with RVM ID placeholder
        bytes memory expectedPayload = abi.encodeWithSignature(
            "executeLoop(address,uint256,uint256,uint256)",
            address(0),
            positionId,
            amount,
            1 // iteration = 1
        );

        // Expect Callback event emission to Executor
        vm.expectEmit(true, true, true, true);
        emit Callback(
            ORIGIN_CHAIN_ID, // Destination chain (Sepolia)
            EXECUTOR_CONTRACT, // Destination contract
            400000, // Gas limit
            expectedPayload
        );

        // Expect CallbackEmitted event for observability
        vm.expectEmit(true, true, false, true);
        emit CallbackEmitted(positionId, 1, amount, EXECUTOR_CONTRACT, block.timestamp);

        // Call react() from authorized RVM address
        uint256 gasBefore = gasleft();
        vm.prank(RVM_ADDRESS);
        reactive.react(logRecord);
        uint256 gasUsed = gasBefore - gasleft();

        // Verify gas consumption is reasonable (< 100,000 gas)
        assertLt(gasUsed, 100000, "Gas consumption should be less than 100,000");
    }

    /**
     * @notice Test that callback payload contains correct RVM ID placeholder
     * @dev Verifies that address(0) is used as RVM ID placeholder in callback payload
     */
    function test_integration_callbackPayloadHasRvmIdPlaceholder() public {
        uint256 positionId = 1;
        uint256 amount = 1 ether;

        IReactive.LogRecord memory logRecord = IReactive.LogRecord({
            chain_id: ORIGIN_CHAIN_ID,
            _contract: ORIGIN_CONTRACT,
            topic_0: LOOP_INITIATED_TOPIC_0,
            topic_1: positionId,
            topic_2: uint256(uint160(USER)),
            topic_3: 0,
            data: abi.encode(amount, 6666, 100, block.timestamp),
            block_number: block.number,
            op_code: 2,
            block_hash: uint256(blockhash(block.number - 1)),
            tx_hash: uint256(1),
            log_index: 0
        });

        // Record logs to capture emitted events
        vm.recordLogs();

        vm.prank(RVM_ADDRESS);
        reactive.react(logRecord);

        // Get emitted logs
        Vm.Log[] memory entries = vm.getRecordedLogs();

        // Find the Callback event (first event emitted)
        bool callbackFound = false;
        for (uint256 i = 0; i < entries.length; i++) {
            // Callback event signature: Callback(uint256,address,uint64,bytes)
            if (entries[i].topics[0] == keccak256("Callback(uint256,address,uint64,bytes)")) {
                // Decode the payload from event data
                bytes memory payload = abi.decode(entries[i].data, (bytes));

                // Expected payload with RVM ID placeholder
                bytes memory expectedPayload = abi.encodeWithSignature(
                    "executeLoop(address,uint256,uint256,uint256)", address(0), positionId, amount, 1
                );

                // Verify payload matches expected (including address(0) placeholder)
                assertEq(
                    keccak256(payload), keccak256(expectedPayload), "Payload should match with address(0) placeholder"
                );
                callbackFound = true;
                break;
            }
        }

        assertTrue(callbackFound, "Callback event should be emitted");
    }

    /**
     * @notice Test reactive flow with multiple sequential callbacks (simulated)
     * @dev Verifies that reactive contract can handle multiple events sequentially
     */
    function test_integration_multipleSequentialEvents() public {
        // First event
        IReactive.LogRecord memory log1 = IReactive.LogRecord({
            chain_id: ORIGIN_CHAIN_ID,
            _contract: ORIGIN_CONTRACT,
            topic_0: LOOP_INITIATED_TOPIC_0,
            topic_1: 1,
            topic_2: uint256(uint160(USER)),
            topic_3: 0,
            data: abi.encode(1 ether, 6666, 100, block.timestamp),
            block_number: block.number,
            op_code: 2,
            block_hash: uint256(blockhash(block.number - 1)),
            tx_hash: uint256(1),
            log_index: 0
        });

        // Second event
        IReactive.LogRecord memory log2 = IReactive.LogRecord({
            chain_id: ORIGIN_CHAIN_ID,
            _contract: ORIGIN_CONTRACT,
            topic_0: LOOP_INITIATED_TOPIC_0,
            topic_1: 2,
            topic_2: uint256(uint160(USER)),
            topic_3: 0,
            data: abi.encode(2 ether, 7000, 100, block.timestamp),
            block_number: block.number,
            op_code: 2,
            block_hash: uint256(blockhash(block.number - 1)),
            tx_hash: uint256(2),
            log_index: 1
        });

        // Process first event
        vm.expectEmit(true, true, false, true);
        emit CallbackEmitted(1, 1, 1 ether, EXECUTOR_CONTRACT, block.timestamp);

        vm.prank(RVM_ADDRESS);
        reactive.react(log1);

        // Process second event
        vm.expectEmit(true, true, false, true);
        emit CallbackEmitted(2, 1, 2 ether, EXECUTOR_CONTRACT, block.timestamp);

        vm.prank(RVM_ADDRESS);
        reactive.react(log2);
    }
}
