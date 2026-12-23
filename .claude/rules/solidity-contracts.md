---
paths:
  - "src/**/*.sol"
---
# Solidity production contracts (`src/`)

Solhint errors fail the lint step. Review `avoid-tx-origin`, `reentrancy` and `gas-custom-errors` manually because these warnings do not fail the step. Treat compiler warnings as errors.

## Layout, Signatures & Naming
- File order: SPDX → `pragma` → named `import`s → `interface` → `library` → `contract`.
- Inside a contract/library/interface: types (`struct`/`enum`) → state variables → events → errors → modifiers → `constructor`/`receive`/`fallback` → functions (`external` → `public` → `internal` → `private`; state-changing before `view` before `pure`).
- Modifier order: visibility → mutability (`view`/`pure`) → `virtual` → `override` → custom modifiers.
- Naming: PascalCase for contracts/libraries/interfaces/structs/enums/events/errors; mixedCase for functions/params/modifiers/locals/state variables; UPPER_CASE_WITH_UNDERSCORES for `constant`; **`immutable` uses `mixedCase`** (match surrounding file — intentional deviation from `forge lint` UPPER_SNAKE_CASE default).
- Acronyms: capitalize all letters in PascalCase (`HTTPServerError`), only the leading letter lowercase in mixedCase (`xmlHTTPRequest`); never use single-letter variables `l`, `O`, or `I`.
- Prefix `private`/`internal` functions and state variables with a single leading `_`; never bulk-strip `_` when promoting visibility without auditing call sites.
- Resolve parameter name clashes with a trailing `_` (`owner_`); struct-helper library functions name the first parameter `self`.
- Prefer custom errors (`error X(); revert X();`) over `require(cond, "string")`.
- On surgical edits, follow the file's existing style; do not rename or reorder unrelated code.

## NatSpec & Comments
- Annotate every contract/interface/library (`@title`/`@notice`) and every non-trivial `public`/`external` member (`@param`, `@return`, reverts/invariants).
- Follow `.harness/runtime/editing-conventions.md` for **Beginner-Readable Code** and **Code-Length Prechecks** (canonical rule — do not add label-only `code.length` checks).
- Comments/NatSpec/error strings must stay self-contained (no `docs/`, `ADR`, or audit finding refs).

## Security, Tooling & Compiler
- Never authorize with `tx.origin`, store secrets on-chain, or use block metadata for randomness. Send ETH via `.call{value: amount}("")`, check success and guard against reentrancy.
- Apply Checks-Effects-Interactions (CEI) and pull-over-push withdrawals; cap or document storage/user-bounded loops; verify overflow safety before `unchecked{}`; avoid external calls or heavy logic in modifiers; do not `keccak256(msg.data)` with sub-32-byte params.
- Upgradeable contracts: never persist internal function pointers across upgrades; `delete`/`pop` on containers holding mappings leaks mapping entries.
- Use `forge taint` for untrusted-data flows; check pre-ship with `forge test -vvvv`, `forge lint`, and `forge fmt --check`, routing compile-capable test/build via `bash script/harness/forge-serialize.sh` (see `.harness/runtime/forge-build-and-worktree.md`). `forge lint` suppressions live in `script/harness/forge-lint-baseline.json` (never inline suppress).
- Compiler settings: Solidity `0.8.38`, `via_ir = true`, `optimizer_runs = 200`, `evm_version = prague`.
- Production signing keys belong in a keystore or hardware wallet (never plaintext, never Anvil defaults); keep `.env` out of VCS. `BaseScript` currently reads `PRIVATE_KEY` via `vm.envUint`, so no keystore/HW flow exists yet (see `script/AGENTS.md`).
