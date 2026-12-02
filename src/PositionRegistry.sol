// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

import {IPositionRegistry} from "./interfaces/IPositionRegistry.sol";
import {IRewardsPositionAccounting} from "./interfaces/IRewardsPositionAccounting.sol";

/// @title PositionRegistry
/// @notice Central ERC721 registry for all Mezucate sponsor positions. Each Rewards system
///         mints/burns here; transfers keep per-system principal accounting in sync via hook.
contract PositionRegistry is ERC721, IPositionRegistry {
    /// @notice Weekly epoch length — matches Id20Gauge / Rewards.
    uint256 public constant EPOCH_DURATION = 1 weeks;

    /// @notice Factory allowed to register Rewards systems.
    address public immutable override factory;

    /// @notice True if `account` is an authorized Rewards system.
    mapping(address account => bool) public override isSystem;

    mapping(uint256 tokenId => Position) private _positions;

    uint256 private _nextTokenId;

    error ZeroAddress();
    error ZeroAmount();
    error OnlyFactory(address caller);
    error OnlySystem(address caller);
    error SystemAlreadyRegistered(address system);
    error InvalidTokenId(uint256 tokenId);
    error WrongSystem(address expected, address actual);
    error InsufficientAmount(uint256 tokenId, uint256 amount, uint256 requested);

    event SystemRegistered(address indexed system);
    event PositionMinted(
        address indexed system,
        address indexed to,
        uint256 indexed tokenId,
        uint256 amount,
        uint256 unlockEpoch
    );
    event PositionReduced(
        address indexed system, uint256 indexed tokenId, uint256 amount, uint256 remaining
    );

    constructor(address factory_) ERC721("Mezucate Position", "mPOS") {
        if (factory_ == address(0)) revert ZeroAddress();
        factory = factory_;
    }

    /// @inheritdoc IPositionRegistry
    function positions(uint256 tokenId)
        external
        view
        override
        returns (address system, uint128 amount, uint64 unlockEpoch)
    {
        Position memory position = _requirePosition(tokenId);
        return (position.system, position.amount, position.unlockEpoch);
    }

    /// @inheritdoc IPositionRegistry
    function currentEpoch() public view override returns (uint256) {
        return block.timestamp / EPOCH_DURATION;
    }

    /// @inheritdoc IPositionRegistry
    function isUnlocked(uint256 tokenId) public view override returns (bool) {
        Position memory position = _requirePosition(tokenId);
        return currentEpoch() >= position.unlockEpoch;
    }

    /// @inheritdoc IPositionRegistry
    function registerSystem(address system) external override {
        if (msg.sender != factory) revert OnlyFactory(msg.sender);
        if (system == address(0)) revert ZeroAddress();
        if (isSystem[system]) revert SystemAlreadyRegistered(system);

        isSystem[system] = true;
        emit SystemRegistered(system);
    }

    /// @inheritdoc IPositionRegistry
    function mint(address to, uint128 amount, uint64 unlockEpoch)
        external
        override
        returns (uint256 tokenId)
    {
        if (!isSystem[msg.sender]) revert OnlySystem(msg.sender);
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();

        tokenId = ++_nextTokenId;
        _positions[tokenId] =
            Position({system: msg.sender, amount: amount, unlockEpoch: unlockEpoch});
        _safeMint(to, tokenId);

        emit PositionMinted(msg.sender, to, tokenId, amount, unlockEpoch);
    }

    /// @inheritdoc IPositionRegistry
    function reduceAmount(uint256 tokenId, uint128 amount)
        external
        override
        returns (uint128 remaining)
    {
        if (!isSystem[msg.sender]) revert OnlySystem(msg.sender);

        Position storage position = _positions[tokenId];
        if (position.system == address(0)) revert InvalidTokenId(tokenId);
        if (position.system != msg.sender) revert WrongSystem(position.system, msg.sender);
        if (amount == 0 || amount > position.amount) {
            revert InsufficientAmount(tokenId, position.amount, amount);
        }

        unchecked {
            remaining = position.amount - amount;
        }

        if (remaining == 0) {
            _burn(tokenId);
        } else {
            position.amount = remaining;
        }

        emit PositionReduced(msg.sender, tokenId, amount, remaining);
    }

    /// @dev Keep Rewards principal mirrors in sync on user transfers (not mint/burn).
    function _update(address to, uint256 tokenId, address auth)
        internal
        override
        returns (address from)
    {
        from = super._update(to, tokenId, auth);

        if (from != address(0) && to != address(0)) {
            Position memory position = _positions[tokenId];
            IRewardsPositionAccounting(position.system)
                .onPositionTransfer(from, to, position.amount);
        }

        if (to == address(0) && from != address(0)) {
            delete _positions[tokenId];
        }
    }

    function _requirePosition(uint256 tokenId) private view returns (Position memory position) {
        position = _positions[tokenId];
        if (position.system == address(0)) revert InvalidTokenId(tokenId);
    }
}
