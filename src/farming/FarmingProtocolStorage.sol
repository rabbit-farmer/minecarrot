// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/access/Ownable2Step.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import "../CarrotToken.sol";
import "../interfaces/IDrandOracleQuicknet.sol";
import "./FarmingProtocolTypes.sol";

abstract contract FarmingProtocolStorage is Ownable2Step, ReentrancyGuardTransient {
    CarrotToken public immutable carrotToken;
    IDrandOracleQuicknet public immutable drandOracle;
    address public treasury;

    // packed slot
    uint128 public carrotPotPool;
    uint128 public protocolRevenueBalance;

    // packed slot
    uint32 public currentRound;
    uint128 public globalRewardIndex;

    uint128 public totalUnclaimedCarrot;

    mapping(address => uint128) public referralClaimable;
    mapping(address => uint128) public settlerClaimable;
    mapping(address => UserState) public userState;
    mapping(uint32 => Round) public rounds;

    mapping(uint32 => mapping(address => UserRoundData)) internal userRoundData;
    mapping(uint32 => mapping(uint32 => address)) internal seederByIndex;
    mapping(uint32 => FarmStats[GRID_SIZE]) internal farmStats;

    mapping(address => UserRewardData) public userRewardData;

    constructor(
        address _carrotToken,
        address _owner,
        address _drandOracle
    ) Ownable(_owner) {
        if (
            _carrotToken == address(0) ||
            _owner == address(0) ||
            _drandOracle == address(0)
        ) revert ZeroAddress();

        carrotToken = CarrotToken(_carrotToken);
        drandOracle = IDrandOracleQuicknet(_drandOracle);

        currentRound = 1;
        rounds[1].startTime = uint40(block.timestamp);
        rounds[1].state = RoundState.ACTIVE;
    }

    function _routeReferralFee(address referrer, uint128 fee) internal {
        if (fee == 0) return;
        if (referrer == address(0)) {
            protocolRevenueBalance += fee;
        } else {
            referralClaimable[referrer] += fee;
            emit ReferralAccrued(referrer, fee);
        }
    }
}
