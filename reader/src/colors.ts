// Coloring rules (着色规则): applies core-computed section color layers without mutating book DOM.
//
// Text colors & underlines use the CSS Custom Highlight API (`::highlight(yy-cr-N)`) with
// descending priority below read-aloud (`yy-read-text` = 50) and search hits (`yy-hit-now` = 80),
// so sentence offsets, selection, marks, pagination and dialogue bubbles stay completely intact.
// Soft background tints (`style: 'tint'`) are placed as letter-hugging rounded boxes behind text
// in `<yy-cr-fills>` (z-index: -2, behind user mark fills at -1).
// Fine wavy underlines (`style: 'wave'`) share the clean breathable underline track in
// `<yy-cr-lines>` (z-index: 0). Where a color-rule wave overlaps a user line mark, the user mark
// stays 100% continuous at full width while coincident start/end edges protrude outward in the
// rule color with zero gap (phase-locked on the same wave element when the user mark is a wave).

import { vertical } from './layout';
import { Highlight, lineBoxesForPoints, lineMarkSpans, Point, rangeOf, registry, setWaveEndExtensions, WaveEndExtension } from './marks';

interface ColorSpanSpec {
  start: Point;
  end: Point;
}

export interface ColorLayerSpec {
  id: string;
  lightColor: string;
  darkColor: string;
  lightBg: string;
  darkBg: string;
  style: 'text' | 'tint' | 'underline' | 'wave';
  priority: number;
  spans: ColorSpanSpec[];
}

let layers: ColorLayerSpec[] = [];
let activeNames: string[] = [];
let styleEl: HTMLStyleElement | null = null;
let fillsEl: HTMLElement | null = null;
let linesEl: HTMLElement | null = null;

const SAFE_COLOR = /^(?:#[0-9a-fA-F]{6}|rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}(?:\s*,\s*(?:0|1|0?\.\d+))?\s*\))$/;

function safeColor(v: string, fallback: string): string {
  const s = String(v || '').trim();
  return SAFE_COLOR.test(s) ? s : fallback;
}

function withAlpha(color: string, alpha: number): string {
  if (color.startsWith('#') && color.length === 7) {
    const n = parseInt(color.slice(1), 16);
    return `rgba(${(n >> 16) & 255},${(n >> 8) & 255},${n & 255},${alpha})`;
  }
  const m = color.match(/rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})/);
  if (m) return `rgba(${m[1]},${m[2]},${m[3]},${alpha})`;
  return color;
}

function clearHighlights(): void {
  const reg = registry();
  if (reg) {
    for (const name of activeNames) reg.delete(name);
  }
  activeNames = [];
}

function updateStyleSheet(): void {
  if (!layers.length) {
    if (styleEl) styleEl.textContent = '';
    return;
  }
  if (!styleEl) {
    styleEl = document.createElement('style');
    styleEl.id = 'yy-color-rules';
    (document.head || document.documentElement).appendChild(styleEl);
  }
  const rules: string[] = [];
  const rootLightVars: string[] = [];
  const rootDarkVars: string[] = [];
  const rootEinkVars: string[] = [];
  layers.forEach((layer, idx) => {
    const name = `yy-cr-${idx}`;
    const lc = safeColor(layer.lightColor, '#255899');
    const dc = safeColor(layer.darkColor, '#7BAEE8');
    const lb = safeColor(layer.lightBg, 'rgba(37,88,153,0.14)');
    const db = safeColor(layer.darkBg, 'rgba(123,174,232,0.22)');
    const extra =
      layer.style === 'underline'
        ? ';text-decoration:underline solid currentColor;text-decoration-thickness:1px;text-underline-offset:.22em'
        : '';
    rules.push(`::highlight(${name}){color:${lc}${extra}}`);
    rules.push(
      `html[data-yy-paper="dark"] ::highlight(${name}),html[data-yy-paper="kaminight"] ::highlight(${name}){color:${dc}${extra}}`,
    );
    rules.push(`html[data-yy-eink="1"] ::highlight(${name}){color:#000000${extra}}`);
    if (layer.style === 'tint') {
      rootLightVars.push(`--yy-cr-bg-${idx}:${lb}`);
      rootDarkVars.push(`--yy-cr-bg-${idx}:${db}`);
    } else if (layer.style === 'wave') {
      rootLightVars.push(`--yy-cr-fg-${idx}:${lc}`, `--yy-cr-tip-${idx}:${withAlpha(lc, 0.78)}`);
      rootDarkVars.push(`--yy-cr-fg-${idx}:${dc}`, `--yy-cr-tip-${idx}:${withAlpha(dc, 0.78)}`);
      rootEinkVars.push(`--yy-cr-fg-${idx}:#000000`, `--yy-cr-tip-${idx}:rgba(0,0,0,0.72)`);
    }
  });
  if (rootLightVars.length) {
    rules.push(`html{${rootLightVars.join(';')}}`);
    rules.push(`html[data-yy-paper="dark"],html[data-yy-paper="kaminight"]{${rootDarkVars.join(';')}}`);
  }
  if (rootEinkVars.length) {
    rules.push(`html[data-yy-eink="1"]{${rootEinkVars.join(';')}}`);
  }
  styleEl.textContent = rules.join('\n');
}

function draw(place = true): void {
  clearHighlights();
  updateStyleSheet();
  if (place) placeFills();
  const reg = registry();
  const H = Highlight;
  if (!reg || !H || !layers.length) return;
  layers.forEach((layer, idx) => {
    const ranges: Range[] = [];
    for (const sp of layer.spans) {
      const r = rangeOf(sp.start, sp.end);
      if (r) ranges.push(r);
    }
    if (!ranges.length) return;
    const name = `yy-cr-${idx}`;
    const hl = new H(...ranges) as unknown as { priority?: number };
    if (typeof layer.priority === 'number' && isFinite(layer.priority)) {
      try {
        hl.priority = layer.priority;
      } catch {
        // Ignore on engines without writable priority.
      }
    }
    reg.set(name, hl);
    activeNames.push(name);
  });
}

const WAVE_PROTRUDE = 5.5;

const cmpPt = (a: Point, b: Point): number => (a.s !== b.s ? a.s - b.s : a.o - b.o);
const minPt = (a: Point, b: Point): Point => (cmpPt(a, b) <= 0 ? a : b);

function mergeSpans(raw: ColorSpanSpec[]): ColorSpanSpec[] {
  const valid = raw.filter((s) => cmpPt(s.start, s.end) < 0);
  if (valid.length <= 1) return valid;
  valid.sort((a, b) => cmpPt(a.start, b.start));
  const out: ColorSpanSpec[] = [{ start: valid[0].start, end: valid[0].end }];
  for (let i = 1; i < valid.length; i++) {
    const prev = out[out.length - 1];
    const cur = valid[i];
    if (cmpPt(cur.start, prev.end) <= 0) {
      if (cmpPt(cur.end, prev.end) > 0) prev.end = cur.end;
    } else {
      out.push({ start: cur.start, end: cur.end });
    }
  }
  return out;
}

function emitWaveStrip(
  out: DocumentFragment,
  vert: boolean,
  crossPos: number,
  start: number,
  len: number,
  colorIdx: number,
  endAligned = false,
): void {
  if (len < 2) return;
  const i = document.createElement('i');
  i.className = endAligned ? 'yy-cr-wave yy-cr-wave-end' : 'yy-cr-wave';
  i.style.cssText = vert
    ? `left:${crossPos}px;top:${start}px;height:${len}px;background-color:var(--yy-cr-fg-${colorIdx})`
    : `left:${start}px;top:${crossPos}px;width:${len}px;background-color:var(--yy-cr-fg-${colorIdx})`;
  out.appendChild(i);
}

/** True when any active color rule uses the `wave` style. */
export function hasWaveLayers(): boolean {
  return layers.some((l) => l.style === 'wave' && l.spans.length > 0);
}

/** Places letter-hugging rounded boxes (`style === 'tint'`) and single-track fine sine waves (`style === 'wave'`).
 *  Overlapping user line marks keep full unbroken width; coincident start/end edges protrude outward
 *  in the rule color with zero gap (phase-locked on the same wave element for user wave marks). */
export function placeFills(): void {
  const fillsOut = document.createDocumentFragment();
  const linesOut = document.createDocumentFragment();
  const extensions = new Map<string, WaveEndExtension>();
  const dx = window.pageXOffset;
  const dy = window.pageYOffset;
  const vert = vertical();
  const rawUserLines = lineMarkSpans();
  const mergedUserLines = mergeSpans(rawUserLines);

  layers.forEach((layer, idx) => {
    if (layer.style === 'tint') {
      for (const sp of layer.spans) {
        for (const b of lineBoxesForPoints(sp.start, sp.end)) {
          const i = document.createElement('i');
          i.style.cssText = `left:${b.left + dx - 1.5}px;top:${b.top + dy - 1}px;width:${b.right - b.left + 3}px;height:${b.bottom - b.top + 2}px;background-color:var(--yy-cr-bg-${idx})`;
          fillsOut.appendChild(i);
        }
      }
    } else if (layer.style === 'wave') {
      const tipVar = `var(--yy-cr-tip-${idx})`;
      for (const sp of layer.spans) {
        if (cmpPt(sp.start, sp.end) >= 0) continue;
        const overlapping = mergedUserLines.filter((u) => cmpPt(u.end, sp.start) > 0 && cmpPt(u.start, sp.end) < 0);
        if (!overlapping.length) {
          for (const b of lineBoxesForPoints(sp.start, sp.end)) {
            const start = vert ? b.top + dy : b.left + dx;
            const end = vert ? b.bottom + dy : b.right + dx;
            const crossPos = vert ? b.left + dx - 5.2 : b.bottom + dy + 0.8;
            emitWaveStrip(linesOut, vert, crossPos, start, end - start, idx);
          }
          continue;
        }

        // 1. Emit uncovered (free) color-rule wave segments around overlapping user line marks with zero gap.
        let cursor = sp.start;
        for (const u of overlapping) {
          if (cmpPt(cursor, u.start) < 0) {
            for (const b of lineBoxesForPoints(cursor, u.start)) {
              const start = vert ? b.top + dy : b.left + dx;
              const end = vert ? b.bottom + dy : b.right + dx;
              const crossPos = vert ? b.left + dx - 5.2 : b.bottom + dy + 0.8;
              emitWaveStrip(linesOut, vert, crossPos, start, end - start, idx);
            }
          }
          cursor = minPt(sp.end, u.end);
        }
        if (cmpPt(cursor, sp.end) < 0) {
          for (const b of lineBoxesForPoints(cursor, sp.end)) {
            const start = vert ? b.top + dy : b.left + dx;
            const end = vert ? b.bottom + dy : b.right + dx;
            const crossPos = vert ? b.left + dx - 5.2 : b.bottom + dy + 0.8;
            emitWaveStrip(linesOut, vert, crossPos, start, end - start, idx);
          }
        }

        // 2. For any user line mark whose start/end coincides with `sp`, extend outward in the rule color.
        for (const m of rawUserLines) {
          if (cmpPt(m.end, sp.start) <= 0 || cmpPt(m.start, sp.end) >= 0) continue;
          const sameStart = cmpPt(m.start, sp.start) === 0;
          const sameEnd = cmpPt(m.end, sp.end) === 0;
          if (!sameStart && !sameEnd) continue;

          const existing = extensions.get(m.id) || {};
          const setStart = sameStart && !existing.startColorVar;
          const setEnd = sameEnd && !existing.endColorVar;
          if (!setStart && !setEnd) continue;

          if (setStart) existing.startColorVar = tipVar;
          if (setEnd) existing.endColorVar = tipVar;
          extensions.set(m.id, existing);

          // User wave marks draw their own phase-locked continuous protruding ends;
          // non-wave line marks (underline / dotted) get zero-gap protruding color-rule wave tips.
          if (m.style !== 'wave') {
            const mBoxes = lineBoxesForPoints(m.start, m.end);
            if (mBoxes.length) {
              if (setStart) {
                const b = mBoxes[0];
                const bStart = vert ? b.top + dy : b.left + dx;
                const crossPos = vert ? b.left + dx - 5.2 : b.bottom + dy + 0.8;
                emitWaveStrip(linesOut, vert, crossPos, bStart - WAVE_PROTRUDE, WAVE_PROTRUDE + 1, idx, true);
              }
              if (setEnd) {
                const b = mBoxes[mBoxes.length - 1];
                const bEnd = vert ? b.bottom + dy : b.right + dx;
                const crossPos = vert ? b.left + dx - 5.2 : b.bottom + dy + 0.8;
                emitWaveStrip(linesOut, vert, crossPos, bEnd - 1, WAVE_PROTRUDE + 1, idx, false);
              }
            }
          }
        }
      }
    }
  });

  setWaveEndExtensions(extensions);

  if (fillsOut.childNodes.length && !fillsEl) {
    fillsEl = document.createElement('yy-cr-fills');
    fillsEl.setAttribute('aria-hidden', 'true');
    document.documentElement.appendChild(fillsEl);
  }
  if (fillsEl) {
    while (fillsEl.firstChild) fillsEl.removeChild(fillsEl.firstChild);
    fillsEl.appendChild(fillsOut);
  }
  if (linesOut.childNodes.length && !linesEl) {
    linesEl = document.createElement('yy-cr-lines');
    linesEl.setAttribute('aria-hidden', 'true');
    document.documentElement.appendChild(linesEl);
  }
  if (linesEl) {
    while (linesEl.firstChild) linesEl.removeChild(linesEl.firstChild);
    linesEl.appendChild(linesOut);
  }
}

export function setColorLayers(list: ColorLayerSpec[] | null): void {
  layers = Array.isArray(list) ? list.slice() : [];
  draw();
}

export function redraw(place = true): void {
  if (layers.length || activeNames.length) draw(place);
}
