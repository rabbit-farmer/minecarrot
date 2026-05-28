// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "./farming/FarmingProtocolDelegate.sol";
import "./farming/FarmingProtocolView.sol";

contract FarmingProtocol is FarmingProtocolDelegate, FarmingProtocolView {
    constructor(
        address _carrotToken,
        address _owner,
        address _drandOracle
    ) FarmingProtocolStorage(_carrotToken, _owner, _drandOracle) {}

    receive() external payable {}
}
