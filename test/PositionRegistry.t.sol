// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

import {PositionRegistry} from "../src/PositionRegistry.sol";

contract PositionRegistryTest is Test {
    PositionRegistry internal registry;
    address internal vaultA = makeAddr("vaultA");
    address internal vaultB = makeAddr("vaultB");
    address internal alice = makeAddr("alice");

    function setUp() public {
        registry = new PositionRegistry(address(this));
        registry.registerSystem(vaultA);
    }

    function test_RegisterSystemOnlyFactoryOnce() public {
        vm.expectRevert(abi.encodeWithSelector(PositionRegistry.OnlyFactory.selector, alice));
        vm.prank(alice);
        registry.registerSystem(vaultB);

        registry.registerSystem(vaultB);
        vm.expectRevert(abi.encodeWithSelector(PositionRegistry.AlreadyRegistered.selector, vaultB));
        registry.registerSystem(vaultB);

        vm.expectRevert(PositionRegistry.ZeroAddress.selector);
        registry.registerSystem(address(0));
    }

    function test_MintAndReduceOnlyByOwningVault() public {
        vm.expectRevert(abi.encodeWithSelector(PositionRegistry.OnlySystem.selector, address(this)));
        registry.mint(alice, 1 ether);

        vm.prank(vaultA);
        uint256 tokenId = registry.mint(alice, 100 ether);
        assertEq(registry.amountOf(tokenId), 100 ether);
        assertEq(registry.vaultOf(tokenId), vaultA);

        registry.registerSystem(vaultB);
        vm.expectRevert(abi.encodeWithSelector(PositionRegistry.WrongVault.selector, vaultA, vaultB));
        vm.prank(vaultB);
        registry.reduceAmount(tokenId, 1 ether);

        vm.prank(vaultA);
        registry.reduceAmount(tokenId, 40 ether);
        assertEq(registry.amountOf(tokenId), 60 ether);

        vm.prank(vaultA);
        registry.reduceAmount(tokenId, 60 ether);
        vm.expectRevert();
        registry.ownerOf(tokenId);
    }

    function test_MintRejectsZeroToOrAmount() public {
        vm.prank(vaultA);
        vm.expectRevert(PositionRegistry.ZeroAddress.selector);
        registry.mint(address(0), 1 ether);

        vm.prank(vaultA);
        vm.expectRevert(PositionRegistry.ZeroAmount.selector);
        registry.mint(alice, 0);
    }
}
