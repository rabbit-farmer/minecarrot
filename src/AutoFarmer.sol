// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import "./interfaces/IFarmingProtocol.sol";
import "./farming/FarmingProtocolTypes.sol";

contract AutoFarmer is ReentrancyGuardTransient {
    enum Strategy {
        RANDOM,
        PREFERRED,
        DISCRETIONARY
    }

    struct Config {
        address authority;
        Strategy strategy;
        bool autoReload;
        bool active;
        uint32 farmMask;
        uint24 lastSeededRound;
        uint16 remainingRounds;
        uint128 balance;
        uint128 amountPerFarm;
        address executor;
        uint96 fee;
        address referrer;
    }

    error ConfigNotActive();
    error ConfigAlreadyActive();
    error ConfigNotFound();
    error NotExecutor();
    error InsufficientBalance();
    error InvalidFarmMask();
    error InvalidAmountPerFarm();
    error TooManyBlocks();
    error NoRoundsRemaining();
    error RoundIdOverflow();
    error NoPendingRefund();
    error ReloadAmountMismatch(uint128 reportedAmount, uint128 receivedAmount);
    error OnlySelfCall();
    error InsufficientBatchGas();

    event ConfigUpdated(
        address indexed authority,
        address indexed executor,
        address indexed referrer,
        uint128 amountPerFarm,
        uint32 farmMask,
        Strategy strategy,
        bool autoReload,
        uint128 initialBalance,
        uint16 initialRounds,
        uint96 fee
    );
    event Funded(address indexed authority, uint128 amount, uint128 newBalance);
    event Withdrawn(address indexed authority, uint128 amount, uint128 newBalance);
    event Stopped(
        address indexed authority,
        uint128 refundedBalance,
        uint128 refundedFeeBalance
    );
    event ExecutedFor(
        uint32 indexed roundId,
        address indexed authority,
        address indexed executor,
        uint8[] farmIds,
        uint128 amountPerFarm,
        uint96 executorFee
    );
    event Reloaded(address indexed authority, uint128 amount);
    event RoundsAdded(address indexed authority, uint16 addedRounds, uint16 newRemainingRounds);
    event BatchSeedFailed(address indexed user, bytes reason);
    event BatchSeedStopped(uint256 stoppedAtIndex, uint256 totalUsers);
    event RefundQueued(address indexed authority, uint128 amount, uint128 newPendingRefund);
    event PendingRefundClaimed(address indexed authority, address indexed recipient, uint128 amount);
    event ActiveUserAdded(address indexed authority, uint256 indexInArray);
    event ActiveUserRemoved(address indexed authority);

    IFarmingProtocol public immutable farmingProtocol;

    mapping(address => Config) internal configs;
    mapping(address => uint128) public pendingRefunds;

    // activeUserIndex stores `arrayIndex + 1` so a natural 0 means "not in array".
    address[] public activeUsers;
    mapping(address => uint256) public activeUserIndex;

    uint256 public constant MIN_GAS_FOR_BATCH = 2_000_000;
    uint256 public constant MIN_GAS_RESERVE = 100_000;

    constructor(address _farmingProtocol) {
        if (_farmingProtocol == address(0)) revert ZeroAddress();
        farmingProtocol = IFarmingProtocol(_farmingProtocol);
    }

    function setConfig(
        uint128 amountPerFarm,
        uint32 farmMask,
        Strategy strategy,
        bool autoReload,
        uint16 rounds,
        address executor,
        uint96 fee,
        address referrer
    ) external payable nonReentrant {
        if (amountPerFarm < MIN_AMOUNT_PER_FARM) revert InvalidAmountPerFarm();
        if (configs[msg.sender].active) revert ConfigAlreadyActive();
        if (strategy == Strategy.PREFERRED && farmMask == 0) revert InvalidFarmMask();
        if (farmMask > ((1 << GRID_SIZE) - 1)) revert InvalidFarmMask();
        if (rounds == 0) revert NoRoundsRemaining();
        if (executor == address(0)) revert ZeroAddress();

        configs[msg.sender] = Config({
            authority: msg.sender,
            strategy: strategy,
            autoReload: autoReload,
            active: true,
            farmMask: farmMask,
            lastSeededRound: 0,
            remainingRounds: rounds,
            balance: uint128(msg.value),
            amountPerFarm: amountPerFarm,
            executor: executor,
            fee: fee,
            referrer: referrer
        });

        _addToActiveUsers(msg.sender);

        emit ConfigUpdated(
            msg.sender,
            executor,
            referrer,
            amountPerFarm,
            farmMask,
            strategy,
            autoReload,
            uint128(msg.value),
            rounds,
            fee
        );
        if (msg.value > 0) {
            emit Funded(msg.sender, uint128(msg.value), uint128(msg.value));
        }
    }

    function fund() external payable nonReentrant {
        Config storage cfg = configs[msg.sender];
        if (!cfg.active) revert ConfigNotFound();
        if (msg.value == 0) revert InvalidSeedAmount();

        cfg.balance += uint128(msg.value);
        emit Funded(msg.sender, uint128(msg.value), cfg.balance);
    }

    function withdraw(uint128 amount) external nonReentrant {
        Config storage cfg = configs[msg.sender];
        if (!cfg.active) revert ConfigNotFound();
        if (amount > cfg.balance) revert InsufficientBalance();

        cfg.balance -= amount;
        emit Withdrawn(msg.sender, amount, cfg.balance);

        (bool success, ) = msg.sender.call{value: amount}("");
        if (!success) revert TransferFailed();
    }

    function addRounds(uint16 additionalRounds) external nonReentrant {
        Config storage cfg = configs[msg.sender];
        if (!cfg.active) revert ConfigNotFound();
        if (additionalRounds == 0) revert NoRoundsRemaining();

        cfg.remainingRounds += additionalRounds;
        emit RoundsAdded(msg.sender, additionalRounds, cfg.remainingRounds);
    }

    function stop() external nonReentrant {
        _stop(msg.sender);
    }

    function stopFor(address user) external nonReentrant {
        if (msg.sender != configs[user].executor) revert NotExecutor();
        _stop(user);
    }

    function batchStopFor(address[] calldata users) external nonReentrant {
        for (uint256 i = 0; i < users.length; i++) {
            Config storage cfg = configs[users[i]];
            if (!cfg.active) continue;
            if (msg.sender != cfg.executor) continue;
            this.stopForBatch(users[i]);
        }
    }

    // Self-call wrapper: refund failure on one user must not abort the batch.
    function stopForBatch(address user) external {
        if (msg.sender != address(this)) revert NotExecutor();
        _stop(user);
    }

    function _stop(address user) internal {
        Config storage cfg = configs[user];
        if (!cfg.active) revert ConfigNotFound();

        uint128 refundBalance = cfg.balance;
        delete configs[user];
        _removeFromActiveUsers(user);

        emit Stopped(user, refundBalance, 0);

        if (refundBalance > 0) {
            (bool success, ) = user.call{value: refundBalance}("");
            if (!success) {
                pendingRefunds[user] += refundBalance;
                emit RefundQueued(user, refundBalance, pendingRefunds[user]);
            }
        }
    }

    function claimPendingRefund(address recipient) external nonReentrant {
        if (recipient == address(0)) revert ZeroAddress();

        uint128 pendingRefund = pendingRefunds[msg.sender];
        if (pendingRefund == 0) revert NoPendingRefund();

        pendingRefunds[msg.sender] = 0;

        (bool success, ) = recipient.call{value: pendingRefund}("");
        if (!success) revert TransferFailed();

        emit PendingRefundClaimed(msg.sender, recipient, pendingRefund);
    }

    function seedFor(address user, uint8[] calldata farmIds) external nonReentrant {
        if (msg.sender != configs[user].executor) revert NotExecutor();
        uint96 fee = _executeSeed(user, farmIds);

        if (fee > 0) {
            (bool success, ) = msg.sender.call{value: fee}("");
            if (!success) revert TransferFailed();
        }
    }

    function batchSeed(
        address[] calldata users,
        uint8[][] calldata farmIdsPerUser
    ) external nonReentrant {
        if (users.length != farmIdsPerUser.length) revert InvalidSeedAmount();
        if (gasleft() < MIN_GAS_FOR_BATCH) revert InsufficientBatchGas();

        uint256 totalFees = 0;
        uint256 reserve = MIN_GAS_RESERVE;

        for (uint256 i = 0; i < users.length; i++) {
            if (gasleft() < reserve) {
                emit BatchSeedStopped(i, users.length);
                break;
            }

            if (configs[users[i]].executor != msg.sender) continue;

            uint256 gasToForward = gasleft() - reserve;
            try this.seedForInternal{gas: gasToForward}(users[i], farmIdsPerUser[i]) returns (uint96 fee) {
                totalFees += fee;
            } catch (bytes memory reason) {
                emit BatchSeedFailed(users[i], reason);
            }
        }

        if (totalFees > 0) {
            (bool success, ) = msg.sender.call{value: totalFees}("");
            if (!success) revert TransferFailed();
        }
    }

    function seedForInternal(address user, uint8[] calldata farmIds) external returns (uint96) {
        if (msg.sender != address(this)) revert OnlySelfCall();
        return _executeSeed(user, farmIds);
    }

    // slither-disable-next-line arbitrary-send-eth
    function _executeSeed(
        address user,
        uint8[] calldata farmIds
    ) internal returns (uint96) {
        Config storage cfg = configs[user];
        if (!cfg.active) revert ConfigNotActive();
        if (cfg.remainingRounds == 0) revert NoRoundsRemaining();

        uint32 roundId = farmingProtocol.currentRound();
        if (roundId > type(uint24).max) revert RoundIdOverflow();

        (uint40 startTime, RoundState state) = _getRoundState(roundId);

        if (state != RoundState.ACTIVE) revert RoundNotActive();
        if (block.timestamp >= startTime + ROUND_DURATION) revert RoundExpired();
        if (cfg.lastSeededRound == roundId) revert AlreadySeededThisRound();

        uint8[] memory seedFarms = _getSeedFarms(user, roundId, cfg.strategy, cfg.farmMask, farmIds);
        if (seedFarms.length == 0) revert InvalidSeedAmount();

        uint96 fee = cfg.fee;
        uint256 seedAmount;
        uint256 msgValue;
        uint128 totalCost;
        unchecked {
            seedAmount = uint256(cfg.amountPerFarm) * seedFarms.length;
            // Inverts FP's 1% skim so amountPerFarm lands exactly.
            msgValue = (seedAmount * 10000) / (10000 - REFERRAL_FEE_BPS);
            totalCost = uint128(msgValue) + uint128(fee);
        }

        if (cfg.balance < totalCost) revert InsufficientBalance();

        _autoCheckpointAndReload(user, roundId, cfg);

        cfg.balance -= totalCost;
        cfg.remainingRounds--;
        cfg.lastSeededRound = uint24(roundId);

        farmingProtocol.seedFromDelegate{value: msgValue}(
            user, seedFarms, cfg.amountPerFarm, cfg.referrer
        );

        emit ExecutedFor(roundId, user, cfg.executor, seedFarms, cfg.amountPerFarm, fee);

        return fee;
    }

    function _getSeedFarms(
        address user,
        uint32 roundId,
        Strategy strategy,
        uint32 farmMask,
        uint8[] calldata providedFarms
    ) internal view returns (uint8[] memory) {
        if (strategy == Strategy.RANDOM) {
            return _generateRandomFarms(user, roundId, farmMask);
        } else if (strategy == Strategy.PREFERRED) {
            return _maskToFarmIds(farmMask);
        } else {
            uint8 numFarms = uint8(farmMask & 0xFF);
            if (numFarms == 0) numFarms = 1;
            if (numFarms > GRID_SIZE) numFarms = GRID_SIZE;
            if (providedFarms.length != numFarms) revert TooManyBlocks();

            uint8[] memory result = new uint8[](providedFarms.length);
            for (uint8 i = 0; i < providedFarms.length; i++) {
                result[i] = providedFarms[i];
            }
            return result;
        }
    }

    function _getRoundState(uint32 roundId) internal view returns (uint40 startTime, RoundState state) {
        (startTime,, state,,,,,,,) = farmingProtocol.rounds(roundId);
    }

    function _autoCheckpointAndReload(address user, uint32 roundId, Config storage cfg) internal {
        (, uint32 lastRound) = farmingProtocol.userState(user);
        if (lastRound > 0 && lastRound != roundId) {
            (, RoundState state) = _getRoundState(lastRound);
            if (state == RoundState.RESOLVED || state == RoundState.EMERGENCY_SKIP) {
                (bool nativeClaimed,) = farmingProtocol.roundClaimStatus(lastRound, user);
                if (!nativeClaimed) {
                    farmingProtocol.checkpointFor(lastRound, user);

                    if (cfg.autoReload) {
                        uint256 balanceBefore = address(this).balance;
                        uint128 reportedAmount = farmingProtocol.withdrawNativeToDelegate(user);
                        uint128 receivedAmount = uint128(address(this).balance - balanceBefore);

                        if (reportedAmount != receivedAmount) {
                            revert ReloadAmountMismatch(reportedAmount, receivedAmount);
                        }

                        if (receivedAmount > 0) {
                            cfg.balance += receivedAmount;
                            emit Reloaded(user, receivedAmount);
                        }
                    }
                }
            }
        }
    }

    // block.prevrandao: unpredictable pre-execution, fine for this anti-prediction use case.
    function _generateRandomFarms(
        address user,
        uint32 roundId,
        uint32 numFarmsOrMask
    ) internal view returns (uint8[] memory) {
        uint8 numFarms = uint8(numFarmsOrMask & 0xFF);
        if (numFarms == 0) numFarms = 1;
        if (numFarms > GRID_SIZE) numFarms = uint8(GRID_SIZE);

        uint8[GRID_SIZE] memory pool;
        for (uint8 i = 0; i < GRID_SIZE; i++) {
            pool[i] = i;
        }

        bytes32 seed = keccak256(abi.encodePacked(user, roundId, block.prevrandao));
        uint8[] memory result = new uint8[](numFarms);

        for (uint8 i = 0; i < numFarms; i++) {
            uint8 j = i + uint8(uint256(keccak256(abi.encodePacked(seed, i))) % (GRID_SIZE - i));
            (pool[i], pool[j]) = (pool[j], pool[i]);
            result[i] = pool[i];
        }

        return result;
    }

    function _addToActiveUsers(address user) internal {
        if (activeUserIndex[user] == 0) {
            activeUsers.push(user);
            uint256 newIndexPlusOne = activeUsers.length;
            activeUserIndex[user] = newIndexPlusOne;
            emit ActiveUserAdded(user, newIndexPlusOne - 1);
        }
    }

    function _removeFromActiveUsers(address user) internal {
        uint256 indexPlusOne = activeUserIndex[user];
        if (indexPlusOne == 0) return;

        uint256 index = indexPlusOne - 1;
        uint256 lastIndex = activeUsers.length - 1;

        if (index != lastIndex) {
            address lastUser = activeUsers[lastIndex];
            activeUsers[index] = lastUser;
            activeUserIndex[lastUser] = indexPlusOne;
        }

        activeUsers.pop();
        activeUserIndex[user] = 0;
        emit ActiveUserRemoved(user);
    }

    function _maskToFarmIds(uint32 mask) internal pure returns (uint8[] memory) {
        uint8[GRID_SIZE] memory temp;
        uint8 count = 0;

        for (uint8 i = 0; i < GRID_SIZE;) {
            if ((mask & (1 << i)) != 0) {
                temp[count] = i;
                unchecked { ++count; }
            }
            unchecked { ++i; }
        }

        uint8[] memory farmIds = new uint8[](count);
        for (uint8 i = 0; i < count;) {
            farmIds[i] = temp[i];
            unchecked { ++i; }
        }

        return farmIds;
    }

    function getConfig(address user) external view returns (Config memory) {
        return configs[user];
    }

    // reason codes: 0=ok, 1=inactive, 2=already seeded, 3=insufficient balance,
    //               4=round not active/expired, 5=no rounds remaining, 6=round id overflow.
    function canSeed(address user) public view returns (bool eligible, uint8 reason) {
        Config storage cfg = configs[user];

        if (!cfg.active) return (false, 1);
        if (cfg.remainingRounds == 0) return (false, 5);

        uint32 roundId = farmingProtocol.currentRound();
        if (roundId > type(uint24).max) return (false, 6);
        if (cfg.lastSeededRound == roundId) return (false, 2);

        uint8 numFarms;
        if (cfg.strategy == Strategy.PREFERRED) {
            uint32 mask = cfg.farmMask;
            while (mask != 0) {
                mask &= (mask - 1);
                unchecked { ++numFarms; }
            }
        } else {
            numFarms = uint8(cfg.farmMask & 0xFF);
            if (numFarms == 0) numFarms = 1;
            if (numFarms > GRID_SIZE) numFarms = GRID_SIZE;
        }

        uint256 seedAmount = uint256(cfg.amountPerFarm) * numFarms;
        uint256 msgValue = (seedAmount * 10000) / (10000 - REFERRAL_FEE_BPS);
        uint128 totalCost = uint128(msgValue) + uint128(cfg.fee);
        if (cfg.balance < totalCost) return (false, 3);

        (uint40 startTime, RoundState state) = _getRoundState(roundId);
        if (state != RoundState.ACTIVE) return (false, 4);
        if (block.timestamp >= startTime + ROUND_DURATION) return (false, 4);

        return (true, 0);
    }

    function batchCanSeed(address[] calldata users) external view returns (bool[] memory eligibilities, uint8[] memory reasons) {
        eligibilities = new bool[](users.length);
        reasons = new uint8[](users.length);

        for (uint256 i = 0; i < users.length; i++) {
            (eligibilities[i], reasons[i]) = canSeed(users[i]);
        }
    }

    function getActiveUserCount() external view returns (uint256) {
        return activeUsers.length;
    }

    function getActiveUsers(uint256 offset, uint256 limit) external view returns (address[] memory users) {
        uint256 total = activeUsers.length;
        if (offset >= total) return new address[](0);

        uint256 end = offset + limit;
        if (end > total) end = total;
        uint256 count = end - offset;

        users = new address[](count);
        for (uint256 i = 0; i < count; i++) {
            users[i] = activeUsers[offset + i];
        }
    }

    receive() external payable {}
}
