// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {DeployCampaignScript} from "../script/DeployCampaign.s.sol";
import {Campaign} from "../src/Campaign.sol";
import {CampaignFactory} from "../src/CampaignFactory.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

/// @dev Single test so `vm.setEnv` cannot race with parallel forge workers.
contract DeployCampaignScriptTest is Test {
    function test_DeployCampaignScriptCoversFactoryCreateAndDeterministicPaths() public {
        vm.setEnv("ID20", vm.toString(address(0)));
        vm.setEnv("ID20_GAUGE", vm.toString(address(0)));
        vm.setEnv("SALT", vm.toString(bytes32(0)));

        DeployCampaignScript script = new DeployCampaignScript();
        (CampaignFactory factoryOnly, address campaignNone) = script.run();
        assertTrue(address(factoryOnly) != address(0));
        assertTrue(factoryOnly.implementation() != address(0));
        assertTrue(address(factoryOnly.registry()) != address(0));
        assertEq(campaignNone, address(0));

        MockId20 token = new MockId20();
        MockId20Gauge gauge = new MockId20Gauge(token);
        vm.setEnv("ID20", vm.toString(address(token)));
        vm.setEnv("ID20_GAUGE", vm.toString(address(gauge)));
        vm.setEnv("MAX_RECIPIENTS", "3");
        vm.setEnv("SALT", vm.toString(bytes32(0)));

        (CampaignFactory factoryCreate, address campaignCreate) = script.run();
        assertTrue(factoryCreate.isCampaign(campaignCreate));
        assertEq(factoryCreate.campaignsCount(address(token)), 1);
        // Broadcast caller (not the script contract) becomes creator.
        assertEq(Campaign(campaignCreate).creator(), DEFAULT_SENDER);

        bytes32 salt = keccak256("deploy-campaign-salt");
        vm.setEnv("MAX_RECIPIENTS", "8");
        vm.setEnv("SALT", vm.toString(salt));

        (CampaignFactory factoryDet, address campaignDet) = script.run();
        assertTrue(factoryDet.isCampaign(campaignDet));
        assertEq(campaignDet, factoryDet.predictAddress(salt));
        assertEq(Campaign(campaignDet).creator(), DEFAULT_SENDER);
    }
}
