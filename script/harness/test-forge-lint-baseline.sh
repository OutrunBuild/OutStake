#!/usr/bin/env bash
set -euo pipefail

# Fixture tests for forge-lint-baseline.sh using the FORGE_LINT_JSON_FILE seam.
# Runs in a temp repo so the real baseline is never touched.
#
# Usage: bash script/harness/test-forge-lint-baseline.sh

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

repo="$tmp/repo"
mkdir -p "$repo/script/harness" "$repo/.harness"
cp "$repo_root/script/harness/forge-lint-baseline.sh" "$repo/script/harness/forge-lint-baseline.sh"
# The checker in both repos looks for the baseline at a repo-relative path; let
# the copied script compute it from its temp repo_root.
repo_abs="$(cd "$repo" && pwd -P)"

make_fixture() {
    local out="$1"
    local source_text="$2"
    local second="${3:-}"
    : > "$out"
    printf '{"code":{"code":"style-rule"},"spans":[{"file_name":"%s/src/A.sol","line_start":1,"text":[{"text":"%s"}]}]}\n' \
        "$repo_abs" "$source_text" >> "$out"
    if [ -n "$second" ]; then
        printf '{"code":{"code":"style-rule"},"spans":[{"file_name":"%s/src/A.sol","line_start":2,"text":[{"text":"%s"}]}]}\n' \
            "$repo_abs" "$second" >> "$out"
    fi
}

run_baseline() {
    local fixture="$1"
    shift
    ( cd "$repo" && FORGE_LINT_JSON_FILE="$fixture" bash script/harness/forge-lint-baseline.sh "$@" )
}

# Initial snapshot with --accept-new.
make_fixture "$tmp/fixture1.json" "uint256 value = 1;"
run_baseline "$tmp/fixture1.json" regen --accept-new >/dev/null
baseline_path="$repo/script/harness/forge-lint-baseline.json"
# Memeverse locates the baseline under .harness; whichever path the copied script owns.
if [ ! -f "$baseline_path" ]; then
    baseline_path="$repo/.harness/forge-lint-baseline.json"
fi

# Exact match passes check.
run_baseline "$tmp/fixture1.json" check
echo "test-forge-lint-baseline: exact check OK"

# Source-line text change: strict check fails, rehash dry-run succeeds without writing.
make_fixture "$tmp/fixture2.json" "uint256 value = 2;"
if run_baseline "$tmp/fixture2.json" check >/dev/null 2>&1; then
    echo "test-forge-lint-baseline: FAIL: changed key passed strict check" >&2
    exit 1
fi
before_hash="$(sha256sum "$baseline_path" | awk '{print $1}')"
run_baseline "$tmp/fixture2.json" rehash >/dev/null
after_dry_hash="$(sha256sum "$baseline_path" | awk '{print $1}')"
[ "$before_hash" = "$after_dry_hash" ] || { echo "test-forge-lint-baseline: FAIL: dry-run modified baseline" >&2; exit 1; }
echo "test-forge-lint-baseline: strict check + dry-run OK"

# rehash --write accepts the same-group text drift.
run_baseline "$tmp/fixture2.json" rehash --write >/dev/null
run_baseline "$tmp/fixture2.json" check
echo "test-forge-lint-baseline: rehash --write OK"

# Group growth is a NEW finding: rehash must refuse and regen without --accept-new must refuse.
make_fixture "$tmp/fixture3.json" "uint256 value = 2;" "uint256 extra = 3;"
if run_baseline "$tmp/fixture3.json" rehash --write >/dev/null 2>&1; then
    echo "test-forge-lint-baseline: FAIL: rehash accepted new finding" >&2
    exit 1
fi
if run_baseline "$tmp/fixture3.json" regen >/dev/null 2>&1; then
    echo "test-forge-lint-baseline: FAIL: regen accepted new finding without --accept-new" >&2
    exit 1
fi
run_baseline "$tmp/fixture3.json" regen --accept-new >/dev/null
run_baseline "$tmp/fixture3.json" check
echo "test-forge-lint-baseline: new-finding rejection + explicit accept OK"

# Fixture seam must fail closed when FORGE_LINT_JSON_FILE is set but missing (never fall back to real forge lint).
if ( cd "$repo" && FORGE_LINT_JSON_FILE="$tmp/does-not-exist.json" bash script/harness/forge-lint-baseline.sh check >/dev/null 2>&1 ); then
    echo "test-forge-lint-baseline: FAIL: missing fixture fell back to forge lint" >&2
    exit 1
fi
echo "test-forge-lint-baseline: fail-closed on missing fixture OK"

echo "test-forge-lint-baseline: PASS"
