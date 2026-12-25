// Paper-and-ink chapter summary headnote ("章首摘要纸笺").
// Native owns generation, persistence, and the global "章首显示摘要" switch (`enabled`); this module
// mounts a subtle monochrome trigger directly inside `.yy-meta` (falling back to a quiet bar when
// `.yy-meta` is absent or hidden), renders the calm structured summary card / collapsed strip, handles
// local clipboard copy, and reports native actions back through the bridge.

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
  pointsLabel: string;
  loadingSub: string;
  metaGenerate: string;
  metaLoading: string;
  metaSummary: string;
  generate: string;
  copy: string;
  copied: string;
  regen: string;
  remove: string;
  hideAll: string;
  collapse: string;
  stop: string;
  retry: string;
  expand: string;
}

function copyForUi(): Copy {
  const ui = document.documentElement.getAttribute('data-yy-ui') || 'zh';
  if (ui === 'en') {
    return {
      title: 'Summary',
      pointsLabel: 'Key points',
      loadingSub: 'Summarizing…',
      metaGenerate: 'Summary',
      metaLoading: 'Summarizing',
      metaSummary: 'Summary',
      generate: 'Summarize this chapter',
      copy: 'Copy',
      copied: 'Copied',
      regen: 'Redo',
      remove: 'Remove',
      hideAll: 'Hide all',
      collapse: 'Collapse',
      stop: 'Stop',
      retry: 'Retry',
      expand: 'Expand',
    };
  }
  if (ui === 'zh-Hant') {
    return {
      title: '摘要',
      pointsLabel: '要點',
      loadingSub: '梳理中…',
      metaGenerate: '生成摘要',
      metaLoading: '梳理中',
      metaSummary: '摘要',
      generate: '生成本章摘要',
      copy: '複製',
      copied: '已複製',
      regen: '重寫',
      remove: '移除',
      hideAll: '全部隱藏',
      collapse: '收起',
      stop: '停止',
      retry: '重試',
      expand: '展開',
    };
  }
  return {
    title: '摘要',
    pointsLabel: '要点',
    loadingSub: '梳理中…',
    metaGenerate: '生成摘要',
    metaLoading: '梳理中',
    metaSummary: '摘要',
    generate: '生成本章摘要',
    copy: '复制',
    copied: '已复制',
    regen: '重写',
    remove: '移除',
    hideAll: '全部隐藏',
    collapse: '收起',
    stop: '停止',
    retry: '重试',
    expand: '展开',
  };
}

interface ParsedPoint {
  num: string;
  title: string | null;
  body: string;
}

interface ParsedSummary {
  lead: string;
  points: ParsedPoint[];
  preview: string;
  plainCopy: string;
}

const LEAD_PREFIX_RE =
  /^(?:本章摘要|章节摘要|章節摘要|一句话总结|一句話總結|核心摘要|摘要|chapter\s+summary|one-sentence\s+summary|summary|overview)\s*[:：]\s*/i;
const STANDALONE_HEADING_RE = /^(?:摘要|本章摘要|章节摘要|章節摘要|summary|chapter\s+summary)$/i;
const POINTS_HEADING_RE = /^(?:要点|要點|核心要点|核心要點|主要内容|主要內容|key\s*points?|takeaways?)\s*[:：]?$/i;
const LIST_ITEM_RE = /^(?:(\d+)\s*[.、)）]\s*|[-*•·]\s+)(.+)$/;
const BOLD_TITLE_RE = /^\*\*([^*]{1,28}?)\*\*\s*([:：])\s*(.*)$/;
const PLAIN_TITLE_RE = /^([^:：\n]{1,18}?)([:：])\s*(.+)$/;

function stripBoldMarkers(s: string): string {
  return s.replace(/\*\*([^*]+)\*\*/g, '$1').trim();
}

function splitPointTitle(rawBody: string): { title: string | null; body: string } {
  const trimmed = rawBody.trim();
  const boldMatch = BOLD_TITLE_RE.exec(trimmed);
  if (boldMatch) {
    const title = boldMatch[1].trim();
    const body = stripBoldMarkers(boldMatch[3]);
    if (title) return { title: title + boldMatch[2], body };
  }
  const clean = stripBoldMarkers(trimmed);
  const plainMatch = PLAIN_TITLE_RE.exec(clean);
  if (plainMatch) {
    const candidate = plainMatch[1].trim();
    const rest = plainMatch[3].trim();
    // Avoid splitting URLs or long clauses; only treat concise lead-ins as bold labels.
    if (candidate && rest && !/https?$/i.test(candidate) && !/[。！？.!?]/.test(candidate)) {
      return { title: candidate + plainMatch[2], body: rest };
    }
  }
  return { title: null, body: clean };
}

function parseSummary(raw: string, copy: Copy): ParsedSummary {
  let normalized = raw.replace(/\r\n/g, '\n').replace(/\r/g, '\n').trim();
  if (normalized.startsWith('```')) {
    const nl = normalized.indexOf('\n');
    normalized = (nl >= 0 ? normalized.slice(nl + 1) : normalized.slice(3)).trim();
    if (normalized.endsWith('```')) normalized = normalized.slice(0, -3).trim();
  }

  const lines = normalized.split('\n');
  const leadParts: string[] = [];
  const points: ParsedPoint[] = [];
  let inPoints = false;
  let sawFirst = false;

  for (let i = 0; i < lines.length; i++) {
    let line = lines[i].trim();
    if (!line) continue;

    if (!sawFirst) {
      const unheading = line.replace(/^#+\s*/, '').trim();
      if (STANDALONE_HEADING_RE.test(unheading)) continue;
      const withoutPrefix = unheading.replace(LEAD_PREFIX_RE, '').trim();
      if (!withoutPrefix) continue;
      line = withoutPrefix;
      sawFirst = true;
    }

    const plainCheck = line.replace(/^#+\s*/, '').replace(/\*\*/g, '').trim();
    if (POINTS_HEADING_RE.test(plainCheck)) {
      inPoints = true;
      continue;
    }

    const itemMatch = LIST_ITEM_RE.exec(line);
    if (itemMatch) {
      inPoints = true;
      const num = itemMatch[1] ? `${itemMatch[1]}.` : `${points.length + 1}.`;
      const split = splitPointTitle(itemMatch[2]);
      points.push({ num, title: split.title, body: split.body });
      continue;
    }

    if (inPoints && points.length > 0) {
      const prev = points[points.length - 1];
      const extra = stripBoldMarkers(line);
      if (extra) prev.body = prev.body ? `${prev.body} ${extra}` : extra;
    } else {
      leadParts.push(stripBoldMarkers(line));
    }
  }

  const lead = leadParts.join('\n').trim();
  const firstPoint = points[0];
  const preview =
    lead.split('\n')[0]?.trim() ||
    (firstPoint ? `${firstPoint.title || ''}${firstPoint.body}`.trim() : normalized);

  const copyParts: string[] = [];
  if (lead) copyParts.push(lead);
  if (points.length > 0) {
    copyParts.push(`${copy.pointsLabel}：`);
    for (const pt of points) {
      copyParts.push(`${pt.num} ${pt.title ? pt.title + pt.body : pt.body}`);
    }
  }
  const plainCopy = copyParts.length > 0 ? copyParts.join('\n') : normalized;

  return { lead, points, preview, plainCopy };
}

let currentState: ChapterSummaryState | null = null;
let cardEl: HTMLElement | null = null;
let lastRenderKey = '';
let copyFeedbackTimer: number | null = null;

function contentEl(): HTMLElement {
  return (document.getElementById('yy-content') || document.body) as HTMLElement;
}

function canMount(content: HTMLElement): boolean {
  if (content.getAttribute('data-kind') === 'image') return false;
  return !!content.querySelector('.s');
}

function visibleMetaEl(content: HTMLElement): HTMLElement | null {
  if (document.documentElement.getAttribute('data-yy-hide-meta') === '1') return null;
  const meta = content.querySelector('.yy-meta') as HTMLElement | null;
  if (!meta || !content.contains(meta)) return null;
  return meta;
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

function ensureCardMounted(content: HTMLElement): HTMLElement {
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

function removeCardOnly(content: HTMLElement): boolean {
  const existing = cardEl || (content.querySelector('aside.yy-ch-summary') as HTMLElement | null);
  cardEl = null;
  if (existing && existing.parentNode) {
    existing.parentNode.removeChild(existing);
    return true;
  }
  return false;
}

function removeMetaTrigger(content: HTMLElement): boolean {
  const nodes = content.querySelectorAll('[data-yy-summary-meta="1"]');
  if (nodes.length === 0) return false;
  nodes.forEach((n) => n.parentNode && n.parentNode.removeChild(n));
  return true;
}

function removeAll(content: HTMLElement): boolean {
  const a = removeCardOnly(content);
  const b = removeMetaTrigger(content);
  lastRenderKey = '';
  return a || b;
}

/** Pure-CSS monochrome 3-line summary glyph (no <img>/<svg> so layout.ts `fitPictures()` never
 *  mistakes it for book artwork). Matches the weight and color of `.yy-rd` / `.yy-ls` meta icons. */
function makeSummaryIcon(loading: boolean): HTMLSpanElement {
  const icon = document.createElement('span');
  icon.className = 'yy-ch-sum-icon' + (loading ? ' yy-ch-sum-icon-pulse' : '');
  icon.setAttribute('aria-hidden', 'true');
  for (let i = 0; i < 3; i++) {
    icon.appendChild(document.createElement('i'));
  }
  return icon;
}

/** Pure-CSS hairline chevron indicator (zero SVG). */
function makeChevron(up: boolean): HTMLSpanElement {
  const chev = document.createElement('span');
  chev.className = up ? 'yy-ch-sum-chev yy-ch-sum-chev-up' : 'yy-ch-sum-chev';
  chev.setAttribute('aria-hidden', 'true');
  return chev;
}

function makeActionButton(label: string, action: ChapterSummaryAction, extraClass = ''): HTMLButtonElement {
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = extraClass ? `yy-ch-sum-btn ${extraClass}` : 'yy-ch-sum-btn';
  btn.setAttribute('data-yy-summary-action', action);
  btn.textContent = label;
  return btn;
}

function makeCopyButton(label: string): HTMLButtonElement {
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'yy-ch-sum-btn';
  btn.setAttribute('data-yy-summary-copy', '1');
  btn.textContent = label;
  return btn;
}

function writeClipboard(text: string): void {
  try {
    if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
      navigator.clipboard.writeText(text).catch(() => fallbackCopy(text));
      return;
    }
  } catch {
    // Fall through to execCommand fallback.
  }
  fallbackCopy(text);
}

function fallbackCopy(text: string): void {
  try {
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    ta.style.pointerEvents = 'none';
    document.body.appendChild(ta);
    ta.select();
    document.execCommand('copy');
    document.body.removeChild(ta);
  } catch {
    // Clipboard unavailable in restricted sandbox.
  }
}

function copyCurrentSummary(btn: Element): void {
  if (!currentState || !currentState.text) return;
  const copy = copyForUi();
  const parsed = parseSummary(currentState.text, copy);
  writeClipboard(parsed.plainCopy);
  const el = btn as HTMLElement;
  el.textContent = copy.copied;
  if (copyFeedbackTimer != null) window.clearTimeout(copyFeedbackTimer);
  copyFeedbackTimer = window.setTimeout(() => {
    copyFeedbackTimer = null;
    if (el.isConnected) el.textContent = copyForUi().copy;
  }, 1500);
}

function renderStructuredBody(container: HTMLElement, parsed: ParsedSummary, copy: Copy, streaming: boolean): void {
  const bodyWrap = document.createElement('div');
  bodyWrap.className = 'yy-ch-sum-body';

  if (parsed.lead) {
    const p = document.createElement('p');
    p.className = 'yy-ch-sum-text';
    p.textContent = parsed.lead;
    if (streaming && parsed.points.length === 0) {
      const cur = document.createElement('span');
      cur.className = 'yy-ch-sum-cursor';
      cur.setAttribute('aria-hidden', 'true');
      p.appendChild(cur);
    }
    bodyWrap.appendChild(p);
  }

  if (parsed.points.length > 0) {
    const lbl = document.createElement('div');
    lbl.className = 'yy-ch-sum-points-lbl';
    lbl.textContent = copy.pointsLabel;
    bodyWrap.appendChild(lbl);

    const list = document.createElement('ol');
    list.className = 'yy-ch-sum-list';
    for (let i = 0; i < parsed.points.length; i++) {
      const pt = parsed.points[i];
      const li = document.createElement('li');
      li.className = 'yy-ch-sum-item';

      const num = document.createElement('span');
      num.className = 'yy-ch-sum-num';
      num.textContent = pt.num;
      li.appendChild(num);

      const span = document.createElement('span');
      span.className = 'yy-ch-sum-item-txt';
      if (pt.title) {
        const strong = document.createElement('strong');
        strong.className = 'yy-ch-sum-item-title';
        strong.textContent = pt.title;
        span.appendChild(strong);
      }
      if (pt.body) {
        span.appendChild(document.createTextNode(pt.body));
      }
      if (streaming && i === parsed.points.length - 1) {
        const cur = document.createElement('span');
        cur.className = 'yy-ch-sum-cursor';
        cur.setAttribute('aria-hidden', 'true');
        span.appendChild(cur);
      }
      li.appendChild(span);
      list.appendChild(li);
    }
    bodyWrap.appendChild(list);
  }

  container.appendChild(bodyWrap);
}

function renderMetaTrigger(
  meta: HTMLElement,
  mode: 'empty' | 'collapsed' | 'loading' | 'ready' | 'error',
  copy: Copy,
): void {
  const existingBtn = meta.querySelector<HTMLButtonElement>('button.yy-ch-sum-meta-btn[data-yy-summary-meta="1"]');
  const active = mode === 'ready' || mode === 'collapsed' || mode === 'loading';

  let action: ChapterSummaryAction = 'generate';
  let label = copy.metaGenerate;
  let chevron: 'none' | 'down' | 'up' = 'none';

  if (mode === 'loading') {
    action = 'cancel';
    label = copy.metaLoading;
  } else if (mode === 'ready') {
    action = 'collapse';
    label = copy.metaSummary;
    chevron = 'up';
  } else if (mode === 'collapsed') {
    action = 'expand';
    label = copy.metaSummary;
    chevron = 'down';
  } else if (mode === 'error') {
    action = 'generate';
    label = copy.metaSummary;
  }

  // Update the mounted trigger in place so the chevron smoothly rotates instead of snapping on re-mount.
  if (existingBtn) {
    existingBtn.className = active ? 'yy-ch-sum-meta-btn yy-ch-sum-meta-btn-active' : 'yy-ch-sum-meta-btn';
    existingBtn.setAttribute('data-yy-summary-action', action);
    const icon = existingBtn.querySelector<HTMLElement>('.yy-ch-sum-icon');
    if (icon) icon.classList.toggle('yy-ch-sum-icon-pulse', mode === 'loading');
    const lbl = existingBtn.querySelector<HTMLElement>('.yy-ch-sum-meta-lbl');
    if (lbl) lbl.textContent = label;
    const chev = existingBtn.querySelector<HTMLElement>('.yy-ch-sum-chev');
    if (chevron === 'none') {
      chev?.remove();
    } else if (chev) {
      chev.classList.toggle('yy-ch-sum-chev-up', chevron === 'up');
    } else {
      existingBtn.appendChild(makeChevron(chevron === 'up'));
    }
    return;
  }

  removeMetaTrigger(meta.parentElement || contentEl());
  meta.querySelectorAll('[data-yy-summary-meta="1"]').forEach((n) => n.remove());

  const sep = document.createElement('span');
  sep.className = 'yy-ch-sum-meta-sep';
  sep.setAttribute('data-yy-summary-meta', '1');
  sep.setAttribute('aria-hidden', 'true');
  sep.textContent = '·';

  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = active ? 'yy-ch-sum-meta-btn yy-ch-sum-meta-btn-active' : 'yy-ch-sum-meta-btn';
  btn.setAttribute('data-yy-summary-meta', '1');
  btn.setAttribute('contenteditable', 'false');
  btn.setAttribute('data-yy-summary-action', action);
  btn.appendChild(makeSummaryIcon(mode === 'loading'));

  const lbl = document.createElement('span');
  lbl.className = 'yy-ch-sum-meta-lbl';
  lbl.textContent = label;
  btn.appendChild(lbl);

  if (chevron !== 'none') {
    btn.appendChild(makeChevron(chevron === 'up'));
  }

  meta.appendChild(sep);
  meta.appendChild(btn);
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
  lastRenderKey = '';
  render();
}

/** Updates rendered summary labels and meta placement when UI language or `hideMeta` changes. */
export function refreshUi(): boolean {
  if (!currentState || !currentState.enabled) return false;
  return render();
}

function render(): boolean {
  const content = contentEl();
  if (!currentState || !currentState.enabled || !canMount(content)) {
    return removeAll(content);
  }

  const text = (currentState.text || '').trim();
  const loading = !!currentState.loading;
  const error = (currentState.error || '').trim();
  const collapsed = !!currentState.collapsed && !loading && !error;
  const ui = document.documentElement.getAttribute('data-yy-ui') || 'zh';
  const hideMeta = document.documentElement.getAttribute('data-yy-hide-meta') === '1';
  const meta = visibleMetaEl(content);
  const hasInlineMeta = !!meta;
  const copy = copyForUi();

  const mode: 'empty' | 'collapsed' | 'loading' | 'ready' | 'error' = loading
    ? 'loading'
    : error
      ? 'error'
      : !text
        ? 'empty'
        : collapsed
          ? 'collapsed'
          : 'ready';

  const renderKey = `${ui}|${hideMeta ? 1 : 0}|${hasInlineMeta ? 1 : 0}|${mode}|${error}|${text}`;
  const existingCard = cardEl && content.contains(cardEl) ? cardEl : null;
  const prevHeight = existingCard ? existingCard.offsetHeight : 0;

  if (renderKey === lastRenderKey) {
    return false;
  }
  lastRenderKey = renderKey;

  if (meta) {
    renderMetaTrigger(meta, mode, copy);
  } else {
    removeMetaTrigger(content);
  }

  // Empty state with visible `.yy-meta`: trigger lives inline in `.yy-meta`, keeping the flow
  // below the chapter divider completely pure.
  if (mode === 'empty' && meta) {
    const removed = removeCardOnly(content);
    return removed || prevHeight > 0;
  }

  // Empty state without `.yy-meta` (or when `hideMeta` is on): calm paper-and-ink fallback pill.
  if (mode === 'empty') {
    const el = ensureCardMounted(content);
    el.setAttribute('aria-label', copy.title);
    el.className = 'yy-ch-summary yy-ch-summary-pill-row';
    el.setAttribute('data-yy-sum-state', 'empty');
    el.textContent = '';

    const pill = document.createElement('button');
    pill.type = 'button';
    pill.className = 'yy-ch-sum-pill';
    pill.setAttribute('data-yy-summary-action', 'generate');
    pill.appendChild(makeSummaryIcon(false));

    const lbl = document.createElement('span');
    lbl.className = 'yy-ch-sum-pill-lbl';
    lbl.textContent = copy.generate;
    pill.appendChild(lbl);

    el.appendChild(pill);
    el.appendChild(makeActionButton(copy.hideAll, 'hideAll', 'yy-ch-sum-pill-hide'));
    return Math.abs(el.offsetHeight - prevHeight) > 1 || prevHeight === 0;
  }

  // Collapsed state: calm single-line paper strip showing serif "摘要" + first-line preview + "展开".
  if (mode === 'collapsed') {
    const parsed = parseSummary(text, copy);
    const el = ensureCardMounted(content);
    el.setAttribute('aria-label', copy.title);
    el.className = 'yy-ch-summary yy-ch-summary-collapsed';
    el.setAttribute('data-yy-sum-state', 'collapsed');
    el.textContent = '';

    const row = document.createElement('button');
    row.type = 'button';
    row.className = 'yy-ch-sum-collapse-row';
    row.setAttribute('data-yy-summary-action', 'expand');

    const left = document.createElement('span');
    left.className = 'yy-ch-sum-collapse-main';

    const title = document.createElement('span');
    title.className = 'yy-ch-sum-title';
    title.textContent = copy.title;
    left.appendChild(title);

    const preview = document.createElement('span');
    preview.className = 'yy-ch-sum-preview';
    preview.textContent = parsed.preview;
    left.appendChild(preview);

    row.appendChild(left);

    const right = document.createElement('span');
    right.className = 'yy-ch-sum-collapse-cta';
    right.appendChild(document.createTextNode(copy.expand));
    right.appendChild(makeChevron(false));
    row.appendChild(right);

    el.appendChild(row);
    return Math.abs(el.offsetHeight - prevHeight) > 1 || prevHeight === 0;
  }

  // Expanded card (loading / error / ready): pure paper-and-ink typography, no icon or subtitle.
  const el = ensureCardMounted(content);
  const wasExpanded = el.classList.contains('yy-ch-summary-card');
  el.setAttribute('aria-label', copy.title);
  el.className = wasExpanded ? 'yy-ch-summary yy-ch-summary-card' : 'yy-ch-summary yy-ch-summary-card yy-ch-summary-enter';
  el.setAttribute('data-yy-sum-state', loading ? (text ? 'streaming' : 'skeleton') : error ? 'error' : 'ready');
  el.textContent = '';

  const head = document.createElement('div');
  head.className = 'yy-ch-sum-head';

  const brand = document.createElement('div');
  brand.className = 'yy-ch-sum-brand';

  if (loading) {
    const dot = document.createElement('span');
    dot.className = 'yy-ch-sum-dot';
    dot.setAttribute('aria-hidden', 'true');
    brand.appendChild(dot);
  }

  const title = document.createElement('span');
  title.className = 'yy-ch-sum-title';
  title.textContent = copy.title;
  brand.appendChild(title);

  if (loading) {
    const sub = document.createElement('span');
    sub.className = 'yy-ch-sum-sub';
    sub.textContent = copy.loadingSub;
    brand.appendChild(sub);
  }
  head.appendChild(brand);

  const actions = document.createElement('div');
  actions.className = loading || error ? 'yy-ch-sum-actions yy-ch-sum-actions-always' : 'yy-ch-sum-actions';
  if (loading) {
    actions.appendChild(makeActionButton(copy.stop, 'cancel'));
  } else if (error) {
    actions.appendChild(makeActionButton(copy.retry, 'generate'));
    actions.appendChild(makeActionButton(copy.collapse, 'collapse'));
  } else {
    actions.appendChild(makeCopyButton(copy.copy));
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
    sk.innerHTML = '<span style="width:94%"></span><span style="width:78%"></span><span style="width:52%"></span>';
    el.appendChild(sk);
  } else if (error) {
    const err = document.createElement('p');
    err.className = 'yy-ch-sum-error';
    err.textContent = error;
    el.appendChild(err);
  } else {
    const parsed = parseSummary(text, copy);
    renderStructuredBody(el, parsed, copy, loading);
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

/** Detects taps inside the chapter summary card or inline `.yy-meta` trigger so taps.ts forwards
 *  actions without turning pages or raising selection chrome. Local `copy` is executed inline. */
export function summaryHit(el: Element | null): { inside: boolean; action: ChapterSummaryAction | null } {
  if (!el || !el.closest) return { inside: false, action: null };
  const box = el.closest('.yy-ch-summary, [data-yy-summary-meta="1"]');
  if (!box) return { inside: false, action: null };
  const copyBtn = el.closest('[data-yy-summary-copy="1"]');
  if (copyBtn) {
    copyCurrentSummary(copyBtn);
    return { inside: true, action: null };
  }
  const btn = el.closest('[data-yy-summary-action]');
  const raw = btn ? btn.getAttribute('data-yy-summary-action') : null;
  const action = raw && VALID_ACTIONS.has(raw) ? (raw as ChapterSummaryAction) : null;
  return { inside: true, action };
}
