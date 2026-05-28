# MineCarrot

MineCarrot is a mining protocol on MegaETH. The protocol is built around farming primitives — seeding, harvesting, and staking.  
There is no admin fee. The only fee is a 1% referral fee, open to anyone who brings in growth.

## Contracts

- [`FarmingProtocol`](src/FarmingProtocol.sol) - Seeds, settles via drand, distributes rewards. Holds its own ETH + CARROT.
- [`CarrotToken`](src/CarrotToken.sol) - ERC20 with 5M hard cap.
- [`Staking`](src/Staking.sol) - CARROT staking with Synthetix-style yield. Ownerless; `distributeYield` is permissionless.
- [`Treasury`](src/Treasury.sol) - Pulls protocol revenue, buys back CARROT via Kumbaya
- [`AutoFarmer`](src/AutoFarmer.sol) - Per-user automation. Ownerless. Each user picks their own executor and authorizes via `FarmingProtocol.setDelegate`.

## FarmingProtocol Modules

- [`FarmingProtocolTypes`](src/farming/FarmingProtocolTypes.sol) - Constants, structs, errors, events.
- [`FarmingProtocolStorage`](src/farming/FarmingProtocolStorage.sol) - State variables.
- [`FarmingProtocolCore`](src/farming/FarmingProtocolCore.sol) - Seed + permissionless settle (drand verify + resolve + next round) + emergencySkip + checkpoint/claim logic.
- [`FarmingProtocolPayouts`](src/farming/FarmingProtocolPayouts.sol) - `setTreasury` (only owner power) + permissionless `withdrawProtocolRevenue` / `claimReferral` / `claimSettlerReward` + user withdrawals.
- [`FarmingProtocolDelegate`](src/farming/FarmingProtocolDelegate.sol) - `setDelegate` + `seedFromDelegate` + delegate-side withdrawals.
- [`FarmingProtocolView`](src/farming/FarmingProtocolView.sol) - View functions.

## Interfaces

- [`IDrandOracleQuicknet`](src/farming/IDrandOracleQuicknet.sol) - MegaETH native VRF interface.
- [`IFarmingProtocol`](src/interfaces/IFarmingProtocol.sol)
- [`IUniswapV3`](src/interfaces/IUniswapV3.sol) - Uniswap V3-spec router/pool interfaces + minimal TWAP math (TickMath, FullMath, OracleLibrary). Used against Kumbaya's deployment on MegaETH (Kumbaya is a V3 fork — wire-compatible ABI, different pool init code hash + factory addresses).
