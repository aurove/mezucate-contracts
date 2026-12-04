// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IId20Gauge} from "./interfaces/IId20Gauge.sol";
import {IPositionRegistry} from "./interfaces/IPositionRegistry.sol";

/// @title Rewards
/// @notice Sponsor system for one Id20. Deposits mint positions on the central
///         {PositionRegistry}. This contract holds Id20, tracks `totalPrincipal`, and
///         pays gauge yield via a weekly 1:1 vote (weight = position amount).
/// @dev Eligibility uses a live equal-share midpoint: a recipient is eligible when
///      `votesFor * maxRecipients >= totalVotes` (i.e. votes ≥ ceil(totalVotes / maxRecipients)).
///      At most `maxRecipients` addresses can clear that bar. As votes pile up the bar rises.
///      Deploy via {RewardsFactory} as an EIP-1167 clone.
contract Rewards is ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Weekly epoch length — matches Id20Gauge / PositionRegistry.
    uint256 public constant EPOCH_DURATION = 1 weeks;

    /// @notice Maximum lock length in epochs (26 weeks ≈ 6 months).
    uint256 public constant MAX_LOCK_EPOCHS = 26;

    /// @notice Hard cap on `maxRecipients` (gas bound for ballot loops).
    uint256 public constant MAX_RECIPIENTS_CAP = 64;

    /// @notice Hard cap on unique vote candidates per epoch (gas bound for eligibility scan).
    uint256 public constant MAX_EPOCH_CANDIDATES = 256;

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

    /// @notice Max ballot size and equal-share divisor for eligibility (`1 ≤ length ≤ maxRecipients`).
    uint256 public maxRecipients;

    /// @notice Aggregate principal owed across this system's registry positions (for yield math).
    uint256 public totalPrincipal;

    /// @notice Yield locked into epoch pots that has not yet been claimed (still held here).
    uint256 public allocatedYield;

    /// @notice Last epoch that finished a yield checkpoint (starts at initialize epoch).
    uint256 public lastCheckpointEpoch;

    /// @notice True after successful `initialize` (also true on the implementation).
    bool public initialized;

    /// @notice Yield reserved for `epoch` after that epoch closes with votes.
    mapping(uint256 epoch => uint256) public epochYield;

    /// @notice Total vote weight cast in `epoch`.
    mapping(uint256 epoch => uint256) public totalVotes;

    /// @notice Vote weight for `recipient` in `epoch` (recipients are introduced by `vote`).
    mapping(uint256 epoch => mapping(address recipient => uint256)) public votesFor;

    /// @notice True if `tokenId` already voted in `epoch`.
    mapping(uint256 epoch => mapping(uint256 tokenId => bool)) public hasVoted;

    /// @notice True if `recipient` already claimed their share for `epoch`.
    mapping(uint256 epoch => mapping(address recipient => bool)) public hasClaimed;

    /// @notice True once eligible vote weight for `epoch` has been scanned and cached.
    mapping(uint256 epoch => bool) public epochEligibilityCached;

    /// @notice Sum of vote weights of recipients that clear the equal-share bar for `epoch`.
    mapping(uint256 epoch => uint256) public epochEligibleVotes;

    /// @notice Aggregate eligible weight already claimed for `epoch` (for dust release).
    mapping(uint256 epoch => uint256) public epochClaimedWeight;

    /// @notice Aggregate Id20 already paid out for `epoch`.
    mapping(uint256 epoch => uint256) public epochPaid;

    /// @dev Unique addresses that received any votes in `epoch` (order of first vote).
    mapping(uint256 epoch => address[]) private _epochCandidates;

    /// @dev True if `account` was already pushed into `_epochCandidates[epoch]`.
    mapping(uint256 epoch => mapping(address account => bool)) private _isEpochCandidate;

    error ZeroAddress();
    error ZeroAmount();
    error AlreadyInitialized();
    error NotClone();
    error InvalidLockEpochs(uint256 lockEpochs, uint256 maxLockEpochs);
    error InvalidMaxRecipients(uint256 maxRecipients, uint256 cap);
    error GaugeMismatch(address expectedId20, address gaugeId20);
    error WrongSystem(address expected, address actual);
    error InsufficientPrincipal(uint256 tokenId, uint256 amount, uint256 requested);
    error PositionLocked(uint256 tokenId, uint256 unlockEpoch, uint256 currentEpoch);
    error PositionUnlocked(uint256 tokenId, uint256 unlockEpoch, uint256 currentEpoch);
    error Insolvency(uint256 balance, uint256 totalPrincipal_);
    error NotPositionOwner(address caller, uint256 tokenId);
    error NoGaugeRewards();
    error AlreadyVoted(uint256 epoch, uint256 tokenId);
    error InvalidBallot(uint256 length, uint256 maxRecipients);
    error WeightMismatch(uint256 weightsSum, uint256 amount);
    error DuplicateRecipient(address account);
    error TooManyCandidates(uint256 epoch, uint256 maxCandidates);
    error EpochNotEnded(uint256 epoch, uint256 currentEpoch);
    error AlreadyClaimed(uint256 epoch, address recipient);
    error NotEligible(uint256 epoch, address recipient, uint256 votes, uint256 threshold);
    error NothingToClaim(uint256 epoch, address recipient);

    event Initialized(
        address indexed id20,
        address indexed gauge,
        address indexed registry,
        uint256 lockEpochs,
        uint256 maxRecipients
    );
    event Deposited(
        address indexed sponsor, uint256 indexed tokenId, uint256 amount, uint256 unlockEpoch
    );
    event Withdrawn(
        address indexed sponsor, uint256 indexed tokenId, uint256 amount, uint256 amountRemaining
    );
    event GaugeRewardsClaimed(address indexed caller, uint256 claimed, uint256 unallocatedYield);
    event Voted(
        uint256 indexed epoch,
        uint256 indexed tokenId,
        address indexed owner,
        uint256 amount,
        address[] recipients,
        uint256[] weights
    );
    event YieldCheckpointed(uint256 indexed epoch, uint256 amount, uint256 unallocatedRemaining);
    event EligibilityCached(uint256 indexed epoch, uint256 eligibleVotes, uint256 threshold);
    event YieldClaimed(
        uint256 indexed epoch, address indexed recipient, uint256 amount, uint256 totalEpochYield
    );

    constructor() {
        _IMPLEMENTATION = address(this);
        initialized = true;
    }

    /// @notice Configure this clone for one Id20 + gauge + central registry, then activate.
    /// @param lockEpochs_ Epochs each deposit stays locked; must be in `[1, MAX_LOCK_EPOCHS]`.
    /// @param maxRecipients_ Max ballot size and equal-share divisor; in `[1, MAX_RECIPIENTS_CAP]`.
    function initialize(
        IERC20 id20_,
        IId20Gauge gauge_,
        IPositionRegistry registry_,
        uint256 lockEpochs_,
        uint256 maxRecipients_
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
        if (maxRecipients_ == 0 || maxRecipients_ > MAX_RECIPIENTS_CAP) {
            revert InvalidMaxRecipients(maxRecipients_, MAX_RECIPIENTS_CAP);
        }

        address gaugeToken = gauge_.id20();
        if (gaugeToken != address(id20_)) revert GaugeMismatch(address(id20_), gaugeToken);

        initialized = true;
        id20 = id20_;
        gauge = gauge_;
        registry = registry_;
        lockEpochs = uint64(lockEpochs_);
        maxRecipients = maxRecipients_;
        lastCheckpointEpoch = block.timestamp / EPOCH_DURATION;

        gauge_.activate();

        emit Initialized(
            address(id20_), address(gauge_), address(registry_), lockEpochs_, maxRecipients_
        );
    }

    /// @notice Current weekly epoch (`block.timestamp / 1 weeks`).
    function currentEpoch() public view returns (uint256) {
        return block.timestamp / EPOCH_DURATION;
    }

    /// @notice Id20 held above outstanding sponsor principal (includes unclaimed epoch pots).
    function accruedYield() public view returns (uint256) {
        uint256 balance = id20.balanceOf(address(this));
        uint256 principal = totalPrincipal;
        if (balance <= principal) return 0;
        unchecked {
            return balance - principal;
        }
    }

    /// @notice Surplus not yet locked into an epoch pot.
    function unallocatedYield() public view returns (uint256) {
        uint256 surplus = accruedYield();
        uint256 allocated = allocatedYield;
        if (surplus <= allocated) return 0;
        unchecked {
            return surplus - allocated;
        }
    }

    /// @notice Number of unique addresses that received votes in `epoch`.
    function epochCandidateCount(uint256 epoch) external view returns (uint256) {
        return _epochCandidates[epoch].length;
    }

    /// @notice Candidate at index `i` for `epoch` (order of first vote).
    function epochCandidateAt(uint256 epoch, uint256 i) external view returns (address) {
        return _epochCandidates[epoch][i];
    }

    /// @notice Live equal-share midpoint for `epoch`: `ceil(totalVotes / maxRecipients)`.
    /// @dev Rises as votes pile up. A recipient needs `votesFor >= threshold` to be eligible
    ///      (equivalently `votesFor * maxRecipients >= totalVotes`). Returns 0 when no votes.
    function eligibilityThreshold(uint256 epoch) public view returns (uint256) {
        uint256 total = totalVotes[epoch];
        if (total == 0) return 0;
        return (total + maxRecipients - 1) / maxRecipients;
    }

    /// @notice True if `recipient` clears the equal-share bar for `epoch`.
    function isEligible(uint256 epoch, address recipient) public view returns (bool) {
        uint256 total = totalVotes[epoch];
        if (total == 0) return false;
        return votesFor[epoch][recipient] * maxRecipients >= total;
    }

    /// @notice Id20 `recipient` can claim for `epoch` (0 if below the midpoint / not ready).
    function claimable(uint256 epoch, address recipient) public view returns (uint256) {
        if (epoch >= currentEpoch()) return 0;
        if (hasClaimed[epoch][recipient]) return 0;

        uint256 pot = epochYield[epoch];
        uint256 weight = votesFor[epoch][recipient];
        if (pot == 0 || weight == 0) return 0;
        if (!isEligible(epoch, recipient)) return 0;

        uint256 eligibleVotes = epochEligibilityCached[epoch]
            ? epochEligibleVotes[epoch]
            : _eligibleVotesSum(epoch);
        if (eligibleVotes == 0) return 0;
        return (pot * weight) / eligibleVotes;
    }

    /// @notice Deposit Id20 and mint a transferable position on the central registry.
    function deposit(uint256 amount) external nonReentrant returns (uint256 tokenId) {
        _checkpointYield();
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        id20.safeTransferFrom(sponsor, address(this), amount);

        uint256 unlockEpoch = currentEpoch() + lockEpochs;
        tokenId = registry.mint(sponsor, _toUint128(amount), uint64(unlockEpoch));

        totalPrincipal += amount;

        emit Deposited(sponsor, tokenId, amount, unlockEpoch);
    }

    /// @notice Withdraw principal from an unlocked position owned by the caller on the registry.
    function withdraw(uint256 tokenId, uint256 amount) external nonReentrant {
        _checkpointYield();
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
            totalPrincipal -= amount;
        }

        id20.safeTransfer(sponsor, amount);

        uint256 balance = id20.balanceOf(address(this));
        if (balance < totalPrincipal + allocatedYield) {
            revert Insolvency(balance, totalPrincipal);
        }

        emit Withdrawn(sponsor, tokenId, amount, remaining);
    }

    /// @notice Permissionless pull of this system's accrued Id20 gauge rewards into the vault.
    function claimGaugeRewards() external nonReentrant returns (uint256 claimed) {
        _checkpointYield();
        IId20Gauge.AccountState memory state = gauge.accountState(address(this));
        if (state.claimableReward == 0) revert NoGaugeRewards();
        claimed = gauge.claim(address(this));
        emit GaugeRewardsClaimed(msg.sender, claimed, unallocatedYield());
    }

    /// @notice Cast this position's full amount as vote weight for the current epoch.
    /// @dev Once per locked `tokenId` per epoch. Ballot length ∈ `[1, maxRecipients]`.
    ///      Voting raises `totalVotes`, which raises `eligibilityThreshold` for everyone.
    function vote(uint256 tokenId, address[] calldata recipients_, uint256[] calldata weights)
        external
        nonReentrant
    {
        _checkpointYield();

        uint256 length = recipients_.length;
        if (length == 0 || length > maxRecipients || length != weights.length) {
            revert InvalidBallot(length, maxRecipients);
        }

        address owner = msg.sender;
        if (IERC721(address(registry)).ownerOf(tokenId) != owner) {
            revert NotPositionOwner(owner, tokenId);
        }

        (address system, uint128 amount, uint64 unlockEpoch) = registry.positions(tokenId);
        if (system != address(this)) revert WrongSystem(address(this), system);
        if (amount == 0) revert ZeroAmount();

        uint256 epoch = currentEpoch();
        if (epoch >= unlockEpoch) revert PositionUnlocked(tokenId, unlockEpoch, epoch);
        if (hasVoted[epoch][tokenId]) revert AlreadyVoted(epoch, tokenId);

        uint256 weightsSum;
        for (uint256 i; i < length; ++i) {
            address recipient = recipients_[i];
            uint256 weight = weights[i];
            if (recipient == address(0)) revert ZeroAddress();
            if (weight == 0) revert ZeroAmount();

            for (uint256 j; j < i; ++j) {
                if (recipients_[j] == recipient) revert DuplicateRecipient(recipient);
            }

            weightsSum += weight;
            _addCandidate(epoch, recipient);
            votesFor[epoch][recipient] += weight;
        }
        if (weightsSum != amount) revert WeightMismatch(weightsSum, amount);

        hasVoted[epoch][tokenId] = true;
        totalVotes[epoch] += amount;

        emit Voted(epoch, tokenId, owner, amount, recipients_, weights);
    }

    /// @notice Permissionless claim of an eligible recipient's pro-rata share of `epoch`'s pot.
    /// @dev Must clear the equal-share midpoint. Share uses eligible weights only.
    function claim(uint256 epoch, address recipient) external nonReentrant returns (uint256 share) {
        _checkpointYield();

        uint256 current = currentEpoch();
        if (epoch >= current) revert EpochNotEnded(epoch, current);
        if (recipient == address(0)) revert ZeroAddress();
        if (hasClaimed[epoch][recipient]) revert AlreadyClaimed(epoch, recipient);

        uint256 total = totalVotes[epoch];
        uint256 weight = votesFor[epoch][recipient];
        uint256 threshold = eligibilityThreshold(epoch);
        if (total == 0 || weight == 0) revert NothingToClaim(epoch, recipient);
        if (weight * maxRecipients < total) {
            revert NotEligible(epoch, recipient, weight, threshold);
        }

        _cacheEligibility(epoch);

        uint256 pot = epochYield[epoch];
        uint256 eligibleVotes = epochEligibleVotes[epoch];
        if (pot == 0 || eligibleVotes == 0) revert NothingToClaim(epoch, recipient);

        share = (pot * weight) / eligibleVotes;
        if (share == 0) revert NothingToClaim(epoch, recipient);

        hasClaimed[epoch][recipient] = true;
        epochPaid[epoch] += share;
        epochClaimedWeight[epoch] += weight;

        unchecked {
            allocatedYield -= share;
        }

        // When every eligible weight has claimed, release integer-division dust.
        // Ineligible votes are excluded from the denominator, so the pot goes to eligibles only.
        if (epochClaimedWeight[epoch] == eligibleVotes) {
            uint256 dust = pot - epochPaid[epoch];
            if (dust > 0) {
                unchecked {
                    allocatedYield -= dust;
                }
            }
        }

        id20.safeTransfer(recipient, share);
        emit YieldClaimed(epoch, recipient, share, pot);
    }

    /// @dev On first touch in a new epoch, lock unallocated surplus into the epoch that just
    ///      ended — but only if that epoch received votes. Otherwise surplus stays unallocated.
    function _checkpointYield() internal {
        uint256 epoch = currentEpoch();
        uint256 last = lastCheckpointEpoch;
        if (epoch == last) return;

        uint256 fresh = unallocatedYield();
        if (fresh > 0 && totalVotes[last] > 0) {
            epochYield[last] += fresh;
            allocatedYield += fresh;
            emit YieldCheckpointed(last, fresh, 0);
        } else if (fresh > 0) {
            emit YieldCheckpointed(last, 0, fresh);
        }

        lastCheckpointEpoch = epoch;
    }

    function _addCandidate(uint256 epoch, address recipient) private {
        if (_isEpochCandidate[epoch][recipient]) return;
        if (_epochCandidates[epoch].length >= MAX_EPOCH_CANDIDATES) {
            revert TooManyCandidates(epoch, MAX_EPOCH_CANDIDATES);
        }
        _isEpochCandidate[epoch][recipient] = true;
        _epochCandidates[epoch].push(recipient);
    }

    /// @dev Cache the sum of weights that clear the equal-share bar (idempotent).
    function _cacheEligibility(uint256 epoch) private {
        if (epochEligibilityCached[epoch]) return;

        uint256 eligibleVotes = _eligibleVotesSum(epoch);
        epochEligibleVotes[epoch] = eligibleVotes;
        epochEligibilityCached[epoch] = true;
        emit EligibilityCached(epoch, eligibleVotes, eligibilityThreshold(epoch));
    }

    function _eligibleVotesSum(uint256 epoch) private view returns (uint256 eligibleVotes) {
        uint256 total = totalVotes[epoch];
        if (total == 0) return 0;

        address[] storage candidates = _epochCandidates[epoch];
        uint256 n = candidates.length;
        uint256 cap = maxRecipients;
        for (uint256 i; i < n; ++i) {
            uint256 weight = votesFor[epoch][candidates[i]];
            if (weight * cap >= total) {
                eligibleVotes += weight;
            }
        }
    }

    function _toUint128(uint256 value) private pure returns (uint128) {
        require(value <= type(uint128).max, "amount overflow");
        return uint128(value);
    }
}
