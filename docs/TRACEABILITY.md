# OutStake Traceability

- Machine truth: .harness/policy.json
- Session contract: .harness/runtime/main-session-contract.md
- Forge build/worktree rules: .harness/runtime/forge-build-and-worktree.md
- Editing conventions: .harness/runtime/editing-conventions.md
- New `.harness/runtime/` files must be registered in this list in the same change that creates them
- Policy schema: .harness/schemas/policy.schema.json
- Claude agents: .claude/agents/*
- Codex agents: .codex/agents/*
- ZCode agents: .zcode/agents/*
- ZCode hooks: ~/.zcode/cli/config.json (user-scope, machine-local, NOT version-controlled)
- Enforcement entrypoint: script/harness/gate.sh
- Spec anchor checker: script/harness/check-spec-anchors.sh (policy-driven by `.harness/policy.json` `orchestration_rules.spec_anchors` root docs / external allowlist / version 2 baseline; no inline evidence labels)
- Spec anchor baseline: script/harness/spec-anchors-baseline.json (version 2; only `unresolved_anchors`)
- ADR index/guide: docs/adr/README.md (Git-tracked)
- ADR template: docs/adr/template.md (Git-tracked)
- ADR store: docs/adr/** (Git-tracked, `local_only: false`, decision-driven)
- ADR checker: script/harness/check-adr.sh (lightweight Nygard/MADR checks; ADRs may reference code)
- Code containment checker: script/harness/check-code-containment.sh (policy-driven by `.harness/policy.json` `orchestration_rules.code_containment` path_patterns/forbidden_patterns)
- Implementation Evidence entry: docs/IMPLEMENTATION_EVIDENCE.md
- Spec ownership rules: `.harness/policy.json` `orchestration_rules.spec_ownership`
- ADR governance policy: `.harness/policy.json` `orchestration_rules.adr` (`local_only: false`, `required_paths: []`; `adr_required_missing` is warning-only)
- Code containment policy: `.harness/policy.json` `orchestration_rules.code_containment`
- Document layering and conflict state-machine home: docs/ARCHITECTURE.md §4
- Scope-rule generator: script/harness/sync-agent-docs.sh (regenerates `.claude/rules/solidity-*.md` from the nested `src/AGENTS.md`, `script/AGENTS.md`, `test/AGENTS.md`; `--check` verifies no drift)
- Generated scope rules: `.claude/rules/solidity-contracts.md` (from `src/AGENTS.md`), `.claude/rules/solidity-scripts.md` (from `script/AGENTS.md`), `.claude/rules/solidity-tests.md` (from `test/AGENTS.md`)
- CI gate entrypoint: script/harness/ci-gate-entrypoint.sh

The gate reports phase fields for `harness_writer_roles`, `code_writer_roles`, and `code_review_roles`.

For `prod-semantic` work, classification precedes dispatch. Verify mode also runs the spec anchor checker and version 2 baseline growth guard, ADR checker, and code containment checker; the gate computes and emits `required_spec_docs`, `doc_round_required`, `adr_required`, `adr_changed`, `spec_anchors_status`, `adr_status` (`pass` / `fail` / `skipped`), `code_containment_status`, and blocking codes `spec_ownership_missing` / `spec_anchor_broken` / `spec_baseline_growth` / `adr_broken` / `code_containment_broken` / `test_mapping_missing` (`adr_required_missing` is a non-blocking warning reminder). Broader semantic affected-doc judgment remains the main session's responsibility before doc writers, `spec-reviewer`, code writers, or code reviewers are dispatched. Product Truth carries no inline evidence labels; `File.sol::symbol` references are traceability links checked by `check-spec-anchors.sh`. Open-source code containment is one-way: Solidity code must not cite `docs/` or `ADR-NNNN`, while ADRs may reference code.
