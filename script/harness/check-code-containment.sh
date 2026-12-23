#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'EOF'
Usage: bash ./script/harness/check-code-containment.sh [--json] [--root <dir>]

Scans repository files matched by path_patterns for content matching forbidden_patterns,
using the path_patterns and forbidden_patterns configured in
.harness/policy.json orchestration_rules.code_containment.
EOF
}

json_output=0
root_arg=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --json)
            json_output=1
            shift
            ;;
        --root)
            if [ "$#" -lt 2 ]; then
                usage
                exit 2
            fi
            root_arg="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage
            echo "[code-containment] ERROR: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
default_root="$(cd "$script_dir/../.." && pwd)"
root="${root_arg:-$default_root}"

if [ ! -d "$root" ]; then
    echo "[code-containment] ERROR: root directory does not exist: $root" >&2
    exit 2
fi
root="$(cd "$root" && pwd)"

CODE_CONTAINMENT_ROOT="$root" \
CODE_CONTAINMENT_JSON="$json_output" \
node <<'EOF'
'use strict';

const fs = require('fs');
const path = require('path');

function failConfig(message) {
  console.error('[code-containment] ERROR: ' + message);
  process.exit(2);
}

process.on('uncaughtException', (err) => {
  console.error('[code-containment] ERROR: ' + (err && err.message ? err.message : String(err)));
  process.exit(2);
});

const root = process.env.CODE_CONTAINMENT_ROOT;
const rootReal = (() => {
  try {
    return fs.realpathSync(root);
  } catch (_err) {
    failConfig('unable to resolve root directory: ' + root);
  }
})();
const jsonOutput = process.env.CODE_CONTAINMENT_JSON === '1';

function toPosix(value) {
  return value.split(path.sep).join('/');
}

function compareStrings(a, b) {
  return a < b ? -1 : a > b ? 1 : 0;
}

function isWithinRootReal(candidate) {
  return candidate === rootReal || candidate.startsWith(rootReal + path.sep);
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function statMaybe(filePath, context) {
  try {
    return fs.statSync(filePath);
  } catch (err) {
    if (err && err.code === 'ENOENT') return null;
    failConfig('unable to access ' + context + ': ' + filePath + ' (' + (err && err.message ? err.message : String(err)) + ')');
  }
}

function readFileStrict(filePath, context) {
  try {
    return fs.readFileSync(filePath, 'utf8');
  } catch (err) {
    failConfig('unable to read ' + context + ': ' + filePath + ' (' + (err && err.message ? err.message : String(err)) + ')');
  }
}

function loadPolicyConfig() {
  const policyPath = path.join(root, '.harness/policy.json');
  const st = statMaybe(policyPath, 'policy file');
  if (!st) {
    failConfig('policy file does not exist: ' + policyPath);
  }
  if (!st.isFile()) {
    failConfig('policy path is not a file: ' + policyPath);
  }
  const raw = readFileStrict(policyPath, 'policy file');
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch (_err) {
    failConfig('invalid policy JSON: ' + policyPath);
  }
  if (!isPlainObject(parsed)) {
    failConfig('invalid policy JSON (expected object): ' + policyPath);
  }
  const rules = parsed.orchestration_rules;
  if (!isPlainObject(rules)) {
    failConfig('missing or invalid orchestration_rules in policy');
  }
  const containment = rules.code_containment;
  if (containment === undefined) {
    failConfig('missing orchestration_rules.code_containment in policy');
  }
  if (!isPlainObject(containment)) {
    failConfig('invalid orchestration_rules.code_containment in policy');
  }
  const readPatterns = (key) => {
    const value = containment[key];
    if (!Array.isArray(value)) {
      failConfig('orchestration_rules.code_containment.' + key + ' must be an array');
    }
    for (const entry of value) {
      if (typeof entry !== 'string') {
        failConfig('orchestration_rules.code_containment.' + key + ' entries must be strings');
      }
    }
    return value.slice();
  };
  const pathPatternSources = readPatterns('path_patterns');
  const forbiddenPatternSources = readPatterns('forbidden_patterns');

  let pathPatterns;
  try {
    pathPatterns = pathPatternSources.map((source) => new RegExp(source));
  } catch (err) {
    failConfig('invalid path_patterns regex: ' + (err && err.message ? err.message : String(err)));
  }
  let forbiddenPatterns;
  try {
    forbiddenPatterns = forbiddenPatternSources.map((source) => new RegExp(source, 'g'));
  } catch (err) {
    failConfig('invalid forbidden_patterns regex: ' + (err && err.message ? err.message : String(err)));
  }
  return { pathPatterns, forbiddenPatterns };
}

const config = loadPolicyConfig();
const pathPatterns = config.pathPatterns;
const forbiddenPatterns = config.forbiddenPatterns;

function matchesPathPattern(relPath) {
  return pathPatterns.some((regex) => {
    regex.lastIndex = 0;
    return regex.test(relPath);
  });
}

const violations = [];
const collected = [];

function collectEscapingSymlink(rel, isDirectory) {
  if (!isDirectory && !matchesPathPattern(rel)) return;
  violations.push({
    file: rel,
    rule: 'path_escape',
    message: 'symbolic link escapes repository root',
  });
}

function walk(absDir, relDir, ancestors) {
  let realDir;
  try {
    realDir = fs.realpathSync(absDir);
  } catch (err) {
    failConfig('unable to resolve directory: ' + (relDir || '.') + ' (' + (err && err.message ? err.message : String(err)) + ')');
  }
  if (!isWithinRootReal(realDir)) {
    if (relDir) {
      violations.push({ file: relDir, rule: 'path_escape', message: 'directory escapes repository root' });
    } else {
      failConfig('root directory escapes itself: ' + root);
    }
    return;
  }
  if (ancestors.has(realDir)) return;
  ancestors.add(realDir);

  let entries;
  try {
    entries = fs.readdirSync(absDir, { withFileTypes: true });
  } catch (err) {
    failConfig('unable to traverse directory: ' + (relDir || '.') + ' (' + (err && err.message ? err.message : String(err)) + ')');
  }
  entries.sort((a, b) => compareStrings(a.name, b.name));

  for (const entry of entries) {
    const rel = relDir ? relDir + '/' + entry.name : entry.name;
    const full = path.join(absDir, entry.name);

    if (entry.isSymbolicLink()) {
      let real;
      let broken = false;
      try {
        real = fs.realpathSync(full);
      } catch (_err) {
        broken = true;
      }
      if (broken) {
        if (matchesPathPattern(rel)) {
          failConfig('unable to resolve symbolic link matching path_patterns: ' + rel);
        }
        continue;
      }
      if (!isWithinRootReal(real)) {
        let targetIsDir = false;
        try {
          targetIsDir = fs.statSync(full).isDirectory();
        } catch (_err) {
          targetIsDir = false;
        }
        collectEscapingSymlink(rel, targetIsDir);
        continue;
      }
      let st;
      try {
        st = fs.statSync(full);
      } catch (err) {
        if (matchesPathPattern(rel)) {
          failConfig('unable to access matched path: ' + rel + ' (' + (err && err.message ? err.message : String(err)) + ')');
        }
        continue;
      }
      if (st.isDirectory()) {
        walk(full, rel, ancestors);
      } else if (st.isFile() && matchesPathPattern(rel)) {
        collected.push({ rel, full });
      }
      continue;
    }

    if (entry.isDirectory()) {
      walk(full, rel, ancestors);
      continue;
    }
    if (entry.isFile() && matchesPathPattern(rel)) {
      collected.push({ rel, full });
    }
  }

  ancestors.delete(realDir);
}

walk(root, '', new Set());

const uniqueCollected = [];
const seenRel = new Set();
for (const item of collected) {
  if (!seenRel.has(item.rel)) {
    seenRel.add(item.rel);
    uniqueCollected.push(item);
  }
}
uniqueCollected.sort((a, b) => compareStrings(a.rel, b.rel));

for (const item of uniqueCollected) {
  const real = (() => {
    try {
      return fs.realpathSync(item.full);
    } catch (err) {
      failConfig('unable to resolve matched file: ' + item.rel + ' (' + (err && err.message ? err.message : String(err)) + ')');
    }
  })();
  if (!isWithinRootReal(real)) {
    violations.push({ file: item.rel, rule: 'path_escape', message: 'matched file escapes repository root' });
    continue;
  }
  const text = readFileStrict(item.full, 'matched file');
  let lines = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  if (lines.length > 0 && lines[lines.length - 1] === '') lines.pop();
  for (let lineIndex = 0; lineIndex < lines.length; lineIndex += 1) {
    const line = lines[lineIndex];
    for (const regex of forbiddenPatterns) {
      regex.lastIndex = 0;
      let match;
      while ((match = regex.exec(line)) !== null) {
        violations.push({
          file: item.rel,
          line: lineIndex + 1,
          pattern: regex.source,
        });
        if (match[0].length === 0) {
          regex.lastIndex += 1;
        }
      }
    }
  }
}

violations.sort((a, b) => {
  const fileCompare = compareStrings(a.file, b.file);
  if (fileCompare !== 0) return fileCompare;
  const lineA = typeof a.line === 'number' ? a.line : 0;
  const lineB = typeof b.line === 'number' ? b.line : 0;
  if (lineA !== lineB) return lineA - lineB;
  const keyA = (a.pattern || a.rule || '') + '\0' + (a.message || '');
  const keyB = (b.pattern || b.rule || '') + '\0' + (b.message || '');
  return compareStrings(keyA, keyB);
});

const summary = {
  ok: violations.length === 0,
  checked_files: uniqueCollected.length,
  violations,
};

if (jsonOutput) {
  process.stdout.write(JSON.stringify(summary) + '\n');
} else if (summary.ok) {
  process.stdout.write('code containment ok: checked_files=' + summary.checked_files + '\n');
} else {
  for (const violation of violations) {
    if (violation.rule === 'path_escape') {
      console.error(violation.file + ' [path_escape] ' + violation.message);
    } else {
      console.error(violation.file + ':' + violation.line + ' matches forbidden pattern ' + violation.pattern);
    }
  }
  process.stdout.write(
    'code containment failed: violations=' + violations.length + ' checked_files=' + summary.checked_files + '\n'
  );
}

process.exit(summary.ok ? 0 : 1);
EOF
