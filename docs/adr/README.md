# OutStake Architecture Decision Records (ADR)

`docs/adr/` is tracked in Git so architectural decisions travel with the codebase, CI, and external reviews.

## When to write an ADR (3-question test)

Write an ADR only when **all three** are true:

1. **Hard to reverse:** Changing course later would be costly (storage layout, upgrade topology, trust boundaries, protocol economics, core runtime architecture).
2. **Real tradeoff:** At least two reasonable alternatives exist with meaningfully different consequences.
3. **Future reader risk:** Someone joining in six months would likely get burned or accidentally undo the choice without this record.

## When NOT to write an ADR

Put these in **commit messages, PR descriptions, or specs** instead:

- Adding a harness surface pattern, hook file, or regex entry.
- Internal helper refactors, script reorganizations, wording fixes, or formatting.
- Routine bug fixes, test additions, or spec clarifications.

## Format & rules

- Filename: `NNNN-lowercase-kebab.md` (no duplicate numbers; gaps are allowed so obsolete records can be pruned).
- Status (optional, in YAML frontmatter or `- Status: ...`): `proposed | accepted | rejected | superseded | deprecated`.
- Required sections: an H1 heading (`# ...`) plus non-empty `## Context`, `## Decision`, and `## Consequences`.
- **ADRs MAY reference code** (files, paths, contracts, scripts, symbols) so decisions stay concrete and readable.
- **Open-source code containment stays one-way:** Solidity source comments, NatSpec, and error strings must never cite `docs/` or `ADR-NNNN` (enforced by `script/harness/check-code-containment.sh`).
- Gate enforcement: `orchestration_rules.adr.required_paths` is empty by default; even if populated, `adr_required_missing` is a non-blocking warning reminder, never a hard block.
- Validator: `bash script/harness/check-adr.sh` checks only filename format, duplicate numbers, symlink safety, H1, required sections, and declared status.

## Existing records

- [0001-truth-source-and-conformance-model.md](0001-truth-source-and-conformance-model.md) — Truth source and conformance model
- [0002-normative-specs-and-implementation-evidence.md](0002-normative-specs-and-implementation-evidence.md) — Normative specs and implementation evidence
- [0005-code-length-precheck-policy.md](0005-code-length-precheck-policy.md) — No meaningless code-length presence prechecks
