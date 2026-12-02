// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Hook invoked by {PositionRegistry} when a position NFT transfers between owners.
interface IRewardsPositionAccounting {
    function onPositionTransfer(address from, address to, uint256 amount) external;
}
