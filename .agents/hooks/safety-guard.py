#!/usr/bin/env python3
"""Antigravity PreToolUse adapter for OutStake.

- run_command: delegates to the global Rust destructive-git-guard
  (~/.local/share/destructive-git-guard/block-destructive-git.sh) so we reuse
  the single source of truth shared with Claude Code / Codex / ZCode.
- read_file: mirrors .claude/settings.json Read(.env) / Read(.env.*) deny
  rules while allowing .env.example.
- invoke_subagent: blocks Workspace='branch'|'share' (worktrees must live
  under .worktrees/<name> so prepare-worktree-libs.sh finds lib/).
"""

import json
import os
import pathlib
import re
import subprocess
import sys

REPO_LABEL = "OutStake"
REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
GLOBAL_GUARD = pathlib.Path.home() / ".local/share/destructive-git-guard/block-destructive-git.sh"

# Match raw compile-capable forge invocations at command start or after shell separators
# (allowing optional leading env assignments). Excludes forge-serialize.sh, read-only
# `forge test --list`, and non-compile subcommands (`forge fmt|lint|config|--version`).
RAW_FORGE_COMPILE_RE = re.compile(
    r"(?:^|[;&|\n]|&&|\|\||\$\(|`)\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)*forge\s+(build|compile|test)\b([^\n;&|]*)"
)


def deny(reason: str) -> dict:
    return {"decision": "deny", "reason": reason}


def is_blocked_env_path(path: str) -> bool:
    if not path:
        return False
    base = os.path.basename(path)
    return base == ".env" or (base.startswith(".env.") and base != ".env.example")


def check_raw_forge_compile(cmd: str) -> dict:
    if not cmd:
        return {}
    for m in RAW_FORGE_COMPILE_RE.finditer(cmd):
        subcmd = m.group(1)
        rest = m.group(2) or ""
        if subcmd == "test" and "--list" in rest:
            continue
        return deny(
            f"{REPO_LABEL}: raw `forge {subcmd}` is blocked to protect the incremental via_ir cache. "
            f"Run `bash script/harness/forge-serialize.sh {subcmd} ...` instead."
        )
    return {}


def check_with_global_guard(cmd: str) -> dict:
    if not cmd or not GLOBAL_GUARD.is_file():
        return {}
    proc = subprocess.run(
        ["bash", str(GLOBAL_GUARD)],
        cwd=str(REPO_ROOT),
        input=json.dumps({"tool_input": {"command": cmd}}),
        capture_output=True,
        text=True,
        timeout=8,
        check=False,
    )
    out = proc.stdout.strip()
    if not out:
        return {}
    first_line = out.splitlines()[0]
    try:
        data = json.loads(first_line)
    except json.JSONDecodeError:
        return {}
    hook_out = data.get("hookSpecificOutput") or {}
    if hook_out.get("permissionDecision") == "deny":
        return deny(str(hook_out.get("permissionDecisionReason") or f"{REPO_LABEL}: blocked by destructive-git-guard."))
    return {}


def evaluate(payload: dict) -> dict:
    tool_call = payload.get("toolCall") or {}
    name = tool_call.get("name") or ""
    args = tool_call.get("args") or {}

    if name == "read_file":
        path = str(args.get("Path") or "")
        if is_blocked_env_path(path):
            return deny(f"{REPO_LABEL}: reading secret env file '{os.path.basename(path)}' is blocked.")
        return {}

    if name == "invoke_subagent":
        workspace = str(args.get("Workspace") or "inherit")
        if workspace in {"branch", "share"}:
            return deny(
                f"{REPO_LABEL} forbids invoke_subagent(Workspace={workspace!r}) because "
                "tool-managed worktrees sit outside .worktrees/ and lack lib/. "
                "Use Workspace='inherit', or run `git worktree add .worktrees/<name>` manually."
            )
        return {}

    if name == "run_command":
        cmd = str(args.get("CommandLine") or "")
        forge_res = check_raw_forge_compile(cmd)
        if forge_res:
            return forge_res
        return check_with_global_guard(cmd)

    return {}


def self_test() -> int:
    cases: list[tuple[str, dict, str]] = [
        ("block read .env", {"toolCall": {"name": "read_file", "args": {"Path": "/repo/.env"}}}, "deny"),
        ("block read .env.local", {"toolCall": {"name": "read_file", "args": {"Path": "/repo/.env.local"}}}, "deny"),
        ("allow read .env.example", {"toolCall": {"name": "read_file", "args": {"Path": "/repo/.env.example"}}}, "allow"),
        ("block subagent branch", {"toolCall": {"name": "invoke_subagent", "args": {"Workspace": "branch"}}}, "deny"),
        ("block subagent share", {"toolCall": {"name": "invoke_subagent", "args": {"Workspace": "share"}}}, "deny"),
        ("allow subagent inherit", {"toolCall": {"name": "invoke_subagent", "args": {"Workspace": "inherit"}}}, "allow"),
        ("block raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge build"}}}, "deny"),
        ("block raw forge compile", {"toolCall": {"name": "run_command", "args": {"CommandLine": "FOO=1 forge compile"}}}, "deny"),
        ("block chained raw forge test", {"toolCall": {"name": "run_command", "args": {"CommandLine": "echo hi && forge test --match-path test/a.t.sol"}}}, "deny"),
        ("allow forge-serialize build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash script/harness/forge-serialize.sh build"}}}, "allow"),
        ("allow forge fmt", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge fmt --check"}}}, "allow"),
        ("allow forge test --list", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge test --list --match-path test/a.t.sol"}}}, "allow"),
    ]
    if GLOBAL_GUARD.is_file():
        cases.extend([
            ("block git push", {"toolCall": {"name": "run_command", "args": {"CommandLine": "git push origin main"}}}, "deny"),
            ("block $(git push)", {"toolCall": {"name": "run_command", "args": {"CommandLine": "echo $(git push)"}}}, "deny"),
            ("allow git status", {"toolCall": {"name": "run_command", "args": {"CommandLine": "git status"}}}, "allow"),
        ])

    failed = 0
    for label, payload, expected in cases:
        res = evaluate(payload)
        got = res.get("decision", "allow")
        if got != expected:
            print(f"FAIL {label}: expected {expected}, got {got} ({res})", file=sys.stderr)
            failed += 1
    if failed:
        return 1
    guard_note = "with global guard" if GLOBAL_GUARD.is_file() else "local checks only (global guard unavailable)"
    print(f"safety-guard ({REPO_LABEL}): OK ({len(cases)} cases, {guard_note})")
    return 0


def main() -> int:
    if len(sys.argv) > 1 and sys.argv[1] == "--self-test":
        return self_test()
    try:
        raw = sys.stdin.read()
        payload = json.loads(raw) if raw.strip() else {}
        result = evaluate(payload)
    except Exception:
        result = {}
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
