# OutStake Lessons

Scope: failures owned by OutStake's contract/test/harness layer. Root orchestration failures live in `/home/azkrale/Web3Project/LESSONS.md`.

Fixed row format: `id | rule | evidence (commit hash or path:line) | seen (distinct dates) | status (prose → policy → check) | check`

| id | rule | evidence | seen | status | check |
|---|---|---|---|---|---|
| L-001 | Forge-lint baseline keys include the source-line hash; a same-detector/same-file text refactor needs `rehash --write`, never a full `regen` that silently accepts new findings. | `script/harness/forge-lint-baseline.sh` | 2026-12-18 | check | `script/harness/test-forge-lint-baseline.sh` |
| L-002 | Role-body text from `## Role` onward must stay identical across `.claude/agents`, `.codex/agents`, `.zcode/agents`; tool metadata is the only tree-specific part. | `check-agent-role-sync.sh` | 2026-12-18 | check | `script/harness/check-agent-role-sync.sh` |
