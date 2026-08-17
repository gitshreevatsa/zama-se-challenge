# Confidential permissioned MMF shares

Zama SE take-home: an asset manager already issues a permissioned ERC-3643 token and wants a **confidential** share class (ERC-7984) with the same eligibility rules and a named auditor.

**Asset:** tokenised money-market fund shares.

This repo is a small, sharp slice — not a full T-REX + ERC-7984 production stack.

| Deliverable | Where |
| --- | --- |
| Design spec a build team can follow | [`DESIGN.md`](./DESIGN.md) |
| The uncertain piece, built | [`src/ConfidentialMMFShare.sol`](./src/ConfidentialMMFShare.sol) |
| Why this slice, what’s next, AI use | [`APPROACH.md`](./APPROACH.md) |

The slice proves three things in one `_update` hook:

1. **WHO stays public** — ERC-3643-style identity, country, freeze, pause revert in the clear.
2. **HOW MUCH stays encrypted** — a per-investor cap is enforced with `FHE.le` + `FHE.select` (over-cap = zero move, no revert).
3. **A named auditor can decrypt** — the token grants FHE ACL on new balances, transfer amounts, and encrypted supply. Strangers cannot.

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

Expected: `ConfidentialMMFShareTest` passes, including:

- unverified / wrong-country / frozen receivers revert
- verified investors move an encrypted amount
- an over-cap transfer **succeeds but moves 0**
- the auditor is on the FHE ACL for holder balances; a stranger is not

Copy `.env.example` only if you deploy:

```bash
cp .env.example .env
# edit PRIVATE_KEY / AUDITOR_ADDRESS if needed — never commit .env
```

---

## Optional: deploy locally

Tests are the intended demo. A local chain deploy needs FHEVM host contracts first.

```bash
# terminal 1
anvil

# terminal 2 — from a clone of https://github.com/zama-ai/forge-fhevm
./deploy-local.sh

# terminal 3 — this repo
source .env
forge script script/DeployConfidentialMMF.s.sol --rpc-url http://127.0.0.1:8545 --broadcast
```

Sepolia is the same script with `--rpc-url $SEPOLIA_RPC_URL` after host contracts / coprocessor are available on that network. I did not spend the budget on a live deploy; see `APPROACH.md`.

---

## What is demo-only

Marked in code and in `DESIGN.md` §11:

- Identity registry is a country whitelist, not ONCHAINID claims
- Owner == agent
- `mintClear` uses trivial encryption
- No forced transfer, recovery, or auditor app
- Inherited ERC-7984 operators still work; `AndCall` and public disclose are disabled

---

## Layout

```
DESIGN.md
APPROACH.md
src/identity/IdentityRegistry.sol   # ERC-3643-shaped whitelist
src/ConfidentialMMFShare.sol        # ERC-7984 + gates + FHE cap + auditor ACL
test/ConfidentialMMFShare.t.sol
script/DeployConfidentialMMF.s.sol
.env.example
```
