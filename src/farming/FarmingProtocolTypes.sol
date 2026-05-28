// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

uint8 constant GRID_SIZE = 25;
uint256 constant ROUND_DURATION = 60;
uint256 constant PRECISION = 1e18;

uint16 constant PROTOCOL_FEE_BPS = 1000;
uint16 constant REFERRAL_FEE_BPS = 100;
uint16 constant SETTLER_BPS = 500;
uint16 constant HARVESTING_FEE_BPS = 1000;

uint16 constant CARROTPOT_CHANCE = 625;

uint128 constant CARROT_PER_ROUND = 1e18;
uint128 constant CARROTPOT_INCREMENT = 0.2e18;

uint128 constant MIN_AMOUNT_PER_FARM = 1e12;

// Above this seeder count, SINGLE-mode falls back to SPLIT (settler iteration cap).
uint32 constant MAX_SEEDERS_FOR_SINGLE = 2000;

uint64 constant MIN_FUTURE_DRAND_ROUNDS = 2;
uint256 constant DRAND_STALL_WINDOW = 1 hours;

uint64 constant DRAND_PERIOD_SECONDS = 3;
uint64 constant DRAND_GENESIS_TIMESTAMP = 1692803367;


enum RoundState {
    ACTIVE,
    RESOLVED,
    EMERGENCY_SKIP
}

enum RewardMode {
    SPLIT,
    SINGLE
}

struct Round {
    // slot 0
    uint40 startTime;
    uint8 winningBlock;
    RoundState state;
    RewardMode mode;
    bool carrotPotTriggered;
    address singleWinner;
    // slot 1
    uint128 totalSeeded;
    uint32 seederCount;
    // slot 2
    uint128 netPool;
    uint128 carrotReward;
}

struct UserRoundData {
    uint128 amountPerFarm;
    uint32 farmMask;
    bool nativeClaimed;
    bool carrotClaimed;
}

struct FarmStats {
    uint128 totalSeeded;
    uint32 seederCount;
}

struct UserState {
    address delegate;
    uint32 lastRound;
}

struct UserRewardData {
    uint128 unclaimedNative;
    uint128 unclaimedCarrot;
    uint128 rewardIndex;
    uint128 accumulatedHarvested;
}

struct WinnerInfo {
    bool isWinner;
    uint128 seededAmount;
    uint128 nativeReward;
    uint128 carrotReward;
}

error RoundNotActive();
error RoundNotResolved();
error NotCurrentRound();
error RoundAlreadyResolved();
error InvalidFarm();
error InvalidSeedAmount();
error RoundStillActive();
error NothingToClaim();
error ZeroAddress();
error TransferFailed();
error RoundExpired();
error AlreadySeededThisRound();
error FarmAlreadySeededByUser();

error DrandRoundNotPublishedYet();
error DrandSignatureInvalid();
error DrandStallWindowNotReached();
error TooManySeedersInRound();

error InvariantViolation();

error TreasuryNotSet();

error NotDelegate();

event Seeded(
    uint32 indexed roundId,
    address indexed user,
    uint8[] farmIds,
    uint128 amountPerFarm,
    address referrer,
    uint128 referralFee
);

event RoundActivated(uint32 indexed roundId, uint40 startTime);

event RoundResolved(
    uint32 indexed roundId,
    uint8 winningBlock,
    RewardMode mode,
    bool carrotPotTriggered,
    uint128 carrotPotAmount
);

event CarrotClaimed(address indexed user, uint128 amount, uint128 harvestingFee);

event NativeClaimed(
    uint32 indexed roundId,
    address indexed user,
    uint128 amount
);

event NativeWithdrawn(address indexed user, uint128 amount);

event HarvestedCarrotDistributed(uint128 amount, uint128 newGlobalIndex);

event ProtocolRevenueWithdrawn(address indexed treasury, uint128 amount);
event TreasurySet(address indexed oldTreasury, address indexed newTreasury);

event DelegateSet(address indexed user, address indexed delegate);

event ReferralAccrued(address indexed referrer, uint128 amount);
event ReferralClaimed(address indexed referrer, address indexed recipient, uint128 amount);

event SettlerRewardAccrued(uint32 indexed roundId, address indexed settler, uint128 amount);
event SettlerRewardClaimed(address indexed settler, address indexed recipient, uint128 amount);

event EmergencySkip(uint32 indexed roundId);
event EmergencyRefund(uint32 indexed roundId, address indexed user, uint128 amount);
