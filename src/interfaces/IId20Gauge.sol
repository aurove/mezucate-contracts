// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Minimal Id20Gauge surface used by {Id20Interactions}.
interface IId20Gauge {
    struct AccountState {
        bool isActivated;
        uint256 settledUnits;
        uint256 rewardWeight;
        uint256 debtWeight;
        uint256 unsettledCredit;
        uint256 lentWeight;
        uint256 claimableReward;
    }

    function id20() external view returns (address);

    function accountState(address account) external view returns (AccountState memory state);

    function activate() external;

    function claim(address receiver) external returns (uint256 claimed);
}
