// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {EnumerableSet} from "../utils/EnumerableSet.sol";
import {vm} from "../utils/Hevm.sol";
import {Properties} from "../Properties.sol";

/// @notice Handles interactions with Campaign (primary flows).
abstract contract CampaignHandler is Properties {
    using EnumerableSet for EnumerableSet.UintSet;

    // ――――――――――――――――――――――――― Clamped ――――――――――――――――――――――――――

    function campaign_deposit_clamped(uint256 actorSeed, uint256 amount) public {
        setCurrentActor(actorSeed);
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        campaign_deposit(amount);
    }

    function campaign_deposit_full(uint256 actorSeed) public {
        setCurrentActor(actorSeed);
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        campaign_deposit(balance);
    }

    function campaign_deposit_small(uint256 actorSeed, uint256 amount) public {
        setCurrentActor(actorSeed);
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance < 10 ? balance : 10);
        campaign_deposit(amount);
    }

    function campaign_withdraw_clamped(uint256 actorSeed, uint256 entropy, uint256 amount) public {
        setCurrentActor(actorSeed);
        (uint256 tokenId, bool found) = _pickOwnedTokenId(entropy);
        if (!found) return;
        uint256 principal = registry.amountOf(tokenId);
        if (principal == 0) return;
        amount = clampBetween(amount, 1, principal);
        campaign_withdraw(tokenId, amount);
    }

    function campaign_withdraw_full(uint256 actorSeed, uint256 entropy) public {
        setCurrentActor(actorSeed);
        (uint256 tokenId, bool found) = _pickOwnedTokenId(entropy);
        if (!found) return;
        uint256 principal = registry.amountOf(tokenId);
        if (principal == 0) return;
        campaign_withdraw(tokenId, principal);
    }

    function campaign_claimGaugeRewards_clamped(uint256 actorSeed) public {
        setCurrentActor(actorSeed);
        if (gauge.claimableOf(address(campaign)) == 0) return;
        campaign_claimGaugeRewards();
    }

    function campaign_allocateRewards_clamped(uint256 recipientSeed, uint256 amountSeed) public {
        uint256 available = campaign.unallocatedYield();
        if (available == 0) return;

        uint256 length = clampBetween(recipientSeed, 1, campaign.maxRecipients());
        address[] memory recipients = new address[](length);
        uint256[] memory amounts = new uint256[](length);

        uint256 remaining = available;
        for (uint256 i; i < length; i++) {
            recipients[i] = actors[(recipientSeed + i) % actors.length];
            if (i == 0) {
                amounts[i] = 0; // unused; index 0 gets remainder
            } else {
                uint256 share = remaining == 0 ? 0 : clampBetween(amountSeed + i, 0, remaining);
                amounts[i] = share;
                remaining -= share;
            }
        }

        campaign_allocateRewards(recipients, amounts);
    }

    function campaign_claim_clamped(uint256 actorSeed, uint256 epochEntropy) public {
        setCurrentActor(actorSeed);
        uint256 epoch = campaign.currentEpoch();
        // Mix current and a nearby past epoch so multi-epoch claims get exercise.
        uint256[] memory epochs = new uint256[](2);
        epochs[0] = epoch;
        epochs[1] = epochEntropy % 2 == 0 && epoch > 0 ? epoch - 1 : epoch;
        if (campaign.shareOf(epochs[0], actor) == 0 && campaign.shareOf(epochs[1], actor) == 0) {
            return;
        }
        campaign_claim(epochs);
    }

    function campaign_donateERC20(uint256 actorSeed, uint256 amount) public {
        setCurrentActor(actorSeed);
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        _donateERC20(amount);
    }

    function campaign_fundGaugeRewards(uint256 amount) public {
        amount = clampBetween(amount, 1, 1_000 ether);
        token.mint(address(this), amount);
        token.approve(address(gauge), amount);
        gauge.fundClaimable(address(campaign), amount);
    }

    function campaign_warpEpoch(uint256 weeksAhead) public {
        weeksAhead = clampBetween(weeksAhead, 1, 8);
        skipTime(weeksAhead * 1 weeks);
    }

    // ―――――――――――――――――――― Round-trip handlers ――――――――――――――――――――

    function campaign_depositWithdrawRoundTrip_clamped(uint256 actorSeed, uint256 amount) public {
        setCurrentActor(actorSeed);
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        campaign_depositWithdrawRoundTrip(amount);
    }

    function campaign_depositWithdrawRoundTripN_clamped(uint256 actorSeed, uint256 amount, uint256 n)
        public
    {
        setCurrentActor(actorSeed);
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        n = clampBetween(n, 1, 5);
        campaign_depositWithdrawRoundTripN(amount, n);
    }

    function campaign_withdrawRedepositRoundTrip_clamped(
        uint256 actorSeed,
        uint256 entropy,
        uint256 amount
    ) public {
        setCurrentActor(actorSeed);
        (uint256 tokenId, bool found) = _pickOwnedTokenId(entropy);
        if (!found) return;
        uint256 principal = registry.amountOf(tokenId);
        if (principal == 0) return;
        amount = clampBetween(amount, 1, principal);
        uint256 bal = token.balanceOf(address(campaign));
        if (bal < campaign.totalPrincipal() + campaign.allocatedYield()) return;
        campaign_withdrawRedepositRoundTrip(tokenId, amount);
    }

    function campaign_partialDepositWithdraw_clamped(uint256 actorSeed, uint256 amount, uint256 withdrawSeed)
        public
    {
        setCurrentActor(actorSeed);
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        uint256 y = clampBetween(withdrawSeed, 1, amount);
        campaign_partialDepositWithdraw(amount, y);
    }

    function campaign_allocateClaimFullRoundTrip_clamped(uint256 recipientSeed) public {
        uint256 available = campaign.unallocatedYield();
        if (available == 0) return;
        address recipient = actors[recipientSeed % actors.length];
        campaign_allocateClaimFullRoundTrip(recipient);
    }

    // ―――――――――――――――――――― Negative probes ―――――――――――――――――――――――

    function campaign_probeDepositZero(uint256 actorSeed) public {
        setCurrentActor(actorSeed);
        property_depositZeroReverts();
    }

    function campaign_probeWithdrawZero(uint256 actorSeed, uint256 entropy) public {
        setCurrentActor(actorSeed);
        (uint256 tokenId, bool found) = _pickOwnedTokenId(entropy);
        if (!found) return;
        property_withdrawZeroReverts(tokenId);
    }

    function campaign_probeWithdrawOverPrincipal(uint256 actorSeed, uint256 entropy) public {
        setCurrentActor(actorSeed);
        (uint256 tokenId, bool found) = _pickOwnedTokenId(entropy);
        if (!found) return;
        uint256 principal = registry.amountOf(tokenId);
        property_withdrawOverPrincipalReverts(tokenId, principal);
    }

    // ―――――――――――――――――――――――― Unclamped ―――――――――――――――――――――――――

    function _donateERC20(uint256 amount) internal asActor {
        snapshotBefore();
        token.transfer(address(campaign), amount);
        snapshotAfter();
        ghosts.donated += amount;
        donatedBy[actor] += amount;
        property_donationDoesNotBreakSolvency(amount);
        property_allocatedYieldDirection(0);
    }

    function campaign_deposit(uint256 amount) public asActor {
        snapshotTokenId = 0;
        snapshotBefore();
        uint256 tokenId = campaign.deposit(amount);
        snapshotTokenId = tokenId;
        snapshotAfter();

        _trackTokenId(tokenId);
        ghosts.deposited += amount;
        ghosts.positionsMinted += 1;
        lastAmountOf[tokenId] = amount;

        property_depositConservation(amount, tokenId);
        property_depositLeavesAllocatedUnchanged();
        property_depositCreditsCaller(tokenId);
        property_firstDepositOnEmptyVault(amount, tokenId);
        property_depositCreditsMatchReceived(amount);
        property_allocatedYieldDirection(0);
    }

    function campaign_withdraw(uint256 tokenId, uint256 amount) public asActor {
        uint256 principalBefore = registry.amountOf(tokenId);
        snapshotTokenId = tokenId;
        snapshotBefore();
        campaign.withdraw(tokenId, amount);
        snapshotAfter();

        ghosts.withdrawn += amount;
        if (!_tokenExists(tokenId)) {
            _forgetTokenId(tokenId);
        } else {
            lastAmountOf[tokenId] = registry.amountOf(tokenId);
        }

        property_withdrawConservation(amount, tokenId, principalBefore);
        property_withdrawLeavesAllocatedUnchanged();
        property_allocatedYieldDirection(0);
    }

    function campaign_claimGaugeRewards() public asActor {
        snapshotBefore();
        uint256 claimed = campaign.claimGaugeRewards();
        snapshotAfter();
        ghosts.gaugeClaimed += claimed;

        property_claimGaugeRewardsOnlyBoostsSurplus(claimed);
        property_claimGaugeUnallocatedWeaklyIncreases();
        property_claimGaugeLeavesShareOfUnchanged();
        property_harvestDoesNotPayCaller();
        property_gaugeClaimCreditsMatchBalance(claimed);
        property_allocatedYieldDirection(0);
    }

    function campaign_allocateRewards(address[] memory recipients_, uint256[] memory amounts)
        public
        asCreator
    {
        uint256 availableBefore = campaign.unallocatedYield();
        if (availableBefore == 0) return;
        if (recipients_.length == 0 || recipients_.length > campaign.maxRecipients()) return;
        if (amounts.length != recipients_.length) return;

        // Remap fuzzer addresses onto actors so GL-03 share sums stay closed.
        for (uint256 i; i < recipients_.length; i++) {
            recipients_[i] = toActor(recipients_[i]);
        }

        snapshotBefore();
        campaign.allocateRewards(recipients_, amounts);
        snapshotAfter();

        ghosts.totalAllocated += availableBefore;
        knownEpochs.add(campaign.currentEpoch());

        uint256[] memory credits =
            _expectedAllocationCredits(recipients_, amounts, availableBefore);
        for (uint256 i; i < recipients_.length; i++) {
            allocatedTo[recipients_[i]] += credits[i];
        }

        property_allocateConsumesAllUnallocated(availableBefore);
        property_allocateLeavesCustodyUnchanged();
        property_allocateOnlyCurrentEpochAccumulates();
        property_allocateIndex0Remainder(recipients_, amounts, availableBefore);
        property_allocateCannotAmplify(recipients_, amounts, availableBefore);
        property_allocatedYieldDirection(1);
    }

    function campaign_claim(uint256[] memory epochs) public asActor {
        snapshotBefore();
        uint256 total = campaign.claim(epochs);
        snapshotAfter();

        ghosts.claimedYield += total;
        if (actor == creator) {
            ghosts.creatorClaimedYield += total;
        }

        property_claimConservation(total, epochs);
        property_cannotClaimOthersShares();
        property_claimCannotUnderflowFloor(total);
        property_allocatedYieldDirection(-1);
        property_claimIdempotent(epochs);
        property_harvestSandwichCannotStealPrincipal();
    }

    function campaign_depositWithdrawRoundTrip(uint256 amount) public asActor {
        uint256 balBefore = token.balanceOf(actor);
        uint256 tpBefore = campaign.totalPrincipal();
        uint256 ayBefore = campaign.allocatedYield();

        uint256 tokenId = campaign.deposit(amount);
        ghosts.deposited += amount;
        ghosts.positionsMinted += 1;
        campaign.withdraw(tokenId, amount);
        ghosts.withdrawn += amount;

        uint256 balAfter = token.balanceOf(actor);
        property_depositWithdrawRoundTrip(balBefore, balAfter);
        property_roundTripNoProfitWithYieldPresent(balBefore, balAfter);
        property_depositWithdrawRestoresPrincipalState(tpBefore, ayBefore, tokenId);
    }

    function campaign_depositWithdrawRoundTripN(uint256 amount, uint256 n) public asActor {
        uint256 balBefore = token.balanceOf(actor);
        for (uint256 i; i < n; i++) {
            uint256 tokenId = campaign.deposit(amount);
            ghosts.deposited += amount;
            ghosts.positionsMinted += 1;
            campaign.withdraw(tokenId, amount);
            ghosts.withdrawn += amount;
        }
        uint256 balAfter = token.balanceOf(actor);
        property_depositWithdrawRoundTripN(balBefore, balAfter);
    }

    function campaign_withdrawRedepositRoundTrip(uint256 tokenId, uint256 amount) public asActor {
        uint256 balBefore = token.balanceOf(actor);
        campaign.withdraw(tokenId, amount);
        ghosts.withdrawn += amount;
        if (!_tokenExists(tokenId)) {
            _forgetTokenId(tokenId);
        }
        uint256 newId = campaign.deposit(amount);
        ghosts.deposited += amount;
        ghosts.positionsMinted += 1;
        _trackTokenId(newId);
        lastAmountOf[newId] = amount;

        uint256 balAfter = token.balanceOf(actor);
        property_withdrawRedepositRoundTrip(balBefore, balAfter, newId, amount);
    }

    function campaign_partialDepositWithdraw(uint256 x, uint256 y) public asActor {
        uint256 balBefore = token.balanceOf(actor);
        uint256 tokenId = campaign.deposit(x);
        ghosts.deposited += x;
        ghosts.positionsMinted += 1;
        _trackTokenId(tokenId);
        campaign.withdraw(tokenId, y);
        ghosts.withdrawn += y;
        if (!_tokenExists(tokenId)) {
            _forgetTokenId(tokenId);
        } else {
            lastAmountOf[tokenId] = registry.amountOf(tokenId);
        }
        uint256 balAfter = token.balanceOf(actor);
        property_partialDepositWithdraw(balBefore, balAfter, x, y, tokenId);
    }

    function campaign_allocateClaimFullRoundTrip(address recipient) public {
        uint256 availableBefore = campaign.unallocatedYield();
        if (availableBefore == 0) return;

        recipient = toActor(recipient);
        uint256 ayBefore = campaign.allocatedYield();
        uint256 epoch = campaign.currentEpoch();
        // Prior unclaimed share in this epoch (claim pays priorShare + this allocation).
        uint256 priorShare = campaign.shareOf(epoch, recipient);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 0;

        vm.prank(creator);
        campaign.allocateRewards(recipients_, amounts);
        ghosts.totalAllocated += availableBefore;
        knownEpochs.add(epoch);
        allocatedTo[recipient] += availableBefore;

        uint256[] memory epochs = new uint256[](1);
        epochs[0] = epoch;

        uint256 paidSum;
        uint256 share = campaign.shareOf(epoch, recipient);
        if (share > 0) {
            vm.prank(recipient);
            uint256 paid = campaign.claim(epochs);
            paidSum += paid;
            ghosts.claimedYield += paid;
            if (recipient == creator) {
                ghosts.creatorClaimedYield += paid;
            }
        }

        property_allocateClaimFullRoundTrip(availableBefore, paidSum, ayBefore, priorShare);
        property_allocateClaimRestoresAllocatedState(ayBefore, availableBefore, paidSum);
        property_harvestSandwichCannotStealPrincipal();
    }
}
