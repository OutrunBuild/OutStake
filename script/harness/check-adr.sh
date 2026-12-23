#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'EOF'
Usage: bash ./script/harness/check-adr.sh [--json] [--root <dir>]

Lightweight ADR validator (Nygard/MADR style):
  - Filenames match NNNN-lowercase-kebab.md with no duplicate numbers (gaps allowed).
  - No symlinks escaping the repository root.
  - Each ADR has an H1 heading (# ...) and non-empty ## Context, ## Decision, ## Consequences.
  - If status is declared (YAML frontmatter or "- Status: ..."), it must be a known status.

Deliberately NOT enforced so ADRs stay readable and decision-driven:
  - ADRs may reference source files, scripts, paths, and symbols (open-source code
    containment stays one-way via check-code-containment.sh).
  - Contiguous numbering, README table mirroring, and strict frontmatter keys are not enforced.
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
            echo "[check-adr] ERROR: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
default_root="$(cd "$script_dir/../.." && pwd)"
root="${root_arg:-$default_root}"

if [ ! -d "$root" ]; then
    echo "[check-adr] ERROR: root directory does not exist: $root" >&2
    exit 2
fi
root="$(cd "$root" && pwd)"

CHECK_ADR_ROOT="$root" \
CHECK_ADR_JSON="$json_output" \
node <<'EOF'
'use strict';

const fs = require('fs');
const path = require('path');

function failConfig(message) {
  console.error('[check-adr] ERROR: ' + message);
  process.exit(2);
}

process.on('uncaughtException', (err) => {
  failConfig(err && err.message ? err.message : String(err));
});

const root = process.env.CHECK_ADR_ROOT;
const rootReal = fs.realpathSync(root);
const jsonOutput = process.env.CHECK_ADR_JSON === '1';

const STATUSES = new Set(['proposed', 'accepted', 'rejected', 'superseded', 'deprecated']);
const REQUIRED_SECTIONS = ['Context', 'Decision', 'Consequences'];
const ADR_NAME_RE = /^(\d{4})-[a-z0-9]+(?:-[a-z0-9]+)*\.md$/;

const toPosix = (v) => v.split(path.sep).join('/');
const compareStrings = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
const isWithinRootReal = (candidate) => candidate === rootReal || candidate.startsWith(rootReal + path.sep);
const isPlainObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

function statMaybe(filePath, context) {
  try {
    return fs.statSync(filePath);
  } catch (err) {
    if (err && err.code === 'ENOENT') return null;
    failConfig('unable to access ' + context + ': ' + filePath + ' (' + err.message + ')');
  }
}

function readFileStrict(filePath, context) {
  try {
    return fs.readFileSync(filePath, 'utf8');
  } catch (err) {
    failConfig('unable to read ' + context + ': ' + filePath + ' (' + err.message + ')');
  }
}

function resolveRepoPath(value, label) {
  const normalized = value.replace(/\\/g, '/');
  if (normalized.startsWith('/') || path.isAbsolute(value) || normalized.split('/').includes('..')) {
    failConfig(label + ' must be a repository-relative path: ' + value);
  }
  const abs = path.resolve(root, normalized);
  if (abs !== root && !abs.startsWith(root + path.sep)) failConfig(label + ' escapes repository root: ' + value);
  return abs;
}

function loadAdrConfig() {
  const policyPath = path.join(root, '.harness/policy.json');
  const st = statMaybe(policyPath, 'policy file');
  let parsed = null;
  if (st) {
    if (!st.isFile()) failConfig('policy path is not a file: ' + policyPath);
    try {
      parsed = JSON.parse(readFileStrict(policyPath, 'policy file'));
    } catch (_err) {
      failConfig('invalid policy JSON: ' + policyPath);
    }
    if (!isPlainObject(parsed)) failConfig('invalid policy JSON (expected object): ' + policyPath);
  }
  let config = {};
  if (parsed && parsed.orchestration_rules !== undefined) {
    if (!isPlainObject(parsed.orchestration_rules)) failConfig('invalid orchestration_rules in policy');
    if (parsed.orchestration_rules.adr !== undefined) {
      if (!isPlainObject(parsed.orchestration_rules.adr)) failConfig('invalid orchestration_rules.adr in policy');
      config = parsed.orchestration_rules.adr;
    }
  }
  const readPath = (key, fallback) => {
    const value = config[key] === undefined ? fallback : config[key];
    if (typeof value !== 'string' || value.length === 0) {
      failConfig('orchestration_rules.adr.' + key + ' must be a non-empty string');
    }
    return resolveRepoPath(value, 'orchestration_rules.adr.' + key);
  };
  const localOnly = config.local_only === undefined ? false : config.local_only;
  if (typeof localOnly !== 'boolean') failConfig('orchestration_rules.adr.local_only must be a boolean');
  return {
    dir: readPath('dir', 'docs/adr'),
    index: readPath('index', 'docs/adr/README.md'),
    template: readPath('template', 'docs/adr/template.md'),
    localOnly,
  };
}

function extractStatus(lines) {
  if (lines.length > 0 && lines[0].trim() === '---') {
    for (let i = 1; i < lines.length; i += 1) {
      if (lines[i].trim() === '---') break;
      const m = /^status\s*:\s*(.+)$/i.exec(lines[i].trim());
      if (m) return m[1].trim().replace(/^["']|["']$/g, '').toLowerCase();
    }
  }
  for (let i = 0; i < Math.min(lines.length, 20); i += 1) {
    const m = /^[-*]\s*status\s*:\s*(.+)$/i.exec(lines[i].trim());
    if (m) return m[1].trim().replace(/^["']|["']$/g, '').toLowerCase();
  }
  return null;
}

const config = loadAdrConfig();
const dirRel = toPosix(path.relative(root, config.dir));
const violations = [];
const addViolation = (file, rule, message) => violations.push({ file, rule, message });

const dirStat = statMaybe(config.dir, 'ADR directory');
if (!dirStat) {
  if (config.localOnly) {
    const skipped = { ok: true, checked_adrs: 0, adr_ids: [], violations: [], skipped: true };
    process.stdout.write(jsonOutput ? JSON.stringify(skipped) + '\n' : 'adr check skipped: local-only ADR directory absent\n');
    process.exit(0);
  }
  failConfig('ADR directory does not exist: ' + dirRel);
}
if (!dirStat.isDirectory()) failConfig('ADR path is not a directory: ' + dirRel);
if (!isWithinRootReal(fs.realpathSync(config.dir))) failConfig('ADR directory escapes repository root: ' + dirRel);

const entries = fs.readdirSync(config.dir, { withFileTypes: true }).sort((a, b) => compareStrings(a.name, b.name));
const adrFiles = [];
for (const entry of entries) {
  const name = entry.name;
  if (!name.endsWith('.md')) continue;
  const full = path.join(config.dir, name);
  const rel = toPosix(path.relative(root, full));
  if (!entry.isFile() && !entry.isSymbolicLink()) continue;
  if (entry.isSymbolicLink()) {
    let real;
    try {
      if (!fs.statSync(full).isFile()) continue;
      real = fs.realpathSync(full);
    } catch (err) {
      failConfig('unable to access ADR entry: ' + rel + ' (' + err.message + ')');
    }
    if (!isWithinRootReal(real)) {
      addViolation(rel, 'path_escape', 'ADR entry escapes repository root');
      continue;
    }
  }
  if (full === config.index || full === config.template || name === 'README.md' || name === 'template.md') continue;
  const match = ADR_NAME_RE.exec(name);
  if (!match) {
    addViolation(rel, 'invalid_filename', 'ADR filename must match NNNN-lowercase-kebab.md: ' + name);
    continue;
  }
  adrFiles.push({ name, rel, abs: full, num: Number(match[1]), id: 'ADR-' + match[1] });
}

const seenNums = new Map();
for (const file of adrFiles) {
  if (seenNums.has(file.num)) {
    addViolation(file.rel, 'id_sequence', 'duplicate ADR number ' + file.id + ' (also used by ' + seenNums.get(file.num) + ')');
  } else {
    seenNums.set(file.num, file.rel);
  }
}

for (const file of adrFiles) {
  const text = readFileStrict(file.abs, 'ADR file');
  const lines = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  let bodyStart = 0;
  if (lines[0] && lines[0].trim() === '---') {
    const closeIdx = lines.indexOf('---', 1);
    if (closeIdx !== -1) bodyStart = closeIdx + 1;
  }
  const body = lines.slice(bodyStart);

  const status = extractStatus(lines);
  if (status !== null && !STATUSES.has(status)) {
    addViolation(file.rel, 'status', 'invalid status: ' + JSON.stringify(status) + ' (expected proposed|accepted|rejected|superseded|deprecated)');
  }
  if (!body.some((l) => /^#\s+\S/.test(l.trim()))) {
    addViolation(file.rel, 'heading', 'missing H1 heading');
  }
  for (const section of REQUIRED_SECTIONS) {
    const idx = body.findIndex((l) => l.trim() === '## ' + section);
    if (idx === -1) {
      addViolation(file.rel, 'sections', 'missing required section: ## ' + section);
      continue;
    }
    let hasContent = false;
    for (let i = idx + 1; i < body.length; i += 1) {
      if (/^#{1,2}\s/.test(body[i])) break;
      if (body[i].trim().length > 0 && !/^#{3,6}\s/.test(body[i].trim())) {
        hasContent = true;
        break;
      }
    }
    if (!hasContent) addViolation(file.rel, 'sections', 'section has no content: ## ' + section);
  }
}

violations.sort((a, b) => compareStrings(a.file + '\0' + a.rule + '\0' + a.message, b.file + '\0' + b.rule + '\0' + b.message));
const adrIds = Array.from(new Set(adrFiles.map((f) => f.id))).sort(compareStrings);
const summary = { ok: violations.length === 0, checked_adrs: adrFiles.length, adr_ids: adrIds, violations };

if (jsonOutput) {
  process.stdout.write(JSON.stringify(summary) + '\n');
} else if (summary.ok) {
  process.stdout.write('adr check ok: adrs=' + summary.checked_adrs + ' ids=' + adrIds.join(',') + '\n');
} else {
  for (const v of violations) console.error(v.file + ' [' + v.rule + '] ' + v.message);
  process.stdout.write('adr check failed: violations=' + violations.length + ' adrs=' + summary.checked_adrs + '\n');
}

process.exit(summary.ok ? 0 : 1);
EOF
