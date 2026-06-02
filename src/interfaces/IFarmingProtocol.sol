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

    function userState(address user) external view returns (address delegate, uint32 lastRound);

    function withdrawProtocolRevenue() external;

    function protocolRevenueBalance() external view returns (uint128);

    function treasury() external view returns (address);

    function currentRound() external view returns (uint32);

    function getRoundState(uint32 roundId) external view returns (uint40 startTime, RoundState state);

    function roundClaimStatus(uint32 roundId, address user) external view returns (
        bool nativeClaimed,
        bool carrotClaimed
    );
}
