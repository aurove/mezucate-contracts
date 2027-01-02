// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Minimal Aurove Ledger surface for mainnet fork Earn deposits + wrap.
/// @dev Copied shape from packages/core ILedger — no core source import.
interface ILedgerMinimal {
    function lockedVault() external view returns (address);

    function balanceOf(address account, uint256 id) external view returns (uint256);

    function setApprovalForAll(address operator, bool approved) external;

    function isApprovedForAll(address account, address operator) external view returns (bool);

    function safeTransferFrom(
        address from,
        address to,
        uint256 id,
        uint256 amount,
        bytes calldata data
    ) external;

    function depositErc20(uint8 variant, uint256 epochs, uint256 amount, address to)
        external
        returns (uint256 trancheId, uint256 sharesOut);

    function depositVeNft(uint8 variant, uint256 epochs, uint256 tokenId, address to)
        external
        returns (uint256 trancheId, uint256 sharesOut);
}
