// Tappable images & diagrams inside #yy-content, reported on `tap.image` so native hosts can open
// a zoomable floating lightbox (issue #192).

export interface ImageHit {
  /** Resolved image URL (e.g. `.../book/<id>/r/...`, `data:image/...`) or PNG data URL rasterized
   *  from an inline/linked SVG so every native platform can render and zoom it crisply. */
  src: string;
  /** Optional caption from `<figcaption>`, `alt`, `title`, or `<svg><title>`. */
  caption: string | null;
  naturalWidth: number;
  naturalHeight: number;
  rect: { x: number; y: number; width: number; height: number };
}

export interface ImageMatch {
  hit: ImageHit;
  /** Present only for inline vector `<svg>` diagrams that should be rasterized asynchronously
   *  before posting, falling back to `hit.src` (`data:image/svg+xml`) on failure. */
  asyncSvg?: SVGSVGElement;
}

const EXCLUDED_CONTAINER = '.yy-ch-summary, .yy-footnote, .yy-md-img-fallback, .yy-md-net-img, .yy-bubble, .yy-bubble-avatar';
const VECTOR_PRIMITIVES = 'path, rect, circle, ellipse, polygon, polyline, line, text';
const MAX_RASTER_DIM = 2400;
const MIN_RASTER_DIM = 1200;

function cleanText(raw: string | null | undefined): string | null {
  if (!raw) return null;
  const trimmed = raw.replace(/\s+/g, ' ').trim();
  return trimmed.length > 0 ? trimmed : null;
}

function figureCaptionOf(el: Element): string | null {
  const fig = el.closest('figure');
  if (!fig) return null;
  const cap = fig.querySelector('figcaption');
  return cleanText(cap?.textContent);
}

function resolveUrl(raw: string): string {
  const trimmed = raw.trim();
  if (!trimmed) return '';
  if (/^data:/i.test(trimmed)) return trimmed;
  try {
    return new URL(trimmed, document.baseURI).href;
  } catch {
    return trimmed;
  }
}

function isSvgUrl(url: string): boolean {
  if (/^data:image\/svg\+xml/i.test(url)) return true;
  try {
    const pathname = new URL(url, document.baseURI).pathname;
    return /\.svg$/i.test(pathname);
  } catch {
    return /\.svg(?:[?#]|$)/i.test(url);
  }
}

function rasterTargetSize(w: number, h: number): { width: number; height: number } {
  const safeW = Math.max(1, w);
  const safeH = Math.max(1, h);
  const longest = Math.max(safeW, safeH);
  let scale = Math.max(2, window.devicePixelRatio || 2);
  if (longest * scale < MIN_RASTER_DIM) scale = MIN_RASTER_DIM / longest;
  if (longest * scale > MAX_RASTER_DIM) scale = MAX_RASTER_DIM / longest;
  return {
    width: Math.max(1, Math.round(safeW * scale)),
    height: Math.max(1, Math.round(safeH * scale)),
  };
}

function rasterizeImageElement(img: HTMLImageElement, fallbackW: number, fallbackH: number): { src: string; width: number; height: number } | null {
  try {
    const baseW = img.naturalWidth > 0 ? img.naturalWidth : fallbackW;
    const baseH = img.naturalHeight > 0 ? img.naturalHeight : fallbackH;
    const { width, height } = rasterTargetSize(baseW, baseH);
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    const ctx = canvas.getContext('2d');
    if (!ctx) return null;
    ctx.drawImage(img, 0, 0, width, height);
    const url = canvas.toDataURL('image/png');
    if (!url || !url.startsWith('data:image/png')) return null;
    return { src: url, width, height };
  } catch {
    return null;
  }
}

function serializeSvg(svg: SVGSVGElement, fallbackW: number, fallbackH: number): { dataUrl: string; width: number; height: number } | null {
  const vb = svg.viewBox?.baseVal;
  const width = Math.max(1, Math.round((vb && vb.width > 0 ? vb.width : fallbackW) || 1));
  const height = Math.max(1, Math.round((vb && vb.height > 0 ? vb.height : fallbackH) || 1));
  const clone = svg.cloneNode(true) as SVGSVGElement;
  if (!clone.getAttribute('xmlns')) clone.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
  if (!clone.getAttribute('viewBox')) clone.setAttribute('viewBox', `0 0 ${width} ${height}`);
  clone.setAttribute('width', String(width));
  clone.setAttribute('height', String(height));
  try {
    const color = getComputedStyle(svg).color;
    if (color && !clone.style.color) clone.style.color = color;
  } catch {
    /* ignore style read errors */
  }
  try {
    const xml = new XMLSerializer().serializeToString(clone);
    const dataUrl = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(xml);
    return { dataUrl, width, height };
  } catch {
    return null;
  }
}

/** Rasterizes an inline `<svg>` diagram onto a high-DPI PNG data URL so Android, iOS, macOS,
 *  and Windows native lightboxes can zoom it without needing native SVG engines. */
export function rasterizeInlineSvg(svg: SVGSVGElement, fallback: ImageHit): Promise<ImageHit> {
  const serialized = serializeSvg(svg, fallback.naturalWidth || fallback.rect.width, fallback.naturalHeight || fallback.rect.height);
  if (!serialized) return Promise.resolve(fallback);
  return new Promise((resolve) => {
    let settled = false;
    const finish = (hit: ImageHit): void => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(hit);
    };
    const timer = window.setTimeout(() => finish(fallback), 300);
    const img = new Image();
    img.onload = () => {
      const rendered = rasterizeImageElement(img, serialized.width, serialized.height);
      if (rendered) {
        finish({
          ...fallback,
          src: rendered.src,
          naturalWidth: rendered.width,
          naturalHeight: rendered.height,
        });
      } else {
        finish(fallback);
      }
    };
    img.onerror = () => finish(fallback);
    img.src = serialized.dataUrl;
  });
}

function roundRect(r: DOMRect): { x: number; y: number; width: number; height: number } {
  return {
    x: Math.round(r.left),
    y: Math.round(r.top),
    width: Math.round(r.width),
    height: Math.round(r.height),
  };
}

/** Resolves a tappable book illustration/diagram under `target`, ignoring inline glyph images,
 *  tiny decorative icons, broken images, and UI chrome elements. */
export function imageAt(target: Element | null, content: HTMLElement): ImageMatch | null {
  if (!target || !content.contains(target)) return null;
  if (target.closest(EXCLUDED_CONTAINER)) return null;

  const img = target.closest('img') as HTMLImageElement | null;
  if (img && content.contains(img)) {
    if (
      img.classList.contains('yy-glyph-fit') ||
      img.classList.contains('yy-glyph-va') ||
      img.classList.contains('yy-glyph-blend')
    ) {
      return null;
    }
    if (!img.complete || !(img.naturalWidth > 0) || !(img.naturalHeight > 0)) return null;
    const r = img.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return null;
    if (r.width < 36 && r.height < 36 && img.naturalWidth < 64 && img.naturalHeight < 64) return null;

    const rawSrc = img.currentSrc || img.src || img.getAttribute('src') || '';
    const resolved = resolveUrl(rawSrc);
    if (!resolved) return null;

    let src = resolved;
    let naturalWidth = Math.round(img.naturalWidth);
    let naturalHeight = Math.round(img.naturalHeight);
    if (isSvgUrl(resolved)) {
      const raster = rasterizeImageElement(img, r.width, r.height);
      if (raster) {
        src = raster.src;
        naturalWidth = raster.width;
        naturalHeight = raster.height;
      }
    }

    const caption = figureCaptionOf(img) || cleanText(img.getAttribute('alt')) || cleanText(img.getAttribute('title'));
    return {
      hit: {
        src,
        caption,
        naturalWidth,
        naturalHeight,
        rect: roundRect(r),
      },
    };
  }

  const svg = target.closest('svg') as SVGSVGElement | null;
  if (svg && content.contains(svg)) {
    const r = svg.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return null;
    if (r.width < 36 && r.height < 36) return null;

    const svgTitle = cleanText(svg.querySelector('title')?.textContent);
    const caption = figureCaptionOf(svg) || svgTitle || cleanText(svg.getAttribute('aria-label'));

    // Single-image SVG wrapper (common in EPUB full-page covers and scans): pass the underlying raster URL.
    const svgImages = svg.querySelectorAll('image');
    const hasVectorShapes = svg.querySelector(VECTOR_PRIMITIVES) != null;
    if (svgImages.length > 0 && !hasVectorShapes) {
      const imageEl = (target.closest('image') || svgImages[0]) as SVGImageElement;
      const rawHref =
        imageEl.getAttribute('href') ||
        imageEl.getAttributeNS('http://www.w3.org/1999/xlink', 'href') ||
        imageEl.getAttribute('xlink:href') ||
        '';
      const resolved = resolveUrl(rawHref);
      if (resolved) {
        const vb = svg.viewBox?.baseVal;
        const attrW = parseFloat(imageEl.getAttribute('width') || '');
        const attrH = parseFloat(imageEl.getAttribute('height') || '');
        const naturalWidth = Math.round((attrW > 0 ? attrW : vb && vb.width > 0 ? vb.width : r.width) || r.width);
        const naturalHeight = Math.round((attrH > 0 ? attrH : vb && vb.height > 0 ? vb.height : r.height) || r.height);
        return {
          hit: {
            src: resolved,
            caption,
            naturalWidth,
            naturalHeight,
            rect: roundRect(r),
          },
        };
      }
    }

    // Inline vector SVG diagram/flowchart: serialize synchronously as fallback and rasterize to PNG.
    const serialized = serializeSvg(svg, r.width, r.height);
    if (!serialized) return null;
    return {
      hit: {
        src: serialized.dataUrl,
        caption,
        naturalWidth: serialized.width,
        naturalHeight: serialized.height,
        rect: roundRect(r),
      },
      asyncSvg: svg,
    };
  }

  return null;
}
