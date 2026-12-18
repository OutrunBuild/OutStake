# Forge Build and Worktree Rules

Read this file before any `forge` invocation and before any work under `.worktrees/*`.

## Worktree Dependency Rule

- In project-local `.worktrees/*`, never run `git submodule update`, `forge install`, or dependency repair to fix missing `lib/` dependencies.
- Before any `forge build`, `forge test`, or `gate.sh` run from `.worktrees/*`, run `bash script/harness/prepare-worktree-libs.sh`.
- If `prepare-worktree-libs.sh` fails, report the environment blocker. Do not clone, repair, delete, or overwrite submodules from the worktree.
- If a task intentionally modifies `.gitmodules` or `lib/**`, stop and get explicit human direction before dependency setup.

## Forge Build Rules

- `via_ir = true`; full rebuild takes 12-15 minutes. Do not use `forge build --force` unless one of:
  - compiler settings changed (solc version, via_ir, optimizer, evm_version)
  - library versions updated (`forge update` or `lib/` changes)
  - build output is suspect (ABI mismatch, unexplained test failures)
  - CI or pre-release clean build
  - after `forge clean`
- For routine code/test edits, run a non-`--force` build through the wrapper (`bash script/harness/forge-serialize.sh build`). When unsure, try without `--force` first.
- Serialize every compilation-capable `forge` invocation through `bash script/harness/forge-serialize.sh <forge args...>` (e.g. `bash script/harness/forge-serialize.sh build`). The wrapper takes an exclusive flock on `/tmp/outstake-forge-$(id -u)/outstake-forge.lock` and blocks until any other compile-capable invocation finishes, then `exec`s the real `forge`. Never run `forge build` / `forge compile` directly — concurrent compiles corrupt the incremental cache and waste the 12-15 min rebuild budget. `forge test` is two-level: the wrapper compiles under the exclusive lock, releases it, then runs the tests in one of at most 2 parallel execution slots; a `test --force` call, or a source file touched during the compile, falls back to the fully serialized path. `fmt` / `config` / `lint` pass through without any lock. This rule also applies to any `forge` invocation that triggers compilation; when in doubt, route through the wrapper.
- The wrapper call blocks until forge exits, so a queued build looks silent for minutes. Before invoking the wrapper, tell the user you are about to run a serialized forge build/compile and may queue behind another one (up to ~12-15 min per build ahead). For long builds prefer `run_in_background: true` and poll output so the user sees the wrapper's 15s heartbeat live. If the wrapper reports it is waiting on the lock (line starts `forge-serialize: ... waiting`), tell the user the call is queued normally — do not present the wait as a hang or an error.

## Post-build forge-lint Baseline Check

- For `build` / `compile` subcommands the wrapper injects `--no-lint` and, after a successful compile, runs `script/harness/forge-lint-baseline.sh check`.
- Any forge-lint finding beyond `script/harness/forge-lint-baseline.json` FAILS the wrapped invocation (exit 1, findings listed). Fix the finding; for an accepted finding whose source line only changed, run `bash script/harness/forge-lint-baseline.sh rehash --write` after review; a full re-snapshot requires explicit `regen --accept-new`.
- The check runs under the already-held flock and invokes plain `forge lint` directly (no wrapper recursion).
- Unwrapped direct `forge build` prints the full lint report — the wrapper is the quiet, enforced path.
