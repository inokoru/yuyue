#!/usr/bin/env node
/**
 * Deterministic Cross-Platform Motion Quality Guard (zero deps, zero LLM).
 *
 * Enforces `docs/motion-spec.md` across Apple (Swift), Android (Kotlin),
 * Windows (C#/XAML), and Reader WebView (CSS/TS):
 *   - Blocks ease-in curves (`EasingMode.EaseIn`, `.easeIn`, CSS `ease-in`)
 *   - Blocks CSS `transition: all` and layout-thrashing `@keyframes` (`width`/`height`/`top`/`left`/`margin`/`padding`)
 *   - Blocks WinUI `EnableDependentAnimation = true`
 *   - Blocks zero-origin `scale(0)` / `.scaleEffect(0)` pops
 *   - Blocks bare positive-duration Compose `tween(N)` without explicit easing (defaults to FastOutSlowIn)
 *   - Blocks WinUI DrillIn `it / 6` horizontal micro-slides in Android navigation
 *   - Blocks raw `behavior: 'smooth'` in `reader/src/` bypassing reduced-motion / e-ink
 *
 * Usage:
 *   node scripts/check-motion.mjs
 *   node scripts/check-motion.mjs --diff
 *   node scripts/check-motion.mjs --base <ref> --head <ref>
 *   node scripts/check-motion.mjs --expect-hits scripts/fixtures/motion-regressions
 *   node scripts/check-motion.mjs --update-baseline
 */

import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASELINE_PATH = path.join(ROOT, 'docs', 'motion-baseline.json');

const SCAN_ROOTS = [
  'apple/Yuyue',
  'android/app/src/main/java',
  'windows/Yuyue',
  'reader/src',
];

const SOURCE_EXT = new Set(['.swift', '.kt', '.cs', '.xaml', '.css', '.ts']);
const SKIP_DIRS = new Set([
  '.git',
  'node_modules',
  'target',
  'build',
  'bin',
  'obj',
  'Generated',
  'generated',
  'Assets',
  'dist',
  'test',
  'Tests',
]);

const IGNORE_MARKER_RE = /motion-check:\s*ignore/i;

function rel(p) {
  return path.relative(ROOT, p).split(path.sep).join('/');
}

function isInScanScope(repoRelPath) {
  const norm = repoRelPath.split(path.sep).join('/');
  if (!SOURCE_EXT.has(path.extname(norm))) return false;
  if (norm.split('/').some((seg) => SKIP_DIRS.has(seg))) return false;
  return SCAN_ROOTS.some((root) => norm === root || norm.startsWith(root + '/'));
}

function walk(dir, out = [], includeAll = false) {
  if (!fs.existsSync(dir)) return out;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      if (!includeAll && SKIP_DIRS.has(entry.name)) continue;
      walk(full, out, includeAll);
    } else if (entry.isFile()) {
      if (SOURCE_EXT.has(path.extname(entry.name))) out.push(full);
    }
  }
  return out;
}

function stripLineComment(line, ext) {
  if (ext === '.css') return line.replace(/\/\*.*?\*\//g, '');
  if (ext === '.xaml') return line.replace(/<!--.*?-->/g, '');
  const idx = line.indexOf('//');
  return idx >= 0 ? line.slice(0, idx) : line;
}

function scanCssLayoutKeyframes(lines) {
  const hits = [];
  let inKeyframes = false;
  let braceDepth = 0;
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    if (IGNORE_MARKER_RE.test(raw)) {
      const cleaned = stripLineComment(raw, '.css');
      for (const ch of cleaned) {
        if (ch === '{') braceDepth++;
        else if (ch === '}') {
          braceDepth = Math.max(0, braceDepth - 1);
          if (braceDepth === 0) inKeyframes = false;
        }
      }
      continue;
    }
    const code = stripLineComment(raw, '.css');
    let startedOnThisLine = false;
    if (!inKeyframes && /@keyframes\b/i.test(code)) {
      inKeyframes = true;
      startedOnThisLine = true;
      braceDepth = 0;
    }
    if (inKeyframes) {
      const checkCode = startedOnThisLine ? code.replace(/^.*?@keyframes\b[^{]*\{/i, '') : code;
      if (braceDepth >= 1 || (startedOnThisLine && checkCode !== code)) {
        const m = /\b(width|height|top|left|right|bottom|margin(?:-(?:top|right|bottom|left))?|padding(?:-(?:top|right|bottom|left))?)\s*:/i.exec(
          checkCode,
        );
        if (m) {
          hits.push({
            line: i + 1,
            rule: 'no-layout-keyframes',
            hint: `CSS @keyframes 禁止动画化布局属性 (${m[1]})，请改用 transform (scaleX/scaleY/translate3d) + opacity`,
            text: raw.trim(),
          });
        }
      }
      for (const ch of code) {
        if (ch === '{') braceDepth++;
        else if (ch === '}') {
          braceDepth = Math.max(0, braceDepth - 1);
          if (braceDepth === 0) inKeyframes = false;
        }
      }
    }
  }
  return hits;
}

function scanSourceText(source, ext, allowedLines = null) {
  const lines = source.split(/\r?\n/);
  const hits = [];

  const pushHit = (lineNo, rule, hint, rawLine) => {
    if (allowedLines && !allowedLines.has(lineNo)) return;
    hits.push({ line: lineNo, rule, hint, text: rawLine.trim() });
  };

  if (ext === '.css') {
    for (const kfHit of scanCssLayoutKeyframes(lines)) {
      if (!allowedLines || allowedLines.has(kfHit.line)) hits.push(kfHit);
    }
  }

  for (let i = 0; i < lines.length; i++) {
    const lineNo = i + 1;
    const raw = lines[i];
    if (IGNORE_MARKER_RE.test(raw)) continue;
    const code = stripLineComment(raw, ext);
    if (!code.trim()) continue;

    // 1. EaseIn bans across platforms
    if (ext === '.cs' || ext === '.xaml') {
      if (/\bEasingMode\.EaseIn\b|EasingMode\s*=\s*"EaseIn"/i.test(code)) {
        pushHit(
          lineNo,
          'no-ease-in',
          '禁止使用 EasingMode.EaseIn（起步发黏）；入场与离场均使用 EaseOut 或 YYMotion Composition 缓出/弹簧',
          raw,
        );
      }
      if (/\bEnableDependentAnimation\s*=\s*(?:true|"True")/i.test(code)) {
        pushHit(
          lineNo,
          'no-dependent-animation',
          '禁止 EnableDependentAnimation = true（阻塞 UI 线程）；请改用 Composition GPU 动画或 YYMotion',
          raw,
        );
      }
    }

    if (ext === '.swift') {
      if (/\.easeIn\b(?!Out)/.test(code)) {
        pushHit(
          lineNo,
          'no-ease-in',
          '禁止 SwiftUI .easeIn（起步发黏）；请使用 YYMotion.quick / YYMotion.exit / YYMotion.standard',
          raw,
        );
      }
      if (/\.scaleEffect\(\s*0(?:\.0*)?\s*(?:[,)])/.test(code)) {
        pushHit(
          lineNo,
          'no-zero-scale',
          '禁止 .scaleEffect(0) 从零点膨胀；浮层缩放起点应在 0.92–0.96 并显式指定 anchor',
          raw,
        );
      }
    }

    if (ext === '.css') {
      if (/\btransition\s*:\s*all\b/i.test(code)) {
        pushHit(
          lineNo,
          'no-transition-all',
          '禁止 transition: all；请显式列出 transform / opacity / background-color 等目标属性',
          raw,
        );
      }
      if (/\b(?:transition|animation)[^;]*\bease-in\b(?!-out)/i.test(code)) {
        pushHit(
          lineNo,
          'no-ease-in',
          '禁止 CSS ease-in；请使用 var(--yy-ease-out) 或 ease-out',
          raw,
        );
      }
      if (/\bscale\(\s*0(?:\.0*)?\s*\)/.test(code)) {
        pushHit(
          lineNo,
          'no-zero-scale',
          '禁止 CSS scale(0)；请改用 scale(0.94) + opacity 配合触发点 transform-origin',
          raw,
        );
      }
    }

    if (ext === '.kt') {
      // Bare tween(N) with N > 0 and no easing= argument defaults to FastOutSlowInEasing (ease-in start).
      const bareTweenRe = /\btween\s*(?:<[^>]+>)?\s*\(\s*(?:durationMillis\s*=\s*)?(\d+)\s*\)/g;
      let m;
      while ((m = bareTweenRe.exec(code)) !== null) {
        const ms = Number(m[1]);
        if (ms > 0) {
          pushHit(
            lineNo,
            'no-bare-compose-tween',
            `Compose tween(${ms}) 未指定 easing 会默认 FastOutSlowInEasing（起步慢）；请用 YYMotion.* 或显式传 easing = YYMotion.EaseOut`,
            raw,
          );
        }
      }
      if (/(?:slideInHorizontally|slideOutHorizontally)[^\n]*\{\s*-?it\s*\/\s*(?:6|12)\s*\}/.test(code)) {
        pushHit(
          lineNo,
          'no-android-drill-in',
          '禁止使用 it / 6 或 it / 12 微移作为 Android 路由动画（会产生 WinUI DrillIn 感）；请使用 YYMotion.push 全屏视差弹簧',
          raw,
        );
      }
    }

    if (ext === '.ts') {
      if (/\bbehavior\s*:\s*['"]smooth['"]/.test(code)) {
        pushHit(
          lineNo,
          'no-raw-smooth-scroll',
          '禁止在 reader/src/ 中硬编码 behavior: "smooth"；请统一调用检查 reduced-motion 与墨水屏状态的辅助函数',
          raw,
        );
      }
    }
  }

  return { hits };
}

function baselineKey(hit) {
  return `${hit.rule}\0${hit.file}\0${hit.text}`;
}

function loadBaseline() {
  if (!fs.existsSync(BASELINE_PATH)) return new Set();
  const data = JSON.parse(fs.readFileSync(BASELINE_PATH, 'utf8'));
  const entries = Array.isArray(data.entries) ? data.entries : [];
  return new Set(entries.map((e) => baselineKey(e)));
}

function saveBaseline(hits) {
  const unique = new Map();
  for (const h of hits) {
    const k = baselineKey(h);
    if (!unique.has(k)) unique.set(k, { rule: h.rule, file: h.file, text: h.text });
  }
  const entries = [...unique.values()].sort((a, b) =>
    a.file.localeCompare(b.file) || a.rule.localeCompare(b.rule) || a.text.localeCompare(b.text),
  );
  const payload = {
    version: 1,
    description: 'Legacy motion baseline tracked by scripts/check-motion.mjs. Do not add new entries; fix violations per docs/motion-spec.md.',
    entries,
  };
  fs.writeFileSync(BASELINE_PATH, JSON.stringify(payload, null, 2) + '\n');
  return entries.length;
}

function git(args) {
  try {
    return execFileSync('git', args, { cwd: ROOT, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  } catch {
    return '';
  }
}

function parseAddedLinesFromDiff(diffText) {
  const map = new Map();
  let currentFile = null;
  let newLine = 0;
  for (const line of diffText.split(/\r?\n/)) {
    if (line.startsWith('+++ b/')) {
      currentFile = line.slice(6).trim();
      if (!map.has(currentFile)) map.set(currentFile, new Set());
      continue;
    }
    const hunk = /^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(line);
    if (hunk) {
      newLine = Number(hunk[1]);
      continue;
    }
    if (!currentFile) continue;
    if (line.startsWith('+') && !line.startsWith('+++')) {
      map.get(currentFile).add(newLine);
      newLine++;
    } else if (!line.startsWith('-') && !line.startsWith('\\')) {
      newLine++;
    }
  }
  return map;
}

function parseArgs(argv) {
  const opts = {
    diff: false,
    base: null,
    head: 'HEAD',
    expectHits: null,
    updateBaseline: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--diff' || a === '--working-tree') opts.diff = true;
    else if (a === '--update-baseline') opts.updateBaseline = true;
    else if (a === '--expect-hits') opts.expectHits = argv[++i] ?? '';
    else if (a === '--base') {
      opts.diff = true;
      opts.base = argv[++i] ?? null;
    } else if (a === '--head') opts.head = argv[++i] ?? 'HEAD';
  }
  return opts;
}

function main() {
  const opts = parseArgs(process.argv.slice(2));

  if (opts.expectHits !== null) {
    const dir = path.resolve(opts.expectHits);
    const files = walk(dir, [], true);
    if (files.length === 0) {
      console.error(`no source files in ${dir}`);
      process.exit(1);
    }
    let missed = 0;
    for (const file of files) {
      const { hits } = scanSourceText(fs.readFileSync(file, 'utf8'), path.extname(file));
      if (hits.length === 0) {
        missed++;
        console.error(`expected a hit in ${rel(file)}, found none`);
      } else {
        const rules = [...new Set(hits.map((h) => h.rule))].join(', ');
        console.log(`${rel(file)}: ${hits.length} hit(s) [${rules}], first at line ${hits[0].line}`);
      }
    }
    if (missed) process.exit(1);
    console.log(`motion regression fixtures still trip the check (${files.length} files)`);
    process.exit(0);
  }

  if (opts.diff) {
    let diffText = '';
    if (opts.base) {
      diffText = git(['diff', '-U0', `${opts.base}...${opts.head}`]);
    } else {
      diffText = git(['diff', '-U0', 'HEAD']);
      const untracked = git(['ls-files', '--others', '--exclude-standard'])
        .split(/\r?\n/)
        .filter(Boolean);
      for (const uf of untracked) {
        if (!isInScanScope(uf)) continue;
        const abs = path.join(ROOT, uf);
        if (!fs.existsSync(abs)) continue;
        const lines = fs.readFileSync(abs, 'utf8').split(/\r?\n/);
        diffText += `\n+++ b/${uf}\n@@ -0,0 +1,${lines.length} @@\n` + lines.map((l) => '+' + l).join('\n');
      }
    }

    const addedMap = parseAddedLinesFromDiff(diffText);
    const allHits = [];
    for (const [repoFile, lineSet] of addedMap.entries()) {
      if (!isInScanScope(repoFile) || lineSet.size === 0) continue;
      const abs = path.join(ROOT, repoFile);
      if (!fs.existsSync(abs)) continue;
      const { hits } = scanSourceText(
        fs.readFileSync(abs, 'utf8'),
        path.extname(repoFile),
        lineSet,
      );
      for (const h of hits) allHits.push({ file: repoFile, ...h });
    }

    if (allHits.length === 0) {
      console.log('motion check (diff) PASSED (0 violations in changed lines).');
      process.exit(0);
    }
    for (const h of allHits) {
      console.error(`${h.file}:${h.line}: [${h.rule}] ${h.hint}`);
      console.error(`  ${h.text}`);
    }
    console.error(`\n${allHits.length} motion rule violation(s) in diff. See docs/motion-spec.md.`);
    process.exit(1);
  }

  const roots = SCAN_ROOTS.map((r) => path.join(ROOT, r)).filter((r) => fs.existsSync(r));
  const files = roots.flatMap((r) => walk(r, [], false));
  const allHits = [];
  for (const file of files) {
    const repoFile = rel(file);
    const { hits } = scanSourceText(fs.readFileSync(file, 'utf8'), path.extname(file));
    for (const h of hits) allHits.push({ file: repoFile, ...h });
  }

  if (opts.updateBaseline) {
    const count = saveBaseline(allHits);
    const byRule = {};
    for (const h of allHits) byRule[h.rule] = (byRule[h.rule] || 0) + 1;
    console.log(`Updated ${rel(BASELINE_PATH)} with ${count} legacy entries across ${files.length} files:`);
    for (const [k, v] of Object.entries(byRule).sort((a, b) => b[1] - a[1])) {
      console.log(`  - ${k}: ${v}`);
    }
    process.exit(0);
  }

  const baseline = loadBaseline();
  const newHits = [];
  const seenBaseline = new Set();
  for (const h of allHits) {
    const key = baselineKey(h);
    if (baseline.has(key)) seenBaseline.add(key);
    else newHits.push(h);
  }

  const staleCount = baseline.size - seenBaseline.size;
  if (newHits.length === 0) {
    const staleNote =
      staleCount > 0
        ? ` (${staleCount} legacy baseline entries fixed — run --update-baseline to shrink)`
        : '';
    console.log(
      `motion check passed (${files.length} files scanned, ${seenBaseline.size} tracked legacy entries, 0 new violations)${staleNote}`,
    );
    process.exit(0);
  }

  for (const h of newHits) {
    console.error(`${h.file}:${h.line}: [${h.rule}] ${h.hint}`);
    console.error(`  ${h.text}`);
  }
  console.error(
    `\n${newHits.length} new motion rule violation(s) not in baseline. Fix them per docs/motion-spec.md.`,
  );
  process.exit(1);
}

main();
