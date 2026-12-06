// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {DeployRewardsScript} from "../script/DeployRewards.s.sol";
import {Rewards} from "../src/Rewards.sol";
import {RewardsFactory} from "../src/RewardsFactory.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

/// @dev Single test so `vm.setEnv` cannot race with parallel forge workers.
contract DeployRewardsScriptTest is Test {
    function test_DeployRewardsScriptCoversFactoryCreateAndDeterministicPaths() public {
        vm.setEnv("ID20", vm.toString(address(0)));
        vm.setEnv("ID20_GAUGE", vm.toString(address(0)));
        vm.setEnv("SALT", vm.toString(bytes32(0)));

        DeployRewardsScript script = new DeployRewardsScript();
        (RewardsFactory factoryOnly, address rewardsNone) = script.run();
        assertTrue(address(factoryOnly) != address(0));
        assertTrue(factoryOnly.implementation() != address(0));
        assertEq(rewardsNone, address(0));

        MockId20 token = new MockId20();
        MockId20Gauge gauge = new MockId20Gauge(token);
        vm.setEnv("ID20", vm.toString(address(token)));
        vm.setEnv("ID20_GAUGE", vm.toString(address(gauge)));
        vm.setEnv("MAX_RECIPIENTS", "3");
        vm.setEnv("SALT", vm.toString(bytes32(0)));

        (RewardsFactory factoryCreate, address rewardsCreate) = script.run();
        assertTrue(factoryCreate.isSystem(rewardsCreate));
        assertEq(factoryCreate.systemsCount(address(token)), 1);
        // Broadcast caller (not the script contract) becomes creator.
        assertEq(Rewards(rewardsCreate).creator(), DEFAULT_SENDER);

        bytes32 salt = keccak256("deploy-rewards-salt");
        vm.setEnv("MAX_RECIPIENTS", "8");
        vm.setEnv("SALT", vm.toString(salt));

        (RewardsFactory factoryDet, address rewardsDet) = script.run();
        assertTrue(factoryDet.isSystem(rewardsDet));
        assertEq(rewardsDet, factoryDet.predictAddress(salt));
        assertEq(Rewards(rewardsDet).creator(), DEFAULT_SENDER);
    }
}
