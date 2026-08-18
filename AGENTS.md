# AGENTS.md

Context for an AI coding agent picking up this repo. [DESIGN.md](./DESIGN.md) explains the reasoning behind the choices; this file is the operational brief, what to build, in what order, with which edge cases checked, before calling anything done. If you're an agent about to write or extend Solidity here, read this file end to end before touching `src/`.

## Ground truth, in order

When sources disagree, trust them in this order:

1. `test/ConfidentialMMFShare.t.sol`. If a test and a doc disagree, the test is the intended behavior.
2. The actual vendored source in `dependencies/` (`ERC7984.sol`, `FHE.sol`, `FHESafeMath.sol`, etc.), not your training knowledge of FHEVM or ERC-7984. These APIs have drifted across versions (`isSenderAllowed` vs `isAllowed`, `fromExternal` vs raw handles); the pinned code is the only version that matters here.
3. This file, for build order and edge cases.
4. [DESIGN.md](./DESIGN.md), for why a decision was made and what it trades off.

Never guess an FHEVM function name or signature from memory. Grep `dependencies/` first.

## Non-negotiable invariants

These hold across every change, don't trade them off without flagging it explicitly to a human first:

- Transfer and balance amounts are never plaintext on-chain. No `uint256` amount parameter anywhere in the public token interface.
- Identity, country, freeze, and pause stay in the clear. Don't try to encrypt eligibility state, that's not the problem this design solves.
- A failed encrypted compliance check (cap, and any future rule) never reverts. It silently zeroes the transferred amount, matching ERC-7984's own insufficient-balance behavior. A revert leaks the comparison result through gas/trace analysis.
- New FHE ciphertext handles do not inherit ACL from the values they were derived from. Every handle a contract creates or returns must get an explicit `FHE.allowThis(...)` and `FHE.allow(handle, account)` for every account that needs to read it. Assume zero implicit access.
- Never accept a raw `euint64`/`externalEuint64` handle from a caller without `FHE.fromExternal(handle, proof)` (for external input) or `FHE.isAllowed(handle, msg.sender)` (for a handle the caller claims to already have access to). Skipping this is the confidential-ERC-20 inference attack the FHEVM ACL docs warn about.
- `maxHoldingPerInvestor` must never be zero. Zero means "no cap configured," not "unlimited." Constructor and setter both must revert on zero.
- `AndCall` callback entrypoints and public-disclose entrypoints stay disabled unless a task explicitly asks to re-enable them, and if it does, add a reentrancy guard first.

## Repo map

```
DESIGN.md                            spec: why, architecture, catalogue, scope
APPROACH.md                          author's reflection, not build-relevant
AGENTS.md                            this file
README.md                            setup/run/test
foundry.toml, remappings.txt         Foundry config, pinned dependency versions
soldeer.lock                         resolved dependency revisions
.env.example                         every env var the deploy script reads

src/identity/IIdentityRegistry.sol   minimal ERC-3643-shaped identity interface
src/identity/IdentityRegistry.sol    demo whitelist implementing it
src/ConfidentialMMFShare.sol         the token: ERC-7984 + identity gates + FHE cap + auditor ACL

test/ConfidentialMMFShare.t.sol      Forge tests against forge-fhevm's mock FHEVM host
script/DeployConfidentialMMF.s.sol   deploy script (identity registry + token)
```

## Toolchain

- Solidity 0.8.27, EVM target `cancun`, optimizer on at 800 runs (`foundry.toml`).
- Dependencies are pinned via Soldeer, exact revisions in `soldeer.lock`: `@openzeppelin-confidential-contracts` v0.4.0, `@fhevm-solidity` 0.11.1, `forge-fhevm` (git rev `eba2324`), `@openzeppelin-contracts` 5.1.0, `forge-std` 1.14.0, `@encrypted-types` 0.0.4.
- Commands: `forge soldeer install` (once), `forge build`, `forge test -vvv`. No `.env`, no network access, and no Zama account needed to build or test, `forge-fhevm` deploys a mock FHEVM host inside Forge.
- A local deploy needs `forge-fhevm`'s `./deploy-local.sh` run first against a separate `anvil` instance; see [README.md](./README.md).

## Build order

Each step assumes the previous ones are done and tested. Don't skip ahead.

1. **Identity registry.** Either the slice whitelist (`IdentityRegistry.sol`) or, for production, wire in Tokeny T-REX's `IdentityRegistry` + `TrustedIssuersRegistry` + `ClaimTopicsRegistry` behind the same `IIdentityRegistry` interface. Done when: `isVerified`, `contains`, `investorCountry` all resolve correctly for a registered and an unregistered address.
2. **Plain confidential token, identity gates only.** Deploy `ConfidentialMMFShare` with a permissive cap, no amount rules yet. Done when: an unverified receiver's transfer reverts, a verified one succeeds, and the transferred amount is unreadable to a third party via `confidentialBalanceOf`.
3. **Encrypted max-holding cap.** Already built in this slice, see `_applyConfidentialHoldingCap`. Done when: a transfer at exactly the cap boundary succeeds, one unit over the boundary silently moves zero (not a revert), and this is true for both `confidentialTransfer` and mint.
4. **Auditor ACL.** Already built, see `_grantAuditor`. Done when: the auditor can `userDecrypt` any holder's balance, the transferred amount, and total supply, and a non-auditor address cannot.
5. **Issuer ops.** Pause, wallet freeze, encrypted mint/burn. Already built. Done when: pause blocks mint/burn/transfer alike, and freeze blocks send and receive but not issuer-initiated burn (issuer must be able to redeem a frozen wallet, matching T-REX forced-redeem semantics).
6. **Phase 2, in this order:** min ticket (`FHE.ge` + select, same shape as the cap) → partial freeze (inherit OZ's `ERC7984Freezable`, don't hand-roll it) → operator/transfer-agent productization (`setOperator` already works, decide expiry + allowlisting) → `% of AUM` (harder arithmetic, same select pattern, prove rounding behavior with tests before trusting it) → auditor SDK app against Sepolia → recovery (re-ACL a lost wallet's balance to a new address, never print a plaintext amount to do it).
7. **Do not build:** a plaintext `canTransfer(address,address,uint256)` compliance module, ERC-20 view compatibility for balances, an on-chain max-holders counter (see edge case list), or a NAV oracle. These fight the design; see [DESIGN.md section 8](./DESIGN.md#8-where-id-push-back-on-scope) for why.

## Edge case checklist

Every item below either has a passing test already (marked with the test name) or needs one before a Phase 2 feature touching that path is considered done.

**Eligibility (`_enforceCleartextEligibility`)**

- Unverified receiver reverts with `IdentityUnverified(to)`. `test_unverifiedReceiverReverts`
- Unverified `to` on mint reverts the same way. `test_mintToUnverifiedReverts`
- Receiver in a disallowed country reverts with `CountryNotAllowed(country)`. `test_disallowedCountryReverts`
- Frozen receiver reverts with `FrozenWallet(to)`, even if otherwise verified. `test_frozenWalletCannotReceive`
- Frozen sender reverts with `FrozenWallet(from)`. `test_frozenSenderCannotTransfer`
- Burn (`to == address(0)`) skips every eligibility check, including on `from`. This is intentional: an issuer must be able to redeem a frozen or since-unverified wallet. Do not "fix" this by adding checks to the burn path.
- Mint (`from == address(0)`) skips `from`-side checks (there is no `from`) but still enforces every `to`-side check.
- An address with no registered identity has `investorCountry == 0`; `_countryAllowed[0]` is false by default, but `isVerified` fails first, so the actual revert is always `IdentityUnverified`, never `CountryNotAllowed`, for a wholly unregistered address. `CountryNotAllowed` only fires for a verified address in a country that hasn't been allowed.

**Cap (`_applyConfidentialHoldingCap`)**

- Transfer that lands exactly at the cap (`projected == maxHoldingPerInvestor`) succeeds in full. `test_transferAtCapSucceeds`
- Transfer one unit over the cap silently moves zero, sender and receiver balances unchanged, no revert. `test_overCapTransferMovesZeroWithoutLeakingViaRevert`
- Mint that would push a balance over the cap is zeroed the same way. `test_mintOverCapIsZeroed`
- Burn bypasses the cap check entirely (a burn only decreases a balance, it can't push anyone over a holding cap).
- `setMaxHoldingPerInvestor(0)` reverts with `InvalidMaxHolding`. `test_setMaxHoldingToZeroReverts`
- Constructing with `maxHoldingPerInvestor_ == 0` reverts the same way. `test_constructorRejectsZeroMaxHolding`
- **Known constraint, not a bug:** the cap projection (`FHE.add(confidentialBalanceOf(to), amount)`) uses unchecked, wrapping addition. If a balance plus an incoming amount could ever approach `type(uint64).max` (~1.84e19 base units at 6 decimals), the wraparound could produce a false "within cap" result. Keep `maxHoldingPerInvestor` well below that ceiling for any realistic MMF cap, and don't reuse this exact pattern for arithmetic where operands could realistically get that large (e.g., `% of AUM` math) without switching to `FHESafeMath.tryAdd`.

**Auditor ACL (`_grantAuditor`)**

- After any transfer, the auditor has persistent ACL on the transferred-amount handle and on both parties' new balance handles; a stranger has none of it. `test_auditorHasAclAndStrangerDoesNot`, `test_auditorHasAclOnSupplyAndTransferredAmount`
- `auditor == address(0)` silently skips every grant. The constructor and `setAuditor` both allow a zero address without reverting or emitting a warning. If you're wiring up a deploy script or Phase-2 admin flow, don't let this pass silently, a live token with no auditor configured has no oversight and no on-chain signal that anything is wrong.
- ACL grants are per-handle, not retroactive. Rotating the auditor via `setAuditor` only affects handles created after the rotation. Old balance handles keep whatever ACL they were given at the time. A rotation flow needs an explicit re-grant or re-encrypt pass; there is no "make old history visible to new auditor" primitive.

**Pause and disabled entrypoints**

- `pause()` blocks mint, burn, and transfer alike (the `whenNotPaused` modifier is on `_update`, which all three route through). `test_pausedBlocksTransfers`
- `confidentialTransferAndCall` (both overloads) and `confidentialTransferFromAndCall` (both overloads) always revert with `CallbacksDisabled`, regardless of caller or pause state. `test_confidentialTransferAndCallReverts`
- `requestDiscloseEncryptedAmount` and `discloseEncryptedAmount` always revert with `PublicDiscloseDisabled`. `test_requestDiscloseEncryptedAmountReverts`
- `setOperator` / `confidentialTransferFrom` are inherited from ERC-7984 and are **not** disabled. An approved operator moving funds on a holder's behalf still routes through this contract's `_update` override, so identity, cap, and auditor ACL all still apply, verify this with a test before shipping any change near `_update`, since it's easy to accidentally special-case the operator path and skip a check.

**Issuer actions**

- `mint` and `burn` are `onlyOwner`. In this slice, owner and agent are the same address; a real deployment needs a proper agent role separate from ownership.
- `mintClear` trivially encrypts a plaintext amount and is a demo-only shortcut (the issuer already knows the plaintext subscription amount, so this doesn't leak anything new). Don't use trivial encryption (`FHE.asEuint64`) for anything an investor submits.

## Testing requirements

Every new compliance rule or state transition needs a Forge test using `forge-fhevm`'s `encryptUint64` / `userDecrypt` helpers (see the existing test file for the pattern), covering at minimum: the happy path, the exact boundary, one unit past the boundary, and who can and can't decrypt the result. `forge test` must pass before a change is considered done, there is no partial-credit state.

## Explicit non-goals

Don't build these without a human decision first, they're out of scope by design, not by omission: full T-REX ONCHAINID and claim-issuer verification, a NAV oracle or settlement rails, a secondary-market matching engine, hiding the transfer graph (this is a permissioned security, not a mixer), cross-chain/bridging, ERC-20 view compatibility for balances, or an on-chain max-holders counter (any plaintext count of non-zero balances either decrypts something or leaks a bit per transfer; cap eligible investors in the identity registry instead).
