// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {FHE, euint64, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaEthereumConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {ERC7984} from "@openzeppelin/confidential-contracts/token/ERC7984/ERC7984.sol";
import {ERC7984Rwa} from "@openzeppelin/confidential-contracts/token/ERC7984/extensions/ERC7984Rwa.sol";
import {ERC7984Hooked} from "@openzeppelin/confidential-contracts/token/ERC7984/extensions/ERC7984Hooked.sol";
import {IERC7984} from "@openzeppelin/confidential-contracts/interfaces/IERC7984.sol";

/// @title ConfidentialMMFShare
/// @notice ERC-7984 confidential shares built on OpenZeppelin's audited v0.5 stack: `ERC7984Rwa`
///         supplies the agent role, pause, block, partial freeze, forced transfer, and recovery.
///         `ERC7984Hooked` runs the compliance modules installed below: `IdentityGateHookModule`
///         (ERC-3643-style identity/country, custom, since OZ ships no identity module) and
///         `ERC7984BalanceCapHookModule` (OZ's own encrypted per-investor holding cap). What is
///         genuinely custom to this contract: the two modules' wiring and the named-auditor ACL
///         grant, which has no OZ equivalent.
contract ConfidentialMMFShare is ZamaEthereumConfig, ERC7984Rwa, ERC7984Hooked {
    address public auditor;

    event AuditorSet(address indexed auditor);

    error CallbacksDisabled();
    error PublicDiscloseDisabled();

    constructor(
        address admin,
        address auditor_
    ) ERC7984("Zama Confidential MMF Share", "cMMF", "") ERC7984Rwa(admin) {
        auditor = auditor_;
        emit AuditorSet(auditor_);
    }

    /// @notice Sets the named auditor. Admin-gated: rotating who can see confidential positions is
    ///         a governance decision, not a routine agent action.
    function setAuditor(address auditor_) external onlyAdmin {
        auditor = auditor_;
        emit AuditorSet(auditor_);
    }

    function supportsInterface(bytes4 interfaceId) public view virtual override(ERC7984Rwa, ERC7984) returns (bool) {
        return super.supportsInterface(interfaceId);
    }

    // Inherited ERC-7984 entrypoints disabled for this share class: no callbacks, no public disclose.

    function confidentialTransferAndCall(
        address,
        externalEuint64,
        bytes calldata,
        bytes calldata
    ) public virtual override(ERC7984, IERC7984) returns (euint64) {
        revert CallbacksDisabled();
    }

    function confidentialTransferAndCall(
        address,
        euint64,
        bytes calldata
    ) public virtual override(ERC7984, IERC7984) returns (euint64) {
        revert CallbacksDisabled();
    }

    function confidentialTransferFromAndCall(
        address,
        address,
        externalEuint64,
        bytes calldata,
        bytes calldata
    ) public virtual override(ERC7984, IERC7984) returns (euint64) {
        revert CallbacksDisabled();
    }

    function confidentialTransferFromAndCall(
        address,
        address,
        euint64,
        bytes calldata
    ) public virtual override(ERC7984, IERC7984) returns (euint64) {
        revert CallbacksDisabled();
    }

    function requestDiscloseEncryptedAmount(euint64) public virtual override {
        revert PublicDiscloseDisabled();
    }

    function discloseEncryptedAmount(euint64, uint64, bytes calldata) public virtual override {
        revert PublicDiscloseDisabled();
    }

    /// @dev Identity/country gating and the holding cap now run as installed hook modules
    ///      (see `installModule`), not inline here. This override adds only the auditor ACL grant.
    function _update(
        address from,
        address to,
        euint64 amount
    ) internal virtual override(ERC7984Rwa, ERC7984Hooked) returns (euint64 transferred) {
        transferred = super._update(from, to, amount);
        _grantAuditor(from, to, transferred);
    }

    /// @dev Installing or removing a compliance module is a governance action.
    function _authorizeModuleChange() internal virtual override onlyAdmin {}

    /// @dev Named auditor gets persistent ACL on the new handles so they can
    ///      user-decrypt off-chain via the Zama SDK. No plaintext is stored.
    function _grantAuditor(address from, address to, euint64 transferred) internal {
        address auditor_ = auditor;
        if (auditor_ == address(0)) return;

        FHE.allow(transferred, auditor_);
        FHE.allow(confidentialTotalSupply(), auditor_);
        if (from != address(0)) FHE.allow(confidentialBalanceOf(from), auditor_);
        if (to != address(0)) FHE.allow(confidentialBalanceOf(to), auditor_);
    }
}
