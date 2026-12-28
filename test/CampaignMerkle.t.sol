// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {Campaign} from "../src/Campaign.sol";
import {CampaignFactory} from "../src/CampaignFactory.sol";
import {Vault} from "../src/interfaces/Vault.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

/// @dev Merkle publish/settle/claim/reclaim paths on Campaign (OZ StandardMerkleTree leaf encoding).
contract CampaignMerkleTest is Test {
    MockId20 internal token;
    MockId20Gauge internal gauge;
    CampaignFactory internal factory;
    Campaign internal campaign;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal dave = makeAddr("dave");

    function setUp() public {
        token = new MockId20();
        gauge = new MockId20Gauge(token);
        token.setRewardSink(address(gauge));

        factory = new CampaignFactory();
        campaign = Campaign(factory.create(token, gauge));

        token.mint(alice, 1_000 ether);
        vm.prank(alice);
        token.approve(address(campaign), type(uint256).max);
    }

    function _fundYield(uint256 amount) internal {
        token.mint(address(campaign), amount);
    }

    function _leaf(uint256 index, address account, uint256 amount) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(index, account, amount))));
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    /// @dev Build root + per-leaf proofs for 1..4 leaves (sorted-pair OZ style).
    function _tree(bytes32[] memory leaves)
        internal
        pure
        returns (bytes32 root, bytes32[][] memory proofs)
    {
        uint256 n = leaves.length;
        require(n >= 1 && n <= 4, "tree size");
        proofs = new bytes32[][](n);

        if (n == 1) {
            root = leaves[0];
            proofs[0] = new bytes32[](0);
            return (root, proofs);
        }

        if (n == 2) {
            root = _hashPair(leaves[0], leaves[1]);
            proofs[0] = new bytes32[](1);
            proofs[0][0] = leaves[1];
            proofs[1] = new bytes32[](1);
            proofs[1][0] = leaves[0];
            return (root, proofs);
        }

        if (n == 3) {
            bytes32 h01 = _hashPair(leaves[0], leaves[1]);
            root = _hashPair(h01, leaves[2]);

            proofs[0] = new bytes32[](2);
            proofs[0][0] = leaves[1];
            proofs[0][1] = leaves[2];

            proofs[1] = new bytes32[](2);
            proofs[1][0] = leaves[0];
            proofs[1][1] = leaves[2];

            proofs[2] = new bytes32[](1);
            proofs[2][0] = h01;
            return (root, proofs);
        }

        bytes32 h01 = _hashPair(leaves[0], leaves[1]);
        bytes32 h23 = _hashPair(leaves[2], leaves[3]);
        root = _hashPair(h01, h23);

        proofs[0] = new bytes32[](2);
        proofs[0][0] = leaves[1];
        proofs[0][1] = h23;

        proofs[1] = new bytes32[](2);
        proofs[1][0] = leaves[0];
        proofs[1][1] = h23;

        proofs[2] = new bytes32[](2);
        proofs[2][0] = leaves[3];
        proofs[2][1] = h01;

        proofs[3] = new bytes32[](2);
        proofs[3][0] = leaves[2];
        proofs[3][1] = h01;
    }

    function _settleAndClaim(
        Campaign target,
        uint256 roundId,
        uint256 index,
        address account,
        uint256 amount,
        bytes32[] memory proof
    ) internal {
        target.settleMerkle(roundId, index, account, amount, proof);
        target.claim(account);
    }

    function test_PublishSettleAndClaimHappyPath() public {
        _fundYield(100 ether);

        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = _leaf(0, bob, 40 ether);
        leaves[1] = _leaf(1, carol, 60 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);

        uint256 roundId = campaign.publishMerkleRound(root, 100 ether);
        assertEq(roundId, 0);
        assertEq(campaign.merkleRoundCount(), 1);
        assertEq(campaign.unallocatedYield(), 0);
        assertEq(campaign.allocatedYield(), 100 ether);

        (bytes32 storedRoot, uint256 total, uint256 claimed, bool active) =
            campaign.merkleRounds(roundId);
        assertEq(storedRoot, root);
        assertEq(total, 100 ether);
        assertEq(claimed, 0);
        assertTrue(active);

        uint256 bobBefore = token.balanceOf(bob);
        campaign.settleMerkle(roundId, 0, bob, 40 ether, proofs[0]);
        assertEq(token.balanceOf(bob), bobBefore);
        assertEq(campaign.claimable(bob), 40 ether);
        assertTrue(campaign.isMerkleClaimed(roundId, 0));
        assertEq(campaign.allocatedYield(), 100 ether);

        campaign.claim(bob);
        assertEq(token.balanceOf(bob), bobBefore + 40 ether);
        assertEq(campaign.claimable(bob), 0);
        assertEq(campaign.allocatedYield(), 60 ether);

        campaign.settleMerkle(roundId, 1, carol, 60 ether, proofs[1]);
        campaign.claim(carol);
        assertEq(token.balanceOf(carol), 60 ether);
        assertEq(campaign.allocatedYield(), 0);
        (,, uint256 claimedAfter,) = campaign.merkleRounds(roundId);
        assertEq(claimedAfter, 100 ether);
    }

    function test_SettleAndClaimPayAccountNotCaller() public {
        _fundYield(10 ether);
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = _leaf(0, bob, 10 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);

        uint256 roundId = campaign.publishMerkleRound(root, 10 ether);

        uint256 aliceBefore = token.balanceOf(alice);
        vm.prank(alice);
        campaign.settleMerkle(roundId, 0, bob, 10 ether, proofs[0]);
        vm.prank(alice);
        campaign.claim(bob);

        assertEq(token.balanceOf(bob), 10 ether);
        assertEq(token.balanceOf(alice), aliceBefore);
    }

    function test_SettleMerkleRevertsInvalidProofAndDoubleSettle() public {
        _fundYield(50 ether);
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = _leaf(0, bob, 20 ether);
        leaves[1] = _leaf(1, carol, 30 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);

        campaign.publishMerkleRound(root, 50 ether);

        bytes32[] memory badProof = new bytes32[](1);
        badProof[0] = bytes32(uint256(1));
        vm.expectRevert(Campaign.InvalidMerkleProof.selector);
        campaign.settleMerkle(0, 0, bob, 20 ether, badProof);

        vm.expectRevert(Campaign.InvalidMerkleProof.selector);
        campaign.settleMerkle(0, 0, bob, 21 ether, proofs[0]);

        campaign.settleMerkle(0, 0, bob, 20 ether, proofs[0]);
        vm.expectRevert(
            abi.encodeWithSelector(Campaign.MerkleAlreadyClaimed.selector, uint256(0), uint256(0))
        );
        campaign.settleMerkle(0, 0, bob, 20 ether, proofs[0]);
    }

    function test_PublishMerkleOnlyCreatorAndGuards() public {
        _fundYield(10 ether);
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = _leaf(0, bob, 10 ether);
        (bytes32 root,) = _tree(leaves);

        vm.expectRevert(abi.encodeWithSelector(Campaign.OnlyCreator.selector, alice));
        vm.prank(alice);
        campaign.publishMerkleRound(root, 10 ether);

        vm.expectRevert(Campaign.InvalidMerkleRoot.selector);
        campaign.publishMerkleRound(bytes32(0), 10 ether);

        vm.expectRevert(Vault.ZeroAmount.selector);
        campaign.publishMerkleRound(root, 0);

        vm.expectRevert(
            abi.encodeWithSelector(
                Campaign.InsufficientUnallocatedYield.selector, uint256(11 ether), uint256(10 ether)
            )
        );
        campaign.publishMerkleRound(root, 11 ether);

        campaign.publishMerkleRound(root, 10 ether);
        assertEq(campaign.merkleRoundCount(), 1);
    }

    function test_SettleMerkleInactiveRound() public {
        bytes32[] memory emptyProof = new bytes32[](0);
        vm.expectRevert(abi.encodeWithSelector(Campaign.MerkleRoundInactive.selector, uint256(99)));
        campaign.settleMerkle(99, 0, bob, 1 ether, emptyProof);
    }

    function test_SettleMerkleRevertsWhenAmountExceedsReservedTotal() public {
        _fundYield(50 ether);
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = _leaf(0, bob, 40 ether);
        leaves[1] = _leaf(1, carol, 40 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);

        // Creator under-reserves relative to leaf sum.
        campaign.publishMerkleRound(root, 50 ether);
        campaign.settleMerkle(0, 0, bob, 40 ether, proofs[0]);

        vm.expectRevert(
            abi.encodeWithSelector(
                Campaign.MerkleExceedsRoundTotal.selector,
                uint256(40 ether),
                uint256(40 ether),
                uint256(50 ether)
            )
        );
        campaign.settleMerkle(0, 1, carol, 40 ether, proofs[1]);
        assertEq(campaign.allocatedYield(), 50 ether);
        assertEq(campaign.claimable(bob), 40 ether);
    }

    function test_MerkleReserveKeepsPrincipalWithdrawableAndBlocksTheft() public {
        vm.prank(alice);
        uint256 tokenId = campaign.deposit(100 ether);
        _fundYield(40 ether);

        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = _leaf(0, bob, 40 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);
        campaign.publishMerkleRound(root, 40 ether);

        vm.prank(alice);
        campaign.withdraw(tokenId, 50 ether);
        assertEq(campaign.totalPrincipal(), 50 ether);
        assertEq(campaign.allocatedYield(), 40 ether);
        assertEq(token.balanceOf(address(campaign)), 90 ether);

        deal(address(token), address(campaign), 89 ether);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(Vault.Insolvency.selector, uint256(88 ether), uint256(49 ether))
        );
        campaign.withdraw(tokenId, 1 ether);

        deal(address(token), address(campaign), 90 ether);
        campaign.settleMerkle(0, 0, bob, 40 ether, proofs[0]);
        assertEq(campaign.allocatedYield(), 40 ether);
        campaign.claim(bob);
        assertEq(token.balanceOf(bob), 40 ether);
        assertEq(campaign.allocatedYield(), 0);
    }

    function test_TwoMerkleRoundsReserveIndependently() public {
        Campaign c2 = Campaign(factory.create(token, gauge));
        token.mint(address(c2), 30 ether);

        bytes32[] memory firstLeaves = new bytes32[](1);
        firstLeaves[0] = _leaf(0, dave, 30 ether);
        (bytes32 firstRoot, bytes32[][] memory firstProofs) = _tree(firstLeaves);
        c2.publishMerkleRound(firstRoot, 30 ether);
        assertEq(c2.allocatedYield(), 30 ether);

        token.mint(address(c2), 70 ether);
        assertEq(c2.unallocatedYield(), 70 ether);

        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = _leaf(0, bob, 40 ether);
        leaves[1] = _leaf(1, carol, 30 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);
        c2.publishMerkleRound(root, 70 ether);

        assertEq(c2.allocatedYield(), 100 ether);
        assertEq(c2.unallocatedYield(), 0);

        _settleAndClaim(c2, 0, 0, dave, 30 ether, firstProofs[0]);
        assertEq(token.balanceOf(dave), 30 ether);
        assertEq(c2.allocatedYield(), 70 ether);

        _settleAndClaim(c2, 1, 0, bob, 40 ether, proofs[0]);
        _settleAndClaim(c2, 1, 1, carol, 30 ether, proofs[1]);
        assertEq(c2.allocatedYield(), 0);
    }

    function test_PublishPartialUnallocatedLeavesRemainder() public {
        _fundYield(100 ether);
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = _leaf(0, bob, 25 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);

        campaign.publishMerkleRound(root, 25 ether);
        assertEq(campaign.unallocatedYield(), 75 ether);
        assertEq(campaign.allocatedYield(), 25 ether);

        _settleAndClaim(campaign, 0, 0, bob, 25 ether, proofs[0]);
        assertEq(campaign.unallocatedYield(), 75 ether);
    }

    function test_ReclaimMerkleRemainderReturnsUnsettledYield() public {
        _fundYield(100 ether);
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = _leaf(0, bob, 40 ether);
        leaves[1] = _leaf(1, carol, 60 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);

        campaign.publishMerkleRound(root, 100 ether);
        campaign.settleMerkle(0, 0, bob, 40 ether, proofs[0]);

        vm.expectRevert(abi.encodeWithSelector(Campaign.OnlyCreator.selector, alice));
        vm.prank(alice);
        campaign.reclaimMerkleRemainder(0);

        uint256 remainder = campaign.reclaimMerkleRemainder(0);
        assertEq(remainder, 60 ether);
        assertEq(campaign.allocatedYield(), 40 ether);
        assertEq(campaign.unallocatedYield(), 60 ether);
        assertEq(campaign.claimable(bob), 40 ether);

        vm.expectRevert(abi.encodeWithSelector(Campaign.MerkleRoundInactive.selector, uint256(0)));
        campaign.settleMerkle(0, 1, carol, 60 ether, proofs[1]);

        vm.expectRevert(abi.encodeWithSelector(Campaign.MerkleRoundInactive.selector, uint256(0)));
        campaign.reclaimMerkleRemainder(0);

        campaign.claim(bob);
        assertEq(token.balanceOf(bob), 40 ether);
        assertEq(campaign.allocatedYield(), 0);
    }

    function test_ReclaimRevertsWhenFullySettled() public {
        _fundYield(10 ether);
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = _leaf(0, bob, 10 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);
        campaign.publishMerkleRound(root, 10 ether);
        campaign.settleMerkle(0, 0, bob, 10 ether, proofs[0]);

        vm.expectRevert(Campaign.NothingToReclaim.selector);
        campaign.reclaimMerkleRemainder(0);
        assertEq(campaign.claimable(bob), 10 ether);
        assertEq(campaign.allocatedYield(), 10 ether);
    }

    function test_ThreeAndFourLeafTreeSettles() public {
        _fundYield(60 ether);
        bytes32[] memory three = new bytes32[](3);
        three[0] = _leaf(0, bob, 10 ether);
        three[1] = _leaf(1, carol, 20 ether);
        three[2] = _leaf(2, dave, 30 ether);
        (bytes32 root3, bytes32[][] memory proofs3) = _tree(three);
        campaign.publishMerkleRound(root3, 60 ether);
        _settleAndClaim(campaign, 0, 0, bob, 10 ether, proofs3[0]);
        _settleAndClaim(campaign, 0, 1, carol, 20 ether, proofs3[1]);
        _settleAndClaim(campaign, 0, 2, dave, 30 ether, proofs3[2]);
        assertEq(campaign.allocatedYield(), 0);

        _fundYield(100 ether);
        address e1 = makeAddr("e1");
        address e2 = makeAddr("e2");
        address e3 = makeAddr("e3");
        address e4 = makeAddr("e4");
        bytes32[] memory four = new bytes32[](4);
        four[0] = _leaf(0, e1, 10 ether);
        four[1] = _leaf(1, e2, 20 ether);
        four[2] = _leaf(2, e3, 30 ether);
        four[3] = _leaf(3, e4, 40 ether);
        (bytes32 root4, bytes32[][] memory proofs4) = _tree(four);
        campaign.publishMerkleRound(root4, 100 ether);
        _settleAndClaim(campaign, 1, 0, e1, 10 ether, proofs4[0]);
        _settleAndClaim(campaign, 1, 1, e2, 20 ether, proofs4[1]);
        _settleAndClaim(campaign, 1, 2, e3, 30 ether, proofs4[2]);
        _settleAndClaim(campaign, 1, 3, e4, 40 ether, proofs4[3]);
        assertEq(campaign.allocatedYield(), 0);
        assertEq(campaign.merkleRoundCount(), 2);
    }

    function test_SequentialRoundIdsAndIndependentBitmaps() public {
        _fundYield(30 ether);
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = _leaf(0, bob, 10 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);

        uint256 first = campaign.publishMerkleRound(root, 10 ether);
        uint256 second = campaign.publishMerkleRound(root, 10 ether);
        assertEq(first, 0);
        assertEq(second, 1);

        campaign.settleMerkle(first, 0, bob, 10 ether, proofs[0]);
        assertTrue(campaign.isMerkleClaimed(first, 0));
        assertFalse(campaign.isMerkleClaimed(second, 0));

        campaign.settleMerkle(second, 0, bob, 10 ether, proofs[0]);
        assertEq(campaign.claimable(bob), 20 ether);
        campaign.claim(bob);
        assertEq(token.balanceOf(bob), 20 ether);
        assertEq(campaign.unallocatedYield(), 10 ether);
    }

    function test_ClaimAccumulatesAcrossRounds() public {
        _fundYield(30 ether);
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = _leaf(0, bob, 10 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);

        campaign.publishMerkleRound(root, 10 ether);
        campaign.publishMerkleRound(root, 10 ether);
        campaign.settleMerkle(0, 0, bob, 10 ether, proofs[0]);
        campaign.settleMerkle(1, 0, bob, 10 ether, proofs[0]);
        assertEq(campaign.claimable(bob), 20 ether);
        assertEq(token.balanceOf(bob), 0);

        uint256 paid = campaign.claim(bob);
        assertEq(paid, 20 ether);
        assertEq(token.balanceOf(bob), 20 ether);
        assertEq(campaign.claimable(bob), 0);
        assertEq(campaign.allocatedYield(), 0);
        assertEq(campaign.unallocatedYield(), 10 ether);
    }

    function test_ClaimRevertsWhenNothingToClaim() public {
        vm.expectRevert(Campaign.NothingToClaim.selector);
        campaign.claim(bob);

        vm.expectRevert(Vault.ZeroAddress.selector);
        campaign.claim(address(0));
    }

    function test_SettleMerkleBatchCreditsClaimable() public {
        _fundYield(100 ether);
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = _leaf(0, bob, 40 ether);
        leaves[1] = _leaf(1, carol, 60 ether);
        (bytes32 root, bytes32[][] memory proofs) = _tree(leaves);
        campaign.publishMerkleRound(root, 100 ether);

        Campaign.MerkleLeaf[] memory batch = new Campaign.MerkleLeaf[](2);
        batch[0] = Campaign.MerkleLeaf({
            roundId: 0, index: 0, account: bob, amount: 40 ether, proof: proofs[0]
        });
        batch[1] = Campaign.MerkleLeaf({
            roundId: 0, index: 1, account: carol, amount: 60 ether, proof: proofs[1]
        });

        uint256 settled = campaign.settleMerkleBatch(batch);
        assertEq(settled, 100 ether);
        assertEq(campaign.claimable(bob), 40 ether);
        assertEq(campaign.claimable(carol), 60 ether);
        assertEq(token.balanceOf(bob), 0);
        assertEq(campaign.allocatedYield(), 100 ether);

        campaign.claim(bob);
        campaign.claim(carol);
        assertEq(campaign.allocatedYield(), 0);
    }

    function test_SettleMerkleBatchRevertsWhenEmpty() public {
        Campaign.MerkleLeaf[] memory batch = new Campaign.MerkleLeaf[](0);
        vm.expectRevert(Campaign.EmptyMerkleBatch.selector);
        campaign.settleMerkleBatch(batch);
    }
}
