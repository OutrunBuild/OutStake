#!/usr/bin/env bash
set -euo pipefail

# Regression-sensitivity proof for fix changes:
#   1) check out BASE in a temporary .worktrees/ worktree
#   2) run the targeted test(s) on BASE code with the current test file(s) copied in
#   3) require the tests to FAIL on BASE for an assertion/revert reason
#   4) copy the non-test changes in, rerun, and require PASS
#
# IMPORTANT: this proves a regression test is sensitive to the fix (not a
# no-signal test that passes on old code). It does NOT prove the assertion's
# expected value is correct — that remains a semantic review/oracle question.
#
# Usage:
#   bash script/harness/prove-regression-sensitivity.sh --base <git-ref> [--test test/... ...]
#   (or GATE_DIFF_BASE is used when --base is omitted)
#   [--match-test <regex>]
#   bash script/harness/prove-regression-sensitivity.sh --print-inputs-hash --base <git-ref>
#   (prints the deterministic candidate-inputs hash for the current worktree against base;
#    gate.sh calls this to reject a stale proof record)
#
# The proof identity is (base commit, inputs_sha256). inputs_sha256 covers the exact
# candidate inputs that define the fix: tracked changes under src/test/script plus
# untracked files under src/test/script and foundry.toml/remappings.txt content, all
# relative to base. Any later edit to those files changes the hash, so a stale proof
# cannot pass gate validation — even if HEAD itself has not moved.
#
# Output: .harness/tmp/prove-red-<base7>-<inputs12>.json
# Exit: 0 = confirmed sensitivity; 1 = not-a-regression/fix-does-not-pass/inconclusive; 2 = setup error

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

base="${GATE_DIFF_BASE:-}"
match_test=""
print_inputs_hash=0
tests=()

while [ "$#" -gt 0 ]; do
    case "$1" in
        --base) base="$2"; shift 2 ;;
        --test) tests+=("$2"); shift 2 ;;
        --match-test) match_test="$2"; shift 2 ;;
        --print-inputs-hash) print_inputs_hash=1; shift ;;
        -h|--help)
            sed -n '1,30p' "$0"; exit 0 ;;
        *) echo "prove-regression-sensitivity: unknown argument: $1" >&2; exit 2 ;;
    esac
done

# Deterministic hash of the candidate inputs that define the fix relative to base.
# Shared with gate.sh via --print-inputs-hash: both sides must compute the same value.
compute_inputs_sha256() {
    local base_sha="$1"
    {
        git diff --binary "$base_sha" -- src test script foundry.toml remappings.txt 2>/dev/null || true
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            [ -f "$f" ] || continue
            printf 'untracked %s %s\n' "$f" "$(sha256sum "$f" | awk '{print $1}')"
        done < <(git ls-files --others --exclude-standard -- src test script 2>/dev/null | LC_ALL=C sort)
    } | sha256sum | awk '{print $1}'
}

[ -n "$base" ] || { echo "prove-regression-sensitivity: --base or GATE_DIFF_BASE required" >&2; exit 2; }
git rev-parse --verify --quiet "$base^{commit}" >/dev/null || { echo "prove-regression-sensitivity: invalid base ref: $base" >&2; exit 2; }
head_sha="$(git rev-parse HEAD)"
base_sha="$(git rev-parse "$base^{commit}")"
git merge-base --is-ancestor "$base_sha" "$head_sha" || { echo "prove-regression-sensitivity: base is not an ancestor of HEAD" >&2; exit 2; }

inputs_sha256="$(compute_inputs_sha256 "$base_sha")"

if [ "$print_inputs_hash" -eq 1 ]; then
    printf '%s\n' "$inputs_sha256"
    exit 0
fi

mkdir -p .harness/tmp
out_file=".harness/tmp/prove-red-$(printf '%s' "$base_sha" | cut -c1-7)-$(printf '%s' "$inputs_sha256" | cut -c1-12).json"
tmp_dir="$(mktemp -d)"
wt_dir=".worktrees/prove-red-$$"
cleanup() {
    if [ -d "$wt_dir" ]; then
        git worktree remove --force "$wt_dir" >/dev/null 2>&1 || true
        git worktree prune >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp_dir"
}
trap cleanup EXIT INT TERM

# Target tests: explicit --test wins; otherwise map changed src files through policy test_mapping.
if [ "${#tests[@]}" -eq 0 ]; then
    mapfile -t changed_src < <({ git diff --name-only "$base_sha" -- src 2>/dev/null; git ls-files --others --exclude-standard -- src 2>/dev/null; } | sort -u || true)
    if [ "${#changed_src[@]}" -gt 0 ] && [ -f .harness/policy.json ]; then
        while IFS= read -r rule; do
            [ -n "$rule" ] || continue
            matched=0
            while IFS= read -r pat; do
                for f in "${changed_src[@]}"; do
                    if [[ "$f" =~ $pat ]]; then matched=1; break 2; fi
                done
            done < <(jq -r '.paths[]?' <<<"$rule")
            if [ "$matched" -eq 1 ]; then
                while IFS= read -r t; do
                    [ -f "$t" ] && tests+=("$t")
                done < <(jq -r '.evidence_tests[]?' <<<"$rule")
            fi
        done < <(jq -c '.test_mapping | to_entries[] | .value.rules[]?' .harness/policy.json)
    fi
fi
# De-duplicate test list
if [ "${#tests[@]}" -gt 0 ]; then
    mapfile -t tests < <(printf '%s\n' "${tests[@]}" | sort -u | while read -r t; do [ -f "$t" ] && echo "$t"; done)
fi
if [ "${#tests[@]}" -eq 0 ]; then
    echo "prove-regression-sensitivity: no target test files resolved (pass --test explicitly)" >&2
    exit 2
fi

# Worktree at BASE under .worktrees/ (never .claude/worktrees).
git worktree add --detach "$wt_dir" "$base_sha" >/dev/null 2>&1
if [ -f "$wt_dir/script/harness/prepare-worktree-libs.sh" ]; then
    if ! (cd "$wt_dir" && bash script/harness/prepare-worktree-libs.sh >/dev/null 2>&1); then
        jq -n --arg base "$base_sha" --arg head "$head_sha" --arg status "inconclusive" --arg reason "prepare-worktree-libs failed" \
            '{schema:"prove-red/v1", base:$base, head:$head, verdict:"inconclusive", reason:$reason, red:[], green:[]}' > "$out_file.tmp"
        mv "$out_file.tmp" "$out_file"
        echo "prove-regression-sensitivity: inconclusive (worktree dependencies unavailable) -> $out_file" >&2
        exit 1
    fi
fi

# Copy ALL changed/untracked test files and helpers into BASE worktree, not
# just the selected target files: a helper/mock change must be present for the
# target test to compile on BASE. Deleted test files are removed from BASE.
mapfile -t changed_test < <({ git diff --name-only "$base_sha" -- test 2>/dev/null; git ls-files --others --exclude-standard -- test 2>/dev/null; } | sort -u || true)
for f in "${changed_test[@]}"; do
    [ -n "$f" ] || continue
    if [ -f "$f" ]; then
        mkdir -p "$wt_dir/$(dirname "$f")"
        cp "$f" "$wt_dir/$f"
    elif [ ! -e "$f" ]; then
        rm -f "$wt_dir/$f"
    fi
done

run_tests() {
    local label="$1"
    local log_file="$tmp_dir/$label.log"
    local idx=0
    local any_rc=0
    local -a json_files=()
    : > "$log_file"
    for t in "${tests[@]}"; do
        idx=$((idx + 1))
        local json_file="$tmp_dir/$label-$idx.json"
        local -a cmd=(test --json-file "$json_file" --match-path "$t")
        [ -n "$match_test" ] && cmd+=(--match-test "$match_test")
        set +e
        (cd "$wt_dir" && bash script/harness/forge-serialize.sh "${cmd[@]}") >> "$log_file" 2>&1
        local rc=$?
        set -e
        [ "$rc" -ne 0 ] && any_rc=1
        [ -f "$json_file" ] && json_files+=("$json_file")
    done
    echo "$any_rc" > "$tmp_dir/$label.rc"
    if [ "${#json_files[@]}" -gt 0 ]; then
        jq -s 'add' "${json_files[@]}" > "$tmp_dir/$label.result.json" 2>/dev/null \
            || cp "${json_files[0]}" "$tmp_dir/$label.result.json"
    else
        rm -f "$tmp_dir/$label.result.json"
    fi
}

classify_result() {
    local label="$1"
    local json_file="$tmp_dir/$label.result.json"
    local log_file="$tmp_dir/$label.log"
    local total=0
    if [ -f "$json_file" ]; then
        total="$(jq -r '[.[] | .test_results[]?] | length' "$json_file" 2>/dev/null || echo 0)"
    fi
    if [ "${total:-0}" -eq 0 ]; then
        if grep -qE 'Compiler run failed|error\[|Compilation failed' "$log_file" 2>/dev/null; then
            echo "compile-error"
        else
            echo "inconclusive"
        fi
        return
    fi
    local fails passes
    fails="$(jq -r '[.[] | .test_results[]? | select(.status == "Failure")] | length' "$json_file" 2>/dev/null || echo 0)"
    passes="$(jq -r '[.[] | .test_results[]? | select(.status == "Success")] | length' "$json_file" 2>/dev/null || echo 0)"
    if [ "${fails:-0}" -gt 0 ]; then
        # Ensure failures are assertion/revert failures, not infra artifacts.
        local assertion_fails
        assertion_fails="$(jq -r '[.[] | .test_results[]? | select(.status == "Failure" and (.reason // "" | length > 0))] | length' "$json_file" 2>/dev/null || echo 0)"
        if [ "${assertion_fails:-0}" -gt 0 ]; then echo "red"; else echo "inconclusive"; fi
    elif [ "${passes:-0}" -gt 0 ]; then
        echo "green"
    else
        echo "inconclusive"
    fi
}

run_tests red
red_rc="$(cat "$tmp_dir/red.rc")"

# Apply non-test changes from current worktree to BASE worktree.
mapfile -t changed_all < <(git diff --name-only "$base_sha" -- . ':(exclude)test' 2>/dev/null || true)
mapfile -t untracked_src < <(git ls-files --others --exclude-standard -- src script 2>/dev/null || true)
changed_all+=("${untracked_src[@]}")
for f in "${changed_all[@]}"; do
    case "$f" in test/*) continue ;; esac
    if [ -f "$f" ]; then
        mkdir -p "$wt_dir/$(dirname "$f")"
        cp "$f" "$wt_dir/$f"
    elif [ ! -e "$f" ]; then
        rm -f "$wt_dir/$f"
    fi
done

run_tests green
green_rc="$(cat "$tmp_dir/green.rc")"
red_class="$(classify_result red)"
green_class="$(classify_result green)"

verdict="inconclusive"
if [ "$red_class" = "red" ] && [ "$green_class" = "green" ]; then
    verdict="confirmed"
elif [ "$red_class" = "green" ]; then
    verdict="not-a-regression"
elif [ "$red_class" = "red" ] && [ "$green_class" = "red" ]; then
    verdict="fix-does-not-pass"
elif [ "$red_class" = "compile-error" ] || [ "$green_class" = "compile-error" ]; then
    verdict="inconclusive"
fi

jq -n \
    --arg schema "prove-red/v1" \
    --arg base "$base_sha" --arg head "$head_sha" --arg inputs_sha256 "$inputs_sha256" \
    --arg red_class "$red_class" --arg green_class "$green_class" \
    --arg red_rc "$red_rc" --arg green_rc "$green_rc" \
    --arg verdict "$verdict" \
    --argjson tests "$(printf '%s\n' "${tests[@]}" | jq -R . | jq -s .)" \
    --argjson red "$(jq -c '.' "$tmp_dir/red.result.json" 2>/dev/null || echo '[]')" \
    --argjson green "$(jq -c '.' "$tmp_dir/green.result.json" 2>/dev/null || echo '[]')" \
    '{schema:$schema, base:$base, head:$head, inputs_sha256:$inputs_sha256, tests:$tests, red:{class:$red_class, exit_code:($red_rc|tonumber), result:$red}, green:{class:$green_class, exit_code:($green_rc|tonumber), result:$green}, verdict:$verdict}' \
    > "$out_file.tmp"
mv "$out_file.tmp" "$out_file"

echo "prove-regression-sensitivity: verdict=$verdict -> $out_file"
[ "$verdict" = "confirmed" ]
