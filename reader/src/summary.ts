// Refined paper-native chapter summary card ("伴读笺").
// Native owns generation, persistence, and the global "章首显示摘要" switch (`enabled`); this module
// renders the read-only AI summary card or pill trigger and reports button actions back to native.

export type ChapterSummaryAction = 'generate' | 'regenerate' | 'delete' | 'collapse' | 'expand' | 'hideAll' | 'cancel';

export interface ChapterSummaryState {
  enabled: boolean;
  text: string | null;
  loading?: boolean;
  collapsed?: boolean;
  error?: string | null;
}

interface Copy {
  title: string;
  subtitle: string;
  loadingSub: string;
  generate: string;
  regen: string;
  remove: string;
  hideAll: string;
  noShow: string;
  collapse: string;
  stop: string;
  retry: string;
  expand: string;
}

function copyForUi(): Copy {
  const ui = document.documentElement.getAttribute('data-yy-ui') || 'zh';
  if (ui === 'en') {
    return {
      title: 'Chapter Summary',
      subtitle: 'Quick guide',
      loadingSub: 'Reading…',
      generate: 'Summarize this chapter',
      regen: 'Redo',
      remove: 'Remove',
      hideAll: 'Hide all',
      noShow: 'Hide all',
      collapse: 'Collapse',
      stop: 'Stop',
      retry: 'Retry',
      expand: 'Chapter summary',
    };
  }
  if (ui === 'zh-Hant') {
    return {
      title: '本章摘要',
      subtitle: '書伴速覽',
      loadingSub: '正在梳理…',
      generate: '生成本章摘要',
      regen: '重寫',
      remove: '移除',
      hideAll: '全部隱藏',
      noShow: '全部隱藏',
      collapse: '收起',
      stop: '停止',
      retry: '重試',
      expand: '展開本章摘要',
    };
  }
  return {
    title: '本章摘要',
    subtitle: '书伴速览',
    loadingSub: '正在梳理…',
    generate: '生成本章摘要',
    regen: '重写',
    remove: '移除',
    hideAll: '全部隐藏',
    noShow: '全部隐藏',
    collapse: '收起',
    stop: '停止',
    retry: '重试',
    expand: '展开本章摘要',
  };
}

let currentState: ChapterSummaryState | null = null;
let cardEl: HTMLElement | null = null;
let lastMode: 'none' | 'pill' | 'card' = 'none';
let lastRenderKey = '';

function contentEl(): HTMLElement {
  return (document.getElementById('yy-content') || document.body) as HTMLElement;
}

function canMount(content: HTMLElement): boolean {
  if (content.getAttribute('data-kind') === 'image') return false;
  return !!content.querySelector('.s');
}

function mountAnchor(content: HTMLElement): Element | null {
  const meta = content.querySelector('.yy-meta');
  if (meta && content.contains(meta)) {
    const parent = meta.parentElement;
    if (parent && parent !== content && parent.nodeName === 'HEADER') return parent;
    return meta;
  }
  const title = content.querySelector('.yy-t');
  if (title && content.contains(title)) {
    const parent = title.parentElement;
    if (parent && parent !== content && parent.nodeName === 'HEADER') return parent;
    return title;
  }
  const first = content.firstElementChild;
  if (first && (/^H[1-6]$/.test(first.nodeName) || first.nodeName === 'HEADER')) {
    return first;
  }
  return null;
}

function ensureMounted(content: HTMLElement): HTMLElement {
  if (cardEl && content.contains(cardEl)) return cardEl;
  const existing = content.querySelector('aside.yy-ch-summary') as HTMLElement | null;
  if (existing) {
    cardEl = existing;
    return existing;
  }
  const el = document.createElement('aside');
  el.className = 'yy-ch-summary';
  el.setAttribute('data-yy-summary', '1');
  el.setAttribute('contenteditable', 'false');
  const anchor = mountAnchor(content);
  if (anchor) anchor.insertAdjacentElement('afterend', el);
  else content.insertBefore(el, content.firstChild);
  cardEl = el;
  return el;
}

function removeCard(): boolean {
  const existing = cardEl || (contentEl().querySelector('aside.yy-ch-summary') as HTMLElement | null);
  cardEl = null;
  lastMode = 'none';
  lastRenderKey = '';
  if (existing && existing.parentNode) {
    existing.parentNode.removeChild(existing);
    return true;
  }
  return false;
}

/** Pure-CSS 3-line summary glyph (no <img>/<svg> so layout.ts `fitPictures()` never mistakes it
 *  for book artwork, and zero circle/halo around it). */
function makeSummaryIcon(size: 'sm' | 'md', loading: boolean): HTMLSpanElement {
  const icon = document.createElement('span');
  icon.className =
    (size === 'sm' ? 'yy-ch-sum-icon yy-ch-sum-icon-sm' : 'yy-ch-sum-icon') +
    (loading ? ' yy-ch-sum-icon-pulse' : '');
  icon.setAttribute('aria-hidden', 'true');
  for (let i = 0; i < 3; i++) {
    icon.appendChild(document.createElement('i'));
  }
  return icon;
}

function makeActionButton(label: string, action: ChapterSummaryAction, extraClass = ''): HTMLButtonElement {
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = extraClass ? `yy-ch-sum-btn ${extraClass}` : 'yy-ch-sum-btn';
  btn.setAttribute('data-yy-summary-action', action);
  btn.textContent = label;
  return btn;
}

/** Applies the summary state to `#yy-content`. Returns true when document height or visibility changed
 *  and the caller should trigger a relayout. */
export function setChapterSummary(state: ChapterSummaryState | null): boolean {
  currentState = state;
  return render();
}

/** Re-mounts the active summary after DOM rebuilds such as toggling dialogue bubbles. */
export function remountChapterSummary(): void {
  if (!currentState || !currentState.enabled) return;
  cardEl = null;
  lastMode = 'none';
  lastRenderKey = '';
  render();
}

function render(): boolean {
  const content = contentEl();
  if (!currentState || !currentState.enabled || !canMount(content)) {
    return removeCard();
  }

  const text = (currentState.text || '').trim();
  const loading = !!currentState.loading;
  const error = (currentState.error || '').trim();
  const collapsed = !!currentState.collapsed && !loading && !error;
  const copy = copyForUi();

  const wantPill = (!text && !loading && !error) || (!!text && collapsed);
  const nextMode: 'pill' | 'card' = wantPill ? 'pill' : 'card';

  const el = ensureMounted(content);
  const prevHeight = el.offsetHeight;

  // Fast streaming path: update body text in-place without rebuilding DOM nodes.
  if (nextMode === 'card' && lastMode === 'card' && loading && text) {
    const body = el.querySelector('.yy-ch-sum-text') as HTMLElement | null;
    if (body && el.getAttribute('data-yy-sum-state') === 'streaming') {
      if (body.textContent !== text) body.textContent = text;
      return Math.abs(el.offsetHeight - prevHeight) > 1;
    }
  }

  const renderKey = `${nextMode}|${loading ? 1 : 0}|${collapsed ? 1 : 0}|${error}|${text}|${copy.title}`;
  if (renderKey === lastRenderKey && el.childNodes.length > 0) {
    return false;
  }
  lastRenderKey = renderKey;
  lastMode = nextMode;

  el.textContent = '';

  if (nextMode === 'pill') {
    el.className = 'yy-ch-summary yy-ch-summary-pill-row';
    el.setAttribute('data-yy-sum-state', text ? 'collapsed' : 'empty');

    const pill = document.createElement('button');
    pill.type = 'button';
    pill.className = 'yy-ch-sum-pill';
    pill.setAttribute('data-yy-summary-action', text ? 'expand' : 'generate');
    pill.appendChild(makeSummaryIcon('sm', false));

    const lbl = document.createElement('span');
    lbl.className = 'yy-ch-sum-pill-lbl';
    lbl.textContent = text ? copy.expand : copy.generate;
    pill.appendChild(lbl);

    el.appendChild(pill);
    el.appendChild(makeActionButton(copy.noShow, 'hideAll', 'yy-ch-sum-pill-hide'));
    return Math.abs(el.offsetHeight - prevHeight) > 1 || prevHeight === 0;
  }

  el.className = 'yy-ch-summary yy-ch-summary-card';
  el.setAttribute('data-yy-sum-state', loading ? (text ? 'streaming' : 'skeleton') : error ? 'error' : 'ready');

  const wave = document.createElement('span');
  wave.className = 'yy-ch-sum-wave';
  wave.setAttribute('aria-hidden', 'true');
  el.appendChild(wave);

  const head = document.createElement('div');
  head.className = 'yy-ch-sum-head';

  const brand = document.createElement('div');
  brand.className = 'yy-ch-sum-brand';
  brand.appendChild(makeSummaryIcon('md', loading));

  const titleWrap = document.createElement('div');
  titleWrap.className = 'yy-ch-sum-titles';

  const title = document.createElement('span');
  title.className = 'yy-ch-sum-title';
  title.textContent = copy.title;
  titleWrap.appendChild(title);

  const sub = document.createElement('span');
  sub.className = 'yy-ch-sum-sub';
  sub.textContent = loading ? copy.loadingSub : copy.subtitle;
  titleWrap.appendChild(sub);

  brand.appendChild(titleWrap);
  head.appendChild(brand);

  const actions = document.createElement('div');
  actions.className = loading || error ? 'yy-ch-sum-actions yy-ch-sum-actions-always' : 'yy-ch-sum-actions';
  if (loading) {
    actions.appendChild(makeActionButton(copy.stop, 'cancel'));
  } else if (error) {
    actions.appendChild(makeActionButton(copy.retry, 'generate'));
    actions.appendChild(makeActionButton(copy.collapse, 'collapse'));
  } else {
    actions.appendChild(makeActionButton(copy.regen, 'regenerate'));
    actions.appendChild(makeActionButton(copy.remove, 'delete', 'yy-ch-sum-btn-danger'));
    actions.appendChild(makeActionButton(copy.hideAll, 'hideAll'));
    actions.appendChild(makeActionButton(copy.collapse, 'collapse'));
  }
  head.appendChild(actions);
  el.appendChild(head);

  if (loading && !text) {
    const sk = document.createElement('div');
    sk.className = 'yy-ch-sum-skel';
    sk.innerHTML = '<span style="width:100%"></span><span style="width:86%"></span><span style="width:60%"></span>';
    el.appendChild(sk);
  } else if (error) {
    const err = document.createElement('p');
    err.className = 'yy-ch-sum-error';
    err.textContent = error;
    el.appendChild(err);
  } else {
    const p = document.createElement('p');
    p.className = 'yy-ch-sum-text';
    p.textContent = text;
    el.appendChild(p);
  }

  return Math.abs(el.offsetHeight - prevHeight) > 1 || prevHeight === 0;
}

const VALID_ACTIONS: ReadonlySet<string> = new Set([
  'generate',
  'regenerate',
  'delete',
  'collapse',
  'expand',
  'hideAll',
  'cancel',
]);

/** Detects taps inside the mounted chapter summary block so taps.ts can forward actions
 *  without triggering page turns or selection chrome. */
export function summaryHit(el: Element | null): { inside: boolean; action: ChapterSummaryAction | null } {
  if (!el || !el.closest) return { inside: false, action: null };
  const box = el.closest('.yy-ch-summary');
  if (!box) return { inside: false, action: null };
  const btn = el.closest('[data-yy-summary-action]');
  const raw = btn ? btn.getAttribute('data-yy-summary-action') : null;
  const action = raw && VALID_ACTIONS.has(raw) ? (raw as ChapterSummaryAction) : null;
  return { inside: true, action };
}
