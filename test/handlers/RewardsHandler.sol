// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {Rewards} from "../../src/Rewards.sol";
import {RewardsFactory} from "../../src/RewardsFactory.sol";
import {MockId20} from "../mocks/MockId20.sol";
import {MockId20Gauge} from "../mocks/MockId20Gauge.sol";

/// @dev Bounded random caller across multiple Rewards clones. The handler is the
///      `creator` for every system it deploys (factory.create from this contract).
///      Failed preconditions return early so Foundry keeps exploring useful sequences.
contract RewardsHandler is Test {
    uint256 internal constant MAX_AMOUNT = 1_000 ether;
    uint256 internal constant MAX_ACTORS = 3;
    uint256 internal constant MAX_SCHOOLS = 3;
    uint256 internal constant MAX_SYSTEMS = 5;
    uint256 internal constant MAX_WARP_EPOCHS = 4;

    MockId20 public immutable token;
    MockId20Gauge public immutable gauge;
    RewardsFactory public immutable factory;

    address[MAX_ACTORS] public actors;
    address[MAX_SCHOOLS] public schools;

    Rewards[] public systems;

    struct AllocatedEpoch {
        address system;
        uint256 epoch;
    }

    AllocatedEpoch[] public allocatedEpochs;

    // Per-system ghost accounting (keyed by Rewards clone address).
    mapping(address system => uint256) public ghostDeposited;
    mapping(address system => uint256) public ghostWithdrawn;
    mapping(address system => uint256) public ghostYieldFunded;
    mapping(address system => uint256) public ghostClaimed;
    mapping(address system => uint256) public ghostAllocated;

    uint256 public ghostCalls;
    uint256 public ghostZeroDayCalls;
    uint256 public ghostSystemsCreated;

    constructor(
        MockId20 token_,
        MockId20Gauge gauge_,
        RewardsFactory factory_,
        address[MAX_ACTORS] memory actors_,
        address[MAX_SCHOOLS] memory schools_,
        uint256 initialSystems
    ) {
        token = token_;
        gauge = gauge_;
        factory = factory_;
        actors = actors_;
        schools = schools_;

        // Create seed systems from the handler so creator == address(this).
        uint256 n = bound(initialSystems == 0 ? 3 : initialSystems, 1, MAX_SYSTEMS);
        // Always seed with distinct maxRecipients 1..min(n, MAX_SCHOOLS).
        uint256 seedCount = n > 3 ? 3 : n;
        for (uint256 i; i < seedCount; ++i) {
            uint256 maxRecipients = i + 1; // 1, 2, 3
            Rewards created = Rewards(factory.create(token, gauge, maxRecipients));
            systems.push(created);
            for (uint256 a; a < MAX_ACTORS; ++a) {
                vm.prank(actors[a]);
                token.approve(address(created), type(uint256).max);
            }
            assertEq(created.creator(), address(this));
            assertTrue(factory.isSystem(address(created)));
        }
        ghostSystemsCreated = systems.length;
    }

    function systemsLength() external view returns (uint256) {
        return systems.length;
    }

    function allocatedEpochsLength() external view returns (uint256) {
        return allocatedEpochs.length;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % MAX_ACTORS];
    }

    function _system(uint256 seed) internal view returns (Rewards) {
        return systems[seed % systems.length];
    }

    function _isKnownSystem(address system) internal view returns (bool) {
        uint256 n = systems.length;
        for (uint256 i; i < n; ++i) {
            if (address(systems[i]) == system) return true;
        }
        return false;
    }

    function _noteAllocatedEpoch(address system, uint256 epoch) internal {
        uint256 n = allocatedEpochs.length;
        for (uint256 i; i < n; ++i) {
            if (allocatedEpochs[i].system == system && allocatedEpochs[i].epoch == epoch) return;
        }
        allocatedEpochs.push(AllocatedEpoch({system: system, epoch: epoch}));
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

    /// @notice Sum of principalOf across tracked actors on `system`.
    function sumActorPrincipal(address system) public view returns (uint256 sum) {
        Rewards rewards = Rewards(system);
        for (uint256 i; i < MAX_ACTORS; ++i) {
            sum += rewards.principalOf(actors[i]);
        }
    }

    /// @notice Aggregate totalPrincipal across all tracked systems.
    function totalPrincipalAll() public view returns (uint256 sum) {
        uint256 n = systems.length;
        for (uint256 i; i < n; ++i) {
            sum += systems[i].totalPrincipal();
        }
    }

    /// @notice Sum of unclaimed shareOf for tracked schools on (system, epoch).
    function sumSchoolShares(address system, uint256 epoch) public view returns (uint256 sum) {
        Rewards rewards = Rewards(system);
        for (uint256 i; i < MAX_SCHOOLS; ++i) {
            sum += rewards.shareOf(epoch, schools[i]);
        }
    }

    /// @notice Deploy another sponsor system (capped); maxRecipients in 1..MAX_SCHOOLS.
    ///         Handler remains creator.
    function createSystem(uint256 maxRecipientsSeed) external {
        ++ghostCalls;
        if (systems.length >= MAX_SYSTEMS) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 maxRecipients = bound(maxRecipientsSeed, 1, MAX_SCHOOLS);

        Rewards created = Rewards(factory.create(token, gauge, maxRecipients));
        systems.push(created);
        ++ghostSystemsCreated;

        for (uint256 i; i < MAX_ACTORS; ++i) {
            vm.prank(actors[i]);
            token.approve(address(created), type(uint256).max);
        }

        assertTrue(factory.isSystem(address(created)));
        assertEq(created.maxRecipients(), maxRecipients);
        assertEq(created.creator(), address(this));
    }

    /// @notice Deposit into a randomly chosen Rewards clone.
    function deposit(uint256 systemSeed, uint256 actorSeed, uint256 amount) external {
        ++ghostCalls;
        Rewards rewards = _system(systemSeed);
        address actor = _actor(actorSeed);
        amount = bound(amount, 1, MAX_AMOUNT);

        _ensureActorFunded(actor, rewards, amount);

        uint256 principalBefore = rewards.principalOf(actor);
        uint256 totalBefore = rewards.totalPrincipal();

        vm.prank(actor);
        rewards.deposit(amount);

        ghostDeposited[address(rewards)] += amount;
        assertEq(rewards.principalOf(actor), principalBefore + amount);
        assertEq(rewards.totalPrincipal(), totalBefore + amount);
    }

    /// @notice Withdraw principal for an actor on a chosen system (anytime).
    function withdraw(uint256 systemSeed, uint256 actorSeed, uint256 amountSeed) external {
        ++ghostCalls;
        Rewards rewards = _system(systemSeed);
        address actor = _actor(actorSeed);

        uint256 principal = rewards.principalOf(actor);
        if (principal == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        // Mirror post-withdraw insolvency check so we early-return instead of reverting.
        if (token.balanceOf(address(rewards)) < rewards.totalPrincipal() + rewards.allocatedYield()) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 amount = bound(amountSeed, 1, principal);
        uint256 beforeBal = token.balanceOf(actor);
        uint256 totalBefore = rewards.totalPrincipal();

        vm.prank(actor);
        rewards.withdraw(amount);

        ghostWithdrawn[address(rewards)] += amount;
        assertEq(token.balanceOf(actor), beforeBal + amount);
        assertEq(rewards.principalOf(actor), principal - amount);
        assertEq(rewards.totalPrincipal(), totalBefore - amount);
    }

    /// @notice Creator allocates all unallocatedYield by bps on a chosen system.
    function allocateRewards(uint256 systemSeed, uint256 ballotSeed, uint256 splitSeed) external {
        ++ghostCalls;
        Rewards rewards = _system(systemSeed);

        uint256 amount = rewards.unallocatedYield();
        if (amount == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 maxRecipients = rewards.maxRecipients();
        uint256 ballotCap = maxRecipients < MAX_SCHOOLS ? maxRecipients : MAX_SCHOOLS;
        uint256 ballotLen = bound(ballotSeed, 1, ballotCap);

        uint256 bps = rewards.BPS();
        address[] memory recipients_ = new address[](ballotLen);
        uint256[] memory weightsBps = new uint256[](ballotLen);
        uint256 remaining = bps;

        // Optionally introduce a duplicate recipient (when ballotLen >= 2).
        bool useDuplicate = ballotLen >= 2 && (splitSeed % 5 == 0);

        for (uint256 i; i < ballotLen; ++i) {
            if (useDuplicate && i == ballotLen - 1) {
                recipients_[i] = recipients_[0];
            } else {
                recipients_[i] = schools[i % MAX_SCHOOLS];
            }
            if (i + 1 == ballotLen) {
                weightsBps[i] = remaining;
            } else {
                uint256 maxSlice = remaining - (ballotLen - i - 1);
                uint256 slice = bound(uint256(keccak256(abi.encode(splitSeed, i))), 1, maxSlice);
                weightsBps[i] = slice;
                remaining -= slice;
            }
        }

        // Skip ballots that would floor any index-1..n-1 share to zero (index 0 gets remainder).
        uint256 distributed;
        for (uint256 i = ballotLen - 1; i != 0; --i) {
            uint256 share = (amount * weightsBps[i]) / bps;
            distributed += share;
            if (share == 0) {
                ++ghostZeroDayCalls;
                return;
            }
        }
        if (amount == distributed) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256 epoch = rewards.currentEpoch();
        uint256 epochYieldBefore = rewards.epochYield(epoch);
        uint256 allocatedBefore = rewards.allocatedYield();

        // Handler is creator — no prank.
        rewards.allocateRewards(recipients_, weightsBps);
        _noteAllocatedEpoch(address(rewards), epoch);

        ghostAllocated[address(rewards)] += amount;
        assertEq(rewards.unallocatedYield(), 0);
        assertEq(rewards.epochYield(epoch), epochYieldBefore + amount);
        assertEq(rewards.allocatedYield(), allocatedBefore + amount);
    }

    /// @notice Advance time by 0..MAX_WARP_EPOCHS weeks.
    function warpEpochs(uint256 epochsSeed) external {
        ++ghostCalls;
        uint256 epochs = bound(epochsSeed, 0, MAX_WARP_EPOCHS);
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

    /// @notice Claim a school's recorded shares for a previously allocated (system, epoch).
    function claim(uint256 epochSeed, uint256 schoolSeed) external {
        ++ghostCalls;
        if (allocatedEpochs.length == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        AllocatedEpoch memory ae = allocatedEpochs[epochSeed % allocatedEpochs.length];
        Rewards rewards = Rewards(ae.system);
        uint256 epoch = ae.epoch;
        address recipient = schools[schoolSeed % MAX_SCHOOLS];

        uint256 share = rewards.shareOf(epoch, recipient);
        if (share == 0) {
            ++ghostZeroDayCalls;
            return;
        }

        uint256[] memory epochs = new uint256[](1);
        epochs[0] = epoch;

        uint256 beforeBal = token.balanceOf(recipient);
        uint256 allocatedBefore = rewards.allocatedYield();

        vm.prank(recipient);
        uint256 paid = rewards.claim(epochs);

        assertEq(paid, share);
        assertEq(token.balanceOf(recipient), beforeBal + paid);
        assertEq(rewards.shareOf(epoch, recipient), 0);
        assertEq(rewards.allocatedYield(), allocatedBefore - paid);
        ghostClaimed[address(rewards)] += paid;
    }

    /// @notice Deposit/withdraw on one system must not change another's totalPrincipal.
    function crossSystemIsolation(uint256 systemSeed, uint256 otherSeed, uint256 actorSeed, uint256 amountSeed)
        external
    {
        ++ghostCalls;
        if (systems.length < 2) {
            ++ghostZeroDayCalls;
            return;
        }

        Rewards primary = _system(systemSeed);
        uint256 otherIdx = otherSeed % systems.length;
        Rewards other = systems[otherIdx];
        if (address(other) == address(primary)) {
            otherIdx = (otherIdx + 1) % systems.length;
            other = systems[otherIdx];
            if (address(other) == address(primary)) {
                ++ghostZeroDayCalls;
                return;
            }
        }

        address actor = _actor(actorSeed);
        uint256 otherPrincipalBefore = other.totalPrincipal();
        uint256 otherActorBefore = other.principalOf(actor);
        uint256 otherAllocatedBefore = other.allocatedYield();

        uint256 principal = primary.principalOf(actor);
        if (principal > 0 && (amountSeed % 2 == 0)) {
            if (token.balanceOf(address(primary)) < primary.totalPrincipal() + primary.allocatedYield()) {
                ++ghostZeroDayCalls;
                return;
            }

            uint256 amount = bound(amountSeed, 1, principal);
            uint256 beforeBal = token.balanceOf(actor);

            vm.prank(actor);
            primary.withdraw(amount);

            ghostWithdrawn[address(primary)] += amount;
            assertEq(token.balanceOf(actor), beforeBal + amount);
        } else {
            uint256 amount = bound(amountSeed, 1, MAX_AMOUNT);
            _ensureActorFunded(actor, primary, amount);

            vm.prank(actor);
            primary.deposit(amount);

            ghostDeposited[address(primary)] += amount;
        }

        assertEq(other.totalPrincipal(), otherPrincipalBefore, "sibling totalPrincipal changed");
        assertEq(other.principalOf(actor), otherActorBefore, "sibling principalOf changed");
        assertEq(other.allocatedYield(), otherAllocatedBefore, "sibling allocatedYield changed");
        assertTrue(_isKnownSystem(address(primary)));
        assertTrue(_isKnownSystem(address(other)));
    }
}
