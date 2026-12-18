#!/usr/bin/env bash
set -euo pipefail

# Verify the three project agent trees under a checkout carry the same role
# file set and the same role body (from the `## Role` section onward):
#   .claude/agents/<name>.md
#   .codex/agents/<name>.toml   (`developer_instructions = """..."""`)
#   .zcode/agents/<name>.md
#
# The rule body text after `## Role` is the single source that must be
# replicated across all three tool trees in the same change. Frontmatter and
# tool metadata stay tree-specific.
#
# Usage: bash script/harness/check-agent-role-sync.sh [--root DIR]
# Exit: 0 = in sync, 1 = drift/missing tree, 2 = usage/setup error.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
target_root="$repo_root"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --root)
            [ "$#" -ge 2 ] || { echo "check-agent-role-sync: --root needs a directory" >&2; exit 2; }
            target_root="$2"; shift 2 ;;
        *)
            echo "check-agent-role-sync: unknown argument: $1" >&2
            exit 2 ;;
    esac
done

command -v python3 >/dev/null 2>&1 || { echo "check-agent-role-sync: python3 required" >&2; exit 2; }

python3 -I - "$target_root" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
trees = {
    'claude': (root / '.claude' / 'agents', '.md'),
    'codex': (root / '.codex' / 'agents', '.toml'),
    'zcode': (root / '.zcode' / 'agents', '.md'),
}

def names(tree):
    d, ext = trees[tree]
    if not d.is_dir():
        return None
    return {p.name[:-len(ext)] for p in d.iterdir() if p.is_file() and p.name.endswith(ext)}

sets = {tree: names(tree) for tree in trees}
missing_trees = [tree for tree, s in sets.items() if s is None]
if missing_trees:
    print(f"check-agent-role-sync: {'/'.join(root.name.split())}: missing agent tree(s): {', '.join(missing_trees)}", file=sys.stderr)
    sys.exit(1)

base = sets['claude']
ok = True
for tree in ('codex', 'zcode'):
    if sets[tree] != base:
        ok = False
        only_base = sorted(base - sets[tree])
        only_tree = sorted(sets[tree] - base)
        print(f"check-agent-role-sync: role file set differs between .claude/agents and .{tree}/agents", file=sys.stderr)
        if only_base:
            print(f"  missing in .{tree}/agents: {', '.join(only_base)}", file=sys.stderr)
        if only_tree:
            print(f"  extra in .{tree}/agents: {', '.join(only_tree)}", file=sys.stderr)

def role_body(path):
    text = path.read_text(encoding='utf-8')
    if path.suffix == '.toml':
        m = re.search(r'developer_instructions\s*=\s*"""(.*?)"""', text, re.S)
        if not m:
            return None
        text = m.group(1)
    i = text.find('## Role')
    if i < 0:
        return None
    return text[i:].replace('\r\n', '\n').rstrip() + '\n'

for name in sorted(base):
    bodies = {}
    for tree, (d, ext) in trees.items():
        p = d / (name + ext)
        if not p.exists():
            continue
        body = role_body(p)
        if body is None:
            print(f"check-agent-role-sync: {p.relative_to(root)} has no ## Role section", file=sys.stderr)
            ok = False
            continue
        bodies[tree] = (p, body)
    if len(bodies) < 3:
        continue
    anchor_path, anchor = bodies['claude']
    for tree in ('codex', 'zcode'):
        p, body = bodies[tree]
        if body != anchor:
            ok = False
            print(
                f"check-agent-role-sync: role body drift for {name}: "
                f"{anchor_path.relative_to(root)} vs {p.relative_to(root)}",
                file=sys.stderr,
            )
            a_lines = anchor.splitlines()
            b_lines = body.splitlines()
            for i in range(max(len(a_lines), len(b_lines))):
                al = a_lines[i] if i < len(a_lines) else '<EOF>'
                bl = b_lines[i] if i < len(b_lines) else '<EOF>'
                if al != bl:
                    print(f"  first differing line {i + 1}:", file=sys.stderr)
                    print(f"    claude: {al}", file=sys.stderr)
                    print(f"    {tree}: {bl}", file=sys.stderr)
                    break

if not ok:
    sys.exit(1)
print(f"check-agent-role-sync: OK ({len(base)} roles x 3 trees)")
PY
