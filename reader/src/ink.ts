// Read-aloud active sentence highlighting (contract §7):
//   - text  (文字变色, default): active sentence text turns vivid `--yy-read-fg` (zero underline).
//   - fill  (底色高亮):          soft rounded translucent highlighter wash behind crisp book ink.
//   - sweep (流光扫读):          soft sentence footprint + smooth GPU-composited wash sweeping across.
//   - focus (聚光专注):          gently dims surrounding sentences while keeping the active sentence crisp.
//   - line  (墨线):              2px sweeping underline growing on the compositor (`scaleX(0 -> 1)`).
//
// In every mode, line-box geometry predicts when the reading head crosses onto another page so
// `activePage` auto-page-turning stays identical regardless of highlight style.

import { post } from './bridge';
import { fragmentsOf, pageOfRect, state } from './layout';
import { Highlight as HighlightCtor, lineBoxes, registry, textNodes } from './marks';

export type InkStyle = 'text' | 'fill' | 'sweep' | 'focus' | 'line';

interface Bar {
  el: HTMLElement;
  start: number;
  dur: number;
  anim: Animation | null;
}

let active: number | null = null;
let activeEls: HTMLElement[] = [];
let bars: Bar[] = [];
let inkLayer: HTMLElement | null = null;
let total = 0;
let playing = false;
let full = false;
let currentStyle: InkStyle = 'text';
// The reader's own clock: `base` ms of the sentence had elapsed at performance time `at`.
let base = 0;
let at = 0;
let events: { t: number; page: number }[] = [];
let timers: number[] = [];
let postedPage = -1;

const now = (): number => (typeof window.performance?.now === 'function' ? window.performance.now() : Date.now());
const reducedMotion =
  typeof window !== 'undefined' && typeof window.matchMedia === 'function'
    ? window.matchMedia('(prefers-reduced-motion: reduce)')
    : null;

function inkStyle(): InkStyle {
  const v = document.documentElement.getAttribute('data-yy-ink-style');
  if (v === 'fill' || v === 'sweep' || v === 'focus' || v === 'line') return v;
  return 'text';
}

export function elapsed(): number {
  const e = playing ? base + (now() - at) : base;
  return Math.max(0, Math.min(total, e));
}

function spokenLength(el: Element): number {
  let n = 0;
  const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, null);
  for (let t = w.nextNode(); t; t = w.nextNode()) {
    let skip = false;
    for (let p = t.parentNode as Element | null; p && p !== el.parentNode; p = p.parentNode as Element | null) {
      if (p.nodeName === 'RT' || p.nodeName === 'RP' || (p.classList && p.classList.contains('yy-noteref'))) {
        skip = true;
        break;
      }
    }
    if (!skip) n += (t as Text).data.replace(/\s+/g, ' ').length;
  }
  return n;
}

function useFull(): boolean {
  const root = document.documentElement;
  return (
    root.getAttribute('data-yy-motion') === 'reduced' ||
    root.getAttribute('data-yy-eink') === '1' ||
    !!(reducedMotion && reducedMotion.matches) ||
    typeof (document.documentElement as HTMLElement).animate !== 'function'
  );
}

function inkHeightPx(): number {
  const v = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--yy-ink-w'));
  return v > 0 ? v : 2;
}

function clearTimers(): void {
  for (const t of timers) clearTimeout(t);
  timers = [];
}

function setReadHighlight(s: number | null): void {
  const reg = registry();
  if (!reg) return;
  if (s == null || !HighlightCtor) {
    reg.delete('yy-read-text');
    return;
  }
  const nodes = textNodes(s);
  const ranges: Range[] = [];
  for (const t of nodes) {
    if (!t.data.length) continue;
    const r = document.createRange();
    r.selectNodeContents(t);
    ranges.push(r);
  }
  if (!ranges.length) {
    reg.delete('yy-read-text');
    return;
  }
  const hl = new HighlightCtor(...ranges) as unknown as { priority?: number };
  try {
    hl.priority = 50;
  } catch {
    // Ignore on engines without writable priority.
  }
  reg.set('yy-read-text', hl);
}

function teardown(): void {
  clearTimers();
  stopWords();
  setReadHighlight(null);
  document.documentElement.removeAttribute('data-yy-reading');
  for (const b of bars) if (b.anim) b.anim.cancel();
  bars = [];
  if (inkLayer) {
    inkLayer.textContent = '';
    inkLayer.classList.remove('yy-ink-lite', 'yy-ink-fill', 'yy-ink-sweep', 'yy-ink-focus');
  }
  for (const el of activeEls) el.classList.remove('yy-ink', 'yy-ink-full', 'yy-ink-lite');
  activeEls = [];
  events = [];
}

function pageAt(e: number): number {
  let page = events.length ? events[0].page : -1;
  for (const ev of events) {
    if (ev.t <= e) page = ev.page;
    else break;
  }
  return page;
}

function emit(page: number): void {
  if (active == null || page < 0 || page === postedPage) return;
  postedPage = page;
  post({ type: 'activePage', sentence: active, page });
}

function schedule(): void {
  clearTimers();
  if (!playing || active == null) return;
  const e = elapsed();
  for (const ev of events) {
    if (ev.t <= e) continue;
    const page = ev.page;
    timers.push(window.setTimeout(() => emit(page), ev.t - e));
  }
}

function sync(b: Bar, e: number): void {
  const a = b.anim;
  if (!a) return;
  const end = b.start + b.dur;
  a.currentTime = Math.max(0, Math.min(end, e));
  // play() on a finished animation rewinds it to the start, so only resume unfinished ones.
  if (playing && e < end) {
    if (a.playState !== 'running') a.play();
  } else if (a.playState !== 'paused') {
    a.pause();
  }
}

export interface ActiveOptions {
  durationMs?: number | null;
  elapsedMs?: number | null;
  playing?: boolean | null;
  /** 逐词跟读: when each word starts, as [character offset in the sentence, ms] pairs laid end
   *  to end. The sentence's highlight softens and the word being said stands out. */
  words?: number[] | null;
}

// 逐词跟读: each word's range and start, and the one highlighted now.
let words: { range: Range; t: number }[] = [];
let lastWords: number[] | null = null;
let wordShown = -1;
let wordTimer = 0;

// DOM ranges address UTF-16 units. Only text containing supplementary characters
// needs a table to translate the recording's code-point offsets.
function timedWords(frags: HTMLElement[], list: number[]): typeof words {
  const runs: { node: Text; start: number; end: number; units: number[] | null }[] = [];
  let length = 0;
  for (const frag of frags) {
    const walker = document.createTreeWalker(frag, NodeFilter.SHOW_TEXT);
    for (let t = walker.nextNode(); t; t = walker.nextNode()) {
      const node = t as Text;
      const text = node.data;
      if (!text) continue;
      let units: number[] | null = null;
      if (/[\uD800-\uDBFF][\uDC00-\uDFFF]/.test(text)) {
        units = [0];
        for (const ch of text) units.push(units[units.length - 1] + ch.length);
      }
      const start = length;
      length += units ? units.length - 1 : text.length;
      runs.push({ node, start, end: length, units });
    }
  }

  // Pick the node containing the character. At a fragment boundary a word ends
  // in the preceding node and the next word starts in the following one.
  const runAt = (character: number) => {
    let lo = 0;
    let hi = runs.length - 1;
    while (lo < hi) {
      const mid = (lo + hi) >>> 1;
      if (runs[mid].end <= character) lo = mid + 1;
      else hi = mid;
    }
    return runs[lo];
  };
  const timed: typeof words = [];
  for (let k = 0; k + 1 < list.length; k += 2) {
    const a = Math.max(0, Math.floor(list[k]));
    const b = Math.min(length, k + 2 < list.length ? Math.floor(list[k + 2]) : length);
    if (!(a < b)) continue;
    const first = runAt(a);
    const last = b <= first.end ? first : runAt(b - 1);
    const range = document.createRange();
    range.setStart(first.node, first.units ? first.units[a - first.start] : a - first.start);
    range.setEnd(last.node, last.units ? last.units[b - last.start] : b - last.start);
    timed.push({ range, t: list[k + 1] });
  }
  return timed;
}

function showWord(): void {
  if (wordTimer) {
    clearTimeout(wordTimer);
    wordTimer = 0;
  }
  const hl = registry();
  const H = HighlightCtor;
  if (!hl || !H || full || !words.length) return;
  const e = elapsed();
  let i = -1;
  for (let k = 0; k < words.length && words[k].t <= e; k++) i = k;
  if (i !== wordShown) {
    wordShown = i;
    if (i >= 0) {
      const h = new H(words[i].range) as unknown as { priority?: number };
      try {
        h.priority = 60;
      } catch {
        // Ignore on engines without writable priority.
      }
      hl.set('yy-word', h);
    } else hl.delete('yy-word');
  }
  if (playing && i + 1 < words.length) {
    wordTimer = window.setTimeout(showWord, Math.max(0, words[i + 1].t - e));
  }
}

function stopWords(): void {
  if (wordTimer) clearTimeout(wordTimer);
  wordTimer = 0;
  words = [];
  wordShown = -1;
  registry()?.delete('yy-word');
}

function sameTiming(a: number[] | null, b: number[] | null): boolean {
  return a === b || (a !== null && b !== null && a.length === b.length && a.every((t, i) => t === b[i]));
}

function startWords(frags: HTMLElement[], list: number[] | null): void {
  stopWords();
  lastWords = list?.slice() ?? null;
  if (!full && list && list.length >= 4) words = timedWords(frags, list);
  for (const f of frags) f.classList.toggle('yy-ink-lite', words.length > 0);
  inkLayer?.classList.toggle('yy-ink-lite', words.length > 0);
  showWord();
}

function ensureInkLayer(): HTMLElement {
  if (!inkLayer) {
    inkLayer = document.createElement('yy-ink');
    inkLayer.setAttribute('aria-hidden', 'true');
    document.documentElement.appendChild(inkLayer);
  }
  return inkLayer;
}

function fragmentBoxes(el: HTMLElement): { left: number; top: number; right: number; bottom: number; page: number }[] {
  const r = document.createRange();
  r.selectNodeContents(el);
  const lbs = lineBoxes(r);
  if (lbs.length) {
    return lbs.map((b) => ({
      left: b.left,
      top: b.top,
      right: b.right,
      bottom: b.bottom,
      page: pageOfRect({ left: b.left, right: b.right, top: b.top, bottom: b.bottom } as DOMRect),
    }));
  }
  const rs = el.getClientRects();
  const out: { left: number; top: number; right: number; bottom: number; page: number }[] = [];
  for (let k = 0; k < rs.length; k++) {
    if (rs[k].width <= 0 || rs[k].height <= 0) continue;
    out.push({
      left: rs[k].left,
      top: rs[k].top,
      right: rs[k].right,
      bottom: rs[k].bottom,
      page: pageOfRect(rs[k]),
    });
  }
  return out;
}

export function setActive(s: number | null, opts?: ActiveOptions | null): void {
  const o = opts || {};
  if (s == null || !(s >= 0) || !fragmentsOf(s).length) {
    teardown();
    active = null;
    lastWords = null;
    total = 0;
    base = 0;
    postedPage = -1;
    return;
  }
  const e = o.elapsedMs != null && o.elapsedMs >= 0 ? o.elapsedMs : 0;
  const play = o.playing != null ? !!o.playing : true;
  const frags = fragmentsOf(s);
  const dur = o.durationMs != null && o.durationMs > 0
    ? o.durationMs
    : Math.max(1800, frags.reduce((n, f) => n + spokenLength(f), 0) * 120);
  const style = inkStyle();

  if (s === active && dur === total && full === useFull() && style === currentStyle) {
    // Same sentence and style: just seek / pause / resume.
    base = Math.min(dur, e);
    at = now();
    playing = play;
    for (const g of bars) sync(g, base);
    schedule();
    const times = o.words;
    if (times !== undefined && !sameTiming(times, lastWords)) {
      startWords(frags, times);
    } else if (words.length) showWord();
    emit(pageAt(base));
    return;
  }
  if (s !== active) postedPage = -1;
  build(s, dur, e, play, o.words === undefined && s === active ? lastWords : o.words ?? null);
}

function build(s: number, dur: number, e: number, play: boolean, list: number[] | null, announce = true): void {
  teardown();
  const frags = fragmentsOf(s);
  const lens = frags.map(spokenLength);
  const chars = lens.reduce((a, b) => a + b, 0);
  active = s;
  activeEls = frags.slice();
  total = dur;
  base = Math.min(dur, e);
  at = now();
  playing = play;
  full = useFull();
  currentStyle = inkStyle();
  document.documentElement.setAttribute('data-yy-reading', '1');
  for (const el of frags) {
    el.classList.add('yy-ink');
    if (full && currentStyle === 'line') el.classList.add('yy-ink-full');
  }

  let acc = 0;
  const h = inkHeightPx();
  const dx = window.pageXOffset;
  const dy = window.pageYOffset;
  const out = document.createDocumentFragment();
  const useBoxes = currentStyle === 'fill' || currentStyle === 'sweep' || currentStyle === 'focus';

  if (currentStyle === 'text') {
    setReadHighlight(s);
  } else if (currentStyle === 'focus' && document.documentElement.style.getPropertyValue('--yy-read-l').trim()) {
    setReadHighlight(s);
  }

  frags.forEach((el, i) => {
    const share = chars > 0 ? lens[i] / chars : 1 / frags.length;
    const segStart = dur * acc;
    const segDur = Math.max(1, dur * share);
    acc += share;

    if (useBoxes) {
      const boxes = fragmentBoxes(el);
      let sum = 0;
      for (const b of boxes) sum += b.right - b.left;
      let before = 0;
      for (const b of boxes) {
        const w = b.right - b.left;
        const bh = b.bottom - b.top;
        const boxStart = segStart + (sum > 0 ? (segDur * before) / sum : 0);
        const boxDur = Math.max(1, sum > 0 ? (segDur * w) / sum : segDur);
        const last = events[events.length - 1];
        if (!last || last.page !== b.page) events.push({ t: boxStart, page: b.page });
        before += w;

        const padX = 2;
        const padY = 1.5;
        const cssRect = `left:${b.left + dx - padX}px;top:${b.top + dy - padY}px;width:${w + padX * 2}px;height:${bh + padY * 2}px`;
        if (currentStyle === 'fill' || currentStyle === 'focus' || (currentStyle === 'sweep' && full)) {
          const box = document.createElement('i');
          box.className = 'yy-ink-box';
          box.style.cssText = cssRect;
          out.appendChild(box);
        } else if (currentStyle === 'sweep') {
          const baseBox = document.createElement('i');
          baseBox.className = 'yy-ink-base';
          baseBox.style.cssText = cssRect;
          out.appendChild(baseBox);

          const sweepBar = document.createElement('i');
          sweepBar.className = 'yy-ink-bar';
          sweepBar.style.cssText = cssRect;
          out.appendChild(sweepBar);
          bars.push({ el: sweepBar, start: boxStart, dur: boxDur, anim: null });
        }
      }
    } else {
      const rs = el.getClientRects();
      const boxes: { left: number; bottom: number; w: number; page: number }[] = [];
      let sum = 0;
      for (let k = 0; k < rs.length; k++) {
        if (rs[k].width <= 0) continue;
        boxes.push({ left: rs[k].left, bottom: rs[k].bottom, w: rs[k].width, page: pageOfRect(rs[k]) });
        sum += rs[k].width;
      }
      let before = 0;
      for (const b of boxes) {
        const boxStart = segStart + (sum > 0 ? (segDur * before) / sum : 0);
        const boxDur = Math.max(1, sum > 0 ? (segDur * b.w) / sum : segDur);
        const last = events[events.length - 1];
        if (!last || last.page !== b.page) events.push({ t: boxStart, page: b.page });
        before += b.w;
        if (currentStyle === 'line' && !full) {
          const bar = document.createElement('i');
          bar.style.cssText = `left:${b.left + dx}px;top:${b.bottom + dy - h}px;width:${b.w}px;height:${h}px`;
          out.appendChild(bar);
          bars.push({ el: bar, start: boxStart, dur: boxDur, anim: null });
        }
      }
    }
  });

  if (out.childNodes.length) {
    const layer = ensureInkLayer();
    if (currentStyle === 'fill') layer.classList.add('yy-ink-fill');
    else if (currentStyle === 'sweep') layer.classList.add('yy-ink-sweep');
    else if (currentStyle === 'focus') layer.classList.add('yy-ink-focus');
    layer.appendChild(out);
    for (const g of bars) {
      g.anim = g.el.animate([{ transform: 'scaleX(0)' }, { transform: 'scaleX(1)' }], {
        duration: g.dur,
        delay: g.start,
        fill: 'both',
        easing: 'linear',
      });
    }
  }
  for (const g of bars) sync(g, base);
  schedule();
  startWords(frags, list);
  const page = pageAt(base);
  if (announce) emit(page);
  else if (page >= 0) postedPage = page;
}

export function setPlaying(p: boolean): void {
  if (active == null) {
    playing = !!p;
    return;
  }
  if (!!p === playing) return;
  base = elapsed();
  at = now();
  playing = !!p;
  for (const g of bars) sync(g, base);
  schedule();
  if (words.length) showWord();
}

/** Builds the active highlight again on the sentence's new fragments, after the content was rebuilt (气泡). */
export function rebuild(): void {
  if (active != null) build(active, total, elapsed(), playing, lastWords, false);
}

/** After a relayout or a paper/motion/style change: same sentence and timing, new geometry. */
export function refresh(): void {
  if (active != null) build(active, total, elapsed(), playing, lastWords, false);
}

if (reducedMotion && reducedMotion.addEventListener) {
  reducedMotion.addEventListener('change', () => refresh());
}

/** Debug/test view of the ink state. */
export function inkState(): {
  sentence: number | null;
  elapsed: number;
  duration: number;
  playing: boolean;
  full: boolean;
  style: InkStyle;
  events: { t: number; page: number }[];
  pageCount: number;
} {
  return {
    sentence: active,
    elapsed: elapsed(),
    duration: total,
    playing,
    full,
    style: currentStyle,
    events: events.slice(),
    pageCount: state.pageCount,
  };
}
