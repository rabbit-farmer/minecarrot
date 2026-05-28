// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

interface IDrandOracleQuicknet {
    function verifyNormalized(uint64 round, bytes calldata sig)
        external
        view
        returns (bool ok, bytes32 reserved, bytes32 randomness);
}
