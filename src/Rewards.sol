// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IAuroveId20} from "./interfaces/IAuroveId20.sol";
import {IId20Gauge} from "./interfaces/IId20Gauge.sol";
import {IPositionRegistry} from "./interfaces/IPositionRegistry.sol";
import {IRewardsPositionAccounting} from "./interfaces/IRewardsPositionAccounting.sol";

/// @title Rewards
/// @notice Sponsor system for one Id20. Deposits mint positions on the central
///         {PositionRegistry}. Positions lock for `lockEpochs` weekly epochs (max 26 ≈ 6 months),
///         are transferable on the registry NFT, and unlock to principal-only withdraws.
///         Harvested gauge yield stays in this contract.
/// @dev Deploy via {RewardsFactory} as an EIP-1167 clone. `initialize` activates on the Id20 gauge.
contract Rewards is IRewardsPositionAccounting, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Weekly epoch length — matches Id20Gauge / PositionRegistry.
    uint256 public constant EPOCH_DURATION = 1 weeks;

    /// @notice Maximum lock length in epochs (26 weeks ≈ 6 months).
    uint256 public constant MAX_LOCK_EPOCHS = 26;

    /// @dev Address of the logic contract; clones differ and may call `initialize`.
    address private immutable _IMPLEMENTATION;

    /// @notice Id20 accepted from sponsors (set once in `initialize`).
    IERC20 public id20;

    /// @notice Id20 gauge that indexes rewards for this holder (set once in `initialize`).
    IId20Gauge public gauge;

    /// @notice Central position NFT registry (set once in `initialize`).
    IPositionRegistry public registry;

    /// @notice Epochs each new deposit stays locked (`unlockEpoch = currentEpoch + lockEpochs`).
    uint64 public lockEpochs;

    /// @notice Aggregate sponsor principal still owed (excludes harvested yield).
    uint256 public totalPrincipal;

    /// @notice Sum of this system's position principal per owner (moves on registry transfer).
    mapping(address owner => uint256 principal) public principalOf;

    /// @notice True after successful `initialize` (also true on the implementation).
    bool public initialized;

    error ZeroAddress();
    error ZeroAmount();
    error AlreadyInitialized();
    error NotClone();
    error NotRegistry(address caller);
    error InvalidLockEpochs(uint256 lockEpochs, uint256 maxLockEpochs);
    error GaugeMismatch(address expectedId20, address gaugeId20);
    error WrongSystem(address expected, address actual);
    error InsufficientPrincipal(uint256 tokenId, uint256 amount, uint256 requested);
    error PositionLocked(uint256 tokenId, uint256 unlockEpoch, uint256 currentEpoch);
    error Insolvency(uint256 balance, uint256 totalPrincipal_);
    error NotPositionOwner(address caller, uint256 tokenId);

    event Initialized(
        address indexed id20, address indexed gauge, address indexed registry, uint256 lockEpochs
    );
    event Deposited(
        address indexed sponsor, uint256 indexed tokenId, uint256 amount, uint256 unlockEpoch
    );
    event Withdrawn(
        address indexed sponsor, uint256 indexed tokenId, uint256 amount, uint256 amountRemaining
    );
    event Checkpointed(
        address indexed caller, uint256 harvested, uint256 claimed, uint256 yieldBalance
    );

    constructor() {
        _IMPLEMENTATION = address(this);
        initialized = true;
    }

    /// @notice Configure this clone for one Id20 + gauge + central registry, then activate.
    /// @param lockEpochs_ Epochs each deposit stays locked; must be in `[1, MAX_LOCK_EPOCHS]`.
    function initialize(
        IERC20 id20_,
        IId20Gauge gauge_,
        IPositionRegistry registry_,
        uint256 lockEpochs_
    ) external {
        if (address(this) == _IMPLEMENTATION) revert NotClone();
        if (initialized) revert AlreadyInitialized();
        if (
            address(id20_) == address(0) || address(gauge_) == address(0)
                || address(registry_) == address(0)
        ) {
            revert ZeroAddress();
        }
        if (lockEpochs_ == 0 || lockEpochs_ > MAX_LOCK_EPOCHS) {
            revert InvalidLockEpochs(lockEpochs_, MAX_LOCK_EPOCHS);
        }

        address gaugeToken = gauge_.id20();
        if (gaugeToken != address(id20_)) revert GaugeMismatch(address(id20_), gaugeToken);

        initialized = true;
        id20 = id20_;
        gauge = gauge_;
        registry = registry_;
        lockEpochs = uint64(lockEpochs_);

        gauge_.activate();

        emit Initialized(address(id20_), address(gauge_), address(registry_), lockEpochs_);
    }

    /// @notice Current weekly epoch (`block.timestamp / 1 weeks`).
    function currentEpoch() public view returns (uint256) {
        return block.timestamp / EPOCH_DURATION;
    }

    /// @notice Id20 held above outstanding sponsor principal.
    function accruedYield() public view returns (uint256) {
        uint256 balance = id20.balanceOf(address(this));
        uint256 principal = totalPrincipal;
        if (balance <= principal) return 0;
        unchecked {
            return balance - principal;
        }
    }

    /// @notice Deposit Id20 and mint a transferable position on the central registry.
    function deposit(uint256 amount) external nonReentrant returns (uint256 tokenId) {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        id20.safeTransferFrom(sponsor, address(this), amount);

        uint256 unlockEpoch = currentEpoch() + lockEpochs;
        tokenId = registry.mint(sponsor, _toUint128(amount), uint64(unlockEpoch));

        principalOf[sponsor] += amount;
        totalPrincipal += amount;

        emit Deposited(sponsor, tokenId, amount, unlockEpoch);
    }

    /// @notice Withdraw principal from an unlocked position owned by the caller on the registry.
    function withdraw(uint256 tokenId, uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        if (IERC721(address(registry)).ownerOf(tokenId) != sponsor) {
            revert NotPositionOwner(sponsor, tokenId);
        }

        (address system, uint128 principal, uint64 unlockEpoch) = registry.positions(tokenId);
        if (system != address(this)) revert WrongSystem(address(this), system);

        uint256 epoch = currentEpoch();
        if (epoch < unlockEpoch) revert PositionLocked(tokenId, unlockEpoch, epoch);
        if (amount > principal) revert InsufficientPrincipal(tokenId, principal, amount);

        uint128 remaining = registry.reduceAmount(tokenId, _toUint128(amount));

        unchecked {
            principalOf[sponsor] -= amount;
            totalPrincipal -= amount;
        }

        id20.safeTransfer(sponsor, amount);

        uint256 balance = id20.balanceOf(address(this));
        if (balance < totalPrincipal) revert Insolvency(balance, totalPrincipal);

        emit Withdrawn(sponsor, tokenId, amount, remaining);
    }

    /// @inheritdoc IRewardsPositionAccounting
    function onPositionTransfer(address from, address to, uint256 amount) external override {
        if (msg.sender != address(registry)) revert NotRegistry(msg.sender);
        unchecked {
            principalOf[from] -= amount;
            principalOf[to] += amount;
        }
    }

    /// @notice Harvest upstream rewards into the gauge (best-effort), then claim this clone's accrual.
    function checkpoint() external nonReentrant returns (uint256 harvested, uint256 claimed) {
        harvested = _harvestUpstream();
        claimed = _claimGaugeRewards();
        emit Checkpointed(msg.sender, harvested, claimed, accruedYield());
    }

    function _harvestUpstream() private returns (uint256 harvested) {
        try IAuroveId20(address(id20)).claimRewards() returns (uint256 claimedAmount) {
            return claimedAmount;
        } catch {
            return 0;
        }
    }

    function _claimGaugeRewards() private returns (uint256 claimed) {
        IId20Gauge.AccountState memory state = gauge.accountState(address(this));
        if (state.claimableReward == 0) return 0;
        return gauge.claim(address(this));
    }

    function _toUint128(uint256 value) private pure returns (uint128) {
        require(value <= type(uint128).max, "amount overflow");
        return uint128(value);
    }
}
