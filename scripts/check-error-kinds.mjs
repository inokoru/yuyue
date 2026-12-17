#!/usr/bin/env node
// Fails when code classifies an error by searching message text.
// The replacement is a CoreError variant: Empty, TooLarge, PasswordProtected,
// PermissionDenied, OutOfSpace. HTTP failures use the status code.
//
//   node scripts/check-error-kinds.mjs
//   node scripts/check-error-kinds.mjs --expect-hits scripts/fixtures/error-kind-regressions

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const SOURCE_EXT = new Set(['.swift', '.kt', '.kts', '.cs', '.rs', '.ts', '.js', '.mjs']);
const SKIP_DIRS = new Set([
  '.git', 'node_modules', 'target', 'build', 'bin', 'obj', 'Generated', 'Assets', 'dist',
]);

// Each pattern is a search that already shipped and was wrong.
// The message names the replacement so the failure says what to write instead.
const RULES = [
  {
    re: /\.(?:contains|Contains|localizedCaseInsensitiveContains)\(\s*"(?:too large|os error|password|token|频繁|太多|余额|上限|额度|密钥|令牌)/,
    hint: 'Match CoreError.Empty / TooLarge / PasswordProtected / PermissionDenied / OutOfSpace, or the HTTP status. Do not search the message.',
  },
  {
    re: /"(?:频繁|太多|余额|上限|额度|密钥|令牌)"\s+in\b/,
    hint: 'Match a typed error or the HTTP status. Do not search the message with `in`.',
  },
  {
    re: /\b(?:detail|message)\s*==\s*"empty"/,
    hint: 'Return and match CoreError.Empty. The string "empty" is not a code.',
  },
  {
    re: /\.Contains\(\s*"empty"/,
    hint: 'Match CoreError.Empty. Do not search the detail for "empty".',
  },
  {
    re: /bad_book\(\s*"empty"\s*\)/,
    hint: 'Return CoreError::Empty.',
  },
  {
    re: /bad_book\(\s*"too large"\s*\)/,
    hint: 'Return CoreError::TooLarge.',
  },
  {
    re: /bad_book\(\s*"password"\s*\)/,
    hint: 'Return CoreError::PasswordProtected.',
  },
  {
    re: /BadBook\(\s*detail:\s*"empty"\s*\)/,
    hint: 'Throw CoreError.Empty.',
  },
];

function codeOf(line) {
  let out = '';
  let quote = null;
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (quote) {
      out += c;
      if (c === '\\') {
        out += line[++i] ?? '';
        continue;
      }
      if (c === quote) quote = null;
      continue;
    }
    if (c === '"' || c === "'") {
      quote = c;
      out += c;
      continue;
    }
    if (c === '/' && line[i + 1] === '/') break;
    out += c;
  }
  return out;
}

function hitsIn(text) {
  const found = [];
  const lines = text.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const code = codeOf(lines[i]);
    for (const rule of RULES) {
      if (rule.re.test(code)) {
        found.push({ line: i + 1, hint: rule.hint, text: lines[i].trim() });
        break;
      }
    }
  }
  return found;
}

function walk(dir, out) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (SKIP_DIRS.has(ent.name)) continue;
    const p = path.join(dir, ent.name);
    if (ent.isDirectory()) walk(p, out);
    else if (SOURCE_EXT.has(path.extname(ent.name))) out.push(p);
  }
  return out;
}

function scan(dir) {
  const files = walk(dir, []);
  const hits = [];
  for (const file of files) {
    const text = fs.readFileSync(file, 'utf8');
    for (const hit of hitsIn(text)) {
      hits.push({ file, ...hit });
    }
  }
  return hits;
}

function rel(file) {
  return path.relative(ROOT, file);
}

const expectIdx = process.argv.indexOf('--expect-hits');
if (expectIdx !== -1) {
  const dir = path.resolve(process.argv[expectIdx + 1] ?? '');
  const files = walk(dir, []);
  if (files.length === 0) {
    console.error(`no source files in ${dir}`);
    process.exit(1);
  }
  let missed = 0;
  for (const file of files) {
    const found = hitsIn(fs.readFileSync(file, 'utf8'));
    if (found.length === 0) {
      missed++;
      console.error(`expected a hit in ${rel(file)}, found none`);
    } else {
      console.log(`${rel(file)}: ${found.length} hit(s), line ${found[0].line}`);
    }
  }
  if (missed) process.exit(1);
  console.log(`past mistakes still trip the check (${files.length} files)`);
  process.exit(0);
}

const roots = ['apple', 'android', 'windows', 'core', 'reader', 'web', 'shared']
  .map((r) => path.join(ROOT, r))
  .filter((r) => fs.existsSync(r));
if (roots.length === 0) {
  console.error(`no source directories found under ${ROOT}`);
  process.exit(1);
}
const hits = roots.flatMap(scan);
if (hits.length === 0) {
  console.log('error-kind check passed');
  process.exit(0);
}
for (const hit of hits) {
  console.error(`${rel(hit.file)}:${hit.line}: ${hit.hint}`);
  console.error(`  ${hit.text}`);
}
console.error(`${hits.length} error-message search(es). Use the CoreError variant or the HTTP status.`);
process.exit(1);
