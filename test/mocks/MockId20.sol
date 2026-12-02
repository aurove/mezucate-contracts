// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

import {IAuroveId20} from "../../src/interfaces/IAuroveId20.sol";

/// @dev Minimal Id20 stand-in with optional upstream harvest into a mock gauge.
contract MockId20 is ERC20, IAuroveId20 {
    address public override rewardSink;
    uint256 public nextHarvest;

    constructor() ERC20("Mock Id20", "mID20") {}

    function setRewardSink(address sink) external {
        rewardSink = sink;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setNextHarvest(uint256 amount) external {
        nextHarvest = amount;
    }

    /// @dev Mints `nextHarvest` Id20 to the gauge and clears the pending amount.
    function claimRewards() external override returns (uint256 claimed) {
        claimed = nextHarvest;
        nextHarvest = 0;
        if (claimed == 0) return 0;
        _mint(rewardSink, claimed);
    }
}
