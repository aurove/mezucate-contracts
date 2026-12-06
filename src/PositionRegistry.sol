// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

import {IPositionRegistry} from "./interfaces/IPositionRegistry.sol";

/// @title PositionRegistry
/// @notice Shared ERC721 ledger for sponsor vault deposits. Each mint is one position;
///         `amountOf` is the principal source of truth. No lock epochs.
/// @dev Deployed once by {CampaignFactory}. Only the factory registers campaigns; only
///      registered campaigns mint/reduce positions bound to `msg.sender` as vault.
contract PositionRegistry is ERC721, IPositionRegistry {
    /// @notice Factory allowed to register campaigns.
    address public immutable factory;

    /// @notice Next token id (starts at 1).
    uint256 public nextId = 1;

    /// @notice True if `account` is a campaign registered by the factory.
    mapping(address account => bool) public isCampaign;

    /// @dev Principal remaining on each position.
    mapping(uint256 tokenId => uint256) private _amountOf;

    /// @dev Vault (Campaign) that minted the position.
    mapping(uint256 tokenId => address) private _vaultOf;

    error ZeroAddress();
    error ZeroAmount();
    error OnlyFactory(address caller);
    error OnlyCampaign(address caller);
    error WrongVault(address expected, address caller);
    error InsufficientAmount(uint256 tokenId, uint256 amount, uint256 requested);
    error AlreadyRegistered(address campaign);

    event CampaignRegistered(address indexed campaign);
    event PositionMinted(
        uint256 indexed tokenId, address indexed vault, address indexed to, uint256 amount
    );
    event PositionReduced(
        uint256 indexed tokenId, address indexed vault, uint256 amount, uint256 remaining
    );

    modifier onlyFactory() {
        if (msg.sender != factory) revert OnlyFactory(msg.sender);
        _;
    }

    modifier onlyCampaign() {
        if (!isCampaign[msg.sender]) revert OnlyCampaign(msg.sender);
        _;
    }

    constructor(address factory_) ERC721("Mezucate Position", "mPOS") {
        if (factory_ == address(0)) revert ZeroAddress();
        factory = factory_;
    }

    /// @inheritdoc IPositionRegistry
    function amountOf(uint256 tokenId) external view returns (uint256) {
        _requireOwned(tokenId);
        return _amountOf[tokenId];
    }

    /// @inheritdoc IPositionRegistry
    function vaultOf(uint256 tokenId) external view returns (address) {
        _requireOwned(tokenId);
        return _vaultOf[tokenId];
    }

    /// @inheritdoc IPositionRegistry
    function registerCampaign(address campaign) external onlyFactory {
        if (campaign == address(0)) revert ZeroAddress();
        if (isCampaign[campaign]) revert AlreadyRegistered(campaign);
        isCampaign[campaign] = true;
        emit CampaignRegistered(campaign);
    }

    /// @inheritdoc IPositionRegistry
    function mint(address to, uint256 amount) external onlyCampaign returns (uint256 tokenId) {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();

        tokenId = nextId;
        unchecked {
            nextId = tokenId + 1;
        }

        _amountOf[tokenId] = amount;
        _vaultOf[tokenId] = msg.sender;
        _safeMint(to, tokenId);

        emit PositionMinted(tokenId, msg.sender, to, amount);
    }

    /// @inheritdoc IPositionRegistry
    function reduceAmount(uint256 tokenId, uint256 amount) external onlyCampaign {
        if (amount == 0) revert ZeroAmount();
        _requireOwned(tokenId);

        address vault = _vaultOf[tokenId];
        if (vault != msg.sender) revert WrongVault(vault, msg.sender);

        uint256 current = _amountOf[tokenId];
        if (amount > current) revert InsufficientAmount(tokenId, current, amount);

        uint256 remaining;
        unchecked {
            remaining = current - amount;
        }

        if (remaining == 0) {
            delete _amountOf[tokenId];
            delete _vaultOf[tokenId];
            _burn(tokenId);
        } else {
            _amountOf[tokenId] = remaining;
        }

        emit PositionReduced(tokenId, vault, amount, remaining);
    }
}
