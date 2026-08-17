// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {FHE, ebool, euint64, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaEthereumConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {ERC7984} from "@openzeppelin/confidential-contracts/token/ERC7984/ERC7984.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IIdentityRegistry} from "./identity/IIdentityRegistry.sol";

/// @title ConfidentialMMFShare
/// @notice Build slice: ERC-7984 shares gated by ERC-3643-style identity, with an
///         encrypted per-investor holding cap and a named auditor ACL grant.
///
/// Why this slice: ERC-3643 `canTransfer(from, to, uint256 amount)` cannot consume
/// an ERC-7984 amount handle. The uncertain piece is whether a max-holding rule
/// can still be enforced under encryption without leaking the amount, while
/// identity / country / freeze stay in the clear.
contract ConfidentialMMFShare is ZamaEthereumConfig, ERC7984, Ownable, Pausable {
    IIdentityRegistry public identityRegistry;
    address public auditor;

    /// @notice Public policy (prospectus cap). Positions stay encrypted.
    uint64 public maxHoldingPerInvestor;

    mapping(address wallet => bool) private _frozen;
    mapping(uint16 country => bool) private _countryAllowed;

    event IdentityRegistrySet(address indexed identityRegistry);
    event AuditorSet(address indexed auditor);
    event MaxHoldingSet(uint64 maxHoldingPerInvestor);
    event AddressFrozen(address indexed wallet, bool frozen);
    event CountryAllowed(uint16 indexed country, bool allowed);

    error FrozenWallet(address wallet);
    error IdentityUnverified(address wallet);
    error CountryNotAllowed(uint16 country);
    error InvalidMaxHolding();
    error CallbacksDisabled();
    error PublicDiscloseDisabled();

    constructor(
        address initialOwner,
        address identityRegistry_,
        address auditor_,
        uint64 maxHoldingPerInvestor_
    ) ERC7984("Zama Confidential MMF Share", "cMMF", "") Ownable(initialOwner) {
        require(identityRegistry_ != address(0), "ConfidentialMMFShare: identity registry");
        if (maxHoldingPerInvestor_ == 0) revert InvalidMaxHolding();
        identityRegistry = IIdentityRegistry(identityRegistry_);
        auditor = auditor_;
        maxHoldingPerInvestor = maxHoldingPerInvestor_;
        emit IdentityRegistrySet(identityRegistry_);
        emit AuditorSet(auditor_);
        emit MaxHoldingSet(maxHoldingPerInvestor_);
    }

    // -------------------------------------------------------------------------
    // Issuer / agent controls (ERC-3643-shaped, demo-only: owner == agent)
    // -------------------------------------------------------------------------

    function setIdentityRegistry(address identityRegistry_) external onlyOwner {
        require(identityRegistry_ != address(0), "ConfidentialMMFShare: identity registry");
        identityRegistry = IIdentityRegistry(identityRegistry_);
        emit IdentityRegistrySet(identityRegistry_);
    }

    function setAuditor(address auditor_) external onlyOwner {
        auditor = auditor_;
        emit AuditorSet(auditor_);
    }

    function setMaxHoldingPerInvestor(uint64 maxHoldingPerInvestor_) external onlyOwner {
        if (maxHoldingPerInvestor_ == 0) revert InvalidMaxHolding();
        maxHoldingPerInvestor = maxHoldingPerInvestor_;
        emit MaxHoldingSet(maxHoldingPerInvestor_);
    }

    function setCountryAllowed(uint16 country, bool allowed) external onlyOwner {
        _countryAllowed[country] = allowed;
        emit CountryAllowed(country, allowed);
    }

    function setAddressFrozen(address wallet, bool frozen) external onlyOwner {
        _frozen[wallet] = frozen;
        emit AddressFrozen(wallet, frozen);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function isFrozen(address wallet) external view returns (bool) {
        return _frozen[wallet];
    }

    function isCountryAllowed(uint16 country) external view returns (bool) {
        return _countryAllowed[country];
    }

    /// @notice Encrypted issuance. Production path: amount never appears in calldata as uint64.
    function mint(address to, externalEuint64 encryptedAmount, bytes calldata inputProof) external onlyOwner {
        _update(address(0), to, FHE.fromExternal(encryptedAmount, inputProof));
    }

    /// @dev DEMO-ONLY shortcut: trivially encrypts a clear amount. Issuer already knows subscriptions.
    function mintClear(address to, uint64 clearAmount) external onlyOwner {
        _update(address(0), to, FHE.asEuint64(clearAmount));
    }

    function burn(address from, externalEuint64 encryptedAmount, bytes calldata inputProof) external onlyOwner {
        _update(from, address(0), FHE.fromExternal(encryptedAmount, inputProof));
    }

    // -------------------------------------------------------------------------
    // Disabled ERC-7984 leftovers: no callbacks, no public disclose in v1
    // -------------------------------------------------------------------------

    function confidentialTransferAndCall(
        address,
        externalEuint64,
        bytes calldata,
        bytes calldata
    ) public virtual override returns (euint64) {
        revert CallbacksDisabled();
    }

    function confidentialTransferAndCall(address, euint64, bytes calldata) public virtual override returns (euint64) {
        revert CallbacksDisabled();
    }

    function confidentialTransferFromAndCall(
        address,
        address,
        externalEuint64,
        bytes calldata,
        bytes calldata
    ) public virtual override returns (euint64) {
        revert CallbacksDisabled();
    }

    function confidentialTransferFromAndCall(
        address,
        address,
        euint64,
        bytes calldata
    ) public virtual override returns (euint64) {
        revert CallbacksDisabled();
    }

    function requestDiscloseEncryptedAmount(euint64) public virtual override {
        revert PublicDiscloseDisabled();
    }

    function discloseEncryptedAmount(euint64, uint64, bytes calldata) public virtual override {
        revert PublicDiscloseDisabled();
    }

    // -------------------------------------------------------------------------
    // The de-risked path: every ERC-7984 balance change hits _update
    // -------------------------------------------------------------------------

    function _update(address from, address to, euint64 amount) internal override whenNotPaused returns (euint64 transferred) {
        _enforceCleartextEligibility(from, to);
        amount = _applyConfidentialHoldingCap(to, amount);
        FHE.allowThis(amount);

        transferred = super._update(from, to, amount);
        _grantAuditor(from, to, transferred);
    }

    /// @dev WHO / freeze / country stay public, matching ERC-3643 permissioning.
    ///      Burns (`to == address(0)`) bypass eligibility, as in T-REX.
    function _enforceCleartextEligibility(address from, address to) internal view {
        if (to == address(0)) {
            return;
        }
        if (from != address(0)) {
            if (_frozen[from]) revert FrozenWallet(from);
            if (!identityRegistry.isVerified(from)) revert IdentityUnverified(from);
        }
        if (_frozen[to]) revert FrozenWallet(to);
        if (!identityRegistry.isVerified(to)) revert IdentityUnverified(to);
        uint16 country = identityRegistry.investorCountry(to);
        if (!_countryAllowed[country]) revert CountryNotAllowed(country);
    }

    /// @dev HOW MUCH stays encrypted. Over-cap transfers become a zero move, same
    ///      silent-fail pattern ERC-7984 uses for insufficient balance.
    function _applyConfidentialHoldingCap(address to, euint64 amount) internal returns (euint64) {
        if (to == address(0)) {
            return amount;
        }

        euint64 projected = FHE.add(confidentialBalanceOf(to), amount);
        ebool withinCap = FHE.le(projected, FHE.asEuint64(maxHoldingPerInvestor));
        euint64 capped = FHE.select(withinCap, amount, FHE.asEuint64(0));
        FHE.allowThis(capped);
        return capped;
    }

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
