#!/usr/bin/env node
/**
 * Official-site changelog: fetch/parse success renders releases;
 * fetch or parse failure clears any static entries and shows a failure state.
 *
 * Usage: node --test web/test/changelog.test.mjs
 */
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const SITE_JS = path.join(ROOT, 'dist', 'site.js');

const SAMPLE_ZH_HANS = `# 更新日志（简体中文）

## [0.1.9](https://github.com/inokoru/yuyue/compare/v0.1.8...v0.1.9) - 2026-11-29

0.1.9 改进了词典导入与 Windows 阅读体验。

### 新功能

- **词典导入**：全端改进词典导入。
- **导入与阅读**（Windows）：目录跳转会落到正确的章节。

## [0.1.8](https://github.com/inokoru/yuyue/compare/v0.1.7...v0.1.8) - 2026-11-27

0.1.8 优化了 Mac 体验。

### 体验优化

- **仅 Mac 的一项**（Mac）：说明。
`;

const SAMPLE_ZH_HANT = `# 更新日誌（繁體中文）

## [0.1.9](https://github.com/inokoru/yuyue/compare/v0.1.8...v0.1.9) - 2026-11-29

0.1.9 改進了詞典匯入與 Windows 閱讀體驗。

### 新功能

- **詞典匯入**：全端改進詞典匯入。
- **匯入與閱讀**（Windows）：目錄跳轉會落到正確的章節。

## [0.1.8](https://github.com/inokoru/yuyue/compare/v0.1.7...v0.1.8) - 2026-11-27

0.1.8 優化了 Mac 體驗。

### 體驗優化

- **僅 Mac 的一項**（Mac）：說明。
`;

const SAMPLE_EN = `# Changelog (English)

## [0.1.9](https://github.com/inokoru/yuyue/compare/v0.1.8...v0.1.9) - 2026-11-29

0.1.9 improves dictionary imports and Windows reading.

### What's New

- **Dictionary import**: improved dictionary import on all platforms.
- **Import and reading** (Windows): table-of-contents jumps land correctly.

## [0.1.8](https://github.com/inokoru/yuyue/compare/v0.1.7...v0.1.8) - 2026-11-27

0.1.8 polishes Mac reading.

### Improvements

- **A Mac-only item** (Mac): details.
`;

const EMPTY_RELEASE_MARKDOWN = `## [0.1.9] - 2026-11-29

### 新功能
`;

/* -------------------------------------------------------------------------- */
/* Minimal DOM sufficient for the changelog helpers in site.js                */
/* -------------------------------------------------------------------------- */

function decodeEntities(text) {
  return String(text)
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&apos;/g, "'");
}

function tokenizeHtml(html) {
  const tokens = [];
  const re = /<!--[\s\S]*?-->|<\/?[a-zA-Z][^>]*>|[^<]+/g;
  let m;
  while ((m = re.exec(html))) {
    const raw = m[0];
    if (raw.startsWith('<!--')) continue;
    if (raw.startsWith('</')) {
      tokens.push({ type: 'close', tag: raw.replace(/[<\/>\s]/g, '').toLowerCase() });
    } else if (raw.startsWith('<')) {
      const tagMatch = raw.match(/^<([a-zA-Z][\w:-]*)/);
      const tag = tagMatch[1].toLowerCase();
      const attrs = {};
      const attrRe = /([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s/>]+)))?/g;
      const inner = raw.slice(tagMatch[0].length, raw.endsWith('/>') ? raw.length - 2 : raw.length - 1);
      let a;
      while ((a = attrRe.exec(inner))) {
        const name = a[1];
        if (name === '/') continue;
        attrs[name] = a[2] != null ? a[2] : a[3] != null ? a[3] : a[4] != null ? a[4] : '';
      }
      tokens.push({ type: 'open', tag, attrs, selfClosing: raw.endsWith('/>') });
    } else if (raw.length) {
      tokens.push({ type: 'text', value: decodeEntities(raw) });
    }
  }
  return tokens;
}

class MiniText {
  constructor(value, doc) {
    this.nodeType = 3;
    this.nodeName = '#text';
    this.parentNode = null;
    this.ownerDocument = doc;
    this._value = String(value);
  }
  get textContent() { return this._value; }
  set textContent(v) { this._value = String(v); }
  remove() {
    if (this.parentNode) this.parentNode.removeChild(this);
  }
}

class MiniElement {
  constructor(tag, doc) {
    this.nodeType = 1;
    this.tagName = String(tag).toUpperCase();
    this.nodeName = this.tagName;
    this.parentNode = null;
    this.ownerDocument = doc;
    this.childNodes = [];
    this._attrs = new Map();
    this._hidden = false;
    const self = this;
    this.dataset = new Proxy({}, {
      get(_, prop) {
        if (typeof prop !== 'string') return undefined;
        const attr = `data-${prop.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}`;
        return self._attrs.has(attr) ? self._attrs.get(attr) : undefined;
      },
      set(_, prop, value) {
        const attr = `data-${prop.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}`;
        self.setAttribute(attr, value);
        return true;
      },
    });
  }

  get children() {
    return this.childNodes.filter((n) => n.nodeType === 1);
  }

  get className() {
    return this.getAttribute('class') || '';
  }

  set className(value) {
    this.setAttribute('class', value);
  }

  get hidden() {
    return this._hidden;
  }

  set hidden(value) {
    this._hidden = Boolean(value);
    if (this._hidden) this._attrs.set('hidden', '');
    else this._attrs.delete('hidden');
  }

  get textContent() {
    return this.childNodes.map((n) => n.textContent).join('');
  }

  set textContent(value) {
    this.childNodes.slice().forEach((c) => c.remove());
    if (value) this.appendChild(new MiniText(value, this.ownerDocument));
  }

  get innerHTML() {
    return this.childNodes.map((n) => {
      if (n.nodeType === 3) return escapeText(n.textContent);
      return serializeElement(n);
    }).join('');
  }

  set innerHTML(value) {
    this.childNodes.slice().forEach((c) => c.remove());
    parseFragment(String(value || ''), this.ownerDocument).forEach((n) => this.appendChild(n));
  }

  getAttribute(name) {
    const key = String(name).toLowerCase();
    return this._attrs.has(key) ? this._attrs.get(key) : null;
  }

  setAttribute(name, value) {
    const key = String(name).toLowerCase();
    this._attrs.set(key, value == null ? '' : String(value));
    if (key === 'hidden') this._hidden = true;
  }

  removeAttribute(name) {
    const key = String(name).toLowerCase();
    this._attrs.delete(key);
    if (key === 'hidden') this._hidden = false;
  }

  hasAttribute(name) {
    return this._attrs.has(String(name).toLowerCase());
  }

  appendChild(node) {
    if (node.parentNode) node.parentNode.removeChild(node);
    node.parentNode = this;
    this.childNodes.push(node);
    return node;
  }

  removeChild(node) {
    const i = this.childNodes.indexOf(node);
    if (i >= 0) {
      this.childNodes.splice(i, 1);
      node.parentNode = null;
    }
    return node;
  }

  insertBefore(node, ref) {
    if (node.parentNode) node.parentNode.removeChild(node);
    const i = ref == null ? this.childNodes.length : this.childNodes.indexOf(ref);
    if (i < 0) throw new Error('insertBefore: ref not found');
    node.parentNode = this;
    this.childNodes.splice(i, 0, node);
    return node;
  }

  remove() {
    if (this.parentNode) this.parentNode.removeChild(this);
  }

  insertAdjacentHTML(position, html) {
    const nodes = parseFragment(String(html || ''), this.ownerDocument);
    const parent = this.parentNode;
    if (position === 'beforeend') {
      nodes.forEach((n) => this.appendChild(n));
      return;
    }
    if (position === 'afterbegin') {
      let ref = this.childNodes[0] || null;
      nodes.forEach((n) => {
        this.insertBefore(n, ref);
      });
      return;
    }
    if (!parent) throw new Error(`insertAdjacentHTML ${position} requires a parent`);
    if (position === 'beforebegin') {
      nodes.forEach((n) => parent.insertBefore(n, this));
      return;
    }
    if (position === 'afterend') {
      let ref = this.nextSibling;
      nodes.forEach((n) => parent.insertBefore(n, ref));
    }
  }

  get nextSibling() {
    if (!this.parentNode) return null;
    const i = this.parentNode.childNodes.indexOf(this);
    return this.parentNode.childNodes[i + 1] || null;
  }

  querySelector(sel) {
    return this.querySelectorAll(sel)[0] || null;
  }

  querySelectorAll(sel) {
    const out = [];
    walk(this, (el) => {
      if (el !== this && matchesSelector(el, sel)) out.push(el);
    });
    return out;
  }
}

function escapeText(text) {
  return String(text)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

function serializeElement(el) {
  const attrs = [];
  for (const [k, v] of el._attrs.entries()) {
    attrs.push(v === '' ? ` ${k}` : ` ${k}="${String(v).replace(/"/g, '&quot;')}"`);
  }
  const inner = el.innerHTML;
  return `<${el.tagName.toLowerCase()}${attrs.join('')}>${inner}</${el.tagName.toLowerCase()}>`;
}

function parseFragment(html, doc) {
  const tokens = tokenizeHtml(html);
  const root = new MiniElement('fragment', doc);
  const stack = [root];
  for (const tok of tokens) {
    const cur = stack[stack.length - 1];
    if (tok.type === 'text') {
      if (tok.value) cur.appendChild(new MiniText(tok.value, doc));
    } else if (tok.type === 'open') {
      const el = new MiniElement(tok.tag, doc);
      for (const [k, v] of Object.entries(tok.attrs)) {
        el.setAttribute(k, decodeEntities(v));
        if (k.toLowerCase() === 'hidden') el.hidden = true;
      }
      cur.appendChild(el);
      if (!tok.selfClosing) stack.push(el);
    } else if (tok.type === 'close') {
      if (stack.length > 1 && stack[stack.length - 1].tagName === tok.tag.toUpperCase()) {
        stack.pop();
      }
    }
  }
  return root.childNodes.slice();
}

function walk(el, fn) {
  fn(el);
  el.children.forEach((c) => walk(c, fn));
}

function parseSimpleSelector(part) {
  const src = part.trim();
  const tagMatch = src.match(/^[a-zA-Z][\w-]*/);
  const tag = tagMatch ? tagMatch[0].toLowerCase() : null;
  let rest = tagMatch ? src.slice(tagMatch[0].length) : src;
  const ids = [];
  const classes = [];
  const attrs = [];
  const bit = /#([\w-]+)|\.([\w-]+)|\[([^\]]+)\]/g;
  let m;
  while ((m = bit.exec(rest))) {
    if (m[1]) ids.push(m[1]);
    else if (m[2]) classes.push(m[2]);
    else {
      const raw = m[3];
      const eq = raw.match(/^([^\s=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|(\S+)))?$/);
      if (eq) {
        attrs.push({
          name: eq[1].toLowerCase(),
          value: eq[2] != null ? eq[2] : eq[3] != null ? eq[3] : eq[4] != null ? eq[4] : null,
        });
      }
    }
  }
  return { tag, ids, classes, attrs };
}

function matchesSimple(el, sel) {
  if (sel.tag && el.tagName.toLowerCase() !== sel.tag) return false;
  for (const id of sel.ids) {
    if (el.getAttribute('id') !== id) return false;
  }
  const classNames = new Set((el.className || '').split(/\s+/).filter(Boolean));
  for (const c of sel.classes) {
    if (!classNames.has(c)) return false;
  }
  for (const attr of sel.attrs) {
    if (!el.hasAttribute(attr.name)) return false;
    if (attr.value != null && el.getAttribute(attr.name) !== attr.value) return false;
  }
  return true;
}

function matchesSelector(el, selector) {
  const groups = String(selector).split(',').map((s) => s.trim()).filter(Boolean);
  return groups.some((group) => {
    const parts = group.split(/\s+/).map(parseSimpleSelector);
    // For a single simple selector, just test el.
    if (parts.length === 1) return matchesSimple(el, parts[0]);
    // For descendant, el must match the last part and have ancestors matching earlier parts
    if (!matchesSimple(el, parts[parts.length - 1])) return false;
    let current = el.parentNode;
    let need = parts.length - 2;
    while (current && current.nodeType === 1 && need >= 0) {
      if (matchesSimple(current, parts[need])) need -= 1;
      current = current.parentNode;
    }
    return need < 0;
  });
}

function createDocument(html) {
  const doc = {
    nodeType: 9,
    nodeName: '#document',
  };
  const body = new MiniElement('body', doc);
  parseFragment(html, doc).forEach((n) => body.appendChild(n));
  doc.body = body;
  doc.createElement = (tag) => new MiniElement(tag, doc);
  doc.querySelector = (sel) => body.querySelector(sel);
  doc.querySelectorAll = (sel) => body.querySelectorAll(sel);
  return doc;
}

function loadChangelogApi(document, fetchImpl) {
  const siteJs = fs.readFileSync(SITE_JS, 'utf8');
  const start = siteJs.indexOf('  const CHANGELOG_SOURCE_BASES = [');
  const end = siteJs.indexOf('  initChangelogFilter();');
  if (start < 0 || end < 0 || end <= start) {
    throw new Error('could not extract changelog helpers from site.js');
  }
  const body = siteJs.slice(start, end);
  const window = {
    setTimeout,
    clearTimeout,
  };
  const fn = new Function(
    'window',
    'document',
    'fetch',
    'AbortController',
    `'use strict';\n${body}\nreturn {\n  parseStructuredLangChangelog,\n  mergeTriLingualChangelog,\n  renderChangelogReleases,\n  loadOfficialChangelog,\n  applyChangelogFilter,\n  CHANGELOG_SOURCE_BASES,\n  CHANGELOG_TIMEOUT_MS,\n};\n`,
  );
  return { api: fn(window, document, fetchImpl, AbortController), window };
}

function fixtureHtml({ withStatic = false, withPill = true, withHost = true } = {}) {
  const filters = `
    <div class="filter-row">
      <button type="button" class="filter-btn" data-filter="all" aria-pressed="true">全部</button>
      <button type="button" class="filter-btn" data-filter="mac" aria-pressed="false">Mac</button>
      <button type="button" class="filter-btn" data-filter="windows" aria-pressed="false">Windows</button>
    </div>`;
  const host = withHost ? `
    <div data-changelog-list>
      <p class="changelog-status" data-changelog-status data-changelog-state="loading" aria-live="polite">
        <span class="i18n-zh">正在加载更新记录…</span>
        <span class="i18n-en">Loading updates…</span>
      </p>
    </div>` : '';
  const stale = withStatic ? `
    <section class="doc" data-release>
      <div class="release-meta">
        <span class="release-ver"><span>0.0.0-stale</span></span>
        <span class="release-date">2020-01-01</span>
      </div>
      <ul class="change-list">
        <li class="change-item" data-cat="mac"><div class="change-text">stale static entry</div></li>
      </ul>
    </section>` : '';
  const pill = withPill ? `
    <div class="dl-release-pill">
      <span>当前最新</span>
      <span class="dl-release-ver">v0.0.0-stale</span>
      <span class="dl-release-dot">·</span>
      <span class="dl-release-date">2020-01-01</span>
    </div>` : '';
  return `${filters}${host}${stale}${pill}`;
}

function jsonResponse(text, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    async text() { return text; },
  };
}

function failingFetch() {
  return async () => { throw new Error('network down'); };
}

function sequenceFetch(handlers) {
  let i = 0;
  return async (url, opts) => {
    const handler = handlers[Math.min(i, handlers.length - 1)];
    i += 1;
    return handler(url, opts);
  };
}

function bundleFetch({ failGithub = false, omitHant = false } = {}) {
  const seen = [];
  const fn = async (url) => {
    seen.push(url);
    if (failGithub && /githubusercontent/.test(url)) throw new Error('github down');
    if (url.endsWith('/zh-Hans.md')) return jsonResponse(SAMPLE_ZH_HANS);
    if (url.endsWith('/zh-Hant.md')) {
      if (omitHant) throw new Error('hant missing');
      return jsonResponse(SAMPLE_ZH_HANT);
    }
    if (url.endsWith('/en.md')) return jsonResponse(SAMPLE_EN);
    throw new Error(`unexpected url: ${url}`);
  };
  fn.seen = seen;
  return fn;
}

/* -------------------------------------------------------------------------- */
/* Tests                                                                      */
/* -------------------------------------------------------------------------- */

test('parseStructuredLangChangelog and mergeTriLingualChangelog read tri-lingual releases', () => {
  const document = createDocument('<div></div>');
  const { api } = loadChangelogApi(document, failingFetch());
  const releases = api.mergeTriLingualChangelog(
    api.parseStructuredLangChangelog(SAMPLE_ZH_HANS),
    api.parseStructuredLangChangelog(SAMPLE_ZH_HANT),
    api.parseStructuredLangChangelog(SAMPLE_EN),
  );
  assert.equal(releases.length, 2);
  assert.equal(releases[0].version, '0.1.9');
  assert.equal(releases[0].date, '2026-11-29');
  assert.equal(releases[0].zh.length, 2);
  assert.equal(releases[0].zhHant.length, 2);
  assert.equal(releases[0].en.length, 2);
  assert.equal(releases[1].version, '0.1.8');
  assert.match(releases[1].zh[0], /仅 Mac/);
});

test('successful fetch replaces the shell with rendered releases and updates the pill', async () => {
  const document = createDocument(fixtureHtml({ withStatic: true, withHost: true, withPill: true }));
  const { api } = loadChangelogApi(document, bundleFetch());
  const ok = await api.loadOfficialChangelog();
  assert.equal(ok, true);

  const versions = document.querySelectorAll('section[data-release] .release-ver').map((el) => el.textContent.replace(/\s+/g, ''));
  assert.deepEqual(versions, ['0.1.9最新最新Latest', '0.1.8']);
  assert.equal(document.querySelector('.release-latest'), document.querySelector('section[data-release] .release-latest'));
  assert.equal(document.querySelectorAll('section[data-release]').length, 2);
  assert.equal(document.querySelector('[data-changelog-status]'), null);
  assert.equal(document.querySelector('.dl-release-ver').textContent, 'v0.1.9');
  assert.equal(document.querySelector('.dl-release-date').textContent, '2026-11-29');
  assert.equal(document.querySelector('.dl-release-dot').hidden, false);
  assert.equal(document.body.textContent.includes('0.0.0-stale'), false);
  assert.match(document.body.textContent, /词典导入/);
  assert.match(document.body.textContent, /詞典匯入/);
  assert.match(document.body.textContent, /Dictionary import/);

  api.applyChangelogFilter('mac');
  const items = document.querySelectorAll('[data-cat]');
  const visible = items.filter((el) => !el.hidden);
  assert.equal(visible.length, 2); // all-platform item + mac-only item
  const hiddenWindows = items.filter((el) => el.hidden);
  assert.ok(hiddenWindows.length >= 1);
});

test('failed fetch clears baked-in static entries and shows the failure state', async () => {
  const document = createDocument(fixtureHtml({ withStatic: true, withHost: true, withPill: true }));
  assert.equal(document.querySelector('section[data-release] .release-ver').textContent.trim(), '0.0.0-stale');
  const { api } = loadChangelogApi(document, failingFetch());
  const ok = await api.loadOfficialChangelog();
  assert.equal(ok, false);

  assert.equal(document.querySelectorAll('section[data-release]').length, 0);
  assert.equal(document.body.textContent.includes('0.0.0-stale'), false);
  assert.equal(document.body.textContent.includes('stale static entry'), false);

  const status = document.querySelector('[data-changelog-status]');
  assert.ok(status);
  assert.equal(status.getAttribute('data-changelog-state'), 'failure');
  assert.equal(status.hidden, false);
  assert.match(status.textContent, /暂时无法加载更新记录，请稍后再试/);
  assert.match(status.textContent, /Updates couldn’t be loaded right now/);

  assert.equal(document.querySelector('.dl-release-ver').textContent, '');
  assert.equal(document.querySelector('.dl-release-date').textContent, '');
  assert.equal(document.querySelector('.dl-release-dot').hidden, true);
});

test('failed fetch still clears static releases when the host was not shipped', async () => {
  const document = createDocument(fixtureHtml({ withStatic: true, withHost: false, withPill: false }));
  const { api } = loadChangelogApi(document, failingFetch());
  const ok = await api.loadOfficialChangelog();
  assert.equal(ok, false);
  assert.equal(document.querySelectorAll('section[data-release]').length, 0);
  const status = document.querySelector('[data-changelog-status]');
  assert.ok(status);
  assert.equal(status.getAttribute('data-changelog-state'), 'failure');
  assert.match(status.textContent, /暂时无法加载更新记录/);
});

test('parse failure after a heading-only payload shows the failure state, not static notes', async () => {
  const document = createDocument(fixtureHtml({ withStatic: true }));
  const fetchImpl = async () => jsonResponse(EMPTY_RELEASE_MARKDOWN);
  const { api } = loadChangelogApi(document, fetchImpl);
  const ok = await api.loadOfficialChangelog();
  assert.equal(ok, false);
  assert.equal(document.querySelectorAll('section[data-release]').length, 0);
  assert.equal(document.querySelector('[data-changelog-status]').getAttribute('data-changelog-state'), 'failure');
  assert.equal(document.querySelector('.dl-release-ver').textContent, '');
});

test('GitHub failure falls through to jsDelivr and still renders on success', async () => {
  const document = createDocument(fixtureHtml({ withStatic: true }));
  const fetchImpl = bundleFetch({ failGithub: true });
  const { api } = loadChangelogApi(document, fetchImpl);
  const ok = await api.loadOfficialChangelog();
  assert.equal(ok, true);
  assert.ok(fetchImpl.seen.some((u) => /raw\.githubusercontent\.com/.test(u)));
  assert.ok(fetchImpl.seen.some((u) => /jsdelivr/.test(u)));
  assert.equal(document.querySelectorAll('section[data-release]').length, 2);
  assert.equal(document.querySelector('.dl-release-ver').textContent, 'v0.1.9');
});

test('does not request CNB from the browser changelog loader', async () => {
  const document = createDocument(fixtureHtml());
  const { api } = loadChangelogApi(document, failingFetch());
  assert.equal(api.CHANGELOG_SOURCE_BASES.length, 2);
  for (const url of api.CHANGELOG_SOURCE_BASES) {
    assert.doesNotMatch(url, /cnb\.cool/i);
  }
});

test('renders zh-Hant changelog when present and falls back to zh-Hans when zh-Hant is absent', async () => {
  const document = createDocument(fixtureHtml({ withStatic: false }));
  const { api } = loadChangelogApi(document, bundleFetch({ omitHant: true }));
  const ok = await api.loadOfficialChangelog();
  assert.equal(ok, true);
  assert.match(document.body.innerHTML, /class="i18n-zh-hant"><strong>词典导入<\/strong>/);

  const doc2 = createDocument(fixtureHtml({ withStatic: false }));
  const { api: api2 } = loadChangelogApi(doc2, bundleFetch({ omitHant: false }));
  const ok2 = await api2.loadOfficialChangelog();
  assert.equal(ok2, true);
  assert.match(doc2.body.innerHTML, /class="i18n-zh-hant"><strong>詞典匯入<\/strong>/);
});
