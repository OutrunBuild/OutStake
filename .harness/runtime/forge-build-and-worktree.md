# Forge Build and Worktree Rules

Read before any `forge` call or work under `.worktrees/*`.

## Worktree Dependencies

- Under `.worktrees/*`, never run `git submodule update`, `forge install`, or manual dependency repair to fix missing `lib/`.
- Run `bash script/harness/prepare-worktree-libs.sh` before any `forge` or `gate.sh` invocation in a worktree. If it fails, report the environment blocker.
- Get explicit human direction before modifying `.gitmodules` or `lib/**`.

## Serialized Forge Builds (`via_ir = true`, 12–15 min cold rebuild)

- Route every compile-capable `forge` invocation (`build`, `compile`, `test`) through `bash script/harness/forge-serialize.sh <args...>` (raw invocations are blocked by `.agents/hooks/safety-guard.py` to prevent concurrent cache corruption). `fmt` / `config` / `lint` / `test --list` need no lock.
- Do not pass `--force` unless: compiler settings changed, `lib/` updated, build output is suspect, CI/pre-release clean build, or after `forge clean`.
- Before invoking a queued build/compile, warn the user it may wait behind an active build; if output starts with `forge-serialize: ... waiting`, report it as a normal queue wait, not a hang.

## Post-Build `forge-lint` Baseline

- Wrapped `build`/`compile` runs `--no-lint` then `script/harness/forge-lint-baseline.sh check` against `script/harness/forge-lint-baseline.json`; any NEW finding exits 1.
- Fix new findings. If an already-accepted finding only shifted source text, update hashes after review via `bash script/harness/forge-lint-baseline.sh rehash --write`; full re-snapshot requires explicit `regen --accept-new`.
