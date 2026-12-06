// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {Rewards} from "../src/Rewards.sol";
import {RewardsFactory} from "../src/RewardsFactory.sol";
import {RewardsHandler} from "./handlers/RewardsHandler.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

/// @notice Stateful invariant suite over multiple Rewards clones (creator-allocation API).
contract RewardsInvariantTest is Test {
    MockId20 internal token;
    MockId20Gauge internal gauge;
    RewardsFactory internal factory;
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

        address[3] memory actors = [alice, bob, charlie];
        address[3] memory schools = [schoolA, schoolB, schoolC];

        for (uint256 i; i < actors.length; ++i) {
            token.mint(actors[i], type(uint128).max / 4);
        }

        // Handler creates seed systems in its constructor → creator == address(handler).
        handler = new RewardsHandler(token, gauge, factory, actors, schools, 3);

        targetContract(address(handler));

        bytes4[] memory selectors = new bytes4[](9);
        selectors[0] = RewardsHandler.createSystem.selector;
        selectors[1] = RewardsHandler.deposit.selector;
        selectors[2] = RewardsHandler.withdraw.selector;
        selectors[3] = RewardsHandler.allocateRewards.selector;
        selectors[4] = RewardsHandler.warpEpochs.selector;
        selectors[5] = RewardsHandler.fundYield.selector;
        selectors[6] = RewardsHandler.claimGaugeRewards.selector;
        selectors[7] = RewardsHandler.claim.selector;
        selectors[8] = RewardsHandler.crossSystemIsolation.selector;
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

    /// @dev Sum of actor principalOf matches totalPrincipal per system.
    function invariant_principalMatchesActorsPerSystem() public view {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            Rewards rewards = handler.systems(i);
            assertEq(
                handler.sumActorPrincipal(address(rewards)),
                rewards.totalPrincipal(),
                "actor principal sum != totalPrincipal"
            );
        }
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

    /// @dev Factory indexing + creator registration stays aligned for every tracked clone.
    function invariant_systemsRegisteredAndCreator() public view {
        uint256 n = handler.systemsLength();
        assertEq(n, handler.ghostSystemsCreated(), "systems length drift");
        assertLe(n, 5, "exceeded MAX_SYSTEMS");

        for (uint256 i; i < n; ++i) {
            address system = address(handler.systems(i));
            assertTrue(factory.isSystem(system), "factory missing system");
            assertEq(address(Rewards(system).id20()), address(token), "shared id20");
            assertTrue(Rewards(system).initialized(), "not initialized");
            assertEq(Rewards(system).creator(), address(handler), "creator != handler");
            uint256 maxR = Rewards(system).maxRecipients();
            assertGe(maxR, 1, "maxRecipients < 1");
            assertLe(maxR, Rewards(system).MAX_RECIPIENTS_CAP(), "maxRecipients > cap");
        }

        assertGe(factory.systemsCount(address(token)), n, "factory systemsCount low");
    }

    /// @dev Unclaimed school shares never exceed the epoch pot (duplicates accumulate into one).
    function invariant_shareOfSumBoundedByEpochYield() public view {
        uint256 n = handler.allocatedEpochsLength();
        for (uint256 i; i < n; ++i) {
            (address system, uint256 epoch) = handler.allocatedEpochs(i);
            Rewards rewards = Rewards(system);
            uint256 pot = rewards.epochYield(epoch);
            uint256 sumShares = handler.sumSchoolShares(system, epoch);
            assertLe(sumShares, pot, "shareOf sum > epochYield");
        }
    }

    /// @dev Ghost allocated tracks total yield ever assigned; allocatedYield ≤ ghostAllocated.
    function invariant_allocatedYieldConsistency() public view {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            address system = address(handler.systems(i));
            Rewards rewards = Rewards(system);
            uint256 allocated = rewards.allocatedYield();
            uint256 ghostAlloc = handler.ghostAllocated(system);
            uint256 ghostClaimed = handler.ghostClaimed(system);

            assertLe(allocated, ghostAlloc, "allocatedYield > ghostAllocated");
            assertEq(
                allocated,
                ghostAlloc - ghostClaimed,
                "allocatedYield != ghostAllocated - ghostClaimed"
            );
        }
    }

    /// @dev Live principalOf for tracked actors stays coherent with totals.
    function invariant_livePrincipalCoherent() public view {
        uint256 n = handler.systemsLength();
        for (uint256 i; i < n; ++i) {
            Rewards rewards = handler.systems(i);
            uint256 sum;
            for (uint256 a; a < 3; ++a) {
                address actor = handler.actors(a);
                uint256 p = rewards.principalOf(actor);
                sum += p;
            }
            assertEq(sum, rewards.totalPrincipal(), "principalOf sum != totalPrincipal");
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

        uint256 summedActors;
        for (uint256 i; i < n; ++i) {
            summedActors += handler.sumActorPrincipal(address(handler.systems(i)));
        }
        assertEq(summedActors, aggregate, "actor principal double-count / drift");
    }

    function invariant_callCounters() public view {
        assertGe(handler.ghostCalls(), handler.ghostZeroDayCalls());
    }
}
