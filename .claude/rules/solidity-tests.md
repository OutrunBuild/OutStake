---
paths:
  - "test/**/*.sol"
---
# Solidity tests (`test/`)

Register test mappings in `.harness/policy.json`. Review inheritance manually because `check-prose-invariants.sh` uses heuristics.

## Naming & Layout
- Files end in `.t.sol`, inherit `forge-std/Test.sol`, and mirror `src/` structure.
- Function naming: `test_Description`, `testFuzz_Description`, `test_RevertWhen_Condition` / `test_RevertIf_Condition`, `invariant_Description`.
- Expose internals via a harness under the area's `mocks/` directory (e.g. `exposed_mint`), never by widening production visibility.

## Fuzz, Invariant & Fork Patterns
- Prefer `bound(x, lo, hi)` over `vm.assume(cond)` to avoid discarding fuzz inputs; cover zero/max amounts and unauthorized callers.
- Invariant suites use a handler contract with `targetContract()`/`targetSelector()` (matching `OutrunStakingPositionInvariantUpgradeable`).
- Fork tests must pin explicit block numbers for reproducible evidence (see `SYAdaptersFork.t.sol` and RPC env vars in `foundry.toml`).

## Mocks & Inheritance
- Follow `.harness/runtime/editing-conventions.md` (`Mock Fidelity & Test Placement`): mocks live under `<area>/mocks/`, reuse `src/` interfaces, model every seam the tested path depends on, declare `@dev Partial mock:` when intentionally partial, and keep token-surface seams mutually consistent.
- Never inherit concrete upgradeable `src/` contracts. Only harnesses in the area’s `mocks/` may inherit abstract upgradeable contracts, solely to implement abstract functions for unit tests or expose internal `pure`/`view` functions.
- Run tests through `bash script/harness/forge-serialize.sh test ...` (see `.harness/runtime/forge-build-and-worktree.md`).
