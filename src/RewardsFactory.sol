// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IId20Gauge} from "./interfaces/IId20Gauge.sol";
import {Rewards} from "./Rewards.sol";

/// @title RewardsFactory
/// @notice Deploys gas-efficient EIP-1167 clones of {Rewards}. Each clone is a separate
///         sponsor system with its own address and principal/yield accounting.
contract RewardsFactory {
    using Clones for address;

    /// @notice Logic contract cloned for every new sponsor system.
    address public immutable implementation;

    /// @dev All systems created for a given Id20 (order of creation).
    mapping(address id20 => address[] systems) private _systemsById20;

    /// @notice True if `account` is a Rewards clone created by this factory.
    mapping(address account => bool isSystem) public isSystem;

    error ZeroAddress();

    event RewardsCreated(
        address indexed rewards,
        address indexed id20,
        address indexed gauge,
        address creator,
        bytes32 salt
    );

    constructor() {
        implementation = address(new Rewards());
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

    /// @notice Deploy a new sponsor system for `id20_` / `gauge_` (cheapest path).
    /// @return rewards Address of the initialized Rewards clone.
    function create(IERC20 id20_, IId20Gauge gauge_) external returns (address rewards) {
        rewards = implementation.clone();
        _initializeAndIndex(rewards, id20_, gauge_, bytes32(0));
    }

    /// @notice Deploy a new sponsor system at a CREATE2 address derived from `salt`.
    /// @dev Reverts if `salt` was already used with this factory.
    function createDeterministic(IERC20 id20_, IId20Gauge gauge_, bytes32 salt)
        external
        returns (address rewards)
    {
        rewards = implementation.cloneDeterministic(salt);
        _initializeAndIndex(rewards, id20_, gauge_, salt);
    }

    function _initializeAndIndex(address rewards, IERC20 id20_, IId20Gauge gauge_, bytes32 salt)
        private
    {
        if (address(id20_) == address(0) || address(gauge_) == address(0)) revert ZeroAddress();

        Rewards(rewards).initialize(id20_, gauge_);

        isSystem[rewards] = true;
        _systemsById20[address(id20_)].push(rewards);

        emit RewardsCreated(rewards, address(id20_), address(gauge_), msg.sender, salt);
    }
}
