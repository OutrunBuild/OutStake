#!/usr/bin/env bash
set -euo pipefail

# Mechanical enforcement for repository prose/documentation/test invariants:
#   1. doc-line-number-citation   — docs/ (excluding review/audits/superpowers/prompts/LESSONS.md)
#                                   must not cite Solidity line numbers (File.sol:123); use File.sol::symbol.
#   2. superpowers-doc-ref        — product docs and README.md must not cite docs/superpowers/.
#   3. audit-review-containment   — Solidity files (src/script/test) and every scanned doc (including
#                                   Product Truth docs, README.md, specs, traceability, verification,
#                                   and ADRs; excluding LESSONS.md and review/audits/superpowers/prompts)
#                                   must not cite docs/audits, docs/review, or audit finding IDs
#                                   (F-/M-/H-/L-/C- with two or three digits).
#   4. test-upgradeable-inheritance — test contracts must not inherit concrete upgradeable src/ contracts,
#                                   and may inherit abstract upgradeable src/ contracts only under */mocks/*.
#   5. runtime-traceability-sync  — every .harness/runtime/*.md file must be listed in docs/TRACEABILITY.md.
#
# Usage: bash script/harness/check-prose-invariants.sh [--root DIR] [--json]
# Exit: 0 = ok, 1 = violations found, 2 = usage/setup error.

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
target_root="$repo_root"
json_output=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --root)
            [ "$#" -ge 2 ] || { echo "check-prose-invariants: --root needs a directory" >&2; exit 2; }
            target_root="$2"
            shift 2
            ;;
        --json)
            json_output=1
            shift
            ;;
        -h|--help)
            sed -n '3,18p' "$0"
            exit 0
            ;;
        *)
            echo "check-prose-invariants: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if [ ! -d "$target_root" ]; then
    echo "check-prose-invariants: root directory does not exist: $target_root" >&2
    exit 2
fi

command -v python3 >/dev/null 2>&1 || { echo "check-prose-invariants: python3 required" >&2; exit 2; }

python3 -I - "$target_root" "$json_output" "$repo_root" <<'PY'
import json
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]).resolve()
json_out = sys.argv[2] == "1"
violations = []


def add(rule: str, file_rel: str, message: str, line: int | None = None) -> None:
    item = {"rule": rule, "file": file_rel, "message": message}
    if line is not None:
        item["line"] = line
    violations.append(item)


def iter_non_fenced_lines(text: str):
    in_fence = False
    for idx, line in enumerate(text.splitlines(), 1):
        stripped = line.lstrip()
        if stripped.startswith("```") or stripped.startswith("~~~"):
            in_fence = not in_fence
            continue
        if not in_fence:
            yield idx, line


def rel_posix(p: pathlib.Path) -> str:
    return p.relative_to(root).as_posix()


def is_within_root(p: pathlib.Path) -> bool:
    try:
        resolved = p.resolve()
        resolved.relative_to(root)
        return True
    except Exception:
        return False


def walk_files(base: pathlib.Path, suffix: str):
    if not base.is_dir():
        return []
    found = []
    for p in sorted(base.rglob(f"*{suffix}")):
        if p.is_file() and is_within_root(p):
            found.append(p)
    return found


# 1 & 2: Doc line-number citations + docs/superpowers ban
docs_dir = root / "docs"
excluded_doc_prefixes = ("docs/review/", "docs/audits/", "docs/superpowers/", "docs/prompts/")
line_ref_re = re.compile(r"\b[A-Za-z0-9_]+\.sol:[0-9]+(?:\s*-\s*[0-9]+)?\b")
superpowers_re = re.compile(r"docs/superpowers/")
audit_ref_re = re.compile(r"docs/(?:audits|review)/|\b[FMHLC]-[0-9]{2,3}\b")

policy = root / ".harness/policy.json"
if not policy.exists() and not policy.is_symlink():
    # Standalone fixtures can omit the policy and use this checkout's defaults.
    policy = pathlib.Path(sys.argv[3]) / ".harness/policy.json"
try:
    config = json.loads(policy.read_text(encoding="utf-8"))
    roots = config["orchestration_rules"]["spec_anchors"]["product_truth_root_docs"]
    if not isinstance(roots, list) or not all(
        isinstance(doc, str) and doc.strip() and not pathlib.Path(doc).is_absolute()
        and ".." not in pathlib.Path(doc).parts and "\\" not in doc and "\0" not in doc
        for doc in roots
    ):
        raise ValueError("product_truth_root_docs must list repository-relative paths")
except (OSError, ValueError, TypeError, KeyError) as exc:
    print(f"check-prose-invariants: invalid {policy}: {exc}", file=sys.stderr)
    sys.exit(2)

product_truth_root_docs = {root / doc for doc in roots} | {root / "README.md"}
doc_candidates = walk_files(docs_dir, ".md")
doc_candidates.extend(p for p in product_truth_root_docs if p.is_file() and is_within_root(p))

for p in sorted(set(doc_candidates)):
    rel = rel_posix(p)
    if p not in product_truth_root_docs and rel.startswith(excluded_doc_prefixes):
        continue
    text = p.read_text(encoding="utf-8", errors="replace")
    check_line_ref = rel.startswith("docs/") and rel != "docs/LESSONS.md"
    check_audit_ref = rel != "docs/LESSONS.md"
    for lineno, line in iter_non_fenced_lines(text):
        if check_line_ref and line_ref_re.search(line):
            add(
                "doc-line-number-citation",
                rel,
                f"cite symbols (File.sol::symbol) instead of line numbers: {line_ref_re.search(line).group(0)}",
                lineno,
            )
        if superpowers_re.search(line):
            add(
                "superpowers-doc-ref",
                rel,
                "product docs and README.md must not reference docs/superpowers/",
                lineno,
            )
        if check_audit_ref and (match := audit_ref_re.search(line)):
            add(
                "audit-review-containment",
                rel,
                f"non-audit doc must not reference audit/review path or finding ID: {match.group(0)}",
                lineno,
            )

# 3: Audit/review reference & finding ID containment in Solidity files
for sub in ("src", "script", "test"):
    for p in walk_files(root / sub, ".sol"):
        rel = rel_posix(p)
        text = p.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), 1):
            m = audit_ref_re.search(line)
            if m:
                add(
                    "audit-review-containment",
                    rel,
                    f"Solidity file must not cite audit/review reference or finding ID: {m.group(0)}",
                    lineno,
                )

# 4: Test inheritance of upgradeable src/ contracts
contract_decl_re = re.compile(
    r"\b(abstract\s+)?contract\s+([\w$]+)(?:\s+layout\s+at\s+[^\n{]+?)?(?:\s+is\s+([^{]+))?\s*\{",
    re.S,
)
# Mask literals and comments together so comment markers inside strings are inert.
non_code_re = re.compile(r"""//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'""", re.S)


def contracts(path):
    code = non_code_re.sub(" ", path.read_text(encoding="utf-8", errors="replace"))
    aliases = {}
    for imports in re.findall(r"\bimport\s*\{([^}]*)\}\s*from\b", code):
        for name, alias in re.findall(r"([\w$]+)\s+as\s+([\w$]+)", imports):
            aliases[alias] = name
    for decl in contract_decl_re.finditer(code):
        parents = []
        bases = decl.group(3) or ""
        # Skip constructor arguments, including nested calls and their commas.
        while "(" in bases:
            bases, count = re.subn(r"\([^()]*\)", " ", bases)
            if not count:
                break
        for base in bases.split(","):
            match = re.match(r"\s*([\w$]+(?:\s*\.\s*[\w$]+)*)", base)
            if match:
                name = match.group(1)
                parents.append(name.split(".")[-1].strip() if "." in name else aliases.get(name, name))
        yield decl.group(2), bool(decl.group(1)), parents


# Collect local src/test contracts first so external parent names can be
# distinguished from locally defined contracts that may inherit upgradeability.
all_contract_names = set()
src_contracts = {}
for p in walk_files(root / "src", ".sol"):
    for name, is_abs, parents in contracts(p):
        src_contracts[name] = (is_abs, parents)
        all_contract_names.add(name)

test_contracts = []
for p in walk_files(root / "test", ".sol"):
    rel = rel_posix(p)
    for name, is_abs, parents in contracts(p):
        test_contracts.append((rel, name, is_abs, parents))
        all_contract_names.add(name)

local_contracts = dict(src_contracts)
for _, name, is_abs, parents in test_contracts:
    local_contracts[name] = (is_abs, parents)

external_upgradeable_parents = {"Initializable", "UUPSUpgradeable", "ERC1967Upgrade"}


def is_upgradeable_parent(parent):
    if parent in external_upgradeable_parents:
        return True
    return parent not in all_contract_names and parent.endswith("Upgradeable")


upgradeable = {
    name
    for name, (_, parents) in src_contracts.items()
    if any(is_upgradeable_parent(parent) for parent in parents)
}
changed = True
while changed:
    changed = False
    for name, (_, parents) in src_contracts.items():
        if name not in upgradeable and any(parent in upgradeable for parent in parents):
            upgradeable.add(name)
            changed = True

up_concrete = {name for name in upgradeable if not src_contracts[name][0]}
up_abstract = {name for name in upgradeable if src_contracts[name][0]}


def local_ancestors(parents):
    seen = set()
    stack = list(parents)
    while stack:
        parent = stack.pop()
        if parent in seen:
            continue
        seen.add(parent)
        definition = local_contracts.get(parent)
        if definition is not None:
            stack.extend(definition[1])
    return seen


if up_concrete or up_abstract:
    for rel, tname, _, parents in test_contracts:
        in_mocks = "/mocks/" in f"/{rel}"
        ancestors = local_ancestors(parents)
        concrete_hits = sorted(ancestors & up_concrete)
        abstract_hits = sorted(ancestors & up_abstract)
        if concrete_hits:
            add(
                "test-upgradeable-inheritance",
                rel,
                f"test contract {tname} inherits concrete upgradeable contract {concrete_hits[0]}",
            )
        elif abstract_hits and not in_mocks:
            add(
                "test-upgradeable-inheritance",
                rel,
                f"test contract {tname} outside mocks/ inherits abstract upgradeable contract {abstract_hits[0]}",
            )

# 5: .harness/runtime/*.md registration in docs/TRACEABILITY.md
runtime_dir = root / ".harness" / "runtime"
traceability_path = root / "docs" / "TRACEABILITY.md"
if runtime_dir.is_dir():
    trace_text = ""
    if traceability_path.is_file() and is_within_root(traceability_path):
        trace_text = traceability_path.read_text(encoding="utf-8", errors="replace")
    for p in sorted(runtime_dir.glob("*.md")):
        if not p.is_file() or not is_within_root(p):
            continue
        rel = rel_posix(p)
        if not re.search(rf"(?:^|[\s`\[(<|]){re.escape(rel)}(?=$|[\s`\])>|,;]|\.(?:\s|$))", trace_text):
            add(
                "runtime-traceability-sync",
                rel,
                f"runtime doc {rel} is not registered in docs/TRACEABILITY.md",
            )

violations.sort(key=lambda v: (v["file"], v.get("line", 0), v["rule"], v["message"]))
summary = {"ok": len(violations) == 0, "violations": violations}

if json_out:
    print(json.dumps(summary))
elif summary["ok"]:
    print("check-prose-invariants: OK")
else:
    for v in violations:
        loc = f"{v['file']}:{v['line']}" if "line" in v else v["file"]
        print(f"{loc} [{v['rule']}] {v['message']}", file=sys.stderr)
    print(f"check-prose-invariants: FAILED ({len(violations)} violation(s))")

sys.exit(0 if summary["ok"] else 1)
PY
