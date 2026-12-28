// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {vm} from "../utils/Hevm.sol";
import {Properties} from "../Properties.sol";

/// @notice Handles interactions with Campaign (primary flows).
abstract contract CampaignHandler is Properties {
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

    function campaign_publishMerkleRound_clamped(uint256 recipientSeed, uint256 amountSeed) public {
        uint256 available = campaign.unallocatedYield();
        if (available == 0) return;
        address recipient = actors[recipientSeed % actors.length];
        uint256 amount = clampBetween(amountSeed, 1, available);
        campaign_publishMerkleRound(recipient, amount);
    }

    function campaign_claimMerkle_clamped(uint256 actorSeed, uint256 roundSeed) public {
        setCurrentActor(actorSeed);
        uint256 count = campaign.merkleRoundCount();
        if (count == 0) return;
        uint256 roundId = roundSeed % count;
        (bytes32 root, uint256 total, uint256 claimed, bool active) = campaign.merkleRounds(roundId);
        if (!active || total == 0 || claimed >= total) return;
        address recipient = actors[roundSeed % actors.length];
        uint256 amount = total - claimed;
        if (campaign.isMerkleClaimed(roundId, 0)) return;
        if (root != _merkleLeaf(0, recipient, amount) && claimed != 0) return;
        campaign_claimMerkle(roundId, recipient, amount);
    }

    function campaign_claim_clamped(uint256 actorSeed, uint256 recipientSeed) public {
        setCurrentActor(actorSeed);
        address recipient = actors[recipientSeed % actors.length];
        if (campaign.claimable(recipient) == 0) return;
        campaign_claim(recipient);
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

    function campaign_depositWithdrawRoundTripN_clamped(
        uint256 actorSeed,
        uint256 amount,
        uint256 n
    ) public {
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

    function campaign_partialDepositWithdraw_clamped(
        uint256 actorSeed,
        uint256 amount,
        uint256 withdrawSeed
    ) public {
        setCurrentActor(actorSeed);
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        uint256 y = clampBetween(withdrawSeed, 1, amount);
        campaign_partialDepositWithdraw(amount, y);
    }

    function campaign_merklePublishClaimFullRoundTrip_clamped(uint256 recipientSeed) public {
        uint256 available = campaign.unallocatedYield();
        if (available == 0) return;
        address recipient = actors[recipientSeed % actors.length];
        campaign_merklePublishClaimFullRoundTrip(recipient);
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
        property_claimGaugeLeavesAllocatedUnchanged();
        property_harvestDoesNotPayCaller();
        property_gaugeClaimCreditsMatchBalance(claimed);
        property_allocatedYieldDirection(0);
    }

    function campaign_publishMerkleRound(address recipient, uint256 amount) public asCreator {
        uint256 availableBefore = campaign.unallocatedYield();
        if (availableBefore == 0 || amount == 0 || amount > availableBefore) return;

        recipient = toActor(recipient);
        bytes32 root = _merkleLeaf(0, recipient, amount);

        snapshotBefore();
        uint256 roundId = campaign.publishMerkleRound(root, amount);
        snapshotAfter();

        ghosts.totalAllocated += amount;
        allocatedTo[recipient] += amount;
        // roundId is sequential; properties read merkleRoundCount after publish.

        property_publishReservesUnallocated(amount);
        property_allocateLeavesCustodyUnchanged();
        property_allocatedYieldDirection(1);
    }

    function campaign_claimMerkle(uint256 roundId, address recipient, uint256 amount)
        public
        asActor
    {
        if (amount == 0) return;
        if (campaign.isMerkleClaimed(roundId, 0)) return;
        (bytes32 root,,, bool active) = campaign.merkleRounds(roundId);
        if (!active) return;
        if (root != _merkleLeaf(0, recipient, amount)) return;

        bytes32[] memory proof = new bytes32[](0);
        uint256 claimableBefore = campaign.claimable(recipient);
        snapshotBefore();
        uint256 settled = campaign.settleMerkle(roundId, 0, recipient, amount, proof);
        snapshotAfter();

        property_merkleSettleCreditsClaimable(recipient, claimableBefore, settled);
        property_merkleClaimIdempotent(roundId, recipient, amount);
        property_harvestSandwichCannotStealPrincipal();

        campaign_claim(recipient);
    }

    function campaign_claim(address recipient) public asActor {
        uint256 amount = campaign.claimable(recipient);
        if (amount == 0) return;

        uint256 recipientBalBefore = token.balanceOf(recipient);
        snapshotBefore();
        uint256 total = campaign.claim(recipient);
        snapshotAfter();

        ghosts.claimedYield += total;
        if (recipient == creator) {
            ghosts.creatorClaimedYield += total;
        }

        property_claimConservation(total, recipient, recipientBalBefore);
        property_claimCannotUnderflowFloor(total);
        property_allocatedYieldDirection(-1);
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

    function campaign_merklePublishClaimFullRoundTrip(address recipient) public {
        uint256 availableBefore = campaign.unallocatedYield();
        if (availableBefore == 0) return;

        recipient = toActor(recipient);
        uint256 ayBefore = campaign.allocatedYield();
        bytes32 root = _merkleLeaf(0, recipient, availableBefore);

        vm.prank(creator);
        uint256 roundId = campaign.publishMerkleRound(root, availableBefore);
        ghosts.totalAllocated += availableBefore;
        allocatedTo[recipient] += availableBefore;

        address settler = actors[0] == recipient && actors.length > 1 ? actors[1] : actors[0];
        bytes32[] memory proof = new bytes32[](0);
        vm.prank(settler);
        campaign.settleMerkle(roundId, 0, recipient, availableBefore, proof);
        vm.prank(settler);
        uint256 paid = campaign.claim(recipient);
        ghosts.claimedYield += paid;
        if (recipient == creator) {
            ghosts.creatorClaimedYield += paid;
        }

        property_allocateClaimFullRoundTrip(availableBefore, paid, ayBefore, 0);
        property_allocateClaimRestoresAllocatedState(ayBefore, availableBefore, paid);
        property_harvestSandwichCannotStealPrincipal();
    }
}
