// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IId20Gauge} from "./IId20Gauge.sol";

/// @title Id20Interactions
/// @notice Abstract Id20 gauge read/write surface for Campaign-style contracts.
/// @dev Vault stays responsible for Id20 ERC20 principal I/O. This layer owns gauge
///      wiring: match checks, activation, claimable reads, and reward claims.
abstract contract Id20Interactions {
    /// @notice Id20 gauge that indexes rewards for this contract.
    IId20Gauge public gauge;

    error GaugeMismatch(address expectedId20, address gaugeId20);
    error NoGaugeRewards();
    error InvalidGauge();

    /// @dev One-time gauge wiring.
    function _setGauge(IId20Gauge gauge_) internal {
        if (address(gauge_) == address(0)) revert InvalidGauge();
        gauge = gauge_;
    }

    /// @dev Revert unless `gauge.id20()` equals `id20_`.
    function _requireGaugeId20(address id20_) internal view {
        address gaugeToken = gauge.id20();
        if (gaugeToken != id20_) revert GaugeMismatch(id20_, gaugeToken);
    }

    /// @dev Permanent gauge activation so this contract accrues Id20 rewards.
    function _activateGauge() internal {
        gauge.activate();
    }

    /// @dev Claimable Id20 gauge rewards for this contract.
    function _gaugeClaimable() internal view returns (uint256) {
        return gauge.accountState(address(this)).claimableReward;
    }

    /// @dev Full gauge account state for this contract.
    function _gaugeAccountState() internal view returns (IId20Gauge.AccountState memory) {
        return gauge.accountState(address(this));
    }

    /// @dev Pull accrued gauge rewards into this contract; reverts if none claimable.
    function _claimGaugeRewards() internal returns (uint256 claimed) {
        if (_gaugeClaimable() == 0) revert NoGaugeRewards();
        claimed = gauge.claim(address(this));
    }
}
