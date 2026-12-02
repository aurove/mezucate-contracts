// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IId20Gauge} from "../../src/interfaces/IId20Gauge.sol";

/// @dev Simplified gauge: activation + claimable balances paid in the Id20 token.
contract MockId20Gauge is IId20Gauge {
    using SafeERC20 for IERC20;

    IERC20 public immutable token;

    mapping(address account => bool activated) public activatedOf;
    mapping(address account => uint256 claimable) public claimableOf;

    error AlreadyActive(address account);
    error NotActivated(address account);
    error NoRewards();

    constructor(IERC20 token_) {
        token = token_;
    }

    function id20() external view override returns (address) {
        return address(token);
    }

    function accountState(address account)
        external
        view
        override
        returns (AccountState memory state)
    {
        state.isActivated = activatedOf[account];
        state.claimableReward = claimableOf[account];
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
