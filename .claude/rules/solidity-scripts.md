---
paths:
  - "script/**/*.sol"
---
# Solidity scripts (script/)

Auto-loads when you edit `script/` files. General Solidity style (named imports, ordering, naming) still applies; run `forge fmt`.

## Structure
Split large deploys into focused scripts — `DeployToken.s.sol`, `DeployVault.s.sol` — plus an orchestrator `Deploy.s.sol` whose `run()` instantiates and calls each.

## Code-length prechecks
- Never add a code-length / `extcodesize` presence precheck whose only effect is converting, renaming, or moving an already fail-closed empty-return / ABI-decode / `extcodesize` revert into a custom error or an earlier revert. Any deployed contract passes such a check, so it cannot validate intended address identity, expected interface, or state; address correctness is manual/off-chain.
- Do not add a custom error, interface, test, or doc entry solely to label such a check; let the first direct call requiring return data fail closed on its own.
- Allowed only for a proven behavioral gate (artifact reuse vs deploy, salt-consumed/idempotency/logging state detection), proven silent-success prevention the next operation does not catch (clone/`delegatecall` to a codeless implementation; ERC-20 empty-return semantics), or a semantic contract-account presence gate where code presence itself is the enforced property. Require explicit proof: a trace or regression test showing observable behavior differs when the check is removed (and, for silent-success prevention, that the next operation does not already fail closed); without that proof, omit the check; when in doubt, omit it. Keep only the minimal revert/error and test justified by the proven behavior, and remove existing label-only checks with their dedicated errors/interfaces/tests/docs when touching that code.
- Canonical rule: `.harness/runtime/editing-conventions.md` `Code-Length Prechecks` governs scope and spec-revision requirements.

## No hardcoded config or secrets
- Read config from env: `vm.envAddress("ADMIN_ADDRESS")`, `vm.envOr("INITIAL_SUPPLY", uint256(1_000_000 ether))`.
- Keys never in source. This repo's deploy scripts inherit `BaseScript` (`script/lib/BaseScript.s.sol`); its `setUp()` unconditionally requires the `PRIVATE_KEY` environment variable (`privateKey = vm.envUint("PRIVATE_KEY")`). The `script/ops/*.sh` wrappers `source "$repo_root/.env"` and call `forge script …` directly — they pass **no** `--account`/`--ledger` flags.
- The current code path supports only the `PRIVATE_KEY` env-based flow; there is no keystore or hardware-wallet (`--account`/`--ledger`) flow. Supporting one requires first changing `BaseScript`.

## Broadcast & logging
- `vm.startBroadcast()` … `vm.stopBroadcast()` wraps **multiple** transactions; `vm.broadcast()` wraps a **single** call — choose accordingly.
- For multi-step deploys within one script, keep `startBroadcast()` open across all steps (it persists until `stopBroadcast()`). To resume a deployment whose transactions failed or timed out, re-run with `forge script … --resume` (CLI; resubmits from the broadcast log without re-simulating).
- State changes (`new Contract(...)`, sending transactions) must be inside the broadcast region; pure computation/reads can be outside.
- Log results for verification:

```solidity
console.log("Token deployed at:", address(token));
console.log("Chain ID:", block.chainid);
console.log("Deployer:", msg.sender);
```

## Running
- **Simulate before broadcasting**: omitting `--broadcast` is a dry-run/simulate; confirm the trace is correct, then add `--broadcast`.
- Actual entry points are the `script/ops/*.sh` wrappers, e.g. `script/ops/deploy.sh` and `script/ops/yieldDeploy.sh`. They `source "$repo_root/.env"` (so `PRIVATE_KEY` must be set there) then run `forge script …` directly — **no** `--account`/`--ledger`. This differs from the generic upstream `--account deployer` / `--ledger` example below.

```bash
# 1) Simulate (dry-run): omit --broadcast
forge script script/Deploy.s.sol --rpc-url $RPC_URL
# 2) Real broadcast + verify
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --account deployer --verify
# Hardware signing: use --ledger instead of --account
```

## Key management
| Environment | Key source |
|---|---|
| Local (anvil) | Anvil default keys — publicly known, never on real networks |
| Testnet / Mainnet | Env var `PRIVATE_KEY` via `BaseScript.setUp()` (loaded from `.env` by `script/ops/*.sh`) |

Keep `.env` out of VCS (`.gitignore` lists `.env` and `.env.*`, with `!.env.example` for the committed template); required vars are documented in the root `.env.example`.
