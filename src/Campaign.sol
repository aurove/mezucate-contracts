// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IId20Gauge} from "./interfaces/IId20Gauge.sol";

/// @title Campaign
/// @notice Sponsor system for one Id20. Sponsors deposit/withdraw anytime; the system
///         `creator` allocates accrued yield by bps into the current epoch for later claim.
/// @dev Deploy via {CampaignFactory} as an EIP-1167 clone.
contract Campaign is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Weekly epoch length — matches Id20Gauge.
    uint256 public constant EPOCH_DURATION = 1 weeks;

    /// @notice Basis-point denominator for `allocateRewards` weights (`10_000` = 100%).
    uint256 public constant BPS = 10_000;

    /// @notice Hard cap on `maxRecipients` (gas bound for allocation loops).
    uint256 public constant MAX_RECIPIENTS_CAP = 64;

    /// @dev Address of the logic contract; clones differ and may call `initialize`.
    address private immutable _IMPLEMENTATION;

    /// @notice Id20 accepted from sponsors (set once in `initialize`).
    IERC20 public id20;

    /// @notice Id20 gauge that indexes rewards for this holder (set once in `initialize`).
    IId20Gauge public gauge;

    /// @notice Address allowed to call `allocateRewards` (factory create caller).
    address public creator;

    /// @notice Max recipients per `allocateRewards` call (`1 ≤ length ≤ maxRecipients`).
    uint256 public maxRecipients;

    /// @notice Aggregate principal owed across sponsors (for yield math).
    uint256 public totalPrincipal;

    /// @notice Principal deposited by each sponsor (withdrawable anytime).
    mapping(address account => uint256) public principalOf;

    /// @notice Yield reserved for recorded epoch shares that has not yet been claimed.
    uint256 public allocatedYield;

    /// @notice True after successful `initialize` (also true on the implementation).
    bool public initialized;

    /// @notice Total yield assigned to `epoch` via `allocateRewards`.
    mapping(uint256 epoch => uint256) public epochYield;

    /// @notice Unclaimed yield share for `recipient` in `epoch`.
    mapping(uint256 epoch => mapping(address recipient => uint256)) public shareOf;

    error ZeroAddress();
    error ZeroAmount();
    error AlreadyInitialized();
    error NotClone();
    error InvalidMaxRecipients(uint256 maxRecipients, uint256 cap);
    error GaugeMismatch(address expectedId20, address gaugeId20);
    error InsufficientPrincipal(address account, uint256 amount, uint256 requested);
    error Insolvency(uint256 balance, uint256 totalPrincipal_);
    error NoGaugeRewards();
    error OnlyCreator(address caller);
    error InvalidBallot(uint256 length, uint256 maxRecipients);
    error NothingToClaim();

    event Initialized(
        address indexed id20, address indexed gauge, address indexed creator, uint256 maxRecipients
    );
    event Deposited(address indexed sponsor, uint256 amount, uint256 principal);
    event Withdrawn(address indexed sponsor, uint256 amount, uint256 principalRemaining);
    event GaugeRewardsClaimed(address indexed caller, uint256 claimed, uint256 unallocatedYield);
    event RewardsAllocated(
        uint256 indexed epoch,
        address indexed creator,
        uint256 amount,
        address[] recipients,
        uint256[] weightsBps
    );
    event YieldClaimed(address indexed recipient, uint256 amount, uint256[] epochs);

    constructor() {
        _IMPLEMENTATION = address(this);
        initialized = true;
    }

    /// @notice Configure this clone for one Id20 + gauge + creator, then activate.
    /// @param maxRecipients_ Max allocation length; in `[1, MAX_RECIPIENTS_CAP]`.
    /// @param creator_ Sole address allowed to call `allocateRewards`.
    function initialize(
        IERC20 id20_,
        IId20Gauge gauge_,
        uint256 maxRecipients_,
        address creator_
    ) external {
        if (address(this) == _IMPLEMENTATION) revert NotClone();
        if (initialized) revert AlreadyInitialized();
        if (
            address(id20_) == address(0) || address(gauge_) == address(0) || creator_ == address(0)
        ) {
            revert ZeroAddress();
        }
        if (maxRecipients_ == 0 || maxRecipients_ > MAX_RECIPIENTS_CAP) {
            revert InvalidMaxRecipients(maxRecipients_, MAX_RECIPIENTS_CAP);
        }

        address gaugeToken = gauge_.id20();
        if (gaugeToken != address(id20_)) revert GaugeMismatch(address(id20_), gaugeToken);

        initialized = true;
        id20 = id20_;
        gauge = gauge_;
        maxRecipients = maxRecipients_;
        creator = creator_;

        gauge_.activate();

        emit Initialized(address(id20_), address(gauge_), creator_, maxRecipients_);
    }

    /// @notice Current weekly epoch (`block.timestamp / 1 weeks`).
    function currentEpoch() public view returns (uint256) {
        return block.timestamp / EPOCH_DURATION;
    }

    /// @notice Id20 held above outstanding sponsor principal (includes unclaimed shares).
    function accruedYield() public view returns (uint256) {
        uint256 balance = id20.balanceOf(address(this));
        uint256 principal = totalPrincipal;
        if (balance <= principal) return 0;
        unchecked {
            return balance - principal;
        }
    }

    /// @notice Surplus not yet assigned to epoch shares.
    function unallocatedYield() public view returns (uint256) {
        uint256 surplus = accruedYield();
        uint256 allocated = allocatedYield;
        if (surplus <= allocated) return 0;
        unchecked {
            return surplus - allocated;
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

    /// @notice Withdraw principal owed to the caller (no lock).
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
        if (balance < totalPrincipal + allocatedYield) {
            revert Insolvency(balance, totalPrincipal);
        }

        emit Withdrawn(sponsor, amount, principalOf[sponsor]);
    }

    /// @notice Permissionless pull of this system's accrued Id20 gauge rewards into the vault.
    function claimGaugeRewards() external nonReentrant returns (uint256 claimed) {
        IId20Gauge.AccountState memory state = gauge.accountState(address(this));
        if (state.claimableReward == 0) revert NoGaugeRewards();
        claimed = gauge.claim(address(this));
        emit GaugeRewardsClaimed(msg.sender, claimed, unallocatedYield());
    }

    /// @notice Creator assigns all unallocated yield for the current epoch by bps.
    /// @dev Walks the recipient list backward from the last entry down to index 1,
    ///      crediting `amount * bps / BPS` (capped by remaining). Index 0 then receives
    ///      whatever is left — no total-bps sum check. Duplicate recipients are allowed
    ///      (shares accumulate). Does not depend on creator principal.
    function allocateRewards(address[] calldata recipients_, uint256[] calldata weightsBps)
        external
        nonReentrant
    {
        if (msg.sender != creator) revert OnlyCreator(msg.sender);

        uint256 length = recipients_.length;
        if (length == 0 || length > maxRecipients || length != weightsBps.length) {
            revert InvalidBallot(length, maxRecipients);
        }

        uint256 amount = unallocatedYield();
        if (amount == 0) revert ZeroAmount();

        uint256 epoch = currentEpoch();
        uint256 distributed;

        // Allocate from the end toward the 2nd recipient; first gets the remainder.
        for (uint256 i = length - 1; i != 0; --i) {
            address recipient = recipients_[i];
            if (recipient == address(0)) revert ZeroAddress();

            uint256 remaining;
            unchecked {
                remaining = amount - distributed;
            }
            uint256 bps = weightsBps[i];
            uint256 share;
            if (remaining != 0 && bps != 0) {
                if (bps >= BPS || amount > type(uint256).max / bps) {
                    share = remaining;
                } else {
                    share = (amount * bps) / BPS;
                    if (share > remaining) share = remaining;
                }
                unchecked {
                    distributed += share;
                    shareOf[epoch][recipient] += share;
                }
            }
        }

        address first = recipients_[0];
        if (first == address(0)) revert ZeroAddress();
        unchecked {
            uint256 share = amount - distributed;
            if (share != 0) shareOf[epoch][first] += share;
        }

        epochYield[epoch] += amount;
        allocatedYield += amount;

        emit RewardsAllocated(epoch, msg.sender, amount, recipients_, weightsBps);
    }

    /// @notice Claim the caller's recorded shares for each listed `epochs` entry.
    /// @dev Zeros `shareOf` per epoch as it goes. Skips epochs with a zero share.
    function claim(uint256[] calldata epochs) external nonReentrant returns (uint256 total) {
        address recipient = msg.sender;
        uint256 length = epochs.length;
        if (length == 0) revert NothingToClaim();

        for (uint256 i; i < length; ++i) {
            uint256 epoch = epochs[i];
            uint256 share = shareOf[epoch][recipient];
            if (share == 0) continue;

            shareOf[epoch][recipient] = 0;
            total += share;
        }
        if (total == 0) revert NothingToClaim();

        unchecked {
            allocatedYield -= total;
        }

        id20.safeTransfer(recipient, total);
        emit YieldClaimed(recipient, total, epochs);
    }
}
