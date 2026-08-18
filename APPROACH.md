# APPROACH.md

Here's what I'd do with more time, and how AI fit into this take-home.

## If I had more time

The slice is built on OpenZeppelin confidential-contracts v0.5.3 (`ERC7984Rwa` + `ERC7984Hooked`), so pause, block, partial freeze, forced transfer, and recovery come from the audited RWA stack rather than custom Solidity. What's left if I had more time:

1. **Replace the whitelist with real ERC-3643 identity.**
   Wire Tokeny T-REX `IdentityRegistry` + claim topics + trusted issuers so `isVerified` means "has the right claims", not "is on a mapping". `IdentityGateHookModule` already takes any `IIdentityRegistry`; this is a drop-in swap, not a rewrite.

2. **Auditor client with the Zama SDK (stable).**
   Forge `userDecrypt` proves ACL in-process. A short script that user-decrypts `confidentialBalanceOf` and `confidentialTotalSupply` against Sepolia is what an auditor would actually run. The same SDK call is also required to install the balance-cap module with a real cap value; the deploy script deploys it but cannot install it without a genuine encrypted input. I would do this before any more Solidity.

3. **Min ticket.**
   Same `FHE.ge` + `select` pattern as the cap, as a second custom hook module alongside `IdentityGateHookModule`.

4. **Decide on `ERC7984HolderCapHookModule`.**
   OZ ships an encrypted max-holders module; I checked its source and it doesn't obviously leak the live count. Whether to actually install it on this token is a product call (cap eligible investors in the registry instead, or cap live positions), not a protocol blocker. I'd want a partner conversation before installing it, not a unilateral engineering decision.

5. **Auditor rotation and historical handles.**
   `FHE.allow` is per-handle. `setAuditor` does not rewrite history. I would spec a re-grant pass (issuer-held handles) or an export of KMS-decryptable snapshots, and test rotation.

6. **Decide the inherited operator surface.**
   `AndCall` and public disclose are already disabled. `setOperator` / `confidentialTransferFrom` are still live and correctly hit the full `ERC7984Rwa` + `ERC7984Hooked` chain. For a regulated v1 I would either disable operators until a transfer-agent flow exists, or productize expiry + an allowlisted agent.

7. **`% of AUM` concentration.**
   `FHE.le(FHE.mul(projected, 100), FHE.mul(supply, maxPercent))` is possible, easy to get rounding wrong, and still only produces an `ebool`. Worth a second slice, not a pile-on.

8. **Sepolia deploy + a 3–5 min recording.**
   Local Forge is the right iteration loop. A Sepolia run would only show host-contract ACL + SDK decrypt, not more protocol.

I would **not** spend more time on: a full T-REX Token wrapper, ERC-20 views, NAV, UI, or re-enabling `AndCall` / public disclose without a product reason.

---

## AI assistance

I paired with Cursor (Grok) through this, mainly for the mechanical parts. Here's the actual breakdown.

**What I decided, not the tool:**

- ERC-3643 as the identity layer, ERC-7984 as the token, amount rules rewritten for FHE, the auditor modeled as ACL rather than `balanceOf`
- Which slice to build, and what to push back on (plaintext `canTransfer`, max-holders, partial freeze, ERC-20 compatibility)
- A failed cap check zeroes out instead of reverting; WHO stays public on purpose

These are the engineering judgment calls this challenge is actually testing for.

**Where it helped:**

- Scaffolded the Foundry/Soldeer config off the public FHEVM template
- Helped with editing `DESIGN.md` and this README into something closer to what a build team could follow
- Got a Foundry + `forge-fhevm` layout matching Zama's current template instead of an outdated Hardhat sample
- Worked as a co reviewer for the approaches I took and the tests I wrote
- Wrote the AGENTS.md file with some supervision

**Where it fell short:**

- First contract draft was missing an import (`ebool`) and would have quietly reimplemented parts of ERC-7984 if I hadn't checked the OZ source myself
- Couldn't fetch "read this EIP page" style URLs; I read the EIP text directly instead
- Confidently wrong about FHE APIs that drift across versions, mixing up `isSenderAllowed` with `isAllowed`, `fromExternal` with raw handles. I stopped trusting it there and used the pinned `ERC7984.sol` and Zama's ACL examples as the source of truth

If a line in the spec and a line in the contract ever disagree, believe the tests in `test/ConfidentialMMFShare.t.sol`. Those are what I ran.
