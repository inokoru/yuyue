// Read-aloud active sentence highlighting (contract §7).
// Every highlight style strictly follows the voice ("读到哪里，高亮就在哪里"):
//   - text  (文字变色, default): spoken characters turn vivid `--yy-read-fg` as the voice reaches them.
//   - fill  (底色高亮):          rounded translucent highlighter wash grows behind spoken words (`scaleX(0 -> 1)`).
//   - sweep (流光扫读):          luminous leading-edge wash sweeps across spoken words (`scaleX(0 -> 1)`).
//   - focus (聚光专注):          gently dims surrounding sentences while focus highlight grows with the voice.
//   - line  (墨线):              2px sweeping underline growing on the compositor (`scaleX(0 -> 1)`).
//
// In every mode (including paginated, scrolled, bubbles, and translation-only), line-box geometry
// predicts when the reading head crosses onto another page so `activePage` stays in lockstep.

import { post } from './bridge';
import { translationBlockOf } from './foreign';
import { fragmentsOf, pageOfRect, state, vertical } from './layout';
import { Highlight as HighlightCtor, lineBoxes, registry, textNodes } from './marks';

type InkStyle = 'text' | 'fill' | 'sweep' | 'focus' | 'line';

interface Bar {
  el: HTMLElement;
  start: number;
  dur: number;
  anim: Animation | null;
}

interface TextRun {
  node: Text;
  start: number;
  end: number;
  units: number[] | null;
}

let active: number | null = null;
let activeEls: HTMLElement[] = [];
let prevInkEls: HTMLElement[] = [];
let prevInkTimer = 0;
let activeBubbles: Element[] = [];
let activeNarrations: Element[] = [];
let activeMediaBlocks: Element[] = [];
let bars: Bar[] = [];
let inkLayer: HTMLElement | null = null;
let total = 0;
let spanScale = 1;
let spanIndex = 0;
let playing = false;
let pending = false;
let full = false;
let currentStyle: InkStyle = 'text';
// The reader's own clock: `base` ms of the sentence had elapsed at performance time `at`.
let base = 0;
let at = 0;
let events: { t: number; page: number }[] = [];
let timers: number[] = [];
let postedPage = -1;

// Progressive spoken-character state for `text` (and custom-colored `focus`).
let readTextRuns: TextRun[] = [];
let readTextTotal = 0;
let readTextShown = -1;
let readTextTimer = 0;
let readTextSegs: { c0: number; c1: number; t0: number; t1: number }[] | null = null;
let readTextSegsWords: number[] | null = null;
let readTextSegsTotal = -1;
let readTextSegsDur = -1;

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

function wantsReadText(style: InkStyle): boolean {
  if (style === 'text') return true;
  if (style === 'focus') {
    return !!document.documentElement.style.getPropertyValue('--yy-read-l').trim();
  }
  return false;
}

function elapsed(): number {
  const e = playing ? base + (now() - at) : base;
  return Math.max(0, Math.min(total, e));
}

function visualTotal(): number {
  return total * spanScale;
}

function visualElapsed(): number {
  return total * spanIndex + elapsed();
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

function buildTextRuns(nodes: Text[]): { runs: TextRun[]; length: number } {
  const runs: TextRun[] = [];
  let length = 0;
  for (const node of nodes) {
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
  return { runs, length };
}

function stopReadText(): void {
  if (readTextTimer) clearTimeout(readTextTimer);
  readTextTimer = 0;
  readTextRuns = [];
  readTextTotal = 0;
  readTextShown = -1;
  readTextSegs = null;
  readTextSegsWords = null;
  readTextSegsTotal = -1;
  readTextSegsDur = -1;
  registry()?.delete('yy-read-text');
}

function getReadTextSegs(n: number, vTotal: number): { c0: number; c1: number; t0: number; t1: number }[] | null {
  if (spanScale !== 1 || !lastWords || lastWords.length < 2) return null;
  if (readTextSegs && readTextSegsWords === lastWords && readTextSegsTotal === n && readTextSegsDur === vTotal) {
    return readTextSegs;
  }
  const segs: { c0: number; c1: number; t0: number; t1: number }[] = [];
  const firstC = Math.max(0, Math.min(n, Math.floor(lastWords[0])));
  const firstT = Math.max(0, lastWords[1]);
  if (firstT > 0 && firstC > 0) {
    segs.push({ c0: 0, c1: firstC, t0: 0, t1: firstT });
  }
  for (let k = 0; k + 1 < lastWords.length; k += 2) {
    const c0 = Math.max(0, Math.min(n, Math.floor(lastWords[k])));
    const c1 = Math.max(c0, Math.min(n, k + 2 < lastWords.length ? Math.floor(lastWords[k + 2]) : n));
    const t0 = Math.max(0, lastWords[k + 1]);
    const t1 = Math.max(t0 + 1, k + 3 < lastWords.length ? lastWords[k + 3] : vTotal);
    segs.push({ c0, c1, t0, t1 });
  }
  readTextSegs = segs;
  readTextSegsWords = lastWords;
  readTextSegsTotal = n;
  readTextSegsDur = vTotal;
  return segs;
}

function computeSpokenChars(ve: number, vTotal: number): { chars: number; nextInMs: number } {
  const n = readTextTotal;
  if (n <= 0) return { chars: 0, nextInMs: -1 };
  if (full || ve >= vTotal) return { chars: n, nextInMs: -1 };
  if (ve <= 0 && !playing) return { chars: 0, nextInMs: -1 };

  const segs = getReadTextSegs(n, vTotal);
  if (segs) {
    for (const seg of segs) {
      if (ve < seg.t0) {
        return { chars: seg.c0, nextInMs: Math.max(24, seg.t0 - ve) };
      }
      if (ve < seg.t1) {
        const spanC = seg.c1 - seg.c0;
        const spanT = Math.max(1, seg.t1 - seg.t0);
        if (spanC <= 0) return { chars: seg.c1, nextInMs: Math.max(24, seg.t1 - ve) };
        const frac = Math.min(1, Math.max(0, (ve - seg.t0) / spanT));
        const local = ve <= seg.t0 ? 1 : Math.min(spanC, Math.max(1, Math.ceil(frac * spanC)));
        const chars = Math.min(n, seg.c0 + local);
        const nextAt = seg.t0 + (local / spanC) * spanT;
        return { chars, nextInMs: chars < n ? Math.max(24, nextAt - ve) : -1 };
      }
    }
    return { chars: n, nextInMs: -1 };
  }

  const dur = Math.max(1, vTotal);
  const frac = Math.min(1, Math.max(0, ve / dur));
  const chars = ve <= 0 ? 1 : Math.min(n, Math.max(1, Math.ceil(frac * n)));
  const nextAt = (chars / n) * dur;
  return { chars, nextInMs: chars < n ? Math.max(24, nextAt - ve) : -1 };
}

function showReadText(): void {
  if (readTextTimer) {
    clearTimeout(readTextTimer);
    readTextTimer = 0;
  }
  const reg = registry();
  if (!reg || !HighlightCtor || !wantsReadText(currentStyle)) return;
  const { chars, nextInMs } = computeSpokenChars(visualElapsed(), visualTotal());
  if (chars !== readTextShown) {
    readTextShown = chars;
    const ranges: Range[] = [];
    if (chars > 0) {
      for (const run of readTextRuns) {
        if (run.start >= chars) break;
        const localEnd = Math.min(run.end - run.start, chars - run.start);
        if (localEnd <= 0) continue;
        const uEnd = run.units ? run.units[localEnd] : localEnd;
        if (uEnd <= 0) continue;
        const r = document.createRange();
        r.setStart(run.node, 0);
        r.setEnd(run.node, uEnd);
        ranges.push(r);
      }
    }
    const hl = (ranges.length ? new HighlightCtor(...ranges) : new HighlightCtor()) as unknown as { priority?: number };
    try {
      hl.priority = 50;
    } catch {
      // Ignore on engines without writable priority.
    }
    reg.set('yy-read-text', hl);
  }
  if (playing && !full && nextInMs >= 0) {
    readTextTimer = window.setTimeout(showReadText, nextInMs);
  }
}

function startReadText(nodes: Text[]): void {
  stopReadText();
  if (!wantsReadText(currentStyle)) return;
  if (!HighlightCtor || !registry()) return;
  const built = buildTextRuns(nodes);
  readTextRuns = built.runs;
  readTextTotal = built.length;
  showReadText();
}

function clearPrevInk(): void {
  if (prevInkTimer) {
    clearTimeout(prevInkTimer);
    prevInkTimer = 0;
  }
  for (const el of prevInkEls) el.classList.remove('yy-ink-prev');
  prevInkEls = [];
}

function teardown(keepReading = false): void {
  clearTimers();
  stopWords();
  stopReadText();
  clearPrevInk();
  if (!keepReading) document.documentElement.removeAttribute('data-yy-reading');
  for (const b of bars) if (b.anim) b.anim.cancel();
  bars = [];
  if (inkLayer) {
    inkLayer.textContent = '';
    inkLayer.classList.remove('yy-ink-lite', 'yy-ink-fill', 'yy-ink-sweep', 'yy-ink-focus');
  }
  const keepFocusFade = keepReading && !useFull() && inkStyle() === 'focus';
  for (const el of activeEls) {
    el.classList.remove('yy-ink', 'yy-ink-full', 'yy-ink-pending', 'yy-ink-lite', 'yy-tr-ink');
    if (keepFocusFade) {
      el.classList.add('yy-ink-prev');
      prevInkEls.push(el);
    }
  }
  if (prevInkEls.length) {
    prevInkTimer = window.setTimeout(clearPrevInk, 220);
  }
  activeEls = [];
  for (const bq of activeBubbles) bq.classList.remove('yy-bq-active');
  activeBubbles = [];
  for (const bn of activeNarrations) bn.classList.remove('yy-bn-active');
  activeNarrations = [];
  for (const mb of activeMediaBlocks) mb.classList.remove('yy-media-active-block');
  activeMediaBlocks = [];
  events = [];
  pending = false;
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
  const nodes: Text[] = [];
  for (const frag of frags) {
    const walker = document.createTreeWalker(frag, NodeFilter.SHOW_TEXT);
    for (let t = walker.nextNode(); t; t = walker.nextNode()) nodes.push(t as Text);
  }
  const { runs, length } = buildTextRuns(nodes);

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
  readTextSegs = null;
  if (!full && list && list.length >= 4) words = timedWords(frags, list);
  for (const f of frags) f.classList.toggle('yy-ink-lite', words.length > 0);
  inkLayer?.classList.toggle('yy-ink-lite', words.length > 0);
  if (words.length) showWord();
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
    spanScale = 1;
    spanIndex = 0;
    base = 0;
    postedPage = -1;
    return;
  }
  const e = o.elapsedMs != null && o.elapsedMs >= 0 ? o.elapsedMs : 0;
  const play = o.playing != null ? !!o.playing : true;
  const pend = o.durationMs != null && o.durationMs === 0 && !play && e === 0;
  const frags = fragmentsOf(s);
  const dur = o.durationMs != null && o.durationMs > 0
    ? o.durationMs
    : Math.max(1800, frags.reduce((n, f) => n + spokenLength(f), 0) * 120);
  const style = inkStyle();

  if (s === active && dur === total && pend === pending && full === useFull() && style === currentStyle) {
    // Same sentence and style: just seek / pause / resume.
    const wasPlaying = playing;
    base = Math.min(dur, e);
    at = now();
    playing = play;
    const ve = visualElapsed();
    for (const g of bars) sync(g, ve);
    schedule();
    const times = o.words;
    if (times !== undefined && !sameTiming(times, lastWords)) {
      startWords(spanScale === 1 ? frags : [], times);
    } else if (words.length) {
      showWord();
    }
    if (wantsReadText(currentStyle)) showReadText();
    if (play && !wasPlaying) postedPage = -1;
    emit(pageAt(base));
    return;
  }
  if (s !== active) postedPage = -1;
  build(s, dur, e, play, o.words === undefined && s === active ? lastWords : o.words ?? null, true, pend);
}

function textNodesIn(el: Element): Text[] {
  const out: Text[] = [];
  const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, null);
  for (let t = w.nextNode(); t; t = w.nextNode()) out.push(t as Text);
  return out;
}

function build(s: number, dur: number, e: number, play: boolean, list: number[] | null, announce = true, pend = false): void {
  // Read geometry before DOM class mutations so transitioning between sentences avoids a forced layout.
  const rawFrags = fragmentsOf(s);
  const nextStyle = inkStyle();
  const tr = rawFrags.every((f) => f.getClientRects().length === 0) ? translationBlockOf(s) : null;
  const frags = tr ? [tr.el] : rawFrags;
  const useBoxes = nextStyle === 'fill' || nextStyle === 'sweep' || nextStyle === 'focus';
  const h = inkHeightPx();
  const dx = window.pageXOffset;
  const dy = window.pageYOffset;
  const measuredBoxes = frags.map((el) => {
    if (useBoxes) return fragmentBoxes(el);
    const rs = el.getClientRects();
    const out: { left: number; top: number; right: number; bottom: number; page: number }[] = [];
    for (let k = 0; k < rs.length; k++) {
      if (rs[k].width <= 0) continue;
      out.push({ left: rs[k].left, top: rs[k].top, right: rs[k].right, bottom: rs[k].bottom, page: pageOfRect(rs[k]) });
    }
    return out;
  });

  teardown(true);
  spanScale = tr ? Math.max(1, tr.last - tr.first + 1) : 1;
  spanIndex = tr ? Math.max(0, Math.min(spanScale - 1, s - tr.first)) : 0;

  const lens = frags.map(spokenLength);
  const chars = lens.reduce((a, b) => a + b, 0);
  active = s;
  activeEls = tr ? [...rawFrags, tr.el] : frags.slice();
  total = dur;
  base = Math.min(dur, e);
  at = now();
  playing = play;
  pending = pend;
  full = useFull();
  currentStyle = nextStyle;
  const hasHighlightApi = !!(HighlightCtor && registry());
  if (document.documentElement.getAttribute('data-yy-reading') !== '1') {
    document.documentElement.setAttribute('data-yy-reading', '1');
  }
  if (tr) {
    tr.el.classList.add('yy-tr-ink');
    if (pend && !full) tr.el.classList.add('yy-ink-pending');
  }
  for (const el of rawFrags) {
    el.classList.add('yy-ink');
    const bq = el.closest('.yy-bq');
    if (bq && activeBubbles.indexOf(bq) < 0) {
      bq.classList.add('yy-bq-active');
      activeBubbles.push(bq);
    }
    const bn = el.closest('.yy-bn');
    if (bn && activeNarrations.indexOf(bn) < 0) {
      bn.classList.add('yy-bn-active');
      activeNarrations.push(bn);
    }
    const mb = el.closest('.yy-media-block');
    if (mb && activeMediaBlocks.indexOf(mb) < 0) {
      mb.classList.add('yy-media-active-block');
      activeMediaBlocks.push(mb);
    }
    if (pend && !full) el.classList.add('yy-ink-pending');
    if ((full || !hasHighlightApi) && (currentStyle === 'line' || currentStyle === 'text')) {
      el.classList.add('yy-ink-full');
    }
  }
  if (tr && (full || !hasHighlightApi) && (currentStyle === 'line' || currentStyle === 'text')) {
    tr.el.classList.add('yy-ink', 'yy-ink-full');
  }

  let acc = 0;
  const vDur = visualTotal();
  const sentenceOffsetMs = dur * spanIndex;
  const out = document.createDocumentFragment();

  const vert = vertical();
  frags.forEach((_el, i) => {
    const share = chars > 0 ? lens[i] / chars : 1 / frags.length;
    const segStart = vDur * acc;
    const segDur = Math.max(1, vDur * share);
    acc += share;
    const boxes = measuredBoxes[i];

    if (useBoxes) {
      let sum = 0;
      for (const b of boxes) sum += vert ? b.bottom - b.top : b.right - b.left;
      let before = 0;
      for (const b of boxes) {
        const w = b.right - b.left;
        const bh = b.bottom - b.top;
        const span = vert ? bh : w;
        const boxStart = segStart + (sum > 0 ? (segDur * before) / sum : 0);
        const boxDur = Math.max(1, sum > 0 ? (segDur * span) / sum : segDur);
        if (boxStart + boxDur >= sentenceOffsetMs && boxStart <= sentenceOffsetMs + dur) {
          const localStart = Math.max(0, boxStart - sentenceOffsetMs);
          const last = events[events.length - 1];
          if (!last || last.page !== b.page) events.push({ t: localStart, page: b.page });
        }
        before += span;

        const padX = vert ? 1 : 3;
        const padY = vert ? 3 : 1;
        const cssRect = `left:${b.left + dx - padX}px;top:${b.top + dy - padY}px;width:${w + padX * 2}px;height:${bh + padY * 2}px`;
        if (full) {
          const box = document.createElement('i');
          box.className = 'yy-ink-box';
          box.style.cssText = cssRect;
          out.appendChild(box);
        } else {
          const clip = document.createElement('u');
          clip.className = 'yy-ink-clip';
          clip.style.cssText = cssRect;
          const bar = document.createElement('i');
          bar.className = 'yy-ink-bar';
          clip.appendChild(bar);
          out.appendChild(clip);
          bars.push({ el: bar, start: boxStart, dur: boxDur, anim: null });
        }
      }
    } else {
      let sum = 0;
      for (const b of boxes) sum += vert ? b.bottom - b.top : b.right - b.left;
      let before = 0;
      for (const b of boxes) {
        const w = b.right - b.left;
        const bh = b.bottom - b.top;
        const span = vert ? bh : w;
        const boxStart = segStart + (sum > 0 ? (segDur * before) / sum : 0);
        const boxDur = Math.max(1, sum > 0 ? (segDur * span) / sum : segDur);
        if (boxStart + boxDur >= sentenceOffsetMs && boxStart <= sentenceOffsetMs + dur) {
          const localStart = Math.max(0, boxStart - sentenceOffsetMs);
          const last = events[events.length - 1];
          if (!last || last.page !== b.page) events.push({ t: localStart, page: b.page });
        }
        before += span;
        if (currentStyle === 'line' && !full) {
          const bar = document.createElement('i');
          bar.style.cssText = vert
            ? `left:${b.left + dx - h - 1}px;top:${b.top + dy}px;width:${h}px;height:${bh}px`
            : `left:${b.left + dx}px;top:${b.bottom + dy - h}px;width:${w}px;height:${h}px`;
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
    const frames = vert
      ? [{ transform: 'scaleY(0)' }, { transform: 'scaleY(1)' }]
      : [{ transform: 'scaleX(0)' }, { transform: 'scaleX(1)' }];
    for (const g of bars) {
      g.anim = g.el.animate(frames, {
        duration: g.dur,
        delay: g.start,
        fill: 'both',
        easing: 'linear',
      });
    }
  }
  const ve = visualElapsed();
  for (const g of bars) sync(g, ve);
  schedule();
  startWords(tr ? [] : rawFrags, list);
  startReadText(tr ? textNodesIn(tr.el) : textNodes(s));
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
  const ve = visualElapsed();
  for (const g of bars) sync(g, ve);
  schedule();
  if (words.length) showWord();
  if (wantsReadText(currentStyle)) showReadText();
  if (playing) {
    postedPage = -1;
    emit(pageAt(base));
  }
}

/** After a relayout or a paper/motion/style change: same sentence and timing, new geometry. */
export function refresh(): void {
  if (active != null) build(active, total, elapsed(), playing, lastWords, false, pending);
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
