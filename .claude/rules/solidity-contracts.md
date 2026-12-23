---
paths:
  - "src/**/*.sol"
---
# Solidity production contracts (`src/`)

Repo-specific conventions not already enforced by `forge fmt`, `solhint.config.js` (`compiler-version`, `func-visibility`, `visibility-modifier-order`, `state-visibility`, `no-global-import`, `duplicated-imports`, `gas-custom-errors`, `avoid-tx-origin`, `reentrancy`), `forge lint`, or `gate.sh`.

## Layout & Naming
- File order: SPDX → `pragma` → named `import`s → `interface` → `library` → `contract`.
- Inside a contract/library/interface: types (`struct`/`enum`) → state variables → events → errors → modifiers → `constructor`/`receive`/`fallback` → functions (`external` → `public` → `internal` → `private`; state-changing before `view` before `pure`).
- **`immutable` variables use `mixedCase`** (match surrounding file — intentional deviation from `forge lint` UPPER_SNAKE_CASE default).
- Prefix `private`/`internal` functions and state variables with a single leading `_`; never bulk-strip `_` when promoting visibility without auditing call sites.
- Resolve parameter name clashes with a trailing `_` (`owner_`); struct-helper library functions name the first parameter `self`.
- On surgical edits, follow the file's existing style; do not rename or reorder unrelated code.

## NatSpec & Comments
- Annotate every contract/interface/library (`@title`/`@notice`) and every non-trivial `public`/`external` member (`@param`, `@return`, reverts/invariants).
- Follow `.harness/runtime/editing-conventions.md` for **Beginner-Readable Code** and **Code-Length Prechecks** (canonical rule — do not add label-only `code.length` checks).
- Comments/NatSpec/error strings must stay self-contained (no `docs/`, `ADR`, or audit finding refs; enforced by `check-code-containment.sh` and `check-prose-invariants.sh`).

## Security & Upgradeable Cautions
- Apply Checks-Effects-Interactions (CEI) and pull-over-push withdrawals; cap or document storage/user-bounded loops; verify overflow safety before `unchecked{}`; avoid external calls or heavy logic in modifiers; do not `keccak256(msg.data)` with sub-32-byte params.
- Upgradeable contracts: never persist internal function pointers across upgrades; `delete`/`pop` on containers holding mappings leaks mapping entries.
- Build/test through `bash script/harness/forge-serialize.sh` (see `.harness/runtime/forge-build-and-worktree.md`); `forge lint` suppressions live in `script/harness/forge-lint-baseline.json` (never inline suppress).
