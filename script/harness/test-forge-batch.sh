#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

root="$tmp/root"
mkdir -p "$root/script/harness" "$root/src" "$root/test" "$root/docs" "$root/.harness" "$root/lib" "$tmp/bin"
cp "$script_dir/forge-serialize.sh" "$root/script/harness/forge-serialize.sh"
cp "$script_dir/forge-batch.py" "$root/script/harness/forge-batch.py"

printf 'contract A {}\n' > "$root/src/A.sol"
printf '// tests\n' > "$root/test/A.t.sol"
printf '# docs\n' > "$root/docs/readme.md"
printf 'contract LibA {}\n' > "$root/lib/LibA.sol"
printf '[profile.default]\nsrc = "src"\n' > "$root/foundry.toml"
printf 'forge-std/=lib/forge-std/src/\n' > "$root/remappings.txt"
printf '{"version":1,"finding_count":0,"findings":[]}\n' > "$root/script/harness/forge-lint-baseline.json"

cat > "$tmp/bin/forge" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
sub="${1:-}"
printf '%s|%s\n' "$PWD" "$*" >> "$FAKE_LOG"
case "$sub" in
    build)
        touch "$FAKE_BUILD_STARTED"
        sleep 1.5
        mkdir -p out/build-info out/A.sol cache
        printf '{"fake":true}\n' > out/build-info/fake.json
        printf '{"fake":true,"stale":true}\n' > out/build-info/stale.json
        printf '{"fake":true,"junk":true}\n' > out/build-info/.junk.json.tmp-1-x
        printf '{"abi":[],"bytecode":"0x"}\n' > out/A.sol/A.json
        printf '%s\n' '{"files":{"A.sol":{"artifacts":{"A":{"0.8.38":{"default":{"path":"A.sol/A.json","build_id":"fake"}}}}}}}' > cache/solidity-files-cache.json
        exit 0
        ;;
    test)
        if [ -n "${FAKE_TEST_ARGS:-}" ]; then
            printf '%s\n' "$@" > "$FAKE_TEST_ARGS"
        fi
        if [ -n "${FAKE_TEST_STARTED:-}" ]; then
            : > "$FAKE_TEST_STARTED"
        fi
        if [ -n "${FAKE_TEST_RELEASE:-}" ]; then
            i=0
            while [ ! -f "$FAKE_TEST_RELEASE" ]; do
                sleep 0.05
                i=$((i + 1))
                if [ "$i" -ge 400 ]; then
                    exit 97
                fi
            done
        fi
        exit 0
        ;;
    lint)
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
EOF
chmod +x "$tmp/bin/forge"

export PATH="$tmp/bin:$PATH"
export OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock"
export FAKE_LOG="$tmp/fake.log"
export FAKE_BUILD_STARTED="$tmp/build.started"
unset FOUNDRY_SERIALIZE_LOCK_DIR \
    FOUNDRY_OUT FOUNDRY_CACHE_PATH FOUNDRY_SRC FOUNDRY_TEST FOUNDRY_SCRIPT \
    FOUNDRY_LIBS FOUNDRY_LIB_PATHS FOUNDRY_ALLOW_PATHS FOUNDRY_FS_PERMISSIONS || true
: > "$FAKE_LOG"

wrapper="$root/script/harness/forge-serialize.sh"

mkdir -p "$root/out/build-info"
printf 'old\n' > "$root/out/build-info/old-unreferenced.json"
printf 'temp\n' > "$root/out/build-info/.old.tmp-1-x"

bash "$wrapper" test --match-path test/A.t.sol > "$tmp/A.out" 2>&1 &
pid_a=$!

for _ in $(seq 1 100); do
    [ -f "$FAKE_BUILD_STARTED" ] && break
    sleep 0.1
done
if [ ! -f "$FAKE_BUILD_STARTED" ]; then
    echo "FAIL: fake build did not start for request A" >&2
    cat "$tmp/A.out" >&2 || true
    exit 1
fi

printf '// edit during compile\n' >> "$root/src/A.sol"

bash "$wrapper" test --match-path test/B.t.sol > "$tmp/B.out" 2>&1 &
pid_b=$!
bash "$wrapper" test --match-path test/C.t.sol > "$tmp/C.out" 2>&1 &
pid_c=$!

set +e
wait "$pid_a"; rc_a=$?
wait "$pid_b"; rc_b=$?
wait "$pid_c"; rc_c=$?
set -e
if [ "$rc_a" -ne 0 ] || [ "$rc_b" -ne 0 ] || [ "$rc_c" -ne 0 ]; then
    echo "FAIL: A/B/C exit statuses: A=$rc_a B=$rc_b C=$rc_c" >&2
    for f in A B C; do
        echo "--- $f.out ---" >&2
        cat "$tmp/$f.out" >&2 || true
    done
    cat "$FAKE_LOG" >&2
    exit 1
fi

build_count="$(grep -cF -- '|build --no-lint' "$FAKE_LOG" || true)"
test_count="$(grep -cF -- '|test ' "$FAKE_LOG" || true)"
if [ "$build_count" -ne 2 ]; then
    echo "FAIL: expected 2 compiles, got $build_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
if [ "$test_count" -ne 3 ]; then
    echo "FAIL: expected 3 test invocations, got $test_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi

line_b="$(grep -F -- '|test --match-path test/B.t.sol' "$FAKE_LOG" | head -n 1 || true)"
line_c="$(grep -F -- '|test --match-path test/C.t.sol' "$FAKE_LOG" | head -n 1 || true)"
if [ -z "$line_b" ] || [ -z "$line_c" ]; then
    echo "FAIL: missing B or C test invocation" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
snap_b="${line_b%%|*}"
snap_c="${line_c%%|*}"
if [ "$snap_b" != "$snap_c" ]; then
    echo "FAIL: B and C ran in different snapshots: $snap_b vs $snap_c" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
case "$snap_b" in
    "$tmp/lock/roots"/*)
        ;;
    *)
        echo "FAIL: B/C snapshot not under lock roots: $snap_b" >&2
        exit 1
        ;;
esac
if [ ! -d "$snap_b/lib" ] || [ -L "$snap_b/lib" ] || [ ! -f "$snap_b/lib/LibA.sol" ]; then
    echo "FAIL: snapshot lib must be a real copied directory containing LibA.sol: $snap_b/lib" >&2
    exit 1
fi
if [ ! -f "$root/out/build-info/fake.json" ]; then
    echo "FAIL: build-info was not published to main worktree" >&2
    exit 1
fi
if [ -e "$root/out/build-info/old-unreferenced.json" ]; then
    echo "FAIL: unreferenced main build-info old-unreferenced.json was not pruned" >&2
    exit 1
fi
if [ -e "$root/out/build-info/.old.tmp-1-x" ]; then
    echo "FAIL: hidden orphan temp .old.tmp-1-x was not pruned from main build-info" >&2
    exit 1
fi
if [ -e "$root/out/build-info/stale.json" ]; then
    echo "FAIL: unreferenced build-info stale.json was published to main worktree" >&2
    exit 1
fi
if [ -e "$root/out/build-info/.junk.json.tmp-1-x" ]; then
    echo "FAIL: hidden build-info temp .junk.json.tmp-1-x was published to main worktree" >&2
    exit 1
fi
if [ ! -f "$root/out/build-info/fake.json" ]; then
    echo "FAIL: cache-referenced build-info fake.json was removed from main worktree" >&2
    exit 1
fi

main_lock="$tmp/lock/outstake-forge.lock"
if [ ! -f "$main_lock" ] || [ -L "$main_lock" ]; then
    echo "FAIL: batch lock file missing or not regular: $main_lock" >&2
    exit 1
fi
main_lock_mode="$(stat -c %a "$main_lock")"
if [ "$main_lock_mode" != "600" ]; then
    echo "FAIL: batch lock file mode is $main_lock_mode, expected 600" >&2
    exit 1
fi
if ! grep -qE '^pid [0-9]+ since [0-9]+: batch [0-9]+-[0-9]+-[0-9a-f]{12} \([0-9]+ requests\)$' "$main_lock"; then
    echo "FAIL: batch lock holder record is not in accepted batch shape" >&2
    cat "$main_lock" >&2 || true
    exit 1
fi
state_dir=""
for candidate in "$tmp/lock"/roots/*; do
    if [ -d "$candidate" ]; then
        state_dir="$candidate"
        break
    fi
done
if [ -z "$state_dir" ]; then
    echo "FAIL: batch state directory missing" >&2
    exit 1
fi
for protected_lock in "$state_dir/coord.lock" "$tmp/lock/exec/slot0" "$tmp/lock/exec/slot1"; do
    if [ ! -f "$protected_lock" ] || [ -L "$protected_lock" ]; then
        echo "FAIL: protected lock file missing or not regular: $protected_lock" >&2
        exit 1
    fi
    protected_mode="$(stat -c %a "$protected_lock")"
    if [ "$protected_mode" != "600" ]; then
        echo "FAIL: protected lock file mode is $protected_mode, expected 600: $protected_lock" >&2
        exit 1
    fi
done

bash "$wrapper" test --match-path test/D.t.sol > "$tmp/D.out" 2>&1 || {
    echo "FAIL: request D failed" >&2
    cat "$tmp/D.out" >&2
    exit 1
}
build_count="$(grep -cF -- '|build --no-lint' "$FAKE_LOG" || true)"
test_count="$(grep -cF -- '|test ' "$FAKE_LOG" || true)"
if [ "$build_count" -ne 2 ]; then
    echo "FAIL: expected compile count to stay 2 on reuse, got $build_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
if [ "$test_count" -ne 4 ]; then
    echo "FAIL: expected 4 test invocations, got $test_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi

line_d="$(grep -F -- '|test --match-path test/D.t.sol' "$FAKE_LOG" | head -n 1 || true)"
if [ -z "$line_d" ]; then
    echo "FAIL: missing D test invocation" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
snap_d="${line_d%%|*}"
cp "$root/out/forge-serialize-snapshot.json" "$tmp/meta_d.json"

printf 'updated docs marker\n' >> "$root/docs/readme.md"

bash "$wrapper" test --match-path test/E.t.sol > "$tmp/E.out" 2>&1 || {
    echo "FAIL: request E failed" >&2
    cat "$tmp/E.out" >&2
    exit 1
}
build_count="$(grep -cF -- '|build --no-lint' "$FAKE_LOG" || true)"
test_count="$(grep -cF -- '|test ' "$FAKE_LOG" || true)"
if [ "$build_count" -ne 2 ]; then
    echo "FAIL: expected no compile for non-compile docs edit, got $build_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
if [ "$test_count" -ne 5 ]; then
    echo "FAIL: expected 5 test invocations, got $test_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi

line_e="$(grep -F -- '|test --match-path test/E.t.sol' "$FAKE_LOG" | head -n 1 || true)"
if [ -z "$line_e" ]; then
    echo "FAIL: missing E test invocation" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
snap_e="${line_e%%|*}"
if [ "$snap_e" = "$snap_d" ]; then
    echo "FAIL: E reused D snapshot despite docs content change: $snap_e" >&2
    exit 1
fi
case "$snap_e" in
    "$tmp/lock/roots"/*)
        ;;
    *)
        echo "FAIL: E snapshot not under lock roots: $snap_e" >&2
        exit 1
        ;;
esac
if ! grep -qF -- 'updated docs marker' "$snap_e/docs/readme.md"; then
    echo "FAIL: E snapshot does not contain updated docs content" >&2
    exit 1
fi
if [ ! -f "$snap_e/out/A.sol/A.json" ]; then
    echo "FAIL: E snapshot missing cached artifact out/A.sol/A.json" >&2
    exit 1
fi
if [ ! -f "$snap_e/out/build-info/fake.json" ]; then
    echo "FAIL: E snapshot missing cache-referenced build-info fake.json" >&2
    exit 1
fi
if [ -e "$snap_e/out/build-info/stale.json" ]; then
    echo "FAIL: E snapshot copied unreferenced build-info stale.json" >&2
    exit 1
fi
if [ -e "$snap_e/out/build-info/.junk.json.tmp-1-x" ]; then
    echo "FAIL: E snapshot copied hidden build-info temp file" >&2
    exit 1
fi

meta="$root/out/forge-serialize-snapshot.json"
if [ ! -f "$meta" ]; then
    echo "FAIL: published snapshot metadata missing" >&2
    exit 1
fi
python3 - "$tmp/meta_d.json" "$meta" "$snap_e" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    prev = json.load(fh)
with open(sys.argv[2], encoding="utf-8") as fh:
    data = json.load(fh)
snap_e = sys.argv[3]
assert isinstance(data.get("content_fingerprint"), str) and data["content_fingerprint"], "missing content_fingerprint"
assert isinstance(data.get("compile_fingerprint"), str) and data["compile_fingerprint"], "missing compile_fingerprint"
assert isinstance(data.get("source_fingerprint"), str) and data["source_fingerprint"], "missing source_fingerprint"
assert data.get("fingerprint") == data["compile_fingerprint"], "fingerprint mismatch"
assert data.get("content_fingerprint") != data.get("compile_fingerprint"), "fingerprints unexpectedly equal"
assert data.get("snapshot") == snap_e, "metadata snapshot mismatch: %r != %r" % (data.get("snapshot"), snap_e)
assert prev.get("source_fingerprint") == data["source_fingerprint"], "source_fingerprint changed on docs-only edit"
assert prev.get("compile_fingerprint") == data["compile_fingerprint"], "compile_fingerprint changed on docs-only edit"
assert prev.get("content_fingerprint") != data["content_fingerprint"], "content_fingerprint unchanged on docs-only edit"
PY

printf 'FOUNDRY_OPTIMIZER_RUNS=10000\n' > "$root/.env"

bash "$wrapper" test --match-path test/F.t.sol > "$tmp/F.out" 2>&1 || {
    echo "FAIL: request F failed" >&2
    cat "$tmp/F.out" >&2
    exit 1
}
build_count="$(grep -cF -- '|build --no-lint' "$FAKE_LOG" || true)"
test_count="$(grep -cF -- '|test ' "$FAKE_LOG" || true)"
if [ "$build_count" -ne 3 ]; then
    echo "FAIL: expected .env change to trigger compile (3), got $build_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
if [ "$test_count" -ne 6 ]; then
    echo "FAIL: expected 6 test invocations after F, got $test_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi

(
    cd "$root"
    bash "$wrapper" test --match-path test/G.t.sol --optimizer-runs 777 > "$tmp/G.out" 2>&1
) || {
    echo "FAIL: legacy request G failed" >&2
    cat "$tmp/G.out" >&2
    exit 1
}
build_count="$(grep -cF -- '|build --no-lint' "$FAKE_LOG" || true)"
test_count="$(grep -cF -- '|test ' "$FAKE_LOG" || true)"
if [ "$build_count" -ne 3 ]; then
    echo "FAIL: compile-affecting CLI flag must not batch compile, got build_count $build_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
if [ "$test_count" -ne 7 ]; then
    echo "FAIL: expected 7 test invocations after G, got $test_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
line_g="$(grep -F -- '|test --match-path test/G.t.sol --optimizer-runs 777' "$FAKE_LOG" | head -n 1 || true)"
if [ -z "$line_g" ]; then
    echo "FAIL: missing legacy test invocation with compile-affecting flag" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
pwd_g="${line_g%%|*}"
root_real="$(cd "$root" && pwd -P)"
if [ "$pwd_g" != "$root" ] && [ "$pwd_g" != "$root_real" ]; then
    echo "FAIL: legacy test did not run in live root: PWD=$pwd_g expected=$root_real" >&2
    exit 1
fi

FOUNDRY_FUZZ_RUNS=5 bash "$wrapper" test --match-path test/H.t.sol > "$tmp/H.out" 2>&1 || {
    echo "FAIL: runtime fuzz-env request H failed" >&2
    cat "$tmp/H.out" >&2
    exit 1
}
build_count="$(grep -cF -- '|build --no-lint' "$FAKE_LOG" || true)"
test_count="$(grep -cF -- '|test ' "$FAKE_LOG" || true)"
if [ "$build_count" -ne 3 ]; then
    echo "FAIL: runtime FOUNDRY_FUZZ_RUNS must not trigger compile, got build_count $build_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi
if [ "$test_count" -ne 8 ]; then
    echo "FAIL: expected 8 test invocations after H, got $test_count" >&2
    cat "$FAKE_LOG" >&2
    exit 1
fi

root2="$tmp/root2"
mkdir -p "$root2/script/harness" "$root2/src" "$root2/test" "$root2/docs" "$root2/.harness" "$root2/lib" "$tmp/bin2"
cp "$script_dir/forge-serialize.sh" "$root2/script/harness/forge-serialize.sh"
cp "$script_dir/forge-batch.py" "$root2/script/harness/forge-batch.py"
printf 'contract A {}\n' > "$root2/src/A.sol"
printf '[profile.default]\nsrc = "src"\n' > "$root2/foundry.toml"
printf '{"version":1,"finding_count":0,"findings":[]}\n' > "$root2/script/harness/forge-lint-baseline.json"
printf '#!/usr/bin/env bash\nexit 0\n' > "$root2/script/harness/forge-lint-baseline.sh"
cat > "$tmp/bin2/forge" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s|%s\n' "$PWD" "$*" >> "$FAKE_LOG"
exit 0
EOF
chmod +x "$tmp/bin2/forge"
set +e
PATH="$tmp/bin2:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock2" FAKE_LOG="$tmp/fake2.log" \
    bash "$root2/script/harness/forge-serialize.sh" build > "$tmp/root2.out" 2>&1
rc_root2=$?
set -e
if [ "$rc_root2" -ne 0 ]; then
    echo "FAIL: no-build-info build expected exit 0, got $rc_root2" >&2
    cat "$tmp/root2.out" >&2 || true
    exit 1
fi
if [ -f "$root2/out/forge-serialize-snapshot.json" ]; then
    echo "FAIL: metadata written even though build produced no build-info" >&2
    exit 1
fi

root3="$tmp/root3"
mkdir -p "$root3/script/harness" "$root3/src" "$root3/test" "$root3/docs" "$root3/.harness" "$root3/lib" "$tmp/bin3"
cp "$script_dir/forge-serialize.sh" "$root3/script/harness/forge-serialize.sh"
cp "$script_dir/forge-batch.py" "$root3/script/harness/forge-batch.py"
printf 'contract A {}\n' > "$root3/src/A.sol"
printf '// tests\n' > "$root3/test/A.t.sol"
printf '# docs\n' > "$root3/docs/readme.md"
printf '[profile.default]\nsrc = "src"\n' > "$root3/foundry.toml"
printf 'forge-std/=lib/forge-std/src/\n' > "$root3/remappings.txt"
printf '{"version":1,"finding_count":0,"findings":[]}\n' > "$root3/script/harness/forge-lint-baseline.json"
cat > "$tmp/bin3/forge" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
sub="${1:-}"
printf '%s|%s\n' "$PWD" "$*" >> "$FAKE_LOG"
case "$sub" in
    test)
        if [ -n "${FAKE_TEST_ARGS:-}" ]; then
            printf '%s\n' "$@" > "$FAKE_TEST_ARGS"
        fi
        if [ -n "${FAKE_TEST_STARTED:-}" ]; then
            : > "$FAKE_TEST_STARTED"
        fi
        if [ -n "${FAKE_TEST_RELEASE:-}" ]; then
            i=0
            while [ ! -f "$FAKE_TEST_RELEASE" ]; do
                sleep 0.05
                i=$((i + 1))
                if [ "$i" -ge 400 ]; then
                    exit 97
                fi
            done
        fi
        exit 0
        ;;
    script)
        if [ -n "${FAKE_SCRIPT_STARTED:-}" ]; then
            : > "$FAKE_SCRIPT_STARTED"
        fi
        if [ -n "${FAKE_SCRIPT_RELEASE:-}" ]; then
            i=0
            while [ ! -f "$FAKE_SCRIPT_RELEASE" ]; do
                sleep 0.05
                i=$((i + 1))
                if [ "$i" -ge 400 ]; then
                    break
                fi
            done
        fi
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
EOF
chmod +x "$tmp/bin3/forge"
wrapper3="$root3/script/harness/forge-serialize.sh"

request_fork_url="https://user:dummy_request_fork_REQ_123@example.test"
request_test_file="$root3/script/harness/request-test-output"
printf 'request test\n' > "$request_test_file"
request_rpc_url="https://user:dummy_request_rpc_REQ_456@example.test"
request_test_started="$tmp/request-test.started"
request_test_release="$tmp/request-test.release"
request_test_args="$tmp/request-test.args"
PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock3" \
FAKE_LOG="$tmp/fake-request.log" FAKE_TEST_STARTED="$request_test_started" \
FAKE_TEST_RELEASE="$request_test_release" FAKE_TEST_ARGS="$request_test_args" \
    bash "$wrapper3" test --match-path script/harness/request-test-output \
        --fork-url "$request_fork_url" "--rpc-url=$request_rpc_url" \
        > "$tmp/request-test.out" 2>&1 &
pid_request_test=$!
request_file=""
for _ in $(seq 1 200); do
    for candidate in "$tmp"/lock3/roots/*/requests/*/request.json; do
        if [ -f "$candidate" ]; then
            request_file="$candidate"
            break
        fi
    done
    if [ -n "$request_file" ]; then
        break
    fi
    sleep 0.05
done
if [ -z "$request_file" ]; then
    touch "$request_test_release"
    set +e
    wait "$pid_request_test" 2>/dev/null
    set -e
    echo "FAIL: request metadata/argument test did not reach a pending fake test" >&2
    cat "$tmp/request-test.out" >&2 || true
    exit 1
fi
if grep -qF -- '"args"' "$request_file" \
    || grep -qF -- 'dummy_request_fork_REQ_123' "$request_file" \
    || grep -qF -- 'dummy_request_rpc_REQ_456' "$request_file"; then
    touch "$request_test_release"
    set +e
    wait "$pid_request_test" 2>/dev/null
    set -e
    echo "FAIL: request.json persisted raw arguments or URL secrets" >&2
    exit 1
fi
touch "$request_test_release"
set +e
wait "$pid_request_test"; rc_request_test=$?
set -e
if [ "$rc_request_test" -ne 0 ] \
    || ! grep -qF -- '--fork-url' "$request_test_args" \
    || ! grep -qF -- "$request_fork_url" "$request_test_args" \
    || ! grep -qF -- "--rpc-url=$request_rpc_url" "$request_test_args"; then
    echo "FAIL: request arguments were not preserved through snapshot execution" >&2
    cat "$tmp/request-test.out" "$request_test_args" 2>/dev/null || true
    exit 1
fi

secret_key="dummy_private_key_SINGLE_123"
secret_eth="dummy_etherscan_key_SINGLE_456"
if ! PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock3" \
    FAKE_LOG="$tmp/fake3.log" \
    bash "$wrapper3" script --private-key "$secret_key" \
        --etherscan-api-key "$secret_eth" --rpc-url "https://user:pass@example.test" \
        > "$tmp/script-single.out" 2>&1; then
    echo "FAIL: single script wrapper invocation failed" >&2
    cat "$tmp/script-single.out" >&2 || true
    exit 1
fi
lock3="$tmp/lock3/outstake-forge.lock"
if [ ! -f "$lock3" ]; then
    echo "FAIL: lock file not persisted after single script invocation" >&2
    exit 1
fi
mode3="$(stat -c %a "$lock3")"
if [ "$mode3" != "600" ]; then
    echo "FAIL: lock file mode after single script invocation is $mode3, expected 600" >&2
    exit 1
fi
base_mode3="$(stat -c %a "$tmp/lock3")"
if [ "$base_mode3" != "700" ]; then
    echo "FAIL: lock base dir mode is $base_mode3, expected 700" >&2
    exit 1
fi
if ! grep -qE '^pid [0-9]+ since [0-9]+: script$' "$lock3"; then
    echo "FAIL: single script holder record is not safe subcommand form" >&2
    cat "$lock3" >&2 || true
    exit 1
fi
if grep -qF -- "$secret_key" "$lock3" || grep -qF -- "$secret_eth" "$lock3" \
    || grep -qF -- 'pass@example.test' "$lock3" || grep -qF -- '--private-key' "$lock3"; then
    echo "FAIL: single script lock holder leaked secret material" >&2
    cat "$lock3" >&2 || true
    exit 1
fi

mkdir -p "$tmp/lock4"
chmod 700 "$tmp/lock4"
printf 'legacy holder\n' > "$tmp/lock4/outstake-forge.lock"
chmod 644 "$tmp/lock4/outstake-forge.lock"
if ! PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock4" \
    FAKE_LOG="$tmp/fake4.log" \
    bash "$wrapper3" script --private-key "$secret_key" \
        > "$tmp/perm-tighten.out" 2>&1; then
    echo "FAIL: permission-tightening wrapper invocation failed" >&2
    cat "$tmp/perm-tighten.out" >&2 || true
    exit 1
fi
mode4="$(stat -c %a "$tmp/lock4/outstake-forge.lock")"
if [ "$mode4" != "600" ]; then
    echo "FAIL: pre-existing loose lock file mode was not tightened: $mode4" >&2
    exit 1
fi

sym_target="$tmp/symlink-target"
printf 'keep\n' > "$sym_target"
chmod 644 "$sym_target"
mkdir -p "$tmp/lock-sym"
chmod 700 "$tmp/lock-sym"
ln -s "$sym_target" "$tmp/lock-sym/outstake-forge.lock"
set +e
PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock-sym" \
FAKE_LOG="$tmp/fake-sym.log" \
    bash "$wrapper3" script --private-key "$secret_key" \
    > "$tmp/symlink.out" 2>&1
rc_symlink=$?
set -e
if [ "$rc_symlink" -eq 0 ]; then
    echo "FAIL: symlinked lock file was accepted" >&2
    cat "$tmp/symlink.out" >&2 || true
    exit 1
fi
if [ ! -L "$tmp/lock-sym/outstake-forge.lock" ]; then
    echo "FAIL: symlinked lock file was replaced instead of rejected" >&2
    exit 1
fi
if [ "$(cat "$sym_target")" != "keep" ]; then
    echo "FAIL: symlinked lock file target content was modified" >&2
    cat "$sym_target" >&2 || true
    exit 1
fi
sym_target_mode="$(stat -c %a "$sym_target")"
if [ "$sym_target_mode" != "644" ]; then
    echo "FAIL: symlinked lock file target mode changed to $sym_target_mode" >&2
    exit 1
fi

mkdir -p "$tmp/lock-fifo"
chmod 700 "$tmp/lock-fifo"
mkfifo "$tmp/lock-fifo/outstake-forge.lock"
set +e
python3 -I - "$wrapper3" "$tmp/lock-fifo" "$tmp/fifo.out" "$tmp/bin3" <<'PY'
import os
import subprocess
import sys

wrapper, lock_dir, output, fake_bin = sys.argv[1:]
env = os.environ.copy()
env.update(
    PATH=fake_bin + os.pathsep + env["PATH"],
    OUTSTAKE_FORGE_LOCK_DIR=lock_dir,
    FAKE_LOG=os.path.join(os.path.dirname(output), "fake-fifo.log"),
)
try:
    with open(output, "w", encoding="utf-8") as fh:
        result = subprocess.run(
            ["bash", wrapper, "script", "--private-key", "dummy_private_key_FIFO_123"],
            env=env,
            stdout=fh,
            stderr=subprocess.STDOUT,
            check=False,
            timeout=3,
        )
except subprocess.TimeoutExpired:
    print("FAIL: FIFO lock open blocked instead of rejecting the entry", file=sys.stderr)
    raise SystemExit(97)
raise SystemExit(result.returncode)
PY
rc_fifo=$?
set -e
if [ "$rc_fifo" -eq 97 ]; then
    echo "FAIL: FIFO lock open blocked instead of rejecting the entry" >&2
    exit 1
fi
if [ "$rc_fifo" -eq 0 ]; then
    echo "FAIL: non-regular FIFO lock file was accepted" >&2
    cat "$tmp/fifo.out" >&2 || true
    exit 1
fi
if [ ! -p "$tmp/lock-fifo/outstake-forge.lock" ]; then
    echo "FAIL: FIFO lock entry was modified or removed" >&2
    exit 1
fi

secret_first="dummy_private_key_FIRST_789"
secret_second="dummy_private_key_SECOND_012"
PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock5" \
FAKE_LOG="$tmp/fake5.log" \
FAKE_SCRIPT_STARTED="$tmp/script.started" \
FAKE_SCRIPT_RELEASE="$tmp/script.release" \
    bash "$wrapper3" script --private-key "$secret_first" \
    > "$tmp/first.out" 2> "$tmp/first.err" &
pid_first=$!
started=0
for _ in $(seq 1 200); do
    if [ -f "$tmp/script.started" ]; then
        started=1
        break
    fi
    sleep 0.05
done
if [ "$started" -ne 1 ]; then
    touch "$tmp/script.release"
    set +e
    wait "$pid_first"
    set -e
    echo "FAIL: first script wrapper did not start fake forge" >&2
    cat "$tmp/first.out" "$tmp/first.err" >&2 || true
    exit 1
fi

PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock5" \
FAKE_LOG="$tmp/fake5.log" \
    bash "$wrapper3" script --private-key "$secret_second" \
    > "$tmp/second.out" 2> "$tmp/second.err" &
pid_second=$!

PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$tmp/lock5" \
FAKE_LOG="$tmp/fake5.log" \
    bash "$wrapper3" test --match-path test/X.t.sol \
    > "$tmp/batch-waiter.out" 2> "$tmp/batch-waiter.err" &
pid_batch_waiter=$!

waiter_legacy_seen=0
for _ in $(seq 1 200); do
    if grep -qF '(holder:' "$tmp/second.err" 2>/dev/null; then
        waiter_legacy_seen=1
        break
    fi
    sleep 0.05
done
waiter_batch_seen=0
for _ in $(seq 1 400); do
    if grep -qF 'waiting for compile lock' "$tmp/batch-waiter.err" 2>/dev/null; then
        waiter_batch_seen=1
        break
    fi
    sleep 0.05
done
touch "$tmp/script.release"
set +e
wait "$pid_first"; rc_first=$?
wait "$pid_second"; rc_second=$?
wait "$pid_batch_waiter"; rc_batch_waiter=$?
set -e
if [ "$rc_first" -ne 0 ] || [ "$rc_second" -ne 0 ] || [ "$rc_batch_waiter" -ne 0 ]; then
    echo "FAIL: contention exit statuses first=$rc_first second=$rc_second batch=$rc_batch_waiter" >&2
    cat "$tmp/first.err" "$tmp/second.err" "$tmp/batch-waiter.err" >&2 || true
    exit 1
fi
if [ "$waiter_legacy_seen" -ne 1 ]; then
    echo "FAIL: legacy waiter did not report holder while waiting" >&2
    cat "$tmp/second.err" >&2 || true
    exit 1
fi
if [ "$waiter_batch_seen" -ne 1 ]; then
    echo "FAIL: batch waiter did not report compile lock holder while waiting" >&2
    cat "$tmp/batch-waiter.err" >&2 || true
    exit 1
fi
if grep -qF -- "$secret_first" "$tmp/second.err" || grep -qF -- "$secret_second" "$tmp/second.err" \
    || grep -qF -- '--private-key' "$tmp/second.err"; then
    echo "FAIL: legacy waiter stderr leaked secret material" >&2
    cat "$tmp/second.err" >&2 || true
    exit 1
fi
if grep -qF -- "$secret_first" "$tmp/batch-waiter.err" || grep -qF -- "$secret_second" "$tmp/batch-waiter.err" \
    || grep -qF -- '--private-key' "$tmp/batch-waiter.err"; then
    echo "FAIL: batch waiter stderr leaked secret material" >&2
    cat "$tmp/batch-waiter.err" >&2 || true
    exit 1
fi
lock5="$tmp/lock5/outstake-forge.lock"
if [ ! -f "$lock5" ]; then
    echo "FAIL: lock file missing after contention test" >&2
    exit 1
fi
if grep -qF -- "$secret_first" "$lock5" || grep -qF -- "$secret_second" "$lock5" \
    || grep -qF -- '--private-key' "$lock5"; then
    echo "FAIL: final contention lock holder leaked secret material" >&2
    cat "$lock5" >&2 || true
    exit 1
fi
if ! grep -qE '^pid [0-9]+ since [0-9]+: ' "$lock5"; then
    echo "FAIL: final contention lock holder lost pid/since prefix" >&2
    cat "$lock5" >&2 || true
    exit 1
fi
lock5_mode="$(stat -c %a "$lock5")"
if [ "$lock5_mode" != "600" ]; then
    echo "FAIL: contention/batch lock file mode is $lock5_mode, expected 600" >&2
    exit 1
fi
if ! grep -qE '^pid [0-9]+ since [0-9]+: (script|forge|test|batch [0-9]+-[0-9]+-[0-9a-f]{12} \([0-9]+ requests\))$' "$lock5"; then
    echo "FAIL: final contention/batch lock holder record is not in accepted safe shape" >&2
    cat "$lock5" >&2 || true
    exit 1
fi

raw_lock_dir="$tmp/lock-raw"
mkdir -p "$raw_lock_dir"
chmod 700 "$raw_lock_dir"
raw_lock="$raw_lock_dir/outstake-forge.lock"
raw_ready="$tmp/raw.ready"
raw_release="$tmp/raw.release"
raw_secret_key="dummy_private_key_RAW_123"
raw_secret_fork="dummy_fork_secret_RAW_456"
python3 -I - "$raw_lock" "$raw_ready" "$raw_release" "$raw_secret_key" "$raw_secret_fork" <<'PY' > "$tmp/raw-helper.out" 2>&1 &
import fcntl
import os
import sys
import time

lock_path, ready_path, release_path, secret_key, secret_fork = sys.argv[1:6]
fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
try:
    os.fchmod(fd, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)
    record = (
        f"pid {os.getpid()} since 1700000000: script "
        f"--private-key {secret_key} "
        f"--fork-url https://user:{secret_fork}@example.test\n"
    )
    os.lseek(fd, 0, os.SEEK_SET)
    os.ftruncate(fd, 0)
    os.write(fd, record.encode("utf-8"))
    with open(ready_path, "w", encoding="utf-8") as fh:
        fh.write("ready\n")
    while not os.path.exists(release_path):
        time.sleep(0.05)
finally:
    try:
        fcntl.flock(fd, fcntl.LOCK_UN)
    except OSError:
        pass
    os.close(fd)
PY
pid_raw_helper=$!
raw_ready_seen=0
for _ in $(seq 1 200); do
    if [ -f "$raw_ready" ]; then
        raw_ready_seen=1
        break
    fi
    sleep 0.05
done
if [ "$raw_ready_seen" -ne 1 ]; then
    touch "$raw_release"
    set +e
    wait "$pid_raw_helper" 2>/dev/null
    set -e
    echo "FAIL: raw holder helper did not seed lock" >&2
    cat "$tmp/raw-helper.out" >&2 || true
    exit 1
fi
PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$raw_lock_dir" \
FAKE_LOG="$tmp/fake-raw.log" \
    bash "$wrapper3" script --private-key "$secret_first" \
    > "$tmp/raw-waiter.out" 2> "$tmp/raw-waiter.err" &
pid_raw_waiter=$!
raw_waiter_seen=0
for _ in $(seq 1 200); do
    if grep -qF '<redacted holder>' "$tmp/raw-waiter.err" 2>/dev/null; then
        raw_waiter_seen=1
        break
    fi
    sleep 0.05
done
if [ "$raw_waiter_seen" -ne 1 ]; then
    touch "$raw_release"
    set +e
    wait "$pid_raw_helper" 2>/dev/null
    wait "$pid_raw_waiter" 2>/dev/null
    set -e
    echo "FAIL: waiter did not report redacted legacy raw holder" >&2
    cat "$tmp/raw-waiter.err" >&2 || true
    exit 1
fi
if ! grep -qE 'holder: pid [0-9]+ since 1700000000: <redacted holder>' "$tmp/raw-waiter.err"; then
    touch "$raw_release"
    set +e
    wait "$pid_raw_helper" 2>/dev/null
    wait "$pid_raw_waiter" 2>/dev/null
    set -e
    echo "FAIL: waiter stderr missing pid/since redacted holder form" >&2
    cat "$tmp/raw-waiter.err" >&2 || true
    exit 1
fi
if grep -qF -- "$raw_secret_key" "$tmp/raw-waiter.err" \
    || grep -qF -- "$raw_secret_fork" "$tmp/raw-waiter.err" \
    || grep -qF -- "$secret_first" "$tmp/raw-waiter.err" \
    || grep -qF -- 'user:' "$tmp/raw-waiter.err" \
    || grep -qF -- '--private-key' "$tmp/raw-waiter.err" \
    || grep -qF -- '--fork-url' "$tmp/raw-waiter.err"; then
    touch "$raw_release"
    set +e
    wait "$pid_raw_helper" 2>/dev/null
    wait "$pid_raw_waiter" 2>/dev/null
    set -e
    echo "FAIL: waiter stderr leaked legacy raw holder secret material" >&2
    cat "$tmp/raw-waiter.err" >&2 || true
    exit 1
fi
touch "$raw_release"
set +e
wait "$pid_raw_helper"; rc_raw_helper=$?
wait "$pid_raw_waiter"; rc_raw_waiter=$?
set -e
if [ "$rc_raw_helper" -ne 0 ] || [ "$rc_raw_waiter" -ne 0 ]; then
    echo "FAIL: raw holder helper/waiter exit statuses helper=$rc_raw_helper waiter=$rc_raw_waiter" >&2
    cat "$tmp/raw-waiter.err" >&2 || true
    exit 1
fi
if [ ! -f "$tmp/fake-raw.log" ] || ! grep -qF -- '|script ' "$tmp/fake-raw.log"; then
    echo "FAIL: waiter did not complete legacy forge script invocation after lock release" >&2
    cat "$tmp/raw-waiter.out" "$tmp/raw-waiter.err" >&2 || true
    exit 1
fi
raw_lock_mode="$(stat -c %a "$raw_lock")"
if [ "$raw_lock_mode" != "600" ]; then
    echo "FAIL: raw holder lock file mode is $raw_lock_mode, expected 600" >&2
    exit 1
fi

slot_lock_dir="$tmp/lock-slots"
mkdir -p "$slot_lock_dir/exec"
chmod 700 "$slot_lock_dir" "$slot_lock_dir/exec"
slot_ready="$tmp/slots.ready"
release_slot0="$tmp/release-slot0"
release_slot1="$tmp/release-slot1"
slot1_released="$tmp/slot1-released"
python3 -I - "$slot_lock_dir" "$slot_ready" "$release_slot0" "$release_slot1" "$slot1_released" <<'PY' > "$tmp/slot-holder.out" 2>&1 &
import fcntl
import os
import sys
import time

lock_dir, ready, release0, release1, released1 = sys.argv[1:]
slots = []
for name in ("slot0", "slot1"):
    fd = os.open(os.path.join(lock_dir, "exec", name), os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)
    slots.append(fd)
open(ready, "w", encoding="utf-8").close()
while not os.path.exists(release1):
    time.sleep(0.01)
fcntl.flock(slots[1], fcntl.LOCK_UN)
os.close(slots[1])
open(released1, "w", encoding="utf-8").close()
while not os.path.exists(release0):
    time.sleep(0.01)
fcntl.flock(slots[0], fcntl.LOCK_UN)
os.close(slots[0])
PY
pid_slot_holder=$!
for _ in $(seq 1 200); do
    if [ -f "$slot_ready" ]; then
        break
    fi
    sleep 0.01
done
if [ ! -f "$slot_ready" ]; then
    echo "FAIL: slot holder did not acquire both slots" >&2
    exit 1
fi
PATH="$tmp/bin3:$PATH" OUTSTAKE_FORGE_LOCK_DIR="$slot_lock_dir" \
FAKE_LOG="$tmp/fake-slots.log" FAKE_TEST_STARTED="$tmp/slot-test.started" \
FAKE_TEST_RELEASE="$tmp/slot-test.release" \
    bash "$wrapper3" test --match-path test/SlotWait.t.sol \
        > "$tmp/slot-test.out" 2>&1 &
pid_slot_test=$!
wait_message_seen=0
for _ in $(seq 1 200); do
    if grep -qF 'both test execution slots busy' "$tmp/slot-test.out" 2>/dev/null; then
        wait_message_seen=1
        break
    fi
    if [ -f "$tmp/slot-test.started" ]; then
        break
    fi
    sleep 0.01
done
if [ "$wait_message_seen" -ne 1 ]; then
    touch "$release_slot0" "$release_slot1" "$tmp/slot-test.release"
    set +e
    wait "$pid_slot_test" 2>/dev/null
    wait "$pid_slot_holder" 2>/dev/null
    set -e
    echo "FAIL: test did not reach the full-slot wait" >&2
    cat "$tmp/slot-test.out" >&2 || true
    exit 1
fi
touch "$release_slot1"
slot1_release_seen=0
for _ in $(seq 1 200); do
    if [ -f "$slot1_released" ]; then
        slot1_release_seen=1
        break
    fi
    sleep 0.01
done
if [ "$slot1_release_seen" -ne 1 ]; then
    touch "$release_slot0" "$tmp/slot-test.release"
    set +e
    wait "$pid_slot_test" 2>/dev/null
    wait "$pid_slot_holder" 2>/dev/null
    set -e
    echo "FAIL: slot1 holder did not release" >&2
    exit 1
fi
started_after_slot1=0
for _ in $(seq 1 200); do
    if [ -f "$tmp/slot-test.started" ]; then
        started_after_slot1=1
        break
    fi
    sleep 0.01
done
touch "$release_slot0" "$tmp/slot-test.release"
set +e
wait "$pid_slot_test"; rc_slot_test=$?
wait "$pid_slot_holder"; rc_slot_holder=$?
set -e
if [ "$started_after_slot1" -ne 1 ] || [ "$rc_slot_test" -ne 0 ] || [ "$rc_slot_holder" -ne 0 ]; then
    echo "FAIL: test did not use slot1 before slot0 was released" >&2
    cat "$tmp/slot-test.out" "$tmp/slot-holder.out" >&2 || true
    exit 1
fi

python3 -I - "$root3/script/harness/forge-batch.py" "$tmp/sanitize.lock" <<'PY'
import importlib.util
import os
import sys

batch_path, lock_path = sys.argv[1], sys.argv[2]
os.environ["OUTSTAKE_FORGE_LOCK_DIR"] = os.path.dirname(lock_path) or "/tmp"
spec = importlib.util.spec_from_file_location("forge_batch", batch_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

live_pid = os.getpid()
marker = mod.REDACTED_HOLDER_MARKER


def read_record(text):
    with open(lock_path, "w", encoding="utf-8") as fh:
        fh.write(text)
    return mod.read_holder(lock_path)


# Only current-code holder formats are accepted verbatim.
safe_records = [
    f"pid {live_pid} since 1700000000: script\n",
    f"pid {live_pid} since 1700000000: forge\n",
    f"pid {live_pid} since 1700000000: test\n",
    f"pid {live_pid} since 1700000000: batch 1797828274-1-abc123def456 (2 requests)\n",
    f"pid {live_pid} since 1700000000: batch 1-2-0123456789ab (1 requests)\n",
]
for record in safe_records:
    out = read_record(record)
    assert out == record.rstrip("\n"), (record, out)

# Unlisted subcommands and malformed batch records are redacted.
for body in (
    "evil",
    "batch １７９７８２８２７４-1-abc123def456 (2 requests)",
    "batch ../escape (2 requests)",
    "batch 1797828274-1-abc123def456 (2 requests) extra",
    "batch  (2 requests)",
):
    out = read_record(f"pid {live_pid} since 1700000000: {body}\n")
    assert out == f"pid {live_pid} since 1700000000: {marker}", (body, out)

# Batch holder ids must match digits-digits-12 lowercase hex.
for bad_batch_id in (
    "1797828274-1-abc123def45",
    "1797828274-1-abc123def4567",
    "1797828274-1-ABC123DEF456",
    "1797828274-1-abc123def45g",
    "1797828274-x-abc123def456",
    "1797828274-1-abc123def456-",
):
    out = read_record(
        f"pid {live_pid} since 1700000000: batch {bad_batch_id} (2 requests)\n"
    )
    assert out == f"pid {live_pid} since 1700000000: {marker}", (bad_batch_id, out)

secrets = [
    "dummy_priv_plain_111",
    "dummy_priv_eq_222",
    "dummy_priv_plural_333",
    "dummy_rpc_pass_444",
    "dummy_fork_pass_445",
    "dummy_etherscan_555",
    "dummy_verifier_666",
    "dummy_session_priv_777",
    "dummy_session_secret_778",
    "mnemonicword1",
    "mnemonicword2",
    "mnemonicword3",
    "passphraseword",
    "dummy_password_888",
    "dummy_session_password_889",
    "hunter2",
    "empty_adj_secret_990",
    "quoted_secret_991",
    "dummy_r_flag_secret_993",
    "dummy_e_flag_secret_992",
]
flag_tokens = [
    "--private-key",
    "--private-keys",
    "--rpc-url",
    "--fork-url",
    "--etherscan-api-key",
    "--verifier-api-key",
    "--mnemonic",
    "--mnemonic-passphrases",
    "--mnemonic-passphrase",
    "--password",
    "--session-private-key",
    "--session-mnemonic",
    "--session-mnemonic-passphrase",
    "--session-password",
    "-r",
    "-e",
    "--flag=value",
]
record = (
    f"pid {live_pid} since 1700000000: script "
    "--private-key dummy_priv_plain_111 "
    "--private-key=dummy_priv_eq_222 "
    "--private-keys dummy_priv_plural_333 "
    "--rpc-url https://user:dummy_rpc_pass_444@host "
    "--fork-url https://user:dummy_fork_pass_445@host "
    "--etherscan-api-key dummy_etherscan_555 "
    "--verifier-api-key dummy_verifier_666 "
    "--session-private-key dummy_session_priv_777 "
    "--session-mnemonic dummy_session_secret_778 "
    "--mnemonic mnemonicword1 mnemonicword2 mnemonicword3 "
    "--mnemonic-passphrases passphraseword "
    "--mnemonic-passphrase passphraseword "
    "--password dummy_password_888 "
    "--session-password dummy_session_password_889 "
    "-r https://user:dummy_r_flag_secret_993@host "
    "-e https://user:dummy_e_flag_secret_992@host "
    "--flag=value"
)
out = read_record(record + "\n")
assert out == f"pid {live_pid} since 1700000000: {marker}", out
for probe in secrets + flag_tokens + ["https://user:", "user:"]:
    assert probe not in out, f"leaked {probe!r} in {out!r}"

# Token-boundary, quoted-value, and empty-value cases fail closed.
for body in (
    "--rpc-url --private-key empty_adj_secret_990",
    "--password --hunter2",
    "--private-key=",
    '--mnemonic "quoted_secret_991"',
    "--session-mnemonic-passphrase 'phase one'",
    "-e https://user:pass@host -r https://user:pass@host",
    "--private-key --private-key",
):
    out = read_record(f"pid {live_pid} since 1700000000: test {body}\n")
    assert out == f"pid {live_pid} since 1700000000: {marker}", (body, out)
    for probe in secrets + flag_tokens + [
        "empty_adj_secret_990",
        "quoted_secret_991",
        "phase one",
        "pass@host",
        "user:pass",
    ]:
        assert probe not in out, f"leaked {probe!r} in {out!r} from {body!r}"

dead_pid = None
for candidate in range(900000, 900100):
    if not mod.pid_alive(candidate):
        dead_pid = candidate
        break
assert dead_pid is not None, "no dead pid candidates"
stale_out = read_record(
    f"pid {dead_pid} since 1700000001: test --private-key stale_secret_777 "
    "--mnemonic staleword1 staleword2\n"
)
assert stale_out == f"pid {dead_pid} since 1700000001: {marker} (record stale: pid gone)", stale_out
for probe in ("stale_secret_777", "staleword1", "staleword2", "--private-key", "test"):
    assert probe not in stale_out, f"stale leak {probe!r} in {stale_out!r}"

safe_stale = read_record(f"pid {dead_pid} since 1700000001: script\n")
assert safe_stale == f"pid {dead_pid} since 1700000001: script (record stale: pid gone)", safe_stale

# Records without a numeric pid/since prefix fail closed without echoing input.
for raw in (
    "totally secret token\n",
    "pid secret since nope: --private-key leak_me\n",
    " --private-key leak_me\n",
):
    out = read_record(raw)
    assert out == f"{marker} (record stale: pid gone)", (raw, out)
    for probe in ("totally", "secret token", "leak_me", "--private-key"):
        assert probe not in out, f"leak {probe!r} in {out!r}"

for raw in ("", "\n", "   \n", "\t\n"):
    assert read_record(raw) == "not recorded", (raw, read_record(raw))

# Out-of-range pids in legacy/malformed lock records fail closed without OverflowError.
overflow_out = read_record("pid 2147483648 since 1: script\n")
assert overflow_out == "pid 2147483648 since 1: script (record stale: pid gone)", overflow_out
assert "pid 2147483648 since 1:" in overflow_out, overflow_out
assert "(record stale: pid gone)" in overflow_out, overflow_out

huge_out = read_record("pid 123456789012345678901234567890 since 1: SECRET_BODY\n")
assert isinstance(huge_out, str), huge_out
assert "123456789012345678901234567890 since 1:" in huge_out, huge_out
assert marker in huge_out, huge_out
assert "(record stale: pid gone)" in huge_out, huge_out
assert "SECRET_BODY" not in huge_out, huge_out
PY

echo "forge-batch smoke test: PASS"
