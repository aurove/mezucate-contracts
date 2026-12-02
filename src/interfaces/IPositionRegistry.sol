// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Central ERC721 registry of sponsor positions across all Rewards systems.
interface IPositionRegistry {
    struct Position {
        address system;
        uint128 amount;
        uint64 unlockEpoch;
    }

    function factory() external view returns (address);

    function isSystem(address account) external view returns (bool);

    function positions(uint256 tokenId)
        external
        view
        returns (address system, uint128 amount, uint64 unlockEpoch);

    function currentEpoch() external view returns (uint256);

    function isUnlocked(uint256 tokenId) external view returns (bool);

    function registerSystem(address system) external;

    function mint(address to, uint128 amount, uint64 unlockEpoch) external returns (uint256 tokenId);

    function reduceAmount(uint256 tokenId, uint128 amount) external returns (uint128 remaining);
}
