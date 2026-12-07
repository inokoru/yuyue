#!/usr/bin/env node
// Fails when an id, voice slot, or seed uses a per-process hash.
// Swift hashValue and .NET GetHashCode() change between launches.
// Use a stable business key, an index, or FNV-1a / SHA-256.
// StringComparer.GetHashCode inside an equality override is the .NET
// equality contract, not an id, and is allowed.
//
//   node scripts/check-stable-ids.mjs
//   node scripts/check-stable-ids.mjs --expect-hits scripts/fixtures/stable-id-regressions

import fs from 'node:fs';
import path from 'node:path';

const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const SOURCE_EXT = new Set(['.swift', '.kt', '.kts', '.cs', '.rs']);
const SKIP_DIRS = new Set([
  '.git', 'node_modules', 'target', 'build', 'bin', 'obj', 'Generated', 'Assets', 'dist',
]);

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
    if (/\.hashValue\b/.test(code)) {
      found.push({
        line: i + 1,
        hint: 'hashValue changes every launch. Use a stable key, an index, or FNV-1a / SHA-256.',
        text: lines[i].trim(),
      });
      continue;
    }
    if (/\.GetHashCode\s*\(/.test(code) && !code.includes('StringComparer')) {
      found.push({
        line: i + 1,
        hint: 'GetHashCode() changes every launch. Use a stable key, an index, or FNV-1a / SHA-256. StringComparer.GetHashCode is only for an equality override.',
        text: lines[i].trim(),
      });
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

const roots = ['apple', 'android', 'windows', 'core'].map((r) => path.join(ROOT, r));
const hits = roots.filter((r) => fs.existsSync(r)).flatMap((dir) => {
  const files = walk(dir, []);
  const found = [];
  for (const file of files) {
    for (const hit of hitsIn(fs.readFileSync(file, 'utf8'))) found.push({ file, ...hit });
  }
  return found;
});

if (hits.length === 0) {
  console.log('stable-id check passed');
  process.exit(0);
}
for (const hit of hits) {
  console.error(`${rel(hit.file)}:${hit.line}: ${hit.hint}`);
  console.error(`  ${hit.text}`);
}
console.error(`${hits.length} unstable hash(es).`);
process.exit(1);
