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
///         gauge I/O goes through {Id20Interactions}; the campaign `creator`
///         publishes Merkle reward rounds from accrued yield. Leaves settle into
///         per-account {claimable} balances so recipients withdraw once.
/// @dev Deploy via {CampaignFactory} as an EIP-1167 clone. Legacy ballot
///      `allocateRewards` / `shareOf` / `claim` live only on pre-Merkle clones.
contract Campaign is Vault, Id20Interactions {
    using BitMaps for BitMaps.BitMap;

    /// @dev Address of the logic contract; clones differ and may call `initialize`.
    address private immutable _IMPLEMENTATION;

    /// @notice Address allowed to call Merkle publish+reclaim (factory create caller).
    address public creator;

    /// @notice Yield reserved for unsettled Merkle leaves plus unpaid {claimable} balances.
    uint256 public allocatedYield;

    /// @notice True after successful `initialize` (also true on the implementation).
    bool public initialized;

    /// @notice Next Merkle round id assigned by {publishMerkleRound}.
    uint256 public merkleRoundCount;

    /// @notice Published Merkle distribution round.
    struct MerkleRound {
        bytes32 root;
        uint256 total;
        uint256 claimed;
        bool active;
    }

    /// @notice One Merkle leaf to settle into {claimable}.
    struct MerkleLeaf {
        uint256 roundId;
        uint256 index;
        address account;
        uint256 amount;
        bytes32[] proof;
    }

    /// @notice Merkle rounds by id (immutable while active; reclaim deactivates).
    mapping(uint256 roundId => MerkleRound) public merkleRounds;

    /// @notice Settled, unpaid reward balance for `account`.
    mapping(address account => uint256) public claimable;

    /// @dev Settled leaf indices per round.
    mapping(uint256 roundId => BitMaps.BitMap) private _merkleClaimed;

    error AlreadyInitialized();
    error NotClone();
    error OnlyCreator(address caller);
    error InvalidMerkleRoot();
    error InvalidMerkleProof();
    error MerkleAlreadyClaimed(uint256 roundId, uint256 index);
    error MerkleRoundInactive(uint256 roundId);
    error InsufficientUnallocatedYield(uint256 requested, uint256 available);
    error MerkleExceedsRoundTotal(uint256 claimed, uint256 amount, uint256 total);
    error NothingToReclaim();
    error NothingToClaim();
    error EmptyMerkleBatch();

    event Initialized(address indexed id20, address indexed gauge, address indexed creator);
    event GaugeRewardsClaimed(address indexed caller, uint256 claimed, uint256 unallocatedYield);
    event MerkleRoundPublished(uint256 indexed roundId, bytes32 root, uint256 totalAmount);
    event MerkleSettled(
        uint256 indexed roundId, uint256 indexed index, address indexed account, uint256 amount
    );
    event RewardsClaimed(address indexed account, uint256 amount);
    event MerkleRemainderReclaimed(uint256 indexed roundId, uint256 amount);

    constructor() {
        _IMPLEMENTATION = address(this);
        initialized = true;
    }

    /// @notice Configure this clone for one Id20 + gauge + creator + registry, then activate.
    /// @param creator_ Sole address allowed to call Merkle publish+reclaim.
    /// @param registry_ Shared {IPositionRegistry} for principal NFTs.
    function initialize(
        IERC20 id20_,
        IId20Gauge gauge_,
        address creator_,
        IPositionRegistry registry_
    ) external {
        if (address(this) == _IMPLEMENTATION) revert NotClone();
        if (initialized) revert AlreadyInitialized();
        if (address(id20_) == address(0) || creator_ == address(0)) {
            revert ZeroAddress();
        }

        initialized = true;
        _setAsset(id20_);
        _setRegistry(registry_);
        _setGauge(gauge_);
        _requireGaugeId20(address(id20_));
        creator = creator_;

        _activateGauge();

        emit Initialized(address(id20_), address(gauge_), creator_);
    }

    /// @notice Campaign Id20 token wired as Vault {asset}.
    function id20() public view returns (IERC20) {
        return asset;
    }

    /// @notice Surplus not yet reserved by Merkle rounds.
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

    /// @notice Permissionless settle of one Merkle leaf into {claimable}.
    /// @dev Anyone may call. Credits `account`; does not transfer tokens.
    function settleMerkle(
        uint256 roundId,
        uint256 index,
        address account,
        uint256 amount,
        bytes32[] calldata proof
    ) external nonReentrant returns (uint256) {
        return _settleMerkle(roundId, index, account, amount, proof);
    }

    /// @notice Permissionless settle of many Merkle leaves into {claimable}.
    function settleMerkleBatch(MerkleLeaf[] calldata leaves)
        external
        nonReentrant
        returns (uint256 settled)
    {
        uint256 n = leaves.length;
        if (n == 0) revert EmptyMerkleBatch();
        for (uint256 i; i < n; ++i) {
            MerkleLeaf calldata leaf = leaves[i];
            settled += _settleMerkle(
                leaf.roundId, leaf.index, leaf.account, leaf.amount, leaf.proof
            );
        }
    }

    /// @notice Permissionless withdraw of `account`'s accumulated {claimable} balance.
    /// @dev Anyone may call; Id20 is always transferred to `account` (never to the caller).
    function claim(address account) external nonReentrant returns (uint256 amount) {
        if (account == address(0)) revert ZeroAddress();
        amount = claimable[account];
        if (amount == 0) revert NothingToClaim();

        claimable[account] = 0;
        unchecked {
            allocatedYield -= amount;
        }

        _transferAsset(account, amount);
        emit RewardsClaimed(account, amount);
    }

    /// @notice Creator returns unsettled reserved yield from a Merkle round to unallocated surplus.
    /// @dev Deactivates the round so remaining proofs cannot settle after reclaim.
    ///      Amounts already credited to {claimable} stay reserved until {claim}.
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

    /// @notice Whether leaf `index` in `roundId` has already been settled into {claimable}.
    function isMerkleClaimed(uint256 roundId, uint256 index) external view returns (bool) {
        return _merkleClaimed[roundId].get(index);
    }

    /// @dev Keep reserved (unsettled + unpaid claimable) yield locked against principal withdrawals.
    function _solvencyFloor() internal view override returns (uint256) {
        return totalPrincipal + allocatedYield;
    }

    function _settleMerkle(
        uint256 roundId,
        uint256 index,
        address account,
        uint256 amount,
        bytes32[] calldata proof
    ) internal returns (uint256) {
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
            claimable[account] += amount;
        }

        emit MerkleSettled(roundId, index, account, amount);
        return amount;
    }
}
