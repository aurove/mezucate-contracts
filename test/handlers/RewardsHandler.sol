// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {PositionRegistry} from "../../src/PositionRegistry.sol";
import {Rewards} from "../../src/Rewards.sol";
import {RewardsFactory} from "../../src/RewardsFactory.sol";
import {MockId20} from "../mocks/MockId20.sol";
import {MockId20Gauge} from "../mocks/MockId20Gauge.sol";

/// @dev Bounded random caller across multiple Rewards clones that share one
///      PositionRegistry. Failed preconditions return early so Foundry keeps
///      exploring useful multi-system sequences.
contract RewardsHandler is Test {
    uint256 internal constant MAX_AMOUNT = 1_000 ether;
    uint256 internal constant MAX_ACTORS = 3;
    uint256 internal constant MAX_SCHOOLS = 3;
    uint256 internal constant MAX_SYSTEMS = 5;

    MockId20 public immutable token;
    MockId20Gauge public immutable gauge;
    PositionRegistry public immutable registry;
    RewardsFactory public immutable factory;

    address[MAX_ACTORS] public actors;
    address[MAX_SCHOOLS] public schools;

    Rewards[] public systems;
    uint256[] public tokenIds;

    struct VotedEpoch {
        address system;
        uint256 epoch;
    }

    VotedEpoch[] public votedEpochs;

    // Per-system ghost accounting (keyed by Rewards clone address).
    mapping(address system => uint256) public ghostDeposited;
    mapping(address system => uint256) public ghostWithdrawn;
    mapping(address system => uint256) public ghostYieldFunded;
    mapping(address system => uint256) public ghostClaimed;

    uint256 public ghostCalls;
    uint256 public ghostZeroDayCalls;
    uint256 public ghostSystemsCreated;

    constructor(
        MockId20 token_,
        MockId20Gauge gauge_,
        PositionRegistry registry_,
        RewardsFactory factory_,
        Rewards[] memory systems_,
        address[MAX_ACTORS] memory actors_,
        address[MAX_SCHOOLS] memory schools_
    ) {
        token = token_;
        gauge = gauge_;
        registry = registry_;
        factory = factory_;
        actors = actors_;
        schools = schools_;

        for (uint256 i; i < systems_.length; ++i) {
            systems.push(systems_[i]);
        }
        ghostSystemsCreated = systems_.length;
    }

    function systemsLength() external view returns (uint256) {
        return systems.length;
    }

    function tokenIdsLength() external view returns (uint256) {
        return tokenIds.length;
    }

    function votedEpochsLength() external view returns (uint256) {
        return votedEpochs.length;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % MAX_ACTORS];
    }

    function _system(uint256 seed) internal view returns (Rewards) {
        return systems[seed % systems.length];
    }

    function _activeIndex(uint256 seed) internal view returns (uint256) {
        return seed % tokenIds.length;
    }

    function _removeTokenIdAt(uint256 index) internal {
        uint256 last = tokenIds.length - 1;
        if (index != last) {
            tokenIds[index] = tokenIds[last];
        }
        tokenIds.pop();
    }

    function _positionExists(uint256 tokenId) internal view returns (bool) {
        try registry.ownerOf(tokenId) returns (address) {
            return true;
        } catch {
            return false;
        }
    }

    function _isKnownSystem(address system) internal view returns (bool) {
        uint256 n = systems.length;
        for (uint256 i; i < n; ++i) {
            if (address(systems[i]) == system) return true;
        }
        return false;
    }

    function _noteVotedEpoch(address system, uint256 epoch) internal {
        uint256 n = votedEpochs.length;
        for (uint256 i; i < n; ++i) {
            if (votedEpochs[i].system == system && votedEpochs[i].epoch == epoch) return;
        }
        votedEpochs.push(VotedEpoch({system: system, epoch: epoch}));
    }

    function _ensureActorFunded(address actor, Rewards rewards, uint256 amount) internal {
        uint256 bal = token.balanceOf(actor);
        if (bal < amount) {
            token.mint(actor, amount - bal);
        }
        if (token.allowance(actor, address(rewards)) < amount) {
            vm.prank(actor);
            token.approve(address(rewards), type(uint256).max);
        }
    }

    /// @notice Deploy another sponsor system on the shared registry (capped).
    function createSystem(uint256 lockSeed, uint256 maxRecipientsSeed) external {
        ++ghostCalls;
        if (systems.length >= MAX_SYSTEMS) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 lockEpochs = bound(lockSeed, 1, 26);
        // Keep ballots within the fixed school set used by vote().
        uint256 maxRecipients = bound(maxRecipientsSeed, 1, MAX_SCHOOLS);

        Rewards created =
            Rewards(factory.create(token, gauge, lockEpochs, maxRecipients));
        systems.push(created);
        ++ghostSystemsCreated;

        for (uint256 i; i < MAX_ACTORS; ++i) {
            vm.prank(actors[i]);
            token.approve(address(created), type(uint256).max);
        }

        assertTrue(registry.isSystem(address(created)));
        assertTrue(factory.isSystem(address(created)));
    }

    /// @notice Deposit into a randomly chosen Rewards clone.
    function deposit(uint256 systemSeed, uint256 actorSeed, uint256 amount) external {
        ++ghostCalls;
        Rewards rewards = _system(systemSeed);
        address actor = _actor(actorSeed);
        amount = bound(amount, 1, MAX_AMOUNT);

        _ensureActorFunded(actor, rewards, amount);

        vm.prank(actor);
        uint256 tokenId = rewards.deposit(amount);
        tokenIds.push(tokenId);
        ghostDeposited[address(rewards)] += amount;

        (address system,,) = registry.positions(tokenId);
        assertEq(system, address(rewards));
    }

    /// @notice Withdraw via the position's own system (never a sibling clone).
    function withdraw(uint256 actorSeed, uint256 idSeed, uint256 amountSeed) external {
        ++ghostCalls;
        if (tokenIds.length == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 index = _activeIndex(idSeed);
        uint256 tokenId = tokenIds[index];
        if (!_positionExists(tokenId)) {
            _removeTokenIdAt(index);
            ++ghostZeroDayCalls;
            return;
        }

        address owner = registry.ownerOf(tokenId);
        (address system, uint128 principal, uint64 unlockEpoch) = registry.positions(tokenId);
        if (!_isKnownSystem(system) || principal == 0) {
            _removeTokenIdAt(index);
            ++ghostZeroDayCalls;
            return;
        }

        Rewards rewards = Rewards(system);
        if (rewards.currentEpoch() < unlockEpoch) {
            ++ghostZeroDayCalls;
            return;
        }

        address actor = _actor(actorSeed);
        if (actor != owner) {
            actor = owner;
        }

        uint256 amount = bound(amountSeed, 1, principal);
        uint256 beforeBal = token.balanceOf(actor);

        vm.prank(actor);
        rewards.withdraw(tokenId, amount);

        ghostWithdrawn[system] += amount;
        assertEq(token.balanceOf(actor), beforeBal + amount);

        if (amount == principal) {
            _removeTokenIdAt(index);
        }
    }

    /// @notice Transfer a live position between actors (registry-level, cross-system safe).
    function transfer(uint256 idSeed, uint256 toSeed) external {
        ++ghostCalls;
        if (tokenIds.length == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 index = _activeIndex(idSeed);
        uint256 tokenId = tokenIds[index];
        if (!_positionExists(tokenId)) {
            _removeTokenIdAt(index);
            ++ghostZeroDayCalls;
            return;
        }

        address owner = registry.ownerOf(tokenId);
        address to = _actor(toSeed);
        if (to == owner) {
            ++ghostZeroDayCalls;
            return;
        }

        (address system, uint128 amountBefore, uint64 unlockBefore) = registry.positions(tokenId);

        vm.prank(owner);
        registry.transferFrom(owner, to, tokenId);

        assertEq(registry.ownerOf(tokenId), to);
        (address systemAfter, uint128 amountAfter, uint64 unlockAfter) = registry.positions(tokenId);
        assertEq(systemAfter, system);
        assertEq(amountAfter, amountBefore);
        assertEq(unlockAfter, unlockBefore);
        assertEq(
            Rewards(system).totalPrincipal(),
            ghostDeposited[system] - ghostWithdrawn[system]
        );
    }

    /// @notice Vote on the position's own system with a 1..maxRecipients ballot.
    function vote(uint256 idSeed, uint256 ballotSeed, uint256 splitSeed) external {
        ++ghostCalls;
        if (tokenIds.length == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 index = _activeIndex(idSeed);
        uint256 tokenId = tokenIds[index];
        if (!_positionExists(tokenId)) {
            _removeTokenIdAt(index);
            ++ghostZeroDayCalls;
            return;
        }

        address owner = registry.ownerOf(tokenId);
        (address system, uint128 amount, uint64 unlockEpoch) = registry.positions(tokenId);
        if (!_isKnownSystem(system) || amount == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        Rewards rewards = Rewards(system);
        uint256 epoch = rewards.currentEpoch();
        if (epoch >= unlockEpoch || rewards.hasVoted(epoch, tokenId)) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 maxRecipients = rewards.maxRecipients();
        uint256 ballotCap = maxRecipients < MAX_SCHOOLS ? maxRecipients : MAX_SCHOOLS;
        uint256 ballotLen = bound(ballotSeed, 1, ballotCap);
        if (amount < ballotLen) {
            ++ghostZeroDayCalls;
            return;
        }

        address[] memory recipients_ = new address[](ballotLen);
        uint256[] memory weights = new uint256[](ballotLen);
        uint256 remaining = amount;
        for (uint256 i; i < ballotLen; ++i) {
            recipients_[i] = schools[i];
            if (i + 1 == ballotLen) {
                weights[i] = remaining;
            } else {
                uint256 maxSlice = remaining - (ballotLen - i - 1);
                uint256 slice = bound(uint256(keccak256(abi.encode(splitSeed, i))), 1, maxSlice);
                weights[i] = slice;
                remaining -= slice;
            }
        }

        uint256 totalBefore = rewards.totalVotes(epoch);
        vm.prank(owner);
        rewards.vote(tokenId, recipients_, weights);
        _noteVotedEpoch(system, epoch);

        assertTrue(rewards.hasVoted(epoch, tokenId));
        assertEq(rewards.totalVotes(epoch), totalBefore + amount);
    }

    /// @notice Advance time using the max lock among live systems (covers longest locks).
    function warpEpochs(uint256 epochsSeed) external {
        ++ghostCalls;
        uint256 maxLock = 1;
        uint256 n = systems.length;
        for (uint256 i; i < n; ++i) {
            uint256 lock = systems[i].lockEpochs();
            if (lock > maxLock) maxLock = lock;
        }

        uint256 epochs = bound(epochsSeed, 0, maxLock + 2);
        if (epochs == 0) {
            ++ghostZeroDayCalls;
            return;
        }
        vm.warp(block.timestamp + epochs * uint256(1 weeks));
    }

    /// @notice Mint surplus Id20 into a chosen vault.
    function fundYield(uint256 systemSeed, uint256 amountSeed) external {
        ++ghostCalls;
        Rewards rewards = _system(systemSeed);
        uint256 amount = bound(amountSeed, 1, MAX_AMOUNT);
        token.mint(address(rewards), amount);
        ghostYieldFunded[address(rewards)] += amount;
    }

    /// @notice Fund the gauge for a chosen system and pull rewards into that vault.
    function claimGaugeRewards(uint256 systemSeed, uint256 amountSeed) external {
        ++ghostCalls;
        Rewards rewards = _system(systemSeed);
        uint256 amount = bound(amountSeed, 1, MAX_AMOUNT);

        token.mint(address(this), amount);
        token.approve(address(gauge), amount);
        gauge.fundClaimable(address(rewards), amount);

        uint256 claimed = rewards.claimGaugeRewards();
        assertEq(claimed, amount);
        ghostYieldFunded[address(rewards)] += amount;
    }

    /// @notice Claim on a (system, epoch) that previously received votes.
    function claim(uint256 epochSeed, uint256 schoolSeed) external {
        ++ghostCalls;
        if (votedEpochs.length == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        VotedEpoch memory ve = votedEpochs[epochSeed % votedEpochs.length];
        Rewards rewards = Rewards(ve.system);
        uint256 epoch = ve.epoch;

        if (epoch >= rewards.currentEpoch()) {
            ++ghostZeroDayCalls;
            return;
        }

        address recipient = schools[schoolSeed % MAX_SCHOOLS];
        if (rewards.hasClaimed(epoch, recipient) || !rewards.isEligible(epoch, recipient)) {
            ++ghostZeroDayCalls;
            return;
        }

        // Force checkpoint on *this* system if pot not yet locked.
        if (rewards.epochYield(epoch) == 0 && rewards.unallocatedYield() > 0) {
            address actor = actors[0];
            _ensureActorFunded(actor, rewards, 1);
            vm.prank(actor);
            uint256 dustId = rewards.deposit(1);
            tokenIds.push(dustId);
            ghostDeposited[address(rewards)] += 1;
        }

        uint256 claimable = rewards.claimable(epoch, recipient);
        if (claimable == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 beforeBal = token.balanceOf(recipient);
        uint256 paid = rewards.claim(epoch, recipient);
        assertEq(paid, claimable);
        assertEq(token.balanceOf(recipient), beforeBal + paid);
        ghostClaimed[address(rewards)] += paid;
    }

    /// @notice Attempt withdraw of a position through a *different* system; must revert.
    function crossSystemWithdraw(uint256 idSeed, uint256 wrongSystemSeed) external {
        ++ghostCalls;
        if (tokenIds.length == 0 || systems.length < 2) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 index = _activeIndex(idSeed);
        uint256 tokenId = tokenIds[index];
        if (!_positionExists(tokenId)) {
            _removeTokenIdAt(index);
            ++ghostZeroDayCalls;
            return;
        }

        address owner = registry.ownerOf(tokenId);
        (address system, uint128 principal, uint64 unlockEpoch) = registry.positions(tokenId);
        if (!_isKnownSystem(system) || principal == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        Rewards wrong = _system(wrongSystemSeed);
        if (address(wrong) == system) {
            // Pick a different neighbor when the seed collides.
            wrong = systems[(wrongSystemSeed + 1) % systems.length];
            if (address(wrong) == system) {
                ++ghostZeroDayCalls;
                return;
            }
        }

        // Unlock on the real system so the only failure mode is WrongSystem.
        if (Rewards(system).currentEpoch() < unlockEpoch) {
            vm.warp(uint256(unlockEpoch) * uint256(1 weeks));
        }

        vm.prank(owner);
        try wrong.withdraw(tokenId, 1) {
            revert("cross-system withdraw unexpectedly succeeded");
        } catch (bytes memory reason) {
            assertEq(
                bytes4(reason),
                Rewards.WrongSystem.selector,
                "expected WrongSystem from sibling clone"
            );
            assertEq(
                reason,
                abi.encodeWithSelector(Rewards.WrongSystem.selector, address(wrong), system),
                "WrongSystem args"
            );
        }
    }

    /// @notice Sum of live position amounts belonging to `system`.
    function sumLivePrincipal(address system) public view returns (uint256 sum) {
        uint256 n = tokenIds.length;
        for (uint256 i; i < n; ++i) {
            uint256 tokenId = tokenIds[i];
            if (!_positionExists(tokenId)) continue;
            (address posSystem, uint128 amount,) = registry.positions(tokenId);
            if (posSystem == system) {
                sum += amount;
            }
        }
    }

    /// @notice Sum of live position amounts across all tracked systems.
    function sumLivePrincipalAll() public view returns (uint256 sum) {
        uint256 n = systems.length;
        for (uint256 i; i < n; ++i) {
            sum += sumLivePrincipal(address(systems[i]));
        }
    }

    /// @notice Aggregate totalPrincipal across all tracked systems.
    function totalPrincipalAll() public view returns (uint256 sum) {
        uint256 n = systems.length;
        for (uint256 i; i < n; ++i) {
            sum += systems[i].totalPrincipal();
        }
    }
}
