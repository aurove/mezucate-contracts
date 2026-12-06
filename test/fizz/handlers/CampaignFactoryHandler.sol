// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {IId20Gauge} from "../../../src/interfaces/IId20Gauge.sol";

import {EnumerableSet} from "../utils/EnumerableSet.sol";
import {vm} from "../utils/Hevm.sol";
import {Properties} from "../Properties.sol";

/// @notice Secondary factory flows (lower call frequency via dispatcher).
abstract contract CampaignFactoryHandler is Properties {
    using EnumerableSet for EnumerableSet.AddressSet;

    // ――――――――――――――――――――――――― Clamped ――――――――――――――――――――――――――

    function campaignFactory_secondary(uint8 selector, uint256 actorSeed, uint256 maxRecipients_)
        public
    {
        selector = uint8(selector % 2);
        setCurrentActor(actorSeed);
        maxRecipients_ = clampBetween(maxRecipients_, 1, 8);
        if (selector == 0) {
            _campaignFactory_create(maxRecipients_);
        } else {
            bytes32 salt = bytes32(uint256(actorSeed) ^ uint256(maxRecipients_) << 128);
            _campaignFactory_createDeterministic(maxRecipients_, salt);
        }
    }

    // ―――――――――――――――――――――――― Unclamped ―――――――――――――――――――――――――

    function _campaignFactory_create(uint256 maxRecipients_) internal {
        address caller = actor;
        snapshotBefore();
        vm.prank(caller);
        address created = factory.create(token, IId20Gauge(address(gauge)), maxRecipients_);
        snapshotAfter();

        knownCampaigns.add(created);
        property_factoryCreateIndexing(created, caller);
        property_allocatedYieldDirection(0);
    }

    function _campaignFactory_createDeterministic(uint256 maxRecipients_, bytes32 salt) internal {
        address caller = actor;
        // Skip if salt already used (cloneDeterministic reverts)
        address predicted = factory.predictAddress(salt);
        if (predicted.code.length != 0) return;

        snapshotBefore();
        vm.prank(caller);
        address created =
            factory.createDeterministic(token, IId20Gauge(address(gauge)), maxRecipients_, salt);
        snapshotAfter();

        knownCampaigns.add(created);
        create2Creator[salt] = caller;
        property_factoryCreateIndexing(created, caller);
        property_create2CreatorIntegrity(created, caller);
        property_allocatedYieldDirection(0);
    }
}
