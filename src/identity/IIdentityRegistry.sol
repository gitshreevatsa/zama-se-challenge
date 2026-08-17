// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

/// @notice Minimal ERC-3643 Identity Registry surface used by the confidential token.
/// @dev Full T-REX ONCHAINID / claim-issuer verification is out of scope for the build slice.
interface IIdentityRegistry {
    function isVerified(address user) external view returns (bool);
    function contains(address user) external view returns (bool);
    function investorCountry(address user) external view returns (uint16);
}
