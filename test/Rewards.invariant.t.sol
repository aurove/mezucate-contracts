// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {PositionRegistry} from "../src/PositionRegistry.sol";
import {Rewards} from "../src/Rewards.sol";
import {RewardsFactory} from "../src/RewardsFactory.sol";
import {RewardsHandler} from "./handlers/RewardsHandler.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

/// @notice Stateful invariant suite over multiple Rewards clones on one registry.
contract RewardsInvariantTest is Test {
    MockId20 internal token;
    MockId20Gauge internal gauge;
    RewardsFactory internal factory;
    PositionRegistry internal registry;
    RewardsHandler internal handler;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal charlie = makeAddr("charlie");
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

        // Three systems up front with distinct lock / maxRecipients configs.
        Rewards[] memory initial = new Rewards[](3);
        initial[0] = Rewards(factory.create(token, gauge, 1, 2));
        initial[1] = Rewards(factory.create(token, gauge, 4, 3));
        initial[2] = Rewards(factory.create(token, gauge, 8, 3));

        address[3] memory actors = [alice, bob, charlie];
        address[3] memory schools = [schoolA, schoolB, schoolC];

        for (uint256 i; i < actors.length; ++i) {
            token.mint(actors[i], type(uint128).max / 4);
            for (uint256 s; s < initial.length; ++s) {
                vm.prank(actors[i]);
                token.approve(address(initial[s]), type(uint256).max);
            }
        }

        handler = new RewardsHandler(token, gauge, registry, factory, initial, actors, schools);

        targetContract(address(handler));

        bytes4[] memory selectors = new bytes4[](10);
        selectors[0] = RewardsHandler.createSystem.selector;
        selectors[1] = RewardsHandler.deposit.selector;
        selectors[2] = RewardsHandler.withdraw.selector;
        selectors[3] = RewardsHandler.transfer.selector;
        selectors[4] = RewardsHandler.vote.selector;
        selectors[5] = RewardsHandler.warpEpochs.selector;
        selectors[6] = RewardsHandler.fundYield.selector;
        selectors[7] = RewardsHandler.claimGaugeRewards.selector;
        selectors[8] = RewardsHandler.claim.selector;
        selectors[9] = RewardsHandler.crossSystemWithdraw.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @dev Every vault never owes more principal+allocated yield than it holds.
    function invariant_solvencyPerSystem() public view {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            Rewards rewards = handler.systems(i);
            uint256 balance = token.balanceOf(address(rewards));
            assertGe(
                balance,
                rewards.totalPrincipal() + rewards.allocatedYield(),
                "insolvent system"
            );
        }
    }

    /// @dev Accrued / unallocated views match balance accounting on each clone.
    function invariant_yieldViewsConsistentPerSystem() public view {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            Rewards rewards = handler.systems(i);
            uint256 balance = token.balanceOf(address(rewards));
            uint256 principal = rewards.totalPrincipal();
            uint256 accrued = rewards.accruedYield();
            uint256 allocated = rewards.allocatedYield();
            uint256 unallocated = rewards.unallocatedYield();

            if (balance <= principal) {
                assertEq(accrued, 0, "accrued should be 0");
            } else {
                assertEq(accrued, balance - principal, "accrued mismatch");
            }

            if (accrued <= allocated) {
                assertEq(unallocated, 0, "unallocated should be 0");
            } else {
                assertEq(unallocated, accrued - allocated, "unallocated mismatch");
            }

            assertLe(allocated, accrued, "allocated exceeds accrued");
        }
    }

    /// @dev Per-system live registry amounts match that system's totalPrincipal.
    function invariant_principalMatchesLivePositionsPerSystem() public view {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            Rewards rewards = handler.systems(i);
            assertEq(
                handler.sumLivePrincipal(address(rewards)),
                rewards.totalPrincipal(),
                "live position sum != totalPrincipal"
            );
        }
        assertEq(handler.sumLivePrincipalAll(), handler.totalPrincipalAll(), "aggregate principal");
    }

    /// @dev Ghost deposit/withdraw mirrors totalPrincipal per system.
    function invariant_ghostPrincipalPerSystem() public view {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            address system = address(handler.systems(i));
            assertEq(
                handler.ghostDeposited(system) - handler.ghostWithdrawn(system),
                Rewards(system).totalPrincipal(),
                "ghost principal drift"
            );
        }
    }

    /// @dev Token conservation through handler-mediated flows, per vault.
    function invariant_tokenConservationPerSystem() public view {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            address system = address(handler.systems(i));
            uint256 balance = token.balanceOf(system);
            uint256 expected = handler.ghostDeposited(system) + handler.ghostYieldFunded(system)
                - handler.ghostWithdrawn(system) - handler.ghostClaimed(system);
            assertEq(balance, expected, "vault balance != ghost conservation");
        }
    }

    /// @dev Factory / registry indexing stays aligned for every tracked clone.
    function invariant_systemsRegistered() public view {
        uint256 n = handler.systemsLength();
        assertEq(n, handler.ghostSystemsCreated(), "systems length drift");
        assertLe(n, 5, "exceeded MAX_SYSTEMS");

        for (uint256 i; i < n; ++i) {
            address system = address(handler.systems(i));
            assertTrue(registry.isSystem(system), "registry missing system");
            assertTrue(factory.isSystem(system), "factory missing system");
            assertEq(address(Rewards(system).registry()), address(registry), "shared registry");
            assertEq(address(Rewards(system).id20()), address(token), "shared id20");
        }

        // Factory index for this Id20 should include at least the tracked systems.
        assertGe(factory.systemsCount(address(token)), n, "factory systemsCount low");
    }

    /// @dev Eligibility predicate matches the equal-share midpoint per (system, epoch).
    function invariant_eligibilityMatchesThreshold() public view {
        uint256 n = handler.votedEpochsLength();
        for (uint256 i; i < n; ++i) {
            (address system, uint256 epoch) = handler.votedEpochs(i);
            Rewards rewards = Rewards(system);
            uint256 total = rewards.totalVotes(epoch);
            uint256 cap = rewards.maxRecipients();
            uint256 threshold = rewards.eligibilityThreshold(epoch);

            if (total == 0) {
                assertEq(threshold, 0, "threshold with no votes");
                continue;
            }

            assertEq(threshold, (total + cap - 1) / cap, "threshold formula");

            for (uint256 s; s < 3; ++s) {
                address school = handler.schools(s);
                uint256 weight = rewards.votesFor(epoch, school);
                bool expected = weight * cap >= total;
                assertEq(rewards.isEligible(epoch, school), expected, "eligibility mismatch");
            }
        }
    }

    /// @dev Paid claims never exceed the epoch pot on each system.
    function invariant_epochPayoutsBounded() public view {
        uint256 n = handler.votedEpochsLength();
        for (uint256 i; i < n; ++i) {
            (address system, uint256 epoch) = handler.votedEpochs(i);
            Rewards rewards = Rewards(system);
            uint256 pot = rewards.epochYield(epoch);
            uint256 paid = rewards.epochPaid(epoch);
            assertLe(paid, pot, "epochPaid > epochYield");

            if (epoch < rewards.currentEpoch() && rewards.epochEligibilityCached(epoch)) {
                assertLe(
                    rewards.epochClaimedWeight(epoch),
                    rewards.epochEligibleVotes(epoch),
                    "claimed weight > eligible"
                );
            }
        }
    }

    /// @dev Live tracked positions belong to a known system and stay coherent.
    function invariant_livePositionsCoherent() public view {
        uint256 n = handler.tokenIdsLength();
        for (uint256 i; i < n; ++i) {
            uint256 tokenId = handler.tokenIds(i);
            try registry.ownerOf(tokenId) returns (address owner) {
                assertTrue(owner == alice || owner == bob || owner == charlie, "unexpected owner");
                (address system, uint128 amount, uint64 unlockEpoch) = registry.positions(tokenId);
                assertTrue(_isTrackedSystem(system), "position on unknown system");
                assertGt(amount, 0, "zero amount live position");
                assertGe(unlockEpoch, 1, "bad unlock epoch");
                assertEq(
                    registry.isUnlocked(tokenId),
                    Rewards(system).currentEpoch() >= unlockEpoch,
                    "isUnlocked mismatch"
                );
            } catch {
                // Burned ids may linger until a handler path removes them.
            }
        }
    }

    /// @dev Sibling clones do not share principal — aggregate equals sum of parts.
    function invariant_systemsIsolatedPrincipal() public view {
        uint256 n = handler.systemsLength();
        uint256 aggregate;
        for (uint256 i; i < n; ++i) {
            aggregate += handler.systems(i).totalPrincipal();
        }
        assertEq(aggregate, handler.totalPrincipalAll(), "aggregate helper drift");

        // No position should be counted toward two systems.
        uint256 summedLive;
        for (uint256 i; i < n; ++i) {
            summedLive += handler.sumLivePrincipal(address(handler.systems(i)));
        }
        assertEq(summedLive, handler.sumLivePrincipalAll(), "live principal double-count");
    }

    function invariant_callCounters() public view {
        assertGe(handler.ghostCalls(), handler.ghostZeroDayCalls());
    }

    function _isTrackedSystem(address system) internal view returns (bool) {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            if (address(handler.systems(i)) == system) return true;
        }
        return false;
    }
}
