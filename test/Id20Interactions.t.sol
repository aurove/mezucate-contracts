// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {IId20Gauge} from "../src/interfaces/IId20Gauge.sol";
import {Id20Interactions} from "../src/interfaces/Id20Interactions.sol";
import {Id20InteractionsHarness} from "./harness/Id20InteractionsHarness.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

contract Id20InteractionsTest is Test {
    MockId20 internal token;
    MockId20Gauge internal gauge;
    Id20InteractionsHarness internal interactions;

    function setUp() public {
        token = new MockId20();
        gauge = new MockId20Gauge(token);
        token.setRewardSink(address(gauge));
        interactions = new Id20InteractionsHarness();
    }

    function test_SetGaugeRejectsZeroAndStoresGauge() public {
        vm.expectRevert(Id20Interactions.InvalidGauge.selector);
        interactions.setGauge(IId20Gauge(address(0)));

        interactions.setGauge(gauge);
        assertEq(address(interactions.gauge()), address(gauge));
    }

    function test_RequireGaugeId20MatchAndMismatch() public {
        interactions.setGauge(gauge);
        interactions.requireGaugeId20(address(token));

        MockId20 other = new MockId20();
        vm.expectRevert(
            abi.encodeWithSelector(
                Id20Interactions.GaugeMismatch.selector, address(other), address(token)
            )
        );
        interactions.requireGaugeId20(address(other));
    }

    function test_ActivateGauge() public {
        interactions.setGauge(gauge);
        assertFalse(gauge.activatedOf(address(interactions)));

        interactions.activateGauge();
        assertTrue(gauge.activatedOf(address(interactions)));
    }

    function test_ClaimGaugeRewardsPullsIntoCaller() public {
        interactions.setGauge(gauge);
        interactions.activateGauge();

        token.mint(address(this), 30 ether);
        token.approve(address(gauge), 30 ether);
        gauge.fundClaimable(address(interactions), 30 ether);

        assertEq(interactions.gaugeClaimable(), 30 ether);
        assertTrue(gauge.activatedOf(address(interactions)));

        uint256 claimed = interactions.claimGaugeRewards();
        assertEq(claimed, 30 ether);
        assertEq(token.balanceOf(address(interactions)), 30 ether);
        assertEq(interactions.gaugeClaimable(), 0);
    }

    function test_ClaimGaugeRewardsRevertsWhenEmpty() public {
        interactions.setGauge(gauge);
        interactions.activateGauge();

        vm.expectRevert(Id20Interactions.NoGaugeRewards.selector);
        interactions.claimGaugeRewards();
    }

    function test_GaugeClaimableFallsBackToAccountMetadataEarned() public {
        interactions.setGauge(gauge);
        interactions.activateGauge();

        uint256 earned = 25 ether;
        uint256 accrued = 99 ether;
        token.mint(address(this), earned);
        token.approve(address(gauge), earned);
        gauge.fundClaimable(address(interactions), earned);
        gauge.setAccruedReward(address(interactions), accrued);

        assertEq(interactions.gaugeClaimable(), earned, "accountState path");

        gauge.setRevertAccountState(true);
        assertEq(interactions.gaugeClaimable(), earned, "legacy earned, not accruedReward");
        assertTrue(accrued != earned, "distinct accrued vs earned");
    }

    function test_ClaimGaugeRewardsWorksWhenOnlyLegacyMetadataReadable() public {
        interactions.setGauge(gauge);
        interactions.activateGauge();

        uint256 amount = 11 ether;
        token.mint(address(this), amount);
        token.approve(address(gauge), amount);
        gauge.fundClaimable(address(interactions), amount);
        gauge.setRevertAccountState(true);

        uint256 claimed = interactions.claimGaugeRewards();
        assertEq(claimed, amount);
        assertEq(token.balanceOf(address(interactions)), amount);
        assertEq(interactions.gaugeClaimable(), 0);
    }

    function test_GaugeClaimableReturnsZeroWhenBothViewsFail() public {
        interactions.setGauge(gauge);
        interactions.activateGauge();

        token.mint(address(this), 5 ether);
        token.approve(address(gauge), 5 ether);
        gauge.fundClaimable(address(interactions), 5 ether);
        gauge.setRevertAccountState(true);
        gauge.setRevertAccountMetadata(true);

        assertEq(interactions.gaugeClaimable(), 0);

        vm.expectRevert(Id20Interactions.NoGaugeRewards.selector);
        interactions.claimGaugeRewards();
        assertEq(token.balanceOf(address(interactions)), 0, "soft-zero must not claim");
    }
}
