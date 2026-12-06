// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @dev Minimal Id20 stand-in for Campaign tests.
contract MockId20 is ERC20 {
    address public rewardSink;

    constructor() ERC20("Mock Id20", "mID20") {}

    function setRewardSink(address sink) external {
        rewardSink = sink;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
