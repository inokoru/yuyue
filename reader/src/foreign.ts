// 外文原著: the word under a click (点词), the words kept in the 生词本 marked
// with a dotted line wherever they turn up, and translations under paragraphs (译).
//
// Words are runs of Latin, Greek or Cyrillic letters; an apostrophe or hyphen between letters
// stays inside. CJK text never makes a word, so a click on Chinese stays a plain tap.

import { caretAt, fragmentsOf, sentenceOf, state } from './layout';
import { Highlight, pointOf, rangeOf, registry, textNodes } from './marks';

const LETTER = 'A-Za-z\\u00C0-\\u024F\\u1E00-\\u1EFF\\u0370-\\u03FF\\u0400-\\u04FF';
const WORDS = new RegExp('[' + LETTER + "](?:[" + LETTER + "]|['\\u2019\\-](?=[" + LETTER + ']))*', 'g');
const IS_LETTER = new RegExp('[' + LETTER + ']');
const HAS_WORD = /[\p{L}\p{N}]/u;

let lookupOn = false;
let translateOnDoubleTap = false;
let trLookupOn = false;

export interface LookPoint {
  s: number;
  o: number;
  /** Present when pointing into a rendered `<yy-tr>` block (its `data-yy-last` paragraph key). */
  tr?: number;
}

export interface WordHit {
  text: string;
  start: LookPoint;
  end: LookPoint;
  sentence: string;
  rect: { x: number; y: number; width: number; height: number };
  /** BCP-47 language tag when the word was hit inside a `<yy-tr lang="...">` translation block. */
  lang?: string;
}

export function setLookup(on: boolean, translate: boolean = on, translation: boolean = on): void {
  lookupOn = !!on;
  translateOnDoubleTap = lookupOn && !!translate;
  trLookupOn = !!translation;
  drawVocab();
}

export function translatesOnDoubleTap(): boolean {
  return translateOnDoubleTap;
}

function isLookupableLang(lang: string | null | undefined): boolean {
  const raw = (lang || '').trim().toLowerCase();
  if (!raw) return false;
  const base = raw.split(/[-_]/)[0];
  return base !== 'zh' && base !== 'lzh' && base !== 'ja' && base !== 'ko' && base !== 'und';
}

function trTextNodes(tr: HTMLElement): Text[] {
  if (tr.childNodes.length === 1 && tr.firstChild && tr.firstChild.nodeType === 3) {
    return [tr.firstChild as Text];
  }
  const out: Text[] = [];
  const w = document.createTreeWalker(tr, NodeFilter.SHOW_TEXT, null);
  for (let t = w.nextNode(); t; t = w.nextNode()) out.push(t as Text);
  return out;
}

function sentenceAround(text: string, from: number, to: number): string {
  const CLOSING = /["”’')\]】]/;
  let start = 0;
  for (let i = from - 1; i >= 0; i--) {
    const ch = text[i];
    if (ch === '\n') {
      start = i + 1;
      break;
    }
    if (ch === '.' || ch === '!' || ch === '?') {
      let j = i + 1;
      while (j < from && CLOSING.test(text[j])) j++;
      if (j < from && /\s/.test(text[j])) {
        while (j < from && /\s/.test(text[j])) j++;
        if (j <= from) {
          start = j;
          break;
        }
      }
    }
  }
  let end = text.length;
  for (let i = to; i < text.length; i++) {
    const ch = text[i];
    if (ch === '\n') {
      end = i;
      break;
    }
    if (ch === '.' || ch === '!' || ch === '?') {
      let j = i + 1;
      while (j < text.length && CLOSING.test(text[j])) j++;
      if (j === text.length || /\s/.test(text[j])) {
        end = j;
        break;
      }
    }
  }
  return text.slice(start, end).replace(/\s+/g, ' ').trim();
}

function matchBoxAt(t: Text, from: number, to: number, x: number, y: number, r: Range): DOMRect | null {
  r.setStart(t, from);
  r.setEnd(t, to);
  const boxes = Array.prototype.slice.call(r.getClientRects()) as DOMRect[];
  return boxes.find((b) => x >= b.left - 2 && x <= b.right + 2 && y >= b.top - 3 && y <= b.bottom + 3) || null;
}

function wordInTranslation(tr: HTMLElement, x: number, y: number): WordHit | null {
  const lang = (tr.getAttribute('lang') || '').trim();
  if (!isLookupableLang(lang)) return null;
  const first = Number(tr.getAttribute('data-yy-first'));
  const last = Number(tr.getAttribute('data-yy-last'));
  if (!isFinite(first) || !isFinite(last) || first < 0 || last < 0) return null;
  const nodes = trTextNodes(tr);
  if (!nodes.length) return null;

  const r = document.createRange();
  const buildHit = (t: Text, from: number, to: number, raw: string, box: DOMRect): WordHit => {
    let baseOffset = 0;
    let fullText = '';
    let seen = false;
    for (const node of nodes) {
      if (node === t) seen = true;
      if (!seen) baseOffset += node.data.length;
      fullText += node.data;
    }
    const absFrom = baseOffset + from;
    const absTo = baseOffset + to;
    return {
      text: raw.replace(/’/g, "'"),
      start: { s: first, o: absFrom, tr: last },
      end: { s: first, o: absTo, tr: last },
      sentence: sentenceAround(fullText, absFrom, absTo),
      rect: { x: box.left, y: box.top, width: box.width, height: box.height },
      lang,
    };
  };

  // Fast path: caretAt resolves the exact text node and offset on Chromium and in translation-only mode.
  const c = caretAt(x, y);
  if (c && c.node.nodeType === 3 && tr.contains(c.node)) {
    const t = c.node as Text;
    if (IS_LETTER.test(t.data)) {
      WORDS.lastIndex = 0;
      for (let m = WORDS.exec(t.data); m; m = WORDS.exec(t.data)) {
        const from = m.index;
        const to = from + m[0].length;
        if (c.offset < from || c.offset > to) continue;
        const box = matchBoxAt(t, from, to, x, y, r);
        return box ? buildHit(t, from, to, m[0], box) : null;
      }
      return null;
    }
  }

  // Fallback for engines (notably WebKit on `user-select: none` bilingual `<yy-tr>`) where
  // caretRangeFromPoint snaps outside unselectable text: test word ranges directly in this block.
  for (const t of nodes) {
    if (!IS_LETTER.test(t.data)) continue;
    WORDS.lastIndex = 0;
    for (let m = WORDS.exec(t.data); m; m = WORDS.exec(t.data)) {
      const from = m.index;
      const to = from + m[0].length;
      const box = matchBoxAt(t, from, to, x, y, r);
      if (box) return buildHit(t, from, to, m[0], box);
    }
  }
  return null;
}

// A double click translates the sentence there, so it must not also select a word.
document.addEventListener(
  'mousedown',
  (e) => {
    if (translateOnDoubleTap && e.detail >= 2) e.preventDefault();
  },
  true,
);

/** The word under a click in a foreign book or a foreign-language `<yy-tr>` translation, or null. */
export function wordAt(x: number, y: number): WordHit | null {
  if (trLookupOn) {
    const el = document.elementFromPoint(x, y);
    const tr = el && el.closest ? (el.closest('yy-tr') as HTMLElement | null) : null;
    if (tr && tr.closest('#yy-content')) {
      return wordInTranslation(tr, x, y);
    }
  }
  if (!lookupOn) return null;
  const c = caretAt(x, y);
  if (!c || c.node.nodeType !== 3) return null;
  const t = c.node as Text;
  if (sentenceOf(t.parentElement) == null) return null;
  const data = t.data;
  WORDS.lastIndex = 0;
  for (let m = WORDS.exec(data); m; m = WORDS.exec(data)) {
    const from = m.index;
    const to = from + m[0].length;
    if (c.offset < from || c.offset > to) continue;
    const r = document.createRange();
    // The caret snaps to the nearest letter; only a click on the word itself counts.
    const box = matchBoxAt(t, from, to, x, y, r);
    if (!box) return null;
    const start = pointOf(t, from, true);
    const end = pointOf(t, to, false);
    if (!start || !end) return null;
    return {
      text: m[0].replace(/’/g, "'"),
      start,
      end,
      sentence: textNodes(start.s)
        .map((n) => n.data)
        .join('')
        .trim(),
      rect: { x: box.left, y: box.top, width: box.width, height: box.height },
    };
  }
  return null;
}

let looking: { start: LookPoint; end: LookPoint } | null = null;

function trBlockByLast(last: number): { el: HTMLElement; first: number; last: number } | null {
  if (trBlocks.length && trBlocks[0].el.isConnected) {
    let lo = 0;
    let hi = trBlocks.length;
    while (lo < hi) {
      const mid = (lo + hi) >>> 1;
      if (trBlocks[mid].last < last) lo = mid + 1;
      else hi = mid;
    }
    if (lo < trBlocks.length && trBlocks[lo].last === last) return trBlocks[lo];
  }
  const el = document.querySelector(`#yy-content yy-tr[data-yy-last="${last}"]`) as HTMLElement | null;
  if (!el) return null;
  const first = Number(el.getAttribute('data-yy-first'));
  return { el, first: isFinite(first) ? first : last, last };
}

function trRangeOf(tr: HTMLElement, from: number, to: number): Range | null {
  if (to <= from) return null;
  const nodes = trTextNodes(tr);
  const resolve = (offset: number): { node: Text; offset: number } | null => {
    let pos = 0;
    for (const node of nodes) {
      const len = node.data.length;
      if (offset <= pos + len) return { node, offset: Math.max(0, offset - pos) };
      pos += len;
    }
    return null;
  };
  const a = resolve(from);
  const b = resolve(to);
  if (!a || !b) return null;
  const r = document.createRange();
  try {
    r.setStart(a.node, a.offset);
    r.setEnd(b.node, b.offset);
  } catch {
    return null;
  }
  return r.collapsed ? null : r;
}

/** The word being looked up, washed in the accent; null clears it. */
export function setLooking(start: LookPoint | null, end: LookPoint | null): void {
  looking =
    start && end
      ? {
          start: start.tr != null ? { s: start.s, o: start.o, tr: start.tr } : { s: start.s, o: start.o },
          end: end.tr != null ? { s: end.s, o: end.o, tr: end.tr } : { s: end.s, o: end.o },
        }
      : null;
  drawLooking();
}

export function drawLooking(): void {
  const reg = registry();
  if (!reg || !Highlight) return;
  let r: Range | null = null;
  if (looking) {
    if (looking.start.tr != null) {
      const block = trBlockByLast(looking.start.tr);
      if (block) r = trRangeOf(block.el, looking.start.o, looking.end.o);
    } else {
      r = rangeOf(looking.start, looking.end);
    }
  }
  if (r) reg.set('yy-look', new Highlight(r));
  else reg.delete('yy-look');
}

/** Forms of an English word that count as the same word: fix → fixes, fixed, fixing. Keep in
 *  step with the core's `words::forms`. */
function forms(word: string): string[] {
  const w = word.trim().toLowerCase();
  const out = [w];
  if (w.length < 3 || !/^[a-z]+$/.test(w)) return out;
  const add = (s: string): void => {
    if (out.indexOf(s) < 0) out.push(s);
  };
  add(w + 's');
  add(w + 'es');
  add(w + 'ed');
  add(w + 'ing');
  add(w + "'s");
  if (w.endsWith('e')) {
    add(w + 'd');
    add(w.slice(0, -1) + 'ing');
  }
  if (w.endsWith('y')) {
    add(w.slice(0, -1) + 'ies');
    add(w.slice(0, -1) + 'ied');
  }
  return out;
}

let vocab: Record<string, true> = {};

/** 生词: the words kept to learn, dotted wherever they appear in this section. */
export function setVocab(words: string[] | null): void {
  vocab = {};
  for (const w of words || []) for (const f of forms(w)) vocab[f] = true;
  drawVocab();
}

export function drawVocab(): void {
  const reg = registry();
  if (!reg || !Highlight) return;
  const ranges: Range[] = [];
  if (Object.keys(vocab).length) {
    const collect = (t: Text): void => {
      if (!IS_LETTER.test(t.data)) return;
      WORDS.lastIndex = 0;
      for (let m = WORDS.exec(t.data); m; m = WORDS.exec(t.data)) {
        if (!vocab[m[0].toLowerCase().replace(/’/g, "'")]) continue;
        const r = document.createRange();
        r.setStart(t, m.index);
        r.setEnd(t, m.index + m[0].length);
        ranges.push(r);
      }
    };
    const lookupableTrs = trBlocks.filter((b) => b.el.isConnected && isLookupableLang(b.el.getAttribute('lang')));
    if (lookupOn || lookupableTrs.length === 0) {
      for (let s = 0; s < state.sentenceCount; s++) {
        for (const t of textNodes(s)) collect(t);
      }
    }
    for (const block of lookupableTrs) {
      for (const t of trTextNodes(block.el)) collect(t);
    }
  }
  if (ranges.length) reg.set('yy-vocab', new Highlight(...ranges));
  else reg.delete('yy-vocab');
}

// ---------- 难词注释 ----------

let glosses: Record<string, string> = {};
let glossLayer: HTMLElement | null = null;

/** 难词注释: a short meaning above each harder word, keyed by its spelling in lower case. */
export function setGlosses(list: { form: string; gloss: string }[] | null): void {
  glosses = {};
  for (const g of list || []) glosses[g.form] = g.gloss;
  drawGlosses();
}

let cachedGlossProbeKey = '';
let cachedGlossProbeSize = 0;

/** Writes the meanings above the words, in the leading between lines; called again after
 *  every relayout. Where two would run into each other on a line, the second is left out. */
export function drawGlosses(): void {
  if (glossLayer) glossLayer.textContent = '';
  if (!Object.keys(glosses).length) return;
  if (!glossLayer) {
    glossLayer = document.createElement('yy-glosses');
    glossLayer.setAttribute('aria-hidden', 'true');
    document.documentElement.appendChild(glossLayer);
  }
  const rootCs = getComputedStyle(document.documentElement);
  const probeKey =
    rootCs.getPropertyValue('--yy-fs') +
    '|' +
    rootCs.getPropertyValue('--yy-font') +
    '|' +
    (document.documentElement.getAttribute('data-yy-gl-size') || '') +
    '|' +
    rootCs.getPropertyValue('--yy-gl-scale').trim() +
    '|' +
    rootCs.getPropertyValue('--yy-gl-min').trim();
  let size = cachedGlossProbeKey === probeKey ? cachedGlossProbeSize : 0;
  if (!(size > 0)) {
    const probe = document.createElement('yy-gl');
    probe.textContent = '注';
    glossLayer.appendChild(probe);
    size = probe.getBoundingClientRect().height || 9;
    glossLayer.removeChild(probe);
    cachedGlossProbeKey = probeKey;
    cachedGlossProbeSize = size;
  }
  const sx = window.pageXOffset;
  const sy = window.pageYOffset;
  const paged = document.documentElement.getAttribute('data-yy-mode') !== 'scrolled' && state.W > 0;
  const cols = paged ? Math.max(1, parseInt(rootCs.getPropertyValue('--yy-cols'), 10) || 1) : 1;
  const pitch = paged ? state.W / cols : state.W || window.innerWidth;
  const out = document.createDocumentFragment();
  const r = document.createRange();
  let lineTop = NaN;
  let lineCol = NaN;
  let lineRight = -Infinity;
  for (let s = 0; s < state.sentenceCount; s++) {
    for (const t of textNodes(s)) {
      if (!IS_LETTER.test(t.data)) continue;
      WORDS.lastIndex = 0;
      for (let m = WORDS.exec(t.data); m; m = WORDS.exec(t.data)) {
        const gloss = glosses[m[0].toLowerCase().replace(/’/g, "'")];
        if (!gloss) continue;
        r.setStart(t, m.index);
        r.setEnd(t, m.index + m[0].length);
        const b = r.getClientRects()[0];
        if (!b || !b.width) continue;
        let units = 0;
        for (const ch of gloss) units += ch.charCodeAt(0) < 128 ? 0.6 : 1;
        const width = Math.ceil(units * size);
        const midDoc = b.left + sx + b.width / 2;
        const colStart = paged ? Math.floor(midDoc / pitch) * pitch : 0;
        const minX = colStart + 4;
        const maxX = colStart + pitch - 4;
        if (width > maxX - minX) continue;
        const clampedDoc = Math.max(minX + width / 2, Math.min(maxX - width / 2, midDoc));
        const mid = clampedDoc - sx;
        if (!(Math.abs(b.top - lineTop) <= 2) || colStart !== lineCol) {
          lineTop = b.top;
          lineCol = colStart;
          lineRight = -Infinity;
        }
        if (mid - width / 2 < lineRight + size / 2) continue;
        lineRight = mid + width / 2;
        const el = document.createElement('yy-gl');
        el.textContent = gloss;
        el.style.left = clampedDoc + 'px';
        el.style.top = b.top + sy - size * 1.05 + 'px';
        out.appendChild(el);
      }
    }
  }
  glossLayer.appendChild(out);
}

// ---------- 译 ----------

/** The block a sentence's first fragment sits in: a paragraph, a heading, a list item. */
export function blockOf(s: number, displayCache?: Map<Element, string>): Element | null {
  const f = fragmentsOf(s)[0];
  if (!f) return null;
  let el: Element | null = f.parentElement;
  while (el && el !== document.body) {
    let d = displayCache?.get(el);
    if (d === undefined) {
      d = getComputedStyle(el).display;
      displayCache?.set(el, d);
    }
    if (d === 'block' || d === 'list-item' || d === 'table-cell') return el;
    el = el.parentElement;
  }
  return null;
}

export interface Paragraph {
  /** First and last sentence in it. */
  first: number;
  last: number;
  text: string;
}

/** The section's paragraphs that have words, for translating (foreign books or classical Chinese). */
export function paragraphs(): Paragraph[] {
  const out: Paragraph[] = [];
  const displayCache = new Map<Element, string>();
  let block: Element | null = null;
  for (let s = 0; s < state.sentenceCount; s++) {
    const b = blockOf(s, displayCache);
    const text = textNodes(s)
      .map((n) => n.data)
      .join('');
    if (b && b === block && out.length) {
      const p = out[out.length - 1];
      p.last = s;
      p.text += text;
    } else {
      out.push({ first: s, last: s, text });
      block = b;
    }
  }
  return out
    .map((p) => ({ first: p.first, last: p.last, text: p.text.replace(/\s+/g, ' ').trim() }))
    .filter((p) => HAS_WORD.test(p.text));
}

let trBlocks: { el: HTMLElement; first: number; last: number }[] = [];

/** Puts each translation under its paragraph (keyed by the paragraph's last sentence); null
 *  takes them all away. When `only` is true, source paragraphs with a translation are hidden
 *  and `<yy-tr>` renders in full body typography. The caller relays out afterwards. */
export function setTranslations(list: { last: number; text: string; lang?: string }[] | null, only = false): void {
  const old = document.querySelectorAll('yy-tr');
  for (let i = 0; i < old.length; i++) old[i].parentNode && old[i].parentNode!.removeChild(old[i]);
  const prevSrc = document.querySelectorAll('.yy-tr-src');
  for (let i = 0; i < prevSrc.length; i++) prevSrc[i].classList.remove('yy-tr-src');
  trBlocks = [];
  if (!list || !list.length) {
    delete document.documentElement.dataset.yyTrMode;
    drawVocab();
    drawLooking();
    return;
  }
  document.documentElement.dataset.yyTrMode = only ? 'only' : 'bilingual';
  // Resolve all paragraph blocks first so `getComputedStyle` inside `blockOf` never interleaves
  // with DOM class writes and `<yy-tr>` insertions.
  const displayCache = new Map<Element, string>();
  const resolved: { block: Element; item: { last: number; text: string; lang?: string }; first: number; last: number }[] = [];
  for (const item of list) {
    const b = blockOf(item.last, displayCache);
    if (!b || !b.parentNode) continue;
    const spans = b.querySelectorAll('.s[data-s]');
    let first = item.last;
    let last = item.last;
    for (let i = 0; i < spans.length; i++) {
      const idx = Number(spans[i].getAttribute('data-s'));
      if (idx >= 0) {
        if (idx < first) first = idx;
        if (idx > last) last = idx;
      }
    }
    resolved.push({ block: b, item, first, last });
  }
  for (const { block: b, item, first, last } of resolved) {
    b.classList.add('yy-tr-src');
    const el = document.createElement('yy-tr');
    el.setAttribute('lang', item.lang || 'zh-Hans');
    el.setAttribute('data-yy-first', String(first));
    el.setAttribute('data-yy-last', String(last));
    el.textContent = item.text;
    b.parentNode!.insertBefore(el, b.nextSibling);
    trBlocks.push({ el, first, last });
  }
  trBlocks.sort((a, b) => a.first - b.first || a.last - b.last);
  drawVocab();
  drawLooking();
}

/** In translation-only mode (`data-yy-tr-mode="only"`), finds the visible `<yy-tr>` block covering sentence `s`. */
export function translationBlockOf(s: number): { el: HTMLElement; first: number; last: number } | null {
  if (document.documentElement.dataset.yyTrMode !== 'only') return null;
  if (trBlocks.length && trBlocks[0].el.isConnected) {
    let lo = 0;
    let hi = trBlocks.length;
    while (lo < hi) {
      const mid = (lo + hi) >>> 1;
      if (trBlocks[mid].last < s) lo = mid + 1;
      else hi = mid;
    }
    if (lo < trBlocks.length && s >= trBlocks[lo].first && s <= trBlocks[lo].last) {
      return trBlocks[lo];
    }
    return null;
  }
  const trs = document.querySelectorAll('yy-tr');
  for (let i = 0; i < trs.length; i++) {
    const el = trs[i] as HTMLElement;
    const first = Number(el.getAttribute('data-yy-first'));
    const last = Number(el.getAttribute('data-yy-last'));
    if (s >= first && s <= last) return { el, first, last };
  }
  return null;
}

/** Switches between bilingual (`only=false`) and translation-only (`only=true`) when translations are present. */
export function setTranslationOnly(only: boolean): void {
  if (!document.querySelector('yy-tr')) return;
  document.documentElement.dataset.yyTrMode = only ? 'only' : 'bilingual';
}
