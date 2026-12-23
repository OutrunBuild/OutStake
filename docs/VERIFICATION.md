# OutStake Verification

## Entrypoints & Profiles

- Pre-edit routing: `bash script/harness/gate.sh --classify-only --planned-files <path> [<path> ...]` (conservatively classifies planned `.sol` files as semantic; no diff needed).
- Changed-file classification: `bash script/harness/gate.sh --classify-only --changed-files <path> [<path> ...]`.
- Local default (`fast`): `npm run gate` / `npm run gate:fast` (`bash script/harness/gate.sh --profile fast --changed-files <path> [...]`).
- Full local / CI: `npm run gate:full` / `npm run gate:ci` / `bash script/harness/ci-gate-entrypoint.sh`.
- Output flags: `--quiet` (suppresses passing text stdout), `--log-level error|warn|info|debug`, `--output text|json` (defaults to `json` for `--classify-only`, `text` for verify).

`fast` is the default local completion verdict. Use `full` or `ci` only when explicitly requested or in release/merge/CI contexts. Completion claims require fresh output from the matching gate profile (including harness/docs-only changes).

## Input & Diff Evidence Contract

- `--planned-files` and `--changed-files` enforce fail-closed canonical repo-relative path validation (no `..`, leading `/`, backslash, colon, or control chars).
- Local verification requires exact `--changed-files`; if any `.sol` file changed, supply diff evidence via `GATE_DIFF_BASE=<git-ref>` (preferred) or an out-of-repo `mktemp` patch in `CHANGE_CLASSIFIER_DIFF_FILE` (delete after exit; never commit diff-evidence files).
- Pre-commit hook (`.githooks/pre-commit`) runs `gate:fast -- --changed-files <staged>` with the staged diff as `CHANGE_CLASSIFIER_DIFF_FILE`.
- CI (`script/harness/ci-gate-entrypoint.sh`) unconditionally runs `gate:ci -- --all` over all surface files.

## Gate Checks & Blocking Codes

Configured in `.harness/policy.json` (`orchestration_rules.*`) and validated fail-closed before classification:

- **Spec ownership (`spec_ownership`)**: emits `required_spec_docs` and `doc_round_required`. Unmatched `src/**/*.sol` or `script/**/*.sol` blocks with `spec_ownership_missing`.
- **Test mapping (`test_mapping` / `testing_gaps`)**: every changed/planned existing prod `.sol` must match a rule or declared gap, else blocks with `test_mapping_missing`. `fast` compresses mapped tests into one `forge test --match-contract <regex>` run when validated against `forge test --list`, falling back to per-file `--match-path`.
- **Spec anchors (`script/harness/check-spec-anchors.sh`)**: runs on every verify (including no-op) over `docs/spec/**/*.md` + `product_truth_root_docs`, skipping fenced blocks and `[目标规范]`/`[未知]`/`[已知缺口]` paragraphs. Validates local paths, `external_allowlist`, and import-closure symbols against baseline v2 (`script/harness/spec-anchors-baseline.json`). Emits `spec_anchors_status` (`pass`/`fail`), hard-blocks with `spec_anchor_broken` (`hard_block_on_broken=true`), and guards against baseline additions (`spec_baseline_growth` unless `SPEC_BASELINE_GROWTH_APPROVED=1`).
- **ADR governance (`script/harness/check-adr.sh`)**: Git-tracked `docs/adr/` (`local_only: false`). Validates filename (`NNNN-lowercase-kebab.md`, no duplicate IDs), symlink safety, H1, `## Context`/`## Decision`/`## Consequences`, and optional status; ADRs may reference code. Emits `adr_required`, `adr_changed`, `adr_status` (`pass`/`fail`/`skipped`); hard-blocks on `adr_broken`, warns on `adr_required_missing`.
- **Open-source code containment (`script/harness/check-code-containment.sh`)**: forbids `docs/`, `ADR-NNNN`, and `ADR` in `src/**/*.sol` and `script/**/*.sol` (one-way containment). Emits `code_containment_status`; hard-blocks with `code_containment_broken`.
- **Prose/doc/test invariants (`script/harness/check-prose-invariants.sh`)**: scans non-fenced lines of `docs/**/*.md`, `README.md`, and policy-listed `product_truth_root_docs`; skips whole `docs/review`, `docs/audits`, `docs/superpowers`, and `docs/prompts` trees unless policy-listed as product root docs. Rejects `File.sol:line` citations in scanned `docs/` (except `docs/LESSONS.md`) and `docs/superpowers` draft refs in scanned docs; rejects `docs/audits`/`docs/review` refs and finding IDs in Solidity files and all scanned docs except `docs/LESSONS.md` (which uses lesson IDs); heuristically checks transitive test inheritance of upgradeable `src/` contracts (concrete never allowed; abstract only under `*/mocks/*`); checks `.harness/runtime/*.md` registration in `docs/TRACEABILITY.md`. Blocks with `prose-invariants`.
- **Rule & agent-tree sync**: `sync-agent-docs.sh --check` (`sync-agent-docs`), `check-agent-role-sync.sh` (`agent-role-sync`), and `test-forge-lint-baseline.sh` (`forge-lint-baseline-test`) run on every verify.

## Profile Command Matrix

Single source of truth (linked by `README.md`):

| Command | fast | full / ci | Condition |
|---|---|---|---|
| `forge fmt --check` | yes | yes | changed Solidity files |
| `npx solhint` | yes | yes | changed Solidity files (`src/**` → `solhint.config.js`; `script/**` → `solhint-script.config.js`; `test/**` → `solhint-test.config.js`) |
| `forge build` | yes | yes | always |
| `forge test --match-path` | yes | no | changed/mapped targeted tests |
| `forge test -vvv` | no | yes | full / ci |
| `slither` | no | yes | `change_class=prod-semantic`, `surface_sensitivity=sensitive`, changed `src/**/*.sol` |
| `bash -n` | yes | yes | changed shell files |
| `node --check` | yes | yes | changed JavaScript files |
| `npm ci` | yes | yes | package manifest or lockfile changed |

`full-subagent` is an orchestration profile (requiring an independent `verifier`), not a gate profile.

## Test Layers

- `npm run test:fast`: default harness fast gate.
- `npm run test:unit:forge` / `npm run test:unit`: explicit unit contract suite (default / `smoke` profile).
- `npm run test:position`, `test:router`, `test:yield`, `test:assets`, `test:psm`, `test:usr`: domain smoke suites.
- `npm run test:fork`: pinned-block fork suite (`SYAdaptersFork.t.sol`, `ci` profile).
- `npm run test:invariant`: position invariant suite (`ci` profile).
- `npm run test:release`: unit + invariant + fork under `release` Foundry profile.
