#!/usr/bin/env bash
set -euo pipefail

# Mechanical enforcement for repository prose/documentation/test invariants:
#   1. doc-line-number-citation   — docs/ (excluding review/audits/superpowers/prompts/LESSONS.md)
#                                   must not cite Solidity line numbers (File.sol:123); use File.sol::symbol.
#   2. superpowers-doc-ref        — product docs and README.md must not cite docs/superpowers/.
#   3. audit-review-containment   — Solidity files (src/script/test) must not cite docs/audits,
#                                   docs/review, or audit finding IDs (F-007, M-03, L-001, H-01, C-01);
#                                   Product Truth docs and README.md must not cite docs/audits or docs/review.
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
            sed -n '3,16p' "$0"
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

python3 -I - "$target_root" "$json_output" <<'PY'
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


def strip_sol_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//[^\n]*", "", text)
    return text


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
audit_doc_ref_re = re.compile(r"\bdocs/(?:audits|review)/")

product_truth_root_docs = {
    "docs/ARCHITECTURE.md",
    "docs/GLOSSARY.md",
    "docs/implementation-map.md",
    "docs/deployment.md",
    "README.md",
}

doc_candidates = walk_files(docs_dir, ".md")
readme_path = root / "README.md"
if readme_path.is_file() and is_within_root(readme_path):
    doc_candidates.append(readme_path)

for p in sorted(set(doc_candidates)):
    rel = rel_posix(p)
    if any(rel.startswith(pref) for pref in excluded_doc_prefixes):
        continue
    text = p.read_text(encoding="utf-8", errors="replace")
    check_line_ref = rel.startswith("docs/") and rel != "docs/LESSONS.md"
    check_audit_ref = rel.startswith("docs/spec/") or rel in product_truth_root_docs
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
        if check_audit_ref and audit_doc_ref_re.search(line):
            add(
                "audit-review-containment",
                rel,
                f"product truth doc must not reference {audit_doc_ref_re.search(line).group(0)}",
                lineno,
            )

# 3: Audit/review reference & finding ID containment in Solidity files
sol_audit_re = re.compile(r"docs/(?:audits|review)/|\b(?:F|M|H|L|C)-[0-9]{2,3}\b")
for sub in ("src", "script", "test"):
    for p in walk_files(root / sub, ".sol"):
        rel = rel_posix(p)
        text = p.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), 1):
            m = sol_audit_re.search(line)
            if m:
                add(
                    "audit-review-containment",
                    rel,
                    f"Solidity file must not cite audit/review reference or finding ID: {m.group(0)}",
                    lineno,
                )

# 4: Test inheritance of upgradeable src/ contracts
contract_decl_re = re.compile(
    r"\b(abstract\s+)?contract\s+(\w+)(?:\s+layout\s+at\s+[^\n{]+?)?(?:\s+is\s+([^{]+))?\{",
    re.S,
)
src_contracts: dict[str, tuple[bool, list[str]]] = {}
for p in walk_files(root / "src", ".sol"):
    cleaned = strip_sol_comments(p.read_text(encoding="utf-8", errors="replace"))
    for m in contract_decl_re.finditer(cleaned):
        is_abs = bool(m.group(1))
        name = m.group(2)
        parents = [
            part.strip().split("(")[0].strip()
            for part in (m.group(3) or "").split(",")
            if part.strip()
        ]
        src_contracts[name] = (is_abs, parents)

upgradeable = {
    name
    for name, (_, parents) in src_contracts.items()
    if "Upgradeable" in name
    or any(
        "Upgradeable" in par or par == "Initializable" or "UUPSUpgradeable" in par
        for par in parents
    )
}
changed = True
while changed:
    changed = False
    for name, (_, parents) in src_contracts.items():
        if name not in upgradeable and any(par in upgradeable for par in parents):
            upgradeable.add(name)
            changed = True

up_concrete = {n for n in upgradeable if not src_contracts[n][0]}
up_abstract = {n for n in upgradeable if src_contracts[n][0]}

if up_concrete or up_abstract:
    for p in walk_files(root / "test", ".sol"):
        rel = rel_posix(p)
        in_mocks = "/mocks/" in f"/{rel}"
        cleaned = strip_sol_comments(p.read_text(encoding="utf-8", errors="replace"))
        for m in contract_decl_re.finditer(cleaned):
            tname = m.group(2)
            parents = [
                part.strip().split("(")[0].strip()
                for part in (m.group(3) or "").split(",")
                if part.strip()
            ]
            for par in parents:
                if par in up_concrete:
                    add(
                        "test-upgradeable-inheritance",
                        rel,
                        f"test contract {tname} inherits concrete upgradeable contract {par}",
                    )
                elif par in up_abstract and not in_mocks:
                    add(
                        "test-upgradeable-inheritance",
                        rel,
                        f"test contract {tname} outside mocks/ inherits abstract upgradeable contract {par}",
                    )

# 5: .harness/runtime/*.md registration in docs/TRACEABILITY.md
runtime_dir = root / ".harness" / "runtime"
traceability_path = root / "docs" / "TRACEABILITY.md"
if runtime_dir.is_dir() and traceability_path.is_file():
    trace_text = traceability_path.read_text(encoding="utf-8", errors="replace")
    for p in sorted(runtime_dir.glob("*.md")):
        if not p.is_file() or not is_within_root(p):
            continue
        rel = rel_posix(p)
        if rel not in trace_text:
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
