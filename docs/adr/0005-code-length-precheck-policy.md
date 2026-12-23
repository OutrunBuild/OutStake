---
id: ADR-0005
title: No meaningless code-length presence prechecks
status: accepted
date: 2026-12-21
supersedes: []
superseded_by: []
---

# ADR-0005: No meaningless code-length presence prechecks

## Context

A code-length or `extcodesize` check only proves that some code exists at an address. Any deployed contract passes that check, so it cannot validate that the address is the intended contract, implements the expected interface, or holds correct state. Address correctness is a manual and off-chain responsibility (deployment review, verification, and explicit configuration checks), not something a presence check can enforce.

Across the protocol and deployment tooling, label-only presence prechecks had been added that merely converted, renamed, or moved an already fail-closed empty-return, ABI-decode, or `extcodesize` revert into a custom error or an earlier revert. Those prechecks changed no observable behavior, yet they accumulated dedicated custom errors, interface declarations, tests, and documentation entries whose only purpose was to label the check. The direct human instruction of 2026-12-21 prohibits these meaningless presence prechecks and directs removal of label-only checks while keeping proven behavioral gates.

## Decision

1. **Prohibit label-only code-length presence prechecks.** Never add a code-length or `extcodesize` presence precheck whose only effect is converting, renaming, or moving an already fail-closed empty-return / ABI-decode / `extcodesize` revert into a custom error or an earlier revert. The scope is unqualified and covers all addresses — configured, admin/owner/deployer-selected, user-supplied, or interface-discovered — across initializers/constructors, admin setters, upgrade gates, router/facet dependency checks, and deployment/script readiness checks that validate an address before use.
2. **No labeling artifacts.** Do not add a custom error, interface declaration, test, or documentation entry solely to label such a check. Let the first direct call that requires return data fail closed on its own.
3. **Narrow behavioral exceptions with proof.** A code-length check is allowed only when presence or absence changes a real control-flow branch (artifact reuse versus deploy, salt-consumed / idempotency / logging state detection), or prevents a proven silent success that the next operation does not already catch (clone or `delegatecall` to a codeless implementation; ERC-20 empty-return semantics), or is a semantic presence gate where code presence itself is the enforced property (for example, entrypoints restricted to deployed contract accounts, distinct from validating that an address is the intended dependency). Require explicit proof: a trace or regression test showing observable behavior differs when the check is removed (and, for silent-success prevention, that the next operation does not already fail closed). Without that proof, omit the check; when in doubt, omit it.
4. **Minimal artifacts for allowed gates.** A narrowly allowed behavioral gate may keep only the minimal revert/error and test justified by the proven behavior; no documentation entry exists solely to name a code-length check. Existing label-only checks and their dedicated errors/interfaces/tests/docs are removed when touching that code; affected product documentation is revised through the normal specification revision process.
5. **Canonical rule location.** The operative rule lives in the harness editing conventions section `Code-Length Prechecks` and is mirrored in the repository contract and the scope agent rules (production contracts and scripts).

## Consequences

- Removing a label-only check preserves behavior when the immediately following operation already reverts with the same error or selector for codeless, EOA, short-return, and out-of-domain inputs; the fail-closed boundary moves to the first direct call that requires return data.
- Code and documentation surface shrinks: label-only custom errors, interface declarations, tests, and documentation entries are removed together with the check instead of being maintained.
- Address correctness is explicitly a manual/off-chain responsibility; code-length presence checks can no longer create false assurance that an address is the intended dependency.
- Proven behavioral gates remain permitted: artifact reuse versus deploy, salt-consumed/idempotency/logging state detection, clone or `delegatecall` to a codeless implementation, ERC-20 empty-return semantics, and semantic contract-account presence gates. Each must carry trace or regression-test proof of an observable behavioral difference.
- Future edits that touch code containing a label-only check must remove the check and its dedicated artifacts, and any affected product documentation must be revised through the specification revision flow rather than keeping a documentation entry for the check alone.

## Alternatives considered

- **Keep label-only prechecks with custom errors for observability**: rejected; they rename or front-run an already fail-closed revert without validating the address or interface, and they add error, test, and documentation surface that misleads readers into treating presence as validation.
- **Ban all code-length checks unconditionally**: rejected; it would remove proven behavioral gates such as artifact reuse versus deploy, salt-consumed/idempotency/logging state detection, clone/delegatecall silent-success prevention, ERC-20 empty-return handling, and semantic contract-account presence entrypoints.
- **Replace presence checks with interface detection**: rejected; interface detection still cannot validate that an address is the intended contract or holds correct state, requires a standard many target contracts do not implement, and adds a dependency surface without closing the address-identity gap.

## References

- `docs/adr/README.md`
- `docs/adr/0001-truth-source-and-conformance-model.md`
- `docs/ARCHITECTURE.md` §4
- `docs/VERIFICATION.md`
