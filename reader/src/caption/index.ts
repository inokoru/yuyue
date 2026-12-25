import { ALL_CAPTION_STYLES, renderCaption } from './styles';
import type { CaptionBridgeApi, CaptionLinePayload, CaptionStatePayload } from './types';

const DEMO_LINES: CaptionLinePayload[] = [
  {
    text: '天下真有这样标致的人物，我今儿才算见了！',
    prevText: '你们听听，这可是咱们家有名的“凤辣子”来了。',
    nextText: '只听后院中有人笑声：“我来迟了，不曾迎接远客！”',
    speaker: '王熙凤',
    speakerSide: 'right',
    speakerAvatar: '凤',
    speakerColor: '#8A5A52',
    bookTitle: '红楼梦',
    chapter: '第三回',
    timeLabel: '01:30',
    seqLabel: '01 / 03',
    lineIndex: 0,
  },
  {
    text: 'It is only with the heart that one can see rightly.',
    prevText: 'Here is my secret. It is very simple.',
    nextText: 'What is essential is invisible to the eye.',
    trans: '只有用心才能看得清。',
    speaker: 'The Fox',
    speakerSide: 'left',
    speakerAvatar: 'F',
    speakerColor: '#3D566E',
    bookTitle: 'The Little Prince',
    chapter: 'Ch. XXI',
    timeLabel: '02:04',
    seqLabel: '02 / 03',
    lineIndex: 1,
  },
  {
    text: '给岁月以文明，而不是给文明以岁月。',
    prevText: '弱小和无知不是生存的障碍，傲慢才是。',
    nextText: '宇宙就是一座黑暗森林，每个文明都是带枪的猎人。',
    speaker: '大史',
    speakerSide: 'left',
    speakerAvatar: '史',
    speakerColor: '#4C6B5C',
    bookTitle: '三体 · 黑暗森林',
    chapter: '宇宙社会学',
    timeLabel: '04:08',
    seqLabel: '03 / 03',
    lineIndex: 2,
  },
];

let currentState: CaptionStatePayload = {
  style: 'classic',
  line: DEMO_LINES[0],
  playing: true,
  progress: 0.38,
  lightBg: false,
  lit: false,
  altPeek: false,
};

let updater: ((progress: number) => void) | null = null;
let demoEnabled = false;
let demoRaf = 0;
let demoLastTs = 0;
let demoIdx = 0;
let nativeLineSupplied = false;
let resizeObserverInstalled = false;
let lastRootSize = '';
interface TokenMetric {
  s: number;
  e: number;
  midY: number;
}

let cachedAvailH = 0;
let cachedMaxShift = 0;
let lastAppliedShift = -1;
let cachedTokens: TokenMetric[] = [];
let manualShift: number | null = null;
let manualResumeTimer = 0;
let wheelListenerInstalled = false;
let demoLastRenderTs = 0;

function clearManualResumeTimer(): void {
  if (manualResumeTimer) {
    window.clearTimeout(manualResumeTimer);
    manualResumeTimer = 0;
  }
}

function resetManualScroll(): void {
  clearManualResumeTimer();
  manualShift = null;
}

function applyOverflowEdge(root: HTMLElement, shift: number): void {
  if (cachedMaxShift <= 0) {
    root.dataset.overflowEdge = 'none';
    return;
  }
  const atTop = shift <= 2;
  const atBottom = shift >= cachedMaxShift - 2;
  if (atTop && atBottom) {
    root.dataset.overflowEdge = 'none';
  } else if (atTop) {
    root.dataset.overflowEdge = 'bottom';
  } else if (atBottom) {
    root.dataset.overflowEdge = 'top';
  } else {
    root.dataset.overflowEdge = 'both';
  }
}

function measureOverflow(root: HTMLElement, host: HTMLElement): void {
  if (currentState.previewMode || host.dataset.vertical === 'true') {
    cachedAvailH = 0;
    cachedMaxShift = 0;
    cachedTokens = [];
    lastAppliedShift = -1;
    resetManualScroll();
    root.dataset.overflow = 'false';
    root.dataset.overflowEdge = 'none';
    host.style.transition = '';
    return;
  }
  const availH = root.clientHeight;
  const contentH = host.scrollHeight;
  const maxShift = availH > 20 ? Math.max(0, contentH - availH) : 0;
  cachedAvailH = availH;
  cachedMaxShift = maxShift > 2 ? maxShift : 0;

  if (cachedMaxShift === 0) {
    cachedTokens = [];
    lastAppliedShift = -1;
    resetManualScroll();
    root.dataset.overflow = 'false';
    root.dataset.overflowEdge = 'none';
    host.style.transition = '';
    host.style.transform = '';
    return;
  }

  root.dataset.overflow = 'true';
  const hostRect = host.getBoundingClientRect();
  const nodes = host.querySelectorAll<HTMLElement>('[data-s][data-e]');
  const metrics: TokenMetric[] = [];
  for (let i = 0; i < nodes.length; i++) {
    const el = nodes[i];
    const r = el.getBoundingClientRect();
    if (r.height <= 0) continue;
    metrics.push({
      s: parseFloat(el.dataset.s || '0'),
      e: parseFloat(el.dataset.e || '1'),
      midY: r.top - hostRect.top + r.height * 0.5,
    });
  }
  cachedTokens = metrics;
  if (manualShift !== null) {
    manualShift = Math.max(0, Math.min(cachedMaxShift, manualShift));
  }
}

function resolveActiveTokenMidY(host: HTMLElement, progress: number): number | null {
  const n = cachedTokens.length;
  if (n > 0) {
    if (progress <= cachedTokens[0].s) return cachedTokens[0].midY;
    const last = cachedTokens[n - 1];
    if (progress >= last.e) return last.midY;
    let lo = 0;
    let hi = n - 1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      const tk = cachedTokens[mid];
      if (progress < tk.s) {
        hi = mid - 1;
      } else if (progress > tk.e) {
        lo = mid + 1;
      } else {
        return tk.midY;
      }
    }
    const prev = cachedTokens[Math.max(0, hi)];
    const next = cachedTokens[Math.min(n - 1, lo)];
    if (!prev) return next.midY;
    if (!next || prev === next) return prev.midY;
    const gapMid = (prev.e + next.s) * 0.5;
    return progress >= gapMid ? next.midY : prev.midY;
  }

  // Typewriter style grows live with a caret element.
  const caret = host.querySelector<HTMLElement>('.tw-caret');
  if (caret) {
    const hostRect = host.getBoundingClientRect();
    const cr = caret.getBoundingClientRect();
    if (cr.height > 0) return cr.top - hostRect.top + cr.height * 0.5;
  }

  // Stage bubble style appends plain text progressively without token spans.
  const stageLive = host.querySelector<HTMLElement>('[data-role="stage-live-txt"]');
  if (stageLive) {
    const hostRect = host.getBoundingClientRect();
    const sr = stageLive.getBoundingClientRect();
    if (sr.height > 0) return sr.bottom - hostRect.top;
  }

  return null;
}

function applyOverflowShift(root: HTMLElement, host: HTMLElement, rawShift: number, instant: boolean): void {
  const shift = Math.max(0, Math.min(cachedMaxShift, rawShift));
  applyOverflowEdge(root, shift);
  if (!instant && lastAppliedShift >= 0 && Math.abs(shift - lastAppliedShift) < 0.4) {
    return;
  }
  lastAppliedShift = shift;
  host.style.transition = instant ? 'none' : 'transform 220ms cubic-bezier(0.22, 1, 0.36, 1)';
  host.style.transform = `translate3d(0, ${-shift.toFixed(1)}px, 0)`;
}

function syncOverflowScroll(root: HTMLElement, host: HTMLElement, progress: number, instant: boolean): void {
  if (currentState.previewMode || host.dataset.vertical === 'true') {
    return;
  }
  // Progressive text styles (typewriter / stage) can cross the overflow threshold mid-sentence.
  if (cachedTokens.length === 0) {
    const availH = root.clientHeight;
    const contentH = host.scrollHeight;
    const nextMax = availH > 20 ? Math.max(0, contentH - availH) : 0;
    const effectiveMax = nextMax > 2 ? nextMax : 0;
    if (effectiveMax !== cachedMaxShift) {
      cachedAvailH = availH;
      cachedMaxShift = effectiveMax;
      if (cachedMaxShift === 0) {
        lastAppliedShift = -1;
        root.dataset.overflow = 'false';
        root.dataset.overflowEdge = 'none';
        host.style.transition = '';
        host.style.transform = '';
        return;
      }
      root.dataset.overflow = 'true';
    }
  }
  if (cachedMaxShift <= 0) {
    return;
  }
  if (manualShift !== null) {
    applyOverflowShift(root, host, manualShift, true);
    return;
  }
  const clamped = Math.max(0, Math.min(1, Number.isFinite(progress) ? progress : 0));
  const activeMidY = resolveActiveTokenMidY(host, clamped);
  let targetShift: number;
  if (activeMidY !== null && cachedAvailH > 20) {
    targetShift = activeMidY - cachedAvailH * 0.5;
  } else {
    const t = Math.max(0, Math.min(1, (clamped - 0.1) / 0.8));
    targetShift = cachedMaxShift * t;
  }
  applyOverflowShift(root, host, targetShift, instant);
}

function fitPreviewToRoot(root: HTMLElement, host: HTMLElement): void {
  host.style.transform = '';
  host.style.transformOrigin = 'center center';
  if (!currentState.previewMode) return;
  const availW = root.clientWidth - 8;
  const availH = root.clientHeight - 8;
  if (availW <= 40 || availH <= 40) return;
  const naturalW = host.scrollWidth;
  const naturalH = host.scrollHeight;
  if (naturalW <= 0 || naturalH <= 0) return;
  const scale = Math.min(1, availW / naturalW, availH / naturalH);
  if (scale < 0.99) {
    host.style.transform = `scale(${scale.toFixed(3)})`;
  }
}

function ensureDom(): { root: HTMLElement; host: HTMLElement } {
  let root = document.getElementById('caption-root');
  if (!root) {
    root = document.createElement('div');
    root.id = 'caption-root';
    document.body.appendChild(root);
  }
  let host = document.getElementById('caption-host');
  if (!host) {
    host = document.createElement('div');
    host.id = 'caption-host';
    root.appendChild(host);
  }
  if (!wheelListenerInstalled) {
    wheelListenerInstalled = true;
    root.addEventListener(
      'wheel',
      (e: WheelEvent) => {
        if (cachedMaxShift <= 0 || currentState.previewMode || host!.dataset.vertical === 'true') {
          return;
        }
        e.preventDefault();
        const base = manualShift !== null ? manualShift : Math.max(0, lastAppliedShift);
        manualShift = Math.max(0, Math.min(cachedMaxShift, base + e.deltaY * 0.6));
        applyOverflowShift(root!, host!, manualShift, true);
        clearManualResumeTimer();
        if (currentState.playing !== false) {
          manualResumeTimer = window.setTimeout(() => {
            manualResumeTimer = 0;
            manualShift = null;
            syncOverflowScroll(root!, host!, currentState.progress ?? 0, false);
          }, 2400);
        }
      },
      { passive: false },
    );
  }
  if (!resizeObserverInstalled && typeof ResizeObserver !== 'undefined') {
    resizeObserverInstalled = true;
    new ResizeObserver(() => {
      if (!currentState.previewMode) {
        measureOverflow(root!, host!);
        syncOverflowScroll(root!, host!, currentState.progress ?? 0, true);
        return;
      }
      // 竖笺 fills the root's height (column count depends on it), so a new height needs a
      // fresh layout; the other styles only need refitting.
      const size = `${root!.clientWidth}x${root!.clientHeight}`;
      const resized = size !== lastRootSize;
      lastRootSize = size;
      if (resized && host!.dataset.vertical === 'true') {
        renderNow();
      } else {
        fitPreviewToRoot(root!, host!);
      }
    }).observe(root);
  }
  return { root, host };
}

function applyCustomFontFace(css?: string): void {
  const id = 'yy-caption-custom-font';
  let styleEl = document.getElementById(id) as HTMLStyleElement | null;
  if (!css || !css.trim()) {
    if (styleEl) styleEl.textContent = '';
    return;
  }
  if (!styleEl) {
    styleEl = document.createElement('style');
    styleEl.id = id;
    document.head.appendChild(styleEl);
  }
  if (styleEl.textContent !== css) {
    styleEl.textContent = css;
  }
}

function updatePrismBlurPeek(host: HTMLElement): void {
  const sub = host.querySelector<HTMLElement>('[data-role="prism-sub-row"]');
  if (!sub || sub.dataset.blurPeek !== '1') return;
  const clear = !!currentState.lit || !!currentState.altPeek;
  sub.style.filter = clear ? 'blur(0px)' : 'blur(5px)';
  sub.style.opacity = clear ? '0.96' : '0.68';
}

function renderNow(): void {
  const { root, host } = ensureDom();
  root.dataset.lit = currentState.lit ? 'true' : 'false';
  root.dataset.preview = currentState.previewMode ? 'true' : 'false';
  applyCustomFontFace(currentState.customFontFaceCss);
  resetManualScroll();
  updater = renderCaption(host, currentState);
  const p = Math.max(0, Math.min(1, currentState.progress ?? 0));
  updater(p);
  updatePrismBlurPeek(host);
  fitPreviewToRoot(root, host);
  measureOverflow(root, host);
  syncOverflowScroll(root, host, p, true);
}

function stopDemoLoop(): void {
  if (demoRaf) {
    cancelAnimationFrame(demoRaf);
    demoRaf = 0;
  }
  demoLastRenderTs = 0;
}

function demoTick(now: number): void {
  if (!demoEnabled) {
    demoRaf = 0;
    return;
  }
  if (demoLastRenderTs > 0 && now - demoLastRenderTs < 40) {
    demoRaf = requestAnimationFrame(demoTick);
    return;
  }
  demoLastRenderTs = now;
  const dt = Math.min(0.08, (now - (demoLastTs || now)) / 1000);
  demoLastTs = now;
  if (currentState.playing !== false) {
    const nextP = (currentState.progress ?? 0) + dt / 4.8;
    if (nextP >= 1) {
      const customPool = currentState.demoLines;
      if (customPool && customPool.length > 0) {
        demoIdx = (demoIdx + 1) % customPool.length;
        const line = customPool[demoIdx];
        currentState = { ...currentState, line, progress: 0, animateLine: true };
        renderNow();
      } else if (nativeLineSupplied) {
        // Native supplied a localized preview line without demoLines: loop its progress
        // instead of overwriting it with hardcoded Simplified Chinese DEMO_LINES.
        currentState = { ...currentState, progress: 0, animateLine: true };
        renderNow();
      } else {
        demoIdx = (demoIdx + 1) % DEMO_LINES.length;
        const line = currentState.style === 'prism' ? DEMO_LINES[1] : DEMO_LINES[demoIdx];
        currentState = { ...currentState, line, progress: 0, animateLine: true };
        renderNow();
      }
    } else {
      currentState.progress = nextP;
      if (updater) updater(nextP);
      const { root, host } = ensureDom();
      syncOverflowScroll(root, host, nextP, false);
    }
  }
  demoRaf = requestAnimationFrame(demoTick);
}

const api: CaptionBridgeApi = {
  styles: ALL_CAPTION_STYLES,

  updateState(next: CaptionStatePayload): void {
    if (next.line != null) {
      nativeLineSupplied = true;
    }
    if (next.demoLines !== undefined) {
      demoIdx = 0;
    }
    currentState = {
      ...currentState,
      ...next,
      config: next.config ? { ...currentState.config, ...next.config } : currentState.config,
    };
    renderNow();
  },

  setProgress(progress: number): void {
    const clamped = Math.max(0, Math.min(1, Number.isFinite(progress) ? progress : 0));
    currentState.progress = clamped;
    if (updater) updater(clamped);
    const { root, host } = ensureDom();
    syncOverflowScroll(root, host, clamped, false);
  },

  setPlaying(playing: boolean): void {
    currentState.playing = playing;
    const { root, host } = ensureDom();
    host.querySelectorAll('.wave-bar, .eq-bars').forEach((el) => {
      el.classList.toggle('playing', playing);
    });
    const mxState = host.querySelector<HTMLElement>('[data-role="mx-state"]');
    if (mxState) mxState.textContent = playing ? 'PLAY' : 'PAUSE';
    if (playing && manualShift !== null) {
      resetManualScroll();
      syncOverflowScroll(root, host, currentState.progress ?? 0, false);
    }
  },

  setLit(lit: boolean): void {
    currentState.lit = lit;
    const { root, host } = ensureDom();
    root.dataset.lit = lit ? 'true' : 'false';
    updatePrismBlurPeek(host);
  },

  setAltPeek(altPeek: boolean): void {
    currentState.altPeek = altPeek;
    const { host } = ensureDom();
    updatePrismBlurPeek(host);
  },

  setDemo(enabled: boolean): void {
    demoEnabled = enabled;
    stopDemoLoop();
    if (enabled) {
      demoLastTs = performance.now();
      if (!updater) renderNow();
      demoRaf = requestAnimationFrame(demoTick);
    }
  },

  getMeasure(): { width: number; height: number } {
    const { host } = ensureDom();
    const rect = host.getBoundingClientRect();
    return { width: Math.ceil(rect.width), height: Math.ceil(rect.height) };
  },
};

window.yyCaption = api;

function boot(): void {
  const params = new URLSearchParams(window.location.search);
  const demoParam = params.get('demo');
  const styleParam = params.get('style');
  const lightParam = params.get('light');
  if (styleParam && (ALL_CAPTION_STYLES as readonly string[]).includes(styleParam)) {
    currentState.style = styleParam as CaptionStatePayload['style'];
    if (currentState.style === 'prism') {
      currentState.line = DEMO_LINES[1];
    }
  }
  if (lightParam === '1' || lightParam === 'true') {
    currentState.lightBg = true;
  }
  if (demoParam === '1' || demoParam === 'true') {
    renderNow();
    api.setDemo(true);
  }
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', boot, { once: true });
} else {
  boot();
}
