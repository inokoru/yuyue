// Reader -> native messages (contract §5).
// Apple: window.webkit.messageHandlers.yy.postMessage(obj)
// Android: window.yyNative.postMessage(JSON.stringify(obj))
// Windows (WebView2): window.chrome.webview.postMessage(obj)
// Neither (tests, demo): queued on window.yyOutbox and, inside an iframe, forwarded to the parent.

import type { WordHit } from './foreign';
import type { ImageHit } from './images';

export interface VisibleSpan {
  start: { s: number; o: number };
  end: { s: number; o: number };
}

export interface Geometry {
  section: number;
  pageCount: number;
  pageWidth: number;
  pageHeight: number;
  sentencePages: number[];
  pageFirstSentence: number[];
  layoutGeneration?: number;
}

/** A link in the book. A note marker (`.yy-noteref`) also says what it shows ("1") and the
 *  words just before it, for the card native opens in place. */
export type Link = { target: string; note?: { label: string; before: string } } | { external: string };

export type Message =
  | ({ type: 'ready' | 'layout' } & Geometry)
  | {
      type: 'tap';
      x: number;
      y: number;
      width: number;
      height: number;
      sentence: number | null;
      link: Link | null;
      mark: string | null;
      /** 点词: the word clicked, in a book read in another language. */
      word: WordHit | null;
      /** 点图: the illustration or diagram tapped, for the native zoomable lightbox. */
      image?: ImageHit | null;
    }
  | { type: 'doubleTap'; sentence: number | null; x: number; y: number }
  /** A right-click (or long press) on the text: where, so the native menu can offer what fits
   *  there (谁说的 inside a quote, 查词典 on a word, highlight actions on a mark). Sent before the menu opens. */
  | {
      type: 'context';
      sentence: number | null;
      offset: number | null;
      x: number;
      y: number;
      mark?: string | null;
      word?: WordHit | null;
    }
  | {
      type: 'selection';
      start: { s: number; o: number } | null;
      end: { s: number; o: number } | null;
      text: string | null;
      rect: { x: number; y: number; width: number; height: number } | null;
    }
  /** 划线手柄拖动中: native hides the floating card while the reader resizes a highlight. */
  | { type: 'markDrag'; id: string; dragging: boolean }
  /** 划线范围已调整: new start/end points, extracted text, and updated viewport rect. */
  | {
      type: 'markRange';
      id: string;
      start: { s: number; o: number };
      end: { s: number; o: number };
      text: string;
      rect: { x: number; y: number; width: number; height: number } | null;
    }
  | { type: 'activePage'; sentence: number; page: number }
  /** 气泡: the avatar or name of bubble `line` (its index in setBubbles' list) was clicked. */
  | { type: 'bubble'; line: number; choice: string | null; x: number; y: number }
  | { type: 'page'; page: number }
  | { type: 'scroll'; sentence: number | null; progress: number }
  /** Continuous vertical scroll crossed into the previous (-1) or next (+1) chapter seam. */
  | { type: 'continuousEdge'; deltaY: number; offset: number }
  /** Conservative visible text spans in the active viewport for read-coverage tracking.
   *  `confirmed` is `true` only after the spans stayed stably visible in the foreground for the
   *  dwell threshold (default 1000ms), preventing rapid flipping from marking unread pages read. */
  | { type: 'visibleTextRanges'; section: number; layoutGeneration: number; spans: VisibleSpan[]; confirmed?: boolean }
  /** Quiet chapter-top headnote summary action tapped inside the section page. */
  | {
      type: 'chapterSummary';
      section: number;
      action: 'generate' | 'regenerate' | 'delete' | 'collapse' | 'expand' | 'hideAll' | 'cancel';
    }
  | { type: 'log'; level: 'debug' | 'info' | 'warn' | 'error'; message: string };

interface BridgeWindow {
  webkit?: { messageHandlers?: { yy?: { postMessage(m: unknown): void } } };
  yyNative?: { postMessage(s: string): void; postMessageFrom?(s: string, href: string): void };
  chrome?: { webview?: { postMessage(m: unknown): void } };
  yyOutbox?: Message[];
}

export function post(msg: Message): void {
  if (isPreview) return;
  const w = window as unknown as BridgeWindow;
  try {
    const apple = w.webkit && w.webkit.messageHandlers && w.webkit.messageHandlers.yy;
    if (apple) {
      apple.postMessage(msg);
      return;
    }
    if (w.yyNative && typeof w.yyNative.postMessageFrom === 'function') {
      w.yyNative.postMessageFrom(JSON.stringify(msg), window.location.href);
      return;
    }
    if (w.yyNative && typeof w.yyNative.postMessage === 'function') {
      w.yyNative.postMessage(JSON.stringify(msg));
      return;
    }
    const webview = w.chrome && w.chrome.webview;
    if (webview && typeof webview.postMessage === 'function') {
      webview.postMessage(msg);
      return;
    }
  } catch (e) {
    // fall through to the queue so nothing is lost while debugging
  }
  (w.yyOutbox || (w.yyOutbox = [])).push(msg);
  if (window.parent !== window) {
    try {
      window.parent.postMessage({ yy: msg }, '*');
    } catch (e) {
      /* cross-origin parent without a listener: ignore */
    }
  }
}

export const isPreview = window.parent !== window && new URLSearchParams(location.search).has('yy-preview');

export function log(level: 'debug' | 'info' | 'warn' | 'error', message: string): void {
  post({ type: 'log', level, message });
}
