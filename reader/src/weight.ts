// Runtime font-weight capability probe for single-weight and partial-weight CJK fonts
// (e.g. Windows SimSun / STSong / KaiTi or static two-cut webfonts).
//
// True variable and multi-weight faces (Noto Serif SC VF, Songti SC, PingFang SC) render each
// weight natively and are left untouched. When the active face maps multiple weights to the same
// glyph outlines (or has weak synthetic bold), optical stroke / ink compensation supplies clean,
// strictly monotonic steps across 300 / 400 / 500 / 600 / 700.

export interface WeightProfile {
  r3: number;
  r5: number;
  r6: number;
  r7: number;
  rS6: number;
}

export interface OpticalWeight {
  /** Effective CSS font-weight when different from the requested weight (null = keep requested). */
  effWeight: number | null;
  /** Synthesis mode: 'light' (subtle ink softening), 'stroke' (optical stroke, native bold on <b>),
   *  'stroke-bold' (optical stroke where <b> also steps up stroke). */
  mode: 'light' | 'stroke' | 'stroke-bold' | null;
  /** Optical stroke width in em (e.g. '0.015em'), or null when unused. */
  stroke: string | null;
}

const CW = 240;
const CH = 60;
const PROBE_PX = 24;
const CJK_SAMPLE = '永国龙繁严寒';
const LATIN_SAMPLE = 'Hamburgefonstiv';
const CJK_RE = /[\u3400-\u9fff\u3040-\u30ff\uac00-\ud7af]/;

const STROKE_500 = 0.015;
const STROKE_600 = 0.027;
const STROKE_700 = 0.042;

let ctx: CanvasRenderingContext2D | null | undefined;
let cache: { [key: string]: WeightProfile | null } = {};

const fonts = (document as unknown as { fonts?: EventTarget & { status?: string } }).fonts;
if (fonts && fonts.addEventListener) {
  fonts.addEventListener('loadingdone', () => {
    cache = {};
  });
}

function context(): CanvasRenderingContext2D | null {
  if (ctx === undefined) {
    const c = document.createElement('canvas');
    c.width = CW;
    c.height = CH;
    ctx = c.getContext ? (c.getContext('2d', { willReadFrequently: true }) as CanvasRenderingContext2D | null) : null;
  }
  return ctx;
}

function measureInk(c: CanvasRenderingContext2D, family: string, weight: number, sample: string, strokeEm = 0): number {
  c.clearRect(0, 0, CW, CH);
  c.fillStyle = '#000';
  c.textBaseline = 'alphabetic';
  c.font = `${weight} ${PROBE_PX}px ${family}`;
  if (strokeEm > 0) {
    c.strokeStyle = '#000';
    c.lineWidth = PROBE_PX * strokeEm;
    c.strokeText(sample, 4, 42);
  }
  c.fillText(sample, 4, 42);
  let d: Uint8ClampedArray;
  try {
    d = c.getImageData(0, 0, CW, CH).data;
  } catch {
    return 0;
  }
  let sum = 0;
  for (let i = 3; i < d.length; i += 4) sum += d[i];
  return sum;
}

export function probeFontWeights(family: string, isCjk = true): WeightProfile | null {
  if (!family) return null;
  const sample = isCjk ? CJK_SAMPLE : LATIN_SAMPLE;
  const key = (isCjk ? 'c|' : 'l|') + family;
  const loading = fonts && fonts.status === 'loading';
  if (!loading && key in cache) return cache[key];
  const c = context();
  if (!c) return null;
  const i400 = measureInk(c, family, 400, sample);
  if (i400 <= 0) return null;
  const profile: WeightProfile = {
    r3: measureInk(c, family, 300, sample) / i400,
    r5: measureInk(c, family, 500, sample) / i400,
    r6: measureInk(c, family, 600, sample) / i400,
    r7: measureInk(c, family, 700, sample) / i400,
    rS6: measureInk(c, family, 400, sample, STROKE_600) / i400,
  };
  if (!loading) cache[key] = profile;
  return profile;
}

export function resolveOpticalWeight(family: string, targetWeight: number, isCjk = true): OpticalWeight {
  const none: OpticalWeight = { effWeight: null, mode: null, stroke: null };
  if (!isFinite(targetWeight) || (targetWeight >= 350 && targetWeight < 450)) return none;
  const p = probeFontWeights(family, isCjk);
  if (!p) return none;

  const hasNative600 = p.r6 >= 1.12 && p.r6 <= p.r7 - 0.06;
  const strongNativeBold = p.r7 >= 1.2 && (hasNative600 || p.r7 >= p.rS6 + 0.08);
  const strokeMode: 'stroke' | 'stroke-bold' = strongNativeBold ? 'stroke' : 'stroke-bold';

  if (targetWeight < 350) {
    return p.r3 <= 0.94 ? none : { effWeight: null, mode: 'light', stroke: null };
  }
  if (targetWeight < 550) {
    return p.r5 >= 1.06 ? none : { effWeight: null, mode: strokeMode, stroke: `${STROKE_500}em` };
  }
  if (targetWeight < 650) {
    if (hasNative600) return none;
    // Drop effective weight to 400 so single-weight / two-cut fonts don't jump straight to 700 at 600.
    return { effWeight: 400, mode: strokeMode, stroke: `${STROKE_600}em` };
  }
  if (strongNativeBold) return none;
  return { effWeight: 400, mode: 'stroke-bold', stroke: `${STROKE_700}em` };
}

/** Detects whether the active body font lacks the requested weight step and sets optical
 *  fallback tokens (`data-yy-fw-syn`, `--yy-fw-eff`, `--yy-fw-stroke`) on `<html>`. */
export function fitFontWeight(content: HTMLElement): void {
  const root = document.documentElement;
  const clear = (): void => {
    root.removeAttribute('data-yy-fw-syn');
    root.style.removeProperty('--yy-fw-eff');
    root.style.removeProperty('--yy-fw-stroke');
  };
  if (root.getAttribute('data-yy-fw') !== '1') {
    clear();
    return;
  }
  const fw = parseInt(root.style.getPropertyValue('--yy-fw').trim(), 10);
  if (!isFinite(fw) || (fw >= 350 && fw < 450)) {
    clear();
    return;
  }
  const sampleEl = (content.querySelector('.yy-w') as HTMLElement | null) || document.body;
  if (!sampleEl) {
    clear();
    return;
  }
  const family = getComputedStyle(sampleEl).fontFamily;
  const text = (sampleEl.textContent || '').replace(/\s+/g, '').slice(0, 48);
  const lang = (root.getAttribute('lang') || '').toLowerCase();
  const isCjk = text ? CJK_RE.test(text) : !lang.startsWith('en');

  const opt = resolveOpticalWeight(family, fw, isCjk);
  if (!opt.mode) {
    clear();
    return;
  }
  root.setAttribute('data-yy-fw-syn', opt.mode);
  if (opt.effWeight != null) root.style.setProperty('--yy-fw-eff', String(opt.effWeight));
  else root.style.removeProperty('--yy-fw-eff');
  if (opt.stroke) root.style.setProperty('--yy-fw-stroke', opt.stroke);
  else root.style.removeProperty('--yy-fw-stroke');
}
