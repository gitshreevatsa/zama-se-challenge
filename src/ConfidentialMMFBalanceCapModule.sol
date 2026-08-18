// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {ZamaEthereumConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {ERC7984BalanceCapHookModule} from
    "@openzeppelin/confidential-contracts/token/ERC7984/utils/ERC7984BalanceCapHookModule.sol";

/// @notice `ERC7984BalanceCapHookModule` as shipped, plus the FHEVM coprocessor config every FHE-calling
///         contract needs. `FHE.setCoprocessor` (run by `ZamaEthereumConfig`'s constructor) is per-contract,
///         not global, so a hook module deployed on its own needs this wrapper to call `FHE.fromExternal`
///         at all. No module logic is added or changed here.
contract ConfidentialMMFBalanceCapModule is ERC7984BalanceCapHookModule, ZamaEthereumConfig {}
