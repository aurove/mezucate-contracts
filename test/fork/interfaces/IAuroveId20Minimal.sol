// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Minimal live AuroveId20 surface used by fork E2E tests.
interface IAuroveId20Minimal is IERC20 {
    function id() external view returns (uint256);

    function asset() external view returns (address);

    function claimRewards() external returns (uint256 claimed);

    function unwrap(uint256 amount, address to) external;
}
