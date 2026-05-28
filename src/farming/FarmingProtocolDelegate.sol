// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "./FarmingProtocolPayouts.sol";

abstract contract FarmingProtocolDelegate is FarmingProtocolPayouts {
    function setDelegate(address delegate) external nonReentrant {
        address current = userState[msg.sender].delegate;

        // Drain unclaimed native before swapping so the outgoing delegate cannot
        // race the user's revoke via withdrawNativeToDelegate.
        if (current != delegate && current != address(0)) {
            _autoCheckpoint(msg.sender, true, false);
            uint128 amount = userRewardData[msg.sender].unclaimedNative;
            if (amount > 0) {
                userRewardData[msg.sender].unclaimedNative = 0;
                emit NativeWithdrawn(msg.sender, amount);
                (bool success,) = msg.sender.call{value: amount}("");
                if (!success) revert TransferFailed();
            }
        }

        userState[msg.sender].delegate = delegate;
        emit DelegateSet(msg.sender, delegate);
    }

    function seedFromDelegate(
        address user,
        uint8[] calldata farmIds,
        uint128 amountPerFarm,
        address referrer
    ) external payable nonReentrant {
        if (msg.sender != userState[user].delegate) revert NotDelegate();
        if (farmIds.length == 0) revert InvalidSeedAmount();
        if (farmIds.length > GRID_SIZE) revert InvalidSeedAmount();
        if (msg.value == 0) revert InvalidSeedAmount();

        (uint128 derivedAmountPerFarm, uint128 referralFee) =
            _splitMsgValue(msg.value, farmIds.length);
        if (derivedAmountPerFarm != amountPerFarm) revert InvalidSeedAmount();

        _seedCommon(user, farmIds, amountPerFarm, referrer, referralFee);
    }

    function withdrawNativeToDelegate(address user) external nonReentrant returns (uint128 amount) {
        if (msg.sender != userState[user].delegate) revert NotDelegate();

        amount = userRewardData[user].unclaimedNative;
        if (amount == 0) return 0;

        userRewardData[user].unclaimedNative = 0;

        emit NativeWithdrawn(user, amount);

        (bool success,) = msg.sender.call{value: amount}("");
        if (!success) revert TransferFailed();
    }

    function withdrawAllAndRevoke() external nonReentrant {
        _withdrawAll(msg.sender, false);

        if (userState[msg.sender].delegate != address(0)) {
            userState[msg.sender].delegate = address(0);
            emit DelegateSet(msg.sender, address(0));
        }
    }
}
