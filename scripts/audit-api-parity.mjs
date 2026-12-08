#!/usr/bin/env node
/**
 * Cross-platform API & Reader Bridge parity gate (Layer 0 & 1).
 *
 * Scans 4 platforms (mac, ios, android, windows) across 4 contract surfaces:
 *  1. `#[uniffi::export] impl YuyueCore` methods in `core/yuyue-core/src/`
 *  2. Top-level `#[uniffi::export] pub fn` functions in `core/yuyue-core/src/`
 *  3. Public `window.yy.<method>` APIs in `reader/src/main.ts`
 *  4. Reader -> Native bridge messages in `reader/schema/bridge-messages.schema.json`
 *
 * Enforcement:
 *  - Evaluates Swift `#if os(macOS)` / `#if os(iOS)` guards to split `mac` vs `ios`,
 *    strips comments, and excludes `DebugSeed.swift`.
 *  - Validates every uneven or unused symbol against `docs/parity-exceptions.json`.
 *  - Exits non-zero (CI gate failure) on:
 *      * Any undocumented gap (new or forgotten symbol missing on 1..4 platforms)
 *      * Any drift/regression where actual missing platforms != declared `missing`
 *      * Any stale exception whose symbol no longer exists or is now covered on all 4 platforms
 *      * With `--no-gaps`: any remaining `tracked_gap` entry
 *
 * Usage:
 *   node scripts/audit-api-parity.mjs            # strict CI gate (exits 1 on violations)
 *   node scripts/audit-api-parity.mjs --no-gaps  # also fail if any tracked_gap exists
 *   node scripts/audit-api-parity.mjs --report   # print report without failing on violations
 *   node scripts/audit-api-parity.mjs --json     # dump JSON audit payload (exits 0)
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const EXCEPTIONS_PATH = path.join(ROOT, 'docs', 'parity-exceptions.json');
const PLATFORMS = ['mac', 'ios', 'android', 'windows'];
const VALID_CATEGORIES = new Set([
  'platform_only',
  'equivalent_api',
  'cli_or_internal',
  'tracked_gap',
]);

const JSON_OUT = process.argv.includes('--json');
const REPORT_ONLY = process.argv.includes('--report');
const NO_GAPS = process.argv.includes('--no-gaps');

const IGNORE_DIRS = new Set([
  'bin',
  'obj',
  'build',
  'target',
  'Generated',
  'node_modules',
  'prototype',
  'prototype-win11',
]);

function walk(dir, ext) {
  const out = [];
  if (!fs.existsSync(dir)) return out;
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (IGNORE_DIRS.has(ent.name)) continue;
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) out.push(...walk(full, ext));
    else if (ent.name.endsWith(ext)) out.push(full);
  }
  return out;
}

/**
 * String-literal-aware comment stripper for Swift, Kotlin, and C#.
 * Preserves string contents (including `yy.foo(...)` and `https://...`) and line breaks.
 */
function stripComments(src) {
  const chunks = [];
  let keepStart = 0;
  let i = 0;
  const n = src.length;
  while (i < n) {
    const ch = src.charCodeAt(i);
    // Triple-quoted or double-quoted string
    if (ch === 34 /* " */) {
      if (src.charCodeAt(i + 1) === 34 && src.charCodeAt(i + 2) === 34) {
        i += 3;
        while (i < n) {
          const c = src.charCodeAt(i);
          if (c === 92 /* \ */) { i += 2; continue; }
          if (c === 34 && src.charCodeAt(i + 1) === 34 && src.charCodeAt(i + 2) === 34) { i += 3; break; }
          i++;
        }
      } else {
        i++;
        while (i < n) {
          const c = src.charCodeAt(i);
          if (c === 10 /* \n */) break;
          if (c === 92 /* \ */) { i += 2; continue; }
          i++;
          if (c === 34) break;
        }
      }
      continue;
    }
    // C# verbatim string @"..."
    if (ch === 64 /* @ */ && src.charCodeAt(i + 1) === 34) {
      i += 2;
      while (i < n) {
        if (src.charCodeAt(i) === 34) {
          if (src.charCodeAt(i + 1) === 34) { i += 2; continue; }
          i++;
          break;
        }
        i++;
      }
      continue;
    }
    // Single-quoted char/string
    if (ch === 39 /* ' */) {
      i++;
      while (i < n) {
        const c = src.charCodeAt(i);
        if (c === 10) break;
        if (c === 92) { i += 2; continue; }
        i++;
        if (c === 39) break;
      }
      continue;
    }
    // Comments starting with /
    if (ch === 47 /* / */) {
      const next = src.charCodeAt(i + 1);
      if (next === 47 /* // */) {
        if (i > keepStart) chunks.push(src.slice(keepStart, i));
        i += 2;
        while (i < n && src.charCodeAt(i) !== 10) i++;
        keepStart = i;
        continue;
      }
      if (next === 42 /* /* */) {
        if (i > keepStart) chunks.push(src.slice(keepStart, i));
        let depth = 1;
        let newlines = 0;
        i += 2;
        while (i < n && depth > 0) {
          const c = src.charCodeAt(i);
          if (c === 47 && src.charCodeAt(i + 1) === 42) { depth++; i += 2; }
          else if (c === 42 && src.charCodeAt(i + 1) === 47) { depth--; i += 2; }
          else { if (c === 10) newlines++; i++; }
        }
        if (newlines > 0) chunks.push('\n'.repeat(newlines));
        keepStart = i;
        continue;
      }
    }
    i++;
  }
  if (keepStart === 0) return src;
  if (keepStart < n) chunks.push(src.slice(keepStart));
  return chunks.join('');
}

/**
 * Compiler-faithful Swift `#if os(macOS)` / `#if os(iOS)` conditional filter.
 * Unknown conditions (e.g. `#if DEBUG`, `#if canImport(...)`) are kept conservatively.
 */
function filterSwiftForOS(src, targetOS) {
  const lines = stripComments(src).split('\n');
  const stack = [];
  const out = [];

  const evalCond = (cond) => {
    const c = cond.trim();
    if (c === 'os(macOS)') return targetOS === 'macOS';
    if (c === 'os(iOS)') return targetOS === 'iOS';
    if (c === '!os(macOS)') return targetOS !== 'macOS';
    if (c === '!os(iOS)') return targetOS !== 'iOS';
    if (c.includes('os(macOS)') && !c.includes('os(iOS)') && !c.includes('!os(macOS)')) {
      return targetOS === 'macOS';
    }
    if (c.includes('os(iOS)') && !c.includes('os(macOS)') && !c.includes('!os(iOS)')) {
      return targetOS === 'iOS';
    }
    return true;
  };

  for (const line of lines) {
    const t = line.trim();
    const parentActive = stack.length === 0 ? true : stack[stack.length - 1].active;
    if (t.startsWith('#if ')) {
      const val = parentActive && evalCond(t.slice(4));
      stack.push({ active: val, anyTaken: val, parentActive });
    } else if (t.startsWith('#elseif ')) {
      const top = stack[stack.length - 1];
      if (top) {
        const val = top.parentActive && !top.anyTaken && evalCond(t.slice(8));
        top.active = val;
        if (val) top.anyTaken = true;
      }
    } else if (t === '#else' || t.startsWith('#else ')) {
      const top = stack[stack.length - 1];
      if (top) {
        top.active = top.parentActive && !top.anyTaken;
        top.anyTaken = true;
      }
    } else if (t === '#endif' || t.startsWith('#endif ')) {
      stack.pop();
    } else if (parentActive) {
      out.push(line);
    }
  }
  return out.join('\n');
}

function readCorpus(dir, ext) {
  return walk(dir, ext)
    .map((f) => stripComments(fs.readFileSync(f, 'utf8')))
    .join('\n');
}

function readAppleCorpora() {
  const files = walk(path.join(ROOT, 'apple', 'Yuyue'), '.swift').filter(
    (f) => path.basename(f) !== 'DebugSeed.swift',
  );
  const macChunks = [];
  const iosChunks = [];
  const macCoreChunks = [];
  const iosCoreChunks = [];
  for (const f of files) {
    const src = fs.readFileSync(f, 'utf8');
    const m = filterSwiftForOS(src, 'macOS');
    const i = filterSwiftForOS(src, 'iOS');
    macChunks.push(m);
    iosChunks.push(i);
    if (/\bimport\s+YuyueCore\b/.test(src)) {
      macCoreChunks.push(m);
      iosCoreChunks.push(i);
    }
  }
  return {
    mac: macChunks.join('\n'),
    ios: iosChunks.join('\n'),
    macCore: macCoreChunks.join('\n'),
    iosCore: iosCoreChunks.join('\n'),
  };
}

function snakeToCamel(s) {
  return s.replace(/_([a-z0-9])/g, (_, c) => c.toUpperCase());
}

function snakeToPascal(s) {
  const c = snakeToCamel(s);
  return c.charAt(0).toUpperCase() + c.slice(1);
}

/** Extract `pub fn <name>(` inside `#[uniffi::export] impl YuyueCore { ... }` blocks. */
function extractUniffiCoreMethods() {
  const files = walk(path.join(ROOT, 'core', 'yuyue-core', 'src'), '.rs');
  const methods = new Map();

  for (const file of files) {
    const src = fs.readFileSync(file, 'utf8');
    const rel = path.relative(path.join(ROOT, 'core', 'yuyue-core', 'src'), file).replace(/\\/g, '/');
    const re = /#\[uniffi::export[^\]]*\]\s*impl\s+YuyueCore\s*\{/g;
    let m;
    while ((m = re.exec(src)) !== null) {
      let depth = 1;
      let i = m.index + m[0].length;
      while (i < src.length && depth > 0) {
        if (src[i] === '{') depth++;
        else if (src[i] === '}') depth--;
        i++;
      }
      const block = src.slice(m.index + m[0].length, i - 1);
      const fnRe = /pub\s+fn\s+([a-z0-9_]+)\s*\(/g;
      let fm;
      while ((fm = fnRe.exec(block)) !== null) {
        methods.set(fm[1], rel);
      }
    }
  }
  return [...methods.entries()].sort((a, b) => a[0].localeCompare(b[0]));
}

/** Extract top-level `#[uniffi::export] pub fn <name>(` outside impl blocks. */
function extractUniffiFreeFunctions() {
  const files = walk(path.join(ROOT, 'core', 'yuyue-core', 'src'), '.rs');
  const fns = new Map();

  for (const file of files) {
    const src = fs.readFileSync(file, 'utf8');
    const rel = path.relative(path.join(ROOT, 'core', 'yuyue-core', 'src'), file).replace(/\\/g, '/');
    const re = /#\[uniffi::export[^\]]*\]\s*(?:#\[[^\]]*\]\s*)*pub\s+fn\s+([a-z0-9_]+)\s*\(/g;
    let m;
    while ((m = re.exec(src)) !== null) {
      fns.set(m[1], rel);
    }
  }
  return [...fns.entries()].sort((a, b) => a[0].localeCompare(b[0]));
}

/** Extract public `window.yy.<method>` calls from `reader/src/main.ts`. */
function extractReaderApiMethods() {
  const src = fs.readFileSync(path.join(ROOT, 'reader', 'src', 'main.ts'), 'utf8');
  const start = src.indexOf('const api = {');
  const end = src.indexOf('declare global', start);
  const block = src.slice(start, end);
  const cut = block.indexOf('// Not part of the contract');
  const contractBlock = cut > 0 ? block.slice(0, cut) : block;
  const methods = [];
  const re = /^\s{2}([a-zA-Z0-9_]+)\s*\(/gm;
  let m;
  while ((m = re.exec(contractBlock)) !== null) {
    methods.push(m[1]);
  }
  return [...new Set(methods)].sort();
}

function extractBridgeRows() {
  const schema = JSON.parse(
    fs.readFileSync(path.join(ROOT, 'reader', 'schema', 'bridge-messages.schema.json'), 'utf8'),
  );
  const appleSectionPage = fs.readFileSync(
    path.join(ROOT, 'apple', 'Yuyue', 'Reader', 'SectionPage.swift'),
    'utf8',
  );
  const appleKindMatch = /enum\s+Kind\s*:\s*String[^{]*\{([\s\S]*?)\}/.exec(appleSectionPage);
  const appleKindBlock = appleKindMatch ? appleKindMatch[1] : '';
  const applePagerRaw = fs.readFileSync(
    path.join(ROOT, 'apple', 'Yuyue', 'Reader', 'ReaderPager.swift'),
    'utf8',
  );
  const applePagerMac = filterSwiftForOS(applePagerRaw, 'macOS');
  const applePagerIos = filterSwiftForOS(applePagerRaw, 'iOS');

  const androidPager = stripComments(
    fs.readFileSync(
      path.join(ROOT, 'android', 'app', 'src', 'main', 'java', 'app', 'yuyue', 'reader', 'ReaderPager.kt'),
      'utf8',
    ),
  );
  const windowsBridge = stripComments(
    fs.readFileSync(path.join(ROOT, 'windows', 'Yuyue', 'UI', 'Reader', 'ReaderPaneView.Bridge.cs'), 'utf8') +
      '\n' +
      fs.readFileSync(path.join(ROOT, 'windows', 'Yuyue', 'Reader', 'ReaderPagerHost.cs'), 'utf8') +
      '\n' +
      fs.readFileSync(path.join(ROOT, 'windows', 'Yuyue', 'Reader', 'ReaderWebViewHost.cs'), 'utf8'),
  );

  return schema['x-message-types'].map((t) => {
    const kindPresent = new RegExp(`\\b${t}\\b`).test(appleKindBlock);
    const macHandled = kindPresent && (applePagerMac.includes(`.${t}`) || t === 'log');
    const iosHandled = kindPresent && (applePagerIos.includes(`.${t}`) || t === 'log');
    return {
      id: t,
      mac: macHandled,
      ios: iosHandled,
      android: androidPager.includes(`"${t}"`),
      windows: windowsBridge.includes(`"${t}"`),
    };
  });
}

function missingPlatforms(row) {
  return PLATFORMS.filter((p) => !row[p]);
}

function sameList(a, b) {
  if (a.length !== b.length) return false;
  const sa = [...a].sort();
  const sb = [...b].sort();
  return sa.every((v, idx) => v === sb[idx]);
}

function formatFlags(row) {
  return `${row.mac ? 'M' : '-'}${row.ios ? 'I' : '-'} ${row.android ? 'K' : '-'} ${row.windows ? 'W' : '-'}`;
}

function loadExceptions() {
  if (!fs.existsSync(EXCEPTIONS_PATH)) return null;
  return JSON.parse(fs.readFileSync(EXCEPTIONS_PATH, 'utf8'));
}

function validateSection(sectionName, rows, declaredMap, errors, summary) {
  const seen = new Set();
  for (const row of rows) {
    seen.add(row.id);
    const actualMissing = missingPlatforms(row);
    const entry = declaredMap[row.id];

    if (actualMissing.length === 0) {
      if (entry) {
        errors.push(
          `[STALE] ${sectionName}.${row.id}: covered on all 4 platforms now — remove stale entry from docs/parity-exceptions.json`,
        );
      }
      continue;
    }

    if (!entry) {
      errors.push(
        `[UNDOCUMENTED] ${sectionName}.${row.id} (${formatFlags(row)}) missing on [${actualMissing.join(', ')}] — wire on missing platforms or register explicitly in docs/parity-exceptions.json`,
      );
      summary.undocumented.push({ section: sectionName, ...row, missing: actualMissing });
      continue;
    }

    if (!VALID_CATEGORIES.has(entry.category)) {
      errors.push(`${sectionName}.${row.id}: invalid category "${entry.category}" in docs/parity-exceptions.json`);
    }
    if (!entry.reason || !String(entry.reason).trim()) {
      errors.push(`${sectionName}.${row.id}: empty reason in docs/parity-exceptions.json`);
    }
    if (!Array.isArray(entry.missing) || entry.missing.some((p) => !PLATFORMS.includes(p))) {
      errors.push(`${sectionName}.${row.id}: invalid "missing" platform array in docs/parity-exceptions.json`);
    } else if (!sameList(actualMissing, entry.missing)) {
      const newlyMissing = actualMissing.filter((p) => !entry.missing.includes(p));
      const newlyCovered = entry.missing.filter((p) => !actualMissing.includes(p));
      const hint = [
        newlyMissing.length ? `regression on [${newlyMissing.join(', ')}]` : '',
        newlyCovered.length ? `now covered on [${newlyCovered.join(', ')}]` : '',
      ]
        .filter(Boolean)
        .join('; ');
      errors.push(
        `[DRIFT] ${sectionName}.${row.id}: actual missing [${actualMissing.join(', ')}] != declared [${entry.missing.join(', ')}] (${hint})`,
      );
    }

    if (VALID_CATEGORIES.has(entry.category)) {
      summary.byCategory[entry.category].push({
        section: sectionName,
        id: row.id,
        module: row.module || '',
        missing: actualMissing,
        flags: formatFlags(row),
        reason: entry.reason,
      });
    }
    if (NO_GAPS && entry.category === 'tracked_gap') {
      errors.push(
        `[TRACKED_GAP] ${sectionName}.${row.id} missing on [${actualMissing.join(', ')}] (--no-gaps enabled): ${entry.reason}`,
      );
    }
  }

  for (const key of Object.keys(declaredMap)) {
    if (!seen.has(key)) {
      errors.push(
        `[UNKNOWN] ${sectionName}.${key}: listed in docs/parity-exceptions.json but symbol no longer exists`,
      );
    }
  }
}

function collectMemberCalls(corpus) {
  const calls = new Set();
  const re = /(?:\.|::)([A-Za-z_][A-Za-z0-9_]*)\s*\(/g;
  let m;
  while ((m = re.exec(corpus)) !== null) {
    calls.add(m[1]);
  }
  return calls;
}

function collectReaderCalls(corpus) {
  const calls = new Set();
  const re = /\byy\??\.([A-Za-z_][A-Za-z0-9_]*)\s*\(/g;
  let m;
  while ((m = re.exec(corpus)) !== null) {
    calls.add(m[1]);
  }
  return calls;
}

function collectSwiftFreeCalls(corpus) {
  const calls = new Set();
  const re = /\b([A-Za-z_][A-Za-z0-9_]*)\s*\(/g;
  let m;
  while ((m = re.exec(corpus)) !== null) {
    const idx = m.index;
    const prev = idx > 0 ? corpus[idx - 1] : '';
    if (prev === '.') {
      if (corpus.slice(Math.max(0, idx - 10), idx) === 'YuyueCore.') {
        calls.add(m[1]);
      }
      continue;
    }
    const lineStart = corpus.lastIndexOf('\n', idx) + 1;
    const before = corpus.slice(lineStart, idx);
    if (/\bfunc\s+$/.test(before)) continue;
    calls.add(m[1]);
  }
  return calls;
}

function collectKotlinFreeCalls(corpus) {
  const calls = new Set();
  const re = /\b(?:import\s+uniffi\.yuyue_core\.|uniffi\.yuyue_core\.)([A-Za-z_][A-Za-z0-9_]*)\b/g;
  let m;
  while ((m = re.exec(corpus)) !== null) {
    calls.add(m[1]);
  }
  return calls;
}

function collectCSharpFreeCalls(corpus) {
  const calls = new Set();
  const re = /\bYuyueCoreMethods\.([A-Za-z_][A-Za-z0-9_]*)\s*\(/g;
  let m;
  while ((m = re.exec(corpus)) !== null) {
    calls.add(m[1]);
  }
  return calls;
}

function main() {
  const { mac: appleMac, ios: appleIos, macCore: appleMacCore, iosCore: appleIosCore } = readAppleCorpora();
  const android = readCorpus(path.join(ROOT, 'android', 'app', 'src', 'main', 'java', 'app', 'yuyue'), '.kt');
  const windows = readCorpus(path.join(ROOT, 'windows', 'Yuyue'), '.cs');

  const macMembers = collectMemberCalls(appleMac);
  const iosMembers = collectMemberCalls(appleIos);
  const androidMembers = collectMemberCalls(android);
  const windowsMembers = collectMemberCalls(windows);

  const macFree = collectSwiftFreeCalls(appleMacCore);
  const iosFree = collectSwiftFreeCalls(appleIosCore);
  const androidFree = collectKotlinFreeCalls(android);
  const windowsFree = collectCSharpFreeCalls(windows);

  const macReader = collectReaderCalls(appleMac);
  const iosReader = collectReaderCalls(appleIos);
  const androidReader = collectReaderCalls(android);
  const windowsReader = collectReaderCalls(windows);

  // 1. Core UniFFI methods
  const coreRows = extractUniffiCoreMethods().map(([snake, mod]) => {
    const camel = snakeToCamel(snake);
    const pascal = snakeToPascal(snake);
    return {
      id: snake,
      module: mod,
      mac: macMembers.has(camel),
      ios: iosMembers.has(camel),
      android: androidMembers.has(camel),
      windows: windowsMembers.has(pascal),
    };
  });

  // 2. Top-level Core UniFFI free functions
  const coreFnRows = extractUniffiFreeFunctions().map(([snake, mod]) => {
    const camel = snakeToCamel(snake);
    const pascal = snakeToPascal(snake);
    return {
      id: snake,
      module: mod,
      mac: macFree.has(camel),
      ios: iosFree.has(camel),
      android: androidFree.has(camel),
      windows: windowsFree.has(pascal),
    };
  });

  // 3. Reader JS API (`window.yy.<fn>`)
  const readerRows = extractReaderApiMethods().map((m) => ({
    id: `yy.${m}`,
    mac: macReader.has(m),
    ios: iosReader.has(m),
    android: androidReader.has(m),
    windows: windowsReader.has(m),
  }));

  // 4. Reader -> Native bridge messages
  const bridgeRows = extractBridgeRows();

  const exceptions = loadExceptions();
  const errors = [];
  const summary = {
    undocumented: [],
    byCategory: {
      platform_only: [],
      equivalent_api: [],
      cli_or_internal: [],
      tracked_gap: [],
    },
  };

  if (!exceptions) {
    errors.push('Missing docs/parity-exceptions.json');
  } else {
    if (exceptions.schema_version !== 1) {
      errors.push(`docs/parity-exceptions.json: schema_version must be 1, got ${exceptions.schema_version}`);
    }
    validateSection('core_methods', coreRows, exceptions.core_methods || {}, errors, summary);
    validateSection('core_functions', coreFnRows, exceptions.core_functions || {}, errors, summary);
    validateSection('reader_api', readerRows, exceptions.reader_api || {}, errors, summary);
    validateSection('bridge_messages', bridgeRows, exceptions.bridge_messages || {}, errors, summary);
  }

  if (JSON_OUT) {
    console.log(
      JSON.stringify(
        {
          platforms: PLATFORMS,
          coreMethods: coreRows,
          coreFunctions: coreFnRows,
          readerApi: readerRows,
          bridgeMessages: bridgeRows,
          summary,
          errors,
        },
        null,
        2,
      ),
    );
    return;
  }

  const countTrue = (rows, k) => rows.filter((r) => r[k]).length;
  const printCoverage = (title, rows) => {
    console.log(`=== ${title} (${rows.length}) ===`);
    console.log(
      `Mac: ${countTrue(rows, 'mac')}/${rows.length} | iOS: ${countTrue(rows, 'ios')}/${rows.length} | Android: ${countTrue(rows, 'android')}/${rows.length} | Windows: ${countTrue(rows, 'windows')}/${rows.length}`,
    );
  };

  printCoverage('1. YuyueCore UniFFI Methods', coreRows);
  printCoverage('2. Top-level UniFFI Functions', coreFnRows);
  printCoverage('3. Reader JS API (window.yy.*)', readerRows);
  printCoverage('4. Reader -> Native Bridge Messages', bridgeRows);

  console.log('\n=== Parity Exceptions Breakdown ===');
  console.log(
    `platform_only: ${summary.byCategory.platform_only.length} | equivalent_api: ${summary.byCategory.equivalent_api.length} | cli_or_internal: ${summary.byCategory.cli_or_internal.length} | tracked_gap: ${summary.byCategory.tracked_gap.length}`,
  );

  if (summary.byCategory.tracked_gap.length) {
    console.log(`\nTracked Cross-Platform Gaps (${summary.byCategory.tracked_gap.length}):`);
    for (const g of summary.byCategory.tracked_gap) {
      const mod = g.module ? ` (${g.module})` : '';
      console.log(`  [${g.flags}] ${g.section}.${g.id}${mod} -> missing: ${g.missing.join(', ')}`);
    }
  }

  if (errors.length) {
    console.error(`\nAPI Parity Gate FAILED (${errors.length} issue${errors.length === 1 ? '' : 's'}):`);
    for (const e of errors) console.error(`  - ${e}`);
    if (!REPORT_ONLY) process.exit(1);
  } else {
    console.log('\nAPI Parity Gate PASSED.');
  }
}

main();
