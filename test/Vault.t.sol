// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Test} from "forge-std/Test.sol";

import {Vault} from "../src/interfaces/Vault.sol";
import {VaultHarness} from "./harness/VaultHarness.sol";
import {MockId20} from "./mocks/MockId20.sol";

contract VaultTest is Test {
    MockId20 internal token;
    VaultHarness internal vault;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        token = new MockId20();
        vault = new VaultHarness();
        vault.setId20(token);

        token.mint(alice, 1_000 ether);
        token.mint(bob, 1_000 ether);

        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        token.approve(address(vault), type(uint256).max);
    }

    function test_SetId20RejectsZeroAndCreditsAsset() public {
        VaultHarness fresh = new VaultHarness();
        vm.expectRevert(Vault.ZeroAddress.selector);
        fresh.setId20(IERC20(address(0)));

        fresh.setId20(token);
        assertEq(address(fresh.id20()), address(token));
    }

    function test_DepositCreditsPrincipal() public {
        vm.prank(alice);
        vault.deposit(100 ether);

        assertEq(vault.principalOf(alice), 100 ether);
        assertEq(vault.totalPrincipal(), 100 ether);
        assertEq(token.balanceOf(address(vault)), 100 ether);
        assertEq(vault.accruedYield(), 0);
    }

    function test_WithdrawReturnsPrincipalAndLeavesSurplus() public {
        vm.prank(alice);
        vault.deposit(100 ether);
        token.mint(address(vault), 25 ether);

        vm.prank(alice);
        vault.withdraw(60 ether);

        assertEq(token.balanceOf(alice), 1_000 ether - 100 ether + 60 ether);
        assertEq(vault.principalOf(alice), 40 ether);
        assertEq(vault.totalPrincipal(), 40 ether);
        assertEq(vault.accruedYield(), 25 ether);
    }

    function test_DepositAndWithdrawRejectZeroAndOverdraw() public {
        vm.expectRevert(Vault.ZeroAmount.selector);
        vm.prank(alice);
        vault.deposit(0);

        vm.prank(alice);
        vault.deposit(50 ether);

        vm.expectRevert(Vault.ZeroAmount.selector);
        vm.prank(alice);
        vault.withdraw(0);

        vm.expectRevert(
            abi.encodeWithSelector(Vault.InsufficientPrincipal.selector, bob, 0, 1 ether)
        );
        vm.prank(bob);
        vault.withdraw(1 ether);

        vm.expectRevert(
            abi.encodeWithSelector(
                Vault.InsufficientPrincipal.selector, alice, 50 ether, 51 ether
            )
        );
        vm.prank(alice);
        vault.withdraw(51 ether);
    }

    function test_WithdrawRevertsOnInsolvency() public {
        vm.prank(alice);
        vault.deposit(100 ether);
        deal(address(token), address(vault), 40 ether);

        vm.expectRevert(abi.encodeWithSelector(Vault.Insolvency.selector, 39 ether, 99 ether));
        vm.prank(alice);
        vault.withdraw(1 ether);
    }

    function test_WithdrawRespectsReservedFloor() public {
        vm.prank(alice);
        vault.deposit(100 ether);
        token.mint(address(vault), 20 ether);
        vault.setReserved(20 ether);

        vm.prank(alice);
        vault.withdraw(100 ether);

        assertEq(token.balanceOf(address(vault)), 20 ether);
        assertEq(vault.accruedYield(), 20 ether);

        // Draining below reserved floor reverts.
        // balance 10 + deposit 10 → 20; principal 10; reserved 15 → floor 25.
        deal(address(token), address(vault), 10 ether);
        vm.prank(alice);
        vault.deposit(10 ether);
        vault.setReserved(15 ether);
        // After withdrawing 5: balance 15, principal 5, floor 20 → insolvency.
        vm.expectRevert(abi.encodeWithSelector(Vault.Insolvency.selector, 15 ether, 5 ether));
        vm.prank(alice);
        vault.withdraw(5 ether);
    }

    function test_TransferAssetMovesId20() public {
        token.mint(address(vault), 7 ether);
        vault.transferAsset(bob, 7 ether);
        assertEq(token.balanceOf(bob), 1_000 ether + 7 ether);
        assertEq(token.balanceOf(address(vault)), 0);
    }
}
