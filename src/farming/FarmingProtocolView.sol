// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "./FarmingProtocolStorage.sol";

abstract contract FarmingProtocolView is FarmingProtocolStorage {
    function getPendingHarvested(address user) external view returns (uint128) {
        UserRewardData storage userData = userRewardData[user];

        uint128 pending = uint128((uint256(userData.unclaimedCarrot) *
            uint256(globalRewardIndex - userData.rewardIndex)) / PRECISION);

        return userData.accumulatedHarvested + pending;
    }

    function getFarmStatsForRound(uint32 roundId)
        external
        view
        returns (uint128[GRID_SIZE] memory amounts, uint32[GRID_SIZE] memory seederCounts)
    {
        FarmStats[GRID_SIZE] storage farms = farmStats[roundId];
        for (uint256 i; i < GRID_SIZE; ++i) {
            FarmStats storage f = farms[i];
            amounts[i] = f.totalSeeded;
            seederCounts[i] = f.seederCount;
        }
    }

    function getUserSeededForRound(uint32 roundId, address user) external view returns (uint128[GRID_SIZE] memory seeded) {
        UserRoundData storage urd = userRoundData[roundId][user];
        uint32 mask = urd.farmMask;
        uint128 amount = urd.amountPerFarm;
        for (uint8 i; i < GRID_SIZE; ++i) {
            if ((mask & (uint32(1) << i)) != 0) seeded[i] = amount;
        }
    }

    function getWinnerInfo(uint32 roundId, address user) external view returns (WinnerInfo memory info) {
        Round storage round = rounds[roundId];
        if (round.state != RoundState.RESOLVED) return info;

        UserRoundData storage urd = userRoundData[roundId][user];
        uint8 wBlock = round.winningBlock;
        uint128 userDep = (urd.farmMask & (uint32(1) << wBlock)) != 0
            ? urd.amountPerFarm
            : 0;
        if (userDep == 0) return info;

        uint128 winnerTotal = farmStats[roundId][wBlock].totalSeeded;
        if (winnerTotal == 0) return info;

        info.isWinner = true;
        info.seededAmount = userDep;
        info.nativeReward = uint128((uint256(round.netPool) * userDep) / winnerTotal);

        if (round.carrotReward > 0) {
            if (round.mode == RewardMode.SINGLE) {
                if (round.singleWinner == user) {
                    info.carrotReward = round.carrotReward;
                }
            } else {
                info.carrotReward = uint128((uint256(round.carrotReward) * userDep) / winnerTotal);
            }
        }
    }

    function roundClaimStatus(uint32 roundId, address user) external view returns (bool nativeClaimed, bool carrotClaimed) {
        UserRoundData storage urd = userRoundData[roundId][user];
        return (urd.nativeClaimed, urd.carrotClaimed);
    }

    // Reads only slot 0 (startTime + state) vs the full 3-slot rounds() getter.
    function getRoundState(uint32 roundId) external view returns (uint40 startTime, RoundState state) {
        Round storage round = rounds[roundId];
        return (round.startTime, round.state);
    }
}
