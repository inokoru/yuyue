(() => {
  'use strict';

  const root = document.documentElement;
  const reducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const canHoverFine = () => window.matchMedia('(hover: hover) and (pointer: fine)').matches;

  /* ------------------------------------------------------------------------
     1. Language System (简体中文 / 繁體中文 / EN)
     ------------------------------------------------------------------------ */
  const langButtons = Array.from(document.querySelectorAll('[data-set-lang]'));

  function normalizeLang(value) {
    if (!value) return null;
    const s = String(value).toLowerCase();
    if (s === 'en' || s.startsWith('en-')) return 'en';
    if (
      s === 'zh-hant' || s === 'zh-tw' || s === 'zh-hk' || s === 'zh-mo' ||
      s === 'hant' || s === 'tw' || s === 'hk' ||
      (s.startsWith('zh') && (s.includes('hant') || s.includes('-tw') || s.includes('-hk') || s.includes('-mo')))
    ) {
      return 'zh-Hant';
    }
    if (s === 'zh' || s.startsWith('zh')) return 'zh';
    return null;
  }

  function getLang() {
    return normalizeLang(root.dataset.lang) || 'zh';
  }

  function pick(map, lang = getLang()) {
    if (!map) return '';
    if (map[lang] != null) return map[lang];
    if (lang === 'zh-Hant' && map.zh != null) return map.zh;
    return map.en != null ? map.en : (map.zh || '');
  }

  function attrForLang(el, prefix, lang) {
    if (lang === 'en') return el.getAttribute(`${prefix}-en`) || el.getAttribute(`${prefix}-zh`);
    if (lang === 'zh-Hant') return el.getAttribute(`${prefix}-zh-hant`) || el.getAttribute(`${prefix}-zh`);
    return el.getAttribute(`${prefix}-zh`);
  }

  function syncLocalizedMeta(lang) {
    const title = attrForLang(root, 'data-title', lang);
    const desc = attrForLang(root, 'data-desc', lang);
    if (title) document.title = title;
    const metaDesc = document.querySelector('meta[name="description"]');
    if (metaDesc && desc) metaDesc.setAttribute('content', desc);

    document.querySelectorAll('[data-aria-zh]').forEach((el) => {
      const val = attrForLang(el, 'data-aria', lang);
      if (val) el.setAttribute('aria-label', val);
    });
    document.querySelectorAll('[data-title-tip-zh]').forEach((el) => {
      const val = attrForLang(el, 'data-title-tip', lang);
      if (val) el.setAttribute('title', val);
    });

    langButtons.forEach((btn) => {
      btn.setAttribute('aria-pressed', String(normalizeLang(btn.dataset.setLang) === lang));
    });
  }

  function setLang(lang, { userInitiated = false } = {}) {
    const next = normalizeLang(lang) || 'zh';
    const prev = getLang();

    const apply = () => {
      root.dataset.lang = next;
      root.lang = next === 'en' ? 'en' : (next === 'zh-Hant' ? 'zh-Hant' : 'zh-CN');
      syncLocalizedMeta(next);
      try { localStorage.setItem('yuyue-lang', next); } catch (_) {}
      try {
        const url = new URL(window.location.href);
        if (url.searchParams.has('lang')) {
          url.searchParams.set('lang', next);
          window.history.replaceState(null, '', url.toString());
        }
      } catch (_) {}
      window.dispatchEvent(new CustomEvent('yuyue:langchange', { detail: { lang: next, userInitiated } }));
    };

    if (userInitiated && prev !== next && !reducedMotion()) {
      const main = document.querySelector('main');
      if (main) {
        main.classList.add('lang-switching');
        window.setTimeout(() => {
          apply();
          requestAnimationFrame(() => main.classList.remove('lang-switching'));
        }, 65);
        return;
      }
    }
    apply();
  }

  langButtons.forEach((btn) => {
    btn.addEventListener('click', () => setLang(btn.dataset.setLang, { userInitiated: true }));
  });
  document.querySelectorAll('[data-toggle-lang]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const cur = getLang();
      const next = cur === 'zh' ? 'zh-Hant' : (cur === 'zh-Hant' ? 'en' : 'zh');
      setLang(next, { userInitiated: true });
    });
  });
  syncLocalizedMeta(getLang());

  async function loadGitHubStarCount() {
    const counts = document.querySelectorAll('.nav-star-count');
    if (!counts.length) return;

    const cacheKey = 'yuyue-github-stars';
    let count;
    const isCount = (value) => Number.isSafeInteger(value) && value >= 0;

    function render() {
      if (count === undefined) return;
      const lang = getLang();
      const number = new Intl.NumberFormat(lang).format(count);
      const description = pick({
        zh: `${number} 个星标`,
        'zh-Hant': `${number} 個星標`,
        en: `${number} ${count === 1 ? 'star' : 'stars'}`,
      }, lang);
      for (const counter of counts) {
        counter.textContent = number;
        counter.hidden = false;
        const link = counter.parentElement;
        link.setAttribute('aria-label', `${attrForLang(link, 'data-aria', lang)} (${description})`);
      }
    }
    window.addEventListener('yuyue:langchange', render);

    let cached;
    try { cached = JSON.parse(localStorage.getItem(cacheKey)); } catch (_) {}
    const age = Date.now() - cached?.updatedAt;
    if (isCount(cached?.count) && age >= 0 && age < 24 * 60 * 60_000) {
      count = cached.count;
      render();
      if (age < 5 * 60_000) return;
    }

    try {
      const response = await fetch('https://api.github.com/repos/inokoru/yuyue');
      if (!response.ok) return;
      const repo = await response.json();
      if (!isCount(repo.stargazers_count)) return;
      count = repo.stargazers_count;
      render();
      localStorage.setItem(cacheKey, JSON.stringify({ count, updatedAt: Date.now() }));
    } catch (_) {
      // The repository link still works when the count is unavailable.
    }
  }
  loadGitHubStarCount();

  /* ------------------------------------------------------------------------
     2. Theme Toggle (Warm Paper / Espresso Night)
     ------------------------------------------------------------------------ */
  const themeBtns = Array.from(document.querySelectorAll('[data-toggle-theme]'));
  let userPickedPaper = false;

  function isDarkActive() {
    if (root.dataset.theme === 'dark') return true;
    if (root.dataset.theme === 'light') return false;
    return window.matchMedia('(prefers-color-scheme: dark)').matches;
  }

  function syncThemeMeta() {
    const dark = isDarkActive();
    let dynamicMeta = document.querySelector('meta[name="theme-color"][data-dynamic]');
    if (!dynamicMeta) {
      dynamicMeta = document.createElement('meta');
      dynamicMeta.name = 'theme-color';
      dynamicMeta.setAttribute('data-dynamic', 'true');
      document.head.appendChild(dynamicMeta);
    }
    dynamicMeta.content = dark ? '#1A1613' : '#F8F5F0';
    themeBtns.forEach((b) => b.setAttribute('aria-pressed', String(dark)));
  }

  themeBtns.forEach((btn) => {
    btn.addEventListener('click', () => {
      const next = isDarkActive() ? 'light' : 'dark';
      root.dataset.theme = next;
      try { localStorage.setItem('yuyue-theme', next); } catch (_) {}
      syncThemeMeta();
      window.dispatchEvent(new CustomEvent('yuyue:themechange', { detail: { theme: next } }));
    });
  });
  syncThemeMeta();

  /* ------------------------------------------------------------------------
     3. Floating Scroll Pill, Reading Progress Hairline, Chapter Rail & Mobile Sheet
     ------------------------------------------------------------------------ */
  const floatNav = document.querySelector('.float-nav');
  const progressFill = document.getElementById('reading-progress-fill');
  const chapterRail = document.getElementById('chapter-rail');
  const railLinks = chapterRail ? Array.from(chapterRail.querySelectorAll('a[data-rail-target]')) : [];
  const railTargets = railLinks
    .map((a) => ({ link: a, id: a.dataset.railTarget, el: document.getElementById(a.dataset.railTarget) }))
    .filter((item) => item.el);

  let scrollTicking = false;
  function updateScrollChrome() {
    scrollTicking = false;
    const y = window.scrollY || window.pageYOffset || 0;

    if (floatNav) {
      const show = y > 220;
      floatNav.classList.toggle('is-visible', show);
      floatNav.setAttribute('aria-hidden', String(!show));
    }

    if (progressFill) {
      const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
      const pct = Math.max(0, Math.min(1, y / maxScroll));
      progressFill.style.transform = `scaleX(${pct.toFixed(4)})`;
    }

    if (railTargets.length) {
      const anchorLine = y + window.innerHeight * 0.34;
      let activeId = railTargets[0].id;
      if (y > 160) {
        for (let i = 0; i < railTargets.length; i++) {
          const rect = railTargets[i].el.getBoundingClientRect();
          const top = rect.top + y;
          if (top <= anchorLine) activeId = railTargets[i].id;
        }
        if (y + window.innerHeight >= document.documentElement.scrollHeight - 40) {
          activeId = railTargets[railTargets.length - 1].id;
        }
      }
      railTargets.forEach((item) => {
        const isCurrent = item.id === activeId;
        item.link.classList.toggle('is-active', isCurrent);
        if (isCurrent) item.link.setAttribute('aria-current', 'location');
        else item.link.removeAttribute('aria-current');
      });
    }
  }

  function scheduleScrollChrome() {
    if (scrollTicking) return;
    scrollTicking = true;
    requestAnimationFrame(updateScrollChrome);
  }

  if (floatNav || progressFill || railTargets.length) {
    window.addEventListener('scroll', scheduleScrollChrome, { passive: true });
    window.addEventListener('resize', scheduleScrollChrome, { passive: true });
    updateScrollChrome();
  }

  const menuBtns = Array.from(document.querySelectorAll('[data-menu-toggle]'));
  const drawer = document.getElementById('mobile-drawer');
  if (menuBtns.length && drawer) {
    const closeBtn = drawer.querySelector('[data-menu-close]');
    function setMenuOpen(open) {
      menuBtns.forEach((b) => b.setAttribute('aria-expanded', String(open)));
      drawer.classList.toggle('is-open', open);
      drawer.setAttribute('aria-hidden', String(!open));
      document.body.style.overflow = open ? 'hidden' : '';
    }
    menuBtns.forEach((btn) => {
      btn.addEventListener('click', () => setMenuOpen(!drawer.classList.contains('is-open')));
    });
    if (closeBtn) closeBtn.addEventListener('click', () => setMenuOpen(false));
    drawer.addEventListener('click', (e) => {
      if (e.target === drawer || e.target.closest('a')) setMenuOpen(false);
    });
    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && drawer.classList.contains('is-open')) setMenuOpen(false);
    });
  }

  /* ------------------------------------------------------------------------
     4. INTERACTION #1 — Real Embedded Yuyue WebView Reader (Hero)
     ------------------------------------------------------------------------ */
  const pageEl = document.getElementById('live-reader');
  const heroFrame = document.getElementById('hero-reader-frame');
  const heroWrap = document.getElementById('hero-reader-wrap');

  if (pageEl && heroFrame && heroWrap) {
    const proseArea = pageEl.querySelector('.page-prose-area');
    const bookTabs = Array.from(pageEl.querySelectorAll('[data-book-tab]'));
    const bubbleBtn = pageEl.querySelector('[data-toggle-bubbles]');
    const glossBtn = pageEl.querySelector('[data-toggle-gloss]');
    const transBtn = pageEl.querySelector('[data-toggle-trans]');
    const voiceBtn = pageEl.querySelector('[data-toggle-voice]');
    const typesetBtn = pageEl.querySelector('[data-toggle-typeset]');
    const typesetDrawer = pageEl.querySelector('#typeset-drawer');
    const fullDemoLink = pageEl.querySelector('[data-open-full-demo]');
    const paperTiles = Array.from(pageEl.querySelectorAll('[data-set-paper]'));
    const fontPills = Array.from(pageEl.querySelectorAll('[data-set-font]'));
    const modePills = Array.from(pageEl.querySelectorAll('[data-set-mode]'));
    const compressBtn = pageEl.querySelector('[data-toggle-compress]');
    const sizeSlider = pageEl.querySelector('[data-font-size]');
    const sizeLabel = pageEl.querySelector('[data-font-size-val]');
    const vocabBadge = pageEl.querySelector('[data-vocab-count]');
    const vocabWrap = pageEl.querySelector('[data-vocab-wrap]');
    const inkWavePath = pageEl.querySelector('.ink-wave-path');

    const barMeta = pageEl.querySelector('[data-page-meta]');
    const barCount = pageEl.querySelector('[data-page-count]');
    const barFill = pageEl.querySelector('[data-page-fill]');
    const btnPrev = pageEl.querySelector('[data-cap-prev]');
    const btnNext = pageEl.querySelector('[data-cap-next]');
    const edgePrev = pageEl.querySelector('[data-edge-prev]');
    const edgeNext = pageEl.querySelector('[data-edge-next]');
    const btnPlay = pageEl.querySelector('[data-cap-play]');
    const playLabel = btnPlay ? btnPlay.querySelector('[data-play-label]') : null;

    const selBar = pageEl.querySelector('#sel-bar');
    const delMarkBtn = selBar ? selBar.querySelector('[data-del-mark]') : null;
    const addNoteBtn = selBar ? selBar.querySelector('[data-add-note]') : null;
    const selDots = selBar ? Array.from(selBar.querySelectorAll('[data-hl]')) : [];
    const thoughtsSlot = pageEl.querySelector('#live-thoughts');

    const dictPopover = pageEl.querySelector('#dict-popover');
    const dictWord = pageEl.querySelector('[data-dict-word]');
    const dictIpa = pageEl.querySelector('[data-dict-ipa]');
    const dictDef = pageEl.querySelector('[data-dict-def]');
    const dictSaveBtn = pageEl.querySelector('[data-dict-save]');
    const dictCloseBtn = pageEl.querySelector('[data-dict-close]');

    const BUBBLE_PALETTE = ['#3E6FA8', '#B5523E', '#A87A1F', '#3E8F62', '#7A5AA6', '#A4506F', '#5E7F86'];

    const readerState = {
      book: getLang() === 'en' ? 'en' : 'zh',
      paper: isDarkActive() ? 'kaminight' : 'plain',
      font: 'serif',
      fontSize: 18,
      mode: 'paginated',
      compress: true,
      bubbles: true,
      glosses: true,
      translations: false,
      voice: false,
      playing: false,
      activeSentence: null,
      scrollProgress: 0,
    };

    let geom = null;
    let catalog = null;
    const hlmBubbleCache = {};
    let playTimer = null;
    let pendingSelection = null;
    let editingMarkId = null;
    let selectedDictKey = null;
    let selectedDictSpan = null;
    let dictReqSeq = 0;
    let markSeq = 1;
    const savedWords = new Set();
    const marksByBook = { zh: [], hlm: [], en: [] };

    const yy = () => (heroFrame.contentWindow && heroFrame.contentWindow.yy) || null;
    const hasSpeech = typeof window.speechSynthesis !== 'undefined';
    if (!hasSpeech && voiceBtn) voiceBtn.hidden = true;

    /* Acoustic Ink-Wave SVG animation */
    let waveRaf = null;
    let waveAmp = 0;
    let wavePhase = 0;

    function buildWavePath(amp, phase) {
      const w = 54;
      const cy = 8;
      if (amp < 0.08) return `M 0 ${cy} L ${w} ${cy}`;
      const steps = 18;
      let d = `M 0 ${cy}`;
      for (let i = 1; i <= steps; i++) {
        const t = i / steps;
        const x = (t * w).toFixed(1);
        const env = Math.sin(Math.PI * t);
        const y = cy + env * amp * (Math.sin(t * Math.PI * 3.2 - phase) * 0.72 + Math.sin(t * Math.PI * 6.4 + phase * 1.4) * 0.28);
        d += ` L ${x} ${y.toFixed(2)}`;
      }
      return d;
    }

    function stepWave() {
      if (!inkWavePath) return;
      const target = readerState.playing && !reducedMotion() ? 5.2 : 0;
      waveAmp += (target - waveAmp) * 0.14;
      wavePhase += 0.16;
      inkWavePath.setAttribute('d', buildWavePath(waveAmp, wavePhase));
      if (readerState.playing || waveAmp > 0.08) {
        waveRaf = requestAnimationFrame(stepWave);
      } else {
        waveRaf = null;
      }
    }

    function nudgeWave() {
      if (!inkWavePath) return;
      if (reducedMotion()) {
        inkWavePath.setAttribute('d', 'M 0 8 L 54 8');
        return;
      }
      if (!waveRaf) waveRaf = requestAnimationFrame(stepWave);
    }

    async function loadCatalog() {
      if (catalog) return catalog;
      try {
        const res = await fetch('/reader/books/catalog.json');
        if (res.ok) catalog = await res.json();
      } catch (_) {}
      return catalog;
    }

    async function loadHlmBubbles(variant) {
      const key = variant === 'zh-Hant' ? 'zh-Hant' : 'zh';
      if (hlmBubbleCache[key]) return hlmBubbleCache[key];
      const url = key === 'zh-Hant' ? '/reader/books/hlm-bubbles-hant.json' : '/reader/books/hlm-bubbles.json';
      try {
        const res = await fetch(url);
        if (res.ok) {
          const raw = await res.json();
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

    function bookUrlFor(key) {
      if (key === 'hlm') return getLang() === 'zh-Hant' ? '/reader/books/hlm-hant.html' : '/reader/books/hlm.html';
      if (key === 'en') return '/reader/books/walden.html';
      return getLang() === 'zh-Hant' ? '/reader/books/beiying-hant.html' : '/reader/books/beiying.html';
    }

    function bookMetaLabel(key) {
      const lang = getLang();
      if (key === 'hlm') return pick({ zh: '红楼梦 · 第一回', 'zh-Hant': '紅樓夢 · 第一回', en: 'Dream of the Red Chamber' }, lang);
      if (key === 'en') return 'Walden · Chapter II';
      return pick({ zh: '背影 · 朱自清', 'zh-Hant': '背影 · 朱自清', en: 'Back View · Zhu Ziqing' }, lang);
    }

    function updateFullDemoLink() {
      if (!fullDemoLink) return;
      const p = new URLSearchParams();
      const isHant = getLang() === 'zh-Hant';
      const demoBook = readerState.book === 'zh'
        ? (isHant ? 'beiying-hant' : 'beiying')
        : (readerState.book === 'hlm' ? (isHant ? 'hlm-hant' : 'hlm') : 'walden');
      p.set('book', demoBook);
      p.set('paper', readerState.paper);
      p.set('font', readerState.font);
      p.set('fs', String(readerState.fontSize));
      p.set('mode', readerState.mode);
      if (readerState.book === 'hlm' && readerState.bubbles) p.set('bubbles', '1');
      fullDemoLink.setAttribute('href', `/demo/?${p.toString()}`);
    }

    function syncCompressLabel() {
      if (!compressBtn) return;
      const on = readerState.compress;
      compressBtn.setAttribute('aria-pressed', String(on));
      const zh = compressBtn.querySelector('.i18n-zh');
      const zhHant = compressBtn.querySelector('.i18n-zh-hant');
      const en = compressBtn.querySelector('.i18n-en');
      if (zh) zh.textContent = on ? '标点挤压 · 开' : '标点挤压 · 关';
      if (zhHant) zhHant.textContent = on ? '標點擠壓 · 開' : '標點擠壓 · 關';
      if (en) en.textContent = on ? 'Compress · On' : 'Compress · Off';
    }

    function updateBar() {
      const lang = getLang();
      const r = yy();
      if (barMeta) barMeta.textContent = bookMetaLabel(readerState.book);
      if (barCount) {
        if (!geom || !r) {
          barCount.textContent = '–';
        } else if (readerState.mode === 'scrolled') {
          barCount.textContent = `${Math.round(readerState.scrollProgress * 100)}%`;
        } else {
          const cur = r.currentPage() + 1;
          const total = Math.max(1, geom.pageCount);
          barCount.textContent = pick({
            zh: `第 ${cur} / ${total} 页`,
            'zh-Hant': `第 ${cur} / ${total} 頁`,
            en: `${cur} / ${total}`,
          }, lang);
        }
      }
      if (barFill) {
        let ratio = 0.12;
        if (geom && r) {
          ratio = readerState.mode === 'scrolled'
            ? Math.max(0.06, readerState.scrollProgress)
            : Math.max(0.08, (r.currentPage() + 1) / Math.max(1, geom.pageCount));
        }
        barFill.style.transform = `scaleX(${Math.min(1, ratio)})`;
      }
      if (playLabel && btnPlay) {
        playLabel.textContent = readerState.playing
          ? pick({ zh: '暂停', 'zh-Hant': '暫停', en: 'Pause' }, lang)
          : pick({ zh: '朗读', 'zh-Hant': '朗讀', en: 'Listen' }, lang);
        btnPlay.setAttribute('aria-pressed', String(readerState.playing));
      }
      const isPaged = readerState.mode === 'paginated';
      heroWrap.classList.toggle('is-paginated', isPaged);
      if (geom && r && isPaged) {
        const cur = r.currentPage();
        const total = Math.max(1, geom.pageCount);
        if (edgePrev) edgePrev.disabled = cur <= 0;
        if (edgeNext) edgeNext.disabled = cur >= total - 1;
      } else {
        if (edgePrev) edgePrev.disabled = true;
        if (edgeNext) edgeNext.disabled = true;
      }
      updateFullDemoLink();
    }

    function sentenceTextInFrame(s) {
      const doc = heroFrame.contentDocument;
      if (!doc) return '';
      let out = '';
      doc.querySelectorAll(`.s[data-s="${s}"]`).forEach((el) => {
        const clone = el.cloneNode(true);
        clone.querySelectorAll('rt, rp, .yy-noteref').forEach((n) => n.remove());
        out += clone.textContent || '';
      });
      return out.replace(/\s+/g, ' ').trim();
    }

    function durationOfSentence(s) {
      const text = sentenceTextInFrame(s);
      if (!text) return 2200;
      const isEn = readerState.book === 'en';
      return Math.max(2000, Math.min(9000, text.length * (isEn ? 58 : 135)));
    }

    function cancelSpeech() {
      if (hasSpeech) { try { window.speechSynthesis.cancel(); } catch (_) {} }
    }

    function speakSentence(s, onEnd) {
      if (!hasSpeech || !readerState.voice) return false;
      const text = sentenceTextInFrame(s);
      if (!text) return false;
      cancelSpeech();
      const utt = new SpeechSynthesisUtterance(text);
      utt.lang = readerState.book === 'en' ? 'en-US' : (getLang() === 'zh-Hant' ? 'zh-TW' : 'zh-CN');
      utt.rate = readerState.book === 'en' ? 0.96 : 1.0;
      utt.onend = () => { if (readerState.playing && onEnd) onEnd(); };
      utt.onerror = () => { if (readerState.playing && onEnd) onEnd(); };
      try { window.speechSynthesis.speak(utt); return true; } catch (_) { return false; }
    }

    function firstVisibleSentence() {
      const r = yy();
      if (!r || !geom) return 1;
      if (readerState.mode === 'scrolled') {
        const cur = r.currentSentence();
        return cur != null ? cur : 1;
      }
      const p = r.currentPage();
      for (let i = p; i < geom.pageCount; i++) {
        if (geom.pageFirstSentence[i] >= 0) return geom.pageFirstSentence[i];
      }
      return 1;
    }

    function stopPlayback({ clearInk = false } = {}) {
      readerState.playing = false;
      if (playTimer) { window.clearTimeout(playTimer); playTimer = null; }
      cancelSpeech();
      const r = yy();
      if (r) {
        if (clearInk) {
          r.setActive(null);
          readerState.activeSentence = null;
        } else {
          r.setPlaying(false);
        }
      }
      updateBar();
      nudgeWave();
    }

    function playFrom(s) {
      const r = yy();
      if (!r || !geom) return;
      if (playTimer) { window.clearTimeout(playTimer); playTimer = null; }
      const total = geom.sentencePages.length;
      if (!total) return;
      const target = s >= total ? 0 : s;
      const dur = durationOfSentence(target);
      readerState.playing = true;
      readerState.activeSentence = target;
      r.setActive(target, { durationMs: dur, elapsedMs: 0, playing: true });
      updateBar();
      nudgeWave();
      if (readerState.voice && hasSpeech) {
        const spoke = speakSentence(target, () => {
          if (readerState.playing) playFrom(target + 1);
        });
        if (!spoke) {
          playTimer = window.setTimeout(() => playFrom(target + 1), dur);
        }
      } else {
        playTimer = window.setTimeout(() => playFrom(target + 1), dur);
      }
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
      if (!dictPopover) return;
      dictReqSeq += 1;
      dictPopover.classList.remove('is-open');
      dictPopover.setAttribute('aria-hidden', 'true');
      selectedDictKey = null;
      selectedDictSpan = null;
      const r = yy();
      if (r) r.setLooking(null, null);
    }

    function updateVocabCounter(animate = false) {
      if (!vocabBadge || !vocabWrap) return;
      vocabBadge.textContent = String(savedWords.size);
      vocabWrap.hidden = savedWords.size === 0;
      if (animate && !reducedMotion()) {
        vocabBadge.classList.remove('pop');
        void vocabBadge.offsetWidth;
        vocabBadge.classList.add('pop');
        window.setTimeout(() => vocabBadge.classList.remove('pop'), 240);
      }
      const r = yy();
      if (r && readerState.book === 'en') {
        r.setVocab(savedWords.size ? Array.from(savedWords) : null);
      }
    }

    function updateDictSaveBtn() {
      if (!dictSaveBtn || !selectedDictKey) return;
      const saved = savedWords.has(selectedDictKey);
      const lang = getLang();
      dictSaveBtn.classList.toggle('is-saved', saved);
      dictSaveBtn.textContent = saved
        ? pick({ zh: '✓ 已记入生词本', 'zh-Hant': '✓ 已記入生詞本', en: '✓ Saved' }, lang)
        : pick({ zh: '+ 加入生词本', 'zh-Hant': '+ 加入生詞本', en: '+ Save word' }, lang);
    }

    async function openDictForWord(hit) {
      if (!dictPopover || !proseArea || !hit) return;
      if (dictPopover.classList.contains('is-open') && isSameDictSpan(hit)) {
        closeDict();
        return;
      }
      const seq = ++dictReqSeq;
      hideSelBar();
      const cat = await loadCatalog();
      if (seq !== dictReqSeq) return;
      const raw = hit.text.trim();
      const key = raw.toLowerCase();
      const entry = (cat && cat.dict && cat.dict[key]) || null;
      const lang = getLang();
      selectedDictKey = entry ? entry.word.toLowerCase() : key;
      selectedDictSpan = hit.start && hit.end ? { start: hit.start, end: hit.end } : null;
      const r = yy();
      if (r) r.setLooking(hit.start, hit.end);

      dictWord.textContent = entry ? entry.word : raw;
      dictIpa.textContent = entry ? entry.ipa : '';
      dictDef.textContent = entry
        ? pick(entry, lang)
        : pick({
          zh: '离线示例词表仅收录部分精选词；在语阅 App 中可导入完整 ECDICT 或任意 .mdx 词典，点词即查。',
          'zh-Hant': '離線範例詞表僅收錄部分精選詞；在語閱 App 中可匯入完整 ECDICT 或任意 .mdx 詞典，點詞即查。',
          en: 'Sample glossary covers key words; in the Yuyue app you can import full offline dictionaries (.mdx / ECDICT).',
        }, lang);
      updateDictSaveBtn();

      const areaW = proseArea.clientWidth;
      const popWidth = Math.min(296, areaW - 28);
      let left = hit.rect.x + hit.rect.width / 2 - popWidth / 2;
      left = Math.max(14, Math.min(left, areaW - popWidth - 14));
      dictPopover.style.left = `${Math.round(left)}px`;
      dictPopover.style.top = '0px';
      const popH = dictPopover.offsetHeight || 136;
      const wrapH = heroWrap.clientHeight;
      const belowTop = hit.rect.y + hit.rect.height + 10;
      const placeAbove = belowTop + popH > wrapH - 8 && hit.rect.y - popH - 10 >= 8;
      const top = placeAbove ? (hit.rect.y - popH - 10) : Math.min(belowTop, Math.max(8, wrapH - popH - 8));

      dictPopover.classList.toggle('is-above', placeAbove);
      dictPopover.style.top = `${Math.round(top)}px`;
      dictPopover.setAttribute('aria-hidden', 'false');
      dictPopover.classList.add('is-open');
    }

    function hideSelBar() {
      if (!selBar) return;
      selBar.classList.remove('is-open');
      selBar.setAttribute('aria-hidden', 'true');
      pendingSelection = null;
      editingMarkId = null;
    }

    function showSelBarAt(rect, { editing = false } = {}) {
      if (!selBar || !proseArea || !rect) return;
      selDots.forEach((d) => { d.hidden = editing; });
      if (addNoteBtn) addNoteBtn.hidden = editing;
      if (delMarkBtn) delMarkBtn.hidden = !editing;

      const areaW = proseArea.clientWidth;
      let left = rect.x + rect.width / 2;
      left = Math.max(96, Math.min(left, areaW - 96));
      let top = rect.y - 44;
      if (top < 8) top = rect.y + rect.height + 10;
      selBar.style.left = `${Math.round(left)}px`;
      selBar.style.top = `${Math.round(top)}px`;
      selBar.setAttribute('aria-hidden', 'false');
      selBar.classList.add('is-open');
    }

    function syncMarksToReader() {
      const r = yy();
      if (!r) return;
      const list = marksByBook[readerState.book] || [];
      r.setMarks(list.length ? list.map(({ id, start, end, style, note }) => ({ id, start, end, style, note: Boolean(note) })) : null);
    }

    function openThoughtComposer(mark, quoteText) {
      if (!thoughtsSlot) return;
      thoughtsSlot.querySelectorAll('.thought-composer').forEach((el) => el.remove());
      const lang = getLang();
      const quote = (quoteText || '').trim().slice(0, 48);
      const composer = document.createElement('form');
      composer.className = 'thought-composer';
      composer.innerHTML =
        `<div class="thought-composer-quote">“${quote}${quote.length >= 48 ? '…' : ''}”</div>` +
        `<div class="thought-composer-row">` +
        `<input type="text" placeholder="${pick({ zh: '写下此刻的想法…', 'zh-Hant': '寫下此刻的想法…', en: 'Write a quick thought…' }, lang)}" autocomplete="off">` +
        `<button type="submit" class="bar-btn bar-btn-play">${pick({ zh: '记下', 'zh-Hant': '記下', en: 'Save' }, lang)}</button>` +
        `<button type="button" class="bar-btn" data-cancel-thought>${pick({ zh: '取消', 'zh-Hant': '取消', en: 'Cancel' }, lang)}</button>` +
        `</div>`;
      const input = composer.querySelector('input');
      composer.querySelector('[data-cancel-thought]').addEventListener('click', () => composer.remove());
      composer.addEventListener('submit', (ev) => {
        ev.preventDefault();
        const val = input.value.trim() || pick({ zh: '读到这里很有感触。', 'zh-Hant': '讀到這裡很有感觸。', en: 'Worth revisiting later.' }, lang);
        const card = document.createElement('div');
        card.className = 'live-thought is-clickable';
        card.dataset.markId = mark.id;
        card.addEventListener('click', () => {
          const r = yy();
          if (!r) return;
          r.scrollToSentence(mark.start.s, true);
          r.setActiveMark(mark.id, true);
        });
        const body = document.createElement('div');
        const title = document.createElement('b');
        title.textContent = pick({ zh: '想法 · 本页摘录', 'zh-Hant': '想法 · 本頁摘錄', en: 'Thought · Page note' }, lang);
        const qEl = document.createElement('span');
        qEl.className = 'thought-quote';
        qEl.textContent = `“${quote}${quote.length >= 48 ? '…' : ''}”`;
        const textEl = document.createElement('span');
        textEl.textContent = val;
        body.append(title, qEl, textEl);
        const del = document.createElement('button');
        del.type = 'button';
        del.setAttribute('aria-label', pick({ zh: '删除想法', 'zh-Hant': '刪除想法', en: 'Remove note' }, lang));
        del.textContent = '×';
        del.addEventListener('click', (ev) => { ev.stopPropagation(); card.remove(); });
        card.append(body, del);
        composer.replaceWith(card);
      });
      thoughtsSlot.prepend(composer);
      input.focus();
    }

    if (selBar) {
      selBar.addEventListener('mousedown', (e) => e.preventDefault());
      selBar.addEventListener('click', (e) => {
        const r = yy();
        const del = e.target.closest('[data-del-mark]');
        if (del && editingMarkId) {
          marksByBook[readerState.book] = (marksByBook[readerState.book] || []).filter((m) => m.id !== editingMarkId);
          if (thoughtsSlot) {
            thoughtsSlot.querySelectorAll(`[data-mark-id="${editingMarkId}"]`).forEach((el) => el.remove());
          }
          syncMarksToReader();
          hideSelBar();
          return;
        }
        if (!pendingSelection) return;
        const dot = e.target.closest('[data-hl]');
        const noteBtn = e.target.closest('[data-add-note]');
        if (dot) {
          const id = `m${markSeq++}`;
          const mark = { id, start: pendingSelection.start, end: pendingSelection.end, style: dot.dataset.hl, note: false };
          (marksByBook[readerState.book] || (marksByBook[readerState.book] = [])).push(mark);
          if (r) r.clearSelection();
          syncMarksToReader();
          hideSelBar();
          return;
        }
        if (noteBtn) {
          const id = `m${markSeq++}`;
          const quote = pendingSelection.text;
          const mark = { id, start: pendingSelection.start, end: pendingSelection.end, style: 'yellow', note: true };
          (marksByBook[readerState.book] || (marksByBook[readerState.book] = [])).push(mark);
          if (r) r.clearSelection();
          syncMarksToReader();
          hideSelBar();
          openThoughtComposer(mark, quote);
        }
      });
    }

    async function applyBookExtras({ scrollToBubbles = false } = {}) {
      const r = yy();
      if (!r) return;
      const lang = getLang();
      r.setUi(lang);

      if (readerState.book === 'en') {
        r.setLookup(true, true);
        const cat = await loadCatalog();
        const glossKey = lang === 'zh-Hant' ? 'zh-Hant' : 'zh';
        if (readerState.glosses && cat && cat.glosses && cat.glosses.walden) {
          r.setGlosses(cat.glosses.walden[glossKey]);
        } else {
          r.setGlosses(null);
        }
        if (readerState.translations && cat && cat.translations && cat.translations.walden) {
          r.setTranslations(cat.translations.walden[glossKey], false);
        } else {
          r.setTranslations(null, false);
        }
        r.setVocab(savedWords.size ? Array.from(savedWords) : null);
      } else {
        r.setLookup(false, false);
        r.setGlosses(null);
        r.setTranslations(null, false);
      }

      if (readerState.book === 'hlm') {
        if (readerState.bubbles) {
          const lines = await loadHlmBubbles(lang === 'zh-Hant' ? 'zh-Hant' : 'zh');
          if (lines) {
            r.setBubbles(lines);
            if (scrollToBubbles) r.scrollToSentence(4, false);
          }
        } else {
          r.setBubbles(null);
        }
      }
      syncMarksToReader();
    }

    function applyReaderSettings() {
      const r = yy();
      if (!r) return;
      const narrow = window.innerWidth <= 560;
      r.applySettings({
        paper: readerState.paper,
        font: readerState.font,
        fontSize: readerState.fontSize,
        mode: readerState.mode,
        paging: 'snap',
        compress: readerState.compress,
        cols: 1,
        top: 16,
        bottom: 20,
        margin: narrow ? 18 : 28,
        motion: reducedMotion() ? 'reduced' : 'full',
      });
      updateBar();
    }

    function setPaper(paper, manual = false) {
      if (manual) userPickedPaper = true;
      readerState.paper = paper;
      pageEl.dataset.paper = paper;
      paperTiles.forEach((tile) => tile.setAttribute('aria-pressed', String(tile.dataset.setPaper === paper)));
      applyReaderSettings();
    }

    function switchBook(bookKey) {
      stopPlayback({ clearInk: true });
      closeDict();
      hideSelBar();
      readerState.book = bookKey;
      geom = null;
      readerState.scrollProgress = 0;

      bookTabs.forEach((tab) => tab.setAttribute('aria-selected', String(tab.dataset.bookTab === bookKey)));
      if (bubbleBtn) {
        bubbleBtn.hidden = bookKey !== 'hlm';
        bubbleBtn.setAttribute('aria-pressed', String(readerState.bubbles));
      }
      if (glossBtn) {
        glossBtn.hidden = bookKey !== 'en';
        glossBtn.setAttribute('aria-pressed', String(readerState.glosses));
      }
      if (transBtn) {
        transBtn.hidden = bookKey !== 'en';
        transBtn.setAttribute('aria-pressed', String(readerState.translations));
      }

      heroWrap.classList.remove('is-ready');
      heroFrame.classList.remove('is-ready');
      heroFrame.src = bookUrlFor(bookKey);
      updateBar();
    }

    window.addEventListener('message', (e) => {
      if (e.source !== heroFrame.contentWindow || !e.data || !e.data.yy) return;
      const m = e.data.yy;
      const r = yy();
      if (!r) return;

      switch (m.type) {
        case 'ready':
          geom = m;
          applyReaderSettings();
          applyBookExtras({ scrollToBubbles: false }).then(() => {
            // Show Yuyue's signature calm ink follow line immediately on load
            const initialSent = readerState.book === 'hlm' && readerState.bubbles ? 4 : 1;
            if (geom && geom.sentencePages && initialSent < geom.sentencePages.length) {
              readerState.activeSentence = initialSent;
              r.setActive(initialSent, { durationMs: 2400, elapsedMs: 2400, playing: false });
            }
            heroWrap.classList.add('is-ready');
            heroFrame.classList.add('is-ready');
            updateBar();
          });
          break;
        case 'layout':
          geom = m;
          updateBar();
          break;
        case 'page':
          closeDict();
          hideSelBar();
          updateBar();
          break;
        case 'scroll':
          readerState.scrollProgress = m.progress || 0;
          updateBar();
          break;
        case 'activePage':
          if (readerState.playing) {
            if (readerState.mode === 'paginated' && m.page !== r.currentPage()) {
              r.scrollToPage(m.page, true);
            } else if (readerState.mode === 'scrolled') {
              r.scrollToSentence(m.sentence, true);
            }
          }
          break;
        case 'selection':
          closeDict();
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
          const list = marksByBook[readerState.book] || [];
          const found = list.find((item) => item.id === m.id);
          if (found) {
            found.start = m.start;
            found.end = m.end;
            syncMarksToReader();
          }
          break;
        }
        case 'doubleTap':
          if (readerState.book === 'en') {
            readerState.translations = !readerState.translations;
            if (transBtn) transBtn.setAttribute('aria-pressed', String(readerState.translations));
            applyBookExtras();
          }
          break;
        case 'tap':
          if (m.word && !m.mark && readerState.book === 'en') {
            openDictForWord(m.word);
            return;
          }
          if (dictPopover && dictPopover.classList.contains('is-open')) {
            closeDict();
            if (!m.mark) return;
          } else {
            closeDict();
          }
          if (m.mark) {
            editingMarkId = m.mark;
            pendingSelection = null;
            const rect = r.markRect(m.mark);
            if (rect) showSelBarAt(rect, { editing: true });
            return;
          }
          hideSelBar();
          if (readerState.mode === 'paginated') {
            if (m.x < m.width * 0.24) { r.prevPage(true); updateBar(); return; }
            if (m.x > m.width * 0.76) { r.nextPage(true); updateBar(); return; }
          }
          if (m.sentence != null) {
            if (readerState.playing || readerState.voice) {
              playFrom(m.sentence);
            } else {
              readerState.activeSentence = m.sentence;
              r.setActive(m.sentence, { durationMs: 2600, elapsedMs: 0, playing: false });
              updateBar();
            }
          }
          break;
      }
    });

    /* Controls binding */
    bookTabs.forEach((tab) => {
      tab.addEventListener('click', () => switchBook(tab.dataset.bookTab));
    });

    if (bubbleBtn) {
      bubbleBtn.addEventListener('click', () => {
        readerState.bubbles = !readerState.bubbles;
        bubbleBtn.setAttribute('aria-pressed', String(readerState.bubbles));
        applyBookExtras({ scrollToBubbles: readerState.bubbles });
        updateFullDemoLink();
      });
    }

    if (glossBtn) {
      glossBtn.addEventListener('click', () => {
        readerState.glosses = !readerState.glosses;
        glossBtn.setAttribute('aria-pressed', String(readerState.glosses));
        applyBookExtras();
      });
    }

    if (transBtn) {
      transBtn.addEventListener('click', () => {
        readerState.translations = !readerState.translations;
        transBtn.setAttribute('aria-pressed', String(readerState.translations));
        applyBookExtras();
      });
    }

    if (voiceBtn) {
      voiceBtn.addEventListener('click', () => {
        readerState.voice = !readerState.voice;
        voiceBtn.setAttribute('aria-pressed', String(readerState.voice));
        if (readerState.voice) {
          const startAt = readerState.activeSentence != null ? readerState.activeSentence : firstVisibleSentence();
          playFrom(startAt);
        } else {
          cancelSpeech();
          if (readerState.playing) playFrom(readerState.activeSentence != null ? readerState.activeSentence : firstVisibleSentence());
        }
      });
    }

    if (typesetBtn && typesetDrawer) {
      typesetBtn.addEventListener('click', () => {
        const open = !typesetDrawer.classList.contains('is-open');
        typesetDrawer.classList.toggle('is-open', open);
        typesetBtn.setAttribute('aria-pressed', String(open));
      });
    }

    paperTiles.forEach((tile) => tile.addEventListener('click', () => setPaper(tile.dataset.setPaper, true)));

    fontPills.forEach((pill) => {
      pill.addEventListener('click', () => {
        readerState.font = pill.dataset.setFont;
        pageEl.dataset.font = readerState.font;
        fontPills.forEach((p) => p.setAttribute('aria-pressed', String(p === pill)));
        applyReaderSettings();
      });
    });

    modePills.forEach((pill) => {
      pill.addEventListener('click', () => {
        readerState.mode = pill.dataset.setMode;
        modePills.forEach((p) => p.setAttribute('aria-pressed', String(p === pill)));
        applyReaderSettings();
      });
    });

    if (compressBtn) {
      compressBtn.addEventListener('click', () => {
        readerState.compress = !readerState.compress;
        syncCompressLabel();
        applyReaderSettings();
      });
      syncCompressLabel();
    }

    if (sizeSlider) {
      const syncHeroSlider = () => {
        const min = parseFloat(sizeSlider.min || '15');
        const max = parseFloat(sizeSlider.max || '24');
        const val = parseFloat(sizeSlider.value || '18');
        const pct = max > min ? ((val - min) / (max - min)) * 100 : 50;
        sizeSlider.style.setProperty('--pct', `${Math.max(0, Math.min(100, pct)).toFixed(2)}%`);
      };
      sizeSlider.addEventListener('input', () => {
        readerState.fontSize = parseInt(sizeSlider.value, 10) || 18;
        if (sizeLabel) sizeLabel.textContent = String(readerState.fontSize);
        syncHeroSlider();
        applyReaderSettings();
      });
      syncHeroSlider();
    }

    if (dictSaveBtn) {
      dictSaveBtn.addEventListener('click', () => {
        if (!selectedDictKey) return;
        const added = !savedWords.has(selectedDictKey);
        if (added) savedWords.add(selectedDictKey);
        else savedWords.delete(selectedDictKey);
        updateDictSaveBtn();
        updateVocabCounter(added);
      });
    }
    if (dictCloseBtn) dictCloseBtn.addEventListener('click', closeDict);

    if (btnPlay) {
      btnPlay.addEventListener('click', () => {
        if (readerState.playing) {
          stopPlayback();
        } else {
          const startAt = readerState.activeSentence != null ? readerState.activeSentence : firstVisibleSentence();
          playFrom(startAt);
        }
      });
    }
    const goPrev = () => {
      const r = yy();
      if (!r) return;
      r.prevPage(true);
      updateBar();
    };
    const goNext = () => {
      const r = yy();
      if (!r) return;
      r.nextPage(true);
      updateBar();
    };
    if (btnPrev) btnPrev.addEventListener('click', goPrev);
    if (btnNext) btnNext.addEventListener('click', goNext);
    if (edgePrev) edgePrev.addEventListener('click', goPrev);
    if (edgeNext) edgeNext.addEventListener('click', goNext);

    document.addEventListener('visibilitychange', () => { if (document.hidden && readerState.playing) stopPlayback(); });
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape') { closeDict(); hideSelBar(); } });
    document.addEventListener('mousedown', (e) => {
      if (selBar && !selBar.contains(e.target) && proseArea && !proseArea.contains(e.target)) hideSelBar();
      if (dictPopover && dictPopover.classList.contains('is-open') && !dictPopover.contains(e.target)) closeDict();
    });

    window.addEventListener('yuyue:themechange', (e) => {
      if (!userPickedPaper) setPaper(e.detail.theme === 'dark' ? 'kaminight' : 'plain', false);
    });

    window.addEventListener('yuyue:langchange', () => {
      if (readerState.book === 'zh' || readerState.book === 'hlm') {
        switchBook(readerState.book);
      } else {
        applyBookExtras();
        updateBar();
        if (selectedDictKey) updateDictSaveBtn();
      }
    });

    setPaper(isDarkActive() ? 'kaminight' : 'plain', false);
    switchBook(readerState.book);
  }

  /* ------------------------------------------------------------------------
     5. INTERACTION #2 — 60fps Draggable Paper Curtain + Spring Click-Glide
     ------------------------------------------------------------------------ */
  const curtain = document.getElementById('paper-curtain');
  if (curtain) {
    const dayLayer = curtain.querySelector('.curtain-day');
    const nightLayer = curtain.querySelector('.curtain-night');
    const divider = curtain.querySelector('.curtain-divider');
    const handle = curtain.querySelector('.curtain-handle');
    const dayBtns = Array.from(document.querySelectorAll('[data-curtain-day]'));
    const nightBtns = Array.from(document.querySelectorAll('[data-curtain-night]'));

    const DAY_LABELS = {
      kami: { zh: '纸本 · 温暖纸书', 'zh-Hant': '紙本 · 溫暖紙書', en: 'Paper · Warm Print' },
      plain: { zh: '素白 · 清爽明净', 'zh-Hant': '素白 · 清爽明淨', en: 'Plain · Crisp White' },
      sage: { zh: '芦苇 · 柔和护眼', 'zh-Hant': '蘆葦 · 柔和護眼', en: 'Reed · Soft Sage' },
      eink: { zh: '铅纸 · 颗粒铅印', 'zh-Hant': '鉛紙 · 顆粒鉛印', en: 'Lead · Matte Grain' }
    };
    const NIGHT_LABELS = {
      kaminight: { zh: '纸本·夜 · 深夜暖黑', 'zh-Hant': '紙本·夜 · 深夜暖黑', en: 'Night Paper · Warm Dark' },
      dark: { zh: '暗黑 · 纯净深灰', 'zh-Hant': '暗黑 · 純淨深灰', en: 'Dark · Pure Charcoal' }
    };

    let ratio = 0.54;
    let targetRatio = 0.54;
    let glideRaf = null;
    let dragging = false;
    let activePointerId = null;

    function syncCurtainLabels() {
      const lang = getLang();
      const dKey = dayLayer.dataset.dayPaper || 'kami';
      const nKey = nightLayer.dataset.nightPaper || 'kaminight';
      curtain.querySelectorAll('[data-day-label]').forEach((el) => { el.textContent = pick(DAY_LABELS[dKey] || DAY_LABELS.kami, lang); });
      curtain.querySelectorAll('[data-night-label]').forEach((el) => { el.textContent = pick(NIGHT_LABELS[nKey] || NIGHT_LABELS.kaminight, lang); });
    }

    function paintSplit(r) {
      ratio = Math.max(0.08, Math.min(0.92, r));
      const rect = curtain.getBoundingClientRect();
      const x = Math.round(rect.width * ratio);
      const pct = (ratio * 100).toFixed(2);
      nightLayer.style.clipPath = `inset(0 0 0 ${pct}%)`;
      divider.style.transform = `translateX(${x}px)`;
      handle.style.transform = `translateX(${x}px)`;
      handle.setAttribute('aria-valuenow', String(Math.round(ratio * 100)));
    }

    function glideTo(r) {
      targetRatio = Math.max(0.08, Math.min(0.92, r));
      if (reducedMotion()) { paintSplit(targetRatio); return; }
      if (glideRaf) cancelAnimationFrame(glideRaf);
      const step = () => {
        const diff = targetRatio - ratio;
        if (Math.abs(diff) < 0.002) {
          paintSplit(targetRatio);
          glideRaf = null;
          return;
        }
        paintSplit(ratio + diff * 0.22);
        glideRaf = requestAnimationFrame(step);
      };
      glideRaf = requestAnimationFrame(step);
    }

    function ratioFromX(clientX) {
      const rect = curtain.getBoundingClientRect();
      return rect.width > 0 ? (clientX - rect.left) / rect.width : ratio;
    }

    handle.addEventListener('pointerdown', (e) => {
      if (dragging) return;
      if (glideRaf) { cancelAnimationFrame(glideRaf); glideRaf = null; }
      dragging = true;
      activePointerId = e.pointerId;
      handle.setPointerCapture(e.pointerId);
      paintSplit(ratioFromX(e.clientX));
    });
    handle.addEventListener('pointermove', (e) => {
      if (!dragging || e.pointerId !== activePointerId) return;
      paintSplit(ratioFromX(e.clientX));
    });
    const endDrag = (e) => {
      if (!dragging || e.pointerId !== activePointerId) return;
      dragging = false;
      activePointerId = null;
    };
    handle.addEventListener('pointerup', endDrag);
    handle.addEventListener('pointercancel', endDrag);

    curtain.addEventListener('pointerdown', (e) => {
      if (e.target === handle) return;
      glideTo(ratioFromX(e.clientX));
    });

    handle.addEventListener('keydown', (e) => {
      if (e.key === 'ArrowLeft') { e.preventDefault(); glideTo(ratio - 0.06); }
      else if (e.key === 'ArrowRight') { e.preventDefault(); glideTo(ratio + 0.06); }
    });

    dayBtns.forEach((btn) => {
      btn.addEventListener('click', () => {
        dayLayer.dataset.dayPaper = btn.dataset.curtainDay;
        dayBtns.forEach((b) => b.setAttribute('aria-pressed', String(b === btn)));
        syncCurtainLabels();
      });
    });
    nightBtns.forEach((btn) => {
      btn.addEventListener('click', () => {
        nightLayer.dataset.nightPaper = btn.dataset.curtainNight;
        nightBtns.forEach((b) => b.setAttribute('aria-pressed', String(b === btn)));
        syncCurtainLabels();
      });
    });

    window.addEventListener('yuyue:langchange', syncCurtainLabels);
    window.addEventListener('resize', () => paintSplit(ratio), { passive: true });
    if (typeof ResizeObserver !== 'undefined') {
      new ResizeObserver(() => paintSplit(ratio)).observe(curtain);
    }
    syncCurtainLabels();
    requestAnimationFrame(() => paintSplit(ratio));
  }

  /* ------------------------------------------------------------------------
     7. INTERACTION #4 — Highlight Export Studio + 3D Tilt Quote + 3D Anki Flip
     ------------------------------------------------------------------------ */
  const exportStudio = document.getElementById('export-studio');
  if (exportStudio) {
    const tabs = Array.from(exportStudio.querySelectorAll('[data-export-tab]'));
    const panes = Array.from(exportStudio.querySelectorAll('[data-export-pane]'));

    function selectExport(key, { focus = false } = {}) {
      tabs.forEach((t) => {
        const active = t.dataset.exportTab === key;
        t.setAttribute('aria-selected', String(active));
        t.tabIndex = active ? 0 : -1;
        if (focus && active) t.focus();
      });
      panes.forEach((p) => { p.hidden = p.dataset.exportPane !== key; });
    }

    tabs.forEach((tab, i) => {
      tab.addEventListener('click', () => selectExport(tab.dataset.exportTab));
      tab.addEventListener('keydown', (e) => {
        if (e.key === 'ArrowRight' || e.key === 'ArrowDown') { e.preventDefault(); selectExport(tabs[(i + 1) % tabs.length].dataset.exportTab, { focus: true }); }
        else if (e.key === 'ArrowLeft' || e.key === 'ArrowUp') { e.preventDefault(); selectExport(tabs[(i - 1 + tabs.length) % tabs.length].dataset.exportTab, { focus: true }); }
      });
    });

    /* Subtle 3D tilt & sheen + paper picker on the Literary Quote Card */
    const qCard = exportStudio.querySelector('.quote-card-3d');
    const qSheen = exportStudio.querySelector('.quote-sheen');
    const qPaperDots = Array.from(exportStudio.querySelectorAll('[data-qpaper-pick]'));
    let userPickedQPaper = false;

    function setQPaper(p, manual = false) {
      if (!qCard) return;
      if (manual) userPickedQPaper = true;
      qCard.dataset.qpaper = p;
      qPaperDots.forEach((d) => d.setAttribute('aria-pressed', String(d.dataset.qpaperPick === p)));
    }
    setQPaper(isDarkActive() ? 'night' : 'kami', false);
    window.addEventListener('yuyue:themechange', (e) => {
      if (!userPickedQPaper) setQPaper(e.detail.theme === 'dark' ? 'night' : 'kami', false);
    });
    qPaperDots.forEach((dot) => {
      dot.addEventListener('click', () => setQPaper(dot.dataset.qpaperPick, true));
    });

    if (qCard && !reducedMotion()) {
      qCard.addEventListener('pointermove', (e) => {
        if (!canHoverFine()) return;
        const r = qCard.getBoundingClientRect();
        const nx = (e.clientX - r.left) / r.width;
        const ny = (e.clientY - r.top) / r.height;
        const rx = (0.5 - ny) * 8;
        const ry = (nx - 0.5) * 9;
        qCard.style.transform = `rotateX(${rx.toFixed(2)}deg) rotateY(${ry.toFixed(2)}deg)`;
        if (qSheen) {
          qSheen.style.opacity = '1';
          qSheen.style.background = `radial-gradient(circle at ${(nx * 100).toFixed(0)}% ${(ny * 100).toFixed(0)}%, rgba(255,255,255,0.28), transparent 62%)`;
        }
      });
      qCard.addEventListener('pointerleave', () => {
        qCard.style.transform = 'rotateX(0deg) rotateY(0deg)';
        if (qSheen) qSheen.style.opacity = '0';
      });
    }

    /* 3D Flippable Anki Flashcard */
    const ankiCard = exportStudio.querySelector('#anki-card');
    if (ankiCard) {
      ankiCard.addEventListener('click', () => {
        const flipped = ankiCard.classList.toggle('is-flipped');
        ankiCard.setAttribute('aria-pressed', String(flipped));
      });
    }
  }

  /* ------------------------------------------------------------------------
     8. INTERACTION #5 — Spoiler-Free Reading Companion (The Great Gatsby)
     ------------------------------------------------------------------------ */
  const compBox = document.getElementById('companion-demo');
  if (compBox) {
    const promptBtns = Array.from(compBox.querySelectorAll('[data-comp-q]'));
    const replyEl = compBox.querySelector('[data-comp-reply]');
    const lines = Array.from(compBox.querySelectorAll('[data-comp-line]'));
    let activeStreamTimer = null;

    const ANSWERS = {
      q1: {
        zh: {
          prefix: '从开篇这两句话就能看出，叙述者尼克习惯克制、少下武断评判。他牢记父亲的提醒——不要拿自己拥有的条件去苛责别人',
          cite: '第 2 句', citeLine: '2',
          suffix: '——这也让他成了后面最容易倾听他人秘密的旁观者。'
        },
        'zh-Hant': {
          prefix: '從開篇這兩句話就能看出，敘述者尼克習慣克制、少下武斷評判。他牢記父親的提醒——不要拿自己擁有的條件去苛責別人',
          cite: '第 2 句', citeLine: '2',
          suffix: '——這也讓他成了後面最容易傾聽他人秘密的旁觀者。'
        },
        en: {
          prefix: 'Right from the opening lines, Nick presents himself as restrained and slow to judge. Remembering his father’s warning not to measure others by his own advantages',
          cite: 'Line 2', citeLine: '2',
          suffix: ' explains why people around him so readily confide in him.'
        }
      },
      q2: {
        zh: {
          prefix: '作者用回忆父训的方式轻轻定下整本书的语调：既带着年轻时的谦逊自省',
          cite: '第 1 句', citeLine: '1',
          suffix: '，又暗暗埋下阶层差异与「优越条件」的伏笔，引导你带着克制的眼光走进后面的故事。'
        },
        'zh-Hant': {
          prefix: '作者用回憶父訓的方式輕輕定下整本書的語調：既帶著年輕時的謙遜自省',
          cite: '第 1 句', citeLine: '1',
          suffix: '，又暗暗埋下階層差異與「優越條件」的伏筆，引導你帶著克制的眼光走進後面的故事。'
        },
        en: {
          prefix: 'Opening with a father’s quiet counsel sets the book’s tone immediately—combining reflective humility',
          cite: 'Line 1', citeLine: '1',
          suffix: ' with an early hint about privilege and perspective before the story even begins.'
        }
      },
      q3: {
        zh: {
          prefix: '这部分还在你当前的阅读进度之后。',
          cite: null,
          suffix: '「书伴」默认只读取你已经翻过的章节和划线，不会提前剧透盖茨比的结局。等你读到后半程，再来一起聊吧。'
        },
        'zh-Hant': {
          prefix: '這部分還在你目前的閱讀進度之後。',
          cite: null,
          suffix: '「書伴」預設只讀取你已經翻過的章節和劃線，不會提前劇透蓋茨比的結局。等你讀到後半程，再來一起聊吧。'
        },
        en: {
          prefix: 'That happens beyond your current bookmark.',
          cite: null,
          suffix: ' By default, the Reading Companion only reads up to where you are—so it won’t spoil Gatsby’s fate. Ask again once you get there.'
        }
      }
    };

    function clearHighlights() { lines.forEach((l) => l.classList.remove('is-cited')); }
    function highlightLine(id) {
      clearHighlights();
      const target = compBox.querySelector(`[data-comp-line="${id}"]`);
      if (target) target.classList.add('is-cited');
    }

    function renderAnswer(key, animate = true) {
      if (activeStreamTimer) { window.clearInterval(activeStreamTimer); activeStreamTimer = null; }
      clearHighlights();
      promptBtns.forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.compQ === key)));
      const lang = getLang();
      const data = pick(ANSWERS[key], lang);

      const buildFinalHTML = () => data.cite
        ? `${data.prefix} <button type="button" class="cite-pill" data-jump-line="${data.citeLine}">${data.cite}</button>${data.suffix}`
        : `<strong>${data.prefix}</strong>${data.suffix}`;

      const bindCitation = () => {
        const pill = replyEl.querySelector('[data-jump-line]');
        if (pill) {
          const lineId = pill.dataset.jumpLine;
          pill.addEventListener('click', () => highlightLine(lineId));
          pill.addEventListener('mouseenter', () => highlightLine(lineId));
          highlightLine(lineId);
        }
      };

      if (!animate || reducedMotion()) {
        replyEl.innerHTML = buildFinalHTML();
        bindCitation();
        return;
      }

      const plain = data.prefix + ' ' + data.suffix;
      let i = 0;
      replyEl.textContent = '';
      activeStreamTimer = window.setInterval(() => {
        i += lang === 'en' ? 4 : 2;
        if (i >= plain.length) {
          window.clearInterval(activeStreamTimer);
          activeStreamTimer = null;
          replyEl.innerHTML = buildFinalHTML();
          bindCitation();
        } else {
          replyEl.textContent = plain.slice(0, i);
        }
      }, 18);
    }

    promptBtns.forEach((btn) => btn.addEventListener('click', () => renderAnswer(btn.dataset.compQ, true)));
    window.addEventListener('yuyue:langchange', () => {
      const current = promptBtns.find((b) => b.getAttribute('aria-pressed') === 'true');
      renderAnswer(current ? current.dataset.compQ : 'q1', false);
    });
    renderAnswer('q1', false);
  }

  /* ------------------------------------------------------------------------
     9. Platform Hint, Download Mirror Switch, Copy Code, Changelog Filter
     ------------------------------------------------------------------------ */
  const platformCards = document.querySelectorAll('[data-platform]');
  if (platformCards.length) {
    const ua = navigator.userAgent || '';
    const plat = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || '';
    let detected = '';
    if (/android/i.test(ua)) detected = 'android';
    else if (/iphone|ipad|ipod/i.test(ua) || (/mac/i.test(plat) && navigator.maxTouchPoints > 1)) detected = 'ios';
    else if (/mac/i.test(plat) || /macintosh/i.test(ua)) detected = 'mac';
    else if (/win|linux/i.test(plat) || /windows|linux/i.test(ua)) detected = 'windows';
    if (detected) {
      platformCards.forEach((c) => { if (c.dataset.platform === detected) c.classList.add('is-detected'); });
    }
  }

  const mirrorBtns = Array.from(document.querySelectorAll('[data-set-mirror]'));
  const mirrorLinks = Array.from(document.querySelectorAll('[data-dl-cn][data-dl-gh]'));
  const mirrorSeg = document.querySelector('.dl-mirror-seg');
  const mirrorThumb = mirrorSeg ? mirrorSeg.querySelector('.dl-mirror-thumb') : null;
  if (mirrorBtns.length && mirrorLinks.length) {
    let userPickedMirror = false;

    function syncMirrorThumb({ instant = false } = {}) {
      if (!mirrorSeg || !mirrorThumb) return;
      const active = mirrorBtns.find((b) => b.getAttribute('aria-pressed') === 'true');
      if (!active || active.offsetWidth === 0) return;
      if (instant) mirrorThumb.style.transition = 'none';
      mirrorThumb.style.width = `${active.offsetWidth}px`;
      mirrorThumb.style.transform = `translateX(${active.offsetLeft}px)`;
      mirrorSeg.classList.add('has-thumb');
      if (instant) {
        void mirrorThumb.offsetWidth;
        mirrorThumb.style.transition = '';
      }
    }

    function applyMirror(mirror, { persist = false, instant = false } = {}) {
      const next = mirror === 'github' ? 'github' : 'cn';
      if (persist) {
        userPickedMirror = true;
        try { localStorage.setItem('yuyue-mirror', next); } catch (_) {}
      }
      mirrorBtns.forEach((btn) => {
        btn.setAttribute('aria-pressed', String(btn.dataset.setMirror === next));
      });
      mirrorLinks.forEach((link) => {
        const href = next === 'github' ? link.dataset.dlGh : link.dataset.dlCn;
        if (href) link.setAttribute('href', href);
      });
      requestAnimationFrame(() => syncMirrorThumb({ instant }));
    }

    let savedMirror = null;
    try { savedMirror = localStorage.getItem('yuyue-mirror'); } catch (_) {}
    if (savedMirror === 'cn' || savedMirror === 'github') {
      userPickedMirror = true;
      applyMirror(savedMirror, { instant: true });
    } else {
      applyMirror(getLang() === 'zh' ? 'cn' : 'github', { instant: true });
    }

    mirrorBtns.forEach((btn) => {
      btn.addEventListener('click', () => applyMirror(btn.dataset.setMirror, { persist: true }));
    });
    window.addEventListener('yuyue:langchange', (e) => {
      if (!userPickedMirror) applyMirror(e.detail.lang === 'zh' ? 'cn' : 'github', { instant: true });
      else requestAnimationFrame(() => syncMirrorThumb({ instant: true }));
    });
    window.addEventListener('resize', () => syncMirrorThumb({ instant: true }), { passive: true });
  }

  document.querySelectorAll('[data-copy]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const box = btn.closest('.code-box');
      if (!box) return;
      const pres = Array.from(box.querySelectorAll('pre'));
      const pre = pres.find((p) => window.getComputedStyle(p).display !== 'none') || pres[0];
      if (!pre) return;
      try {
        await navigator.clipboard.writeText(pre.textContent.trim());
        btn.classList.add('is-copied');
        const zh = btn.querySelector('.i18n-zh');
        const zhHant = btn.querySelector('.i18n-zh-hant');
        const en = btn.querySelector('.i18n-en');
        if (zh) zh.textContent = '已复制';
        if (zhHant) zhHant.textContent = '已複製';
        if (en) en.textContent = 'Copied';
        window.setTimeout(() => {
          btn.classList.remove('is-copied');
          if (zh) zh.textContent = '复制';
          if (zhHant) zhHant.textContent = '複製';
          if (en) en.textContent = 'Copy';
        }, 1600);
      } catch (_) {}
    });
  });

  /* ------------------------------------------------------------------------
     Official changelog (changelog/{zh-Hans,zh-Hant,en}.md)
     ------------------------------------------------------------------------ */
  const CHANGELOG_SOURCE_BASES = [
    'https://raw.githubusercontent.com/inokoru/yuyue/main/changelog',
    'https://cdn.jsdelivr.net/gh/inokoru/yuyue@main/changelog',
  ];
  const CHANGELOG_TIMEOUT_MS = 8000;
  const CHANGELOG_PLATFORMS = ['mac', 'ios', 'android', 'windows'];
  const CHANGELOG_PLATFORM_LABELS = { mac: 'Mac', ios: 'iOS', android: 'Android', windows: 'Windows' };

  function escapeChangelogHtml(text) {
    return String(text)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function formatChangelogInline(text) {
    return escapeChangelogHtml(text)
      .replace(/\[([^\]]+)\]\((https?:\/\/[^)]+)\)/g, '<a href="$2" target="_blank" rel="noopener">$1</a>')
      .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
      .replace(/`([^`]+)`/g, '<code>$1</code>');
  }

  function emphasizeChangelogTitle(text) {
    const str = String(text || '');
    if (/\*\*[^*]+\*\*/.test(str)) return formatChangelogInline(str);
    const match = str.match(/^([^:：]+)([:：])([\s\S]*)$/);
    if (!match) return formatChangelogInline(str);
    return `<strong>${formatChangelogInline(match[1].trim())}</strong>${formatChangelogInline(match[2] + match[3])}`;
  }

  function inferChangelogPlatforms(...texts) {
    const text = texts.filter(Boolean).join(' ');
    if (/全端|全平台|各端|四端|all platforms|all four platforms|across platforms|every platform/i.test(text)) {
      return CHANGELOG_PLATFORMS.slice();
    }
    const found = [];
    if (/\bmacOS\b|\bMacintosh\b|\bMac\b/i.test(text)) found.push('mac');
    if (/\biOS\b|\biPadOS\b|\biPhone\b|\biPad\b/i.test(text)) found.push('ios');
    if (/\bAndroid\b/i.test(text)) found.push('android');
    if (/\bWindows\b/i.test(text)) found.push('windows');
    return found.length ? found : CHANGELOG_PLATFORMS.slice();
  }

  function formatChangelogCatLabel(platforms) {
    if (CHANGELOG_PLATFORMS.every((p) => platforms.includes(p))) {
      return '<span class="i18n-zh">全平台</span><span class="i18n-zh-hant">全平台</span><span class="i18n-en">All</span>';
    }
    if (platforms.length === 2 && platforms.includes('ios') && platforms.includes('android')) {
      return 'iOS / Android';
    }
    return platforms.map((p) => CHANGELOG_PLATFORM_LABELS[p] || p).join(' · ');
  }

  function parseStructuredLangChangelog(markdown) {
    const source = String(markdown || '').replace(/^\uFEFF/, '').replace(/\r\n/g, '\n');
    const releases = [];
    let current = null;
    let curSection = null;
    source.split('\n').forEach((line) => {
      const heading = line.match(/^##\s+(?:\[v?([^\]]+)\](?:\([^)]+\))?|v?([^\s]+))\s+(?:-|·|—)\s+(\d{4}-\d{2}-\d{2})\s*$/);
      if (heading) {
        current = { version: (heading[1] || heading[2]).trim(), date: heading[3].trim(), lead: [], items: [] };
        releases.push(current);
        curSection = null;
        return;
      }
      if (!current) return;
      if (line.startsWith('### ')) {
        curSection = line.slice(4).trim();
        return;
      }
      const bullet = line.match(/^- (.+)$/);
      if (bullet && curSection) {
        current.items.push({ section: curSection, text: bullet[1].trim() });
      } else if (!curSection && line.trim() && !line.startsWith('#')) {
        current.lead.push(line.trim());
      }
    });
    return releases.filter((rel) => rel.version && rel.date && rel.items.length);
  }

  function mergeTriLingualChangelog(zhList, zhHantList, enList) {
    const hantByVer = new Map((zhHantList || []).map((r) => [r.version, r]));
    const enByVer = new Map((enList || []).map((r) => [r.version, r]));
    return (zhList || []).map((z) => {
      const t = hantByVer.get(z.version);
      const e = enByVer.get(z.version);
      return {
        version: z.version,
        date: z.date,
        leadZh: z.lead.join(' '),
        leadZhHant: t ? t.lead.join(' ') : z.lead.join(' '),
        leadEn: e ? e.lead.join(' ') : '',
        zh: z.items.map((x) => x.text),
        zhHant: t ? t.items.map((x) => x.text) : [],
        en: e ? e.items.map((x) => x.text) : [],
      };
    });
  }

  function renderChangelogItem(zh, zhHant, en) {
    const platforms = inferChangelogPlatforms(zh, zhHant, en);
    const cat = platforms.join(' ');
    const label = formatChangelogCatLabel(platforms);
    const hantText = zhHant || zh || '';
    return [
      `        <li class="change-item" data-cat="${cat}">`,
      `          <span class="change-cat">${label}</span>`,
      '          <div class="change-text">',
      `            <span class="i18n-zh">${emphasizeChangelogTitle(zh || '')}</span>`,
      `            <span class="i18n-zh-hant">${emphasizeChangelogTitle(hantText)}</span>`,
      `            <span class="i18n-en">${emphasizeChangelogTitle(en || '')}</span>`,
      '          </div>',
      '        </li>',
    ].join('\n');
  }

  function renderChangelogReleases(releases) {
    return releases.map((rel, index) => {
      const zhHantList = rel.zhHant || [];
      const count = Math.max(rel.zh.length, zhHantList.length, rel.en.length);
      const items = [];
      for (let i = 0; i < count; i += 1) {
        items.push(renderChangelogItem(rel.zh[i] || '', zhHantList[i] || '', rel.en[i] || ''));
      }
      const latest = index === 0
        ? '\n          <span class="release-latest"><span class="i18n-zh">最新</span><span class="i18n-zh-hant">最新</span><span class="i18n-en">Latest</span></span>'
        : '';
      const leadHtml = rel.leadZh || rel.leadEn
        ? [
            '      <p class="release-lead" style="margin:0 0 14px;color:var(--t2);line-height:1.7">',
            `        <span class="i18n-zh">${formatChangelogInline(rel.leadZh || '')}</span>`,
            `        <span class="i18n-zh-hant">${formatChangelogInline(rel.leadZhHant || rel.leadZh || '')}</span>`,
            `        <span class="i18n-en">${formatChangelogInline(rel.leadEn || rel.leadZh || '')}</span>`,
            '      </p>',
          ].join('\n')
        : '';
      return [
        '    <section class="doc" data-release style="padding-bottom:24px">',
        '      <div class="release-meta">',
        '        <span class="release-ver">',
        `          <span>${escapeChangelogHtml(rel.version)}</span>${latest}`,
        '        </span>',
        `        <span class="release-date">${escapeChangelogHtml(rel.date)}</span>`,
        '      </div>',
        leadHtml,
        '      <ul class="change-list">',
        items.join('\n'),
        '      </ul>',
        '    </section>',
      ].filter(Boolean).join('\n');
    }).join('\n\n');
  }

  function getChangelogHost() {
    return document.querySelector('[data-changelog-list]');
  }

  function clearChangelogReleases() {
    document.querySelectorAll('section[data-release]').forEach((sec) => sec.remove());
  }

  function ensureChangelogHost() {
    const existing = getChangelogHost();
    if (existing) return existing;
    const first = document.querySelector('section[data-release]');
    if (!first || !first.parentNode) return null;
    const host = document.createElement('div');
    host.setAttribute('data-changelog-list', '');
    first.parentNode.insertBefore(host, first);
    return host;
  }

  function changelogStatusCopy(kind) {
    if (kind === 'loading') {
      return '<span class="i18n-zh">正在加载更新记录…</span><span class="i18n-zh-hant">正在載入更新記錄…</span><span class="i18n-en">Loading updates…</span>';
    }
    return '<span class="i18n-zh">暂时无法加载更新记录，请稍后再试。</span><span class="i18n-zh-hant">暫時無法載入更新記錄，請稍後再試。</span><span class="i18n-en">Updates couldn’t be loaded right now. Please try again later.</span>';
  }

  function showChangelogStatus(kind) {
    const host = ensureChangelogHost();
    if (!host) return;
    clearChangelogReleases();
    let status = host.querySelector('[data-changelog-status]');
    if (!status) {
      status = document.createElement('p');
      status.className = 'changelog-status';
      status.setAttribute('data-changelog-status', '');
      status.setAttribute('aria-live', 'polite');
      host.appendChild(status);
    }
    status.hidden = false;
    status.setAttribute('data-changelog-state', kind);
    status.innerHTML = changelogStatusCopy(kind);
  }

  function setChangelogReleases(html) {
    const host = ensureChangelogHost();
    if (!host || !html) return false;
    clearChangelogReleases();
    const status = host.querySelector('[data-changelog-status]');
    if (status) status.remove();
    host.insertAdjacentHTML('beforeend', html);
    return true;
  }

  function clearDownloadReleasePill() {
    const ver = document.querySelector('.dl-release-ver');
    const date = document.querySelector('.dl-release-date');
    const dot = document.querySelector('.dl-release-dot');
    if (ver) ver.textContent = '';
    if (date) date.textContent = '';
    if (dot) dot.hidden = true;
  }

  function updateDownloadReleasePill(release) {
    if (!release) {
      clearDownloadReleasePill();
      return;
    }
    const ver = document.querySelector('.dl-release-ver');
    const date = document.querySelector('.dl-release-date');
    const dot = document.querySelector('.dl-release-dot');
    const raw = String(release.version || '').replace(/^v/i, '');
    if (ver) ver.textContent = raw ? `v${raw}` : '';
    if (date) date.textContent = release.date || '';
    if (dot) dot.hidden = !(raw && release.date);
  }

  let changelogFilterCat = 'all';
  let changelogFilterBound = false;

  function applyChangelogFilter(cat) {
    const filterBtns = Array.from(document.querySelectorAll('[data-filter]'));
    const changeItems = Array.from(document.querySelectorAll('[data-cat]'));
    const releaseSections = Array.from(document.querySelectorAll('[data-release]'));
    const emptyFilters = Array.from(document.querySelectorAll('[data-empty-filter]'));
    if (!filterBtns.length) return;
    if (cat) changelogFilterCat = cat;
    const active = changelogFilterCat;
    filterBtns.forEach((btn) => {
      btn.setAttribute('aria-pressed', String(btn.dataset.filter === active));
    });
    changeItems.forEach((item) => {
      const cats = (item.dataset.cat || '').split(/\s+/).filter(Boolean);
      item.hidden = active !== 'all' && !cats.includes(active);
    });
    let visibleReleases = 0;
    releaseSections.forEach((sec) => {
      const items = Array.from(sec.querySelectorAll('[data-cat]'));
      sec.hidden = items.length > 0 && items.every((it) => it.hidden);
      if (!sec.hidden) visibleReleases += 1;
    });
    emptyFilters.forEach((el) => {
      el.hidden = !(visibleReleases === 0 && el.dataset.emptyFilter === active);
    });
  }

  function initChangelogFilter() {
    const filterBtns = Array.from(document.querySelectorAll('[data-filter]'));
    if (!filterBtns.length) return;
    if (!changelogFilterBound) {
      changelogFilterBound = true;
      filterBtns.forEach((btn) => {
        btn.addEventListener('click', () => applyChangelogFilter(btn.dataset.filter));
      });
    }
    const pressed = filterBtns.find((btn) => btn.getAttribute('aria-pressed') === 'true');
    applyChangelogFilter((pressed && pressed.dataset.filter) || changelogFilterCat || 'all');
  }

  async function fetchChangelogText(url) {
    const ctrl = new AbortController();
    const timer = window.setTimeout(() => ctrl.abort(), CHANGELOG_TIMEOUT_MS);
    try {
      const res = await fetch(url, { signal: ctrl.signal, cache: 'no-cache' });
      if (!res.ok) throw new Error('changelog fetch failed');
      const text = await res.text();
      if (!text || !/^##\s+/m.test(text)) {
        throw new Error('changelog empty');
      }
      return text;
    } finally {
      window.clearTimeout(timer);
    }
  }

  async function fetchChangelogBundle(base) {
    const [zhText, hantText, enText] = await Promise.all([
      fetchChangelogText(`${base}/zh-Hans.md`),
      fetchChangelogText(`${base}/zh-Hant.md`).catch(() => ''),
      fetchChangelogText(`${base}/en.md`).catch(() => ''),
    ]);
    return mergeTriLingualChangelog(
      parseStructuredLangChangelog(zhText),
      hantText ? parseStructuredLangChangelog(hantText) : [],
      enText ? parseStructuredLangChangelog(enText) : [],
    );
  }

  async function loadOfficialChangelog() {
    const hasPill = Boolean(document.querySelector('.dl-release-ver, .dl-release-date'));
    const listHost = ensureChangelogHost();
    if (!listHost && !hasPill) return false;

    if (listHost) showChangelogStatus('loading');
    if (hasPill) clearDownloadReleasePill();

    try {
      let releases = [];
      for (let i = 0; i < CHANGELOG_SOURCE_BASES.length; i += 1) {
        try {
          releases = await fetchChangelogBundle(CHANGELOG_SOURCE_BASES[i]);
          if (releases.length) break;
        } catch (_) {}
      }
      if (!releases.length) {
        if (listHost) showChangelogStatus('failure');
        if (hasPill) clearDownloadReleasePill();
        return false;
      }
      if (listHost) {
        const html = renderChangelogReleases(releases);
        if (!html || !setChangelogReleases(html)) {
          showChangelogStatus('failure');
          if (hasPill) clearDownloadReleasePill();
          return false;
        }
        applyChangelogFilter(changelogFilterCat);
      }
      if (hasPill) updateDownloadReleasePill(releases[0]);
      return true;
    } catch (_) {
      if (listHost) showChangelogStatus('failure');
      if (hasPill) clearDownloadReleasePill();
      return false;
    }
  }

  initChangelogFilter();
  loadOfficialChangelog().catch(() => {});
})();
