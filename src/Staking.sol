// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import "./CarrotToken.sol";

contract Staking is ReentrancyGuardTransient {
    using SafeERC20 for CarrotToken;

    uint256 private constant PRECISION = 1e18;
    uint256 public constant UNSTAKE_COOLDOWN = 1 days;

    CarrotToken public immutable carrotToken;

    uint256 public totalStaked;
    uint256 public rewardPerTokenStored;

    struct UserStake {
        uint128 balance;
    }

    struct UnstakeRequest {
        uint128 amount;
        uint64 availableAt;
    }

    mapping(address => UserStake) public userStake;
    mapping(address => UnstakeRequest) public unstakeRequests;
    mapping(address => uint256) public userRewardPerTokenPaid;
    mapping(address => uint256) public rewards;

    error ZeroAmount();
    error ZeroAddress();
    error CooldownNotElapsed(uint256 availableAt);
    error NoActiveRequest();
    error ActiveRequestExists();
    error RequestExceedsBalance();
    error NoStakers();

    event Staked(address indexed user, uint256 amount);
    event Withdrawn(address indexed user, uint256 amount);
    event RewardClaimed(address indexed user, uint256 amount);
    event YieldDistributed(address indexed source, uint256 amount, uint256 newRewardPerToken);
    event UnstakeRequested(address indexed user, uint128 amount, uint64 availableAt);
    event UnstakeCancelled(address indexed user, uint128 amount);

    modifier updateReward(address account) {
        if (account != address(0)) {
            rewards[account] = earned(account);
            userRewardPerTokenPaid[account] = rewardPerTokenStored;
        }
        _;
    }

    constructor(address _carrotToken) {
        if (_carrotToken == address(0)) revert ZeroAddress();
        carrotToken = CarrotToken(_carrotToken);
    }

    function stakedBalance(address user) external view returns (uint256) {
        return userStake[user].balance;
    }

    function stake(uint256 amount) external nonReentrant updateReward(msg.sender) {
        _stake(msg.sender, amount);
    }

    function stakeWithPermit(
        uint256 amount,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant updateReward(msg.sender) {
        // try/catch: a redundant permit (front-run) must not block a valid stake.
        try IERC20Permit(address(carrotToken)).permit(
            msg.sender,
            address(this),
            amount,
            deadline,
            v,
            r,
            s
        ) {} catch {}
        _stake(msg.sender, amount);
    }

    function _stake(address user, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();

        UserStake storage us = userStake[user];
        unchecked {
            us.balance = us.balance + uint128(amount);
            totalStaked += amount;
        }

        carrotToken.safeTransferFrom(user, address(this), amount);

        emit Staked(user, amount);
    }

    function requestUnstake(uint128 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (unstakeRequests[msg.sender].amount != 0) revert ActiveRequestExists();
        if (amount > userStake[msg.sender].balance) revert RequestExceedsBalance();

        uint64 availableAt = uint64(block.timestamp + UNSTAKE_COOLDOWN);
        unstakeRequests[msg.sender] = UnstakeRequest({amount: amount, availableAt: availableAt});

        emit UnstakeRequested(msg.sender, amount, availableAt);
    }

    function cancelUnstake() external nonReentrant {
        uint128 amount = unstakeRequests[msg.sender].amount;
        if (amount == 0) revert NoActiveRequest();

        delete unstakeRequests[msg.sender];

        emit UnstakeCancelled(msg.sender, amount);
    }

    function withdraw() external nonReentrant updateReward(msg.sender) {
        UnstakeRequest memory req = unstakeRequests[msg.sender];
        if (req.amount == 0) revert NoActiveRequest();
        if (block.timestamp < req.availableAt) revert CooldownNotElapsed(req.availableAt);

        delete unstakeRequests[msg.sender];

        UserStake storage us = userStake[msg.sender];
        unchecked {
            us.balance = us.balance - req.amount;
            totalStaked -= req.amount;
        }

        carrotToken.safeTransfer(msg.sender, req.amount);

        emit Withdrawn(msg.sender, req.amount);
    }

    function claim() external nonReentrant updateReward(msg.sender) {
        uint256 reward = rewards[msg.sender];
        if (reward == 0) revert ZeroAmount();

        rewards[msg.sender] = 0;

        carrotToken.safeTransfer(msg.sender, reward);

        emit RewardClaimed(msg.sender, reward);
    }

    function distributeYield(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        uint256 staked = totalStaked;
        if (staked == 0) revert NoStakers();

        carrotToken.safeTransferFrom(msg.sender, address(this), amount);

        rewardPerTokenStored += (amount * PRECISION) / staked;
        emit YieldDistributed(msg.sender, amount, rewardPerTokenStored);
    }

    function earned(address account) public view returns (uint256) {
        return
            (uint256(userStake[account].balance) *
                (rewardPerTokenStored - userRewardPerTokenPaid[account])) /
            PRECISION +
            rewards[account];
    }
}
