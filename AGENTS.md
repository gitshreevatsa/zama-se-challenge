# AGENTS.md

Context for an AI coding agent picking up this repo. [DESIGN.md](./DESIGN.md) explains the reasoning behind the choices; this file is the operational brief, what to build, in what order, with which edge cases checked, before calling anything done. If you're an agent about to write or extend Solidity here, read this file end to end before touching `src/`.

## Ground truth, in order

When sources disagree, trust them in this order:

1. `test/ConfidentialMMFShare.t.sol`. If a test and a doc disagree, the test is the intended behavior.
2. The actual vendored source in `dependencies/` (`ERC7984.sol`, `ERC7984Rwa.sol`, `ERC7984Hooked.sol`, `FHE.sol`, `FHESafeMath.sol`, etc.), not your training knowledge of FHEVM, ERC-7984, or OpenZeppelin's confidential-contracts API. These have all drifted across versions (`isSenderAllowed` vs `isAllowed`, `fromExternal` vs raw handles, and OZ's own module set changed materially between v0.4.0 and v0.5.3); the pinned code is the only version that matters here.
3. This file, for build order and edge cases.
4. [DESIGN.md](./DESIGN.md), for why a decision was made and what it trades off.

Never guess an FHEVM or OZ confidential-contracts function name, signature, or "does this module exist" claim from memory. Grep `dependencies/` first. This repo already shipped one doc paragraph based on an unverified claim (that OZ's v0.5 ships an `ERC7984IdentityCheck` extension) that turned out to be wrong, it existed briefly in a release candidate and was removed before the actual release. Verifying against `dependencies/` directly caught it; guessing would not have.

## Non-negotiable invariants

These hold across every change, don't trade them off without flagging it explicitly to a human first:

- Transfer and balance amounts are never plaintext on-chain. No `uint256` amount parameter anywhere in the public token interface.
- Identity and country checks stay in the clear and revert on failure. Pause, block, and partial freeze are `ERC7984Rwa` behavior, also in the clear. Don't try to encrypt eligibility state, that's not the problem this design solves.
- A failed encrypted compliance check (the holding cap, and any future amount rule) never reverts. It silently zeroes the transferred amount, matching ERC-7984's own insufficient-balance behavior. A revert leaks the comparison result through gas/trace analysis. Identity/country checks are the one deliberate exception: they revert, on purpose, because eligibility is not something this design tries to keep confidential.
- New FHE ciphertext handles do not inherit ACL from the values they were derived from. Every handle a contract creates or returns must get an explicit `FHE.allowThis(...)` and `FHE.allow(handle, account)` for every account that needs to read it. Assume zero implicit access.
- Never accept a raw `euint64`/`externalEuint64` handle from a caller without `FHE.fromExternal(handle, proof)` (for external input) or `FHE.isAllowed(handle, msg.sender)` (for a handle the caller claims to already have access to). Skipping this is the confidential-ERC-20 inference attack the FHEVM ACL docs warn about.
- `FHE.setCoprocessor` (called by `ZamaEthereumConfig`'s constructor) is per-contract, not global. Any new contract that performs FHE operations, including a hook module deployed on its own, needs `ZamaEthereumConfig` inherited directly. This has already bitten this repo once: `ERC7984BalanceCapHookModule` (OZ) does not ship with it, hence `src/ConfidentialMMFBalanceCapModule.sol`.
- `AndCall` callback entrypoints and public-disclose entrypoints stay disabled unless a task explicitly asks to re-enable them, and if it does, add a reentrancy guard first.
- Installing or uninstalling a hook module (`ERC7984Hooked.installModule`/`uninstallModule`) is admin-gated. A module gets automatic ACL access to any handle the token can already access; treat adding one like a code upgrade, not a config change.

## Repo map

```
DESIGN.md                                spec: why, architecture, catalogue, scope
APPROACH.md                               author's reflection, not build-relevant
AGENTS.md                                 this file
README.md                                 setup/run/test
foundry.toml, remappings.txt              Foundry config, pinned dependency versions
soldeer.lock                              resolved dependency revisions
.env.example                              every env var the deploy script reads

src/identity/IIdentityRegistry.sol        minimal ERC-3643-shaped identity interface
src/identity/IdentityRegistry.sol         demo whitelist implementing it
src/identity/IdentityGateHookModule.sol   custom ERC7984Hooked module: identity + country, reverts
src/ConfidentialMMFBalanceCapModule.sol   OZ's ERC7984BalanceCapHookModule + ZamaEthereumConfig
src/ConfidentialMMFShare.sol              the token: ERC7984Rwa + ERC7984Hooked + auditor ACL

test/ConfidentialMMFShare.t.sol           Forge tests against forge-fhevm's mock FHEVM host
script/DeployConfidentialMMF.s.sol        deploy script (registry, modules, token, install identity gate)
```

## Toolchain

- Solidity 0.8.27, EVM target `cancun`, optimizer on at 800 runs (`foundry.toml`).
- Dependencies are pinned via Soldeer, exact revisions in `soldeer.lock`: `@openzeppelin-confidential-contracts` v0.5.3, `@fhevm-solidity` 0.11.1, `forge-fhevm` (git rev `eba2324`), `@openzeppelin-contracts` 5.7.0 (needed for `EnumerableSet`'s paginated `values(set, start, end)`, which `ERC7984Hooked` calls and 5.1.0 does not have), `forge-std` 1.14.0, `@encrypted-types` 0.0.4.
- Commands: `forge soldeer install` (once), `forge build`, `forge test -vvv`. No `.env`, no network access, and no Zama account needed to build or test, `forge-fhevm` deploys a mock FHEVM host inside Forge.
- A local deploy needs `forge-fhevm`'s `./deploy-local.sh` run first against a separate `anvil` instance; see [README.md](./README.md).

## Build order

Each step assumes the previous ones are done and tested. Don't skip ahead.

1. **Identity registry.** Either the slice whitelist (`IdentityRegistry.sol`) or, for production, wire in Tokeny T-REX's `IdentityRegistry` + `TrustedIssuersRegistry` + `ClaimTopicsRegistry` behind the same `IIdentityRegistry` interface. Done when: `isVerified`, `contains`, `investorCountry` all resolve correctly for a registered and an unregistered address.
2. **Deploy `ConfidentialMMFShare`, install `IdentityGateHookModule` only.** No cap yet. Done when: an unverified receiver's transfer reverts, a verified one succeeds, the transferred amount is unreadable to a third party via `confidentialBalanceOf`, and `ERC7984Rwa`'s own pause/block/partial-freeze/forced-transfer/recovery all work (they need no extra wiring, they come from inheritance).
3. **Install the encrypted holding cap** (`ConfidentialMMFBalanceCapModule`). Needs a real encrypted input for the initial cap (`externalEuint64` + proof), from `forge-fhevm` in tests, from the Zama SDK for anything real. Done when: a transfer at exactly the cap boundary succeeds, one unit over the boundary silently moves zero (not a revert), and this is true for both `confidentialTransfer` and `confidentialMint`.
4. **Auditor ACL.** Already built, see `ConfidentialMMFShare._grantAuditor`. Done when: the auditor can `userDecrypt` any holder's balance, the transferred amount, and total supply, and a non-auditor address cannot.
5. **Phase 2, in this order:** min ticket (`FHE.ge` + select, same shape as the cap, as a new custom hook module) → decide on `ERC7984HolderCapHookModule` for max-holders (module exists and doesn't obviously leak the count, but installing it is a product decision, see [DESIGN.md section 8](./DESIGN.md#8-where-id-push-back-on-scope)) → operator/transfer-agent productization (`setOperator` already works, decide expiry + allowlisting) → `% of AUM` (harder arithmetic, same select pattern, prove rounding behavior with tests before trusting it) → auditor SDK app against Sepolia.
6. **Do not build:** a plaintext `canTransfer(address,address,uint256)` compliance module, ERC-20 view compatibility for balances, a NAV oracle, or a hand-rolled identity/agent/freeze system, `ERC7984Rwa` and `IdentityGateHookModule` already cover that ground. These fight the design; see [DESIGN.md section 8](./DESIGN.md#8-where-id-push-back-on-scope) for why.

## Edge case checklist

Every item below either has a passing test already (marked with the test name) or needs one before a Phase 2 feature touching that path is considered done.

**Identity gate (`IdentityGateHookModule`)**

- Unverified receiver reverts with `IdentityUnverified(to)`. `test_unverifiedReceiverReverts`
- Unverified `to` on mint reverts the same way. `test_mintToUnverifiedReverts`
- Receiver in a disallowed country reverts with `CountryNotAllowed(country)`. `test_disallowedCountryReverts`
- Burn (`to == address(0)`) skips the identity gate entirely, including on `from`. This is intentional: an issuer must be able to redeem a wallet that has since failed identity checks. Do not "fix" this by adding checks to the burn path.
- Mint (`from == address(0)`) skips `from`-side checks (there is no `from`) but still enforces every `to`-side check.
- An address with no registered identity fails `isVerified` before the country check ever runs, so the actual revert is always `IdentityUnverified`, never `CountryNotAllowed`, for a wholly unregistered address.
- One `IdentityGateHookModule` instance can serve multiple tokens; identity registry and country allowlist are both keyed by `token` address inside the module. Don't assume a single global registry per module instance.

**Blocklist, pause, partial freeze (`ERC7984Rwa`, unmodified)**

- Blocked receiver reverts with `ERC7984Restricted.UserRestricted(to)`. `test_blockedReceiverCannotReceive`
- Blocked sender reverts the same way on a normal `confidentialTransfer`. `test_blockedSenderCannotTransfer`
- `unblockUser` restores normal transfers. `test_unblockRestoresTransfers`
- A normal transfer from a blocked account reverts; `forceConfidentialTransferFrom` from the same blocked account, called by an agent, still succeeds. `ERC7984Rwa` only bypasses sender restriction for the explicit `forceConfidentialTransferFrom`/`recoverAddress` selectors, not for a plain `confidentialBurn`. `test_forceTransferMovesFundsFromBlockedAccount`
- `pause()` blocks mint, burn, and transfer alike. `test_pausedBlocksTransfers`
- Partial freeze (`setConfidentialFrozen`/`confidentialAvailable`) is available via `ERC7984Rwa` but has no test in this slice yet; write one before shipping a feature that depends on it.
- `recoverAddress` moves both the live balance and any frozen amount to a new wallet. `test_recoverAddressMovesBalanceToNewWallet`

**Encrypted holding cap (`ConfidentialMMFBalanceCapModule` / OZ's `ERC7984BalanceCapHookModule`, unmodified)**

- Transfer that lands exactly at the cap succeeds in full. `test_transferAtCapSucceeds`
- Transfer one unit over the cap silently moves zero, sender and receiver balances unchanged, no revert. `test_overCapTransferMovesZeroWithoutLeakingViaRevert`
- Mint that would push a balance over the cap is zeroed the same way. `test_mintOverCapIsZeroed`
- The cap value itself is an encrypted `euint64`, not a public `uint64`. Prospectus caps are often disclosed policy; if the product needs a public cap, fork the module rather than assuming the OZ module gives you one. See [DESIGN.md section 8](./DESIGN.md#8-where-id-push-back-on-scope) point 9.
- The projection uses `FHESafeMath.tryIncrease`, not raw `FHE.add`, so an overflowing projected balance does not wrap.
- Installing this module (`onInstall`) requires an `externalEuint64` + proof for the initial cap, with the *installing contract* (the token) as the proof's user context, not the EOA that broadcasts the transaction. Get this wrong and you get `InvalidSigner`, not a helpful message pointing at the actual cause.

**Auditor ACL (`ConfidentialMMFShare._grantAuditor`)**

- After any transfer, the auditor has persistent ACL on the transferred-amount handle and on both parties' new balance handles; a stranger has none of it. `test_auditorHasAclAndStrangerDoesNot`, `test_auditorHasAclOnSupplyAndTransferredAmount`
- `auditor == address(0)` silently skips every grant. The constructor and `setAuditor` both allow a zero address without reverting or emitting a warning. If you're wiring up a deploy script or Phase-2 admin flow, don't let this pass silently, a live token with no auditor configured has no oversight and no on-chain signal that anything is wrong.
- ACL grants are per-handle, not retroactive. Rotating the auditor via `setAuditor` only affects handles created after the rotation. Old balance handles keep whatever ACL they were given at the time. A rotation flow needs an explicit re-grant or re-encrypt pass; there is no "make old history visible to new auditor" primitive.

**Roles and disabled entrypoints**

- `ERC7984Rwa`'s constructor grants only `DEFAULT_ADMIN_ROLE` to the admin passed in, not `AGENT_ROLE`. Mint, burn, pause, block, and partial freeze are all agent-gated. If the deployer is meant to run day-to-day ops, the deploy step must also call `addAgent(admin)` explicitly; it is not automatic.
- `confidentialTransferAndCall` (both overloads) and `confidentialTransferFromAndCall` (both overloads) always revert with `CallbacksDisabled`, regardless of caller or pause state. `test_confidentialTransferAndCallReverts`
- `requestDiscloseEncryptedAmount` and `discloseEncryptedAmount` always revert with `PublicDiscloseDisabled`. `test_requestDiscloseEncryptedAmountReverts`
- `setOperator` / `confidentialTransferFrom` are inherited and are **not** disabled. An approved operator moving funds on a holder's behalf still routes through the full `ERC7984Rwa` + `ERC7984Hooked` chain plus the auditor ACL grant; verify this with a test before shipping any change near `_update`, since it's easy to accidentally special-case the operator path and skip a check.

## Testing requirements

Every new compliance rule or state transition needs a Forge test using `forge-fhevm`'s `encryptUint64` / `userDecrypt` helpers (see the existing test file for the pattern), covering at minimum: the happy path, the exact boundary, one unit past the boundary, and who can and can't decrypt the result. `forge test` must pass before a change is considered done, there is no partial-credit state.

## Explicit non-goals

Don't build these without a human decision first, they're out of scope by design, not by omission: full T-REX ONCHAINID and claim-issuer verification, a NAV oracle or settlement rails, a secondary-market matching engine, hiding the transfer graph (this is a permissioned security, not a mixer), cross-chain/bridging, ERC-20 view compatibility for balances, or installing `ERC7984HolderCapHookModule` without a product decision first (the module exists and doesn't obviously leak the count, but that's a different question from whether this product wants it).
