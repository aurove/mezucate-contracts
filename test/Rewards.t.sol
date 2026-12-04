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
    /// @dev Inclusive ballot bound: votes may name 1..MAX_RECIPIENTS recipients.
    uint256 internal constant MAX_RECIPIENTS = 3;

    MockId20 internal token;
    MockId20Gauge internal gauge;
    RewardsFactory internal factory;
    PositionRegistry internal registry;
    Rewards internal rewards;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal schoolA = makeAddr("schoolA");
    address internal schoolB = makeAddr("schoolB");
    address internal schoolC = makeAddr("schoolC");

    function setUp() public {
        vm.warp(1 weeks * 100);

        token = new MockId20();
        gauge = new MockId20Gauge(token);
        token.setRewardSink(address(gauge));

        factory = new RewardsFactory();
        registry = factory.registry();
        rewards = Rewards(factory.create(token, gauge, LOCK_EPOCHS, MAX_RECIPIENTS));

        assertEq(address(rewards.registry()), address(registry));
        assertTrue(registry.isSystem(address(rewards)));
        assertTrue(factory.isSystem(address(rewards)));
        assertTrue(gauge.activatedOf(address(rewards)));
        assertEq(rewards.lockEpochs(), LOCK_EPOCHS);
        assertEq(rewards.maxRecipients(), MAX_RECIPIENTS);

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
        factory.create(token, gauge, 0, MAX_RECIPIENTS);

        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.InvalidLockEpochs.selector, 27, rewards.MAX_LOCK_EPOCHS()
            )
        );
        factory.create(token, gauge, 27, MAX_RECIPIENTS);
    }

    function test_CreateRevertsOnInvalidMaxRecipients() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.InvalidMaxRecipients.selector, 0, rewards.MAX_RECIPIENTS_CAP()
            )
        );
        factory.create(token, gauge, LOCK_EPOCHS, 0);

        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.InvalidMaxRecipients.selector, 65, rewards.MAX_RECIPIENTS_CAP()
            )
        );
        factory.create(token, gauge, LOCK_EPOCHS, 65);

        // maxRecipients = 1 is valid; ballot may name exactly one recipient.
        Rewards single = Rewards(factory.create(token, gauge, LOCK_EPOCHS, 1));
        assertEq(single.maxRecipients(), 1);
    }

    function test_CentralRegistryMintsAcrossSystems() public {
        Rewards other = Rewards(factory.create(token, gauge, 2, MAX_RECIPIENTS));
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
        Rewards other = Rewards(factory.create(token, gauge, 1, MAX_RECIPIENTS));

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
        address deployed =
            factory.createDeterministic(token, gauge, LOCK_EPOCHS, MAX_RECIPIENTS, salt);
        assertEq(deployed, predicted);
        assertTrue(registry.isSystem(deployed));
    }

    function test_ImplementationCannotBeInitialized() public {
        address impl = factory.implementation();
        vm.expectRevert(Rewards.NotClone.selector);
        Rewards(impl).initialize(token, gauge, registry, LOCK_EPOCHS, MAX_RECIPIENTS);
    }

    function test_ClaimGaugeRewardsPullsYieldIntoVault() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        token.mint(address(this), 30 ether);
        token.approve(address(gauge), 30 ether);
        gauge.fundClaimable(address(rewards), 30 ether);

        uint256 claimed = rewards.claimGaugeRewards();
        assertEq(claimed, 30 ether);
        assertEq(rewards.accruedYield(), 30 ether);
        assertEq(rewards.unallocatedYield(), 30 ether);

        _unlock(tokenId);
        vm.prank(alice);
        rewards.withdraw(tokenId, 100 ether);
        assertEq(rewards.accruedYield(), 30 ether);
    }

    function test_VoteIntroducesRecipientsAndRequiresExactAmount() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);
        uint256 epoch = rewards.currentEpoch();

        address[] memory recipients_ = new address[](2);
        recipients_[0] = schoolA;
        recipients_[1] = schoolB;
        uint256[] memory weights = new uint256[](2);
        weights[0] = 60 ether;
        weights[1] = 40 ether;

        vm.prank(alice);
        rewards.vote(tokenId, recipients_, weights);

        assertTrue(rewards.hasVoted(epoch, tokenId));
        assertEq(rewards.totalVotes(epoch), 100 ether);
        assertEq(rewards.votesFor(epoch, schoolA), 60 ether);
        assertEq(rewards.votesFor(epoch, schoolB), 40 ether);

        vm.expectRevert(abi.encodeWithSelector(Rewards.AlreadyVoted.selector, epoch, tokenId));
        vm.prank(alice);
        rewards.vote(tokenId, recipients_, weights);

        // Ballot length must be in [1, maxRecipients].
        address[] memory tooMany = new address[](4);
        tooMany[0] = schoolA;
        tooMany[1] = schoolB;
        tooMany[2] = schoolC;
        tooMany[3] = makeAddr("schoolD");
        uint256[] memory tooManyWeights = new uint256[](4);
        tooManyWeights[0] = 20 ether;
        tooManyWeights[1] = 10 ether;
        tooManyWeights[2] = 10 ether;
        tooManyWeights[3] = 10 ether;

        vm.prank(bob);
        uint256 bobId = rewards.deposit(50 ether);
        vm.expectRevert(abi.encodeWithSelector(Rewards.InvalidBallot.selector, 4, MAX_RECIPIENTS));
        vm.prank(bob);
        rewards.vote(bobId, tooMany, tooManyWeights);

        // Exactly maxRecipients is allowed.
        address[] memory fullBallot = new address[](3);
        fullBallot[0] = schoolA;
        fullBallot[1] = schoolB;
        fullBallot[2] = schoolC;
        uint256[] memory fullWeights = new uint256[](3);
        fullWeights[0] = 20 ether;
        fullWeights[1] = 20 ether;
        fullWeights[2] = 10 ether;
        vm.prank(bob);
        rewards.vote(bobId, fullBallot, fullWeights);
        assertEq(rewards.votesFor(epoch, schoolC), 10 ether);

        // Weight must match position amount 1:1.
        vm.prank(bob);
        uint256 bobId2 = rewards.deposit(50 ether);
        address[] memory bobBallot = new address[](1);
        bobBallot[0] = schoolA;
        uint256[] memory badWeights = new uint256[](1);
        badWeights[0] = 40 ether;
        vm.expectRevert(abi.encodeWithSelector(Rewards.WeightMismatch.selector, 40 ether, 50 ether));
        vm.prank(bob);
        rewards.vote(bobId2, bobBallot, badWeights);
    }

    function test_WinnersClaimIndependentlyAfterEpochEnds() public {
        // totalVotes=200, maxRecipients=3 → threshold ceil(200/3)=67. Both clear it.
        vm.prank(alice);
        uint256 aliceId = rewards.deposit(120 ether);
        vm.prank(bob);
        uint256 bobId = rewards.deposit(80 ether);

        address[] memory aliceBallot = new address[](1);
        aliceBallot[0] = schoolA;
        uint256[] memory aliceWeights = new uint256[](1);
        aliceWeights[0] = 120 ether;

        address[] memory bobBallot = new address[](1);
        bobBallot[0] = schoolB;
        uint256[] memory bobWeights = new uint256[](1);
        bobWeights[0] = 80 ether;

        uint256 epoch = rewards.currentEpoch();
        vm.prank(alice);
        rewards.vote(aliceId, aliceBallot, aliceWeights);
        vm.prank(bob);
        rewards.vote(bobId, bobBallot, bobWeights);

        uint256 threshold3 = (uint256(200 ether) + 2) / 3;
        assertEq(rewards.eligibilityThreshold(epoch), threshold3);
        assertTrue(rewards.isEligible(epoch, schoolA));
        assertTrue(rewards.isEligible(epoch, schoolB));
        assertFalse(rewards.isEligible(epoch, schoolC));

        token.mint(address(this), 40 ether);
        token.approve(address(gauge), 40 ether);
        gauge.fundClaimable(address(rewards), 40 ether);
        rewards.claimGaugeRewards();
        assertEq(rewards.unallocatedYield(), 40 ether);

        vm.warp((epoch + 1) * 1 weeks);

        vm.prank(bob);
        rewards.deposit(1 wei);
        assertEq(rewards.epochYield(epoch), 40 ether);
        // eligibleSum=200 → A 24, B 16 of 40.
        assertEq(rewards.claimable(epoch, schoolA), 24 ether);
        assertEq(rewards.claimable(epoch, schoolB), 16 ether);
        assertEq(rewards.claimable(epoch, schoolC), 0);

        uint256 schoolABefore = token.balanceOf(schoolA);
        uint256 schoolBBefore = token.balanceOf(schoolB);

        rewards.claim(epoch, schoolA);
        assertEq(token.balanceOf(schoolA), schoolABefore + 24 ether);
        assertTrue(rewards.hasClaimed(epoch, schoolA));
        assertEq(rewards.allocatedYield(), 16 ether);

        vm.expectRevert(abi.encodeWithSelector(Rewards.AlreadyClaimed.selector, epoch, schoolA));
        rewards.claim(epoch, schoolA);

        rewards.claim(epoch, schoolB);
        assertEq(token.balanceOf(schoolB), schoolBBefore + 16 ether);
        assertEq(rewards.allocatedYield(), 0);
        assertEq(rewards.accruedYield(), 0);

        vm.expectRevert(abi.encodeWithSelector(Rewards.NothingToClaim.selector, epoch, schoolC));
        rewards.claim(epoch, schoolC);
    }

    function test_EqualShareThresholdExcludesBelowMidpoint() public {
        // maxRecipients=2, totalVotes=240 → threshold=120. Only schoolA (150) clears it.
        Rewards tight = Rewards(factory.create(token, gauge, LOCK_EPOCHS, 2));
        address charlie = makeAddr("charlie");
        token.mint(charlie, 1_000 ether);

        vm.startPrank(alice);
        token.approve(address(tight), type(uint256).max);
        uint256 aliceId = tight.deposit(150 ether);
        vm.stopPrank();

        vm.startPrank(bob);
        token.approve(address(tight), type(uint256).max);
        uint256 bobId = tight.deposit(50 ether);
        vm.stopPrank();

        vm.startPrank(charlie);
        token.approve(address(tight), type(uint256).max);
        uint256 charlieId = tight.deposit(40 ether);
        vm.stopPrank();

        address[] memory aBallot = new address[](1);
        aBallot[0] = schoolA;
        uint256[] memory aWeights = new uint256[](1);
        aWeights[0] = 150 ether;

        address[] memory bBallot = new address[](1);
        bBallot[0] = schoolB;
        uint256[] memory bWeights = new uint256[](1);
        bWeights[0] = 50 ether;

        address[] memory cBallot = new address[](1);
        cBallot[0] = schoolC;
        uint256[] memory cWeights = new uint256[](1);
        cWeights[0] = 40 ether;

        uint256 epoch = tight.currentEpoch();
        vm.prank(alice);
        tight.vote(aliceId, aBallot, aWeights);
        assertEq(tight.eligibilityThreshold(epoch), uint256(75 ether)); // ceil(150/2)

        vm.prank(bob);
        tight.vote(bobId, bBallot, bWeights);
        assertEq(tight.eligibilityThreshold(epoch), uint256(100 ether)); // ceil(200/2)

        vm.prank(charlie);
        tight.vote(charlieId, cBallot, cWeights);
        uint256 threshold = uint256(120 ether); // ceil(240/2)
        assertEq(tight.eligibilityThreshold(epoch), threshold);
        assertTrue(tight.isEligible(epoch, schoolA));
        assertFalse(tight.isEligible(epoch, schoolB));
        assertFalse(tight.isEligible(epoch, schoolC));

        token.mint(address(this), 90 ether);
        token.approve(address(gauge), 90 ether);
        gauge.fundClaimable(address(tight), 90 ether);
        tight.claimGaugeRewards();

        vm.warp((epoch + 1) * 1 weeks);

        // Force yield checkpoint into epochYield before reading claimable.
        vm.prank(bob);
        tight.deposit(1 wei);

        // Only A is eligible → takes the full pot.
        assertEq(tight.claimable(epoch, schoolA), 90 ether);
        assertEq(tight.claimable(epoch, schoolB), 0);

        tight.claim(epoch, schoolA);
        assertEq(token.balanceOf(schoolA), 90 ether);

        vm.expectRevert(
            abi.encodeWithSelector(Rewards.NotEligible.selector, epoch, schoolB, 50 ether, threshold)
        );
        tight.claim(epoch, schoolB);
    }

    function test_YieldRollsForwardWhenEpochHadNoVotes() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        token.mint(address(rewards), 12 ether);
        uint256 epoch = rewards.currentEpoch();

        vm.warp((epoch + 2) * 1 weeks);
        vm.prank(bob);
        rewards.deposit(1 ether);
        assertEq(rewards.unallocatedYield(), 12 ether);
        assertEq(rewards.epochYield(epoch), 0);
        assertEq(rewards.epochYield(epoch + 1), 0);

        address[] memory ballot = new address[](1);
        ballot[0] = schoolA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 100 ether;
        uint256 voteEpoch = rewards.currentEpoch();
        vm.prank(alice);
        rewards.vote(tokenId, ballot, weights);

        vm.warp((voteEpoch + 1) * 1 weeks);
        uint256 paid = rewards.claim(voteEpoch, schoolA);

        assertEq(paid, 12 ether);
        assertEq(token.balanceOf(schoolA), 12 ether);
        assertEq(rewards.accruedYield(), 0);
    }

    function test_CannotClaimCurrentOrFutureEpoch() public {
        uint256 epoch = rewards.currentEpoch();

        vm.expectRevert(abi.encodeWithSelector(Rewards.EpochNotEnded.selector, epoch, epoch));
        rewards.claim(epoch, schoolA);
    }

    function test_VoteRejectsZeroAddressAndDuplicates() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);

        address[] memory zero = new address[](1);
        zero[0] = address(0);
        uint256[] memory weights = new uint256[](1);
        weights[0] = 100 ether;

        vm.expectRevert(Rewards.ZeroAddress.selector);
        vm.prank(alice);
        rewards.vote(tokenId, zero, weights);

        address[] memory dup = new address[](2);
        dup[0] = schoolA;
        dup[1] = schoolA;
        uint256[] memory dupWeights = new uint256[](2);
        dupWeights[0] = 50 ether;
        dupWeights[1] = 50 ether;

        vm.expectRevert(abi.encodeWithSelector(Rewards.DuplicateRecipient.selector, schoolA));
        vm.prank(alice);
        rewards.vote(tokenId, dup, dupWeights);
    }

    function test_UnlockedPositionCannotVote() public {
        vm.prank(alice);
        uint256 tokenId = rewards.deposit(100 ether);
        (,, uint64 unlockEpoch) = registry.positions(tokenId);

        address[] memory ballot = new address[](1);
        ballot[0] = schoolA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = 100 ether;

        _unlock(tokenId);

        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.PositionUnlocked.selector, tokenId, unlockEpoch, rewards.currentEpoch()
            )
        );
        vm.prank(alice);
        rewards.vote(tokenId, ballot, weights);
    }
}
