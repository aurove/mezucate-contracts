// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {Test} from "forge-std/Test.sol";

import {IPositionRegistry} from "../src/interfaces/IPositionRegistry.sol";
import {PositionRegistry} from "../src/PositionRegistry.sol";
import {Vault} from "../src/interfaces/Vault.sol";
import {VaultHarness} from "./harness/VaultHarness.sol";
import {FeeOnTransferERC20} from "./mocks/FeeOnTransferERC20.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract VaultTest is Test {
    MockERC20 internal token;
    PositionRegistry internal registry;
    VaultHarness internal vault;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        token = new MockERC20();
        // This test contract acts as the factory for registry registration.
        registry = new PositionRegistry(address(this));
        vault = new VaultHarness();
        vault.setAsset(token);
        vault.setRegistry(registry);
        registry.registerCampaign(address(vault));

        token.mint(alice, 1_000 ether);
        token.mint(bob, 1_000 ether);

        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        token.approve(address(vault), type(uint256).max);
    }

    function test_SetAssetAndRegistryRejectZero() public {
        VaultHarness fresh = new VaultHarness();
        vm.expectRevert(Vault.ZeroAddress.selector);
        fresh.setAsset(IERC20(address(0)));

        vm.expectRevert(Vault.ZeroAddress.selector);
        fresh.setRegistry(IPositionRegistry(address(0)));

        fresh.setAsset(token);
        fresh.setRegistry(registry);
        assertEq(address(fresh.asset()), address(token));
        assertEq(address(fresh.registry()), address(registry));
    }

    function test_DepositMintsPositionNft() public {
        vm.prank(alice);
        uint256 tokenId = vault.deposit(100 ether);

        assertEq(tokenId, 1);
        assertEq(IERC721(address(registry)).ownerOf(tokenId), alice);
        assertEq(registry.amountOf(tokenId), 100 ether);
        assertEq(registry.vaultOf(tokenId), address(vault));
        assertEq(vault.totalPrincipal(), 100 ether);
        assertEq(token.balanceOf(address(vault)), 100 ether);
        assertEq(vault.accruedYield(), 0);
    }

    function test_WithdrawReturnsPrincipalAndLeavesSurplus() public {
        vm.prank(alice);
        uint256 tokenId = vault.deposit(100 ether);
        token.mint(address(vault), 25 ether);

        vm.prank(alice);
        vault.withdraw(tokenId, 60 ether);

        assertEq(token.balanceOf(alice), 1_000 ether - 100 ether + 60 ether);
        assertEq(registry.amountOf(tokenId), 40 ether);
        assertEq(vault.totalPrincipal(), 40 ether);
        assertEq(vault.accruedYield(), 25 ether);
    }

    function test_FullWithdrawBurnsPosition() public {
        vm.prank(alice);
        uint256 tokenId = vault.deposit(50 ether);

        vm.prank(alice);
        vault.withdraw(tokenId, 50 ether);

        assertEq(vault.totalPrincipal(), 0);
        vm.expectRevert();
        registry.ownerOf(tokenId);
    }

    function test_DepositAndWithdrawRejectZeroAndUnauthorized() public {
        vm.expectRevert(Vault.ZeroAmount.selector);
        vm.prank(alice);
        vault.deposit(0);

        vm.prank(alice);
        uint256 tokenId = vault.deposit(50 ether);

        vm.expectRevert(Vault.ZeroAmount.selector);
        vm.prank(alice);
        vault.withdraw(tokenId, 0);

        vm.expectRevert(abi.encodeWithSelector(Vault.NotPositionOwner.selector, tokenId, bob));
        vm.prank(bob);
        vault.withdraw(tokenId, 1 ether);

        vm.expectRevert(
            abi.encodeWithSelector(
                PositionRegistry.InsufficientAmount.selector, tokenId, 50 ether, 51 ether
            )
        );
        vm.prank(alice);
        vault.withdraw(tokenId, 51 ether);
    }

    function test_WithdrawRevertsOnInsolvency() public {
        vm.prank(alice);
        uint256 tokenId = vault.deposit(100 ether);
        deal(address(token), address(vault), 40 ether);

        vm.expectRevert(abi.encodeWithSelector(Vault.Insolvency.selector, 39 ether, 99 ether));
        vm.prank(alice);
        vault.withdraw(tokenId, 1 ether);
    }

    function test_WithdrawRespectsReservedFloor() public {
        vm.prank(alice);
        uint256 tokenId = vault.deposit(100 ether);
        token.mint(address(vault), 20 ether);
        vault.setReserved(20 ether);

        vm.prank(alice);
        vault.withdraw(tokenId, 100 ether);

        assertEq(token.balanceOf(address(vault)), 20 ether);
        assertEq(vault.accruedYield(), 20 ether);

        deal(address(token), address(vault), 10 ether);
        vm.prank(alice);
        uint256 tokenId2 = vault.deposit(10 ether);
        vault.setReserved(15 ether);
        vm.expectRevert(abi.encodeWithSelector(Vault.Insolvency.selector, 15 ether, 5 ether));
        vm.prank(alice);
        vault.withdraw(tokenId2, 5 ether);
    }

    function test_TransferredPositionCanBeWithdrawnByNewOwner() public {
        vm.prank(alice);
        uint256 tokenId = vault.deposit(80 ether);

        vm.prank(alice);
        IERC721(address(registry)).transferFrom(alice, bob, tokenId);

        vm.prank(bob);
        vault.withdraw(tokenId, 30 ether);

        assertEq(registry.amountOf(tokenId), 50 ether);
        assertEq(token.balanceOf(bob), 1_000 ether + 30 ether);
        assertEq(vault.totalPrincipal(), 50 ether);
    }

    function test_TransferAssetMovesErc20() public {
        token.mint(address(vault), 7 ether);
        vault.transferAsset(bob, 7 ether);
        assertEq(token.balanceOf(bob), 1_000 ether + 7 ether);
        assertEq(token.balanceOf(address(vault)), 0);
    }

    function test_DonateCreditsReceivedSurplusWithoutMintingPrincipal() public {
        token.mint(alice, 40 ether);
        vm.prank(alice);
        token.approve(address(vault), 40 ether);

        vm.prank(alice);
        uint256 received = vault.donate(40 ether);

        assertEq(received, 40 ether);
        assertEq(token.balanceOf(address(vault)), 40 ether);
        assertEq(vault.totalPrincipal(), 0);
        assertEq(vault.accruedYield(), 40 ether);
    }

    function test_DonateRejectsZero() public {
        vm.expectRevert(Vault.ZeroAmount.selector);
        vm.prank(alice);
        vault.donate(0);
    }

    function test_DepositAndDonateCreditFeeOnTransferReceipts() public {
        FeeOnTransferERC20 feeToken = new FeeOnTransferERC20(1_000); // 10%
        VaultHarness feeVault = new VaultHarness();
        feeVault.setAsset(feeToken);
        feeVault.setRegistry(registry);
        registry.registerCampaign(address(feeVault));

        feeToken.mint(alice, 200 ether);
        vm.prank(alice);
        feeToken.approve(address(feeVault), type(uint256).max);

        vm.prank(alice);
        uint256 tokenId = feeVault.deposit(100 ether);

        // 10% fee: vault receives 90, principal books 90.
        assertEq(feeToken.balanceOf(address(feeVault)), 90 ether);
        assertEq(registry.amountOf(tokenId), 90 ether);
        assertEq(feeVault.totalPrincipal(), 90 ether);
        assertEq(feeVault.accruedYield(), 0);

        vm.prank(alice);
        uint256 donated = feeVault.donate(100 ether);

        assertEq(donated, 90 ether);
        assertEq(feeToken.balanceOf(address(feeVault)), 180 ether);
        assertEq(feeVault.totalPrincipal(), 90 ether);
        assertEq(feeVault.accruedYield(), 90 ether);

        vm.prank(alice);
        feeVault.withdraw(tokenId, 90 ether);
        assertEq(feeVault.totalPrincipal(), 0);
        assertEq(feeToken.balanceOf(address(feeVault)), 90 ether);
    }

    function test_DonateRevertsWhenFeeConsumesEntireTransfer() public {
        FeeOnTransferERC20 feeToken = new FeeOnTransferERC20(10_000); // 100%
        VaultHarness feeVault = new VaultHarness();
        feeVault.setAsset(feeToken);
        feeVault.setRegistry(registry);
        registry.registerCampaign(address(feeVault));

        feeToken.mint(alice, 10 ether);
        vm.prank(alice);
        feeToken.approve(address(feeVault), 10 ether);

        vm.expectRevert(Vault.ZeroAmount.selector);
        vm.prank(alice);
        feeVault.donate(10 ether);
    }
}
