# OutStake Verification

- Verification entrypoint: `script/harness/gate.sh`
- Pre-edit classification entrypoint: `bash script/harness/gate.sh --classify-only --planned-files <path> [<path> ...]`
- Classification-only entrypoint: `bash script/harness/gate.sh --classify-only --changed-files <path> [<path> ...]`
- Default local profile: `npm run gate` (`fast`)
- Fast local profile: `npm run gate:fast`
- Full local profile: `npm run gate:full`
- CI profile: `npm run gate:ci`
- CI entrypoint wrapper: `bash script/harness/ci-gate-entrypoint.sh`

`fast` is the default local verdict for current work. Use `full`, `ci`, release, or merge-equivalent verification only when explicitly requested or running in that context.

Gate output controls:

- `--quiet`: suppresses successful `pass`, `no-op`, or `classified` text stdout. Failures and blocked verdicts still print an error summary.
- `--log-level error|warn|info|debug`: defaults to `info`. `error` prints only error-oriented output, `warn` prints warnings/errors without success summaries, and `debug` includes the structured gate record in text mode.
- `--output text|json`: defaults to JSON for `--classify-only` and text for normal verification. `json` prints the structured classification or final record to stdout and takes precedence over `--quiet`.

`--changed-files` accepts one or more paths in canonical form (see validation below): every repo-relative path after it, until the next option, is treated as a changed file. Use it after edits or in CI for real changed-file verification.

`--planned-files` accepts one or more paths in canonical form (see validation below) and can only be used with `--classify-only`. Use it before edits to classify the intended file set for routing. Planned Solidity files do not require diff evidence and are conservatively classified as semantic.

Both `--planned-files` and `--changed-files` apply fail-closed canonical path validation: after stripping the repository-root prefix from an absolute in-repository path (the repository root itself is rejected) or at most one leading `./` from a relative path, each path must be non-empty, contain no leading `/`, backslash, colon, or ASCII control character (U+0001–U+001F or U+007F), and split on `/` into non-empty components none of which is `.` or `..`; any other input exits nonzero with an error before classification. Policy-configured paths and diff-evidence paths retain their existing validation.

Local current-work gate invocations must use exact changed-file input. Solidity changed-files mode requires diff evidence via `CHANGE_CLASSIFIER_DIFF_FILE` or `GATE_DIFF_BASE`; without it, semantic classification is blocked.

Gate verifies classification and command outcomes. The gate computes and emits `required_spec_docs`, `doc_round_required`, `spec_anchors_status`, `adr_required`, `adr_changed`, `adr_status` (`pass` / `fail` / `skipped`), and `code_containment_status`, with blocking codes `spec_ownership_missing` / `spec_anchor_broken` / `spec_baseline_growth` / `adr_broken` / `code_containment_broken` / `test_mapping_missing` (`adr_required_missing` is a non-blocking warning reminder when `required_paths` is non-empty). Broader semantic affected-doc judgment remains the main session's responsibility.

`doc_round_required` and `required_spec_docs` are emitted at the top level in both `--classify-only` and verify records. The gate computes `required_spec_docs` from `orchestration_rules.spec_ownership` in `.harness/policy.json` by matching each changed `solidity_prod` file against the ordered first-match rules and de-duplicating the mapped spec paths; `doc_round_required` is set from `orchestration_rules.doc_round.trigger_change_class`. Any changed `solidity_prod` file that matches no ownership rule produces a blocking finding `spec_ownership_missing` (fail-closed; reported in classify-only too). Before classification, the gate validates the `spec_ownership` configuration: every `match` must be a legal regex for both Python `re` and `grep -E`, every mapped spec path must be a concrete existing repository `.md` file, and every repository `src/**/*.sol` and `script/**/*.sol` file must match at least one rule; violations abort the gate with a diagnostic error. The gate also validates `orchestration_rules.adr` and `orchestration_rules.code_containment` before classification (see the ADR and code-containment sections below); malformed config or uncompilable regexes abort the gate fail-closed with diagnostics.

### Spec anchors

In verify mode (not `--classify-only`), `orchestration_rules.spec_anchors.enabled` defaults to `true`; when enabled, the gate runs the configured `script/harness/check-spec-anchors.sh` with `--root <repo> --baseline <resolved-policy-baseline> --json` on every verify (including no-op verify) and emits top-level `spec_anchors_status` (`pass` or `fail`). The checker scans `docs/spec/**/*.md` plus the existing root docs listed in policy `orchestration_rules.spec_anchors.product_truth_root_docs` (currently `docs/ARCHITECTURE.md`, `docs/GLOSSARY.md`, `docs/implementation-map.md`, `docs/deployment.md`). Spec prose carries no inline evidence labels: Product Truth is normative by default, and every `File.sol::symbol` (or `*.t.sol::test`) reference is a traceability link validated by the checker rather than a proof badge. The checker skips fenced code blocks and skips entire paragraphs that contain any of the gap/status markers `[目标规范]`, `[未知]`, or `[已知缺口]`; every anchor in every other paragraph is validated.

Anchor file resolution strips leading `./`; absolute paths, `..` segments, and symlinks escaping the repository root are `missing_file` (never read outside root). Files under `src/` / `test/` / `script/` or relative paths that exist are local; missing local-prefixed files are `missing_file`; other anchors fall back to `src`/`script`/`test` basename candidates; if none exist, an anchor whose file matches policy `external_allowlist` is external (skipped: not in `anchors`, not a resolvable anchor, no violation, never `current`), otherwise `missing_file`. Symbol resolution first searches the referenced file / basename candidates (comments and strings stripped) for `\b<symbol>\b`; if absent, it searches declarations only along that file's recursive import closure (relative imports, `<root>/remappings.txt` mappings, `lib/` paths), with no repository-wide or `test/` fallback; an unresolved import or missing declaration is `missing_symbol`. For a referenced `*.t.sol` with a `test`/`invariant`-prefixed symbol, a `function <symbol>` declaration must exist in that referenced `.t.sol` file or the reason is `missing_test_symbol`; other `.t.sol` symbols resolve normally.

This boundary applies to scanned entries only; anchor target resolution is unchanged. The scanned-path boundary is fail-closed: before traversing `docs/spec` and each directory, and before accepting any symlink entry, the checker resolves the real path and requires it to remain within the repository root. If `docs/spec` itself resolves outside the root, is broken or unresolvable, or fails to read, or any symlink encountered in the scanned tree (whether its target is a file or a directory) resolves outside the root or cannot be resolved (broken or unreadable target), the checker exits 2 as a configuration/read error; it never silently skips such an entry and never reads files outside the repository root. In-root directory symlinks are traversed with realpath deduplication and cycle detection, with files reached through them reported under their link path, while non-symlink entries and in-root file symlinks keep the existing scanning behavior.

Checker output is a JSON object `{ok, checked_docs, checked_anchors, anchors, violations, baseline_used}`. `anchors` is `[{doc, anchor, status}]`, deduped by doc+anchor and excluding external anchors; `checked_anchors` is the anchor occurrence count (repeated occurrences counted). Anchor status is `current` (resolved), `stale` (unresolved but present in baseline), or `missing` (unresolved and absent from baseline). Missing anchors emit `{doc, anchor, reason}` violations; `stale` entries are not violations and unused stale baseline entries are reported as tolerated hints. Unexempted `missing` violations exit 1; usage/argument errors, missing root or docs, unreadable files, invalid/null baselines, and scanned-path boundary failures (a directory or symlink in the scanned tree resolving outside the repository root or unresolvable) exit 2; success exits 0.

The baseline path is selected by CLI `--baseline`, then policy `orchestration_rules.spec_anchors.baseline`, then `script/harness/spec-anchors-baseline.json`. Baseline files must be a JSON object with `version === 2` and an `unresolved_anchors` array; null/corrupt/unreadable baselines and any version or schema violation exit 2. Anchor entries are `{doc, anchor, reason}`; every generated entry records `reason` (default `pre-existing legacy violation (baseline snapshot)`) and preserves an existing entry's reason when present. `--update-baseline` writes all unresolved anchors, recomputes the report/summary from the new baseline, and exits 1 if residual violations remain. Without `--accept-new`, `--update-baseline` refuses any new anchor keys relative to the old baseline (lists them and exits 1); `--accept-new` permits additions and deletions are always allowed. In verify mode the gate also enforces a baseline growth guard: when changed files include the policy baseline path, the old baseline is read via `git -C <repo> show HEAD:<baseline>`; if it exists and the new baseline adds any anchor key without `SPEC_BASELINE_GROWTH_APPROVED=1`, the gate records blocking finding `spec_baseline_growth` (error, sets `verification_failed`); if the old baseline or the current baseline violates the version 2 schema, the gate also records blocking finding `spec_baseline_growth` (error, sets `verification_failed`); if the old baseline is absent from HEAD the gate records an info residual risk and does not block.

On checker failure the gate prints the checker output (including violation diagnostics and exit status) to stderr and records `spec_anchor_broken` with the checker exit code (`1` vs `2`) in the finding summary. `orchestration_rules.spec_anchors.hard_block_on_broken` defaults to `true`: when `true` (current value) failure sets `spec_anchors_status=fail` and fails the verdict (fail-closed); when `false` the gate records the finding with severity `warning` without setting `verification_failed` or failing the verdict. In verify mode with zero changed files (no-op), the gate still runs the checker when enabled, includes `spec_anchors_status` in the no-op record, and preserves `doc_round_required: false`; a hard-blocked failure sets the no-op verdict to `fail` and exits 1, while `hard_block_on_broken=false` leaves the no-op/pass verdict intact with a warning finding.

### ADR governance

`orchestration_rules.adr` in `.harness/policy.json` configures the Git-tracked ADR mechanism (`local_only: false`): `enabled`, `script`, `dir`, `index`, `template`, `local_only`, `hard_block_on_broken`, and `required_paths` (an array of regexes, empty by default). Before classification the gate validates field types and that any configured `required_paths` regex compiles.

`script/harness/check-adr.sh` runs lightweight Nygard/MADR validation: ADR filenames match `NNNN-lowercase-kebab.md` with no duplicate numbers (gaps allowed), no escaping symlinks (`path_escape`), an H1 heading (`# ...`), non-empty `## Context`, `## Decision`, and `## Consequences` sections, and valid status (`proposed|accepted|rejected|superseded|deprecated`) when declared in YAML frontmatter or `- Status: ...`. It deliberately does **not** enforce contiguous numbering, README table mirroring, strict frontmatter keys, or a ban on code references: ADRs may cite source files, scripts, paths, and symbols freely. JSON output is `{ok, checked_adrs, adr_ids, violations}` (plus `skipped: true` only when `local_only: true` and the directory is absent); exit 0 means valid/skipped, exit 1 means violations, exit 2 means usage/config/path errors.

The gate computes `adr_required` and `adr_changed` and emits both in `--classify-only` and verify records. If `required_paths` is non-empty and `adr_required=true` while `adr_changed=false`, the gate emits `adr_required_missing` as a non-blocking `warning` reminder only — never a hard block. On every verify when `adr.enabled` is true the gate runs `check-adr.sh --root <repo> --json` and emits `adr_status` (`pass`, `fail`, or `skipped`).

### Open-source code containment

`orchestration_rules.code_containment` configures the hard rule that open-source Solidity code must be self-contained: comments, NatSpec, and error/revert strings must not reference internal documentation paths (`docs/`) or ADR identifiers (`ADR` / `ADR-NNNN`), because code and its comments are visible to block-explorer readers. Containment is **one-way**: ADRs and Product Truth docs may reference code for clarity and traceability. Policy fields are `enabled`, `script`, `hard_block_on_broken`, `path_patterns`, and `forbidden_patterns`; the gate validates types, non-empty arrays, and that every regex compiles (Python `re` and Node `RegExp`) before classification, aborting fail-closed on config errors.

`script/harness/check-code-containment.sh` walks repository files whose repository-relative path matches any `path_patterns` regex (current: `^(src|script)/.*\.sol$`), follows safe symlinks and reports escaping symlinks as `path_escape`, and checks every line against each `forbidden_patterns` regex (current: `\bdocs/`, `\bADR-[0-9]{4}\b`, `\bADR\b`). Output is `{ok, checked_files, violations}`; violations carry `file`, `line`, and matched `pattern` (or `file`/`rule`/`message` for `path_escape`); exit 0 means clean, exit 1 means violations, exit 2 means usage/config errors. On every verify (including no-op verify) when `code_containment.enabled` is true the gate runs `check-code-containment.sh --root <repo> --json` and emits `code_containment_status` (`pass` or `fail`). Failure prints the checker output to stderr; with `hard_block_on_broken=true` (current value) it sets `verification_failed=1` and records blocking finding `code_containment_broken` (severity `error`), while `false` records `code_containment_broken` as `warning` without failing the verdict.

Test-mapping coverage classification is fail-closed for changed existing production Solidity files or planned production-Solidity target paths (including not-yet-created targets): each must match at least one `test_mapping` rule path or be listed in `testing_gaps`; otherwise classify-only and verify emit a blocking finding `test_mapping_missing` and block. Deleted or renamed-away old paths do not trigger `test_mapping_missing`. Test selection itself stays explicit path matching against configured rule entries, without import-graph expansion or implicit fallback. Changes to paths listed in `testing_gaps` emit residual-risk findings recording the declared testing gap and do not block the change, alter `orchestration_profile`, or change targeted-test selection.

For `fast` verification, `targeted_tests` still starts from the exact file set selected by `test_mapping`, but the gate tries to compress that file set into a single `forge test --match-contract <regex>` run. The gate builds the regex from `forge test --list --match-path <file>` results, validates that `forge test --list --match-contract <regex>` resolves to the same test-contract set, and only then runs the compressed command. If extraction or validation fails, the gate falls back to the original per-file `forge test --match-path <file>` loop.

CI uses one gate path. On every CI event (push, pull_request, workflow_dispatch), `script/harness/ci-gate-entrypoint.sh` unconditionally invokes `gate:ci -- --all` over every surface file, regardless of the diff: full test suite, `forge build`, slither, and full fmt/lint/bash/node checks.

The local pre-commit hook (`.githooks/pre-commit`) runs `gate:fast -- --changed-files <staged>` over only the staged files, with the staged diff (HEAD->index) passed as `CHANGE_CLASSIFIER_DIFF_FILE` diff evidence. The CI gate above remains the backstop and does not compute a diff-based changed-files subset.

Diff evidence must not be created as persistent repository files. Prefer `GATE_DIFF_BASE=<git-ref>`; when `CHANGE_CLASSIFIER_DIFF_FILE` is needed, point it at a `mktemp` file outside the repository and remove it after `gate.sh` exits.


`fast`, `full`, and `ci` command gates (this table is the single source; README links here):

| Command | fast | full / ci | Condition |
|---|---|---|---|
| `forge fmt --check` | yes | yes | changed Solidity files |
| `npx solhint` | yes | yes | changed Solidity files (`src/**` with `solhint.config.js`; `script/**` with `solhint-script.config.js`; `test/**` with `solhint-test.config.js`) |
| `forge build` | yes | yes | always |
| `forge test --match-path` | yes | no | changed/mapped targeted tests |
| `forge test -vvv` | no | yes | full / ci |
| `slither` | no | yes | `change_class=prod-semantic` and `surface_sensitivity=sensitive`, only when changed production Solidity includes `src/**/*.sol` |
| `bash -n` | yes | yes | changed shell files |
| `node --check` | yes | yes | changed JavaScript files |
| `npm ci` | yes | yes | package manifest or lockfile changed |

`full-subagent` is an orchestration profile, not a gate profile. It means an independent verifier is required; the verifier runs the selected `fast`, `full`, or `ci` profile.

Completion or pass claims require fresh output from the exact gate profile used for the verdict. Harness-only and docs-only changes still require a fresh gate verdict before claiming completion.

## Test Layers

- `npm run test:fast`: harness fast gate, preserving the default current-work verdict path.
- `npm run test:unit:forge`: deterministic Forge unit layer using an explicit contract include list.
- `npm run test:unit`: smoke-profile wrapper around `test:unit:forge`.
- `npm run test:position`: position unit, position fuzz, adversarial, and router proxy integration coverage.
- `npm run test:router`: router unit, router fuzz, router proxy integration, and router-position scenario coverage.
- `npm run test:yield`: SY unit, SY adapter, and oracle setter coverage.
- `npm run test:assets`: universal assets and OFT coverage.
- `npm run test:psm`: PSM peg-stability module coverage (`OutrunPSMUpgradeable` swap/fee/cap/reserve).
- `npm run test:usr`: USR vault coverage (`OutrunUSRVaultUpgradeable` accrual/cap/parameter).
- `npm run test:fork`: fork-only SY adapter coverage.
- `npm run test:invariant`: position invariant coverage.
- `npm run test:release`: unit layer (including PSM and USR) plus invariant and fork layers under the release Foundry profile.
