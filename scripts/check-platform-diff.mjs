#!/usr/bin/env node
/**
 * Cross-platform PR / Commit / Pre-release Diff Parity Guard.
 *
 * Catches UI-level feature drift that bypasses Core/Reader APIs (for example,
 * restyling a shelf badge on Apple + Android while forgetting Windows, or
 * adding a Core/Reader feature and wiring only 1 or 2 native shells).
 *
 * Checks:
 *  1. Shared-layer partial wiring:
 *     If a diff changes `core/yuyue-core/src/` or `reader/src/` AND touches
 *     some (1 or 2) native shells, flag the untouched native shell(s).
 *  2. Partial feature rollout (`feat` commits/PRs):
 *     If a `feat` change without a single-platform scope (`feat(mac):`,
 *     `feat(ios):`, `feat(apple):`, `feat(android):`, `feat(windows):`,
 *     `feat(desktop):`, `feat(mobile):`) touches 1 or 2 of the 3 native shells
 *     (Apple / Android / Windows), flag the missing native shell(s).
 *
 * Explicit acknowledgement (for intentional platform-only work):
 *  Include `Platform-Parity: <reason>` in the PR body or commit message
 *  (e.g. `Platform-Parity: desktop-only (macOS + Windows)` or
 *  `Platform-Parity: tracked gap in docs/parity.yaml`).
 *
 * Usage:
 *   node scripts/check-platform-diff.mjs --base <ref> --head <ref> [--title "..."] [--body-env PR_BODY]
 *   node scripts/check-platform-diff.mjs --working-tree
 *   node scripts/check-platform-diff.mjs --since-tag [tag]   # pre-release audit report
 *   node scripts/check-platform-diff.mjs --report ...        # never exit non-zero
 */

import { execFileSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const SINGLE_PLATFORM_SCOPES = new Set([
  'mac',
  'macos',
  'ios',
  'apple',
  'android',
  'windows',
  'win',
  'desktop',
  'mobile',
  'web',
]);

function git(args) {
  return execFileSync('git', args, { cwd: ROOT, encoding: 'utf8' }).trim();
}

function parseArgs(argv) {
  const opts = {
    base: null,
    head: 'HEAD',
    title: '',
    body: '',
    workingTree: false,
    sinceTag: false,
    tag: null,
    reportOnly: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--base') opts.base = argv[++i];
    else if (a === '--head') opts.head = argv[++i];
    else if (a === '--title') opts.title = argv[++i] || '';
    else if (a === '--body-env') opts.body = process.env[argv[++i]] || '';
    else if (a === '--working-tree') opts.workingTree = true;
    else if (a === '--since-tag') {
      opts.sinceTag = true;
      if (argv[i + 1] && !argv[i + 1].startsWith('--')) opts.tag = argv[++i];
    } else if (a === '--report') opts.reportOnly = true;
  }
  return opts;
}

/**
 * Classifies changed repo-relative file paths into architectural surfaces.
 * Ignores pure l10n, version bump, test-only, and generated files so they
 * don't distort feature-wiring detection.
 */
function classifyFiles(files) {
  const touched = {
    core: false,
    reader: false,
    apple: false,
    mac: false,
    ios: false,
    android: false,
    windows: false,
  };

  for (const f of files) {
    if (!f) continue;
    // Ignore pure localization & release metadata files for code-parity classification
    if (
      f.endsWith('.xcstrings') ||
      f.includes('/l10n/') ||
      f.includes('/L10n/') ||
      f === 'apple/project.yml' ||
      f === 'android/app/build.gradle.kts' ||
      f === 'windows/Yuyue/Yuyue.csproj'
    ) {
      continue;
    }

    if (f.startsWith('core/yuyue-core/src/')) touched.core = true;
    if (f.startsWith('reader/src/')) touched.reader = true;

    if (f.startsWith('apple/Yuyue/') && f.endsWith('.swift')) {
      touched.apple = true;
      const base = path.basename(f);
      if (f.startsWith('apple/Yuyue/Phone/') || base.startsWith('Phone')) {
        touched.ios = true;
      } else if (base.startsWith('Mac')) {
        touched.mac = true;
      } else {
        touched.mac = true;
        touched.ios = true;
      }
    }

    if (f.startsWith('android/app/src/main/java/') && f.endsWith('.kt')) {
      touched.android = true;
    }

    if (f.startsWith('windows/Yuyue/') && (f.endsWith('.cs') || f.endsWith('.xaml'))) {
      touched.windows = true;
    }
  }

  return touched;
}

function parseConventionalHeader(header) {
  const m = /^([a-z]+)(?:\(([^)]+)\))?!?:\s*(.+)$/i.exec(header.trim());
  if (!m) return { type: '', scope: '', subject: header.trim() };
  return { type: m[1].toLowerCase(), scope: (m[2] || '').toLowerCase(), subject: m[3] };
}

function hasExplicitParityAck(text) {
  return /^\s*Platform-Parity:\s*\S+/im.test(text || '');
}

function formatMatrix(t) {
  return `${t.core ? 'C' : '-'}${t.reader ? 'R' : '-'} | ${t.mac ? 'M' : '-'}${t.ios ? 'I' : '-'} ${t.android ? 'K' : '-'} ${t.windows ? 'W' : '-'}`;
}

function evaluateDiff({ files, header, text }) {
  const t = classifyFiles(files);
  const nativeShells = ['apple', 'android', 'windows'];
  const presentShells = nativeShells.filter((s) => t[s]);
  const missingShells = nativeShells.filter((s) => !t[s]);
  const issues = [];

  if (presentShells.length === 0 || missingShells.length === 0) {
    return { touched: t, issues, acked: false };
  }

  const acked = hasExplicitParityAck(text);
  const parsed = parseConventionalHeader(header);
  const isSinglePlatformScoped = parsed.scope && SINGLE_PLATFORM_SCOPES.has(parsed.scope);
  const isDesktopOnlyTouch = t.mac && !t.ios && !t.android && t.windows;
  const isMobileOnlyTouch = !t.mac && t.ios && t.android && !t.windows;

  // Rule 1: Shared contract changed + partial native shell wiring
  if ((t.core || t.reader) && presentShells.length > 0 && missingShells.length > 0) {
    if (!acked && !isSinglePlatformScoped) {
      issues.push(
        `Shared layer (${[t.core && 'core', t.reader && 'reader'].filter(Boolean).join('+')}) changed with partial native wiring [${formatMatrix(t)}]: missing [${missingShells.join(', ')}]`,
      );
    }
  }

  // Rule 2: Cross-platform `feat` touching only a subset of native shells
  if (parsed.type === 'feat' && !isSinglePlatformScoped && !acked) {
    if (presentShells.length === 2 && !isDesktopOnlyTouch && !isMobileOnlyTouch) {
      issues.push(
        `Cross-platform feat "${header}" touched [${presentShells.join(', ')}] but omitted [${missingShells.join(', ')}]`,
      );
    } else if (presentShells.length === 1 && !t.core && !t.reader) {
      issues.push(
        `Unscoped/cross-platform feat "${header}" touched only [${presentShells[0]}] (missing [${missingShells.join(', ')}]); use a platform scope or add "Platform-Parity: <reason>"`,
      );
    }
  }

  return { touched: t, issues, acked };
}

function runSinceTag(tagArg) {
  const tag = tagArg || git(['describe', '--tags', '--abbrev=0']);
  const range = `${tag}..HEAD`;
  const raw = git(['log', '--format=%H%x1f%h%x1f%ad%x1f%s%x1f%b%x1e', '--date=short', range]);
  const commits = raw
    .split('\x1e')
    .map((s) => s.trim())
    .filter(Boolean);

  console.log(`Pre-release platform diff audit (${range}, ${commits.length} commits):`);
  console.log('Commit   Date        CR | MI K W  Subject');
  const flagged = [];

  for (const entry of commits) {
    const [full, short, date, subject, body] = entry.split('\x1f');
    const parsed = parseConventionalHeader(subject || '');
    if (parsed.type !== 'feat') continue;
    const files = git(['show', '--pretty=', '--name-only', full]).split('\n').filter(Boolean);
    const res = evaluateDiff({ files, header: subject, text: `${subject}\n${body || ''}` });
    const mark = res.issues.length ? ' [!]' : '';
    console.log(`${short} ${date}  ${formatMatrix(res.touched)}  ${subject}${mark}`);
    if (res.issues.length) flagged.push({ short, subject, issues: res.issues });
  }

  if (flagged.length) {
    console.log(`\nFlagged partial-platform feat commits since ${tag} (${flagged.length}):`);
    for (const f of flagged) {
      for (const iss of f.issues) console.log(`  - ${f.short}: ${iss}`);
    }
    return flagged.length;
  }
  console.log(`\nNo unacknowledged partial-platform feat commits since ${tag}.`);
  return 0;
}

function main() {
  const opts = parseArgs(process.argv.slice(2));

  if (opts.sinceTag) {
    const count = runSinceTag(opts.tag);
    if (count > 0 && !opts.reportOnly) process.exit(1);
    return;
  }

  let files = [];
  let header = opts.title;
  let text = opts.body;

  if (opts.workingTree) {
    const status = git(['status', '--porcelain']);
    files = status
      .split('\n')
      .filter(Boolean)
      .map((line) => line.slice(3).trim().replace(/^.* -> /, ''));
    header = header || 'working-tree';
  } else if (opts.base) {
    files = git(['diff', '--name-only', `${opts.base}...${opts.head}`]).split('\n').filter(Boolean);
    const commitMsgs = git(['log', '--format=%s%n%b', `${opts.base}..${opts.head}`]);
    if (!header) {
      header = git(['log', '-n', '1', '--format=%s', opts.head]);
    }
    text = `${opts.title}\n${opts.body}\n${commitMsgs}`;
  } else {
    // Default: inspect HEAD commit
    files = git(['show', '--pretty=', '--name-only', 'HEAD']).split('\n').filter(Boolean);
    header = header || git(['log', '-n', '1', '--format=%s', 'HEAD']);
    text = `${header}\n${git(['log', '-n', '1', '--format=%b', 'HEAD'])}`;
  }

  const res = evaluateDiff({ files, header, text });
  console.log(`Platform diff coverage [${formatMatrix(res.touched)}] (${files.length} changed files)`);
  if (res.acked) {
    console.log('Platform-Parity acknowledgement present.');
  }

  if (res.issues.length) {
    console.error('\nPlatform Diff Parity Check FAILED:');
    for (const iss of res.issues) console.error(`  - ${iss}`);
    console.error(
      'Fix: wire the missing platform(s), or explicitly state why in the PR description / commit message with:\n  Platform-Parity: <reason>',
    );
    if (!opts.reportOnly) process.exit(1);
  } else {
    console.log('Platform Diff Parity Check PASSED.');
  }
}

main();
