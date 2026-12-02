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
/// @dev Deploy via {RewardsFactory} as an EIP-1167 clone. Each clone has its own address
///      and storage (principal accounting). The implementation is locked in its constructor.
///      Id20Gauge rewards wallet-held Id20 after permanent `activate()`; `initialize`
///      activates the clone so deposits earn from the next weekly epoch onward.
contract Rewards is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @dev Address of the logic contract; clones differ and may call `initialize`.
    address private immutable _IMPLEMENTATION;

    /// @notice Id20 accepted from sponsors (set once in `initialize`).
    IERC20 public id20;

    /// @notice Id20 gauge that indexes rewards for this holder (set once in `initialize`).
    IId20Gauge public gauge;

    /// @notice Aggregate sponsor principal still owed (excludes harvested yield).
    uint256 public totalPrincipal;

    /// @notice True after successful `initialize` (also true on the implementation).
    bool public initialized;

    /// @notice Principal deposited by each sponsor.
    mapping(address sponsor => uint256 principal) public principalOf;

    error ZeroAddress();
    error ZeroAmount();
    error AlreadyInitialized();
    error NotClone();
    error GaugeMismatch(address expectedId20, address gaugeId20);
    error InsufficientPrincipal(address sponsor, uint256 principal, uint256 requested);
    error Insolvency(uint256 balance, uint256 totalPrincipal_);

    event Initialized(address indexed id20, address indexed gauge);
    event Deposited(address indexed sponsor, uint256 amount, uint256 principalAfter);
    event Withdrawn(address indexed sponsor, uint256 amount, uint256 principalAfter);
    event Checkpointed(
        address indexed caller, uint256 harvested, uint256 claimed, uint256 yieldBalance
    );

    constructor() {
        _IMPLEMENTATION = address(this);
        // Lock the implementation so it cannot be initialized or used as a vault.
        initialized = true;
    }

    /// @notice Configure this clone for one Id20 + matching gauge and activate on the gauge.
    /// @dev Callable once per clone. Reverts on the implementation contract.
    /// @param id20_ Single Id20 token sponsors deposit.
    /// @param gauge_ Matching Id20Gauge (`gauge.id20()` must equal `id20_`).
    function initialize(IERC20 id20_, IId20Gauge gauge_) external {
        if (address(this) == _IMPLEMENTATION) revert NotClone();
        if (initialized) revert AlreadyInitialized();
        if (address(id20_) == address(0) || address(gauge_) == address(0)) revert ZeroAddress();

        address gaugeToken = gauge_.id20();
        if (gaugeToken != address(id20_)) revert GaugeMismatch(address(id20_), gaugeToken);

        initialized = true;
        id20 = id20_;
        gauge = gauge_;

        // Permanent opt-in so Id20 held here accrues gauge rewards.
        gauge_.activate();

        emit Initialized(address(id20_), address(gauge_));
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
