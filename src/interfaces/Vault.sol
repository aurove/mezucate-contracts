// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IPositionRegistry} from "./IPositionRegistry.sol";

/// @title Vault
/// @notice ERC-20 custody + aggregate principal for a sponsor vault. Per-position
///         principal lives on {IPositionRegistry} NFTs minted at deposit.
/// @dev Abstract — extenders set `asset` / `registry` and may override {_solvencyFloor}
///      to reserve assets (e.g. allocated yield) against withdraw.
abstract contract Vault is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice ERC-20 held by this vault (set once by the extender).
    IERC20 public asset;

    /// @notice Central position NFT ledger (set once by the extender).
    IPositionRegistry public registry;

    /// @notice Aggregate principal owed across open positions in this vault.
    uint256 public totalPrincipal;

    error ZeroAddress();
    error ZeroAmount();
    error NotPositionOwner(uint256 tokenId, address caller);
    error WrongVault(uint256 tokenId, address expected, address caller);
    error Insolvency(uint256 balance, uint256 totalPrincipal_);

    event Deposited(
        address indexed sponsor, uint256 indexed tokenId, uint256 amount, uint256 totalPrincipal
    );
    event Donated(address indexed donor, uint256 requested, uint256 received);
    event Withdrawn(
        address indexed sponsor,
        uint256 indexed tokenId,
        uint256 amount,
        uint256 positionRemaining,
        uint256 totalPrincipal
    );

    /// @notice ERC-20 held above outstanding principal (includes any reserved surplus).
    function accruedYield() public view returns (uint256) {
        uint256 balance = asset.balanceOf(address(this));
        uint256 principal = totalPrincipal;
        if (balance <= principal) return 0;
        unchecked {
            return balance - principal;
        }
    }

    /// @notice Deposit ERC-20 and mint a new position NFT to the caller.
    /// @dev Credits tokens actually received so fee-on-transfer ERC-20 cannot
    ///      book more principal than the vault holds.
    function deposit(uint256 amount) external nonReentrant returns (uint256 tokenId) {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        uint256 received = _pullAsset(sponsor, amount);

        tokenId = registry.mint(sponsor, received);
        totalPrincipal += received;

        emit Deposited(sponsor, tokenId, received, totalPrincipal);
    }

    /// @notice Pull ERC-20 into the vault as unsolicited surplus (no position NFT).
    /// @dev Credits tokens actually received. Donated tokens raise {accruedYield}
    ///      and are not withdrawable as principal.
    function donate(uint256 amount) external nonReentrant returns (uint256 received) {
        if (amount == 0) revert ZeroAmount();

        received = _pullAsset(msg.sender, amount);
        emit Donated(msg.sender, amount, received);
    }

    /// @notice Withdraw principal from a position the caller owns in this vault.
    function withdraw(uint256 tokenId, uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        if (IERC721(address(registry)).ownerOf(tokenId) != sponsor) {
            revert NotPositionOwner(tokenId, sponsor);
        }

        address vault = registry.vaultOf(tokenId);
        if (vault != address(this)) revert WrongVault(tokenId, vault, address(this));

        uint256 current = registry.amountOf(tokenId);
        registry.reduceAmount(tokenId, amount);

        uint256 remaining;
        unchecked {
            remaining = current - amount;
            totalPrincipal -= amount;
        }

        asset.safeTransfer(sponsor, amount);

        uint256 balance = asset.balanceOf(address(this));
        uint256 floor = _solvencyFloor();
        if (balance < floor) revert Insolvency(balance, totalPrincipal);

        emit Withdrawn(sponsor, tokenId, amount, remaining, totalPrincipal);
    }

    /// @dev Minimum ERC-20 balance that must remain after a principal withdrawal.
    ///      Default is outstanding principal; override to reserve additional assets.
    function _solvencyFloor() internal view virtual returns (uint256) {
        return totalPrincipal;
    }

    /// @dev One-time ERC-20 wiring for clone initialize paths.
    function _setAsset(IERC20 asset_) internal {
        if (address(asset_) == address(0)) revert ZeroAddress();
        asset = asset_;
    }

    /// @dev One-time position registry wiring for clone initialize paths.
    function _setRegistry(IPositionRegistry registry_) internal {
        if (address(registry_) == address(0)) revert ZeroAddress();
        registry = registry_;
    }

    /// @dev Transfer ERC-20 out of the vault (for extender claim paths).
    function _transferAsset(address to, uint256 amount) internal {
        asset.safeTransfer(to, amount);
    }

    /// @dev Pull `amount` from `from` and return the vault balance increase.
    function _pullAsset(address from, uint256 amount) internal returns (uint256 received) {
        uint256 before = asset.balanceOf(address(this));
        asset.safeTransferFrom(from, address(this), amount);
        received = asset.balanceOf(address(this)) - before;
        if (received == 0) revert ZeroAmount();
    }
}
