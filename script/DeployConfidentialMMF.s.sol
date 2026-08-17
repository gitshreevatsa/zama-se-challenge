// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Script, console} from "forge-std/Script.sol";
import {IdentityRegistry} from "../src/identity/IdentityRegistry.sol";
import {ConfidentialMMFShare} from "../src/ConfidentialMMFShare.sol";

/// @notice Deploys the identity registry and confidential MMF share token.
/// @dev For a local FHEVM stack, run forge-fhevm's `./deploy-local.sh` first so host
///      contracts exist at the addresses `ZamaEthereumConfig` expects.
contract DeployConfidentialMMF is Script {
    uint64 internal constant DEFAULT_MAX_HOLDING = 1_000_000e6;

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address auditor = vm.envOr("AUDITOR_ADDRESS", address(0));
        uint64 maxHolding = uint64(vm.envOr("MAX_HOLDING_PER_INVESTOR", uint256(DEFAULT_MAX_HOLDING)));

        vm.startBroadcast(pk);
        address issuer = vm.addr(pk);

        IdentityRegistry registry = new IdentityRegistry(issuer);
        ConfidentialMMFShare token = new ConfidentialMMFShare(issuer, address(registry), auditor, maxHolding);

        console.log("IdentityRegistry", address(registry));
        console.log("ConfidentialMMFShare", address(token));
        console.log("issuer", issuer);
        console.log("auditor", auditor);
        vm.stopBroadcast();
    }
}
