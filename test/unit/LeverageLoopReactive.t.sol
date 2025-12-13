// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {LeverageLoopReactive} from "../../src/LeverageLoopReactive.sol";
import {IReactive} from "@reactive/interfaces/IReactive.sol";

contract LeverageLoopReactiveTest is Test {
    LeverageLoopReactive public reactive;

    address public constant ORIGIN_CONTRACT = address(0x1111);
    address public constant EXECUTOR_CONTRACT = address(0x2222);
    address public constant USER = address(0x3333);
    address public constant RVM_ADDRESS = address(0x4444);
    address public owner;

    uint256 private constant LOOP_INITIATED_TOPIC_0 = 0x939db6487e3d252712a9b5b4b034b45da9cae554457d4b675aa526fd7a165b8f;
    uint256 private constant REACTIVE_IGNORE = 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad;
    uint256 private constant ORIGIN_CHAIN_ID = 11155111;

    event CallbackEmitted(
        uint256 indexed positionId,
        uint256 iteration,
        uint256 amount,
        address indexed executorAddress,
        uint256 timestamp
    );

    event Paused(uint256 timestamp);
    event Unpaused(uint256 timestamp);

    function setUp() public {
        owner = address(this);
        reactive = new LeverageLoopReactive{value: 0}(ORIGIN_CONTRACT, EXECUTOR_CONTRACT);
    }

    // ========================================
    // Helper Functions
    // ========================================

    function createValidLogRecord(
        uint256 positionId,
        address user,
        uint256 amount,
        uint256 targetLTV,
        uint256 maxSlippage
    ) internal view returns (IReactive.LogRecord memory) {
        return IReactive.LogRecord({
            chain_id: ORIGIN_CHAIN_ID,
            _contract: ORIGIN_CONTRACT,
            topic_0: LOOP_INITIATED_TOPIC_0,
            topic_1: positionId,
            topic_2: uint256(uint160(user)),
            topic_3: 0,
            data: abi.encode(amount, targetLTV, maxSlippage, block.timestamp),
            block_number: block.number,
            op_code: 2,
            block_hash: uint256(blockhash(block.number - 1)),
            tx_hash: uint256(1),
            log_index: 0
        });
    }

    // ========================================
    // Constructor Tests
    // ========================================

    function test_constructor_setsImmutableAddresses() public view {
        assertEq(reactive.ORIGIN_CONTRACT(), ORIGIN_CONTRACT);
        assertEq(reactive.EXECUTOR_CONTRACT(), EXECUTOR_CONTRACT);
        assertEq(reactive.ORIGIN_CHAIN_ID(), ORIGIN_CHAIN_ID);
    }

    function test_constructor_setsRvmIdToDeployer() public {
        address deployer = address(0x5555);
        vm.prank(deployer);
        LeverageLoopReactive newReactive = new LeverageLoopReactive{value: 0}(ORIGIN_CONTRACT, EXECUTOR_CONTRACT);
        assertEq(newReactive.getRvmId(), uint256(uint160(deployer)));
    }

    function test_constructor_revertsWithZeroOriginAddress() public {
        vm.expectRevert(abi.encodeWithSelector(LeverageLoopReactive.InvalidAddress.selector, "Invalid origin"));
        new LeverageLoopReactive{value: 0}(address(0), EXECUTOR_CONTRACT);
    }

    function test_constructor_revertsWithZeroExecutorAddress() public {
        vm.expectRevert(abi.encodeWithSelector(LeverageLoopReactive.InvalidAddress.selector, "Invalid executor"));
        new LeverageLoopReactive{value: 0}(ORIGIN_CONTRACT, address(0));
    }

    // ========================================
    // react() Function Tests
    // ========================================

    function test_react_parsesEventPayloadCorrectly() public {
        uint256 positionId = 5;
        uint256 amount = 1 ether;
        uint256 targetLTV = 6666;

        IReactive.LogRecord memory log = createValidLogRecord(positionId, USER, amount, targetLTV, 100);

        vm.expectEmit(true, true, false, true);
        emit CallbackEmitted(positionId, 1, amount, EXECUTOR_CONTRACT, block.timestamp);

        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_extractsIndexedParametersFromTopics() public {
        uint256 positionId = 5;
        address user = address(0x123456);

        IReactive.LogRecord memory log = createValidLogRecord(positionId, user, 1 ether, 6666, 100);

        // Verify positionId is correctly extracted (checked via CallbackEmitted event)
        vm.expectEmit(true, true, false, true);
        emit CallbackEmitted(positionId, 1, 1 ether, EXECUTOR_CONTRACT, block.timestamp);

        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_decodesNonIndexedParametersFromData() public {
        uint256 amount = 1000;

        IReactive.LogRecord memory log = createValidLogRecord(1, USER, amount, 6666, 100);

        // Verify amount is correctly decoded (checked via CallbackEmitted event)
        vm.expectEmit(true, true, false, true);
        emit CallbackEmitted(1, 1, amount, EXECUTOR_CONTRACT, block.timestamp);

        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_emitsCallbackEmittedEvent() public {
        uint256 positionId = 3;
        uint256 amount = 500;

        IReactive.LogRecord memory log = createValidLogRecord(positionId, USER, amount, 6666, 100);

        vm.expectEmit(true, true, false, true);
        emit CallbackEmitted(positionId, 1, amount, EXECUTOR_CONTRACT, block.timestamp);

        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_revertsWhenPaused() public {
        reactive.pause();

        IReactive.LogRecord memory log = createValidLogRecord(1, USER, 1 ether, 6666, 100);

        vm.expectRevert(LeverageLoopReactive.ContractPaused.selector);
        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_revertsWithInvalidChainId() public {
        IReactive.LogRecord memory log = createValidLogRecord(1, USER, 1 ether, 6666, 100);
        log.chain_id = 1; // Wrong chain

        vm.expectRevert(abi.encodeWithSelector(LeverageLoopReactive.InvalidEventPayload.selector, "Invalid chain ID"));
        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_revertsWithInvalidOriginContract() public {
        IReactive.LogRecord memory log = createValidLogRecord(1, USER, 1 ether, 6666, 100);
        log._contract = address(0x999);

        vm.expectRevert(
            abi.encodeWithSelector(LeverageLoopReactive.InvalidEventPayload.selector, "Invalid origin contract")
        );
        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_revertsWithInvalidEventSignature() public {
        IReactive.LogRecord memory log = createValidLogRecord(1, USER, 1 ether, 6666, 100);
        log.topic_0 = 0x123456; // Wrong event signature

        vm.expectRevert(
            abi.encodeWithSelector(LeverageLoopReactive.InvalidEventPayload.selector, "Invalid event signature")
        );
        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_revertsWithInvalidPositionId() public {
        IReactive.LogRecord memory log = createValidLogRecord(0, USER, 1 ether, 6666, 100);

        vm.expectRevert(
            abi.encodeWithSelector(LeverageLoopReactive.InvalidEventPayload.selector, "Position ID must be > 0")
        );
        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_revertsWithInvalidAmount() public {
        IReactive.LogRecord memory log = createValidLogRecord(1, USER, 0, 6666, 100);

        vm.expectRevert(abi.encodeWithSelector(LeverageLoopReactive.InvalidEventPayload.selector, "Amount must be > 0"));
        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_revertsWithTargetLTVTooLow() public {
        IReactive.LogRecord memory log = createValidLogRecord(1, USER, 1 ether, 4000, 100);

        vm.expectRevert(
            abi.encodeWithSelector(LeverageLoopReactive.InvalidEventPayload.selector, "Target LTV out of range")
        );
        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    function test_react_revertsWithTargetLTVTooHigh() public {
        IReactive.LogRecord memory log = createValidLogRecord(1, USER, 1 ether, 9000, 100);

        vm.expectRevert(
            abi.encodeWithSelector(LeverageLoopReactive.InvalidEventPayload.selector, "Target LTV out of range")
        );
        vm.prank(RVM_ADDRESS);
        reactive.react(log);
    }

    // ========================================
    // Emergency Pause Tests
    // ========================================

    function test_pause_setsStateToPaused() public {
        reactive.pause();
        assertTrue(reactive.paused());
    }

    function test_pause_emitsContractPausedEvent() public {
        vm.expectEmit(false, false, false, true);
        emit Paused(block.timestamp);
        reactive.pause();
    }

    function test_pause_revertsWhenCalledByNonOwner() public {
        vm.prank(address(0x9999));
        vm.expectRevert();
        reactive.pause();
    }

    function test_unpause_setsStateToUnpaused() public {
        reactive.pause();
        reactive.unpause();
        assertFalse(reactive.paused());
    }

    function test_unpause_emitsContractUnpausedEvent() public {
        reactive.pause();

        vm.expectEmit(false, false, false, true);
        emit Unpaused(block.timestamp);
        reactive.unpause();
    }

    function test_unpause_revertsWhenCalledByNonOwner() public {
        reactive.pause();

        vm.prank(address(0x9999));
        vm.expectRevert();
        reactive.unpause();
    }

    // ========================================
    // getRvmId() Tests
    // ========================================

    function test_getRvmId_returnsDeployerAddress() public view {
        assertEq(reactive.getRvmId(), uint256(uint160(owner)));
    }
}
