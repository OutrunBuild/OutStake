# Editing Conventions

Read before editing `.sol` files, tests/mocks, `docs/`, or nested `{src,script,test}/AGENTS.md`.

## Beginner-Readable Code (high priority)

- Optimize for top-to-bottom readability by a newcomer: prefer plain names over protocol jargon or shorthand; explain unavoidable domain terms in a short comment at first use.
- Add short implementation comments for non-obvious business logic, invariants, or cross-step reasoning (NatSpec alone is not enough).
- Extract a helper only when it clearly improves readability, naming, reuse, or testability; inline trivial single-use helpers rather than forcing readers to jump around.

## Code-Length Prechecks (high priority — canonical rule)

- `code.length` / `extcodesize` proves only that *some* code exists — any deployed contract passes. It cannot validate address identity, expected interface, or state (address correctness is off-chain).
- Never add a presence precheck whose only effect is converting/renaming an already fail-closed empty-return or ABI-decode revert into a custom error or earlier revert. Let the first direct call requiring return data fail closed on its own.
- Allowed **only** for: (a) a behavioral control-flow gate (artifact reuse vs deploy, salt-consumed detection); (b) blocking a proven silent success the next operation would miss (`delegatecall`/clone to a codeless target, ERC-20 empty-return semantics); or (c) a semantic contract-account presence gate where code presence itself is the enforced property.
- Require explicit proof (a trace or regression test showing observable behavior differs when the check is removed, and for silent-success prevention that the next op does not fail closed). No proof or unsure → omit. Keep only the minimal error/test justified by proof; remove existing label-only checks (and their dedicated errors/interfaces/tests/docs, revising specs in the same changeset) when touching that code.

## Mock Fidelity & Test Placement

- Mocks go in the area's `mocks/` subdirectory (e.g. `test/support/mocks/`, `test/upgradeable/mocks/`, `test/deploy/mocks/`); reuse `src/` interfaces unless insufficient.
- Every mock implementing a production interface must model every seam the tested path depends on. If a mock intentionally models only part of an interface, its header NatSpec MUST include `@dev Partial mock:` listing modeled and unmodeled seams.
- Token-surface seams must stay consistent: `getTokensIn`/`getTokensOut` must match `isValidTokenIn`/`isValidTokenOut`, and `redeem` must not mint new mock SY to satisfy a token-out path.
- Mechanical rules enforced by `script/harness/check-prose-invariants.sh` and `gate.sh`: no `File.sol:123` line-number citations in `docs/` (use `File.sol::symbol`), no test inheritance of concrete upgradeable `src/` contracts (abstract upgradeable harnesses allowed only under `*/mocks/*`), and `.claude/rules/solidity-*.md` stay synced via `bash script/harness/sync-agent-docs.sh`.
