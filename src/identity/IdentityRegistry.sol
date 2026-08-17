// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IIdentityRegistry} from "./IIdentityRegistry.sol";

/// @title IdentityRegistry
/// @notice Demo-only ERC-3643-shaped whitelist: wallet → (exists, ISO-3166 country).
/// @dev Shortcut: `isVerified` is membership, not ONCHAINID claim verification.
contract IdentityRegistry is IIdentityRegistry, Ownable {
    struct Identity {
        bool exists;
        uint16 country;
    }

    mapping(address user => Identity) private _identities;

    event IdentityRegistered(address indexed user, uint16 country);
    event IdentityRemoved(address indexed user);

    constructor(address initialOwner) Ownable(initialOwner) {}

    function registerIdentity(address user, uint16 country) external onlyOwner {
        require(user != address(0), "IdentityRegistry: zero address");
        require(country != 0, "IdentityRegistry: country required");
        _identities[user] = Identity({exists: true, country: country});
        emit IdentityRegistered(user, country);
    }

    function deleteIdentity(address user) external onlyOwner {
        delete _identities[user];
        emit IdentityRemoved(user);
    }

    function isVerified(address user) external view returns (bool) {
        return _identities[user].exists;
    }

    function contains(address user) external view returns (bool) {
        return _identities[user].exists;
    }

    function investorCountry(address user) external view returns (uint16) {
        return _identities[user].country;
    }
}
