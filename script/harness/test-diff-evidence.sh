#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
fixture="$(realpath "$fixture")"
mkdir -p "$fixture/repo/.harness" "$fixture/bin"
cp -R script docs test src .githooks "$fixture/repo/"
cp -R .harness/{policy.json,schemas} "$fixture/repo/.harness/"
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR RUN_RECORD_PATH
cd "$fixture/repo"
git init -q
file=src/assets/base/OutrunERC20Upgradeable.sol
git add -- "$file"
echo '*' >>.git/info/exclude
patch="$(mktemp "$fixture/repo-external.XXXXXX")"
git diff --cached >"$patch"
cp "$patch" inside.diff
ln -s "$PWD/inside.diff" "$fixture/link"
ln -s "$patch" inside-link

classify() {
    CHANGE_CLASSIFIER_DIFF_FILE="$1" bash script/harness/gate.sh --classify-only "${@:2}" >"$fixture/record"
}
if CHANGE_CLASSIFIER_DIFF_FILE="$patch" bash script/harness/gate.sh fast --classify-only --changed-files "$file" 2>"$fixture/error"; then
    echo 'Gate accepted positional fast' >&2
    exit 1
fi
grep -Fq 'unknown argument: fast' "$fixture/error"
classify "$patch" --profile fast --changed-files "$file"
jq -e '.profile == "fast" and .final_verdict == "classified"' "$fixture/record" >/dev/null
for invalid in inside.diff "$PWD/inside.diff" "$fixture/link" inside-link; do
    if classify "$invalid" --changed-files "$file"; then
        echo "Gate accepted in-repository evidence: $invalid" >&2
        exit 1
    fi
    jq -e 'any(.blocking_findings[]; .rule_id == "semantic-classification-diff-unusable")' "$fixture/record" >/dev/null
done
classify "$patch"
if classify "$fixture/link"; then
    echo 'Staged mode accepted in-repository evidence' >&2
    exit 1
fi
jq -e 'any(.blocking_findings[]; .rule_id == "semantic-classification-diff-unusable")' "$fixture/record" >/dev/null

# Observe the hook's staged patch while its gate command is running.
cat >"$fixture/bin/npm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$CHANGE_CLASSIFIER_DIFF_FILE" >"$TMPDIR/path"
git diff --cached | cmp - "$CHANGE_CLASSIFIER_DIFF_FILE"
exit "$EXPECTED_STATUS"
EOF
chmod +x "$fixture/bin/npm"
for expected in 0 7; do
    status=0
    PATH="$fixture/bin:$PATH" TMPDIR="$fixture" EXPECTED_STATUS="$expected" CHANGE_CLASSIFIER_DIFF_FILE="$patch" \
        bash .githooks/pre-commit || status=$?
    [[ $status == "$expected" ]]
    generated="$(cat "$fixture/path")"
    [[ $generated == "$fixture"/precommit-gate.* && ! -e $generated ]]
    cmp "$patch" inside.diff
done
echo 'Diff evidence checks passed'
