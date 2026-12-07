// Conservative visible text range computation for Book Companion read-coverage tracking.
//
// Invariants:
// - Never reports from continuous preview iframes (`?yy-preview=1`).
// - Excludes hidden text (`display:none`, `visibility:hidden`, `opacity<=0.05`), ruby readings
//   (`rt`/`rp`), footnote markers (`.yy-noteref`), translation overlays (`.yy-tr`), and
//   translation-only mode (`data-yy-tr-only="1"`).
// - Calibrates partially visible text nodes (e.g. long sentences crossing pages in 1-col or
//   2-col paginated mode, or clipped lines in scrolled mode) down to UTF-16 code-unit offsets
//   using DOM Range, never splitting UTF-16 surrogate pairs and shrinking uncertain edges inward.
// - Merges adjacent ranges ONLY when zero characters separate them.

import type { VisibleSpan } from './bridge';
import * as L from './layout';
import * as marks from './marks';
import * as continuous from './continuous';

interface ViewportBox {
  left: number;
  right: number;
  top: number;
  bottom: number;
}

function isHiddenElement(el: Element | null, content: HTMLElement, cache: Map<Element, boolean>): boolean {
  if (!el || el === content.parentElement) return false;
  const cached = cache.get(el);
  if (cached !== undefined) return cached;

  const chain: Element[] = [];
  let cur: Element | null = el;
  let hidden = false;
  while (cur && cur !== content.parentElement) {
    const hit = cache.get(cur);
    if (hit !== undefined) {
      hidden = hit;
      break;
    }
    chain.push(cur);
    if (
      cur.nodeName === 'RT' ||
      cur.nodeName === 'RP' ||
      cur.nodeName === 'YY-TR' ||
      (cur.classList &&
        (cur.classList.contains('yy-noteref') ||
          cur.classList.contains('yy-tr') ||
          cur.classList.contains('yy-meta') ||
          cur.classList.contains('yy-ch-summary') ||
          cur.classList.contains('yy-footnote') ||
          cur.classList.contains('yy-md-task') ||
          cur.classList.contains('yy-md-img-fallback') ||
          cur.classList.contains('yy-md-net-img') ||
          cur.classList.contains('yy-continuous-preview')))
    ) {
      hidden = true;
      break;
    }
    const cs = getComputedStyle(cur);
    if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity || '1') <= 0.05) {
      hidden = true;
      break;
    }
    if (cur === content) break;
    cur = cur.parentElement;
  }
  for (let i = 0; i < chain.length; i++) cache.set(chain[i], hidden);
  return hidden;
}

function activeViewport(content: HTMLElement): ViewportBox | null {
  if (continuous.isPreview) return null;
  if (document.visibilityState === 'hidden') return null;
  if (document.documentElement.getAttribute('data-yy-tr-mode') === 'only') return null;

  const vw = window.innerWidth;
  const vh = window.innerHeight;
  if (vw <= 2 || vh <= 2) return null;

  if (L.mode() === 'scrolled') {
    const b = L.band();
    const contentRect = content.getBoundingClientRect();
    const top = Math.max(b.top, contentRect.top);
    const bottom = Math.min(b.bottom, contentRect.bottom);
    if (bottom - top <= 1) return null;
    return { left: 1, right: vw - 1, top, bottom };
  }

  // Paginated mode (1-col or 2-col): keep 1px horizontal inset so adjacent pages' edge pixels
  // are never counted as visible on the active page.
  return { left: 1, right: vw - 1, top: 0, bottom: vh };
}

function rectIntersects(r: DOMRect, vp: ViewportBox): boolean {
  return r.width > 0.5 && r.height > 0.5 && r.right > vp.left && r.left < vp.right && r.bottom > vp.top && r.top < vp.bottom;
}

function getOccludedRects(): DOMRect[] {
  const els = document.querySelectorAll('[data-yy-occluded="1"]');
  const rects: DOMRect[] = [];
  for (let i = 0; i < els.length; i++) {
    const r = els[i].getBoundingClientRect();
    if (r.width > 1 && r.height > 1) rects.push(r);
  }
  return rects;
}

/** Conservative check: a character/box is counted as visible only when its center lies inside
 *  the active viewport, at least half of its width/height overlaps the viewport, AND its center
 *  is not obscured by an active occluded overlay (`[data-yy-occluded="1"]`). */
function rectConservativelyInside(r: DOMRect, vp: ViewportBox, occluded: DOMRect[]): boolean {
  if (r.width <= 0.25 || r.height <= 0.25) return false;
  const cx = (r.left + r.right) * 0.5;
  const cy = (r.top + r.bottom) * 0.5;
  if (cx < vp.left || cx > vp.right || cy < vp.top || cy > vp.bottom) return false;
  for (let i = 0; i < occluded.length; i++) {
    const o = occluded[i];
    if (cx >= o.left && cx <= o.right && cy >= o.top && cy <= o.bottom) return false;
  }
  const ow = Math.min(r.right, vp.right) - Math.max(r.left, vp.left);
  const oh = Math.min(r.bottom, vp.bottom) - Math.max(r.top, vp.top);
  return ow >= r.width * 0.5 && oh >= r.height * 0.5;
}

/** UTF-16 step length for code unit at `idx` (2 for a valid surrogate pair, else 1). */
function utf16Step(data: string, idx: number): number {
  const c = data.charCodeAt(idx);
  if (c >= 0xd800 && c <= 0xdbff && idx + 1 < data.length) {
    const next = data.charCodeAt(idx + 1);
    if (next >= 0xdc00 && next <= 0xdfff) return 2;
  }
  return 1;
}

/** Calibrates visible UTF-16 sub-ranges `[lo, hi)` within a single Text node `t`. */
function visibleRunsInTextNode(t: Text, vp: ViewportBox, occluded: DOMRect[], probe: Range): [number, number][] {
  const data = t.data;
  const len = data.length;
  if (len === 0) return [];

  probe.setStart(t, 0);
  probe.setEnd(t, len);
  const bbox = probe.getBoundingClientRect();
  if (!rectIntersects(bbox, vp)) return [];

  // Fast path: if every line box of the text node is conservatively inside the viewport,
  // accept the whole text node in O(1).
  const rects = probe.getClientRects();
  if (rects.length > 0) {
    let allIn = true;
    let anyIn = false;
    for (let k = 0; k < rects.length; k++) {
      const r = rects[k];
      if (r.width <= 0.25 || r.height <= 0.25) continue;
      if (rectConservativelyInside(r, vp, occluded)) anyIn = true;
      else allIn = false;
    }
    if (anyIn && allIn) return [[0, len]];
    if (!anyIn) {
      // Double check if any single box even intersects before doing character probing.
      let anyHit = false;
      for (let k = 0; k < rects.length; k++) {
        if (rectIntersects(rects[k], vp)) {
          anyHit = true;
          break;
        }
      }
      if (!anyHit) return [];
    }
  }

  // Character-level calibration for partially visible text nodes (cross-page long sentences,
  // scrolled top/bottom clipped lines, 2-column breaks). Never splits surrogate pairs.
  const runs: [number, number][] = [];
  let runStart = -1;
  let runEnd = 0;
  function finishRun(): void {
    if (runStart >= 0) runs.push([runStart, runEnd]);
    runStart = -1;
  }

  function scan(lo: number, hi: number): void {
    // A single text node can span dozens of pages. Discard offscreen halves and accept fully
    // onscreen halves with one range read each (avoids O(N_chars) Range.getClientRects probing).
    if (hi - lo > 32) {
      probe.setStart(t, lo);
      probe.setEnd(t, hi);
      const box = probe.getBoundingClientRect();
      if (box.right < vp.left || box.left > vp.right || box.bottom < vp.top || box.top > vp.bottom) {
        if (runStart >= 0 && /\S/.test(data.slice(lo, hi))) finishRun();
        return;
      }
      if (
        box.width > 0.25 &&
        box.height > 0.25 &&
        box.left >= vp.left &&
        box.right <= vp.right &&
        box.top >= vp.top &&
        box.bottom <= vp.bottom &&
        (occluded.length === 0 || !occluded.some((o) => rectIntersects(box, o)))
      ) {
        let s = lo;
        while (s < hi && /\s/.test(data[s])) s++;
        if (s < hi) {
          let e = hi;
          while (e > s && /\s/.test(data[e - 1])) e--;
          if (runStart < 0) runStart = s;
          runEnd = e;
        }
        return;
      }
      let mid = lo + Math.floor((hi - lo) / 2);
      if (utf16Step(data, mid - 1) === 2) mid++;
      scan(lo, mid);
      scan(mid, hi);
      return;
    }

    for (let i = lo; i < hi;) {
      const next = i + utf16Step(data, i);
      if (data.slice(i, next).trim()) {
        probe.setStart(t, i);
        probe.setEnd(t, next);
        const rs = probe.getClientRects();
        let visible = false;
        for (let k = 0; k < rs.length; k++) {
          if (rectConservativelyInside(rs[k], vp, occluded)) {
            visible = true;
            break;
          }
        }
        if (visible) {
          if (runStart < 0) runStart = i;
          runEnd = next;
        } else {
          finishRun();
        }
      }
      i = next;
    }
  }
  scan(0, len);
  finishRun();
  return runs;
}

/** Computes canonical, conservative visible `TextSpan`s (without section number) for `content`. */
export function computeVisibleSpans(content: HTMLElement): VisibleSpan[] {
  const vp = activeViewport(content);
  if (!vp) return [];

  const { first, last } = L.viewportSentences();
  if (last < first) return [];

  const occluded = getOccludedRects();
  const hiddenCache = new Map<Element, boolean>();
  const probe = document.createRange();
  const raw: VisibleSpan[] = [];
  const sentenceLengths: number[] = [];

  for (let s = first; s <= last; s++) {
    const frags = L.fragmentsOf(s);
    if (!frags.length) {
      sentenceLengths[s] = 0;
      continue;
    }
    // Quick rejection across this sentence's fragments.
    let maybeVisible = false;
    for (const f of frags) {
      if (!content.contains(f)) continue;
      const r = f.getBoundingClientRect();
      if (rectIntersects(r, vp)) {
        maybeVisible = true;
        break;
      }
    }
    if (!maybeVisible) continue;

    let baseOff = 0;
    for (const t of marks.textNodes(s)) {
      const nodeLen = t.data.length;
      if (nodeLen > 0 && content.contains(t) && !isHiddenElement(t.parentElement, content, hiddenCache)) {
        const runs = visibleRunsInTextNode(t, vp, occluded, probe);
        for (const [lo, hi] of runs) {
          if (hi > lo) {
            raw.push({
              start: { s, o: baseOff + lo },
              end: { s, o: baseOff + hi },
            });
          }
        }
      }
      baseOff += nodeLen;
    }
    sentenceLengths[s] = baseOff;
  }

  if (!raw.length) return [];

  // Merge strictly adjacent or overlapping ranges (preserving every single-character hole!).
  const merged: VisibleSpan[] = [raw[0]];
  for (let k = 1; k < raw.length; k++) {
    const cur = raw[k];
    const prev = merged[merged.length - 1];
    let touching = false;
    if (cur.start.s < prev.end.s || (cur.start.s === prev.end.s && cur.start.o <= prev.end.o)) {
      touching = true;
    } else if (cur.start.s > prev.end.s && cur.start.o === 0) {
      // Touching across sentence boundary only if prev.end reached the exact end of its sentence
      // and all intermediate sentences have length 0.
      const prevLen = sentenceLengths[prev.end.s] || 0;
      if (prev.end.o >= prevLen) {
        touching = true;
        for (let mid = prev.end.s + 1; mid < cur.start.s; mid++) {
          const length = sentenceLengths[mid];
          const hasText = length === undefined ? marks.textNodes(mid).some(t => t.length > 0) : length > 0;
          if (hasText) {
            touching = false;
            break;
          }
        }
      }
    }
    if (touching) {
      if (cur.end.s > prev.end.s || (cur.end.s === prev.end.s && cur.end.o > prev.end.o)) {
        prev.end = cur.end;
      }
    } else {
      merged.push(cur);
    }
  }
  return merged;
}
