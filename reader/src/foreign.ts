// 外文原著: the word under a click (点词), the words kept in the 生词本 marked
// with a dotted line wherever they turn up, and translations under paragraphs (译).
//
// Words are runs of Latin, Greek or Cyrillic letters; an apostrophe or hyphen between letters
// stays inside. CJK text never makes a word, so a click on Chinese stays a plain tap.

import { caretAt, fragmentsOf, sentenceOf, state } from './layout';
import { Highlight, Point, pointOf, rangeOf, registry, textNodes } from './marks';

const LETTER = 'A-Za-z\\u00C0-\\u024F\\u1E00-\\u1EFF\\u0370-\\u03FF\\u0400-\\u04FF';
const WORDS = new RegExp('[' + LETTER + "](?:[" + LETTER + "]|['\\u2019\\-](?=[" + LETTER + ']))*', 'g');
const IS_LETTER = new RegExp('[' + LETTER + ']');
const HAS_WORD = /[\p{L}\p{N}]/u;

let lookupOn = false;
let translateOnDoubleTap = false;

export interface WordHit {
  text: string;
  start: Point;
  end: Point;
  sentence: string;
  rect: { x: number; y: number; width: number; height: number };
}

export function setLookup(on: boolean, translate: boolean = on): void {
  lookupOn = !!on;
  translateOnDoubleTap = lookupOn && translate;
}

export function translatesOnDoubleTap(): boolean {
  return translateOnDoubleTap;
}

// A double click translates the sentence there, so it must not also select a word.
document.addEventListener(
  'mousedown',
  (e) => {
    if (translateOnDoubleTap && e.detail >= 2) e.preventDefault();
  },
  true,
);

/** The word under a click in a book being read in another language, or null. */
export function wordAt(x: number, y: number): WordHit | null {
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
    r.setStart(t, from);
    r.setEnd(t, to);
    // The caret snaps to the nearest letter; only a click on the word itself counts.
    const boxes = Array.prototype.slice.call(r.getClientRects()) as DOMRect[];
    const box = boxes.find((b) => x >= b.left - 2 && x <= b.right + 2 && y >= b.top - 3 && y <= b.bottom + 3);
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

let looking: { start: Point; end: Point } | null = null;

/** The word being looked up, washed in the accent; null clears it. */
export function setLooking(start: Point | null, end: Point | null): void {
  looking = start && end ? { start: { s: start.s, o: start.o }, end: { s: end.s, o: end.o } } : null;
  drawLooking();
}

export function drawLooking(): void {
  const reg = registry();
  if (!reg || !Highlight) return;
  const r = looking ? rangeOf(looking.start, looking.end) : null;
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
    for (let s = 0; s < state.sentenceCount; s++) {
      for (const t of textNodes(s)) {
        if (!IS_LETTER.test(t.data)) continue;
        WORDS.lastIndex = 0;
        for (let m = WORDS.exec(t.data); m; m = WORDS.exec(t.data)) {
          if (!vocab[m[0].toLowerCase().replace(/’/g, "'")]) continue;
          const r = document.createRange();
          r.setStart(t, m.index);
          r.setEnd(t, m.index + m[0].length);
          ranges.push(r);
        }
      }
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
