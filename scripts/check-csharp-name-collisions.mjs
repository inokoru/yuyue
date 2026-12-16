#!/usr/bin/env node
// Fails when a UniFFI type uses a simple name that C# already owns.
// The generated record is declared in namespace Yuyue.Core. A using-alias
// cannot hide a type declared in that same namespace, so call sites in
// Yuyue.Core keep failing CS0104 / CS0117 until every one writes the BCL name.
//
//   node scripts/check-csharp-name-collisions.mjs
//   node scripts/check-csharp-name-collisions.mjs --expect-hits scripts/fixtures/csharp-name-collisions

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

const COLLISIONS = [
  {
    name: 'TimeSpan',
    hint: 'Rename this UniFFI type. TimeSpan is System.TimeSpan, and the generated record lives in namespace Yuyue.Core, so a using-alias cannot hide it. The audio range is AudioSpan.',
  },
];

const NAME = new Map(COLLISIONS.map((c) => [c.name, c.hint]));

const ITEM = /#\[[^\]]*uniffi::(?:Record|Enum|Object|Error)[^\]]*\](?:\s*(?:#\[[^\]]*\]|\/\/[^\n]*))*\s*pub\s+(?:struct|enum)\s+([A-Za-z0-9_]+)/g;

function hitsIn(text) {
  const found = [];
  const lines = text.split(/\r?\n/);
  ITEM.lastIndex = 0;
  let match;
  while ((match = ITEM.exec(text)) !== null) {
    const hint = NAME.get(match[1]);
    if (!hint) continue;
    const start = text.slice(0, match.index).split(/\r?\n/).length;
    const declRe = new RegExp(`^\\s*pub\\s+(?:struct|enum)\\s+${match[1]}\\b`);
    let line = start;
    let decl = match[0].trim();
    for (let i = start - 1; i < lines.length; i++) {
      if (declRe.test(lines[i])) {
        line = i + 1;
        decl = lines[i].trim();
        break;
      }
    }
    found.push({ line, hint, text: decl });
  }
  return found;
}

function walk(dir, out) {
  if (!fs.existsSync(dir)) return out;
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (ent.name === 'target' || ent.name === '.git') continue;
    const p = path.join(dir, ent.name);
    if (ent.isDirectory()) walk(p, out);
    else if (ent.name.endsWith('.rs')) out.push(p);
  }
  return out;
}

function rel(file) {
  return path.relative(ROOT, file);
}

const negative = 'pub struct TimeSpan { pub t0: f64, pub t1: f64 }';
if (hitsIn(negative).length !== 0) {
  console.error('a TimeSpan that is not a UniFFI type must not match');
  process.exit(1);
}

const interleaved = '#[derive(uniffi::Record)]\n/// Audio span.\n#[serde(default)]\npub struct TimeSpan { pub t0: f64, pub t1: f64 }';
if (hitsIn(interleaved).length !== 1) {
  console.error('a UniFFI TimeSpan with interleaved comments and attributes must match');
  process.exit(1);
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

const coreDir = path.join(ROOT, 'core');
const files = walk(coreDir, []);
if (files.length === 0) {
  console.error(`no Rust source files found in ${coreDir}`);
  process.exit(1);
}
const hits = [];
for (const file of files) {
  for (const hit of hitsIn(fs.readFileSync(file, 'utf8'))) {
    hits.push({ file, ...hit });
  }
}
if (hits.length === 0) {
  console.log('csharp name-collision check passed');
  process.exit(0);
}
for (const hit of hits) {
  console.error(`${rel(hit.file)}:${hit.line}: ${hit.hint}`);
  console.error(`  ${hit.text}`);
}
console.error(`${hits.length} UniFFI type name(s) collide with C#. Rename the type.`);
process.exit(1);
