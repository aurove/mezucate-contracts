// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IAuroveId20} from "./interfaces/IAuroveId20.sol";
import {IId20Gauge} from "./interfaces/IId20Gauge.sol";

/// @title Rewards
/// @notice Holds one Id20 for many sponsors. Sponsors may withdraw principal only;
///         Id20 yield harvested from the product gauge stays in this contract.
/// @dev Id20Gauge rewards wallet-held Id20 after permanent `activate()`. This contract
///      activates in the constructor so deposits earn from the next weekly epoch onward.
///      `checkpoint` harvests upstream into the gauge (when available) then claims this
///      contract's accrued Id20 rewards to itself. Surplus `balance − totalPrincipal`
///      is retained yield and is never paid out by `withdraw`.
contract Rewards is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Immutable Id20 accepted from sponsors.
    IERC20 public immutable id20;

    /// @notice Immutable Id20 gauge that indexes rewards for this holder.
    IId20Gauge public immutable gauge;

    /// @notice Aggregate sponsor principal still owed (excludes harvested yield).
    uint256 public totalPrincipal;

    /// @notice Principal deposited by each sponsor.
    mapping(address sponsor => uint256 principal) public principalOf;

    error ZeroAddress();
    error ZeroAmount();
    error GaugeMismatch(address expectedId20, address gaugeId20);
    error InsufficientPrincipal(address sponsor, uint256 principal, uint256 requested);
    error Insolvency(uint256 balance, uint256 totalPrincipal_);

    event Deposited(address indexed sponsor, uint256 amount, uint256 principalAfter);
    event Withdrawn(address indexed sponsor, uint256 amount, uint256 principalAfter);
    event Checkpointed(
        address indexed caller, uint256 harvested, uint256 claimed, uint256 yieldBalance
    );

    /// @param id20_ Single Id20 token sponsors deposit.
    /// @param gauge_ Matching Id20Gauge (`gauge.id20()` must equal `id20_`).
    constructor(IERC20 id20_, IId20Gauge gauge_) {
        if (address(id20_) == address(0) || address(gauge_) == address(0)) revert ZeroAddress();

        address gaugeToken = gauge_.id20();
        if (gaugeToken != address(id20_)) revert GaugeMismatch(address(id20_), gaugeToken);

        id20 = id20_;
        gauge = gauge_;

        // Permanent opt-in so Id20 held here accrues gauge rewards.
        gauge_.activate();
    }

    /// @notice Id20 held by this contract above outstanding sponsor principal.
    function accruedYield() public view returns (uint256) {
        uint256 balance = id20.balanceOf(address(this));
        uint256 principal = totalPrincipal;
        if (balance <= principal) return 0;
        unchecked {
            return balance - principal;
        }
    }

    /// @notice Pull Id20 from the caller and credit it as withdrawable principal.
    /// @param amount Id20 amount to deposit (requires prior allowance).
    function deposit(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        id20.safeTransferFrom(sponsor, address(this), amount);

        principalOf[sponsor] += amount;
        totalPrincipal += amount;

        emit Deposited(sponsor, amount, principalOf[sponsor]);
    }

    /// @notice Withdraw up to the caller's remaining principal. Harvested yield stays here.
    /// @param amount Principal Id20 to return to the caller.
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
        if (balance < totalPrincipal) revert Insolvency(balance, totalPrincipal);

        emit Withdrawn(sponsor, amount, principalOf[sponsor]);
    }

    /// @notice Harvest upstream Id20 rewards into the gauge (best-effort), then claim this
    ///         contract's gauge accrual to itself so yield remains as surplus Id20.
    /// @return harvested Amount reported by `IAuroveId20.claimRewards` (0 if unavailable).
    /// @return claimed Amount claimed from the gauge to this contract.
    function checkpoint() external nonReentrant returns (uint256 harvested, uint256 claimed) {
        harvested = _harvestUpstream();
        claimed = _claimGaugeRewards();
        emit Checkpointed(msg.sender, harvested, claimed, accruedYield());
    }

    function _harvestUpstream() private returns (uint256 harvested) {
        // Plain IERC20 Id20s have no claimRewards; Aurove wrappers do.
        try IAuroveId20(address(id20)).claimRewards() returns (uint256 amount) {
            return amount;
        } catch {
            return 0;
        }
    }

    function _claimGaugeRewards() private returns (uint256 claimed) {
        IId20Gauge.AccountState memory state = gauge.accountState(address(this));
        if (state.claimableReward == 0) return 0;
        return gauge.claim(address(this));
    }
}
