// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IId20Gauge} from "../src/interfaces/IId20Gauge.sol";
import {Rewards} from "../src/Rewards.sol";

/// @notice Deploy {Rewards} for a single Id20 + matching gauge.
/// @dev Env: ID20, ID20_GAUGE. Optionally BROADCAST via forge script --broadcast.
contract DeployRewardsScript is Script {
    function run() public returns (Rewards deployed) {
        address id20 = vm.envAddress("ID20");
        address gauge = vm.envAddress("ID20_GAUGE");

        vm.startBroadcast();
        deployed = new Rewards(IERC20(id20), IId20Gauge(gauge));
        vm.stopBroadcast();
    }
}
