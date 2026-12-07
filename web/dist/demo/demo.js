(() => {
  'use strict';

  const PRESETS = {
    auto: null,
    iphone: { w: 393, h: 852, cols: 1, radius: 48, bezel: 10 },
    ipad: { w: 1024, h: 768, cols: 2, radius: 22, bezel: 11 },
    mac: { fluid: true, maxW: 1080, maxH: 740, cols: 2, radius: 14, bezel: 0, bar: 38 },
  };

  const PAPER_THEME = {
    plain: { bg: '#FFFFFF', ink: '#2A2B2E', muted: '#777571', line: '#E7E5E1' },
    kami: { bg: '#F5F4ED', ink: '#26251F', muted: '#716E62', line: '#E2DFD3' },
    sage: { bg: '#E6E7DC', ink: '#2A2C24', muted: '#63665A', line: '#D3D5C6' },
    eink: { bg: '#E9E8E3', ink: '#141414', muted: '#555555', line: '#C9C8C2' },
    kaminight: { bg: '#1B1A17', ink: '#E3DED0', muted: '#8C8779', line: '#2E2C27' },
    dark: { bg: '#121314', ink: '#D6D6D8', muted: '#7E7E83', line: '#26272A' },
  };

  const BOOKS = {
    beiying: {
      url: '/reader/books/beiying.html',
      lang: 'zh',
      foreign: false,
      bubbles: false,
      label: { zh: '背影 · 朱自清', 'zh-Hant': '背影 · 簡體版', en: 'Back View · Simplified' },
      windowTitle: { zh: '背影 · 朱自清', 'zh-Hant': '背影 · 朱自清', en: 'Back View · Zhu Ziqing' },
    },
    'beiying-hant': {
      url: '/reader/books/beiying-hant.html',
      lang: 'zh-Hant',
      foreign: false,
      bubbles: false,
      label: { zh: '背影 · 繁体版', 'zh-Hant': '背影 · 朱自清', en: 'Back View · Traditional' },
      windowTitle: { zh: '背影 · 朱自清', 'zh-Hant': '背影 · 朱自清', en: 'Back View · Zhu Ziqing' },
    },
    hlm: {
      url: '/reader/books/hlm.html',
      lang: 'zh',
      foreign: false,
      bubbles: 'zh',
      label: { zh: '红楼梦 · 气泡对话', 'zh-Hant': '紅樓夢 · 簡體氣泡', en: 'Red Chamber · Bubbles' },
      windowTitle: { zh: '红楼梦 · 第一回', 'zh-Hant': '紅樓夢 · 第一回', en: 'Dream of the Red Chamber · Ch. I' },
    },
    'hlm-hant': {
      url: '/reader/books/hlm-hant.html',
      lang: 'zh-Hant',
      foreign: false,
      bubbles: 'zh-Hant',
      label: { zh: '红楼梦 · 繁体气泡', 'zh-Hant': '紅樓夢 · 氣泡對話', en: 'Red Chamber · Trad.' },
      windowTitle: { zh: '紅樓夢 · 第一回', 'zh-Hant': '紅樓夢 · 第一回', en: 'Dream of the Red Chamber · Ch. I' },
    },
    walden: {
      url: '/reader/books/walden.html',
      lang: 'en',
      foreign: true,
      bubbles: false,
      label: { zh: 'Walden · 瓦尔登湖', 'zh-Hant': 'Walden · 瓦爾登湖', en: 'Walden · Chapter II' },
      windowTitle: { zh: 'Walden · Where I Lived', 'zh-Hant': 'Walden · Where I Lived', en: 'Walden · Where I Lived' },
    },
    gatsby: {
      url: '/reader/books/gatsby.html',
      lang: 'en',
      foreign: true,
      bubbles: false,
      label: { zh: 'The Great Gatsby', 'zh-Hant': 'The Great Gatsby', en: 'The Great Gatsby · Ch. I' },
      windowTitle: { zh: 'The Great Gatsby · Chapter I', 'zh-Hant': 'The Great Gatsby · Chapter I', en: 'The Great Gatsby · Chapter I' },
    },
  };

  const SPEEDS = [1, 1.25, 1.5, 2];
  const BUBBLE_PALETTE = ['#3E6FA8', '#B5523E', '#A87A1F', '#3E8F62', '#7A5AA6', '#A4506F', '#5E7F86'];

  const $ = (id) => document.getElementById(id);
  const frame = $('demo-frame');
  const device = $('demo-device');
  const macTitle = $('demo-mac-title');
  const fit = $('demo-fit');
  const stage = $('demo-stage');
  const shell = $('demo-shell');
  const scrim = $('demo-scrim');
  const panelToggle = $('demo-panel-toggle');
  const panelTabs = Array.from(document.querySelectorAll('[data-panel-tab]'));
  const panelPanes = Array.from(document.querySelectorAll('[data-panel-pane]'));
  const notesBadge = $('demo-notes-badge');
  const bookSel = $('demo-book');
  const fsInput = $('demo-fs');
  const fsOut = $('demo-fs-out');
  const lhInput = $('demo-lh');
  const lhOut = $('demo-lh-out');
  const compressInput = $('demo-compress');
  const bubblesBtn = $('demo-bubbles-btn');
  const glossBtn = $('demo-gloss-btn');
  const transBtn = $('demo-trans-btn');
  const searchInput = $('demo-search');
  const hitCount = $('demo-hit-count');
  const fileInput = $('demo-file-input');
  const pasteBtn = $('demo-paste-btn');
  const pasteModal = $('demo-paste-modal');
  const customTitle = $('demo-custom-title');
  const customBody = $('demo-custom-body');
  const pasteCancel = $('demo-paste-cancel');
  const pasteOk = $('demo-paste-ok');
  const dropOverlay = $('demo-drop-overlay');
  const prevBtn = $('demo-prev');
  const nextBtn = $('demo-next');
  const edgePrev = $('demo-edge-prev');
  const edgeNext = $('demo-edge-next');
  const playBtn = $('demo-play');
  const playLabel = $('demo-play-label');
  const speedBtn = $('demo-speed');
  const voiceBtn = $('demo-voice');
  const pageInfo = $('demo-pageinfo');
  const marksListEl = $('demo-marks-list');
  const vocabListEl = $('demo-vocab-list');

  const selBar = $('demo-sel-bar');
  const selDots = Array.from(selBar.querySelectorAll('[data-hl]'));
  const addNoteBtn = selBar.querySelector('[data-add-note]');
  const delMarkBtn = selBar.querySelector('[data-del-mark]');
  const notePop = $('demo-note-popover');
  const noteQuote = $('demo-note-quote');
  const noteInput = $('demo-note-input');
  const noteCancel = $('demo-note-cancel');
  const dictPop = $('demo-dict-popover');
  const dictWord = dictPop.querySelector('[data-dict-word]');
  const dictIpa = dictPop.querySelector('[data-dict-ipa]');
  const dictDef = dictPop.querySelector('[data-dict-def]');
  const dictSaveBtn = dictPop.querySelector('[data-dict-save]');
  const dictCloseBtn = dictPop.querySelector('[data-dict-close]');

  const getSiteLang = () => {
    const v = document.documentElement.dataset.lang;
    return v === 'en' ? 'en' : (v === 'zh-Hant' ? 'zh-Hant' : 'zh');
  };
  const pick = (m) => {
    const l = getSiteLang();
    return m[l] != null ? m[l] : (l === 'zh-Hant' && m.zh != null ? m.zh : (m.en || m.zh || ''));
  };
  const isDark = () => {
    const t = document.documentElement.dataset.theme;
    if (t === 'dark') return true;
    if (t === 'light') return false;
    return window.matchMedia('(prefers-color-scheme: dark)').matches;
  };
  const reducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  const q = new URLSearchParams(location.search);
  const defaultBook = () => {
    const l = getSiteLang();
    if (l === 'en') return 'walden';
    if (l === 'zh-Hant') return 'beiying-hant';
    return 'beiying';
  };

  const initialBook = BOOKS[q.get('book')] ? q.get('book') : defaultBook();
  const state = {
    book: initialBook,
    preset: q.get('preset') in PRESETS ? q.get('preset') : 'auto',
    paper: q.get('paper') || (isDark() ? 'kaminight' : 'plain'),
    font: q.has('font') ? q.get('font') : 'serif',
    fontSize: Math.max(14, Math.min(28, parseInt(q.get('fs') || '18', 10) || 18)),
    lineHeight: parseFloat(q.get('lh') || '1.85') || 1.85,
    mode: q.get('mode') === 'scrolled' ? 'scrolled' : 'paginated',
    cols: q.get('cols') === '2' ? 2 : 1,
    compress: q.get('compress') !== '0',
    inkStyle: q.get('ink') || 'line',
    bubbles: q.has('bubbles') ? q.get('bubbles') === '1' : Boolean(BOOKS[initialBook] && BOOKS[initialBook].bubbles),
    glosses: true,
    translations: false,
    speed: parseFloat(q.get('speed') || '1') || 1,
    voice: false,
    playing: false,
    activeSentence: null,
    scrollProgress: 0,
    customTitle: '',
  };

  let scale = 1;
  let geom = null;
  let catalog = null;
  const hlmBubbleCache = {};
  let playTimer = null;
  let pendingSelection = null;
  let pendingNoteSelection = null;
  let editingMarkId = null;
  let selectedDictKey = null;
  let selectedDictSpan = null;
  let dictReqSeq = 0;
  let markSeq = 1;
  const savedWords = new Set();
  const marksByBook = {};

  const yy = () => (frame.contentWindow && frame.contentWindow.yy) || null;
  const hasSpeech = typeof window.speechSynthesis !== 'undefined';
  if (!hasSpeech && voiceBtn) voiceBtn.hidden = true;

  /* Panel tabs & mobile slide-over */
  function selectPanelTab(name) {
    panelTabs.forEach((t) => t.setAttribute('aria-selected', String(t.dataset.panelTab === name)));
    panelPanes.forEach((p) => { p.hidden = p.dataset.panelPane !== name; });
  }
  panelTabs.forEach((t) => t.addEventListener('click', () => selectPanelTab(t.dataset.panelTab)));

  function setPanelOpen(open) {
    shell.classList.toggle('panel-collapsed', !open);
    panelToggle.setAttribute('aria-expanded', String(open));
    requestAnimationFrame(layoutDevice);
  }
  if (window.innerWidth <= 860) setPanelOpen(false);
  panelToggle.addEventListener('click', () => setPanelOpen(shell.classList.contains('panel-collapsed')));
  if (scrim) scrim.addEventListener('click', () => setPanelOpen(false));

  async function loadCatalog() {
    if (catalog) return catalog;
    try {
      const r = await fetch('/reader/books/catalog.json');
      if (r.ok) catalog = await r.json();
    } catch (_) {}
    return catalog;
  }

  async function loadHlmBubbles(variant) {
    const key = variant === 'zh-Hant' ? 'zh-Hant' : 'zh';
    if (hlmBubbleCache[key]) return hlmBubbleCache[key];
    const url = key === 'zh-Hant' ? '/reader/books/hlm-bubbles-hant.json' : '/reader/books/hlm-bubbles.json';
    try {
      const r = await fetch(url);
      if (r.ok) {
        const raw = await r.json();
        hlmBubbleCache[key] = raw.map((l) => {
          const who = l.who;
          const k = who ? Array.from(who).reduce((a, c) => a + c.codePointAt(0), 0) % BUBBLE_PALETTE.length : 0;
          return {
            ...l,
            avatar: who ? Array.from(who).slice(-1)[0] : '?',
            color: BUBBLE_PALETTE[k],
            right: who === '士隐' || who === '士隱' || who === '僧人',
          };
        });
      }
    } catch (_) {}
    return hlmBubbleCache[key] || null;
  }

  function syncRangeFill(el) {
    if (!el) return;
    const min = parseFloat(el.min || '0');
    const max = parseFloat(el.max || '100');
    const val = parseFloat(el.value || '0');
    const pct = max > min ? ((val - min) / (max - min)) * 100 : 0;
    el.style.setProperty('--pct', `${Math.max(0, Math.min(100, pct)).toFixed(2)}%`);
  }

  function layoutDevice() {
    const cs = getComputedStyle(stage);
    const arrowW = window.innerWidth > 860 && state.mode === 'paginated' ? 104 : 0;
    const aw = Math.max(240, stage.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) - arrowW);
    const ah = Math.max(280, stage.clientHeight - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom));
    const p = PRESETS[state.preset];
    device.setAttribute('data-preset', state.preset);
    if (!p) {
      scale = 1;
      const w = Math.min(880, aw);
      const h = ah;
      device.style.padding = '0';
      device.style.borderRadius = '16px';
      device.style.width = `${w}px`;
      device.style.height = `${h}px`;
      device.style.transform = 'none';
      frame.style.width = `${w}px`;
      frame.style.height = `${h}px`;
      frame.style.borderRadius = '16px';
      fit.style.width = `${w}px`;
      fit.style.height = `${h}px`;
      return;
    }
    if (p.fluid) {
      scale = 1;
      const bar = p.bar || 0;
      const w = Math.min(p.maxW, aw);
      const totalH = Math.min(p.maxH + bar, ah);
      const fh = Math.max(240, totalH - bar);
      device.style.padding = '0';
      device.style.borderRadius = `${p.radius}px`;
      device.style.width = `${w}px`;
      device.style.height = `${fh + bar}px`;
      device.style.transform = 'none';
      frame.style.width = `${w}px`;
      frame.style.height = `${fh}px`;
      frame.style.borderRadius = `0 0 ${p.radius}px ${p.radius}px`;
      fit.style.width = `${w}px`;
      fit.style.height = `${fh + bar}px`;
      return;
    }
    const bar = p.bar || 0;
    frame.style.width = `${p.w}px`;
    frame.style.height = `${p.h}px`;
    frame.style.borderRadius = p.bezel ? `${p.radius - p.bezel}px` : `0 0 ${p.radius}px ${p.radius}px`;
    device.style.padding = `${p.bezel}px`;
    device.style.borderRadius = `${p.radius}px`;
    const W = p.w + 2 * p.bezel;
    const H = p.h + 2 * p.bezel + bar;
    scale = Math.min(1, aw / W, ah / H);
    device.style.width = `${W}px`;
    device.style.height = `${H}px`;
    device.style.transform = `scale(${scale})`;
    fit.style.width = `${W * scale}px`;
    fit.style.height = `${H * scale}px`;
  }

  function frameOffset() {
    const p = PRESETS[state.preset];
    if (!p) return { ox: 0, oy: 0 };
    const bar = p.bar || 0;
    return { ox: (p.bezel || 0) * scale, oy: ((p.bezel || 0) + bar) * scale };
  }

  function syncBookLabels() {
    Array.from(bookSel.options).forEach((opt) => {
      const meta = BOOKS[opt.value];
      if (meta) opt.textContent = pick(meta.label);
    });
    if (macTitle) {
      const cur = BOOKS[state.book];
      macTitle.textContent = cur ? pick(cur.windowTitle || cur.label) : (state.customTitle || 'Yuyue');
    }
  }

  function syncControls() {
    syncBookLabels();
    document.querySelectorAll('[data-demo-key]').forEach((g) => {
      const k = g.getAttribute('data-demo-key');
      const v = String(state[k]);
      g.querySelectorAll('button').forEach((b) => b.setAttribute('aria-pressed', String(b.getAttribute('data-v') === v)));
    });
    if (BOOKS[state.book]) bookSel.value = state.book;
    fsInput.value = String(state.fontSize);
    fsOut.textContent = `${state.fontSize}px`;
    syncRangeFill(fsInput);
    lhInput.value = String(state.lineHeight);
    lhOut.textContent = state.lineHeight.toFixed(2);
    syncRangeFill(lhInput);
    compressInput.checked = state.compress;
    speedBtn.textContent = `${state.speed}×`;
    voiceBtn.setAttribute('aria-pressed', String(state.voice));

    const pt = PAPER_THEME[state.paper] || PAPER_THEME.plain;
    frame.style.backgroundColor = pt.bg;
    device.style.setProperty('--demo-paper-bg', pt.bg);
    device.style.setProperty('--demo-paper-ink', pt.ink);
    device.style.setProperty('--demo-paper-muted', pt.muted);
    device.style.setProperty('--demo-paper-line', pt.line);
    if (state.preset === 'auto' || state.preset === 'mac') device.style.backgroundColor = pt.bg;
    else device.style.backgroundColor = '';

    const meta = BOOKS[state.book] || { foreign: false, bubbles: false };
    bubblesBtn.hidden = !meta.bubbles;
    bubblesBtn.setAttribute('aria-pressed', String(state.bubbles));
    glossBtn.hidden = !meta.foreign;
    glossBtn.setAttribute('aria-pressed', String(state.glosses));
    transBtn.hidden = !meta.foreign;
    transBtn.setAttribute('aria-pressed', String(state.translations));

    searchInput.placeholder = pick({ zh: '搜索本章正文…', 'zh-Hant': '搜尋本章正文…', en: 'Search chapter…' });
    customTitle.placeholder = pick({ zh: '标题（可选）', 'zh-Hant': '標題（可選）', en: 'Title (optional)' });
    customBody.placeholder = pick({ zh: '粘贴一段中文或英文正文…', 'zh-Hant': '貼上一段中文或英文正文…', en: 'Paste Chinese or English prose…' });
    noteInput.placeholder = pick({ zh: '写下此刻的想法…', 'zh-Hant': '寫下此刻的想法…', en: 'Write a thought about this passage…' });
  }

  function applySettings() {
    const r = yy();
    if (!r) return;
    const isAuto = state.preset === 'auto';
    const isPhone = state.preset === 'iphone';
    const effectiveCols = (state.cols === 2 && frame.clientWidth > 0 && frame.clientWidth < 660) ? 1 : state.cols;
    r.applySettings({
      paper: state.paper,
      font: state.font || null,
      fontSize: state.fontSize,
      lineHeight: state.lineHeight,
      mode: state.mode,
      paging: 'snap',
      cols: effectiveCols,
      compress: state.compress,
      inkStyle: state.inkStyle,
      top: isPhone ? 56 : 44,
      bottom: isPhone ? 46 : 36,
      margin: isAuto ? (window.innerWidth <= 640 ? 22 : 40) : (state.preset === 'mac' ? 36 : 24),
      motion: reducedMotion() ? 'reduced' : 'full',
    });
    updatePageInfo();
  }

  function updatePageInfo() {
    const r = yy();
    const isPaged = state.mode === 'paginated';
    stage.classList.toggle('is-paginated', isPaged);
    if (!r || !geom) {
      pageInfo.textContent = '–';
      if (edgePrev) edgePrev.disabled = true;
      if (edgeNext) edgeNext.disabled = true;
    } else if (!isPaged) {
      pageInfo.textContent = `${Math.round(state.scrollProgress * 100)}%`;
      if (edgePrev) edgePrev.disabled = true;
      if (edgeNext) edgeNext.disabled = true;
    } else {
      const cur = r.currentPage();
      const total = Math.max(1, geom.pageCount);
      pageInfo.textContent = `${cur + 1} / ${total}`;
      if (edgePrev) edgePrev.disabled = cur <= 0;
      if (edgeNext) edgeNext.disabled = cur >= total - 1;
    }
    playLabel.textContent = state.playing
      ? pick({ zh: '暂停', 'zh-Hant': '暫停', en: 'Pause' })
      : pick({ zh: '朗读', 'zh-Hant': '朗讀', en: 'Listen' });
    playBtn.setAttribute('aria-pressed', String(state.playing));
    const iconPlay = playBtn.querySelector('.icon-play');
    const iconPause = playBtn.querySelector('.icon-pause');
    if (iconPlay) iconPlay.hidden = state.playing;
    if (iconPause) iconPause.hidden = !state.playing;
  }

  function renderMarksAndVocab() {
    vocabListEl.innerHTML = '';
    if (!savedWords.size) {
      vocabListEl.innerHTML =
        `<p class="demo-empty-hint">` +
        `<span class="i18n-zh">在外文书中点击任意单词即可查词并收入生词本。</span>` +
        `<span class="i18n-zh-hant">在外文書中點擊任意單字即可查詞並收入生詞本。</span>` +
        `<span class="i18n-en">Tap any word in English books to look it up and save it here.</span>` +
        `</p>`;
    } else {
      savedWords.forEach((w) => {
        const span = document.createElement('span');
        span.className = 'demo-vocab-pill';
        span.textContent = w;
        vocabListEl.appendChild(span);
      });
    }

    const list = marksByBook[state.book] || [];
    const totalCount = list.length + savedWords.size;
    if (notesBadge) {
      notesBadge.textContent = String(totalCount);
      notesBadge.hidden = totalCount === 0;
    }

    if (!list.length) {
      marksListEl.innerHTML =
        `<p class="demo-empty-hint">` +
        `<span class="i18n-zh">在右侧正文中拖选文字即可划线或记下想法，划线支持拖动起止手柄调整范围。</span>` +
        `<span class="i18n-zh-hant">在右側正文中拖選文字即可劃線或記下想法，劃線支援拖動起止手柄調整範圍。</span>` +
        `<span class="i18n-en">Drag across text on the page to highlight or add a note; drag handles to resize highlights.</span>` +
        `</p>`;
      return;
    }
    marksListEl.innerHTML = '';
    list.forEach((m) => {
      const card = document.createElement('div');
      card.className = 'demo-mark-card';
      card.dataset.style = m.style || 'yellow';
      const body = document.createElement('div');
      const qEl = document.createElement('span');
      qEl.className = 'demo-mark-quote';
      qEl.textContent = `“${(m.text || '').slice(0, 60)}${(m.text || '').length > 60 ? '…' : ''}”`;
      body.appendChild(qEl);
      if (m.noteText) {
        const nEl = document.createElement('span');
        nEl.className = 'demo-mark-note';
        nEl.textContent = m.noteText;
        body.appendChild(nEl);
      }
      const del = document.createElement('button');
      del.type = 'button';
      del.className = 'demo-mark-del';
      del.setAttribute('aria-label', pick({ zh: '删除', 'zh-Hant': '刪除', en: 'Remove' }));
      del.textContent = '×';
      del.addEventListener('click', (ev) => {
        ev.stopPropagation();
        marksByBook[state.book] = (marksByBook[state.book] || []).filter((x) => x.id !== m.id);
        syncMarks();
        renderMarksAndVocab();
      });
      card.addEventListener('click', () => {
        const r = yy();
        if (!r) return;
        r.scrollToSentence(m.start.s, true);
        r.setActiveMark(m.id, true);
        if (window.innerWidth <= 860) setPanelOpen(false);
      });
      card.append(body, del);
      marksListEl.appendChild(card);
    });
  }

  function syncMarks() {
    const r = yy();
    if (!r) return;
    const list = marksByBook[state.book] || [];
    r.setMarks(list.length ? list.map(({ id, start, end, style, note }) => ({ id, start, end, style, note: Boolean(note) })) : null);
  }

  async function applyExtras({ scrollToBubbles = false } = {}) {
    const r = yy();
    if (!r) return;
    const lang = getSiteLang();
    r.setUi(lang);

    const meta = BOOKS[state.book] || { foreign: false, bubbles: false };
    if (meta.foreign) {
      r.setLookup(true, true);
      const cat = await loadCatalog();
      const k = lang === 'zh-Hant' ? 'zh-Hant' : 'zh';
      if (state.glosses && cat && cat.glosses && cat.glosses[state.book]) {
        r.setGlosses(cat.glosses[state.book][k]);
      } else {
        r.setGlosses(null);
      }
      if (state.translations && cat && cat.translations && cat.translations[state.book]) {
        r.setTranslations(cat.translations[state.book][k], false);
      } else {
        r.setTranslations(null, false);
      }
      r.setVocab(savedWords.size ? Array.from(savedWords) : null);
    } else {
      r.setLookup(false, false);
      r.setGlosses(null);
      r.setTranslations(null, false);
    }

    if (meta.bubbles) {
      if (state.bubbles) {
        const lines = await loadHlmBubbles(meta.bubbles);
        if (lines) {
          r.setBubbles(lines);
          if (scrollToBubbles) r.scrollToSentence(4, false);
        }
      } else {
        r.setBubbles(null);
      }
    }

    const qStr = (searchInput.value || '').trim();
    if (qStr) {
      const n = r.setHits(qStr);
      hitCount.textContent = String(n);
      hitCount.hidden = false;
    } else {
      r.setHits(null);
      hitCount.hidden = true;
    }

    syncMarks();
    renderMarksAndVocab();
  }

  function loadBook(key) {
    stopPlayback({ clearInk: true });
    closeDict();
    hideSelBar();
    closeNotePop();
    state.book = key;
    if (BOOKS[key] && BOOKS[key].bubbles) state.bubbles = true;
    state.scrollProgress = 0;
    geom = null;
    syncControls();
    frame.classList.remove('is-ready');
    frame.removeAttribute('srcdoc');
    frame.src = BOOKS[key].url;
    updatePageInfo();
  }

  function escapeHtml(s) {
    return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  function splitIntoSentences(text) {
    const out = [];
    let buf = '';
    for (const ch of text) {
      buf += ch;
      if (/[。！？!?；;\n]/.test(ch) || (ch === '.' && buf.length > 24)) {
        if (buf.trim()) out.push(buf.trim());
        buf = '';
      }
    }
    if (buf.trim()) out.push(buf.trim());
    return out;
  }

  function openCustomText(title, body) {
    stopPlayback({ clearInk: true });
    closeDict();
    hideSelBar();
    closeNotePop();
    const isCjk = /[\u4e00-\u9fff]/.test(body);
    let sid = 0;
    const paras = body.split(/\n{2,}|\r?\n/).map((p) => p.trim()).filter(Boolean);
    const titleText = (title || '').trim() || pick({ zh: '自定义文本', 'zh-Hant': '自訂文本', en: 'Custom Text' });
    let inner = `<h2 class="yy-title"><span class="s" data-s="${sid++}">${escapeHtml(titleText)}</span></h2>`;
    inner += `<div class="yy-meta">${pick({ zh: '本机即时排版 · 未上传', 'zh-Hant': '本機即時排版 · 未上傳', en: 'Rendered locally · Never uploaded' })}</div>`;
    for (const p of paras) {
      const sents = splitIntoSentences(p);
      inner += '<p>' + sents.map((s) => `<span class="s" data-s="${sid++}">${escapeHtml(s)}</span>`).join(' ') + '</p>';
    }
    const html = `<!DOCTYPE html>
<html lang="${isCjk ? (getSiteLang() === 'zh-Hant' ? 'zh-Hant' : 'zh-Hans') : 'en'}" data-yy-paper="${state.paper}" data-yy-mode="${state.mode}" data-yy-paging="snap" data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="${state.compress ? '1' : '0'}" data-yy-motion="full">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<link rel="stylesheet" href="/reader/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">${inner}</main>
<script src="/reader/reader.js"><\/script>
</body>
</html>`;
    state.book = 'custom';
    state.customTitle = titleText;
    marksByBook.custom = [];
    geom = null;
    syncControls();
    frame.classList.remove('is-ready');
    frame.removeAttribute('src');
    frame.srcdoc = html;
  }

  /* Playback */
  function sentenceText(s) {
    const doc = frame.contentDocument;
    if (!doc) return '';
    let out = '';
    doc.querySelectorAll(`.s[data-s="${s}"]`).forEach((el) => {
      const c = el.cloneNode(true);
      c.querySelectorAll('rt, rp, .yy-noteref').forEach((n) => n.remove());
      out += c.textContent || '';
    });
    return out.replace(/\s+/g, ' ').trim();
  }

  function durationOf(s) {
    const text = sentenceText(s);
    const isEn = BOOKS[state.book] && BOOKS[state.book].foreign;
    const base = Math.max(1800, Math.min(9500, text.length * (isEn ? 58 : 130)));
    return base / state.speed;
  }

  function cancelSpeech() {
    if (hasSpeech) { try { window.speechSynthesis.cancel(); } catch (_) {} }
  }

  function speak(s, onEnd) {
    if (!hasSpeech || !state.voice) return false;
    const text = sentenceText(s);
    if (!text) return false;
    cancelSpeech();
    const utt = new SpeechSynthesisUtterance(text);
    const meta = BOOKS[state.book];
    utt.lang = meta && meta.foreign ? 'en-US' : (getSiteLang() === 'zh-Hant' ? 'zh-TW' : 'zh-CN');
    utt.rate = state.speed;
    utt.onend = () => { if (state.playing && onEnd) onEnd(); };
    utt.onerror = () => { if (state.playing && onEnd) onEnd(); };
    try { window.speechSynthesis.speak(utt); return true; } catch (_) { return false; }
  }

  function firstVisibleSentence() {
    const r = yy();
    if (!r || !geom) return 1;
    if (state.mode === 'scrolled') {
      const cur = r.currentSentence();
      return cur != null ? cur : 1;
    }
    for (let p = r.currentPage(); p < geom.pageCount; p++) {
      if (geom.pageFirstSentence[p] >= 0) return geom.pageFirstSentence[p];
    }
    return 1;
  }

  function stopPlayback({ clearInk = false } = {}) {
    state.playing = false;
    if (playTimer) { clearTimeout(playTimer); playTimer = null; }
    cancelSpeech();
    const r = yy();
    if (r) {
      if (clearInk) { r.setActive(null); state.activeSentence = null; }
      else r.setPlaying(false);
    }
    updatePageInfo();
  }

  function playFrom(s) {
    const r = yy();
    if (!r || !geom) return;
    if (playTimer) { clearTimeout(playTimer); playTimer = null; }
    const total = geom.sentencePages.length;
    if (!total) return;
    const target = s >= total ? 0 : s;
    const dur = durationOf(target);
    state.playing = true;
    state.activeSentence = target;
    r.setActive(target, { durationMs: dur, elapsedMs: 0, playing: true });
    updatePageInfo();
    if (state.voice && hasSpeech) {
      if (!speak(target, () => { if (state.playing) playFrom(target + 1); })) {
        playTimer = setTimeout(() => playFrom(target + 1), dur);
      }
    } else {
      playTimer = setTimeout(() => playFrom(target + 1), dur);
    }
  }

  /* Popovers: Selection bar, Note composer, Dictionary */
  function hideSelBar() {
    selBar.classList.remove('is-open');
    selBar.setAttribute('aria-hidden', 'true');
    pendingSelection = null;
    editingMarkId = null;
  }

  function showSelBarAt(rect, { editing = false } = {}) {
    selDots.forEach((d) => { d.hidden = editing; });
    addNoteBtn.hidden = editing;
    delMarkBtn.hidden = !editing;
    const { ox, oy } = frameOffset();
    const fitW = fit.clientWidth;
    let left = ox + (rect.x + rect.width / 2) * scale;
    left = Math.max(94, Math.min(left, fitW - 94));
    let top = oy + rect.y * scale - 44;
    if (top < 8) top = oy + (rect.y + rect.height) * scale + 10;
    selBar.style.left = `${Math.round(left)}px`;
    selBar.style.top = `${Math.round(top)}px`;
    selBar.setAttribute('aria-hidden', 'false');
    selBar.classList.add('is-open');
  }

  function closeNotePop() {
    notePop.classList.remove('is-open');
    notePop.setAttribute('aria-hidden', 'true');
    pendingNoteSelection = null;
  }

  function openNotePop(sel) {
    closeDict();
    hideSelBar();
    pendingNoteSelection = sel;
    const snippet = (sel.text || '').trim().slice(0, 64);
    noteQuote.textContent = `“${snippet}${snippet.length >= 64 ? '…' : ''}”`;
    noteInput.value = '';

    const { ox, oy } = frameOffset();
    const fitW = fit.clientWidth;
    const fitH = fit.clientHeight;
    const popW = Math.min(320, fitW - 24);
    let left = ox + (sel.rect.x + sel.rect.width / 2) * scale - popW / 2;
    left = Math.max(12, Math.min(left, fitW - popW - 12));
    notePop.style.left = `${Math.round(left)}px`;
    notePop.style.top = '0px';
    const popH = notePop.offsetHeight || 170;
    const belowTop = oy + (sel.rect.y + sel.rect.height) * scale + 10;
    const top = (belowTop + popH <= fitH - 8)
      ? belowTop
      : Math.max(10, oy + sel.rect.y * scale - popH - 10);
    notePop.style.top = `${Math.round(top)}px`;
    notePop.setAttribute('aria-hidden', 'false');
    notePop.classList.add('is-open');
    requestAnimationFrame(() => noteInput.focus());
  }

  function isSameDictSpan(hit) {
    return !!(
      selectedDictSpan &&
      hit &&
      hit.start &&
      hit.end &&
      selectedDictSpan.start.s === hit.start.s &&
      selectedDictSpan.start.o === hit.start.o &&
      selectedDictSpan.end.s === hit.end.s &&
      selectedDictSpan.end.o === hit.end.o
    );
  }

  function closeDict() {
    dictReqSeq += 1;
    dictPop.classList.remove('is-open', 'is-above');
    dictPop.setAttribute('aria-hidden', 'true');
    selectedDictKey = null;
    selectedDictSpan = null;
    const r = yy();
    if (r) r.setLooking(null, null);
  }

  function updateDictSaveBtn() {
    if (!selectedDictKey) return;
    const saved = savedWords.has(selectedDictKey);
    dictSaveBtn.classList.toggle('is-saved', saved);
    dictSaveBtn.textContent = saved
      ? pick({ zh: '✓ 已记入生词本', 'zh-Hant': '✓ 已記入生詞本', en: '✓ Saved' })
      : pick({ zh: '+ 加入生词本', 'zh-Hant': '+ 加入生詞本', en: '+ Save word' });
  }

  async function openDict(hit) {
    if (dictPop.classList.contains('is-open') && isSameDictSpan(hit)) {
      closeDict();
      return;
    }
    const seq = ++dictReqSeq;
    hideSelBar();
    closeNotePop();
    const cat = await loadCatalog();
    if (seq !== dictReqSeq) return;
    const raw = hit.text.trim();
    const key = raw.toLowerCase();
    const entry = (cat && cat.dict && cat.dict[key]) || null;
    selectedDictKey = entry ? entry.word.toLowerCase() : key;
    selectedDictSpan = hit.start && hit.end ? { start: hit.start, end: hit.end } : null;
    const r = yy();
    if (r) r.setLooking(hit.start, hit.end);

    dictWord.textContent = entry ? entry.word : raw;
    dictIpa.textContent = entry ? entry.ipa : '';
    dictDef.textContent = entry
      ? pick(entry)
      : pick({
        zh: '在线演示词表仅含精选词；在语阅 App 中可导入完整 ECDICT 或 .mdx 离线词典。',
        'zh-Hant': '線上示範詞表僅含精選詞；在語閱 App 中可匯入完整 ECDICT 或 .mdx 離線詞典。',
        en: 'Sample glossary covers key words; the Yuyue app supports full offline .mdx & ECDICT dictionaries.',
      });
    updateDictSaveBtn();

    const { ox, oy } = frameOffset();
    const fitW = fit.clientWidth;
    const fitH = fit.clientHeight;
    const popW = Math.min(296, fitW - 24);
    let left = ox + (hit.rect.x + hit.rect.width / 2) * scale - popW / 2;
    left = Math.max(12, Math.min(left, fitW - popW - 12));
    dictPop.style.left = `${Math.round(left)}px`;
    dictPop.style.top = '0px';
    const popH = dictPop.offsetHeight || 138;
    const belowTop = oy + (hit.rect.y + hit.rect.height) * scale + 10;
    const aboveTop = oy + hit.rect.y * scale - popH - 10;
    const placeAbove = belowTop + popH > fitH - 8 && aboveTop >= 8;
    const top = placeAbove ? aboveTop : Math.min(belowTop, Math.max(8, fitH - popH - 8));

    dictPop.classList.toggle('is-above', placeAbove);
    dictPop.style.top = `${Math.round(top)}px`;
    dictPop.setAttribute('aria-hidden', 'false');
    dictPop.classList.add('is-open');
  }

  /* Messages from real reader.js */
  window.addEventListener('message', (e) => {
    if (e.source !== frame.contentWindow || !e.data || !e.data.yy) return;
    const m = e.data.yy;
    const r = yy();
    if (!r) return;

    switch (m.type) {
      case 'ready':
        geom = m;
        applySettings();
        applyExtras({ scrollToBubbles: false }).then(() => {
          const initS = (BOOKS[state.book] && BOOKS[state.book].bubbles && state.bubbles) ? 4 : 1;
          if (geom && geom.sentencePages && initS < geom.sentencePages.length) {
            state.activeSentence = initS;
            r.setActive(initS, { durationMs: 2400, elapsedMs: 2400, playing: false });
          }
          frame.classList.add('is-ready');
          updatePageInfo();
        });
        break;
      case 'layout':
        geom = m;
        updatePageInfo();
        break;
      case 'page':
        closeDict();
        hideSelBar();
        closeNotePop();
        updatePageInfo();
        break;
      case 'scroll':
        state.scrollProgress = m.progress || 0;
        updatePageInfo();
        break;
      case 'activePage':
        if (state.playing) {
          if (state.mode === 'paginated' && m.page !== r.currentPage()) r.scrollToPage(m.page, true);
          else if (state.mode === 'scrolled') r.scrollToSentence(m.sentence, true);
        }
        break;
      case 'selection':
        closeDict();
        closeNotePop();
        if (m.text && m.start && m.end && m.rect) {
          pendingSelection = m;
          editingMarkId = null;
          showSelBarAt(m.rect, { editing: false });
        } else if (!editingMarkId) {
          hideSelBar();
        }
        break;
      case 'markDrag':
        if (m.dragging) hideSelBar();
        break;
      case 'markRange': {
        const list = marksByBook[state.book] || [];
        const found = list.find((x) => x.id === m.id);
        if (found) {
          found.start = m.start;
          found.end = m.end;
          found.text = m.text || found.text;
          syncMarks();
          renderMarksAndVocab();
        }
        break;
      }
      case 'doubleTap':
        if (BOOKS[state.book] && BOOKS[state.book].foreign) {
          state.translations = !state.translations;
          syncControls();
          applyExtras();
        }
        break;
      case 'tap':
        if (m.word && !m.mark && BOOKS[state.book] && BOOKS[state.book].foreign) {
          openDict(m.word);
          return;
        }
        if (dictPop.classList.contains('is-open')) {
          closeDict();
          closeNotePop();
          if (!m.mark) return;
        } else {
          closeDict();
          closeNotePop();
        }
        if (m.mark) {
          editingMarkId = m.mark;
          pendingSelection = null;
          const rect = r.markRect(m.mark);
          if (rect) showSelBarAt(rect, { editing: true });
          return;
        }
        hideSelBar();
        if (state.mode === 'paginated') {
          if (m.x < m.width * 0.24) { r.prevPage(true); updatePageInfo(); return; }
          if (m.x > m.width * 0.76) { r.nextPage(true); updatePageInfo(); return; }
        }
        if (m.sentence != null) {
          if (state.playing || state.voice) playFrom(m.sentence);
          else {
            state.activeSentence = m.sentence;
            r.setActive(m.sentence, { durationMs: 2400, elapsedMs: 2400, playing: false });
          }
        }
        break;
    }
  });

  /* UI Event Bindings */
  selBar.addEventListener('mousedown', (e) => e.preventDefault());
  selBar.addEventListener('click', (e) => {
    const r = yy();
    if (e.target.closest('[data-del-mark]') && editingMarkId) {
      marksByBook[state.book] = (marksByBook[state.book] || []).filter((x) => x.id !== editingMarkId);
      syncMarks();
      renderMarksAndVocab();
      hideSelBar();
      return;
    }
    if (!pendingSelection) return;
    const dot = e.target.closest('[data-hl]');
    const noteBtn = e.target.closest('[data-add-note]');
    if (dot) {
      const mark = { id: `dm${markSeq++}`, start: pendingSelection.start, end: pendingSelection.end, style: dot.dataset.hl, text: pendingSelection.text, note: false };
      (marksByBook[state.book] || (marksByBook[state.book] = [])).push(mark);
      if (r) r.clearSelection();
      syncMarks();
      renderMarksAndVocab();
      hideSelBar();
    } else if (noteBtn) {
      openNotePop(pendingSelection);
    }
  });

  noteCancel.addEventListener('click', () => {
    const r = yy();
    if (r) r.clearSelection();
    closeNotePop();
  });
  notePop.addEventListener('submit', (ev) => {
    ev.preventDefault();
    if (!pendingNoteSelection) return;
    const r = yy();
    const noteText = noteInput.value.trim() || pick({ zh: '读到这里很有感触。', 'zh-Hant': '讀到這裡很有感觸。', en: 'Worth revisiting later.' });
    const mark = {
      id: `dm${markSeq++}`,
      start: pendingNoteSelection.start,
      end: pendingNoteSelection.end,
      style: 'yellow',
      text: pendingNoteSelection.text,
      note: true,
      noteText,
    };
    (marksByBook[state.book] || (marksByBook[state.book] = [])).push(mark);
    if (r) r.clearSelection();
    syncMarks();
    renderMarksAndVocab();
    closeNotePop();
    selectPanelTab('tools');
  });
  noteInput.addEventListener('keydown', (e) => {
    if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
      e.preventDefault();
      notePop.requestSubmit();
    }
  });

  dictSaveBtn.addEventListener('click', () => {
    if (!selectedDictKey) return;
    if (savedWords.has(selectedDictKey)) savedWords.delete(selectedDictKey);
    else savedWords.add(selectedDictKey);
    updateDictSaveBtn();
    const r = yy();
    if (r && BOOKS[state.book] && BOOKS[state.book].foreign) {
      r.setVocab(savedWords.size ? Array.from(savedWords) : null);
    }
    renderMarksAndVocab();
  });
  dictCloseBtn.addEventListener('click', closeDict);

  document.querySelectorAll('[data-demo-key]').forEach((g) => {
    const key = g.getAttribute('data-demo-key');
    g.addEventListener('click', (e) => {
      const b = e.target.closest('button');
      if (!b) return;
      const v = b.getAttribute('data-v');
      if (key === 'preset') {
        state.preset = v;
        if (PRESETS[v]) state.cols = PRESETS[v].cols;
        syncControls();
        layoutDevice();
        requestAnimationFrame(applySettings);
        return;
      }
      state[key] = key === 'cols' ? parseInt(v, 10) : v;
      syncControls();
      if (key === 'mode') layoutDevice();
      applySettings();
    });
  });

  bookSel.addEventListener('change', () => loadBook(bookSel.value));
  fsInput.addEventListener('input', () => {
    state.fontSize = parseInt(fsInput.value, 10) || 18;
    fsOut.textContent = `${state.fontSize}px`;
    syncRangeFill(fsInput);
    applySettings();
  });
  lhInput.addEventListener('input', () => {
    state.lineHeight = parseFloat(lhInput.value) || 1.85;
    lhOut.textContent = state.lineHeight.toFixed(2);
    syncRangeFill(lhInput);
    applySettings();
  });
  document.querySelectorAll('[data-step-target]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const target = $(btn.dataset.stepTarget);
      if (!target) return;
      const delta = parseFloat(btn.dataset.stepDelta || '0');
      const min = parseFloat(target.min || '0');
      const max = parseFloat(target.max || '100');
      const cur = parseFloat(target.value || '0');
      const next = Math.max(min, Math.min(max, Math.round((cur + delta) * 100) / 100));
      target.value = String(next);
      target.dispatchEvent(new Event('input', { bubbles: true }));
    });
  });
  compressInput.addEventListener('change', () => {
    state.compress = compressInput.checked;
    applySettings();
  });

  bubblesBtn.addEventListener('click', () => {
    state.bubbles = !state.bubbles;
    syncControls();
    applyExtras({ scrollToBubbles: state.bubbles });
  });
  glossBtn.addEventListener('click', () => {
    state.glosses = !state.glosses;
    syncControls();
    applyExtras();
  });
  transBtn.addEventListener('click', () => {
    state.translations = !state.translations;
    syncControls();
    applyExtras();
  });

  searchInput.addEventListener('input', () => {
    const r = yy();
    if (!r) return;
    const val = searchInput.value.trim();
    if (!val) {
      r.setHits(null);
      hitCount.hidden = true;
    } else {
      const n = r.setHits(val);
      hitCount.textContent = String(n);
      hitCount.hidden = false;
    }
  });

  function readLocalFile(file) {
    if (!file) return;
    const reader = new FileReader();
    reader.onload = () => {
      openCustomText(file.name.replace(/\.[^.]+$/, ''), String(reader.result || ''));
    };
    reader.readAsText(file, 'utf-8');
  }

  fileInput.addEventListener('change', () => {
    readLocalFile(fileInput.files && fileInput.files[0]);
    fileInput.value = '';
  });

  /* Real Drag & Drop .txt anywhere on the window */
  let dragDepth = 0;
  window.addEventListener('dragenter', (e) => {
    if (!e.dataTransfer || !Array.from(e.dataTransfer.types || []).includes('Files')) return;
    e.preventDefault();
    dragDepth += 1;
    dropOverlay.classList.add('is-active');
    dropOverlay.setAttribute('aria-hidden', 'false');
  });
  window.addEventListener('dragover', (e) => {
    if (!e.dataTransfer || !Array.from(e.dataTransfer.types || []).includes('Files')) return;
    e.preventDefault();
  });
  window.addEventListener('dragleave', (e) => {
    if (!e.dataTransfer || !Array.from(e.dataTransfer.types || []).includes('Files')) return;
    dragDepth = Math.max(0, dragDepth - 1);
    if (dragDepth === 0) {
      dropOverlay.classList.remove('is-active');
      dropOverlay.setAttribute('aria-hidden', 'true');
    }
  });
  window.addEventListener('drop', (e) => {
    if (!e.dataTransfer || !e.dataTransfer.files || !e.dataTransfer.files.length) return;
    e.preventDefault();
    dragDepth = 0;
    dropOverlay.classList.remove('is-active');
    dropOverlay.setAttribute('aria-hidden', 'true');
    const file = e.dataTransfer.files[0];
    if (file) readLocalFile(file);
  });

  pasteBtn.addEventListener('click', () => {
    pasteModal.classList.add('is-open');
    pasteModal.setAttribute('aria-hidden', 'false');
    customBody.focus();
  });
  const closeModal = () => {
    pasteModal.classList.remove('is-open');
    pasteModal.setAttribute('aria-hidden', 'true');
  };
  pasteCancel.addEventListener('click', closeModal);
  pasteModal.addEventListener('click', (e) => { if (e.target === pasteModal) closeModal(); });
  pasteOk.addEventListener('click', () => {
    const text = customBody.value.trim();
    if (!text) return;
    closeModal();
    openCustomText(customTitle.value, text);
  });

  const goPrev = () => { const r = yy(); if (r) { r.prevPage(true); updatePageInfo(); } };
  const goNext = () => { const r = yy(); if (r) { r.nextPage(true); updatePageInfo(); } };
  prevBtn.addEventListener('click', goPrev);
  nextBtn.addEventListener('click', goNext);
  if (edgePrev) edgePrev.addEventListener('click', goPrev);
  if (edgeNext) edgeNext.addEventListener('click', goNext);

  playBtn.addEventListener('click', () => {
    if (state.playing) stopPlayback();
    else playFrom(state.activeSentence != null ? state.activeSentence : firstVisibleSentence());
  });
  speedBtn.addEventListener('click', () => {
    const idx = SPEEDS.indexOf(state.speed);
    state.speed = SPEEDS[(idx + 1) % SPEEDS.length];
    syncControls();
  });
  voiceBtn.addEventListener('click', () => {
    state.voice = !state.voice;
    syncControls();
    if (state.voice) playFrom(state.activeSentence != null ? state.activeSentence : firstVisibleSentence());
    else { cancelSpeech(); if (state.playing) playFrom(state.activeSentence != null ? state.activeSentence : firstVisibleSentence()); }
  });

  function onKey(e) {
    if (e.target && /^(INPUT|SELECT|TEXTAREA)$/.test(e.target.nodeName)) return;
    if (e.key === 'ArrowRight' || e.key === 'PageDown') { e.preventDefault(); goNext(); }
    else if (e.key === 'ArrowLeft' || e.key === 'PageUp') { e.preventDefault(); goPrev(); }
    else if (e.key === ' ') { e.preventDefault(); if (state.playing) stopPlayback(); else playFrom(state.activeSentence != null ? state.activeSentence : firstVisibleSentence()); }
    else if (e.key === 'Escape') { closeDict(); hideSelBar(); closeNotePop(); closeModal(); }
  }
  document.addEventListener('keydown', onKey);
  frame.addEventListener('load', () => {
    try { frame.contentWindow.addEventListener('keydown', onKey); } catch (_) {}
  });

  window.addEventListener('resize', layoutDevice);
  window.addEventListener('yuyue:langchange', (e) => {
    const nextLang = e.detail && e.detail.lang;
    // Seamlessly switch Chinese sample editions when toggling Simplified <-> Traditional
    if (state.book === 'beiying' && nextLang === 'zh-Hant') { loadBook('beiying-hant'); return; }
    if (state.book === 'beiying-hant' && nextLang === 'zh') { loadBook('beiying'); return; }
    if (state.book === 'hlm' && nextLang === 'zh-Hant') { loadBook('hlm-hant'); return; }
    if (state.book === 'hlm-hant' && nextLang === 'zh') { loadBook('hlm'); return; }
    syncControls();
    applyExtras();
    updatePageInfo();
    if (selectedDictKey) updateDictSaveBtn();
  });
  window.addEventListener('yuyue:themechange', (e) => {
    state.paper = e.detail.theme === 'dark' ? 'kaminight' : 'plain';
    syncControls();
    applySettings();
  });

  syncControls();
  layoutDevice();
  loadBook(state.book);
})();
