# AGENTS Contract

OutStake is a pre-deployment Foundry (Solidity) staking protocol suite — upgradeable staking positions, a router, standardized-yield (SY) adapters for Aave/Aster/Ethena/Etherfi/Lido/Lista/Sky, oracle libraries, and LayerZero omnichain assets — whose repository work is routed through a policy/gate harness (`script/harness/gate.sh` + `.harness/policy.json`). Goal: route repository work through the harness without violating policy, review, or verification rules.

## Session Entry

- AGENTS.md is the session entry for OutStake.
- Load only the files needed for the current task. Control-file read order is fixed:
  1. AGENTS.md
  2. .harness/policy.json
  3. .harness/runtime/main-session-contract.md
  4. docs/TRACEABILITY.md when you need control-file or artifact locations
  5. docs/VERIFICATION.md when you need verification profile or verdict rules
  6. script/harness/gate.sh when you need enforcement details or emitted evidence
- Linked rule files below are read on trigger, not always:
  - `.harness/runtime/forge-build-and-worktree.md` — before any `forge` invocation and before any work under `.worktrees/*`
  - `.harness/runtime/editing-conventions.md` — before editing any `.sol` (all scopes, incl. Code-Length Prechecks), writing tests or mocks, editing `docs/`, or editing a nested `src/AGENTS.md` / `script/AGENTS.md` / `test/AGENTS.md` (their regeneration rule lives there)
  - Nested `src/AGENTS.md`, `script/AGENTS.md`, `test/AGENTS.md` — before editing a `.sol` file in that scope; read only that scope's rule file (the generated `.claude/rules/<scope>.md` is equivalent). ZCode and Codex launched from the repository root do **not** auto-load these; for those tools reading them is a mandatory manual step. Tools that auto-load (DSH/Claude Code/Pi via `.claude/rules/solidity-*.md`) need no manual step.

## Truth Precedence

Route by question domain rather than a linear ranking:

- Task intent and requested scope → explicit human instruction.
  Human instruction does not override safety, filesystem, policy,
  gate, or verification constraints.
- Workflow / routing / verification / blocking → `.harness/policy.json`
  (the machine truth for classification, review routing,
  verification profiles, and hard blocks)
  → `script/harness/gate.sh` results
  → `AGENTS.md` and `.harness/runtime/main-session-contract.md`
  → `docs/ARCHITECTURE.md §4`
  (document layering and conflict-model reference;
  process truth remains policy/gate/AGENTS/main-session-contract).
- Product should-be → Product Truth layer per `docs/ARCHITECTURE.md §4`:
  `docs/spec/**` plus the product root docs listed there.
  Product Truth prose is normative by default, with no inline evidence labels;
  `File.sol::symbol` references are traceability links validated by
  `script/harness/check-spec-anchors.sh`, not proof badges.
- Actual current behavior → Implementation Evidence layer
  (the current revision's code, tests, gate evidence, and deployment artifacts).

Do not override policy or gate evidence with natural-language guesses.

A semantic spec–implementation mismatch is a conformance failure:
the main session / `spec-reviewer` / review discovers it, fail-closed stops
current work, and records it per `docs/ARCHITECTURE.md §4.3`.
It resolves only through the two legal exits there:
(a) fix implementation/tests to match the approved spec, or
(b) record the intent change in Decision, revise the spec, pass
`spec-reviewer`, and change implementation in the same change set.

Gate blocks only its machine-checkable subset (e.g. `spec_ownership_missing`,
`test_mapping_missing`, `spec_baseline_growth`, `adr_broken` /
`code_containment_broken` per `hard_block_on_broken`, etc.):
`missing` anchors are unexempted violations (`spec_anchor_broken` when hard
blocking is on, otherwise a finding with `spec_anchors_status=fail`),
while `stale` anchors are baseline-exempted.
`docs/ARCHITECTURE.md §4` is the truth-model home (OutStake has no
canonical-home index); other docs are context only unless referenced by the
rules above, policy, or gate evidence, and `docs/TRACEABILITY.md` lists
control files and artifact locations.

## Main-Session Rules

- main-orchestrator stays in the primary session and is never a project agent file.
- Derive `change_class`, `surface_sensitivity`, `orchestration_profile`, `harness_writer_roles`, `code_writer_roles`, and `code_review_roles` from policy/gate evidence before delegating.
- Low-risk small-change exception: the main session may directly make and self-review a change it judges low-risk — one that alters no runtime behavior, spec truth, policy/product semantics, fund flow, permissions, invariants, or reentrancy surface — without dispatching writer or reviewer agents, even when gate classifies it `prod-semantic` / `full-review` / `delegated`. Full definition, examples, and hard exclusions (semantic or behavioral edits to contracts, `policy.json`, `gate.sh`, `.harness/runtime`, any Product Truth layer document per `docs/ARCHITECTURE.md §4`, or `AGENTS.md` still require dispatch) live in `.harness/runtime/main-session-contract.md`. The exception never exempts gate verification, doc-round judgment, or the authorization-evidence protocol.
- Current local task completion defaults to `gate:fast`. Use `full`, `ci`, release, or merge-equivalent verification only when explicitly requested or running in that context.
- Current Solidity contracts are pre-deployment development artifacts unless a human explicitly says deployed compatibility must be preserved.
- Review roles remain reviewer-only; do not place verifier inside review roles.
- Project agent files (all agent trees listed in docs/TRACEABILITY.md) are execution files. They do not define policy or verdict rules.
- Agent role-body contract text (from the `## Role` section onward) is replicated across every agent tree listed in docs/TRACEABILITY.md (currently three: `.claude/agents/`, `.codex/agents/`, `.zcode/agents/`); each tree is that tool's agent-definition directory (Claude Code, Codex, ZCode). Any role-body revision or new role file must land in all trees' same-named files within the same change; never scope a role-body fix or addition to a single tree.
- Do not create a parallel control plane outside policy, gate, and project agent files.
- Deleting untracked files from the current git working tree requires explicit human confirmation.

## Uncommitted Changes

- Do not overwrite, delete, or revert uncommitted changes you did not create. If a required edit overlaps them, stop and report it.
- Parallel-change ownership: when you notice a suspicious or out-of-scope change mid-task, do not assume it was made by a subagent you dispatched. First check whether a parallel session or another workflow is also editing the same file (compare file mtime, git status/diff, the active state of other agents and sessions, and review/batch documents). When ownership is uncertain, treat the change as someone else's uncommitted work: do not revert, restore, or rewrite it — stop and report. Before reverting any suspicious or out-of-scope change, confirm more than once that it is not a parallel-session change.

## Context Scope

- Use the minimum repository context needed to classify, route, edit, review, and verify the task.
- Do not read Solidity code for harness/docs-only work unless a policy rule or requested change depends on Solidity surface classification.
- Do not read `script/harness/gate.sh` when policy, runtime, or verification docs already answer the routing question.
- If tool output is empty, partial, or suspicious, retry once with a different command before treating it as evidence.

## Audit and Review Reference Containment

- `docs/audits/**`, `docs/review/**`, external audit/review reports are fix-input only. Never write finding IDs (`F-007`/`L-001`/`M-03`/review numbers) or doc references into code or non-audit docs.
- Prohibited sinks: Solidity comments/NatSpec, error/revert strings, names (contract/function/variable/event/error), test names/descriptions, scripts, and all non-audit docs (spec/README/ARCHITECTURE/GLOSSARY/TRACEABILITY etc.).
- Fixes self-contained: state behavior/invariant/rationale, not provenance (`fix for F-007` / `per review comment 12` etc.). Traceability stays in audit docs or the driving task doc; inline refs only if human explicitly requests.

## Product Documentation Reference Containment

- Product docs (`docs/**` except `docs/audits/**` and `docs/review/**`) are internal. Never reference them from code — Solidity comments, NatSpec, error strings, inline comments.
- Comments must be self-contained: state behavior, invariant, or rationale in domain terms, no `see docs/...` / `per docs/...`.
- Applies to `src/**/*.sol` and `script/**/*.sol`; product docs may cross-reference each other.
- `docs/superpowers/**`, where present, holds superpowers-workflow design drafts and plan artifacts. It is never product truth: untracked by Git (gitignored where configured), unmaintained, and may be stale or deleted at any time. Product docs must not reference it — no `docs/superpowers/**` path citations from product docs (`docs/**` except `docs/prompts/**`, `docs/audits/**`, `docs/review/**`) or `README.md`. Harness-control files may name it only to exclude it from a truth scope.

## ADR Mechanism

- `docs/adr/` is **tracked in Git** (`local_only: false`)
  so architectural decisions travel with the codebase, CI, and reviews.
- Write an ADR only when a decision is **hard to reverse**,
  involves a **real tradeoff** between reasonable alternatives,
  and would **burn a future reader** if unrecorded
  (storage/upgrade topology, trust boundaries, protocol economics,
  core runtime architecture).
  Do **not** write ADRs for harness surface patterns,
  hook configs, regex tweaks, wording fixes, bug fixes,
  or reversible refactors — put those in commit messages.
- Format (filename, H1, required sections, status): see `docs/adr/README.md`.
  **ADRs may reference code** (files, paths, contracts, scripts, symbols).
- `script/harness/check-adr.sh` checks only filename format,
  duplicate numbers, symlink safety, H1, required sections,
  and declared status.
  `orchestration_rules.adr.required_paths` is empty by default;
  even if populated, `adr_required_missing` is a non-blocking
  warning reminder, never a hard block.
  See `docs/adr/README.md`.

## Open-Source Code Containment (Hard Rule)

- Solidity comments, NatSpec, inline comments,
  and error/revert strings MUST be self-contained:
  state behavior, invariant, or rationale in domain terms.
  They MUST NOT reference ADR files or IDs
  (`ADR`, `ADR-NNNN`) or `docs/` paths,
  because open-source Solidity code is visible on block explorers;
  containment is **one-way** — code must not cite ADRs or `docs/`,
  while ADRs and Product Truth docs may reference code
  for clarity and traceability.
- Enforced by `script/harness/check-code-containment.sh`
  (`code_containment_status` / `code_containment_broken`).

## Harness Dispatch Procedure

When `.harness/policy.json` exists and the task modifies repository files:

1. **Classify before editing.** After the planned-file set is known and before the first edit, run `bash script/harness/gate.sh --classify-only --planned-files <path> [<path> ...]` with exact existing paths and intended-created paths. If the planned-file set is not knowable yet, inspect only enough context to identify candidate paths, then classify before editing. `--planned-files` is pre-edit routing only: it needs no diff evidence and conservatively classifies planned Solidity files as semantic. `--changed-files` is only for real changed-file verification after edits or in CI. Do not use stale mental classification.
2. **Surface completeness.** Every file that will be modified or created must match a surface pattern in policy.json. Unknown paths are blocked until policy is updated.
3. **Follow the emitted flow.** Use the `orchestration_profile`, writer roles, review roles, verifier requirement, and blockers emitted by policy and gate evidence. Detailed flow rules — prod-semantic sequence, product-doc round, spec-reviewer hook, authorization-evidence protocol, direct-review risk record, README attestation, retry routing — live in `.harness/runtime/main-session-contract.md`.

## Verification Contract

- gate.sh is the enforcement entrypoint.
- Completion, readiness, or pass claims require fresh output from the selected matching gate profile.
- For pre-edit routing, invoke `gate.sh --classify-only` with the exact planned-file set via `--planned-files`.
- For local current-work verification, invoke `gate.sh` with the exact changed-file set via `--changed-files`. If any Solidity file is involved, also provide diff evidence via `CHANGE_CLASSIFIER_DIFF_FILE` or `GATE_DIFF_BASE`.
- `fix:` changes that add or modify regression tests must attach a base-regression sensitivity record: run `bash script/harness/prove-regression-sensitivity.sh --base <ref>` and pass `PROVE_RED_RECORD=<path>` to `gate.sh`. `confirmed` is required; `not-a-regression` and `inconclusive` are not evidence. The record is keyed by `(base, inputs_sha256)`; any later edit to `src/`, `test/`, `script/`, `foundry.toml`, or `remappings.txt` makes it stale and gate rejects it. A missing record on a Solidity test change is a gate warning, not a hard block — the delivery rule still expects the record. The record proves only sensitivity; the reviewer's `Regression Test Oracle Review` checks expectation correctness.
- `forge-lint` baseline drift caused by unchanged accepted findings must use `bash script/harness/forge-lint-baseline.sh rehash --write` after review; full re-snapshot requires explicit `regen --accept-new`.
- Every verify (including no-op) runs the policy-enabled `check-spec-anchors.sh`, `check-adr.sh`, and `check-code-containment.sh` and emits `spec_anchors_status`, `adr_status`, and `code_containment_status`. See docs/VERIFICATION.md for profile meanings and command entrypoints.

## When Not To Trigger Harness

- User asks a question without requesting code changes
- User requests exploration only
- Task is purely conversational

## Completion Loop

Before final response, check:

- the intended planned-file set is known, or the task is reported blocked
- all requested files or items are handled, or marked blocked
- every edited path was classified pre-edit, matches `.harness/policy.json`, and no edited path is outside the classified surface
- writer, reviewer, and verifier routing followed policy and gate evidence
- validation command and result are fresh
- no edited code or doc introduces audit/review finding IDs or document references (containment rules above)
- no edited code introduces product-doc references (`docs/**` in `src/**/*.sol`/`script/**/*.sol` comments or strings) and no edited Solidity comment/NatSpec/error string references an ADR file/ID (`check-code-containment.sh` / gate `code_containment_status` must pass); containment is one-way — Solidity must not cite ADR/`docs/` paths, while ADRs may reference code (see ADR section above and `docs/ARCHITECTURE.md` §4.4)
- final answer reports only completed work, validation, and blockers

## Escalation Boundaries

Escalate instead of deciding locally when a change would alter product semantics, fund flow, permission semantics, security assumptions, upgrade behavior, or acceptance thresholds for residual risk.
