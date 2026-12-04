// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {PositionRegistry} from "../src/PositionRegistry.sol";
import {Rewards} from "../src/Rewards.sol";
import {RewardsFactory} from "../src/RewardsFactory.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

/// @notice Property fuzzes for Mezucate Rewards / PositionRegistry / factory create params.
contract RewardsFuzzTest is Test {
    uint256 internal constant LOCK_EPOCHS = 4;
    uint256 internal constant MAX_RECIPIENTS = 3;
    /// @dev Keep fuzz amounts well below uint128.max while still exercising wide ranges.
    uint256 internal constant MAX_AMOUNT = 1_000_000 ether;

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

        token.mint(alice, type(uint128).max);
        token.mint(bob, type(uint128).max);

        vm.prank(alice);
        token.approve(address(rewards), type(uint256).max);
        vm.prank(bob);
        token.approve(address(rewards), type(uint256).max);
    }

    function _unlock(uint256 tokenId) internal {
        (,, uint64 unlockEpoch) = registry.positions(tokenId);
        vm.warp(uint256(unlockEpoch) * registry.EPOCH_DURATION());
    }

    function _assertSolvent() internal view {
        uint256 balance = token.balanceOf(address(rewards));
        assertGe(balance, rewards.totalPrincipal() + rewards.allocatedYield());
        assertEq(rewards.accruedYield(), balance - rewards.totalPrincipal());
        assertEq(
            rewards.unallocatedYield(),
            rewards.accruedYield() > rewards.allocatedYield()
                ? rewards.accruedYield() - rewards.allocatedYield()
                : 0
        );
    }

    function _boundAmount(uint256 amount) internal pure returns (uint256) {
        return bound(amount, 1, MAX_AMOUNT);
    }

    function testFuzz_DepositMintsLockedPosition(uint256 amount) public {
        amount = _boundAmount(amount);
        uint256 epoch = rewards.currentEpoch();
        uint256 aliceBefore = token.balanceOf(alice);
        uint256 vaultBefore = token.balanceOf(address(rewards));
        uint256 principalBefore = rewards.totalPrincipal();

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(amount);

        assertEq(registry.ownerOf(tokenId), alice);
        (address system, uint128 stored, uint64 unlockEpoch) = registry.positions(tokenId);
        assertEq(system, address(rewards));
        assertEq(stored, amount);
        assertEq(unlockEpoch, epoch + LOCK_EPOCHS);
        assertFalse(registry.isUnlocked(tokenId));
        assertEq(rewards.totalPrincipal(), principalBefore + amount);
        assertEq(token.balanceOf(alice), aliceBefore - amount);
        assertEq(token.balanceOf(address(rewards)), vaultBefore + amount);
        _assertSolvent();
    }

    function testFuzz_WithdrawWhileLockedReverts(uint256 amount, uint256 withdrawAmount) public {
        amount = _boundAmount(amount);
        withdrawAmount = bound(withdrawAmount, 1, amount);

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(amount);
        (,, uint64 unlockEpoch) = registry.positions(tokenId);

        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.PositionLocked.selector, tokenId, unlockEpoch, rewards.currentEpoch()
            )
        );
        vm.prank(alice);
        rewards.withdraw(tokenId, withdrawAmount);
    }

    function testFuzz_PartialAndFullWithdrawPreserveYield(uint256 depositAmount, uint256 yieldAmount)
        public
    {
        depositAmount = _boundAmount(depositAmount);
        yieldAmount = bound(yieldAmount, 0, MAX_AMOUNT);

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(depositAmount);
        if (yieldAmount > 0) {
            token.mint(address(rewards), yieldAmount);
        }
        _unlock(tokenId);

        uint256 first = bound(depositAmount / 2 + (depositAmount % 2), 1, depositAmount);
        uint256 aliceBefore = token.balanceOf(alice);

        vm.prank(alice);
        rewards.withdraw(tokenId, first);

        assertEq(token.balanceOf(alice), aliceBefore + first);
        assertEq(rewards.totalPrincipal(), depositAmount - first);
        assertEq(rewards.accruedYield(), yieldAmount);
        _assertSolvent();

        if (first < depositAmount) {
            uint256 rest = depositAmount - first;
            (, uint128 remaining,) = registry.positions(tokenId);
            assertEq(remaining, rest);

            vm.prank(alice);
            rewards.withdraw(tokenId, rest);
            assertEq(rewards.totalPrincipal(), 0);
            assertEq(rewards.accruedYield(), yieldAmount);
            _assertSolvent();
        }
    }

    function testFuzz_TransferPreservesAmountAndUnlock(uint256 amount) public {
        amount = _boundAmount(amount);

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(amount);
        (address systemBefore, uint128 amountBefore, uint64 unlockBefore) =
            registry.positions(tokenId);

        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);

        assertEq(registry.ownerOf(tokenId), bob);
        (address systemAfter, uint128 amountAfter, uint64 unlockAfter) =
            registry.positions(tokenId);
        assertEq(systemAfter, systemBefore);
        assertEq(amountAfter, amountBefore);
        assertEq(unlockAfter, unlockBefore);
        assertEq(rewards.totalPrincipal(), amount);

        _unlock(tokenId);
        uint256 bobBefore = token.balanceOf(bob);
        vm.prank(bob);
        rewards.withdraw(tokenId, amount);
        assertEq(token.balanceOf(bob), bobBefore + amount);
        assertEq(rewards.totalPrincipal(), 0);
    }

    function testFuzz_VoteRecordsExactWeightAndRaisesThreshold(
        uint256 amount,
        uint8 ballotLenRaw,
        uint256 splitSeed
    ) public {
        uint256 ballotLen = bound(ballotLenRaw, 1, MAX_RECIPIENTS);
        // Need at least 1 wei per ballot slot so every weight stays positive.
        amount = bound(amount, ballotLen, MAX_AMOUNT);

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(amount);

        address[] memory recipients_ = new address[](ballotLen);
        uint256[] memory weights = new uint256[](ballotLen);

        // Build a positive split that sums exactly to `amount`.
        uint256 remaining = amount;
        for (uint256 i; i < ballotLen; ++i) {
            recipients_[i] = address(uint160(10_000 + i));
            if (i + 1 == ballotLen) {
                weights[i] = remaining;
            } else {
                uint256 maxSlice = remaining - (ballotLen - i - 1);
                uint256 slice =
                    bound(uint256(keccak256(abi.encode(splitSeed, "w", i))), 1, maxSlice);
                weights[i] = slice;
                remaining -= slice;
            }
        }

        uint256 epoch = rewards.currentEpoch();
        vm.prank(alice);
        rewards.vote(tokenId, recipients_, weights);

        assertTrue(rewards.hasVoted(epoch, tokenId));
        assertEq(rewards.totalVotes(epoch), amount);
        assertEq(rewards.epochCandidateCount(epoch), ballotLen);
        assertEq(rewards.eligibilityThreshold(epoch), (amount + MAX_RECIPIENTS - 1) / MAX_RECIPIENTS);

        uint256 weightSum;
        for (uint256 i; i < ballotLen; ++i) {
            assertEq(rewards.epochCandidateAt(epoch, i), recipients_[i]);
            assertEq(rewards.votesFor(epoch, recipients_[i]), weights[i]);
            weightSum += weights[i];
            bool eligible = weights[i] * MAX_RECIPIENTS >= amount;
            assertEq(rewards.isEligible(epoch, recipients_[i]), eligible);
        }
        assertEq(weightSum, amount);

        vm.expectRevert(abi.encodeWithSelector(Rewards.AlreadyVoted.selector, epoch, tokenId));
        vm.prank(alice);
        rewards.vote(tokenId, recipients_, weights);
    }

    function testFuzz_SingleRecipientClaimTakesFullPot(uint256 depositAmount, uint256 yieldAmount)
        public
    {
        depositAmount = _boundAmount(depositAmount);
        yieldAmount = bound(yieldAmount, 1, MAX_AMOUNT);

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(depositAmount);

        address[] memory ballot = new address[](1);
        ballot[0] = schoolA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = depositAmount;

        uint256 epoch = rewards.currentEpoch();
        vm.prank(alice);
        rewards.vote(tokenId, ballot, weights);

        token.mint(address(rewards), yieldAmount);
        vm.warp((epoch + 1) * 1 weeks);

        // Force checkpoint into epochYield.
        vm.prank(bob);
        rewards.deposit(1);

        assertEq(rewards.epochYield(epoch), yieldAmount);
        assertEq(rewards.claimable(epoch, schoolA), yieldAmount);
        assertEq(rewards.claimable(epoch, schoolB), 0);

        uint256 beforeBal = token.balanceOf(schoolA);
        uint256 paid = rewards.claim(epoch, schoolA);
        assertEq(paid, yieldAmount);
        assertEq(token.balanceOf(schoolA), beforeBal + yieldAmount);
        assertEq(rewards.allocatedYield(), 0);
        assertTrue(rewards.hasClaimed(epoch, schoolA));
        assertEq(rewards.claimable(epoch, schoolA), 0);
        _assertSolvent();
    }

    function testFuzz_TwoEligibleClaimsAreProRataAndDustReleased(
        uint256 aliceAmount,
        uint256 bobAmount,
        uint256 yieldAmount
    ) public {
        aliceAmount = bound(aliceAmount, 1, MAX_AMOUNT / 2);
        bobAmount = bound(bobAmount, 1, MAX_AMOUNT / 2);
        yieldAmount = bound(yieldAmount, 1, MAX_AMOUNT);

        // With maxRecipients=3, both singleton ballots clear the bar iff each is
        // within 2× of the other: w * 3 >= total  ⇔  w * 2 >= other.
        vm.assume(aliceAmount * (MAX_RECIPIENTS - 1) >= bobAmount);
        vm.assume(bobAmount * (MAX_RECIPIENTS - 1) >= aliceAmount);

        vm.prank(alice);
        uint256 aliceId = rewards.deposit(aliceAmount);
        vm.prank(bob);
        uint256 bobId = rewards.deposit(bobAmount);

        address[] memory aBallot = new address[](1);
        aBallot[0] = schoolA;
        uint256[] memory aWeights = new uint256[](1);
        aWeights[0] = aliceAmount;

        address[] memory bBallot = new address[](1);
        bBallot[0] = schoolB;
        uint256[] memory bWeights = new uint256[](1);
        bWeights[0] = bobAmount;

        uint256 epoch = rewards.currentEpoch();
        vm.prank(alice);
        rewards.vote(aliceId, aBallot, aWeights);
        vm.prank(bob);
        rewards.vote(bobId, bBallot, bWeights);

        uint256 total = aliceAmount + bobAmount;
        assertTrue(rewards.isEligible(epoch, schoolA));
        assertTrue(rewards.isEligible(epoch, schoolB));
        assertEq(rewards.eligibilityThreshold(epoch), (total + MAX_RECIPIENTS - 1) / MAX_RECIPIENTS);

        token.mint(address(rewards), yieldAmount);
        vm.warp((epoch + 1) * 1 weeks);
        vm.prank(alice);
        rewards.deposit(1);

        uint256 expectedA = (yieldAmount * aliceAmount) / total;
        uint256 expectedB = (yieldAmount * bobAmount) / total;
        // If either share rounds to zero, claim reverts — skip that degenerate pot.
        vm.assume(expectedA > 0 && expectedB > 0);

        assertEq(rewards.claimable(epoch, schoolA), expectedA);
        assertEq(rewards.claimable(epoch, schoolB), expectedB);

        uint256 paidA = rewards.claim(epoch, schoolA);
        uint256 paidB = rewards.claim(epoch, schoolB);
        assertEq(paidA, expectedA);
        assertEq(paidB, expectedB);
        assertLe(paidA + paidB, yieldAmount);
        assertEq(token.balanceOf(schoolA), paidA);
        assertEq(token.balanceOf(schoolB), paidB);

        // After both eligibles claim, integer dust is released from allocatedYield.
        assertEq(rewards.allocatedYield(), 0);
        assertEq(rewards.epochPaid(epoch), paidA + paidB);
        assertEq(rewards.accruedYield(), yieldAmount - paidA - paidB);
        _assertSolvent();
    }

    function testFuzz_BelowMidpointRecipientCannotClaim(
        uint256 winnerAmount,
        uint256 loserAmount,
        uint256 yieldAmount
    ) public {
        // Tight system: maxRecipients=2 → threshold = ceil(total/2). Winner needs > half.
        winnerAmount = bound(winnerAmount, 2, MAX_AMOUNT / 2);
        loserAmount = bound(loserAmount, 1, winnerAmount - 1);
        yieldAmount = bound(yieldAmount, 1, MAX_AMOUNT);

        Rewards tight = Rewards(factory.create(token, gauge, LOCK_EPOCHS, 2));
        vm.startPrank(alice);
        token.approve(address(tight), type(uint256).max);
        uint256 winId = tight.deposit(winnerAmount);
        vm.stopPrank();
        vm.startPrank(bob);
        token.approve(address(tight), type(uint256).max);
        uint256 loseId = tight.deposit(loserAmount);
        vm.stopPrank();

        address[] memory winBallot = new address[](1);
        winBallot[0] = schoolA;
        uint256[] memory winWeights = new uint256[](1);
        winWeights[0] = winnerAmount;

        address[] memory loseBallot = new address[](1);
        loseBallot[0] = schoolB;
        uint256[] memory loseWeights = new uint256[](1);
        loseWeights[0] = loserAmount;

        uint256 epoch = tight.currentEpoch();
        vm.prank(alice);
        tight.vote(winId, winBallot, winWeights);
        vm.prank(bob);
        tight.vote(loseId, loseBallot, loseWeights);

        uint256 total = winnerAmount + loserAmount;
        uint256 threshold = (total + 1) / 2;
        assertTrue(tight.isEligible(epoch, schoolA));
        assertFalse(tight.isEligible(epoch, schoolB));
        assertEq(tight.eligibilityThreshold(epoch), threshold);

        token.mint(address(tight), yieldAmount);
        vm.warp((epoch + 1) * 1 weeks);
        vm.prank(alice);
        tight.deposit(1);

        assertEq(tight.claimable(epoch, schoolA), yieldAmount);
        assertEq(tight.claimable(epoch, schoolB), 0);

        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.NotEligible.selector, epoch, schoolB, loserAmount, threshold
            )
        );
        tight.claim(epoch, schoolB);

        uint256 paid = tight.claim(epoch, schoolA);
        assertEq(paid, yieldAmount);
        assertEq(token.balanceOf(schoolA), yieldAmount);
    }

    function testFuzz_YieldRollsForwardWithoutVotes(uint256 depositAmount, uint256 yieldAmount)
        public
    {
        depositAmount = _boundAmount(depositAmount);
        yieldAmount = bound(yieldAmount, 1, MAX_AMOUNT);

        vm.prank(alice);
        uint256 tokenId = rewards.deposit(depositAmount);
        token.mint(address(rewards), yieldAmount);

        uint256 epoch = rewards.currentEpoch();
        vm.warp((epoch + 2) * 1 weeks);
        vm.prank(bob);
        rewards.deposit(1);

        assertEq(rewards.epochYield(epoch), 0);
        assertEq(rewards.epochYield(epoch + 1), 0);
        assertEq(rewards.unallocatedYield(), yieldAmount);

        address[] memory ballot = new address[](1);
        ballot[0] = schoolA;
        uint256[] memory weights = new uint256[](1);
        weights[0] = depositAmount;
        uint256 voteEpoch = rewards.currentEpoch();
        vm.prank(alice);
        rewards.vote(tokenId, ballot, weights);

        vm.warp((voteEpoch + 1) * 1 weeks);
        uint256 paid = rewards.claim(voteEpoch, schoolA);
        assertEq(paid, yieldAmount);
        assertEq(token.balanceOf(schoolA), yieldAmount);
        assertEq(rewards.accruedYield(), 0);
        _assertSolvent();
    }

    function testFuzz_FactoryCreateParams(uint256 lockEpochs, uint256 maxRecipients) public {
        if (lockEpochs == 0 || lockEpochs > rewards.MAX_LOCK_EPOCHS()) {
            vm.expectRevert(
                abi.encodeWithSelector(
                    Rewards.InvalidLockEpochs.selector, lockEpochs, rewards.MAX_LOCK_EPOCHS()
                )
            );
            factory.create(token, gauge, lockEpochs, 1);
            return;
        }
        if (maxRecipients == 0 || maxRecipients > rewards.MAX_RECIPIENTS_CAP()) {
            vm.expectRevert(
                abi.encodeWithSelector(
                    Rewards.InvalidMaxRecipients.selector, maxRecipients, rewards.MAX_RECIPIENTS_CAP()
                )
            );
            factory.create(token, gauge, lockEpochs, maxRecipients);
            return;
        }

        Rewards created = Rewards(factory.create(token, gauge, lockEpochs, maxRecipients));
        assertEq(created.lockEpochs(), lockEpochs);
        assertEq(created.maxRecipients(), maxRecipients);
        assertTrue(factory.isSystem(address(created)));
        assertTrue(registry.isSystem(address(created)));
        assertEq(factory.systemAt(address(token), factory.systemsCount(address(token)) - 1), address(created));
    }

    function testFuzz_PredictDeterministicAddress(bytes32 salt) public {
        address predicted = factory.predictAddress(salt);
        address deployed =
            factory.createDeterministic(token, gauge, LOCK_EPOCHS, MAX_RECIPIENTS, salt);
        assertEq(deployed, predicted);
        assertTrue(factory.isSystem(deployed));
    }
}
