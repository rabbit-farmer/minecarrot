// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "./FarmingProtocolStorage.sol";

abstract contract FarmingProtocolCore is FarmingProtocolStorage {
    function seed(uint8[] calldata farmIds, address referrer) external payable nonReentrant {
        if (farmIds.length == 0) revert InvalidSeedAmount();
        if (farmIds.length > GRID_SIZE) revert InvalidSeedAmount();
        if (msg.value == 0) revert InvalidSeedAmount();

        (uint128 amountPerFarm, uint128 referralFee) =
            _splitMsgValue(msg.value, farmIds.length);

        _seedCommon(msg.sender, farmIds, amountPerFarm, referrer, referralFee);
    }

    function _splitMsgValue(uint256 msgValue, uint256 farmCount)
        internal
        pure
        returns (uint128 amountPerFarm, uint128 referralFee)
    {
        uint128 effectiveSeed;
        unchecked {
            referralFee = uint128((msgValue * REFERRAL_FEE_BPS) / 10000);
            effectiveSeed = uint128(msgValue) - referralFee;
            amountPerFarm = effectiveSeed / uint128(farmCount);
        }
        if (effectiveSeed % farmCount != 0) revert InvalidSeedAmount();
        if (amountPerFarm < MIN_AMOUNT_PER_FARM) revert InvalidSeedAmount();
    }

    function _seedCommon(
        address user,
        uint8[] calldata farmIds,
        uint128 amountPerFarm,
        address referrer,
        uint128 referralFee
    ) internal {
        uint32 roundId = currentRound;
        Round storage round = rounds[roundId];
        if (round.state != RoundState.ACTIVE) revert RoundNotActive();
        if (block.timestamp >= round.startTime + ROUND_DURATION) revert RoundExpired();

        UserState storage state = userState[user];
        uint32 lastRound = state.lastRound;
        if (lastRound > 0 && lastRound != roundId) {
            RoundState prevState = rounds[lastRound].state;
            if (prevState == RoundState.RESOLVED || prevState == RoundState.EMERGENCY_SKIP) {
                UserRoundData storage prevUrd = userRoundData[lastRound][user];
                if (!prevUrd.nativeClaimed) _checkpoint(lastRound, user);
            }
        }

        state.lastRound = roundId;
        _routeReferralFee(referrer, referralFee);
        _applySeed(round, roundId, user, farmIds, amountPerFarm);

        emit Seeded(roundId, user, farmIds, amountPerFarm, referrer, referralFee);
    }

    function _drandRevealRoundFor(uint40 startTime) internal pure returns (uint64) {
        uint256 deadline = uint256(startTime) + ROUND_DURATION;
        uint64 currentDrandRound =
            uint64((deadline - DRAND_GENESIS_TIMESTAMP) / DRAND_PERIOD_SECONDS) + 1;
        return currentDrandRound + MIN_FUTURE_DRAND_ROUNDS;
    }

    function settleRound(uint32 roundId, bytes calldata sig) external nonReentrant {
        if (roundId != currentRound) revert NotCurrentRound();

        Round storage round = rounds[roundId];
        if (round.state != RoundState.ACTIVE) revert RoundNotActive();

        uint40 startTime = round.startTime;
        if (block.timestamp < uint256(startTime) + ROUND_DURATION)
            revert RoundStillActive();

        uint64 reveal = _drandRevealRoundFor(startTime);
        uint256 publishTime =
            uint256(DRAND_GENESIS_TIMESTAMP) + uint256(reveal - 1) * uint256(DRAND_PERIOD_SECONDS);
        if (block.timestamp < publishTime) revert DrandRoundNotPublishedYet();

        (bool ok, , bytes32 r) = drandOracle.verifyNormalized(reveal, sig);
        if (!ok) revert DrandSignatureInvalid();

        _resolveRound(roundId, uint256(r));
        _startNewRound();
    }

    function emergencySkip(uint32 roundId) external nonReentrant {
        if (roundId != currentRound) revert NotCurrentRound();

        Round storage round = rounds[roundId];
        if (round.state != RoundState.ACTIVE) revert RoundAlreadyResolved();

        uint40 startTime = round.startTime;
        if (block.timestamp < uint256(startTime) + ROUND_DURATION)
            revert RoundStillActive();

        uint64 reveal = _drandRevealRoundFor(startTime);
        uint256 publishTime =
            uint256(DRAND_GENESIS_TIMESTAMP) + uint256(reveal - 1) * uint256(DRAND_PERIOD_SECONDS);

        // Settlers race via settleRound during the stall window; no sig path here.
        if (block.timestamp < publishTime + DRAND_STALL_WINDOW) revert DrandStallWindowNotReached();

        round.state = RoundState.EMERGENCY_SKIP;
        _startNewRound();
        emit EmergencySkip(roundId);
    }

    function _resolveRound(uint32 roundId, uint256 randomness) internal {
        Round storage round = rounds[roundId];

        // Disjoint bit slices — moduli that share factors must not reuse the same bits.
        uint8 winningBlock = uint8(uint32(randomness) % GRID_SIZE);
        RewardMode mode = ((randomness >> 32) & 1) == 0 ? RewardMode.SPLIT : RewardMode.SINGLE;
        bool carrotPotTriggered = uint32(randomness >> 64) % CARROTPOT_CHANCE == 0;

        uint128 winnerTotal = farmStats[roundId][winningBlock].totalSeeded;
        bool hasWinners = winnerTotal > 0;

        uint128 revenueAdd;
        uint128 netPool;
        {
            uint128 totalDep = round.totalSeeded;
            uint128 protocolFee = uint128((uint256(totalDep) * PROTOCOL_FEE_BPS) / 10000);
            uint128 settlerReward = uint128((uint256(protocolFee) * SETTLER_BPS) / 10000);
            revenueAdd = protocolFee - settlerReward;
            if (settlerReward > 0) {
                settlerClaimable[msg.sender] += settlerReward;
                emit SettlerRewardAccrued(roundId, msg.sender, settlerReward);
            }
            netPool = totalDep - protocolFee;
        }

        address singleWinner;
        if (mode == RewardMode.SINGLE && hasWinners) {
            (mode, singleWinner) = _findSingleWinner(roundId, round.seederCount, winningBlock, winnerTotal, randomness >> 96);
        }

        if (!hasWinners && netPool > 0) {
            revenueAdd += netPool;
            netPool = 0;
        }

        uint128 emittedCarrotPotAmount;
        uint128 carrotReward;
        {
            uint128 newPool = carrotPotPool;
            if (hasWinners) {
                uint128 carrotPotPayout;
                if (carrotPotTriggered && newPool > 0) {
                    carrotPotPayout = newPool;
                    newPool = 0;
                }
                (emittedCarrotPotAmount, newPool, carrotReward) = _mintRoundCarrot(carrotPotPayout, newPool);
                newPool += CARROTPOT_INCREMENT;
            }
            // Single SSTORE — packed slot with protocolRevenueBalance.
            carrotPotPool = newPool;
            protocolRevenueBalance += revenueAdd;
        }

        // Single SSTORE — netPool + carrotReward share a slot.
        round.netPool = netPool;
        round.carrotReward = carrotReward;

        // Adjacent writes to slot 0 — optimizer batches into one SSTORE.
        round.winningBlock = winningBlock;
        round.carrotPotTriggered = carrotPotTriggered;
        round.mode = mode;
        round.singleWinner = singleWinner;
        round.state = RoundState.RESOLVED;

        emit RoundResolved(roundId, winningBlock, mode, carrotPotTriggered, emittedCarrotPotAmount);
    }

    function _findSingleWinner(
        uint32 roundId,
        uint32 seederCount,
        uint8 winningBlock,
        uint128 winnerTotal,
        uint256 randomness
    ) internal view returns (RewardMode mode, address winner) {
        if (seederCount > MAX_SEEDERS_FOR_SINGLE) return (RewardMode.SPLIT, address(0));

        mode = RewardMode.SINGLE;
        uint128 sample = uint128(randomness % winnerTotal);
        uint32 winnerMaskBit = uint32(1) << winningBlock;
        uint128 cumulative;
        for (uint32 i; i < seederCount;) {
            address addr = seederByIndex[roundId][i];
            UserRoundData storage urd = userRoundData[roundId][addr];
            if ((urd.farmMask & winnerMaskBit) != 0) {
                uint128 amt = urd.amountPerFarm;
                if (sample >= cumulative && sample < cumulative + amt) {
                    return (mode, addr);
                }
                unchecked { cumulative += amt; }
            }
            unchecked { ++i; }
        }
        // Unreachable when Σ(amountPerFarm of winning-farm seeders) == winnerTotal.
        revert InvariantViolation();
    }

    // try/catch so a mint revert (cap reached) doesn't strand the round.
    function _mintRoundCarrot(
        uint128 carrotPotAmount,
        uint128 currentPool
    ) internal returns (uint128 emittedCarrotPotAmount, uint128 newPool, uint128 carrotReward) {
        uint128 totalCarrotReward = CARROT_PER_ROUND + carrotPotAmount;

        try carrotToken.mint(address(this), totalCarrotReward) {
            emittedCarrotPotAmount = carrotPotAmount;
            newPool = currentPool;
            carrotReward = totalCarrotReward;
        } catch {
            newPool = carrotPotAmount > 0 ? currentPool + carrotPotAmount : currentPool;
        }
    }

    function _startNewRound() internal {
        currentRound++;

        Round storage newRound = rounds[currentRound];
        newRound.startTime = uint40(block.timestamp);
        newRound.state = RoundState.ACTIVE;

        emit RoundActivated(currentRound, uint40(block.timestamp));
    }

    function _applySeed(
        Round storage round,
        uint32 roundId,
        address user,
        uint8[] calldata farmIds,
        uint128 amountPerFarm
    ) internal {
        UserRoundData storage urd = userRoundData[roundId][user];
        if (urd.farmMask != 0) revert AlreadySeededThisRound();

        FarmStats[GRID_SIZE] storage farms = farmStats[roundId];

        uint32 mask;
        uint128 totalAmount;
        uint256 length = farmIds.length;
        for (uint256 i; i < length;) {
            uint8 farmId = farmIds[i];
            if (farmId >= GRID_SIZE) revert InvalidFarm();

            uint32 bit = uint32(1) << farmId;
            if (mask & bit != 0) revert FarmAlreadySeededByUser();
            mask |= bit;

            FarmStats storage farm = farms[farmId];
            unchecked {
                farm.totalSeeded = farm.totalSeeded + amountPerFarm;
                farm.seederCount = farm.seederCount + 1;
                totalAmount += amountPerFarm;
                ++i;
            }
        }

        urd.amountPerFarm = amountPerFarm;
        urd.farmMask = mask;

        uint32 seederIdx = round.seederCount;
        if (seederIdx == type(uint32).max) revert TooManySeedersInRound();

        seederByIndex[roundId][seederIdx] = user;
        unchecked {
            round.totalSeeded += totalAmount;
            round.seederCount = seederIdx + 1;
        }
    }

    function checkpoint() external nonReentrant {
        uint32 roundId = userState[msg.sender].lastRound;
        if (roundId == 0) revert NothingToClaim();
        _checkpoint(roundId, msg.sender);
    }

    function checkpointFor(uint32 roundId, address user) external nonReentrant {
        _checkpoint(roundId, user);
    }

    function _autoCheckpoint(address user, bool needNative, bool needCarrot) internal {
        uint32 lastRound = userState[user].lastRound;
        if (lastRound == 0) return;
        RoundState s = rounds[lastRound].state;
        if (s != RoundState.RESOLVED && s != RoundState.EMERGENCY_SKIP) return;
        UserRoundData storage urd = userRoundData[lastRound][user];
        if ((needNative && !urd.nativeClaimed) || (needCarrot && !urd.carrotClaimed)) {
            _checkpoint(lastRound, user);
        }
    }

    function _checkpoint(uint32 roundId, address user) internal {
        Round storage round = rounds[roundId];

        bool isEmergency = round.state == RoundState.EMERGENCY_SKIP;
        if (!isEmergency && round.state != RoundState.RESOLVED) revert RoundNotResolved();

        UserRoundData storage urd = userRoundData[roundId][user];
        bool nativeClaimed = urd.nativeClaimed;
        bool carrotClaimed = urd.carrotClaimed;
        if (nativeClaimed && carrotClaimed) return;

        uint32 farmMask = urd.farmMask;
        uint128 amountPerFarm = urd.amountPerFarm;

        if (isEmergency) {
            if (nativeClaimed) return;
            uint128 refundAmount = uint128(_popcount(farmMask)) * amountPerFarm;
            urd.nativeClaimed = true;
            urd.carrotClaimed = true;
            if (refundAmount == 0) return;
            userRewardData[user].unclaimedNative += refundAmount;
            emit EmergencyRefund(roundId, user, refundAmount);
            return;
        }

        uint8 winningBlock = round.winningBlock;
        uint128 userSeededOnWinner = (farmMask & (uint32(1) << winningBlock)) != 0
            ? amountPerFarm
            : 0;

        if (userSeededOnWinner == 0) {
            urd.nativeClaimed = true;
            urd.carrotClaimed = true;
            return;
        }

        uint128 winnerTotal = farmStats[roundId][winningBlock].totalSeeded;
        UserRewardData storage rewardData = userRewardData[user];

        if (!nativeClaimed) {
            uint128 nativeReward = uint128((uint256(round.netPool) * userSeededOnWinner) / winnerTotal);
            rewardData.unclaimedNative += nativeReward;
            emit NativeClaimed(roundId, user, nativeReward);
        }

        if (!carrotClaimed) {
            if (round.carrotReward > 0) {
                uint128 carrotReward;
                if (round.mode == RewardMode.SINGLE) {
                    if (round.singleWinner == user) {
                        carrotReward = round.carrotReward;
                    }
                } else {
                    carrotReward = uint128((uint256(round.carrotReward) * userSeededOnWinner) / winnerTotal);
                }

                if (carrotReward > 0) {
                    _updateUserRewards(user);
                    rewardData.unclaimedCarrot += carrotReward;
                    totalUnclaimedCarrot += carrotReward;
                    emit CarrotClaimed(user, carrotReward, 0);
                }
            }
        }

        // Both claim flags written together for optimizer batching.
        urd.nativeClaimed = true;
        urd.carrotClaimed = true;
    }

    function _updateUserRewards(address user) internal {
        UserRewardData storage userData = userRewardData[user];

        uint128 pending = uint128((uint256(userData.unclaimedCarrot) *
            uint256(globalRewardIndex - userData.rewardIndex)) / PRECISION);

        userData.accumulatedHarvested += pending;
        userData.rewardIndex = globalRewardIndex;
    }

    // SWAR popcount for uint32 (GRID_SIZE=25 fits in 32 bits).
    function _popcount(uint32 x) internal pure returns (uint32) {
        unchecked {
            x = x - ((x >> 1) & 0x55555555);
            x = (x & 0x33333333) + ((x >> 2) & 0x33333333);
            x = (x + (x >> 4)) & 0x0f0f0f0f;
            return (x * 0x01010101) >> 24;
        }
    }
}
