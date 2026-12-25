// Decides which publisher styles the reader's settings override (contract §2: font, size, line
// height, paragraph spacing, indent, justify, paper colours).
//
// Blanket `p { … !important }` rules would flatten centred lines, poems, notes and signatures.
// Instead, with the reader's own font overrides switched off (html[data-yy-raw]), every block that
// directly holds text is compared with the section's dominant body style (weighted by text length).
// Where a block matches the dominant value the reader's setting applies (a yy-* class, see
// reader.css); where it deviates, the publisher's value is deliberate and stays. Sizes always scale:
// a block at 0.85x the body size becomes 0.85x the reader's size (--yy-fr).

const INLINE = /^(SPAN|A|EM|I|B|STRONG|RUBY|RB|RT|RP|RTC|SUP|SUB|SMALL|BIG|CODE|KBD|SAMP|VAR|MARK|Q|CITE|ABBR|ACRONYM|DFN|TIME|U|S|STRIKE|DEL|INS|FONT|BDI|BDO|WBR|BR|IMG|SVG|MATH|LABEL|TT|NOBR)$/;
const HEADING = /^H[1-6]$/;
const PARA = /^(P|DIV)$/;
const WRAPPER = /^(DIV|SECTION|ARTICLE|MAIN|BLOCKQUOTE)$/;

interface LeadingSlice {
  node: Text;
  len: number;
}

interface Block {
  el: HTMLElement;
  tag: string;
  len: number;
  size: number;
  family: string;
  weight: number;
  indent: number; // em (CSS text-indent)
  literalIndent: number; // em (leading `　` / `&nbsp;` / `&emsp;` outside `.s`)
  leadSlices: LeadingSlice[];
  mt: number; // em
  mb: number; // em
  ml: number; // em
  mr: number; // em
  pl: number; // em
  pr: number; // em
  boxed: boolean;
  hasBorder: boolean;
  narrow: boolean;
  align: 'start' | 'justify' | 'center' | 'end';
  ls: number; // em
  color: string;
}

function hasBorder(cs: CSSStyleDeclaration): boolean {
  const bw = (w: string, st: string): boolean => st !== 'none' && st !== 'hidden' && px(w) > 0.25;
  return (
    bw(cs.borderLeftWidth, cs.borderLeftStyle)
    || bw(cs.borderRightWidth, cs.borderRightStyle)
    || bw(cs.borderTopWidth, cs.borderTopStyle)
    || bw(cs.borderBottomWidth, cs.borderBottomStyle)
  );
}

function hasBoxDecoration(cs: CSSStyleDeclaration): boolean {
  if (hasBorder(cs)) return true;
  const bg = cs.backgroundColor;
  if (bg && bg !== 'transparent' && bg !== 'rgba(0, 0, 0, 0)') return true;
  return !!cs.backgroundImage && cs.backgroundImage !== 'none';
}

function isStandalonePictureContainer(el: HTMLElement): boolean {
  if ((el.textContent || '').trim()) return false;
  let hasPic = false;
  for (let c = el.firstChild; c; c = c.nextSibling) {
    if (c.nodeType === 3) {
      if ((c as Text).data.trim()) return false;
      continue;
    }
    if (c.nodeType !== 1) continue;
    const tag = c.nodeName.toUpperCase();
    if (tag === 'IMG' || tag === 'SVG' || tag === 'PICTURE') {
      hasPic = true;
    } else if (tag === 'BR' || tag === 'WBR') {
      continue;
    } else {
      return false;
    }
  }
  return hasPic;
}

const LEAD_WS = /^[\u0020\t\r\n\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000\u3164\u2800]+/;
const WIDE_SPACE = /[\u3000\u2003\u3164\u2800]/;
const NARROW_NBSP = /[\u00a0\u1680\u2000-\u2002\u2004-\u200a\u202f\u205f]/;

/** Finds literal leading indentation spaces (`　　`, `&nbsp;&nbsp;&nbsp;&nbsp;`, `&emsp;&emsp;`)
 *  at the start of a paragraph outside `.s` spans so CSS `text-indent` never stacks on top of them
 *  while highlight UTF-16 offsets inside `.s` remain invariant. */
function scanLeadingIndent(el: HTMLElement, cs: CSSStyleDeclaration): { em: number; slices: LeadingSlice[] } {
  if (cs.whiteSpace && cs.whiteSpace.indexOf('pre') === 0) return { em: 0, slices: [] };
  let em = 0;
  const slices: LeadingSlice[] = [];
  let done = false;
  const walk = (parent: Element): void => {
    for (let n = parent.firstChild; n && !done; n = n.nextSibling) {
      if (n.nodeType === 3) {
        const t = n as Text;
        const data = t.data;
        if (!data) continue;
        const m = LEAD_WS.exec(data);
        if (m) {
          const run = m[0];
          let runEm = 0;
          for (let i = 0; i < run.length; i++) {
            const ch = run[i];
            if (WIDE_SPACE.test(ch)) runEm += 1;
            else if (NARROW_NBSP.test(ch)) runEm += 0.5;
          }
          if (runEm > 0) {
            em += runEm;
            slices.push({ node: t, len: run.length });
          }
          if (run.length < data.length) {
            done = true;
            return;
          }
        } else {
          done = true;
          return;
        }
      } else if (n.nodeType === 1) {
        const ce = n as HTMLElement;
        const tag = ce.nodeName.toUpperCase();
        if (ce.classList.contains('s') || NON_TEXT_INLINE.test(tag) || ce.classList.contains('yy-noteref') || !INLINE.test(tag)) {
          done = true;
          return;
        }
        walk(ce);
      }
    }
  };
  walk(el);
  return { em: round(em), slices };
}

function wrapLeadingIndent(slices: LeadingSlice[], duplicate: boolean): void {
  for (const { node, len } of slices) {
    if (!node.parentNode || len <= 0 || len > node.data.length) continue;
    const head = len < node.data.length ? (node.splitText(len), node) : node;
    const span = document.createElement('span');
    span.className = duplicate ? 'yy-li yy-li-dup' : 'yy-li';
    head.parentNode!.insertBefore(span, head);
    span.appendChild(head);
  }
}

function indentKey(b: Block): number {
  return b.indent > 0 && b.literalIndent > 0
    ? round(Math.max(b.indent, b.literalIndent))
    : round(b.indent + b.literalIndent);
}

function hasDirectText(el: Element): number {
  let n = 0;
  for (let c = el.firstChild; c; c = c.nextSibling) {
    if (c.nodeType === 3) n += (c as Text).data.replace(/\s+/g, '').length;
    else if (c.nodeType === 1 && INLINE.test(c.nodeName.toUpperCase())) {
      n += ((c as Element).textContent || '').replace(/\s+/g, '').length;
    }
  }
  return n;
}

const OWN_CLASS = /(^|\s)(s|pz-[rl]|hl|wave|yy-[\w-]+)(?=\s|$)/g;
const NON_TEXT_INLINE = /^(BR|WBR|IMG|SVG|MATH|RT|RP|CODE|KBD|SAMP|TT)$/;

/** Publisher inline elements that may carry their own font or size. Generated sentence and
 *  punctuation spans (`.s`, `.pz-*`) have no publisher class/style and are skipped (thousands). */
function isPublisherInline(el: HTMLElement, tag: string): boolean {
  if (NON_TEXT_INLINE.test(tag) || el.classList.contains('yy-noteref')) return false;
  if (tag !== 'SPAN') return true;
  if (el.hasAttribute('style')) return true;
  const c = el.getAttribute('class');
  return !!c && !!c.replace(OWN_CLASS, ' ').trim();
}

const parseWeight = (v: string): number => {
  const n = parseInt(v, 10);
  return isFinite(n) && n >= 100 && n <= 900 ? n : 400;
};

/** When a paragraph wraps all of its text in one publisher inline element (e.g. Calibre's
 *  `<p class="calibre1"><span class="calibre2">…</span></p>`), its effective font/weight is that wrapper's. */
function singleInlineWrapper(el: HTMLElement): HTMLElement | null {
  let only: HTMLElement | null = null;
  for (let c = el.firstChild; c; c = c.nextSibling) {
    if (c.nodeType === 3) {
      if (/\S/.test((c as Text).data)) return null;
      continue;
    }
    if (c.nodeType !== 1) continue;
    const ce = c as HTMLElement;
    const t = ce.nodeName.toUpperCase();
    if (t === 'BR' || t === 'WBR' || ce.classList.contains('yy-noteref')) continue;
    if (ce.classList.contains('s')) return null;
    if (only) return null;
    only = ce;
  }
  return only && !NON_TEXT_INLINE.test(only.nodeName.toUpperCase()) ? only : null;
}

function blockStyle(el: HTMLElement, cs: CSSStyleDeclaration): { family: string; weight: number } {
  const wrap = singleInlineWrapper(el);
  if (wrap) {
    const wcs = getComputedStyle(wrap);
    return { family: wcs.fontFamily, weight: parseWeight(wcs.fontWeight) };
  }
  return { family: cs.fontFamily, weight: parseWeight(cs.fontWeight) };
}

function alignOf(v: string, rtl: boolean): Block['align'] {
  switch (v) {
    case 'justify':
      return 'justify';
    case 'center':
    case '-webkit-center':
      return 'center';
    case 'right':
    case '-webkit-right':
      return rtl ? 'start' : 'end';
    case 'end':
      return 'end';
    case 'left':
    case '-webkit-left':
      return rtl ? 'end' : 'start';
    default:
      return 'start'; // start, auto, -webkit-auto, match-parent
  }
}

const px = (v: string): number => {
  const n = parseFloat(v);
  return isFinite(n) ? n : 0;
};

const round = (n: number): number => Math.round(n * 20) / 20; // 0.05em buckets

function modal<T>(blocks: Block[], key: (b: Block) => T): T | undefined {
  const w = new Map<string, { v: T; n: number }>();
  for (const b of blocks) {
    const v = key(b);
    const k = String(v);
    const e = w.get(k);
    if (e) e.n += b.len;
    else w.set(k, { v, n: b.len });
  }
  let best: { v: T; n: number } | undefined;
  w.forEach((e) => {
    if (!best || e.n > best.n) best = e;
  });
  return best && best.v;
}

export function classify(content: HTMLElement): void {
  const root = document.documentElement;
  root.setAttribute('data-yy-raw', '');
  const blocks: Block[] = [];
  const styled: HTMLElement[] = [];
  const wrappers: HTMLElement[] = [];
  const picContainers: HTMLElement[] = [];
  const lh1Runs: HTMLElement[] = [];
  const all = content.getElementsByTagName('*');
  const contentWidth = content.clientWidth || content.getBoundingClientRect().width || 0;
  for (let i = 0; i < all.length; i++) {
    const el = all[i] as HTMLElement;
    const tag = el.nodeName.toUpperCase();
    if (tag === 'SPAN') {
      const cl = el.classList;
      if (cl.contains('s') || cl.contains('pz-r') || cl.contains('pz-l')) continue;
    }
    if (INLINE.test(tag)) {
      if (isPublisherInline(el, tag)) styled.push(el);
      continue;
    }
    if (tag === 'YY-PAGES' || el.classList.contains('yy-meta') || el.classList.contains('yy-ch-summary')) continue;
    if (el.closest('.yy-meta, .yy-ch-summary, .yy-footnote, .yy-md-img-fallback, .yy-md-net-img, .yy-md-task, .yy-media-head, .yy-pod-speaker-row, .yy-pod-section, .yy-pod-bookref-row, .yy-pod-coach-card, .yy-pod-ad, .yy-ab-breath')) continue;
    if (PARA.test(tag) && isStandalonePictureContainer(el)) {
      picContainers.push(el);
    }
    const isMediaContainer = el.classList.contains('yy-ab-prose') || el.classList.contains('yy-pod-turn') || el.classList.contains('yy-pod-solo');
    const isWrapperCandidate = WRAPPER.test(tag) && !isMediaContainer;
    const len = hasDirectText(el);
    if (!len && !isWrapperCandidate) continue;
    const cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.display.indexOf('inline') === 0) continue;
    const bordered = hasBorder(cs);
    const boxed = hasBoxDecoration(cs);
    const rectW = contentWidth > 120 ? el.getBoundingClientRect().width : 0;
    const narrow = contentWidth > 120 && rectW > 0 && rectW < contentWidth * 0.84;
    if (
      isWrapperCandidate
      && !el.closest('pre, table')
      && !bordered
      && (px(cs.marginLeft) > 0.5
        || px(cs.marginRight) > 0.5
        || px(cs.paddingLeft) > 0.5
        || px(cs.paddingRight) > 0.5
        || narrow)
    ) {
      wrappers.push(el);
    }
    if (!len) continue;
    const size = px(cs.fontSize) || 16;
    const align = alignOf(cs.textAlign, cs.direction === 'rtl');
    const lead =
      PARA.test(tag) && (align === 'start' || align === 'justify') && !el.closest('pre, code, kbd, samp, tt')
        ? scanLeadingIndent(el, cs)
        : { em: 0, slices: [] };
    const bs = blockStyle(el, cs);
    blocks.push({
      el,
      tag,
      len,
      size,
      family: bs.family,
      weight: bs.weight,
      indent: round(px(cs.textIndent) / size),
      literalIndent: lead.em,
      leadSlices: lead.slices,
      mt: round(px(cs.marginTop) / size),
      mb: round(px(cs.marginBottom) / size),
      ml: round(px(cs.marginLeft) / size),
      mr: round(px(cs.marginRight) / size),
      pl: round(px(cs.paddingLeft) / size),
      pr: round(px(cs.paddingRight) / size),
      boxed,
      hasBorder: bordered,
      narrow,
      align,
      ls: round((cs.letterSpacing === 'normal' ? 0 : px(cs.letterSpacing)) / size),
      color: cs.color,
    });
  }
  // Raised initials and other inline runs set much larger than their paragraph (Gutenberg's
  // `.letra { font-size: 250% }`) inherit the paragraph's tall unitless line height and would push
  // their line far down; they get line-height 1 (.yy-lh1). Also record inline font families and
  // colors so publisher `<span>` rules cannot silently override reader typography settings.
  const blockOf = new Map<Element, Block>();
  for (const b of blocks) blockOf.set(b.el, b);
  const inlineRuns: { el: HTMLElement; b: Block; family: string; weight: number; color: string }[] = [];
  for (const el of styled) {
    if (el.closest('pre, code, kbd, samp, tt, rt, rp, .yy-meta, .yy-ch-summary, .yy-footnote, a.yy-noteref, .yy-media-head, .yy-pod-speaker-row, .yy-pod-section, .yy-pod-bookref-row, .yy-pod-coach-card, .yy-pod-ad, .yy-ab-breath')) continue;
    let p = el.parentElement;
    while (p && p !== content && !blockOf.has(p)) p = p.parentElement;
    const b = p && blockOf.get(p);
    if (!b) continue;
    const cs = getComputedStyle(el);
    if (px(cs.fontSize) > b.size * 1.3 && cs.cssFloat === 'none' && cs.display.indexOf('inline') === 0) {
      lh1Runs.push(el);
    }
    inlineRuns.push({ el, b, family: cs.fontFamily, weight: parseWeight(cs.fontWeight), color: cs.color });
  }
  // Apply deferred class writes only after all `getComputedStyle()` reads finish.
  for (let i = 0; i < picContainers.length; i++) picContainers[i].classList.add('yy-pic');
  for (let i = 0; i < lh1Runs.length; i++) lh1Runs[i].classList.add('yy-lh1');
  root.removeAttribute('data-yy-raw');
  if (!blocks.length) return;

  // Dominant body style: paragraphs that are not headings, preformatted or table cells.
  let body = blocks.filter((b) => PARA.test(b.tag));
  const bodyLen = body.reduce((n, b) => n + b.len, 0);
  const allLen = blocks.reduce((n, b) => n + b.len, 0);
  if (bodyLen < allLen * 0.2) body = blocks.filter((b) => !HEADING.test(b.tag) && b.tag !== 'PRE');
  if (!body.length) body = blocks;
  const flow = body.filter((b) => b.align === 'start' || b.align === 'justify');
  const ref = flow.length ? flow : body;

  const mSize = modal(body, (b) => Math.round(b.size * 2) / 2) || 16;
  const mFamily = modal(body, (b) => b.family);
  const mWeight = modal(body, (b) => b.weight) || 400;
  const mIndent = modal(ref, indentKey) ?? 0;
  const mMargins = modal(ref, (b) => b.mt + '/' + b.mb);
  const mHInset = modal(ref, (b) => b.ml + '/' + b.mr + '/' + b.pl + '/' + b.pr);
  const mLs = modal(body, (b) => b.ls);
  const mColor = modal(body, (b) => b.color);

  // Unboxed full-section wrappers (e.g. `<div class="intro">`, `<section>`, full-page `<blockquote>`)
  // that add outer horizontal margin/padding would stack on top of Yuyue's own `--yy-margin`.
  if (wrappers.length && allLen > 0) {
    const wrapLen = new Map<Element, number>();
    for (const w of wrappers) wrapLen.set(w, 0);
    for (const b of blocks) {
      for (let anc: Element | null = b.el; anc && anc !== content; anc = anc.parentElement) {
        const cur = wrapLen.get(anc);
        if (cur !== undefined) wrapLen.set(anc, cur + b.len);
      }
    }
    const threshold = allLen * 0.65;
    for (const w of wrappers) {
      if ((wrapLen.get(w) ?? 0) >= threshold) {
        w.classList.add('yy-wrap');
      }
    }
  }

  const title = findTitle(content, blocks);

  for (const b of blocks) {
    const c = b.el.classList;
    if (b.el === title) {
      c.add('yy-t');
      hideLeadingBreaks(b.el);
      if (b.align === 'center' || b.align === 'end') c.add('yy-a');
      const next = b.el.nextElementSibling;
      if (next && next.classList.contains('yy-meta')) {
        c.add('yy-t-m');
        if (c.contains('yy-a')) next.classList.add('yy-a');
      }
      continue;
    }
    const ratio = b.size / mSize;
    const heading = HEADING.test(b.tag) || c.contains('yy-title');
    if (heading) {
      c.add('yy-h');
      b.el.style.setProperty('--yy-fr', String(Math.round(ratio * 1000) / 1000));
    } else if (Math.abs(ratio - 1) < 0.03) {
      c.add('yy-b');
    } else {
      c.add('yy-r');
      b.el.style.setProperty('--yy-fr', String(Math.round(ratio * 1000) / 1000));
    }
    if (b.tag !== 'PRE') c.add(b.family === mFamily ? 'yy-f' : 'yy-f-pub');
    if (b.color === mColor) c.add('yy-c');
    if (heading) continue;
    if (b.tag !== 'PRE' && b.weight === mWeight) c.add('yy-w');
    if (b.ls === mLs) c.add('yy-l');
    const flowing = b.align === 'start' || b.align === 'justify';
    const squeezedInset =
      !b.hasBorder
      && (b.narrow
        || (b.ml >= 2 && b.mr >= 2)
        || (b.pl >= 2 && b.pr >= 2)
        || b.ml + b.mr + b.pl + b.pr >= 6);
    if (!flowing) {
      // Multi-line centered body paragraphs with excessive publisher horizontal insets/narrow width
      // still widen to the reader column while keeping their centered alignment.
      if (PARA.test(b.tag) && b.len >= 12 && squeezedInset) {
        c.add('yy-hm');
      }
      continue;
    }
    if (/^(P|DIV|LI|DD|BLOCKQUOTE)$/.test(b.tag)) c.add('yy-j');
    if (b.tag === 'BLOCKQUOTE' && squeezedInset) {
      c.add('yy-hm');
    }
    if (PARA.test(b.tag)) {
      const noMdIndent =
        document.body.classList.contains('yy-md')
        && (b.el.classList.contains('yy-md-img-block') || !!b.el.closest('blockquote, li, td, th, pre'));
      const ik = indentKey(b);
      const sameIndent =
        !noMdIndent
        && (ik === mIndent
          || (mIndent > 0 && ik > 0 && Math.abs(ik - mIndent) <= 0.35)
          || (b.indent === 0 && mIndent === 0 && b.literalIndent >= 1.5 && b.literalIndent <= 2.5 && b.len >= 20));
      if (sameIndent) {
        c.add('yy-i');
        if (b.leadSlices.length) {
          c.add('yy-i-literal');
          wrapLeadingIndent(b.leadSlices, false);
        }
      } else if (b.indent >= 1 && b.literalIndent >= 1 && b.leadSlices.length) {
        wrapLeadingIndent(b.leadSlices, true);
      }
      if (
        b.mt + '/' + b.mb === mMargins
        || (!b.el.closest('pre, table, figure, blockquote') && Math.abs(ratio - 1) < 0.15 && b.mt <= 1.2 && b.mb <= 1.5)
      ) {
        c.add('yy-m');
      }
      if (
        (!b.boxed
          && b.ml + '/' + b.mr + '/' + b.pl + '/' + b.pr === mHInset
          && (b.ml > 0 || b.mr > 0 || b.pl > 0 || b.pr > 0))
        || squeezedInset
      ) {
        c.add('yy-hm');
      }
    }
  }
  for (const r of inlineRuns) {
    if (r.b.el === title || r.b.tag === 'PRE') continue;
    r.el.classList.add(r.family === mFamily ? 'yy-f' : 'yy-f-pub');
    const tag = r.el.nodeName.toUpperCase();
    if (tag !== 'A' && (r.color === mColor || (r.b.el.classList.contains('yy-c') && r.color === r.b.color))) {
      r.el.classList.add('yy-c');
    }
    if (tag !== 'B' && tag !== 'STRONG' && !HEADING.test(r.b.tag) && r.weight === mWeight) {
      r.el.classList.add('yy-w');
    }
  }
}

/** The section title: the heading the meta line follows, else a heading that opens the section. */
function findTitle(content: HTMLElement, blocks: Block[]): HTMLElement | null {
  const meta = content.querySelector('.yy-meta');
  if (meta) {
    const prev = meta.previousElementSibling as HTMLElement | null;
    if (prev) {
      for (const b of blocks) if (b.el === prev || prev.contains(b.el)) return b.el;
    }
  }
  const first = blocks[0];
  if (first && (HEADING.test(first.tag) || first.el.classList.contains('yy-title'))) return first.el;
  return null;
}

/** Line breaks before the first words of a title (left behind where an EPUB had a heading
 *  picture above the text) would push the title down by empty lines. */
function hideLeadingBreaks(el: HTMLElement): void {
  for (let n = el.firstChild; n; n = n.nextSibling) {
    if (n.nodeType === 3) {
      if (/\S/.test((n as Text).data)) return;
      continue;
    }
    if (n.nodeType !== 1) continue;
    const e = n as HTMLElement;
    if (e.nodeName === 'BR') e.classList.add('yy-hide');
    else if ((e.textContent || '').trim() || e.querySelector('img,svg,video')) return;
  }
}

const inspectedInlineImgs = new WeakSet<HTMLImageElement>();
let glyphCanvas: HTMLCanvasElement | null = null;
let glyphCtx: CanvasRenderingContext2D | null = null;

function nearestInlineBlock(img: HTMLImageElement, content: HTMLElement): HTMLElement {
  for (let p = img.parentElement; p && p !== content; p = p.parentElement) {
    const tag = p.nodeName.toUpperCase();
    if (!INLINE.test(tag) || getComputedStyle(p).display.indexOf('inline') !== 0) {
      return p;
    }
  }
  return content;
}

interface InlineSegmentContext {
  beforeCount: number;
  afterCount: number;
  lastBeforeChar: string;
  firstAfterChar: string;
}

/** Counts visible prose characters in the same `<br>`-delimited inline line segment as `img`. */
function inlineSegmentContext(block: HTMLElement, img: HTMLImageElement): InlineSegmentContext {
  let seenImg = false;
  let stopped = false;
  let beforeCount = 0;
  let afterCount = 0;
  let lastBeforeChar = '';
  let firstAfterChar = '';

  const walk = (parent: Node): void => {
    for (let n = parent.firstChild; n && !stopped; n = n.nextSibling) {
      if (n === img) {
        seenImg = true;
        continue;
      }
      if (n.nodeType === 3) {
        const s = (n as Text).data.replace(/\s+/g, '');
        if (!s) continue;
        if (!seenImg) {
          beforeCount += s.length;
          lastBeforeChar = s[s.length - 1];
        } else {
          if (!firstAfterChar) firstAfterChar = s[0];
          afterCount += s.length;
        }
      } else if (n.nodeType === 1) {
        const el = n as HTMLElement;
        const tag = el.nodeName.toUpperCase();
        if (tag === 'BR' || !INLINE.test(tag)) {
          if (!seenImg) {
            beforeCount = 0;
            lastBeforeChar = '';
          } else {
            stopped = true;
          }
          continue;
        }
        if (
          tag === 'RT'
          || tag === 'RP'
          || tag === 'SCRIPT'
          || tag === 'STYLE'
          || tag === 'SVG'
          || tag === 'MATH'
          || el.classList.contains('yy-noteref')
        ) {
          if (!seenImg && el.contains(img)) seenImg = true;
          continue;
        }
        walk(el);
      }
    }
  };
  walk(block);
  return { beforeCount, afterCount, lastBeforeChar, firstAfterChar };
}

/** True when a loaded inline glyph image is monochrome dark ink on white/transparent background
 *  (so white boxes can multiply-blend on light papers and invert cleanly on dark papers without
 *  distorting colored inline icons, seals, or emoji). */
function isMonochromeGlyph(img: HTMLImageElement): boolean {
  try {
    const size = 24;
    if (!glyphCanvas) {
      glyphCanvas = document.createElement('canvas');
      glyphCanvas.width = size;
      glyphCanvas.height = size;
      glyphCtx = glyphCanvas.getContext('2d', { willReadFrequently: true });
    }
    if (!glyphCtx) return false;
    glyphCtx.clearRect(0, 0, size, size);
    glyphCtx.drawImage(img, 0, 0, size, size);
    const data = glyphCtx.getImageData(0, 0, size, size).data;
    let darkInk = 0;
    let nonWhite = 0;
    let chromatic = 0;
    for (let i = 0; i < data.length; i += 4) {
      const a = data[i + 3];
      if (a < 32) continue;
      const r = data[i];
      const g = data[i + 1];
      const b = data[i + 2];
      const max = r > g ? (r > b ? r : b) : (g > b ? g : b);
      const min = r < g ? (r < b ? r : b) : (g < b ? g : b);
      if (min > 235 && max > 240) continue;
      nonWhite += 1;
      const luma = 0.299 * r + 0.587 * g + 0.114 * b;
      if (luma < 210) darkInk += 1;
      if (max - min >= 45) chromatic += 1;
    }
    return darkInk > 0 && nonWhite > 0 && chromatic / nonWhite <= 0.12;
  } catch {
    return false;
  }
}

/** Fits inline rare-character / glyph images embedded in prose text:
 *  - Publisher-sized inline images (`height: 1em` etc.) keep their size, rescue `vertical-align`
 *    when it fell through to reader's default `bottom`, and blend monochrome white boxes into paper.
 *  - Unsized square-ish inline glyph images that blew up to raw pixel dimensions inside a line of
 *    text are scaled to match the line's text height (`.yy-glyph-fit`) while leaving standalone
 *    pictures, `<figure>`, `<br>`-isolated images, floated drop-caps and large illustrations alone. */
export function fitInlineGlyphs(content: HTMLElement): void {
  if (content.getAttribute('data-kind') === 'image') return;
  const imgs = content.getElementsByTagName('img');
  if (!imgs.length) return;

  const actions: { img: HTMLImageElement; fit: boolean; va: boolean; blend: boolean }[] = [];
  for (let i = 0; i < imgs.length; i++) {
    const img = imgs[i] as HTMLImageElement;
    if (inspectedInlineImgs.has(img)) continue;
    if (!img.complete || !(img.naturalWidth > 0) || !(img.naturalHeight > 0)) continue;

    if (img.closest('figure, .yy-pic, .yy-open-pic, .yy-md-img-block, .yy-md-img-fallback, .yy-md-net-img, pre, code')) {
      inspectedInlineImgs.add(img);
      continue;
    }
    const cs = getComputedStyle(img);
    if (
      (cs.display !== 'inline' && cs.display !== 'inline-block')
      || cs.cssFloat !== 'none'
      || (cs.position !== 'static' && cs.position !== 'relative')
    ) {
      inspectedInlineImgs.add(img);
      continue;
    }

    const block = nearestInlineBlock(img, content);
    const seg = inlineSegmentContext(block, img);
    if (seg.beforeCount === 0 && seg.afterCount === 0) {
      inspectedInlineImgs.add(img);
      continue;
    }

    const rect = img.getBoundingClientRect();
    if (!(rect.width > 0) || !(rect.height > 0)) continue;
    inspectedInlineImgs.add(img);

    const nw = img.naturalWidth;
    const nh = img.naturalHeight;
    const aspect = nw / nh;
    const parentFs = px(getComputedStyle(img.parentElement || block).fontSize) || 18;

    // Already inline-sized by publisher CSS/style or small intrinsic glyph dimensions.
    if (rect.height <= parentFs * 1.45) {
      const glyphAspect = aspect >= 0.45 && aspect <= 2.2;
      const va = glyphAspect && cs.verticalAlign === 'bottom';
      const blend = glyphAspect && isMonochromeGlyph(img);
      if (va || blend) actions.push({ img, fit: false, va, blend });
      continue;
    }

    // Oversized inline image: check structural + geometric signals for a rare-character glyph.
    if (aspect < 0.5 || aspect > 1.65) continue;
    const surrounded = seg.beforeCount > 0 && seg.afterCount > 0;
    const maxDim = Math.max(nw, nh);
    if (surrounded) {
      if (maxDim > 320) continue;
    } else {
      if (maxDim > 256) continue;
      // Leave unfloated Latin drop-caps (`[T]he …`) and colon-introduced graphics (`扫码：[qr]`) alone.
      if (seg.beforeCount === 0 && /^[a-z]/.test(seg.firstAfterChar)) continue;
      if (seg.afterCount === 0 && (seg.lastBeforeChar === ':' || seg.lastBeforeChar === '：')) continue;
    }

    const blockW = block.getBoundingClientRect().width || window.innerWidth;
    const atNatural = Math.abs(rect.height - nh) <= 2 && Math.abs(rect.width - nw) <= 2;
    const clampedToCol = rect.width >= blockW - 2 && nw >= blockW - 2;
    const htmlW = parseFloat(img.getAttribute('width') || '');
    const htmlH = parseFloat(img.getAttribute('height') || '');
    const fromHtmlAttr =
      (isFinite(htmlW) && Math.abs(rect.width - htmlW) <= 2)
      || (isFinite(htmlH) && Math.abs(rect.height - htmlH) <= 2);
    if (!atNatural && !clampedToCol && !fromHtmlAttr) continue;

    actions.push({ img, fit: true, va: false, blend: isMonochromeGlyph(img) });
  }

  for (let i = 0; i < actions.length; i++) {
    const a = actions[i];
    if (a.fit) a.img.classList.add('yy-glyph-fit');
    if (a.va) a.img.classList.add('yy-glyph-va');
    if (a.blend) a.img.classList.add('yy-glyph-blend');
  }
}
