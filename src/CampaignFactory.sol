// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IId20Gauge} from "./interfaces/IId20Gauge.sol";
import {Campaign} from "./Campaign.sol";
import {PositionRegistry} from "./PositionRegistry.sol";

/// @title CampaignFactory
/// @notice Deploys a shared {PositionRegistry} and EIP-1167 Campaign clones.
contract CampaignFactory {
    using Clones for address;

    /// @notice Logic contract cloned for every new sponsor system.
    address public immutable implementation;

    /// @notice Shared position NFT ledger for all campaigns from this factory.
    PositionRegistry public immutable registry;

    /// @dev All systems created for a given Id20 (order of creation).
    mapping(address id20 => address[] systems) private _systemsById20;

    /// @notice True if `account` is a Campaign clone created by this factory.
    mapping(address account => bool) public isSystem;

    error ZeroAddress();

    event CampaignCreated(
        address indexed campaign,
        address indexed id20,
        address indexed gauge,
        uint256 maxRecipients,
        address creator,
        bytes32 salt
    );

    constructor() {
        registry = new PositionRegistry(address(this));
        implementation = address(new Campaign());
    }

    /// @notice Number of sponsor systems deployed for `id20_`.
    function systemsCount(address id20_) external view returns (uint256) {
        return _systemsById20[id20_].length;
    }

    /// @notice Sponsor system at index `i` for `id20_` (creation order).
    function systemAt(address id20_, uint256 i) external view returns (address) {
        return _systemsById20[id20_][i];
    }

    /// @notice Predict the address of a deterministic clone before calling {createDeterministic}.
    function predictAddress(bytes32 salt) external view returns (address) {
        return implementation.predictDeterministicAddress(salt, address(this));
    }

    /// @notice Deploy a new sponsor system with `maxRecipients_`; caller becomes `creator`.
    function create(IERC20 id20_, IId20Gauge gauge_, uint256 maxRecipients_)
        external
        returns (address campaign)
    {
        campaign = implementation.clone();
        _initializeAndIndex(campaign, id20_, gauge_, maxRecipients_, bytes32(0));
    }

    /// @notice Deploy a new sponsor system at a CREATE2 address derived from `salt`.
    function createDeterministic(
        IERC20 id20_,
        IId20Gauge gauge_,
        uint256 maxRecipients_,
        bytes32 salt
    ) external returns (address campaign) {
        campaign = implementation.cloneDeterministic(salt);
        _initializeAndIndex(campaign, id20_, gauge_, maxRecipients_, salt);
    }

    function _initializeAndIndex(
        address campaign,
        IERC20 id20_,
        IId20Gauge gauge_,
        uint256 maxRecipients_,
        bytes32 salt
    ) private {
        if (address(id20_) == address(0) || address(gauge_) == address(0)) {
            revert ZeroAddress();
        }

        Campaign(campaign).initialize(id20_, gauge_, maxRecipients_, msg.sender, registry);
        registry.registerSystem(campaign);

        isSystem[campaign] = true;
        _systemsById20[address(id20_)].push(campaign);

        emit CampaignCreated(
            campaign, address(id20_), address(gauge_), maxRecipients_, msg.sender, salt
        );
    }
}
