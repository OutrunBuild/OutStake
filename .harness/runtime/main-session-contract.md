# Main Session Contract

Follow `AGENTS.md` for read order, truth precedence, and conformance-failure exits.

## Routing & Authority

- `main-orchestrator` stays in the primary session. Classify every planned edit set first via `bash script/harness/gate.sh --classify-only --planned-files <path> [...]`, then derive `change_class`, `surface_sensitivity`, `orchestration_profile`, `harness_writer_roles`, `code_writer_roles`, and `code_review_roles` from gate output.
- Direct edits by main session are allowed only for `direct` and `direct-review` (do not dispatch writers/reviewers for `direct`). For `delegated`, `full-review`, or `full-subagent`, integrate approved subagent output rather than authoring directly.
- **Low-risk small-change exception** (exempts writer/reviewer dispatch only — never gate verification, doc-round judgment, or authorization-evidence): the main session may directly edit and self-review a change even when gate emits `prod-semantic` / `full-review` / `delegated` **only if** it alters no runtime behavior, spec truth, policy/product semantics, fund flow, permissions, invariants, or reentrancy surface (e.g. view/pure getters, constants, error text, NatSpec, comments, typos, formatting). **Hard-excluded** (must follow gate dispatch): behavioral/semantic edits to contracts, `.harness/policy.json`, `script/harness/gate.sh`, `.harness/runtime/*`, Product Truth docs (`docs/spec/**` + root product docs), or `AGENTS.md`.
- **Direct-review prerequisites**:
  - `prod-semantic` without structural escalation requires a main-session Risk Analysis Record before using `direct-review` (review roles come from `orchestration_review_roles`, not `full_review_matrix`); otherwise use `full-review`.
  - `README.md` editorial-only direct edits require a Doc Editorial Attestation; otherwise use `delegated`.
- **Project agent trees**: `.claude/agents/`, `.codex/agents/`, `.zcode/agents/` are equivalent per-tool directories; delegated roles resolve from the active tool's tree (currently exercised in Claude Code and Codex). Review roles stay read-only; never place `verifier` inside review roles.
- Multi-surface edits route each surface to its configured writer; stop only on a hard block. If Solidity surface or risk is unclear, inspect the related contracts, inheritance, tests, and mapped specs directly (no separate explorer agent).

## Product-Doc Round, `spec-reviewer`, and Authorization Evidence

- When `doc_round_required=true` (`prod-semantic`), run the product-doc round **before** dispatching any code writer or code reviewer:
  1. Give every file in gate-emitted `required_spec_docs` an explicit verdict (`update` / `no-update` + reason; no silent omissions).
  2. Grep remaining Product Truth docs (`docs/spec/**` + root product docs from `docs/ARCHITECTURE.md §4`; excluding `docs/review/` and Harness Contract process docs) for affected behavior, fund flow, permissions, events, or invariants, and record per-item verdicts.
  3. On any semantic spec–implementation conflict or undecidable spec, stop and record conformance failure per `docs/ARCHITECTURE.md §4.3`.
  4. Write an ADR under `docs/adr/` only if all 3 criteria in `docs/adr/README.md` hold (`adr_required_missing` is warning-only).
- **`spec-reviewer` hook** (main-session hook, not a `gate.sh` field): dispatch `spec-reviewer` immediately after the doc round whenever any Product Truth doc or ADR was updated, **before** dispatching code writers; retain its verdict in review/handoff records. Skip `spec-reviewer` if every doc-round item is `no-update` and no ADR changed.
- **`requires_spec_authorization_evidence=true`** is a path-based signal, not proof of approval. Before editing selected Product Truth files, record:
  1. authorization source (direct human task or human-approved plan),
  2. selected spec files, and
  3. exact approved behavior covered for those files.
  This record is the Decision-layer carrier (`docs/ARCHITECTURE.md §4`). A direct human task or approved plan is sufficient when the spec only records behavior already approved by it; do not re-ask the same approval. Pause only if no source exists or the edit expands scope/semantics/permissions/invariants/acceptance criteria.
- Dispatch any remaining `harness_writer_roles` after the doc round (and `spec-reviewer` if triggered), before `code_writer_roles`; run `code_review_roles` after code writers, then run the selected gate profile.

## Verification & Diff Evidence

- Local current-work verification requires exact `--changed-files <path> [...]`. When any `.sol` file changed, pass `GATE_DIFF_BASE=<git-ref>` (preferred) or a `mktemp` patch outside the repo via `CHANGE_CLASSIFIER_DIFF_FILE` and delete the temp file after `gate.sh` exits. Never commit or leave diff-evidence files in the repo.
- Ignored/local scratch artifacts are outside repository readiness: verify them separately and mark repo gate N/A; move them to a policy-classified tracked path before claiming repo readiness.
- Never claim pass/complete without fresh output from the matching `gate.sh` profile; missing evidence stays blocked/fail.

## Reviewer Dispatch & Handoffs

- Capture `REVIEW_BASE=$(git rev-parse HEAD)` before dispatching an implementer (never use `HEAD~1`, which truncates multi-commit tasks).
- **Diff handoff**:
  - Multi-file / large diff: run `script/harness/review-package.sh "$REVIEW_BASE"` and pass the output file path so the diff stays out of main-session context.
  - Small single-file diff already read: inline snippet is acceptable.
  - Never paste accumulated prior-round summaries into later dispatches — pass only the diff file path and current findings list.
- **`refinement-reviewer`**:
  1. Write byte-sorted canonical `changed_files` to a temp file and generate its package with `script/harness/review-package.sh "$REVIEW_BASE" [HEAD] [OUTFILE] --files <changed_files...>`. Confirm `## Scope Manifest` matches `changed_files` before dispatch.
  2. Before consuming any JSON output, run `bash script/harness/validate-refinement-review.sh RESPONSE_JSON REVIEW_PACKAGE CHANGED_FILES_FILE`. Nonzero = `blocked` (repair inputs and re-dispatch).
  3. Process `handoffs` first (`security` → `security-reviewer`, `correctness` → `logic-reviewer`; never route a writer from a handoff). Then route only proven actionable `findings` to the owning writer (every resulting fix requires a fresh `refinement-reviewer` pass).
  4. `candidate` never routes a writer (valid final output; record `hypothesis` and `required_evidence`). Strict verdicts: `pass` (all arrays empty, full `reviewed_files`), `action-required` (≥1 report item, full `reviewed_files`), `blocked` (empty arrays, partial `reviewed_files`, reason in `summary`).
- **`needs_cross_check: true`** (`logic-reviewer` / `spec-reviewer`): main session adjudicates using cross-file/cross-task context — either route a confirmed gap back to the owning writer + re-review, or close as non-issue. Never silently drop.
- **`needs_fp_check: true`** (`security-reviewer`): route to the `fp-check` skill to verify exploitability before acting.

## Retry Routing

- `solidity_prod` / `solidity_test` or code-review feedback → `solidity-implementer`.
- `harness_control` or spec/doc-review feedback → `process-implementer`.
- Batch all findings for the same writer into one re-dispatch; split only across different writer surfaces.
