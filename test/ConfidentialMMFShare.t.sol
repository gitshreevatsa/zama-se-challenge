// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {FhevmTest} from "forge-fhevm/FhevmTest.sol";
import {euint64, externalEuint64} from "encrypted-types/EncryptedTypes.sol";
import {ConfidentialMMFBalanceCapModule} from "../src/ConfidentialMMFBalanceCapModule.sol";
import {ERC7984Restricted} from "@openzeppelin/confidential-contracts/token/ERC7984/extensions/ERC7984Restricted.sol";
import {IdentityRegistry} from "../src/identity/IdentityRegistry.sol";
import {IdentityGateHookModule} from "../src/identity/IdentityGateHookModule.sol";
import {ConfidentialMMFShare} from "../src/ConfidentialMMFShare.sol";

contract ConfidentialMMFShareTest is FhevmTest {
    uint16 internal constant COUNTRY_US = 840;
    uint16 internal constant COUNTRY_FR = 250;
    uint64 internal constant MAX_HOLDING = 100;

    IdentityRegistry internal registry;
    IdentityGateHookModule internal identityModule;
    ConfidentialMMFBalanceCapModule internal capModule;
    ConfidentialMMFShare internal token;
    address internal tokenAddress;

    Account internal admin;
    Account internal auditor;
    Account internal alice;
    Account internal bob;
    Account internal carol;

    function setUp() public override {
        super.setUp();

        admin = makeAccount("admin");
        auditor = makeAccount("auditor");
        alice = makeAccount("alice");
        bob = makeAccount("bob");
        carol = makeAccount("carol");

        registry = new IdentityRegistry(admin.addr);
        identityModule = new IdentityGateHookModule();
        capModule = new ConfidentialMMFBalanceCapModule();
        token = new ConfidentialMMFShare(admin.addr, auditor.addr);
        tokenAddress = address(token);

        vm.startPrank(admin.addr);
        token.addAgent(admin.addr);
        token.installModule(address(identityModule), abi.encode(address(registry)));

        registry.registerIdentity(alice.addr, COUNTRY_US);
        registry.registerIdentity(bob.addr, COUNTRY_US);
        identityModule.setCountryAllowed(tokenAddress, COUNTRY_US, true);

        // The token calls the module's onInstall, so from the module's perspective msg.sender is the
        // token, not the EOA broadcasting the outer tx. The proof's user context must match that.
        (externalEuint64 capHandle, bytes memory capProof) =
            encryptUint64(MAX_HOLDING, tokenAddress, address(capModule));
        token.installModule(address(capModule), abi.encode(capHandle, capProof));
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
        (externalEuint64 handle, bytes memory proof) = encryptUint64(amount, admin.addr, tokenAddress);
        vm.prank(admin.addr);
        token.confidentialMint(to, handle, proof);
    }

    function balanceOf(address holder, uint256 viewerPk) internal returns (uint256) {
        return userDecryptAs(viewerPk, euint64.unwrap(token.confidentialBalanceOf(holder)));
    }

    // -------------------------------------------------------------------------
    // Identity gate (IdentityGateHookModule)
    // -------------------------------------------------------------------------

    function test_unverifiedReceiverReverts() public {
        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(IdentityGateHookModule.IdentityUnverified.selector, carol.addr));
        token.confidentialTransfer(carol.addr, amount, proof);
    }

    function test_disallowedCountryReverts() public {
        vm.prank(admin.addr);
        registry.registerIdentity(carol.addr, COUNTRY_FR);

        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(IdentityGateHookModule.CountryNotAllowed.selector, COUNTRY_FR));
        token.confidentialTransfer(carol.addr, amount, proof);
    }

    function test_mintToUnverifiedReverts() public {
        (externalEuint64 handle, bytes memory proof) = encryptUint64(40, admin.addr, tokenAddress);
        vm.prank(admin.addr);
        vm.expectRevert(abi.encodeWithSelector(IdentityGateHookModule.IdentityUnverified.selector, carol.addr));
        token.confidentialMint(carol.addr, handle, proof);
    }

    // -------------------------------------------------------------------------
    // Blocklist (ERC7984Restricted, inherited via ERC7984Rwa)
    // -------------------------------------------------------------------------

    function test_blockedReceiverCannotReceive() public {
        vm.prank(admin.addr);
        token.blockUser(bob.addr);

        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(ERC7984Restricted.UserRestricted.selector, bob.addr));
        token.confidentialTransfer(bob.addr, amount, proof);
    }

    function test_blockedSenderCannotTransfer() public {
        mintTo(alice.addr, 40);

        vm.prank(admin.addr);
        token.blockUser(alice.addr);

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(ERC7984Restricted.UserRestricted.selector, alice.addr));
        token.confidentialTransfer(bob.addr, amount, proof);
    }

    function test_unblockRestoresTransfers() public {
        mintTo(alice.addr, 40);

        vm.startPrank(admin.addr);
        token.blockUser(alice.addr);
        token.unblockUser(alice.addr);
        vm.stopPrank();

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        token.confidentialTransfer(bob.addr, amount, proof);

        assertEq(balanceOf(bob.addr, bob.key), 10);
    }

    // -------------------------------------------------------------------------
    // Encrypted holding cap (ConfidentialMMFBalanceCapModule / OZ's ERC7984BalanceCapHookModule)
    // -------------------------------------------------------------------------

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

    // -------------------------------------------------------------------------
    // Named auditor ACL
    // -------------------------------------------------------------------------

    function test_auditorHasAclAndStrangerDoesNot() public {
        mintTo(alice.addr, 40);

        bytes32 handle = euint64.unwrap(token.confidentialBalanceOf(alice.addr));
        assertTrue(_acl.persistAllowed(handle, alice.addr));
        assertTrue(_acl.persistAllowed(handle, auditor.addr));
        assertTrue(_acl.persistAllowed(handle, tokenAddress));
        assertFalse(_acl.persistAllowed(handle, bob.addr));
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

    // -------------------------------------------------------------------------
    // Agent operations: mint, burn, pause, force transfer, recovery
    // -------------------------------------------------------------------------

    function test_agentCanBurn() public {
        mintTo(alice.addr, 40);

        (externalEuint64 amount, bytes memory proof) = encryptUint64(10, admin.addr, tokenAddress);
        vm.prank(admin.addr);
        token.confidentialBurn(alice.addr, amount, proof);

        assertEq(balanceOf(alice.addr, alice.key), 30);
    }

    function test_pausedBlocksTransfers() public {
        mintTo(alice.addr, 40);
        vm.prank(admin.addr);
        token.pause();

        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert();
        token.confidentialTransfer(bob.addr, amount, proof);
    }

    function test_forceTransferMovesFundsFromBlockedAccount() public {
        mintTo(alice.addr, 40);

        vm.startPrank(admin.addr);
        token.blockUser(alice.addr);

        // A normal transfer from a blocked account still reverts...
        vm.stopPrank();
        (externalEuint64 amount, bytes memory proof) = encryptFor(alice, 10);
        vm.prank(alice.addr);
        vm.expectRevert(abi.encodeWithSelector(ERC7984Restricted.UserRestricted.selector, alice.addr));
        token.confidentialTransfer(bob.addr, amount, proof);

        // ...but the agent can still force it, unlike a normal transfer.
        (externalEuint64 forceAmount, bytes memory forceProof) = encryptUint64(10, admin.addr, tokenAddress);
        vm.prank(admin.addr);
        token.forceConfidentialTransferFrom(alice.addr, bob.addr, forceAmount, forceProof);

        assertEq(balanceOf(alice.addr, alice.key), 30);
        assertEq(balanceOf(bob.addr, bob.key), 10);
    }

    function test_recoverAddressMovesBalanceToNewWallet() public {
        mintTo(alice.addr, 40);

        Account memory aliceNewWallet = makeAccount("aliceNewWallet");
        vm.prank(admin.addr);
        registry.registerIdentity(aliceNewWallet.addr, COUNTRY_US);

        vm.prank(admin.addr);
        token.recoverAddress(alice.addr, aliceNewWallet.addr);

        assertEq(balanceOf(aliceNewWallet.addr, aliceNewWallet.key), 40);
    }

    // -------------------------------------------------------------------------
    // Disabled ERC-7984 entrypoints
    // -------------------------------------------------------------------------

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
}
