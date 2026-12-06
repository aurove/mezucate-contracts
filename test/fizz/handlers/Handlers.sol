// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {CampaignHandler} from "./CampaignHandler.sol";
import {CampaignFactoryHandler} from "./CampaignFactoryHandler.sol";
import {PositionRegistryHandler} from "./PositionRegistryHandler.sol";

/// @notice Aggregates all handlers into a single fuzz surface.
abstract contract Handlers is CampaignHandler, CampaignFactoryHandler, PositionRegistryHandler {}
