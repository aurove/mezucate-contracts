// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IId20Gauge} from "./IId20Gauge.sol";

/// @dev Mezo testnet Id20 gauges still expose legacy `accountMetadata` (earned) instead of
///      `accountState` (claimableReward). Used only as a view fallback in {_gaugeClaimable}.
interface ILegacyId20Gauge {
    struct AccountMetadata {
        bool isActive;
        uint256 weight;
        uint256 debt;
        uint256 credit;
        uint256 lent;
        uint256 accruedReward;
        uint256 earned;
    }

    function accountMetadata(address account)
        external
        view
        returns (AccountMetadata memory metadata);
}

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
    ///      Prefer `accountState.claimableReward` (mainnet / current ABI); fall back to legacy
    ///      `accountMetadata.earned` when `accountState` is missing or reverts (Mezo testnet).
    ///      Soft-returns 0 if both views fail so claim gating stays tolerant instead of reverting
    ///      the whole call on a transient gauge view failure.
    function _gaugeClaimable() internal view returns (uint256) {
        try gauge.accountState(address(this)) returns (IId20Gauge.AccountState memory state) {
            return state.claimableReward;
        } catch {
            try ILegacyId20Gauge(address(gauge)).accountMetadata(address(this)) returns (
                ILegacyId20Gauge.AccountMetadata memory meta
            ) {
                return meta.earned;
            } catch {
                return 0;
            }
        }
    }

    /// @dev Pull accrued gauge rewards into this contract; reverts if none claimable.
    function _claimGaugeRewards() internal returns (uint256 claimed) {
        if (_gaugeClaimable() == 0) revert NoGaugeRewards();
        claimed = gauge.claim(address(this));
    }
}
