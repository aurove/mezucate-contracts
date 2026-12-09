// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IId20Gauge} from "../../src/interfaces/IId20Gauge.sol";

/// @dev Simplified gauge: activation + claimable balances paid in the Id20 token.
///      Optionally reverts `accountState` so Id20Interactions' legacy `accountMetadata`
///      fallback can be exercised (Mezo testnet dual-ABI).
contract MockId20Gauge is IId20Gauge {
    using SafeERC20 for IERC20;

    IERC20 public immutable token;

    mapping(address account => bool activated) public activatedOf;
    mapping(address account => uint256 claimable) public claimableOf;
    /// @dev Distinct from `claimable`/`earned` so tests can prove `_gaugeClaimable` maps
    ///      `earned` → claimable (not `accruedReward`), matching Horizon / id20-gauge-compat.
    mapping(address account => uint256) public accruedRewardOf;

    /// @dev When true, `accountState` reverts so callers exercise the legacy metadata path.
    bool public revertAccountState;
    /// @dev When true, `accountMetadata` reverts (both-views-fail soft-zero path).
    bool public revertAccountMetadata;

    error AlreadyActive(address account);
    error NotActivated(address account);
    error NoRewards();
    error AccountStateUnavailable();
    error AccountMetadataUnavailable();

    constructor(IERC20 token_) {
        token = token_;
    }

    function id20() external view override returns (address) {
        return address(token);
    }

    function setRevertAccountState(bool value) external {
        revertAccountState = value;
    }

    function setRevertAccountMetadata(bool value) external {
        revertAccountMetadata = value;
    }

    function setAccruedReward(address account, uint256 amount) external {
        accruedRewardOf[account] = amount;
    }

    function accountState(address account)
        external
        view
        override
        returns (AccountState memory state)
    {
        if (revertAccountState) revert AccountStateUnavailable();
        state.isActivated = activatedOf[account];
        state.claimableReward = claimableOf[account];
    }

    /// @dev Legacy testnet shape; `_gaugeClaimable` maps `earned` → claimableReward
    ///      (not `accruedReward`).
    function accountMetadata(address account)
        external
        view
        returns (
            bool isActive,
            uint256, /* weight */
            uint256, /* debt */
            uint256, /* credit */
            uint256, /* lent */
            uint256 accrued,
            uint256 earned
        )
    {
        if (revertAccountMetadata) revert AccountMetadataUnavailable();
        return (
            activatedOf[account],
            0,
            0,
            0,
            0,
            accruedRewardOf[account],
            claimableOf[account]
        );
    }

    function activate() external override {
        address account = msg.sender;
        if (activatedOf[account]) revert AlreadyActive(account);
        activatedOf[account] = true;
    }

    function setClaimable(address account, uint256 amount) external {
        claimableOf[account] = amount;
    }

    /// @dev Credits `amount` as claimable and pulls that Id20 from the caller into this gauge.
    function fundClaimable(address account, uint256 amount) external {
        token.safeTransferFrom(msg.sender, address(this), amount);
        claimableOf[account] += amount;
    }

    function claim(address receiver) external override returns (uint256 claimed) {
        address account = msg.sender;
        if (!activatedOf[account]) revert NotActivated(account);
        claimed = claimableOf[account];
        if (claimed == 0) revert NoRewards();
        claimableOf[account] = 0;
        token.safeTransfer(receiver, claimed);
    }
}
