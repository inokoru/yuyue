// Coloring rules (着色规则): applies core-computed section color layers without mutating book DOM.
//
// Text colors & underlines use the CSS Custom Highlight API (`::highlight(yy-cr-N)`) with
// descending priority below read-aloud (`yy-read-text` = 50) and search hits (`yy-hit-now` = 80),
// so sentence offsets, selection, marks, pagination and dialogue bubbles stay completely intact.
// Soft background tints (`style: 'tint'`) are placed as letter-hugging rounded boxes behind text
// in `<yy-cr-fills>` (z-index: -2, behind user mark fills at -1).

import { Highlight, lineBoxes, Point, rangeOf, registry } from './marks';

export interface ColorSpanSpec {
  start: Point;
  end: Point;
}

export interface ColorLayerSpec {
  id: string;
  lightColor: string;
  darkColor: string;
  lightBg: string;
  darkBg: string;
  style: 'text' | 'tint' | 'underline';
  priority: number;
  spans: ColorSpanSpec[];
}

let layers: ColorLayerSpec[] = [];
let activeNames: string[] = [];
let styleEl: HTMLStyleElement | null = null;
let fillsEl: HTMLElement | null = null;

const SAFE_COLOR = /^(?:#[0-9a-fA-F]{6}|rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}(?:\s*,\s*(?:0|1|0?\.\d+))?\s*\))$/;

function safeColor(v: string, fallback: string): string {
  const s = String(v || '').trim();
  return SAFE_COLOR.test(s) ? s : fallback;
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
    }
  });
  if (rootLightVars.length) {
    rules.push(`html{${rootLightVars.join(';')}}`);
    rules.push(`html[data-yy-paper="dark"],html[data-yy-paper="kaminight"]{${rootDarkVars.join(';')}}`);
  }
  styleEl.textContent = rules.join('\n');
}

function draw(): void {
  clearHighlights();
  updateStyleSheet();
  placeFills();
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

/** Places letter-hugging rounded boxes behind text for layers with `style === 'tint'`. */
export function placeFills(): void {
  const out = document.createDocumentFragment();
  const dx = window.pageXOffset;
  const dy = window.pageYOffset;
  layers.forEach((layer, idx) => {
    if (layer.style !== 'tint') return;
    for (const sp of layer.spans) {
      const r = rangeOf(sp.start, sp.end);
      if (!r) continue;
      for (const b of lineBoxes(r)) {
        const i = document.createElement('i');
        i.style.cssText = `left:${b.left + dx - 1.5}px;top:${b.top + dy - 1}px;width:${b.right - b.left + 3}px;height:${b.bottom - b.top + 2}px;background-color:var(--yy-cr-bg-${idx})`;
        out.appendChild(i);
      }
    }
  });
  if (!fillsEl) {
    if (!out.childNodes.length) return;
    fillsEl = document.createElement('yy-cr-fills');
    fillsEl.setAttribute('aria-hidden', 'true');
    document.documentElement.appendChild(fillsEl);
  }
  while (fillsEl.firstChild) fillsEl.removeChild(fillsEl.firstChild);
  fillsEl.appendChild(out);
}

export function setColorLayers(list: ColorLayerSpec[] | null): void {
  layers = Array.isArray(list) ? list.slice() : [];
  draw();
}

export function redraw(): void {
  if (layers.length || activeNames.length) draw();
}
