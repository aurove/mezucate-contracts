// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";

import {IId20Gauge} from "../src/interfaces/IId20Gauge.sol";
import {Id20Interactions} from "../src/interfaces/Id20Interactions.sol";
import {Campaign} from "../src/Campaign.sol";
import {CampaignFactory} from "../src/CampaignFactory.sol";
import {Vault} from "../src/interfaces/Vault.sol";
import {MockId20} from "./mocks/MockId20.sol";
import {MockId20Gauge} from "./mocks/MockId20Gauge.sol";

contract CampaignTest is Test {
    uint256 internal constant MAX_RECIPIENTS = 3;

    MockId20 internal token;
    MockId20Gauge internal gauge;
    CampaignFactory internal factory;
    Campaign internal campaign;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal schoolA = makeAddr("schoolA");
    address internal schoolB = makeAddr("schoolB");
    address internal schoolC = makeAddr("schoolC");

    function setUp() public {
        vm.warp(1 weeks * 100);

        token = new MockId20();
        gauge = new MockId20Gauge(token);
        token.setRewardSink(address(gauge));

        factory = new CampaignFactory();
        campaign = Campaign(factory.create(token, gauge, MAX_RECIPIENTS));

        assertTrue(factory.isSystem(address(campaign)));
        assertTrue(gauge.activatedOf(address(campaign)));
        assertEq(campaign.maxRecipients(), MAX_RECIPIENTS);
        assertEq(campaign.creator(), address(this));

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

    function _fullBps() internal pure returns (uint256[] memory weights) {
        weights = new uint256[](1);
        weights[0] = 10_000;
    }

    function test_CreateRevertsOnInvalidMaxRecipients() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                Campaign.InvalidMaxRecipients.selector, 0, campaign.MAX_RECIPIENTS_CAP()
            )
        );
        factory.create(token, gauge, 0);

        vm.expectRevert(
            abi.encodeWithSelector(
                Campaign.InvalidMaxRecipients.selector, 65, campaign.MAX_RECIPIENTS_CAP()
            )
        );
        factory.create(token, gauge, 65);

        Campaign single = Campaign(factory.create(token, gauge, 1));
        assertEq(single.maxRecipients(), 1);
        assertEq(single.creator(), address(this));
    }

    function test_DepositCreditsPrincipalPerSystem() public {
        Campaign other = Campaign(factory.create(token, gauge, MAX_RECIPIENTS));

        vm.startPrank(alice);
        token.approve(address(other), type(uint256).max);
        campaign.deposit(100 ether);
        other.deposit(25 ether);
        vm.stopPrank();

        assertEq(campaign.principalOf(alice), 100 ether);
        assertEq(other.principalOf(alice), 25 ether);
        assertEq(campaign.totalPrincipal(), 100 ether);
        assertEq(other.totalPrincipal(), 25 ether);
    }

    function test_WithdrawAnytimeReturnsPrincipalOnly() public {
        vm.prank(alice);
        campaign.deposit(100 ether);
        _fundYield(25 ether);

        vm.prank(alice);
        campaign.withdraw(60 ether);

        assertEq(token.balanceOf(alice), 1_000 ether - 100 ether + 60 ether);
        assertEq(campaign.principalOf(alice), 40 ether);
        assertEq(campaign.accruedYield(), 25 ether);
        assertEq(campaign.unallocatedYield(), 25 ether);
    }

    function test_CreateDeterministicPredictsAddress() public {
        bytes32 salt = keccak256("mezucate-system-1");
        address predicted = factory.predictAddress(salt);
        address deployed = factory.createDeterministic(token, gauge, MAX_RECIPIENTS, salt);
        assertEq(deployed, predicted);
        assertTrue(factory.isSystem(deployed));
        assertEq(Campaign(deployed).creator(), address(this));
    }

    function test_ImplementationCannotBeInitialized() public {
        address impl = factory.implementation();
        vm.expectRevert(Campaign.NotClone.selector);
        Campaign(impl).initialize(token, gauge, MAX_RECIPIENTS, address(this));
    }

    function test_ClaimGaugeRewardsPullsYieldIntoVault() public {
        vm.prank(alice);
        campaign.deposit(100 ether);

        token.mint(address(this), 30 ether);
        token.approve(address(gauge), 30 ether);
        gauge.fundClaimable(address(campaign), 30 ether);

        uint256 claimed = campaign.claimGaugeRewards();
        assertEq(claimed, 30 ether);
        assertEq(campaign.accruedYield(), 30 ether);
        assertEq(campaign.unallocatedYield(), 30 ether);

        vm.prank(alice);
        campaign.withdraw(100 ether);
        assertEq(campaign.accruedYield(), 30 ether);
    }

    function test_OnlyCreatorCanAllocateRewards() public {
        _fundYield(10 ether);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;

        vm.expectRevert(abi.encodeWithSelector(Campaign.OnlyCreator.selector, alice));
        vm.prank(alice);
        campaign.allocateRewards(recipients_, _fullBps());
    }

    function test_AllocateRewardsSplitsUnallocatedYieldByBps() public {
        vm.prank(alice);
        campaign.deposit(100 ether);
        _fundYield(100 ether);

        address[] memory recipients_ = new address[](2);
        recipients_[0] = schoolA;
        recipients_[1] = schoolB;
        uint256[] memory weightsBps = new uint256[](2);
        weightsBps[0] = 6000;
        weightsBps[1] = 4000;

        uint256 epoch = campaign.currentEpoch();
        campaign.allocateRewards(recipients_, weightsBps);

        assertEq(campaign.unallocatedYield(), 0);
        assertEq(campaign.allocatedYield(), 100 ether);
        assertEq(campaign.epochYield(epoch), 100 ether);
        assertEq(campaign.shareOf(epoch, schoolA), 60 ether);
        assertEq(campaign.shareOf(epoch, schoolB), 40 ether);

        // Creator principal is irrelevant — still zero here.
        assertEq(campaign.principalOf(address(this)), 0);
    }

    function test_AllocateRewardsFirstRecipientGetsRemainder() public {
        _fundYield(100);

        address[] memory recipients_ = new address[](3);
        recipients_[0] = schoolA;
        recipients_[1] = schoolB;
        recipients_[2] = schoolC;
        uint256[] memory weightsBps = new uint256[](3);
        weightsBps[0] = 3333; // ignored for share math; index 0 gets remainder
        weightsBps[1] = 3333;
        weightsBps[2] = 3334;

        uint256 epoch = campaign.currentEpoch();
        campaign.allocateRewards(recipients_, weightsBps);

        uint256 c = (uint256(100) * 3334) / 10_000;
        uint256 b = (uint256(100) * 3333) / 10_000;
        assertEq(campaign.shareOf(epoch, schoolC), c);
        assertEq(campaign.shareOf(epoch, schoolB), b);
        assertEq(campaign.shareOf(epoch, schoolA), 100 - b - c);
        assertEq(
            campaign.shareOf(epoch, schoolA) + campaign.shareOf(epoch, schoolB)
                + campaign.shareOf(epoch, schoolC),
            100
        );
    }

    function test_AllocateRewardsAllowsDuplicateRecipients() public {
        _fundYield(100 ether);

        address[] memory recipients_ = new address[](2);
        recipients_[0] = schoolA;
        recipients_[1] = schoolA;
        uint256[] memory weightsBps = new uint256[](2);
        weightsBps[0] = 6000;
        weightsBps[1] = 4000;

        uint256 epoch = campaign.currentEpoch();
        campaign.allocateRewards(recipients_, weightsBps);

        assertEq(campaign.shareOf(epoch, schoolA), 100 ether);
    }

    function test_AllocateRewardsRevertsOnEmptyYieldBadBallotAndZeroAddress() public {
        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;

        vm.expectRevert(Vault.ZeroAmount.selector);
        campaign.allocateRewards(recipients_, _fullBps());

        _fundYield(1 ether);

        address[] memory empty = new address[](0);
        uint256[] memory emptyWeights = new uint256[](0);
        vm.expectRevert(abi.encodeWithSelector(Campaign.InvalidBallot.selector, 0, MAX_RECIPIENTS));
        campaign.allocateRewards(empty, emptyWeights);

        address[] memory tooMany = new address[](4);
        tooMany[0] = schoolA;
        tooMany[1] = schoolB;
        tooMany[2] = schoolC;
        tooMany[3] = makeAddr("schoolD");
        uint256[] memory tooManyWeights = new uint256[](4);
        tooManyWeights[0] = 2500;
        tooManyWeights[1] = 2500;
        tooManyWeights[2] = 2500;
        tooManyWeights[3] = 2500;
        vm.expectRevert(abi.encodeWithSelector(Campaign.InvalidBallot.selector, 4, MAX_RECIPIENTS));
        campaign.allocateRewards(tooMany, tooManyWeights);

        address[] memory zero = new address[](1);
        zero[0] = address(0);
        vm.expectRevert(Vault.ZeroAddress.selector);
        campaign.allocateRewards(zero, _fullBps());
    }

    function test_AllocateRewardsDoesNotRequireBpsSum() public {
        _fundYield(100 ether);

        address[] memory recipients_ = new address[](2);
        recipients_[0] = schoolA;
        recipients_[1] = schoolB;
        uint256[] memory weightsBps = new uint256[](2);
        weightsBps[0] = 0; // ignored; index 0 gets remainder
        weightsBps[1] = 2500; // 25%

        uint256 epoch = campaign.currentEpoch();
        campaign.allocateRewards(recipients_, weightsBps);

        assertEq(campaign.shareOf(epoch, schoolB), 25 ether);
        assertEq(campaign.shareOf(epoch, schoolA), 75 ether);
    }

    function test_ClaimAcrossEpochs() public {
        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;

        _fundYield(10 ether);
        uint256 epoch0 = campaign.currentEpoch();
        campaign.allocateRewards(recipients_, _fullBps());

        vm.warp((epoch0 + 1) * 1 weeks);
        _fundYield(15 ether);
        uint256 epoch1 = campaign.currentEpoch();
        campaign.allocateRewards(recipients_, _fullBps());

        assertEq(campaign.shareOf(epoch0, schoolA), 10 ether);
        assertEq(campaign.shareOf(epoch1, schoolA), 15 ether);

        uint256[] memory epochs = new uint256[](2);
        epochs[0] = epoch0;
        epochs[1] = epoch1;

        vm.prank(schoolA);
        uint256 paid = campaign.claim(epochs);

        assertEq(paid, 25 ether);
        assertEq(token.balanceOf(schoolA), 25 ether);
        assertEq(campaign.shareOf(epoch0, schoolA), 0);
        assertEq(campaign.shareOf(epoch1, schoolA), 0);
        assertEq(campaign.allocatedYield(), 0);
    }

    function test_ClaimSkipsZeroSharesAndRevertsWhenNothing() public {
        _fundYield(5 ether);
        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;
        uint256 epoch = campaign.currentEpoch();
        campaign.allocateRewards(recipients_, _fullBps());

        uint256[] memory epochs = new uint256[](2);
        epochs[0] = epoch;
        epochs[1] = epoch + 1; // no share

        vm.prank(schoolA);
        uint256 paid = campaign.claim(epochs);
        assertEq(paid, 5 ether);

        vm.expectRevert(Campaign.NothingToClaim.selector);
        vm.prank(schoolA);
        campaign.claim(epochs);

        uint256[] memory empty = new uint256[](0);
        vm.expectRevert(Campaign.NothingToClaim.selector);
        vm.prank(schoolB);
        campaign.claim(empty);
    }

    function test_SecondAllocationInSameEpochAccumulates() public {
        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;

        _fundYield(10 ether);
        uint256 epoch = campaign.currentEpoch();
        campaign.allocateRewards(recipients_, _fullBps());

        _fundYield(7 ether);
        campaign.allocateRewards(recipients_, _fullBps());

        assertEq(campaign.shareOf(epoch, schoolA), 17 ether);
        assertEq(campaign.epochYield(epoch), 17 ether);
    }

    function test_FactoryIndexesSystemsAndRejectsZeroAddresses() public {
        assertEq(factory.systemsCount(address(token)), 1);
        assertEq(factory.systemAt(address(token), 0), address(campaign));

        Campaign second = Campaign(factory.create(token, gauge, MAX_RECIPIENTS));
        assertEq(factory.systemsCount(address(token)), 2);
        assertEq(factory.systemAt(address(token), 1), address(second));

        vm.expectRevert(CampaignFactory.ZeroAddress.selector);
        factory.create(IERC20(address(0)), gauge, MAX_RECIPIENTS);

        vm.expectRevert(CampaignFactory.ZeroAddress.selector);
        factory.create(token, IId20Gauge(address(0)), MAX_RECIPIENTS);
    }

    function test_CloneInitializeRejectsZeroAddressesGaugeMismatchAndReinit() public {
        address clone = Clones.clone(factory.implementation());

        vm.expectRevert(Vault.ZeroAddress.selector);
        Campaign(clone).initialize(IERC20(address(0)), gauge, MAX_RECIPIENTS, address(this));

        vm.expectRevert(Id20Interactions.InvalidGauge.selector);
        Campaign(clone).initialize(token, IId20Gauge(address(0)), MAX_RECIPIENTS, address(this));

        vm.expectRevert(Vault.ZeroAddress.selector);
        Campaign(clone).initialize(token, gauge, MAX_RECIPIENTS, address(0));

        MockId20 otherToken = new MockId20();
        MockId20Gauge mismatched = new MockId20Gauge(otherToken);
        vm.expectRevert(
            abi.encodeWithSelector(
                Id20Interactions.GaugeMismatch.selector, address(token), address(otherToken)
            )
        );
        Campaign(clone).initialize(token, mismatched, MAX_RECIPIENTS, address(this));

        Campaign(clone).initialize(token, gauge, MAX_RECIPIENTS, address(this));
        vm.expectRevert(Campaign.AlreadyInitialized.selector);
        Campaign(clone).initialize(token, gauge, MAX_RECIPIENTS, address(this));

        vm.expectRevert(Campaign.AlreadyInitialized.selector);
        campaign.initialize(token, gauge, MAX_RECIPIENTS, address(this));
    }

    function test_DepositAndWithdrawRejectZeroAndOverdraw() public {
        vm.expectRevert(Vault.ZeroAmount.selector);
        vm.prank(alice);
        campaign.deposit(0);

        vm.prank(alice);
        campaign.deposit(50 ether);

        vm.expectRevert(Vault.ZeroAmount.selector);
        vm.prank(alice);
        campaign.withdraw(0);

        vm.expectRevert(
            abi.encodeWithSelector(Vault.InsufficientPrincipal.selector, bob, 0, 1 ether)
        );
        vm.prank(bob);
        campaign.withdraw(1 ether);

        vm.expectRevert(
            abi.encodeWithSelector(
                Vault.InsufficientPrincipal.selector, alice, 50 ether, 51 ether
            )
        );
        vm.prank(alice);
        campaign.withdraw(51 ether);
    }

    function test_WithdrawRevertsOnInsolvency() public {
        vm.prank(alice);
        campaign.deposit(100 ether);
        deal(address(token), address(campaign), 40 ether);

        vm.expectRevert(abi.encodeWithSelector(Vault.Insolvency.selector, 39 ether, 99 ether));
        vm.prank(alice);
        campaign.withdraw(1 ether);
    }

    function test_WithdrawPreservesAllocatedYield() public {
        vm.prank(alice);
        campaign.deposit(100 ether);
        _fundYield(20 ether);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;
        campaign.allocateRewards(recipients_, _fullBps());

        vm.prank(alice);
        campaign.withdraw(100 ether);

        assertEq(campaign.allocatedYield(), 20 ether);
        assertEq(token.balanceOf(address(campaign)), 20 ether);

        uint256[] memory epochs = new uint256[](1);
        epochs[0] = campaign.currentEpoch();
        vm.prank(schoolA);
        campaign.claim(epochs);
        assertEq(token.balanceOf(schoolA), 20 ether);
    }

    function test_ClaimGaugeRewardsRevertsWhenEmpty() public {
        vm.expectRevert(Id20Interactions.NoGaugeRewards.selector);
        campaign.claimGaugeRewards();
    }

    function test_SystemsIsolatePrincipalAndYield() public {
        Campaign other = Campaign(factory.create(token, gauge, MAX_RECIPIENTS));

        vm.startPrank(alice);
        token.approve(address(other), type(uint256).max);
        other.deposit(10 ether);
        vm.stopPrank();

        token.mint(address(other), 5 ether);

        address[] memory recipients_ = new address[](1);
        recipients_[0] = schoolA;
        other.allocateRewards(recipients_, _fullBps());

        assertEq(campaign.unallocatedYield(), 0);
        assertEq(other.shareOf(other.currentEpoch(), schoolA), 5 ether);
    }
}
