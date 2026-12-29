#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

run_classify() {
    local name="$1"
    local changed_files="$2"
    local diff_file="${3-}"
    local expected_status="${4-0}"
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local status
    local -a changed_file_args=()

    mapfile -t changed_file_args <"$changed_files"

    set +e
    if [ -n "$diff_file" ]; then
        RUN_RECORD_PATH="$record" CHANGE_CLASSIFIER_DIFF_FILE="$diff_file" \
            bash script/harness/gate.sh --classify-only --changed-files "${changed_file_args[@]}" >"$stdout"
        status=$?
    else
        RUN_RECORD_PATH="$record" \
            bash script/harness/gate.sh --classify-only --changed-files "${changed_file_args[@]}" >"$stdout"
        status=$?
    fi
    set -e

    if [ "$status" -ne "$expected_status" ]; then
        echo "expected classify status $expected_status for $name, got $status" >&2
        return 1
    fi

    jq -e . "$record" >/dev/null
    jq -e . "$stdout" >/dev/null
    printf '%s\n' "$record"
}

run_classify_with_changed_args() {
    local name="$1"
    shift
    local expected_status="${1-0}"
    shift
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local status

    set +e
    RUN_RECORD_PATH="$record" \
        bash script/harness/gate.sh --classify-only "$@" >"$stdout"
    status=$?
    set -e

    if [ "$status" -ne "$expected_status" ]; then
        echo "expected classify status $expected_status for $name, got $status" >&2
        return 1
    fi

    jq -e . "$record" >/dev/null
    jq -e . "$stdout" >/dev/null
    printf '%s\n' "$record"
}

run_classify_from_subdir() {
    local name="$1"
    local subdir="$2"
    local expected_status="${3-0}"
    shift 3
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local stderr="$tmp_dir/$name.stderr"
    local status

    set +e
    (
        cd "$subdir"
        RUN_RECORD_PATH="$record" \
            bash ../script/harness/gate.sh --classify-only --changed-files "$@" >"$stdout" 2>"$stderr"
    )
    status=$?
    set -e

    if [ "$status" -ne "$expected_status" ]; then
        echo "expected classify status $expected_status for $name, got $status" >&2
        return 1
    fi

    jq -e . "$record" >/dev/null
    jq -e . "$stdout" >/dev/null
    printf '%s\n' "$record"
}

run_classify_capture() {
    local name="$1"
    shift
    local stdout="$tmp_dir/$name.stdout"
    local stderr="$tmp_dir/$name.stderr"
    local status

    set +e
    bash script/harness/gate.sh --classify-only --changed-files "$@" >"$stdout" 2>"$stderr"
    status=$?
    set -e

    printf '%s\n%s\n%s\n' "$status" "$stdout" "$stderr"
}

run_planned_capture() {
    local name="$1"
    shift
    local stdout="$tmp_dir/$name.stdout"
    local stderr="$tmp_dir/$name.stderr"
    local status

    set +e
    bash script/harness/gate.sh --classify-only --planned-files "$@" >"$stdout" 2>"$stderr"
    status=$?
    set -e

    printf '%s\n%s\n%s\n' "$status" "$stdout" "$stderr"
}

seed_policy_specs_in_scratch() {
    local repo="$1"
    local spec_doc
    local root_doc

    while IFS= read -r spec_doc; do
        [ -n "$spec_doc" ] || continue
        mkdir -p "$repo/$(dirname "$spec_doc")"
        if [ ! -f "$repo/$spec_doc" ]; then
            : >"$repo/$spec_doc"
        fi
    done < <(jq -r '.orchestration_rules.spec_ownership[].specs[]' .harness/policy.json | sort -u)
    while IFS= read -r root_doc; do
        [ -n "$root_doc" ] || continue
        mkdir -p "$repo/$(dirname "$root_doc")"
        if [ ! -f "$repo/$root_doc" ]; then
            : >"$repo/$root_doc"
        fi
    done < <(jq -r '.orchestration_rules.spec_anchors.product_truth_root_docs[]' .harness/policy.json | sort -u)
}

copy_gate_helper_scripts() {
    local repo="$1"
    local helper

    # gate.sh routes every forge invocation through forge-serialize.sh, that
    # wrapper shells out to forge-lint-baseline.sh on builds, and the full/ci
    # slither check shells out to slither-baseline.sh; each baseline manager
    # reads its JSON next to the script. Copy the whole runtime chain (plus
    # prove-regression-sensitivity.sh, which gate invokes when
    # PROVE_RED_RECORD is set) so gate verify inside a scratch repo cannot die
    # on a missing script before emitting its record. The guarded optional
    # checks (sync-agent-docs.sh, check-agent-role-sync.sh,
    # test-forge-lint-baseline.sh) are deliberately not copied: gate skips
    # them when absent, and their inputs do not exist in a minimal scratch repo.
    for helper in forge-serialize.sh forge-lint-baseline.sh slither-baseline.sh prove-regression-sensitivity.sh; do
        cp "script/harness/$helper" "$repo/script/harness/$helper"
    done
    cp script/harness/forge-lint-baseline.json script/harness/slither-baseline.json "$repo/script/harness/"
}

run_default_classify_in_scratch_repo() {
    local name="$1"
    local dirty_file="${2-}"
    local repo="$tmp_dir/$name.repo"
    local record="$tmp_dir/$name.record.json"

    mkdir -p "$repo/script/harness" "$repo/.harness"
    cp script/harness/gate.sh "$repo/script/harness/gate.sh"
    copy_gate_helper_scripts "$repo"
    cp -R .harness/policy.json .harness/schemas "$repo/.harness/"
    seed_policy_specs_in_scratch "$repo"
    # The policy's test_mapping references repo test files, and the gate validates those
    # references against the working tree; seed stub files so the scratch repo satisfies it.
    while IFS= read -r mapped_test; do
        mkdir -p "$repo/$(dirname "$mapped_test")"
        : >"$repo/$mapped_test"
    done < <(jq -r '.test_mapping | .. | strings | select(startswith("test/"))' .harness/policy.json | sort -u)
    (
        cd "$repo"
        git init -q
        git config user.email test@example.invalid
        git config user.name "Harness Test"
        git add .
        git commit -q -m baseline
        if [ -n "$dirty_file" ]; then
            mkdir -p "$(dirname "$dirty_file")"
            printf 'dirty\n' >"$dirty_file"
        fi
        RUN_RECORD_PATH="$record" bash script/harness/gate.sh --classify-only >/dev/null
    )

    jq -e . "$record" >/dev/null
    printf '%s\n' "$record"
}

make_gate_scratch_repo() {
    local repo="$1"
    local hard_block="${2:-true}"
    local baseline_content="${3-}"
    local baseline_rel

    mkdir -p "$repo/script/harness" "$repo/.harness/schemas" "$repo/src/assets" "$repo/docs/spec" "$repo/docs/adr"
    cp script/harness/gate.sh "$repo/script/harness/gate.sh"
    cp script/harness/check-spec-anchors.sh "$repo/script/harness/check-spec-anchors.sh"
    cp script/harness/check-adr.sh "$repo/script/harness/check-adr.sh"
    cp script/harness/check-code-containment.sh "$repo/script/harness/check-code-containment.sh"
    copy_gate_helper_scripts "$repo"
    cp .harness/schemas/policy.schema.json "$repo/.harness/schemas/policy.schema.json"
    cat >"$repo/docs/adr/template.md" <<'EOF'
---
id: ADR-0000
title: TBD
status: proposed
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0000: TBD

## Context

TBD

## Decision

TBD

## Consequences

TBD
EOF
    cat >"$repo/docs/adr/0001-base-decision.md" <<'EOF'
---
id: ADR-0001
title: Base Decision
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Base Decision

## Context

Base context.

## Decision

Base decision.

## Consequences

Base consequences.
EOF
    cat >"$repo/docs/adr/README.md" <<'EOF'
# Architecture Decision Records

| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0001 | Base Decision | accepted | 2026-01-01 | [0001-base-decision.md](0001-base-decision.md) |
EOF
    jq --argjson hard "$hard_block" \
        '.orchestration_rules.spec_anchors.hard_block_on_broken = $hard' \
        .harness/policy.json >"$repo/.harness/policy.json"
    seed_policy_specs_in_scratch "$repo"
    while IFS= read -r mapped_test; do
        mkdir -p "$repo/$(dirname "$mapped_test")"
        : >"$repo/$mapped_test"
    done < <(jq -r '.test_mapping | .. | strings | select(startswith("test/"))' .harness/policy.json | sort -u)
    cat >"$repo/src/assets/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
}
EOF
    if [ -n "$baseline_content" ]; then
        baseline_rel="$(jq -r '.orchestration_rules.spec_anchors.baseline' "$repo/.harness/policy.json")"
        mkdir -p "$repo/$(dirname "$baseline_rel")"
        printf '%s\n' "$baseline_content" >"$repo/$baseline_rel"
    fi
}

run_gate_classify_in_repo() {
    local name="$1"
    local repo="$2"
    shift 2
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local status

    set +e
    (
        cd "$repo"
        RUN_RECORD_PATH="$record" \
            bash script/harness/gate.sh --classify-only --changed-files "$@" >"$stdout" 2>&1
    )
    status=$?
    set -e
    printf '%s\n%s\n%s\n' "$status" "$record" "$stdout"
}

write_changed_files() {
    local name="$1"
    shift
    local file="$tmp_dir/$name.changed"
    printf '%s\n' "$@" >"$file"
    printf '%s\n' "$file"
}

write_diff() {
    local name="$1"
    local path="$2"
    local removed="$3"
    local added="$4"
    local file="$tmp_dir/$name.diff"
    cat >"$file" <<EOF
diff --git a/$path b/$path
--- a/$path
+++ b/$path
@@ -1 +1 @@
-$removed
+$added
EOF
    printf '%s\n' "$file"
}

write_multi_diff() {
    local name="$1"
    shift
    local file="$tmp_dir/$name.diff"
    : >"$file"

    while [ "$#" -gt 0 ]; do
        local path="$1"
        local removed="$2"
        local added="$3"
        shift 3
        cat >>"$file" <<EOF
diff --git a/$path b/$path
--- a/$path
+++ b/$path
@@ -1 +1 @@
-$removed
+$added
EOF
    done

    printf '%s\n' "$file"
}

run_ci_entrypoint_capture() {
    local name="$1"
    local event_name="$2"
    local fake_bin="$tmp_dir/$name.bin"
    local capture_dir="$tmp_dir/$name.capture"
    local runner_temp="$tmp_dir/$name.runner"

    mkdir -p "$fake_bin" "$capture_dir" "$runner_temp"

    cat >"$fake_bin/npm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

capture_dir="${HARNESS_CAPTURE_DIR:?}"
printf '%s\n' "$@" >"$capture_dir/argv"
printf '%s' "${CHANGE_CLASSIFIER_DIFF_FILE:-}" >"$capture_dir/diff_path"

capture_changed_files=0
: >"$capture_dir/changed_files_args"
for arg in "$@"; do
    if [ "$capture_changed_files" -eq 1 ]; then
        if [[ "$arg" == --* ]]; then
            break
        fi
        printf '%s\n' "$arg" >>"$capture_dir/changed_files_args"
        continue
    fi
    if [ "$arg" = "--changed-files" ]; then
        capture_changed_files=1
    fi
done

if [ -n "${CHANGE_CLASSIFIER_DIFF_FILE:-}" ] && [ -f "${CHANGE_CLASSIFIER_DIFF_FILE}" ]; then
    cp "${CHANGE_CLASSIFIER_DIFF_FILE}" "$capture_dir/diff_file"
fi
EOF
    chmod +x "$fake_bin/npm"

    HARNESS_CAPTURE_DIR="$capture_dir" \
    HARNESS_EVENT_NAME="$event_name" \
    RUNNER_TEMP="$runner_temp" \
    PATH="$fake_bin:$PATH" \
    bash script/harness/ci-gate-entrypoint.sh

    printf '%s\n' "$capture_dir"
}

assert_ci_workflow_expressions() {
    python3 - <<'PY'
import yaml

with open(".github/workflows/test.yml", "r", encoding="utf-8") as fh:
    workflow = yaml.safe_load(fh)

steps = workflow["jobs"]["check"]["steps"]
run_gate_step = next(step for step in steps if step.get("name") == "Run gate:ci")
env = run_gate_step["env"]

assert env["HARNESS_EVENT_NAME"] == "${{ github.event_name }}"
assert env["RUN_RECORD_PATH"] == "${{ runner.temp }}/outstakev2-gate-ci.json"
assert run_gate_step["run"] == "bash script/harness/ci-gate-entrypoint.sh"
PY
}

run_gate_full_capture() {
    local name="$1"
    local changed_files="$2"
    local diff_file="$3"
    local fake_bin="$tmp_dir/$name.bin"
    local stdout="$tmp_dir/$name.stdout"
    local record="$tmp_dir/$name.record.json"
    local status
    local -a changed_file_args=()

    mapfile -t changed_file_args <"$changed_files"

    mkdir -p "$fake_bin"

    cat >"$fake_bin/forge" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$fake_bin/forge"

    cat >"$fake_bin/npm" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$fake_bin/npm"

    cat >"$fake_bin/slither" <<'EOF'
#!/usr/bin/env bash
cat <<'JSON'
{
  "success": true,
  "results": {
    "detectors": [
      {
        "check": "reentrancy-eth",
        "impact": "High",
        "confidence": "High",
        "first_markdown_element": "src/assets/base/OutrunERC20Upgradeable.sol#L1-L4",
        "description": "New detector finding"
      }
    ]
  }
}
JSON
exit 0
EOF
    chmod +x "$fake_bin/slither"

    set +e
    PATH="$fake_bin:$PATH" RUN_RECORD_PATH="$record" CHANGE_CLASSIFIER_DIFF_FILE="$diff_file" \
        bash script/harness/gate.sh --profile full --changed-files "${changed_file_args[@]}" >"$stdout" 2>&1
    status=$?
    set -e

    printf '%s\n%s\n%s\n' "$status" "$record" "$stdout"
}

run_gate_fast_capture() {
    local name="$1"
    local changed_files="$2"
    local diff_file="$3"
    local fake_bin="$tmp_dir/$name.bin"
    local stdout="$tmp_dir/$name.stdout"
    local record="$tmp_dir/$name.record.json"
    local capture_dir="$tmp_dir/$name.capture"
    local status
    local -a changed_file_args=()

    mapfile -t changed_file_args <"$changed_files"

    mkdir -p "$fake_bin" "$capture_dir"

    cat >"$fake_bin/forge" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

capture_dir="${HARNESS_CAPTURE_DIR:?}"
printf '%s\n' "$*" >>"$capture_dir/forge_calls"

if [ "${1-}" = "fmt" ] || [ "${1-}" = "build" ]; then
    exit 0
fi

# The gate runs `forge lint --json` through the forge-lint baseline check both
# directly and via the build wrapper; empty successful output means no findings.
if [ "${1-}" = "lint" ]; then
    exit 0
fi

if [ "${1-}" = "test" ] && [ "${2-}" = "--list" ] && [ "${3-}" = "--match-path" ]; then
    case "${4-}" in
        test/upgradeable/OracleSetterUpgradeable.t.sol)
            cat <<'LIST'
test/upgradeable/OracleSetterUpgradeable.t.sol
  OracleSetterUpgradeableTest
    testGetters_ReturnStoredAddresses
LIST
            ;;
        test/support/TokenHelper.t.sol)
            cat <<'LIST'
test/support/TokenHelper.t.sol
  TokenHelperTest
    testAction_MarksCallerAndTransfersToRecipient
LIST
            ;;
        *)
            echo "unexpected list path: ${4-}" >&2
            exit 1
            ;;
    esac
    exit 0
fi

if [ "${1-}" = "test" ] && [ "${2-}" = "--list" ] && [ "${3-}" = "--match-contract" ]; then
    cat <<'LIST'
test/upgradeable/OracleSetterUpgradeable.t.sol
  OracleSetterUpgradeableTest
    testGetters_ReturnStoredAddresses
test/support/TokenHelper.t.sol
  TokenHelperTest
    testAction_MarksCallerAndTransfersToRecipient
LIST
    exit 0
fi

if [ "${1-}" = "test" ] && [ "${2-}" = "--match-contract" ]; then
    exit 0
fi

if [ "${1-}" = "test" ] && [ "${2-}" = "--match-path" ]; then
    exit 0
fi

echo "unexpected forge invocation: $*" >&2
exit 1
EOF
    chmod +x "$fake_bin/forge"

    cat >"$fake_bin/npx" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$fake_bin/npx"

    set +e
    PATH="$fake_bin:$PATH" HARNESS_CAPTURE_DIR="$capture_dir" RUN_RECORD_PATH="$record" CHANGE_CLASSIFIER_DIFF_FILE="$diff_file" \
        bash script/harness/gate.sh --profile fast --changed-files "${changed_file_args[@]}" >"$stdout" 2>&1
    status=$?
    set -e

    printf '%s\n%s\n%s\n%s\n' "$status" "$record" "$stdout" "$capture_dir"
}

assert_no_removed_fields() {
    local record="$1"
    jq -e '
      (has("risk_tier") | not) and
      (has("high-risk") | not) and
      (has("high_risk_paths") | not) and
      (has("high_risk_tokens") | not) and
      (has("high_risk_reasons") | not) and
      (has("review_matrix") | not) and
      (has("review_triggers") | not) and
      (has("doc_writer_roles") | not) and
      (has("selected_writer_roles") | not) and
      (has("writer_role") | not) and
      (has("selected_review_roles") | not) and
      (has("selected_review_roles_source") | not) and
      (has("pre_code_review_roles") | not) and
      (has("pre_code_review_roles_source") | not) and
      (has("post_code_review_roles") | not) and
      (has("post_code_review_roles_source") | not)
    ' "$record" >/dev/null
}

docs_changed="$(write_changed_files docs docs/foo.md)"
docs_record="$(run_classify docs "$docs_changed")"
jq -e '
  .change_class == "non-semantic" and
  .orchestration_profile == "delegated" and
  .harness_writer_roles == ["process-implementer"] and
  .required_spec_docs == [] and
  (has("spec_review_required") | not) and
  .code_writer_roles == [] and
  .code_review_roles == []
' "$docs_record" >/dev/null
assert_no_removed_fields "$docs_record"

readme_changed="$(write_changed_files readme README.md)"
readme_record="$(run_classify readme "$readme_changed")"
jq -e '
  .change_class == "non-semantic" and
  .orchestration_profile == "delegated" and
  .candidate_orchestration_profile == "direct" and
  .requires_doc_editorial_attestation == true and
  .harness_writer_roles == ["process-implementer"] and
  (has("spec_review_required") | not) and
  .code_writer_roles == [] and
  .code_review_roles == []
' "$readme_record" >/dev/null
assert_no_removed_fields "$readme_record"

spec_changed="$(write_changed_files spec docs/superpowers/specs/foo.md)"
spec_record="$(run_classify spec "$spec_changed")"
jq -e '
  .orchestration_profile == "delegated" and
  .harness_writer_roles == ["process-implementer"] and
  (has("spec_review_required") | not) and
  .code_writer_roles == [] and
  .code_review_roles == [] and
  .requires_spec_authorization_evidence == true
' "$spec_record" >/dev/null
assert_no_removed_fields "$spec_record"

test_changed="$(write_changed_files testsol test/upgradeable/OutrunOFTUpgradeable.t.sol)"
test_diff="$(write_diff testsol test/upgradeable/OutrunOFTUpgradeable.t.sol 'uint256 oldValue = 1;' 'uint256 newValue = 2;')"
test_record="$(run_classify testsol "$test_changed" "$test_diff")"
jq -e '
  .change_class == "test-semantic" and
  .orchestration_profile == "direct-review" and
  .harness_writer_roles == [] and
  (has("spec_review_required") | not) and
  .code_writer_roles == ["solidity-implementer"] and
  .code_review_roles == ["logic-reviewer"]
' "$test_record" >/dev/null
assert_no_removed_fields "$test_record"

src_changed="$(write_changed_files srcsol src/assets/base/OutrunERC20Upgradeable.sol)"
src_diff="$(write_diff srcsol src/assets/base/OutrunERC20Upgradeable.sol 'uint256 oldAmount = amount;' 'uint256 newAmount = amount + 1;')"
src_record="$(run_classify srcsol "$src_changed" "$src_diff")"
jq -e '
  .change_class == "prod-semantic" and
  .orchestration_profile == "full-review" and
  .harness_writer_roles == ["process-implementer"] and
  .required_spec_docs == ["docs/spec/protocol.md", "docs/spec/common-foundations.md", "docs/spec/access-control.md"] and
  (has("spec_review_required") | not) and
  .code_writer_roles == ["solidity-implementer"] and
  (.code_review_roles | sort) == ["logic-reviewer", "refinement-reviewer", "security-reviewer"]
' "$src_record" >/dev/null
assert_no_removed_fields "$src_record"

planned_src_record="$(run_classify_with_changed_args plannedsrc 0 --planned-files src/assets/base/OutrunERC20Upgradeable.sol)"
jq -e '
  .changed_files == ["src/assets/base/OutrunERC20Upgradeable.sol"] and
  .file_input_mode == "planned-files" and
  .change_class == "prod-semantic" and
  .orchestration_profile == "full-review" and
  .required_spec_docs == ["docs/spec/protocol.md", "docs/spec/common-foundations.md", "docs/spec/access-control.md"] and
  .harness_writer_roles == ["process-implementer"] and
  .code_writer_roles == ["solidity-implementer"] and
  (.code_review_roles | sort) == ["logic-reviewer", "refinement-reviewer", "security-reviewer"] and
  (.residual_risks[] | select(.rule_id == "planned-solidity-classification"))
' "$planned_src_record" >/dev/null
assert_no_removed_fields "$planned_src_record"

planned_test_record="$(run_classify_with_changed_args plannedtest 0 --planned-files test/upgradeable/OutrunOFTUpgradeable.t.sol)"
jq -e '
  .changed_files == ["test/upgradeable/OutrunOFTUpgradeable.t.sol"] and
  .file_input_mode == "planned-files" and
  .change_class == "test-semantic" and
  .orchestration_profile == "direct-review" and
  .harness_writer_roles == [] and
  .code_writer_roles == ["solidity-implementer"] and
  .code_review_roles == ["logic-reviewer"] and
  (.residual_risks[] | select(.rule_id == "planned-solidity-classification"))
' "$planned_test_record" >/dev/null
assert_no_removed_fields "$planned_test_record"

mixed_changed="$(write_changed_files mixed src/assets/base/OutrunERC20Upgradeable.sol docs/spec/position/state-machines.md)"
mixed_record="$(run_classify mixed "$mixed_changed" "$src_diff")"
jq -e '
  .change_class == "prod-semantic" and
  .orchestration_profile == "full-review" and
  .harness_writer_roles == ["process-implementer"] and
  (has("spec_review_required") | not) and
  .code_writer_roles == ["solidity-implementer"] and
  (.code_review_roles | sort) == ["logic-reviewer", "refinement-reviewer", "security-reviewer"] and
  .requires_spec_authorization_evidence == true
' "$mixed_record" >/dev/null
assert_no_removed_fields "$mixed_record"

mixed_non_spec_changed="$(write_changed_files mixednonspec src/assets/base/OutrunERC20Upgradeable.sol docs/TRACEABILITY.md)"
mixed_non_spec_record="$(run_classify mixednonspec "$mixed_non_spec_changed" "$src_diff")"
jq -e '
  .change_class == "prod-semantic" and
  .orchestration_profile == "full-review" and
  .harness_writer_roles == ["process-implementer"] and
  (has("spec_review_required") | not) and
  .code_writer_roles == ["solidity-implementer"] and
  (.code_review_roles | sort) == ["logic-reviewer", "refinement-reviewer", "security-reviewer"] and
  .requires_spec_authorization_evidence == false
' "$mixed_non_spec_record" >/dev/null
assert_no_removed_fields "$mixed_non_spec_record"

single_direct_record="$(run_classify_with_changed_args singledirect 0 --changed-files script/harness/test-orchestration.sh)"
jq -e '
  .changed_files == ["script/harness/test-orchestration.sh"] and
  .change_class == "non-semantic" and
  .orchestration_profile == "delegated" and
  .adr_required == false and
  .adr_changed == false and
  .final_verdict == "classified"
' "$single_direct_record" >/dev/null
assert_no_removed_fields "$single_direct_record"

multi_direct_record="$(run_classify_with_changed_args multidirect 0 --changed-files script/harness/test-orchestration.sh script/harness/review-package.sh)"
jq -e '
  .changed_files == ["script/harness/test-orchestration.sh", "script/harness/review-package.sh"] and
  .change_class == "non-semantic" and
  .orchestration_profile == "delegated" and
  .adr_required == false and
  .adr_changed == false
' "$multi_direct_record" >/dev/null
assert_no_removed_fields "$multi_direct_record"

# ADR-required paths emit a non-blocking warning reminder when no ADR file is changed.
adr_store_classify_repo="$tmp_dir/adr-store-classify.repo"
make_gate_scratch_repo "$adr_store_classify_repo" true
jq '.orchestration_rules.adr.required_paths = ["^script/harness/gate\\.sh$"]' \
    "$adr_store_classify_repo/.harness/policy.json" >"$adr_store_classify_repo/.harness/policy.tmp.json"
mv "$adr_store_classify_repo/.harness/policy.tmp.json" "$adr_store_classify_repo/.harness/policy.json"
mapfile -t adr_missing_run < <(run_gate_classify_in_repo adrmissing "$adr_store_classify_repo" script/harness/gate.sh)
[ "${adr_missing_run[0]}" -eq 0 ]
adr_missing_record="${adr_missing_run[1]}"
jq -e '
  .changed_files == ["script/harness/gate.sh"] and
  .adr_required == true and
  .adr_changed == false and
  .final_verdict == "classified" and
  .orchestration_profile == "delegated" and
  (.blocking_findings[] | select(.rule_id == "adr_required_missing" and .severity == "warning"))
' "$adr_missing_record" >/dev/null
assert_no_removed_fields "$adr_missing_record"

mapfile -t adr_present_run < <(run_gate_classify_in_repo adrpresent "$adr_store_classify_repo" script/harness/gate.sh docs/adr/0004-new-decision.md)
[ "${adr_present_run[0]}" -eq 0 ]
adr_present_record="${adr_present_run[1]}"
jq -e '
  .changed_files == ["script/harness/gate.sh", "docs/adr/0004-new-decision.md"] and
  .adr_required == true and
  .adr_changed == true and
  .change_class == "non-semantic" and
  .orchestration_profile == "delegated" and
  .final_verdict == "classified" and
  ([.blocking_findings[] | select(.rule_id == "adr_required_missing")] | length) == 0
' "$adr_present_record" >/dev/null
assert_no_removed_fields "$adr_present_record"

# A filename with redundant hyphens (consecutive or trailing) is not counted as an ADR change.
for adr_malformed_name in 0004-redundant--hyphens.md 0004-trailing-.md; do
    mapfile -t adr_malformed_run < <(run_gate_classify_in_repo "adr-malformed-${adr_malformed_name%.md}" "$adr_store_classify_repo" script/harness/gate.sh "docs/adr/$adr_malformed_name")
    [ "${adr_malformed_run[0]}" -eq 0 ]
    jq -e --arg name "docs/adr/$adr_malformed_name" '
      .changed_files == ["script/harness/gate.sh", $name] and
      .adr_required == true and
      .adr_changed == false and
      .final_verdict == "classified" and
      ([.blocking_findings[] | select(.rule_id == "adr_required_missing" and .severity == "warning")] | length) == 1
    ' "${adr_malformed_run[1]}" >/dev/null
    assert_no_removed_fields "${adr_malformed_run[1]}"
done

# local_only=true with no local ADR directory skips the advisory warning.
adr_local_only_absent_classify_repo="$tmp_dir/adr-local-only-absent-classify.repo"
make_gate_scratch_repo "$adr_local_only_absent_classify_repo" true
jq '.orchestration_rules.adr.local_only = true | .orchestration_rules.adr.required_paths = ["^script/harness/gate\\.sh$"]' \
    "$adr_local_only_absent_classify_repo/.harness/policy.json" >"$adr_local_only_absent_classify_repo/.harness/policy.tmp.json"
mv "$adr_local_only_absent_classify_repo/.harness/policy.tmp.json" "$adr_local_only_absent_classify_repo/.harness/policy.json"
rm -rf "$adr_local_only_absent_classify_repo/docs/adr"
mapfile -t adr_local_only_absent_classify_run < <(run_gate_classify_in_repo adr-local-only-absent-classify "$adr_local_only_absent_classify_repo" script/harness/gate.sh)
[ "${adr_local_only_absent_classify_run[0]}" -eq 0 ]
jq -e '
  .adr_required == true and
  .adr_changed == false and
  .change_class == "non-semantic" and
  .orchestration_profile == "delegated" and
  .final_verdict == "classified" and
  ([.blocking_findings[] | select(.rule_id == "adr_required_missing")] | length) == 0
' "${adr_local_only_absent_classify_run[1]}" >/dev/null
assert_no_removed_fields "${adr_local_only_absent_classify_run[1]}"

# local_only=false with no local ADR directory emits only a non-blocking warning.
adr_local_only_false_classify_repo="$tmp_dir/adr-local-only-false-classify.repo"
make_gate_scratch_repo "$adr_local_only_false_classify_repo" true
rm -rf "$adr_local_only_false_classify_repo/docs/adr"
jq '.orchestration_rules.adr.local_only = false | .orchestration_rules.adr.required_paths = ["^script/harness/gate\\.sh$"]' \
    "$adr_local_only_false_classify_repo/.harness/policy.json" >"$adr_local_only_false_classify_repo/.harness/policy.tmp.json"
mv "$adr_local_only_false_classify_repo/.harness/policy.tmp.json" "$adr_local_only_false_classify_repo/.harness/policy.json"
mapfile -t adr_local_only_false_classify_run < <(run_gate_classify_in_repo adr-local-only-false-classify "$adr_local_only_false_classify_repo" script/harness/gate.sh)
[ "${adr_local_only_false_classify_run[0]}" -eq 0 ]
jq -e '
  .adr_required == true and
  .adr_changed == false and
  .final_verdict == "classified" and
  (.blocking_findings[] | select(.rule_id == "adr_required_missing" and .severity == "warning"))
' "${adr_local_only_false_classify_run[1]}" >/dev/null

subdir_repo_relative_record="$(run_classify_from_subdir subdirrepo docs 1 src/assets/base/OutrunERC20Upgradeable.sol)"
jq -e '
  .changed_files == ["src/assets/base/OutrunERC20Upgradeable.sol"] and
  .surfaces == "solidity_prod" and
  .change_class == "blocked" and
  .final_verdict == "blocked" and
  .semantic_prod_files == [] and
  .non_semantic_prod_files == [] and
  (.blocking_findings[] | select(.rule_id == "semantic-classification-requires-diff"))
' "$subdir_repo_relative_record" >/dev/null
assert_no_removed_fields "$subdir_repo_relative_record"

absolute_inside_record="$(run_classify_with_changed_args absinside 1 --changed-files "$repo_root/src/assets/base/OutrunERC20Upgradeable.sol")"
jq -e '
  .changed_files == ["src/assets/base/OutrunERC20Upgradeable.sol"] and
  .surfaces == "solidity_prod" and
  .change_class == "blocked" and
  .semantic_prod_files == [] and
  .non_semantic_prod_files == [] and
  .final_verdict == "blocked"
' "$absolute_inside_record" >/dev/null
assert_no_removed_fields "$absolute_inside_record"

mapfile -t absolute_outside_run < <(run_classify_capture absoutside /tmp/outstake-outside.sol)
[ "${absolute_outside_run[0]}" -eq 1 ]
grep -Fqx "[gate] ERROR: --changed-files path must be inside repo root: /tmp/outstake-outside.sol" "${absolute_outside_run[2]}"

# Path inputs are accepted only in canonical repository-relative form: a traversal,
# dot-segment, empty-segment, control-character or repository-root spelling exits
# nonzero before any surface matching instead of being routed to another surface.
canonical_expected_error="[gate] ERROR: path must be a canonical repository-relative path:"
canonical_changed_paths=(
    "docs/../src/position/OutrunStakingPositionUpgradeable.sol"
    "test/../src/position/OutrunStakingPositionUpgradeable.sol"
    "docs/spec/../ARCHITECTURE.md"
    "docs/./ARCHITECTURE.md"
    "docs//ARCHITECTURE.md"
    "../outside.sol"
    "$repo_root/docs/../src/position/OutrunStakingPositionUpgradeable.sol"
    "$repo_root"
)
canonical_changed_index=0
for canonical_path in "${canonical_changed_paths[@]}"; do
    canonical_changed_index=$((canonical_changed_index + 1))
    mapfile -t canonical_changed_run < <(run_classify_capture "canonicalchanged$canonical_changed_index" "$canonical_path")
    [ "${canonical_changed_run[0]}" -ne 0 ]
    grep -Fq "$canonical_expected_error" "${canonical_changed_run[2]}"
done

canonical_planned_paths=(
    "docs/../src/position/OutrunStakingPositionUpgradeable.sol"
    "test/../src/position/OutrunStakingPositionUpgradeable.sol"
    "docs/spec/../ARCHITECTURE.md"
    "docs/./ARCHITECTURE.md"
    "docs//ARCHITECTURE.md"
    "../outside.sol"
    "$repo_root/docs/../src/position/OutrunStakingPositionUpgradeable.sol"
    "$repo_root"
    $'docs/bad\npath.md'
    $'docs/bad\tpath.md'
    $'docs/bad\rpath.md'
)
canonical_planned_index=0
for canonical_path in "${canonical_planned_paths[@]}"; do
    canonical_planned_index=$((canonical_planned_index + 1))
    mapfile -t canonical_planned_run < <(run_planned_capture "canonicalplanned$canonical_planned_index" "$canonical_path")
    [ "${canonical_planned_run[0]}" -ne 0 ]
    grep -Fq "$canonical_expected_error" "${canonical_planned_run[2]}"
done

canonical_verify_stdout="$tmp_dir/canonicalverify.stdout"
canonical_verify_stderr="$tmp_dir/canonicalverify.stderr"
set +e
bash script/harness/gate.sh --profile fast --changed-files 'docs/../src/position/OutrunStakingPositionUpgradeable.sol' >"$canonical_verify_stdout" 2>"$canonical_verify_stderr"
canonical_verify_status=$?
set -e
[ "$canonical_verify_status" -ne 0 ]
grep -Fq "$canonical_expected_error" "$canonical_verify_stderr"

canonical_src_record="$(run_classify_with_changed_args canonicalsolidity 0 --planned-files src/position/OutrunStakingPositionUpgradeable.sol)"
jq -e '
  .changed_files == ["src/position/OutrunStakingPositionUpgradeable.sol"] and
  .surfaces == "solidity_prod" and
  .change_class == "prod-semantic" and
  .orchestration_profile == "full-review" and
  (.required_spec_docs | length) > 0
' "$canonical_src_record" >/dev/null
assert_no_removed_fields "$canonical_src_record"

canonical_dot_src_record="$(run_classify_with_changed_args canonicaldotsolidity 0 --planned-files ./src/position/OutrunStakingPositionUpgradeable.sol)"
jq -e '
  .changed_files == ["src/position/OutrunStakingPositionUpgradeable.sol"] and
  .surfaces == "solidity_prod"
' "$canonical_dot_src_record" >/dev/null
assert_no_removed_fields "$canonical_dot_src_record"

pure_unknown_changed="$(write_changed_files pureunknown notes.txt)"
pure_unknown_record="$(run_classify pureunknown "$pure_unknown_changed" "" 1)"
jq -e '
  .change_class == "no-op" and
  .orchestration_profile == "blocked" and
  .final_verdict == "blocked" and
  (.blocking_findings[] | select(.rule_id == "unclassified-paths"))
' "$pure_unknown_record" >/dev/null
assert_no_removed_fields "$pure_unknown_record"

default_record="$(run_default_classify_in_scratch_repo default README.md)"
jq -e '
  .changed_files == ["README.md"] and
  .change_class == "non-semantic" and
  .orchestration_profile == "delegated"
' "$default_record" >/dev/null
assert_no_removed_fields "$default_record"

noop_record="$(run_default_classify_in_scratch_repo noop "")"
jq -e '
  .changed_files == [] and
  .change_class == "no-op" and
  .orchestration_profile == "no-op" and
  .doc_round_required == false and
  .final_verdict == "no-op"
' "$noop_record" >/dev/null
assert_no_removed_fields "$noop_record"

assert_ci_workflow_expressions

zero_base_capture="$(run_ci_entrypoint_capture zero-base workflow_dispatch)"
grep -qx -- "run" "$zero_base_capture/argv"
grep -qx -- "gate:ci" "$zero_base_capture/argv"
grep -qx -- "--" "$zero_base_capture/argv"
grep -qx -- "--all" "$zero_base_capture/argv"
if grep -qx -- "--changed-files" "$zero_base_capture/argv"; then
    echo "zero-base CI path should not pass --changed-files" >&2
    exit 1
fi
[ ! -s "$zero_base_capture/diff_path" ]
[ ! -s "$zero_base_capture/changed_files_args" ]

diff_capture="$(run_ci_entrypoint_capture diff-based push)"
grep -qx -- "run" "$diff_capture/argv"
grep -qx -- "gate:ci" "$diff_capture/argv"
grep -qx -- "--" "$diff_capture/argv"
grep -qx -- "--all" "$diff_capture/argv"
if grep -qx -- "--changed-files" "$diff_capture/argv"; then
    echo "CI entrypoint must not pass --changed-files (it always runs --all)" >&2
    exit 1
fi
[ ! -s "$diff_capture/diff_path" ]

slither_changed="$(write_changed_files slither src/assets/base/OutrunERC20Upgradeable.sol)"
slither_diff="$(write_diff slither src/assets/base/OutrunERC20Upgradeable.sol 'uint256 oldAmount = amount;' 'uint256 newAmount = amount + 1;')"
mapfile -t slither_run < <(run_gate_full_capture slither "$slither_changed" "$slither_diff")
slither_status="${slither_run[0]}"
slither_record="${slither_run[1]}"
slither_stdout="${slither_run[2]}"
[ "$slither_status" -ne 0 ]
jq -e '
  .final_verdict == "fail" and
  .spec_anchors_status == "pass" and
  .command_results.slither_when_required.status == "failed" and
  (.blocking_findings[] | select(.rule_id == "slither_when_required"))
' "$slither_record" >/dev/null
grep -Fq "new slither finding" "$slither_stdout"

if grep -Fq "review roles are the union" docs/TRACEABILITY.md; then
    echo "TRACEABILITY still contains old review union wording" >&2
    exit 1
fi
if grep -Fq "writer may be \`mixed\`" docs/TRACEABILITY.md; then
    echo "TRACEABILITY still contains old mixed writer wording" >&2
    exit 1
fi
grep -Fq 'The gate reports phase fields for `harness_writer_roles`, `code_writer_roles`, and `code_review_roles`.' docs/TRACEABILITY.md

contract_changed="$(write_changed_files contract-fast test/upgradeable/OracleSetterUpgradeable.t.sol test/support/TokenHelper.t.sol)"
contract_diff="$(write_multi_diff contract-fast \
  test/upgradeable/OracleSetterUpgradeable.t.sol 'function oldSplitter() external {}' 'function newSplitter() external {}' \
  test/support/TokenHelper.t.sol 'function oldTokenHelper() external {}' 'function newTokenHelper() external {}')"
mapfile -t contract_fast_run < <(run_gate_fast_capture contract-fast "$contract_changed" "$contract_diff")
contract_fast_status="${contract_fast_run[0]}"
contract_fast_record="${contract_fast_run[1]}"
contract_fast_stdout="${contract_fast_run[2]}"
contract_fast_capture="${contract_fast_run[3]}"
[ "$contract_fast_status" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  .spec_anchors_status == "pass" and
  .command_results.targeted_tests.status == "passed" and
  (.commands_run.targeted_tests.command | contains("--match-contract"))
' "$contract_fast_record" >/dev/null
grep -Fqx "test --list --match-path test/upgradeable/OracleSetterUpgradeable.t.sol" "$contract_fast_capture/forge_calls"
grep -Fqx "test --list --match-path test/support/TokenHelper.t.sol" "$contract_fast_capture/forge_calls"
grep -Fqx "lint --json" "$contract_fast_capture/forge_calls"
grep -Eq '^test --match-contract ' "$contract_fast_capture/forge_calls"
if grep -Eq '^test --match-path ' "$contract_fast_capture/forge_calls"; then
    echo "fast targeted tests should execute through --match-contract when validation succeeds" >&2
    exit 1
fi

position_planned_record="$(run_classify_with_changed_args positionplanned 0 --planned-files src/position/OutrunStakingPositionUpgradeable.sol)"
jq -e '
  .changed_files == ["src/position/OutrunStakingPositionUpgradeable.sol"] and
  .required_spec_docs == [
    "docs/spec/position/accounting.md",
    "docs/spec/position/state-machines.md",
    "docs/spec/access-control.md"
  ] and
  (.required_spec_docs | length) > 0 and
  ([.blocking_findings[] | select(.rule_id == "spec_ownership_missing")] | length) == 0
' "$position_planned_record" >/dev/null
assert_no_removed_fields "$position_planned_record"

unowned_record="$(run_classify_with_changed_args unowned 1 --planned-files src/unowned/Foo.sol)"
jq -e '
  .changed_files == ["src/unowned/Foo.sol"] and
  .required_spec_docs == [] and
  .final_verdict == "blocked" and
  (.blocking_findings[] | select(.rule_id == "spec_ownership_missing" and .severity == "error"))
' "$unowned_record" >/dev/null
assert_no_removed_fields "$unowned_record"

# Fail-closed test-mapping coverage: a planned production source that matches a
# spec_ownership rule but no test_mapping rule path (and no testing gap) blocks with
# test_mapping_missing instead of silently selecting no tests.
unmapped_mapping_record="$(run_classify_with_changed_args unmappedmapping 1 --planned-files script/ops/__unmapped_probe__.sol)"
jq -e '
  .changed_files == ["script/ops/__unmapped_probe__.sol"] and
  .final_verdict == "blocked" and
  ([.blocking_findings[] | select(.rule_id == "test_mapping_missing" and .severity == "error")] | length) == 1 and
  ([.blocking_findings[] | select(.rule_id == "spec_ownership_missing")] | length) == 0
' "$unmapped_mapping_record" >/dev/null
assert_no_removed_fields "$unmapped_mapping_record"

# A changed path that no longer exists and is not a planned target is skipped by the
# coverage check (deleted or renamed-away files are not existing sources).
deleted_mapping_changed="$(write_changed_files deletedmapping script/deploy/__deleted_probe__.sol)"
deleted_mapping_diff="$(write_diff deletedmapping script/deploy/__deleted_probe__.sol 'uint256 oldValue = 1;' 'uint256 newValue = 1;')"
deleted_mapping_record="$(run_classify deletedmapping "$deleted_mapping_changed" "$deleted_mapping_diff")"
jq -e '
  .changed_files == ["script/deploy/__deleted_probe__.sol"] and
  ([.blocking_findings[]? | select(.rule_id == "test_mapping_missing")] | length) == 0 and
  ([.blocking_findings[]? | select(.rule_id == "spec_ownership_missing")] | length) == 0
' "$deleted_mapping_record" >/dev/null
assert_no_removed_fields "$deleted_mapping_record"

# Non-production planned paths are outside the coverage check (only production Solidity
# targets are subject to it).
planned_doc_mapping_record="$(run_classify_with_changed_args planneddocmapping 0 --planned-files docs/spec/__planned_doc_probe__.md)"
jq -e '
  .surfaces == "harness_control" and
  .final_verdict == "classified" and
  ([.blocking_findings[]? | select(.rule_id == "test_mapping_missing")] | length) == 0
' "$planned_doc_mapping_record" >/dev/null
assert_no_removed_fields "$planned_doc_mapping_record"

# A declared testing gap is the coverage escape hatch: a gap-listed production source is
# classified without test_mapping_missing and emits the gap's residual-risk finding.
test_mapping_gap_repo="$tmp_dir/test-mapping-gap.repo"
make_gate_scratch_repo "$test_mapping_gap_repo" true
jq '.testing_gaps = {"declared": [{"id": "gap-probe", "status": "untested", "enforcement": "residual-risk", "paths": ["script/ops/Gap.sol"]}]}' \
    "$test_mapping_gap_repo/.harness/policy.json" >"$test_mapping_gap_repo/.harness/policy.tmp.json"
mv "$test_mapping_gap_repo/.harness/policy.tmp.json" "$test_mapping_gap_repo/.harness/policy.json"
mkdir -p "$test_mapping_gap_repo/script/ops"
printf 'contract Gap {}\n' >"$test_mapping_gap_repo/script/ops/Gap.sol"
(
    cd "$test_mapping_gap_repo"
    RUN_RECORD_PATH="$tmp_dir/test-mapping-gap.record.json" \
        bash script/harness/gate.sh --classify-only --planned-files script/ops/Gap.sol >"$tmp_dir/test-mapping-gap.stdout" 2>&1
)
jq -e '
  .changed_files == ["script/ops/Gap.sol"] and
  .final_verdict == "classified" and
  ([.blocking_findings[]? | select(.rule_id == "test_mapping_missing")] | length) == 0 and
  ([.residual_risks[]? | select(.rule_id == "gap-probe" and .severity == "medium")] | length) >= 1
' "$tmp_dir/test-mapping-gap.record.json" >/dev/null

spec_anchor_fixtures="$tmp_dir/spec-anchors"
mkdir -p "$spec_anchor_fixtures"

run_anchor_json_check() {
    local name="$1"
    shift
    local out="$tmp_dir/$name.out"
    local err="$tmp_dir/$name.err"
    local status

    set +e
    bash script/harness/check-spec-anchors.sh --json "$@" >"$out" 2>"$err"
    status=$?
    set -e
    printf '%s\n%s\n%s\n' "$status" "$out" "$err"
}

write_anchor_policy() {
    local root="$1"
    local root_docs_json="${2:-[]}"
    local allow_json="${3:-[]}"
    local baseline_rel="${4-script/harness/spec-anchors-baseline.json}"

    mkdir -p "$root/.harness"
    jq -n \
        --argjson docs "$root_docs_json" \
        --argjson allow "$allow_json" \
        --arg baseline "$baseline_rel" \
        '{
          orchestration_rules: {
            spec_anchors: {
              enabled: true,
              script: "script/harness/check-spec-anchors.sh",
              baseline: $baseline,
              hard_block_on_broken: true,
              product_truth_root_docs: $docs,
              external_allowlist: $allow
            }
          }
        }' >"$root/.harness/policy.json"
}

# Basic good fixture: no inline labels; anchors in normal paragraphs are validated.
good_root="$spec_anchor_fixtures/good"
mkdir -p "$good_root/docs/spec" "$good_root/src"
write_anchor_policy "$good_root" '[]' '[]'
cat >"$good_root/src/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
}
EOF
cat >"$good_root/docs/spec/good.md" <<'EOF'
`Foo.sol::goodThing` 已实现。
EOF
mapfile -t good_run < <(run_anchor_json_check good --root "$good_root")
[ "${good_run[0]}" -eq 0 ]
jq -e '.ok == true and .checked_docs == 1 and .checked_anchors == 1 and .violations == [] and (.anchors | length) == 1 and .anchors[0].status == "current" and .baseline_used == 0' "${good_run[1]}" >/dev/null

# Basic violation classification: missing file, missing symbol, missing test symbol.
bad_root="$spec_anchor_fixtures/bad"
mkdir -p "$bad_root/docs/spec" "$bad_root/src" "$bad_root/test"
write_anchor_policy "$bad_root" '[]' '[]'
cat >"$bad_root/src/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
}
EOF
cat >"$bad_root/test/Thing.t.sol" <<'EOF'
contract ThingTest {
    function unrelated() external {}
}
EOF
cat >"$bad_root/docs/spec/bad.md" <<'EOF'
`src/Missing.sol::gone` 缺失文件。

`Foo.sol::missingFunction` 缺失符号。

`Thing.t.sol::testMissing` 缺少测试函数声明。
EOF
mapfile -t bad_run < <(run_anchor_json_check bad --root "$bad_root")
[ "${bad_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  ([.violations[].reason] | sort) == [
    "missing_file",
    "missing_symbol",
    "missing_test_symbol"
  ] and
  ([.anchors[] | select(.status == "missing")] | length) == 3 and
  .baseline_used == 0
' "${bad_run[1]}" >/dev/null

# Scanned-path trust boundary: a symlink in the scanned tree whose target escapes the
# repository root or cannot be resolved, and a scan root that itself escapes, fail
# closed with exit 2 instead of being silently skipped or read outside the root.
spec_symlink_src='contract Foo {
    function bar() external {}
}'

spec_symlink_escape_file_root="$spec_anchor_fixtures/symlink-escape-file"
spec_symlink_escape_file_outside="$tmp_dir/spec-symlink-escape-file-outside"
mkdir -p "$spec_symlink_escape_file_root/docs/spec" "$spec_symlink_escape_file_root/src" "$spec_symlink_escape_file_outside"
write_anchor_policy "$spec_symlink_escape_file_root" '[]' '[]'
printf '%s\n' "$spec_symlink_src" >"$spec_symlink_escape_file_root/src/Foo.sol"
printf '%s\n' '缺失 `src/Foo.sol::missingSymbol`。' >"$spec_symlink_escape_file_outside/outside.md"
ln -s "$spec_symlink_escape_file_outside/outside.md" "$spec_symlink_escape_file_root/docs/spec/escape.md"
mapfile -t spec_symlink_escape_file_run < <(run_anchor_json_check spec-symlink-escape-file --root "$spec_symlink_escape_file_root")
[ "${spec_symlink_escape_file_run[0]}" -eq 2 ]
grep -Fq 'escapes repository root' "${spec_symlink_escape_file_run[2]}"
if grep -Fq '"ok":true' "${spec_symlink_escape_file_run[1]}"; then
    echo "escaping file symlink must not emit ok:true JSON" >&2
    exit 1
fi

spec_symlink_escape_dir_root="$spec_anchor_fixtures/symlink-escape-dir"
spec_symlink_escape_dir_outside="$tmp_dir/spec-symlink-escape-dir-outside"
mkdir -p "$spec_symlink_escape_dir_root/docs/spec" "$spec_symlink_escape_dir_root/src" "$spec_symlink_escape_dir_outside"
write_anchor_policy "$spec_symlink_escape_dir_root" '[]' '[]'
printf '%s\n' "$spec_symlink_src" >"$spec_symlink_escape_dir_root/src/Foo.sol"
printf '%s\n' '缺失 `src/Foo.sol::missingSymbol`。' >"$spec_symlink_escape_dir_outside/bad.md"
ln -s "$spec_symlink_escape_dir_outside" "$spec_symlink_escape_dir_root/docs/spec/escape-dir"
mapfile -t spec_symlink_escape_dir_run < <(run_anchor_json_check spec-symlink-escape-dir --root "$spec_symlink_escape_dir_root")
[ "${spec_symlink_escape_dir_run[0]}" -eq 2 ]
grep -Fq 'escapes repository root' "${spec_symlink_escape_dir_run[2]}"

spec_symlink_self_escape_root="$spec_anchor_fixtures/symlink-self-escape"
spec_symlink_self_escape_outside="$tmp_dir/spec-symlink-self-escape-outside"
mkdir -p "$spec_symlink_self_escape_root/docs/spec" "$spec_symlink_self_escape_root/src" "$spec_symlink_self_escape_outside"
write_anchor_policy "$spec_symlink_self_escape_root" '[]' '[]'
printf '%s\n' "$spec_symlink_src" >"$spec_symlink_self_escape_root/src/Foo.sol"
printf '%s\n' '缺失 `src/Foo.sol::missingSymbol`。' >"$spec_symlink_self_escape_outside/bad.md"
rm -rf "$spec_symlink_self_escape_root/docs/spec"
ln -s "$spec_symlink_self_escape_outside" "$spec_symlink_self_escape_root/docs/spec"
mapfile -t spec_symlink_self_escape_run < <(run_anchor_json_check spec-symlink-self-escape --root "$spec_symlink_self_escape_root")
[ "${spec_symlink_self_escape_run[0]}" -eq 2 ]
grep -Fq 'escapes repository root' "${spec_symlink_self_escape_run[2]}"

# In-repository directory symlink is traversed and reported under its link path.
spec_symlink_internal_dir_root="$spec_anchor_fixtures/symlink-internal-dir"
mkdir -p "$spec_symlink_internal_dir_root/docs/spec" "$spec_symlink_internal_dir_root/docs/shared" "$spec_symlink_internal_dir_root/src"
write_anchor_policy "$spec_symlink_internal_dir_root" '[]' '[]'
printf '%s\n' "$spec_symlink_src" >"$spec_symlink_internal_dir_root/src/Foo.sol"
printf '%s\n' '缺失 `src/Foo.sol::missingSymbol`。' >"$spec_symlink_internal_dir_root/docs/shared/bad.md"
ln -s "$spec_symlink_internal_dir_root/docs/shared" "$spec_symlink_internal_dir_root/docs/spec/sharedlink"
mapfile -t spec_symlink_internal_dir_run < <(run_anchor_json_check spec-symlink-internal-dir --root "$spec_symlink_internal_dir_root")
[ "${spec_symlink_internal_dir_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  .checked_docs == 1 and
  ([.anchors[] | select(.doc == "docs/spec/sharedlink/bad.md" and .anchor == "src/Foo.sol::missingSymbol" and .status == "missing")] | length) == 1 and
  ([.violations[] | select(.doc == "docs/spec/sharedlink/bad.md" and .reason == "missing_symbol")] | length) == 1
' "${spec_symlink_internal_dir_run[1]}" >/dev/null

# In-repository file symlink is collected with its original path.
spec_symlink_internal_file_root="$spec_anchor_fixtures/symlink-internal-file"
mkdir -p "$spec_symlink_internal_file_root/docs/spec" "$spec_symlink_internal_file_root/src"
write_anchor_policy "$spec_symlink_internal_file_root" '[]' '[]'
printf '%s\n' "$spec_symlink_src" >"$spec_symlink_internal_file_root/src/Foo.sol"
printf '%s\n' '当前实现见 `src/Foo.sol::bar`。' >"$spec_symlink_internal_file_root/docs/spec/good.md"
ln -s good.md "$spec_symlink_internal_file_root/docs/spec/link.md"
mapfile -t spec_symlink_internal_file_run < <(run_anchor_json_check spec-symlink-internal-file --root "$spec_symlink_internal_file_root")
[ "${spec_symlink_internal_file_run[0]}" -eq 0 ]
jq -e '
  .ok == true and
  .checked_docs == 2 and
  .checked_anchors == 2 and
  ([.anchors[] | select(.doc == "docs/spec/good.md" and .status == "current")] | length) == 1 and
  ([.anchors[] | select(.doc == "docs/spec/link.md" and .status == "current")] | length) == 1 and
  .violations == []
' "${spec_symlink_internal_file_run[1]}" >/dev/null

# Broken symlink fails closed with exit 2.
spec_symlink_broken_root="$spec_anchor_fixtures/symlink-broken"
mkdir -p "$spec_symlink_broken_root/docs/spec" "$spec_symlink_broken_root/src"
write_anchor_policy "$spec_symlink_broken_root" '[]' '[]'
printf '%s\n' "$spec_symlink_src" >"$spec_symlink_broken_root/src/Foo.sol"
ln -s "$spec_symlink_broken_root/docs/spec/does-not-exist.md" "$spec_symlink_broken_root/docs/spec/broken.md"
mapfile -t spec_symlink_broken_run < <(run_anchor_json_check spec-symlink-broken --root "$spec_symlink_broken_root")
[ "${spec_symlink_broken_run[0]}" -eq 2 ]

# Directory symlink cycle terminates without rescanning the same directory.
spec_symlink_cycle_root="$spec_anchor_fixtures/symlink-cycle"
mkdir -p "$spec_symlink_cycle_root/docs/spec" "$spec_symlink_cycle_root/src"
write_anchor_policy "$spec_symlink_cycle_root" '[]' '[]'
printf '%s\n' "$spec_symlink_src" >"$spec_symlink_cycle_root/src/Foo.sol"
printf '%s\n' '当前实现见 `src/Foo.sol::bar`。' >"$spec_symlink_cycle_root/docs/spec/good.md"
ln -s . "$spec_symlink_cycle_root/docs/spec/self"
mapfile -t spec_symlink_cycle_run < <(run_anchor_json_check spec-symlink-cycle --root "$spec_symlink_cycle_root")
[ "${spec_symlink_cycle_run[0]}" -eq 0 ]
jq -e '
  .ok == true and
  .checked_docs == 1 and
  .anchors == [{"doc": "docs/spec/good.md", "anchor": "src/Foo.sol::bar", "status": "current"}]
' "${spec_symlink_cycle_run[1]}" >/dev/null

# docs/spec symlinked to an in-repository directory keeps docs/spec paths.
spec_symlink_self_inside_root="$spec_anchor_fixtures/symlink-self-inside"
mkdir -p "$spec_symlink_self_inside_root/docs/real-spec" "$spec_symlink_self_inside_root/src"
write_anchor_policy "$spec_symlink_self_inside_root" '[]' '[]'
printf '%s\n' "$spec_symlink_src" >"$spec_symlink_self_inside_root/src/Foo.sol"
printf '%s\n' '当前实现见 `src/Foo.sol::bar`。' >"$spec_symlink_self_inside_root/docs/real-spec/good.md"
ln -s "$spec_symlink_self_inside_root/docs/real-spec" "$spec_symlink_self_inside_root/docs/spec"
mapfile -t spec_symlink_self_inside_run < <(run_anchor_json_check spec-symlink-self-inside --root "$spec_symlink_self_inside_root")
[ "${spec_symlink_self_inside_run[0]}" -eq 0 ]
jq -e '
  .ok == true and
  .checked_docs == 1 and
  .anchors == [{"doc": "docs/spec/good.md", "anchor": "src/Foo.sol::bar", "status": "current"}]
' "${spec_symlink_self_inside_run[1]}" >/dev/null

# Fenced code blocks and unmatchable examples are ignored.
fenced_root="$spec_anchor_fixtures/fenced"
mkdir -p "$fenced_root/docs/spec" "$fenced_root/src"
write_anchor_policy "$fenced_root" '[]' '[]'
cat >"$fenced_root/docs/spec/fenced.md" <<'EOF'
```
`src/Missing.sol::fenced`
```

~~~markdown
`src/MissingTilde.sol::tilde`
~~~

示例写作 `File.sol::<symbol>` 与 `*.t.sol::<test>`。
EOF
mapfile -t fenced_run < <(run_anchor_json_check fenced --root "$fenced_root")
[ "${fenced_run[0]}" -eq 0 ]
jq -e '.ok == true and .checked_anchors == 0 and .anchors == [] and .violations == [] and .baseline_used == 0' "${fenced_run[1]}" >/dev/null

# External allowlist, non-allowlisted missing file, baseline v2 lifecycle.
external_root="$spec_anchor_fixtures/external"
mkdir -p "$external_root/docs/spec" "$external_root/script/harness"
external_allow='["^ExternalOnly\\.sol$"]'
write_anchor_policy "$external_root" '[]' "$external_allow"
cat >"$external_root/docs/spec/ext.md" <<'EOF'
`ExternalOnly.sol::foo` 外部引用被允许跳过。

`UnknownExternal.sol::bar` 非白名单外部缺失文件。
EOF
mapfile -t ext_run < <(run_anchor_json_check external --root "$external_root")
[ "${ext_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  (.anchors | length) == 1 and
  .anchors[0].anchor == "UnknownExternal.sol::bar" and
  .anchors[0].status == "missing" and
  ([.anchors[].anchor] | index("ExternalOnly.sol::foo") == null) and
  ([.violations[].reason] | sort) == ["missing_file"]
' "${ext_run[1]}" >/dev/null

mapfile -t ext_reject < <(run_anchor_json_check ext-reject --update-baseline --root "$external_root")
[ "${ext_reject[0]}" -eq 1 ]
grep -Fq "would add new baseline entries" "${ext_reject[2]}"
[ ! -e "$external_root/script/harness/spec-anchors-baseline.json" ]

mapfile -t ext_update < <(run_anchor_json_check ext-update --update-baseline --accept-new --root "$external_root")
[ "${ext_update[0]}" -eq 0 ]
jq -e '.ok == true and .violations == [] and .baseline_used == 1' "${ext_update[1]}" >/dev/null
external_baseline="$external_root/script/harness/spec-anchors-baseline.json"
jq -e '
  .version == 2 and
  (.unresolved_anchors | length) == 1 and
  .unresolved_anchors[0].doc == "docs/spec/ext.md" and
  .unresolved_anchors[0].anchor == "UnknownExternal.sol::bar" and
  .unresolved_anchors[0].reason == "pre-existing legacy violation (baseline snapshot)"
' "$external_baseline" >/dev/null

mapfile -t ext_baseline_run < <(run_anchor_json_check ext-baseline --root "$external_root")
[ "${ext_baseline_run[0]}" -eq 0 ]
jq -e '
  .ok == true and
  .baseline_used == 1 and
  .violations == [] and
  ([.anchors[].status] == ["stale"])
' "${ext_baseline_run[1]}" >/dev/null

# CLI --baseline takes precedence over the policy baseline path.
jq '.orchestration_rules.spec_anchors.baseline = "ignored-baseline.json"' \
    "$external_root/.harness/policy.json" >"$external_root/.harness/policy.tmp.json"
mv "$external_root/.harness/policy.tmp.json" "$external_root/.harness/policy.json"
mapfile -t ext_policy_missing < <(run_anchor_json_check ext-policy-missing --root "$external_root")
[ "${ext_policy_missing[0]}" -eq 1 ]
mapfile -t ext_cli_baseline < <(run_anchor_json_check ext-cli-baseline --root "$external_root" --baseline "$external_baseline")
[ "${ext_cli_baseline[0]}" -eq 0 ]
jq -e '.ok == true and .violations == []' "${ext_cli_baseline[1]}" >/dev/null

# Import closure resolution (positive relative import, inheritance, remappings; negative global fallback/unresolved import).
imports_root="$spec_anchor_fixtures/imports"
mkdir -p "$imports_root/docs/spec" "$imports_root/src" "$imports_root/lib/deps"
write_anchor_policy "$imports_root" '[]' '[]'
cat >"$imports_root/remappings.txt" <<'EOF'
deps/=lib/deps/
EOF
cat >"$imports_root/lib/Deps.sol" <<'EOF'
library Deps {
    function importedFn() internal pure returns (uint256) { return 1; }
}
EOF
cat >"$imports_root/lib/Base.sol" <<'EOF'
abstract contract Base {
    function inheritedFn() external virtual returns (uint256) { return 3; }
}
EOF
cat >"$imports_root/lib/deps/Remap.sol" <<'EOF'
library Remap {
    function remappedFn() internal pure returns (uint256) { return 2; }
}
EOF
cat >"$imports_root/src/A.sol" <<'EOF'
contract A {}
EOF
cat >"$imports_root/src/B.sol" <<'EOF'
import "../lib/Deps.sol";
import "../lib/Base.sol";
contract B is Base {}
EOF
cat >"$imports_root/src/C.sol" <<'EOF'
import "deps/Remap.sol";
contract C {}
EOF
cat >"$imports_root/src/E.sol" <<'EOF'
import "./MissingDep.sol";
contract E {}
EOF
cat >"$imports_root/docs/spec/imports.md" <<'EOF'
`B.sol::importedFn` 经相对 import 闭包解析。

`B.sol::inheritedFn` 经继承 import 闭包解析。

`C.sol::remappedFn` 经 remappings import 闭包解析。

`A.sol::importedFn` 无 import，不得全仓回落。

`E.sol::anything` 无法解析 import。
EOF
mapfile -t imports_run < <(run_anchor_json_check imports --root "$imports_root")
[ "${imports_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  ([.anchors[] | select(.anchor == "B.sol::importedFn") | .status] == ["current"]) and
  ([.anchors[] | select(.anchor == "B.sol::inheritedFn") | .status] == ["current"]) and
  ([.anchors[] | select(.anchor == "C.sol::remappedFn") | .status] == ["current"]) and
  ([.anchors[] | select(.anchor == "A.sol::importedFn") | .status] == ["missing"]) and
  ([.anchors[] | select(.anchor == "E.sol::anything") | .status] == ["missing"]) and
  ([.violations[].anchor] | sort) == ["A.sol::importedFn", "E.sol::anything"] and
  ([.violations[].reason] | all(. == "missing_symbol"))
' "${imports_run[1]}" >/dev/null

# Path traversal, absolute paths, and escaping symlinks are missing_file and never read outside root.
outside_dir="$spec_anchor_fixtures/outside"
mkdir -p "$outside_dir"
outside_file="$outside_dir/Outside.sol"
cat >"$outside_file" <<'EOF'
contract Outside {
    function outsideSecret() external {}
}
EOF
paths_root="$spec_anchor_fixtures/paths"
mkdir -p "$paths_root/docs/spec" "$paths_root/src"
write_anchor_policy "$paths_root" '[]' '[]'
cat >"$paths_root/src/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
}
EOF
ln -s "$outside_file" "$paths_root/src/Escape.sol"
printf '%s\n\n%s\n\n%s\n\n%s\n' \
    '`./src/Foo.sol::goodThing` 合法本地锚点。' \
    '`src/../Outside.sol::outsideSecret` 路径穿越锚点。' \
    "\`$outside_file::outsideSecret\` 绝对路径锚点。" \
    '`src/Escape.sol::outsideSecret` 越界 symlink 锚点。' >"$paths_root/docs/spec/paths.md"
mapfile -t paths_run < <(run_anchor_json_check paths --root "$paths_root")
[ "${paths_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  ([.anchors[] | select(.status == "current")] | length) == 1 and
  ([.anchors[] | select(.status == "missing")] | length) == 3 and
  ([.violations[].reason] | all(. == "missing_file")) and
  (.violations | length) == 3 and
  ([.anchors[] | select(.anchor | contains("outsideSecret")) | .status] | all(. == "missing"))
' "${paths_run[1]}" >/dev/null

# Mixed anchor states and version 2 baseline update semantics.
mixed_root="$spec_anchor_fixtures/mixed"
mkdir -p "$mixed_root/docs/spec" "$mixed_root/src" "$mixed_root/script/harness"
write_anchor_policy "$mixed_root" '[]' '[]'
cat >"$mixed_root/src/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
}
EOF
cat >"$mixed_root/script/harness/spec-anchors-baseline.json" <<'EOF'
{
  "version": 2,
  "unresolved_anchors": [
    {"doc": "docs/spec/mixed.md", "anchor": "Foo.sol::staleThing", "reason": "legacy"}
  ]
}
EOF
cat >"$mixed_root/docs/spec/mixed.md" <<'EOF'
`Foo.sol::goodThing` 与 `Foo.sol::missingThing` 混合。

`Foo.sol::goodThing` 与 `Foo.sol::staleThing` 混合。
EOF
mapfile -t mixed_run < <(run_anchor_json_check mixed --root "$mixed_root")
[ "${mixed_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  .baseline_used == 1 and
  ([.anchors[] | select(.anchor == "Foo.sol::goodThing") | .status] == ["current"]) and
  ([.anchors[] | select(.anchor == "Foo.sol::missingThing") | .status] == ["missing"]) and
  ([.anchors[] | select(.anchor == "Foo.sol::staleThing") | .status] == ["stale"]) and
  ([.violations[].reason] | sort) == ["missing_symbol"] and
  ([.violations[].anchor] == ["Foo.sol::missingThing"])
' "${mixed_run[1]}" >/dev/null

mapfile -t mixed_update < <(run_anchor_json_check mixed-update --update-baseline --accept-new --root "$mixed_root")
[ "${mixed_update[0]}" -eq 0 ]
jq -e '.ok == true and .violations == [] and .baseline_used == 2' "${mixed_update[1]}" >/dev/null
jq -e '
  .version == 2 and
  ([.unresolved_anchors[].anchor] | sort) == ["Foo.sol::missingThing", "Foo.sol::staleThing"] and
  ([.unresolved_anchors[] | select(.anchor == "Foo.sol::staleThing") | .reason] == ["legacy"])
' "$mixed_root/script/harness/spec-anchors-baseline.json" >/dev/null
mapfile -t mixed_baseline_run < <(run_anchor_json_check mixed-baseline --root "$mixed_root")
[ "${mixed_baseline_run[0]}" -eq 0 ]
jq -e '
  .ok == true and
  .baseline_used == 2 and
  .violations == [] and
  ([.anchors[] | select(.status == "stale")] | length) == 2
' "${mixed_baseline_run[1]}" >/dev/null

# Skip markers: paragraphs containing [目标规范]/[未知]/[已知缺口] skip anchors entirely.
tags_root="$spec_anchor_fixtures/tags"
mkdir -p "$tags_root/docs/spec" "$tags_root/src"
write_anchor_policy "$tags_root" '[]' '[]'
cat >"$tags_root/src/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
}
EOF
cat >"$tags_root/docs/spec/tags.md" <<'EOF'
[目标规范] `src/MissingTarget.sol::targetFn` 目标规则。

[未知] `src/MissingUnknown.sol::unknownFn` 未知事实。

[已知缺口] `src/MissingGap.sol::gapFn` 已知缺口。

`Foo.sol::goodThing` 正常锚点。
EOF
mapfile -t tags_run < <(run_anchor_json_check tags --root "$tags_root")
[ "${tags_run[0]}" -eq 0 ]
jq -e '
  .ok == true and
  .checked_anchors == 1 and
  .violations == [] and
  (.anchors | length) == 1 and
  .anchors[0].anchor == "Foo.sol::goodThing" and
  .anchors[0].status == "current"
' "${tags_run[1]}" >/dev/null

# Policy-driven product_truth_root_docs scanning and missing root doc error.
rootdocs_root="$spec_anchor_fixtures/rootdocs"
mkdir -p "$rootdocs_root/docs/spec" "$rootdocs_root/src"
cat >"$rootdocs_root/src/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
}
EOF
cat >"$rootdocs_root/docs/spec/good.md" <<'EOF'
`Foo.sol::goodThing` 规格文档锚点。
EOF
cat >"$rootdocs_root/docs/ARCHITECTURE.md" <<'EOF'
`Foo.sol::goodThing` 架构文档锚点。
EOF
cat >"$rootdocs_root/docs/GLOSSARY.md" <<'EOF'
`Foo.sol::goodThing` 术语文档锚点。
EOF
cat >"$rootdocs_root/docs/implementation-map.md" <<'EOF'
`Foo.sol::goodThing` 实现地图锚点。
EOF
cat >"$rootdocs_root/docs/deployment.md" <<'EOF'
`Foo.sol::missingRoot` 部署文档缺失锚点。
EOF
rootdocs_json='["docs/ARCHITECTURE.md","docs/GLOSSARY.md","docs/implementation-map.md","docs/deployment.md"]'
write_anchor_policy "$rootdocs_root" "$rootdocs_json" '[]'
mapfile -t rootdocs_run < <(run_anchor_json_check rootdocs --root "$rootdocs_root")
[ "${rootdocs_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  .checked_docs == 5 and
  .checked_anchors == 5 and
  (.violations | length) == 1 and
  .violations[0].anchor == "Foo.sol::missingRoot" and
  .violations[0].reason == "missing_symbol" and
  ([.anchors[] | select(.status == "current")] | length) == 4 and
  ([.anchors[] | select(.status == "missing")] | length) == 1
' "${rootdocs_run[1]}" >/dev/null

missing_rootdoc_root="$spec_anchor_fixtures/missing-rootdoc"
mkdir -p "$missing_rootdoc_root/docs/spec"
write_anchor_policy "$missing_rootdoc_root" '["docs/ARCHITECTURE.md"]' '[]'
mapfile -t missing_rootdoc_run < <(run_anchor_json_check missing-rootdoc --root "$missing_rootdoc_root")
[ "${missing_rootdoc_run[0]}" -eq 2 ]
grep -Fq "product truth root doc listed in policy is missing" "${missing_rootdoc_run[2]}"

missing_spec_root="$spec_anchor_fixtures/missing-spec"
mkdir -p "$missing_spec_root"
write_anchor_policy "$missing_spec_root" '[]' '[]'
mapfile -t missing_spec_run < <(run_anchor_json_check missing-spec --root "$missing_spec_root")
[ "${missing_spec_run[0]}" -eq 2 ]

# Baseline lifecycle: v2 schema, default refuses additions, --accept-new writes,
# summary matches post-write check, stale hints tolerated, deletions allowed, bad baselines exit 2.
baseline_root="$spec_anchor_fixtures/baseline"
mkdir -p "$baseline_root/docs/spec" "$baseline_root/src" "$baseline_root/script/harness"
write_anchor_policy "$baseline_root" '[]' '[]'
cat >"$baseline_root/src/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
}
EOF
cat >"$baseline_root/docs/spec/legacy.md" <<'EOF'
`src/Gone.sol::oldFn` 历史缺失文件。

`Foo.sol::missingFunction` 历史缺失符号。
EOF
mapfile -t legacy_run < <(run_anchor_json_check legacy --root "$baseline_root")
[ "${legacy_run[0]}" -eq 1 ]
jq -e '.ok == false and (.violations | length) == 2' "${legacy_run[1]}" >/dev/null
baseline_file="$baseline_root/script/harness/spec-anchors-baseline.json"
[ ! -e "$baseline_file" ]

mapfile -t legacy_reject < <(run_anchor_json_check legacy-reject --update-baseline --root "$baseline_root")
[ "${legacy_reject[0]}" -eq 1 ]
grep -Fq "would add new baseline entries" "${legacy_reject[2]}"
[ ! -e "$baseline_file" ]

mapfile -t legacy_update < <(run_anchor_json_check legacy-update --update-baseline --accept-new --root "$baseline_root")
[ "${legacy_update[0]}" -eq 0 ]
jq -e '
  .version == 2 and
  (.unresolved_anchors | length) == 2 and
  ([.unresolved_anchors[].anchor] == ([.unresolved_anchors[].anchor] | sort)) and
  ([.unresolved_anchors[].reason] | all(. == "pre-existing legacy violation (baseline snapshot)"))
' "$baseline_file" >/dev/null

mapfile -t baseline_check < <(run_anchor_json_check baseline-check --root "$baseline_root")
[ "${baseline_check[0]}" -eq 0 ]
jq -e '.ok == true and .baseline_used == 2 and .violations == []' "${baseline_check[1]}" >/dev/null
[ "$(jq -S . "${legacy_update[1]}")" = "$(jq -S . "${baseline_check[1]}")" ]

jq '.unresolved_anchors += [{"doc":"docs/spec/legacy.md","anchor":"src/AlsoGone.sol::staleFn","reason":"stale entry"}]' \
    "$baseline_file" >"$baseline_root/script/harness/spec-anchors-baseline.tmp.json"
mv "$baseline_root/script/harness/spec-anchors-baseline.tmp.json" "$baseline_file"
mapfile -t stale_run < <(run_anchor_json_check stale-hint --root "$baseline_root")
[ "${stale_run[0]}" -eq 0 ]
jq -e '.ok == true and .baseline_used == 2 and .violations == []' "${stale_run[1]}" >/dev/null
grep -Fq "stale baseline entry (tolerated, not a failure)" "${stale_run[2]}"

mapfile -t delete_update < <(run_anchor_json_check delete-update --update-baseline --root "$baseline_root")
[ "${delete_update[0]}" -eq 0 ]
jq -e '.version == 2 and (.unresolved_anchors | length) == 2' "$baseline_file" >/dev/null

# Existing baseline: additions are refused without --accept-new and allowed with it.
cat >"$baseline_root/docs/spec/extra.md" <<'EOF'
`src/ExtraGone.sol::extraFn` 新增缺失锚点。
EOF
mapfile -t add_reject < <(run_anchor_json_check add-reject --update-baseline --root "$baseline_root")
[ "${add_reject[0]}" -eq 1 ]
grep -Fq "would add new baseline entries" "${add_reject[2]}"
jq -e '.version == 2 and (.unresolved_anchors | length) == 2' "$baseline_file" >/dev/null
mapfile -t add_update < <(run_anchor_json_check add-update --update-baseline --accept-new --root "$baseline_root")
[ "${add_update[0]}" -eq 0 ]
jq -e '
  .version == 2 and
  (.unresolved_anchors | length) == 3 and
  ([.unresolved_anchors[].anchor] | index("src/ExtraGone.sol::extraFn") != null)
' "$baseline_file" >/dev/null

printf 'null\n' >"$tmp_dir/null-baseline.json"
mapfile -t null_baseline_run < <(run_anchor_json_check null-baseline --root "$baseline_root" --baseline "$tmp_dir/null-baseline.json")
[ "${null_baseline_run[0]}" -eq 2 ]
printf '{\n' >"$tmp_dir/corrupt-baseline.json"
mapfile -t corrupt_baseline_run < <(run_anchor_json_check corrupt-baseline --root "$baseline_root" --baseline "$tmp_dir/corrupt-baseline.json")
[ "${corrupt_baseline_run[0]}" -eq 2 ]
printf '{"version":1,"unresolved_anchors":[]}\n' >"$tmp_dir/version1-baseline.json"
mapfile -t version1_baseline_run < <(run_anchor_json_check version1-baseline --root "$baseline_root" --baseline "$tmp_dir/version1-baseline.json")
[ "${version1_baseline_run[0]}" -eq 2 ]
printf '{"version":2,"unresolved_anchors":{}}\n' >"$tmp_dir/badschema-baseline.json"
mapfile -t badschema_baseline_run < <(run_anchor_json_check badschema-baseline --root "$baseline_root" --baseline "$tmp_dir/badschema-baseline.json")
[ "${badschema_baseline_run[0]}" -eq 2 ]

set +e
bash script/harness/check-spec-anchors.sh --baseline >/dev/null 2>&1
missing_arg_status=$?
bash script/harness/check-spec-anchors.sh --accept-new >/dev/null 2>&1
accept_new_only_status=$?
set -e
[ "$missing_arg_status" -eq 2 ]
[ "$accept_new_only_status" -eq 2 ]

run_gate_anchor_scratch() {
    local name="$1"
    local hard_block="$2"
    local baseline_content="${3-}"
    local repo="$tmp_dir/$name.repo"
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local status

    make_gate_scratch_repo "$repo" "$hard_block" "$baseline_content"
    cat >"$repo/docs/spec/broken.md" <<'EOF'
`Foo.sol::missing` is broken.
EOF
    set +e
    (
        cd "$repo"
        RUN_RECORD_PATH="$record" \
            bash script/harness/gate.sh --profile fast --changed-files docs/spec/broken.md >"$stdout" 2>&1
    )
    status=$?
    set -e

    printf '%s\n%s\n%s\n' "$status" "$record" "$stdout"
}

mapfile -t anchor_hard_run < <(run_gate_anchor_scratch anchorhard true)
[ "${anchor_hard_run[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .spec_anchors_status == "fail" and
  .adr_status == "pass" and
  .code_containment_status == "pass" and
  .adr_required == false and
  .adr_changed == false and
  (.blocking_findings[] | select(.rule_id == "spec_anchor_broken" and .severity == "error" and (.summary | contains("exited 1"))))
' "${anchor_hard_run[1]}" >/dev/null
grep -Fq "spec anchor check failed" "${anchor_hard_run[2]}"
grep -Fq "Foo.sol::missing" "${anchor_hard_run[2]}"
grep -Fq "missing_symbol" "${anchor_hard_run[2]}"

mapfile -t anchor_soft_run < <(run_gate_anchor_scratch anchorsoft false)
[ "${anchor_soft_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  .spec_anchors_status == "fail" and
  .adr_status == "pass" and
  .code_containment_status == "pass" and
  (.blocking_findings[] | select(.rule_id == "spec_anchor_broken" and .severity == "warning")) and
  ([.blocking_findings[] | select(.rule_id == "spec_anchor_broken" and .severity == "error")] | length) == 0
' "${anchor_soft_run[1]}" >/dev/null

mapfile -t anchor_exit2_run < <(run_gate_anchor_scratch anchorexit2 true 'null')
[ "${anchor_exit2_run[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .spec_anchors_status == "fail" and
  (.blocking_findings[] | select(.rule_id == "spec_anchor_broken" and .severity == "error" and (.summary | contains("exited 2"))))
' "${anchor_exit2_run[1]}" >/dev/null
grep -Fq "invalid baseline file" "${anchor_exit2_run[2]}"

run_gate_noop_scratch() {
    local name="$1"
    local hard_block="$2"
    local broken="$3"
    local include_adr="${4:-yes}"
    local repo="$tmp_dir/$name.repo"
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local status

    make_gate_scratch_repo "$repo" "$hard_block"
    if [ "$include_adr" = "no" ]; then
        rm -rf "$repo/docs/adr"
        jq '.orchestration_rules.adr.local_only = true' \
            "$repo/.harness/policy.json" >"$repo/.harness/policy.tmp.json"
        mv "$repo/.harness/policy.tmp.json" "$repo/.harness/policy.json"
    fi
    if [ "$broken" = "yes" ]; then
        cat >"$repo/docs/spec/broken.md" <<'EOF'
`Foo.sol::missing` is broken.
EOF
    fi
    (
        cd "$repo"
        git init -q
        git config user.email test@example.invalid
        git config user.name "Harness Test"
        git add .
        git commit -q -m baseline
    )
    set +e
    (
        cd "$repo"
        RUN_RECORD_PATH="$record" \
            bash script/harness/gate.sh --profile fast >"$stdout" 2>&1
    )
    status=$?
    set -e

    printf '%s\n%s\n%s\n' "$status" "$record" "$stdout"
}

mapfile -t noop_pass_run < <(run_gate_noop_scratch nooppass true no)
[ "${noop_pass_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "no-op" and
  .spec_anchors_status == "pass" and
  .adr_status == "pass" and
  .code_containment_status == "pass" and
  .adr_required == false and
  .adr_changed == false and
  .doc_round_required == false and
  .changed_files == []
' "${noop_pass_run[1]}" >/dev/null

mapfile -t noop_fail_run < <(run_gate_noop_scratch noopfail true yes)
[ "${noop_fail_run[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .spec_anchors_status == "fail" and
  .adr_status == "pass" and
  .code_containment_status == "pass" and
  .doc_round_required == false and
  (.blocking_findings[] | select(.rule_id == "spec_anchor_broken" and .severity == "error"))
' "${noop_fail_run[1]}" >/dev/null
grep -Fq "Foo.sol::missing" "${noop_fail_run[2]}"

mapfile -t noop_soft_run < <(run_gate_noop_scratch noopsoft false yes)
[ "${noop_soft_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "no-op" and
  .spec_anchors_status == "fail" and
  .adr_status == "pass" and
  .code_containment_status == "pass" and
  .doc_round_required == false and
  (.blocking_findings[] | select(.rule_id == "spec_anchor_broken" and .severity == "warning")) and
  ([.blocking_findings[] | select(.rule_id == "spec_anchor_broken" and .severity == "error")] | length) == 0
' "${noop_soft_run[1]}" >/dev/null

mapfile -t noop_adr_skipped_run < <(run_gate_noop_scratch noop-adr-skipped true no no)
[ "${noop_adr_skipped_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "no-op" and
  .spec_anchors_status == "pass" and
  .adr_status == "skipped" and
  .code_containment_status == "pass" and
  .adr_required == false and
  .adr_changed == false and
  ([.blocking_findings[] | select(.rule_id == "adr_required_missing" or .rule_id == "adr_broken")] | length) == 0
' "${noop_adr_skipped_run[1]}" >/dev/null

run_gate_growth_scratch() {
    local name="$1"
    local old_baseline_mode="$2"
    local new_baseline="$3"
    local approved="${4-}"
    local repo="$tmp_dir/$name.repo"
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local status

    if [ "$old_baseline_mode" = "empty" ]; then
        make_gate_scratch_repo "$repo" true '{"version":2,"unresolved_anchors":[]}'
    elif [ "$old_baseline_mode" = "invalid-v1" ]; then
        make_gate_scratch_repo "$repo" true '{"version":1,"unresolved_anchors":[]}'
    else
        make_gate_scratch_repo "$repo" true
    fi
    (
        cd "$repo"
        git init -q
        git config user.email test@example.invalid
        git config user.name "Harness Test"
        git add .
        git commit -q -m baseline
        printf '%s\n' "$new_baseline" >script/harness/spec-anchors-baseline.json
    )
    set +e
    if [ -n "$approved" ]; then
        (
            cd "$repo"
            SPEC_BASELINE_GROWTH_APPROVED="$approved" RUN_RECORD_PATH="$record" \
                bash script/harness/gate.sh --profile fast --changed-files script/harness/spec-anchors-baseline.json >"$stdout" 2>&1
        )
    else
        (
            cd "$repo"
            RUN_RECORD_PATH="$record" \
                bash script/harness/gate.sh --profile fast --changed-files script/harness/spec-anchors-baseline.json >"$stdout" 2>&1
        )
    fi
    status=$?
    set -e

    printf '%s\n%s\n%s\n' "$status" "$record" "$stdout"
}

growth_baseline='{"version":2,"unresolved_anchors":[{"doc":"docs/spec/good.md","anchor":"Foo.sol::gone","reason":"legacy"}]}'
mapfile -t growth_run < <(run_gate_growth_scratch growth empty "$growth_baseline")
[ "${growth_run[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  (.blocking_findings[] | select(.rule_id == "spec_baseline_growth" and .severity == "error" and (.summary | contains("Foo.sol::gone"))))
' "${growth_run[1]}" >/dev/null

mapfile -t growth_approved_run < <(run_gate_growth_scratch growthapproved empty "$growth_baseline" 1)
[ "${growth_approved_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  ([.blocking_findings[] | select(.rule_id == "spec_baseline_growth")] | length) == 0
' "${growth_approved_run[1]}" >/dev/null

mapfile -t growth_new_run < <(run_gate_growth_scratch growthnew absent "$growth_baseline")
[ "${growth_new_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  ([.blocking_findings[] | select(.rule_id == "spec_baseline_growth")] | length) == 0 and
  (.residual_risks[] | select(.rule_id == "spec_baseline_growth" and .severity == "info"))
' "${growth_new_run[1]}" >/dev/null

# Growth guard rejects version/schema-invalid baselines in the current tree and in HEAD.
mapfile -t growth_bad_new < <(run_gate_growth_scratch growthbadnew empty '{"version":1,"unresolved_anchors":[]}')
[ "${growth_bad_new[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .spec_anchors_status == "fail" and
  (.blocking_findings[] | select(.rule_id == "spec_baseline_growth" and .severity == "error" and (.summary | contains("violates version 2 schema"))))
' "${growth_bad_new[1]}" >/dev/null

mapfile -t growth_bad_old < <(run_gate_growth_scratch growthbadold invalid-v1 '{"version":2,"unresolved_anchors":[]}')
[ "${growth_bad_old[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .spec_anchors_status == "pass" and
  (.blocking_findings[] | select(.rule_id == "spec_baseline_growth" and .severity == "error" and (.summary | contains("in HEAD violates version 2 schema"))))
' "${growth_bad_old[1]}" >/dev/null

run_gate_policy_validation_scratch() {
    local name="$1"
    local jq_filter="$2"
    local add_uncovered="${3-no}"
    local repo="$tmp_dir/$name.repo"
    local stdout="$tmp_dir/$name.stdout"
    local status

    make_gate_scratch_repo "$repo" true
    if [ -n "$jq_filter" ]; then
        jq "$jq_filter" "$repo/.harness/policy.json" >"$repo/.harness/policy.tmp.json"
        mv "$repo/.harness/policy.tmp.json" "$repo/.harness/policy.json"
    fi
    if [ "$add_uncovered" = "yes" ]; then
        mkdir -p "$repo/src/uncovered"
        printf 'contract U {}\n' >"$repo/src/uncovered/U.sol"
    fi
    set +e
    (
        cd "$repo"
        bash script/harness/gate.sh --classify-only --changed-files docs/foo.md >"$stdout" 2>&1
    )
    status=$?
    set -e

    printf '%s\n%s\n' "$status" "$stdout"
}

mapfile -t ownership_bad_regex < <(run_gate_policy_validation_scratch ownershipbadregex '.orchestration_rules.spec_ownership[0].match = "["')
[ "${ownership_bad_regex[0]}" -eq 1 ]
grep -Fq "invalid spec_ownership match regex" "${ownership_bad_regex[1]}"

mapfile -t ownership_missing_spec < <(run_gate_policy_validation_scratch ownershipmissingspec '.orchestration_rules.spec_ownership[0].specs = ["docs/spec/does-not-exist.md"]')
[ "${ownership_missing_spec[0]}" -eq 1 ]
grep -Fq "file does not exist" "${ownership_missing_spec[1]}"
grep -Fq "spec_ownership validation failed" "${ownership_missing_spec[1]}"

mapfile -t ownership_non_md_spec < <(run_gate_policy_validation_scratch ownershipnonmd '.orchestration_rules.spec_ownership[0].specs = ["docs/spec/not-markdown.txt"]')
[ "${ownership_non_md_spec[0]}" -eq 1 ]
grep -Fq "must end with .md" "${ownership_non_md_spec[1]}"

mapfile -t ownership_uncovered < <(run_gate_policy_validation_scratch ownershipuncovered '' yes)
[ "${ownership_uncovered[0]}" -eq 1 ]
grep -Fq "source file not covered by any spec_ownership rule: src/uncovered/U.sol" "${ownership_uncovered[1]}"

# Orchestration checker policy validation (adr / code_containment config types and regexes).
mapfile -t adr_bad_regex < <(run_gate_policy_validation_scratch adrbadregex '.orchestration_rules.adr.required_paths = ["["]')
[ "${adr_bad_regex[0]}" -eq 1 ]
grep -Fq "invalid orchestration_rules.adr.required_paths[0] regex" "${adr_bad_regex[1]}"
grep -Fq "orchestration checker config validation failed" "${adr_bad_regex[1]}"

mapfile -t adr_empty_paths < <(run_gate_policy_validation_scratch adremptypaths '.orchestration_rules.adr.required_paths = []')
[ "${adr_empty_paths[0]}" -eq 0 ]

mapfile -t containment_bad_regex < <(run_gate_policy_validation_scratch containmentbadregex '.orchestration_rules.code_containment.forbidden_patterns = ["["]')
[ "${containment_bad_regex[0]}" -eq 1 ]
grep -Fq "invalid orchestration_rules.code_containment.forbidden_patterns[0] regex" "${containment_bad_regex[1]}"
grep -Fq "orchestration checker config validation failed" "${containment_bad_regex[1]}"

mapfile -t containment_bad_type < <(run_gate_policy_validation_scratch containmentbadtype '.orchestration_rules.code_containment.path_patterns = "src/**"')
[ "${containment_bad_type[0]}" -eq 1 ]
grep -Fq "path_patterns" "${containment_bad_type[1]}"

# required_spec_docs: first-match exact arrays, dedup, and multi-file union.
ownership_specific_record="$(run_classify_with_changed_args ownershipspecific 0 --planned-files src/libraries/GenesisGateLib.sol)"
jq -e '
  .required_spec_docs == [
    "docs/spec/common-foundations.md",
    "docs/spec/router/router-and-user-flows.md",
    "docs/spec/position/accounting.md",
    "docs/spec/position/state-machines.md"
  ]
' "$ownership_specific_record" >/dev/null

ownership_generic_record="$(run_classify_with_changed_args ownershipgeneric 0 --planned-files src/libraries/ArrayLib.sol)"
jq -e '.required_spec_docs == ["docs/spec/common-foundations.md"]' "$ownership_generic_record" >/dev/null

ownership_oracle_record="$(run_classify_with_changed_args ownershiporacle 0 --planned-files src/libraries/oracle/OutrunExchangeOracleAdapter.sol)"
jq -e '
  .required_spec_docs == [
    "docs/spec/common-foundations.md",
    "docs/spec/yield/oracles-and-integrations.md",
    "docs/spec/yield/yield-adapters.md"
  ]
' "$ownership_oracle_record" >/dev/null

ownership_dedup_record="$(run_classify_with_changed_args ownershipdedup 0 --planned-files src/assets/base/OutrunERC20Upgradeable.sol src/assets/base/OutrunUniversalAssetsUpgradeable.sol)"
jq -e '
  .required_spec_docs == [
    "docs/spec/protocol.md",
    "docs/spec/common-foundations.md",
    "docs/spec/access-control.md"
  ]
' "$ownership_dedup_record" >/dev/null

ownership_union_record="$(run_classify_with_changed_args ownershipunion 0 --planned-files src/assets/base/OutrunERC20Upgradeable.sol src/psm/OutrunPSMUpgradeable.sol)"
jq -e '
  .required_spec_docs == [
    "docs/spec/protocol.md",
    "docs/spec/common-foundations.md",
    "docs/spec/access-control.md",
    "docs/spec/psm/peg-stability-module.md"
  ]
' "$ownership_union_record" >/dev/null

# ADR checker fixtures.
run_adr_json_check() {
    local name="$1"
    shift
    local out="$tmp_dir/$name.out"
    local err="$tmp_dir/$name.err"
    local status

    set +e
    bash script/harness/check-adr.sh --json "$@" >"$out" 2>"$err"
    status=$?
    set -e
    printf '%s\n%s\n%s\n' "$status" "$out" "$err"
}

write_adr_policy() {
    local root="$1"
    local dir="${2:-docs/adr}"
    local index="${3:-docs/adr/README.md}"
    local template="${4:-docs/adr/template.md}"
    local local_only="${5:-false}"

    mkdir -p "$root/.harness"
    jq -n --arg dir "$dir" --arg index "$index" --arg template "$template" --argjson local_only "$local_only" \
        '{
          orchestration_rules: {
            adr: {
              enabled: true,
              local_only: $local_only,
              script: "script/harness/check-adr.sh",
              dir: $dir,
              index: $index,
              template: $template,
              hard_block_on_broken: true,
              required_paths: ["^\\.harness/policy\\.json$"]
            }
          }
        }' >"$root/.harness/policy.json"
}

write_adr_template() {
    local root="$1"
    mkdir -p "$root/docs/adr"
    cat >"$root/docs/adr/template.md" <<'EOF'
---
id: ADR-0000
title: TBD
status: proposed
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0000: TBD

## Context

TBD

## Decision

TBD

## Consequences

TBD
EOF
}

# local_only=true with no ADR directory skips cleanly.
adr_local_only_skip_root="$tmp_dir/adr-local-only-skip"
write_adr_policy "$adr_local_only_skip_root" docs/adr docs/adr/README.md docs/adr/template.md true
mapfile -t adr_local_only_skip_run < <(run_adr_json_check adr-local-only-skip --root "$adr_local_only_skip_root")
[ "${adr_local_only_skip_run[0]}" -eq 0 ]
jq -e '
  .ok == true and
  .checked_adrs == 0 and
  .adr_ids == [] and
  .violations == [] and
  .skipped == true
' "${adr_local_only_skip_run[1]}" >/dev/null

# local_only=false with no ADR directory is a configuration error.
adr_local_only_required_root="$tmp_dir/adr-local-only-required"
write_adr_policy "$adr_local_only_required_root" docs/adr docs/adr/README.md docs/adr/template.md false
mapfile -t adr_local_only_required_run < <(run_adr_json_check adr-local-only-required --root "$adr_local_only_required_root")
[ "${adr_local_only_required_run[0]}" -eq 2 ]
grep -Fq "ADR directory does not exist" "${adr_local_only_required_run[2]}"

# ADR files must not reference code anchors or source/script paths.
adr_code_reference_root="$tmp_dir/adr-code-reference"
write_adr_policy "$adr_code_reference_root" docs/adr docs/adr/README.md docs/adr/template.md true
write_adr_template "$adr_code_reference_root"
cat >"$adr_code_reference_root/docs/adr/0001-code-reference.md" <<'EOF'
---
id: ADR-0001
title: Code Reference
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Code Reference

## Context

See `src/Foo.sol::bar`, `script/harness/gate.sh`, `Foo.sol`, `forge-batch.py`, `checker-common.js`, `deploy.sh`, and `example.ts`.

Documentation references such as docs/VERIFICATION.md remain allowed.

## Decision

Decision.

## Consequences

Consequences.
EOF
cat >"$adr_code_reference_root/docs/adr/README.md" <<'EOF'
| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0001 | Code Reference | accepted | 2026-01-01 | [0001-code-reference.md](0001-code-reference.md) |
EOF
mapfile -t adr_code_reference_run < <(run_adr_json_check adr-code-reference --root "$adr_code_reference_root")
[ "${adr_code_reference_run[0]}" -eq 0 ]
jq -e '.ok == true and .violations == []' "${adr_code_reference_run[1]}" >/dev/null

adr_good_root="$tmp_dir/adr-good"
write_adr_policy "$adr_good_root"
write_adr_template "$adr_good_root"
cat >"$adr_good_root/docs/adr/0001-first-decision.md" <<'EOF'
---
id: ADR-0001
title: First Decision
status: superseded
date: 2026-01-01
supersedes: []
superseded_by: ["ADR-0002"]
---

# ADR-0001: First Decision

## Context

First context.

## Decision

First decision.

## Consequences

First consequences.
EOF
cat >"$adr_good_root/docs/adr/0002-second-decision.md" <<'EOF'
---
id: ADR-0002
title: Second Decision
status: accepted
date: 2026-01-02
supersedes: ["ADR-0001"]
superseded_by: []
---

# ADR-0002: Second Decision

## Context

Second context.

## Decision

Second decision.

## Consequences

Second consequences.
EOF
cat >"$adr_good_root/docs/adr/README.md" <<'EOF'
# Architecture Decision Records

| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0001 | First Decision | superseded | 2026-01-01 | [0001-first-decision.md](0001-first-decision.md) |
| ADR-0002 | Second Decision | accepted | 2026-01-02 | [0002-second-decision.md](0002-second-decision.md) |
EOF
mapfile -t adr_good_run < <(run_adr_json_check adr-good --root "$adr_good_root")
[ "${adr_good_run[0]}" -eq 0 ]
jq -e '
  .ok == true and
  .checked_adrs == 2 and
  .adr_ids == ["ADR-0001", "ADR-0002"] and
  .violations == []
' "${adr_good_run[1]}" >/dev/null

# Missing required section.
adr_missing_section="$tmp_dir/adr-missing-section"
write_adr_policy "$adr_missing_section"
write_adr_template "$adr_missing_section"
cat >"$adr_missing_section/docs/adr/0001-missing-section.md" <<'EOF'
---
id: ADR-0001
title: Missing Section
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Missing Section

## Context

Context.

## Decision

Decision.
EOF
cat >"$adr_missing_section/docs/adr/README.md" <<'EOF'
| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0001 | Missing Section | accepted | 2026-01-01 | [0001-missing-section.md](0001-missing-section.md) |
EOF
mapfile -t adr_missing_section_run < <(run_adr_json_check adr-missing-section --root "$adr_missing_section")
[ "${adr_missing_section_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  ([.violations[] | select(.rule == "sections" and (.message | contains("Consequences")))] | length) >= 1
' "${adr_missing_section_run[1]}" >/dev/null

# Bad status and date.
adr_bad_meta="$tmp_dir/adr-bad-meta"
write_adr_policy "$adr_bad_meta"
write_adr_template "$adr_bad_meta"
cat >"$adr_bad_meta/docs/adr/0001-bad-meta.md" <<'EOF'
---
id: ADR-0001
title: Bad Meta
status: draft
date: 2026-13-40
supersedes: []
superseded_by: []
---

# ADR-0001: Bad Meta

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
cat >"$adr_bad_meta/docs/adr/README.md" <<'EOF'
| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0001 | Bad Meta | draft | 2026-13-40 | [0001-bad-meta.md](0001-bad-meta.md) |
EOF
mapfile -t adr_bad_meta_run < <(run_adr_json_check adr-bad-meta --root "$adr_bad_meta")
[ "${adr_bad_meta_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  ([.violations[] | select(.rule == "status" and (.message | contains("invalid status")))] | length) == 1
' "${adr_bad_meta_run[1]}" >/dev/null

# Non-contiguous numbering.
adr_noncontiguous="$tmp_dir/adr-noncontiguous"
write_adr_policy "$adr_noncontiguous"
write_adr_template "$adr_noncontiguous"
cat >"$adr_noncontiguous/docs/adr/0002-skip-one.md" <<'EOF'
---
id: ADR-0002
title: Skip One
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0002: Skip One

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
cat >"$adr_noncontiguous/docs/adr/README.md" <<'EOF'
| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0002 | Skip One | accepted | 2026-01-01 | [0002-skip-one.md](0002-skip-one.md) |
EOF
mapfile -t adr_noncontiguous_run < <(run_adr_json_check adr-noncontiguous --root "$adr_noncontiguous")
[ "${adr_noncontiguous_run[0]}" -eq 0 ]
jq -e '.ok == true and .violations == []' "${adr_noncontiguous_run[1]}" >/dev/null

# Duplicate numbering.
adr_duplicate="$tmp_dir/adr-duplicate"
write_adr_policy "$adr_duplicate"
write_adr_template "$adr_duplicate"
for slug in one two; do
    title="Decision $slug"
    cat >"$adr_duplicate/docs/adr/0001-$slug.md" <<EOF
---
id: ADR-0001
title: $title
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: $title

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
done
cat >"$adr_duplicate/docs/adr/README.md" <<'EOF'
| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0001 | Decision one | accepted | 2026-01-01 | [0001-one.md](0001-one.md) |
EOF
mapfile -t adr_duplicate_run < <(run_adr_json_check adr-duplicate --root "$adr_duplicate")
[ "${adr_duplicate_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  ([.violations[] | select(.rule == "id_sequence" and (.message | contains("duplicate ADR number ADR-0001")))] | length) == 1
' "${adr_duplicate_run[1]}" >/dev/null

# Asymmetric supersession links.
adr_asymmetric="$tmp_dir/adr-asymmetric"
write_adr_policy "$adr_asymmetric"
write_adr_template "$adr_asymmetric"
cat >"$adr_asymmetric/docs/adr/0001-old-decision.md" <<'EOF'
---
id: ADR-0001
title: Old Decision
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Old Decision

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
cat >"$adr_asymmetric/docs/adr/0002-new-decision.md" <<'EOF'
---
id: ADR-0002
title: New Decision
status: accepted
date: 2026-01-02
supersedes: ["ADR-0001"]
superseded_by: []
---

# ADR-0002: New Decision

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
cat >"$adr_asymmetric/docs/adr/README.md" <<'EOF'
| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0001 | Old Decision | accepted | 2026-01-01 | [0001-old-decision.md](0001-old-decision.md) |
| ADR-0002 | New Decision | accepted | 2026-01-02 | [0002-new-decision.md](0002-new-decision.md) |
EOF
mapfile -t adr_asymmetric_run < <(run_adr_json_check adr-asymmetric --root "$adr_asymmetric")
[ "${adr_asymmetric_run[0]}" -eq 0 ]
jq -e '.ok == true and .violations == []' "${adr_asymmetric_run[1]}" >/dev/null

# Index mismatch and missing index.
adr_index_mismatch="$tmp_dir/adr-index-mismatch"
write_adr_policy "$adr_index_mismatch"
write_adr_template "$adr_index_mismatch"
cat >"$adr_index_mismatch/docs/adr/0001-actual-decision.md" <<'EOF'
---
id: ADR-0001
title: Actual Title
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Actual Title

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
cat >"$adr_index_mismatch/docs/adr/README.md" <<'EOF'
| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
| ADR-0001 | Wrong Title | accepted | 2026-01-01 | [0001-actual-decision.md](0001-actual-decision.md) |
EOF
mapfile -t adr_index_mismatch_run < <(run_adr_json_check adr-index-mismatch --root "$adr_index_mismatch")
[ "${adr_index_mismatch_run[0]}" -eq 0 ]
jq -e '.ok == true and .violations == []' "${adr_index_mismatch_run[1]}" >/dev/null

adr_index_missing="$tmp_dir/adr-index-missing"
write_adr_policy "$adr_index_missing"
write_adr_template "$adr_index_missing"
cat >"$adr_index_missing/docs/adr/0001-valid-decision.md" <<'EOF'
---
id: ADR-0001
title: Valid Decision
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Valid Decision

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
mapfile -t adr_index_missing_run < <(run_adr_json_check adr-index-missing --root "$adr_index_missing")
[ "${adr_index_missing_run[0]}" -eq 0 ]
jq -e '.ok == true and .violations == []' "${adr_index_missing_run[1]}" >/dev/null

# Bad filename.
adr_bad_filename="$tmp_dir/adr-bad-filename"
write_adr_policy "$adr_bad_filename"
write_adr_template "$adr_bad_filename"
cat >"$adr_bad_filename/docs/adr/0001_Bad_Name.md" <<'EOF'
---
id: ADR-0001
title: Bad Name
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Bad Name

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
cat >"$adr_bad_filename/docs/adr/README.md" <<'EOF'
| ID | Title | Status | Date | File |
| --- | --- | --- | --- | --- |
EOF
mapfile -t adr_bad_filename_run < <(run_adr_json_check adr-bad-filename --root "$adr_bad_filename")
[ "${adr_bad_filename_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  ([.violations[] | select(.rule == "invalid_filename")] | length) == 1
' "${adr_bad_filename_run[1]}" >/dev/null

# Redundant hyphens (consecutive or trailing) are invalid ADR filenames: the checker
# rejects the same forms the gate refuses to count as ADR changes.
for adr_hyphen_name in 0001-redundant--hyphens.md 0001-trailing-.md; do
    adr_hyphen_root="$tmp_dir/adr-hyphen-${adr_hyphen_name%.md}"
    write_adr_policy "$adr_hyphen_root"
    write_adr_template "$adr_hyphen_root"
    cat >"$adr_hyphen_root/docs/adr/$adr_hyphen_name" <<'EOF'
---
id: ADR-0001
title: Redundant Hyphens
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Redundant Hyphens

## Context

Context.

## Decision

Decision.

## Consequences

Consequences.
EOF
    printf '%s\n' '| ID | Title | Status | Date | File |' '| --- | --- | --- | --- | --- |' >"$adr_hyphen_root/docs/adr/README.md"
    mapfile -t adr_hyphen_run < <(run_adr_json_check "adr-hyphen-${adr_hyphen_name%.md}" --root "$adr_hyphen_root")
    [ "${adr_hyphen_run[0]}" -eq 1 ]
    jq -e --arg name "$adr_hyphen_name" '
      .ok == false and
      ([.violations[] | select(.rule == "invalid_filename" and (.message | contains($name)))] | length) == 1
    ' "${adr_hyphen_run[1]}" >/dev/null
done

# Bad ADR config exits 2.
adr_bad_config_type="$tmp_dir/adr-bad-config-type"
mkdir -p "$adr_bad_config_type/.harness"
printf '%s\n' '{"orchestration_rules":{"adr":{"enabled":true,"script":"script/harness/check-adr.sh","dir":123,"index":"docs/adr/README.md","template":"docs/adr/template.md","hard_block_on_broken":true,"required_paths":["^x$"]}}}' >"$adr_bad_config_type/.harness/policy.json"
mapfile -t adr_bad_config_type_run < <(run_adr_json_check adr-bad-config-type --root "$adr_bad_config_type")
[ "${adr_bad_config_type_run[0]}" -eq 2 ]
grep -Fq "orchestration_rules.adr.dir must be a non-empty string" "${adr_bad_config_type_run[2]}"

adr_bad_config_path="$tmp_dir/adr-bad-config-path"
mkdir -p "$adr_bad_config_path/.harness"
printf '%s\n' '{"orchestration_rules":{"adr":{"enabled":true,"script":"script/harness/check-adr.sh","dir":"docs/adr","index":"../outside.md","template":"docs/adr/template.md","hard_block_on_broken":true,"required_paths":["^x$"]}}}' >"$adr_bad_config_path/.harness/policy.json"
mapfile -t adr_bad_config_path_run < <(run_adr_json_check adr-bad-config-path --root "$adr_bad_config_path")
[ "${adr_bad_config_path_run[0]}" -eq 2 ]
grep -Fq "must be a repository-relative path" "${adr_bad_config_path_run[2]}"

# Code containment checker fixtures.
run_containment_json_check() {
    local name="$1"
    shift
    local out="$tmp_dir/$name.out"
    local err="$tmp_dir/$name.err"
    local status

    set +e
    bash script/harness/check-code-containment.sh --json "$@" >"$out" 2>"$err"
    status=$?
    set -e
    printf '%s\n%s\n%s\n' "$status" "$out" "$err"
}

write_containment_policy() {
    local root="$1"
    local path_json="${2-}"
    local forbidden_json="${3-}"
    if [ -z "$path_json" ]; then
        path_json='["^(src|script)/.*\\.sol$"]'
    fi
    if [ -z "$forbidden_json" ]; then
        forbidden_json='["\\bdocs/","\\bADR-[0-9]{4}\\b","\\bADR\\b"]'
    fi

    mkdir -p "$root/.harness"
    jq -n --argjson pp "$path_json" --argjson fp "$forbidden_json" \
        '{
          orchestration_rules: {
            code_containment: {
              enabled: true,
              script: "script/harness/check-code-containment.sh",
              hard_block_on_broken: true,
              path_patterns: $pp,
              forbidden_patterns: $fp
            }
          }
        }' >"$root/.harness/policy.json"
}

containment_good="$tmp_dir/containment-good"
mkdir -p "$containment_good/src"
write_containment_policy "$containment_good"
cat >"$containment_good/src/Good.sol" <<'EOF'
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

contract Good {
    // Stakes tokens and returns shares.
    function deposit() external {}
}
EOF
mapfile -t containment_good_run < <(run_containment_json_check containment-good --root "$containment_good")
[ "${containment_good_run[0]}" -eq 0 ]
jq -e '.ok == true and .checked_files == 1 and .violations == []' "${containment_good_run[1]}" >/dev/null

containment_bad="$tmp_dir/containment-bad"
mkdir -p "$containment_bad/src" "$containment_bad/script"
write_containment_policy "$containment_bad"
cat >"$containment_bad/src/Bad.sol" <<'EOF'
// See docs/spec/protocol.md for details.
// ADR-0001 explains the decision.
contract Bad {
    // ADR note.
    function run() external pure returns (string memory) { return "plain"; }
}
EOF
cat >"$containment_bad/script/Bad.s.sol" <<'EOF'
// docs/ path in a script.
contract BadScript {}
EOF
mapfile -t containment_bad_run < <(run_containment_json_check containment-bad --root "$containment_bad")
[ "${containment_bad_run[0]}" -eq 1 ]
jq -e '
  .ok == false and
  .checked_files == 2 and
  ([.violations[] | select(.file == "src/Bad.sol" and .line == 1 and .pattern == "\\bdocs\\/")] | length) == 1 and
  ([.violations[] | select(.file == "src/Bad.sol" and .line == 2 and .pattern == "\\bADR-[0-9]{4}\\b")] | length) == 1 and
  ([.violations[] | select(.file == "src/Bad.sol" and .line == 4 and .pattern == "\\bADR\\b")] | length) == 1 and
  ([.violations[] | select(.file == "script/Bad.s.sol" and .line == 1 and .pattern == "\\bdocs\\/")] | length) == 1
' "${containment_bad_run[1]}" >/dev/null

containment_missing_cfg="$tmp_dir/containment-missing-cfg"
mkdir -p "$containment_missing_cfg/.harness"
printf '%s\n' '{"orchestration_rules":{}}' >"$containment_missing_cfg/.harness/policy.json"
mapfile -t containment_missing_cfg_run < <(run_containment_json_check containment-missing-cfg --root "$containment_missing_cfg")
[ "${containment_missing_cfg_run[0]}" -eq 2 ]
grep -Fq "missing orchestration_rules.code_containment in policy" "${containment_missing_cfg_run[2]}"

containment_bad_regex_cfg="$tmp_dir/containment-bad-regex-cfg"
mkdir -p "$containment_bad_regex_cfg/.harness"
printf '%s\n' '{"orchestration_rules":{"code_containment":{"enabled":true,"script":"script/harness/check-code-containment.sh","hard_block_on_broken":true,"path_patterns":["^src/.*\\.sol$"],"forbidden_patterns":["["]}}}' >"$containment_bad_regex_cfg/.harness/policy.json"
mapfile -t containment_bad_regex_cfg_run < <(run_containment_json_check containment-bad-regex-cfg --root "$containment_bad_regex_cfg")
[ "${containment_bad_regex_cfg_run[0]}" -eq 2 ]
grep -Fq "invalid forbidden_patterns regex" "${containment_bad_regex_cfg_run[2]}"

containment_bad_type_cfg="$tmp_dir/containment-bad-type-cfg"
mkdir -p "$containment_bad_type_cfg/.harness"
printf '%s\n' '{"orchestration_rules":{"code_containment":{"enabled":true,"script":"script/harness/check-code-containment.sh","hard_block_on_broken":true,"path_patterns":"src/**","forbidden_patterns":["x"]}}}' >"$containment_bad_type_cfg/.harness/policy.json"
mapfile -t containment_bad_type_cfg_run < <(run_containment_json_check containment-bad-type-cfg --root "$containment_bad_type_cfg")
[ "${containment_bad_type_cfg_run[0]}" -eq 2 ]
grep -Fq "path_patterns must be an array" "${containment_bad_type_cfg_run[2]}"

# Gate verify/no-op ADR and code-containment status behavior.
run_gate_verify_in_repo() {
    local name="$1"
    local repo="$2"
    shift 2
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local status

    set +e
    (
        cd "$repo"
        RUN_RECORD_PATH="$record" \
            bash script/harness/gate.sh --profile fast --changed-files "$@" >"$stdout" 2>&1
    )
    status=$?
    set -e
    printf '%s\n%s\n%s\n' "$status" "$record" "$stdout"
}

adr_required_verify_repo="$tmp_dir/adr-required-verify.repo"
make_gate_scratch_repo "$adr_required_verify_repo" true
jq '.orchestration_rules.adr.required_paths = ["^script/harness/gate\\.sh$"]' \
    "$adr_required_verify_repo/.harness/policy.json" >"$adr_required_verify_repo/.harness/policy.tmp.json"
mv "$adr_required_verify_repo/.harness/policy.tmp.json" "$adr_required_verify_repo/.harness/policy.json"
mkdir -p "$adr_required_verify_repo/docs/spec"
printf '`Foo.sol::goodThing` doc anchor.\n' >"$adr_required_verify_repo/docs/spec/good.md"
mapfile -t adr_required_verify_run < <(run_gate_verify_in_repo adr-required-verify "$adr_required_verify_repo" script/harness/gate.sh)
[ "${adr_required_verify_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  .adr_required == true and
  .adr_changed == false and
  .adr_status == "pass" and
  .code_containment_status == "pass" and
  (.blocking_findings[] | select(.rule_id == "adr_required_missing" and .severity == "warning"))
' "${adr_required_verify_run[1]}" >/dev/null

adr_change_pass_repo="$tmp_dir/adr-change-pass.repo"
make_gate_scratch_repo "$adr_change_pass_repo" true
jq '.orchestration_rules.adr.required_paths = ["^script/harness/gate\\.sh$"]' \
    "$adr_change_pass_repo/.harness/policy.json" >"$adr_change_pass_repo/.harness/policy.tmp.json"
mv "$adr_change_pass_repo/.harness/policy.tmp.json" "$adr_change_pass_repo/.harness/policy.json"
mkdir -p "$adr_change_pass_repo/docs/spec"
printf '`Foo.sol::goodThing` doc anchor.\n' >"$adr_change_pass_repo/docs/spec/good.md"
cat >>"$adr_change_pass_repo/docs/adr/0001-base-decision.md" <<'EOF'

Additional consequence note.
EOF
mapfile -t adr_change_pass_run < <(run_gate_verify_in_repo adr-change-pass "$adr_change_pass_repo" script/harness/gate.sh docs/adr/0001-base-decision.md)
[ "${adr_change_pass_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  .adr_required == true and
  .adr_changed == true and
  .adr_status == "pass" and
  .code_containment_status == "pass" and
  ([.blocking_findings[] | select(.rule_id == "adr_required_missing")] | length) == 0
' "${adr_change_pass_run[1]}" >/dev/null

adr_local_only_absent_verify_repo="$tmp_dir/adr-local-only-absent-verify.repo"
make_gate_scratch_repo "$adr_local_only_absent_verify_repo" true
jq '.orchestration_rules.adr.local_only = true | .orchestration_rules.adr.required_paths = ["^script/harness/gate\\.sh$"]' \
    "$adr_local_only_absent_verify_repo/.harness/policy.json" >"$adr_local_only_absent_verify_repo/.harness/policy.tmp.json"
mv "$adr_local_only_absent_verify_repo/.harness/policy.tmp.json" "$adr_local_only_absent_verify_repo/.harness/policy.json"
rm -rf "$adr_local_only_absent_verify_repo/docs/adr"
mkdir -p "$adr_local_only_absent_verify_repo/docs/spec"
printf '`Foo.sol::goodThing` doc anchor.\n' >"$adr_local_only_absent_verify_repo/docs/spec/good.md"
mapfile -t adr_local_only_absent_verify_run < <(run_gate_verify_in_repo adr-local-only-absent-verify "$adr_local_only_absent_verify_repo" script/harness/gate.sh)
[ "${adr_local_only_absent_verify_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  .adr_required == true and
  .adr_changed == false and
  .adr_status == "skipped" and
  .code_containment_status == "pass" and
  ([.blocking_findings[] | select(.rule_id == "adr_required_missing")] | length) == 0
' "${adr_local_only_absent_verify_run[1]}" >/dev/null

adr_broken_repo="$tmp_dir/adr-broken.repo"
make_gate_scratch_repo "$adr_broken_repo" true
mkdir -p "$adr_broken_repo/docs/spec"
printf '`Foo.sol::goodThing` doc anchor.\n' >"$adr_broken_repo/docs/spec/good.md"
cat >"$adr_broken_repo/docs/adr/0001-base-decision.md" <<'EOF'
---
id: ADR-0001
title: Base Decision
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Base Decision

## Context

Base context.

## Decision

Base decision.
EOF
mapfile -t adr_broken_run < <(run_gate_verify_in_repo adr-broken "$adr_broken_repo" docs/spec/good.md)
[ "${adr_broken_run[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .adr_required == false and
  .adr_changed == false and
  .adr_status == "fail" and
  .code_containment_status == "pass" and
  (.blocking_findings[] | select(.rule_id == "adr_broken" and .severity == "error"))
' "${adr_broken_run[1]}" >/dev/null
grep -Fq "missing required section: ## Consequences" "${adr_broken_run[2]}"

adr_broken_soft_repo="$tmp_dir/adr-broken-soft.repo"
make_gate_scratch_repo "$adr_broken_soft_repo" true
mkdir -p "$adr_broken_soft_repo/docs/spec"
printf '`Foo.sol::goodThing` doc anchor.\n' >"$adr_broken_soft_repo/docs/spec/good.md"
cat >"$adr_broken_soft_repo/docs/adr/0001-base-decision.md" <<'EOF'
---
id: ADR-0001
title: Base Decision
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Base Decision

## Context

Base context.

## Decision

Base decision.
EOF
jq '.orchestration_rules.adr.hard_block_on_broken = false' \
    "$adr_broken_soft_repo/.harness/policy.json" >"$adr_broken_soft_repo/.harness/policy.tmp.json"
mv "$adr_broken_soft_repo/.harness/policy.tmp.json" "$adr_broken_soft_repo/.harness/policy.json"
mapfile -t adr_broken_soft_run < <(run_gate_verify_in_repo adr-broken-soft "$adr_broken_soft_repo" docs/spec/good.md)
[ "${adr_broken_soft_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  .adr_status == "fail" and
  .code_containment_status == "pass" and
  (.blocking_findings[] | select(.rule_id == "adr_broken" and .severity == "warning")) and
  ([.blocking_findings[] | select(.rule_id == "adr_broken" and .severity == "error")] | length) == 0
' "${adr_broken_soft_run[1]}" >/dev/null

containment_broken_repo="$tmp_dir/containment-broken.repo"
make_gate_scratch_repo "$containment_broken_repo" true
mkdir -p "$containment_broken_repo/docs/spec"
printf '`Foo.sol::goodThing` doc anchor.\n' >"$containment_broken_repo/docs/spec/good.md"
cat >"$containment_broken_repo/src/assets/Foo.sol" <<'EOF'
contract Foo {
    // See docs/spec/protocol.md for details.
    // ADR-0001 explains the decision.
    function goodThing() external {}
}
EOF
mapfile -t containment_broken_run < <(run_gate_verify_in_repo containment-broken "$containment_broken_repo" docs/spec/good.md)
[ "${containment_broken_run[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .adr_status == "pass" and
  .code_containment_status == "fail" and
  (.blocking_findings[] | select(.rule_id == "code_containment_broken" and .severity == "error"))
' "${containment_broken_run[1]}" >/dev/null
grep -Fq "src/assets/Foo.sol" "${containment_broken_run[2]}"
grep -Fq "bdocs" "${containment_broken_run[2]}"

containment_broken_soft_repo="$tmp_dir/containment-broken-soft.repo"
make_gate_scratch_repo "$containment_broken_soft_repo" true
mkdir -p "$containment_broken_soft_repo/docs/spec"
printf '`Foo.sol::goodThing` doc anchor.\n' >"$containment_broken_soft_repo/docs/spec/good.md"
cat >"$containment_broken_soft_repo/src/assets/Foo.sol" <<'EOF'
contract Foo {
    // See docs/spec/protocol.md for details.
    function goodThing() external {}
}
EOF
jq '.orchestration_rules.code_containment.hard_block_on_broken = false' \
    "$containment_broken_soft_repo/.harness/policy.json" >"$containment_broken_soft_repo/.harness/policy.tmp.json"
mv "$containment_broken_soft_repo/.harness/policy.tmp.json" "$containment_broken_soft_repo/.harness/policy.json"
mapfile -t containment_broken_soft_run < <(run_gate_verify_in_repo containment-broken-soft "$containment_broken_soft_repo" docs/spec/good.md)
[ "${containment_broken_soft_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "pass" and
  .adr_status == "pass" and
  .code_containment_status == "fail" and
  (.blocking_findings[] | select(.rule_id == "code_containment_broken" and .severity == "warning")) and
  ([.blocking_findings[] | select(.rule_id == "code_containment_broken" and .severity == "error")] | length) == 0
' "${containment_broken_soft_run[1]}" >/dev/null

run_gate_noop_broken_checker_scratch() {
    local name="$1"
    local variant="$2"
    local hard_block="$3"
    local repo="$tmp_dir/$name.repo"
    local record="$tmp_dir/$name.record.json"
    local stdout="$tmp_dir/$name.stdout"
    local status

    make_gate_scratch_repo "$repo" true
    if [ "$variant" = "adr" ]; then
        cat >"$repo/docs/adr/0001-base-decision.md" <<'EOF'
---
id: ADR-0001
title: Base Decision
status: accepted
date: 2026-01-01
supersedes: []
superseded_by: []
---

# ADR-0001: Base Decision

## Context

Base context.

## Decision

Base decision.
EOF
        if [ "$hard_block" = "false" ]; then
            jq '.orchestration_rules.adr.hard_block_on_broken = false' \
                "$repo/.harness/policy.json" >"$repo/.harness/policy.tmp.json"
            mv "$repo/.harness/policy.tmp.json" "$repo/.harness/policy.json"
        fi
    else
        cat >"$repo/src/assets/Foo.sol" <<'EOF'
contract Foo {
    function goodThing() external {}
    // ADR-0001 explains this.
}
EOF
        if [ "$hard_block" = "false" ]; then
            jq '.orchestration_rules.code_containment.hard_block_on_broken = false' \
                "$repo/.harness/policy.json" >"$repo/.harness/policy.tmp.json"
            mv "$repo/.harness/policy.tmp.json" "$repo/.harness/policy.json"
        fi
    fi
    (
        cd "$repo"
        git init -q
        git config user.email test@example.invalid
        git config user.name "Harness Test"
        git add .
        git commit -q -m baseline
    )
    set +e
    (
        cd "$repo"
        RUN_RECORD_PATH="$record" \
            bash script/harness/gate.sh --profile fast >"$stdout" 2>&1
    )
    status=$?
    set -e
    printf '%s\n%s\n%s\n' "$status" "$record" "$stdout"
}

mapfile -t noop_adr_broken_run < <(run_gate_noop_broken_checker_scratch noop-adr-broken adr true)
[ "${noop_adr_broken_run[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .spec_anchors_status == "pass" and
  .adr_status == "fail" and
  .code_containment_status == "pass" and
  .adr_required == false and
  .adr_changed == false and
  (.blocking_findings[] | select(.rule_id == "adr_broken" and .severity == "error"))
' "${noop_adr_broken_run[1]}" >/dev/null

mapfile -t noop_adr_broken_soft_run < <(run_gate_noop_broken_checker_scratch noop-adr-broken-soft adr false)
[ "${noop_adr_broken_soft_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "no-op" and
  .adr_status == "fail" and
  .code_containment_status == "pass" and
  (.blocking_findings[] | select(.rule_id == "adr_broken" and .severity == "warning"))
' "${noop_adr_broken_soft_run[1]}" >/dev/null

mapfile -t noop_containment_broken_run < <(run_gate_noop_broken_checker_scratch noop-containment-broken containment true)
[ "${noop_containment_broken_run[0]}" -eq 1 ]
jq -e '
  .final_verdict == "fail" and
  .spec_anchors_status == "pass" and
  .adr_status == "pass" and
  .code_containment_status == "fail" and
  .adr_required == false and
  .adr_changed == false and
  (.blocking_findings[] | select(.rule_id == "code_containment_broken" and .severity == "error"))
' "${noop_containment_broken_run[1]}" >/dev/null
grep -Fq "src/assets/Foo.sol" "${noop_containment_broken_run[2]}"

mapfile -t noop_containment_broken_soft_run < <(run_gate_noop_broken_checker_scratch noop-containment-broken-soft containment false)
[ "${noop_containment_broken_soft_run[0]}" -eq 0 ]
jq -e '
  .final_verdict == "no-op" and
  .adr_status == "pass" and
  .code_containment_status == "fail" and
  (.blocking_findings[] | select(.rule_id == "code_containment_broken" and .severity == "warning"))
' "${noop_containment_broken_soft_run[1]}" >/dev/null

# Full repository src/**/*.sol + script/**/*.sol coverage by spec_ownership rules.
python3 - <<'PY'
import json
import os
import pathlib
import re
import sys

root = pathlib.Path(".").resolve()
with (root / ".harness/policy.json").open("r", encoding="utf-8") as fh:
    policy = json.load(fh)
rules = [re.compile(rule["match"]) for rule in policy["orchestration_rules"]["spec_ownership"]]
files = []
for top in ("src", "script"):
    base = root / top
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in (".git", "node_modules"))
        for name in sorted(filenames):
            if name.endswith(".sol"):
                files.append((pathlib.Path(dirpath) / name).relative_to(root).as_posix())
uncovered = [rel for rel in sorted(files) if not any(regex.search(rel) for regex in rules)]
if uncovered:
    print("uncovered source files: " + ", ".join(uncovered), file=sys.stderr)
    sys.exit(1)
missing_trees = [top for top in ("src", "script") if not any(rel.startswith(f"{top}/") for rel in files)]
if missing_trees:
    print("no Solidity source files discovered under: " + ", ".join(missing_trees), file=sys.stderr)
    sys.exit(1)
PY

# Shared production dependencies map to every consuming rule (targeted-test selection
# is path-explicit; an omission silently drops the consumer suites from targeted_tests).
deployment_shared_paths="$(jq -r '.test_mapping.deployment.rules[] | select(.id == "deployment-outstake-script") | .paths[]' .harness/policy.json)"
grep -Fqx '^script/lib/BaseScript\.s\.sol$' <<<"$deployment_shared_paths"
grep -Fqx '^script/lib/SPDefaults\.sol$' <<<"$deployment_shared_paths"
grep -Fqx '^script/deploy/deployment/OutrunDeployer\.sol$' <<<"$deployment_shared_paths"
grep -Fqx '^script/deploy/deployment/OutrunDeployerBytecode\.sol$' <<<"$deployment_shared_paths"
grep -Fqx '^script/deploy/deployment/interfaces/IOutrunDeployer\.sol$' <<<"$deployment_shared_paths"

yield_deploy_shared_paths="$(jq -r '.test_mapping.deployment.rules[] | select(.id == "deployment-yield-deploy-script") | .paths[]' .harness/policy.json)"
grep -Fqx '^script/lib/BaseScript\.s\.sol$' <<<"$yield_deploy_shared_paths"
grep -Fqx '^script/lib/SPDefaults\.sol$' <<<"$yield_deploy_shared_paths"

yield_shared_paths="$(jq -r '.test_mapping.yield.rules[] | .paths[]' .harness/policy.json)"
grep -Fqx '^script/lib/L2AssetValidation\.sol$' <<<"$yield_shared_paths"
grep -Fqx '^script/lib/SPDefaults\.sol$' <<<"$yield_shared_paths"

for rule_id in position-core router-core security-sensitive-scope; do
    consumer_paths="$(jq -r --arg id "$rule_id" '.test_mapping | .. | objects | select(.id? == $id) | .paths[]' .harness/policy.json)"
    grep -Fqx '^script/lib/SPDefaults\.sol$' <<<"$consumer_paths"
done

# Every production Solidity source must be classified by a test-mapping rule path or a
# declared testing gap, and every rule path must resolve to at least one existing file;
# this mirrors the gate's fail-closed coverage check so new sources cannot land unclassified.
python3 - <<'PY'
import json
import os
import pathlib
import re
import sys

root = pathlib.Path(".").resolve()
with (root / ".harness/policy.json").open("r", encoding="utf-8") as fh:
    policy = json.load(fh)
rule_paths = [
    path
    for group in policy["test_mapping"].values()
    for rule in group.get("rules", [])
    for path in rule.get("paths", [])
]
gap_paths = [
    path
    for gaps in policy.get("testing_gaps", {}).values()
    if isinstance(gaps, list)
    for gap in gaps
    for path in gap.get("paths", [])
]
files = []
for top in ("src", "script"):
    base = root / top
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in (".git", "node_modules"))
        for name in sorted(filenames):
            if name.endswith(".sol"):
                files.append((pathlib.Path(dirpath) / name).relative_to(root).as_posix())

unresolved = [p for p in rule_paths if not any(re.search(p, rel) for rel in files)]
if unresolved:
    print("test_mapping rule paths matching no source file: " + ", ".join(unresolved), file=sys.stderr)
    sys.exit(1)
unclassified = [
    rel for rel in sorted(files)
    if not any(re.search(p, rel) for p in rule_paths) and rel not in gap_paths
]
if unclassified:
    print("production sources not classified by test_mapping or testing_gaps: " + ", ".join(unclassified), file=sys.stderr)
    sys.exit(1)
PY

# Verify check-prose-invariants.sh passes on the real repo and fails RED on every rule.
bash script/harness/check-prose-invariants.sh --root "$repo_root" >/dev/null
prose_fixture="$(mktemp -d)"
mkdir -p "$prose_fixture/docs/spec" "$prose_fixture/src" "$prose_fixture/test" "$prose_fixture/.harness/runtime"
printf 'See Foo.sol:12-15 and docs/superpowers/plan.md and docs/audits/r1.md\n' > "$prose_fixture/docs/spec/s.md"
printf '// fix for F-007\ncontract FooUpgradeable is Initializable {}\n' > "$prose_fixture/src/FooUpgradeable.sol"
printf 'abstract contract BarBaseUpgradeable is Initializable {}\n' > "$prose_fixture/src/BarBaseUpgradeable.sol"
printf 'contract BadTest is FooUpgradeable {}\ncontract BadAbsTest is BarBaseUpgradeable {}\n' > "$prose_fixture/test/Bad.t.sol"
printf '# Unlisted\n' > "$prose_fixture/.harness/runtime/unlisted.md"
printf '# Trace\n' > "$prose_fixture/docs/TRACEABILITY.md"
set +e
prose_json="$(bash script/harness/check-prose-invariants.sh --root "$prose_fixture" --json 2>/dev/null)"
prose_rc=$?
set -e
rm -rf "$prose_fixture"
[ "$prose_rc" -eq 1 ]
jq -e '
  .ok == false and
  ([.violations[].rule] | unique | sort) == [
    "audit-review-containment",
    "doc-line-number-citation",
    "runtime-traceability-sync",
    "superpowers-doc-ref",
    "test-upgradeable-inheritance"
  ]
' <<<"$prose_json" >/dev/null

bash script/harness/test-prose-invariants.sh
bash script/harness/test-diff-evidence.sh
bash script/harness/test-prose-lint.sh

echo "orchestration tests passed"
