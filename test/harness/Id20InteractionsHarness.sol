// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IId20Gauge} from "../../src/interfaces/IId20Gauge.sol";
import {Id20Interactions} from "../../src/interfaces/Id20Interactions.sol";

/// @dev Concrete {Id20Interactions} for unit tests.
contract Id20InteractionsHarness is Id20Interactions {
    function setGauge(IId20Gauge gauge_) external {
        _setGauge(gauge_);
    }

    function requireGaugeId20(address id20_) external view {
        _requireGaugeId20(id20_);
    }

    function activateGauge() external {
        _activateGauge();
    }

    function gaugeClaimable() external view returns (uint256) {
        return _gaugeClaimable();
    }

    function gaugeAccountState() external view returns (IId20Gauge.AccountState memory) {
        return _gaugeAccountState();
    }

    function claimGaugeRewards() external returns (uint256) {
        return _claimGaugeRewards();
    }
}
