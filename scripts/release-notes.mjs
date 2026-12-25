#!/usr/bin/env node
// Structured tri-lingual release-notes toolchain for 语阅 Yuyue.
//
// Canonical sources (matching all 3 app UI languages):
//   - changelog/zh-Hans.md  (简体中文)
//   - changelog/zh-Hant.md  (繁體中文)
//   - changelog/en.md       (English)
//
// Commands:
//   node scripts/release-notes.mjs verify [<version> | --all] [--allow-long]
//   node scripts/release-notes.mjs github <version> [--tag <tag>]
//   node scripts/release-notes.mjs html <version> <zh-Hans|zh-Hant|en>
//   node scripts/release-notes.mjs date <version>
//   node scripts/release-notes.mjs legacy-changelog
//   node scripts/release-notes.mjs sync-hant
//   node scripts/release-notes.mjs draft <prev-tag> [to-ref]

import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const REPO = 'inokoru/yuyue';
const CHANGELOG_DIR = path.join(ROOT, 'changelog');
const DOWNLOADS_TEMPLATE = path.join(ROOT, 'scripts/lib/release-downloads.md');

const LANGS = [
  { id: 'zh-Hans', file: 'zh-Hans.md', heading: '简体中文', isCjk: true },
  { id: 'zh-Hant', file: 'zh-Hant.md', heading: '繁體中文', isCjk: true },
  { id: 'en', file: 'en.md', heading: 'English', isCjk: false },
];

const SECTION_SPECS = [
  {
    key: 'breaking',
    titles: { 'zh-Hans': ['破坏性变更'], 'zh-Hant': ['破壞性變更'], en: ['Breaking Changes'] },
    tags: { 'zh-Hans': '变更', 'zh-Hant': '變更', en: 'Breaking' },
  },
  {
    key: 'features',
    titles: { 'zh-Hans': ['新功能'], 'zh-Hant': ['新功能'], en: ["What's New", 'Features'] },
    tags: { 'zh-Hans': '新功能', 'zh-Hant': '新功能', en: 'New' },
  },
  {
    key: 'improvements',
    titles: { 'zh-Hans': ['体验优化'], 'zh-Hant': ['體驗優化', '體驗最佳化'], en: ['Improvements'] },
    tags: { 'zh-Hans': '优化', 'zh-Hant': '優化', en: 'Improved' },
  },
  {
    key: 'fixes',
    titles: { 'zh-Hans': ['修复'], 'zh-Hant': ['修復'], en: ['Fixes'] },
    tags: { 'zh-Hans': '修复', 'zh-Hant': '修復', en: 'Fixed' },
  },
  {
    key: 'upgrading',
    titles: { 'zh-Hans': ['升级提示'], 'zh-Hant': ['升級提示'], en: ['Upgrading'] },
    tags: { 'zh-Hans': '升级提示', 'zh-Hant': '升級提示', en: 'Upgrading' },
  },
];

function normalizeLangId(input) {
  const raw = String(input || '').trim().toLowerCase();
  if (raw === 'zh' || raw === 'zh-hans' || raw === 'zh-cn') return 'zh-Hans';
  if (raw === 'zh-hant' || raw === 'zh-tw' || raw === 'hant') return 'zh-Hant';
  if (raw === 'en' || raw === 'en-us') return 'en';
  return null;
}

function langFile(langId) {
  const entry = LANGS.find((l) => l.id === langId);
  if (!entry) throw new Error(`Unsupported language: ${langId}`);
  return path.join(CHANGELOG_DIR, entry.file);
}

function normalizeSection(heading, langId) {
  const trimmed = heading.trim();
  for (const spec of SECTION_SPECS) {
    if (spec.titles[langId].includes(trimmed)) return spec;
  }
  return null;
}

function parseVersionHeading(rest) {
  // Supported formats:
  //   [0.3.1](https://github.com/.../compare/v0.3.0...v0.3.1) - 2026-12-19
  //   [0.3.2] - 2026-12-25
  //   0.1.0 - 2026-11-23
  const m = rest.match(
    /^(?:\[v?([^\]]+)\](?:\(([^)]+)\))?|v?([^\s]+))\s+(?:-|·|—)\s+(\d{4}-\d{2}-\d{2})\s*$/
  );
  if (!m) return null;
  const version = (m[1] || m[3] || '').trim();
  const compareUrl = (m[2] || '').trim();
  const date = m[4].trim();
  return { version, date, compareUrl };
}

function parseChangelogFile(langId) {
  const fp = langFile(langId);
  if (!fs.existsSync(fp)) {
    throw new Error(`Changelog file not found: ${path.relative(ROOT, fp)}`);
  }
  const raw = fs.readFileSync(fp, 'utf8').replace(/\r\n/g, '\n');
  const releases = [];
  let cur = null;
  let curSec = null;

  for (const line of raw.split('\n')) {
    if (line.startsWith('# ')) continue; // document title

    if (line.startsWith('## ')) {
      const parsed = parseVersionHeading(line.slice(3).trim());
      if (!parsed) {
        throw new Error(`${path.relative(ROOT, fp)}: invalid version heading "${line}"`);
      }
      cur = { ...parsed, lead: [], sections: [] };
      releases.push(cur);
      curSec = null;
      continue;
    }

    if (!cur) continue; // intro text before first release

    if (line.startsWith('### ')) {
      const title = line.slice(4).trim();
      const spec = normalizeSection(title, langId);
      if (!spec) {
        const allowed = SECTION_SPECS.map((s) => s.titles[langId][0]).join(' / ');
        throw new Error(
          `${path.relative(ROOT, fp)} (${cur.version}): unsupported section "### ${title}" (allowed: ${allowed})`
        );
      }
      curSec = { key: spec.key, title, spec, items: [] };
      cur.sections.push(curSec);
      continue;
    }

    const trimmed = line.trim();
    if (!trimmed) continue;

    if (!curSec) {
      cur.lead.push(trimmed);
    } else if (line.startsWith('- ')) {
      curSec.items.push(line.slice(2).trim());
    } else if (line.startsWith('  ') && curSec.items.length > 0) {
      const joiner = langId === 'en' ? ' ' : '';
      curSec.items[curSec.items.length - 1] += joiner + trimmed;
    } else {
      throw new Error(
        `${path.relative(ROOT, fp)} (${cur.version} / ${curSec.title}): unexpected line "${line}"`
      );
    }
  }

  return releases;
}

function loadAllLanguages() {
  const byLang = {};
  for (const l of LANGS) {
    byLang[l.id] = parseChangelogFile(l.id);
  }
  return byLang;
}

function parseBullet(item, langId) {
  const re =
    langId === 'en'
      ? /^\*\*([^*]+)\*\*(?: \(([^)]+)\))?: (.+)$/
      : /^\*\*([^*]+)\*\*(?:（([^）]+)）)?：(.+)$/;
  const m = item.match(re);
  if (!m) return null;
  return {
    label: m[1].trim(),
    platform: m[2] ? m[2].trim() : null,
    body: m[3].trim(),
  };
}

function stripInlineMarkdown(text) {
  return text
    .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
    .replace(/\*\*([^*]+)\*\*/g, '$1')
    .replace(/`([^`]+)`/g, '$1')
    .trim();
}

function hasUnexpectedCjk(text) {
  const cleaned = text
    .replace(/`[^`]*`/g, '')
    .replace(/\]\([^)]*\)/g, ']')
    .replace(/语阅|語閱/g, '');
  return /[\u3400-\u9FFF\uF900-\uFAFF]/.test(cleaned);
}

function escapeHtml(text) {
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function renderInlineHtml(text) {
  let out = escapeHtml(text);
  out = out.replace(/`([^`]+)`/g, '<code>$1</code>');
  out = out.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
  out = out.replace(/\[([^\]]+)\]\((https?:\/\/[^)]+)\)/g, '<a href="$2">$1</a>');
  return out;
}

function buildLegacySection(relHans, relHant, relEn) {
  const lines = [`## ${relHans.version} · ${relHans.date}`, ''];

  const appendLang = (heading, rel, langId) => {
    lines.push(`### ${heading}`);
    for (const sec of rel.sections) {
      const tag = sec.spec.tags[langId];
      for (const raw of sec.items) {
        const b = parseBullet(raw, langId);
        if (b) {
          const plat = b.platform
            ? langId === 'en'
              ? ` (${b.platform})`
              : `（${b.platform}）`
            : '';
          const sep = langId === 'en' ? ': ' : '：';
          lines.push(`- [${tag}] ${b.label}${plat}${sep}${stripInlineMarkdown(b.body)}`);
        } else {
          lines.push(`- [${tag}] ${stripInlineMarkdown(raw)}`);
        }
      }
    }
    lines.push('');
  };

  appendLang('zh', relHans, 'zh-Hans');
  appendLang('zh-Hant', relHant, 'zh-Hant');
  appendLang('en', relEn, 'en');

  return lines.join('\n').trimEnd();
}

function buildFullLegacyChangelog(byLang) {
  const header = [
    '# 更新日志 · Changelog',
    '',
    '每一版一节，最新的在最上面。由 `changelog/{zh-Hans,zh-Hant,en}.md` 自动同步生成，供应用内离线更新日志与更新提示使用。',
    '',
    'Each version has a section, newest first. Auto-synced from `changelog/{zh-Hans,zh-Hant,en}.md` for in-app changelogs and update prompts.',
  ].join('\n');

  const sections = byLang['zh-Hans'].map((relHans, idx) =>
    buildLegacySection(relHans, byLang['zh-Hant'][idx], byLang.en[idx])
  );
  return `${header}\n\n${sections.join('\n\n')}\n`;
}

function verifyReleases(byLang, { targetVersion = null, allowLong = false } = {}) {
  const errors = [];
  const warnings = [];

  const hansList = byLang['zh-Hans'];
  const hantList = byLang['zh-Hant'];
  const enList = byLang.en;

  if (hansList.length === 0) {
    errors.push('changelog/zh-Hans.md has no release entries');
    return { errors, warnings };
  }

  const versionListsMatch =
    hansList.length === hantList.length &&
    hansList.length === enList.length &&
    hansList.every((r, i) => hantList[i]?.version === r.version && enList[i]?.version === r.version);

  if (!versionListsMatch) {
    errors.push(
      `version list mismatch across languages: zh-Hans=${hansList.length}, zh-Hant=${hantList.length}, en=${enList.length}`
    );
    return { errors, warnings };
  }

  const indices = targetVersion
    ? [hansList.findIndex((r) => r.version === targetVersion.replace(/^v/, ''))]
    : hansList.map((_, i) => i);

  if (targetVersion && indices[0] === -1) {
    errors.push(`version "${targetVersion}" not found in changelog/zh-Hans.md`);
    return { errors, warnings };
  }

  for (const idx of indices) {
    const rHans = hansList[idx];
    const rHant = hantList[idx];
    const rEn = enList[idx];
    const ver = rHans.version;

    if (rHant.date !== rHans.date || rEn.date !== rHans.date) {
      errors.push(`${ver}: date mismatch (${rHans.date} / ${rHant.date} / ${rEn.date})`);
    }

    for (const [langId, rel] of [
      ['zh-Hans', rHans],
      ['zh-Hant', rHant],
      ['en', rEn],
    ]) {
      if (rel.lead.length === 0) errors.push(`${ver} (${langId}): missing lead summary`);
      if (rel.sections.length === 0) errors.push(`${ver} (${langId}): missing ### sections`);
      if (langId === 'en' && hasUnexpectedCjk(rel.lead.join(' '))) {
        errors.push(`${ver} (en): lead contains leftover CJK text`);
      }
    }

    if (
      rHans.sections.length !== rHant.sections.length ||
      rHans.sections.length !== rEn.sections.length
    ) {
      errors.push(
        `${ver}: section count mismatch (zh-Hans=${rHans.sections.length}, zh-Hant=${rHant.sections.length}, en=${rEn.sections.length})`
      );
      continue;
    }

    for (let s = 0; s < rHans.sections.length; s++) {
      const sh = rHans.sections[s];
      const st = rHant.sections[s];
      const se = rEn.sections[s];

      if (sh.key !== st.key || sh.key !== se.key) {
        errors.push(`${ver}: section #${s + 1} key mismatch (${sh.key} / ${st.key} / ${se.key})`);
      }
      if (sh.items.length === 0) {
        errors.push(`${ver}: section "${sh.title}" has no items`);
      }
      if (sh.items.length !== st.items.length || sh.items.length !== se.items.length) {
        errors.push(
          `${ver} (${sh.title}): item count mismatch (zh-Hans=${sh.items.length}, zh-Hant=${st.items.length}, en=${se.items.length})`
        );
      }

      if (targetVersion && !allowLong && sh.items.length > 5) {
        errors.push(
          `${ver} (${sh.title}): ${sh.items.length} items exceeds 5-item ADHD cap (merge minor items or pass --allow-long)`
        );
      }

      for (const [langId, sec] of [
        ['zh-Hans', sh],
        ['zh-Hant', st],
        ['en', se],
      ]) {
        for (const item of sec.items) {
          const b = parseBullet(item, langId);
          if (!b) {
            const expected = langId === 'en' ? '"- **Label**: text"' : '"- **标签**：正文"';
            errors.push(`${ver} (${langId}/${sec.title}): bullet must match ${expected}: ${item}`);
          } else if (langId === 'zh-Hans' && stripInlineMarkdown(item).length > 140) {
            warnings.push(`${ver}: long zh-Hans bullet (${stripInlineMarkdown(item).length} chars): ${b.label}`);
          }
          if (langId === 'en' && hasUnexpectedCjk(item)) {
            errors.push(`${ver} (en/${sec.title}): leftover CJK text: ${item}`);
          }
        }
      }
    }
  }

  return { errors, warnings };
}

function renderGithubRelease(byLang, version, tagOverride) {
  const clean = version.replace(/^v/, '');
  const idx = byLang['zh-Hans'].findIndex((r) => r.version === clean);
  if (idx === -1) throw new Error(`Version ${clean} not found in changelog/zh-Hans.md`);

  const rHans = byLang['zh-Hans'][idx];
  const rHant = byLang['zh-Hant'][idx];
  const rEn = byLang.en[idx];
  const prevVersion = byLang['zh-Hans'][idx + 1]?.version || null;
  const effectiveTag = tagOverride || `v${clean}`;

  const out = [];
  out.push(
    '**简体中文** · [繁體中文](#繁體中文) · [English](#english) · [下载文件说明](#下载文件说明--下載檔案說明--download-files)'
  );
  out.push('');

  const pushLangBlock = (heading, rel) => {
    out.push(`## ${heading}`);
    out.push('');
    out.push(rel.lead.join('\n\n'));
    for (const sec of rel.sections) {
      out.push('');
      out.push(`### ${sec.title}`);
      out.push('');
      for (const item of sec.items) out.push(`- ${item}`);
    }
  };

  pushLangBlock('简体中文', rHans);
  out.push('');
  out.push('---');
  out.push('');
  pushLangBlock('繁體中文', rHant);
  out.push('');
  out.push('---');
  out.push('');
  pushLangBlock('English', rEn);

  if (fs.existsSync(DOWNLOADS_TEMPLATE)) {
    const dl = fs
      .readFileSync(DOWNLOADS_TEMPLATE, 'utf8')
      .replace(/\{\{version\}\}/g, clean)
      .trim();
    out.push('');
    out.push('---');
    out.push('');
    out.push(dl);
  }

  if (prevVersion) {
    out.push('');
    out.push(
      `**Full Changelog**: https://github.com/${REPO}/compare/v${prevVersion}...${effectiveTag}`
    );
  }

  return out.join('\n') + '\n';
}

function renderHtmlFragment(byLang, version, langId) {
  const clean = version.replace(/^v/, '');
  const rel = byLang[langId].find((r) => r.version === clean);
  if (!rel) throw new Error(`Version ${clean} not found in changelog/${langId}.md`);

  const parts = [];
  for (const p of rel.lead) {
    parts.push(`<p class="lead">${renderInlineHtml(p)}</p>`);
  }
  for (const sec of rel.sections) {
    parts.push(`<h2>${escapeHtml(sec.title)}</h2>`);
    parts.push('<ul>');
    for (const item of sec.items) {
      const b = parseBullet(item, langId);
      if (b) {
        const plat = b.platform ? ` <span class="plat">${escapeHtml(b.platform)}</span>` : '';
        const sep = langId === 'en' ? ': ' : '：';
        parts.push(
          `  <li><strong>${escapeHtml(b.label)}</strong>${plat}${sep}${renderInlineHtml(b.body)}</li>`
        );
      } else {
        parts.push(`  <li>${renderInlineHtml(item)}</li>`);
      }
    }
    parts.push('</ul>');
  }
  return parts.join('\n');
}

function runZhconv(strings) {
  const debugBin = path.join(ROOT, 'core/target/debug/yuyue');
  const releaseBin = path.join(ROOT, 'core/target/release/yuyue');
  const bin = fs.existsSync(releaseBin)
    ? releaseBin
    : fs.existsSync(debugBin)
      ? debugBin
      : null;

  const input = JSON.stringify(strings);
  const raw = bin
    ? execFileSync(bin, ['zhconv'], { cwd: ROOT, input, encoding: 'utf8' })
    : execFileSync(
        'cargo',
        ['run', '-q', '--manifest-path', path.join(ROOT, 'core/Cargo.toml'), '-p', 'yuyue-cli', '--', 'zhconv'],
        { cwd: ROOT, input, encoding: 'utf8' }
      );
  return JSON.parse(raw);
}

function convertMarkdownPreservingCode(text, convFn) {
  // Protect inline `code` spans and markdown link targets (...), convert only prose segments.
  const tokens = [];
  const masked = text.replace(/`[^`]+`|\(https?:\/\/[^)]+\)/g, (m) => {
    const id = tokens.length;
    tokens.push(m);
    return `\uE000${id}\uE001`;
  });
  const converted = convFn(masked);
  return converted.replace(/\uE000(\d+)\uE001/g, (_, i) => tokens[Number(i)]);
}

function syncHantFromHans() {
  const hansPath = langFile('zh-Hans');
  const hantPath = langFile('zh-Hant');
  const raw = fs.readFileSync(hansPath, 'utf8').replace(/\r\n/g, '\n');
  const lines = raw.split('\n');

  // Collect masked prose for batch conversion in a single zhconv call.
  const masks = [];
  const tokenLists = [];
  for (const line of lines) {
    const tokens = [];
    const masked = line.replace(/`[^`]+`|\(https?:\/\/[^)]+\)/g, (m) => {
      const id = tokens.length;
      tokens.push(m);
      return `\uE000${id}\uE001`;
    });
    masks.push(masked);
    tokenLists.push(tokens);
  }

  const converted = runZhconv(masks);
  const outLines = converted.map((line, i) => {
    let restored = line.replace(/\uE000(\d+)\uE001/g, (_, idx) => tokenLists[i][Number(idx)]);
    if (i === 0 && restored.startsWith('# ')) {
      restored = '# 更新日誌（繁體中文）';
    }
    return restored;
  });

  fs.writeFileSync(hantPath, outLines.join('\n'), 'utf8');
  console.log(`Generated ${path.relative(ROOT, hantPath)} from ${path.relative(ROOT, hansPath)}`);
}

function renderDraft(prevTag, toRef = 'HEAD') {
  const logRaw = execFileSync(
    'git',
    ['log', '--no-merges', '--format=%h\t%s', `${prevTag}..${toRef}`],
    { cwd: ROOT, encoding: 'utf8' }
  ).trim();

  if (!logRaw) {
    console.log(`No commits found in ${prevTag}..${toRef}`);
    return;
  }

  const buckets = { feat: [], perf: [], fix: [], other: [] };
  const skipped = [];

  for (const line of logRaw.split('\n')) {
    const [sha, subject] = line.split('\t');
    if (!sha || !subject) continue;
    if (/^(ci|test|chore|build|docs|style)(\(.+\))?:/i.test(subject)) {
      skipped.push(`${sha} ${subject}`);
      continue;
    }

    const files = execFileSync('git', ['diff-tree', '--no-commit-id', '--name-only', '-r', sha], {
      cwd: ROOT,
      encoding: 'utf8',
    })
      .trim()
      .split('\n')
      .filter(Boolean);

    const plats = new Set();
    for (const f of files) {
      if (f.startsWith('apple/Yuyue/Phone/')) plats.add('iOS');
      else if (f.startsWith('apple/')) plats.add('Apple');
      else if (f.startsWith('android/')) plats.add('Android');
      else if (f.startsWith('windows/')) plats.add('Windows');
      else if (f.startsWith('reader/') || f.startsWith('core/')) plats.add('Shared');
    }
    const platTag = plats.size ? `[${[...plats].join(',')}]` : '';
    const entry = `- ${sha} ${platTag} ${subject}`;

    if (/^feat(\(.+\))?:/i.test(subject)) buckets.feat.push(entry);
    else if (/^perf(\(.+\))?:/i.test(subject)) buckets.perf.push(entry);
    else if (/^fix(\(.+\))?:/i.test(subject)) buckets.fix.push(entry);
    else buckets.other.push(entry);
  }

  console.log(`# Commit inventory: ${prevTag}..${toRef}\n`);
  if (buckets.feat.length) console.log(`## Candidate 新功能 (${buckets.feat.length})\n${buckets.feat.join('\n')}\n`);
  if (buckets.perf.length) console.log(`## Candidate 体验优化 (${buckets.perf.length})\n${buckets.perf.join('\n')}\n`);
  if (buckets.fix.length) console.log(`## Candidate 修复 (${buckets.fix.length})\n${buckets.fix.join('\n')}\n`);
  if (buckets.other.length) console.log(`## Other / Refactor (${buckets.other.length})\n${buckets.other.join('\n')}\n`);
  console.log(`## Auto-filtered non-user commits (${skipped.length})\n${skipped.map((s) => `- ${s}`).join('\n')}`);
}

function main() {
  const args = process.argv.slice(2);
  const cmd = args[0];

  if (!cmd || cmd === '-h' || cmd === '--help') {
    console.log(`Usage:
  node scripts/release-notes.mjs verify [<version> | --all] [--allow-long]
  node scripts/release-notes.mjs github <version> [--tag <tag>]
  node scripts/release-notes.mjs html <version> <zh-Hans|zh-Hant|en>
  node scripts/release-notes.mjs date <version>
  node scripts/release-notes.mjs legacy-changelog
  node scripts/release-notes.mjs sync-hant
  node scripts/release-notes.mjs draft <prev-tag> [to-ref]`);
    process.exit(0);
  }

  if (cmd === 'draft') {
    const prevTag = args[1];
    if (!prevTag) {
      console.error('Missing <prev-tag> (e.g. v0.3.1)');
      process.exit(1);
    }
    renderDraft(prevTag, args[2] || 'HEAD');
    return;
  }

  if (cmd === 'sync-hant') {
    syncHantFromHans();
    return;
  }

  const byLang = loadAllLanguages();

  if (cmd === 'verify') {
    const allowLong = args.includes('--allow-long');
    const all = args.includes('--all') || !args[1] || args[1].startsWith('--');
    const targetVersion = all ? null : args[1];
    const { errors, warnings } = verifyReleases(byLang, { targetVersion, allowLong });
    for (const w of warnings) console.warn(`WARN: ${w}`);
    if (errors.length > 0) {
      for (const e of errors) console.error(`ERROR: ${e}`);
      process.exit(1);
    }
    if (targetVersion) {
      const r = byLang['zh-Hans'].find((x) => x.version === targetVersion.replace(/^v/, ''));
      const counts = r.sections.map((s) => `${s.title}:${s.items.length}`).join(', ');
      console.log(`OK: v${r.version} (${r.date}) [zh-Hans / zh-Hant / en] — ${counts}`);
    } else {
      console.log(`OK: all ${byLang['zh-Hans'].length} releases verified across zh-Hans, zh-Hant, en`);
    }
    return;
  }

  if (cmd === 'date') {
    const version = (args[1] || '').replace(/^v/, '');
    const rel = byLang['zh-Hans'].find((r) => r.version === version);
    if (!rel) {
      console.error(`Version "${version}" not found in changelog/zh-Hans.md`);
      process.exit(1);
    }
    process.stdout.write(`${rel.date}\n`);
    return;
  }

  if (cmd === 'legacy-changelog') {
    const { errors } = verifyReleases(byLang, { allowLong: true });
    if (errors.length > 0) {
      for (const e of errors) console.error(`ERROR: ${e}`);
      process.exit(1);
    }
    process.stdout.write(buildFullLegacyChangelog(byLang));
    return;
  }

  if (cmd === 'github') {
    const version = args[1];
    if (!version) {
      console.error('Missing <version> for "github"');
      process.exit(1);
    }
    const tagIdx = args.indexOf('--tag');
    const tag = tagIdx !== -1 ? args[tagIdx + 1] : undefined;
    const { errors } = verifyReleases(byLang, { targetVersion: version, allowLong: true });
    if (errors.length > 0) {
      for (const e of errors) console.error(`ERROR: ${e}`);
      process.exit(1);
    }
    process.stdout.write(renderGithubRelease(byLang, version, tag));
    return;
  }

  if (cmd === 'html') {
    const version = args[1];
    const langId = normalizeLangId(args[2]);
    if (!version || !langId) {
      console.error('Usage: node scripts/release-notes.mjs html <version> <zh-Hans|zh-Hant|en>');
      process.exit(1);
    }
    const { errors } = verifyReleases(byLang, { targetVersion: version, allowLong: true });
    if (errors.length > 0) {
      for (const e of errors) console.error(`ERROR: ${e}`);
      process.exit(1);
    }
    process.stdout.write(renderHtmlFragment(byLang, version, langId));
    return;
  }

  console.error(`Unknown command: ${cmd}`);
  process.exit(1);
}

main();
