# Confidential permissioned MMF shares

An asset manager runs a permissioned ERC-3643 money-market fund and wants a confidential share class on ERC-7984: same eligibility rules, plus a named auditor. This is the build spec for that: what the two standards can and can't do together, the target architecture, and the order the work should run in. The Solidity slice in `src/` de-risks the piece I was least sure of, an encrypted max-holding rule with auditor ACL. Everything else here is scoped but not built.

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
- Agent controls: pause, freeze wallet, mint/burn. T-REX also has forced transfer and lost-wallet recovery. **Not in this slice.**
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
- Proving "this address's encrypted balance is non-zero" to a *plaintext* counter (max-holders) without either leaking a bit or decrypting. See [section 8](#8-where-id-push-back-on-scope).

### OpenZeppelin confidential contracts (v0.4.0)

Use `ERC7984` as the token core. It already does the hard FHE accounting (safe increase/decrease, silent zero on underflow, ACL on new balances). We do **not** reimplement confidential ERC-20.

The build slice extends `_update` so **every** mint/burn/transfer path (including `confidentialTransferFrom`) hits identity + encrypted cap + auditor grants. Inherited `AndCall` and public disclose entrypoints are disabled ([section 12](#12-security-notes-for-the-build-team)).

---

## 4. Target architecture

```
                    ┌─────────────────────────────────────────┐
                    │              Issuer / Agent             │
                    │  (Owner in the slice; AgentRole in v1)  │
                    └───────────────┬─────────────────────────┘
                                    │ admin
          ┌─────────────────────────┼──────────────────────────┐
          ▼                         ▼                          ▼
 ┌─────────────────┐    ┌──────────────────────┐    ┌──────────────────┐
 │ IdentityRegistry│    │ ConfidentialMMFShare │    │ Auditor wallet   │
 │ ERC-3643 IR     │    │ ERC-7984 token       │    │ (no on-chain     │
 │ + country       │◄───│ + cleartext gates    │───►│  plaintext; ACL) │
 │ + (later) claims│    │ + FHE max holding    │    └────────┬─────────┘
 └─────────────────┘    └──────────────────────┘             │
          ▲                         │                        │ user-decrypt
          │ isVerified / country    │ handles                ▼
   Investors (EOA / smart wallet)   │              Zama SDK (stable)
                                    ▼
                         FHEVM host (ACL, Executor,
                         InputVerifier, KMSVerifier)
```

### Components

1. **Identity Registry (ERC-3643)**  
   Production: Tokeny T-REX `IdentityRegistry` + `IdentityRegistryStorage` + `TrustedIssuersRegistry` + `ClaimTopicsRegistry` + ONCHAINID.  
   Slice: a whitelist `(wallet → country)` where `isVerified == contains`.

2. **Confidential share token (ERC-7984)**  
   OpenZeppelin `ERC7984` + `ZamaEthereumConfig`. Name/symbol public; decimals 6; balances encrypted.

3. **Cleartext eligibility (kept from ERC-3643 transfer conditions)**  
   On every `_update` except burns (`to == address(0)`):
   - token not paused (`whenNotPaused` is on `_update`, so pause also blocks mint/burn)
   - neither wallet frozen
   - `from` (if not mint) `isVerified`
   - `to` `isVerified`
   - `to`'s country is allowed

   Burns skip identity/freeze/country, so the issuer can still redeem a frozen wallet.
   These revert in the clear. That leaks eligibility, which ERC-3643 already leaks. Do not encrypt KYC status; the partner already runs a permissioned token.

4. **Confidential amount-compliance (new)**  
   Amount rules cannot use T-REX `ICompliance.canTransfer(from,to,uint256)`. They consume `euint64` and return an `ebool`, applied with `FHE.select`.

   This slice inlines the one rule in `_applyConfidentialHoldingCap`. Extract a module only if rules multiply; do not revive plaintext `canTransfer`.

   Rule, public parameter: `projectedBalance <= maxHoldingPerInvestor`.
   `maxHoldingPerInvestor` must be **> 0** (constructor and `setMaxHoldingPerInvestor` reject 0). Zero is invalid prospectus policy, not "unlimited".

   Failure mode: **do not revert**. Zero the transferred amount. Same as ERC-7984 insufficient-balance. Observers cannot tell "capped" from "insufficient" from "zero transfer".

5. **Auditor**  
   A single address stored on the token. After each balance change, the token grants that address persistent ACL on:
   - the transferred amount handle
   - `from` and `to` new balances
   - encrypted total supply (AUM in share units)

   The auditor runs the Zama SDK user-decrypt flow off-chain. They never need investor keys. Rotation = `setAuditor` + *new* handles get the new ACL; **old handles are not retroactively granted** (FHEVM ACL is per-handle). A rotation playbook must re-grant or re-encrypt.

6. **Off-chain (not in this repo)**  
   Investor app: encrypt transfer amount, submit `confidentialTransfer`, decrypt own balance.  
   Auditor app: list ACL'd handles from events, decrypt via Zama SDK.  
   Tests use Forge `userDecrypt` instead. Issuer ops (mint/burn, freeze, identity) are on-chain in the slice.

---

## 5. Transfer lifecycle (happy path)

1. Investor is registered in the Identity Registry with country + required claims (production).
2. Issuer allows that country on the token.
3. Investor encrypts `amount` for the token contract (SDK `createEncryptedInput`); gets `(handle, inputProof)`.
4. Investor calls `confidentialTransfer(to, handle, proof)`.
5. Token:
   1. `FHE.fromExternal` verifies the proof.
   2. Cleartext eligibility: pause / freeze / `isVerified` / country. Revert if fail.
   3. Encrypted cap: `FHE.le(balance[to] + amount, maxHolding)`. Select amount or 0.
   4. ERC-7984 `_update`: encrypted balance check, add/sub, ACL for holder + contract.
   5. Extra ACL: auditor on new handles.
   6. Emit `ConfidentialTransfer(from, to, amountHandle)`.
6. Holder and auditor can user-decrypt the new balance handles. The public sees addresses, not amounts.

Mint/burn: same `_update` path. Mint still applies the holding cap (subscription limit). Burn (`to == address(0)`) skips eligibility, so the issuer can redeem a frozen wallet. Pause blocks mint and burn as well as transfers. Mint/burn are owner-only in this slice.

---

## 6. Compliance catalogue (what to build vs rewrite vs drop)

| Rule | Type | Status | Notes |
| --- | --- | --- | --- |
| KYC / `isVerified` | identity | Slice: whitelist. Production: T-REX IR | Public |
| Country allowlist | identity | Slice | Public |
| Pause | agent | Slice | Public; blocks mint/burn/transfer |
| Wallet freeze | agent | Slice | Public; full-wallet only; burns still allowed |
| Per-investor max holding (absolute) | amount | Slice (FHE) | Policy public and > 0; check encrypted |
| Min subscription / min ticket | amount | Phase 2 | `FHE.ge(amount, min)` then select |
| Max % of fund | amount | Phase 2 | Needs encrypted supply math |
| Max holders | count | **Do not ship on-chain** | [See pushback](#8-where-id-push-back-on-scope) |
| Partial token freeze | amount | Phase 2 | OZ ships `ERC7984Freezable` with this pattern already; wire it in, don't hand-roll it |
| Forced transfer | agent | Phase 2 | Agent specifies an encrypted amount, or moves the whole balance |
| Lost-key recovery | agent | Phase 2 | Re-ACL the encrypted balance to the new wallet; do not print a plaintext amount |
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
- Gas optimisation, upgradeability, and pausable-by-regulator besides the issuer.
- Multiple auditors, time-boxed auditor ACL, or view-only "regulator role" distinct from auditor.
- Interest accrual / share class equalisation (MMF NAV stays off-chain).

---

## 8. Where I'd push back on scope

1. **"Use ERC-3643 as the permissioning layer" does not mean "deploy T-REX Token".**  
   T-REX Token *is* an ERC-20. Putting ERC-7984 under it would just leak amounts through `Transfer(uint256)`. Permissioning = Identity Registry + agent controls. The token = ERC-7984.

2. **Do not keep `canTransfer(..., uint256 amount)`.**  
   Any vendor who says "we'll wrap T-REX compliance as-is" is promising a plaintext amount. Amount modules must be rewritten against `euint64`. Identity modules can stay.

3. **Named auditor ≠ on-chain plaintext.**  
   Oversight is ACL + off-chain decrypt. If the auditor's tool can only read ERC-20 `balanceOf`, it will not work. Budget an auditor client. If the regulator requires a *public* register of holdings, confidentiality is the wrong product.

4. **Partial freeze and max-holders fight confidentiality.**  
   - Partial freeze needs an encrypted frozen-amount field and `FHE.le(amount, freeBalance)`. OpenZeppelin's `ERC7984Freezable`, in the same dependency already vendored here, implements exactly that; extend it instead of hand-rolling it. v1 is wallet-level freeze only.  
   - Max-holders needs a plaintext count of non-zero balances. `FHE.ne(balance, 0)` is an `ebool`; turning it into a public counter either decrypts or leaks a bit per transfer. For an MMF, cap **eligible** investors in the Identity Registry instead of counting live positions on-chain.

5. **Silent-zero vs revert is a product decision.**  
   Encrypted cap failures should not revert (leaks the comparison). UX is worse: the tx succeeds with a zero move. The investor app must decrypt the returned amount handle. Do not "fix" this with a revert. Do not emit a `CapExceeded` event.

6. **ACL grants are per-handle and not retroactive.**  
   Auditor rotation, identity recovery, and "please decrypt last quarter" are operational problems. Spec a re-grant / export playbook before promising auditability of history.

7. **euint64 + 6 decimals is the stack, not a suggestion.**  
   Don't design 18-decimal share accounting without an explicit scaling layer.

8. **Who is already public.**  
   If the asset manager wanted *anonymous* eligible holders, ERC-3643 is the wrong permissioning standard. Say that in the first partner meeting.

---

## 9. Dependencies

| Dependency | Role | Channel |
| --- | --- | --- |
| ERC-3643 | Identity / eligibility semantics | Public EIP |
| Tokeny T-REX (production) | Full IR + claims | Public repo; **not** vendored in the slice |
| ERC-7984 | Confidential token interface | Public EIP (draft) |
| OpenZeppelin confidential contracts v0.4.0 | `ERC7984` implementation | Public |
| `@fhevm/solidity` 0.11.1 | FHE Solidity library | Zama stable |
| `forge-fhevm` | Local host contracts + Forge test helpers | Public |
| Zama SDK (stable) | Encrypt inputs, user-decrypt | Needed for a real auditor app; **not** in this slice (Forge decrypts in tests) |
| Ethereum Sepolia or local FHEVM | Execution | Local is faster; Sepolia for a live demo |

No Zama-internal access required.

---

## 10. Sequence of work

1. **Catalogue the partner's rules** into identity vs amount vs agent vs "cannot do confidentially". Get sign-off. This is most of the project.
2. **Stand up T-REX Identity Registry** (or the slice whitelist) and country policy. No token yet.
3. **Deploy ERC-7984 share token** with identity gates only (no amount rules). Prove unverified receivers revert.
4. **Add confidential max-holding** (this slice). Prove over-cap is a zero move; under-cap moves the amount; amounts stay encrypted.
5. **Wire named auditor ACL** and an off-chain decrypt path (Forge in this repo; Zama SDK next).
6. **Issuer ops:** pause, wallet freeze, encrypted mint/burn.
7. **Phase 2:** min ticket, encrypted partial freeze, recovery, operator/transfer-agent, `% of AUM`, auditor app, Sepolia.
8. **Do not** start on NAV, wrappers, or ERC-20 compatibility. They fight the design.

Rough estimate: identity gates take days. Encrypted cap plus ACL is the highest-risk week. Full T-REX claims and auditor UX are the partner integration work.

---

## 11. Build slice (what is in `src/` and why)

**Slice:** `ConfidentialMMFShare._update`: identity/country/freeze in the clear, max-holding under FHE, auditor `FHE.allow` on new handles.

**Why this piece carries the risk, not the rest of the design:**

| Other piece | Risk level |
| --- | --- |
| Identity registry | Low. ERC-3643 already specifies it. |
| Plain ERC-7984 token | Low. OZ already ships it. |
| Auditor SDK decrypt app | Nontrivial work, but integration, not a protocol question. If ACL is wrong on-chain, the app cannot fix it. |
| `% of encrypted AUM` | Harder arithmetic, but the same FHE select pattern as the cap. Prove the cap first. |
| Partial freeze / recovery | Operational; depends on ACL-on-new-handles already working. |

The open question this slice proves: **whether an ERC-3643-style amount rule can run without a plaintext `uint256`, without reverting, and still leave a named auditor able to decrypt.** The tests in `test/ConfidentialMMFShare.t.sol` are that proof.

Demo-only shortcuts (do not ship):

- `IdentityRegistry.isVerified` = whitelist membership, not ONCHAINID claims.
- Owner and agent are the same address (`Ownable`).
- `mintClear` trivially encrypts a plaintext subscription (issuer already knows it). Tests prefer `mint` with `encryptUint64`.
- No `IAgentRole`, no batch APIs, no forced transfer, no recovery.
- Inherited `setOperator` / `confidentialTransferFrom` still work (they hit `_update`). No transfer-agent product on top.
- `AndCall` and public disclose are **disabled** (`CallbacksDisabled` / `PublicDiscloseDisabled`).
- Auditor ACL is permanent and global, not per-investor delegation. `auditor == address(0)` skips grants.
- Forge `userDecrypt` stands in for the Zama SDK.

---

## 12. Security notes for the build team

- Always `FHE.fromExternal` (or `isAllowed` / `isSenderAllowed`) on incoming handles. Never accept a raw handle from the caller. The FHEVM ACL docs' confidential-ERC-20 inference attack applies.
- New handles do not inherit ACL. Every `_update` result must `allowThis` + `allow(holder)` + `allow(auditor)`.
- Do not `makePubliclyDecryptable` on balances. The slice overrides `requestDiscloseEncryptedAmount` / `discloseEncryptedAmount` to revert (`PublicDiscloseDisabled`): holders and auditors cannot make amounts publicly decryptable.
- Keep eligibility reverts (identity) and amount failures (select-zero) on different paths on purpose.
- `confidentialTransferAndCall` / `confidentialTransferFromAndCall` are inherited from ERC-7984 but **disabled in this slice** (`CallbacksDisabled`). Re-enable only with a reentrancy guard if a transfer agent needs them.
- `setOperator` / `confidentialTransferFrom` remain callable. Operator transfers still hit identity + cap + auditor ACL. Disable operators explicitly if v1 must be holder-only.
- `maxHoldingPerInvestor` must be > 0. Zero is rejected in the constructor and setter (not treated as unlimited), so the FHE cap cannot be skipped by a "disabled" policy value.
- Cap projection uses wrapping `FHE.add`. Keep `maxHoldingPerInvestor` well below `type(uint64).max` (true for any realistic 6-decimal MMF cap). Actual balance updates in OZ `_update` use `FHESafeMath`.
- `auditor == address(0)` skips ACL grants. The constructor allows it; production should set an auditor.
- Trivial encryption (`FHE.asEuint64(clear)`) is only for issuer mint shortcuts and public policy parameters (`maxHolding`). Never for investor transfers.
