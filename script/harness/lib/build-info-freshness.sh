#!/usr/bin/env bash

# Shared build-info freshness helpers for harness checker scripts.

read_source_fingerprint() {
  local repo_root="$1"
  python3 -c '
import json
import sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as fh:
        data = json.load(fh)
    value = data.get("source_fingerprint")
    if isinstance(value, str):
        sys.stdout.write(value)
except Exception:
    pass
' "$repo_root/out/forge-serialize-snapshot.json" 2>/dev/null || true
}

ensure_fresh_build_info() {
  local label="$1"
  local repo_root="$2"
  local newest live_fp meta_fp stale post_live_fp post_meta_fp
  newest="$(ls -t out/build-info/*.json 2>/dev/null | head -n 1 || true)"
  live_fp="$(python3 -I "$repo_root/script/harness/forge-batch.py" --print-source-fingerprint 2>/dev/null || true)"
  meta_fp="$(read_source_fingerprint "$repo_root")"
  stale=0
  if [[ "$live_fp" =~ ^[0-9a-f]{64}$ ]] && [[ "$meta_fp" =~ ^[0-9a-f]{64}$ ]]; then
    if [[ "$live_fp" != "$meta_fp" ]] || [[ -z "$newest" ]]; then
      stale=1
    fi
  else
    # Fallback: metadata or live fingerprint unavailable/invalid — use mtime checks.
    if [[ -z "$newest" ]] \
      || [[ -n "$(find src lib -name '*.sol' -newer "$newest" -print -quit 2>/dev/null)" ]] \
      || { [[ -f remappings.txt ]] && [[ remappings.txt -nt "$newest" ]]; } \
      || { [[ -f foundry.toml ]] && [[ foundry.toml -nt "$newest" ]]; }; then
      stale=1
    fi
  fi
  if [[ "$stale" -eq 1 ]]; then
    echo "[$label] build-info missing or stale — running serialized forge build (may queue)"
    if ! bash script/harness/forge-serialize.sh build; then
      echo "[$label] CHECKER-ERROR: serialized forge build failed — see wrapper output above (may be an unrelated forge-lint baseline failure)" >&2
      exit 1
    fi
    newest="$(ls -t out/build-info/*.json 2>/dev/null | head -n 1 || true)"
    post_live_fp="$(python3 -I "$repo_root/script/harness/forge-batch.py" --print-source-fingerprint 2>/dev/null || true)"
    post_meta_fp="$(read_source_fingerprint "$repo_root")"
    if [[ -z "$newest" ]] || [[ -z "$post_live_fp" ]] || [[ "$post_meta_fp" != "$post_live_fp" ]]; then
      echo "[$label] CHECKER-ERROR: build-info or source fingerprint changed after build (fail closed on concurrent edits)" >&2
      exit 1
    fi
  fi
}
