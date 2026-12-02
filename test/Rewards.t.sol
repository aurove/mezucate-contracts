// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {PositionRegistry} from "../src/PositionRegistry.sol";
import {Rewards} from "../src/Rewards.sol";
import {RewardsFactory} from "../src/RewardsFactory.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

contract RewardsTest is Test {
    uint256 internal constant LOCK_EPOCHS = 4;

    MockId20 internal token;
    MockId20Gauge internal gauge;
    RewardsFactory internal factory;
    PositionRegistry internal registry;
    Rewards internal rewards;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        vm.warp(1 weeks * 100);

        token = new MockId20();
        gauge = new MockId20Gauge(token);
        token.setRewardSink(address(gauge));

        factory = new RewardsFactory();
        registry = factory.registry();
        rewards = Rewards(factory.create(token, gauge, LOCK_EPOCHS));

        assertEq(address(rewards.registry()), address(registry));
        assertTrue(registry.isSystem(address(rewards)));
        assertTrue(factory.isSystem(address(rewards)));
        assertTrue(gauge.activatedOf(address(rewards)));
        assertEq(rewards.lockEpochs(), LOCK_EPOCHS);

        token.mint(alice, 1_000 ether);
        token.mint(bob, 1_000 ether);

        vm.prank(alice);
        token.approve(address(rewards), type(uint256).max);
        vm.prank(bob);
        token.approve(address(rewards), type(uint256).max);
    }

    function _unlock(uint256 tokenId) internal {
        (,, uint64 unlockEpoch) = registry.positions(tokenId);
        vm.warp(uint256(unlockEpoch) * registry.EPOCH_DURATION());
        assertTrue(registry.isUnlocked(tokenId));
    }

    function test_CreateRevertsOnInvalidLockEpochs() public {
        vm.expectRevert(
            abi.encodeWithSelector(Rewards.InvalidLockEpochs.selector, 0, rewards.MAX_LOCK_EPOCHS())
        );
        factory.create(token, gauge, 0);

        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.InvalidLockEpochs.selector, 27, rewards.MAX_LOCK_EPOCHS()
            )
        );
        factory.create(token, gauge, 27);
    }

    function test_CentralRegistryMintsAcrossSystems() public {
        Rewards other = Rewards(factory.create(token, gauge, 2));
        assertTrue(registry.isSystem(address(other)));

        vm.startPrank(alice);
        token.approve(address(other), type(uint256).max);
        uint256 a = rewards.deposit(100 ether);
        uint256 b = other.deposit(25 ether);
        vm.stopPrank();

        assertEq(registry.ownerOf(a), alice);
        assertEq(registry.ownerOf(b), alice);

        (address systemA, uint128 amountA, uint64 unlockA) = registry.positions(a);
        (address systemB, uint128 amountB, uint64 unlockB) = registry.positions(b);

        assertEq(systemA, address(rewards));
        assertEq(systemB, address(other));
        assertEq(amountA, 100 ether);
        assertEq(amountB, 25 ether);
        assertEq(unlockA, uint64(rewards.currentEpoch() + LOCK_EPOCHS));
        assertEq(unlockB, uint64(other.currentEpoch() + 2));

        // Global token ids are unique on one registry.
        assertTrue(a != b);
    }

    function test_DepositLocksForConfiguredEpochs() public {
        uint256 epoch = rewards.currentEpoch();

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        (,, uint64 unlockEpoch) = registry.positions(tokenId);
        assertEq(unlockEpoch, epoch + LOCK_EPOCHS);
        assertFalse(registry.isUnlocked(tokenId));

        vm.warp((epoch + LOCK_EPOCHS - 1) * 1 weeks);
        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.PositionLocked.selector,
                tokenId,
                epoch + LOCK_EPOCHS,
                epoch + LOCK_EPOCHS - 1
            )
        );
        vm.prank(alice);
        rewards.withdraw(tokenId, 1 ether);

        _unlock(tokenId);
        vm.prank(alice);
        rewards.withdraw(tokenId, 100 ether);
    }

    function test_RegistryTransferMovesPrincipalWhileLocked() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(75 ether);
        (,, uint64 unlockEpoch) = registry.positions(tokenId);

        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);

        assertEq(registry.ownerOf(tokenId), bob);
        (, uint128 amount,) = registry.positions(tokenId);
        assertEq(amount, 75 ether);
        // Aggregate principal on the system is unchanged by NFT transfer.
        assertEq(rewards.totalPrincipal(), 75 ether);

        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.PositionLocked.selector, tokenId, unlockEpoch, rewards.currentEpoch()
            )
        );
        vm.prank(bob);
        rewards.withdraw(tokenId, 1 ether);

        _unlock(tokenId);
        vm.prank(bob);
        rewards.withdraw(tokenId, 75 ether);
        assertEq(token.balanceOf(bob), 1_000 ether + 75 ether);
        assertEq(rewards.totalPrincipal(), 0);
    }

    function test_WithdrawAfterUnlockReturnsPrincipalOnly() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        token.mint(address(rewards), 25 ether);
        _unlock(tokenId);

        vm.prank(alice);
        rewards.withdraw(tokenId, 60 ether);

        assertEq(token.balanceOf(alice), 1_000 ether - 100 ether + 60 ether);
        (, uint128 remaining,) = registry.positions(tokenId);
        assertEq(remaining, 40 ether);
        assertEq(rewards.accruedYield(), 25 ether);
    }

    function test_CannotWithdrawOtherSystemsPosition() public {
        Rewards other = Rewards(factory.create(token, gauge, 1));

        vm.startPrank(alice);
        token.approve(address(other), type(uint256).max);
        uint256 tokenId = other.deposit(10 ether);
        vm.stopPrank();

        _unlock(tokenId);

        vm.expectRevert(
            abi.encodeWithSelector(Rewards.WrongSystem.selector, address(rewards), address(other))
        );
        vm.prank(alice);
        rewards.withdraw(tokenId, 10 ether);
    }

    function test_CreateDeterministicPredictsAddress() public {
        bytes32 salt = keccak256("mezucate-system-1");
        address predicted = factory.predictAddress(salt);
        address deployed = factory.createDeterministic(token, gauge, LOCK_EPOCHS, salt);
        assertEq(deployed, predicted);
        assertTrue(registry.isSystem(deployed));
    }

    function test_ImplementationCannotBeInitialized() public {
        address impl = factory.implementation();
        vm.expectRevert(Rewards.NotClone.selector);
        Rewards(impl).initialize(token, gauge, registry, LOCK_EPOCHS);
    }

    function test_ClaimGaugeRewardsPullsYieldIntoVault() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        token.mint(address(this), 30 ether);
        token.approve(address(gauge), 30 ether);
        gauge.fundClaimable(address(rewards), 30 ether);

        // Anyone can trigger the pull; gauge.claim still runs as the Rewards contract.
        uint256 claimed = rewards.claimGaugeRewards();
        assertEq(claimed, 30 ether);
        assertEq(rewards.accruedYield(), 30 ether);

        _unlock(tokenId);
        vm.prank(alice);
        rewards.withdraw(tokenId, 100 ether);
        assertEq(rewards.accruedYield(), 30 ether);
    }
}

