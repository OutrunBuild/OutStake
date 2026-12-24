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
import shlex
import subprocess
import sys

REPO_LABEL = "OutStake"
REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
GLOBAL_GUARD = pathlib.Path.home() / ".local/share/destructive-git-guard/block-destructive-git.sh"

SEP_CHARS = ";|&()"
ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
HEREDOC_RE = re.compile(
    r"<<(-?)\s*(['\"]?)([^\s;|&<>()'\"]+)\2[^;\n|&]*\n(?:.*?\n)*?[ \t]*\3[ \t]*(?=\n|$)",
    re.MULTILINE | re.DOTALL,
)
_PREFIXES = {"env", "sudo", "command", "exec", "nohup", "time", "builtin", "xargs"}
_ARG_FLAGS = {
    "sudo": {"-u", "-g", "-h", "-p", "-C", "-T", "-r", "-t"},
    "env": {"-u", "-C", "-S"},
    "xargs": {"-I", "-n", "-L", "-P", "-d", "-E", "-a", "-s", "-J", "-R"},
}


def deny(reason: str) -> dict:
    return {"decision": "deny", "reason": reason}


def is_blocked_env_path(path: str) -> bool:
    if not path:
        return False
    base = os.path.basename(path)
    return base == ".env" or (base.startswith(".env.") and base != ".env.example")


def _is_sep(tok: str) -> bool:
    return bool(tok) and all(c in SEP_CHARS for c in tok)


def _is_redir(tok: str) -> bool:
    return bool(tok) and ("<" in tok or ">" in tok) and all(c in "<>&|" for c in tok)


def _shell_tokens(cmd: str) -> list[str]:
    try:
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        lex.commenters = ""
        return list(lex)
    except ValueError:
        return cmd.split()


def _skip_prefix(tokens: list[str], i: int) -> int:
    n = len(tokens)
    while i < n:
        tok = tokens[i]
        if not tok or ENV_ASSIGN_RE.match(tok) or (tok.isdigit() and i + 1 < n and _is_redir(tokens[i + 1])):
            i += 1
        elif (base := os.path.basename(tok)) in _PREFIXES:
            i += 1
            while i < n and tokens[i].startswith("-") and tokens[i] != "-":
                if tokens[i] == "--":
                    i += 1
                    break
                i += 2 if tokens[i] in _ARG_FLAGS.get(base, ()) else 1
        else:
            break
    return i


def _read_sub(s: str, i: int) -> tuple[int, str]:
    if s[i] == "`":
        j = i + 1
        while j < len(s) and s[j] != "`":
            j += 2 if s[j] == "\\" and j + 1 < len(s) else 1
        return min(j + 1, len(s)), s[i + 1:j].replace("\\`", "`")
    j, depth, q = i + 2, 1, None
    while j < len(s):
        c = s[j]
        if q and c == q:
            q = None
            j += 1
        elif c == "\\" and q != "'" and j + 1 < len(s):
            j += 2
        elif not q and c in "'\"":
            q = c
            j += 1
        elif not q and c == "(":
            depth += 1
            j += 1
        elif not q and c == ")":
            depth -= 1
            if depth == 0:
                return j + 1, s[i + 2:j]
            j += 1
        else:
            j += 1
    return len(s), s[i + 2:]


def _extract_substitutions(cmd: str) -> tuple[str, list[str]]:
    out, subs, i, n, q = [], [], 0, len(cmd), None
    while i < n:
        c = cmd[i]
        if q == "'":
            out.append(c)
            q = None if c == "'" else q
            i += 1
        elif c == "\\" and i + 1 < n:
            if not q and cmd[i + 1] == "\n":
                i += 2
            else:
                out.append(cmd[i:i + 2])
                i += 2
        elif q == '"' and c == '"':
            out.append(c)
            q = None
            i += 1
        elif not q and c in "'\"":
            out.append(c)
            q = c
            i += 1
        elif not q and c == "$" and i + 1 < n and cmd[i + 1] in "'\"":
            out.append(cmd[i + 1])
            q = cmd[i + 1]
            i += 2
        elif q != "'" and (c == "`" or cmd.startswith("$(", i)):
            i, sub = _read_sub(cmd, i)
            subs.append(sub)
            out.append('""')
        elif not q and c == "\n":
            out.append(";")
            i += 1
        else:
            out.append(c)
            i += 1
    return "".join(out), subs


def _is_shell_prefix(prefix: str) -> bool:
    tail = re.split(r"(?:\$\(|[;&|()\"'`])", prefix)[-1]
    toks = _shell_tokens(tail)
    i = 0
    while i < len(toks):
        if _is_redir(toks[i]):
            i += 2
        elif toks[i].isdigit() and i + 1 < len(toks) and _is_redir(toks[i + 1]):
            i += 1
        elif (k := _skip_prefix(toks, i)) > i:
            i = k
        else:
            break
    return i < len(toks) and os.path.basename(toks[i]) in ("bash", "sh")


def _strip_heredocs(cmd: str) -> str:
    def repl(m: re.Match[str]) -> str:
        line_start = m.string.rfind("\n", 0, m.start()) + 1
        prefix = m.string[line_start:m.start()]
        if _is_shell_prefix(prefix):
            return m.group(0)
        first_line = m.group(0).split("\n", 1)[0]
        rest = re.sub(r"^<<-?\s*(['\"]?)[^\s;|&<>()'\"]+\1", "", first_line)
        rest = re.split(r"[;|&]", rest, 1)[0]
        ptoks = _shell_tokens(re.split(r"[;|&()]", prefix)[-1])
        if _skip_prefix(ptoks, 0) == len(ptoks) and _is_shell_prefix(rest):
            return m.group(0)
        return ""

    return HEREDOC_RE.sub(repl, cmd)


def _check_tokens(tokens: list[str]) -> dict:
    cmd_pos, i, n = True, 0, len(tokens)
    while i < n:
        tok = tokens[i]
        if not tok:
            i += 1
            continue
        if _is_sep(tok):
            cmd_pos = True
            i += 1
            continue
        if _is_redir(tok):
            i += 2 if i + 1 < n and not _is_sep(tokens[i + 1]) else 1
            continue
        if cmd_pos:
            k = _skip_prefix(tokens, i)
            if k > i:
                limit = min(k, n)
                for j in range(i, limit):
                    if os.path.basename(tokens[j]) != "env":
                        continue
                    m = j + 1
                    while m < limit and tokens[m].startswith("-") and tokens[m] != "-":
                        flag = tokens[m]
                        if flag == "--":
                            break
                        if flag == "-S":
                            if m + 1 < limit and (res := check_raw_forge_compile(tokens[m + 1])):
                                return res
                            m += 2
                        elif flag.startswith("-S") and len(flag) > 2:
                            if res := check_raw_forge_compile(flag[2:]):
                                return res
                            m += 1
                        else:
                            m += 2 if flag in _ARG_FLAGS.get("env", ()) else 1
                i = k
                continue
            base = os.path.basename(tok)
            if base in ("bash", "sh"):
                j, has_c = i + 1, False
                while j < n and tokens[j].startswith("-") and tokens[j] != "-":
                    flag = tokens[j]
                    if flag == "--":
                        j += 1
                        break
                    if flag in ("-o", "-O", "--rcfile", "--init-file") or (
                        not flag.startswith("--") and flag[1:].endswith(("o", "O"))
                    ):
                        j += 2
                        continue
                    has_c = has_c or (not flag.startswith("--") and "c" in flag[1:])
                    j += 1
                if has_c and j < n and (res := check_raw_forge_compile(tokens[j])):
                    return res
            elif base == "forge":
                k = i + 1
                while k < n and _is_redir(tokens[k]):
                    k += 2 if k + 1 < n and not _is_sep(tokens[k + 1]) else 1
                sub = tokens[k] if k < n else ""
                rest = []
                for t in tokens[k + 1:]:
                    if _is_sep(t):
                        break
                    rest.append(t)
                if sub in ("build", "compile", "test") and not (sub == "test" and "--list" in rest):
                    return deny(
                        f"{REPO_LABEL}: raw `forge {sub}` is blocked to protect the incremental via_ir cache. "
                        f"Run `bash script/harness/forge-serialize.sh {sub} ...` instead."
                    )
            elif base == "eval":
                end = next((k for k in range(i + 1, n) if _is_sep(tokens[k])), n)
                if res := check_raw_forge_compile(" ".join(tokens[i + 1:end])):
                    return res
            cmd_pos = False
        i += 1
    return {}


def check_raw_forge_compile(cmd: str) -> dict:
    if not cmd:
        return {}
    cleaned, subs = _extract_substitutions(_strip_heredocs(cmd))
    for sub in subs:
        res = check_raw_forge_compile(sub)
        if res:
            return res
    return _check_tokens(_shell_tokens(cleaned))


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
        ("block raw forge compile", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge compile"}}}, "deny"),
        ("block FOO=1 forge compile", {"toolCall": {"name": "run_command", "args": {"CommandLine": "FOO=1 forge compile"}}}, "deny"),
        ("block raw forge test", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge test --match-path test/a.t.sol"}}}, "deny"),
        ("block chained raw forge test", {"toolCall": {"name": "run_command", "args": {"CommandLine": "echo hi && forge test --match-path test/a.t.sol"}}}, "deny"),
        ("allow forge-serialize build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash script/harness/forge-serialize.sh build"}}}, "allow"),
        ("allow forge fmt", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge fmt --check"}}}, "allow"),
        ("allow forge lint", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge lint"}}}, "allow"),
        ("allow forge config", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge config"}}}, "allow"),
        ("allow forge test --list", {"toolCall": {"name": "run_command", "args": {"CommandLine": "forge test --list --match-path test/a.t.sol"}}}, "allow"),
        ("allow quoted git commit message", {"toolCall": {"name": "run_command", "args": {"CommandLine": 'git commit -m "fix; forge build"'}}}, "allow"),
        ("allow quoted git commit message with bash -c", {"toolCall": {"name": "run_command", "args": {"CommandLine": "git commit -m \"note: bash -c 'forge build'\""}}}, "allow"),
        ("allow echo bash -c", {"toolCall": {"name": "run_command", "args": {"CommandLine": "echo bash -c 'forge build'"}}}, "allow"),
        ("allow quoted $(date)", {"toolCall": {"name": "run_command", "args": {"CommandLine": 'echo "$(date)"'}}}, "allow"),
        ("allow heredoc commit message", {"toolCall": {"name": "run_command", "args": {"CommandLine": "git commit -m \"$(cat <<'EOF'\nfix; forge build\nEOF\n)\""}}}, "allow"),
        ("block env raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "env FOO=1 forge build"}}}, "deny"),
        ("block quoted env raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": 'FOO="a b" forge build'}}}, "deny"),
        ("block nested env raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "FOO=1 env bar=2 forge build"}}}, "deny"),
        ("block subshell raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "(forge build)"}}}, "deny"),
        ("block path raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "/home/x/forge build"}}}, "deny"),
        ("block quoted path raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": '"/usr/bin/forge" build'}}}, "deny"),
        ("block single-quoted argv0 raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "'forge' build"}}}, "deny"),
        ("block escaped argv0 raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": r"f\orge build"}}}, "deny"),
        ("block bash -c raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash -c 'forge build'"}}}, "deny"),
        ("block sh -c raw forge compile", {"toolCall": {"name": "run_command", "args": {"CommandLine": 'sh -c "forge compile"'}}}, "deny"),
        ("block bash -lc raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash -lc 'forge build'"}}}, "deny"),
        ("block nested bash -c raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash -c 'bash -c \"forge build\"'"}}}, "deny"),
        ("allow bash -c forge test --list", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash -c 'forge test --list'"}}}, "allow"),
        ("block double-quoted command substitution", {"toolCall": {"name": "run_command", "args": {"CommandLine": 'echo "$(forge build)"'}}}, "deny"),
        ("block double-quoted backtick substitution", {"toolCall": {"name": "run_command", "args": {"CommandLine": "echo \"`forge build`\""}}}, "deny"),
        ("block sudo raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "sudo forge build"}}}, "deny"),
        ("block command raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "command forge build"}}}, "deny"),
        ("block unquoted $(forge compile)", {"toolCall": {"name": "run_command", "args": {"CommandLine": "true $(forge compile)"}}}, "deny"),
        ("block bash -o pipefail -c raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash -o pipefail -c 'forge build'"}}}, "deny"),
        ("block bash -euxo pipefail -c raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash -euxo pipefail -c 'forge build'"}}}, "deny"),
        ("block bash --rcfile -c raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash --rcfile /tmp/x -c 'forge build'"}}}, "deny"),
        ("block bash --init-file -c raw forge compile", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash --init-file /tmp/x -c 'forge compile'"}}}, "deny"),
        ("allow bash -o pipefail -c forge test --list", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash -o pipefail -c 'forge test --list'"}}}, "allow"),
        ("block bash heredoc raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash <<'EOF'\nforge build\nEOF"}}}, "deny"),
        ("block bash -s heredoc raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "bash -s <<'EOF'\nforge build\nEOF"}}}, "deny"),
        ("block redirect-first bash heredoc raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "<<'EOF' bash\nforge build\nEOF"}}}, "deny"),
        ("allow plain heredoc raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "cat <<'EOF'\nforge build\nEOF"}}}, "allow"),
        ("block env -S quoted raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "env -S 'forge build'"}}}, "deny"),
        ("block env -S double-quoted raw forge compile", {"toolCall": {"name": "run_command", "args": {"CommandLine": 'env -S "forge compile"'}}}, "deny"),
        ("block env -S nested bash -c raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "env -S 'bash -c \"forge build\"'"}}}, "deny"),
        ("allow echo env -S raw forge build", {"toolCall": {"name": "run_command", "args": {"CommandLine": "echo env -S 'forge build'"}}}, "allow"),
    ]
    if GLOBAL_GUARD.is_file():
        cases.extend([
            ("allow git push", {"toolCall": {"name": "run_command", "args": {"CommandLine": "git push origin main"}}}, "allow"),
            ("allow $(git push)", {"toolCall": {"name": "run_command", "args": {"CommandLine": "echo $(git push)"}}}, "allow"),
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
