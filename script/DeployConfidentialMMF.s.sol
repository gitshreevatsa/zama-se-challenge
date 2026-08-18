// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Script, console} from "forge-std/Script.sol";
import {IdentityRegistry} from "../src/identity/IdentityRegistry.sol";
import {IdentityGateHookModule} from "../src/identity/IdentityGateHookModule.sol";
import {ConfidentialMMFBalanceCapModule} from "../src/ConfidentialMMFBalanceCapModule.sol";
import {ConfidentialMMFShare} from "../src/ConfidentialMMFShare.sol";

/// @notice Deploys the identity registry, the identity gate and balance-cap hook modules, and the
///         confidential MMF share token, then installs the identity gate.
/// @dev For a local FHEVM stack, run forge-fhevm's `./deploy-local.sh` first so host
///      contracts exist at the addresses `ZamaEthereumConfig` expects.
///
///      The balance-cap module is deployed here but NOT installed: it takes its initial cap as an
///      `externalEuint64` with an input proof, a real encrypted input the Zama SDK produces off-chain
///      against the live coprocessor. A `forge script` broadcast has no such input to give it. Install
///      it in a follow-up transaction once that input exists:
///      `token.installModule(address(balanceCapModule), abi.encode(encryptedCap, proof))`.
contract DeployConfidentialMMF is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address auditor = vm.envOr("AUDITOR_ADDRESS", address(0));

        vm.startBroadcast(pk);
        address admin = vm.addr(pk);

        IdentityRegistry registry = new IdentityRegistry(admin);
        IdentityGateHookModule identityModule = new IdentityGateHookModule();
        ConfidentialMMFBalanceCapModule balanceCapModule = new ConfidentialMMFBalanceCapModule();
        ConfidentialMMFShare token = new ConfidentialMMFShare(admin, auditor);

        token.installModule(address(identityModule), abi.encode(address(registry)));

        // ERC7984Rwa's constructor only grants DEFAULT_ADMIN_ROLE. Mint, burn, pause, and block are
        // AGENT_ROLE actions, so the deployer needs the agent role too if it is meant to run ops.
        token.addAgent(admin);

        console.log("IdentityRegistry", address(registry));
        console.log("IdentityGateHookModule", address(identityModule));
        console.log("ConfidentialMMFBalanceCapModule (deployed, not installed)", address(balanceCapModule));
        console.log("ConfidentialMMFShare", address(token));
        console.log("admin", admin);
        console.log("auditor", auditor);
        vm.stopBroadcast();
    }
}
