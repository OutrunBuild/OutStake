#!/usr/bin/env bash
set -euo pipefail

python3 -I - "$(dirname "$0")/check-prose-invariants.sh" <<'PY'
import json
import subprocess
import sys
import tempfile
from pathlib import Path

failures = []

def check(name, files, expected=(), status=None):
    with tempfile.TemporaryDirectory() as tmp:
        for path, content in files.items():
            target = Path(tmp, path)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")
        result = subprocess.run(["bash", sys.argv[1], "--root", tmp, "--json"],
                                capture_output=True, text=True)
        if status is None:
            status = int(bool(expected))
        if result.returncode == status:
            if status == 2 and "policy.json" in result.stderr:
                return
            if status != 2:
                report = json.loads(result.stdout)
                actual = sorted((v["rule"], v["file"]) for v in report["violations"])
                if actual == sorted(expected) and report["ok"] == (not expected):
                    return
        failures.append(f"{name}: exit {result.returncode} {result.stdout}{result.stderr}")

policy = ".harness/policy.json"
containment = "audit-review-containment"
check("policy roots replace old roots", {
    policy: json.dumps({"orchestration_rules": {"spec_anchors": {
        "product_truth_root_docs": ["PRODUCT.md"]}}}),
    "PRODUCT.md": "docs/review/report.md", "UNLISTED.md": "M-03",
}, [(containment, "PRODUCT.md")])
for invalid in ("{", "{}", '{"orchestration_rules":{"spec_anchors":{"product_truth_root_docs":[42]}}}'):
    check("invalid policy", {policy: invalid}, status=2)
for path in ("docs/spec/x.md", "README.md"):
    check("finding ID", {path: "M-03"}, [(containment, path)])
check("root outside docs", {policy: json.dumps({"orchestration_rules": {"spec_anchors": {
    "product_truth_root_docs": ["PRODUCT.md"]}}}), "PRODUCT.md": "M-03"}, [(containment, "PRODUCT.md")])
check("non-product", {"docs/other.md": "M-03", "docs/spec/x.md": "M-03x"}, [(containment, "docs/other.md")])
for path in ("docs/TRACEABILITY.md", "docs/VERIFICATION.md", "docs/adr/0001.md"):
    for ref in ("F-007", "M-03", "H-01"):
        check(f"audit ref {ref} in {path}", {path: ref}, [(containment, path)])
check("lessons IDs allowed", {"docs/LESSONS.md": "L-001\nL-002"})
check("prompts skipped", {"docs/prompts/foo.md": "F-007 M-03"})
check("finding ID prefix boundary", {"docs/TRACEABILITY.md": "M-03x"})

runtime = ".harness/runtime/a.md"
trace = "docs/TRACEABILITY.md"
missing = [("runtime-traceability-sync", runtime)]
check("missing trace", {runtime: ""}, missing)
for entry in (runtime + ".bak", "other/" + runtime, runtime + "x", runtime + "@old"):
    check("partial registration", {runtime: "", trace: entry}, missing)
for entry in (f"`{runtime}`", f"[guide]({runtime})", runtime):
    check("exact registration", {runtime: "", trace: entry})

src = {"src/S.sol": '''import {Initializable as Init} from "lib.sol";
abstract contract Base is Init {} contract Child is Base {} contract DirectUpgradeable is Initializable {}'''}
rule = "test-upgradeable-inheritance"
for prefix, parent in [('', 'Child'), ('import {DirectUpgradeable as D} from "src/S.sol";', 'D'),
                       ('import * as S from "src/S.sol";', 'S . DirectUpgradeable'),
                       ('import "src/S.sol" as S;', 'S.Child')]:
    path = "test/mocks/T.sol"
    check(parent, {**src, path: prefix + ' contract T is Other(1, 2), ' + parent + ' {}'}, [(rule, path)])
for path in ("test/T.sol", "test/mocks/T.sol"):
    check("abstract", {**src, path: 'import {Base as B} from "src/S.sol"; contract T is B {}'},
          [] if "mocks" in path else [(rule, path)])
check("non-code", {**src, "test/T.sol": '''// contract A is DirectUpgradeable {}
/* contract B is DirectUpgradeable {} */
string constant s = "contract C is DirectUpgradeable {}";
contract Safe is Other(1, DirectUpgradeable) {}'''})
check("fake upgradeable name", {
    "src/S.sol": "contract FakeUpgradeable {}",
    "test/T.sol": "contract T is FakeUpgradeable {}",
})
check("transitive abstract via mock", {
    **src,
    "test/mocks/Harness.sol": 'import {Base} from "src/S.sol"; contract Harness is Base {}',
    "test/T.sol": 'import {Harness} from "test/mocks/Harness.sol"; contract T is Harness {}',
    "test/mocks/T.sol": 'import {Harness} from "test/mocks/Harness.sol"; contract TMock is Harness {}',
}, [(rule, "test/T.sol")])
check("transitive concrete via mock", {
    **src,
    "test/mocks/Harness.sol": 'import {Child} from "src/S.sol"; contract Harness is Child {}',
    "test/mocks/T.sol": 'import {Harness} from "test/mocks/Harness.sol"; contract TMock is Harness, Base {}',
}, [(rule, "test/mocks/Harness.sol"), (rule, "test/mocks/T.sol")])
if failures:
    sys.exit("".join(failures))
print("test-prose-invariants: OK")
PY
