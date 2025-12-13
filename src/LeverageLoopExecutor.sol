// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPool} from "@aave/contracts/interfaces/IPool.sol";
import {IPoolDataProvider} from "@aave/contracts/interfaces/IPoolDataProvider.sol";
import {IAaveOracle} from "@aave/contracts/interfaces/IAaveOracle.sol";
import {IWETH} from "@aave/contracts/misc/interfaces/IWETH.sol";
import {IUniswapV2Router02} from "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";
import {ILeverageLoopOrigin} from "./interfaces/ILeverageLoopOrigin.sol";

/**
 * @title LeverageLoopExecutor
 * @notice Executes leveraged looping operations on Aave V3 by supplying collateral and managing positions
 * @dev This contract receives callbacks from the Reactive Network RVM and performs Aave V3 operations
 *      Only authorized RVM can call executeLoop() to ensure secure callback execution
 */
contract LeverageLoopExecutor is ReentrancyGuard, Ownable {
    // Custom errors
    error UnauthorizedRVM();
    error InvalidPositionId();
    error InvalidAmount();
    error HealthFactorTooLow(uint256 currentHF, uint256 minimumHF);
    error WETHApprovalFailed();
    error AaveSupplyFailed();
    error ETHTransferFailed();
    error ZeroAddress();
    error InsufficientLiquidity(uint256 requestedAmount, uint256 availableAmount);
    error SlippageExceeded(uint256 expectedAmount, uint256 receivedAmount, uint256 maxSlippageBps);

    // Immutable protocol addresses
    address public immutable AAVE_POOL;
    address public immutable AAVE_POOL_DATA_PROVIDER;
    address public immutable AAVE_ORACLE;
    address public immutable UNISWAP_ROUTER;
    address public immutable WETH_ADDRESS;
    address public immutable USDC_ADDRESS;
    address public immutable ORIGIN_CONTRACT;

    // Authorized RVM ID
    address public rvmId;

    // Position tracking
    mapping(uint256 => uint256) public positionTotalSupplied;
    mapping(uint256 => uint256) public positionTotalBorrowed;

    // Minimum health factor: 1.5 with 18 decimals
    uint256 private constant MIN_HEALTH_FACTOR = 1.5e18;

    // Events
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

    event StatusUpdateFailed(uint256 indexed positionId, ILeverageLoopOrigin.Status attemptedStatus);

    /**
     * @notice Modifier to restrict function access to authorized RVM only
     * @dev Ensures that only the Reactive Network RVM can execute callback functions
     */
    modifier onlyAuthorizedRVM() {
        if (msg.sender != rvmId) revert UnauthorizedRVM();
        _;
    }

    /**
     * @notice Constructor to initialize the LeverageLoopExecutor contract
     * @param _aavePool Address of Aave V3 Pool contract on Sepolia
     * @param _aavePoolDataProvider Address of Aave V3 PoolDataProvider contract
     * @param _aaveOracle Address of Aave V3 Oracle contract
     * @param _uniswapRouter Address of Uniswap V2 Router02 contract
     * @param _weth Address of WETH token on Sepolia
     * @param _usdc Address of USDC token on Sepolia
     * @param _originContract Address of LeverageLoopOrigin contract
     * @param _rvmId Address of authorized Reactive Network RVM
     */
    constructor(
        address _aavePool,
        address _aavePoolDataProvider,
        address _aaveOracle,
        address _uniswapRouter,
        address _weth,
        address _usdc,
        address _originContract,
        address _rvmId
    ) Ownable(msg.sender) {
        if (_aavePool == address(0)) revert ZeroAddress();
        if (_aavePoolDataProvider == address(0)) revert ZeroAddress();
        if (_aaveOracle == address(0)) revert ZeroAddress();
        if (_uniswapRouter == address(0)) revert ZeroAddress();
        if (_weth == address(0)) revert ZeroAddress();
        if (_usdc == address(0)) revert ZeroAddress();
        if (_originContract == address(0)) revert ZeroAddress();
        if (_rvmId == address(0)) revert ZeroAddress();

        AAVE_POOL = _aavePool;
        AAVE_POOL_DATA_PROVIDER = _aavePoolDataProvider;
        AAVE_ORACLE = _aaveOracle;
        UNISWAP_ROUTER = _uniswapRouter;
        WETH_ADDRESS = _weth;
        USDC_ADDRESS = _usdc;
        ORIGIN_CONTRACT = _originContract;
        rvmId = _rvmId;
    }

    /**
     * @notice Calculates borrow amount based on supplied collateral and target LTV
     * @param suppliedAmount The amount of WETH collateral supplied
     * @param targetLTV Target loan-to-value ratio in basis points (e.g., 6666 = 66.67%)
     * @return borrowAmount The amount of USDC to borrow
     * @dev Uses conservative 0.8 multiplier: borrowAmount = suppliedAmount * (targetLTV / 10000) * 0.8
     */
    function calculateBorrowAmount(uint256 suppliedAmount, uint256 targetLTV) public pure returns (uint256) {
        return (suppliedAmount * targetLTV * 8) / 100000; // 8/100000 = 0.8/10000
    }

    /**
     * @notice Executes a single loop iteration: supply, borrow, swap, and re-supply
     * @param positionId The unique identifier for the position
     * @param iterationNumber The iteration number for this loop
     * @param amount The amount of WETH to supply initially
     * @param isLastIteration Whether this is the last iteration (currently unused in MVP)
     * @param targetLTV Target loan-to-value ratio in basis points (e.g., 6666 = 66.67%)
     * @param maxSlippage Maximum acceptable slippage in basis points (e.g., 100 = 1%)
     * @dev This function can only be called by the authorized RVM
     *      Follows Checks-Effects-Interactions pattern for security
     */
    function executeLoop(
        uint256 positionId,
        uint256 iterationNumber,
        uint256 amount,
        bool isLastIteration,
        uint256 targetLTV,
        uint256 maxSlippage
    ) external payable onlyAuthorizedRVM nonReentrant {
        // Checks: Input validation
        if (positionId == 0) revert InvalidPositionId();
        if (amount == 0) revert InvalidAmount();

        // Update status to IN_PROGRESS on first iteration
        if (iterationNumber == 1) {
            try ILeverageLoopOrigin(ORIGIN_CONTRACT).updatePositionStatus(
                positionId, ILeverageLoopOrigin.Status.IN_PROGRESS
            ) {
                // Status updated successfully
            } catch {
                // Log error but continue execution (status update is not critical to loop execution)
                emit StatusUpdateFailed(positionId, ILeverageLoopOrigin.Status.IN_PROGRESS);
            }
        }

        // ETH wrapping logic (if ETH is received)
        if (msg.value > 0) {
            // Wrap ETH to WETH via WETH9 deposit function
            IWETH(WETH_ADDRESS).deposit{value: msg.value}();
        }

        // Step 1: Supply WETH to Aave Pool
        IERC20(WETH_ADDRESS).approve(AAVE_POOL, amount);
        IPool(AAVE_POOL).supply(WETH_ADDRESS, amount, address(this), 0);

        // Effects: Update totalSupplied before borrow
        positionTotalSupplied[positionId] += amount;

        // Step 2: Calculate borrow amount in WETH terms
        uint256 borrowAmountInWETH = calculateBorrowAmount(amount, targetLTV);

        // Step 3: Convert WETH borrow amount to USDC using oracle price
        uint256 oraclePrice = IAaveOracle(AAVE_ORACLE).getAssetPrice(USDC_ADDRESS);
        // Oracle price is in 18 decimals (ETH per USDC)
        // To convert WETH (18 decimals) to USDC (6 decimals):
        // USDC amount = (WETH amount / price) where price is in ETH per USDC
        // borrowAmount = (borrowAmountInWETH * 1e6) / oraclePrice
        // This gives us USDC in 6 decimals
        uint256 borrowAmount = (borrowAmountInWETH * 1e6) / oraclePrice;

        // Step 4: Check liquidity before borrowing
        // Available liquidity = USDC balance in the Aave Pool
        uint256 availableLiquidity = IERC20(USDC_ADDRESS).balanceOf(AAVE_POOL);
        if (borrowAmount > availableLiquidity) {
            revert InsufficientLiquidity(borrowAmount, availableLiquidity);
        }

        // Step 5: Borrow USDC from Aave (variable rate mode = 2)
        IPool(AAVE_POOL).borrow(USDC_ADDRESS, borrowAmount, 2, 0, address(this));

        // Effects: Update totalBorrowed
        positionTotalBorrowed[positionId] += borrowAmount;

        // Step 6: Validate health factor after borrow
        (,,,,, uint256 healthFactorAfterBorrow) = IPool(AAVE_POOL).getUserAccountData(address(this));
        if (healthFactorAfterBorrow < MIN_HEALTH_FACTOR) {
            revert HealthFactorTooLow(healthFactorAfterBorrow, MIN_HEALTH_FACTOR);
        }

        // Step 7: Approve Uniswap Router to spend USDC (exact amount, no unlimited approval)
        IERC20(USDC_ADDRESS).approve(UNISWAP_ROUTER, borrowAmount);

        // Step 8: Calculate expected WETH output with slippage protection
        // Oracle price is already fetched above, reuse it
        // Oracle price is price of 1 USDC in ETH (18 decimals)
        // To convert USDC (6 decimals) to WETH (18 decimals): multiply by oracle price and divide by 1e6
        uint256 expectedWeth = (borrowAmount * oraclePrice) / 1e6;
        uint256 amountOutMin = (expectedWeth * (10000 - maxSlippage)) / 10000;

        // Step 9: Execute swap USDC → WETH on Uniswap V2
        address[] memory path = new address[](2);
        path[0] = USDC_ADDRESS;
        path[1] = WETH_ADDRESS;

        uint256[] memory amounts = IUniswapV2Router02(UNISWAP_ROUTER).swapExactTokensForTokens(
            borrowAmount, amountOutMin, path, address(this), block.timestamp + 300
        );

        uint256 wethReceived = amounts[amounts.length - 1];

        // Step 10: Validate slippage (only check if we received less than expected)
        uint256 actualSlippage = 0;
        if (wethReceived < expectedWeth) {
            actualSlippage = ((expectedWeth - wethReceived) * 10000) / expectedWeth;
            if (actualSlippage > maxSlippage) {
                revert SlippageExceeded(expectedWeth, wethReceived, maxSlippage);
            }
        }

        // Step 11: Re-supply received WETH to Aave Pool
        IERC20(WETH_ADDRESS).approve(AAVE_POOL, wethReceived);
        IPool(AAVE_POOL).supply(WETH_ADDRESS, wethReceived, address(this), 0);

        // Effects: Update totalSupplied with re-supplied amount
        positionTotalSupplied[positionId] += wethReceived;
        uint256 totalSupplied = positionTotalSupplied[positionId];

        // Step 12: Final health factor validation
        (,,,,, uint256 finalHealthFactor) = IPool(AAVE_POOL).getUserAccountData(address(this));
        if (finalHealthFactor < MIN_HEALTH_FACTOR) {
            revert HealthFactorTooLow(finalHealthFactor, MIN_HEALTH_FACTOR);
        }

        // Update status to COMPLETED on last iteration
        if (isLastIteration) {
            try ILeverageLoopOrigin(ORIGIN_CONTRACT).updatePositionStatus(
                positionId, ILeverageLoopOrigin.Status.COMPLETED
            ) {
                // Status updated successfully
            } catch {
                // Log error but continue execution (status update is not critical to loop execution)
                emit StatusUpdateFailed(positionId, ILeverageLoopOrigin.Status.COMPLETED);
            }
        }

        // Step 13: Emit events
        emit SwapCompleted(positionId, borrowAmount, wethReceived, actualSlippage);
        emit LoopIterationCompleted(
            positionId, iterationNumber, amount, totalSupplied, finalHealthFactor, block.timestamp
        );
    }

    /**
     * @notice Updates the authorized RVM address (admin function)
     * @param newRVM The new RVM address to authorize
     * @dev Only contract owner can update the RVM address
     */
    function updateRVM(address newRVM) external onlyOwner {
        if (newRVM == address(0)) revert ZeroAddress();
        address oldRVM = rvmId;
        rvmId = newRVM;
        emit RVMUpdated(oldRVM, newRVM, block.timestamp);
    }

    /**
     * @notice Receive function to accept ETH transfers
     * @dev ETH will be wrapped to WETH in executeLoop() function
     */
    receive() external payable {}
}
