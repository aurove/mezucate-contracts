// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Minimal Aurove Id20 harvest surface used by {Rewards.checkpoint}.
interface IAuroveId20 {
    function rewardSink() external view returns (address);

    function claimRewards() external returns (uint256 claimed);
}
