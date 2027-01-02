// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

import {vm} from "../utils/Hevm.sol";
import {Properties} from "../Properties.sol";

/// @notice Secondary NFT transfer flow (moves withdraw rights between actors).
abstract contract PositionRegistryHandler is Properties {
    // ――――――――――――――――――――――――― Clamped ――――――――――――――――――――――――――

    function positionRegistry_secondary(
        uint8 selector,
        uint256 actorSeed,
        uint256 entropy,
        address toSeed
    ) public {
        selector = uint8(selector % 1);
        if (selector == 0) {
            setCurrentActor(actorSeed);
            (uint256 tokenId, bool found) = _pickOwnedTokenId(entropy);
            if (!found) return;
            address to = toActorNotCurrent(toSeed);
            _positionRegistry_transferFrom(actor, to, tokenId);
        }
    }

    // ―――――――――――――――――――――――― Unclamped ―――――――――――――――――――――――――

    function _positionRegistry_transferFrom(address from, address to, uint256 tokenId) internal {
        snapshotTokenId = tokenId;
        snapshotBefore();
        vm.prank(from);
        IERC721(address(registry)).transferFrom(from, to, tokenId);
        snapshotAfter();

        property_nftTransferPreservesPrincipal(to);
        property_nftTransferMovesWithdrawRights(from, to, tokenId);
        property_allocatedYieldDirection(0);
    }
}
