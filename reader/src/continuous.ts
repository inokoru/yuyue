// Each chapter stays in its own reader document; neighboring preview iframes render the
// adjacent chapter text/images on either side of the seam while native swaps the active chapter.
import { post } from './bridge';
import type { Settings } from './settings';

type Preview = { path: string; box: HTMLElement; frame: HTMLIFrameElement; loaded: boolean };

let chapter: HTMLElement | null = null;
let previous: Preview | null = null;
let next: Preview | null = null;
let crossing = false;
let crossingReset = 0;
let touching = false;
let touchGlide = false;
let lastScrollAt = 0;
let touchCheckTimer = 0;
let bridgeSettings: Settings = {};

export const isPreview = window.parent !== window && new URLSearchParams(location.search).has('yy-preview');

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

function preview(path: string, tail: boolean): Preview {
  const box = document.createElement('div');
  box.className = 'yy-continuous-preview';
  box.setAttribute('aria-hidden', 'true');
  const frame = document.createElement('iframe');
  frame.tabIndex = -1;
  frame.src = path;
  box.append(frame);
  const item = { path, box, frame, loaded: false };
  frame.addEventListener('load', () => {
    item.loaded = !!frame.contentWindow?.yy;
    syncPreview(item, tail);
    if (tail && item.loaded && frame.contentDocument) {
      const observer = new ResizeObserver(() => positionTail(item));
      observer.observe(frame.contentDocument.body);
    }
  });
  return item;
}

function syncPreview(item: Preview | null, tail: boolean): void {
  if (!item?.loaded) return;
  const win = item.frame.contentWindow;
  if (!win?.yy) return;
  win.yy.applySettings({ ...bridgeSettings, mode: 'scrolled' });
  if (tail) positionTail(item);
}

function positionTail(item: Preview): void {
  const win = item.frame.contentWindow;
  if (!win || !item.box.isConnected) return;
  const height = win.document.body.getBoundingClientRect().height;
  item.frame.style.transform = 'translateY(' + Math.max(0, window.innerHeight - height) + 'px)';
  win.scrollTo(0, height);
}

export function applySettings(settings: Settings): void {
  bridgeSettings = { ...bridgeSettings, ...settings };
  syncPreview(previous, true);
  syncPreview(next, false);
}

export function configure(content: HTMLElement, prevPath: string | null, nextPath: string | null): boolean {
  if (isPreview || (prevPath === (previous?.path ?? null) && nextPath === (next?.path ?? null))) return false;
  const offset = window.scrollY - start();
  const oldPrevious = previous;
  const oldNext = next;
  if (prevPath !== (previous?.path ?? null)) {
    previous?.box.remove();
    previous = prevPath ? preview(prevPath, true) : null;
  }
  if (nextPath !== (next?.path ?? null)) {
    next?.box.remove();
    next = nextPath ? preview(nextPath, false) : null;
  }
  crossing = false;
  if (crossingReset) {
    clearTimeout(crossingReset);
    crossingReset = 0;
  }
  if (previous || next) {
    if (!chapter) {
      chapter = document.createElement('div');
      chapter.id = 'yy-continuous-chapter';
      content.before(chapter);
      chapter.append(content);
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
  }
  window.scrollTo(0, start() + offset);
  return true;
}

export function onResize(): void {
  if (previous?.loaded) positionTail(previous);
}

export function start(): number {
  return chapter ? chapter.offsetTop : 0;
}

export function end(): number {
  return chapter ? start() + chapter.offsetHeight : document.scrollingElement?.scrollHeight ?? 0;
}

export function join(edge: 'start' | 'end', offset: number): void {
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
  // Keep landed scrollY inside [s, e - 2] whenever adjacent previews exist so a short chapter
  // or a 0-1px backward carry never immediately re-triggers the opposite continuousEdge.
  const target =
    edge === 'start'
      ? next
        ? Math.min(Math.max(s, e - 2), s + Math.max(0, offset))
        : s + Math.max(0, offset)
      : Math.max(s, e - Math.max(next ? 2 : 0, offset));
  window.scrollTo(0, target);
  requestAnimationFrame(() => { crossing = false; });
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
  const y = window.scrollY;
  const forward = !!next && y >= end() - 1;
  // On touch screens, keep dragging/gliding smoothly into the previous preview while the finger
  // or momentum is active, and hand off seamlessly once settled or at the top of the preview.
  const backward = !!previous && y < start() - 1 && (!(touching || touchGlide) || y <= 1);
  if (!forward && !backward) return;
  crossing = true;
  if (crossingReset) clearTimeout(crossingReset);
  crossingReset = window.setTimeout(() => {
    crossing = false;
    crossingReset = 0;
  }, 350);
  post({ type: 'continuousEdge', deltaY: forward ? 1 : -1, offset: Math.max(0, Math.round(forward ? y - end() : start() - y)) });
}
