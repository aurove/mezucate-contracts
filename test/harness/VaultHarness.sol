// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IPositionRegistry} from "../../src/interfaces/IPositionRegistry.sol";
import {Vault} from "../../src/interfaces/Vault.sol";

/// @dev Concrete {Vault} for unit tests; optional reserved floor mimics allocated yield.
contract VaultHarness is Vault {
    uint256 public reserved;

    function setAsset(IERC20 asset_) external {
        _setAsset(asset_);
    }

    function setRegistry(IPositionRegistry registry_) external {
        _setRegistry(registry_);
    }

    function setReserved(uint256 reserved_) external {
        reserved = reserved_;
    }

    function transferAsset(address to, uint256 amount) external {
        _transferAsset(to, amount);
    }

    function _solvencyFloor() internal view override returns (uint256) {
        return totalPrincipal + reserved;
    }
}
