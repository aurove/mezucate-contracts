// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IId20Gauge} from "../../../src/interfaces/IId20Gauge.sol";

/// @notice Extends mezucate's gauge view with mainnet `notifyReward`.
interface IId20GaugeFork is IId20Gauge {
    function notifyReward() external returns (uint256 amount);
}
