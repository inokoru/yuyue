// yy.applySettings: maps the camelCase keys of contract §4 onto the <html> attributes and
// custom properties of §2. A missing key keeps its value; null (or 'auto') falls back to the
// paper default, or to the template default for keys that have no paper default.

export interface Settings {
  paper?: string | null;
  /** 我的纸: its colours over the preset's, as `--yy-p-bg:#…;…;color-scheme:…` (null: none). */
  paperStyle?: string | null;
  /** 纹理 on 我的纸: 'grain' | 'xuan' | 'linen' (null: none). */
  texture?: string | null;
  /** Custom paper background image URL (`/papers/<file>` or safe `data:image/…`, null: none). */
  bgImage?: string | null;
  /** Background image fit mode: 'cover' | 'stretch' | 'tile' (null: 'cover'). */
  bgImageMode?: string | null;
  /** Background image opacity over paper colour, 0.05–1 (null: 1). */
  bgImageOpacity?: number | string | null;
  mode?: string | null;
  /** Writing direction: 'horizontal' | 'vertical' (null: horizontal). */
  writing?: string | null;
  paging?: string | null;
  justify?: string | number | boolean | null;
  indent?: string | number | boolean | null;
  compress?: string | number | boolean | null;
  motion?: string | null;
  /** 墨水屏模式 (device display mode): overrides paper colours to pure white/black and removes animation. */
  eink?: string | number | boolean | null;
  /** 墨水屏模式: grayscale images/videos inside the book (off for colour e-ink screens). */
  einkGray?: string | number | boolean | null;
  tint?: string | null;
  /** Custom theme tint overrides (`--yy-tc-*`) when `tint === 'custom'` (null: none). */
  tintStyle?: string | null;
  fontSize?: number | string | null;
  fontWeight?: number | string | null;
  lineHeight?: number | string | null;
  paragraphSpacing?: number | string | null;
  font?: string | null;
  marginShift?: number | null;
  spacingGuide?: string | null;
  margin?: number | string | null;
  top?: number | string | null;
  bottom?: number | string | null;
  cols?: number | string | null;
  /** Read-aloud highlight style: 'text' | 'fill' | 'sweep' | 'focus' | 'line' (null: 'text'). */
  inkStyle?: string | null;
  /** Read-aloud highlight colours: `--yy-read-l:#…;--yy-read-d:#…;--yy-read-bg-l:…;--yy-read-bg-d:…` (null: paper default). */
  inkColors?: string | null;
  /** Difficult-word gloss size: 'sm'|'md'|'lg'|'xl'|'xxl' or relative percentage '70%'..'160%' (null: 'md' / 100%). */
  glossSize?: string | null;
  /** Difficult-word gloss colours: `--yy-gl-l:#…;--yy-gl-d:#…` (null: paper default). */
  glossColors?: string | null;
  /** Hide the chapter-opening read/listen minutes meta line (`.yy-meta`). */
  hideChapterMeta?: string | number | boolean | null;
}

type Kind = 'tri' | 'bool' | 'enum';

const ATTRS: { [k: string]: { attr: string; kind: Kind; values?: string[]; def: string | null } } = {
  paper: { attr: 'data-yy-paper', kind: 'enum', values: ['plain', 'dark', 'kami', 'kaminight', 'sage', 'eink'], def: 'plain' },
  mode: { attr: 'data-yy-mode', kind: 'enum', values: ['paginated', 'scrolled'], def: 'paginated' },
  writing: { attr: 'data-yy-writing', kind: 'enum', values: ['vertical'], def: null },
  paging: { attr: 'data-yy-paging', kind: 'enum', values: ['native', 'snap'], def: 'native' },
  justify: { attr: 'data-yy-justify', kind: 'tri', def: 'auto' },
  indent: { attr: 'data-yy-indent', kind: 'tri', def: 'auto' },
  compress: { attr: 'data-yy-compress', kind: 'bool', def: '1' },
  texture: { attr: 'data-yy-texture', kind: 'enum', values: ['grain', 'xuan', 'linen'], def: null },
  bgImageMode: { attr: 'data-yy-bg-mode', kind: 'enum', values: ['cover', 'stretch', 'tile'], def: null },
  motion: { attr: 'data-yy-motion', kind: 'enum', values: ['full', 'reduced'], def: 'full' },
  eink: { attr: 'data-yy-eink', kind: 'bool', def: '0' },
  einkGray: { attr: 'data-yy-eink-gray', kind: 'bool', def: '0' },
  tint: { attr: 'data-yy-tint', kind: 'enum', values: ['camel', 'sage', 'mist', 'blush', 'blue', 'ink', 'custom'], def: null },
  inkStyle: { attr: 'data-yy-ink-style', kind: 'enum', values: ['line', 'fill', 'sweep', 'focus'], def: null },
  hideChapterMeta: { attr: 'data-yy-hide-meta', kind: 'bool', def: '0' },
};

const GLOSS_SIZE_PRESETS: ReadonlySet<string> = new Set(['sm', 'md', 'lg', 'xl', 'xxl']);
const GLOSS_SIZE_PCT_RE = /^(\d+(?:\.\d+)?)%$/;

// [custom property, unit, template default (null: remove so the paper default applies)]
const VARS: { [k: string]: [string, string, string | null] } = {
  fontSize: ['--yy-fs', 'px', '18px'],
  lineHeight: ['--yy-lh', '', null],
  paragraphSpacing: ['--yy-ps', 'em', null],
  marginShift: ['--yy-margin-shift', 'px', '0px'],
  margin: ['--yy-margin', 'px', '24px'],
  top: ['--yy-top', 'px', '56px'],
  bottom: ['--yy-bottom', 'px', '88px'],
  cols: ['--yy-cols', '', '1'],
};

// What 我的纸 may set over its preset: the colours, and light or dark.
const PAPER_PROPS = ['--yy-p-bg', '--yy-p-ink', '--yy-p-ink-2', '--yy-p-line', '--yy-p-accent', '--yy-p-hl', '--yy-p-wave',
  '--yy-p-glass', '--yy-p-main', '--yy-p-on-main', '--yy-p-pa', 'color-scheme'];
const INK_PROPS = ['--yy-read-l', '--yy-read-d', '--yy-read-bg-l', '--yy-read-bg-d'];
const GLOSS_PROPS = ['--yy-gl-l', '--yy-gl-d'];
const TINT_PROPS = [
  '--yy-tc-accent-l', '--yy-tc-accent-d',
  '--yy-tc-accent-soft-l', '--yy-tc-accent-soft-d',
  '--yy-tc-edge-l', '--yy-tc-edge-d',
  '--yy-tc-fill-l', '--yy-tc-fill-d',
  '--yy-tc-main-l', '--yy-tc-main-d',
  '--yy-tc-mk-line-l', '--yy-tc-mk-dot-l',
  '--yy-tc-mk-line-d', '--yy-tc-mk-dot-d',
];
const SAFE_CSS_COLOR = /^(?:#[0-9a-fA-F]{6}|rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}(?:\s*,\s*(?:0|1|0?\.\d+))?\s*\))$/;

// Font keywords. Latin text (:lang(en)) gets a matching Latin face; CJK faces have poor Latin.
const FONTS: { [k: string]: [string, string] } = {
  sans: ['var(--yy-sans)', 'var(--yy-sans)'],
  serif: ['var(--yy-serif)', 'var(--yy-latin-serif)'],
  // 楷体 is the system's own; 霞鹜文楷 is downloaded, and core adds its @font-face once it is.
  kai: ['var(--yy-kaiti)', 'var(--yy-latin-serif)'],
  wenkai: ['var(--yy-wenkai)', 'var(--yy-latin-serif)'],
  mono: ['var(--yy-mono)', 'var(--yy-mono)'],
};

const isAuto = (v: unknown): boolean => v == null || v === 'auto' || v === '';

function flag(v: unknown): string {
  return v === true || v === 1 || v === '1' || v === 'true' || v === 'on' ? '1' : '0';
}

function withUnit(v: number | string, unit: string): string | null {
  if (typeof v === 'number') return isFinite(v) ? v + unit : null;
  const t = String(v).trim();
  if (/^-?\d*\.?\d+$/.test(t)) return t + unit;
  return t || null;
}

function paperMetricsGroup(paper: string | null): number {
  switch (paper || 'plain') {
    case 'plain':
    case 'dark':
      return 0;
    case 'kami':
    case 'kaminight':
    case 'sage':
      return 1;
    default:
      return 2;
  }
}

export interface ApplyResult {
  changed: boolean;
  layoutChanged: boolean;
  inkChanged: boolean;
  glossChanged: boolean;
}

const VISUAL_ONLY_ATTRS: ReadonlySet<string> = new Set([
  'texture',
  'bgImageMode',
  'motion',
  'eink',
  'einkGray',
  'tint',
  'inkStyle',
]);
const INK_ATTRS: ReadonlySet<string> = new Set(['motion', 'eink', 'inkStyle', 'writing']);

const LAYOUT_KEYS: ReadonlySet<string> = new Set([
  'paper',
  'mode',
  'writing',
  'paging',
  'justify',
  'indent',
  'compress',
  'fontSize',
  'fontWeight',
  'lineHeight',
  'paragraphSpacing',
  'font',
  'marginShift',
  'margin',
  'top',
  'bottom',
  'cols',
  'hideChapterMeta',
]);

/** Fast pre-check so visual-only setting payloads skip capturing a DOM anchor before apply. */
export function mightChangeLayout(s: Settings): boolean {
  const src = s as { [k: string]: unknown };
  for (const key in src) {
    if (LAYOUT_KEYS.has(key)) return true;
  }
  return false;
}

/** Applies the settings to <html> and classifies whether layout geometry or read-aloud ink changed. */
export function applyToRootDetailed(s: Settings): ApplyResult {
  const root = document.documentElement;
  let changed = false;
  let layoutChanged = false;
  let inkChanged = false;
  let glossChanged = false;
  const setAttr = (name: string, value: string | null, affectsLayout: boolean, affectsInk = false, affectsGloss = false): void => {
    const prev = root.getAttribute(name);
    if (prev === value) return;
    if (value == null) root.removeAttribute(name);
    else root.setAttribute(name, value);
    changed = true;
    if (affectsLayout) layoutChanged = true;
    if (affectsInk) inkChanged = true;
    if (affectsGloss) glossChanged = true;
  };
  const setVar = (name: string, value: string | null, affectsLayout: boolean, affectsInk = false, affectsGloss = false): void => {
    if ((root.style.getPropertyValue(name).trim() || null) === value) return;
    if (value == null) root.style.removeProperty(name);
    else root.style.setProperty(name, value);
    changed = true;
    if (affectsLayout) layoutChanged = true;
    if (affectsInk) inkChanged = true;
    if (affectsGloss) glossChanged = true;
  };
  const src = s as { [k: string]: unknown };

  for (const key in ATTRS) {
    if (!(key in src)) continue;
    const a = ATTRS[key];
    const v = src[key];
    let value: string | null;
    if (a.kind === 'tri') value = isAuto(v) ? 'auto' : flag(v);
    else if (a.kind === 'bool') value = v == null ? a.def : flag(v);
    else value = v != null && a.values!.indexOf(String(v)) >= 0 ? String(v) : a.def;
    if (key === 'paper') {
      const prevPaper = root.getAttribute(a.attr);
      const metricsChanged = paperMetricsGroup(prevPaper) !== paperMetricsGroup(value);
      setAttr(a.attr, value, metricsChanged, true);
    } else {
      setAttr(a.attr, value, !VISUAL_ONLY_ATTRS.has(key), INK_ATTRS.has(key));
    }
  }

  if ('glossSize' in src) {
    const raw = src.glossSize;
    const text = raw == null ? '' : String(raw).trim().toLowerCase();
    if (!text || text === 'md' || text === 'auto') {
      setAttr('data-yy-gl-size', null, false, false, true);
      setVar('--yy-gl-scale', null, false, false, true);
      setVar('--yy-gl-min', null, false, false, true);
    } else if (GLOSS_SIZE_PRESETS.has(text)) {
      setVar('--yy-gl-scale', null, false, false, true);
      setVar('--yy-gl-min', null, false, false, true);
      setAttr('data-yy-gl-size', text, false, false, true);
    } else {
      const m = GLOSS_SIZE_PCT_RE.exec(text);
      const parsed = m ? parseFloat(m[1]) : NaN;
      if (isFinite(parsed)) {
        const pct = Math.max(70, Math.min(160, parsed));
        if (Math.abs(pct - 100) < 0.01) {
          setAttr('data-yy-gl-size', null, false, false, true);
          setVar('--yy-gl-scale', null, false, false, true);
          setVar('--yy-gl-min', null, false, false, true);
        } else {
          const factor = pct / 100;
          setAttr('data-yy-gl-size', null, false, false, true);
          setVar('--yy-gl-scale', (0.56 * factor).toFixed(4), false, false, true);
          setVar('--yy-gl-min', `${(9 * factor).toFixed(2)}px`, false, false, true);
        }
      } else {
        setAttr('data-yy-gl-size', null, false, false, true);
        setVar('--yy-gl-scale', null, false, false, true);
        setVar('--yy-gl-min', null, false, false, true);
      }
    }
  }

  for (const key in VARS) {
    if (!(key in src)) continue;
    const [name, unit, def] = VARS[key];
    const v = src[key] as number | string | null;
    let value = isAuto(v) ? def : withUnit(v as number | string, unit);
    if (key === 'cols' && value != null) value = String(Math.max(1, Math.min(2, parseInt(value, 10) || 1)));
    setVar(name, value, true);
  }

  if ('paperStyle' in src) {
    const own: { [name: string]: string } = {};
    for (const part of String(src.paperStyle || '').split(';')) {
      const i = part.indexOf(':');
      const name = part.slice(0, i).trim();
      if (i > 0 && PAPER_PROPS.indexOf(name) >= 0) own[name] = part.slice(i + 1).trim();
    }
    for (const name of PAPER_PROPS) setVar(name, own[name] || null, false, false);
  }

  if ('bgImage' in src) {
    const url = safeBgImageUrl(src.bgImage);
    setVar('--yy-p-bg-img', url ? `url(${url})` : null, false, false);
    setAttr('data-yy-bg-img', url ? '1' : null, false, false);
  }

  if ('bgImageOpacity' in src) {
    const op = src.bgImageOpacity;
    if (isAuto(op)) {
      setVar('--yy-p-bg-alpha', null, false, false);
    } else {
      const n = Number(op);
      if (isFinite(n)) {
        const clamped = Math.round(Math.max(0.05, Math.min(1, n)) * 100) / 100;
        setVar('--yy-p-bg-alpha', String(clamped), false, false);
      } else {
        setVar('--yy-p-bg-alpha', null, false, false);
      }
    }
  }

  if ('inkColors' in src) {
    const own: { [name: string]: string } = {};
    for (const part of String(src.inkColors || '').split(';')) {
      const i = part.indexOf(':');
      const name = part.slice(0, i).trim();
      if (i > 0 && INK_PROPS.indexOf(name) >= 0) own[name] = part.slice(i + 1).trim();
    }
    for (const name of INK_PROPS) setVar(name, own[name] || null, false, true);
  }

  if ('glossColors' in src) {
    const own: { [name: string]: string } = {};
    for (const part of String(src.glossColors || '').split(';')) {
      const i = part.indexOf(':');
      const name = part.slice(0, i).trim();
      const val = part.slice(i + 1).trim();
      if (i > 0 && GLOSS_PROPS.indexOf(name) >= 0 && SAFE_CSS_COLOR.test(val)) own[name] = val;
    }
    for (const name of GLOSS_PROPS) setVar(name, own[name] || null, false, false);
  }

  if ('tintStyle' in src) {
    const own: { [name: string]: string } = {};
    for (const part of String(src.tintStyle || '').split(';')) {
      const i = part.indexOf(':');
      const name = part.slice(0, i).trim();
      const val = part.slice(i + 1).trim();
      if (i > 0 && TINT_PROPS.indexOf(name) >= 0 && SAFE_CSS_COLOR.test(val)) own[name] = val;
    }
    for (const name of TINT_PROPS) setVar(name, own[name] || null, false, false);
  }

  if ('fontWeight' in src) {
    const fw = src.fontWeight;
    if (isAuto(fw)) {
      setVar('--yy-fw', null, true);
      setAttr('data-yy-fw', null, true);
    } else {
      const n = Math.round(Number(fw));
      if (isFinite(n) && n >= 100 && n <= 900) {
        setVar('--yy-fw', String(n), true);
        setAttr('data-yy-fw', '1', true);
      } else {
        setVar('--yy-fw', null, true);
        setAttr('data-yy-fw', null, true);
      }
    }
  }

  if ('font' in src) {
    const f = src.font as string | null;
    if (isAuto(f)) {
      setVar('--yy-font', null, true);
      setVar('--yy-font-en', null, true);
      setAttr('data-yy-font', null, true);
    } else if (String(f) === 'publisher') {
      setVar('--yy-font', null, true);
      setVar('--yy-font-en', null, true);
      setAttr('data-yy-font', 'publisher', true);
    } else {
      const str = String(f);
      const k = FONTS[str] ? str : keywordOf(str);
      setVar('--yy-font', k ? FONTS[k][0] : str, true);
      setVar('--yy-font-en', k ? FONTS[k][1] : latinStackOf(str), true);
      setAttr('data-yy-font', '1', true);
    }
  }
  return { changed, layoutChanged, inkChanged, glossChanged };
}

/** Applies the settings to <html>. Returns true when anything changed. */
export function applyToRoot(s: Settings): boolean {
  return applyToRootDetailed(s).changed;
}

function safeBgImageUrl(raw: unknown): string | null {
  if (raw == null) return null;
  const s = String(raw).trim();
  if (!s || /["'()\r\n\\]/.test(s)) return null;
  if (/^\/papers\/[A-Za-z0-9._-]+\.(?:png|jpe?g|webp|gif)$/i.test(s) && !s.includes('..')) return s;
  if (/^data:image\/(?:png|jpeg|webp|gif|svg\+xml);base64,[A-Za-z0-9+/=]+$/i.test(s)) return s;
  return null;
}

function keywordOf(stack: string): string | null {
  const t = stack.replace(/\s+/g, '');
  for (const k in FONTS) if (FONTS[k][0] === t) return k;
  return null;
}

/** Custom CJK stacks (`"yy-notoserif", var(--yy-serif)`) pair their leading face with a Latin
 *  fallback (`var(--yy-latin-serif)`) for `:lang(en)`, matching core's `document.rs`. */
function latinStackOf(stack: string): string {
  return stack.replace(/,\s*var\(--yy-(?:serif|kaiti|wenkai|p-font)\)\s*$/, ', var(--yy-latin-serif)');
}

/** Core writes --yy-font into the document; ensure data-yy-font and --yy-font-en match
 *  applySettings. */
export function normalizeRoot(): void {
  const root = document.documentElement;
  const fw = root.style.getPropertyValue('--yy-fw').trim();
  if (fw) root.setAttribute('data-yy-fw', '1');
  else root.removeAttribute('data-yy-fw');
  const f = root.style.getPropertyValue('--yy-font').trim();
  if (!f) {
    if (root.getAttribute('data-yy-font') !== 'publisher') {
      root.removeAttribute('data-yy-font');
    }
    return;
  }
  root.setAttribute('data-yy-font', '1');
  if (root.style.getPropertyValue('--yy-font-en').trim()) return;
  const k = keywordOf(f);
  root.style.setProperty('--yy-font-en', k ? FONTS[k][1] : latinStackOf(f));
}

/** The effective settings, for debugging and the demo. */
export function currentSettings(): { [k: string]: string | null } {
  const root = document.documentElement;
  const out: { [k: string]: string | null } = {};
  for (const key in ATTRS) out[key] = root.getAttribute(ATTRS[key].attr);
  for (const key in VARS) out[key] = root.style.getPropertyValue(VARS[key][0]).trim() || null;
  const f = root.style.getPropertyValue('--yy-font').trim();
  out.font = f ? keywordOf(f) || f : root.getAttribute('data-yy-font') === 'publisher' ? 'publisher' : null;
  out.fontWeight = root.style.getPropertyValue('--yy-fw').trim() || null;
  out.bgImage = root.style.getPropertyValue('--yy-p-bg-img').trim() || null;
  out.bgImageOpacity = root.style.getPropertyValue('--yy-p-bg-alpha').trim() || null;
  return out;
}
