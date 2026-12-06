// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IId20Gauge} from "../src/interfaces/IId20Gauge.sol";
import {CampaignFactory} from "../src/CampaignFactory.sol";

/// @notice Deploy {CampaignFactory}, optionally create a sponsor system.
/// @dev Env:
///      - Optional ID20, ID20_GAUGE, MAX_RECIPIENTS (default 8, min 1) → `create`
///      - Optional SALT (bytes32 hex) → `createDeterministic` instead of `create`
contract DeployCampaignScript is Script {
    function run() public returns (CampaignFactory factory, address campaign) {
        vm.startBroadcast();
        factory = new CampaignFactory();

        address id20 = vm.envOr("ID20", address(0));
        address gauge = vm.envOr("ID20_GAUGE", address(0));
        if (id20 != address(0) && gauge != address(0)) {
            uint256 maxRecipients = vm.envOr("MAX_RECIPIENTS", uint256(8));
            bytes32 salt = vm.envOr("SALT", bytes32(0));
            if (salt == bytes32(0)) {
                campaign = factory.create(IERC20(id20), IId20Gauge(gauge), maxRecipients);
            } else {
                campaign = factory.createDeterministic(
                    IERC20(id20), IId20Gauge(gauge), maxRecipients, salt
                );
            }
        }
        vm.stopBroadcast();
    }
}
