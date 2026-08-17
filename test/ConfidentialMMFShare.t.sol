// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {FhevmTest} from "forge-fhevm/FhevmTest.sol";
import {euint64, externalEuint64} from "encrypted-types/EncryptedTypes.sol";
import {IdentityRegistry} from "../src/identity/IdentityRegistry.sol";
import {ConfidentialMMFShare} from "../src/ConfidentialMMFShare.sol";

contract ConfidentialMMFShareTest is FhevmTest {
    uint16 internal constant COUNTRY_US = 840;
    uint16 internal constant COUNTRY_FR = 250;
    uint64 internal constant MAX_HOLDING = 100;

    IdentityRegistry internal registry;
    ConfidentialMMFShare internal token;
    address internal tokenAddress;

    Account internal issuer;
    Account internal auditor;
    Account internal alice;
    Account internal bob;
    Account internal carol;

    function setUp() public override {
        super.setUp();

        issuer = makeAccount("issuer");
        auditor = makeAccount("auditor");
        alice = makeAccount("alice");
        bob = makeAccount("bob");
        carol = makeAccount("carol");

        registry = new IdentityRegistry(issuer.addr);
        token = new ConfidentialMMFShare(issuer.addr, address(registry), auditor.addr, MAX_HOLDING);
        tokenAddress = address(token);

        vm.startPrank(issuer.addr);
        registry.registerIdentity(alice.addr, COUNTRY_US);
        registry.registerIdentity(bob.addr, COUNTRY_US);
        token.setCountryAllowed(COUNTRY_US, true);
        vm.stopPrank();
    }

    function userDecryptAs(uint256 userPk, bytes32 handle) internal returns (uint256) {
        bytes memory sig = signUserDecrypt(userPk, tokenAddress);
        return userDecrypt(handle, vm.addr(userPk), tokenAddress, sig);
    }

    function encryptFor(Account memory user, uint64 value) internal returns (externalEuint64, bytes memory) {
        return encryptUint64(value, user.addr, tokenAddress);
    }

    function mintTo(address to, uint64 amount) internal {
        (externalEuint64 handle, bytes memory proof) = encryptUint64(amount, issuer.addr, tokenAddress);
        vm.prank(issuer.addr);
        token.mint(to, handle, proof);
    }

    function balanceOf(address holder, uint256 viewerPk) internal returns (uint256) {
        return userDecryptAs(viewerPk, euint64.unwrap(token.confidentialBalanceOf(holder)));
    }

    function test_unverifiedReceiverReverts() public {
        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(ConfidentialMMFShare.IdentityUnverified.selector, carol.addr));
        token.confidentialTransfer(carol.addr, amount, proof);
    }

    function test_disallowedCountryReverts() public {
        vm.prank(issuer.addr);
        registry.registerIdentity(carol.addr, COUNTRY_FR);

        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(ConfidentialMMFShare.CountryNotAllowed.selector, COUNTRY_FR));
        token.confidentialTransfer(carol.addr, amount, proof);
    }

    function test_frozenWalletCannotReceive() public {
        vm.prank(issuer.addr);
        token.setAddressFrozen(bob.addr, true);

        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(ConfidentialMMFShare.FrozenWallet.selector, bob.addr));
        token.confidentialTransfer(bob.addr, amount, proof);
    }

    function test_verifiedInvestorsCanMoveEncryptedAmount() public {
        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 15);
        vm.prank(alice.addr);
        token.confidentialTransfer(bob.addr, amount, proof);

        assertEq(balanceOf(alice.addr, alice.key), 25);
        assertEq(balanceOf(bob.addr, bob.key), 15);
        assertEq(balanceOf(alice.addr, auditor.key), 25);
        assertEq(balanceOf(bob.addr, auditor.key), 15);
    }

    function test_overCapTransferMovesZeroWithoutLeakingViaRevert() public {
        mintTo(alice.addr, 80);
        mintTo(bob.addr, 80);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 30);
        vm.prank(alice.addr);
        token.confidentialTransfer(bob.addr, amount, proof);

        // 80 + 30 would exceed 100, so the encrypted cap zeros the move.
        assertEq(balanceOf(alice.addr, alice.key), 80);
        assertEq(balanceOf(bob.addr, bob.key), 80);
    }

    function test_transferAtCapSucceeds() public {
        mintTo(alice.addr, 40);
        mintTo(bob.addr, 80);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 20);
        vm.prank(alice.addr);
        token.confidentialTransfer(bob.addr, amount, proof);

        assertEq(balanceOf(alice.addr, alice.key), 20);
        assertEq(balanceOf(bob.addr, bob.key), 100);
    }

    function test_mintOverCapIsZeroed() public {
        mintTo(alice.addr, 80);
        mintTo(alice.addr, 50);

        assertEq(balanceOf(alice.addr, alice.key), 80);
    }

    function test_auditorHasAclAndStrangerDoesNot() public {
        mintTo(alice.addr, 40);

        bytes32 handle = euint64.unwrap(token.confidentialBalanceOf(alice.addr));
        assertTrue(_acl.persistAllowed(handle, alice.addr));
        assertTrue(_acl.persistAllowed(handle, auditor.addr));
        assertTrue(_acl.persistAllowed(handle, tokenAddress));
        assertFalse(_acl.persistAllowed(handle, bob.addr));
    }

    function test_issuerCanBurn() public {
        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptUint64(10, issuer.addr, tokenAddress);
        vm.prank(issuer.addr);
        token.burn(alice.addr, amount, proof);

        assertEq(balanceOf(alice.addr, alice.key), 30);
    }

    function test_pausedBlocksTransfers() public {
        mintTo(alice.addr, 40);
        vm.prank(issuer.addr);
        token.pause();

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert();
        token.confidentialTransfer(bob.addr, amount, proof);
    }

    function test_frozenSenderCannotTransfer() public {
        mintTo(alice.addr, 40);

        vm.prank(issuer.addr);
        token.setAddressFrozen(alice.addr, true);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(ConfidentialMMFShare.FrozenWallet.selector, alice.addr));
        token.confidentialTransfer(bob.addr, amount, proof);
    }

    function test_mintToUnverifiedReverts() public {
        (externalEuint64 handle, bytes memory proof) = encryptUint64(40, issuer.addr, tokenAddress);
        vm.prank(issuer.addr);
        vm.expectRevert(abi.encodeWithSelector(ConfidentialMMFShare.IdentityUnverified.selector, carol.addr));
        token.mint(carol.addr, handle, proof);
    }

    function test_auditorHasAclOnSupplyAndTransferredAmount() public {
        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 15);
        vm.prank(alice.addr);
        euint64 transferred = token.confidentialTransfer(bob.addr, amount, proof);

        bytes32 supplyHandle = euint64.unwrap(token.confidentialTotalSupply());
        bytes32 transferredHandle = euint64.unwrap(transferred);

        assertTrue(_acl.persistAllowed(supplyHandle, auditor.addr));
        assertTrue(_acl.persistAllowed(transferredHandle, auditor.addr));
        assertFalse(_acl.persistAllowed(supplyHandle, bob.addr));
        assertFalse(_acl.persistAllowed(transferredHandle, carol.addr));
    }

    function test_requestDiscloseEncryptedAmountReverts() public {
        mintTo(alice.addr, 40);
        euint64 balance = token.confidentialBalanceOf(alice.addr);

        vm.prank(alice.addr);
        vm.expectRevert(ConfidentialMMFShare.PublicDiscloseDisabled.selector);
        token.requestDiscloseEncryptedAmount(balance);
    }

    function test_confidentialTransferAndCallReverts() public {
        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(ConfidentialMMFShare.CallbacksDisabled.selector);
        token.confidentialTransferAndCall(bob.addr, amount, proof, "");
    }

    function test_setMaxHoldingToZeroReverts() public {
        vm.prank(issuer.addr);
        vm.expectRevert(ConfidentialMMFShare.InvalidMaxHolding.selector);
        token.setMaxHoldingPerInvestor(0);
    }

    function test_constructorRejectsZeroMaxHolding() public {
        vm.expectRevert(ConfidentialMMFShare.InvalidMaxHolding.selector);
        new ConfidentialMMFShare(issuer.addr, address(registry), auditor.addr, 0);
    }
}
