// Each chapter stays in its own reader document; neighboring preview iframes render the
// adjacent chapter text/images on either side of the seam while native swaps the active chapter.
// When an adjacent section is shorter than the viewport, additional neighbor previews chain
// lazily inside the same 100vh strip so there is never an empty gap across short divider chapters.
import { isPreview, post } from './bridge';
export { isPreview };
import type { Settings } from './settings';

export type NeighborSpec = string | string[] | null | undefined;

type Slice = {
  path: string;
  wrap: HTMLElement;
  frame: HTMLIFrameElement;
  loaded: boolean;
  fontsDone: boolean;
  observer: ResizeObserver | null;
};

type Strip = {
  tail: boolean;
  paths: string[];
  box: HTMLElement;
  slices: Slice[];
};

let chapter: HTMLElement | null = null;
let previous: Strip | null = null;
let next: Strip | null = null;
let crossing = false;
let crossingReset = 0;
let touching = false;
let touchGlide = false;
let lastScrollAt = 0;
let touchCheckTimer = 0;
let bridgeSettings: Settings = {};
let boundsDirty = true;
let cachedStart = 0;
let cachedEnd = 0;
let cachedScrollH = 0;

export function invalidateBounds(): void {
  boundsDirty = true;
}

function ensureBounds(): void {
  if (!boundsDirty) return;
  cachedStart = chapter ? chapter.offsetTop : 0;
  cachedScrollH = document.scrollingElement?.scrollHeight ?? 0;
  cachedEnd = chapter ? cachedStart + chapter.offsetHeight : cachedScrollH;
  boundsDirty = false;
}

if (!isPreview) {
  window.addEventListener(
    'touchstart',
    () => {
      touching = true;
      if (touchCheckTimer) {
        clearTimeout(touchCheckTimer);
        touchCheckTimer = 0;
      }
    },
    { passive: true },
  );
  window.addEventListener(
    'touchmove',
    () => {
      if (touching) touchGlide = true;
    },
    { passive: true },
  );
  const endTouch = (): void => {
    touching = false;
    if (!touchGlide) return;
    if (touchCheckTimer) clearTimeout(touchCheckTimer);
    // If finger stopped before lifting (no momentum), settle the seam promptly without waiting.
    const delay = performance.now() - lastScrollAt > 40 ? 16 : 90;
    touchCheckTimer = window.setTimeout(() => {
      touchCheckTimer = 0;
      if (!touching && performance.now() - lastScrollAt >= 60) {
        touchGlide = false;
        onScroll();
      }
    }, delay);
  };
  window.addEventListener('touchend', endTouch, { passive: true });
  window.addEventListener('touchcancel', endTouch, { passive: true });
}

function normalizePaths(spec: NeighborSpec): string[] {
  if (typeof spec === 'string') return spec ? [spec] : [];
  if (Array.isArray(spec)) return spec.filter((p): p is string => typeof p === 'string' && p.length > 0);
  return [];
}

function samePaths(a: string[], b: string[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}

function viewportWidth(): number {
  return Math.max(1, Math.floor(window.innerWidth));
}

function viewportHeight(): number {
  return Math.max(1, Math.floor(window.innerHeight));
}

function syncViewportVars(doc: Document): void {
  const root = doc.documentElement;
  const pw = viewportWidth() + 'px';
  const ph = viewportHeight() + 'px';
  if (root.style.getPropertyValue('--yy-pw') !== pw) root.style.setProperty('--yy-pw', pw);
  if (root.style.getPropertyValue('--yy-ph') !== ph) root.style.setProperty('--yy-ph', ph);
}

function waitPreviewFonts(doc: Document | null, done: () => void): void {
  const fonts = (doc as unknown as { fonts?: { ready?: Promise<unknown>; status?: string } } | null)?.fonts;
  if (!fonts || !fonts.ready) {
    done();
    return;
  }
  let finished = false;
  const finish = (): void => {
    if (finished) return;
    finished = true;
    done();
  };
  fonts.ready.then(finish, finish);
  const t0 = Date.now();
  const poll = (): void => {
    if (finished) return;
    if (fonts.status === 'loaded' || Date.now() - t0 >= 1500) finish();
    else window.setTimeout(poll, 20);
  };
  window.setTimeout(poll, 0);
}

function syncSlice(slice: Slice): void {
  if (!slice.loaded) return;
  const win = slice.frame.contentWindow;
  if (!win?.yy) return;
  syncViewportVars(win.document);
  win.yy.applySettings({ ...bridgeSettings, mode: 'scrolled' });
}

function revealReady(strip: Strip): void {
  for (const slice of strip.slices) {
    if (!slice.fontsDone) break;
    slice.frame.setAttribute('data-yy-shown', '1');
  }
}

function destroySlice(slice: Slice): void {
  slice.observer?.disconnect();
  slice.observer = null;
  slice.wrap.remove();
}

function destroyStrip(strip: Strip | null): void {
  if (!strip) return;
  for (const slice of strip.slices) destroySlice(slice);
  strip.slices = [];
  strip.box.remove();
}

function mountSlice(strip: Strip, index: number, initialHeightPx?: number): void {
  const path = strip.paths[index];
  if (!path) return;
  const wrap = document.createElement('div');
  wrap.className = 'yy-continuous-slice';
  wrap.style.height = initialHeightPx != null ? Math.max(0, initialHeightPx) + 'px' : '100%';
  const frame = document.createElement('iframe');
  frame.tabIndex = -1;
  frame.src = path;
  wrap.append(frame);
  if (strip.tail) strip.box.prepend(wrap);
  else strip.box.append(wrap);

  const slice: Slice = { path, wrap, frame, loaded: false, fontsDone: false, observer: null };
  strip.slices.push(slice);

  frame.addEventListener('load', () => {
    if (!slice.wrap.isConnected) return;
    slice.loaded = !!frame.contentWindow?.yy;
    syncSlice(slice);
    if (slice.loaded && frame.contentDocument?.body) {
      const observer = new ResizeObserver(() => layoutStrip(strip));
      observer.observe(frame.contentDocument.body);
      slice.observer = observer;
    }
    layoutStrip(strip);
    waitPreviewFonts(frame.contentDocument, () => {
      if (!slice.wrap.isConnected) return;
      slice.fontsDone = true;
      layoutStrip(strip);
      revealReady(strip);
    });
  });
}

function createStrip(paths: string[], tail: boolean): Strip {
  const box = document.createElement('div');
  box.className = tail ? 'yy-continuous-preview yy-continuous-preview-prev' : 'yy-continuous-preview';
  box.setAttribute('aria-hidden', 'true');
  const strip: Strip = { tail, paths: paths.slice(), box, slices: [] };
  mountSlice(strip, 0);
  return strip;
}

function layoutStrip(strip: Strip | null): void {
  if (!strip || !strip.box.isConnected) return;
  const H = viewportHeight();
  let used = 0;
  let keep = strip.slices.length;
  let waiting = false;

  for (let i = 0; i < strip.slices.length; i++) {
    const slice = strip.slices[i];
    const rem = Math.max(0, H - used);
    if (rem <= 0) {
      keep = i;
      break;
    }
    if (!slice.loaded) {
      slice.wrap.style.height = rem + 'px';
      used = H;
      keep = i + 1;
      waiting = true;
      break;
    }
    const win = slice.frame.contentWindow;
    if (!win?.document.body) continue;
    syncViewportVars(win.document);
    const body = win.document.body;
    const h = Math.max(0, body.getBoundingClientRect().height);
    const sliceH = Math.min(rem, Math.ceil(h));
    slice.wrap.style.height = sliceH + 'px';
    if (strip.tail) {
      win.scrollTo(0, h);
      const bottom = body.getBoundingClientRect().bottom;
      slice.frame.style.transform = 'translateY(' + (sliceH - bottom) + 'px)';
    } else {
      slice.frame.style.transform = '';
      if (win.scrollY !== 0) win.scrollTo(0, 0);
    }
    used += sliceH;
  }

  while (strip.slices.length > keep) {
    const extra = strip.slices.pop();
    if (extra) destroySlice(extra);
  }

  if (!waiting && used < H - 1 && strip.slices.length < strip.paths.length) {
    mountSlice(strip, strip.slices.length, H - used);
  }
  boundsDirty = true;
}

export function applySettings(settings: Settings, relayoutFollows = false): void {
  bridgeSettings = { ...bridgeSettings, ...settings };
  for (const strip of [previous, next]) {
    if (!strip) continue;
    for (const slice of strip.slices) syncSlice(slice);
    if (!relayoutFollows) layoutStrip(strip);
  }
}

export interface ConfigureResult {
  changed: boolean;
  reparented: boolean;
}

export function configure(content: HTMLElement, prevSpec: NeighborSpec, nextSpec: NeighborSpec): ConfigureResult {
  const prevPaths = normalizePaths(prevSpec);
  const nextPaths = normalizePaths(nextSpec);
  if (isPreview || (samePaths(prevPaths, previous?.paths ?? []) && samePaths(nextPaths, next?.paths ?? []))) {
    return { changed: false, reparented: false };
  }
  const offset = window.scrollY - start();
  const oldPrevious = previous;
  const oldNext = next;
  if (!samePaths(prevPaths, previous?.paths ?? [])) {
    destroyStrip(previous);
    previous = prevPaths.length ? createStrip(prevPaths, true) : null;
  }
  if (!samePaths(nextPaths, next?.paths ?? [])) {
    destroyStrip(next);
    next = nextPaths.length ? createStrip(nextPaths, false) : null;
  }
  crossing = false;
  if (crossingReset) {
    clearTimeout(crossingReset);
    crossingReset = 0;
  }
  let reparented = false;
  if (previous || next) {
    if (!chapter) {
      chapter = document.createElement('div');
      chapter.id = 'yy-continuous-chapter';
      content.before(chapter);
      chapter.append(content);
      reparented = true;
    }
    if (previous && previous !== oldPrevious) chapter.before(previous.box);
    if (next && next !== oldNext) chapter.after(next.box);
    document.documentElement.setAttribute('data-yy-continuous', '');
    chapter.classList.toggle('yy-continuous-last', next === null);
  } else if (chapter) {
    chapter.before(content);
    chapter.remove();
    chapter = null;
    document.documentElement.removeAttribute('data-yy-continuous');
    reparented = true;
  }
  boundsDirty = true;
  window.scrollTo(0, start() + offset);
  layoutStrip(previous);
  layoutStrip(next);
  boundsDirty = true;
  return { changed: true, reparented };
}

export function onResize(): void {
  layoutStrip(previous);
  layoutStrip(next);
  boundsDirty = true;
}

export function start(): number {
  ensureBounds();
  return cachedStart;
}

export function end(): number {
  ensureBounds();
  return cachedEnd;
}

export function join(edge: 'start' | 'end', offset: number, allowOverflow = false): number {
  crossing = true;
  touching = false;
  touchGlide = false;
  if (crossingReset) {
    clearTimeout(crossingReset);
    crossingReset = 0;
  }
  if (touchCheckTimer) {
    clearTimeout(touchCheckTimer);
    touchCheckTimer = 0;
  }
  const s = start();
  const e = end();
  const carry = Math.max(0, offset);
  let target: number;
  let overflow = 0;
  if (edge === 'start') {
    if (next && allowOverflow && e > s && s + carry > e - 2) {
      target = Math.max(s, e - 2);
      overflow = Math.round(s + carry - e);
    } else {
      // Keep landed scrollY inside [s, e - 2] whenever adjacent previews exist so a short chapter
      // or a 0-1px backward carry never immediately re-triggers the opposite continuousEdge.
      target = next ? Math.min(Math.max(s, e - 2), s + carry) : s + carry;
    }
  } else {
    const wanted = e - Math.max(next ? 2 : 0, carry);
    if (previous && allowOverflow && e > s && wanted < s) {
      target = Math.max(0, wanted);
      overflow = Math.round(s - target);
    } else {
      target = Math.max(s, wanted);
    }
  }
  window.scrollTo(0, target);
  requestAnimationFrame(() => { crossing = false; });
  return overflow;
}

export function onSettle(): void {
  if (touching) return;
  if (touchGlide) {
    touchGlide = false;
    onScroll();
  }
}

export function onScroll(): void {
  if (!chapter || crossing) return;
  lastScrollAt = performance.now();
  ensureBounds();
  const y = window.scrollY;
  const maxY = cachedScrollH - window.innerHeight;
  const s = cachedStart;
  const e = cachedEnd;
  const forwardEdge = next && maxY > s ? Math.min(e, maxY) : e;
  const forward = !!next && y >= forwardEdge - 1;
  // On touch screens, keep dragging/gliding smoothly into the previous preview while the finger
  // or momentum is active, and hand off seamlessly once settled or at the top of the preview.
  const backward = !!previous && y < s - 1 && (!(touching || touchGlide) || y <= 1);
  if (!forward && !backward) return;
  crossing = true;
  if (crossingReset) clearTimeout(crossingReset);
  crossingReset = window.setTimeout(() => {
    crossing = false;
    crossingReset = 0;
  }, 350);
  post({
    type: 'continuousEdge',
    deltaY: forward ? 1 : -1,
    offset: Math.max(0, Math.round(forward ? y - forwardEdge : s - y)),
  });
}
