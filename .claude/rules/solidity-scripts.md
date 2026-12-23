---
paths:
  - "script/**/*.sol"
---
# Solidity scripts (`script/`)

Repo-specific script conventions (general Solidity style and `forge fmt` still apply).

## Structure & Code-Length Prechecks
- Split large deploys into focused scripts (`Deploy*.s.sol`) orchestrated by a top-level `run()`.
- Follow `.harness/runtime/editing-conventions.md` for **Code-Length Prechecks** (no label-only `code.length` checks; allowed only for proven behavioral gates like artifact-reuse vs deploy or salt-consumed detection).

## Keys, Config & Entrypoints
- Never hardcode secrets or chain config; read config via `vm.envAddress` / `vm.envOr` (`.env` stays out of VCS; required vars live in `.env.example`).
- Deploy scripts inherit `BaseScript` (`script/lib/BaseScript.s.sol`), whose `setUp()` unconditionally requires `PRIVATE_KEY` via `vm.envUint("PRIVATE_KEY")`.
- Actual operator entrypoints are `script/ops/*.sh` (e.g. `deploy.sh`, `yieldDeploy.sh`), which `source "$repo_root/.env"` and run `forge script` directly — there is currently **no** `--account` or `--ledger` keystore/HW-wallet flow without first modifying `BaseScript`.

## Broadcast & Simulation
- Always dry-run (omit `--broadcast`) and verify traces before broadcasting. Use `forge script ... --resume` to recover failed/timed-out multi-tx broadcasts.
- Keep all state-changing calls inside `vm.startBroadcast()` … `vm.stopBroadcast()` (or `vm.broadcast()` for a single tx) and log deployed addresses, `block.chainid`, and deployer.
