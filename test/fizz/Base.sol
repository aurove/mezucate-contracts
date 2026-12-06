// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

import {Campaign} from "../../src/Campaign.sol";
import {CampaignFactory} from "../../src/CampaignFactory.sol";
import {IId20Gauge} from "../../src/interfaces/IId20Gauge.sol";
import {PositionRegistry} from "../../src/PositionRegistry.sol";
import {MockId20} from "../mocks/MockId20.sol";
import {MockId20Gauge} from "../mocks/MockId20Gauge.sol";

import {Actor} from "./Actor.sol";
import {Clamp} from "./utils/Clamp.sol";
import {DecimalPrinter} from "./utils/DecimalPrinter.sol";
import {Deployer} from "./utils/Deployer.sol";
import {vm} from "./utils/Hevm.sol";
import {Logger} from "./utils/Logger.sol";
import {Math} from "./utils/Math.sol";
import {StringUtils} from "./utils/StringUtils.sol";
import {EnumerableSet} from "./utils/EnumerableSet.sol";

/// @notice Base contract with state variables and setup functions
abstract contract Base is StringUtils, Clamp, Deployer, Math {
    using DecimalPrinter for uint256;
    using EnumerableSet for EnumerableSet.UintSet;
    using EnumerableSet for EnumerableSet.AddressSet;

    string[] internal ACTOR_LABELS = ["Alice", "Bob", "Charlie"];
    uint256 internal constant BLOCK_INTERVAL = 12 seconds;
    uint256 internal constant INITIAL_ETH_BALANCE = 1_000 ether;
    uint256 internal constant INITIAL_TOKEN_BALANCE = 10_000 ether;
    uint256 internal constant MAX_RECIPIENTS = 3;
    uint256 internal constant GAUGE_REWARD_SEED = 500 ether;

    // ―――――――――――――――――――――――――― Ghosts ――――――――――――――――――――――――――

    struct Ghosts {
        uint256 deposited;
        uint256 withdrawn;
        uint256 claimedYield;
        uint256 donated;
        uint256 gaugeClaimed;
        uint256 totalAllocated;
        uint256 positionsMinted;
        uint256 creatorClaimedYield;
    }

    Ghosts internal ghosts;
    /// @dev Prior ghost counters for monotonicity (GL-41).
    Ghosts internal lastGhosts;

    EnumerableSet.UintSet internal knownEpochs;
    EnumerableSet.AddressSet internal knownCampaigns;

    mapping(address => uint256) internal initialToken;
    mapping(address => uint256) internal allocatedTo;
    mapping(address => uint256) internal donatedBy;
    mapping(bytes32 => address) internal create2Creator;

    /// @dev Sticky previous values for variable-transition globals.
    uint256 internal lastSeenNextId;
    uint256 internal lastSeenCampaignsCount;
    mapping(uint256 => uint256) internal lastAmountOf;

    /// @dev Post-init latches for GL-24 (primary campaign).
    address internal latchedCreator;
    address internal latchedId20;
    address internal latchedRegistry;
    address internal latchedGauge;
    uint256 internal latchedMaxRecipients;

    // ―――――――――――――――――――――――――― Actors ――――――――――――――――――――――――――

    address[] internal actors;
    address internal actor;
    address internal admin;
    address internal creator;

    modifier asActor() virtual {
        vm.startPrank(actor);
        _;
        vm.stopPrank();
    }

    modifier asAdmin() virtual {
        vm.startPrank(admin);
        _;
        vm.stopPrank();
    }

    modifier asCreator() virtual {
        vm.startPrank(creator);
        _;
        vm.stopPrank();
    }

    // ―――――――――――――――――――――――― Contracts ―――――――――――――――――――――――――

    MockId20 public token;
    MockId20Gauge public gauge;
    CampaignFactory public factory;
    Campaign public campaign;
    PositionRegistry public registry;

    EnumerableSet.UintSet internal knownTokenIds;

    // ―――――――――――――――――――――――――― Setup ―――――――――――――――――――――――――――

    function setup() internal {
        vm.warp(1 weeks * 100);

        token = new MockId20();
        gauge = new MockId20Gauge(IERC20(address(token)));
        token.setRewardSink(address(gauge));

        factory = new CampaignFactory();
        registry = factory.registry();

        setupActors();

        // Alice (actors[0]) is the campaign creator so allocateRewards is reachable.
        creator = actors[0];
        vm.prank(creator);
        campaign = Campaign(factory.create(token, IId20Gauge(address(gauge)), MAX_RECIPIENTS));

        knownCampaigns.add(address(campaign));
        latchedCreator = campaign.creator();
        latchedId20 = address(campaign.id20());
        latchedRegistry = address(campaign.registry());
        latchedGauge = address(campaign.gauge());
        latchedMaxRecipients = campaign.maxRecipients();
        lastSeenNextId = registry.nextId();
        lastSeenCampaignsCount = factory.campaignsCount(address(token));

        for (uint256 i; i < actors.length; i++) {
            vm.prank(actors[i]);
            token.approve(address(campaign), type(uint256).max);
        }

        // Seed gauge claimable for the campaign so claimGaugeRewards can succeed.
        token.mint(address(this), GAUGE_REWARD_SEED);
        token.approve(address(gauge), GAUGE_REWARD_SEED);
        gauge.fundClaimable(address(campaign), GAUGE_REWARD_SEED);
    }

    function setupActors() internal {
        admin = address(this);
        vm.label(admin, "Admin");

        for (uint256 i; i < ACTOR_LABELS.length; i++) {
            address _actor = address(new Actor{value: INITIAL_ETH_BALANCE}());
            actors.push(_actor);
            vm.label(_actor, ACTOR_LABELS[i]);
            token.mint(_actor, INITIAL_TOKEN_BALANCE);
            initialToken[_actor] = INITIAL_TOKEN_BALANCE;
        }
        actor = actors[0];
    }

    // ――――――――――――――――――――――――― Helpers ――――――――――――――――――――――――――

    function setCurrentActor(uint256 entropy) public {
        actor = actors[entropy % actors.length];
    }

    function toActor(address addy) internal view returns (address) {
        return actors[uint256(uint160(addy)) % actors.length];
    }

    function toActorNotCurrent(address addy) internal view returns (address) {
        address _actor = actors[uint256(uint160(addy)) % actors.length];
        if (_actor == actor) {
            _actor = actors[(uint256(uint160(addy)) + 1) % actors.length];
        }
        return _actor;
    }

    function sumActorsBalances() internal view returns (uint256 sumOfBalances) {
        for (uint256 i; i < actors.length; i++) {
            sumOfBalances += actors[i].balance;
        }
    }

    function sumActorsERC20Balances(address _token) internal view returns (uint256 sumOfBalances) {
        for (uint256 i; i < actors.length; i++) {
            bytes memory data = abi.encodeWithSignature("balanceOf(address)", actors[i]);
            (bool success, bytes memory result) = _token.staticcall(data);
            require(success, "sumActorsERC20Balances: failed to get balance");
            sumOfBalances += abi.decode(result, (uint256));
        }
    }

    function skipBlocks(uint256 blocks) internal {
        vm.roll(block.number + blocks);
        vm.warp(block.timestamp + blocks * BLOCK_INTERVAL);
    }

    function skipTime(uint256 time) internal {
        uint256 blocks = (time + BLOCK_INTERVAL - 1) / BLOCK_INTERVAL;
        vm.roll(block.number + blocks);
        vm.warp(block.timestamp + time);
    }

    function _trackTokenId(uint256 tokenId) internal {
        knownTokenIds.add(tokenId);
    }

    function _forgetTokenId(uint256 tokenId) internal {
        knownTokenIds.remove(tokenId);
    }

    function _pickOwnedTokenId(uint256 entropy) internal view returns (uint256 tokenId, bool found) {
        uint256 len = knownTokenIds.length();
        if (len == 0) return (0, false);
        uint256 start = entropy % len;
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at((start + i) % len);
            if (IERC721(address(registry)).ownerOf(id) == actor) {
                return (id, true);
            }
        }
        return (0, false);
    }

    function _actorOwnedPrincipal(address who) internal view returns (uint256 total) {
        uint256 len = knownTokenIds.length();
        for (uint256 i; i < len; i++) {
            uint256 id = knownTokenIds.at(i);
            if (IERC721(address(registry)).ownerOf(id) == who) {
                total += registry.amountOf(id);
            }
        }
    }

    function _tokenExists(uint256 tokenId) internal view returns (bool) {
        (bool ok,) = address(registry).staticcall(abi.encodeWithSignature("ownerOf(uint256)", tokenId));
        return ok;
    }

    /// @dev Mirror Campaign.allocateRewards credit math (index 0 gets remainder).
    function _expectedAllocationCredits(
        address[] memory recipients,
        uint256[] memory amounts,
        uint256 available
    ) internal pure returns (uint256[] memory credits) {
        uint256 length = recipients.length;
        credits = new uint256[](length);
        if (length == 0 || available == 0) return credits;

        uint256 distributed;
        for (uint256 i = length - 1; i != 0; --i) {
            uint256 remaining = available - distributed;
            uint256 share = amounts[i];
            if (share > remaining) share = remaining;
            credits[i] = share;
            distributed += share;
        }
        credits[0] = available - distributed;
    }
}
