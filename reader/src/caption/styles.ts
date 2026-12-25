import { resolveOpticalWeight } from '../weight';
import type {
  CaptionConfigPayload,
  CaptionLabelsPayload,
  CaptionLinePayload,
  CaptionStatePayload,
  CaptionStyleId,
  CaptionStyleParams,
  CaptionTokenSpan,
  CaptionWeightMode,
} from './types';

export const ALL_CAPTION_STYLES: readonly CaptionStyleId[] = [
  'classic',
  'glow',
  'depth',
  'stagger',
  'quote',
  'cinema',
  'typewriter',
  'marker',
  'wave',
  'swiss',
  'matrix',
  'mist',
  'verse',
  'ink',
  'prism',
  'stage',
  'margin',
] as const;

interface StyleDefault {
  accent: string;
  fontId: string;
  fontSize: number;
  weight: number;
  tracking: number;
  subScale: number;
  params: CaptionStyleParams;
}

export const STYLE_DEFAULTS: Record<CaptionStyleId, StyleDefault> = {
  classic: {
    accent: '#31c27c',
    fontId: 'system',
    fontSize: 26,
    weight: 700,
    tracking: 2,
    subScale: 64,
    params: { palette: 'jade', staggered: false, customTop: '#6ee7b7', customBot: '#10b981' },
  },
  glow: {
    accent: '#f3c969',
    fontId: 'system',
    fontSize: 26,
    weight: 600,
    tracking: 2,
    subScale: 62,
    params: { floatLift: true },
  },
  depth: {
    accent: '#ffffff',
    fontId: 'system',
    fontSize: 24,
    weight: 700,
    tracking: 1,
    subScale: 76,
    params: { depthBlur: true, centered: false },
  },
  stagger: {
    accent: '#7dd3fc',
    fontId: 'system',
    fontSize: 22,
    weight: 600,
    tracking: 2,
    subScale: 80,
    params: { beam: true, softStandby: true },
  },
  quote: {
    accent: '#f3c969',
    fontId: 'kai',
    fontSize: 22,
    weight: 500,
    tracking: 3,
    subScale: 64,
    params: { mistReveal: true, eyebrow: true },
  },
  cinema: {
    accent: '#fb923c',
    fontId: 'serif',
    fontSize: 23,
    weight: 500,
    tracking: 5,
    subScale: 60,
    params: { filmStamp: true, warmTint: true },
  },
  typewriter: {
    accent: '#f3c969',
    fontId: 'serif',
    fontSize: 21,
    weight: 500,
    tracking: 3,
    subScale: 68,
    params: { paperSlip: false, stamp: true },
  },
  marker: {
    accent: '#f3c969',
    fontId: 'system',
    fontSize: 23,
    weight: 600,
    tracking: 2,
    subScale: 64,
    params: { underlineOnly: false },
  },
  wave: {
    accent: '#7dd3fc',
    fontId: 'system',
    fontSize: 22,
    weight: 600,
    tracking: 2,
    subScale: 64,
    params: { bars: 28 },
  },
  swiss: {
    accent: '#f3c969',
    fontId: 'system',
    fontSize: 24,
    weight: 700,
    tracking: 1,
    subScale: 62,
    params: { indexTag: true },
  },
  matrix: {
    accent: '#4ade80',
    fontId: 'system',
    fontSize: 21,
    weight: 500,
    tracking: 4,
    subScale: 66,
    params: { ledDot: true, pixelBar: true },
  },
  mist: {
    accent: '#e2e8f0',
    fontId: 'serif',
    fontSize: 24,
    weight: 500,
    tracking: 5,
    subScale: 62,
    params: { fogAmount: 3.4 },
  },
  verse: {
    accent: '#f3c969',
    fontId: 'serif',
    fontSize: 21,
    weight: 400,
    tracking: 14,
    subScale: 64,
    params: { ornament: true },
  },
  ink: {
    accent: '#f3c969',
    fontId: 'serif',
    fontSize: 24,
    weight: 600,
    tracking: 4,
    subScale: 64,
    params: { glow: 16, lift: 1.08, progressThread: true },
  },
  prism: {
    accent: '#7dd3fc',
    fontId: 'system',
    fontSize: 22,
    weight: 500,
    tracking: 2,
    subScale: 76,
    params: { blurPeek: true, slantSub: true, langBadge: true },
  },
  stage: {
    accent: '#7dd3fc',
    fontId: 'system',
    fontSize: 16,
    weight: 500,
    tracking: 1,
    subScale: 80,
    params: { waveform: true, shimmer: true },
  },
  margin: {
    accent: '#f3c969',
    fontId: 'serif',
    fontSize: 20,
    weight: 600,
    tracking: 6,
    subScale: 68,
    params: { dockSide: 'right', metaTag: true, progressThread: true },
  },
};

const CLASSIC_PALETTES: Record<string, { dark: [string, string]; light: [string, string] }> = {
  jade: { dark: ['#6ee7b7', '#10b981'], light: ['#059669', '#047857'] },
  sky: { dark: ['#bae6fd', '#38bdf8'], light: ['#0284c7', '#0369a1'] },
  sunset: { dark: ['#fde68a', '#f59e0b'], light: ['#d97706', '#b45309'] },
  sakura: { dark: ['#fbcfe8', '#fb7185'], light: ['#e11d48', '#be123c'] },
  frost: { dark: ['#ffffff', '#cbd5e1'], light: ['#1e293b', '#0f172a'] },
};

const FONT_STACKS: Record<string, string> = {
  system: "'SF Pro Display', -apple-system, BlinkMacSystemFont, 'PingFang SC', 'Microsoft YaHei UI', sans-serif",
  sans: "'SF Pro Display', -apple-system, BlinkMacSystemFont, 'PingFang SC', 'Microsoft YaHei UI', sans-serif",
  serif: "'Songti SC', 'Noto Serif SC', 'Source Han Serif SC', 'STSong', SimSun, Georgia, serif",
  kai: "'Kaiti SC', 'STKaiti', 'KaiTi', serif",
  wenkai: "'LXGW WenKai', 'LXGW WenKai Lite', 'Kaiti SC', 'STKaiti', serif",
  fangsong: "'STFangsong', 'FangSong', 'Songti SC', serif",
  heiti: "'Heiti SC', 'PingFang SC', 'Noto Sans SC', sans-serif",
  rounded: "'Yuanti SC', 'Resource Han Rounded CN', 'SF Pro Rounded', 'PingFang SC', sans-serif",
  mono: "'SF Mono', Menlo, Consolas, 'PingFang SC', ui-monospace, monospace",
  georgia: "Georgia, 'Songti SC', serif",
  palatino: "'Palatino', 'Palatino Linotype', 'Songti SC', serif",
};

function esc(s: string): string {
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function sanitizeHex(raw: string | undefined, fallback: string): string {
  const s = (raw || '').trim();
  return /^#[0-9a-f]{6}$/i.test(s) ? s : fallback;
}

function hexToRgb(hex: string): [number, number, number] {
  const m = /^#?([a-f\d]{2})([a-f\d]{2})([a-f\d]{2})$/i.exec(hex || '#3D566E');
  return m ? [parseInt(m[1], 16), parseInt(m[2], 16), parseInt(m[3], 16)] : [61, 86, 110];
}

function rgba(hex: string, a: number): string {
  const [r, g, b] = hexToRgb(hex);
  return `rgba(${r},${g},${b},${a})`;
}

function adaptiveAccent(hex: string, onLightBg: boolean): string {
  if (!onLightBg) return hex;
  const [r, g, b] = hexToRgb(hex);
  const lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
  return lum < 0.5 ? hex : `rgb(${Math.round(r * 0.5)},${Math.round(g * 0.5)},${Math.round(b * 0.5)})`;
}

function adaptiveAccentRgba(hex: string, a: number, onLightBg: boolean): string {
  if (!onLightBg) return rgba(hex, a);
  const [r, g, b] = hexToRgb(hex);
  const lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
  const f = lum < 0.5 ? 1 : 0.5;
  return `rgba(${Math.round(r * f)},${Math.round(g * f)},${Math.round(b * f)},${a})`;
}

function resolveFontStack(fontId: string, customFamily?: string): string {
  if (customFamily && customFamily.trim()) {
    const clean = customFamily.replace(/['";<>]/g, '').trim();
    return `'${clean}', ${FONT_STACKS.system}`;
  }
  const key = (fontId || 'system').trim();
  if (FONT_STACKS[key]) return FONT_STACKS[key];
  const safe = key.replace(/['";<>]/g, '').trim();
  return safe ? `'${safe}', ${FONT_STACKS.system}` : FONT_STACKS.system;
}

function resolveWeightCss(family: string, wt: number, isCjk: boolean): string {
  const o = resolveOpticalWeight(family, wt, isCjk);
  if (o.stroke) {
    return `font-weight:${o.effWeight ?? wt}; -webkit-text-stroke:${o.stroke} currentColor; paint-order:stroke fill;`;
  }
  return `font-weight:${wt};`;
}

function resolveWeight(mode: CaptionWeightMode | undefined, styleWeight: number): number {
  switch (mode) {
    case 'regular': return 400;
    case 'medium': return 500;
    case 'semibold': return 600;
    case 'bold': return 700;
    default: return styleWeight;
  }
}

interface Optics {
  adaptLight: boolean;
  inkMain: string;
  inkSub: string;
  unreadFactor: number;
  dimOp: string;
  accentRaw: string;
  accent: string;
  accentGlow: (a: number) => string;
  hairline: string;
}

function resolveOptics(
  accentRaw: string,
  lightBg: boolean,
  unreadOpacityPct: number,
): Optics {
  const adaptLight = lightBg;
  const uOp = Math.max(0.18, Math.min(0.88, unreadOpacityPct / 100));
  const inkMain = adaptLight ? '#14171F' : '#F3F4F6';
  const inkSub = adaptLight
    ? `rgba(20,23,31,${Math.max(0.36, Math.min(0.70, uOp * 0.80)).toFixed(2)})`
    : `rgba(236,238,242,${Math.max(0.40, Math.min(0.72, uOp * 0.84)).toFixed(2)})`;
  const accent = adaptiveAccent(accentRaw, adaptLight);
  const accentGlow = (a: number) => adaptiveAccentRgba(accentRaw, a, adaptLight);
  const hairline = adaptLight ? 'rgba(15,23,42,0.12)' : 'rgba(255,255,255,0.14)';
  return {
    adaptLight,
    inkMain,
    inkSub,
    unreadFactor: uOp,
    dimOp: Math.max(0.24, Math.min(0.92, uOp)).toFixed(2),
    accentRaw,
    accent,
    accentGlow,
    hairline,
  };
}

/** Uses pre-computed Rust punctuation-weighted spans when present, with safe fallback. */
function resolveTokens(line: CaptionLinePayload): CaptionTokenSpan[] {
  if (line.tokens && line.tokens.length > 0) {
    return line.tokens;
  }
  const text = line.text || '';
  const pieces = text.match(/([A-Za-z0-9'’-]+|\s+|.)/gu) || (text ? [text] : []);
  const weights = pieces.map((tk) => {
    if (!tk.trim()) return 0.25;
    if (/^[，、；,;]$/.test(tk)) return 1.8;
    if (/^[。！？.!?…—：:]$/.test(tk)) return 2.4;
    return 1.0;
  });
  const total = weights.reduce((a, b) => a + b, 0) || 1;
  let acc = 0;
  return pieces.map((tk, idx) => {
    const startRatio = acc / total;
    acc += weights[idx];
    const endRatio = idx + 1 === pieces.length ? 1 : acc / total;
    return {
      text: tk,
      startRatio,
      endRatio,
      isWhitespace: !tk.trim(),
    };
  });
}

function buildTokenSpansHtml(tokens: CaptionTokenSpan[], cls: string): string {
  return tokens
    .map((tk) => {
      if (tk.isWhitespace || !tk.text.trim()) {
        return esc(tk.text);
      }
      return `<span class="${cls}" data-s="${tk.startRatio.toFixed(4)}" data-e="${tk.endRatio.toFixed(4)}">${esc(tk.text)}</span>`;
    })
    .join('');
}

function resolveSubText(line: CaptionLinePayload, cfg: CaptionConfigPayload): string {
  const rows = cfg.rows ?? 2;
  if (rows < 2) return '';
  const mode = cfg.subMode || 'auto';
  if (mode === 'translation') return line.trans || '';
  if (mode === 'next_line') return line.nextText || '';
  if (mode === 'meta') {
    const parts = [line.bookTitle, line.speaker || line.chapter].filter(Boolean);
    return parts.join(' · ');
  }
  return line.trans || line.nextText || '';
}

function readTokenNodes(host: HTMLElement, selector: string): Array<{ el: HTMLElement; s: number; e: number }> {
  return Array.from(host.querySelectorAll<HTMLElement>(selector)).map((el) => ({
    el,
    s: parseFloat(el.dataset.s || '0'),
    e: parseFloat(el.dataset.e || '1'),
  }));
}

function defaultLabelsFor(uiLang?: string): Required<CaptionLabelsPayload> {
  const tag = (uiLang || '').trim().toLowerCase().replace(/_/g, '-');
  if (tag === 'en' || tag.startsWith('en-')) {
    return {
      prismPeek: 'Translation · Reveal',
      prismBilingual: 'Bilingual',
      nextLine: 'Up next',
      reading: 'Reading',
      prevLine: 'Previous',
      brand: 'Yuyue',
    };
  }
  const parts = tag.split('-');
  if (
    tag.startsWith('zh') &&
    !parts.includes('hans') &&
    (parts.includes('hant') || parts.includes('tw') || parts.includes('hk') || parts.includes('mo'))
  ) {
    return {
      prismPeek: '譯文 · 查看',
      prismBilingual: '雙語對照',
      nextLine: '下句預告',
      reading: '朗讀',
      prevLine: '上一句',
      brand: '語閱',
    };
  }
  return {
    prismPeek: '译文 · 查看',
    prismBilingual: '双语对照',
    nextLine: '下句预告',
    reading: '朗读',
    prevLine: '上一句',
    brand: '语阅',
  };
}

export function renderCaption(
  host: HTMLElement,
  state: CaptionStatePayload,
): (progress: number) => void {
  const sid: CaptionStyleId = STYLE_DEFAULTS[state.style] ? state.style : 'classic';
  const def = STYLE_DEFAULTS[sid];
  const cfg: CaptionConfigPayload = state.config || {};
  const anim: CaptionStyleParams = { ...def.params, ...(cfg.styleParams || {}) };
  const line = state.line;
  const defaultLabels = defaultLabelsFor(state.uiLang);
  const labels = state.labels || {};
  const playing = state.playing !== false;
  const lightBg = !!state.lightBg;
  const lit = !!state.lit;
  const altPeek = !!state.altPeek;
  const animateLine = !!state.animateLine;
  const compact = !!state.compact;
  const isPreview = !!state.previewMode;
  const centered = !!state.centered && sid !== 'margin';
  const rows = cfg.rows ?? 2;

  host.dataset.vertical = sid === 'margin' ? 'true' : 'false';
  host.dataset.centered = centered ? 'true' : 'false';

  const chosenAccent = sanitizeHex(cfg.accentHex, def.accent);
  const opt = resolveOptics(
    chosenAccent,
    lightBg,
    cfg.unreadOpacity ?? 55,
  );

  const fontStack = resolveFontStack(cfg.fontId || def.fontId, cfg.customFontFamily);
  const effWt = resolveWeight(cfg.weightMode, def.weight);
  const captionIsCjk = !line.text || /[\u3400-\u9fff\u3040-\u30ff\uac00-\ud7af]/.test(line.text);
  const effWtCss = resolveWeightCss(fontStack, effWt, captionIsCjk);
  const rawFs = cfg.fontSize ?? def.fontSize;
  const scaleFs = compact
    ? Math.max(14, Math.min(20, Math.round(rawFs * 0.68)))
    : isPreview
      ? sid === 'margin'
        ? Math.max(13, Math.min(18, Math.round(rawFs * 0.62)))
        : sid === 'stage'
          ? Math.max(12.5, Math.min(16, Math.round(rawFs * 0.52)))
          : Math.max(14, Math.min(23, Math.round(rawFs * 0.64)))
      : sid === 'margin'
        ? Math.max(15, Math.min(24, Math.round(rawFs * 0.86)))
        : sid === 'stage'
          ? Math.max(12.5, Math.min(17, Math.round(rawFs * 0.58)))
          : Math.max(16, Math.min(36, Math.round(rawFs * (centered ? 0.96 : 0.88))));
  const subSize = Math.max(11, Math.round(scaleFs * (def.subScale / 100)));
  const trackingVal = cfg.tracking ?? def.tracking;
  const tracking = `${(trackingVal / 100).toFixed(2)}em`;
  const subText = resolveSubText(line, cfg);
  const tokens = resolveTokens(line);
  const nonWsCount = tokens.filter((t) => !t.isWhitespace && t.text.trim()).length || 1;
  const animCls = animateLine ? 'line-in' : '';
  const subOpCss = '0.72';
  const lineIdx = line.lineIndex ?? 0;
  const padStd = 'padding:2px 0;';
  const padWide = 'padding:2px 0;';

  const qRole = (r: string) => host.querySelector<HTMLElement>(`[data-role="${r}"]`);

  // -------------------------------------------------------------------------
  // 1. 歌行 (classic) — Two-Tone Per-Token Karaoke Sweep (wraps cleanly across 2 lines)
  // -------------------------------------------------------------------------
  if (sid === 'classic') {
    const palKey = anim.palette || 'jade';
    const pal = CLASSIC_PALETTES[palKey] || CLASSIC_PALETTES.jade;
    const cols: [string, string] =
      palKey === 'custom'
        ? [sanitizeHex(anim.customTop, opt.accentRaw), sanitizeHex(anim.customBot, opt.accent)]
        : opt.adaptLight
          ? pal.light
          : pal.dark;
    const baseCol = opt.adaptLight ? 'rgba(20,23,31,0.42)' : 'rgba(235,241,248,0.48)';
    const isStag = !!anim.staggered && rows >= 2;
    const topIsActive = !isStag || lineIdx % 2 === 0;
    const otherTxt = subText || line.nextText || '';
    const spans = buildTokenSpansHtml(tokens, 'k-word');

    const activeHtml = (alignCls: string) => `
      <div class="${alignCls}">
        <div class="cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.42; --k-a:${cols[0]}; --k-b:${cols[1]}; --k-off:${baseCol};">${spans}</div>
      </div>`;

    const subHtml = (alignCls: string) =>
      otherTxt
        ? `<div class="${alignCls}" style="margin-top:4px;">
            <div class="cap-trunc" style="font-family:${fontStack}; font-size:${subSize}px; font-weight:500; letter-spacing:${tracking}; color:${opt.adaptLight ? 'rgba(30,41,59,0.68)' : 'rgba(235,241,248,0.72)'}; opacity:${subOpCss};">${esc(otherTxt)}</div>
          </div>`
        : '';

    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 ${animCls}">
          ${
            isStag
              ? topIsActive
                ? activeHtml('cap-tl') + subHtml('cap-tr')
                : subHtml('cap-tl') + activeHtml('cap-tr')
              : activeHtml('cap-tc') + (rows >= 2 ? subHtml('cap-tc') : '')
          }
        </div>
      </div>`;

    const kws = readTokenNodes(host, '.k-word');
    const states = new Int8Array(kws.length).fill(-2);
    const pcts = new Int16Array(kws.length).fill(-1);
    return (p: number) => {
      for (let i = 0; i < kws.length; i++) {
        const k = kws[i];
        if (p >= k.e) {
          if (states[i] !== 1) {
            states[i] = 1;
            pcts[i] = 1000;
            k.el.classList.remove('k-word-unread');
            k.el.classList.add('k-word-done');
          }
        } else if (p <= k.s) {
          if (states[i] !== -1) {
            states[i] = -1;
            pcts[i] = 0;
            k.el.classList.remove('k-word-done');
            k.el.classList.add('k-word-unread');
          }
        } else {
          const f10 = Math.round(((p - k.s) / Math.max(0.0001, k.e - k.s)) * 1000);
          if (states[i] !== 0) {
            states[i] = 0;
            k.el.classList.remove('k-word-unread', 'k-word-done');
          }
          if (pcts[i] !== f10) {
            pcts[i] = f10;
            k.el.style.setProperty('--k-p', `${(f10 / 10).toFixed(1)}%`);
          }
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 2. 浮光 (glow) — Luminous Ambient Bloom + Breathing Float Lift
  // -------------------------------------------------------------------------
  if (sid === 'glow') {
    const spans = buildTokenSpansHtml(tokens, 'glow-ch');
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 ${animCls}">
          <div class="cap-tc cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.42;">${spans}</div>
          ${subText ? `<div class="cap-tc cap-trunc" style="margin-top:6px; font-family:${fontStack}; font-size:${subSize}px; font-weight:400; color:${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const words = readTokenNodes(host, '.glow-ch');
    return (p: number) => {
      for (const w of words) {
        const mid = (w.s + w.e) * 0.5;
        const dist = Math.abs(p - mid);
        const isActive = p >= w.s && p <= w.e;
        const isNear = dist < 1.6 / nonWsCount && p >= w.s - 0.04;
        if (isActive) {
          w.el.style.color = opt.adaptLight ? '#0f172a' : '#ffffff';
          w.el.style.opacity = '1';
          w.el.style.transform = anim.floatLift !== false ? 'translateY(-3px) scale(1.045)' : 'scale(1)';
          w.el.style.textShadow = opt.adaptLight
            ? `0 0 14px ${opt.accentGlow(0.42)}`
            : `0 0 16px ${opt.accentGlow(0.9)}, 0 0 32px ${opt.accentGlow(0.42)}`;
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.opacity = '0.96';
          w.el.style.transform =
            anim.floatLift !== false
              ? isNear
                ? 'translateY(-1.5px) scale(1.015)'
                : 'translateY(-0.5px)'
              : 'none';
          w.el.style.textShadow = opt.adaptLight ? 'none' : '0 0 10px rgba(255,255,255,0.18)';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = opt.dimOp;
          w.el.style.transform = 'translateY(0px) scale(0.99)';
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 3. 景深 (depth) — 3-Line Depth-of-Field Stream
  // -------------------------------------------------------------------------
  if (sid === 'depth') {
    const spans = buildTokenSpansHtml(tokens, 'dep-ch');
    const isCenter = !!anim.centered || centered;
    const alignCls = isCenter ? 'cap-center cap-items-center' : 'cap-tl cap-items-start';
    // Use soft-focus text-shadow instead of CSS filter:blur() + overflow:hidden, which triggers
    // a 1px magenta top-edge GPU seam on macOS transparent WKWebView layers.
    const softBlur = anim.depthBlur !== false;
    const prevInkCss = softBlur
      ? `color:transparent; text-shadow:0 0 2.4px ${opt.inkMain};`
      : `color:${opt.inkMain};`;
    const nextInkCss = softBlur
      ? `color:transparent; text-shadow:0 0 1.3px ${opt.inkMain};`
      : `color:${opt.inkMain};`;
    const prevFs = Math.max(12, Math.round(scaleFs * 0.70));
    const nextFs = Math.max(13, Math.round(scaleFs * 0.76));

    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 cap-col ${alignCls} ${animCls}" style="gap:${isPreview ? 3 : 5}px;">
          ${rows >= 2 && line.prevText ? `<div class="dep-row cap-trunc" style="max-width:92%; padding:2px 0; line-height:1.42; font-family:${fontStack}; font-size:${prevFs}px; font-weight:500; opacity:0.32; ${prevInkCss}">${esc(line.prevText)}</div>` : ''}
          <div class="dep-row cap-full cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.38;">${spans}</div>
          ${line.trans ? `<div class="cap-trunc" style="max-width:92%; font-size:13px; color:${opt.inkSub}; opacity:0.74;">${esc(line.trans)}</div>` : ''}
          ${rows >= 2 && line.nextText ? `<div class="dep-row cap-trunc" style="max-width:94%; padding:2px 0; line-height:1.42; font-family:${fontStack}; font-size:${nextFs}px; font-weight:500; opacity:0.50; ${nextInkCss}">${esc(line.nextText)}</div>` : ''}
        </div>
      </div>`;
    const words = readTokenNodes(host, '.dep-ch');
    return (p: number) => {
      for (const w of words) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.adaptLight ? '#0f172a' : '#ffffff';
          w.el.style.opacity = '1';
          w.el.style.transform = 'translateY(-1.2px) scale(1.02)';
          w.el.style.textShadow = opt.adaptLight ? 'none' : `0 0 14px ${opt.accentGlow(0.5)}`;
        } else if (p > w.e) {
          w.el.style.color = opt.adaptLight ? '#0f172a' : '#ffffff';
          w.el.style.opacity = '0.96';
          w.el.style.transform = 'none';
          w.el.style.textShadow = 'none';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = opt.dimOp;
          w.el.style.transform = 'none';
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 4. 对行 (stagger) — Alternating Left/Right Dual Rows + Light Beam
  // -------------------------------------------------------------------------
  if (sid === 'stagger') {
    const topIsActive = lineIdx % 2 === 0;
    const standbyTxt = line.nextText || subText || '';
    const activeSpans = buildTokenSpansHtml(tokens, 'stag-ch');

    const activeRowHtml = (alignRight: boolean) => `
      <div class="cap-col ${alignRight ? 'cap-items-end cap-tr' : 'cap-items-start cap-tl'}">
        <div class="cap-full cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.4;">${activeSpans}</div>
        ${anim.beam !== false ? `<div class="cap-oh" style="margin-top:6px; height:1.5px; width:192px; max-width:65%; border-radius:99px; background:${opt.hairline};"><div data-role="st-beam" style="height:100%; width:100%; transform-origin:0 50%; transform:scaleX(0.45); border-radius:99px; background:linear-gradient(90deg, transparent 0%, ${opt.accentGlow(0.75)} 70%, ${opt.accent} 100%); box-shadow:0 0 10px ${opt.accentGlow(0.85)};"></div></div>` : ''}
      </div>`;

    const standbyInkCss = anim.softStandby !== false
      ? `color:transparent; text-shadow:0 0 1.1px ${opt.inkSub};`
      : `color:${opt.inkSub};`;
    const standbyRowHtml = (alignRight: boolean) =>
      standbyTxt
        ? `<div class="cap-flex ${alignRight ? 'cap-justify-end cap-tr' : 'cap-justify-start cap-tl'}">
            <div class="cap-trunc" style="max-width:88%; padding:1px 0; line-height:1.42; font-family:${fontStack}; font-size:${Math.max(14, Math.round(scaleFs * 0.78))}px; font-weight:400; letter-spacing:${tracking}; opacity:0.54; ${standbyInkCss}">${alignRight ? '— ' : ''}${esc(standbyTxt)}${!alignRight ? ' —' : ''}</div>
          </div>`
        : '';

    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 cap-col ${animCls}" style="gap:${isPreview ? 5 : 8}px;">
          ${
            rows >= 2
              ? topIsActive
                ? activeRowHtml(false) + standbyRowHtml(true)
                : standbyRowHtml(false) + activeRowHtml(true)
              : activeRowHtml(false)
          }
        </div>
      </div>`;
    const words = readTokenNodes(host, '.stag-ch');
    const beam = qRole('st-beam');
    return (p: number) => {
      if (beam) beam.style.transform = `scaleX(${Math.max(0.06, Math.min(1, p)).toFixed(3)})`;
      for (const w of words) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.accent;
          w.el.style.opacity = '1';
          w.el.style.transform = 'translateY(-1.5px)';
          w.el.style.textShadow = `0 0 12px ${opt.accentGlow(0.7)}`;
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.opacity = '0.96';
          w.el.style.transform = 'none';
          w.el.style.textShadow = 'none';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = opt.dimOp;
          w.el.style.transform = 'none';
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 5. 留白 (quote) — Editorial Corner Quote + Left Filament + Mist Reveal
  // -------------------------------------------------------------------------
  if (sid === 'quote') {
    const spans = buildTokenSpansHtml(tokens, 'q-ch');
    const eyebrowParts = [line.bookTitle, line.speaker || line.chapter].filter(Boolean);
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 cap-row cap-items-stretch ${animCls}" style="gap:${isPreview ? 10 : 14}px;">
          <div class="cap-rel cap-shrink-0" style="width:2px; border-radius:99px; margin:4px 0; background:${opt.hairline};">
            <div data-role="q-thread" class="cap-abs" style="inset:0; transform-origin:50% 0; transform:scaleY(0.4); border-radius:99px; background:linear-gradient(180deg, transparent 0%, ${opt.accentGlow(0.75)} 70%, ${opt.accent} 100%);"></div>
            <div data-role="q-thread-tip" class="cap-abs cap-pe-none" style="inset:0; transform:translate3d(0, -60%, 0);">
              <span class="cap-abs" style="bottom:-2.5px; left:-1.5px; width:5px; height:5px; border-radius:99px; background:${opt.accent}; box-shadow:0 0 8px ${opt.accentGlow(0.95)};"></span>
            </div>
          </div>
          <div class="cap-flex-1">
            ${anim.eyebrow !== false && eyebrowParts.length ? `<div class="cap-row cap-items-center" style="font-size:12px; gap:8px; margin-bottom:6px; color:${opt.inkSub}; letter-spacing:0.15em; opacity:0.64;">${eyebrowParts.map((t) => `<span>${esc(t!)}</span>`).join('<span style="opacity:0.4;">·</span>')}</div>` : ''}
            <div class="cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.58;">${spans}</div>
            ${subText ? `<div class="cap-trunc" style="margin-top:6px; font-family:${fontStack}; font-size:${subSize}px; color:${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
          </div>
        </div>
      </div>`;
    const words = readTokenNodes(host, '.q-ch');
    const qth = qRole('q-thread');
    const qtip = qRole('q-thread-tip');
    return (p: number) => {
      const ratio = Math.max(0.08, Math.min(1, p));
      if (qth) qth.style.transform = `scaleY(${ratio.toFixed(3)})`;
      if (qtip) qtip.style.transform = `translate3d(0, ${((ratio - 1) * 100).toFixed(1)}%, 0)`;
      for (const w of words) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.accent;
          w.el.style.opacity = '1';
          w.el.style.filter = 'none';
          w.el.style.textShadow = `0 0 12px ${opt.accentGlow(0.7)}`;
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.opacity = '0.96';
          w.el.style.filter = 'none';
          w.el.style.textShadow = 'none';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = opt.dimOp;
          w.el.style.filter = anim.mistReveal !== false ? 'blur(0.85px)' : 'none';
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 6. 胶片 (cinema) — 35mm Vintage Film Subtitle + Amber Film Stamp
  // -------------------------------------------------------------------------
  if (sid === 'cinema') {
    const spans = buildTokenSpansHtml(tokens, 'cin-ch');
    const filmTextMain =
      anim.warmTint !== false ? (opt.adaptLight ? '#2b2117' : '#f7e6bf') : opt.inkMain;
    const filmTextDim =
      anim.warmTint !== false
        ? opt.adaptLight
          ? 'rgba(43,33,23,0.44)'
          : 'rgba(247,230,191,0.46)'
        : opt.inkSub;
    const yr = `‘${String(new Date().getFullYear()).slice(-2)}`;
    const stampParts = [yr, line.timeLabel || '00:00', line.chapter || line.bookTitle || ''].filter(Boolean);

    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padWide}">
        <div class="cap-rel cap-z10 cap-tc ${animCls}">
          ${anim.filmStamp !== false ? `<div class="cap-row cap-items-center cap-mono" style="margin-bottom:4px; gap:8px; font-size:12px; letter-spacing:0.22em; color:${opt.adaptLight ? '#c2410c' : '#fb923c'}; opacity:0.86;">${stampParts.map((t) => `<span>${esc(t)}</span>`).join('<span>·</span>')}</div>` : ''}
          <div class="cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.45;">${spans}</div>
          ${subText ? `<div class="cap-trunc" style="margin-top:6px; font-family:${fontStack}; font-size:${subSize}px; letter-spacing:0.06em; color:${filmTextDim};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const chs = readTokenNodes(host, '.cin-ch');
    return (p: number) => {
      for (const w of chs) {
        if (p >= w.s) {
          w.el.style.color = filmTextMain;
          w.el.style.opacity = '1';
        } else {
          w.el.style.color = filmTextDim;
          w.el.style.opacity = '0.58';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 7. 打字机 (typewriter) — Literary Caret Reveal + Chapter Stamp
  // -------------------------------------------------------------------------
  if (sid === 'typewriter') {
    const slipStyle = anim.paperSlip
      ? opt.adaptLight
        ? 'background:rgba(255,255,255,0.72); border:0.5px solid rgba(30,35,41,0.10); border-radius:10px; padding:8px 12px;'
        : 'background:rgba(255,255,255,0.06); border:0.5px solid rgba(255,255,255,0.10); border-radius:10px; padding:8px 12px;'
      : padStd;
    const headerLeft = [line.bookTitle, line.speaker || line.chapter].filter(Boolean).join(' · ');
    const brandFallback = labels.brand || defaultLabels.brand;
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${slipStyle}">
        <div class="cap-rel cap-z10 ${animCls}">
          ${anim.stamp !== false && (headerLeft || line.timeLabel) ? `<div class="cap-row cap-items-center cap-justify-between cap-mono" style="margin-bottom:6px; font-size:12px; color:${opt.inkSub}; opacity:${subOpCss};"><span>[ ${esc(headerLeft || brandFallback)} ]</span><span>${esc(line.timeLabel || '')}</span></div>` : ''}
          <div style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.55; color:${opt.inkMain}; min-height:1.6em;">
            <span data-role="tw-typed"></span><span class="tw-caret ${playing ? 'playing' : ''}" style="background:${opt.accent}; box-shadow:0 0 8px ${opt.accentGlow(0.85)};"></span>
          </div>
          ${subText ? `<div class="cap-trunc cap-mono" style="margin-top:6px; font-size:12px; color:${opt.inkSub}; opacity:0.50;">› ${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const typedEl = qRole('tw-typed');
    return (p: number) => {
      if (!typedEl) return;
      const targetP = Math.min(1, p * 1.04 + 0.02);
      let out = '';
      for (const tk of tokens) {
        if (targetP >= tk.startRatio) {
          out += tk.text;
        } else {
          break;
        }
      }
      if (!out && tokens.length > 0) out = tokens[0].text;
      typedEl.textContent = out;
    };
  }

  // -------------------------------------------------------------------------
  // 8. 荧光 (marker) — Watercolor Study Highlighter Wash
  // -------------------------------------------------------------------------
  if (sid === 'marker') {
    const spans = buildTokenSpansHtml(tokens, 'mk-ch');
    const brushFill = opt.adaptLight ? rgba(opt.accentRaw, 0.34) : rgba(opt.accentRaw, 0.28);
    const brushHot = opt.adaptLight ? rgba(opt.accentRaw, 0.54) : rgba(opt.accentRaw, 0.44);
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 cap-tc ${animCls}">
          <div class="cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.52;">${spans}</div>
          ${subText ? `<div class="cap-trunc" style="margin-top:6px; font-family:${fontStack}; font-size:${subSize}px; color:${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const chs = readTokenNodes(host, '.mk-ch');
    return (p: number) => {
      for (const w of chs) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.adaptLight ? '#0f172a' : '#ffffff';
          w.el.style.opacity = '1';
          w.el.style.backgroundColor = anim.underlineOnly ? 'transparent' : brushHot;
          w.el.style.borderBottom = anim.underlineOnly ? `2.5px solid ${opt.accent}` : 'none';
          w.el.style.textShadow = 'none';
        } else if (p > w.e) {
          w.el.style.color = opt.adaptLight ? '#0f172a' : '#ffffff';
          w.el.style.opacity = '0.96';
          w.el.style.backgroundColor = anim.underlineOnly ? 'transparent' : brushFill;
          w.el.style.borderBottom = anim.underlineOnly ? `2px solid ${opt.accentGlow(0.7)}` : 'none';
          w.el.style.textShadow = 'none';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = opt.dimOp;
          w.el.style.backgroundColor = 'transparent';
          w.el.style.borderBottom = 'none';
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 9. 声潮 (wave) — Minimal Live Soundwave Horizon
  // -------------------------------------------------------------------------
  if (sid === 'wave') {
    const spans = buildTokenSpansHtml(tokens, 'sw-ch');
    const baseHeights = [5, 9, 13, 7, 14, 10, 6, 15, 11, 8, 14, 16, 9, 12, 15, 7, 13, 10, 14, 8, 11, 6, 13, 9, 12, 7, 10, 5];
    const requestedBars = Math.max(12, Math.min(36, anim.bars || 28));
    const barCount = isPreview ? Math.min(18, requestedBars) : requestedBars;
    const barsHtml = Array.from({ length: barCount }, (_, i) => {
      const h = baseHeights[i % baseHeights.length];
      return `<span class="wave-bar ${playing ? 'playing' : ''}" data-wi="${i}" style="height:${h}px; --wd:${520 + (i % 5) * 110}ms; --wdel:${(i % 7) * 80}ms; background:${opt.hairline};"></span>`;
    }).join('');
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 cap-col cap-items-start ${animCls}">
          <div class="cap-tc cap-wrap cap-full" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.42;">${spans}</div>
          <div class="cap-row cap-items-center" style="margin:${isPreview ? '7px' : '10px'} 0; gap:${isPreview ? 4 : 5}px; height:16px;">${barsHtml}</div>
          ${subText ? `<div class="cap-tc cap-trunc cap-full" style="font-family:${fontStack}; font-size:${subSize}px; color:${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const chs = readTokenNodes(host, '.sw-ch');
    const bars = Array.from(host.querySelectorAll<HTMLElement>('.wave-bar'));
    return (p: number) => {
      const litBars = Math.round(p * bars.length);
      bars.forEach((b, i) => {
        if (i < litBars) {
          b.style.backgroundColor = opt.accent;
          b.style.opacity = '0.95';
          b.style.boxShadow = `0 0 8px ${opt.accentGlow(0.65)}`;
        } else {
          b.style.backgroundColor = opt.hairline;
          b.style.opacity = '0.45';
          b.style.boxShadow = 'none';
        }
      });
      for (const w of chs) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.accent;
          w.el.style.opacity = '1';
          w.el.style.textShadow = `0 0 12px ${opt.accentGlow(0.7)}`;
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.opacity = '0.95';
          w.el.style.textShadow = 'none';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = opt.dimOp;
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 10. 焦段 (swiss) — Swiss Editorial Weight Contrast (800 vs 200)
  // -------------------------------------------------------------------------
  if (sid === 'swiss') {
    const spans = buildTokenSpansHtml(tokens, 'sw-ch');
    const seqStr = line.seqLabel || String(lineIdx + 1).padStart(2, '0');
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 ${animCls}">
          ${anim.indexTag !== false ? `<div class="cap-row cap-items-center cap-mono" style="margin-bottom:4px; gap:10px; font-size:12px; color:${opt.inkSub}; opacity:${subOpCss};"><span style="color:${opt.accent}; font-weight:600;">${esc(seqStr)}</span><span style="width:24px; height:1px; background:${opt.hairline};"></span><span>${esc(line.bookTitle || '')}</span></div>` : ''}
          <div class="cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; font-weight:600; letter-spacing:${tracking}; line-height:1.45;">${spans}</div>
          ${subText ? `<div class="cap-trunc" style="margin-top:6px; font-family:${fontStack}; font-size:${subSize}px; font-weight:300; color:${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const chs = readTokenNodes(host, '.sw-ch');
    return (p: number) => {
      for (const w of chs) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.adaptLight ? '#0f172a' : '#ffffff';
          w.el.style.opacity = '1';
          w.el.style.transform = 'scale(1.06)';
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.opacity = '0.92';
          w.el.style.transform = 'scale(1)';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = String(Math.min(0.45, parseFloat(opt.dimOp) || 0.38));
          w.el.style.transform = 'scale(0.97)';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 11. 点阵 (matrix) — Dot-Matrix LED Readout
  // -------------------------------------------------------------------------
  if (sid === 'matrix') {
    const spans = buildTokenSpansHtml(tokens, 'mx-ch');
    const dotCount = isPreview ? 16 : 24;
    const dotsHtml = Array.from(
      { length: dotCount },
      (_, i) => `<span class="mx-dot" data-di="${i}" style="background:${opt.hairline};"></span>`,
    ).join('');
    const metaRight = [line.bookTitle, line.speaker || line.chapter].filter(Boolean).join(' · ');
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 ${animCls}">
          ${anim.ledDot !== false ? `<div class="cap-row cap-items-center cap-justify-between cap-mono" style="margin-bottom:6px; font-size:12px; letter-spacing:0.12em; color:${opt.inkSub};"><span class="cap-row cap-items-center" style="gap:8px;"><span style="width:8px; height:8px; border-radius:99px; background:${opt.accent}; box-shadow:0 0 8px ${opt.accentGlow(0.9)};"></span><span data-role="mx-state" style="color:${opt.accent};">${playing ? 'PLAY' : 'PAUSE'}</span><span style="opacity:0.65;">${esc(line.timeLabel || '')}</span></span><span style="opacity:0.55;">${esc(metaRight)}</span></div>` : ''}
          <div class="cap-wrap" style="font-family:'SF Mono', ui-monospace, ${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.48;">${spans}</div>
          ${anim.pixelBar !== false ? `<div class="cap-row cap-items-center" style="margin-top:10px; gap:4px;">${dotsHtml}</div>` : ''}
          ${subText ? `<div class="cap-trunc cap-mono" style="margin-top:6px; font-size:12px; color:${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const chs = readTokenNodes(host, '.mx-ch');
    const dots = Array.from(host.querySelectorAll<HTMLElement>('.mx-dot'));
    return (p: number) => {
      const litDots = Math.round(p * dots.length);
      dots.forEach((d, i) => {
        if (i < litDots) {
          d.style.backgroundColor = opt.accent;
          d.style.boxShadow = `0 0 7px ${opt.accentGlow(0.75)}`;
        } else {
          d.style.backgroundColor = opt.hairline;
          d.style.boxShadow = 'none';
        }
      });
      for (const w of chs) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.accent;
          w.el.style.opacity = '1';
          w.el.style.textShadow = `0 0 10px ${opt.accentGlow(0.75)}`;
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.opacity = '0.96';
          w.el.style.textShadow = 'none';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = opt.dimOp;
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 12. 雾现 (mist) — Japanese MV Progressive Gaussian Mist Reveal
  // -------------------------------------------------------------------------
  if (sid === 'mist') {
    const spans = buildTokenSpansHtml(tokens, 'fog-ch');
    const maxFog = anim.fogAmount ?? 3.4;
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padWide}">
        <div class="cap-rel cap-z10 cap-tc ${animCls}">
          <div class="cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.48;">${spans}</div>
          ${subText ? `<div class="cap-trunc" style="margin-top:8px; padding:1px 0; line-height:1.42; font-family:${fontStack}; font-size:${subSize}px; color:transparent; text-shadow:0 0 1.3px ${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const chs = readTokenNodes(host, '.fog-ch');
    const reduceFog =
      typeof window !== 'undefined' &&
      typeof window.matchMedia === 'function' &&
      window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    return (p: number) => {
      for (const w of chs) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.adaptLight ? '#0f172a' : '#ffffff';
          w.el.style.opacity = '1';
          if (w.el.dataset.blur !== '0') {
            w.el.dataset.blur = '0';
            w.el.style.filter = 'none';
          }
          w.el.style.textShadow = opt.adaptLight ? 'none' : '0 0 14px rgba(255,255,255,0.4)';
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.opacity = '0.92';
          if (w.el.dataset.blur !== '0') {
            w.el.dataset.blur = '0';
            w.el.style.filter = 'none';
          }
          w.el.style.textShadow = 'none';
        } else {
          const ahead = Math.min(1, (w.s - p) * 3.5);
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = (0.48 - ahead * 0.2).toFixed(2);
          const nextBlur = reduceFog ? '0' : (Math.round((0.8 + ahead * maxFog) * 2) / 2).toFixed(1);
          if (w.el.dataset.blur !== nextBlur) {
            w.el.dataset.blur = nextBlur;
            w.el.style.filter = nextBlur === '0' ? 'none' : `blur(${nextBlur}px)`;
          }
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 13. 诗行 (verse) — Zen Wide-Tracked Poetic Verse
  // -------------------------------------------------------------------------
  if (sid === 'verse') {
    const spans = buildTokenSpansHtml(tokens, 'po-ch');
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padWide}">
        <div class="cap-rel cap-z10 cap-col cap-items-start ${animCls}">
          ${anim.ornament !== false ? `<span style="width:6px; height:6px; border-radius:99px; margin-bottom:8px; background:${opt.accent}; box-shadow:0 0 8px ${opt.accentGlow(0.75)};"></span>` : ''}
          <div class="cap-tc cap-wrap cap-full" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.6;">${spans}</div>
          ${anim.ornament !== false ? `<div style="margin-top:8px; width:144px; height:1px; background:linear-gradient(90deg, ${opt.hairline} 0%, transparent 100%);"></div>` : ''}
          ${subText ? `<div class="cap-tc cap-trunc cap-full" style="margin-top:6px; font-family:${fontStack}; font-size:${subSize}px; letter-spacing:0.12em; color:${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const chs = readTokenNodes(host, '.po-ch');
    return (p: number) => {
      for (const w of chs) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.accent;
          w.el.style.opacity = '1';
          w.el.style.textShadow = `0 0 10px ${opt.accentGlow(0.55)}`;
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.opacity = '0.94';
          w.el.style.textShadow = 'none';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.opacity = opt.dimOp;
          w.el.style.textShadow = 'none';
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 14. 墨光 (ink) — Literary Ink Bloom + Tapered Glow Thread
  // -------------------------------------------------------------------------
  if (sid === 'ink') {
    const spans = buildTokenSpansHtml(tokens, 'ink-ch');
    const glowPx = anim.glow ?? 16;
    const liftScale = anim.lift ?? 1.08;
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 ${animCls}">
          <div class="cap-tc cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.42;">${spans}</div>
          ${anim.progressThread !== false ? `<div class="cap-oh" style="margin:8px 0 0; max-width:72%; height:1.5px; border-radius:99px; background:${opt.hairline};"><div data-role="ink-thread" style="height:100%; width:100%; transform-origin:0 50%; transform:scaleX(0.4); border-radius:99px; background:linear-gradient(90deg, transparent 0%, ${opt.accentGlow(0.65)} 65%, ${opt.accent} 100%); box-shadow:0 0 10px ${opt.accentGlow(0.8)};"></div></div>` : ''}
          ${subText ? `<div class="cap-tc cap-trunc" style="margin-top:6px; padding:1px 0; line-height:1.42; font-family:${fontStack}; font-size:${subSize}px; color:transparent; text-shadow:0 0 1.3px ${opt.inkSub}; opacity:${subOpCss};">${esc(subText)}</div>` : ''}
        </div>
      </div>`;
    const words = readTokenNodes(host, '.ink-ch');
    const thread = qRole('ink-thread');
    return (p: number) => {
      if (thread) thread.style.transform = `scaleX(${Math.max(0.04, Math.min(1, p)).toFixed(3)})`;
      for (const w of words) {
        if (p >= w.s && p <= w.e) {
          w.el.style.color = opt.accent;
          w.el.style.transform = `translateY(-1.5px) scale(${liftScale})`;
          w.el.style.textShadow = `0 0 ${glowPx}px ${opt.accentGlow(0.75)}`;
          w.el.style.opacity = '1';
        } else if (p > w.e) {
          w.el.style.color = opt.inkMain;
          w.el.style.transform = 'scale(1)';
          w.el.style.textShadow = 'none';
          w.el.style.opacity = '0.95';
        } else {
          w.el.style.color = opt.inkSub;
          w.el.style.transform = 'scale(0.99)';
          w.el.style.textShadow = 'none';
          w.el.style.opacity = opt.dimOp;
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 15. 双语镜 (prism) — Bilingual Prism with Hover / Option-Key Blur Peek
  // -------------------------------------------------------------------------
  if (sid === 'prism') {
    const row2Text = line.trans || line.nextText || '';
    const spans = buildTokenSpansHtml(tokens, 'k-word');
    const blurEnabled = anim.blurPeek !== false;
    const peekBlurred = blurEnabled && !lit && !altPeek;
    const badgeLabel = line.trans
      ? blurEnabled
        ? labels.prismPeek || defaultLabels.prismPeek
        : labels.prismBilingual || defaultLabels.prismBilingual
      : labels.nextLine || defaultLabels.nextLine;
    host.innerHTML = `
      <div class="cap-rel cap-full" style="${padStd}">
        <div class="cap-rel cap-z10 ${animCls}">
          <div class="cap-tc cap-wrap" style="font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; --k-a:${opt.inkMain}; --k-b:${opt.accent}; --k-off:${opt.inkSub};">${spans}</div>
          ${
            rows >= 2 && row2Text
              ? `<div class="cap-row cap-items-center" style="margin:6px 0; gap:8px;">
                  ${anim.langBadge !== false ? `<span style="font-size:${isPreview ? 10 : 11}px; padding:1px 7px; border-radius:99px; color:${opt.inkSub}; border:1px solid ${opt.hairline};">${esc(badgeLabel)}</span>` : ''}
                  <span style="height:1px; flex:1; max-width:${isPreview ? 72 : 110}px; background:${opt.hairline};"></span>
                </div>
                <div class="cap-tc cap-trunc" style="padding:5px 0; margin:-3px 0; font-family:${fontStack}; font-size:${subSize}px; color:${opt.accent}; font-style:${anim.slantSub !== false ? 'italic' : 'normal'};"><span data-role="prism-sub-row" data-blur-peek="${blurEnabled ? '1' : '0'}" class="prism-peek" style="display:inline-block; filter:${peekBlurred ? 'blur(5px)' : 'blur(0px)'}; opacity:${peekBlurred ? 0.68 : 0.96};">${esc(row2Text)}</span></div>`
              : ''
          }
        </div>
      </div>`;
    const kws = readTokenNodes(host, '.k-word');
    const states = new Int8Array(kws.length).fill(-2);
    const pcts = new Int16Array(kws.length).fill(-1);
    return (p: number) => {
      for (let i = 0; i < kws.length; i++) {
        const k = kws[i];
        if (p >= k.e) {
          if (states[i] !== 1) {
            states[i] = 1;
            pcts[i] = 1000;
            k.el.classList.remove('k-word-unread');
            k.el.classList.add('k-word-done');
          }
        } else if (p <= k.s) {
          if (states[i] !== -1) {
            states[i] = -1;
            pcts[i] = 0;
            k.el.classList.remove('k-word-done');
            k.el.classList.add('k-word-unread');
          }
        } else {
          const f10 = Math.round(((p - k.s) / Math.max(0.0001, k.e - k.s)) * 1000);
          if (states[i] !== 0) {
            states[i] = 0;
            k.el.classList.remove('k-word-unread', 'k-word-done');
          }
          if (pcts[i] !== f10) {
            pcts[i] = f10;
            k.el.style.setProperty('--k-p', `${(f10 / 10).toFixed(1)}%`);
          }
        }
      }
    };
  }

  // -------------------------------------------------------------------------
  // 16. 声剧 (stage) — Multi-Role Audio Drama Bubbles + Deterministic Avatar
  // -------------------------------------------------------------------------
  if (sid === 'stage') {
    const tn = opt.adaptLight
      ? {
          bgAct: 'rgba(20,23,31,0.06)',
          bgDim: 'rgba(20,23,31,0.03)',
          bdr: 'rgba(20,23,31,0.10)',
          txt: '#14171F',
          sheen: 'rgba(20,23,31,0.05)',
        }
      : {
          bgAct: 'rgba(255,255,255,0.09)',
          bgDim: 'rgba(255,255,255,0.04)',
          bdr: 'rgba(255,255,255,0.12)',
          txt: '#ECEEF2',
          sheen: 'rgba(255,255,255,0.12)',
        };
    const speaker = line.speaker || line.chapter || labels.reading || defaultLabels.reading;
    const av = line.speakerAvatar || Array.from(speaker)[0] || '读';
    const avBg = sanitizeHex(line.speakerColor, '#3D566E');
    const right = line.speakerSide === 'right';

    const pair: Array<{ txt: string; spk: string; av: string; bg: string; right: boolean; act: boolean }> = [];
    if (rows >= 2 && !isPreview && line.prevText) {
      const prevLabel = line.bookTitle || labels.prevLine || defaultLabels.prevLine;
      pair.push({
        txt: line.prevText,
        spk: prevLabel,
        av: Array.from(prevLabel)[0] || '·',
        bg: '#526378',
        right: !right,
        act: false,
      });
    }
    pair.push({ txt: line.text, spk: speaker, av, bg: avBg, right, act: true });

    const avDim = isPreview ? 26 : 30;
    const bubblesHtml = pair
      .map((item) => {
        const avHtml = `<div class="cap-shrink-0 cap-row cap-items-center cap-justify-center" style="width:${avDim}px; height:${avDim}px; border-radius:99px; font-size:${isPreview ? 11 : 12}px; font-weight:600; color:#fff; background:${esc(item.bg)};">${esc(item.av)}</div>`;
        const eq =
          item.act && anim.waveform !== false
            ? `<span class="eq-bars ${playing ? 'playing' : ''}" style="color:${opt.accent};"><i></i><i></i><i></i><i></i></span>`
            : '';
        return `
          <div class="cap-row cap-items-end ${item.right ? 'cap-justify-end' : 'cap-justify-start'}" style="gap:8px; opacity:${item.act ? 1 : 0.56}; transform:${item.act ? 'scale(1)' : 'scale(0.96)'};">
            ${!item.right ? avHtml : ''}
            <div class="cap-col ${item.right ? 'cap-items-end' : 'cap-items-start'}" style="max-width:${isPreview ? '84%' : '78%'};">
              <div class="cap-row cap-items-center" style="gap:6px; margin-bottom:4px; padding:0 4px; font-size:${isPreview ? 11 : 12}px; color:${opt.inkMain};"><span style="font-weight:500;">${esc(item.spk)}</span>${eq}</div>
              <div class="cap-rel cap-oh" style="padding:${isPreview ? '7px 11px' : '9px 13px'}; background:${item.act ? tn.bgAct : tn.bgDim}; color:${tn.txt}; border:1px solid ${tn.bdr}; border-radius:${item.right ? '16px 16px 5px 16px' : '16px 16px 16px 5px'}; font-family:${fontStack}; font-size:${scaleFs}px; line-height:1.45;">
                ${item.act && anim.shimmer !== false ? `<div class="stage-sheen ${playing ? 'playing' : ''}" style="background:linear-gradient(105deg,transparent 0%,${tn.sheen} 48%,transparent 100%);"></div>` : ''}
                <div class="cap-rel cap-z10" ${item.act ? 'data-role="stage-live-txt"' : ''}>${esc(item.txt)}</div>
              </div>
            </div>
            ${item.right ? avHtml : ''}
          </div>`;
      })
      .join('');

    host.innerHTML = `<div class="cap-rel cap-full" style="padding:2px 0;"><div class="cap-rel cap-z10 cap-col ${animCls}" style="gap:${isPreview ? 6 : 8}px;">${bubblesHtml}</div></div>`;
    const liveEl = qRole('stage-live-txt');
    return (p: number) => {
      if (!liveEl) return;
      const targetP = Math.min(1, p * 1.08 + 0.06);
      let out = '';
      for (const tk of tokens) {
        if (targetP >= tk.startRatio) out += tk.text;
        else break;
      }
      if (!out && tokens.length > 0) out = tokens[0].text;
      liveEl.textContent = out;
    };
  }

  // -------------------------------------------------------------------------
  // 17. 竖笺 (margin) — Vertical Card Column (`vertical-rl`)
  // -------------------------------------------------------------------------
  const vSub = subText ? Array.from(subText).slice(0, isPreview ? 10 : 18).join('') : '';
  const metaLabel = line.speaker || line.chapter || line.bookTitle || '';
  const isLeftDock = anim.dockSide === 'left';
  const sliced = isPreview && tokens.length > 10 ? tokens.slice(0, 10) : tokens;
  const maxEnd = sliced.length > 0 ? Math.max(0.01, sliced[sliced.length - 1].endRatio) : 1;
  const vTokens =
    isPreview && tokens.length > 10
      ? sliced.map((t) => ({ ...t, startRatio: t.startRatio / maxEnd, endRatio: t.endRatio / maxEnd }))
      : sliced;
  const vSpans = buildTokenSpansHtml(vTokens, 'v-ch');

  host.innerHTML = `
    <div class="cap-rel cap-full cap-hfull cap-col cap-items-center cap-justify-between" style="padding:${isLeftDock ? '8px 4px 6px 16px' : '8px 16px 6px 4px'};">
      ${anim.progressThread !== false ? `<div class="cap-abs cap-z10" style="top:8px; bottom:8px; ${isLeftDock ? 'left:2px;' : 'right:2px;'} width:1.5px; border-radius:99px; background:${opt.hairline};"><div data-role="v-thread" class="cap-abs" style="inset:0; transform-origin:50% 0; transform:scaleY(0.4); border-radius:99px; background:linear-gradient(180deg, transparent 0%, ${opt.accentGlow(0.7)} 75%, ${opt.accent} 100%);"></div><div data-role="v-thread-tip" class="cap-abs cap-pe-none" style="inset:0; transform:translate3d(0, -60%, 0);"><span class="cap-abs" style="bottom:-2.5px; left:-1.75px; width:5px; height:5px; border-radius:99px; background:${opt.accent}; box-shadow:0 0 8px ${opt.accentGlow(0.95)};"></span></div></div>` : ''}
      <div class="cap-rel cap-z10 cap-flex-1 cap-row cap-items-start cap-justify-center cap-oh ${animCls}" style="gap:${isPreview ? 10 : 12}px;">
        ${vSub ? `<div class="v-text v-sub-col cap-oh" style="font-size:${isPreview ? 11 : 11.5}px; max-height:100%; padding-top:4px; font-family:${fontStack}; color:${opt.inkSub}; letter-spacing:0.12em; opacity:${subOpCss};">${esc(vSub)}</div>` : ''}
        <div class="v-text v-main-col cap-oh" style="max-height:100%; font-family:${fontStack}; font-size:${scaleFs}px; ${effWtCss} letter-spacing:${tracking}; line-height:1.56;">${vSpans}</div>
        ${anim.metaTag !== false && metaLabel ? `<div class="cap-col cap-items-center cap-shrink-0" style="gap:8px; padding-top:4px; color:${opt.inkSub};"><span style="width:6px; height:6px; border-radius:99px; background:${opt.accent};"></span><span style="width:1px; height:12px; background:${opt.hairline};"></span><span class="v-col-tag" style="font-family:${fontStack}; color:${opt.inkMain};">${esc(metaLabel)}</span></div>` : ''}
      </div>
    </div>`;

  const vchs = readTokenNodes(host, '.v-ch');
  const vth = qRole('v-thread');
  const vtip = qRole('v-thread-tip');
  return (p: number) => {
    const ratio = Math.max(0.06, Math.min(1, p));
    if (vth) vth.style.transform = `scaleY(${ratio.toFixed(3)})`;
    if (vtip) vtip.style.transform = `translate3d(0, ${((ratio - 1) * 100).toFixed(1)}%, 0)`;
    for (const w of vchs) {
      if (p >= w.s && p <= w.e) {
        w.el.style.color = opt.accent;
        w.el.style.opacity = '1';
        w.el.style.textShadow = `0 0 12px ${opt.accentGlow(0.7)}`;
      } else if (p > w.e) {
        w.el.style.color = opt.inkMain;
        w.el.style.opacity = '0.94';
        w.el.style.textShadow = 'none';
      } else {
        w.el.style.color = opt.inkSub;
        w.el.style.opacity = opt.dimOp;
        w.el.style.textShadow = 'none';
      }
    }
  };
}
