// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IPositionRegistry} from "./IPositionRegistry.sol";

/// @title Vault
/// @notice Id20 custody + aggregate principal for a sponsor vault. Per-position
///         principal lives on {IPositionRegistry} NFTs minted at deposit.
/// @dev Abstract — extenders set `id20` / `registry` and may override {_solvencyFloor}
///      to reserve assets (e.g. allocated yield) against withdraw.
abstract contract Vault is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Id20 held by this vault (set once by the extender).
    IERC20 public id20;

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
    event Withdrawn(
        address indexed sponsor,
        uint256 indexed tokenId,
        uint256 amount,
        uint256 positionRemaining,
        uint256 totalPrincipal
    );

    /// @notice Id20 held above outstanding principal (includes any reserved surplus).
    function accruedYield() public view returns (uint256) {
        uint256 balance = id20.balanceOf(address(this));
        uint256 principal = totalPrincipal;
        if (balance <= principal) return 0;
        unchecked {
            return balance - principal;
        }
    }

    /// @notice Deposit Id20 and mint a new position NFT to the caller.
    function deposit(uint256 amount) external nonReentrant returns (uint256 tokenId) {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        id20.safeTransferFrom(sponsor, address(this), amount);

        tokenId = registry.mint(sponsor, amount);
        totalPrincipal += amount;

        emit Deposited(sponsor, tokenId, amount, totalPrincipal);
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

        id20.safeTransfer(sponsor, amount);

        uint256 balance = id20.balanceOf(address(this));
        uint256 floor = _solvencyFloor();
        if (balance < floor) revert Insolvency(balance, totalPrincipal);

        emit Withdrawn(sponsor, tokenId, amount, remaining, totalPrincipal);
    }

    /// @dev Minimum Id20 balance that must remain after a principal withdrawal.
    ///      Default is outstanding principal; override to reserve additional assets.
    function _solvencyFloor() internal view virtual returns (uint256) {
        return totalPrincipal;
    }

    /// @dev One-time Id20 wiring for clone initialize paths.
    function _setId20(IERC20 id20_) internal {
        if (address(id20_) == address(0)) revert ZeroAddress();
        id20 = id20_;
    }

    /// @dev One-time position registry wiring for clone initialize paths.
    function _setRegistry(IPositionRegistry registry_) internal {
        if (address(registry_) == address(0)) revert ZeroAddress();
        registry = registry_;
    }

    /// @dev Transfer Id20 out of the vault (for extender claim paths).
    function _transferAsset(address to, uint256 amount) internal {
        id20.safeTransfer(to, amount);
    }
}
