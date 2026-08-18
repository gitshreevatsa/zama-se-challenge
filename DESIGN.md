# Confidential permissioned MMF shares

An asset manager runs a permissioned ERC-3643 money-market fund and wants a confidential share class on ERC-7984: same eligibility rules, plus a named auditor. This is the build spec for that: what the two standards can and can't do together, the target architecture, and the order the work should run in. The Solidity slice in `src/` de-risks the piece I was least sure of: composing OpenZeppelin's newly-released v0.5 confidential-contracts module framework correctly, and layering an ERC-3643-style identity gate plus a named-auditor ACL on top of it, since neither has an off-the-shelf module. Everything else here is scoped but not built.

Terms used throughout: *slice* is this repo, *v1* is the first production cut (real T-REX identity, same token rules), *Phase 2* is later. In the compliance catalogue ([section 6](#6-compliance-catalogue-what-to-build-vs-rewrite-vs-drop)), a rule isn't on-chain unless its Status column says Slice.

---

## 1. Asset archetype

**Tokenised money-market fund shares.**

This asset class puts confidentiality and compliance in direct tension:

- Investors trade with each other, not just with the issuer: a liquidity window or peer transfer among eligible investors, and it stays permissioned.
- Position size is commercially sensitive: AUM concentration, competitor leakage, front-running of large subscriptions.
- A named auditor or depositary already has a legal right to see holdings; the public chain does not.
- The rules split cleanly into *who* (KYC, country, freeze) and *how much* (per-investor cap, sometimes % of fund). That split is the whole design.

Assumed product, kept small:

- One share class, one NAV (off-chain / out of scope).
- Subscriptions mint shares, redemptions burn shares, secondary transfers move shares.
- Eligible investors are KYC'd and country-restricted.
- Issuer publishes a **public** per-investor holding cap in the prospectus.
- A single named auditor must be able to reconstruct holdings and transfer sizes off-chain.

---

## 2. Who stays public, how much stays encrypted

**Treat ERC-3643 as the identity / eligibility layer, not as the token.**

Keeping ERC-3643's ERC-20 `transfer(address,uint256)` (plaintext amount) and ERC-7984's confidential balances on the same asset does not work: the amount is either public or it is not. Splitting the problem does:

| Concern | Stays public (ERC-3643-shaped) | Becomes confidential (ERC-7984 / FHE) |
| --- | --- | --- |
| Who may hold | Identity registry, country (claims in production) | n/a |
| Wallet freeze / pause | Agent flags | n/a |
| Transfer graph (from, to) | Events name addresses | n/a |
| How much moved | n/a | `euint64` amount handle |
| How much is held | n/a | encrypted balance |
| Encrypted share supply | n/a | `confidentialTotalSupply()` (AUM only after off-chain NAV) |
| Amount-based rules (max holding, min ticket, % of fund) | Policy parameters may be public | Comparison runs on ciphertexts |
| Auditor oversight | Auditor address is public | Decryption via FHE ACL + Zama SDK, not an on-chain plaintext view |

Both standards support this split without any new primitives:

- ERC-3643 already makes holders identifiable. The identity registry is on-chain. Confidentiality here is not "anonymous securities"; it is confidential position size.
- ERC-7984 (Zama implementation) has a programmable ACL out of the box. The token contract can `FHE.allow(handle, auditor)` so a named party can user-decrypt without making the value public.
- FHE comparison (`FHE.le`, `FHE.select`) can enforce a cap without decrypting, and without reverting on the failing branch (the ERC-7984 silent-zero pattern).

If the partner's requirement is "nobody, including the auditor, can see amounts" **or** "the transfer graph itself is hidden", this design does not satisfy it. Push back ([section 8](#8-where-id-push-back-on-scope)).

---

## 3. What the protocols can and cannot do today

### ERC-3643 (T-REX): use as permissioning, not as the token

Can do (identity / agent layer):

- On-chain identity registry: wallet → identity → country.
- `isVerified(address)` as the eligibility gate on receive (and, in this spec, on send).
- Agent controls: pause, freeze wallet, mint/burn, forced transfer, lost-wallet recovery.
- Modular *identity-shaped* compliance: country allow/deny, investor-type claims, sanctions list. Slice is country allowlist only.
- Pre-check of **eligibility** before sending a tx (`isVerified`).

Cannot do, once amounts are encrypted:

- `canTransfer(address from, address to, uint256 amount)`: the `uint256 amount` is plaintext by spec. It cannot take an ERC-7984 handle.
- `transferred(from, to, amount)` updating plaintext modules (max balance, max investment, volume).
- `freezePartialTokens(address, uint256)` / `getFrozenTokens`: plaintext partial freeze.
- ERC-20 compatibility (`balanceOf` / `transfer` returning and taking `uint256`). ERC-3643 **requires** ERC-20 compatibility. A confidential token **must not** implement that surface.
- Public `totalSupply()` as a clear integer. Encrypted share supply is `confidentialTotalSupply()` (AUM only after off-chain NAV).

**Reuse T-REX Identity Registry + Trusted Issuers + Claim Topics as-is. Do not reuse the T-REX Token or amount-taking Compliance modules as-is.**

### ERC-7984 + Zama FHEVM: use as the token

Can do today (public, shipped):

- Encrypted balances and transfer amounts (`euint64` handles, 6 decimals in the OpenZeppelin implementation).
- Homomorphic add/sub/select/compare on those handles.
- Input proofs (`externalEuint64` + `inputProof`) so users submit encrypted amounts.
- Persistent ACL: holder can user-decrypt their balance; contract can reuse handles across txs (`allowThis`).
- Named third parties: `FHE.allow(handle, auditor)` then off-chain user-decrypt via the Zama SDK.
- Public disclose path: `requestDiscloseEncryptedAmount` (`makePubliclyDecryptable`) and `discloseEncryptedAmount` (KMS proof → plaintext event, even without a prior request). **This share class disables both entrypoints** ([section 12](#12-security-notes-for-the-build-team)). Holders can still user-decrypt their own handles off-chain.
- Operators with expiry (`setOperator`). The slice does **not** disable `setOperator` / `confidentialTransferFrom`; it also does not add a transfer-agent product.

Cannot do / not free:

- Hide `from` / `to`. Events still index addresses. This is a permissioned security, not a mixer.
- Native `uint256` amounts. Encrypted values are `euint64` in the Zama/OZ stack. Cap design around that (6 decimals; max ~1.84e19 base units, enough for an MMF share class).
- On-chain plaintext "auditor view" of a balance. Decryption is off-chain (user-decrypt). This share class also disables public disclose.
- Cheap division-heavy policy. `% of confidential AUM` is possible in principle (`mul`/`div` on `euint64`) but is fiddly (integer rounding, overflow, and you still only get an `ebool`). Treat it as phase 2.

### OpenZeppelin confidential contracts (v0.5.3): use the audited RWA and Hooked stack

This slice is pinned to OpenZeppelin confidential-contracts **v0.5.3**. That is the stack the architecture is written against: RWA agent controls and installable hook modules are inherited; identity gating and auditor ACL are the custom layer.

- **`ERC7984Rwa`** (`ERC7984Freezable` + `ERC7984Restricted` + `Pausable` + `AccessControl`, all audited) supplies a real `AGENT_ROLE`/admin split, pause, a full-wallet blocklist, confidential partial freeze, agent-only `confidentialMint`/`confidentialBurn`, `forceConfidentialTransferFrom`, and `recoverAddress` for lost wallets. The agent-side rows in [section 6](#6-compliance-catalogue-what-to-build-vs-rewrite-vs-drop) are these features, wired in, not built.
- **`ERC7984Hooked`** adds an installable compliance-module framework (`IERC7984HookModule` / `ERC7984HookModule`): modules run before and after every transfer, can revert or approve/deny via an encrypted boolean, and a failing module silently zeroes the amount rather than reverting the whole transfer, unless the module chooses to revert instead.
- **`ERC7984BalanceCapHookModule`** (OZ's own hook module) is the per-investor encrypted holding cap: `FHESafeMath.tryIncrease` on the projected balance, compared against an *encrypted* cap via `FHE.le` (see [section 12](#12-security-notes-for-the-build-team)).
- **No identity module ships.** An `ERC7984IdentityCheck` extension existed briefly in the v0.5.0 release candidate and was removed (PR #391) before v0.5.0; it is not in v0.5.0–v0.5.3. `src/identity/IdentityGateHookModule.sol` is this slice's own hook module: ERC-3643-style identity and country checks, reverting on failure (not silent-zero). Eligibility is public, so a loud revert does not leak more than the identity registry already discloses.
- **`ERC7984HolderCapHookModule`** also ships: a per-token encrypted holder-count cap, cap threshold public, live count `euint64`, no plaintext leak in its own logic and no extra compliance-result event the balance-cap module emits. It bears directly on the max-holders pushback in [section 8](#8-where-id-push-back-on-scope): not installed in this slice, but the "can't be done without leaking a count" objection no longer holds at the library level.

What is still custom, and the actual "least sure of" claim: `IdentityGateHookModule` (no OZ equivalent), a thin `ZamaEthereumConfig` wrapper so the balance-cap module can call `FHE.fromExternal` on its own (`FHE.setCoprocessor` is per-contract, not global, so an independently-deployed hook module needs its own config), and the named-auditor ACL layer in `ConfidentialMMFShare._update`, which also has no OZ equivalent. Composing those correctly, in the right override order, on top of `ERC7984Rwa` + `ERC7984Hooked`, is the risk this build slice proves out.

---

## 4. Target architecture

```
                         ┌───────────────────────────────┐
                         │        Admin / Agent           │
                         │ (deployer holds both in slice) │
                         └───────────────┬────────────────┘
                                         │ admin / agent
        ┌──────────────┬────────────────┼──────────────────┬───────────────┐
        ▼              ▼                ▼                  ▼               ▼
┌──────────────┐ ┌─────────────┐ ┌──────────────────┐ ┌───────────────────────┐
│IdentityRegistry│ │IdentityGate │ │ConfidentialMMF    │ │ConfidentialMMFBalance │
│ERC-3643 IR     │ │HookModule   │ │BalanceCapModule   │ │CapModule (OZ module   │
│+ country       │◄┤(custom;     │ │(OZ module +       │ │  wrapper, see left)   │
│+ (later) claims│ │reverts)     │ │ ZamaEthereumConfig)│ └───────────┬───────────┘
└────────────────┘ └──────┬──────┘                       installed on │
                           │ installed on                              │
                           ▼                                           ▼
                  ┌─────────────────────────────────────────────────────┐
                  │           ConfidentialMMFShare                       │
                  │  ERC7984Rwa (agent/pause/block/freeze/force/recover) │
                  │  + ERC7984Hooked (runs modules above)                │
                  │  + auditor ACL grant on every _update                │
                  └───────────────────────┬───────────────────────────────┘
                                          │ handles + ACL
                                          ▼
                                 Auditor wallet (no on-chain
                                 plaintext; user-decrypt via
                                 Zama SDK)
```

### Components

1. **Identity Registry (ERC-3643)**
   Production: Tokeny T-REX `IdentityRegistry` + `IdentityRegistryStorage` + `TrustedIssuersRegistry` + `ClaimTopicsRegistry` + ONCHAINID.
   Slice: a whitelist `(wallet → country)` where `isVerified == contains`.

2. **`IdentityGateHookModule` (custom)**
   One reusable module instance can serve multiple tokens, each pointed at its own `IIdentityRegistry` and country allowlist via `installModule`'s `initData`. Reverts (`IdentityUnverified` / `CountryNotAllowed`) rather than silent-zeroing, matching how eligibility failures already behaved. Burns bypass it, matching T-REX.

3. **`ConfidentialMMFBalanceCapModule` (OZ's `ERC7984BalanceCapHookModule` + `ZamaEthereumConfig`)**
   The encrypted per-investor cap. The cap value itself is confidential (`euint64`, set via `setMaxBalance` with a proof); see [section 8](#8-where-id-push-back-on-scope) point 9 for why that is a real tradeoff versus a public prospectus cap.

4. **`ConfidentialMMFShare` (`ERC7984Rwa` + `ERC7984Hooked` + `ZamaEthereumConfig`)**
   Everything agent-side (mint, burn, pause, block, partial freeze, forced transfer, recovery) is `ERC7984Rwa`, unmodified. `_update` is overridden once, to add the auditor ACL grant after the inherited chain runs. `AndCall` callbacks and public disclose stay disabled ([section 12](#12-security-notes-for-the-build-team)).

5. **Auditor**
   A single address stored on the token, granted persistent ACL on the transferred amount and both parties' new balances after every `_update`, plus encrypted total supply. Rotation is not retroactive (FHEVM ACL is per-handle).

6. **Off-chain (not in this repo)**
   Investor app: encrypt transfer amount via the Zama SDK, submit `confidentialTransfer`, decrypt own balance. Auditor app: same SDK, decrypt whatever the ACL grants it. Tests use Forge `userDecrypt`/`encryptUint64` instead. Installing the balance-cap module with a real (non-test) initial cap also needs the SDK, since `setMaxBalance`/`onInstall` take an `externalEuint64` and a proof; see the deploy script's own note on this.

---

## 5. Transfer lifecycle (happy path)

1. Investor is registered in the Identity Registry with country + required claims (production).
2. Issuer allows that country on `IdentityGateHookModule` for this token.
3. Investor encrypts `amount` for the token contract (SDK `createEncryptedInput`); gets `(handle, inputProof)`.
4. Investor calls `confidentialTransfer(to, handle, proof)`.
5. `ConfidentialMMFShare._update` (via the inherited `ERC7984Rwa` → `ERC7984Hooked` chain):
   1. `FHE.fromExternal` verifies the proof.
   2. `ERC7984Rwa`: not paused, sender/recipient not blocked, sender's unfrozen balance covers the amount.
   3. `ERC7984Hooked` runs installed modules' `preTransfer`: `IdentityGateHookModule` reverts on identity/country failure; `ConfidentialMMFBalanceCapModule` returns an encrypted false if the projected balance would exceed the cap, folded into a silent-zero, not a revert.
   4. Base `ERC7984._update`: encrypted balance check, add/sub, ACL for holder + contract.
   5. Extra ACL: auditor on new handles.
   6. Emit `ConfidentialTransfer(from, to, amountHandle)`.
6. Holder and auditor can user-decrypt the new balance handles. The public sees addresses, not amounts.

Mint/burn: same `_update` path, via `confidentialMint`/`confidentialBurn`, agent-only. Mint still applies the identity gate and the holding cap. Burn bypasses the identity gate (matching T-REX) but does **not** bypass the blocklist on a normal call: `ERC7984Rwa` only bypasses sender restriction for the explicit `forceConfidentialTransferFrom`/`recoverAddress` selectors. Redeeming a blocked wallet goes through `forceConfidentialTransferFrom`, an explicit agent action, not a side effect of `burn`.

---

## 6. Compliance catalogue (what to build vs rewrite vs drop)

| Rule | Type | Status | Notes |
| --- | --- | --- | --- |
| KYC / `isVerified` | identity | Slice: whitelist. Production: T-REX IR | Public; reverts via `IdentityGateHookModule` |
| Country allowlist | identity | Slice | Public; same module |
| Pause | agent | Slice | `ERC7984Rwa`, agent-gated |
| Wallet freeze (full) | agent | Slice | `blockUser`/`unblockUser` via `ERC7984Restricted` (in `ERC7984Rwa`) |
| Partial token freeze | amount | Slice | `setConfidentialFrozen`/`confidentialAvailable` via `ERC7984Freezable` (in `ERC7984Rwa`) |
| Forced transfer | agent | Slice | `forceConfidentialTransferFrom`, bypasses pause/blocklist on the sender side only |
| Lost-key recovery | agent | Slice | `recoverAddress`, moves balance and frozen amount to a new wallet |
| Per-investor max holding (absolute) | amount | Slice (FHE) | `ConfidentialMMFBalanceCapModule`; cap itself is encrypted, not public (see pushback) |
| Min subscription / min ticket | amount | Phase 2 | Same `FHE.ge` + select shape; would be a small custom hook module |
| Max % of fund | amount | Phase 2 | Needs encrypted supply math |
| Max holders | count | Not installed in this slice | `ERC7984HolderCapHookModule` exists and does not obviously leak the count; a product decision, not a protocol blocker, see [pushback](#8-where-id-push-back-on-scope) |
| Transfer agent as ERC-7984 operator | operator | Phase 2 | `setOperator` is already inherited; not the same as disabled |

---

## 7. Out of scope (explicit)

- Full T-REX ONCHAINID, claim issuers, and modular compliance suite.
- Investor/auditor SDK apps and a live Sepolia demo (Forge tests stand in).
- `AndCall` callbacks and public disclose (disabled in the slice, not left as TODOs).
- NAV oracle, cash subscription/redemption rails, settlement vs T+0/T+1.
- Secondary market venue / matching.
- Hiding the transfer graph (addresses).
- Cross-chain, bridging, wrapping a public ERC-20 MMF into ERC-7984.
- ERC-20 / ERC-3643 Token interface compatibility for amounts.
- Production key management, KMS operations, and mainnet deployment.
- Gas optimisation and upgradeability.
- Multiple auditors, time-boxed auditor ACL, or view-only "regulator role" distinct from auditor.
- Interest accrual / share class equalisation (MMF NAV stays off-chain).
- Installing `ERC7984HolderCapHookModule` (available, not adopted here; see [section 6](#6-compliance-catalogue-what-to-build-vs-rewrite-vs-drop)).

---

## 8. Where I'd push back on scope

1. **"Use ERC-3643 as the permissioning layer" does not mean "deploy T-REX Token".**
   T-REX Token *is* an ERC-20. Putting ERC-7984 under it would just leak amounts through `Transfer(uint256)`. Permissioning = Identity Registry + agent controls. The token = ERC-7984.

2. **Do not keep `canTransfer(..., uint256 amount)`.**
   Any vendor who says "we'll wrap T-REX compliance as-is" is promising a plaintext amount. Amount modules must be rewritten against `euint64`. Identity modules can stay.

3. **Named auditor ≠ on-chain plaintext.**
   Oversight is ACL + off-chain decrypt. If the auditor's tool can only read ERC-20 `balanceOf`, it will not work. Budget an auditor client. If the regulator requires a *public* register of holdings, confidentiality is the wrong product.

4. **Max-holders is now a product decision, not a protocol blocker.**
   `ERC7984HolderCapHookModule` (OZ, v0.5) keeps the live count as an encrypted `euint64`, checks it silently, and does not emit the extra compliance-result event the balance-cap module does. This slice does not install it, cap **eligible** investors in the Identity Registry instead, but "you cannot do this without leaking a count" is no longer the reason not to; verify the module's leak surface directly before relying on this if it ever gets installed.

5. **Silent-zero vs revert is a product decision.**
   Encrypted cap failures should not revert (leaks the comparison). UX is worse: the tx succeeds with a zero move. The investor app must decrypt the returned amount handle. Do not "fix" this with a revert. Do not emit a `CapExceeded` event.

6. **ACL grants are per-handle and not retroactive.**
   Auditor rotation, identity recovery, and "please decrypt last quarter" are operational problems. Spec a re-grant / export playbook before promising auditability of history.

7. **euint64 + 6 decimals is the stack, not a suggestion.**
   Don't design 18-decimal share accounting without an explicit scaling layer.

8. **Who is already public.**
   If the asset manager wanted *anonymous* eligible holders, ERC-3643 is the wrong permissioning standard. Say that in the first partner meeting.

9. **The holding cap is confidential, not public, and that is a real tradeoff to flag.**
   Prospectus caps are often disclosed policy, and a public `uint64` is simpler to audit against the prospectus text. `ERC7984BalanceCapHookModule` makes the cap itself an encrypted `euint64`, set via `setMaxBalance` with a proof. Adopting the module as shipped means the cap is confidential too. If the product genuinely wants a *public* cap, fork the module's `_preTransfer` to compare against a plaintext threshold rather than assuming "install the OZ module" is a free choice.

---

## 9. Dependencies

| Dependency | Role | Channel |
| --- | --- | --- |
| ERC-3643 | Identity / eligibility semantics | Public EIP |
| Tokeny T-REX (production) | Full IR + claims | Public repo; **not** vendored in the slice |
| ERC-7984 | Confidential token interface | Public EIP (draft) |
| OpenZeppelin confidential contracts v0.5.3 | `ERC7984Rwa`, `ERC7984Hooked`, `ERC7984BalanceCapHookModule` | Public, audited diff release |
| `@openzeppelin/contracts` 5.7.0 | `AccessControl`, `Pausable`, `Multicall`, `EnumerableSet` (paginated `values`) | Public |
| `@fhevm/solidity` 0.11.1 | FHE Solidity library | Zama stable |
| `forge-fhevm` | Local host contracts + Forge test helpers | Public |
| Zama SDK (stable) | Encrypt inputs, user-decrypt; also needed to install the balance-cap module with a real cap | Needed for a real auditor app and a real deploy; **not** in this slice (Forge decrypts in tests) |
| Ethereum Sepolia or local FHEVM | Execution | Local is faster; Sepolia for a live demo |

No Zama-internal access required.

---

## 10. Sequence of work

1. **Catalogue the partner's rules** into identity vs amount vs agent vs "cannot do confidentially". Get sign-off. This is most of the project.
2. **Stand up T-REX Identity Registry** (or the slice whitelist) and country policy. No token yet.
3. **Deploy `ConfidentialMMFShare`** (`ERC7984Rwa` + `ERC7984Hooked`), install `IdentityGateHookModule` only. Prove unverified receivers revert; prove block/unblock, pause, partial freeze, forced transfer, and recovery all work via inherited `ERC7984Rwa` behavior.
4. **Install the encrypted holding cap** (`ConfidentialMMFBalanceCapModule`). Prove over-cap is a zero move; under-cap moves the amount; amounts and the cap itself stay encrypted.
5. **Wire named auditor ACL** and an off-chain decrypt path (Forge in this repo; Zama SDK next).
6. **Phase 2:** min ticket, `% of AUM`, transfer-agent operator productization, auditor app, Sepolia, and a decision on `ERC7984HolderCapHookModule`.
7. **Do not** start on NAV, wrappers, or ERC-20 compatibility. They fight the design.

Rough estimate: identity gates and adopting `ERC7984Rwa` are days, most of the risk was already retired by OpenZeppelin's audit. Composing the hook framework correctly and getting the auditor ACL layer right on a library this new is the highest-risk week. Full T-REX claims and auditor UX are the partner integration work.

---

## 11. Build slice (what is in `src/` and why)

**Slice:** `src/ConfidentialMMFShare.sol` (`ERC7984Rwa` + `ERC7984Hooked` + auditor ACL), `src/identity/IdentityGateHookModule.sol` (custom identity/country hook module), `src/ConfidentialMMFBalanceCapModule.sol` (thin `ZamaEthereumConfig` wrapper around OZ's `ERC7984BalanceCapHookModule`).

**Why this and not the rest of the design:**

| Other piece | Risk level |
| --- | --- |
| Identity registry | Low. ERC-3643 already specifies it; the slice is an unmodified whitelist. |
| Agent role, pause, block, partial freeze, forced transfer, recovery | Low. All `ERC7984Rwa`, audited, unmodified. |
| Encrypted balance cap logic | Low. `ERC7984BalanceCapHookModule` is OZ's own code, unmodified; only the config wrapper is ours. |
| Auditor SDK decrypt app | Real work, but integration, not a protocol question. If ACL is wrong on-chain, the app cannot fix it. |
| `% of encrypted AUM` | Harder arithmetic, but the same FHE select pattern as the cap. Prove the identity module and ACL layer first. |

The open question this slice proves: **whether a custom hook module can enforce ERC-3643-style identity checks (reverting, not silent-zero) correctly composed with OZ's own hook modules on `ERC7984Hooked`, and whether the named-auditor ACL grant still works cleanly layered on top of `ERC7984Rwa`'s own `_update` chain.** The 18 tests in `test/ConfidentialMMFShare.t.sol` are that proof: identity/country reverts, blocklist enforcement, encrypted cap silent-zero, auditor ACL, agent mint/burn/pause, forced transfer past a block, and lost-wallet recovery all pass against the real OZ v0.5.3 code, not a mock of it.

Demo-only shortcuts (do not ship):

- `IdentityRegistry.isVerified` = whitelist membership, not ONCHAINID claims.
- The deploy script grants the deployer both the admin role and the agent role. Production should separate them.
- `IdentityGateHookModule` is deployed once per environment here; a real deployment would decide whether to share one instance across tokens or deploy per-token.
- The balance-cap module is deployed but **not installed** by the deploy script: its initial cap needs a real Zama-SDK-produced encrypted input, which a `forge script` broadcast cannot produce. Install it in a follow-up transaction; see the script's own comment.
- `AndCall` and public disclose are **disabled** (`CallbacksDisabled` / `PublicDiscloseDisabled`).
- Auditor ACL is permanent and global, not per-investor delegation. `auditor == address(0)` skips grants silently; see [section 12](#12-security-notes-for-the-build-team).
- Forge `userDecrypt`/`encryptUint64` stand in for the Zama SDK throughout the test suite.

---

## 12. Security notes for the build team

- Always `FHE.fromExternal` (or `isAllowed` / `isSenderAllowed`) on incoming handles. Never accept a raw handle from the caller. The FHEVM ACL docs' confidential-ERC-20 inference attack applies.
- New handles do not inherit ACL. Every handle a contract creates or returns needs explicit `allowThis` + `allow(...)` calls; `ERC7984Rwa`, `ERC7984Hooked`, and the OZ hook modules already do this for their own handles, `ConfidentialMMFShare._update` only needs to add the auditor grant on top.
- `FHE.setCoprocessor` (via `ZamaEthereumConfig`) is per-contract, not global. Any independently-deployed contract that calls FHE operations, including a hook module, needs its own `ZamaEthereumConfig` inherited. Forgetting this on a new module is a real, easy-to-hit mistake; `src/ConfidentialMMFBalanceCapModule.sol` exists specifically because `ERC7984BalanceCapHookModule` does not ship with it.
- Do not `makePubliclyDecryptable` on balances. The slice overrides `requestDiscloseEncryptedAmount` / `discloseEncryptedAmount` to revert (`PublicDiscloseDisabled`): holders and auditors cannot make amounts publicly decryptable.
- Keep eligibility reverts (identity, in `IdentityGateHookModule`) and amount failures (select-zero, in the balance-cap module) on different paths on purpose. This split is now two separate hook modules instead of one function; do not merge them back into a single module that both reverts and silent-zeros, that reintroduces ambiguity about which failure mode a given rule uses.
- Base ERC7984 `_update` (v0.5.3) treats a first-time sender with zero balance like any other insufficient-balance case: silent-zero, not an `ERC7984ZeroBalance` revert. Confirmed against the pinned `ERC7984.sol`.
- `confidentialTransferAndCall` / `confidentialTransferFromAndCall` are inherited from ERC-7984 but **disabled in this slice** (`CallbacksDisabled`). Re-enable only with a reentrancy guard if a transfer agent needs them.
- `setOperator` / `confidentialTransferFrom` remain callable. Operator transfers still hit the full `ERC7984Rwa` + `ERC7984Hooked` chain plus the auditor ACL grant. Disable operators explicitly if v1 must be holder-only.
- The balance-cap module's projection uses `FHESafeMath.tryIncrease`, not raw `FHE.add`, so an overflowing projected balance does not wrap.
- `auditor == address(0)` skips ACL grants silently. The constructor allows it; production should set an auditor and consider rejecting a zero address outright.
- Installing or uninstalling a hook module is admin-gated (`_authorizeModuleChange`). Treat this the same as a code upgrade: a malicious or buggy module gets automatic ACL access to any handle the token can already access.
