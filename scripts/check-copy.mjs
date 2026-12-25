#!/usr/bin/env node
/**
 * Deterministic UI Copy & Terminology Guard (zero deps, zero LLM).
 *
 * Enforces `docs/copy-style.md` across Apple (Swift), Android (Kotlin),
 * Windows (C#/XAML), and Core (Rust) user-facing Chinese UI strings:
 *   - Blocks newly introduced colloquialisms, forced metaphors, AI marketing hype,
 *     user-facing developer jargon, deprecated/drifted terms, and curved quotes.
 *   - Compares against `docs/copy-baseline.json` (by rule + file + text, line-independent)
 *     so legacy occurrences stay tracked while ANY new violation fails CI immediately.
 *   - Supports `--diff` / `--working-tree` + `--list` to print a clean Markdown table
 *     of every newly added/modified Chinese UI string for 15-second human review.
 *
 * Usage:
 *   node scripts/check-copy.mjs
 *   node scripts/check-copy.mjs --diff --list
 *   node scripts/check-copy.mjs --base <ref> --head <ref> --list
 *   node scripts/check-copy.mjs --expect-hits scripts/fixtures/copy-regressions
 *   node scripts/check-copy.mjs --update-baseline
 */

import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASELINE_PATH = path.join(ROOT, 'docs', 'copy-baseline.json');

const SCAN_ROOTS = [
  'apple/Yuyue',
  'android/app/src/main/java',
  'windows/Yuyue/UI',
  'windows/Yuyue/Core',
  'windows/Yuyue/Reader',
  'windows/Yuyue/Shelf',
  'windows/Yuyue/Speech',
  'windows/Yuyue/Podcast',
  'windows/Yuyue/Audiobook',
  'core/yuyue-core/src',
];

const SOURCE_EXT = new Set(['.swift', '.kt', '.cs', '.xaml', '.rs']);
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
]);

const CJK_RE = /[\u4e00-\u9fff]/;
const CJK_GLOBAL_RE = /[\u4e00-\u9fff]/g;
const PUNCT_CHAR_RE = /[.,;:!?()[\]{}<>"'“”‘’«»—–…·、。，；：！？（）【】《》「」『』\-_/+*\\|\s]/g;

// Lines whose string literals are technical/debug/non-UI contexts.
const NON_UI_LINE_RE =
  /\b(?:print|debugPrint|NSLog|Logger|Log\.[dvie]|println!|eprintln!|tracing::|assert!|debug_assert!|precondition|fatalError|Regex|Pattern\.compile|SearchKeywords|searchKeywords|aliases|DemoText|SampleText|sampleText|demoText|previewText|auditionText|DefaultAudition)\b|SELECT\s+|CREATE\s+TABLE|UPDATE\s+\w+\s+SET|INSERT\s+INTO/;

// XAML attributes that carry user-facing copy.
const XAML_COPY_ATTR_RE =
  /\b(?:Text|Content|Header|PlaceholderText|ToolTipService\.ToolTip|AutomationProperties\.Name|AutomationProperties\.HelpText|Title|Subtitle|Description|Label|OffContent|OnContent)\s*=\s*"([^"\r\n]+)"/g;

/**
 * Copy rules grounded in `docs/copy-style.md` and git history (`451cf3db`, `718ad7a2`,
 * `d6e0ec53`, `8e167019`, `aa7c631e`).
 */
const RULES = [
  {
    id: 'colloquial',
    re: /(?:往上挪|往下挪|从格子里拿掉|拷下来|没下完|没下载下来|还没填好|还没设置|还没接上|连得上|带不动|问得太快|等太久|自己添加|你添加的|写得不对|用不了|读不出|说今天发得太多|服务器回了|回了\s*(?:[%\\(]|\d)|走神一眼|原地改人|书里怎么叫)/,
    hint: '避免过度口语或拟人化措辞；改为中性平实表达（见 docs/copy-style.md）',
  },
  {
    id: 'metaphor',
    re: /(?:酿制|放上桌|报刊栏|柔焦退隐|轻雾预告|逐词书词)/,
    hint: '避免强行造词或文学隐喻；直接说明功能效果（见 docs/copy-style.md）',
  },
  {
    id: 'marketing',
    re: /(?:一键|无缝|极速|畅享|智能赋能|全方位|轻松搞定)/,
    hint: '去掉 AI 营销腔（如「一键」「无缝」「极速」），改用平实动词',
  },
  {
    id: 'exclamation',
    re: /！/,
    allow: (str) => {
      // Allow single-character punctuation tables or literary dialogue examples.
      const hanCount = (str.match(CJK_GLOBAL_RE) || []).length;
      if (hanCount < 2) return true;
      return false;
    },
    hint: '界面文案不使用中文感叹号「！」（文学样本请标 // copy-check: ignore）',
  },
  {
    id: 'jargon',
    re: /(?:\bLUFS\b|零样本|监听\s*(?:\d+|127\.)|手写\s*JSON|JSON\s*模板|回退到|回退多音色|降级为)/,
    hint: '避免向普通读者暴露底层开发/论文黑话（如 LUFS、零样本、监听端口、回退）',
  },
  {
    id: 'key-term',
    re: /(?:API\s*[Kk]ey\b|(?:填写|填|输入|缺少|配置|复制|你的|使用)\s*[Kk]ey\b)/,
    allow: (str) =>
      // Allow official external provider console paths (`API keys`) and `免 Key` / `免填 Key`.
      /\bAPI\s+keys\b/.test(str) || /免(?:注册免)?(?:填)?\s*[Kk]ey\b/.test(str),
    hint: '统一使用「密钥」代替「Key / API Key」（仅「免 Key」及外部官网路径原文例外）',
  },
  {
    id: 'deprecated-term',
    re: /(?:换个样子|改想法|资料库|广播剧|在线自然语音|手机系统字体|跟随手机系统|这台手机)/,
    allow: (str) =>
      // Allow explicit Android cross-platform note or system macOS Library path references.
      /Android\s*为/.test(str) || /Library\//.test(str),
    hint: '使用 docs/copy-style.md 统一术语（更改样式 / 编辑想法 / 书架 / 声剧 / 百度在线语音 / 系统字体）',
  },
  {
    id: 'curved-quotes',
    re: /“[^”\r\n]{1,40}”/,
    allow: (str) =>
      // Allow explicit punctuation/dialogue formatting explanations like “——” or “某某：”.
      /“(?:——|某某|“|”|「|」|『|』)/.test(str),
    hint: '界面引用统一使用直角引号「…」，不要混用中文弯引号“…”（文学引文请标 // copy-check: ignore）',
  },
];

function rel(file) {
  return path.relative(ROOT, file).replace(/\\/g, '/');
}

function isPurePunctuationTable(str) {
  const compact = str.replace(/\s+/g, '');
  if (!compact) return true;
  const nonPunct = compact.replace(PUNCT_CHAR_RE, '');
  return nonPunct.length < 2 && compact.length >= 3;
}

/**
 * Extracts user-facing Chinese string literals from one line of source code,
 * respecting line comments and escaped quotes.
 */
function extractLiteralsFromLine(line, ext, state) {
  const trimmed = line.trim();
  if (!trimmed) return [];

  // Track multi-line block comments.
  if (ext === '.xaml') {
    if (state.inXmlComment) {
      const end = line.indexOf('-->');
      if (end === -1) return [];
      state.inXmlComment = false;
      line = line.slice(end + 3);
    }
    if (/<!--\s*copy-check:\s*ignore\b/i.test(line)) return [];
    // Strip inline XML comments.
    line = line.replace(/<!--[\s\S]*?-->/g, '');
    const open = line.indexOf('<!--');
    if (open !== -1) {
      state.inXmlComment = true;
      line = line.slice(0, open);
    }
    if (!CJK_RE.test(line)) return [];

    const out = [];
    XAML_COPY_ATTR_RE.lastIndex = 0;
    let m;
    while ((m = XAML_COPY_ATTR_RE.exec(line)) !== null) {
      const val = m[1];
      if (CJK_RE.test(val) && !isPurePunctuationTable(val)) {
        out.push(val);
      }
    }
    return out;
  }

  // C-like syntax (Swift, Kotlin, C#, Rust)
  if (/\/\/\s*copy-check:\s*ignore\b/i.test(line)) return [];

  const out = [];
  let i = 0;
  let codeSegment = '';
  const literals = [];

  while (i < line.length) {
    if (state.inBlockComment) {
      const end = line.indexOf('*/', i);
      if (end === -1) {
        i = line.length;
        break;
      }
      state.inBlockComment = false;
      i = end + 2;
      continue;
    }

    const c = line[i];
    const next = line[i + 1];

    if (c === '/' && next === '/') {
      break;
    }
    if (c === '/' && next === '*') {
      state.inBlockComment = true;
      i += 2;
      continue;
    }

    // Rust raw string r#"..."# (single line)
    if (ext === '.rs' && c === 'r' && (next === '"' || next === '#')) {
      let hashes = 0;
      let j = i + 1;
      while (line[j] === '#') {
        hashes++;
        j++;
      }
      if (line[j] === '"') {
        const closeSeq = '"' + '#'.repeat(hashes);
        const end = line.indexOf(closeSeq, j + 1);
        if (end !== -1) {
          literals.push(line.slice(j + 1, end));
          i = end + closeSeq.length;
          continue;
        }
      }
    }

    if (c === '"') {
      // Skip triple-quoted delimiters gracefully
      if (next === '"' && line[i + 2] === '"') {
        i += 3;
        continue;
      }
      let j = i + 1;
      let buf = '';
      let closed = false;
      while (j < line.length) {
        const ch = line[j];
        if (ch === '\\') {
          if (j + 1 < line.length) {
            // Preserve Swift `\(...)` interpolation markers cleanly without breaking out early
            buf += ch + line[j + 1];
            j += 2;
            continue;
          }
          break;
        }
        if (ch === '"') {
          closed = true;
          j++;
          break;
        }
        buf += ch;
        j++;
      }
      if (closed && buf.length > 0) {
        literals.push(buf);
      }
      i = j;
      continue;
    }

    codeSegment += c;
    i++;
  }

  if (literals.length === 0) return [];
  if (NON_UI_LINE_RE.test(codeSegment)) return [];

  for (const lit of literals) {
    if (CJK_RE.test(lit) && !isPurePunctuationTable(lit)) {
      out.push(lit);
    }
  }
  return out;
}

function checkLiteral(lit) {
  const matched = [];
  for (const rule of RULES) {
    if (!rule.re.test(lit)) continue;
    if (rule.allow && rule.allow(lit)) continue;
    matched.push(rule);
  }
  return matched;
}

function scanSourceText(text, ext, onlyLines = null) {
  const lines = text.split(/\r?\n/);
  const state = { inBlockComment: false, inXmlComment: false };
  const hits = [];
  const extracted = [];

  for (let i = 0; i < lines.length; i++) {
    // In Rust source files, inline `#[cfg(test)]` modules contain unit-test fixtures, not UI copy.
    if (ext === '.rs' && /^\s*#\[\s*cfg\s*\(\s*test\s*\)\s*\]/.test(lines[i])) {
      break;
    }
    const lineNo = i + 1;
    const literals = extractLiteralsFromLine(lines[i], ext, state);
    if (onlyLines && !onlyLines.has(lineNo)) continue;
    for (const lit of literals) {
      extracted.push({ line: lineNo, text: lit });
      for (const rule of checkLiteral(lit)) {
        hits.push({
          line: lineNo,
          rule: rule.id,
          hint: rule.hint,
          text: lit,
        });
      }
    }
  }
  return { hits, extracted };
}

function walk(dir, out, includeTests = false) {
  if (!fs.existsSync(dir)) return out;
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    if (SKIP_DIRS.has(ent.name)) continue;
    const p = path.join(dir, ent.name);
    if (ent.isDirectory()) {
      walk(p, out, includeTests);
    } else if (SOURCE_EXT.has(path.extname(ent.name))) {
      if (
        !includeTests &&
        /(?:Tests?|Snapshot|Fixture)\.(?:swift|kt|cs|rs)$/.test(ent.name)
      ) {
        continue;
      }
      if (!includeTests && ent.name.startsWith('yuyue_core.')) continue;
      out.push(p);
    }
  }
  return out;
}

function isInScanScope(repoRelPath) {
  const norm = repoRelPath.replace(/\\/g, '/');
  if (!SOURCE_EXT.has(path.extname(norm))) return false;
  if (/(?:Tests?|Snapshot|Fixture)\.(?:swift|kt|cs|rs)$/.test(path.basename(norm))) return false;
  return SCAN_ROOTS.some((r) => norm.startsWith(r + '/'));
}

function git(args) {
  return execFileSync('git', args, { cwd: ROOT, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
}

/**
 * Parses `git diff -U0` into a map of repo-relative file -> Set<addedLineNo>.
 */
function parseAddedLinesFromDiff(diffText) {
  const byFile = new Map();
  let curFile = null;
  let curLine = 0;
  for (const raw of diffText.split(/\r?\n/)) {
    if (raw.startsWith('+++ b/')) {
      curFile = raw.slice(6).trim();
      if (!byFile.has(curFile)) byFile.set(curFile, new Set());
      continue;
    }
    const hunk = /^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@/.exec(raw);
    if (hunk) {
      curLine = Number(hunk[1]);
      continue;
    }
    if (!curFile) continue;
    if (raw.startsWith('+') && !raw.startsWith('+++')) {
      byFile.get(curFile).add(curLine);
      curLine++;
    } else if (!raw.startsWith('-') && !raw.startsWith('\\')) {
      curLine++;
    }
  }
  return byFile;
}

function baselineKey(entry) {
  return `${entry.rule}\u0000${entry.file}\u0000${entry.text}`;
}

function loadBaseline() {
  if (!fs.existsSync(BASELINE_PATH)) return new Set();
  const data = JSON.parse(fs.readFileSync(BASELINE_PATH, 'utf8'));
  const entries = Array.isArray(data.entries) ? data.entries : [];
  return new Set(entries.map(baselineKey));
}

function saveBaseline(hits) {
  const unique = new Map();
  for (const h of hits) {
    const entry = { rule: h.rule, file: h.file, text: h.text };
    unique.set(baselineKey(entry), entry);
  }
  const entries = [...unique.values()].sort(
    (a, b) =>
      a.file.localeCompare(b.file) ||
      a.rule.localeCompare(b.rule) ||
      a.text.localeCompare(b.text),
  );
  const payload = {
    schema_version: 1,
    note: 'Legacy UI copy baseline tracked by scripts/check-copy.mjs. Fix entries over time; NEVER add new bad copy here without user approval.',
    count: entries.length,
    entries,
  };
  fs.writeFileSync(BASELINE_PATH, JSON.stringify(payload, null, 2) + '\n', 'utf8');
  return entries.length;
}

function runSelfTests() {
  const negativeCases = [
    ['.swift', 'Text("免 Key · 百度翻译在线语音")'],
    ['.swift', 'Text("前往 platform.openai.com › API keys 新建并复制密钥")'],
    ['.swift', 'let punct = "。！？.!?;；，,：:"'],
    ['.swift', '// 注释里的 一键 酿制 往上挪 “弯引号” 不应触发'],
    ['.swift', 'Text("在「设置 · 书伴」中添加服务商")'],
    ['.swift', 'Text("支持「——」和“某某：”对话格式")'],
    ['.swift', 'Text("文学引文：你好世界！") // copy-check: ignore'],
    ['.kt', 'Text(t("编辑想法"))'],
    ['.xaml', '<TextBlock Text="导入" />'],
  ];
  for (const [ext, sample] of negativeCases) {
    const { hits } = scanSourceText(sample, ext);
    if (hits.length !== 0) {
      console.error(`Self-test negative case falsely matched (${ext}): ${sample}`);
      console.error(hits);
      process.exit(1);
    }
  }
}

function parseArgs(argv) {
  const opts = {
    expectHits: null,
    updateBaseline: false,
    diff: false,
    base: null,
    head: 'HEAD',
    list: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--expect-hits') opts.expectHits = argv[++i] ?? '';
    else if (a === '--update-baseline') opts.updateBaseline = true;
    else if (a === '--diff' || a === '--working-tree') opts.diff = true;
    else if (a === '--base') {
      opts.diff = true;
      opts.base = argv[++i] ?? null;
    } else if (a === '--head') opts.head = argv[++i] ?? 'HEAD';
    else if (a === '--list') opts.list = true;
  }
  return opts;
}

function main() {
  runSelfTests();
  const opts = parseArgs(process.argv.slice(2));

  // Mode 1: regression self-check (`--expect-hits <dir>`)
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
    console.log(`past copy mistakes still trip the check (${files.length} files)`);
    process.exit(0);
  }

  // Mode 2: diff / working-tree scan (fast local loop + optional `--list` copy review table)
  if (opts.diff) {
    let diffText = '';
    if (opts.base) {
      diffText = git(['diff', '-U0', `${opts.base}...${opts.head}`]);
    } else {
      diffText = git(['diff', '-U0', 'HEAD']);
      // Include untracked files in scan roots as fully added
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
    const allExtracted = [];

    for (const [repoFile, lineSet] of addedMap.entries()) {
      if (!isInScanScope(repoFile) || lineSet.size === 0) continue;
      const abs = path.join(ROOT, repoFile);
      if (!fs.existsSync(abs)) continue;
      const { hits, extracted } = scanSourceText(
        fs.readFileSync(abs, 'utf8'),
        path.extname(repoFile),
        lineSet,
      );
      for (const h of hits) allHits.push({ file: repoFile, ...h });
      for (const e of extracted) allExtracted.push({ file: repoFile, ...e });
    }

    if (opts.list) {
      if (allExtracted.length === 0) {
        console.log('本次改动未新增或修改面向用户的中文文案。');
      } else {
        console.log(`本次改动新增/修改的中文文案（共 ${allExtracted.length} 条）：\n`);
        console.log('| 文件 | 行 | 文案 |');
        console.log('|---|---:|---|');
        for (const item of allExtracted) {
          const safe = item.text.replace(/\|/g, '\\|');
          console.log(`| \`${item.file}\` | ${item.line} | ${safe} |`);
        }
        console.log('');
      }
    }

    if (allHits.length === 0) {
      console.log(`copy check (diff) PASSED (${allExtracted.length} new/changed Chinese UI string(s) inspected).`);
      process.exit(0);
    }

    for (const h of allHits) {
      console.error(`${h.file}:${h.line}: [${h.rule}] ${h.hint}`);
      console.error(`  "${h.text}"`);
    }
    console.error(`\n${allHits.length} copy rule violation(s) in diff. See docs/copy-style.md.`);
    process.exit(1);
  }

  // Mode 3: full-repo baseline scan (default CI gate)
  const roots = SCAN_ROOTS.map((r) => path.join(ROOT, r)).filter((r) => fs.existsSync(r));
  if (roots.length === 0) {
    console.error(`no source directories found under ${ROOT}`);
    process.exit(1);
  }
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
    if (baseline.has(key)) {
      seenBaseline.add(key);
    } else {
      newHits.push(h);
    }
  }

  const staleCount = baseline.size - seenBaseline.size;
  if (newHits.length === 0) {
    const staleNote =
      staleCount > 0
        ? ` (${staleCount} legacy baseline entries fixed — run --update-baseline to shrink)`
        : '';
    console.log(
      `copy check passed (${files.length} files scanned, ${seenBaseline.size} tracked legacy baseline entries, 0 new violations)${staleNote}`,
    );
    process.exit(0);
  }

  for (const h of newHits) {
    console.error(`${h.file}:${h.line}: [${h.rule}] ${h.hint}`);
    console.error(`  "${h.text}"`);
  }
  console.error(
    `\n${newHits.length} new copy rule violation(s) not in baseline. Fix them per docs/copy-style.md.`,
  );
  process.exit(1);
}

main();
