// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./CarrotToken.sol";
import "./interfaces/IFarmingProtocol.sol";
import "./interfaces/IUniswapV3.sol";

interface IStakingDistributor {
    function distributeYield(uint256 amount) external;
    function totalStaked() external view returns (uint256);
}

contract Treasury is ReentrancyGuardTransient {
    using SafeERC20 for CarrotToken;

    uint256 private constant BURN_BPS = 9000;
    uint256 public constant BUYBACK_MIN_INTERVAL = 3 hours;
    uint256 public constant BUYBACK_MIN_BALANCE = 0.2 ether;

    uint32 public constant TWAP_WINDOW = 1800; // 30 min
    uint256 public constant TWAP_DEVIATION_BPS = 500; // 5%

    CarrotToken public immutable carrotToken;
    address public immutable weth;
    ISwapRouter02 public immutable swapRouter;
    IUniswapV3Pool public immutable pool;
    IStakingDistributor public immutable staking;
    IFarmingProtocol public immutable farmingProtocol;
    uint24 public immutable poolFee;

    uint256 public lastBuybackAt;

    error ZeroAmount();
    error ZeroAddress();
    error InsufficientBalance();
    error BuybackFailed();
    error TransferFailed();
    error BuybackCooldown();
    error StillCurrentTreasury();
    error TwapNotReady();

    event BuybackExecuted(
        uint256 ethSpent,
        uint256 carrotBought,
        uint256 carrotBurned,
        uint256 carrotToStakers,
        uint256 amountOutMin
    );
    event DrainedToCurrentTreasury(address indexed currentTreasury, uint256 amount);

    constructor(
        address _carrotToken,
        address _weth,
        address _swapRouter,
        address _pool,
        address _staking,
        address _farmingProtocol,
        uint24 _poolFee
    ) {
        if (
            _carrotToken == address(0) ||
            _weth == address(0) ||
            _swapRouter == address(0) ||
            _pool == address(0) ||
            _staking == address(0) ||
            _farmingProtocol == address(0)
        ) revert ZeroAddress();

        carrotToken = CarrotToken(_carrotToken);
        weth = _weth;
        swapRouter = ISwapRouter02(_swapRouter);
        pool = IUniswapV3Pool(_pool);
        staking = IStakingDistributor(_staking);
        farmingProtocol = IFarmingProtocol(_farmingProtocol);
        poolFee = _poolFee;
    }

    function performBuyback(uint256 ethAmount) external nonReentrant {
        IFarmingProtocol fp = farmingProtocol;
        if (fp.protocolRevenueBalance() > 0) {
            fp.withdrawProtocolRevenue();
        }

        uint256 available = address(this).balance;
        uint256 ethToUse = ethAmount == 0 ? available : ethAmount;
        if (ethToUse == 0) revert ZeroAmount();
        if (ethToUse > available) revert InsufficientBalance();
        if (ethToUse < BUYBACK_MIN_BALANCE) revert InsufficientBalance();
        if (block.timestamp < lastBuybackAt + BUYBACK_MIN_INTERVAL) revert BuybackCooldown();

        lastBuybackAt = block.timestamp;

        uint256 amountOutMin = _computeAmountOutMin(ethToUse);

        uint256 carrotBefore = carrotToken.balanceOf(address(this));

        swapRouter.exactInputSingle{value: ethToUse}(
            ISwapRouter02.ExactInputSingleParams({
                tokenIn: weth,
                tokenOut: address(carrotToken),
                fee: poolFee,
                recipient: address(this),
                amountIn: ethToUse,
                amountOutMinimum: amountOutMin,
                sqrtPriceLimitX96: 0
            })
        );

        uint256 carrotBought = carrotToken.balanceOf(address(this)) - carrotBefore;
        if (carrotBought == 0) revert BuybackFailed();

        uint256 carrotToBurn = (carrotBought * BURN_BPS) / 10000;
        uint256 carrotToStakers = carrotBought - carrotToBurn;

        // No stakers means distributeYield would revert and brick the buyback;
        // fold the staker slice into the burn instead.
        if (carrotToStakers > 0 && staking.totalStaked() == 0) {
            carrotToBurn += carrotToStakers;
            carrotToStakers = 0;
        }

        carrotToken.burn(carrotToBurn);

        if (carrotToStakers > 0) {
            carrotToken.forceApprove(address(staking), carrotToStakers);
            staking.distributeYield(carrotToStakers);
        }

        emit BuybackExecuted(ethToUse, carrotBought, carrotToBurn, carrotToStakers, amountOutMin);
    }

    function drainToCurrentTreasury() external nonReentrant {
        address current = farmingProtocol.treasury();
        if (current == address(this)) revert StillCurrentTreasury();
        if (current == address(0)) revert ZeroAddress();
        uint256 bal = address(this).balance;
        if (bal == 0) revert ZeroAmount();

        emit DrainedToCurrentTreasury(current, bal);

        (bool success,) = current.call{value: bal}("");
        if (!success) revert TransferFailed();
    }

    function _computeAmountOutMin(uint256 ethAmount) internal view returns (uint256) {
        uint32[] memory secondsAgos = new uint32[](2);
        secondsAgos[0] = TWAP_WINDOW;
        secondsAgos[1] = 0;

        (int56[] memory tickCumulatives,) = pool.observe(secondsAgos);
        int56 delta = tickCumulatives[1] - tickCumulatives[0];
        int24 avgTick = int24(delta / int56(uint56(TWAP_WINDOW)));
        // Round toward negative infinity to match Uniswap's reference impl.
        if (delta < 0 && (delta % int56(uint56(TWAP_WINDOW)) != 0)) avgTick--;

        uint256 expectedOut = V3OracleLibrary.getQuoteAtTick(
            avgTick,
            uint128(ethAmount),
            weth,
            address(carrotToken)
        );
        if (expectedOut == 0) revert TwapNotReady();

        return (expectedOut * (10000 - TWAP_DEVIATION_BPS)) / 10000;
    }

    receive() external payable {}
}
