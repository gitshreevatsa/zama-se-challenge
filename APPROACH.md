# APPROACH.md

I'm Shreyas. This is what I would actually do with more time, and how I used AI on this take-home.

## If I had more time

1. **Replace the whitelist with real ERC-3643 identity.**  
   Wire Tokeny T-REX `IdentityRegistry` + claim topics + trusted issuers so `isVerified` means “has the right claims”, not “is on a mapping”. The token’s `IIdentityRegistry` surface is already the seam.

2. **Auditor client with the Zama SDK (stable).**  
   Forge `userDecrypt` proves ACL in-process. A short script that user-decrypts `confidentialBalanceOf` and `confidentialTotalSupply` against Sepolia is what an auditor would actually run. I would do this before any more Solidity.

3. **Min ticket and encrypted free-balance (partial freeze).**  
   Same `FHE.ge` / `FHE.le` + `select` pattern as the cap. Partial freeze is the next compliance rule a transfer agent will ask for.

4. **Auditor rotation and historical handles.**  
   `FHE.allow` is per-handle. `setAuditor` does not rewrite history. I would spec a re-grant pass (issuer-held handles) or an export of KMS-decryptable snapshots, and test rotation.

5. **Decide the inherited operator surface.**  
   `AndCall` and public disclose are already disabled. `setOperator` / `confidentialTransferFrom` are still live and correctly hit `_update`. For a regulated v1 I would either disable operators until a transfer-agent flow exists, or productize expiry + an allowlisted agent.

6. **`% of AUM` concentration.**  
   `FHE.le(FHE.mul(projected, 100), FHE.mul(supply, maxBps))` — possible, easy to get rounding wrong, and still only produces an `ebool`. Worth a second slice, not a pile-on.

7. **Sepolia deploy + a 3–5 min recording.**  
   Local Forge is the right iteration loop. A Sepolia run would only show host-contract ACL + SDK decrypt, not more protocol.

I would **not** spend more time on: a full T-REX Token wrapper, ERC-20 views, max-holders counters, NAV, UI, or re-enabling `AndCall` / public disclose without a product reason.

---

## AI assistance

I used Cursor (Grok) as a pairing tool for this take-home.

**What I used it for**

- Reading ERC-3643, ERC-7984, Zama FHEVM ACL docs, OpenZeppelin `ERC7984`, and `forge-fhevm` setup, and turning that into the split in `DESIGN.md`.
- Scaffolding Foundry/Soldeer config from the public FHEVM Foundry template (pinned versions, remappings).
- Drafting Solidity and Forge tests, then iterating on compile/test failures.
- A second pass to disable inherited disclose / `AndCall`, reject `maxHolding == 0`, and add the extra tests a reviewer would ask for.
- Editing `DESIGN.md` / `README.md` so the spec is something a build team could follow.

**What I did not outsource**

- The architectural call: ERC-3643 as identity, ERC-7984 as the token, amount rules rewritten for FHE, auditor as ACL not as `balanceOf`.
- Which slice to build (encrypted cap + auditor grants on `_update`) and what to push back on (plaintext `canTransfer`, max-holders, partial freeze, ERC-20 compatibility).
- The silent-zero vs revert decision, and treating WHO as public on purpose.

**What worked**

- Fast traversal of public docs and the OZ `_update` path, so the slice could inherit `ERC7984` instead of reimplementing confidential accounting.
- Getting a Foundry + `forge-fhevm` layout that matches Zama’s current template rather than an outdated Hardhat sample.

**What did not**

- First-pass contract drafts missed imports (`ebool`) and would have reimplemented ERC-7984 badly if I had not checked the OZ source.
- Docs fetch for “ask the EIP page” style URLs failed; the actual EIP text was the source of truth.
- AI is confident about FHE APIs that drift (`isSenderAllowed` vs `isAllowed`, `fromExternal` vs raw handles). I treated the pinned `ERC7984.sol` and Zama ACL examples as canonical, not the chat.

If a line in the spec and a line in the contract disagree, the tests in `test/ConfidentialMMFShare.t.sol` are the intended behaviour.
