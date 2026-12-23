# AGENTS Contract

OutStake is a pre-deployment Foundry (Solidity) staking protocol suite routed through `.harness/policy.json` and `script/harness/gate.sh`.

## Session Entry

Read only what the task requires, in fixed control-file order:
1. `AGENTS.md`
2. `.harness/policy.json` (machine truth for surfaces, routing, verification profiles, hard blocks)
3. `.harness/runtime/main-session-contract.md` (delegation, doc-round, reviewer handoff, low-risk exception)
4. `docs/TRACEABILITY.md` / `docs/VERIFICATION.md` / `script/harness/gate.sh` (only on demand)

Read on trigger:
- `.harness/runtime/forge-build-and-worktree.md` — before any `forge` call or work under `.worktrees/*`.
- `.harness/runtime/editing-conventions.md` — before editing `.sol` files, tests/mocks, `docs/`, or nested `AGENTS.md`.
- `src/AGENTS.md`, `script/AGENTS.md`, `test/AGENTS.md` — before editing `.sol` in that scope (equivalent generated `.claude/rules/solidity-*.md` may auto-load depending on the tool; otherwise read manually).

## Truth Precedence

Route by domain:
- **Task intent & scope** → explicit human instruction (never overrides safety, policy, gate, or verification constraints).
- **Workflow / routing / blocking** → `.harness/policy.json` → `script/harness/gate.sh` → `AGENTS.md` & `.harness/runtime/main-session-contract.md` → `docs/ARCHITECTURE.md §4`.
- **Product should-be** → Product Truth (`docs/spec/**` + root product docs in `policy.json::orchestration_rules.spec_anchors.product_truth_root_docs`). Prose is normative by default (no inline evidence badges; `File.sol::symbol` anchors are traceability links).
- **Actual current behavior** → Implementation Evidence (code, tests, gate evidence, deployment artifacts).

A semantic spec–implementation mismatch is a conformance failure: fail-closed, stop current work, and record per `docs/ARCHITECTURE.md §4.3`. Resolve only by: (a) fixing code/tests to match the approved spec, or (b) recording the intent change in Decision, revising the spec, passing `spec-reviewer`, and updating implementation in the same change set.

## Core Rules

- `main-orchestrator` stays in the primary session (never a project agent file); do not create a parallel control plane.
- **Classify before editing**: once planned files are known, run `bash script/harness/gate.sh --classify-only --planned-files <path> [...]` and follow emitted routing (`orchestration_profile`, writer/review roles, blockers) plus `.harness/runtime/main-session-contract.md` (including the low-risk small-change exception, doc-round, `spec-reviewer` hook, and authorization-evidence protocol).
- **Verify after editing**: default local completion is `gate:fast` with exact `--changed-files <path> [...]` (plus `GATE_DIFF_BASE=<ref>` or a temp `CHANGE_CLASSIFIER_DIFF_FILE` outside the repo when `.sol` files changed). Use `full`/`ci` only when requested or in CI.
- **`fix:` regression sensitivity**: changes adding/modifying regression tests must attach `PROVE_RED_RECORD` from `bash script/harness/prove-regression-sensitivity.sh --base <ref>` (`confirmed` required even when a missing record only triggers a warning; re-run if `src/`, `test/`, `script/`, `foundry.toml`, or `remappings.txt` changes).
- **Checks run by `gate.sh`** (fix reported violations):
  - `check-spec-anchors.sh` (spec symbol links & shrink-only baseline)
  - `check-adr.sh` (Git-tracked `docs/adr/` Nygard/MADR format; write an ADR only when all 3 questions in `docs/adr/README.md` hold; ADRs may reference code)
  - `check-code-containment.sh` (Solidity comments/NatSpec/strings must be self-contained — no `docs/` or `ADR` refs)
  - `check-prose-invariants.sh` (non-fenced docs/Solidity scans for line citations, draft references and audit provenance with excluded trees and `docs/LESSONS.md` exemptions, runtime doc registration, and likely transitive upgradeable inheritance in tests)
  - `sync-agent-docs.sh --check` (`.claude/rules/solidity-*.md` generated from `{src,script,test}/AGENTS.md`)
  - `check-agent-role-sync.sh` (identical `## Role` bodies across `.claude/agents/`, `.codex/agents/`, `.zcode/agents/`)
- Keep `docs/superpowers/` drafts out of product docs and README. Harness files may reference drafts only to exclude them from truth sources.
- **Self-contained fixes**: never reference audit/review finding IDs or provenance (`fix for F-007`, `per review #12`) in code, tests, scripts, or non-audit docs; state behavior/invariant/rationale in domain terms.
- Current Solidity contracts are pre-deployment unless a human explicitly requires deployed compatibility.
- Deleting untracked files from the working tree requires explicit human confirmation.
- **Uncommitted changes & parallel-change ownership**: never overwrite, delete, or revert uncommitted edits you did not create. If you spot a suspicious/out-of-scope change, check mtime, `git status`/`diff`, and parallel sessions before assuming ownership; when uncertain, stop and report.
- **Context scope**: read only the minimum files needed. Skip Solidity files for harness/docs-only tasks; skip harness on pure questions or exploration. Retry once with a different command if tool output is empty or suspicious.

## Escalation Boundaries

Escalate instead of deciding locally when a change would alter product semantics, fund flow, permission semantics, security assumptions, upgrade behavior, or residual-risk thresholds.

## Completion Loop

Before final reply, verify: every edited path was pre-classified and matches `.harness/policy.json`; routing followed policy/gate evidence; fresh matching `gate.sh` output passed; final answer reports only completed work, validation, and blockers.
