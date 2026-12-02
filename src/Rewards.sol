// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IAuroveId20} from "./interfaces/IAuroveId20.sol";
import {IId20Gauge} from "./interfaces/IId20Gauge.sol";

/// @title Rewards
/// @notice Sponsor system for one Id20. Deposits mint transferable position NFTs locked for
///         `lockEpochs` weekly epochs (set at initialize, max 26 ≈ 6 months). After unlock,
///         principal may be withdrawn; harvested yield stays in this contract.
/// @dev Deploy via {RewardsFactory} as an EIP-1167 clone. Each clone has its own address and
///      accounting. `initialize` activates the clone on the Id20 gauge.
contract Rewards is IERC721, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Weekly epoch length — matches Id20Gauge / RewardsBook.
    uint256 public constant EPOCH_DURATION = 1 weeks;

    /// @notice Maximum lock length in epochs (26 weeks ≈ 6 months).
    uint256 public constant MAX_LOCK_EPOCHS = 26;

    /// @dev Address of the logic contract; clones differ and may call `initialize`.
    address private immutable _IMPLEMENTATION;

    /// @notice Id20 accepted from sponsors (set once in `initialize`).
    IERC20 public id20;

    /// @notice Id20 gauge that indexes rewards for this holder (set once in `initialize`).
    IId20Gauge public gauge;

    /// @notice Epochs each new deposit stays locked (`unlockEpoch = currentEpoch + lockEpochs`).
    uint64 public lockEpochs;

    /// @notice Aggregate sponsor principal still owed (excludes harvested yield).
    uint256 public totalPrincipal;

    /// @notice Sum of position principal per owner (moves on transfer).
    mapping(address owner => uint256 principal) public principalOf;

    /// @notice True after successful `initialize` (also true on the implementation).
    bool public initialized;

    string private _name;
    string private _symbol;

    uint256 private _nextTokenId;

    struct Position {
        uint128 amount;
        uint64 unlockEpoch;
    }

    mapping(uint256 tokenId => Position) private _positions;
    mapping(uint256 tokenId => address) private _owners;
    mapping(address owner => uint256) private _balances;
    mapping(uint256 tokenId => address) private _tokenApprovals;
    mapping(address owner => mapping(address operator => bool)) private _operatorApprovals;

    error ZeroAddress();
    error ZeroAmount();
    error AlreadyInitialized();
    error NotClone();
    error InvalidLockEpochs(uint256 lockEpochs, uint256 maxLockEpochs);
    error GaugeMismatch(address expectedId20, address gaugeId20);
    error InsufficientPrincipal(uint256 tokenId, uint256 amount, uint256 requested);
    error PositionLocked(uint256 tokenId, uint256 unlockEpoch, uint256 currentEpoch);
    error Insolvency(uint256 balance, uint256 totalPrincipal_);
    error NotPositionOwner(address caller, uint256 tokenId);
    error InvalidTokenId(uint256 tokenId);
    error NotApprovedOrOwner(address caller, uint256 tokenId);
    error InvalidReceiver();

    event Initialized(
        address indexed id20, address indexed gauge, uint256 lockEpochs, string name, string symbol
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

    /// @notice Configure this clone for one Id20 + gauge, set lock length and NFT metadata,
    ///         then activate on the gauge.
    /// @param lockEpochs_ Epochs each deposit stays locked; must be in `[1, MAX_LOCK_EPOCHS]`
    ///        (26 weeks ≈ 6 months).
    function initialize(
        IERC20 id20_,
        IId20Gauge gauge_,
        uint256 lockEpochs_,
        string memory name_,
        string memory symbol_
    ) external {
        if (address(this) == _IMPLEMENTATION) revert NotClone();
        if (initialized) revert AlreadyInitialized();
        if (address(id20_) == address(0) || address(gauge_) == address(0)) revert ZeroAddress();
        if (lockEpochs_ == 0 || lockEpochs_ > MAX_LOCK_EPOCHS) {
            revert InvalidLockEpochs(lockEpochs_, MAX_LOCK_EPOCHS);
        }

        address gaugeToken = gauge_.id20();
        if (gaugeToken != address(id20_)) revert GaugeMismatch(address(id20_), gaugeToken);

        initialized = true;
        id20 = id20_;
        gauge = gauge_;
        lockEpochs = uint64(lockEpochs_);
        _name = name_;
        _symbol = symbol_;

        gauge_.activate();

        emit Initialized(address(id20_), address(gauge_), lockEpochs_, name_, symbol_);
    }

    /// @notice Current weekly epoch (`block.timestamp / 1 weeks`), matching Id20Gauge.
    function currentEpoch() public view returns (uint256) {
        return block.timestamp / EPOCH_DURATION;
    }

    function name() external view returns (string memory) {
        return _name;
    }

    function symbol() external view returns (string memory) {
        return _symbol;
    }

    /// @notice Principal amount locked in `tokenId`.
    function positionAmount(uint256 tokenId) external view returns (uint256) {
        _requireMinted(tokenId);
        return _positions[tokenId].amount;
    }

    /// @notice Epoch at which `tokenId` becomes withdrawable (`currentEpoch >= unlockEpoch`).
    function unlockEpochOf(uint256 tokenId) external view returns (uint256) {
        _requireMinted(tokenId);
        return _positions[tokenId].unlockEpoch;
    }

    /// @notice Whether `tokenId` can be withdrawn in the current epoch.
    function isUnlocked(uint256 tokenId) public view returns (bool) {
        _requireMinted(tokenId);
        return currentEpoch() >= _positions[tokenId].unlockEpoch;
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

    /// @notice Deposit Id20 and mint a transferable position locked until the next reward epoch.
    /// @return tokenId Newly minted position id.
    function deposit(uint256 amount) external nonReentrant returns (uint256 tokenId) {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        id20.safeTransferFrom(sponsor, address(this), amount);

        uint256 unlockEpoch = currentEpoch() + lockEpochs;
        tokenId = ++_nextTokenId;

        _positions[tokenId] =
            Position({amount: _toUint128(amount), unlockEpoch: uint64(unlockEpoch)});
        _mint(sponsor, tokenId);

        principalOf[sponsor] += amount;
        totalPrincipal += amount;

        emit Deposited(sponsor, tokenId, amount, unlockEpoch);
    }

    /// @notice Withdraw principal from an unlocked position. Yield surplus stays in this contract.
    /// @dev Burns the NFT when `amount` equals the remaining principal.
    function withdraw(uint256 tokenId, uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();

        address sponsor = msg.sender;
        if (_owners[tokenId] != sponsor) revert NotPositionOwner(sponsor, tokenId);

        Position storage position = _positions[tokenId];
        uint256 unlockEpoch = position.unlockEpoch;
        uint256 epoch = currentEpoch();
        if (epoch < unlockEpoch) revert PositionLocked(tokenId, unlockEpoch, epoch);

        uint256 principal = position.amount;
        if (amount > principal) revert InsufficientPrincipal(tokenId, principal, amount);

        uint256 remaining;
        unchecked {
            remaining = principal - amount;
            principalOf[sponsor] -= amount;
            totalPrincipal -= amount;
        }

        if (remaining == 0) {
            delete _positions[tokenId];
            _burn(tokenId);
        } else {
            position.amount = _toUint128(remaining);
        }

        id20.safeTransfer(sponsor, amount);

        uint256 balance = id20.balanceOf(address(this));
        if (balance < totalPrincipal) revert Insolvency(balance, totalPrincipal);

        emit Withdrawn(sponsor, tokenId, amount, remaining);
    }

    /// @notice Harvest upstream rewards into the gauge (best-effort), then claim this clone's accrual.
    function checkpoint() external nonReentrant returns (uint256 harvested, uint256 claimed) {
        harvested = _harvestUpstream();
        claimed = _claimGaugeRewards();
        emit Checkpointed(msg.sender, harvested, claimed, accruedYield());
    }

    // -------------------------------------------------------------------------
    // IERC721
    // -------------------------------------------------------------------------

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC721).interfaceId || interfaceId == type(IERC165).interfaceId
            || interfaceId == 0x5b5e139f; // IERC721Metadata
    }

    function balanceOf(address owner) external view returns (uint256) {
        if (owner == address(0)) revert ZeroAddress();
        return _balances[owner];
    }

    function ownerOf(uint256 tokenId) external view returns (address) {
        return _requireMinted(tokenId);
    }

    function approve(address to, uint256 tokenId) external {
        address owner = _requireMinted(tokenId);
        if (msg.sender != owner && !isApprovedForAll(owner, msg.sender)) {
            revert NotApprovedOrOwner(msg.sender, tokenId);
        }
        _tokenApprovals[tokenId] = to;
        emit Approval(owner, to, tokenId);
    }

    function getApproved(uint256 tokenId) external view returns (address) {
        _requireMinted(tokenId);
        return _tokenApprovals[tokenId];
    }

    function setApprovalForAll(address operator, bool approved) external {
        if (operator == address(0)) revert ZeroAddress();
        _operatorApprovals[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function isApprovedForAll(address owner, address operator) public view returns (bool) {
        return _operatorApprovals[owner][operator];
    }

    function transferFrom(address from, address to, uint256 tokenId) public {
        _transfer(from, to, tokenId);
    }

    function safeTransferFrom(address from, address to, uint256 tokenId) external {
        safeTransferFrom(from, to, tokenId, "");
    }

    function safeTransferFrom(address from, address to, uint256 tokenId, bytes memory data) public {
        _transfer(from, to, tokenId);
        if (!_checkOnERC721Received(from, to, tokenId, data)) revert InvalidReceiver();
    }

    // -------------------------------------------------------------------------
    // Internals
    // -------------------------------------------------------------------------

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

    function _mint(address to, uint256 tokenId) private {
        _owners[tokenId] = to;
        unchecked {
            _balances[to] += 1;
        }
        emit Transfer(address(0), to, tokenId);
    }

    function _burn(uint256 tokenId) private {
        address owner = _owners[tokenId];
        delete _tokenApprovals[tokenId];
        unchecked {
            _balances[owner] -= 1;
        }
        delete _owners[tokenId];
        emit Transfer(owner, address(0), tokenId);
    }

    function _transfer(address from, address to, uint256 tokenId) private {
        if (to == address(0)) revert ZeroAddress();
        address owner = _requireMinted(tokenId);
        if (owner != from) revert NotPositionOwner(from, tokenId);
        if (
            msg.sender != from && !isApprovedForAll(from, msg.sender)
                && msg.sender != _tokenApprovals[tokenId]
        ) {
            revert NotApprovedOrOwner(msg.sender, tokenId);
        }

        uint256 amount = _positions[tokenId].amount;
        delete _tokenApprovals[tokenId];

        unchecked {
            _balances[from] -= 1;
            _balances[to] += 1;
            principalOf[from] -= amount;
            principalOf[to] += amount;
        }
        _owners[tokenId] = to;

        emit Transfer(from, to, tokenId);
    }

    function _requireMinted(uint256 tokenId) private view returns (address owner) {
        owner = _owners[tokenId];
        if (owner == address(0)) revert InvalidTokenId(tokenId);
    }

    function _toUint128(uint256 value) private pure returns (uint128) {
        require(value <= type(uint128).max, "amount overflow");
        return uint128(value);
    }

    function _checkOnERC721Received(address from, address to, uint256 tokenId, bytes memory data)
        private
        returns (bool)
    {
        if (to.code.length == 0) return true;
        try IERC721Receiver(to).onERC721Received(msg.sender, from, tokenId, data) returns (
            bytes4 retval
        ) {
            return retval == IERC721Receiver.onERC721Received.selector;
        } catch {
            return false;
        }
    }
}
