// Taps (contract §5 `tap`). Only real taps are reported: no movement beyond a small slop, no long
// press, no scroll in between, and no text selection at either end, so selecting text, dragging
// and swiping pages never produce one. Nothing here calls preventDefault on pointer events, so
// the engines' own selection gestures keep working.

import { bubbleHit } from './bubbles';
import { summaryHit } from './summary';
import { post, Link } from './bridge';
import { caretAt, sentenceOf } from './layout';
import { markAt, markStart, pointOf, isHandleEvent, hasTouchSelection } from './marks';
import { translatesOnDoubleTap, wordAt } from './foreign';
import { imageAt, rasterizeInlineSvg } from './images';

interface Down {
  id: number;
  x: number;
  y: number;
  t: number;
  sx: number;
  sy: number;
  table: HTMLElement | null;
  tsx: number;
  tsy: number;
  type: string;
  moved: boolean;
}

const LONG_PRESS_MS = 500;
// A mouse tap waits this long so a double click (word selection) does not also count as a tap.
const DOUBLE_CLICK_MS = 280;
const DOUBLE_CLICK_DIST_MOUSE = 12;
const DOUBLE_CLICK_DIST_TOUCH = 28;

interface PendingTap {
  timer: number;
  x: number;
  y: number;
  type: string;
}

let content: HTMLElement;
let down: Down | null = null;
let pending: PendingTap | null = null;
let lastStepTap: { sentence: number; x: number; y: number; at: number } | null = null;
let isScrollAnimating: () => boolean = () => false;
const wiredTables = new WeakSet<HTMLElement>();

const now = (): number => (window.performance && performance.now ? performance.now() : Date.now());

/** Attaches non-passive wheel handlers ONLY to actually-scrollable Markdown table wrappers so
 *  normal books (and non-table areas) keep full compositor-thread scrolling. */
export function syncTableWheelListeners(rootEl: HTMLElement): void {
  const wraps = rootEl.querySelectorAll('.yy-md-table-x, .yy-md-table-scroll');
  for (let i = 0; i < wraps.length; i++) {
    const wrap = wraps[i] as HTMLElement;
    if (wiredTables.has(wrap)) continue;
    wiredTables.add(wrap);
    wrap.addEventListener('wheel', onWheel, { passive: false });
  }
}

function scrollableTableOf(el: EventTarget | null): HTMLElement | null {
  if (!el || !(el instanceof Element)) return null;
  const wrap = el.closest('.yy-md-table-x, .yy-md-table-scroll') as HTMLElement | null;
  if (!wrap) return null;
  if (wrap.scrollWidth > wrap.clientWidth + 1 || wrap.scrollHeight > wrap.clientHeight + 1) return wrap;
  return null;
}

/** Whether a scrollable Markdown table at viewport point (x, y) can consume a horizontal drag/wheel
 *  of `dx` (positive = scroll right / swipe left; 0 = any horizontal scrollability). */
export function canScrollTableAt(x: number, y: number, dx = 0): boolean {
  const el = document.elementFromPoint(x, y);
  const wrap = scrollableTableOf(el);
  if (!wrap) return false;
  const maxX = wrap.scrollWidth - wrap.clientWidth;
  if (maxX <= 1) return false;
  if (dx > 0) return wrap.scrollLeft < maxX - 1;
  if (dx < 0) return wrap.scrollLeft > 1;
  return true;
}

function onWheel(e: WheelEvent): void {
  const wrap = scrollableTableOf(e.target);
  if (!wrap) return;
  const absX = Math.abs(e.deltaX);
  const absY = Math.abs(e.deltaY);
  if (absX > absY && absX > 0) {
    const maxX = wrap.scrollWidth - wrap.clientWidth;
    if (maxX > 1) {
      const canConsume = (e.deltaX > 0 && wrap.scrollLeft < maxX - 1) || (e.deltaX < 0 && wrap.scrollLeft > 1);
      if (canConsume) {
        wrap.scrollLeft = Math.max(0, Math.min(maxX, wrap.scrollLeft + e.deltaX));
        e.preventDefault();
        e.stopPropagation();
      }
    }
  } else if (absY > 0 && wrap.classList.contains('yy-md-table-scroll')) {
    const maxY = wrap.scrollHeight - wrap.clientHeight;
    if (maxY > 1) {
      const canConsume = (e.deltaY > 0 && wrap.scrollTop < maxY - 1) || (e.deltaY < 0 && wrap.scrollTop > 1);
      if (canConsume) {
        wrap.scrollTop = Math.max(0, Math.min(maxY, wrap.scrollTop + e.deltaY));
        e.preventDefault();
        e.stopPropagation();
      }
    }
  }
}

function hasSelection(): boolean {
  if (hasTouchSelection()) return true;
  const s = window.getSelection ? window.getSelection() : null;
  return !!s && !s.isCollapsed && s.toString().length > 0;
}

function linkOf(el: Element | null): Link | null {
  const a = el && el.closest ? el.closest('a') : null;
  if (!a) return null;
  const target = a.getAttribute('data-yy-target');
  if (target != null) {
    if (!a.classList.contains('yy-noteref')) return { target };
    return { target, note: { label: (a.textContent || '').trim(), before: wordsBefore(a) } };
  }
  const ext = a.getAttribute('data-yy-external');
  if (ext != null) return { external: ext };
  return null;
}

/** The words before a note marker back to the last punctuation in its paragraph, at most 16
 *  characters: "都是当街一个曲尺形的大柜台¹" → "都是当街一个曲尺形的大柜台". */
function wordsBefore(a: Element): string {
  const block = a.closest('p, li, div, blockquote, td, h1, h2, h3, h4, h5, h6');
  if (!block) return '';
  const range = document.createRange();
  range.setStart(block, 0);
  range.setEndBefore(a.closest('sup') || a);
  const frag = range.cloneContents();
  frag.querySelectorAll('rt, rp, .yy-noteref').forEach((n) => n.remove());
  const text = (frag.textContent || '').replace(/\s+/g, ' ').replace(/ $/, '');
  const cut = Math.max(...['，', '。', '；', '：', '！', '？', '、', ',', '.', ';', ':', '!', '?', '“', '”', '"'].map((p) => text.lastIndexOf(p)));
  const words = text.slice(cut + 1).trim();
  return words.length > 16 ? '…' + words.slice(-16) : words;
}

function caretNode(x: number, y: number): Node | null {
  return caretAt(x, y)?.node ?? null;
}

/** Sentence under the point. Taps between the lines or on the indent of a paragraph resolve to
 *  the nearest sentence of that paragraph; taps in the margins resolve to null. */
function sentenceAt(target: Element | null, x: number, y: number): number | null {
  const direct = sentenceOf(target);
  if (direct != null) return direct;
  if (!target || target === content || !content.contains(target)) return null;
  const n = caretNode(x, y);
  const el = n ? (n.nodeType === 1 ? (n as Element) : n.parentElement) : null;
  if (!el || !target.contains(el)) return null;
  return sentenceOf(el);
}

function onDown(e: PointerEvent): void {
  if (isHandleEvent(e.target)) {
    down = null;
    return;
  }
  if (!e.isPrimary) {
    // A second finger: a pinch or two-finger gesture, not a tap.
    down = null;
    if (pending != null) {
      clearTimeout(pending.timer);
      pending = null;
    }
    lastStepTap = null;
    return;
  }
  // A fresh primary press replaces any stale `down` whose pointerup/pointercancel was
  // swallowed by the host scroll view or native gesture, instead of dropping this tap.
  down = null;
  const previous = lastStepTap;
  lastStepTap = null;
  if (previous && e.button === 0 && e.pointerType === 'mouse' && now() - previous.at <= DOUBLE_CLICK_MS &&
      document.documentElement.getAttribute('data-yy-step') === '1' &&
      Math.hypot(previous.x - e.clientX, previous.y - e.clientY) <= 6) {
    const target = e.target as Element | null;
    if (!linkOf(target) && !bubbleHit(target) && sentenceAt(target, e.clientX, e.clientY) === previous.sentence) {
      post({ type: 'doubleTap', sentence: previous.sentence, x: Math.round(e.clientX), y: Math.round(e.clientY) });
      return;
    }
  }
  if (pending != null) {
    const prev = pending;
    clearTimeout(prev.timer);
    pending = null;
    const maxDist = prev.type === 'mouse' ? DOUBLE_CLICK_DIST_MOUSE : DOUBLE_CLICK_DIST_TOUCH;
    if (e.button === 0 && Math.hypot(e.clientX - prev.x, e.clientY - prev.y) <= maxDist) {
      // Second press of a double click: drop the first tap. In a book read in another language
      // a double click translates the sentence (双击一句只翻这一句).
      const target = e.target as Element | null;
      if (summaryHit(target).inside) return;
      post({ type: 'doubleTap', sentence: sentenceAt(target, e.clientX, e.clientY), x: Math.round(e.clientX), y: Math.round(e.clientY) });
      return;
    }
  }
  if (e.button > 0 || hasSelection()) return;
  const table = scrollableTableOf(e.target);
  down = {
    id: e.pointerId,
    x: e.clientX,
    y: e.clientY,
    t: now(),
    sx: window.pageXOffset,
    sy: window.pageYOffset,
    table,
    tsx: table ? table.scrollLeft : 0,
    tsy: table ? table.scrollTop : 0,
    type: e.pointerType || 'mouse',
    moved: false,
  };
}

function slop(d: Down): number {
  return d.type === 'mouse' ? 6 : 18;
}

function onMove(e: PointerEvent): void {
  const d = down;
  if (!d || e.pointerId !== d.id || d.moved) return;
  if (Math.abs(e.clientX - d.x) > slop(d) || Math.abs(e.clientY - d.y) > slop(d)) d.moved = true;
}

function onUp(e: PointerEvent): void {
  if (isHandleEvent(e.target)) {
    down = null;
    return;
  }
  const d = down;
  down = null;
  if (!d || e.pointerId !== d.id) return;
  if (d.moved || now() - d.t > LONG_PRESS_MS || hasSelection()) return;
  if (Math.abs(e.clientX - d.x) > slop(d) || Math.abs(e.clientY - d.y) > slop(d)) return;
  // The page moved under the finger (a swipe the scroll view took over) unless it was our own
  // smooth page turn still running from an earlier tap. On Android paginated WebViews, native
  // ReaderPager owns horizontal swipes and cancels WebView touches when dragging; async scrollTo
  // updates from an interrupted page turn can change pageXOffset between pointerdown and pointerup.
  const root = document.documentElement;
  const androidPaged = root.getAttribute('data-yy-android') === '1' && root.getAttribute('data-yy-mode') !== 'scrolled';
  const movedX = !androidPaged && Math.abs(window.pageXOffset - d.sx) > 4;
  const movedY = Math.abs(window.pageYOffset - d.sy) > 4;
  const tableMoved = !!d.table && (Math.abs(d.table.scrollLeft - d.tsx) > 2 || Math.abs(d.table.scrollTop - d.tsy) > 2);
  if (tableMoved || ((movedX || movedY) && !isScrollAnimating())) return;

  const target = e.target as Element | null;
  const sumHit = summaryHit(target);
  if (sumHit.inside) {
    if (sumHit.action) {
      const sec = parseInt(content.getAttribute('data-section') || '0', 10) || 0;
      post({ type: 'chapterSummary', section: sec, action: sumHit.action });
    }
    return;
  }
  const hit = bubbleHit(target);
  if (hit) {
    const bq = target?.closest?.('.yy-bq') as HTMLElement | null;
    const rect = bq?.getBoundingClientRect();
    const anchorX = rect ? Math.round(rect.left + 16) : Math.round(e.clientX);
    const anchorY = rect && rect.height <= 240 ? Math.round(rect.bottom) : Math.round(e.clientY + 24);
    post({ type: 'bubble', line: hit.line, choice: hit.choice, x: anchorX, y: anchorY });
    return;
  }
  const link = linkOf(target);
  const imageMatch = link ? null : imageAt(target, content);
  const image = imageMatch ? imageMatch.hit : null;
  const msg = {
    type: 'tap' as const,
    x: Math.round(e.clientX),
    y: Math.round(e.clientY),
    width: window.innerWidth,
    height: window.innerHeight,
    sentence: link ? sentenceOf(target) : sentenceAt(target, e.clientX, e.clientY),
    link,
    mark: link || image ? null : markAt(e.clientX, e.clientY),
    word: link || image ? null : wordAt(e.clientX, e.clientY),
    image,
  };
  if (imageMatch?.asyncSvg) {
    void rasterizeInlineSvg(imageMatch.asyncSvg, imageMatch.hit).then((resolved) => {
      if (!hasSelection()) {
        post({ ...msg, image: resolved });
      }
    });
    return;
  }
  // Match ReaderModel's pause target using the same rounded coordinates sent to native.
  // A running session owns this tap even on a foreign word or in step-by-sentence mode.
  const pauseAutoPage = root.hasAttribute('data-yy-auto-page') && msg.mark == null &&
    msg.width > 0 && msg.height > 0 &&
    msg.x >= msg.width * 0.3 && msg.x <= msg.width * 0.7 &&
    msg.y >= msg.height * 0.3 && msg.y <= msg.height * 0.7;
  const canDoubleTap = !link && !image && !pauseAutoPage;

  // Touch taps fire at once unless foreign-language lookup is active AND the tap actually hit
  // a word or sentence element (so tapping empty margin/line-tail turn zones in English books
  // turns pages with 0ms lag instead of waiting DOUBLE_CLICK_MS). In step-by-sentence read-aloud
  // mode (`data-yy-step="1"`), mouse clicks on sentences also fire immediately (0ms).
  const stepImmediate =
    root.getAttribute('data-yy-step') === '1' && d.type === 'mouse' && !translatesOnDoubleTap();
  const deferTouchForeign = translatesOnDoubleTap() && (msg.word != null || sentenceOf(target) != null);
  if (canDoubleTap && msg.sentence != null && stepImmediate) {
    notifyTapFocus(msg);
    post(msg);
    lastStepTap = { sentence: msg.sentence, x: e.clientX, y: e.clientY, at: now() };
  } else if (canDoubleTap && msg.sentence != null && (d.type === 'mouse' || deferTouchForeign)) {
    const timer = window.setTimeout(() => {
      pending = null;
      if (!hasSelection()) {
        notifyTapFocus(msg);
        post(msg);
      }
    }, DOUBLE_CLICK_MS);
    pending = { timer, x: e.clientX, y: e.clientY, type: d.type };
  } else {
    notifyTapFocus(msg);
    post(msg);
  }
}

let onInteract: ((s: number, o?: number) => void) | null = null;

function notifyTapFocus(msg: { sentence: number | null; mark: string | null; word: { start: { s: number; o: number } } | null }): void {
  if (!onInteract) return;
  if (msg.word) {
    onInteract(msg.word.start.s, msg.word.start.o);
  } else if (msg.mark) {
    const pt = markStart(msg.mark);
    if (pt) onInteract(pt.s, pt.o);
    else if (msg.sentence != null) onInteract(msg.sentence, 0);
  }
}

function onCancel(e: PointerEvent): void {
  if (down && e.pointerId === down.id) down = null;
}

function stopLink(e: Event): void {
  const t = e.target as Element | null;
  // Links never navigate inside the WebView; native decides what a link tap does.
  if (t && t.closest && t.closest('a')) e.preventDefault();
}

/** Where a right-click landed: the sentence, character offset, highlight id, and foreign word under the cursor. */
function onContext(e: MouseEvent): void {
  const c = caretAt(e.clientX, e.clientY);
  const p = c ? pointOf(c.node, c.offset, true) : null;
  const t = e.target as Element | null;
  const sentence = p ? p.s : sentenceOf(t);
  const offset = p ? p.o : null;
  if (sentence != null) onInteract?.(sentence, offset ?? 0);
  post({
    type: 'context',
    sentence,
    offset,
    x: e.clientX,
    y: e.clientY,
    mark: markAt(e.clientX, e.clientY),
    word: wordAt(e.clientX, e.clientY),
  });
}

export function initTaps(c: HTMLElement, animating: () => boolean, interact?: (s: number, o?: number) => void): void {
  content = c;
  isScrollAnimating = animating;
  onInteract = interact ?? null;
  document.addEventListener('pointerdown', onDown, true);
  document.addEventListener('pointermove', onMove, true);
  document.addEventListener('pointerup', onUp, true);
  document.addEventListener('pointercancel', onCancel, true);
  document.addEventListener('click', stopLink, true);
  document.addEventListener('auxclick', stopLink, true);
  // A drag (of a link, a picture or selected text) is never a tap.
  document.addEventListener('dragstart', () => (down = null), true);
  window.addEventListener('blur', () => (down = null));
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) down = null;
  });
  document.addEventListener('contextmenu', onContext, true);
}
