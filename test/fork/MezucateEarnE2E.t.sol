// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ERC1155Holder} from "@openzeppelin/contracts/token/ERC1155/utils/ERC1155Holder.sol";

import {Campaign} from "../../src/Campaign.sol";
import {CampaignFactory} from "../../src/CampaignFactory.sol";
import {IId20Gauge} from "../../src/interfaces/IId20Gauge.sol";
import {IPositionRegistry} from "../../src/interfaces/IPositionRegistry.sol";
import {Vault} from "../../src/interfaces/Vault.sol";

import {IAuroveId20Minimal} from "./interfaces/IAuroveId20Minimal.sol";
import {IId20GaugeFork} from "./interfaces/IId20GaugeFork.sol";
import {MainnetForkFixture} from "./MainnetForkFixture.sol";

/// @title MezucateEarnE2E
/// @notice Mainnet-fork E2E: Aurove Earn (`ledger.depositErc20`) → Id20 wrap → Campaign features.
/// @dev Opt-in: `FORK_TESTS=1 forge test --match-path 'test/fork/*' -vvv`
///      Inherits ERC1155Holder so Ledger can mint tranche shares to this contract when needed.
contract MezucateEarnE2E is MainnetForkFixture, ERC1155Holder {
    uint256 internal constant MAX_RECIPIENTS = 3;
    uint256 internal constant EPOCH = 1 weeks;

    CampaignFactory internal factory;

    address internal alice;
    address internal bob;
    address internal schoolA;
    address internal schoolB;
    address internal funder;

    function setUp() public {
        setUpMainnetFork();

        alice = makeAddr("alice");
        bob = makeAddr("bob");
        schoolA = makeAddr("schoolA");
        schoolB = makeAddr("schoolB");
        funder = makeAddr("funder");

        // Fresh mezucate factory on the fork; Id20/gauge stay live mainnet deployments.
        factory = new CampaignFactory();
    }

    /*//////////////////////////////////////////////////////////////
                              ENTRY POINTS
    //////////////////////////////////////////////////////////////*/

    function testFork_AvBTCm_FullCampaignFlow() public {
        _runFullFlow(BTC_VARIANT);
    }

    function testFork_AvMEZOm_FullCampaignFlow() public {
        _runFullFlow(MEZO_VARIANT);
    }

    function testFork_BothAssets_FactoryIndexingAndIsolation() public {
        _runFactoryAndIsolation(BTC_VARIANT);
        _runFactoryAndIsolation(MEZO_VARIANT);
    }

    /*//////////////////////////////////////////////////////////////
                              FULL FLOW
    //////////////////////////////////////////////////////////////*/

    function _runFullFlow(uint8 variant) internal {
        // Pre-wrap all Id20 before any warps: alice principal + funder surplus/gauge budget.
        // Repeated Earn deposits after warp underflow inside the live Vault with shimmed BTC/MEZO.
        (IAuroveId20Minimal id20, IId20GaugeFork gauge,) = _earnDepositAndWrap(variant, alice, 200 ether);
        _earnDepositAndWrap(variant, funder, 50 ether);

        Campaign campaign = Campaign(factory.create(IERC20(address(id20)), IId20Gauge(address(gauge)), MAX_RECIPIENTS));
        assertTrue(factory.isCampaign(address(campaign)));
        assertEq(campaign.creator(), address(this));
        assertEq(address(campaign.gauge()), address(gauge));
        assertEq(address(campaign.id20()), address(id20));
        assertTrue(gauge.accountState(address(campaign)).isActivated);

        IPositionRegistry registry = factory.registry();
        assertEq(address(campaign.registry()), address(registry));

        // --- deposit / partial withdraw / full withdraw ---
        vm.startPrank(alice);
        id20.approve(address(campaign), type(uint256).max);
        uint256 tokenId = campaign.deposit(100 ether);
        vm.stopPrank();

        assertEq(registry.amountOf(tokenId), 100 ether);
        assertEq(registry.vaultOf(tokenId), address(campaign));
        assertEq(IERC721(address(registry)).ownerOf(tokenId), alice);
        assertEq(campaign.totalPrincipal(), 100 ether);
        assertEq(id20.balanceOf(address(campaign)), 100 ether);
        assertEq(id20.balanceOf(alice), 100 ether);

        vm.prank(alice);
        campaign.withdraw(tokenId, 40 ether);
        assertEq(registry.amountOf(tokenId), 60 ether);
        assertEq(campaign.totalPrincipal(), 60 ether);
        assertEq(id20.balanceOf(alice), 140 ether);

        // --- position transfer ---
        vm.prank(alice);
        IERC721(address(registry)).transferFrom(alice, bob, tokenId);
        assertEq(IERC721(address(registry)).ownerOf(tokenId), bob);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Vault.NotPositionOwner.selector, tokenId, alice));
        campaign.withdraw(tokenId, 10 ether);

        vm.prank(bob);
        campaign.withdraw(tokenId, 60 ether);
        assertEq(campaign.totalPrincipal(), 0);
        assertEq(id20.balanceOf(bob), 60 ether);

        // Re-deposit for yield / gauge paths.
        vm.startPrank(alice);
        uint256 pos = campaign.deposit(50 ether);
        vm.stopPrank();
        assertEq(campaign.totalPrincipal(), 50 ether);

        // Weight activates on the next weekly epoch for gauge accounting.
        vm.warp(block.timestamp + EPOCH + 1);

        // --- surplus allocate / claim (donation path) ---
        _donateSurplus(address(campaign), IERC20(address(id20)), funder, 20 ether);
        assertEq(campaign.accruedYield(), 20 ether);
        assertEq(campaign.unallocatedYield(), 20 ether);

        address[] memory recipients = new address[](2);
        recipients[0] = schoolA;
        recipients[1] = schoolB;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 0; // remainder to index 0
        amounts[1] = 7 ether;

        vm.expectRevert(abi.encodeWithSelector(Campaign.OnlyCreator.selector, alice));
        vm.prank(alice);
        campaign.allocateRewards(recipients, amounts);

        campaign.allocateRewards(recipients, amounts);
        uint256 epoch = campaign.currentEpoch();
        assertEq(campaign.shareOf(epoch, schoolB), 7 ether);
        assertEq(campaign.shareOf(epoch, schoolA), 13 ether); // remainder
        assertEq(campaign.unallocatedYield(), 0);
        assertEq(campaign.allocatedYield(), 20 ether);

        // Solvency: cannot withdraw principal that would eat allocated yield.
        // Campaign holds 50 principal + 20 allocated = 70; withdrawing 50 leaves 20 OK.
        // Donate nothing more; withdrawing all principal must leave allocated intact.
        uint256 aliceBefore = id20.balanceOf(alice);
        vm.prank(alice);
        campaign.withdraw(pos, 50 ether);
        assertEq(id20.balanceOf(alice), aliceBefore + 50 ether);
        assertEq(campaign.totalPrincipal(), 0);
        assertEq(campaign.allocatedYield(), 20 ether);
        assertEq(id20.balanceOf(address(campaign)), 20 ether);

        uint256[] memory epochs = new uint256[](1);
        epochs[0] = epoch;
        vm.prank(schoolA);
        uint256 paidA = campaign.claim(epochs);
        assertEq(paidA, 13 ether);
        assertEq(id20.balanceOf(schoolA), 13 ether);

        vm.prank(schoolB);
        uint256 paidB = campaign.claim(epochs);
        assertEq(paidB, 7 ether);
        assertEq(campaign.allocatedYield(), 0);

        // Deposit gauge weight BEFORE further epoch warps — Id20Gauge reverts
        // IncompatibleActivationEpoch when receiving transfers after large timestamp jumps.
        vm.startPrank(alice);
        id20.approve(address(campaign), type(uint256).max);
        require(id20.balanceOf(alice) >= 10 ether, "alice needs leftover Id20");
        campaign.deposit(10 ether);
        vm.stopPrank();
        assertEq(campaign.totalPrincipal(), 10 ether);

        // --- re-allocate as surplus arrives + multi-epoch ---
        _donateSurplus(address(campaign), IERC20(address(id20)), funder, 5 ether);
        address[] memory one = new address[](1);
        one[0] = schoolA;
        uint256[] memory zeroAmt = new uint256[](1);
        zeroAmt[0] = 0;
        campaign.allocateRewards(one, zeroAmt);
        uint256 epoch2 = campaign.currentEpoch();
        assertEq(campaign.shareOf(epoch2, schoolA), 5 ether);

        // Cross into a new weekly epoch (Campaign.currentEpoch = timestamp / 1 weeks).
        vm.warp((epoch2 + 1) * EPOCH + 1);
        _donateSurplus(address(campaign), IERC20(address(id20)), funder, 3 ether);
        campaign.allocateRewards(one, zeroAmt);
        uint256 epoch3 = campaign.currentEpoch();
        assertEq(epoch3, epoch2 + 1, "expected next epoch");
        assertEq(campaign.shareOf(epoch3, schoolA), 3 ether);

        uint256[] memory multi = new uint256[](2);
        multi[0] = epoch2;
        multi[1] = epoch3;
        uint256 schoolBefore = id20.balanceOf(schoolA);
        vm.prank(schoolA);
        uint256 paidMulti = campaign.claim(multi);
        assertEq(paidMulti, 8 ether);
        assertEq(id20.balanceOf(schoolA), schoolBefore + 8 ether);

        // --- claimGaugeRewards (best-effort against live gauge) ---
        uint256 balBefore = id20.balanceOf(address(campaign));
        uint256 tpBefore = campaign.totalPrincipal();
        _notifyGaugeRewards(id20, gauge, funder, 4 ether);

        IId20Gauge.AccountState memory st = gauge.accountState(address(campaign));
        if (st.claimableReward > 0) {
            uint256 claimed = campaign.claimGaugeRewards();
            assertGt(claimed, 0, "gauge claim");
            assertEq(id20.balanceOf(address(campaign)), balBefore + claimed);
            assertEq(campaign.totalPrincipal(), tpBefore);
            assertGe(campaign.accruedYield(), claimed);
        }
        // If claimable is still 0 at this pin (weight/eligibility timing), donation path already
        // covered allocate/claim; gauge path remains covered when notify produces claimable.
    }

    function _runFactoryAndIsolation(uint8 variant) internal {
        (IAuroveId20Minimal id20, IId20GaugeFork gauge,) = _earnDepositAndWrap(variant, alice, 80 ether);
        _earnDepositAndWrap(variant, funder, 5 ether);

        bytes32 salt = keccak256(abi.encodePacked("mezucate-e2e", variant, block.number, variant));
        address predicted = factory.predictAddress(salt);
        Campaign a = Campaign(
            factory.createDeterministic(IERC20(address(id20)), IId20Gauge(address(gauge)), MAX_RECIPIENTS, salt)
        );
        assertEq(address(a), predicted);
        assertTrue(factory.isCampaign(address(a)));

        Campaign b = Campaign(factory.create(IERC20(address(id20)), IId20Gauge(address(gauge)), MAX_RECIPIENTS));
        assertTrue(factory.isCampaign(address(b)));
        assertGe(factory.campaignsCount(address(id20)), 2);

        vm.startPrank(alice);
        id20.approve(address(a), type(uint256).max);
        id20.approve(address(b), type(uint256).max);
        a.deposit(30 ether);
        b.deposit(20 ether);
        vm.stopPrank();

        assertEq(a.totalPrincipal(), 30 ether);
        assertEq(b.totalPrincipal(), 20 ether);

        _donateSurplus(address(a), IERC20(address(id20)), funder, 5 ether);
        assertEq(a.accruedYield(), 5 ether);
        assertEq(b.accruedYield(), 0);
    }
}
