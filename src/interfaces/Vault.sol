// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Vault
/// @notice Principal accounting for an Id20-backed sponsor vault: deposits credit
///         `principalOf`, withdrawals return principal, and surplus above
///         `totalPrincipal` is treated as accrued yield.
/// @dev Abstract — extenders set `id20` via {_setId20} and may override
///      {_solvencyFloor} to reserve assets (e.g. allocated yield) against withdraw.
abstract contract Vault is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Id20 held by this vault (set once by the extender).
    IERC20 public id20;

    /// @notice Aggregate principal owed across depositors.
    uint256 public totalPrincipal;

    /// @notice Principal deposited by each account (withdrawable anytime).
    mapping(address account => uint256) public principalOf;

    error ZeroAddress();
    error ZeroAmount();
    error InsufficientPrincipal(address account, uint256 amount, uint256 requested);
    error Insolvency(uint256 balance, uint256 totalPrincipal_);

    event Deposited(address indexed sponsor, uint256 amount, uint256 principal);
    event Withdrawn(address indexed sponsor, uint256 amount, uint256 principalRemaining);

    /// @notice Id20 held above outstanding principal (includes any reserved surplus).
    function accruedYield() public view returns (uint256) {
        uint256 balance = id20.balanceOf(address(this));
        uint256 principal = totalPrincipal;
        if (balance <= principal) return 0;
        unchecked {
            return balance - principal;
        }
    }

    /// @notice Deposit Id20; credits `principalOf[msg.sender]` (withdrawable anytime).
    function deposit(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        id20.safeTransferFrom(sponsor, address(this), amount);

        principalOf[sponsor] += amount;
        totalPrincipal += amount;

        emit Deposited(sponsor, amount, principalOf[sponsor]);
    }

    /// @notice Withdraw principal owed to the caller.
    function withdraw(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        uint256 principal = principalOf[sponsor];
        if (amount > principal) revert InsufficientPrincipal(sponsor, principal, amount);

        unchecked {
            principalOf[sponsor] = principal - amount;
            totalPrincipal -= amount;
        }

        id20.safeTransfer(sponsor, amount);

        uint256 balance = id20.balanceOf(address(this));
        uint256 floor = _solvencyFloor();
        if (balance < floor) revert Insolvency(balance, totalPrincipal);

        emit Withdrawn(sponsor, amount, principalOf[sponsor]);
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

    /// @dev Transfer Id20 out of the vault (for extender claim paths).
    function _transferAsset(address to, uint256 amount) internal {
        id20.safeTransfer(to, amount);
    }
}
