// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "../farming/FarmingProtocolTypes.sol";

interface IFarmingProtocol {
    function seedFromDelegate(
        address user,
        uint8[] calldata farmIds,
        uint128 amountPerFarm,
        address referrer
    ) external payable;

    function checkpointFor(uint32 roundId, address user) external;

    function withdrawNativeToDelegate(address user) external returns (uint128 amount);

    function setDelegate(address delegate) external;

    function userState(address user) external view returns (address delegate, uint32 lastRound);

    function claimReferral(address recipient) external;

    function claimSettlerReward(address recipient) external;

    function referralClaimable(address referrer) external view returns (uint128);

    function settlerClaimable(address settler) external view returns (uint128);

    function withdrawProtocolRevenue() external;

    function protocolRevenueBalance() external view returns (uint128);

    function treasury() external view returns (address);

    function setTreasury(address newTreasury) external;

    function currentRound() external view returns (uint32);

    // Keep in sync with the Round struct in FarmingProtocolTypes.
    function rounds(uint32 roundId) external view returns (
        uint40 startTime,
        uint8 winningBlock,
        RoundState state,
        RewardMode mode,
        bool carrotPotTriggered,
        address singleWinner,
        uint128 totalSeeded,
        uint32 seederCount,
        uint128 netPool,
        uint128 carrotReward
    );

    function roundClaimStatus(uint32 roundId, address user) external view returns (
        bool nativeClaimed,
        bool carrotClaimed
    );

    function userRewardData(address user) external view returns (
        uint128 unclaimedNative,
        uint128 unclaimedCarrot,
        uint128 rewardIndex,
        uint128 accumulatedHarvested
    );
}
