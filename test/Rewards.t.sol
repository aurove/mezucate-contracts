// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {Rewards} from "../src/Rewards.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

contract RewardsTest is Test {
    MockId20 internal token;
    MockId20Gauge internal gauge;
    Rewards internal rewards;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        token = new MockId20();
        gauge = new MockId20Gauge(token);
        token.setRewardSink(address(gauge));

        rewards = new Rewards(token, gauge);

        assertTrue(gauge.activatedOf(address(rewards)));

        token.mint(alice, 1_000 ether);
        token.mint(bob, 1_000 ether);

        vm.prank(alice);
        token.approve(address(rewards), type(uint256).max);
        vm.prank(bob);
        token.approve(address(rewards), type(uint256).max);
    }

    function test_DepositTracksPrincipalPerSponsor() public {
        vm.prank(alice);
        rewards.deposit(100 ether);
        vm.prank(bob);
        rewards.deposit(40 ether);

        assertEq(rewards.principalOf(alice), 100 ether);
        assertEq(rewards.principalOf(bob), 40 ether);
        assertEq(rewards.totalPrincipal(), 140 ether);
        assertEq(token.balanceOf(address(rewards)), 140 ether);
        assertEq(rewards.accruedYield(), 0);
    }

    function test_WithdrawReturnsPrincipalOnly() public {
        vm.prank(alice);
        rewards.deposit(100 ether);

        // Simulate harvested yield sitting in the contract.
        token.mint(address(rewards), 25 ether);
        assertEq(rewards.accruedYield(), 25 ether);

        vm.prank(alice);
        rewards.withdraw(60 ether);

        assertEq(token.balanceOf(alice), 1_000 ether - 100 ether + 60 ether);
        assertEq(rewards.principalOf(alice), 40 ether);
        assertEq(rewards.totalPrincipal(), 40 ether);
        assertEq(token.balanceOf(address(rewards)), 65 ether);
        assertEq(rewards.accruedYield(), 25 ether);
    }

    function test_WithdrawRevertsAbovePrincipal() public {
        vm.prank(alice);
        rewards.deposit(10 ether);

        token.mint(address(rewards), 50 ether);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.InsufficientPrincipal.selector, alice, 10 ether, 11 ether
            )
        );
        rewards.withdraw(11 ether);
    }

    function test_CheckpointClaimsGaugeYieldToContract() public {
        vm.prank(alice);
        rewards.deposit(100 ether);

        // Upstream harvest mints Id20 into the gauge reserve; fund claimable for Rewards.
        token.setNextHarvest(0); // harvest path unused here
        token.mint(address(this), 30 ether);
        token.approve(address(gauge), 30 ether);
        gauge.fundClaimable(address(rewards), 30 ether);

        (uint256 harvested, uint256 claimed) = rewards.checkpoint();
        assertEq(harvested, 0);
        assertEq(claimed, 30 ether);
        assertEq(rewards.accruedYield(), 30 ether);
        assertEq(rewards.totalPrincipal(), 100 ether);
        assertEq(token.balanceOf(address(rewards)), 130 ether);

        // Alice still only withdraws principal; yield remains.
        vm.prank(alice);
        rewards.withdraw(100 ether);
        assertEq(rewards.principalOf(alice), 0);
        assertEq(rewards.accruedYield(), 30 ether);
        assertEq(token.balanceOf(address(rewards)), 30 ether);
    }

    function test_CheckpointHarvestsUpstreamThenClaims() public {
        vm.prank(alice);
        rewards.deposit(50 ether);

        // Upstream harvest path reports 7 (mints into gauge); claimable path pays 20 to Rewards.
        token.setNextHarvest(7 ether);
        token.mint(address(this), 20 ether);
        token.approve(address(gauge), 20 ether);
        gauge.fundClaimable(address(rewards), 20 ether);

        (uint256 harvested, uint256 claimed) = rewards.checkpoint();
        assertEq(harvested, 7 ether);
        assertEq(claimed, 20 ether);
        assertEq(rewards.accruedYield(), 20 ether);
        assertEq(token.balanceOf(address(gauge)), 7 ether);
    }

    function test_MultipleSponsorsIndependentPrincipals() public {
        vm.prank(alice);
        rewards.deposit(80 ether);
        vm.prank(bob);
        rewards.deposit(20 ether);

        token.mint(address(rewards), 10 ether);

        vm.prank(bob);
        rewards.withdraw(20 ether);
        assertEq(rewards.principalOf(bob), 0);
        assertEq(rewards.principalOf(alice), 80 ether);
        assertEq(rewards.accruedYield(), 10 ether);

        vm.prank(alice);
        rewards.withdraw(80 ether);
        assertEq(rewards.totalPrincipal(), 0);
        assertEq(rewards.accruedYield(), 10 ether);
    }
}
