# OutStake Traceability

- Machine truth: `.harness/policy.json`
- Session contract: `.harness/runtime/main-session-contract.md`
- Forge build/worktree rules: `.harness/runtime/forge-build-and-worktree.md`
- Editing conventions: `.harness/runtime/editing-conventions.md`
- Policy schema: `.harness/schemas/policy.schema.json`
- Agent trees: `.claude/agents/*`, `.codex/agents/*`, `.zcode/agents/*` (role-body sync checked by `script/harness/check-agent-role-sync.sh`)
- ZCode hooks: `~/.zcode/cli/config.json` (user-scope, machine-local, not version-controlled)
- Antigravity hooks: `.agents/hooks.json`, `.agents/hooks/safety-guard.py`
- Enforcement entrypoint: `script/harness/gate.sh` (CI wrapper: `script/harness/ci-gate-entrypoint.sh`)
- Spec anchor checker & baseline: `script/harness/check-spec-anchors.sh`, `script/harness/spec-anchors-baseline.json` (v2 `unresolved_anchors`)
- ADR governance & checker: `docs/adr/README.md`, `docs/adr/template.md`, `docs/adr/**` (Git-tracked, `local_only: false`), `script/harness/check-adr.sh`
- Code containment checker: `script/harness/check-code-containment.sh`
- Prose/doc/test invariants checker: `script/harness/check-prose-invariants.sh`
- Scope-rule generator: `script/harness/sync-agent-docs.sh` (`{src,script,test}/AGENTS.md` → `.claude/rules/solidity-{contracts,scripts,tests}.md`)
- Document layering & conformance model: `docs/ARCHITECTURE.md §4`
- Implementation Evidence entry: `docs/IMPLEMENTATION_EVIDENCE.md`
- Verification profiles & gate checks: `docs/VERIFICATION.md`

The gate reports phase fields for `harness_writer_roles`, `code_writer_roles`, and `code_review_roles`.
