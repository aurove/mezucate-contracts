// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Central ERC721 position ledger for sponsor vault principal.
/// @dev Only registered vaults may mint/reduce. Principal amount lives on the token.
interface IPositionRegistry {
    function factory() external view returns (address);

    function isCampaign(address account) external view returns (bool);

    function nextId() external view returns (uint256);

    function amountOf(uint256 tokenId) external view returns (uint256);

    function vaultOf(uint256 tokenId) external view returns (address);

    function registerCampaign(address campaign) external;

    function mint(address to, uint256 amount) external returns (uint256 tokenId);

    function reduceAmount(uint256 tokenId, uint256 amount) external;
}
