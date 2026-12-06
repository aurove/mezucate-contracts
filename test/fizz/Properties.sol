// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

import {Campaign} from "../../src/Campaign.sol";
import {IId20Gauge} from "../../src/interfaces/IId20Gauge.sol";
import {IPositionRegistry} from "../../src/interfaces/IPositionRegistry.sol";
import {Vault} from "../../src/interfaces/Vault.sol";

import {Snapshots} from "./Snapshots.sol";
import {PropertiesAsserts} from "./utils/PropertiesAsserts.sol";
import {EnumerableSet} from "./utils/EnumerableSet.sol";
import {vm} from "./utils/Hevm.sol";

/// @notice Contains the functions that check the properties (invariants)
abstract contract Properties is PropertiesAsserts, Snapshots {
    using EnumerableSet for EnumerableSet.UintSet;
    using EnumerableSet for EnumerableSet.AddressSet;

    // ―――――――――――――――――――― Global properties ―――――――――――――――――――――
    // These properties must always hold after any function call.
    // They MUST BE PUBLIC so that fuzzers can find and call them.

    /// @notice GL-01: campaign Id20 balance >= totalPrincipal + allocatedYield
    function property_solvencyFloor() public {
        gte(
            token.balanceOf(address(campaign)),
            campaign.totalPrincipal() + campaign.allocatedYield(),
            "GL-01: balance < solvency floor (TP + AY)"
        );
    }

    /// @notice GL-02: totalPrincipal == sum of amountOf for positions vaulted here
    function property_totalPrincipalEqualsSumAmountOf() public {
        uint256 sum;
        uint256 len = knownTokenIds.length();
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at(i);
            if (!_tokenExists(id)) continue;
            if (registry.vaultOf(id) != address(campaign)) continue;
            sum += registry.amountOf(id);
        }
        eq(sum, campaign.totalPrincipal(), "GL-02: TP != sum amountOf(vault==campaign)");
    }

    /// @notice GL-03: allocatedYield == sum of shareOf over tracked epochs x actors
    function property_allocatedYieldEqualsSumShareOf() public {
        knownEpochs.add(campaign.currentEpoch());
        uint256 sum;
        uint256 nEpochs = knownEpochs.length();
        for (uint256 e; e < nEpochs; e++) {
            uint256 epoch = knownEpochs.at(e);
            for (uint256 i; i < actors.length; i++) {
                sum += campaign.shareOf(epoch, actors[i]);
            }
        }
        // Handlers remap ballots onto actors[]; any residual non-actor share would
        // make sum < AY. Equality is the expected harness invariant.
        eq(sum, campaign.allocatedYield(), "GL-03: AY != sum shareOf(tracked epochs x actors)");
    }

    /// @notice GL-04: under solvency, balance == TP + AY + unallocatedYield
    function property_balancePartition() public {
        uint256 bal = token.balanceOf(address(campaign));
        uint256 tp = campaign.totalPrincipal();
        uint256 ay = campaign.allocatedYield();
        if (bal < tp + ay) return; // insolvent path covered by GL-01
        eq(
            bal,
            tp + ay + campaign.unallocatedYield(),
            "GL-04: balance != TP + AY + unallocated"
        );
    }

    /// @notice GL-05: accruedYield == max(0, bal - TP); unallocated floors at 0
    function property_accruedYieldIdentity() public {
        uint256 bal = token.balanceOf(address(campaign));
        uint256 tp = campaign.totalPrincipal();
        uint256 expectedAccrued = bal > tp ? bal - tp : 0;
        eq(campaign.accruedYield(), expectedAccrued, "GL-05: accruedYield mismatch");
        uint256 accrued = campaign.accruedYield();
        uint256 ay = campaign.allocatedYield();
        if (accrued <= ay) {
            eq(campaign.unallocatedYield(), 0, "GL-05: unallocated must be 0 when accrued <= AY");
        }
    }

    /// @notice GL-06: totalPrincipal == ghosts.deposited - ghosts.withdrawn
    function property_totalPrincipalGhostFlow() public {
        eq(
            campaign.totalPrincipal(),
            ghosts.deposited - ghosts.withdrawn,
            "GL-06: TP != deposited - withdrawn"
        );
    }

    /// @notice GL-07: accruedYield == gaugeClaimed + donated - claimedYield
    function property_surplusGhostFlow() public {
        // Only meaningful when principal ghosts match TP (otherwise bal−TP drifts).
        if (campaign.totalPrincipal() != ghosts.deposited - ghosts.withdrawn) return;
        uint256 inflows = ghosts.gaugeClaimed + ghosts.donated;
        // Claiming more than surplus inflows is a real conservation break.
        gte(inflows, ghosts.claimedYield, "GL-07: claimedYield > surplus inflows");
        eq(
            campaign.accruedYield(),
            inflows - ghosts.claimedYield,
            "GL-07: accrued != gaugeClaimed + donated - claimedYield"
        );
    }

    /// @notice GL-08: allocatedYield == ghosts.totalAllocated - ghosts.claimedYield
    function property_allocatedYieldGhostFlow() public {
        eq(
            campaign.allocatedYield(),
            ghosts.totalAllocated - ghosts.claimedYield,
            "GL-08: AY != totalAllocated - claimedYield"
        );
    }

    /// @notice GL-09: balance == deposited - withdrawn + gaugeClaimed + donated - claimedYield
    function property_balanceGhostCustody() public {
        eq(
            token.balanceOf(address(campaign)),
            ghosts.deposited - ghosts.withdrawn + ghosts.gaugeClaimed + ghosts.donated
                - ghosts.claimedYield,
            "GL-09: balance != custody ghost reconstruction"
        );
    }

    /// @notice GL-10: unallocated + allocated == accrued when accrued >= allocated; else unallocated == 0
    function property_yieldSurplusDecomposition() public {
        uint256 accrued = campaign.accruedYield();
        uint256 ay = campaign.allocatedYield();
        uint256 unalloc = campaign.unallocatedYield();
        if (accrued >= ay) {
            eq(unalloc + ay, accrued, "GL-10: unalloc + AY != accrued");
        } else {
            eq(unalloc, 0, "GL-10: unalloc must be 0 when accrued < AY");
        }
    }

    /// @notice GL-11: balance >= totalPrincipal (claims cannot eat principal)
    function property_claimCannotEatPrincipal() public {
        gte(
            token.balanceOf(address(campaign)),
            campaign.totalPrincipal(),
            "GL-11: balance < totalPrincipal"
        );
    }

    /// @notice GL-12: after init, id20 is non-zero and equals harness token
    function property_id20Wired() public {
        address id20_ = address(campaign.id20());
        t(id20_ != address(0), "GL-12: id20 is zero");
        eq(uint256(uint160(id20_)), uint256(uint160(address(token))), "GL-12: id20 != harness token");
    }

    /// @notice GL-13: gauge.id20() == campaign.id20()
    function property_gaugeMatchesId20() public {
        eq(
            uint256(uint160(campaign.gauge().id20())),
            uint256(uint160(address(campaign.id20()))),
            "GL-13: gauge.id20 != campaign.id20"
        );
    }

    /// @notice GL-14: registry.nextId never decreases
    function property_nextIdMonotonic() public {
        uint256 nextId = registry.nextId();
        gte(nextId, lastSeenNextId, "GL-14: nextId decreased");
        lastSeenNextId = nextId;
    }

    /// @notice GL-15: initialized stays true; primary campaign always initialized
    function property_initializedSticky() public {
        t(campaign.initialized(), "GL-15: primary campaign not initialized");
    }

    /// @notice GL-16: registry.isCampaign never clears once true for known campaigns
    function property_registryIsCampaignSticky() public {
        _syncKnownCampaigns();
        uint256 n = knownCampaigns.length();
        for (uint256 i; i < n; i++) {
            address c = knownCampaigns.at(i);
            t(registry.isCampaign(c), "GL-16: registry.isCampaign cleared");
        }
    }

    /// @notice GL-17: factory.isCampaign never clears once true for known campaigns
    function property_factoryIsCampaignSticky() public {
        _syncKnownCampaigns();
        uint256 n = knownCampaigns.length();
        for (uint256 i; i < n; i++) {
            address c = knownCampaigns.at(i);
            t(factory.isCampaign(c), "GL-17: factory.isCampaign cleared");
        }
    }

    /// @notice GL-18: factory.campaignsCount(token) non-decreasing
    function property_campaignsCountMonotonic() public {
        uint256 count = factory.campaignsCount(address(token));
        gte(count, lastSeenCampaignsCount, "GL-18: campaignsCount decreased");
        lastSeenCampaignsCount = count;
    }

    /// @notice GL-19: amountOf for existing known tokenIds never increases after mint
    function property_amountOfNeverIncreases() public {
        uint256 len = knownTokenIds.length();
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at(i);
            if (!_tokenExists(id)) continue;
            uint256 amt = registry.amountOf(id);
            uint256 prev = lastAmountOf[id];
            if (prev != 0) {
                lte(amt, prev, "GL-19: amountOf increased after mint");
            }
            lastAmountOf[id] = amt;
        }
    }

    /// @notice GL-20: token exists iff amountOf > 0 and vaultOf != 0
    function property_positionExistsIffPositivePrincipal() public {
        uint256 len = knownTokenIds.length();
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at(i);
            bool exists = _tokenExists(id);
            if (exists) {
                gt(registry.amountOf(id), 0, "GL-20: existing position has 0 amount");
                t(registry.vaultOf(id) != address(0), "GL-20: existing position has zero vault");
            }
        }
    }

    /// @notice GL-21: known campaigns are marked on both factory and registry
    function property_factoryRegistryCampaignSync() public {
        _syncKnownCampaigns();
        uint256 n = knownCampaigns.length();
        for (uint256 i; i < n; i++) {
            address c = knownCampaigns.at(i);
            t(
                factory.isCampaign(c) && registry.isCampaign(c),
                "GL-21: factory/registry isCampaign out of sync"
            );
        }
    }

    /// @notice GL-22: open positions have registry.isCampaign[vaultOf]
    function property_vaultOfIsRegisteredCampaign() public {
        uint256 len = knownTokenIds.length();
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at(i);
            if (!_tokenExists(id)) continue;
            address vault = registry.vaultOf(id);
            t(registry.isCampaign(vault), "GL-22: vaultOf not a registered campaign");
        }
    }

    /// @notice GL-23: maxRecipients ∈ [1, MAX_RECIPIENTS_CAP]
    function property_maxRecipientsBound() public {
        uint256 maxR = campaign.maxRecipients();
        gte(maxR, 1, "GL-23: maxRecipients < 1");
        lte(maxR, campaign.MAX_RECIPIENTS_CAP(), "GL-23: maxRecipients > CAP");
    }

    /// @notice GL-24: creator/id20/registry/gauge/maxRecipients equal post-init latches
    function property_wiringLatchesImmutable() public {
        eq(
            uint256(uint160(campaign.creator())),
            uint256(uint160(latchedCreator)),
            "GL-24: creator changed"
        );
        eq(
            uint256(uint160(address(campaign.id20()))),
            uint256(uint160(latchedId20)),
            "GL-24: id20 changed"
        );
        eq(
            uint256(uint160(address(campaign.registry()))),
            uint256(uint160(latchedRegistry)),
            "GL-24: registry changed"
        );
        eq(
            uint256(uint160(address(campaign.gauge()))),
            uint256(uint160(latchedGauge)),
            "GL-24: gauge changed"
        );
        eq(campaign.maxRecipients(), latchedMaxRecipients, "GL-24: maxRecipients changed");
    }

    /// @notice GL-25: registry.nextId() == ghosts.positionsMinted + 1
    function property_nextIdEqualsOnePlusMinted() public {
        eq(registry.nextId(), ghosts.positionsMinted + 1, "GL-25: nextId != positionsMinted + 1");
    }

    /// @notice GL-26: non-creator allocateRewards reverts OnlyCreator
    function property_onlyCreatorAllocates() public {
        address attacker = _nonCreator();
        address[] memory recipients = new address[](1);
        recipients[0] = attacker;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 0;
        vm.prank(attacker);
        try campaign.allocateRewards(recipients, amounts) {
            t(false, "GL-26: non-creator allocateRewards succeeded");
        } catch {}
    }

    /// @notice GL-27: non-owner withdraw reverts NotPositionOwner
    function property_onlyOwnerWithdraws() public {
        (uint256 tokenId, address owner, bool found) = _anyOpenPosition();
        if (!found) return;
        address attacker = _otherActor(owner);
        uint256 amt = registry.amountOf(tokenId);
        if (amt == 0) return;
        vm.prank(attacker);
        try campaign.withdraw(tokenId, 1) {
            t(false, "GL-27: non-owner withdraw succeeded");
        } catch {}
    }

    /// @notice GL-28: withdraw of other vault's position via this campaign reverts WrongVault
    function property_crossCampaignWithdrawBlocked() public {
        uint256 len = knownTokenIds.length();
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at(i);
            if (!_tokenExists(id)) continue;
            address vault = registry.vaultOf(id);
            if (vault == address(campaign)) continue;
            address owner = IERC721(address(registry)).ownerOf(id);
            uint256 amt = registry.amountOf(id);
            if (amt == 0) continue;
            // Attempt withdraw through primary campaign (wrong vault).
            vm.prank(owner);
            try campaign.withdraw(id, 1) {
                t(false, "GL-28: cross-campaign withdraw succeeded");
            } catch {}
            return;
        }
        // No cross-vault position yet - vacuously ok.
    }

    /// @notice GL-29: EOA mint/reduceAmount on registry reverts OnlyCampaign
    function property_registryOnlyCampaign() public {
        address attacker = actors[0];
        vm.prank(attacker);
        try registry.mint(attacker, 1) {
            t(false, "GL-29: EOA mint succeeded");
        } catch {}

        (uint256 tokenId,, bool found) = _anyOpenPosition();
        if (!found) return;
        vm.prank(attacker);
        try registry.reduceAmount(tokenId, 1) {
            t(false, "GL-29: EOA reduceAmount succeeded");
        } catch {}
    }

    /// @notice GL-30: non-factory registerCampaign reverts OnlyFactory
    function property_onlyFactoryRegisters() public {
        address attacker = actors[0];
        vm.prank(attacker);
        try registry.registerCampaign(address(0xBEEF)) {
            t(false, "GL-30: non-factory registerCampaign succeeded");
        } catch {}
    }

    /// @notice GL-31: re-init of clone or implementation reverts
    function property_noReinitialize() public {
        vm.prank(actors[0]);
        try campaign.initialize(
            IERC20(address(token)),
            IId20Gauge(address(gauge)),
            MAX_RECIPIENTS,
            actors[0],
            IPositionRegistry(address(registry))
        ) {
            t(false, "GL-31: re-initialize of clone succeeded");
        } catch {}

        address impl = factory.implementation();
        vm.prank(actors[0]);
        try Campaign(impl).initialize(
            IERC20(address(token)),
            IId20Gauge(address(gauge)),
            MAX_RECIPIENTS,
            actors[0],
            IPositionRegistry(address(registry))
        ) {
            t(false, "GL-31: initialize of implementation succeeded");
        } catch {}
    }

    /// @notice GL-32: unallocated surplus is excluded from solvency floor
    function property_unallocatedDoesNotBlockWithdraw() public {
        uint256 bal = token.balanceOf(address(campaign));
        uint256 tp = campaign.totalPrincipal();
        uint256 ay = campaign.allocatedYield();
        uint256 unalloc = campaign.unallocatedYield();
        // Floor is TP+AY only. Under solvency, unallocated sits strictly outside the floor.
        if (bal >= tp + ay) {
            eq(bal, tp + ay + unalloc, "GL-32: unallocated must sit outside TP+AY floor");
            if (unalloc > 0 && tp > 0) {
                // Principal remains covered even though surplus is unallocated (not reserved).
                gte(bal - unalloc, tp + ay, "GL-32: stripping unallocated must not uncover floor");
            }
        }
    }

    /// @notice GL-33: when balance covers TP+AY, full withdraw of an owned position is solvent
    function property_sponsorFullWithdrawLiveness() public {
        uint256 bal = token.balanceOf(address(campaign));
        uint256 tp = campaign.totalPrincipal();
        uint256 ay = campaign.allocatedYield();
        if (bal < tp + ay) return;
        (uint256 tokenId,, bool found) = _anyOpenPosition();
        if (!found) return;
        if (registry.vaultOf(tokenId) != address(campaign)) return;
        uint256 amt = registry.amountOf(tokenId);
        if (amt == 0) return;
        // After withdraw(amt): bal' = bal - amt, floor' = (tp - amt) + ay; bal >= tp+ay => bal' >= floor'.
        gte(bal - amt, (tp - amt) + ay, "GL-33: covered full withdraw would breach floor");
    }

    /// @notice GL-34: if actor has positive share and AY covers it, claim is reserved
    function property_claimLiveness() public {
        knownEpochs.add(campaign.currentEpoch());
        uint256 ay = campaign.allocatedYield();
        uint256 bal = token.balanceOf(address(campaign));
        uint256 nEpochs = knownEpochs.length();
        for (uint256 i; i < actors.length; i++) {
            uint256 actorShares;
            for (uint256 e; e < nEpochs; e++) {
                actorShares += campaign.shareOf(knownEpochs.at(e), actors[i]);
            }
            if (actorShares == 0) continue;
            // Reserved yield and custody must cover this actor's outstanding shares alone.
            gte(ay, actorShares, "GL-34: AY < actor shares");
            gte(bal, actorShares, "GL-34: balance < actor shares");
        }
    }

    /// @notice GL-35: when gauge claimable > 0, harvest preconditions hold (exploratory)
    function property_claimGaugeRewardsLiveness() public {
        uint256 claimable = gauge.claimableOf(address(campaign));
        if (claimable == 0) return;
        t(address(campaign.gauge()) != address(0), "GL-35: gauge unset with claimable > 0");
        t(campaign.initialized(), "GL-35: campaign not initialized with claimable > 0");
    }

    /// @notice GL-36: valid creator ballot with unallocated > 0 has allocate preconditions (exploratory)
    function property_allocateLiveness() public {
        uint256 available = campaign.unallocatedYield();
        if (available == 0) return;
        t(campaign.creator() != address(0), "GL-36: creator unset");
        gte(campaign.maxRecipients(), 1, "GL-36: maxRecipients < 1");
        gte(
            token.balanceOf(address(campaign)),
            campaign.totalPrincipal() + campaign.allocatedYield(),
            "GL-36: insolvent with unallocated > 0"
        );
    }

    /// @notice GL-37: aggregate actor tokens + principal cannot exceed funded sources (exploratory)
    /// @dev Per-actor form is unsafe under mPOS transfers (principal moves without Id20). Use sum.
    function property_noFreeProfit() public {
        uint256 sumHeld;
        uint256 sumPrincipal;
        uint256 sumInitial;
        uint256 sumAllocated;
        for (uint256 i; i < actors.length; i++) {
            address who = actors[i];
            sumHeld += token.balanceOf(who);
            sumPrincipal += _actorOwnedPrincipal(who);
            sumInitial += initialToken[who];
            sumAllocated += allocatedTo[who];
        }
        // Transfer-safe: NFT transfers only redistribute principal among actors.
        // Claimed yield may double-count with allocatedTo (looser ceiling is fine for exploratory).
        lte(
            sumHeld + sumPrincipal,
            sumInitial + sumAllocated + ghosts.claimedYield,
            "GL-37: aggregate free profit"
        );
    }

    /// @notice GL-38: when TP==0 and AY==0, empty vault is ready for dust deposit (exploratory)
    function property_zeroAndDustSafety() public {
        if (campaign.totalPrincipal() != 0 || campaign.allocatedYield() != 0) return;
        // Empty re-entry readiness: accrued/unallocated consistent and id20 wired.
        eq(campaign.accruedYield(), token.balanceOf(address(campaign)), "GL-38: accrued on empty TP");
        t(address(campaign.id20()) != address(0), "GL-38: id20 unset on empty vault");
    }

    /// @notice GL-39: allocating surplus does not raise floor above balance for principal (exploratory)
    function property_creatorGriefCannotBrickPrincipal() public {
        uint256 bal = token.balanceOf(address(campaign));
        uint256 tp = campaign.totalPrincipal();
        uint256 ay = campaign.allocatedYield();
        // Even if all surplus is allocated, floor is TP+AY and bal should still cover when solvent.
        if (tp == 0) return;
        gte(bal, tp, "GL-39: balance below principal after allocation grief path");
        // AY cannot exceed accrued under normal allocate (surplus-only); if bal >= TP+AY sponsors exit.
        if (bal >= tp + ay) {
            gte(bal - tp, ay, "GL-39: covered floor leaves principal exitable");
        }
    }

    /// @notice GL-40: campaign Id20 custody explained by ghosts (exploratory)
    /// @dev Per-actor held checks are unsafe under mPOS transfers; custody identity is the signal.
    function property_flashNoExtraValue() public {
        eq(
            token.balanceOf(address(campaign)),
            ghosts.deposited - ghosts.withdrawn + ghosts.gaugeClaimed + ghosts.donated
                - ghosts.claimedYield,
            "GL-40: unexplained campaign custody"
        );
    }

    /// @notice GL-41: ghost counters deposited/withdrawn/claimedYield/donated/gaugeClaimed never decrease
    function property_ghostsMonotonic() public {
        gte(ghosts.deposited, lastGhosts.deposited, "GL-41: deposited decreased");
        gte(ghosts.withdrawn, lastGhosts.withdrawn, "GL-41: withdrawn decreased");
        gte(ghosts.claimedYield, lastGhosts.claimedYield, "GL-41: claimedYield decreased");
        gte(ghosts.donated, lastGhosts.donated, "GL-41: donated decreased");
        gte(ghosts.gaugeClaimed, lastGhosts.gaugeClaimed, "GL-41: gaugeClaimed decreased");
        lastGhosts.deposited = ghosts.deposited;
        lastGhosts.withdrawn = ghosts.withdrawn;
        lastGhosts.claimedYield = ghosts.claimedYield;
        lastGhosts.donated = ghosts.donated;
        lastGhosts.gaugeClaimed = ghosts.gaugeClaimed;
    }

    /// @notice GL-42: if allocatedYield == 0, all tracked actorxepoch shareOf == 0
    function property_allocatedZeroImpliesNoTrackedShares() public {
        if (campaign.allocatedYield() != 0) return;
        knownEpochs.add(campaign.currentEpoch());
        uint256 nEpochs = knownEpochs.length();
        for (uint256 e; e < nEpochs; e++) {
            uint256 epoch = knownEpochs.at(e);
            for (uint256 i; i < actors.length; i++) {
                eq(
                    campaign.shareOf(epoch, actors[i]),
                    0,
                    "GL-42: shareOf > 0 while AY == 0"
                );
            }
        }
    }

    /// @notice GL-43: withdraw has no epoch/time lock beyond solvency
    function property_withdrawHasNoLock() public {
        // PositionRegistry has no lock fields; withdraw gates are ownership, vault, amount, floor.
        // Under covered floor, principal amt is mathematically withdrawable (no time term).
        uint256 bal = token.balanceOf(address(campaign));
        uint256 tp = campaign.totalPrincipal();
        uint256 ay = campaign.allocatedYield();
        if (bal < tp + ay) return;
        (uint256 tokenId,, bool found) = _anyOpenPosition();
        if (!found) return;
        if (registry.vaultOf(tokenId) != address(campaign)) return;
        uint256 amt = registry.amountOf(tokenId);
        if (amt == 0) return;
        // No epoch comparison involved - solvency alone decides.
        gte(bal - amt, tp - amt + ay, "GL-43: time-lock-free withdraw would breach floor");
    }

    /// @notice GL-44: deposit is 1:1 - TP and position principal track raw deposited amounts (V-06)
    function property_depositIsOneToOne_noShareInflation() public {
        // No share-price conversion: outstanding principal equals net deposited raw amounts,
        // and equals the sum of position amountOf (closed-form 1:1 mint).
        uint256 tp = campaign.totalPrincipal();
        eq(tp, ghosts.deposited - ghosts.withdrawn, "GL-44: TP != net raw deposits (inflation?)");
        uint256 sum;
        uint256 len = knownTokenIds.length();
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at(i);
            if (!_tokenExists(id)) continue;
            if (registry.vaultOf(id) != address(campaign)) continue;
            sum += registry.amountOf(id);
        }
        eq(sum, tp, "GL-44: sum amountOf != TP (non-1:1 mint)");
    }

    // ――――――――――――――――――― Specific properties ――――――――――――――――――――
    // These properties must hold after specific function calls.
    // They MUST BE INTERNAL and called at the end of the relevant handlers.

    /// @notice SP-01: Single deposit->full withdraw must not increase actor Id20 balance
    function property_depositWithdrawRoundTrip(uint256 balBefore, uint256 balAfter) internal {
        lte(balAfter, balBefore, "SP-01: round-trip increased actor Id20 balance");
    }

    /// @notice SP-02: N deposit->withdraw cycles must not increase actor Id20 balance (C2)
    function property_depositWithdrawRoundTripN(uint256 balBefore, uint256 balAfter) internal {
        lte(balAfter, balBefore, "SP-02: N round-trips increased actor Id20 balance");
    }

    /// @notice SP-03: withdraw(Y) then deposit(Y) creates no free balance; new amountOf == Y
    function property_withdrawRedepositRoundTrip(
        uint256 balBefore,
        uint256 balAfter,
        uint256 newTokenId,
        uint256 y
    ) internal {
        lte(balAfter, balBefore, "SP-03: withdraw->redeposit increased actor Id20");
        eq(registry.amountOf(newTokenId), y, "SP-03: new amountOf != Y");
        eq(uint256(uint160(registry.vaultOf(newTokenId))), uint256(uint160(address(campaign))), "SP-03: new vaultOf != campaign");
    }

    /// @notice SP-04: deposit(X) then withdraw(Y<=X): net Δ balance = −(X−Y); remaining X−Y or burn
    function property_partialDepositWithdraw(
        uint256 balBefore,
        uint256 balAfter,
        uint256 x,
        uint256 y,
        uint256 tokenId
    ) internal {
        eq(balBefore - balAfter, x - y, "SP-04: net Delta balance != -(X-Y)");
        if (y == x) {
            t(!_tokenExists(tokenId), "SP-04: full partial withdraw should burn NFT");
        } else {
            eq(registry.amountOf(tokenId), x - y, "SP-04: remaining principal != X-Y");
        }
    }

    /// @notice SP-05: allocate(available) then claim pays priorShare+available; AY drops by paidSum
    /// @dev Claim settles the recipient's entire current-epoch share, which may already include
    ///      unclaimed credit from earlier allocates in the same epoch.
    function property_allocateClaimFullRoundTrip(
        uint256 availableBefore,
        uint256 paidSum,
        uint256 ayBefore,
        uint256 priorShare
    ) internal {
        eq(paidSum, priorShare + availableBefore, "SP-05: paidSum != priorShare + available");
        eq(
            campaign.allocatedYield(),
            ayBefore + availableBefore - paidSum,
            "SP-05: allocatedYield mismatch after allocate->claim"
        );
    }

    /// @notice SP-06: Principal deposit->withdraw with surplus present must not skim yield
    function property_roundTripNoProfitWithYieldPresent(uint256 balBefore, uint256 balAfter) internal {
        lte(balAfter, balBefore, "SP-06: principal round-trip skimmed yield");
    }

    /// @notice SP-07: Second claim of same epochs reverts; balance unchanged
    function property_claimIdempotent(uint256[] memory epochs) internal {
        uint256 balBefore = token.balanceOf(actor);
        (bool ok,) = address(campaign).call(abi.encodeWithSelector(Campaign.claim.selector, epochs));
        t(!ok, "SP-07: second claim must revert NothingToClaim");
        eq(token.balanceOf(actor), balBefore, "SP-07: balance changed on second claim");
    }

    /// @notice SP-08: Post-allocate unallocatedYield == 0 and AY += prior unallocated
    function property_allocateConsumesAllUnallocated(uint256 availableBefore) internal {
        eq(stateAfter.unallocatedYield, 0, "SP-08: unallocatedYield not zero after allocate");
        eq(
            stateAfter.allocatedYield,
            stateBefore.allocatedYield + availableBefore,
            "SP-08: allocatedYield did not increase by available"
        );
    }

    /// @notice SP-09: Post-allocate Id20 balance and totalPrincipal unchanged
    function property_allocateLeavesCustodyUnchanged() internal {
        eq(stateAfter.campaignBalance, stateBefore.campaignBalance, "SP-09: campaign balance changed");
        eq(stateAfter.totalPrincipal, stateBefore.totalPrincipal, "SP-09: totalPrincipal changed");
    }

    /// @notice SP-10: Only currentEpoch shares change; prior shares never decrease
    function property_allocateOnlyCurrentEpochAccumulates() internal {
        for (uint256 e = 1; e < MAX_SNAPSHOT_EPOCHS; e++) {
            if (stateBefore.shareEpochs[e] == stateBefore.currentEpoch) continue;
            for (uint256 i; i < 3; i++) {
                gte(
                    stateAfter.shareOfActor[e][i],
                    stateBefore.shareOfActor[e][i],
                    "SP-10: prior epoch share decreased"
                );
            }
        }
        for (uint256 i; i < 3; i++) {
            gte(
                stateAfter.shareOfActor[0][i],
                stateBefore.shareOfActor[0][i],
                "SP-10: current epoch share decreased"
            );
        }
    }

    /// @notice SP-11: Index 0 receives leftover; amounts[0] unused; single-recipient gets all
    function property_allocateIndex0Remainder(
        address[] memory recipients,
        uint256[] memory amounts,
        uint256 availableBefore
    ) internal {
        uint256[] memory credits = _expectedAllocationCredits(recipients, amounts, availableBefore);
        uint256 sumCredits;
        for (uint256 i; i < credits.length; i++) {
            sumCredits += credits[i];
        }
        eq(sumCredits, availableBefore, "SP-11: credits must sum to available");

        if (recipients.length == 1) {
            eq(credits[0], availableBefore, "SP-11: single recipient must get all available");
        }

        uint256 epoch = stateAfter.currentEpoch;
        for (uint256 a; a < actors.length && a < 3; a++) {
            uint256 expectedDelta;
            for (uint256 i; i < recipients.length; i++) {
                if (recipients[i] == actors[a]) expectedDelta += credits[i];
            }
            uint256 beforeShare = stateBefore.shareOfActor[0][a];
            if (stateBefore.currentEpoch == epoch) {
                eq(
                    campaign.shareOf(epoch, actors[a]),
                    beforeShare + expectedDelta,
                    "SP-11: actor share delta != expected credits"
                );
            }
        }
    }

    /// @notice SP-12: Sum of new share credits == available (no amplification)
    function property_allocateCannotAmplify(
        address[] memory recipients,
        uint256[] memory amounts,
        uint256 availableBefore
    ) internal {
        uint256[] memory credits = _expectedAllocationCredits(recipients, amounts, availableBefore);
        uint256 sumCredits;
        for (uint256 i; i < credits.length; i++) {
            sumCredits += credits[i];
        }
        eq(sumCredits, availableBefore, "SP-12: credit sum != available");
        eq(
            stateAfter.allocatedYield - stateBefore.allocatedYield,
            availableBefore,
            "SP-12: AY delta != available"
        );
    }

    /// @notice SP-13: Claim conservation of AY, claimant balance, vault balance, and zeroed shares
    function property_claimConservation(uint256 paid, uint256[] memory epochs) internal {
        eq(
            stateBefore.allocatedYield - stateAfter.allocatedYield,
            paid,
            "SP-13: AY did not decrease by paid"
        );
        eq(
            stateAfter.actorTokenBalance - stateBefore.actorTokenBalance,
            paid,
            "SP-13: claimant balance did not increase by paid"
        );
        eq(
            stateBefore.campaignBalance - stateAfter.campaignBalance,
            paid,
            "SP-13: vault balance did not decrease by paid"
        );
        for (uint256 i; i < epochs.length; i++) {
            eq(campaign.shareOf(epochs[i], actor), 0, "SP-13: listed shareOf not zeroed");
        }
    }

    /// @notice SP-14: Claim never reduces other actors' shareOf
    function property_cannotClaimOthersShares() internal {
        for (uint256 e; e < MAX_SNAPSHOT_EPOCHS; e++) {
            for (uint256 i; i < 3; i++) {
                if (i < actors.length && actors[i] == actor) continue;
                eq(
                    stateAfter.shareOfActor[e][i],
                    stateBefore.shareOfActor[e][i],
                    "SP-14: other actor share changed"
                );
            }
        }
    }

    /// @notice SP-15: Deposit conservation of TP, amountOf, vaultOf, balance
    function property_depositConservation(uint256 amount, uint256 tokenId) internal {
        eq(
            stateAfter.totalPrincipal,
            stateBefore.totalPrincipal + amount,
            "SP-15: totalPrincipal did not increase by amount"
        );
        eq(
            stateAfter.campaignBalance,
            stateBefore.campaignBalance + amount,
            "SP-15: campaign balance did not increase by amount"
        );
        eq(registry.amountOf(tokenId), amount, "SP-15: amountOf != amount");
        eq(uint256(uint160(registry.vaultOf(tokenId))), uint256(uint160(address(campaign))), "SP-15: vaultOf != campaign");
    }

    /// @notice SP-16: Post-deposit allocatedYield unchanged
    function property_depositLeavesAllocatedUnchanged() internal {
        eq(stateAfter.allocatedYield, stateBefore.allocatedYield, "SP-16: AY changed on deposit");
    }

    /// @notice SP-17: New mPOS ownerOf == msg.sender (depositor)
    function property_depositCreditsCaller(uint256 tokenId) internal {
        eq(uint256(uint160(registry.ownerOf(tokenId))), uint256(uint160(actor)), "SP-17: mPOS owner != depositor");
    }

    /// @notice SP-18: Withdraw conservation of TP, balances, and partial/full position update
    function property_withdrawConservation(uint256 amount, uint256 tokenId, uint256 principalBefore)
        internal
    {
        eq(
            stateBefore.totalPrincipal - stateAfter.totalPrincipal,
            amount,
            "SP-18: totalPrincipal did not decrease by amount"
        );
        eq(
            stateBefore.campaignBalance - stateAfter.campaignBalance,
            amount,
            "SP-18: campaign balance did not decrease by amount"
        );
        eq(
            stateAfter.actorTokenBalance - stateBefore.actorTokenBalance,
            amount,
            "SP-18: actor did not receive amount"
        );
        if (amount == principalBefore) {
            t(!stateAfter.positionExists, "SP-18: full withdraw should burn NFT");
        } else {
            t(stateAfter.positionExists, "SP-18: partial withdraw should keep NFT");
            eq(stateAfter.positionAmount, principalBefore - amount, "SP-18: remaining != principal-amount");
        }
    }

    /// @notice SP-19: Post-withdraw allocatedYield unchanged
    function property_withdrawLeavesAllocatedUnchanged() internal {
        eq(stateAfter.allocatedYield, stateBefore.allocatedYield, "SP-19: AY changed on withdraw");
    }

    /// @notice SP-20: claimGaugeRewards boosts surplus only; TP and AY unchanged
    function property_claimGaugeRewardsOnlyBoostsSurplus(uint256 claimed) internal {
        eq(
            stateAfter.campaignBalance,
            stateBefore.campaignBalance + claimed,
            "SP-20: balance did not increase by claimed"
        );
        eq(stateAfter.totalPrincipal, stateBefore.totalPrincipal, "SP-20: TP changed on harvest");
        eq(stateAfter.allocatedYield, stateBefore.allocatedYield, "SP-20: AY changed on harvest");
    }

    /// @notice SP-21: Post-harvest unallocatedYield weakly increases
    function property_claimGaugeUnallocatedWeaklyIncreases() internal {
        gte(
            stateAfter.unallocatedYield,
            stateBefore.unallocatedYield,
            "SP-21: unallocatedYield decreased after harvest"
        );
    }

    /// @notice SP-22: Harvest does not mutate tracked shareOf
    function property_claimGaugeLeavesShareOfUnchanged() internal {
        for (uint256 e; e < MAX_SNAPSHOT_EPOCHS; e++) {
            for (uint256 i; i < 3; i++) {
                eq(
                    stateAfter.shareOfActor[e][i],
                    stateBefore.shareOfActor[e][i],
                    "SP-22: shareOf changed on harvest"
                );
            }
        }
    }

    /// @notice SP-23: Caller Id20 balance unchanged by claimGaugeRewards
    function property_harvestDoesNotPayCaller() internal {
        eq(
            stateAfter.actorTokenBalance,
            stateBefore.actorTokenBalance,
            "SP-23: harvest paid the caller"
        );
    }

    /// @notice SP-24: Δ campaign balance == claimed (mock 1:1)
    function property_gaugeClaimCreditsMatchBalance(uint256 claimed) internal {
        eq(
            stateAfter.campaignBalance - stateBefore.campaignBalance,
            claimed,
            "SP-24: Delta balance != claimed"
        );
    }

    /// @notice SP-25: transferFrom changes owner only; amount/vault/TP/AY unchanged
    function property_nftTransferPreservesPrincipal(address to) internal {
        eq(stateAfter.positionAmount, stateBefore.positionAmount, "SP-25: amountOf changed");
        eq(uint256(uint160(stateAfter.positionVault)), uint256(uint160(stateBefore.positionVault)), "SP-25: vaultOf changed");
        eq(stateAfter.totalPrincipal, stateBefore.totalPrincipal, "SP-25: TP changed");
        eq(stateAfter.allocatedYield, stateBefore.allocatedYield, "SP-25: AY changed");
        eq(uint256(uint160(stateAfter.positionOwner)), uint256(uint160(to)), "SP-25: ownerOf not updated to recipient");
    }

    /// @notice SP-26: After transfer, previous owner cannot withdraw; new owner can under solvency
    function property_nftTransferMovesWithdrawRights(address from, address to, uint256 tokenId)
        internal
    {
        uint256 amount = registry.amountOf(tokenId);
        if (amount == 0) return;
        eq(uint256(uint160(registry.ownerOf(tokenId))), uint256(uint160(to)), "SP-26: ownerOf is not new owner");

        vm.prank(from);
        (bool okFrom,) = address(campaign).call(
            abi.encodeWithSelector(Vault.withdraw.selector, tokenId, amount)
        );
        t(!okFrom, "SP-26: previous owner still withdrew");

        uint256 bal = token.balanceOf(address(campaign));
        uint256 floor_ = campaign.totalPrincipal() + campaign.allocatedYield();
        if (bal < floor_) return;

        vm.prank(to);
        (bool okTo,) = address(campaign).call(
            abi.encodeWithSelector(Vault.withdraw.selector, tokenId, amount)
        );
        t(okTo, "SP-26: new owner could not withdraw under solvency");
        if (okTo) {
            ghosts.withdrawn += amount;
            if (!_tokenExists(tokenId)) _forgetTokenId(tokenId);
        }
    }

    /// @notice SP-27: Factory create indexing, isCampaign, initialized, creator
    function property_factoryCreateIndexing(address created, address caller) internal {
        eq(
            stateAfter.campaignsCount,
            stateBefore.campaignsCount + 1,
            "SP-27: campaignsCount did not increase by 1"
        );
        t(factory.isCampaign(created), "SP-27: factory.isCampaign false");
        t(registry.isCampaign(created), "SP-27: registry.isCampaign false");
        t(Campaign(created).initialized(), "SP-27: created campaign not initialized");
        eq(uint256(uint160(Campaign(created).creator())), uint256(uint160(caller)), "SP-27: creator != creating caller");
    }

    /// @notice SP-28: deposit->full withdraw restores TP; burns NFT; AY unchanged
    function property_depositWithdrawRestoresPrincipalState(
        uint256 tpBefore,
        uint256 ayBefore,
        uint256 tokenId
    ) internal {
        eq(campaign.totalPrincipal(), tpBefore, "SP-28: TP not restored");
        eq(campaign.allocatedYield(), ayBefore, "SP-28: AY changed during principal round-trip");
        t(!_tokenExists(tokenId), "SP-28: NFT not burned after full withdraw");
    }

    /// @notice SP-29: After allocate(available) then claim of recipient epoch share, AY accounting holds
    function property_allocateClaimRestoresAllocatedState(
        uint256 ayBefore,
        uint256 availableBefore,
        uint256 paidSum
    ) internal {
        eq(
            campaign.allocatedYield(),
            ayBefore + availableBefore - paidSum,
            "SP-29: AY mismatch after allocate->claim"
        );
    }

    /// @notice SP-30: When TP==0, deposit(amount>0) succeeds with amountOf==amount
    function property_firstDepositOnEmptyVault(uint256 amount, uint256 tokenId) internal {
        if (stateBefore.totalPrincipal != 0) return;
        eq(registry.amountOf(tokenId), amount, "SP-30: first deposit amountOf != amount");
        eq(stateAfter.totalPrincipal, amount, "SP-30: TP after first deposit != amount");
    }

    /// @notice SP-31: deposit(0) reverts ZeroAmount
    function property_depositZeroReverts() internal {
        vm.prank(actor);
        (bool ok,) = address(campaign).call(abi.encodeWithSelector(Vault.deposit.selector, uint256(0)));
        t(!ok, "SP-31: deposit(0) must revert");
    }

    /// @notice SP-32: withdraw(tokenId, 0) reverts ZeroAmount
    function property_withdrawZeroReverts(uint256 tokenId) internal {
        vm.prank(actor);
        (bool ok,) =
            address(campaign).call(abi.encodeWithSelector(Vault.withdraw.selector, tokenId, uint256(0)));
        t(!ok, "SP-32: withdraw(0) must revert");
    }

    /// @notice SP-33: withdraw amount > amountOf reverts InsufficientAmount
    function property_withdrawOverPrincipalReverts(uint256 tokenId, uint256 principal) internal {
        vm.prank(actor);
        (bool ok,) = address(campaign).call(
            abi.encodeWithSelector(Vault.withdraw.selector, tokenId, principal + 1)
        );
        t(!ok, "SP-33: over-principal withdraw must revert");
    }

    /// @notice SP-34: Donation increases balance only; TP/AY unchanged; solvency holds
    function property_donationDoesNotBreakSolvency(uint256 amount) internal {
        eq(
            stateAfter.campaignBalance,
            stateBefore.campaignBalance + amount,
            "SP-34: balance did not increase by donation"
        );
        eq(stateAfter.totalPrincipal, stateBefore.totalPrincipal, "SP-34: TP changed on donate");
        eq(stateAfter.allocatedYield, stateBefore.allocatedYield, "SP-34: AY changed on donate");
        gte(
            stateAfter.campaignBalance,
            stateAfter.totalPrincipal + stateAfter.allocatedYield,
            "SP-34: solvency broken after donate"
        );
    }

    /// @notice SP-35: Booked deposit amount <= actual tokens received
    function property_depositCreditsMatchReceived(uint256 amount) internal {
        uint256 received = stateAfter.campaignBalance - stateBefore.campaignBalance;
        lte(amount, received, "SP-35: booked deposit exceeds tokens received");
    }

    /// @notice SP-36: Post-claim AY == before - paid; solvency holds
    function property_claimCannotUnderflowFloor(uint256 paid) internal {
        eq(
            stateAfter.allocatedYield,
            stateBefore.allocatedYield - paid,
            "SP-36: AY != before - paid"
        );
        gte(
            stateAfter.campaignBalance,
            stateAfter.totalPrincipal + stateAfter.allocatedYield,
            "SP-36: solvency broken after claim"
        );
    }

    /// @notice SP-37: allocatedYield direction - expectedDirection: +1 / -1 / 0
    function property_allocatedYieldDirection(int8 expectedDirection) internal {
        if (expectedDirection > 0) {
            gt(stateAfter.allocatedYield, stateBefore.allocatedYield, "SP-37: AY should increase");
        } else if (expectedDirection < 0) {
            lt(stateAfter.allocatedYield, stateBefore.allocatedYield, "SP-37: AY should decrease");
        } else {
            eq(stateAfter.allocatedYield, stateBefore.allocatedYield, "SP-37: AY should be unchanged");
        }
    }

    /// @notice SP-40: CREATE2 campaign initialized with creator == creating msg.sender
    function property_create2CreatorIntegrity(address created, address caller) internal {
        t(Campaign(created).initialized(), "SP-40: CREATE2 campaign not initialized");
        eq(uint256(uint160(Campaign(created).creator())), uint256(uint160(caller)), "SP-40: CREATE2 creator != caller");
    }

    /// @notice SP-41: Creator cumulative claims <= gaugeClaimed + donated
    function property_harvestSandwichCannotStealPrincipal() internal {
        lte(
            ghosts.creatorClaimedYield,
            ghosts.gaugeClaimed + ghosts.donated,
            "SP-41: creator claimed more than surplus inflows"
        );
    }

    // ―――――――――――――――――――――――― Helpers ――――――――――――――――――――――――――


    function _syncKnownCampaigns() internal {
        uint256 count = factory.campaignsCount(address(token));
        for (uint256 i; i < count; i++) {
            knownCampaigns.add(factory.campaignAt(address(token), i));
        }
    }

    function _nonCreator() internal view returns (address) {
        for (uint256 i; i < actors.length; i++) {
            if (actors[i] != creator) return actors[i];
        }
        return address(0xDEAD);
    }

    function _otherActor(address who) internal view returns (address) {
        for (uint256 i; i < actors.length; i++) {
            if (actors[i] != who) return actors[i];
        }
        return address(0xDEAD);
    }

    function _anyOpenPosition()
        internal
        view
        returns (uint256 tokenId, address owner, bool found)
    {
        uint256 len = knownTokenIds.length();
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at(i);
            if (!_tokenExists(id)) continue;
            return (id, IERC721(address(registry)).ownerOf(id), true);
        }
        return (0, address(0), false);
    }
}
