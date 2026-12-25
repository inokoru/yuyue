// 语阅 reader: runs inside the section document (contract §2), exposes window.yy (§4) and posts
// messages to native (§5).

import { post, log, Geometry, VisibleSpan } from './bridge';
import * as L from './layout';
import { classify, fitInlineGlyphs } from './typography';
import { fitFontWeight } from './weight';
import * as ink from './ink';
import { applyToRoot, applyToRootDetailed, currentSettings, mightChangeLayout, normalizeRoot, Settings } from './settings';
import { initTaps, canScrollTableAt } from './taps';
import { fitCompression } from './compress';
import * as marks from './marks';
import * as colors from './colors';
import * as foreign from './foreign';
import * as bubbles from './bubbles';
import * as summary from './summary';
import * as continuous from './continuous';
import { computeVisibleSpans } from './visible';

// Kept outside the book so it never changes column flow, annotation offsets or hit testing.
function showSpacingGuide(edge: string | null | undefined): void {
  document.getElementById('yy-spacing-guide')?.remove();
  if (!edge) return;
  const guide = document.createElement('div');
  guide.id = 'yy-spacing-guide';
  guide.setAttribute('aria-hidden', 'true');
  guide.style.cssText = 'position:fixed;inset:0;pointer-events:none;z-index:2147483646;contain:strict';
  if (edge === 'line' || edge === 'gap') {
    // Sample only visible blocks, after pagination has restored the anchor. Never scan
    // the full chapter on slider movement.
    document.documentElement.appendChild(guide);
    requestAnimationFrame(() => {
      if (!guide.isConnected) return;
      const vertical = L.vertical();
      const visited = new Set<Element>();
      const x = innerWidth / (2 * Math.max(1, Number(getComputedStyle(document.documentElement).getPropertyValue('--yy-cols')) || 1));
      for (let i = 1; i < 16; i++) {
        const pos = i / 16;
        const el = document.elementFromPoint(vertical ? innerWidth * pos : x, vertical ? innerHeight / 2 : innerHeight * pos)?.closest('.yy-m, p');
        if (!el || visited.has(el)) continue;
        visited.add(el);
        const style = getComputedStyle(el);
        const line = parseFloat(style.lineHeight);
        const gap = edge === 'line' ? line - parseFloat(style.fontSize) : parseFloat(vertical ? style.marginLeft : style.marginBottom);
        if (!(gap > 0)) continue;
        const rects = el.getClientRects();
        for (let j = 0; j < rects.length; j++) {
          const rect = rects[j];
          if (rect.right <= 0 || rect.left >= innerWidth || rect.bottom <= 0 || rect.top >= innerHeight) continue;
          if (edge === 'gap' && j !== rects.length - 1) continue;
          if (edge === 'line' && (vertical ? rect.width : rect.height) < line * 1.5) continue;
          const bar = document.createElement('div');
          const offset = line - gap / 2;
          const left = vertical ? (edge === 'line' ? rect.right - offset - gap : rect.left - gap) : rect.left;
          const top = vertical ? rect.top : (edge === 'line' ? rect.top + offset : rect.bottom);
          if (left < 0 || top < 0 || left >= innerWidth || top >= innerHeight) continue;
          Object.assign(bar.style, {
            position: 'absolute', background: 'rgba(92,145,195,.17)', borderRadius: '3px',
            left: left + 'px', top: top + 'px',
            width: (vertical ? gap : rect.width) + 'px', height: (vertical ? rect.height : gap) + 'px',
          });
          guide.appendChild(bar);
          if (edge === 'line') return;
        }
      }
    });
    return;
  }
  const edges = edge === 'side' ? ['left', 'right'] : edge === 'both' ? ['top', 'bottom'] : [edge];
  for (const side of edges) {
    if (!['left', 'right', 'top', 'bottom'].includes(side)) continue;
    const bar = document.createElement('div');
    const horizontal = side === 'left' || side === 'right';
    const opposite = side === 'top' ? 'bottom' : side === 'bottom' ? 'top' : side === 'left' ? 'right' : 'left';
    bar.style.cssText = 'position:absolute;box-sizing:border-box;background:rgba(92,145,195,.17);' +
      (horizontal ? 'top:0;bottom:0;width:' : 'left:0;right:0;height:') + 'var(--yy-' + side + ');' +
      side + ':0;border-' + opposite + ':1px dashed #7294b3';
    guide.appendChild(bar);
  }
  if (guide.childElementCount) document.documentElement.appendChild(guide);
}

const VERSION = '0.1.0';

const root = document.documentElement;
const content = (document.getElementById('yy-content') || document.body) as HTMLElement;
const section = parseInt(content.getAttribute('data-section') || '0', 10) || 0;

let ready = false;
let bootStarted = false;
let bootRetry: (() => void) | null = null;
let lastGeometry = '';
let layoutGeneration = 0;
let lastVisibleKey = '';
let lastConfirmedVisibleKey = '';
let cachedVisible: { gen: number; x: number; y: number; spans: VisibleSpan[] } | null = null;
let dwellTimer = 0;

function dwellThresholdMs(): number {
  const custom = (window as unknown as { __yyDwellMs?: number }).__yyDwellMs;
  return typeof custom === 'number' && custom >= 0 ? custom : 1000;
}

function cancelDwellTimer(): void {
  if (dwellTimer) {
    clearTimeout(dwellTimer);
    dwellTimer = 0;
  }
}

function scheduleDwellConfirm(gen: number): void {
  cancelDwellTimer();
  if (!ready || continuous.isPreview || document.visibilityState === 'hidden') return;
  dwellTimer = window.setTimeout(() => {
    dwellTimer = 0;
    if (!ready || continuous.isPreview || document.visibilityState === 'hidden') return;
    if (gen !== layoutGeneration) return;
    const x = window.pageXOffset;
    const y = window.pageYOffset;
    const canReuse =
      cachedVisible != null &&
      cachedVisible.gen === gen &&
      Math.abs(cachedVisible.x - x) < 0.5 &&
      Math.abs(cachedVisible.y - y) < 0.5 &&
      !document.querySelector('[data-yy-occluded="1"]');
    const spans = canReuse ? cachedVisible!.spans : computeVisibleSpans(content);
    if (!spans.length) return;
    const key = layoutGeneration + '|' + JSON.stringify(spans);
    if (key === lastConfirmedVisibleKey) return;
    lastConfirmedVisibleKey = key;
    post({ type: 'visibleTextRanges', section, layoutGeneration, spans, confirmed: true });
  }, dwellThresholdMs());
}

// Reading position kept across relayouts. For programmatic page turns, keep the destination
// offset and resolve its text anchor only when needed. Reuse the resolved anchor across
// subsequent relayouts so font-size steps and resize events do not drift across the text.
let lastAnchor: L.Anchor | null = null;
let settled = { x: 0, y: 0 };
// True while the reader is parked at the very start of the section (Page 0 / scrollY == start)
// without having navigated to a deeper page/sentence. Prevents a late-loading opening cover image
// from pushing sentence 0 to Page 1 and making relayout jump past the cover ("flash then disappear").
let pinnedToStart = true;

function isAtStart(): boolean {
  if (L.mode() === 'paginated') {
    return L.vertical() ? window.pageYOffset <= 1 : window.pageXOffset <= 1;
  }
  return window.pageYOffset <= continuous.start() + 1;
}

function geometry(): Geometry {
  const s = L.state;
  return {
    section,
    pageCount: s.pageCount,
    pageWidth: s.W,
    pageHeight: s.H,
    sentencePages: s.sentencePages.slice(),
    pageFirstSentence: s.pageFirstSentence.slice(),
    layoutGeneration,
  };
}

function postVisibleTextRanges(force = false): void {
  if (!ready || continuous.isPreview) return;
  const spans = computeVisibleSpans(content);
  cachedVisible = { gen: layoutGeneration, x: window.pageXOffset, y: window.pageYOffset, spans };
  const key = layoutGeneration + '|' + JSON.stringify(spans);
  if (!force && key === lastVisibleKey) return;
  lastVisibleKey = key;
  post({ type: 'visibleTextRanges', section, layoutGeneration, spans, confirmed: false });
  scheduleDwellConfirm(layoutGeneration);
}

function anchorNow(): L.Anchor | null {
  if (lastAnchor && document.contains(lastAnchor.node)) return lastAnchor;
  if (ready && L.mode() === 'paginated') {
    const p = L.vertical()
      ? (L.state.H > 0 ? Math.round(settled.y / L.state.H) : 0)
      : (L.state.W > 0 ? Math.round(settled.x / L.state.W) : 0);
    return L.captureAnchor(p);
  }
  return L.captureAnchor();
}

/** Re-pins the paginated relayout anchor to a sentence the reader actively interacted with on the
 *  current page (text selection, highlight edit, mark/word tap, context menu), so entering
 *  fullscreen or resizing keeps that text on screen instead of snapping to an older sticky anchor
 *  elsewhere on the spread. */
function pinInteractionAnchor(s: number | null | undefined, offset = 0): void {
  if (!ready || L.mode() !== 'paginated' || s == null || s < 0) return;
  const a = L.pointAnchor(s, offset);
  if (!a) return;
  const p = L.pageOfAnchor(a);
  if (p < 0 || p !== L.logicalPage()) return;
  lastAnchor = a;
  if (pendingTimer) pendingAnchor = a;
}

/** Everything that depends on the fonts and the viewport, then the page geometry. */
function measure(): boolean {
  if (!L.hasUsableViewport()) return false;
  fitFontWeight(content);
  fitCompression(content);
  return L.measure();
}

function relayout(anchor: L.Anchor | null, always: boolean, keepAtStart = false): void {
  if (!L.hasUsableViewport()) return;
  cancelPending();
  const t0 = performance.now();
  if (!measure()) return;
  if (L.mode() === 'scrolled') continuous.suppressCrossing();
  if (keepAtStart && pinnedToStart) {
    if (L.mode() === 'paginated') L.scrollToPage(0, false);
    else window.scrollTo(0, continuous.start());
    lastAnchor = null;
  } else {
    L.restoreAnchor(anchor);
    lastAnchor = anchor;
  }
  settled = { x: window.pageXOffset, y: window.pageYOffset };
  L.clearTarget();
  continuous.onResize();
  ink.refresh();
  marks.placeSource();
  colors.placeFills();
  marks.placeFills();
  marks.placeHandles();
  foreign.drawGlosses();
  // A re-layout moves the text under the finger, so the position a scrolled section reports has
  // changed even without a scroll event (postScroll drops it when the value is the same).
  if (ready && L.mode() === 'scrolled') postScroll(true);
  layoutGeneration += 1;
  const g = geometry();
  const key = JSON.stringify({ ...g, layoutGeneration: 0 });
  const changed = key !== lastGeometry;
  lastGeometry = key;
  if (ready && (always || changed)) post({ type: 'layout', ...g });
  if (ready) {
    postPageIfChanged();
    postVisibleTextRanges(true);
  }
  const ms = performance.now() - t0;
  if (ms > 100) log('debug', 'relayout took ' + Math.round(ms) + 'ms for ' + g.pageCount + ' pages');
}

// ---------- deferred relayouts (resize, late images, late fonts) ----------

let pendingAnchor: L.Anchor | null | undefined;
let pendingKeepStart = false;
let pendingTimer = 0;

function cancelPending(): void {
  if (pendingTimer) clearTimeout(pendingTimer);
  pendingTimer = 0;
  pendingAnchor = undefined;
  pendingKeepStart = false;
}

function requestRelayout(delay: number, keepAtStart = false, trailing = false): void {
  if (!ready) return;
  L.invalidateViewportSentences();
  if (keepAtStart && pinnedToStart && isAtStart()) pendingKeepStart = true;
  // Decide the anchor now: in scrolled mode a resize has already reflowed the text.
  if (pendingAnchor === undefined) pendingAnchor = anchorNow();
  if (pendingTimer) {
    if (!trailing) return;
    clearTimeout(pendingTimer);
    pendingTimer = 0;
  }
  pendingTimer = window.setTimeout(() => {
    const a = pendingAnchor === undefined ? anchorNow() : pendingAnchor;
    const keepStart = pendingKeepStart;
    pendingTimer = 0;
    pendingAnchor = undefined;
    pendingKeepStart = false;
    relayout(a, false, keepStart);
  }, delay);
}

// ---------- scroll tracking ----------

let settleTimer = 0;
let postedPage = 0;
let lastScrollPost = 0;
let scrollPostTimer = 0;
let lastScrollMsg = { sentence: null as number | null, progress: -1 };

function postPageIfChanged(): void {
  if (L.mode() !== 'paginated' || L.paging() !== 'snap') return;
  const p = L.currentPage();
  if (p !== postedPage) {
    postedPage = p;
    post({ type: 'page', page: p });
  }
}

function scrollProgress(): number {
  const start = continuous.start();
  const max = continuous.end() - start - window.innerHeight;
  return max > 0 ? Math.max(0, Math.min(1, (window.pageYOffset - start) / max)) : 0;
}

function postScroll(final: boolean, precomputedSentence?: number | null): void {
  lastScrollPost = performance.now();
  const sentence = precomputedSentence !== undefined ? precomputedSentence : L.firstVisibleSentence();
  const progress = Math.round(scrollProgress() * 10000) / 10000;
  const prev = lastScrollMsg;
  const moved = Math.abs(progress - prev.progress) >= (final ? 0.0001 : 0.01);
  if (sentence === prev.sentence && !moved) return;
  lastScrollMsg = { sentence, progress };
  post({ type: 'scroll', sentence, progress });
}

function onSettle(): void {
  settleTimer = 0;
  L.clearTarget();
  const x = window.pageXOffset;
  const y = window.pageYOffset;
  const scrolled = L.mode() === 'scrolled';
  let scrolledSentence: number | null | undefined;
  if (Math.abs(x - settled.x) > 0.5 || Math.abs(y - settled.y) > 0.5) {
    settled = { x, y };
    pinnedToStart = isAtStart();
    if (scrolled && !pinnedToStart) {
      const cap = L.captureScrolledState();
      lastAnchor = cap.anchor;
      scrolledSentence = cap.sentence;
    } else {
      lastAnchor = pinnedToStart ? null : L.captureAnchor();
    }
    if (pendingTimer) {
      pendingAnchor = lastAnchor || undefined;
      if (!pinnedToStart) pendingKeepStart = false;
    }
  }
  if (scrolled) {
    continuous.onSettle();
    postScroll(true, scrolledSentence);
  }
  else postPageIfChanged();
  postVisibleTextRanges(false);
}

function onScroll(): void {
  if (!ready) return;
  cancelDwellTimer();
  if (settleTimer) clearTimeout(settleTimer);
  settleTimer = window.setTimeout(onSettle, 120);
  if (L.mode() !== 'scrolled') return;
  continuous.onScroll();
  // Throttled: at most one `scroll` message per 150ms while scrolling, plus one when it settles.
  const since = performance.now() - lastScrollPost;
  if (since >= 150) postScroll(false);
  else if (!scrollPostTimer) {
    scrollPostTimer = window.setTimeout(() => {
      scrollPostTimer = 0;
      postScroll(false);
    }, 150 - since);
  }
}

function onScrollEnd(): void {
  if (!ready) return;
  // In native paginated mode (Android/iOS), the host drives smooth drags & animations via
  // repeated programmatic scrollTo() calls. Chromium fires `scrollend` on EVERY programmatic
  // scrollTo() frame, which would otherwise run captureAnchor + computeVisibleSpans on every
  // mid-swipe straddling frame (10,000+ Range.getClientRects calls per turn). Let the 120ms
  // settleTimer debounce settle ONCE after the gesture/animation actually stops.
  if (L.mode() === 'paginated' && L.paging() === 'native') return;
  if (settleTimer) clearTimeout(settleTimer);
  onSettle();
}

// ---------- public API (contract §4) ----------

// Record the destination even while a smooth scroll is on its way, so a pending relayout
// (a late image) can resolve the anchor on the new page. Scrolled mode waits for the scroll
// to settle.
function navigated<T>(v: T): T {
  lastAnchor = null;
  if (L.mode() === 'paginated') {
    settled = L.vertical() ? { x: 0, y: L.logicalPage() * L.state.H } : { x: L.logicalPage() * L.state.W, y: 0 };
  }
  if (pendingTimer) pendingAnchor = undefined;
  if (ready) {
    cancelDwellTimer();
    if (settleTimer) clearTimeout(settleTimer);
    settleTimer = window.setTimeout(onSettle, 120);
  }
  return v;
}

/** Third argument of scrollToSentence/scrollToAnchor. align (scrolled mode only): 'top' starts the
 *  band with the target's line (restoring a saved position); 'third', the default, puts it a third
 *  of the way down (following the voice, links). */
interface ScrollOptions {
  align?: 'top' | 'third';
}
const alignOf = (o?: ScrollOptions | null): L.Align => (o && o.align === 'top' ? 'top' : 'third');

/** Rebuilds live CSS.highlights ranges after `#yy-content` is reparented or its text nodes are rebuilt. */
function redrawHighlights(): void {
  marks.redraw(false);
  colors.redraw(false);
  foreign.drawVocab();
  foreign.drawLooking();
}

const api = {
  version: VERSION,
  applySettings(s: Settings): void {
    if (!s || typeof s !== 'object') return;
    if (continuous.isPreview) {
      const res = applyToRootDetailed(s);
      if (res.changed) {
        fitFontWeight(content);
        fitCompression(content);
        if (res.glossChanged) foreign.drawGlosses();
      }
      return;
    }
    const before = L.mode();
    const beforeVert = L.vertical();
    // A mode change follows what is on screen. A sticky anchor from a size change can be
    // anywhere on the page, and starting scrolled mode there could hide the text above it.
    const nextVert = 'writing' in s ? s.writing === 'vertical' : beforeVert;
    const nextScrolled = !nextVert && ('mode' in s ? s.mode === 'scrolled' : before === 'scrolled');
    const changingMode = nextScrolled !== (before === 'scrolled');
    const willDetachContinuous = !nextScrolled && document.documentElement.hasAttribute('data-yy-continuous');
    const anchor = mightChangeLayout(s) || willDetachContinuous
      ? (changingMode
          ? (before === 'paginated' ? L.pageTopAnchor() : L.captureAnchor())
          : anchorNow())
      : null;
    const res = applyToRootDetailed(s);
    const summaryChanged = 'hideChapterMeta' in s ? summary.refreshUi() : false;
    if ('top' in s || 'bottom' in s) L.invalidateInsets();
    if ('spacingGuide' in s) showSpacingGuide(s.spacingGuide);
    const mode = L.mode();
    // Already paginated but still showing a continuous neighbour strip: take it down.
    // configure() is a no-op when the strip is already gone.
    let continuousRes: continuous.ConfigureResult = { changed: false, reparented: false };
    if (mode === 'paginated' && document.documentElement.hasAttribute('data-yy-continuous'))
      continuousRes = continuous.configure(content, null, null);
    if (continuousRes.reparented) redrawHighlights();
    const needsRelayout = res.layoutChanged || continuousRes.changed || summaryChanged;
    if (res.changed) continuous.applySettings(s, needsRelayout);
    // Section HTML already carries typography from core. Native often re-applies the same
    // payload on ready; skip the forced relayout when nothing actually changed, or when only
    // visual/color/ink attributes changed (geometry is identical).
    if (!needsRelayout) {
      if (res.inkChanged) ink.refresh();
      if (res.glossChanged) foreign.drawGlosses();
      return;
    }
    relayout(anchor, true);
    // Into paginated mode: from here on the position is the page's (its first sentence start), as
    // after a page turn, so it names the sentence native will save for this page.
    if (mode !== before && mode === 'paginated') lastAnchor = L.captureAnchor();
  },
  setContinuousNeighbors(previous: continuous.NeighborSpec, next: continuous.NeighborSpec): void {
    if (L.mode() !== 'scrolled') return;
    const stayStart = pinnedToStart && isAtStart();
    const anchor = stayStart ? null : anchorNow();
    const res = continuous.configure(content, previous, next);
    if (res.reparented) redrawHighlights();
    if (res.changed) relayout(anchor, true, stayStart);
  },
  scrollToSectionEdge(edge: 'start' | 'end', carry?: number): number {
    if (L.mode() === 'paginated') {
      pinnedToStart = edge === 'start';
      navigated(L.scrollToPage(edge === 'start' ? 0 : L.state.pageCount - 1, false));
      return 0;
    }
    L.clearTarget();
    pinnedToStart = edge === 'start' && !(carry && carry > 1);
    const overflow = continuous.join(edge, carry ?? (edge === 'end' ? window.innerHeight : 0), carry != null);
    navigated(undefined);
    return overflow;
  },
  currentSentence(): number | null {
    return L.firstVisibleSentence();
  },
  scrollToPage(p: number, animated?: boolean): number {
    if (L.mode() === 'scrolled') continuous.suppressCrossing();
    const landed = L.scrollToPage(p, !!animated);
    pinnedToStart = landed === 0;
    return navigated(landed);
  },
  nextPage(animated?: boolean): boolean {
    const ok = L.nextPage(!!animated);
    if (ok) pinnedToStart = false;
    return ok ? navigated(ok) : ok;
  },
  prevPage(animated?: boolean): boolean {
    const ok = L.prevPage(!!animated);
    if (ok) pinnedToStart = L.mode() === 'paginated' ? L.logicalPage() === 0 : window.pageYOffset <= continuous.start() + 1;
    return ok ? navigated(ok) : ok;
  },
  // options.align: scrolled mode only, 'top' starts the band with the sentence's line (restoring a
  // reading position), 'third' (default) puts it a third of the way down (following the voice).
  scrollToSentence(s: number, animated?: boolean, opts?: ScrollOptions | null): number {
    pinnedToStart = false;
    if (L.mode() === 'scrolled') continuous.suppressCrossing();
    const p = navigated(L.scrollToSentence(s, !!animated, alignOf(opts)));
    if (L.mode() === 'paginated') {
      // A jump to a sentence is a reading position: keep the anchor on it, so a relayout still shows
      // it rather than the first sentence that happens to start on the page it landed on.
      const a = L.sentenceAnchor(s);
      if (a) {
        lastAnchor = a;
        if (pendingTimer) pendingAnchor = a;
      }
    }
    return p;
  },
  scrollToAnchor(id: string, animated?: boolean, opts?: ScrollOptions | null): number {
    pinnedToStart = false;
    if (L.mode() === 'scrolled') continuous.suppressCrossing();
    const clean = String(id || '').replace(/^#/, '');
    const p = L.scrollToAnchor(clean, !!animated, alignOf(opts));
    if (p < 0) return p;
    navigated(p);
    if (L.mode() === 'paginated') {
      const s = L.anchorSentence(clean);
      if (s != null) {
        const a = L.sentenceAnchor(s);
        if (a) {
          lastAnchor = a;
          if (pendingTimer) pendingAnchor = a;
        }
      }
    }
    return p;
  },
  canScrollTableAt(x: number, y: number, dx?: number): boolean {
    return canScrollTableAt(x, y, dx || 0);
  },
  currentPage(): number {
    return L.logicalPage();
  },
  setActive(s: number | null, opts?: ink.ActiveOptions | null): void {
    ink.setActive(s, opts);
  },
  setPlaying(playing: boolean): void {
    ink.setPlaying(!!playing);
  },
  setStepMode(on: boolean): void {
    if (on) root.setAttribute('data-yy-step', '1');
    else root.removeAttribute('data-yy-step');
  },
  setMarks(list: marks.MarkSpec[] | null): void {
    marks.setMarks(list);
    if (colors.hasWaveLayers()) {
      colors.placeFills();
      marks.placeFills();
      marks.placeHandles();
    }
  },
  setActiveMark(id: string | null, pulse = false): void {
    marks.setActiveMark(id, !!pulse);
    if (id) {
      const pt = marks.markStart(id);
      if (pt) pinInteractionAnchor(pt.s, pt.o);
    }
  },
  expandMarkToSentence(id: string): boolean {
    return marks.expandMarkToSentence(id);
  },
  setColorLayers(list: colors.ColorLayerSpec[] | null): void {
    const hadWaves = colors.hasWaveLayers();
    colors.setColorLayers(list);
    if (hadWaves || colors.hasWaveLayers()) {
      marks.placeFills();
      marks.placeHandles();
    }
  },
  setHits(query: string | null, current?: { s: number; nth: number } | null): number {
    return marks.setHits(query, current);
  },
  setSource(s: number | null): void {
    marks.setSource(s);
  },
  setSourceSpan(start: marks.Point | null, end: marks.Point | null): void {
    marks.setSourceSpan(start, end);
  },
  visibleTextRanges(): { section: number; layoutGeneration: number; spans: VisibleSpan[] } {
    return { section, layoutGeneration, spans: computeVisibleSpans(content) };
  },
  setUi(ui: string | null): void {
    const tag = ui === 'en' ? 'en' : ui === 'zh-Hant' ? 'zh-Hant' : 'zh';
    document.documentElement.setAttribute('data-yy-ui', tag);
    marks.placeSource();
    if (summary.refreshUi()) {
      const stayStart = pinnedToStart && isAtStart();
      relayout(stayStart ? null : anchorNow(), true, stayStart);
    }
  },
  setChapterSummary(state: summary.ChapterSummaryState | null): void {
    const stayStart = pinnedToStart && isAtStart();
    const changed = summary.setChapterSummary(state);
    if (changed) {
      if (state?.loading && state?.text) {
        requestRelayout(90, stayStart, true);
      } else {
        relayout(stayStart ? null : anchorNow(), true, stayStart);
      }
    }
  },
  setLookup(on: boolean, translate?: boolean, translation?: boolean): void {
    foreign.setLookup(on, translate, translation);
  },
  setLooking(start: foreign.LookPoint | null, end: foreign.LookPoint | null): void {
    foreign.setLooking(start, end);
  },
  /** 有声书: the paragraphs holding sentences first…last get an amber line beside them, for a
   *  stretch the recording doesn't line up with; null takes it away. */
  setFlag(first: number | null, last?: number | null): void {
    document.querySelectorAll('.yy-flag').forEach((el) => el.classList.remove('yy-flag'));
    if (first == null || !(first >= 0)) return;
    const end = last != null && last >= first ? last : first;
    const displayCache = new Map<Element, string>();
    const targets = new Set<Element>();
    for (let s = first; s <= end; s++) {
      const b = foreign.blockOf(s, displayCache);
      if (b) targets.add(b);
    }
    for (const b of targets) b.classList.add('yy-flag');
  },
  /** 有声书: the sentences the recording doesn't read, a shade lighter, `tag` after the last of
   *  each run of them; null (or an empty list) puts them back. The label is drawn by CSS, so no
   *  text moves and offsets stay. */
  setUnread(list: number[] | null, tag?: string | null): void {
    document.querySelectorAll('.yy-unread').forEach((el) => {
      el.classList.remove('yy-unread', 'yy-unread-end');
      el.removeAttribute('data-yy-tag');
    });
    if (!list || !list.length) return;
    const set = new Set(list);
    for (const s of list) {
      const frags = L.fragmentsOf(s);
      frags.forEach((f) => f.classList.add('yy-unread'));
      const last = frags[frags.length - 1];
      if (last && !set.has(s + 1) && tag) {
        last.classList.add('yy-unread-end');
        last.setAttribute('data-yy-tag', tag);
      }
    }
  },
  /** 气泡模式: the section's dialogue as bubbles (§4, setBubbles); null puts it back. */
  setBubbles(lines: bubbles.BubbleLine[] | null): void {
    // The text nodes are rebuilt, so keep the place by sentence.
    const at = L.firstVisibleSentence();
    const atTop = L.mode() === 'scrolled' && window.pageYOffset < 1;
    if (!bubbles.setBubbles(lines)) return;
    summary.remountChapterSummary();
    L.reindex();
    lastAnchor = null;
    redrawHighlights();
    relayout(!atTop && at != null ? L.sentenceAnchor(at) : null, true);
  },
  setVocab(words: string[] | null): void {
    foreign.setVocab(words);
  },
  setGlosses(list: { form: string; gloss: string }[] | null): void {
    foreign.setGlosses(list);
  },
  paragraphs(): foreign.Paragraph[] {
    return foreign.paragraphs();
  },
  setTranslations(list: { last: number; text: string; lang?: string }[] | null, only = false): void {
    foreign.setTranslations(list, only);
    relayout(anchorNow(), true);
  },
  setTranslationOnly(only: boolean): void {
    foreign.setTranslationOnly(only);
    relayout(anchorNow(), true);
  },
  clearSelection(): void {
    marks.clearSelection();
  },
  select(start: marks.Point, end: marks.Point): void {
    marks.select(start, end);
    if (start) pinInteractionAnchor(start.s, start.o);
  },
  markRect(id: string): { x: number; y: number; width: number; height: number } | null {
    return marks.markRect(id);
  },
  /** The word at a point, or (given a word) its first appearance on screen, as a click there would report it. */
  wordAt(x: number | string, y?: number): foreign.WordHit | null {
    if (typeof x === 'string') {
      const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
      const re = new RegExp('\\b' + x + '\\b');
      for (let t = w.nextNode(); t; t = w.nextNode()) {
        const m = re.exec((t as Text).data);
        if (!m) continue;
        const r = document.createRange();
        r.setStart(t, m.index);
        r.setEnd(t, m.index + x.length);
        const b = Array.prototype.slice.call(r.getClientRects()).find((b: DOMRect) => b.right > 0 && b.left < window.innerWidth) as DOMRect | undefined;
        if (b) return foreign.wordAt(b.left + b.width / 2, b.top + b.height / 2);
      }
      return null;
    }
    return foreign.wordAt(x, y || 0);
  },
  // Not part of the contract; handy for the demo, tests and debugging from Web Inspector.
  anchor(): { s: number; offset: number; dy: number | null; page: number } | null {
    const a = anchorNow();
    return a ? { s: a.s, offset: a.offset, dy: a.dy == null ? null : a.dy, page: L.pageOfAnchor(a) } : null;
  },
  geometry,
  settings: currentSettings,
  ink: ink.inkState,
  relayout(): void {
    if (!ready) {
      bootRetry?.();
      return;
    }
    if (content.getAttribute('data-yy-dirty') === '1') {
      content.removeAttribute('data-yy-dirty');
      classify(content);
      L.reindex();
      lastAnchor = null;
      redrawHighlights();
    }
    relayout(anchorNow(), true);
  },
};

declare global {
  interface Window {
    yy: typeof api;
  }
}

// ---------- boot ----------

/** Resolves when the web fonts the first layout asked for have loaded or failed, after 3s at most
 *  (a font that never arrives must not hold the page hostage). WebKit resolves fonts.ready only
 *  after the window load event, i.e. after every picture in the section has arrived, so the
 *  status is polled as well; it turns 'loaded' as soon as the fonts are in. */
function fontsReady(): Promise<void> {
  const fonts = (document as unknown as { fonts?: { ready?: Promise<unknown>; status?: string } }).fonts;
  if (!fonts || !fonts.ready) return Promise.resolve();
  return new Promise<void>((resolve) => {
    let done = false;
    const finish = (): void => {
      if (done) return;
      done = true;
      resolve();
    };
    fonts.ready!.then(finish, finish);
    const t0 = Date.now();
    const poll = (): void => {
      if (done) return;
      if (fonts.status === 'loaded' || Date.now() - t0 >= 3000) finish();
      else setTimeout(poll, 20);
    };
    // A task later, so loads that the first layout queued have registered.
    setTimeout(poll, 0);
  });
}

function boot(): void {
  normalizeRoot();
  const kind = content.getAttribute('data-kind');
  if (kind) root.setAttribute('data-yy-kind', kind);
  classify(content);
  window.yy = api;
  if (continuous.isPreview) {
    root.setAttribute('data-yy-preview', '1');
    applyToRoot({ mode: 'scrolled' });
    fitInlineGlyphs(content);
    fitCompression(content);
    document.addEventListener(
      'load',
      (e) => {
        const t = e.target as Element;
        if (t && t.nodeName === 'IMG') fitInlineGlyphs(content);
      },
      true,
    );
    fontsReady().then(() => {
      fitInlineGlyphs(content);
      fitFontWeight(content);
      fitCompression(content);
      root.setAttribute('data-yy-ready', '');
    });
    return;
  }
  L.initLayout(content);
  initTaps(content, L.animating, (s, o) => pinInteractionAnchor(s, o ?? 0));
  marks.setMarksLayoutListener(() => {
    if (colors.hasWaveLayers()) {
      colors.placeFills();
      marks.placeFills();
      marks.placeHandles();
    }
  });
  marks.initSelection(
    (p) => {
      api.scrollToPage(p, false);
      // Mobile hosts usually own page turns. Keep their current page in sync with this drag.
      post({ type: 'page', page: p });
    },
    (pt) => pinInteractionAnchor(pt.s, pt.o),
  );
  window.addEventListener('resize', () => {
    if (!ready) {
      bootRetry?.();
      return;
    }
    requestRelayout(60, false, true);
  });
  window.addEventListener('scroll', onScroll, { passive: true });
  window.addEventListener('scrollend', onScrollEnd);
  document.addEventListener(
    'load',
    (e) => {
      const t = e.target as Element;
      if (t && (t.nodeName === 'IMG' || t.nodeName === 'image' || t.nodeName === 'VIDEO')) requestRelayout(50, true, true);
    },
    true,
  );
  document.addEventListener(
    'error',
    (e) => {
      const t = e.target as Element;
      if (t && t.nodeName === 'IMG') requestRelayout(50, true, true);
    },
    true,
  );

  const finish = (): void => {
    if (ready) return;
    settled = { x: window.pageXOffset, y: window.pageYOffset };
    postedPage = L.currentPage();
    ink.refresh();
    layoutGeneration += 1;
    const g = geometry();
    lastGeometry = JSON.stringify({ ...g, layoutGeneration: 0 });
    ready = true;
    root.setAttribute('data-yy-ready', '');
    post({ type: 'ready', ...g });
    postVisibleTextRanges(true);
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'hidden') cancelDwellTimer();
      else scheduleDwellConfirm(layoutGeneration);
    });
    document.fonts?.addEventListener('loadingdone', () => requestRelayout(60, true, true));
  };

  let viewportObserver: ResizeObserver | null = null;
  let viewportRaf = 0;
  let viewportRafLeft = 0;

  const stopViewportWait = (): void => {
    if (viewportObserver) {
      viewportObserver.disconnect();
      viewportObserver = null;
    }
    if (viewportRaf) {
      cancelAnimationFrame(viewportRaf);
      viewportRaf = 0;
    }
  };

  const waitForViewport = (): void => {
    if (ready || bootStarted) return;
    if (!viewportObserver && typeof ResizeObserver !== 'undefined') {
      viewportObserver = new ResizeObserver(() => startInitialLayout());
      viewportObserver.observe(root);
    }
    if (!viewportRaf) {
      viewportRafLeft = 12;
      const tick = (): void => {
        viewportRaf = 0;
        if (ready || bootStarted) return;
        if (L.hasUsableViewport()) {
          startInitialLayout();
          return;
        }
        if (--viewportRafLeft > 0) viewportRaf = requestAnimationFrame(tick);
      };
      viewportRaf = requestAnimationFrame(tick);
    }
  };

  const startInitialLayout = (): void => {
    if (ready || bootStarted) return;
    if (!L.hasUsableViewport()) {
      waitForViewport();
      return;
    }
    stopViewportWait();
    bootStarted = true;
    // Lay out once now: it starts the web-font loads and lets early API calls work.
    if (!measure()) {
      bootStarted = false;
      waitForViewport();
      return;
    }

    // measure() forced layout, so any fonts it uses are already loaded or marked as loading.
    // With system fonts the first geometry is final and can be sent to the host immediately.
    if (document.fonts?.status !== 'loading') {
      finish();
      return;
    }

    fontsReady().then(() => {
      if (ready) return;
      if (!L.hasUsableViewport()) {
        bootStarted = false;
        waitForViewport();
        return;
      }
      const stayStart = pinnedToStart && isAtStart();
      const anchor = stayStart ? null : anchorNow();
      if (!measure()) {
        bootStarted = false;
        waitForViewport();
        return;
      }
      if (stayStart) {
        if (L.mode() === 'paginated') L.scrollToPage(0, false);
        else window.scrollTo(0, continuous.start());
        lastAnchor = null;
      } else {
        L.restoreAnchor(anchor);
        lastAnchor = anchor;
      }
      finish();
    });
  };

  bootRetry = startInitialLayout;
  startInitialLayout();
}

try {
  boot();
} catch (e) {
  log('error', 'boot failed: ' + (e && (e as Error).stack ? (e as Error).stack : String(e)));
  throw e;
}
