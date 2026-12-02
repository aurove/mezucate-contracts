// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {Rewards} from "../src/Rewards.sol";
import {RewardsFactory} from "../src/RewardsFactory.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

contract RewardsTest is Test {
    MockId20 internal token;
    MockId20Gauge internal gauge;
    RewardsFactory internal factory;
    Rewards internal rewards;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        // Align to a clean epoch boundary for readable unlock assertions.
        vm.warp(1 weeks * 100);

        token = new MockId20();
        gauge = new MockId20Gauge(token);
        token.setRewardSink(address(gauge));

        factory = new RewardsFactory();
        rewards = Rewards(factory.create(token, gauge));

        assertTrue(factory.isSystem(address(rewards)));
        assertTrue(gauge.activatedOf(address(rewards)));

        token.mint(alice, 1_000 ether);
        token.mint(bob, 1_000 ether);

        vm.prank(alice);
        token.approve(address(rewards), type(uint256).max);
        vm.prank(bob);
        token.approve(address(rewards), type(uint256).max);
    }

    function _unlock(uint256 tokenId) internal {
        uint256 unlockEpoch = rewards.unlockEpochOf(tokenId);
        vm.warp(unlockEpoch * rewards.EPOCH_DURATION());
        assertTrue(rewards.isUnlocked(tokenId));
    }

    function test_DepositLocksUntilNextRewardEpoch() public {
        uint256 epoch = rewards.currentEpoch();

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        assertEq(rewards.ownerOf(tokenId), alice);
        assertEq(rewards.positionAmount(tokenId), 100 ether);
        assertEq(rewards.unlockEpochOf(tokenId), epoch + 1);
        assertFalse(rewards.isUnlocked(tokenId));
        assertEq(rewards.principalOf(alice), 100 ether);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(Rewards.PositionLocked.selector, tokenId, epoch + 1, epoch)
        );
        rewards.withdraw(tokenId, 1 ether);
    }

    function test_WithdrawAfterUnlockReturnsPrincipalOnly() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        token.mint(address(rewards), 25 ether);
        _unlock(tokenId);

        vm.prank(alice);
        rewards.withdraw(tokenId, 60 ether);

        assertEq(token.balanceOf(alice), 1_000 ether - 100 ether + 60 ether);
        assertEq(rewards.positionAmount(tokenId), 40 ether);
        assertEq(rewards.principalOf(alice), 40 ether);
        assertEq(rewards.accruedYield(), 25 ether);

        vm.prank(alice);
        rewards.withdraw(tokenId, 40 ether);
        vm.expectRevert(abi.encodeWithSelector(Rewards.InvalidTokenId.selector, tokenId));
        rewards.ownerOf(tokenId);
    }

    function test_PositionTransferMovesPrincipalWhileLocked() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(75 ether);

        uint256 epoch = rewards.currentEpoch();
        assertFalse(rewards.isUnlocked(tokenId));

        vm.prank(alice);
        rewards.transferFrom(alice, bob, tokenId);

        assertEq(rewards.ownerOf(tokenId), bob);
        assertEq(rewards.principalOf(alice), 0);
        assertEq(rewards.principalOf(bob), 75 ether);
        assertEq(rewards.unlockEpochOf(tokenId), epoch + 1);

        // Still locked for bob until the unlock epoch.
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(Rewards.PositionLocked.selector, tokenId, epoch + 1, epoch)
        );
        rewards.withdraw(tokenId, 1 ether);

        _unlock(tokenId);
        vm.prank(bob);
        rewards.withdraw(tokenId, 75 ether);
        assertEq(token.balanceOf(bob), 1_000 ether + 75 ether);
        assertEq(rewards.accruedYield(), 0);
    }

    function test_FactoryDeploysSeparateSystemsWithIsolatedAccounting() public {
        Rewards other = Rewards(factory.create(token, gauge));
        assertTrue(address(other) != address(rewards));

        vm.startPrank(alice);
        token.approve(address(other), type(uint256).max);
        uint256 a = rewards.deposit(100 ether);
        uint256 b = other.deposit(25 ether);
        vm.stopPrank();

        assertEq(rewards.positionAmount(a), 100 ether);
        assertEq(other.positionAmount(b), 25 ether);
        assertEq(token.balanceOf(address(rewards)), 100 ether);
        assertEq(token.balanceOf(address(other)), 25 ether);
    }

    function test_CreateDeterministicPredictsAddress() public {
        bytes32 salt = keccak256("mezucate-system-1");
        address predicted = factory.predictAddress(salt);
        address deployed = factory.createDeterministic(token, gauge, salt);
        assertEq(deployed, predicted);
        assertTrue(factory.isSystem(deployed));
    }

    function test_ImplementationCannotBeInitialized() public {
        address impl = factory.implementation();
        vm.expectRevert(Rewards.NotClone.selector);
        Rewards(impl).initialize(token, gauge, "x", "y");
    }

    function test_CheckpointClaimsGaugeYieldToContract() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        token.mint(address(this), 30 ether);
        token.approve(address(gauge), 30 ether);
        gauge.fundClaimable(address(rewards), 30 ether);

        (uint256 harvested, uint256 claimed) = rewards.checkpoint();
        assertEq(harvested, 0);
        assertEq(claimed, 30 ether);
        assertEq(rewards.accruedYield(), 30 ether);

        _unlock(tokenId);
        vm.prank(alice);
        rewards.withdraw(tokenId, 100 ether);
        assertEq(rewards.accruedYield(), 30 ether);
        assertEq(token.balanceOf(address(rewards)), 30 ether);
    }

    function test_MultipleSponsorsIndependentPositions() public {
        vm.prank(alice);
        uint256 aliceId = rewards.deposit(80 ether);
        vm.prank(bob);
        uint256 bobId = rewards.deposit(20 ether);

        token.mint(address(rewards), 10 ether);
        _unlock(aliceId);
        // bobId minted in same epoch → same unlock
        assertTrue(rewards.isUnlocked(bobId));

        vm.prank(bob);
        rewards.withdraw(bobId, 20 ether);
        assertEq(rewards.principalOf(bob), 0);
        assertEq(rewards.principalOf(alice), 80 ether);
        assertEq(rewards.accruedYield(), 10 ether);

        vm.prank(alice);
        rewards.withdraw(aliceId, 80 ether);
        assertEq(rewards.totalPrincipal(), 0);
        assertEq(rewards.accruedYield(), 10 ether);
    }
}
