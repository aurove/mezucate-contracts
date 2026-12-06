// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";

import {IId20Gauge} from "../../src/interfaces/IId20Gauge.sol";
import {IAuroveId20Minimal} from "./interfaces/IAuroveId20Minimal.sol";
import {IId20GaugeFork} from "./interfaces/IId20GaugeFork.sol";
import {ILedgerMinimal} from "./interfaces/ILedgerMinimal.sol";
import {MintableERC20} from "./mocks/MintableERC20.sol";

/// @notice Mezo mainnet fork harness for mezucate ↔ Aurove Earn / Id20 / gauge E2E tests.
/// @dev Uses live core + id20 bytecode via addresses only (no packages/core or packages/id20 imports).
///      Opt-in: set `FORK_TESTS=1`. Override RPC / block with `FORK_RPC_URL` / `MEZO_MAINNET_RPC_URL` / `FORK_BLOCK`.
abstract contract MainnetForkFixture is Test {
    uint256 internal constant MEZO_MAINNET_CHAIN_ID = 31_612;

    /// @dev Tip observed during planning (~13.72M). Refresh when rebasing the suite.
    uint256 internal constant MEZO_MAINNET_FORK_BLOCK = 13_718_536;

    string internal constant DEFAULT_MEZO_MAINNET_RPC = "https://rpc-internal.mezo.org";

    // Mezo native asset addresses (etched with MintableERC20 under forge).
    address internal constant BTC = 0x7b7C000000000000000000000000000000000000;
    address internal constant MEZO = 0x7B7c000000000000000000000000000000000001;

    // packages/core/deployments/mainnet
    address internal constant LEDGER = 0x0AF3601f0E15b8E33fEc660fBE515DDb6C54dD3c;
    address internal constant CORE_VAULT = 0x708E1B58bCDb05eF3a2CE9FbF9D1987F547238c9;
    address internal constant AV_BTCM_MANAGER = 0x3b3223C036D939Ece4aDc2a5Dd489423E4EF49FF;
    address internal constant AV_BTCM_SINK = 0x249Cf321be802e2c7FFC3050F374060Fb2b5C5E0;
    address internal constant AV_MEZOM_MANAGER = 0x8210669B03313AAD9290D779f5cC4770992e1dd4;
    address internal constant AV_MEZOM_SINK = 0xe379e4805EEEACe864FB6b35b43589B60d7b2577;

    // packages/id20/deployments/mainnet
    address internal constant AV_BTCM_ID20 = 0xf333171788dE7005695b2E8FB9cAE97Ba9c4dD7a;
    address internal constant AV_MEZOM_ID20 = 0xb894b11A78B762c82Cb095148F5BC11DC93C3560;
    address internal constant AV_BTCM_GAUGE = 0xA01D63da69A946747a0065bDaEa8c5f6ac4E6fdf;
    address internal constant AV_MEZOM_GAUGE = 0xB50A13B20bBCC48D28fb728961B79334b8527aBD;

    uint256 internal constant AV_BTCM_TRANCHE_ID = 65_540; // (1 << 16) | 4
    uint256 internal constant AV_MEZOM_TRANCHE_ID = 131_280; // (2 << 16) | 208

    uint8 internal constant BTC_VARIANT = 1;
    uint8 internal constant MEZO_VARIANT = 2;

    ILedgerMinimal internal ledger;

    function setUpMainnetFork() internal {
        if (vm.envOr("FORK_TESTS", uint256(0)) == 0) {
            vm.skip(true, "set FORK_TESTS=1 to run Mezo mainnet fork E2E");
        }

        string memory rpcUrl = vm.envOr("FORK_RPC_URL", string(""));
        if (bytes(rpcUrl).length == 0) {
            rpcUrl = vm.envOr("MEZO_MAINNET_RPC_URL", DEFAULT_MEZO_MAINNET_RPC);
        }
        uint256 blockNumber = vm.envOr("FORK_BLOCK", MEZO_MAINNET_FORK_BLOCK);
        vm.createSelectFork(rpcUrl, blockNumber);

        assertEq(block.chainid, MEZO_MAINNET_CHAIN_ID, "not mezo mainnet");

        assertGt(LEDGER.code.length, 0, "Ledger missing");
        assertGt(CORE_VAULT.code.length, 0, "core Vault missing");
        assertGt(AV_BTCM_ID20.code.length, 0, "avBTCm Id20 missing");
        assertGt(AV_MEZOM_ID20.code.length, 0, "avMEZOm Id20 missing");
        assertGt(AV_BTCM_GAUGE.code.length, 0, "avBTCm gauge missing");
        assertGt(AV_MEZOM_GAUGE.code.length, 0, "avMEZOm gauge missing");
        assertGt(AV_BTCM_MANAGER.code.length, 0, "avBTCm manager missing");
        assertGt(AV_MEZOM_MANAGER.code.length, 0, "avMEZOm manager missing");
        assertGt(AV_BTCM_SINK.code.length, 0, "avBTCm sink missing");
        assertGt(AV_MEZOM_SINK.code.length, 0, "avMEZOm sink missing");

        ledger = ILedgerMinimal(LEDGER);
        assertEq(ledger.lockedVault(), CORE_VAULT, "ledger.lockedVault mismatch");

        _installBtcShim();
        _installMezoShim();
    }

    function _installBtcShim() internal {
        MintableERC20 shim = new MintableERC20("Bitcoin", "BTC", 18);
        vm.etch(BTC, address(shim).code);
    }

    function _installMezoShim() internal {
        MintableERC20 shim = new MintableERC20("Mezo", "MEZO", 18);
        vm.etch(MEZO, address(shim).code);
    }

    function _fundUnderlying(uint8 variant, address to, uint256 amount) internal {
        address asset = variant == BTC_VARIANT ? BTC : MEZO;
        MintableERC20(asset).mint(to, amount);
    }

    /// @dev Aurove Earn fungible deposit into the managed tranche, then wrap to Id20.
    function _earnDepositAndWrap(uint8 variant, address user, uint256 amount)
        internal
        returns (IAuroveId20Minimal id20, IId20GaugeFork gauge, uint256 trancheId)
    {
        require(variant == BTC_VARIANT || variant == MEZO_VARIANT, "bad variant");

        if (variant == BTC_VARIANT) {
            id20 = IAuroveId20Minimal(AV_BTCM_ID20);
            gauge = IId20GaugeFork(AV_BTCM_GAUGE);
            trancheId = AV_BTCM_TRANCHE_ID;
        } else {
            id20 = IAuroveId20Minimal(AV_MEZOM_ID20);
            gauge = IId20GaugeFork(AV_MEZOM_GAUGE);
            trancheId = AV_MEZOM_TRANCHE_ID;
        }

        assertEq(id20.id(), trancheId, "id20 tranche mismatch");
        assertEq(id20.asset(), LEDGER, "id20 asset mismatch");
        assertEq(gauge.id20(), address(id20), "gauge.id20 mismatch");

        _fundUnderlying(variant, user, amount);

        address asset = variant == BTC_VARIANT ? BTC : MEZO;
        vm.startPrank(user);
        IERC20(asset).approve(LEDGER, amount);
        (uint256 mintedTranche, uint256 sharesOut) = ledger.depositErc20(variant, 0, amount, user);
        assertEq(mintedTranche, trancheId, "unexpected tranche");
        assertEq(sharesOut, amount, "unexpected shares");
        assertEq(ledger.balanceOf(user, trancheId), amount, "tranche bal");

        ledger.setApprovalForAll(address(id20), true);
        // Empty data: Id20 mints ERC20 1:1 to `user`.
        ledger.safeTransferFrom(user, address(id20), trancheId, amount, "");
        vm.stopPrank();

        assertEq(id20.balanceOf(user), amount, "id20 wrap bal");
        assertEq(ledger.balanceOf(user, trancheId), 0, "tranche should be wrapped");
    }

    /// @dev Donate already-wrapped Id20 from `funder` into a campaign.
    /// @dev Do not `deal` Id20 (breaks wrapper/gauge accounting) and avoid Earn deposits after
    ///      `warp` (shimmed BTC/MEZO vs live Vault locks can underflow). Pre-wrap funder balances
    ///      before warps, then transfer.
    function _donateSurplus(address campaign, IERC20 id20, address funder, uint256 amount)
        internal
    {
        require(IERC20(address(id20)).balanceOf(funder) >= amount, "funder lacks Id20; pre-wrap");
        vm.prank(funder);
        IERC20(address(id20)).transfer(campaign, amount);
    }

    /// @dev Push already-wrapped Id20 into the gauge and notify.
    function _notifyGaugeRewards(
        IAuroveId20Minimal id20,
        IId20GaugeFork gauge,
        address funder,
        uint256 amount
    ) internal {
        require(id20.balanceOf(funder) >= amount, "funder lacks Id20; pre-wrap");
        vm.prank(funder);
        id20.transfer(address(gauge), amount);
        gauge.notifyReward();
    }
}
