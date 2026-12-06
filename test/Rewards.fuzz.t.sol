// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {Rewards} from "../src/Rewards.sol";
import {RewardsFactory} from "../src/RewardsFactory.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

/// @notice Property fuzzes for creator-allocation Rewards / factory create params.
contract RewardsFuzzTest is Test {
    uint256 internal constant MAX_RECIPIENTS = 3;
    /// @dev Keep fuzz amounts well below uint128.max while still exercising wide ranges.
    uint256 internal constant MAX_AMOUNT = 1_000_000 ether;

    MockId20 internal token;
    MockId20Gauge internal gauge;
    RewardsFactory internal factory;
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
        // Test contract is creator for the seeded system.
        rewards = Rewards(factory.create(token, gauge, MAX_RECIPIENTS));
        assertEq(rewards.creator(), address(this));

        token.mint(alice, type(uint128).max);
        token.mint(bob, type(uint128).max);

        vm.prank(alice);
        token.approve(address(rewards), type(uint256).max);
        vm.prank(bob);
        token.approve(address(rewards), type(uint256).max);
    }

    function _assertSolvent() internal view {
        uint256 balance = token.balanceOf(address(rewards));
        assertGe(balance, rewards.totalPrincipal() + rewards.allocatedYield());
        uint256 accrued = balance > rewards.totalPrincipal()
            ? balance - rewards.totalPrincipal()
            : 0;
        assertEq(rewards.accruedYield(), accrued);
        assertEq(
            rewards.unallocatedYield(),
            accrued > rewards.allocatedYield() ? accrued - rewards.allocatedYield() : 0
        );
    }

    function _boundAmount(uint256 amount) internal pure returns (uint256) {
        return bound(amount, 1, MAX_AMOUNT);
    }

    function _fullBps() internal pure returns (uint256[] memory weights) {
        weights = new uint256[](1);
        weights[0] = 10_000;
    }

    /// @dev Positive bps for indices `1..n-1` summing to at most `BPS - 1` so index 0
    ///      (remainder) stays non-zero when `amount >= BPS`. Index 0's weight is unused.
    function _buildPositiveBps(uint256 ballotLen, uint256 amount, uint256 splitSeed)
        internal
        view
        returns (uint256[] memory weightsBps)
    {
        uint256 bps = rewards.BPS();
        weightsBps = new uint256[](ballotLen);
        if (ballotLen == 1) {
            return weightsBps;
        }

        // Leave ≥1 bps for the index-0 remainder path.
        uint256 remaining = bps - 1;
        for (uint256 i = 1; i < ballotLen; ++i) {
            if (i + 1 == ballotLen) {
                weightsBps[i] = remaining;
            } else {
                uint256 maxSlice = remaining - (ballotLen - i - 1);
                uint256 slice =
                    bound(uint256(keccak256(abi.encode(splitSeed, "bps", i))), 1, maxSlice);
                weightsBps[i] = slice;
                remaining -= slice;
            }
        }

        uint256 distributed;
        for (uint256 i = ballotLen - 1; i != 0; --i) {
            uint256 share = (amount * weightsBps[i]) / bps;
            distributed += share;
            vm.assume(share > 0);
        }
        vm.assume(amount > distributed);
    }

    function testFuzz_DepositCreditsPrincipal(uint256 amount) public {
        amount = _boundAmount(amount);
        uint256 aliceBefore = token.balanceOf(alice);
        uint256 vaultBefore = token.balanceOf(address(rewards));
        uint256 principalBefore = rewards.totalPrincipal();
        uint256 alicePrincipalBefore = rewards.principalOf(alice);

        vm.prank(alice);
        rewards.deposit(amount);

        assertEq(rewards.principalOf(alice), alicePrincipalBefore + amount);
        assertEq(rewards.totalPrincipal(), principalBefore + amount);
        assertEq(token.balanceOf(alice), aliceBefore - amount);
        assertEq(token.balanceOf(address(rewards)), vaultBefore + amount);
        _assertSolvent();
    }

    function testFuzz_CannotOverWithdraw(uint256 amount, uint256 excess) public {
        amount = _boundAmount(amount);
        excess = bound(excess, 1, MAX_AMOUNT);

        vm.prank(alice);
        rewards.deposit(amount);

        uint256 requested = amount + excess;
        vm.expectRevert(
            abi.encodeWithSelector(
                Rewards.InsufficientPrincipal.selector, alice, amount, requested
            )
        );
        vm.prank(alice);
        rewards.withdraw(requested);
    }

    function testFuzz_PartialAndFullWithdrawAnytime(uint256 depositAmount, uint256 yieldAmount)
        public
    {
        depositAmount = _boundAmount(depositAmount);
        yieldAmount = bound(yieldAmount, 0, MAX_AMOUNT);

        vm.prank(alice);
        rewards.deposit(depositAmount);
        if (yieldAmount > 0) {
            token.mint(address(rewards), yieldAmount);
        }

        uint256 first = bound(depositAmount / 2 + (depositAmount % 2), 1, depositAmount);
        uint256 aliceBefore = token.balanceOf(alice);

        vm.prank(alice);
        rewards.withdraw(first);

        assertEq(token.balanceOf(alice), aliceBefore + first);
        assertEq(rewards.principalOf(alice), depositAmount - first);
        assertEq(rewards.totalPrincipal(), depositAmount - first);
        assertEq(rewards.accruedYield(), yieldAmount);
        _assertSolvent();

        if (first < depositAmount) {
            uint256 rest = depositAmount - first;

            vm.prank(alice);
            rewards.withdraw(rest);
            assertEq(rewards.principalOf(alice), 0);
            assertEq(rewards.totalPrincipal(), 0);
            assertEq(rewards.accruedYield(), yieldAmount);
            _assertSolvent();
        }
    }

    function testFuzz_SystemsAreIsolated(uint256 amountA, uint256 amountB, uint256 yieldB) public {
        amountA = _boundAmount(amountA);
        amountB = _boundAmount(amountB);
        yieldB = bound(yieldB, 1, MAX_AMOUNT);

        Rewards other = Rewards(factory.create(token, gauge, MAX_RECIPIENTS));
        assertEq(other.creator(), address(this));

        vm.prank(alice);
        token.approve(address(other), type(uint256).max);
        vm.prank(bob);
        token.approve(address(other), type(uint256).max);

        vm.prank(alice);
        rewards.deposit(amountA);
        vm.prank(bob);
        other.deposit(amountB);
        token.mint(address(other), yieldB);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;
        other.allocateRewards(recipients_, _fullBps());

        assertEq(rewards.principalOf(alice), amountA);
        assertEq(rewards.principalOf(bob), 0);
        assertEq(rewards.totalPrincipal(), amountA);
        assertEq(rewards.unallocatedYield(), 0);
        assertEq(rewards.allocatedYield(), 0);

        assertEq(other.principalOf(bob), amountB);
        assertEq(other.principalOf(alice), 0);
        assertEq(other.totalPrincipal(), amountB);
        assertEq(other.shareOf(other.currentEpoch(), schoolA), yieldB);
        assertEq(other.allocatedYield(), yieldB);

        vm.prank(alice);
        rewards.withdraw(amountA);
        assertEq(rewards.totalPrincipal(), 0);
        assertEq(other.totalPrincipal(), amountB);
        assertEq(other.principalOf(bob), amountB);
        assertEq(other.allocatedYield(), yieldB);
        _assertSolvent();
    }

    function testFuzz_OnlyCreatorCanAllocate(uint256 yieldAmount) public {
        yieldAmount = bound(yieldAmount, 1, MAX_AMOUNT);
        token.mint(address(rewards), yieldAmount);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;

        vm.expectRevert(abi.encodeWithSelector(Rewards.OnlyCreator.selector, alice));
        vm.prank(alice);
        rewards.allocateRewards(recipients_, _fullBps());

        // Creator (this) succeeds.
        rewards.allocateRewards(recipients_, _fullBps());
        assertEq(rewards.shareOf(rewards.currentEpoch(), schoolA), yieldAmount);
        assertEq(rewards.unallocatedYield(), 0);
        _assertSolvent();
    }

    function testFuzz_AllocateRewardsBpsSplitAndFirstRemainder(
        uint256 yieldAmount,
        uint8 ballotLenRaw,
        uint256 splitSeed
    ) public {
        uint256 ballotLen = bound(ballotLenRaw, 1, MAX_RECIPIENTS);
        // Enough yield that every positive-bps slot can receive ≥1 wei after floor.
        yieldAmount = bound(yieldAmount, rewards.BPS(), MAX_AMOUNT);
        token.mint(address(rewards), yieldAmount);

        address[] memory recipients_ = new address[](ballotLen);
        for (uint256 i; i < ballotLen; ++i) {
            recipients_[i] = address(uint160(10_000 + i));
        }
        uint256[] memory weightsBps = _buildPositiveBps(ballotLen, yieldAmount, splitSeed);

        uint256 epoch = rewards.currentEpoch();
        rewards.allocateRewards(recipients_, weightsBps);

        assertEq(rewards.unallocatedYield(), 0);
        assertEq(rewards.allocatedYield(), yieldAmount);
        assertEq(rewards.epochYield(epoch), yieldAmount);

        uint256 bps = rewards.BPS();
        uint256 distributed;
        for (uint256 i = ballotLen - 1; i != 0; --i) {
            uint256 expected = (yieldAmount * weightsBps[i]) / bps;
            assertEq(rewards.shareOf(epoch, recipients_[i]), expected);
            distributed += expected;
        }
        assertEq(rewards.shareOf(epoch, recipients_[0]), yieldAmount - distributed);
        _assertSolvent();
    }

    function testFuzz_DuplicateRecipientsAccumulate(uint256 yieldAmount, uint256 splitSeed)
        public
    {
        yieldAmount = bound(yieldAmount, rewards.BPS(), MAX_AMOUNT);
        token.mint(address(rewards), yieldAmount);

        // Two-slot ballot both pointing at schoolA.
        address[] memory recipients_ = new address[](2);
        recipients_[0] = schoolA;
        recipients_[1] = schoolA;
        uint256[] memory weightsBps = _buildPositiveBps(2, yieldAmount, splitSeed);

        uint256 epoch = rewards.currentEpoch();
        rewards.allocateRewards(recipients_, weightsBps);

        assertEq(rewards.shareOf(epoch, schoolA), yieldAmount);
        assertEq(rewards.epochYield(epoch), yieldAmount);
        assertEq(rewards.allocatedYield(), yieldAmount);
        _assertSolvent();
    }

    function testFuzz_MultiEpochClaim(
        uint256 yield0,
        uint256 yield1,
        uint256 depositAmount
    ) public {
        yield0 = bound(yield0, 1, MAX_AMOUNT / 2);
        yield1 = bound(yield1, 1, MAX_AMOUNT / 2);
        depositAmount = _boundAmount(depositAmount);

        vm.prank(alice);
        rewards.deposit(depositAmount);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;

        token.mint(address(rewards), yield0);
        uint256 epoch0 = rewards.currentEpoch();
        rewards.allocateRewards(recipients_, _fullBps());

        vm.warp((epoch0 + 1) * 1 weeks);
        token.mint(address(rewards), yield1);
        uint256 epoch1 = rewards.currentEpoch();
        rewards.allocateRewards(recipients_, _fullBps());

        assertEq(rewards.shareOf(epoch0, schoolA), yield0);
        assertEq(rewards.shareOf(epoch1, schoolA), yield1);
        assertEq(rewards.allocatedYield(), yield0 + yield1);

        uint256[] memory epochs = new uint256[](2);
        epochs[0] = epoch0;
        epochs[1] = epoch1;

        uint256 beforeBal = token.balanceOf(schoolA);
        vm.prank(schoolA);
        uint256 paid = rewards.claim(epochs);

        assertEq(paid, yield0 + yield1);
        assertEq(token.balanceOf(schoolA), beforeBal + paid);
        assertEq(rewards.shareOf(epoch0, schoolA), 0);
        assertEq(rewards.shareOf(epoch1, schoolA), 0);
        assertEq(rewards.allocatedYield(), 0);
        assertEq(rewards.totalPrincipal(), depositAmount);
        _assertSolvent();
    }

    function testFuzz_SecondAllocationSameEpochAccumulates(uint256 firstYield, uint256 secondYield)
        public
    {
        firstYield = bound(firstYield, 1, MAX_AMOUNT / 2);
        secondYield = bound(secondYield, 1, MAX_AMOUNT / 2);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolB;

        token.mint(address(rewards), firstYield);
        uint256 epoch = rewards.currentEpoch();
        rewards.allocateRewards(recipients_, _fullBps());

        token.mint(address(rewards), secondYield);
        rewards.allocateRewards(recipients_, _fullBps());

        assertEq(rewards.shareOf(epoch, schoolB), firstYield + secondYield);
        assertEq(rewards.epochYield(epoch), firstYield + secondYield);
        assertEq(rewards.unallocatedYield(), 0);
        _assertSolvent();
    }

    function testFuzz_ClaimNothingToClaim(uint256 yieldAmount) public {
        yieldAmount = bound(yieldAmount, 1, MAX_AMOUNT);
        token.mint(address(rewards), yieldAmount);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;
        uint256 epoch = rewards.currentEpoch();
        rewards.allocateRewards(recipients_, _fullBps());

        uint256[] memory empty = new uint256[](0);
        vm.expectRevert(Rewards.NothingToClaim.selector);
        vm.prank(schoolA);
        rewards.claim(empty);

        uint256[] memory epochs = new uint256[](1);
        epochs[0] = epoch + 99;
        vm.expectRevert(Rewards.NothingToClaim.selector);
        vm.prank(schoolB);
        rewards.claim(epochs);
    }

    function testFuzz_FactoryCreateParams(uint256 maxRecipients) public {
        if (maxRecipients == 0 || maxRecipients > rewards.MAX_RECIPIENTS_CAP()) {
            vm.expectRevert(
                abi.encodeWithSelector(
                    Rewards.InvalidMaxRecipients.selector, maxRecipients, rewards.MAX_RECIPIENTS_CAP()
                )
            );
            factory.create(token, gauge, maxRecipients);
            return;
        }

        Rewards created = Rewards(factory.create(token, gauge, maxRecipients));
        assertEq(created.maxRecipients(), maxRecipients);
        assertEq(created.creator(), address(this));
        assertTrue(factory.isSystem(address(created)));
        assertEq(
            factory.systemAt(address(token), factory.systemsCount(address(token)) - 1),
            address(created)
        );
    }

    function testFuzz_PredictDeterministicAddress(bytes32 salt) public {
        address predicted = factory.predictAddress(salt);
        address deployed = factory.createDeterministic(token, gauge, MAX_RECIPIENTS, salt);
        assertEq(deployed, predicted);
        assertTrue(factory.isSystem(deployed));
        assertEq(Rewards(deployed).creator(), address(this));
    }

    function testFuzz_SolvencyAfterAllocateAndClaim(
        uint256 depositAmount,
        uint256 yieldAmount,
        uint8 ballotLenRaw,
        uint256 splitSeed
    ) public {
        depositAmount = _boundAmount(depositAmount);
        uint256 ballotLen = bound(ballotLenRaw, 1, MAX_RECIPIENTS);
        yieldAmount = bound(yieldAmount, rewards.BPS(), MAX_AMOUNT);

        vm.prank(alice);
        rewards.deposit(depositAmount);
        token.mint(address(rewards), yieldAmount);

        address[] memory recipients_ = new address[](ballotLen);
        for (uint256 i; i < ballotLen; ++i) {
            recipients_[i] = i == 0 ? schoolA : (i == 1 ? schoolB : schoolC);
        }
        uint256[] memory weightsBps = _buildPositiveBps(ballotLen, yieldAmount, splitSeed);

        uint256 epoch = rewards.currentEpoch();
        rewards.allocateRewards(recipients_, weightsBps);
        _assertSolvent();

        // Claim as first unique recipient.
        uint256 share = rewards.shareOf(epoch, schoolA);
        if (share > 0) {
            uint256[] memory epochs = new uint256[](1);
            epochs[0] = epoch;
            vm.prank(schoolA);
            rewards.claim(epochs);
        }

        vm.prank(alice);
        rewards.withdraw(depositAmount);
        _assertSolvent();
    }
}
