// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

import {IId20Gauge} from "./interfaces/IId20Gauge.sol";
import {Id20Interactions} from "./interfaces/Id20Interactions.sol";
import {IPositionRegistry} from "./interfaces/IPositionRegistry.sol";
import {Vault} from "./interfaces/Vault.sol";

/// @title Campaign
/// @notice Campaign for one Id20. Sponsors deposit/withdraw via {Vault}; Id20
///         gauge I/O goes through {Id20Interactions}; the campaign `creator` allocates
///         accrued yield by absolute amounts into recipient balances for later claim,
///         or publishes Merkle rounds for mass seats.
/// @dev Deploy via {CampaignFactory} as an EIP-1167 clone.
contract Campaign is Vault, Id20Interactions {
    using BitMaps for BitMaps.BitMap;
    /// @notice Hard cap on `maxRecipients` (gas bound for allocation loops).
    uint256 public constant MAX_RECIPIENTS_CAP = 64;

    /// @dev Address of the logic contract; clones differ and may call `initialize`.
    address private immutable _IMPLEMENTATION;

    /// @notice Address allowed to call `allocateRewards` / Merkle publish+reclaim (factory create caller).
    address public creator;

    /// @notice Max recipients per `allocateRewards` call (`1 ≤ length ≤ maxRecipients`).
    uint256 public maxRecipients;

    /// @notice Yield reserved for recipient balances / Merkle rounds that have not yet been claimed.
    uint256 public allocatedYield;

    /// @notice True after successful `initialize` (also true on the implementation).
    bool public initialized;

    /// @notice Next Merkle round id assigned by {publishMerkleRound}.
    uint256 public merkleRoundCount;

    /// @notice Unclaimed yield share for `recipient`, accumulated across ballot allocations.
    mapping(address recipient => uint256) public shareOf;

    /// @notice Published Merkle distribution round.
    struct MerkleRound {
        bytes32 root;
        uint256 total;
        uint256 claimed;
        bool active;
    }

    /// @notice Merkle rounds by id (immutable while active; reclaim deactivates).
    mapping(uint256 roundId => MerkleRound) public merkleRounds;

    /// @dev Claimed leaf indices per round.
    mapping(uint256 roundId => BitMaps.BitMap) private _merkleClaimed;

    error AlreadyInitialized();
    error NotClone();
    error InvalidMaxRecipients(uint256 maxRecipients, uint256 cap);
    error OnlyCreator(address caller);
    error InvalidBallot(uint256 length, uint256 maxRecipients);
    error NothingToClaim();
    error InvalidMerkleRoot();
    error InvalidMerkleProof();
    error MerkleAlreadyClaimed(uint256 roundId, uint256 index);
    error MerkleRoundInactive(uint256 roundId);
    error InsufficientUnallocatedYield(uint256 requested, uint256 available);
    error MerkleExceedsRoundTotal(uint256 claimed, uint256 amount, uint256 total);
    error NothingToReclaim();

    event Initialized(
        address indexed id20, address indexed gauge, address indexed creator, uint256 maxRecipients
    );
    event GaugeRewardsClaimed(address indexed caller, uint256 claimed, uint256 unallocatedYield);
    event YieldAllocated(address indexed recipient, uint256 amount);
    event YieldClaimed(address indexed recipient, uint256 amount);
    event MerkleRoundPublished(uint256 indexed roundId, bytes32 root, uint256 totalAmount);
    event MerkleClaimed(
        uint256 indexed roundId, uint256 indexed index, address indexed account, uint256 amount
    );
    event MerkleRemainderReclaimed(uint256 indexed roundId, uint256 amount);

    constructor() {
        _IMPLEMENTATION = address(this);
        initialized = true;
    }

    /// @notice Configure this clone for one Id20 + gauge + creator + registry, then activate.
    /// @param maxRecipients_ Max allocation length; in `[1, MAX_RECIPIENTS_CAP]`.
    /// @param creator_ Sole address allowed to call `allocateRewards` / Merkle publish+reclaim.
    /// @param registry_ Shared {IPositionRegistry} for principal NFTs.
    function initialize(
        IERC20 id20_,
        IId20Gauge gauge_,
        uint256 maxRecipients_,
        address creator_,
        IPositionRegistry registry_
    ) external {
        if (address(this) == _IMPLEMENTATION) revert NotClone();
        if (initialized) revert AlreadyInitialized();
        if (address(id20_) == address(0) || creator_ == address(0)) {
            revert ZeroAddress();
        }
        if (maxRecipients_ == 0 || maxRecipients_ > MAX_RECIPIENTS_CAP) {
            revert InvalidMaxRecipients(maxRecipients_, MAX_RECIPIENTS_CAP);
        }

        initialized = true;
        _setId20(id20_);
        _setRegistry(registry_);
        _setGauge(gauge_);
        _requireGaugeId20(address(id20_));
        maxRecipients = maxRecipients_;
        creator = creator_;

        _activateGauge();

        emit Initialized(address(id20_), address(gauge_), creator_, maxRecipients_);
    }

    /// @notice Surplus not yet assigned to recipient balances or Merkle rounds.
    function unallocatedYield() public view returns (uint256) {
        uint256 surplus = accruedYield();
        uint256 allocated = allocatedYield;
        if (surplus <= allocated) return 0;
        unchecked {
            return surplus - allocated;
        }
    }

    /// @notice Permissionless pull of this campaign's accrued Id20 gauge rewards into the vault.
    function claimGaugeRewards() external nonReentrant returns (uint256 claimed) {
        claimed = _claimGaugeRewards();
        emit GaugeRewardsClaimed(msg.sender, claimed, unallocatedYield());
    }

    /// @notice Creator assigns all unallocated yield to recipients by amount.
    /// @dev May be called whenever new surplus arrives;
    ///      `unallocatedYield` excludes `allocatedYield`, so prior shares are preserved.
    ///      Walks recipients backward from the last entry down to index 1,
    ///      crediting `amounts[i]` capped by remaining available yield. Index 0 receives
    ///      whatever is left (`amounts[0]` is unused). Duplicate recipients are allowed
    ///      (shares accumulate). Does not depend on creator principal.
    function allocateRewards(address[] calldata recipients_, uint256[] calldata amounts)
        external
        nonReentrant
    {
        if (msg.sender != creator) revert OnlyCreator(msg.sender);

        uint256 length = recipients_.length;
        if (length == 0 || length > maxRecipients || length != amounts.length) {
            revert InvalidBallot(length, maxRecipients);
        }

        uint256 available = unallocatedYield();
        if (available == 0) revert ZeroAmount();

        uint256 distributed;

        // Allocate from the end toward the 2nd recipient; first gets the remainder.
        for (uint256 i = length - 1; i != 0; --i) {
            address recipient = recipients_[i];
            if (recipient == address(0)) revert ZeroAddress();

            uint256 remaining;
            unchecked {
                remaining = available - distributed;
            }
            uint256 share = amounts[i];
            if (share > remaining) share = remaining;
            if (share != 0) {
                unchecked {
                    distributed += share;
                    shareOf[recipient] += share;
                }
                emit YieldAllocated(recipient, share);
            }
        }

        address first = recipients_[0];
        if (first == address(0)) revert ZeroAddress();
        unchecked {
            uint256 share = available - distributed;
            if (share != 0) {
                shareOf[first] += share;
                emit YieldAllocated(first, share);
            }
        }

        allocatedYield += available;
    }

    /// @notice Permissionless claim of all yield currently allocated to `recipient`.
    /// @dev Anyone may call; Id20 is always transferred to `recipient` (never to the caller).
    function claim(address recipient) external nonReentrant returns (uint256 total) {
        total = shareOf[recipient];
        if (total == 0) revert NothingToClaim();

        shareOf[recipient] = 0;
        unchecked {
            allocatedYield -= total;
        }

        _transferAsset(recipient, total);
        emit YieldClaimed(recipient, total);
    }

    /// @notice Creator publishes a Merkle distribution round, reserving `totalAmount` of yield.
    /// @dev Leaf format matches OZ StandardMerkleTree `["uint256","address","uint256"]`
    ///      (index, account, amount), double-hashed on-chain. Seats are enforced off-chain.
    ///      Round ids are assigned sequentially from {merkleRoundCount}.
    function publishMerkleRound(bytes32 root, uint256 totalAmount)
        external
        nonReentrant
        returns (uint256 roundId)
    {
        if (msg.sender != creator) revert OnlyCreator(msg.sender);
        if (root == bytes32(0)) revert InvalidMerkleRoot();
        if (totalAmount == 0) revert ZeroAmount();

        uint256 available = unallocatedYield();
        if (totalAmount > available) {
            revert InsufficientUnallocatedYield(totalAmount, available);
        }

        roundId = merkleRoundCount;
        unchecked {
            merkleRoundCount = roundId + 1;
        }

        merkleRounds[roundId] =
            MerkleRound({root: root, total: totalAmount, claimed: 0, active: true});
        allocatedYield += totalAmount;

        emit MerkleRoundPublished(roundId, root, totalAmount);
    }

    /// @notice Permissionless Merkle claim for a published round.
    /// @dev Anyone may call; Id20 is always transferred to `account` (never to the caller).
    function claimMerkle(
        uint256 roundId,
        uint256 index,
        address account,
        uint256 amount,
        bytes32[] calldata proof
    ) external nonReentrant returns (uint256) {
        MerkleRound storage round = merkleRounds[roundId];
        if (!round.active) revert MerkleRoundInactive(roundId);
        if (account == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (_merkleClaimed[roundId].get(index)) revert MerkleAlreadyClaimed(roundId, index);

        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(index, account, amount))));
        if (!MerkleProof.verify(proof, round.root, leaf)) revert InvalidMerkleProof();

        uint256 claimed = round.claimed;
        uint256 total = round.total;
        if (claimed + amount > total) revert MerkleExceedsRoundTotal(claimed, amount, total);

        _merkleClaimed[roundId].set(index);
        unchecked {
            round.claimed = claimed + amount;
            allocatedYield -= amount;
        }

        _transferAsset(account, amount);
        emit MerkleClaimed(roundId, index, account, amount);
        return amount;
    }

    /// @notice Creator returns unclaimed reserved yield from a Merkle round to unallocated surplus.
    /// @dev Deactivates the round so remaining proofs cannot pay after reclaim.
    function reclaimMerkleRemainder(uint256 roundId)
        external
        nonReentrant
        returns (uint256 remainder)
    {
        if (msg.sender != creator) revert OnlyCreator(msg.sender);

        MerkleRound storage round = merkleRounds[roundId];
        if (!round.active) revert MerkleRoundInactive(roundId);

        remainder = round.total - round.claimed;
        if (remainder == 0) revert NothingToReclaim();

        round.active = false;
        unchecked {
            allocatedYield -= remainder;
        }

        emit MerkleRemainderReclaimed(roundId, remainder);
    }

    /// @notice Whether leaf `index` in `roundId` has already been claimed.
    function isMerkleClaimed(uint256 roundId, uint256 index) external view returns (bool) {
        return _merkleClaimed[roundId].get(index);
    }

    /// @dev Keep allocated (unclaimed) yield reserved against principal withdrawals.
    function _solvencyFloor() internal view override returns (uint256) {
        return totalPrincipal + allocatedYield;
    }
}
