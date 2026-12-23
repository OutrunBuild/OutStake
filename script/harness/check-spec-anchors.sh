#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'EOF'
Usage: bash ./script/harness/check-spec-anchors.sh [--json] [--update-baseline [--accept-new]] [--root <dir>] [--baseline <path>]

Checks Product Truth documents: docs/spec/**/*.md plus the root documents listed in
.harness/policy.json orchestration_rules.spec_anchors.product_truth_root_docs.
EOF
}

json_output=0
update_baseline=0
accept_new=0
root_arg=""
baseline_arg=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --json)
            json_output=1
            shift
            ;;
        --update-baseline)
            update_baseline=1
            shift
            ;;
        --accept-new)
            accept_new=1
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
        --baseline)
            if [ "$#" -lt 2 ]; then
                usage
                exit 2
            fi
            baseline_arg="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage
            echo "[spec-anchors] ERROR: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if [ "$accept_new" -eq 1 ] && [ "$update_baseline" -eq 0 ]; then
    echo "[spec-anchors] ERROR: --accept-new requires --update-baseline" >&2
    exit 2
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
default_root="$(cd "$script_dir/../.." && pwd)"
root="${root_arg:-$default_root}"

if [ ! -d "$root" ]; then
    echo "[spec-anchors] ERROR: root directory does not exist: $root" >&2
    exit 2
fi
root="$(cd "$root" && pwd)"

SPEC_ANCHORS_ROOT="$root" \
SPEC_ANCHORS_JSON="$json_output" \
SPEC_ANCHORS_UPDATE_BASELINE="$update_baseline" \
SPEC_ANCHORS_ACCEPT_NEW="$accept_new" \
SPEC_ANCHORS_BASELINE_ARG="$baseline_arg" \
node <<'EOF'
'use strict';

const fs = require('fs');
const path = require('path');

function failConfig(message) {
  console.error('[spec-anchors] ERROR: ' + message);
  process.exit(2);
}

process.on('uncaughtException', (err) => {
  console.error('[spec-anchors] ERROR: ' + (err && err.message ? err.message : String(err)));
  process.exit(2);
});

const root = process.env.SPEC_ANCHORS_ROOT;
const rootReal = (() => {
  try {
    return fs.realpathSync(root);
  } catch (_err) {
    failConfig('unable to resolve root directory: ' + root);
  }
})();
const jsonOutput = process.env.SPEC_ANCHORS_JSON === '1';
const updateBaseline = process.env.SPEC_ANCHORS_UPDATE_BASELINE === '1';
const acceptNew = process.env.SPEC_ANCHORS_ACCEPT_NEW === '1';
const cliBaselineArg = process.env.SPEC_ANCHORS_BASELINE_ARG || '';
const docsSpecDir = path.join(root, 'docs/spec');
const ANCHOR_SOURCE = /([A-Za-z0-9_][A-Za-z0-9_./-]*\.sol)::([A-Za-z0-9_]+)/g;
const LOCAL_PREFIXES = ['src/', 'test/', 'script/'];
const SKIP_PARAGRAPH_TAGS = ['[目标规范]', '[未知]', '[已知缺口]'];
const GENERIC_BASELINE_REASON = 'pre-existing legacy violation (baseline snapshot)';
const DEFAULT_BASELINE_REL = 'script/harness/spec-anchors-baseline.json';

function toPosix(value) {
  return value.split(path.sep).join('/');
}

function compareStrings(a, b) {
  return a < b ? -1 : a > b ? 1 : 0;
}

function isWithinRootReal(candidate) {
  return candidate === rootReal || candidate.startsWith(rootReal + path.sep);
}

function statStrict(filePath, context) {
  try {
    return fs.statSync(filePath);
  } catch (err) {
    if (err && err.code === 'ENOENT') {
      return null;
    }
    failConfig('unable to access ' + context + ': ' + filePath + ' (' + (err && err.message ? err.message : String(err)) + ')');
  }
}

function readFileStrict(filePath, context) {
  const st = statStrict(filePath, context);
  if (!st) {
    failConfig('missing ' + context + ': ' + filePath);
  }
  try {
    return fs.readFileSync(filePath, 'utf8');
  } catch (err) {
    failConfig('unable to read ' + context + ': ' + filePath + ' (' + (err && err.message ? err.message : String(err)) + ')');
  }
}

function walkFilesStrict(dir, predicate, context) {
  const result = [];
  const stack = [dir];
  const visitedRealDirs = new Set();
  while (stack.length > 0) {
    const current = stack.pop();
    let currentReal;
    try {
      currentReal = fs.realpathSync(current);
    } catch (_err) {
      failConfig('unable to resolve ' + context + ' directory: ' + current);
    }
    if (!isWithinRootReal(currentReal)) {
      failConfig(context + ' directory escapes repository root: ' + current);
    }
    if (visitedRealDirs.has(currentReal)) continue;
    visitedRealDirs.add(currentReal);
    let entries;
    try {
      entries = fs.readdirSync(current, { withFileTypes: true });
    } catch (err) {
      failConfig('unable to traverse ' + context + ': ' + current + ' (' + (err && err.message ? err.message : String(err)) + ')');
    }
    entries.sort((a, b) => compareStrings(a.name, b.name));
    const dirs = [];
    for (const entry of entries) {
      const full = path.join(current, entry.name);
      if (entry.isDirectory()) {
        dirs.push(full);
      } else if (entry.isFile()) {
        if (predicate(full)) result.push(full);
      } else if (entry.isSymbolicLink()) {
        let real;
        try {
          real = fs.realpathSync(full);
        } catch (_err) {
          failConfig('unable to resolve ' + context + ': ' + full);
        }
        if (!isWithinRootReal(real)) {
          failConfig(context + ' symbolic link escapes repository root: ' + full);
        }
        let st;
        try {
          st = fs.statSync(real);
        } catch (err) {
          failConfig('unable to access ' + context + ': ' + full + ' (' + (err && err.message ? err.message : String(err)) + ')');
        }
        if (st.isDirectory()) {
          dirs.push(full);
        } else if (st.isFile() && predicate(full)) {
          result.push(full);
        }
      }
    }
    dirs.sort((a, b) => compareStrings(b, a));
    for (const child of dirs) stack.push(child);
  }
  result.sort(compareStrings);
  return result;
}

function loadPolicyConfig() {
  const policyPath = path.join(root, '.harness/policy.json');
  const policyStat = statStrict(policyPath, 'policy file');
  if (!policyStat) {
    failConfig('policy file does not exist: ' + policyPath);
  }
  if (!policyStat.isFile()) {
    failConfig('policy path is not a file: ' + policyPath);
  }
  const policyText = readFileStrict(policyPath, 'policy file');
  let parsed;
  try {
    parsed = JSON.parse(policyText);
  } catch (_err) {
    failConfig('invalid policy JSON: ' + policyPath);
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    failConfig('invalid policy JSON (expected object): ' + policyPath);
  }
  const rules = parsed.orchestration_rules;
  let config = {};
  if (rules !== undefined) {
    if (rules === null || typeof rules !== 'object' || Array.isArray(rules)) {
      failConfig('invalid orchestration_rules in policy');
    }
    if (rules.spec_anchors !== undefined) {
      if (rules.spec_anchors === null || typeof rules.spec_anchors !== 'object' || Array.isArray(rules.spec_anchors)) {
        failConfig('invalid orchestration_rules.spec_anchors in policy');
      }
      config = rules.spec_anchors;
    }
  }
  const readStringArray = (key) => {
    if (config[key] === undefined) return [];
    if (!Array.isArray(config[key])) {
      failConfig('orchestration_rules.spec_anchors.' + key + ' must be an array');
    }
    for (const item of config[key]) {
      if (typeof item !== 'string' || item.length === 0) {
        failConfig('orchestration_rules.spec_anchors.' + key + ' entries must be non-empty strings');
      }
    }
    return config[key].slice();
  };
  const productTruthRootDocs = readStringArray('product_truth_root_docs');
  const externalAllowlistSources = readStringArray('external_allowlist');
  let policyBaseline = DEFAULT_BASELINE_REL;
  if (config.baseline !== undefined) {
    if (typeof config.baseline !== 'string' || config.baseline.length === 0) {
      failConfig('orchestration_rules.spec_anchors.baseline must be a non-empty string');
    }
    policyBaseline = config.baseline;
  }
  return { productTruthRootDocs, externalAllowlistSources, policyBaseline };
}

function stripSolidity(text) {
  let out = '';
  let i = 0;
  const n = text.length;
  while (i < n) {
    const ch = text[i];
    const next = i + 1 < n ? text[i + 1] : '';
    if (ch === '/' && next === '/') {
      i += 2;
      while (i < n && text[i] !== '\n') i += 1;
      continue;
    }
    if (ch === '/' && next === '*') {
      i += 2;
      while (i < n && !(text[i] === '*' && text[i + 1] === '/')) i += 1;
      i = i + 2 <= n ? i + 2 : n;
      out += ' ';
      continue;
    }
    if (ch === '"' || ch === "'") {
      const quote = ch;
      i += 1;
      while (i < n) {
        if (text[i] === '\\') {
          i += 2;
          continue;
        }
        if (text[i] === quote) {
          i += 1;
          break;
        }
        i += 1;
      }
      out += ' ';
      continue;
    }
    out += ch;
    i += 1;
  }
  return out;
}

function stripCommentsKeepStrings(text) {
  let out = '';
  let i = 0;
  const n = text.length;
  while (i < n) {
    const ch = text[i];
    const next = i + 1 < n ? text[i + 1] : '';
    if (ch === '/' && next === '/') {
      i += 2;
      while (i < n && text[i] !== '\n') i += 1;
      continue;
    }
    if (ch === '/' && next === '*') {
      i += 2;
      while (i < n && !(text[i] === '*' && text[i + 1] === '/')) i += 1;
      i = i + 2 <= n ? i + 2 : n;
      out += ' ';
      continue;
    }
    if (ch === '"' || ch === "'") {
      const quote = ch;
      out += ch;
      i += 1;
      while (i < n) {
        out += text[i];
        if (text[i] === '\\') {
          i += 1;
          if (i < n) out += text[i];
          i += 1;
          continue;
        }
        if (text[i] === quote) {
          i += 1;
          break;
        }
        i += 1;
      }
      continue;
    }
    out += ch;
    i += 1;
  }
  return out;
}

const rawCache = new Map();
function getRaw(file) {
  if (!rawCache.has(file)) {
    rawCache.set(file, readFileStrict(file, 'source file'));
  }
  return rawCache.get(file);
}

const strippedCache = new Map();
function getStripped(file) {
  if (!strippedCache.has(file)) {
    strippedCache.set(file, stripSolidity(getRaw(file)));
  }
  return strippedCache.get(file);
}

function escapeRegExp(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function containsWord(text, symbol) {
  return new RegExp('\\b' + escapeRegExp(symbol) + '\\b').test(text);
}

function containsFunctionDeclaration(text, symbol) {
  return new RegExp('\\bfunction\\s+' + escapeRegExp(symbol) + '\\b').test(text);
}

const policyConfig = loadPolicyConfig();
let externalAllowlist;
try {
  externalAllowlist = policyConfig.externalAllowlistSources.map((pattern) => new RegExp(pattern));
} catch (err) {
  failConfig('invalid external_allowlist regex: ' + (err && err.message ? err.message : String(err)));
}

let baselinePath;
const baselineSelection = cliBaselineArg || policyConfig.policyBaseline;
if (path.isAbsolute(baselineSelection)) {
  baselinePath = baselineSelection;
} else {
  baselinePath = path.resolve(root, baselineSelection);
}

function validateRootDocPath(relDoc) {
  const normalized = relDoc.replace(/\\/g, '/');
  if (normalized.startsWith('/') || normalized.split('/').includes('..')) {
    failConfig('product_truth_root_docs entry must be a repository-relative path: ' + relDoc);
  }
  return path.resolve(root, normalized);
}

function collectDocs() {
  const specStat = statStrict(docsSpecDir, 'docs/spec directory');
  if (!specStat) {
    failConfig('docs/spec directory does not exist: ' + docsSpecDir);
  }
  if (!specStat.isDirectory()) {
    failConfig('docs/spec is not a directory: ' + docsSpecDir);
  }
  let specReal;
  try {
    specReal = fs.realpathSync(docsSpecDir);
  } catch (_err) {
    failConfig('unable to resolve docs/spec directory: ' + docsSpecDir);
  }
  if (!isWithinRootReal(specReal)) {
    failConfig('docs/spec directory escapes repository root: ' + docsSpecDir);
  }
  const seen = new Set();
  const files = [];
  const add = (file) => {
    const absolute = path.resolve(file);
    if (!seen.has(absolute)) {
      seen.add(absolute);
      files.push(absolute);
    }
  };
  for (const file of walkFilesStrict(docsSpecDir, (candidate) => candidate.endsWith('.md'), 'docs/spec')) {
    add(file);
  }
  for (const relDoc of policyConfig.productTruthRootDocs) {
    const absolute = validateRootDocPath(relDoc);
    const st = statStrict(absolute, 'product truth root doc');
    if (!st || !st.isFile()) {
      failConfig('product truth root doc listed in policy is missing: ' + relDoc);
    }
    let real;
    try {
      real = fs.realpathSync(absolute);
    } catch (_err) {
      failConfig('unable to resolve product truth root doc: ' + relDoc);
    }
    if (!isWithinRootReal(real)) {
      failConfig('product truth root doc escapes root: ' + relDoc);
    }
    add(absolute);
  }
  files.sort((a, b) => compareStrings(toPosix(path.relative(root, a)), toPosix(path.relative(root, b))));
  return files;
}

function stripFencedCode(text) {
  const lines = text.replace(/\r\n/g, '\n').split('\n');
  const result = [];
  let openFence = null;
  for (const line of lines) {
    if (openFence) {
      const closing = /^\s{0,3}(`{3,}|~{3,})\s*$/.exec(line);
      if (closing && closing[1][0] === openFence.char && closing[1].length >= openFence.length) {
        openFence = null;
      }
      result.push('');
      continue;
    }
    const opening = /^\s{0,3}(`{3,}|~{3,})/.exec(line);
    if (opening) {
      openFence = { char: opening[1][0], length: opening[1].length };
      result.push('');
      continue;
    }
    result.push(line);
  }
  return result.join('\n');
}

function splitParagraphs(text) {
  return text
    .split(/\n(?:[ \t]*\n)+/)
    .map((paragraph) => paragraph.trim())
    .filter((paragraph) => paragraph.length > 0);
}

function paragraphSkipsAnchors(paragraph) {
  return SKIP_PARAGRAPH_TAGS.some((tag) => paragraph.includes(tag));
}

function extractAnchorMatches(text) {
  const regex = new RegExp(ANCHOR_SOURCE.source, 'g');
  const matches = [];
  let match;
  while ((match = regex.exec(text)) !== null) {
    const start = match.index;
    const capturedFile = match[1];
    const symbol = match[2];
    let rawFile = capturedFile;
    if (start > 0 && text[start - 1] === '/') {
      let prefixStart = start - 1;
      while (prefixStart > 0 && (text[prefixStart - 1] === '/' || text[prefixStart - 1] === '.')) {
        prefixStart -= 1;
      }
      const prefix = text.slice(prefixStart, start);
      if (prefix.endsWith('../')) {
        rawFile = prefix + capturedFile;
      } else if (prefix.endsWith('./')) {
        rawFile = capturedFile;
      } else if (prefix === '/' || prefix.endsWith('/')) {
        rawFile = '/' + capturedFile;
      }
    }
    rawFile = rawFile.replace(/\\/g, '/');
    while (rawFile.startsWith('./')) rawFile = rawFile.slice(2);
    matches.push({
      file: rawFile,
      symbol,
      anchor: rawFile + '::' + symbol,
    });
  }
  return matches;
}

function resolveSafeFile(relativePath) {
  const normalized = relativePath.replace(/\\/g, '/');
  const abs = path.resolve(root, normalized);
  if (abs !== root && !abs.startsWith(root + path.sep)) {
    return { status: 'missing' };
  }
  const st = statStrict(abs, 'anchor target');
  if (!st || !st.isFile()) {
    return { status: 'missing' };
  }
  let real;
  try {
    real = fs.realpathSync(abs);
  } catch (_err) {
    return { status: 'missing' };
  }
  if (!isWithinRootReal(real)) {
    return { status: 'escape' };
  }
  return { status: 'file', file: abs };
}

let basenameIndex = null;
function resolveBasenameCandidates(basename) {
  if (basenameIndex === null) {
    basenameIndex = new Map();
    for (const dir of ['src', 'script', 'test']) {
      const baseDir = path.join(root, dir);
      const baseStat = statStrict(baseDir, 'source directory');
      if (!baseStat || !baseStat.isDirectory()) continue;
      const files = walkFilesStrict(baseDir, (file) => file.endsWith('.sol'), dir);
      for (const file of files) {
        const base = path.basename(file);
        if (!basenameIndex.has(base)) basenameIndex.set(base, []);
        basenameIndex.get(base).push(file);
      }
    }
  }
  return basenameIndex.get(basename) || [];
}

function matchesExternalAllowlist(anchorFile) {
  return externalAllowlist.some((regex) => regex.test(anchorFile));
}

function resolveAnchorFiles(anchorFile) {
  let normalized = anchorFile.replace(/\\/g, '/');
  while (normalized.startsWith('./')) normalized = normalized.slice(2);
  if (normalized.length === 0 || normalized.startsWith('/')) {
    return { kind: 'missing_file', files: [] };
  }
  if (normalized.split('/').includes('..')) {
    return { kind: 'missing_file', files: [] };
  }
  const startsLocal = LOCAL_PREFIXES.some((prefix) => normalized.startsWith(prefix));
  const relativeResult = resolveSafeFile(normalized);
  if (relativeResult.status === 'escape') {
    return { kind: 'missing_file', files: [] };
  }
  const existsRelative = relativeResult.status === 'file';
  if (startsLocal) {
    return existsRelative ? { kind: 'local', files: [relativeResult.file] } : { kind: 'missing_file', files: [] };
  }
  if (existsRelative) {
    return { kind: 'local', files: [relativeResult.file] };
  }
  const candidates = resolveBasenameCandidates(path.posix.basename(normalized));
  if (candidates.length > 0) {
    return { kind: 'basename', files: candidates };
  }
  if (matchesExternalAllowlist(normalized)) {
    return { kind: 'external', files: [] };
  }
  return { kind: 'missing_file', files: [] };
}

let remappingsCache = null;
function loadRemappings() {
  if (remappingsCache !== null) return remappingsCache;
  const remappingsPath = path.join(root, 'remappings.txt');
  const st = statStrict(remappingsPath, 'remappings file');
  const list = [];
  if (st && st.isFile()) {
    const text = readFileStrict(remappingsPath, 'remappings file');
    for (const rawLine of text.replace(/\r\n/g, '\n').split('\n')) {
      const line = rawLine.replace(/#.*$/, '').trim();
      if (!line) continue;
      const eq = line.indexOf('=');
      if (eq <= 0) continue;
      const prefix = line.slice(0, eq).trim();
      const target = line.slice(eq + 1).trim();
      if (prefix && target) list.push({ prefix, target });
    }
  }
  list.sort((a, b) => b.prefix.length - a.prefix.length);
  remappingsCache = list;
  return list;
}

function resolveImportPath(fromFile, importPath) {
  const normalizedImport = importPath.replace(/\\/g, '/');
  const candidates = [];
  if (normalizedImport.startsWith('./') || normalizedImport.startsWith('../')) {
    candidates.push(path.resolve(path.dirname(fromFile), normalizedImport));
  } else {
    for (const mapping of loadRemappings()) {
      if (normalizedImport.startsWith(mapping.prefix)) {
        const mapped = mapping.target + normalizedImport.slice(mapping.prefix.length);
        candidates.push(path.resolve(root, mapped));
      }
    }
    candidates.push(path.resolve(root, normalizedImport));
    if (!normalizedImport.startsWith('lib/')) {
      candidates.push(path.resolve(root, 'lib', normalizedImport));
    }
    if (!normalizedImport.startsWith('node_modules/')) {
      candidates.push(path.resolve(root, 'node_modules', normalizedImport));
    }
  }
  for (const candidate of candidates) {
    const variants = [candidate];
    if (!candidate.endsWith('.sol')) variants.push(candidate + '.sol');
    for (const variant of variants) {
      const abs = path.resolve(variant);
      if (abs !== root && !abs.startsWith(root + path.sep)) continue;
      const st = statStrict(abs, 'import target');
      if (!st || !st.isFile()) continue;
      let real;
      try {
        real = fs.realpathSync(abs);
      } catch (_err) {
        continue;
      }
      if (!isWithinRootReal(real)) continue;
      return abs;
    }
  }
  return null;
}

function parseImports(file) {
  const commentStripped = stripCommentsKeepStrings(getRaw(file));
  const regex = /\bimport\s+(?:[^;"']*?\bfrom\s+)?["']([^"']+)["']/g;
  const imports = [];
  let match;
  while ((match = regex.exec(commentStripped)) !== null) {
    imports.push(match[1]);
  }
  return imports;
}

function collectImportClosure(startFile) {
  const visited = new Set();
  const queue = [startFile];
  let unresolved = false;
  while (queue.length > 0) {
    const file = queue.shift();
    if (visited.has(file)) continue;
    visited.add(file);
    for (const importPath of parseImports(file)) {
      const resolved = resolveImportPath(file, importPath);
      if (!resolved) {
        unresolved = true;
        continue;
      }
      if (!visited.has(resolved)) queue.push(resolved);
    }
  }
  return { files: visited, unresolved };
}

function declarationPatterns(symbol) {
  const escaped = escapeRegExp(symbol);
  const modifiers = '(?:(?:public|private|internal|external|constant|immutable|override(?:\\s*\\([^)]*\\))?|transient)\\s+)*';
  return [
    new RegExp('\\b(?:function|modifier|contract|interface|library|struct|enum|error|event)\\s+' + escaped + '\\b'),
    new RegExp('\\b(?:constant|immutable)\\s+' + escaped + '\\b'),
    new RegExp('\\b(?:uint\\d*|int\\d*|address(?:\\s+payable)?|bool|string|bytes\\d*|mapping\\s*\\([^;{}]*\\))\\s+' + modifiers + escaped + '\\b'),
    new RegExp('\\b[A-Z][A-Za-z0-9_.]*(?:\\s+' + modifiers + ')?\\s+' + escaped + '\\b'),
  ];
}

function isDeclaredInStripped(text, symbol) {
  return declarationPatterns(symbol).some((regex) => regex.test(text));
}

const resolutionCache = new Map();

function checkAnchorResolution(occurrence) {
  const resolved = resolveAnchorFiles(occurrence.file);
  if (resolved.kind === 'external') {
    return { resolved: false, external: true, reason: '' };
  }
  if (resolved.kind === 'missing_file') {
    return { resolved: false, external: false, reason: 'missing_file' };
  }
  const isTestSymbol = occurrence.file.endsWith('.t.sol') && /^(test|invariant)/.test(occurrence.symbol);
  if (isTestSymbol) {
    const found = resolved.files.some(
      (file) => file.endsWith('.t.sol') && containsFunctionDeclaration(getStripped(file), occurrence.symbol)
    );
    return found
      ? { resolved: true, external: false, reason: '' }
      : { resolved: false, external: false, reason: 'missing_test_symbol' };
  }
  for (const file of resolved.files) {
    if (containsWord(getStripped(file), occurrence.symbol)) {
      return { resolved: true, external: false, reason: '' };
    }
  }
  let foundDeclaration = false;
  for (const file of resolved.files) {
    const closure = collectImportClosure(file);
    if (closure.unresolved) {
      return { resolved: false, external: false, reason: 'missing_symbol' };
    }
    for (const dependency of closure.files) {
      if (isDeclaredInStripped(getStripped(dependency), occurrence.symbol)) {
        foundDeclaration = true;
        break;
      }
    }
    if (foundDeclaration) break;
  }
  return foundDeclaration
    ? { resolved: true, external: false, reason: '' }
    : { resolved: false, external: false, reason: 'missing_symbol' };
}

function resolveOccurrence(occurrence) {
  const cacheKey = occurrence.file + '\0' + occurrence.symbol;
  if (!resolutionCache.has(cacheKey)) {
    resolutionCache.set(cacheKey, checkAnchorResolution(occurrence));
  }
  return resolutionCache.get(cacheKey);
}

function sortAnchorEntries(entries) {
  return entries.slice().sort((a, b) => {
    const keyA = a.doc + '\0' + a.anchor;
    const keyB = b.doc + '\0' + b.anchor;
    return compareStrings(keyA, keyB);
  });
}

function sortViolations(entries) {
  return entries.slice().sort((a, b) => {
    const keyA = a.doc + '\0' + a.anchor + '\0' + a.reason;
    const keyB = b.doc + '\0' + b.anchor + '\0' + b.reason;
    return compareStrings(keyA, keyB);
  });
}

function loadBaseline() {
  const st = statStrict(baselinePath, 'baseline file');
  if (!st) {
    return { version: 2, unresolved_anchors: [] };
  }
  if (!st.isFile()) {
    failConfig('baseline path is not a file: ' + baselinePath);
  }
  const baselineText = readFileStrict(baselinePath, 'baseline file');
  let parsed;
  try {
    parsed = JSON.parse(baselineText);
  } catch (_err) {
    failConfig('invalid baseline file: ' + baselinePath);
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    failConfig('invalid baseline file (expected JSON object): ' + baselinePath);
  }
  if (parsed.version !== 2) {
    failConfig('invalid baseline file (version must be 2): ' + baselinePath);
  }
  if (!Array.isArray(parsed.unresolved_anchors)) {
    failConfig('invalid baseline file (unresolved_anchors must be an array): ' + baselinePath);
  }
  const entries = [];
  for (let index = 0; index < parsed.unresolved_anchors.length; index += 1) {
    const entry = parsed.unresolved_anchors[index];
    if (entry === null || typeof entry !== 'object' || Array.isArray(entry)) {
      failConfig('invalid baseline entry at unresolved_anchors[' + index + ']: expected object');
    }
    if (typeof entry.doc !== 'string' || entry.doc.length === 0) {
      failConfig('invalid baseline entry at unresolved_anchors[' + index + ']: doc must be a non-empty string');
    }
    if (typeof entry.anchor !== 'string' || entry.anchor.length === 0) {
      failConfig('invalid baseline entry at unresolved_anchors[' + index + ']: anchor must be a non-empty string');
    }
    if (typeof entry.reason !== 'string') {
      failConfig('invalid baseline entry at unresolved_anchors[' + index + ']: reason must be a string');
    }
    entries.push({ doc: entry.doc, anchor: entry.anchor, reason: entry.reason });
  }
  return { version: 2, unresolved_anchors: entries };
}

function collectAnchorData() {
  const docs = collectDocs();
  const anchorRecords = new Map();
  let checkedAnchors = 0;

  for (const docFile of docs) {
    const doc = toPosix(path.relative(root, docFile));
    const text = stripFencedCode(readFileStrict(docFile, 'product truth document'));
    const paragraphs = splitParagraphs(text);

    for (const paragraph of paragraphs) {
      if (paragraphSkipsAnchors(paragraph)) continue;
      const occurrences = extractAnchorMatches(paragraph);
      for (const occurrence of occurrences) {
        checkedAnchors += 1;
        const result = resolveOccurrence(occurrence);
        if (result.external) continue;
        const key = doc + '\0' + occurrence.anchor;
        if (!anchorRecords.has(key)) {
          anchorRecords.set(key, {
            doc,
            anchor: occurrence.anchor,
            resolved: result.resolved,
            reason: result.reason,
          });
        }
      }
    }
  }
  return { docs, anchorRecords, checkedAnchors };
}

function buildReport(anchorKeys, baseline) {
  let baselineUsed = 0;
  const usedAnchorKeys = new Set();
  const violations = [];
  const anchors = [];

  for (const record of sortAnchorEntries(Array.from(anchorRecords.values()))) {
    const key = record.doc + '\0' + record.anchor;
    let status;
    if (record.resolved) {
      status = 'current';
    } else if (anchorKeys.has(key)) {
      status = 'stale';
      baselineUsed += 1;
      usedAnchorKeys.add(key);
    } else {
      status = 'missing';
      violations.push({ doc: record.doc, anchor: record.anchor, reason: record.reason });
    }
    anchors.push({ doc: record.doc, anchor: record.anchor, status });
  }

  const staleEntries = [];
  const seenStale = new Set();
  for (const entry of baseline.unresolved_anchors) {
    const key = entry.doc + '\0' + entry.anchor;
    if (!usedAnchorKeys.has(key) && !seenStale.has(key)) {
      seenStale.add(key);
      staleEntries.push(entry.doc + ' ' + entry.anchor);
    }
  }

  return { baselineUsed, violations, anchors, staleEntries };
}

function buildSummary(report, docs, checkedAnchors) {
  const sortedViolations = sortViolations(report.violations);
  return {
    ok: sortedViolations.length === 0,
    checked_docs: docs.length,
    checked_anchors: checkedAnchors,
    anchors: report.anchors,
    violations: sortedViolations,
    baseline_used: report.baselineUsed,
  };
}

function writeSummary(summary, humanOk, humanFail) {
  if (jsonOutput) {
    process.stdout.write(JSON.stringify(summary) + '\n');
    return;
  }
  if (summary.ok) {
    process.stdout.write(
      humanOk +
        ' docs=' +
        summary.checked_docs +
        ' anchors=' +
        summary.checked_anchors +
        ' baseline_used=' +
        summary.baseline_used +
        '\n'
    );
  } else {
    for (const violation of summary.violations) {
      console.error(violation.doc + ' ' + violation.anchor + ' (' + violation.reason + ')');
    }
    process.stdout.write(
      humanFail +
        ' violations=' +
        summary.violations.length +
        ' docs=' +
        summary.checked_docs +
        ' anchors=' +
        summary.checked_anchors +
        ' baseline_used=' +
        summary.baseline_used +
        '\n'
    );
  }
}

const collected = collectAnchorData();
const docs = collected.docs;
const anchorRecords = collected.anchorRecords;
const checkedAnchors = collected.checkedAnchors;

const baseline = loadBaseline();

if (updateBaseline) {
  const existingReasons = new Map();
  for (const entry of baseline.unresolved_anchors) {
    if (typeof entry.reason === 'string' && entry.reason.length > 0) {
      existingReasons.set(entry.doc + '\0' + entry.anchor, entry.reason);
    }
  }
  const unresolvedAnchors = sortAnchorEntries(
    Array.from(anchorRecords.values())
      .filter((record) => !record.resolved)
      .map((record) => {
        const key = record.doc + '\0' + record.anchor;
        const existingReason = existingReasons.get(key);
        return {
          doc: record.doc,
          anchor: record.anchor,
          reason: typeof existingReason === 'string' && existingReason.length > 0 ? existingReason : GENERIC_BASELINE_REASON,
        };
      })
  );
  const baselineData = {
    version: 2,
    unresolved_anchors: unresolvedAnchors,
  };

  const oldKeys = new Set(baseline.unresolved_anchors.map((entry) => entry.doc + '\0' + entry.anchor));
  const newKeys = new Set(unresolvedAnchors.map((entry) => entry.doc + '\0' + entry.anchor));
  const addedAnchors = [];
  for (const key of newKeys) {
    if (!oldKeys.has(key)) {
      const [doc, anchor] = key.split('\0');
      addedAnchors.push(doc + ' ' + anchor);
    }
  }
  addedAnchors.sort(compareStrings);

  if (!acceptNew && addedAnchors.length > 0) {
    console.error('[spec-anchors] ERROR: --update-baseline would add new baseline entries (re-run with --accept-new to allow additions):');
    for (const entry of addedAnchors) console.error('  anchor: ' + entry);
    process.exit(1);
  }

  try {
    fs.mkdirSync(path.dirname(baselinePath), { recursive: true });
    fs.writeFileSync(baselinePath, JSON.stringify(baselineData, null, 2) + '\n');
  } catch (err) {
    failConfig('unable to write baseline file: ' + baselinePath + ' (' + (err && err.message ? err.message : String(err)) + ')');
  }

  const report = buildReport(newKeys, baselineData);
  const summary = buildSummary(report, docs, checkedAnchors);
  writeSummary(
    summary,
    'spec anchors baseline updated: ' + unresolvedAnchors.length + ' unresolved anchor(s);',
    'spec anchors baseline update failed:'
  );
  process.exit(summary.ok ? 0 : 1);
}

const baselineKeys = new Set(baseline.unresolved_anchors.map((entry) => entry.doc + '\0' + entry.anchor));
const report = buildReport(baselineKeys, baseline);
for (const stale of report.staleEntries.slice().sort(compareStrings)) {
  console.error('[spec-anchors] hint: stale baseline entry (tolerated, not a failure): ' + stale);
}

const summary = buildSummary(report, docs, checkedAnchors);
writeSummary(summary, 'spec anchors ok:', 'spec anchors failed:');
process.exit(summary.ok ? 0 : 1);
EOF
