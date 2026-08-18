# Confidential permissioned MMF shares

A Zama SE take-home. An asset manager already issues a permissioned ERC-3643 token and wants a confidential share class on ERC-7984, tokenised money-market fund shares, keeping the same eligibility rules and adding a named auditor.

This repo is a small, sharp slice, not a full T-REX + ERC-7984 production stack.

| Deliverable | Where |
| --- | --- |
| Design spec a build team can follow | [`DESIGN.md`](./DESIGN.md) |
| The uncertain piece, built | [`src/ConfidentialMMFShare.sol`](./src/ConfidentialMMFShare.sol) |
| Why this slice, what's next, AI use | [`APPROACH.md`](./APPROACH.md) |
| Context for an AI coding agent extending this | [`AGENTS.md`](./AGENTS.md) |

## What this proves

The token is OpenZeppelin's audited `ERC7984Rwa` + `ERC7984Hooked` (v0.5.3), with two hook modules installed and one small override on top. Three things come out of that:

1. **WHO stays public.** ERC-3643-style identity and country checks (a custom hook module) revert in the clear; block, pause, and partial freeze come from `ERC7984Rwa` unmodified.
2. **HOW MUCH stays encrypted.** A per-investor cap runs as OZ's own `ERC7984BalanceCapHookModule`. Over-cap means a zero move, not a revert.
3. **A named auditor can decrypt.** The one custom override in this repo grants FHE ACL on new balances, transfer amounts, and encrypted supply after every transfer. Strangers cannot.

---

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (latest `forge`, with Soldeer)
- Git

No Zama access, no paid RPC, and no `.env` is required to run tests. `forge-fhevm` deploys mock FHEVM host contracts inside Forge.

---

## Setup, run, test

```bash
git clone <this-repo>
cd zama-se-challenge

# install Solidity deps (forge-fhevm, FHEVM lib, OZ confidential contracts, forge-std)
forge soldeer install

forge build
forge test -vvv
```

Expected: `ConfidentialMMFShareTest` passes 18 tests, including:

- unverified / wrong-country / blocked receivers revert
- verified investors move an encrypted amount
- an over-cap transfer **succeeds but moves 0**
- a blocked account can still be moved by an agent's forced transfer, but not by a normal one
- a lost wallet's balance recovers to a new address
- the auditor is on the FHE ACL for holder balances; a stranger is not

Copy `.env.example` only if you deploy:

```bash
cp .env.example .env
# edit PRIVATE_KEY / AUDITOR_ADDRESS if needed. Never commit .env
```

---

## Optional: deploy locally

Tests are the intended demo. A local chain deploy needs FHEVM host contracts first.

```bash
# terminal 1
anvil

# terminal 2, from a clone of https://github.com/zama-ai/forge-fhevm
./deploy-local.sh

# terminal 3, this repo
source .env
forge script script/DeployConfidentialMMF.s.sol --rpc-url http://127.0.0.1:8545 --broadcast
```

Sepolia is the same script with `--rpc-url $SEPOLIA_RPC_URL`. I did not spend the budget on a live deploy; see [APPROACH.md](./APPROACH.md).

---

## What is demo-only

Marked in code and in [DESIGN.md §11](./DESIGN.md#11-build-slice-what-is-in-src-and-why):

- Identity registry is a country whitelist, not ONCHAINID claims
- The deploy script grants the deployer both the admin role and the agent role
- The balance-cap module is deployed but not installed by the deploy script; it needs a real Zama-SDK-produced encrypted input, not something a `forge script` broadcast can supply
- No auditor app
- Inherited ERC-7984 operators still work; `AndCall` and public disclose are disabled

Not demo-only, genuinely built via OpenZeppelin's `ERC7984Rwa` (v0.5.3): agent-gated pause, full-wallet block, confidential partial freeze, forced transfer, and lost-wallet recovery.

---

## Layout

```
DESIGN.md
APPROACH.md
AGENTS.md                                 # context for an AI agent building on this
src/identity/IdentityRegistry.sol         # ERC-3643-shaped whitelist
src/identity/IdentityGateHookModule.sol   # custom ERC7984Hooked module: identity + country
src/ConfidentialMMFBalanceCapModule.sol   # OZ's balance-cap hook module + ZamaEthereumConfig
src/ConfidentialMMFShare.sol              # ERC7984Rwa + ERC7984Hooked + auditor ACL
test/ConfidentialMMFShare.t.sol
script/DeployConfidentialMMF.s.sol
.env.example
```

---

## Why AGENTS.md exists

`AGENTS.md` is a separate doc, not a repeat of `DESIGN.md`. Since most build teams now hand parts of the work to an AI agent, it's worth being explicit about that seam: `DESIGN.md` argues for the choices, `AGENTS.md` is the operational checklist, build order, edge cases, ground-truth hierarchy for when the model's training knowledge of these APIs is stale, so an agent picking up this repo doesn't have to re-derive any of it or miss a case that's already been thought through.
