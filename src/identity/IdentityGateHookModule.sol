// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {ebool, euint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaEthereumConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {IERC7984Rwa} from "@openzeppelin/confidential-contracts/interfaces/IERC7984Rwa.sol";
import {ERC7984HookModule} from "@openzeppelin/confidential-contracts/token/ERC7984/utils/ERC7984HookModule.sol";
import {IIdentityRegistry} from "./IIdentityRegistry.sol";

/// @title IdentityGateHookModule
/// @notice ERC-7984Hooked module enforcing ERC-3643-style identity and country checks on receive
///         (and, for a non-burn transfer, on send). One module instance can serve multiple tokens,
///         each configured with its own identity registry and country allowlist.
/// @dev Reverts on failure, unlike the amount-based hook modules, which silently zero the transfer.
///      Identity is not something this design tries to keep confidential; ERC-3643 already makes
///      holders identifiable, so a loud revert here does not leak anything beyond what the identity
///      registry itself already discloses.
contract IdentityGateHookModule is ERC7984HookModule, ZamaEthereumConfig {
    mapping(address token => IIdentityRegistry) private _identityRegistries;
    mapping(address token => mapping(uint16 country => bool)) private _countryAllowed;

    event IdentityRegistrySet(address indexed token, address indexed identityRegistry);
    event CountryAllowed(address indexed token, uint16 indexed country, bool allowed);

    error IdentityUnverified(address wallet);
    error CountryNotAllowed(uint16 country);

    /// @notice Returns the identity registry configured for `token`.
    function identityRegistry(address token) public view returns (IIdentityRegistry) {
        return _identityRegistries[token];
    }

    /// @notice Returns whether `country` is allowed to receive `token`.
    function isCountryAllowed(address token, uint16 country) public view returns (bool) {
        return _countryAllowed[token][country];
    }

    /// @notice Points `token` at a new identity registry. Callable by an agent of `token`.
    function setIdentityRegistry(address token, address identityRegistry_) public {
        require(IERC7984Rwa(token).isAgent(msg.sender), ERC7984HookModuleUnauthorizedAccount(msg.sender));
        _setIdentityRegistry(token, identityRegistry_);
    }

    /// @notice Allows or disallows `country` for `token`. Callable by an agent of `token`.
    function setCountryAllowed(address token, uint16 country, bool allowed) public {
        require(IERC7984Rwa(token).isAgent(msg.sender), ERC7984HookModuleUnauthorizedAccount(msg.sender));
        _countryAllowed[token][country] = allowed;
        emit CountryAllowed(token, country, allowed);
    }

    function _setIdentityRegistry(address token, address identityRegistry_) internal {
        require(identityRegistry_ != address(0), "IdentityGateHookModule: identity registry");
        _identityRegistries[token] = IIdentityRegistry(identityRegistry_);
        emit IdentityRegistrySet(token, identityRegistry_);
    }

    /// @dev Burns (`to == address(0)`) bypass the identity gate; ERC7984Rwa's own restriction check
    ///      already covers who may be force-transferred from or recovered.
    function _preTransfer(
        address token,
        address from,
        address to,
        euint64 encryptedAmount
    ) internal override returns (ebool) {
        if (to != address(0)) {
            IIdentityRegistry registry = identityRegistry(token);
            if (from != address(0) && !registry.isVerified(from)) revert IdentityUnverified(from);
            if (!registry.isVerified(to)) revert IdentityUnverified(to);
            uint16 country = registry.investorCountry(to);
            if (!isCountryAllowed(token, country)) revert CountryNotAllowed(country);
        }
        return super._preTransfer(token, from, to, encryptedAmount);
    }

    /// @dev `initData` is the ABI-encoded identity registry address for `token`.
    function _onInstall(address token, bytes calldata initData) internal virtual override {
        super._onInstall(token, initData);
        _setIdentityRegistry(token, abi.decode(initData, (address)));
    }
}
