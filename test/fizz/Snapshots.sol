// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {Base} from "./Base.sol";

/// @notice Used to take snapshots of the state before and after a function call
abstract contract Snapshots is Base {
    uint256 internal constant MAX_SNAPSHOT_EPOCHS = 3;
    uint256 internal constant MAX_SNAPSHOT_CAMPAIGNS = 8;

    struct State {
        uint256 totalPrincipal;
        uint256 allocatedYield;
        uint256 unallocatedYield;
        uint256 accruedYield;
        uint256 campaignBalance;
        uint256 actorTokenBalance;
        uint256 nextId;
        uint256 campaignsCount;
        bool initialized;
        uint256 maxRecipients;
        uint256 currentEpoch;
        uint256 positionAmount;
        address positionVault;
        address positionOwner;
        bool positionExists;
        // shareOf for actors[0..2] × up to MAX_SNAPSHOT_EPOCHS recent epochs
        uint256[MAX_SNAPSHOT_EPOCHS] shareEpochs;
        uint256[MAX_SNAPSHOT_EPOCHS][3] shareOfActor;
        uint256 ghostDeposited;
        uint256 ghostWithdrawn;
        uint256 ghostClaimedYield;
        uint256 ghostDonated;
        uint256 ghostGaugeClaimed;
        bool[MAX_SNAPSHOT_CAMPAIGNS] factoryIsCampaign;
        bool[MAX_SNAPSHOT_CAMPAIGNS] registryIsCampaign;
        address[MAX_SNAPSHOT_CAMPAIGNS] knownCampaignAt;
        uint256 knownCampaignCount;
    }

    State internal stateBefore;
    State internal stateAfter;

    /// @dev Optional position id for position* snapshot fields; 0 = skip.
    uint256 internal snapshotTokenId;

    function _takeSnapshot(State storage state) private {
        state.totalPrincipal = campaign.totalPrincipal();
        state.allocatedYield = campaign.allocatedYield();

        try campaign.unallocatedYield() returns (uint256 u) {
            state.unallocatedYield = u;
        } catch {
            state.unallocatedYield = 0;
        }
        try campaign.accruedYield() returns (uint256 a) {
            state.accruedYield = a;
        } catch {
            state.accruedYield = 0;
        }

        state.campaignBalance = token.balanceOf(address(campaign));
        state.actorTokenBalance = token.balanceOf(actor);
        state.nextId = registry.nextId();
        state.campaignsCount = factory.campaignsCount(address(token));
        state.initialized = campaign.initialized();
        state.maxRecipients = campaign.maxRecipients();
        state.currentEpoch = campaign.currentEpoch();

        if (snapshotTokenId != 0) {
            (bool ok,) =
                address(registry).staticcall(abi.encodeWithSignature("ownerOf(uint256)", snapshotTokenId));
            state.positionExists = ok;
            if (ok) {
                state.positionAmount = registry.amountOf(snapshotTokenId);
                state.positionVault = registry.vaultOf(snapshotTokenId);
                state.positionOwner = registry.ownerOf(snapshotTokenId);
            } else {
                state.positionAmount = 0;
                state.positionVault = address(0);
                state.positionOwner = address(0);
            }
        } else {
            state.positionExists = false;
            state.positionAmount = 0;
            state.positionVault = address(0);
            state.positionOwner = address(0);
        }

        uint256 epoch = state.currentEpoch;
        uint256 nActors = actors.length < 3 ? actors.length : 3;
        for (uint256 e; e < MAX_SNAPSHOT_EPOCHS; e++) {
            uint256 ep = epoch >= e ? epoch - e : epoch;
            state.shareEpochs[e] = ep;
            for (uint256 i; i < 3; i++) {
                if (i < nActors) {
                    state.shareOfActor[e][i] = campaign.shareOf(ep, actors[i]);
                } else {
                    state.shareOfActor[e][i] = 0;
                }
            }
        }

        state.ghostDeposited = ghosts.deposited;
        state.ghostWithdrawn = ghosts.withdrawn;
        state.ghostClaimedYield = ghosts.claimedYield;
        state.ghostDonated = ghosts.donated;
        state.ghostGaugeClaimed = ghosts.gaugeClaimed;

        uint256 count = factory.campaignsCount(address(token));
        if (count > MAX_SNAPSHOT_CAMPAIGNS) count = MAX_SNAPSHOT_CAMPAIGNS;
        state.knownCampaignCount = count;
        for (uint256 i; i < MAX_SNAPSHOT_CAMPAIGNS; i++) {
            if (i < count) {
                address c = factory.campaignAt(address(token), i);
                state.knownCampaignAt[i] = c;
                state.factoryIsCampaign[i] = factory.isCampaign(c);
                state.registryIsCampaign[i] = registry.isCampaign(c);
            } else {
                state.knownCampaignAt[i] = address(0);
                state.factoryIsCampaign[i] = false;
                state.registryIsCampaign[i] = false;
            }
        }
    }

    function snapshotBefore() internal {
        _takeSnapshot(stateBefore);
    }

    function snapshotAfter() internal {
        _takeSnapshot(stateAfter);
    }
}
