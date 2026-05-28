// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Capped.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import "@openzeppelin/contracts/access/Ownable2Step.sol";

contract CarrotToken is ERC20, ERC20Capped, ERC20Permit, Ownable2Step {
    mapping(address => bool) public isMinter;

    error NotMinter();
    error ZeroAddress();

    event MinterSet(address indexed minter, bool status);

    constructor(address _owner)
        ERC20("CARROT", "CARROT")
        ERC20Capped(5_000_000 * 1e18)
        ERC20Permit("CARROT")
        Ownable(_owner)
    {
        if (_owner == address(0)) revert ZeroAddress();
    }

    function mint(address to, uint256 amount) external {
        if (!isMinter[msg.sender]) revert NotMinter();
        _mint(to, amount);
    }

    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }

    function setMinter(address minter, bool status) external onlyOwner {
        if (minter == address(0)) revert ZeroAddress();
        isMinter[minter] = status;
        emit MinterSet(minter, status);
    }

    function _update(address from, address to, uint256 value)
        internal
        virtual
        override(ERC20, ERC20Capped)
    {
        super._update(from, to, value);
    }
}
