#!/usr/bin/env node
/**
 * Layer 4 CI validator (offline, zero API calls, zero npm dependencies):
 *  - Scans every `e2e/tests/**\/*.e2e.ts` test file
 *  - Verifies required JSDoc metadata (@id, @title, @testing-ref, @parity, @platforms)
 *  - Verifies unique @id values and allowed platform names
 *  - Verifies every @parity ID exists in `docs/parity.yaml`
 *  - Verifies every @fixtures entry exists under `fixtures/`
 *  - Verifies every file registers at least one `test(` and at least one assertion (`expect(` or `agent.assert(`)
 *  - Verifies `e2e/e2e.config.ts` and `e2e/engines/windows-desktop.ts` are present
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const E2E_DIR = path.resolve(HERE, '..');
const REPO_ROOT = path.resolve(E2E_DIR, '..');
const TESTS_DIR = path.join(E2E_DIR, 'tests');
const PARITY_PATH = path.join(REPO_ROOT, 'docs', 'parity.yaml');

const ALLOWED_PLATFORMS = new Set(['windows', 'macos', 'android', 'ios', 'web']);

function loadParityIds() {
  const raw = fs.readFileSync(PARITY_PATH, 'utf8');
  const ids = new Set();
  for (const line of raw.split(/\r?\n/)) {
    const m = /^\s{2}-\s+id:\s+(.+?)\s*$/.exec(line);
    if (m) ids.add(m[1].replace(/^['"]|['"]$/g, ''));
  }
  return ids;
}

function collectTestFiles(dir) {
  const out = [];
  if (!fs.existsSync(dir)) return out;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      out.push(...collectTestFiles(full));
    } else if (entry.isFile() && entry.name.endsWith('.e2e.ts')) {
      out.push(full);
    }
  }
  return out;
}

function parseMetaHeader(source) {
  const match = /^\s*\/\*\*([\s\S]*?)\*\//.exec(source);
  const meta = {
    id: '',
    title: '',
    testingRef: '',
    parityIds: [],
    fixtures: [],
    platforms: [],
  };
  if (!match) return meta;

  const splitList = (val) =>
    val
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean);

  for (const rawLine of match[1].split(/\r?\n/)) {
    const line = rawLine.replace(/^\s*\*?\s?/, '').trim();
    if (!line.startsWith('@')) continue;
    const m = /^@([a-z-]+)(?:\s+(.*))?$/i.exec(line);
    if (!m) continue;
    const key = m[1].toLowerCase();
    const val = (m[2] || '').trim();
    switch (key) {
      case 'id':
        meta.id = val;
        break;
      case 'title':
        meta.title = val;
        break;
      case 'testing-ref':
        meta.testingRef = val;
        break;
      case 'parity':
        meta.parityIds.push(...splitList(val));
        break;
      case 'fixtures':
        meta.fixtures.push(...splitList(val));
        break;
      case 'platforms':
        meta.platforms.push(...splitList(val));
        break;
      default:
        break;
    }
  }
  return meta;
}

function stripComments(source) {
  return source
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/(^|[^:\\])\/\/.*$/gm, '$1');
}

function main() {
  const errors = [];

  for (const requiredFile of [
    path.join(E2E_DIR, 'package.json'),
    path.join(E2E_DIR, 'e2e.config.ts'),
    path.join(E2E_DIR, 'engines', 'windows-desktop.ts'),
    path.join(E2E_DIR, 'engines', 'windows-uia-helper.ps1'),
  ]) {
    if (!fs.existsSync(requiredFile)) {
      errors.push(`Missing required e2e file: ${path.relative(REPO_ROOT, requiredFile)}`);
    }
  }

  const parityIds = loadParityIds();
  const files = collectTestFiles(TESTS_DIR);
  if (!files.length) {
    errors.push('No *.e2e.ts files found under e2e/tests/');
  }

  const seenIds = new Set();
  let crossPlatformCount = 0;
  let windowsReleaseCount = 0;
  let totalTests = 0;
  let totalAssertions = 0;

  for (const full of files) {
    const rel = path.relative(TESTS_DIR, full).replace(/\\/g, '/');
    const source = fs.readFileSync(full, 'utf8');
    const codeOnly = stripComments(source);
    const meta = parseMetaHeader(source);

    if (rel.startsWith('windows/')) windowsReleaseCount++;
    else crossPlatformCount++;

    if (!meta.id) errors.push(`${rel}: missing @id metadata header`);
    else if (seenIds.has(meta.id)) errors.push(`${rel}: duplicate @id "${meta.id}"`);
    else seenIds.add(meta.id);

    if (!meta.title) errors.push(`${rel}: missing @title metadata header`);
    if (!meta.testingRef) errors.push(`${rel}: missing @testing-ref metadata header`);
    if (!meta.parityIds.length) errors.push(`${rel}: missing @parity metadata header`);
    if (!meta.platforms.length) errors.push(`${rel}: missing @platforms metadata header`);

    for (const pid of meta.parityIds) {
      if (!parityIds.has(pid)) {
        errors.push(`${rel}: @parity "${pid}" does not exist in docs/parity.yaml`);
      }
    }

    for (const fx of meta.fixtures) {
      const absFx = path.join(REPO_ROOT, 'fixtures', fx);
      if (!fs.existsSync(absFx)) {
        errors.push(`${rel}: missing fixture fixtures/${fx}`);
      } else {
        const baseName = path.basename(fx);
        if (!codeOnly.includes(baseName)) {
          errors.push(`${rel}: declared @fixtures "${fx}" is never referenced in test body`);
        }
      }
    }

    for (const p of meta.platforms) {
      if (!ALLOWED_PLATFORMS.has(p)) {
        errors.push(`${rel}: unknown @platforms entry "${p}"`);
      }
    }

    const testMatches = codeOnly.match(/\btest\s*\(/g) || [];
    const expectMatches = codeOnly.match(/\bexpect\s*\(/g) || [];
    const agentAssertMatches = codeOnly.match(/\bagent\.assert\s*\(/g) || [];
    const assertCount = expectMatches.length + agentAssertMatches.length;

    totalTests += testMatches.length;
    totalAssertions += assertCount;

    if (testMatches.length === 0) {
      errors.push(`${rel}: file declares no test() cases`);
    }
    if (assertCount === 0) {
      errors.push(`${rel}: file must contain at least one expect() or agent.assert() check`);
    }
  }

  console.log(
    `e2e suite: ${files.length} files (${crossPlatformCount} Layer 4 cross-platform + ${windowsReleaseCount} Windows release), ${totalTests} tests, ${totalAssertions} assertions`,
  );

  if (errors.length) {
    console.error(`\ne2e suite validation FAILED (${errors.length} issue${errors.length === 1 ? '' : 's'}):`);
    for (const e of errors) console.error(`  - ${e}`);
    process.exit(1);
  }
  console.log('e2e suite validation PASSED.');
}

main();
