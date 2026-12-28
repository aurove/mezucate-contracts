// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";

import {IId20Gauge} from "../src/interfaces/IId20Gauge.sol";
import {Id20Interactions} from "../src/interfaces/Id20Interactions.sol";
import {Campaign} from "../src/Campaign.sol";
import {CampaignFactory} from "../src/CampaignFactory.sol";
import {IPositionRegistry} from "../src/interfaces/IPositionRegistry.sol";
import {Vault} from "../src/interfaces/Vault.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

/// @dev Campaign-specific behavior: factory/init wiring, Merkle yield reserve,
///      and solvency. Vault, Id20Interactions, and Merkle claim paths have their
///      own unit suites.
contract CampaignTest is Test {
    MockId20 internal token;
    MockId20Gauge internal gauge;
    CampaignFactory internal factory;
    Campaign internal campaign;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal schoolA = makeAddr("schoolA");

    function setUp() public {
        vm.warp(1 weeks * 100);

        token = new MockId20();
        gauge = new MockId20Gauge(token);
        token.setRewardSink(address(gauge));

        factory = new CampaignFactory();
        campaign = Campaign(factory.create(token, gauge));

        assertTrue(factory.isCampaign(address(campaign)));
        assertTrue(gauge.activatedOf(address(campaign)));
        assertEq(campaign.creator(), address(this));
        assertEq(address(campaign.registry()), address(factory.registry()));
        assertEq(address(campaign.asset()), address(token));
        assertEq(address(campaign.id20()), address(token));

        token.mint(alice, 1_000 ether);
        token.mint(bob, 1_000 ether);

        vm.prank(alice);
        token.approve(address(campaign), type(uint256).max);
        vm.prank(bob);
        token.approve(address(campaign), type(uint256).max);
    }

    function _fundYield(uint256 amount) internal {
        token.mint(address(campaign), amount);
    }

    function _leaf(uint256 index, address account, uint256 amount) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(index, account, amount))));
    }

    function test_CreateDeterministicPredictsAddress() public {
        bytes32 salt = keccak256("mezucate-campaign-1");
        address predicted = factory.predictAddress(salt);
        address deployed = factory.createDeterministic(token, gauge, salt);
        assertEq(deployed, predicted);
        assertTrue(factory.isCampaign(deployed));
        assertEq(Campaign(deployed).creator(), address(this));
    }

    function test_ImplementationCannotBeInitialized() public {
        address impl = factory.implementation();
        IPositionRegistry reg = factory.registry();
        vm.expectRevert(Campaign.NotClone.selector);
        Campaign(impl).initialize(token, gauge, address(this), reg);
    }

    function test_FactoryIndexesCampaignsAndRejectsZeroAddresses() public {
        assertEq(factory.campaignsCount(address(token)), 1);
        assertEq(factory.campaignAt(address(token), 0), address(campaign));

        Campaign second = Campaign(factory.create(token, gauge));
        assertEq(factory.campaignsCount(address(token)), 2);
        assertEq(factory.campaignAt(address(token), 1), address(second));

        vm.expectRevert(CampaignFactory.ZeroAddress.selector);
        factory.create(IERC20(address(0)), gauge);

        vm.expectRevert(CampaignFactory.ZeroAddress.selector);
        factory.create(token, IId20Gauge(address(0)));
    }

    function test_CloneInitializeRejectsZeroAddressesGaugeMismatchAndReinit() public {
        address clone = Clones.clone(factory.implementation());
        IPositionRegistry reg = factory.registry();

        vm.expectRevert(Vault.ZeroAddress.selector);
        Campaign(clone).initialize(IERC20(address(0)), gauge, address(this), reg);

        vm.expectRevert(Id20Interactions.InvalidGauge.selector);
        Campaign(clone).initialize(token, IId20Gauge(address(0)), address(this), reg);

        vm.expectRevert(Vault.ZeroAddress.selector);
        Campaign(clone).initialize(token, gauge, address(0), reg);

        MockId20 otherToken = new MockId20();
        MockId20Gauge mismatched = new MockId20Gauge(otherToken);
        vm.expectRevert(
            abi.encodeWithSelector(
                Id20Interactions.GaugeMismatch.selector, address(token), address(otherToken)
            )
        );
        Campaign(clone).initialize(token, mismatched, address(this), reg);

        Campaign(clone).initialize(token, gauge, address(this), reg);
        vm.expectRevert(Campaign.AlreadyInitialized.selector);
        Campaign(clone).initialize(token, gauge, address(this), reg);

        vm.expectRevert(Campaign.AlreadyInitialized.selector);
        campaign.initialize(token, gauge, address(this), reg);
    }

    function test_WithdrawPreservesAllocatedYield() public {
        vm.prank(alice);
        uint256 tokenId = campaign.deposit(100 ether);
        _fundYield(20 ether);

        bytes32 root = _leaf(0, schoolA, 20 ether);
        bytes32[] memory proof = new bytes32[](0);
        campaign.publishMerkleRound(root, 20 ether);

        vm.prank(alice);
        campaign.withdraw(tokenId, 100 ether);

        assertEq(campaign.allocatedYield(), 20 ether);
        assertEq(token.balanceOf(address(campaign)), 20 ether);

        campaign.settleMerkle(0, 0, schoolA, 20 ether, proof);
        campaign.claim(schoolA);
        assertEq(token.balanceOf(schoolA), 20 ether);
    }

    function test_ClaimGaugeRewardsWiresThroughToVaultSurplus() public {
        vm.prank(alice);
        campaign.deposit(100 ether);

        token.mint(address(this), 30 ether);
        token.approve(address(gauge), 30 ether);
        gauge.fundClaimable(address(campaign), 30 ether);

        uint256 claimed = campaign.claimGaugeRewards();
        assertEq(claimed, 30 ether);
        assertEq(campaign.accruedYield(), 30 ether);
        assertEq(campaign.unallocatedYield(), 30 ether);
    }

    function test_CampaignsIsolatePrincipalAndYield() public {
        Campaign other = Campaign(factory.create(token, gauge));

        vm.startPrank(alice);
        token.approve(address(other), type(uint256).max);
        uint256 id1 = campaign.deposit(100 ether);
        uint256 id2 = other.deposit(10 ether);
        vm.stopPrank();

        token.mint(address(other), 5 ether);

        bytes32 root = _leaf(0, schoolA, 5 ether);
        other.publishMerkleRound(root, 5 ether);

        assertEq(factory.registry().amountOf(id1), 100 ether);
        assertEq(factory.registry().vaultOf(id1), address(campaign));
        assertEq(factory.registry().amountOf(id2), 10 ether);
        assertEq(factory.registry().vaultOf(id2), address(other));
        assertEq(campaign.totalPrincipal(), 100 ether);
        assertEq(other.totalPrincipal(), 10 ether);
        assertEq(campaign.unallocatedYield(), 0);
        assertEq(other.allocatedYield(), 5 ether);
        assertEq(other.unallocatedYield(), 0);
    }
}
