// Highlights (划线), search hits and the selection (contract §8).
//
// Places in the text are a sentence and a character offset into it: the UTF-16 length of the
// sentence's text nodes before the place, in document order across all its fragments (ruby
// readings and note markers left out). Both colour fills (`yy-fills`) and decorative lines
// (`yy-lines`: editorial double-underline, circular pearl dots, and silky sine wave) are drawn
// in overlay/underlay layers from `lineBoxes(r)` without touching the book DOM, so the layout,
// anchors and ink line never see them and every engine (WebKit, Chromium, old Android WebViews)
// renders identical crisp vector geometry.

import { post } from './bridge';
import { caretRangeAt, currentPage, fragmentsOf, isSkippedTextElement, mode, pageEntry, paging, sentenceOf, state, vertical } from './layout';

export interface Point {
  s: number;
  o: number;
}

export type Style = 'yellow' | 'blue' | 'pink' | 'wave' | 'underline' | 'dotted';
const STYLES: Style[] = ['yellow', 'blue', 'pink', 'wave', 'underline', 'dotted'];

export interface MarkSpec {
  id: string;
  start: Point;
  end: Point;
  style: Style;
  note?: boolean;
}

interface HighlightCtor {
  new (...ranges: Range[]): Highlight;
}
interface HighlightRegistry {
  set(name: string, h: unknown): void;
  delete(name: string): void;
}

export const registry = (): HighlightRegistry | null => {
  const css = (window as unknown as { CSS?: { highlights?: HighlightRegistry } }).CSS;
  return css && css.highlights ? css.highlights : null;
};
export const Highlight = (window as unknown as { Highlight?: HighlightCtor }).Highlight;

function skipped(t: Node, frag: Element): boolean {
  for (let p = t.parentNode as Element | null; p && p !== frag; p = p.parentNode as Element | null) {
    if (isSkippedTextElement(p)) return true;
  }
  return false;
}

/** The sentence's text nodes in order. Fast-paths the common single-Text-child `.s` span. */
export function textNodes(s: number): Text[] {
  const frags = fragmentsOf(s);
  if (frags.length === 1) {
    const f = frags[0];
    if (f.childNodes.length === 1 && f.firstChild && f.firstChild.nodeType === 3) {
      return [f.firstChild as Text];
    }
  }
  const out: Text[] = [];
  for (const f of frags) {
    if (f.childNodes.length === 1 && f.firstChild && f.firstChild.nodeType === 3) {
      out.push(f.firstChild as Text);
      continue;
    }
    const w = document.createTreeWalker(f, NodeFilter.SHOW_TEXT, null);
    for (let t = w.nextNode(); t; t = w.nextNode()) if (!skipped(t, f)) out.push(t as Text);
  }
  return out;
}

export function sentenceText(s: number): string {
  return textNodes(s)
    .map((t) => t.data)
    .join('');
}

/** The DOM place of a point, clamped to the sentence. */
function domPoint(p: Point): { node: Text; offset: number } | null {
  return domPointInNodes(textNodes(p.s), p.o);
}

export function rangeOf(start: Point, end: Point): Range | null {
  const a = domPoint(start);
  const b = domPoint(end);
  if (!a || !b) return null;
  const r = document.createRange();
  try {
    r.setStart(a.node, a.offset);
    r.setEnd(b.node, b.offset);
  } catch (e) {
    return null;
  }
  return r.collapsed ? null : r;
}

/** The first text node at or after (forward) / before (backward) a DOM place, as a text place. */
function textAt(node: Node, offset: number, forward: boolean): { node: Text; offset: number } | null {
  if (node.nodeType === 3) return { node: node as Text, offset };
  const children = node.childNodes;
  let start: Node | null;
  if (forward) start = offset < children.length ? children[offset] : null;
  else start = offset > 0 ? children[offset - 1] : null;
  const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
  if (start) {
    if (start.nodeType === 3) return { node: start as Text, offset: forward ? 0 : (start as Text).data.length };
    w.currentNode = start;
    if (forward) {
      const t = w.nextNode();
      return t ? { node: t as Text, offset: 0 } : null;
    }
    // The last text inside `start`, or the one before it.
    let last: Node | null = null;
    const inner = document.createTreeWalker(start, NodeFilter.SHOW_TEXT, null);
    for (let t = inner.nextNode(); t; t = inner.nextNode()) last = t;
    if (last) return { node: last as Text, offset: (last as Text).data.length };
    const t = w.previousNode();
    return t ? { node: t as Text, offset: (t as Text).data.length } : null;
  }
  w.currentNode = node;
  const t = forward ? w.nextNode() : w.previousNode();
  if (!t) return null;
  return { node: t as Text, offset: forward ? 0 : (t as Text).data.length };
}

/** A DOM place as a point: inside a sentence, or the nearest sentence edge in that direction. */
export function pointOf(node: Node, offset: number, forward: boolean): Point | null {
  let here = textAt(node, offset, forward);
  const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
  while (here) {
    const s = sentenceOf(here.node.parentElement);
    if (s != null) {
      const nodes = textNodes(s);
      const i = nodes.indexOf(here.node);
      if (i >= 0) {
        let o = here.offset;
        for (let k = 0; k < i; k++) o += nodes[k].data.length;
        return { s, o };
      }
    }
    // Between sentences, or in a ruby reading: go on to the next text that counts.
    w.currentNode = here.node;
    const t = forward ? w.nextNode() : w.previousNode();
    here = t ? { node: t as Text, offset: forward ? 0 : (t as Text).data.length } : null;
  }
  return null;
}

const before = (a: Point, b: Point): boolean => a.s < b.s || (a.s === b.s && a.o < b.o);
const samePoint = (a: Point, b: Point): boolean => a.s === b.s && a.o === b.o;

function gapBetween(prevEl: Element, nextEl: Element, block: Element): string {
  const sib = prevEl.nextSibling;
  if (sib === nextEl) return '';
  if (sib && sib.nodeType === 3 && sib.nextSibling === nextEl) {
    return /\s/.test((sib as Text).data) ? ' ' : '';
  }
  const w = document.createTreeWalker(block, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, null);
  w.currentNode = prevEl;
  let hasSpace = false;
  let hasBr = false;
  for (let n = w.nextNode(); n; n = w.nextNode()) {
    if (n === nextEl || nextEl.contains(n)) break;
    if (prevEl.contains(n)) continue;
    if (n.nodeType === 1) {
      if ((n as Element).nodeName === 'BR') hasBr = true;
      continue;
    }
    let skip = false;
    for (let p = n.parentNode as Element | null; p && p !== block; p = p.parentNode as Element | null) {
      if (isSkippedTextElement(p)) {
        skip = true;
        break;
      }
    }
    if (!skip && /\s/.test((n as Text).data)) hasSpace = true;
  }
  return hasBr ? '\n' : hasSpace ? ' ' : '';
}

/** The clean text between two points, skipping ruby readings and note markers.
 *  Selections spanning multiple lines inside a `<pre>` preserve exact DOM newlines and blank lines. */
function textBetween(start: Point, end: Point): string {
  if (!before(start, end)) return '';
  if (start.s === end.s) return sentenceText(start.s).slice(start.o, end.o);
  const preOf = (s: number): Element | null => {
    const f = fragmentsOf(s)[0];
    return f ? f.closest('pre') : null;
  };
  const startPre = preOf(start.s);
  if (startPre && startPre === preOf(end.s)) {
    const r = rangeOf(start, end);
    if (r) return r.toString();
  }
  const blockOf = (s: number): Element | null => {
    const f = fragmentsOf(s)[0];
    return f ? f.closest('p, li, div, blockquote, td, th, pre, h1, h2, h3, h4, h5, h6') : null;
  };
  let out = sentenceText(start.s).slice(start.o);
  let prevBlock = blockOf(start.s);
  let prevPre = startPre;
  let prevSentence = start.s;
  for (let s = start.s + 1; s <= end.s; s++) {
    const seg = s === end.s ? sentenceText(s).slice(0, end.o) : sentenceText(s);
    if (!seg) continue;
    const blk = blockOf(s);
    const curPre = preOf(s);
    if (curPre && curPre === prevPre) {
      // Preserve exact newlines / blank lines between two sentences in the same code block.
      const prevFrags = fragmentsOf(prevSentence);
      const curFrags = fragmentsOf(s);
      const lastPrev = prevFrags[prevFrags.length - 1];
      const firstCur = curFrags[0];
      if (lastPrev && firstCur) {
        const gap = document.createRange();
        gap.setStartAfter(lastPrev);
        gap.setEndBefore(firstCur);
        out += gap.toString() || '\n';
      } else if (!out.endsWith('\n')) {
        out += '\n';
      }
    } else if (blk && prevBlock && blk !== prevBlock) {
      if (out && !out.endsWith('\n')) out += '\n';
    } else if (blk && blk === prevBlock && out) {
      const prevFrags = fragmentsOf(prevSentence);
      const curFrags = fragmentsOf(s);
      const lastPrev = prevFrags[prevFrags.length - 1];
      const firstCur = curFrags[0];
      if (lastPrev && firstCur) {
        const sep = gapBetween(lastPrev, firstCur, blk);
        if (sep === '\n' && !out.endsWith('\n')) out += '\n';
        else if (sep === ' ' && !/\s$/.test(out) && !/^\s/.test(seg)) out += ' ';
      }
    }
    out += seg;
    prevBlock = blk;
    prevPre = curPre;
    prevSentence = s;
  }
  return out;
}

// ---------- marks ----------

let marks: MarkSpec[] = [];
const FILLS: Style[] = ['yellow', 'blue', 'pink'];

function syncNoteHighlights(): void {
  const reg = registry();
  if (!reg || !Highlight) return;
  const noteRanges: Range[] = [];
  for (const m of marks) {
    if (!m.note || FILLS.indexOf(m.style) < 0) continue;
    const r = rangeOf(m.start, m.end);
    if (r) noteRanges.push(r);
  }
  if (noteRanges.length) reg.set('yy-note', new Highlight(...noteRanges));
  else reg.delete('yy-note');
}

function draw(place = true): void {
  if (place) placeFills();
  syncNoteHighlights();
  if (place) placeHandles();
}

let fillsEl: HTMLElement | null = null;
let linesEl: HTMLElement | null = null;
const markNodes = new Map<string, HTMLElement[]>();
const markHitBoxes = new Map<string, { left: number; right: number; top: number; bottom: number }[]>();

export interface WaveEndExtension {
  startColorVar?: string;
  endColorVar?: string;
}

const WAVE_PROTRUDE = 5.5;
const WAVE_BLEND = 1.0;

let waveEndExtensions = new Map<string, WaveEndExtension>();
let marksLayoutListener: (() => void) | null = null;

/** Sets start/end color-rule wave protrusions for overlapping user line marks so wave marks
 *  render as one unbroken phase-locked wave extending past coincident boundaries. */
export function setWaveEndExtensions(ext: Map<string, WaveEndExtension>): void {
  waveEndExtensions = ext;
}

/** Registers a callback invoked when interactive mark mutations change line-mark coverage. */
export function setMarksLayoutListener(fn: (() => void) | null): void {
  marksLayoutListener = fn;
}

/** Document-space spans of all non-fill (underline / dotted / wave) user marks. */
export function lineMarkSpans(): { id: string; style: Style; start: Point; end: Point }[] {
  const out: { id: string; style: Style; start: Point; end: Point }[] = [];
  for (const m of marks) {
    if (FILLS.indexOf(m.style) < 0) out.push({ id: m.id, style: m.style, start: m.start, end: m.end });
  }
  return out;
}

function protrudingWaveBackground(
  bodyLen: number,
  pStart: number,
  pEnd: number,
  startVar: string | undefined,
  endVar: string | undefined,
  vert: boolean,
): string {
  const total = bodyLen + pStart + pEnd;
  const bl = Math.min(WAVE_BLEND, bodyLen * 0.4);
  const stops: string[] = [];
  if (pStart > 0 && startVar) {
    stops.push(
      `${startVar} 0px`,
      `${startVar} ${Math.max(0, pStart - bl * 0.3).toFixed(1)}px`,
      `var(--yy-mk-wave) ${(pStart + bl).toFixed(1)}px`,
    );
  } else {
    stops.push(`var(--yy-mk-wave) 0px`);
  }
  if (pEnd > 0 && endVar) {
    stops.push(
      `var(--yy-mk-wave) ${(pStart + bodyLen - bl).toFixed(1)}px`,
      `${endVar} ${(pStart + bodyLen + bl * 0.3).toFixed(1)}px`,
      `${endVar} ${total.toFixed(1)}px`,
    );
  } else {
    stops.push(`var(--yy-mk-wave) ${total.toFixed(1)}px`);
  }
  return `linear-gradient(${vert ? 'to bottom' : 'to right'}, ${stops.join(', ')})`;
}

function buildMarkNodes(m: MarkSpec, dx: number, dy: number): { isFill: boolean; nodes: HTMLElement[] } {
  const boxes = lineBoxesForPoints(m.start, m.end);
  const isFill = FILLS.indexOf(m.style) >= 0;
  const nodes: HTMLElement[] = [];
  if (!boxes.length) {
    markHitBoxes.delete(m.id);
    return { isFill, nodes };
  }
  const docBoxes: { left: number; right: number; top: number; bottom: number }[] = [];
  for (let k = 0; k < boxes.length; k++) {
    const b = boxes[k];
    docBoxes.push({ left: b.left + dx, right: b.right + dx, top: b.top + dy, bottom: b.bottom + dy });
  }
  markHitBoxes.set(m.id, docBoxes);
  if (isFill) {
    for (const b of boxes) {
      const i = document.createElement('i');
      i.className = 'yy-' + m.style;
      i.style.cssText = `left:${b.left + dx}px;top:${b.top + dy}px;width:${b.right - b.left}px;height:${b.bottom - b.top}px`;
      nodes.push(i);
    }
  } else {
    const vert = vertical();
    const lineOff = m.style === 'dotted' ? 4.2 : 5.5;
    const ext = waveEndExtensions.get(m.id);
    boxes.forEach((b, bi) => {
      const boxLeft = b.left + dx;
      const boxRight = b.right + dx;
      const boxTop = b.top + dy;
      const boxBottom = b.bottom + dy;
      const bodyLen = vert ? boxBottom - boxTop : boxRight - boxLeft;
      const pStart = m.style === 'wave' && bi === 0 && ext?.startColorVar ? WAVE_PROTRUDE : 0;
      const pEnd = m.style === 'wave' && bi === boxes.length - 1 && ext?.endColorVar ? WAVE_PROTRUDE : 0;
      const i = document.createElement('i');
      i.className = 'yy-' + m.style;
      const bg =
        pStart > 0 || pEnd > 0
          ? `;background:${protrudingWaveBackground(bodyLen, pStart, pEnd, ext?.startColorVar, ext?.endColorVar, vert)}`
          : '';
      i.style.cssText = vert
        ? `left:${boxLeft - lineOff}px;top:${boxTop - pStart}px;height:${bodyLen + pStart + pEnd}px${bg}`
        : `left:${boxLeft - pStart}px;top:${boxBottom + 0.5}px;width:${bodyLen + pStart + pEnd}px${bg}`;
      nodes.push(i);
    });
    if (m.note) {
      const last = boxes[boxes.length - 1];
      const pipShift = ext?.endColorVar ? WAVE_PROTRUDE : 0;
      const pip = document.createElement('i');
      pip.className = 'yy-note-pip';
      pip.style.cssText = vert
        ? `left:${last.left + dx - lineOff - 1}px;top:${last.bottom + dy + pipShift + 1}px`
        : `left:${last.right + dx + pipShift + 1}px;top:${last.bottom + dy + 1}px`;
      nodes.push(pip);
    }
  }
  return { isFill, nodes };
}

function ensureOverlay(isFill: boolean): HTMLElement {
  if (isFill) {
    if (!fillsEl) {
      fillsEl = document.createElement('yy-fills');
      fillsEl.setAttribute('aria-hidden', 'true');
      document.documentElement.appendChild(fillsEl);
    }
    return fillsEl;
  }
  if (!linesEl) {
    linesEl = document.createElement('yy-lines');
    linesEl.setAttribute('aria-hidden', 'true');
    document.documentElement.appendChild(linesEl);
  }
  return linesEl;
}

/** Updates only a single mark's overlay nodes (used while dragging a handle so other marks stay untouched). */
function updateSingleMark(m: MarkSpec): void {
  const prev = markNodes.get(m.id);
  if (prev) {
    for (const el of prev) el.remove();
  }
  const { isFill, nodes } = buildMarkNodes(m, window.pageXOffset, window.pageYOffset);
  markNodes.set(m.id, nodes);
  if (nodes.length) {
    const container = ensureOverlay(isFill);
    const frag = document.createDocumentFragment();
    for (const el of nodes) frag.appendChild(el);
    container.appendChild(frag);
  }
  if (m.note && isFill) syncNoteHighlights();
  placeHandles();
}

/** The colour marks as boxes behind the text and the line marks (wave, underline, dotted) as
 *  crisp vector strips beneath each line box, without touching the book DOM. Called again after
 *  every relayout. */
export function placeFills(): void {
  const fillsOut = document.createDocumentFragment();
  const linesOut = document.createDocumentFragment();
  const dx = window.pageXOffset;
  const dy = window.pageYOffset;
  markNodes.clear();
  markHitBoxes.clear();
  for (const m of marks) {
    const { isFill, nodes } = buildMarkNodes(m, dx, dy);
    markNodes.set(m.id, nodes);
    const out = isFill ? fillsOut : linesOut;
    for (const el of nodes) out.appendChild(el);
  }
  if (fillsOut.childNodes.length) ensureOverlay(true);
  if (fillsEl) {
    while (fillsEl.firstChild) fillsEl.removeChild(fillsEl.firstChild);
    fillsEl.appendChild(fillsOut);
  }
  if (linesOut.childNodes.length) ensureOverlay(false);
  if (linesEl) {
    while (linesEl.firstChild) linesEl.removeChild(linesEl.firstChild);
    linesEl.appendChild(linesOut);
  }
}

interface Box {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

function mergeLineRects(rects: Box[]): Box[] {
  const vert = vertical();
  const lines: Box[] = [];
  for (let i = 0; i < rects.length; i++) {
    const b = rects[i];
    let same: Box | undefined;
    if (vert) {
      const midX = (b.left + b.right) / 2;
      for (let j = lines.length - 1; j >= 0; j--) {
        const l = lines[j];
        if (midX > l.left && midX < l.right && b.top <= l.bottom + 2 && b.bottom >= l.top - 2) {
          same = l;
          break;
        }
      }
    } else {
      const mid = (b.top + b.bottom) / 2;
      for (let j = lines.length - 1; j >= 0; j--) {
        const l = lines[j];
        if (mid > l.top && mid < l.bottom && b.left <= l.right + 2 && b.right >= l.left - 2) {
          same = l;
          break;
        }
      }
    }
    if (same) {
      same.left = Math.min(same.left, b.left);
      same.right = Math.max(same.right, b.right);
      same.top = Math.min(same.top, b.top);
      same.bottom = Math.max(same.bottom, b.bottom);
    } else {
      lines.push({ left: b.left, top: b.top, right: b.right, bottom: b.bottom });
    }
  }
  return lines;
}

/** Fast scoped `lineBoxes` for sentence-point spans: walks ONLY sentences `[start.s .. end.s]`
 *  instead of walking `#yy-content` via `r.commonAncestorContainer` on multi-paragraph marks. */
export function lineBoxesForPoints(start: Point, end: Point): Box[] {
  if (!before(start, end)) return [];
  const rects: Box[] = [];
  const part = document.createRange();
  for (let s = start.s; s <= end.s; s++) {
    const nodes = textNodes(s);
    if (!nodes.length) continue;
    let off = 0;
    const loS = s === start.s ? Math.max(0, start.o) : 0;
    const hiS = s === end.s ? Math.max(0, end.o) : Infinity;
    for (let i = 0; i < nodes.length; i++) {
      const t = nodes[i];
      const len = t.data.length;
      const nodeStart = off;
      const nodeEnd = off + len;
      off = nodeEnd;
      if (nodeEnd <= loS) continue;
      if (nodeStart >= hiS) break;
      const a = Math.max(0, loS - nodeStart);
      const b = Math.min(len, hiS - nodeStart);
      if (a >= b) continue;
      part.setStart(t, a);
      part.setEnd(t, b);
      const rs = part.getClientRects();
      for (let k = 0; k < rs.length; k++) {
        const box = rs[k];
        if (box.width > 0 && box.height > 0) rects.push({ left: box.left, top: box.top, right: box.right, bottom: box.bottom });
      }
    }
  }
  return mergeLineRects(rects);
}

/** The letters a range covers, one box per line: each text node's own boxes (not the elements
 *  around them, nor ruby readings), joined where they sit side by side on the same line. */
export function lineBoxes(r: Range): Box[] {
  const rects: Box[] = [];
  const root = r.commonAncestorContainer;
  const w = document.createTreeWalker(root.nodeType === 3 ? (root.parentNode as Node) : root, NodeFilter.SHOW_TEXT, null);
  const part = document.createRange();
  for (let t = w.nextNode() as Text | null; t; t = w.nextNode() as Text | null) {
    if (!r.intersectsNode(t)) continue;
    const p = t.parentNode as Element | null;
    if (p && (p.nodeName === 'RT' || p.nodeName === 'RP')) continue;
    part.setStart(t, t === r.startContainer ? r.startOffset : 0);
    part.setEnd(t, t === r.endContainer ? r.endOffset : t.data.length);
    if (part.collapsed) continue;
    const rs = part.getClientRects();
    for (let k = 0; k < rs.length; k++) {
      const b = rs[k];
      if (b.width > 0 && b.height > 0) rects.push({ left: b.left, top: b.top, right: b.right, bottom: b.bottom });
    }
  }
  return mergeLineRects(rects);
}

/** Draws the marks again from their places, after the content was rebuilt (气泡). */
export function redraw(place = true): void {
  draw(place);
  if (hits) {
    const { query, current } = hits;
    hits = null;
    setHits(query, current);
  }
  if (sourceSpan != null) setSourceSpan(sourceSpan.start, sourceSpan.end);
  else if (source != null) setSource(source);
}

export function setMarks(list: MarkSpec[] | null): void {
  marks = (list || []).filter((m) => m && m.start && m.end && STYLES.indexOf(m.style) >= 0);
  if (activeMarkId && !marks.some((m) => m.id === activeMarkId)) activeMarkId = null;
  draw();
}

// ---------- draggable selection and highlight handles ----------

type TextRange = Pick<MarkSpec, 'start' | 'end'>;
const PAGE_EDGE_WIDTH = 20;
const PAGE_EDGE_HOLD_MS = 400;

interface HandleDrag {
  id: string | null;
  fixed: Point;
  origStart: Point;
  origEnd: Point;
  pointerId: number;
  el: HTMLElement;
  edge: 1 | -1 | 0;
  edgeTimer: number;
  turnedAtEdge: boolean;
}

let activeMarkId: string | null = null;
let handlesEl: HTMLElement | null = null;
let startHandleEl: HTMLElement | null = null;
let endHandleEl: HTMLElement | null = null;
let activeDrag: HandleDrag | null = null;
let lastDragEndAt = 0;
let turnForHandle: (page: number) => void;
let touchSelection: TextRange | null = null;

/** True while a boundary handle is being dragged, just finished dragging, or the event target is a handle. */
export function isHandleEvent(target: EventTarget | null): boolean {
  if (activeDrag) return true;
  if (Date.now() - lastDragEndAt < 180) return true;
  const el = target as Element | null;
  return !!(el && el.closest && el.closest('yy-handles, yy-handle'));
}

function pointAtViewport(clientX: number, clientY: number): Point | null {
  const w = window.innerWidth || 1;
  const h = window.innerHeight || 1;
  const rootStyle = getComputedStyle(document.documentElement);
  const margin = parseFloat(rootStyle.getPropertyValue('--yy-margin')) || 24;
  const shift = parseFloat(rootStyle.getPropertyValue('--yy-margin-shift')) || 0;
  const cols = document.documentElement.getAttribute('data-yy-mode') === 'scrolled' ? 1 : Math.max(1, parseInt(rootStyle.getPropertyValue('--yy-cols'), 10) || 1);
  const colW = w / cols;
  const colIdx = Math.max(0, Math.min(cols - 1, Math.floor(clientX / colW)));
  const minX = colIdx * colW + Math.min(margin + shift, colW / 2);
  const maxX = (colIdx + 1) * colW - Math.min(margin - shift, colW / 2);

  const probe = (px: number, py: number): Point | null => {
    const r = caretRangeAt(px, py);
    if (!r) return null;
    const n = r.startContainer;
    if (n.nodeType === 3 && sentenceOf(n.parentElement) != null) {
      return pointOf(n, r.startOffset, true);
    }
    return null;
  };

  const cx = Math.max(4, Math.min(w - 4, clientX));
  const cy = Math.max(4, Math.min(h - 4, clientY));
  const direct = probe(cx, cy);
  if (direct) return direct;

  const clampedX = Math.max(minX + 2, Math.min(maxX - 2, cx));
  for (const dy of [0, -6, 6, -12, 12]) {
    const py = Math.max(4, Math.min(h - 4, cy + dy));
    const hit = probe(clampedX, py);
    if (hit) return hit;
  }
  return null;
}

function ensureHandles(): void {
  if (handlesEl) return;
  handlesEl = document.createElement('yy-handles');
  handlesEl.setAttribute('aria-hidden', 'true');
  handlesEl.style.display = 'none';

  const make = (edge: 'start' | 'end'): HTMLElement => {
    const h = document.createElement('yy-handle');
    h.setAttribute('data-edge', edge);
    h.appendChild(document.createElement('i'));
    h.addEventListener('pointerdown', (e) => onHandleDown(e, edge));
    return h;
  };
  startHandleEl = make('start');
  endHandleEl = make('end');
  handlesEl.appendChild(startHandleEl);
  handlesEl.appendChild(endHandleEl);
  document.documentElement.appendChild(handlesEl);
}

function onHandleDown(e: PointerEvent, edge: 'start' | 'end'): void {
  const id = activeMarkId;
  const range = touchSelection || marks.find((m) => m.id === id);
  if (!range || activeDrag || !e.isPrimary || e.button !== 0) return;
  e.preventDefault();
  e.stopPropagation();
  if (!touchSelection) clearSelection();

  const el = e.currentTarget as HTMLElement;
  el.setAttribute('data-grabbed', '1');
  handlesEl?.setAttribute('data-dragging', '1');
  try {
    el.setPointerCapture(e.pointerId);
  } catch {
    // Ignore on engines where synthetic tests omit pointer capture.
  }

  activeDrag = {
    id: touchSelection ? null : id,
    fixed: edge === 'start' ? { ...range.end } : { ...range.start },
    origStart: { ...range.start },
    origEnd: { ...range.end },
    pointerId: e.pointerId,
    el,
    edge: 0,
    edgeTimer: 0,
    turnedAtEdge: false,
  };
  if (activeDrag.id !== null) post({ type: 'markDrag', id: activeDrag.id, dragging: true });
  window.addEventListener('pointermove', onHandleMove, true);
  window.addEventListener('pointerup', onHandleUp, true);
  window.addEventListener('pointercancel', onHandleUp, true);
  el.addEventListener('lostpointercapture', onHandleUp);
}

let handleMoveRaf = 0;
let pendingHandlePos: { x: number; y: number } | null = null;

function flushHandleMove(): void {
  handleMoveRaf = 0;
  const pos = pendingHandlePos;
  pendingHandlePos = null;
  const d = activeDrag;
  if (!d || !pos) return;
  const pt = pointAtViewport(pos.x, pos.y);
  if (pt) moveHandle(d, pt);
}

function onHandleMove(e: PointerEvent): void {
  const d = activeDrag;
  if (!d || e.pointerId !== d.pointerId) return;
  e.preventDefault();
  if (e.pointerType === 'touch' && mode() === 'paginated' && paging() === 'native' && trackPageEdge(d, e.clientX)) return;

  pendingHandlePos = { x: e.clientX, y: e.clientY };
  if (!handleMoveRaf) handleMoveRaf = requestAnimationFrame(flushHandleMove);
}

/** Holds at the page entry until the finger moves back into the newly visible text. */
function trackPageEdge(d: HandleDrag, x: number): boolean {
  const rawEdge = x <= PAGE_EDGE_WIDTH ? -1 : x >= window.innerWidth - PAGE_EDGE_WIDTH ? 1 : 0;
  // In vertical-rl books pages progress right-to-left, so holding at the left edge advances forward.
  const edge = (vertical() ? -rawEdge : rawEdge) as 1 | -1 | 0;
  if (edge === d.edge) return d.turnedAtEdge;
  clearTimeout(d.edgeTimer);
  d.edge = edge;
  d.turnedAtEdge = false;
  const from = currentPage();
  const target = from + edge;
  if (!edge || target < 0 || target >= state.pageCount) return false;

  d.edgeTimer = window.setTimeout(() => {
    if (activeDrag !== d || mode() !== 'paginated' || paging() !== 'native' || currentPage() !== from) return;
    d.turnedAtEdge = true;
    const entry = pageEntry(target, edge);
    turnForHandle(target);
    const pt = entry && pointOf(entry.node, entry.offset, edge > 0);
    if (pt) moveHandle(d, pt);
  }, PAGE_EDGE_HOLD_MS);
  return false;
}

function moveHandle(d: HandleDrag, pt: Point): void {
  const range = d.id === null ? touchSelection : marks.find((m) => m.id === d.id);
  if (!range) return;

  let candidate = pt;
  if (samePoint(candidate, d.fixed)) {
    const len = sentenceText(candidate.s).length;
    if (candidate.o > 0) candidate = { s: candidate.s, o: candidate.o - 1 };
    else if (candidate.o < len) candidate = { s: candidate.s, o: candidate.o + 1 };
    else return;
  }

  const nextStart = before(candidate, d.fixed) ? candidate : d.fixed;
  const nextEnd = before(candidate, d.fixed) ? d.fixed : candidate;
  if (samePoint(nextStart, range.start) && samePoint(nextEnd, range.end)) return;
  range.start = nextStart;
  range.end = nextEnd;
  if (d.id === null) placeHandles();
  else updateSingleMark(range as MarkSpec);
}

function onHandleUp(e: PointerEvent): void {
  if (activeDrag?.pointerId === e.pointerId) finishHandleDrag();
}

function finishHandleDrag(): void {
  if (handleMoveRaf) {
    cancelAnimationFrame(handleMoveRaf);
    flushHandleMove();
  }
  const d = activeDrag;
  if (!d) return;
  activeDrag = null;
  clearTimeout(d.edgeTimer);
  window.removeEventListener('pointermove', onHandleMove, true);
  window.removeEventListener('pointerup', onHandleUp, true);
  window.removeEventListener('pointercancel', onHandleUp, true);
  d.el.removeEventListener('lostpointercapture', onHandleUp);
  d.el.removeAttribute('data-grabbed');
  handlesEl?.removeAttribute('data-dragging');
  try {
    d.el.releasePointerCapture(d.pointerId);
  } catch {
    // Ignore when already released.
  }

  lastDragEndAt = Date.now();
  if (d.id === null) {
    if (touchSelection) postSelection();
    return;
  }
  post({ type: 'markDrag', id: d.id, dragging: false });

  const m = marks.find((x) => x.id === d.id);
  if (!m) return;
  const changed = !samePoint(m.start, d.origStart) || !samePoint(m.end, d.origEnd);
  if (!changed) return;

  const text = textBetween(m.start, m.end).trim();
  if (!text) {
    m.start = d.origStart;
    m.end = d.origEnd;
    draw();
    return;
  }
  focusPoint?.(m.start);
  marksLayoutListener?.();
  post({
    type: 'markRange',
    id: m.id,
    start: { ...m.start },
    end: { ...m.end },
    text,
    rect: markRect(m.id),
  });
}

/** Positions the start/end handles without touching book DOM. */
export function placeHandles(pulse = false): void {
  const range = touchSelection || marks.find((m) => m.id === activeMarkId);
  const boxes = range ? lineBoxesForPoints(range.start, range.end) : [];
  placeTouchSelection(touchSelection ? boxes : []);
  if (!boxes.length) {
    if (handlesEl) handlesEl.style.display = 'none';
    return;
  }
  ensureHandles();
  const dx = window.pageXOffset;
  const dy = window.pageYOffset;
  const first = boxes[0];
  const last = boxes[boxes.length - 1];

  handlesEl!.style.display = '';
  if (vertical()) {
    startHandleEl!.style.cssText = `left:${first.left + dx}px;top:${first.top + dy}px;width:${Math.max(12, first.right - first.left)}px`;
    endHandleEl!.style.cssText = `left:${last.left + dx}px;top:${last.bottom + dy}px;width:${Math.max(12, last.right - last.left)}px`;
  } else {
    startHandleEl!.style.cssText = `left:${first.left + dx}px;top:${first.top + dy}px;height:${Math.max(12, first.bottom - first.top)}px`;
    endHandleEl!.style.cssText = `left:${last.right + dx}px;top:${last.top + dy}px;height:${Math.max(12, last.bottom - last.top)}px`;
  }

  if (pulse) {
    startHandleEl!.removeAttribute('data-pulse');
    endHandleEl!.removeAttribute('data-pulse');
    requestAnimationFrame(() => {
      if (!activeMarkId || !startHandleEl || !endHandleEl) return;
      startHandleEl.setAttribute('data-pulse', '1');
      endHandleEl.setAttribute('data-pulse', '1');
    });
  }
}

export function setActiveMark(id: string | null, pulse = false): void {
  activeMarkId = id && marks.some((m) => m.id === id) ? id : null;
  placeHandles(pulse);
}

/** Start point of a rendered mark by id, or null if not in this section. */
export function markStart(id: string): Point | null {
  const m = marks.find((x) => x.id === id);
  return m ? { ...m.start } : null;
}

/** Expands a mark's start and end to cover its full sentence(s) and posts `markRange`. */
export function expandMarkToSentence(id: string): boolean {
  const m = marks.find((x) => x.id === id);
  if (!m) return false;
  const firstRaw = sentenceText(m.start.s);
  const lastRaw = sentenceText(m.end.s);
  const leadTrim = firstRaw.length - firstRaw.replace(/^\s+/, '').length;
  const trailLen = lastRaw.replace(/\s+$/, '').length;
  const nextStart: Point = { s: m.start.s, o: leadTrim };
  const nextEnd: Point = { s: m.end.s, o: trailLen };
  if (!before(nextStart, nextEnd)) return false;
  if (samePoint(nextStart, m.start) && samePoint(nextEnd, m.end)) return false;
  m.start = nextStart;
  m.end = nextEnd;
  draw();
  const text = textBetween(m.start, m.end).trim();
  if (!text) return false;
  focusPoint?.(m.start);
  marksLayoutListener?.();
  post({
    type: 'markRange',
    id: m.id,
    start: { ...m.start },
    end: { ...m.end },
    text,
    rect: markRect(m.id),
  });
  return true;
}

/** The mark at a point of the viewport, the newest when several overlap.
 *
 *  Tests rendered mark line boxes directly instead of gating on `caretAt` + `before(p, m.end)`,
 *  because tapping the right half of a 1-character mark (or the trailing half of the last glyph)
 *  places the caret at `m.end`, which previously missed taps on short highlights. */
export function markAt(x: number, y: number): string | null {
  if (!marks.length) return null;
  const vert = vertical();
  const dx = window.pageXOffset;
  const dy = window.pageYOffset;
  const docX = x + dx;
  const docY = y + dy;
  let paddedHit: string | null = null;
  for (let i = marks.length - 1; i >= 0; i--) {
    const m = marks[i];
    const cached = markHitBoxes.get(m.id);
    const boxes = cached ?? lineBoxesForPoints(m.start, m.end);
    if (!boxes.length) continue;
    const tx = cached ? docX : x;
    const ty = cached ? docY : y;
    const isLine = FILLS.indexOf(m.style) < 0;
    const padLeft = isLine && vert ? 7 : 3;
    const padRight = 3;
    const padTop = 3;
    const padBottom = isLine && !vert ? 7 : 4;
    for (let k = 0; k < boxes.length; k++) {
      const b = boxes[k];
      if (tx >= b.left - 1 && tx <= b.right + 1 && ty >= b.top - 2 && ty <= b.bottom + 2) {
        return m.id;
      }
      if (
        paddedHit === null &&
        tx >= b.left - padLeft &&
        tx <= b.right + padRight &&
        ty >= b.top - padTop &&
        ty <= b.bottom + padBottom
      ) {
        paddedHit = m.id;
      }
    }
  }
  return paddedHit;
}

// ---------- search hits ----------

type HitPosition = { s: number; nth: number };

interface SearchHits {
  query: string;
  bySentence: Range[][];
  regular: Highlight | null;
  count: number;
  current: HitPosition | null;
}

let hits: SearchHits | null = null;

function findHits(query: string): SearchHits {
  const bySentence: Range[][] = [];
  const regular = Highlight ? new Highlight() : null;
  let count = 0;
  for (let s = 0; s < state.sentenceCount; s++) {
    const nodes = textNodes(s);
    if (!nodes.length) continue;
    const text = (nodes.length === 1 ? nodes[0].data : nodes.map((t) => t.data).join('')).toLowerCase();
    let nth = 0;
    for (let k = text.indexOf(query); k >= 0; k = text.indexOf(query, k + query.length)) {
      const a = domPointInNodes(nodes, k);
      const b = domPointInNodes(nodes, k + query.length);
      if (a && b) {
        const r = document.createRange();
        try {
          r.setStart(a.node, a.offset);
          r.setEnd(b.node, b.offset);
          if (!r.collapsed) {
            if (!bySentence[s]) bySentence[s] = [];
            bySentence[s][nth] = r;
            regular?.add(r);
            count++;
          }
        } catch {
          // Ignore invalid offsets.
        }
      }
      nth++;
    }
  }
  return { query, bySentence, regular, count, current: null };
}

export function domPointInNodes(nodes: Text[], offset: number): { node: Text; offset: number } | null {
  if (!nodes.length) return null;
  let left = Math.max(0, offset);
  for (let i = 0; i < nodes.length; i++) {
    const t = nodes[i];
    if (left <= t.data.length) return { node: t, offset: left };
    left -= t.data.length;
  }
  const last = nodes[nodes.length - 1];
  return { node: last, offset: last.data.length };
}

/** Marks every place `query` turns up in this section; `current` ({s, nth}) gets the solid
 *  colour. Returns the number of hits. */
export function setHits(query: string | null, current: HitPosition | null = null): number {
  const reg = registry();
  const q = (query || '').toLowerCase();
  if (!q) {
    hits = null;
    if (reg) {
      reg.delete('yy-hit');
      reg.delete('yy-hit-now');
    }
    return 0;
  }
  if (!hits || hits.query !== q) {
    hits = findHits(q);
    if (hits.regular) reg?.set('yy-hit', hits.regular);
  } else if (hits.current?.s === current?.s && hits.current?.nth === current?.nth) {
    return hits.count;
  }
  if (reg && Highlight && hits.regular) {
    const prev = hits.current && hits.bySentence[hits.current.s]?.[hits.current.nth];
    const next = current && hits.bySentence[current.s]?.[current.nth];
    if (prev) hits.regular.add(prev);
    if (next) hits.regular.delete(next);
    reg.set('yy-hit-now', next ? new Highlight(next) : new Highlight());
  }
  hits.current = current && { s: current.s, nth: current.nth };
  return hits.count;
}

/** 书伴's 出处: the cited sentence or exact span washed in the accent and "出处" in the margin
 *  beside its first line, or nothing. */
let source: number | null = null;
let sourceSpan: { start: Point; end: Point } | null = null;
let fromEl: HTMLElement | null = null;

export function setSource(s: number | null): void {
  sourceSpan = null;
  source = s == null || s < 0 || s >= state.sentenceCount ? null : s;
  const reg = registry();
  if (reg && Highlight) {
    const r = source == null ? null : rangeOf({ s: source, o: 0 }, { s: source, o: sentenceText(source).length });
    if (r) reg.set('yy-source', new Highlight(r));
    else reg.delete('yy-source');
  }
  placeSource();
}

export function setSourceSpan(start: Point | null, end: Point | null): void {
  if (!start || !end || !before(start, end) || start.s < 0 || start.s >= state.sentenceCount) {
    sourceSpan = null;
    source = null;
    registry()?.delete('yy-source');
    placeSource();
    return;
  }
  source = start.s;
  sourceSpan = { start: { s: start.s, o: start.o }, end: { s: end.s, o: end.o } };
  const reg = registry();
  if (reg && Highlight) {
    const r = rangeOf(sourceSpan.start, sourceSpan.end) || rangeOf({ s: start.s, o: 0 }, { s: start.s, o: sentenceText(start.s).length });
    if (r) reg.set('yy-source', new Highlight(r));
    else reg.delete('yy-source');
  }
  placeSource();
}

/** Puts the margin label back beside the sentence or exact span; called again after every relayout. */
export function placeSource(): void {
  let box: DOMRect | null = null;
  if (sourceSpan) {
    const r = rangeOf(sourceSpan.start, sourceSpan.end);
    if (r) {
      const rs = r.getClientRects();
      for (let k = 0; k < rs.length; k++) {
        if (rs[k].width > 0) {
          box = rs[k];
          break;
        }
      }
    }
  }
  if (!box && source != null) box = firstBox(source);
  if (!box) {
    if (fromEl) {
      fromEl.style.display = 'none';
      fromEl.setAttribute('aria-hidden', 'true');
    }
    return;
  }
  if (!fromEl) {
    fromEl = document.createElement('yy-from');
    fromEl.setAttribute('role', 'status');
    document.documentElement.appendChild(fromEl);
  }
  const ui = document.documentElement.getAttribute('data-yy-ui');
  const label = ui === 'en' ? 'Source' : ui === 'zh-Hant' ? '出處' : '出处';
  fromEl.textContent = label;
  fromEl.setAttribute(
    'aria-label',
    ui === 'en' ? 'Book Companion cited source' : ui === 'zh-Hant' ? '書伴原文出處' : '书伴原文出处',
  );
  fromEl.setAttribute('aria-hidden', 'false');
  const root = getComputedStyle(document.documentElement);
  if (vertical()) {
    fromEl.style.display = '';
    fromEl.style.left = box.left + window.pageXOffset + box.width / 2 + 'px';
    fromEl.style.top = Math.max(window.pageYOffset + 12, box.top + window.pageYOffset - 10) + 'px';
    return;
  }
  const m = (parseFloat(root.getPropertyValue('--yy-margin')) || 24) + (parseFloat(root.getPropertyValue('--yy-margin-shift')) || 0);
  const x = box.left + window.pageXOffset;
  let left = m;
  if (document.documentElement.getAttribute('data-yy-mode') !== 'scrolled' && state.W > 0) {
    const cols = Math.max(1, parseInt(root.getPropertyValue('--yy-cols'), 10) || 1);
    const pitch = state.W / cols;
    left = Math.floor(x / pitch) * pitch + m;
  }
  fromEl.style.display = '';
  const cachedW = fromEl.dataset.yyWLabel === label ? Number(fromEl.dataset.yyW) : 0;
  const w = cachedW > 0 ? cachedW : fromEl.offsetWidth || 34;
  if (cachedW <= 0 && w > 0) {
    fromEl.dataset.yyWLabel = label;
    fromEl.dataset.yyW = String(w);
  }
  // Only where the margin has room for the badge, 5px text gap and 2px outer clearance.
  if (m < w + 7) {
    fromEl.style.display = 'none';
    return;
  }
  fromEl.style.left = Math.max(left - m + w + 2, left - 5) + 'px';
  fromEl.style.top = box.top + window.pageYOffset + box.height / 2 + 'px';
}

function firstBox(s: number): DOMRect | null {
  for (const f of fragmentsOf(s)) {
    const rs = f.getClientRects();
    for (let k = 0; k < rs.length; k++) if (rs[k].width > 0) return rs[k];
  }
  return null;
}

// ---------- selection ----------

let posted = false;
let timer = 0;
let lastPointerType = '';
let selectionEl: HTMLElement | null = null;

export function hasTouchSelection(): boolean {
  return touchSelection !== null;
}

function placeTouchSelection(boxes: Box[]): void {
  if (!selectionEl && boxes.length) {
    selectionEl = document.createElement('yy-selection');
    selectionEl.setAttribute('aria-hidden', 'true');
    document.documentElement.appendChild(selectionEl);
  }
  if (!selectionEl) return;
  const fills = document.createDocumentFragment();
  const dx = window.pageXOffset;
  const dy = window.pageYOffset;
  for (const b of boxes) {
    const fill = document.createElement('i');
    fill.style.cssText = `left:${b.left + dx}px;top:${b.top + dy}px;width:${b.right - b.left}px;height:${b.bottom - b.top}px`;
    fills.appendChild(fill);
  }
  selectionEl.textContent = '';
  selectionEl.appendChild(fills);
}

function activeSelection(sel: Selection | null): { r: Range; start: Point; end: Point; text: string } | null {
  const r = touchSelection
    ? rangeOf(touchSelection.start, touchSelection.end)
    : sel && sel.rangeCount && !sel.isCollapsed ? sel.getRangeAt(0) : null;
  if (!r) return null;
  const start = touchSelection?.start || pointOf(r.startContainer, r.startOffset, true);
  const end = touchSelection?.end || pointOf(r.endContainer, r.endOffset, false);
  if (!start || !end || !before(start, end)) return null;
  const text = textBetween(start, end);
  if (!text.trim()) return null;
  return { r, start, end, text };
}

function postSelection(): void {
  clearTimeout(timer);
  timer = 0;
  if (activeDrag) return;
  const sel = window.getSelection ? window.getSelection() : null;
  const current = activeSelection(sel);
  if (!current) {
    if (posted) post({ type: 'selection', start: null, end: null, text: null, rect: null });
    posted = false;
    return;
  }
  const { r, start, end, text } = current;
  // The selection's lines on this page; the card goes above the first of them.
  const boxes = Array.prototype.filter.call(
    r.getClientRects(),
    (b: DOMRect) => b.width > 0 && b.height > 0 && b.right > 0 && b.left < window.innerWidth && b.bottom > 0 && b.top < window.innerHeight,
  ) as DOMRect[];
  if (!boxes.length) return;
  let left = Infinity;
  let right = -Infinity;
  let top = Infinity;
  let bottom = -Infinity;
  for (const b of boxes) {
    left = Math.min(left, b.left);
    right = Math.max(right, b.right);
    top = Math.min(top, b.top);
    bottom = Math.max(bottom, b.bottom);
  }
  // The system creates the initial selection, but its handles live outside the DOM. Use the
  // reader's handles in mobile pagination so a single drag can survive a page turn.
  if (!touchSelection && lastPointerType === 'touch' && mode() === 'paginated' && paging() === 'native') {
    touchSelection = { start, end };
    sel?.removeAllRanges();
    placeHandles();
  }
  posted = true;
  focusPoint?.(start);
  post({
    type: 'selection',
    start,
    end,
    text,
    rect: { x: Math.round(left), y: Math.round(top), width: Math.round(right - left), height: Math.round(bottom - top) },
  });
}

function schedule(delay: number): void {
  if (timer) clearTimeout(timer);
  timer = window.setTimeout(postSelection, delay);
}

let pressing = false;
let focusPoint: ((p: Point) => void) | null = null;

export function initSelection(turn: (page: number) => void, onFocus?: (p: Point) => void): void {
  turnForHandle = turn;
  focusPoint = onFocus ?? null;
  // While the mouse is down the selection is still being dragged out: report it once released.
  // Touch long-press selection is managed natively and may not deliver pointerup/pointercancel
  // to the DOM on WebKit, so do not block selectionchange for touch pointers.
  document.addEventListener(
    'pointerdown',
    (e: PointerEvent) => {
      if (!e.isPrimary || isHandleEvent(e.target)) return;
      lastPointerType = e.pointerType;
      if (e.pointerType === 'mouse') pressing = true;
      if (touchSelection) {
        touchSelection = null;
        placeHandles();
        schedule(0);
      }
    },
    true,
  );
  const released = (): void => {
    if (isHandleEvent(null)) {
      pressing = false;
      return;
    }
    pressing = false;
    schedule(30);
  };
  document.addEventListener('pointerup', released, true);
  // Android ends a long press that starts a selection with pointercancel, not pointerup.
  document.addEventListener('pointercancel', released, true);
  window.addEventListener('blur', () => {
    pressing = false;
    finishHandleDrag();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) {
      pressing = false;
      finishHandleDrag();
    }
  });
  document.addEventListener('selectionchange', () => {
    if (!pressing && !touchSelection) schedule(250);
  });
  // Native copy (Cmd+C / Ctrl+C) can still pull in `<rt>`/`<rp>` or `.yy-noteref` text in some
  // engines (or in rich HTML paste) even when `user-select: none` is set; rewrite plain text from
  // the clean sentence range whenever the selection spans skipped elements or differs from raw.
  document.addEventListener('copy', (e: ClipboardEvent) => {
    if (!e.clipboardData) return;
    if (!touchSelection && document.documentElement.dataset.yyTrMode === 'only') return;
    const sel = window.getSelection ? window.getSelection() : null;
    const current = activeSelection(sel);
    if (!current) return;
    const raw = touchSelection ? null : sel?.toString() ?? null;
    if (raw === null || raw !== current.text || containsSkipped(current.r)) {
      e.clipboardData.setData('text/plain', current.text);
      e.preventDefault();
    }
  });
}

function containsSkipped(r: Range): boolean {
  const anc = r.commonAncestorContainer;
  if (anc.nodeType === 3) return false;
  const w = document.createTreeWalker(anc, NodeFilter.SHOW_ELEMENT, null);
  for (let el = w.nextNode() as Element | null; el; el = w.nextNode() as Element | null) {
    if (isSkippedTextElement(el) && r.intersectsNode(el)) return true;
  }
  return false;
}

export function clearSelection(): void {
  if (touchSelection) {
    touchSelection = null;
    finishHandleDrag();
    placeHandles();
  }
  const sel = window.getSelection ? window.getSelection() : null;
  if (sel) sel.removeAllRanges();
  posted = false;
}

/** Selects from `start` to `end` (a mark tapped, to show what the card is about). */
export function select(start: Point, end: Point): void {
  const r = rangeOf(start, end);
  const sel = window.getSelection ? window.getSelection() : null;
  if (!r || !sel) return;
  if (touchSelection) clearSelection();
  sel.removeAllRanges();
  sel.addRange(r);
}

/** Where a mark is drawn on this page, for placing a card by it. */
export function markRect(id: string): { x: number; y: number; width: number; height: number } | null {
  const m = marks.filter((x) => x.id === id)[0];
  const r = m ? rangeOf(m.start, m.end) : null;
  if (!r) return null;
  const boxes = Array.prototype.filter.call(
    r.getClientRects(),
    (b: DOMRect) => b.width > 0 && b.height > 0 && b.right > 0 && b.left < window.innerWidth && b.bottom > 0 && b.top < window.innerHeight,
  ) as DOMRect[];
  if (!boxes.length) return null;
  const b = boxes[0];
  return { x: Math.round(b.left), y: Math.round(b.top), width: Math.round(b.width), height: Math.round(b.height) };
}
