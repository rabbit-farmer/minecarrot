// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./FarmingProtocolCore.sol";

abstract contract FarmingProtocolPayouts is FarmingProtocolCore {
    using SafeERC20 for IERC20;

    function withdrawProtocolRevenue() external nonReentrant {
        address sink = treasury;
        if (sink == address(0)) revert TreasuryNotSet();

        uint128 amount = protocolRevenueBalance;
        if (amount == 0) revert NothingToClaim();

        protocolRevenueBalance = 0;

        emit ProtocolRevenueWithdrawn(sink, amount);

        (bool success,) = sink.call{value: amount}("");
        if (!success) revert TransferFailed();
    }

    function setTreasury(address newTreasury) external onlyOwner {
        if (newTreasury == address(0)) revert ZeroAddress();
        address old = treasury;
        treasury = newTreasury;
        emit TreasurySet(old, newTreasury);
    }

    function claimReferral(address recipient) external nonReentrant {
        if (recipient == address(0)) revert ZeroAddress();

        uint128 amount = referralClaimable[msg.sender];
        if (amount == 0) revert NothingToClaim();

        referralClaimable[msg.sender] = 0;

        emit ReferralClaimed(msg.sender, recipient, amount);

        (bool success,) = recipient.call{value: amount}("");
        if (!success) revert TransferFailed();
    }

    function claimSettlerReward(address recipient) external nonReentrant {
        if (recipient == address(0)) revert ZeroAddress();

        uint128 amount = settlerClaimable[msg.sender];
        if (amount == 0) revert NothingToClaim();

        settlerClaimable[msg.sender] = 0;

        emit SettlerRewardClaimed(msg.sender, recipient, amount);

        (bool success,) = recipient.call{value: amount}("");
        if (!success) revert TransferFailed();
    }

    function withdrawNative() external nonReentrant {
        _autoCheckpoint(msg.sender, true, false);

        uint128 amount = userRewardData[msg.sender].unclaimedNative;
        if (amount == 0) revert NothingToClaim();

        userRewardData[msg.sender].unclaimedNative = 0;

        emit NativeWithdrawn(msg.sender, amount);

        (bool success,) = msg.sender.call{value: amount}("");
        if (!success) revert TransferFailed();
    }

    function withdrawCarrot() external nonReentrant {
        _autoCheckpoint(msg.sender, false, true);
        if (!_flushCarrot(msg.sender)) revert NothingToClaim();
    }

    function withdrawAll() external nonReentrant {
        _withdrawAll(msg.sender, true);
    }

    function _withdrawAll(address user, bool revertIfEmpty) internal {
        _autoCheckpoint(user, true, true);

        UserRewardData storage rewardData = userRewardData[user];
        uint128 nativeAmount = rewardData.unclaimedNative;
        bool didNative;
        if (nativeAmount > 0) {
            rewardData.unclaimedNative = 0;
            emit NativeWithdrawn(user, nativeAmount);
            (bool success,) = user.call{value: nativeAmount}("");
            if (!success) revert TransferFailed();
            didNative = true;
        }

        bool didCarrot = _flushCarrot(user);

        if (!didNative && !didCarrot && revertIfEmpty) revert NothingToClaim();
    }

    function _flushCarrot(address user) internal returns (bool) {
        _updateUserRewards(user);

        UserRewardData storage userData = userRewardData[user];
        uint128 unclaimed = userData.unclaimedCarrot;
        uint128 harvested = userData.accumulatedHarvested;
        if (unclaimed == 0 && harvested == 0) return false;

        uint128 fee = uint128((uint256(unclaimed) * HARVESTING_FEE_BPS) / 10000);

        userData.unclaimedCarrot = 0;
        userData.accumulatedHarvested = 0;
        totalUnclaimedCarrot -= unclaimed;

        if (fee > 0) {
            if (totalUnclaimedCarrot > 0) _distributeHarvestingFee(fee, totalUnclaimedCarrot);
            else _burnUndistributableHarvestingFee(fee);
        }

        uint128 total = unclaimed - fee + harvested;
        IERC20(address(carrotToken)).safeTransfer(user, total);
        emit CarrotClaimed(user, total, fee);
        return true;
    }

    function _distributeHarvestingFee(uint128 harvestingFee, uint128 remainingUnclaimedCarrot) internal {
        uint256 increment = (uint256(harvestingFee) * PRECISION) / uint256(remainingUnclaimedCarrot);

        // Dust guard: 0 increment would strand the fee — burn instead.
        if (increment == 0) {
            _burnUndistributableHarvestingFee(harvestingFee);
            return;
        }

        uint256 newGlobalIndex = uint256(globalRewardIndex) + increment;

        if (newGlobalIndex > type(uint128).max) {
            _burnUndistributableHarvestingFee(harvestingFee);
            return;
        }

        globalRewardIndex = uint128(newGlobalIndex);
        emit HarvestedCarrotDistributed(harvestingFee, globalRewardIndex);
    }

    function _burnUndistributableHarvestingFee(uint128 harvestingFee) internal {
        carrotToken.burn(harvestingFee);
    }
}
