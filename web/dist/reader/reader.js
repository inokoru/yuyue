"use strict";
(() => {
  var __defProp = Object.defineProperty;
  var __defProps = Object.defineProperties;
  var __getOwnPropDescs = Object.getOwnPropertyDescriptors;
  var __getOwnPropSymbols = Object.getOwnPropertySymbols;
  var __hasOwnProp = Object.prototype.hasOwnProperty;
  var __propIsEnum = Object.prototype.propertyIsEnumerable;
  var __defNormalProp = (obj, key, value) => key in obj ? __defProp(obj, key, { enumerable: true, configurable: true, writable: true, value }) : obj[key] = value;
  var __spreadValues = (a, b) => {
    for (var prop in b || (b = {}))
      if (__hasOwnProp.call(b, prop))
        __defNormalProp(a, prop, b[prop]);
    if (__getOwnPropSymbols)
      for (var prop of __getOwnPropSymbols(b)) {
        if (__propIsEnum.call(b, prop))
          __defNormalProp(a, prop, b[prop]);
      }
    return a;
  };
  var __spreadProps = (a, b) => __defProps(a, __getOwnPropDescs(b));

  // src/bridge.ts
  function post(msg) {
    if (previewDocument) return;
    const w = window;
    try {
      const apple = w.webkit && w.webkit.messageHandlers && w.webkit.messageHandlers.yy;
      if (apple) {
        apple.postMessage(msg);
        return;
      }
      if (w.yyNative && typeof w.yyNative.postMessage === "function") {
        w.yyNative.postMessage(JSON.stringify(msg));
        return;
      }
      const webview = w.chrome && w.chrome.webview;
      if (webview && typeof webview.postMessage === "function") {
        webview.postMessage(msg);
        return;
      }
    } catch (e) {
    }
    (w.yyOutbox || (w.yyOutbox = [])).push(msg);
    if (window.parent !== window) {
      try {
        window.parent.postMessage({ yy: msg }, "*");
      } catch (e) {
      }
    }
  }
  var previewDocument = window.parent !== window && new URLSearchParams(location.search).has("yy-preview");
  function log(level, message) {
    post({ type: "log", level, message });
  }

  // src/continuous.ts
  var chapter = null;
  var previous = null;
  var next = null;
  var crossing = false;
  var crossingReset = 0;
  var touching = false;
  var touchGlide = false;
  var lastScrollAt = 0;
  var touchCheckTimer = 0;
  var bridgeSettings = {};
  var isPreview = window.parent !== window && new URLSearchParams(location.search).has("yy-preview");
  if (!isPreview) {
    window.addEventListener(
      "touchstart",
      () => {
        touching = true;
        if (touchCheckTimer) {
          clearTimeout(touchCheckTimer);
          touchCheckTimer = 0;
        }
      },
      { passive: true }
    );
    window.addEventListener(
      "touchmove",
      () => {
        if (touching) touchGlide = true;
      },
      { passive: true }
    );
    const endTouch = () => {
      touching = false;
      if (!touchGlide) return;
      if (touchCheckTimer) clearTimeout(touchCheckTimer);
      const delay = performance.now() - lastScrollAt > 40 ? 16 : 90;
      touchCheckTimer = window.setTimeout(() => {
        touchCheckTimer = 0;
        if (!touching && performance.now() - lastScrollAt >= 60) {
          touchGlide = false;
          onScroll();
        }
      }, delay);
    };
    window.addEventListener("touchend", endTouch, { passive: true });
    window.addEventListener("touchcancel", endTouch, { passive: true });
  }
  function normalizePaths(spec) {
    if (typeof spec === "string") return spec ? [spec] : [];
    if (Array.isArray(spec)) return spec.filter((p) => typeof p === "string" && p.length > 0);
    return [];
  }
  function samePaths(a, b) {
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
    return true;
  }
  function viewportWidth() {
    return Math.max(1, Math.floor(window.innerWidth));
  }
  function viewportHeight() {
    return Math.max(1, Math.floor(window.innerHeight));
  }
  function syncViewportVars(doc) {
    const root3 = doc.documentElement;
    const pw = viewportWidth() + "px";
    const ph = viewportHeight() + "px";
    if (root3.style.getPropertyValue("--yy-pw") !== pw) root3.style.setProperty("--yy-pw", pw);
    if (root3.style.getPropertyValue("--yy-ph") !== ph) root3.style.setProperty("--yy-ph", ph);
  }
  function waitPreviewFonts(doc, done) {
    const fonts2 = doc == null ? void 0 : doc.fonts;
    if (!fonts2 || !fonts2.ready) {
      done();
      return;
    }
    let finished = false;
    const finish = () => {
      if (finished) return;
      finished = true;
      done();
    };
    fonts2.ready.then(finish, finish);
    const t0 = Date.now();
    const poll = () => {
      if (finished) return;
      if (fonts2.status === "loaded" || Date.now() - t0 >= 1500) finish();
      else window.setTimeout(poll, 20);
    };
    window.setTimeout(poll, 0);
  }
  function syncSlice(slice) {
    if (!slice.loaded) return;
    const win = slice.frame.contentWindow;
    if (!(win == null ? void 0 : win.yy)) return;
    syncViewportVars(win.document);
    win.yy.applySettings(__spreadProps(__spreadValues({}, bridgeSettings), { mode: "scrolled" }));
  }
  function revealReady(strip) {
    for (const slice of strip.slices) {
      if (!slice.fontsDone) break;
      slice.frame.setAttribute("data-yy-shown", "1");
    }
  }
  function destroySlice(slice) {
    var _a;
    (_a = slice.observer) == null ? void 0 : _a.disconnect();
    slice.observer = null;
    slice.wrap.remove();
  }
  function destroyStrip(strip) {
    if (!strip) return;
    for (const slice of strip.slices) destroySlice(slice);
    strip.slices = [];
    strip.box.remove();
  }
  function mountSlice(strip, index, initialHeightPx) {
    const path = strip.paths[index];
    if (!path) return;
    const wrap = document.createElement("div");
    wrap.className = "yy-continuous-slice";
    wrap.style.height = initialHeightPx != null ? Math.max(0, initialHeightPx) + "px" : "100%";
    const frame = document.createElement("iframe");
    frame.tabIndex = -1;
    frame.src = path;
    wrap.append(frame);
    if (strip.tail) strip.box.prepend(wrap);
    else strip.box.append(wrap);
    const slice = { path, wrap, frame, loaded: false, fontsDone: false, observer: null };
    strip.slices.push(slice);
    frame.addEventListener("load", () => {
      var _a, _b;
      if (!slice.wrap.isConnected) return;
      slice.loaded = !!((_a = frame.contentWindow) == null ? void 0 : _a.yy);
      syncSlice(slice);
      if (slice.loaded && ((_b = frame.contentDocument) == null ? void 0 : _b.body)) {
        const observer = new ResizeObserver(() => layoutStrip(strip));
        observer.observe(frame.contentDocument.body);
        slice.observer = observer;
      }
      layoutStrip(strip);
      waitPreviewFonts(frame.contentDocument, () => {
        if (!slice.wrap.isConnected) return;
        slice.fontsDone = true;
        layoutStrip(strip);
        revealReady(strip);
      });
    });
  }
  function createStrip(paths, tail) {
    const box = document.createElement("div");
    box.className = tail ? "yy-continuous-preview yy-continuous-preview-prev" : "yy-continuous-preview";
    box.setAttribute("aria-hidden", "true");
    const strip = { tail, paths: paths.slice(), box, slices: [] };
    mountSlice(strip, 0);
    return strip;
  }
  function layoutStrip(strip) {
    if (!strip || !strip.box.isConnected) return;
    const H = viewportHeight();
    let used = 0;
    let keep = strip.slices.length;
    let waiting = false;
    for (let i = 0; i < strip.slices.length; i++) {
      const slice = strip.slices[i];
      const rem = Math.max(0, H - used);
      if (rem <= 0) {
        keep = i;
        break;
      }
      if (!slice.loaded) {
        slice.wrap.style.height = rem + "px";
        used = H;
        keep = i + 1;
        waiting = true;
        break;
      }
      const win = slice.frame.contentWindow;
      if (!(win == null ? void 0 : win.document.body)) continue;
      syncViewportVars(win.document);
      const body = win.document.body;
      const h = Math.max(0, body.getBoundingClientRect().height);
      const sliceH = Math.min(rem, Math.ceil(h));
      slice.wrap.style.height = sliceH + "px";
      if (strip.tail) {
        win.scrollTo(0, h);
        const bottom = body.getBoundingClientRect().bottom;
        slice.frame.style.transform = "translateY(" + (sliceH - bottom) + "px)";
      } else {
        slice.frame.style.transform = "";
        if (win.scrollY !== 0) win.scrollTo(0, 0);
      }
      used += sliceH;
    }
    while (strip.slices.length > keep) {
      const extra = strip.slices.pop();
      if (extra) destroySlice(extra);
    }
    if (!waiting && used < H - 1 && strip.slices.length < strip.paths.length) {
      mountSlice(strip, strip.slices.length, H - used);
    }
  }
  function applySettings(settings) {
    bridgeSettings = __spreadValues(__spreadValues({}, bridgeSettings), settings);
    for (const strip of [previous, next]) {
      if (!strip) continue;
      for (const slice of strip.slices) syncSlice(slice);
      layoutStrip(strip);
    }
  }
  function configure(content5, prevSpec, nextSpec) {
    var _a, _b, _c, _d;
    const prevPaths = normalizePaths(prevSpec);
    const nextPaths = normalizePaths(nextSpec);
    if (isPreview || samePaths(prevPaths, (_a = previous == null ? void 0 : previous.paths) != null ? _a : []) && samePaths(nextPaths, (_b = next == null ? void 0 : next.paths) != null ? _b : [])) {
      return false;
    }
    const offset = window.scrollY - start();
    const oldPrevious = previous;
    const oldNext = next;
    if (!samePaths(prevPaths, (_c = previous == null ? void 0 : previous.paths) != null ? _c : [])) {
      destroyStrip(previous);
      previous = prevPaths.length ? createStrip(prevPaths, true) : null;
    }
    if (!samePaths(nextPaths, (_d = next == null ? void 0 : next.paths) != null ? _d : [])) {
      destroyStrip(next);
      next = nextPaths.length ? createStrip(nextPaths, false) : null;
    }
    crossing = false;
    if (crossingReset) {
      clearTimeout(crossingReset);
      crossingReset = 0;
    }
    if (previous || next) {
      if (!chapter) {
        chapter = document.createElement("div");
        chapter.id = "yy-continuous-chapter";
        content5.before(chapter);
        chapter.append(content5);
      }
      if (previous && previous !== oldPrevious) chapter.before(previous.box);
      if (next && next !== oldNext) chapter.after(next.box);
      document.documentElement.setAttribute("data-yy-continuous", "");
      chapter.classList.toggle("yy-continuous-last", next === null);
    } else if (chapter) {
      chapter.before(content5);
      chapter.remove();
      chapter = null;
      document.documentElement.removeAttribute("data-yy-continuous");
    }
    window.scrollTo(0, start() + offset);
    layoutStrip(previous);
    layoutStrip(next);
    return true;
  }
  function onResize() {
    layoutStrip(previous);
    layoutStrip(next);
  }
  function start() {
    return chapter ? chapter.offsetTop : 0;
  }
  function end() {
    var _a, _b;
    return chapter ? start() + chapter.offsetHeight : (_b = (_a = document.scrollingElement) == null ? void 0 : _a.scrollHeight) != null ? _b : 0;
  }
  function join(edge, offset, allowOverflow = false) {
    crossing = true;
    touching = false;
    touchGlide = false;
    if (crossingReset) {
      clearTimeout(crossingReset);
      crossingReset = 0;
    }
    if (touchCheckTimer) {
      clearTimeout(touchCheckTimer);
      touchCheckTimer = 0;
    }
    const s = start();
    const e = end();
    const carry = Math.max(0, offset);
    let target;
    let overflow = 0;
    if (edge === "start") {
      if (next && allowOverflow && e > s && s + carry > e - 2) {
        target = Math.max(s, e - 2);
        overflow = Math.round(s + carry - e);
      } else {
        target = next ? Math.min(Math.max(s, e - 2), s + carry) : s + carry;
      }
    } else {
      const wanted = e - Math.max(next ? 2 : 0, carry);
      if (previous && allowOverflow && e > s && wanted < s) {
        target = Math.max(0, wanted);
        overflow = Math.round(s - target);
      } else {
        target = Math.max(s, wanted);
      }
    }
    window.scrollTo(0, target);
    requestAnimationFrame(() => {
      crossing = false;
    });
    return overflow;
  }
  function onSettle() {
    if (touching) return;
    if (touchGlide) {
      touchGlide = false;
      onScroll();
    }
  }
  function onScroll() {
    var _a, _b;
    if (!chapter || crossing) return;
    lastScrollAt = performance.now();
    const y = window.scrollY;
    const maxY2 = ((_b = (_a = document.scrollingElement) == null ? void 0 : _a.scrollHeight) != null ? _b : 0) - window.innerHeight;
    const forwardEdge = next && maxY2 > start() ? Math.min(end(), maxY2) : end();
    const forward = !!next && y >= forwardEdge - 1;
    const backward = !!previous && y < start() - 1 && (!(touching || touchGlide) || y <= 1);
    if (!forward && !backward) return;
    crossing = true;
    if (crossingReset) clearTimeout(crossingReset);
    crossingReset = window.setTimeout(() => {
      crossing = false;
      crossingReset = 0;
    }, 350);
    post({
      type: "continuousEdge",
      deltaY: forward ? 1 : -1,
      offset: Math.max(0, Math.round(forward ? y - forwardEdge : start() - y))
    });
  }

  // src/layout.ts
  var state = {
    W: 0,
    H: 0,
    pageCount: 1,
    sentenceCount: 0,
    sentencePages: [],
    pageFirstSentence: []
  };
  var root;
  var content;
  var pagesEl;
  var frags = [];
  var fragS = [];
  var bySentence = [];
  var stripSentences = [];
  function initLayout(c) {
    root = document.documentElement;
    content = c;
    reindex();
    pagesEl = document.createElement("yy-pages");
    pagesEl.setAttribute("aria-hidden", "true");
    root.appendChild(pagesEl);
  }
  function reindex() {
    invalidateViewportSentences();
    const c = content;
    frags = Array.prototype.slice.call(c.querySelectorAll(".s"));
    fragS = frags.map((f) => parseInt(f.getAttribute("data-s") || "", 10));
    let max = -1;
    for (const s of fragS) if (s > max) max = s;
    state.sentenceCount = max + 1;
    bySentence = [];
    for (let i = 0; i <= max; i++) bySentence.push([]);
    frags.forEach((f, i) => {
      const s = fragS[i];
      if (s >= 0) bySentence[s].push(f);
    });
    allChars = null;
  }
  function mode() {
    return root.getAttribute("data-yy-mode") === "scrolled" ? "scrolled" : "paginated";
  }
  function paging() {
    return root.getAttribute("data-yy-paging") === "snap" ? "snap" : "native";
  }
  function fragmentsOf(s) {
    return bySentence[s] || [];
  }
  function sentenceOf(el2) {
    const f = el2 && el2.closest ? el2.closest(".s") : null;
    if (!f || !content.contains(f)) return null;
    const s = parseInt(f.getAttribute("data-s") || "", 10);
    return s >= 0 ? s : null;
  }
  function cssPx(name, fallback) {
    const v = parseFloat(getComputedStyle(root).getPropertyValue(name));
    return isFinite(v) ? v : fallback;
  }
  function margin() {
    return cssPx("--yy-margin", 24);
  }
  function topInset() {
    return cssPx("--yy-top", 56);
  }
  var scroller = () => document.scrollingElement || document.documentElement;
  function setVar(name, value) {
    if (root.style.getPropertyValue(name) !== value) root.style.setProperty(name, value);
  }
  function setMarkers(n, W) {
    while (pagesEl.childNodes.length > n) pagesEl.removeChild(pagesEl.lastChild);
    while (pagesEl.childNodes.length < n) pagesEl.appendChild(document.createElement("yy-page"));
    for (let p = 0; p < n; p++) {
      const left = p * W + "px";
      const el2 = pagesEl.childNodes[p];
      if (el2.style.left !== left) el2.style.left = left;
    }
  }
  function fitPictures() {
    const prevOpen = content.querySelectorAll(".yy-open-pic");
    for (let i = 0; i < prevOpen.length; i++) prevOpen[i].classList.remove("yy-open-pic");
    root.style.removeProperty("--yy-open-imgh");
    if (content.getAttribute("data-kind") === "image") {
      root.style.removeProperty("--yy-imgh");
      const colh2 = parseFloat(getComputedStyle(content).minHeight);
      const over = content.offsetHeight - colh2;
      if (!(colh2 > 0) || over <= 0.5) return;
      let tallest = 0;
      let sum = 0;
      const pics = content.querySelectorAll("img, svg, video");
      for (let i = 0; i < pics.length; i++) {
        const h = pics[i].getBoundingClientRect().height;
        tallest = Math.max(tallest, h);
        sum += h;
      }
      if (!sum) return;
      const scale = Math.max(0.3, (sum - over) / sum);
      root.style.setProperty("--yy-imgh", Math.floor(tallest * scale) + "px");
      return;
    }
    const header = content.querySelector(".yy-meta") || content.querySelector(".yy-t");
    if (!header) return;
    const pic = content.querySelector("img, svg");
    if (!pic || !(header.compareDocumentPosition(pic) & Node.DOCUMENT_POSITION_FOLLOWING)) return;
    const between = document.createRange();
    between.setStartAfter(header);
    between.setEndBefore(pic);
    if (between.toString().replace(/\s+/g, "").length > 40) return;
    const hr = header.getBoundingClientRect();
    const pr = pic.getBoundingClientRect();
    if (!(pr.height > 0) || !(state.W > 0)) return;
    const x = window.pageXOffset;
    const headerPage = Math.floor((hr.left + x + hr.width / 2) / state.W);
    const picPage = Math.floor((pr.left + x + pr.width / 2) / state.W);
    if (headerPage !== 0 || picPage <= 0) return;
    const top = topInset();
    const colh = state.H - top - cssPx("--yy-bottom", 88);
    const headerMb = parseFloat(getComputedStyle(header).marginBottom) || 0;
    const fig = pic.closest("figure");
    const container = fig || pic.parentElement;
    const containerCs = container && container !== content ? getComputedStyle(container) : null;
    const containerMt = containerCs ? parseFloat(containerCs.marginTop) || 0 : 0;
    const containerMb = containerCs ? parseFloat(containerCs.marginBottom) || 0 : 0;
    const containerPadV = containerCs ? (parseFloat(containerCs.paddingTop) || 0) + (parseFloat(containerCs.paddingBottom) || 0) : 0;
    const gapBetween = Math.max(headerMb, containerMt);
    const headerBottom = hr.bottom - top + gapBetween + containerPadV + containerMb;
    const cap = fig ? fig.querySelector("figcaption") : null;
    const capH = cap ? cap.getBoundingClientRect().height + 12 : 0;
    const avail = Math.floor(colh - headerBottom - capH - 12);
    if (avail >= Math.max(160, Math.floor(colh * 0.38))) {
      pic.classList.add("yy-open-pic");
      root.style.setProperty("--yy-open-imgh", avail + "px");
    }
  }
  function fitTables() {
    const wraps = content.querySelectorAll(".yy-md-table-wrap");
    if (!wraps.length) return;
    const paginated = mode() === "paginated";
    const m = margin();
    const cols = Math.max(1, parseInt(getComputedStyle(root).getPropertyValue("--yy-cols"), 10) || 1);
    const colW = paginated ? Math.max(1, state.W / cols - 2 * m) : Math.max(1, state.W - 2 * m);
    const colH = Math.max(120, state.H - topInset() - cssPx("--yy-bottom", 88));
    for (let i = 0; i < wraps.length; i++) {
      const wrap = wraps[i];
      wrap.classList.remove("yy-md-table-x", "yy-md-table-scroll");
      const table = wrap.querySelector("table");
      if (!table) continue;
      const availableW = Math.min(colW, wrap.clientWidth || colW);
      const rows = table.querySelectorAll("tr");
      let needsX = false;
      let totalRowH = 0;
      let hasGiantRow = false;
      for (let r = 0; r < rows.length; r++) {
        const row = rows[r];
        const cells = row.cells;
        let rowW = 0;
        let cellMaxH = row.offsetHeight;
        for (let c = 0; c < cells.length; c++) {
          const cell = cells[c];
          rowW += cell.offsetWidth;
          if (cell.scrollWidth > cell.clientWidth + 1) needsX = true;
          if (cell.scrollHeight > cellMaxH) cellMaxH = cell.scrollHeight;
        }
        if (rowW > availableW + 1) needsX = true;
        totalRowH += cellMaxH;
        if (cellMaxH > colH - 2) hasGiantRow = true;
      }
      if (!paginated) {
        if (needsX) wrap.classList.add("yy-md-table-x");
        continue;
      }
      if (hasGiantRow) {
        if (needsX) wrap.classList.add("yy-md-table-x", "yy-md-table-scroll");
        else wrap.classList.add("yy-md-table-scroll");
      } else if (needsX) {
        if (totalRowH > colH - 2) wrap.classList.add("yy-md-table-x", "yy-md-table-scroll");
        else wrap.classList.add("yy-md-table-x");
      }
    }
  }
  function measure() {
    forgetSteps();
    const W = Math.max(1, Math.floor(window.innerWidth));
    const H = Math.max(1, Math.floor(window.innerHeight));
    state.W = W;
    state.H = H;
    setVar("--yy-pw", W + "px");
    setVar("--yy-ph", H + "px");
    if (mode() === "paginated") {
      fitPictures();
      fitTables();
      pagesEl.style.setProperty("display", "none", "important");
      const raw = scroller().scrollWidth;
      const m = margin();
      let n = Math.max(1, Math.ceil((raw - m - 1) / W));
      pagesEl.style.removeProperty("display");
      setMarkers(n, W);
      const sw = scroller().scrollWidth;
      if (sw > n * W + 1) {
        const n2 = Math.ceil((sw - 1) / W);
        log("warn", "content overflows the last column by " + (sw - n * W) + "px; pageCount " + n + " -> " + n2);
        n = n2;
        setMarkers(n, W);
      }
      state.pageCount = n;
    } else {
      fitTables();
      setMarkers(0, W);
      const sh = end() - start();
      state.pageCount = Math.max(1, Math.ceil((sh - 1) / H));
    }
    computeGeometry();
  }
  function pageMapper() {
    if (mode() === "paginated") {
      const x = window.pageXOffset;
      return (r) => clampPage(Math.floor((r.left + x + r.width / 2) / state.W));
    }
    const y = window.pageYOffset - start();
    return (r) => clampPage(Math.floor((r.top + y + r.height / 2) / state.H));
  }
  function pageOfRect(r) {
    return pageMapper()(r);
  }
  function visibleRects(el2) {
    const out = [];
    const rs = el2.getClientRects();
    for (let k = 0; k < rs.length; k++) if (rs[k].width > 0 || rs[k].height > 0) out.push(rs[k]);
    return out;
  }
  function computeGeometry() {
    const n = state.pageCount;
    const sp = [];
    const pf = [];
    const pageFor = pageMapper();
    const horizontal = mode() === "paginated";
    const offset = horizontal ? window.pageXOffset : window.pageYOffset - start();
    const pitch = horizontal ? state.W : state.H;
    stripSentences = Array.from({ length: n }, () => ({ first: state.sentenceCount, last: -1 }));
    for (let s = 0; s < state.sentenceCount; s++) sp.push(-1);
    for (let p = 0; p < n; p++) pf.push(-1);
    for (let i = 0; i < frags.length; i++) {
      const s = fragS[i];
      if (!(s >= 0)) continue;
      const rs = frags[i].getClientRects();
      for (let k = 0; k < rs.length; k++) {
        const r = rs[k];
        if (r.width === 0 && r.height === 0) continue;
        const p = pageFor(r);
        if (sp[s] < 0) sp[s] = p;
        if (pf[p] < 0 || s < pf[p]) pf[p] = s;
        const start2 = clampPage(Math.floor(((horizontal ? r.left : r.top) + offset) / pitch));
        const end2 = clampPage(Math.floor(((horizontal ? r.right : r.bottom) + offset) / pitch));
        for (let strip = start2; strip <= end2; strip++) {
          const bounds = stripSentences[strip];
          bounds.first = Math.min(bounds.first, s);
          bounds.last = Math.max(bounds.last, s);
        }
      }
    }
    let last = 0;
    for (let s = 0; s < sp.length; s++) {
      if (sp[s] < 0) sp[s] = last;
      else last = sp[s];
    }
    state.sentencePages = sp;
    state.pageFirstSentence = pf;
  }
  function invalidateViewportSentences() {
    stripSentences = [];
  }
  function viewportSentences() {
    if (!stripSentences.length || state.W !== Math.floor(innerWidth) || state.H !== Math.floor(innerHeight)) {
      return { first: 0, last: state.sentenceCount - 1 };
    }
    const horizontal = mode() === "paginated";
    const offset = horizontal ? window.pageXOffset : window.pageYOffset - start();
    const pitch = horizontal ? state.W : state.H;
    const extent = horizontal ? innerWidth : innerHeight;
    const start2 = clampPage(Math.floor(offset / pitch));
    const end2 = clampPage(Math.ceil((offset + extent) / pitch) - 1);
    let first = state.sentenceCount;
    let last = -1;
    for (let strip = start2; strip <= end2; strip++) {
      first = Math.min(first, stripSentences[strip].first);
      last = Math.max(last, stripSentences[strip].last);
    }
    return { first, last };
  }
  var targetPage = null;
  var targetY = null;
  var smoothOK = "scrollBehavior" in document.documentElement.style;
  var clampPage = (p) => p < 0 ? 0 : p >= state.pageCount ? state.pageCount - 1 : p;
  function currentPage() {
    return clampPage(
      mode() === "paginated" ? Math.round(window.pageXOffset / state.W) : Math.floor((window.pageYOffset - start() + 1) / state.H)
    );
  }
  function logicalPage() {
    if (targetPage != null) return targetPage;
    if (targetY != null) return clampPage(Math.floor((targetY - start() + 1) / state.H));
    return currentPage();
  }
  function animating() {
    return targetPage != null || targetY != null;
  }
  function clearTarget() {
    targetPage = null;
    targetY = null;
  }
  var smooth = (animated) => animated && paging() === "snap" && smoothOK;
  function scrollTo(x, y, animated) {
    if (smooth(animated)) window.scrollTo({ left: x, top: y, behavior: "smooth" });
    else window.scrollTo(x, y);
  }
  var maxY = () => Math.max(0, scroller().scrollHeight - state.H);
  function scrollToY(y, animated) {
    y = Math.round(Math.max(0, Math.min(maxY(), y)));
    const moving = smooth(animated) && Math.abs(y - window.pageYOffset) > 0.5;
    scrollTo(0, y, animated);
    targetY = moving ? y : null;
    targetPage = null;
    return y;
  }
  function scrollToPage(p, animated) {
    p = clampPage(Math.floor(p) || 0);
    if (mode() === "paginated") {
      scrollTo(p * state.W, 0, animated);
      targetPage = smooth(animated) && p !== currentPage() ? p : null;
    } else {
      scrollToY(start() + p * state.H, animated);
    }
    return p;
  }
  function nextPage(animated) {
    if (mode() === "scrolled") return scrollStep(1, animated);
    const p = logicalPage();
    if (p >= state.pageCount - 1) return false;
    scrollToPage(p + 1, animated);
    return true;
  }
  function prevPage(animated) {
    if (mode() === "scrolled") return scrollStep(-1, animated);
    const p = logicalPage();
    if (p <= 0) return false;
    scrollToPage(p - 1, animated);
    return true;
  }
  function band() {
    const H = state.H || window.innerHeight;
    const top = topInset();
    const bottom = H - cssPx("--yy-bottom", 88);
    return bottom - top >= H * 0.3 ? { top, bottom } : { top: 0, bottom: H };
  }
  var steps = [];
  function forgetSteps() {
    steps = [];
  }
  function scrollStep(dir, animated) {
    const base2 = targetY != null ? targetY : window.pageYOffset;
    if (dir > 0 ? base2 >= maxY() - 1 : base2 <= 0.5) return false;
    const last = steps.length ? steps[steps.length - 1] : null;
    if (!last || Math.abs(last.to - base2) > 1) steps = [];
    else if (last.dir !== dir) {
      steps.pop();
      scrollToY(last.from, animated);
      return true;
    }
    const b = band();
    const bandH = b.bottom - b.top;
    const off = base2 - window.pageYOffset;
    const q = docChars();
    let y = NaN;
    if (dir > 0) {
      const n = firstIndexWhere(q, (r) => r.bottom - off > b.bottom + 0.5);
      const c = n > 0 ? boxAt(q, Math.min(n, q.total) - 1, -1) : null;
      if (c && c.r.top - off >= b.top - 0.5) y = base2 + c.r.top - off - halfLeading(c.node, c.r) - b.top;
      if (!(y - base2 >= bandH / 3)) y = base2 + Math.max(bandH * 0.875, bandH - 40);
    } else {
      const f = firstIndexWhere(q, (r) => r.top - off >= b.top - 0.5);
      const c = f < q.total ? boxAt(q, f, 1) : null;
      if (c && c.r.bottom - off <= b.bottom + 0.5) {
        const minTop = c.r.bottom - off - bandH;
        const hl = halfLeading(c.node, c.r);
        const g = firstIndexWhere(q, (r) => r.top - off - hl >= minTop - 0.5);
        const d = g < q.total ? boxAt(q, g, 1) : null;
        if (d) y = base2 + d.r.top - off - halfLeading(d.node, d.r) - b.top;
      }
      if (!(base2 - y >= bandH / 3)) y = base2 - Math.max(bandH * 0.875, bandH - 40);
    }
    steps.push({ dir, from: base2, to: scrollToY(y, animated) });
    return true;
  }
  function firstRectOf(el2) {
    let rs = visibleRects(el2);
    if (rs.length) return rs[0];
    const range2 = document.createRange();
    range2.selectNode(el2);
    rs = Array.prototype.slice.call(range2.getClientRects());
    if (rs.length) return rs[0];
    let cur = el2;
    for (let guard = 0; guard < 200 && cur; guard++) {
      cur = nextNode(cur);
      if (cur && cur.nodeType === 1) {
        rs = visibleRects(cur);
        if (rs.length) return rs[0];
      }
    }
    return null;
  }
  function nextNode(n) {
    if (n.firstChild) return n.firstChild;
    while (n) {
      if (n.nextSibling) return n.nextSibling;
      n = n.parentNode;
      if (!n || n === content) return null;
    }
    return null;
  }
  function halfLeading(node, r) {
    const el2 = node.nodeType === 1 ? node : node.parentElement;
    const lh = el2 ? parseFloat(getComputedStyle(el2).lineHeight) : NaN;
    return lh > r.height ? (lh - r.height) / 2 : 0;
  }
  function scrollToRect(r, el2, animated, align) {
    const p = pageOfRect(r);
    if (mode() === "paginated") return scrollToPage(p, animated);
    const y = r.top + window.pageYOffset;
    scrollToY(align === "top" ? y - halfLeading(el2, r) - band().top : y - state.H / 3, animated);
    return p;
  }
  function startOf(s) {
    for (const f of fragmentsOf(s)) {
      const rs = visibleRects(f);
      if (rs.length) return { el: f, r: rs[0] };
    }
    return null;
  }
  function scrollToSentence(s, animated, align = "third") {
    if (mode() === "paginated") {
      const p = state.sentencePages[s];
      return scrollToPage(p == null ? 0 : p, animated);
    }
    const st = startOf(s);
    return st ? scrollToRect(st.r, st.el, animated, align) : currentPage();
  }
  function scrollToAnchor(id, animated, align = "third") {
    const el2 = findAnchorElement(id);
    if (!el2) return -1;
    const r = firstRectOf(el2);
    if (!r) return -1;
    return scrollToRect(r, el2, animated, align);
  }
  function findAnchorElement(id) {
    if (!id) return null;
    let el2 = document.getElementById(id) || document.getElementsByName(id)[0] || null;
    if (!el2 && id.includes("%")) {
      try {
        const decoded = decodeURIComponent(id);
        el2 = document.getElementById(decoded) || document.getElementsByName(decoded)[0] || null;
      } catch (e) {
      }
    }
    return el2;
  }
  function anchorSentence(id) {
    const el2 = findAnchorElement(id);
    if (!el2) return null;
    const direct = sentenceOf(el2);
    if (direct != null) return direct;
    const inner = el2.querySelector(".s");
    return inner ? sentenceOf(inner) : null;
  }
  var skipText = (t) => {
    for (let p = t.parentNode; p && p !== content; p = p.parentNode) {
      const tag = p.nodeName;
      if (tag === "RT" || tag === "RP") return true;
      if (p.classList && (p.classList.contains("yy-noteref") || p.classList.contains("yy-md-task") || p.classList.contains("yy-md-img-fallback") || p.classList.contains("yy-md-net-img"))) {
        return true;
      }
    }
    return false;
  };
  function textNodesOf(els) {
    const out = [];
    for (const el2 of els) {
      const w = document.createTreeWalker(el2, NodeFilter.SHOW_TEXT, null);
      for (let t = w.nextNode(); t; t = w.nextNode()) {
        if (t.data.length && !skipText(t)) out.push(t);
      }
    }
    return out;
  }
  function charsOf(nodes) {
    const starts = [];
    let total2 = 0;
    for (const t of nodes) {
      starts.push(total2);
      total2 += t.data.length;
    }
    return { nodes, starts, total: total2 };
  }
  var allChars = null;
  var docChars = () => allChars || (allChars = charsOf(textNodesOf(frags)));
  function charAt(q, i) {
    let lo = 0;
    let hi = q.nodes.length - 1;
    while (lo < hi) {
      const mid = lo + hi + 1 >> 1;
      if (q.starts[mid] <= i) lo = mid;
      else hi = mid - 1;
    }
    return { node: q.nodes[lo], offset: i - q.starts[lo] };
  }
  var range = () => document.createRange();
  function charRect(node, off) {
    const r = range();
    r.setStart(node, off);
    r.setEnd(node, Math.min(node.data.length, off + 1));
    const rs = r.getClientRects();
    for (let k = 0; k < rs.length; k++) if (rs[k].width > 0 || rs[k].height > 0) return rs[k];
    return null;
  }
  function boxAt(q, i, dir) {
    for (let j = i, k = 0; j >= 0 && j < q.total && k < 24; j += dir, k++) {
      const c = charAt(q, j);
      const r = charRect(c.node, c.offset);
      if (r) return { node: c.node, offset: c.offset, r };
    }
    return null;
  }
  function firstIndexWhere(q, pred) {
    let lo = 0;
    let hi = q.total;
    while (lo < hi) {
      const mid = lo + hi >> 1;
      const b = boxAt(q, mid, 1);
      if (!b || pred(b.r)) hi = mid;
      else lo = mid + 1;
    }
    return lo;
  }
  function pageEntry(p, direction) {
    const q = docChars();
    const pageFor = pageMapper();
    const boundary = firstIndexWhere(q, (r) => pageFor(r) >= (direction > 0 ? p : p + 1));
    const c = boxAt(q, direction > 0 ? boundary : boundary - 1, direction);
    if (!c || pageFor(c.r) !== p) return null;
    const unit = c.node.data.charCodeAt(c.offset);
    if (direction < 0) return { node: c.node, offset: unit >= 56320 && unit <= 57343 ? Math.max(0, c.offset - 1) : c.offset };
    const length = (c.node.data.codePointAt(c.offset) || 0) > 65535 ? 2 : 1;
    return { node: c.node, offset: c.offset + length };
  }
  function firstInBand() {
    const q = docChars();
    if (!q.total) return null;
    const top = band().top;
    const i = firstIndexWhere(q, (r) => r.top + r.height / 2 >= top);
    const c = i < q.total ? boxAt(q, i, 1) || boxAt(q, i, -1) : boxAt(q, q.total - 1, -1);
    if (!c) return null;
    const s = sentenceOf(c.node.parentElement);
    return { node: c.node, offset: c.offset, r: c.r, s: s == null ? -1 : s };
  }
  function captureAnchor(page) {
    if (mode() !== "paginated") {
      const c = firstInBand();
      return c ? anchorOfChar(c) : null;
    }
    const p = page != null ? page : logicalPage();
    const first = state.pageFirstSentence[p];
    for (let s = first == null ? -1 : first; s >= 0 && s < state.sentenceCount; s++) {
      const sp = state.sentencePages[s];
      if (sp > p) break;
      if (sp === p) {
        const a = sentenceAnchor(s);
        if (a) return a;
      }
    }
    return pageTopAnchor(p);
  }
  function sentenceAnchor(s) {
    const q = charsOf(textNodesOf(fragmentsOf(s)));
    const c = q.total ? boxAt(q, 0, 1) : null;
    if (c) return { node: c.node, offset: c.offset, s };
    if (document.documentElement.dataset.yyTrMode === "only") {
      const trs = content.querySelectorAll("yy-tr");
      for (let i = 0; i < trs.length; i++) {
        const tr = trs[i];
        const a = Number(tr.getAttribute("data-yy-first"));
        const b = Number(tr.getAttribute("data-yy-last"));
        if (s >= a && s <= b) return { node: tr, offset: -1, s };
      }
    }
    return null;
  }
  function anchorOfChar(c) {
    const s = sentenceOf(c.node.parentElement);
    return { node: c.node, offset: c.offset, s: s == null ? -1 : s, dy: c.r.top - band().top };
  }
  function pageTopAnchor(pg) {
    if (!state.W) return null;
    const p = Math.max(0, Math.min(state.pageCount - 1, pg == null ? logicalPage() : pg));
    const s = state.pageFirstSentence[p];
    if (s == null || s < 0) {
      const pics = content.querySelectorAll("img, svg, video, figure, table");
      for (let i2 = 0; i2 < pics.length; i2++) {
        const r = visibleRects(pics[i2]);
        if (r.length && pageOfRect(r[0]) === p) return { node: pics[i2], offset: -1, s: -1 };
      }
      return null;
    }
    const q = charsOf(textNodesOf(fragmentsOf(s)));
    const i = firstIndexWhere(q, (r) => pageOfRect(r) >= p);
    const c = i < q.total ? boxAt(q, i, 1) : null;
    return c ? { node: c.node, offset: c.offset, s } : { node: fragmentsOf(s)[0], offset: -1, s };
  }
  function anchorRect(a) {
    if (!a.node.parentNode && a.node !== content) return null;
    if (a.offset >= 0 && a.node.nodeType === 3) {
      const t = a.node;
      for (let o = a.offset; o < Math.min(t.data.length, a.offset + 24); o++) {
        const r = charRect(t, o);
        if (r) return r;
      }
    }
    return a.node.nodeType === 1 ? firstRectOf(a.node) : null;
  }
  function pageOfAnchor(a) {
    const r = anchorRect(a);
    return r ? pageOfRect(r) : -1;
  }
  function restoreAnchor(a) {
    const r = a ? anchorRect(a) : null;
    if (!a || !r) {
      if (a && a.s >= 0) return scrollToSentence(a.s, false, "top");
      return scrollToPage(currentPage(), false);
    }
    if (mode() === "paginated") return scrollToPage(pageOfRect(r), false);
    const y = r.top + window.pageYOffset - band().top;
    scrollToY(a.dy != null ? y - a.dy : y - halfLeading(a.node, r), false);
    return currentPage();
  }
  function firstVisibleSentence() {
    if (mode() === "scrolled") {
      const c = firstInBand();
      if (c) {
        if (c.s < 0) return null;
        const st = startOf(c.s);
        if (st && st.r.top + st.r.height / 2 < band().top && c.s + 1 < state.sentenceCount) {
          const n = startOf(c.s + 1);
          if (n && n.r.top < c.r.bottom && n.r.bottom > c.r.top) return c.s + 1;
        }
        return c.s;
      }
    }
    const s = state.pageFirstSentence[currentPage()];
    return s != null && s >= 0 ? s : null;
  }

  // src/typography.ts
  var INLINE = /^(SPAN|A|EM|I|B|STRONG|RUBY|RB|RT|RP|RTC|SUP|SUB|SMALL|BIG|CODE|KBD|SAMP|VAR|MARK|Q|CITE|ABBR|ACRONYM|DFN|TIME|U|S|STRIKE|DEL|INS|FONT|BDI|BDO|WBR|BR|IMG|SVG|MATH|LABEL|TT|NOBR)$/;
  var HEADING = /^H[1-6]$/;
  var PARA = /^(P|DIV)$/;
  var WRAPPER = /^(DIV|SECTION|ARTICLE|MAIN|BLOCKQUOTE)$/;
  function hasBoxDecoration(cs) {
    const bw = (w, st) => st !== "none" && st !== "hidden" && px(w) > 0.25;
    if (bw(cs.borderLeftWidth, cs.borderLeftStyle) || bw(cs.borderRightWidth, cs.borderRightStyle) || bw(cs.borderTopWidth, cs.borderTopStyle) || bw(cs.borderBottomWidth, cs.borderBottomStyle)) {
      return true;
    }
    const bg = cs.backgroundColor;
    if (bg && bg !== "transparent" && bg !== "rgba(0, 0, 0, 0)") return true;
    return !!cs.backgroundImage && cs.backgroundImage !== "none";
  }
  function isStandalonePictureContainer(el2) {
    if ((el2.textContent || "").trim()) return false;
    let hasPic = false;
    for (let c = el2.firstChild; c; c = c.nextSibling) {
      if (c.nodeType === 3) {
        if (c.data.trim()) return false;
        continue;
      }
      if (c.nodeType !== 1) continue;
      const tag = c.nodeName.toUpperCase();
      if (tag === "IMG" || tag === "SVG" || tag === "PICTURE") {
        hasPic = true;
      } else if (tag === "BR" || tag === "WBR") {
        continue;
      } else {
        return false;
      }
    }
    return hasPic;
  }
  var LEAD_WS = /^[\u0020\t\r\n\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000\u3164\u2800]+/;
  var WIDE_SPACE = /[\u3000\u2003\u3164\u2800]/;
  var NARROW_NBSP = /[\u00a0\u1680\u2000-\u2002\u2004-\u200a\u202f\u205f]/;
  function scanLeadingIndent(el2, cs) {
    if (cs.whiteSpace && cs.whiteSpace.indexOf("pre") === 0) return { em: 0, slices: [] };
    let em = 0;
    const slices = [];
    let done = false;
    const walk = (parent) => {
      for (let n = parent.firstChild; n && !done; n = n.nextSibling) {
        if (n.nodeType === 3) {
          const t = n;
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
          const ce = n;
          const tag = ce.nodeName.toUpperCase();
          if (ce.classList.contains("s") || NON_TEXT_INLINE.test(tag) || ce.classList.contains("yy-noteref") || !INLINE.test(tag)) {
            done = true;
            return;
          }
          walk(ce);
        }
      }
    };
    walk(el2);
    return { em: round(em), slices };
  }
  function wrapLeadingIndent(slices, duplicate) {
    for (const { node, len } of slices) {
      if (!node.parentNode || len <= 0 || len > node.data.length) continue;
      const head = len < node.data.length ? (node.splitText(len), node) : node;
      const span = document.createElement("span");
      span.className = duplicate ? "yy-li yy-li-dup" : "yy-li";
      head.parentNode.insertBefore(span, head);
      span.appendChild(head);
    }
  }
  function indentKey(b) {
    return b.indent > 0 && b.literalIndent > 0 ? round(Math.max(b.indent, b.literalIndent)) : round(b.indent + b.literalIndent);
  }
  function hasDirectText(el2) {
    let n = 0;
    for (let c = el2.firstChild; c; c = c.nextSibling) {
      if (c.nodeType === 3) n += c.data.replace(/\s+/g, "").length;
      else if (c.nodeType === 1 && INLINE.test(c.nodeName.toUpperCase())) {
        n += (c.textContent || "").replace(/\s+/g, "").length;
      }
    }
    return n;
  }
  var OWN_CLASS = /(^|\s)(s|pz-[rl]|hl|wave|yy-[\w-]+)(?=\s|$)/g;
  var NON_TEXT_INLINE = /^(BR|WBR|IMG|SVG|MATH|RT|RP|CODE|KBD|SAMP|TT)$/;
  function isPublisherInline(el2, tag) {
    if (NON_TEXT_INLINE.test(tag) || el2.classList.contains("yy-noteref")) return false;
    if (tag !== "SPAN") return true;
    if (el2.hasAttribute("style")) return true;
    const c = el2.getAttribute("class");
    return !!c && !!c.replace(OWN_CLASS, " ").trim();
  }
  var parseWeight = (v) => {
    const n = parseInt(v, 10);
    return isFinite(n) && n >= 100 && n <= 900 ? n : 400;
  };
  function singleInlineWrapper(el2) {
    let only = null;
    for (let c = el2.firstChild; c; c = c.nextSibling) {
      if (c.nodeType === 3) {
        if (/\S/.test(c.data)) return null;
        continue;
      }
      if (c.nodeType !== 1) continue;
      const ce = c;
      const t = ce.nodeName.toUpperCase();
      if (t === "BR" || t === "WBR" || ce.classList.contains("yy-noteref")) continue;
      if (ce.classList.contains("s")) return null;
      if (only) return null;
      only = ce;
    }
    return only && !NON_TEXT_INLINE.test(only.nodeName.toUpperCase()) ? only : null;
  }
  function blockStyle(el2, cs) {
    const wrap = singleInlineWrapper(el2);
    if (wrap) {
      const wcs = getComputedStyle(wrap);
      return { family: wcs.fontFamily, weight: parseWeight(wcs.fontWeight) };
    }
    return { family: cs.fontFamily, weight: parseWeight(cs.fontWeight) };
  }
  function alignOf(v, rtl) {
    switch (v) {
      case "justify":
        return "justify";
      case "center":
      case "-webkit-center":
        return "center";
      case "right":
      case "-webkit-right":
        return rtl ? "start" : "end";
      case "end":
        return "end";
      case "left":
      case "-webkit-left":
        return rtl ? "end" : "start";
      default:
        return "start";
    }
  }
  var px = (v) => {
    const n = parseFloat(v);
    return isFinite(n) ? n : 0;
  };
  var round = (n) => Math.round(n * 20) / 20;
  function modal(blocks, key) {
    const w = /* @__PURE__ */ new Map();
    for (const b of blocks) {
      const v = key(b);
      const k = String(v);
      const e = w.get(k);
      if (e) e.n += b.len;
      else w.set(k, { v, n: b.len });
    }
    let best;
    w.forEach((e) => {
      if (!best || e.n > best.n) best = e;
    });
    return best && best.v;
  }
  function classify(content5) {
    var _a;
    const root3 = document.documentElement;
    root3.setAttribute("data-yy-raw", "");
    const blocks = [];
    const styled = [];
    const wrappers = [];
    const all = content5.getElementsByTagName("*");
    for (let i = 0; i < all.length; i++) {
      const el2 = all[i];
      const tag = el2.nodeName.toUpperCase();
      if (INLINE.test(tag)) {
        if (isPublisherInline(el2, tag)) styled.push(el2);
        continue;
      }
      if (tag === "YY-PAGES" || el2.classList.contains("yy-meta") || el2.classList.contains("yy-ch-summary")) continue;
      if (el2.closest(".yy-meta, .yy-ch-summary, .yy-footnote, .yy-md-img-fallback, .yy-md-net-img, .yy-md-task")) continue;
      if (PARA.test(tag) && isStandalonePictureContainer(el2)) {
        el2.classList.add("yy-pic");
      }
      const cs = getComputedStyle(el2);
      if (cs.display === "none" || cs.display.indexOf("inline") === 0) continue;
      if (WRAPPER.test(tag) && !el2.closest("pre, table") && !hasBoxDecoration(cs) && (px(cs.marginLeft) > 0.5 || px(cs.marginRight) > 0.5 || px(cs.paddingLeft) > 0.5 || px(cs.paddingRight) > 0.5)) {
        wrappers.push(el2);
      }
      const len = hasDirectText(el2);
      if (!len) continue;
      const size = px(cs.fontSize) || 16;
      const align = alignOf(cs.textAlign, cs.direction === "rtl");
      const lead = PARA.test(tag) && (align === "start" || align === "justify") && !el2.closest("pre, code, kbd, samp, tt") ? scanLeadingIndent(el2, cs) : { em: 0, slices: [] };
      const bs = blockStyle(el2, cs);
      blocks.push({
        el: el2,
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
        boxed: hasBoxDecoration(cs),
        align,
        ls: round((cs.letterSpacing === "normal" ? 0 : px(cs.letterSpacing)) / size),
        color: cs.color
      });
    }
    const blockOf3 = /* @__PURE__ */ new Map();
    for (const b of blocks) blockOf3.set(b.el, b);
    const inlineRuns = [];
    for (const el2 of styled) {
      if (el2.closest("pre, code, kbd, samp, tt, rt, rp, .yy-meta, .yy-ch-summary, .yy-footnote, a.yy-noteref")) continue;
      let p = el2.parentElement;
      while (p && p !== content5 && !blockOf3.has(p)) p = p.parentElement;
      const b = p && blockOf3.get(p);
      if (!b) continue;
      const cs = getComputedStyle(el2);
      if (px(cs.fontSize) > b.size * 1.3 && cs.cssFloat === "none" && cs.display.indexOf("inline") === 0) {
        el2.classList.add("yy-lh1");
      }
      inlineRuns.push({ el: el2, b, family: cs.fontFamily, weight: parseWeight(cs.fontWeight) });
    }
    root3.removeAttribute("data-yy-raw");
    if (!blocks.length) return;
    let body = blocks.filter((b) => PARA.test(b.tag));
    const bodyLen = body.reduce((n, b) => n + b.len, 0);
    const allLen = blocks.reduce((n, b) => n + b.len, 0);
    if (bodyLen < allLen * 0.2) body = blocks.filter((b) => !HEADING.test(b.tag) && b.tag !== "PRE");
    if (!body.length) body = blocks;
    const flow = body.filter((b) => b.align === "start" || b.align === "justify");
    const ref = flow.length ? flow : body;
    const mSize = modal(body, (b) => Math.round(b.size * 2) / 2) || 16;
    const mFamily = modal(body, (b) => b.family);
    const mWeight = modal(body, (b) => b.weight) || 400;
    const mIndent = (_a = modal(ref, indentKey)) != null ? _a : 0;
    const mMargins = modal(ref, (b) => b.mt + "/" + b.mb);
    const mHInset = modal(ref, (b) => b.ml + "/" + b.mr + "/" + b.pl + "/" + b.pr);
    const mLs = modal(body, (b) => b.ls);
    const mColor = modal(body, (b) => b.color);
    for (const w of wrappers) {
      let wrappedLen = 0;
      for (const b of blocks) {
        if (w.contains(b.el)) wrappedLen += b.len;
      }
      if (allLen > 0 && wrappedLen >= allLen * 0.8) {
        w.classList.add("yy-wrap");
      }
    }
    const title = findTitle(content5, blocks);
    for (const b of blocks) {
      const c = b.el.classList;
      if (b.el === title) {
        c.add("yy-t");
        hideLeadingBreaks(b.el);
        if (b.align === "center" || b.align === "end") c.add("yy-a");
        const next2 = b.el.nextElementSibling;
        if (next2 && next2.classList.contains("yy-meta")) {
          c.add("yy-t-m");
          if (c.contains("yy-a")) next2.classList.add("yy-a");
        }
        continue;
      }
      const ratio = b.size / mSize;
      const heading = HEADING.test(b.tag) || c.contains("yy-title");
      if (heading) {
        c.add("yy-h");
        b.el.style.setProperty("--yy-fr", String(Math.round(ratio * 1e3) / 1e3));
      } else if (Math.abs(ratio - 1) < 0.03) {
        c.add("yy-b");
      } else {
        c.add("yy-r");
        b.el.style.setProperty("--yy-fr", String(Math.round(ratio * 1e3) / 1e3));
      }
      if (b.tag !== "PRE") c.add(b.family === mFamily ? "yy-f" : "yy-f-pub");
      if (b.color === mColor) c.add("yy-c");
      if (heading) continue;
      if (b.tag !== "PRE" && b.weight === mWeight) c.add("yy-w");
      if (b.ls === mLs) c.add("yy-l");
      const flowing = b.align === "start" || b.align === "justify";
      if (!flowing) continue;
      if (/^(P|DIV|LI|DD|BLOCKQUOTE)$/.test(b.tag)) c.add("yy-j");
      if (PARA.test(b.tag)) {
        const noMdIndent = document.body.classList.contains("yy-md") && (b.el.classList.contains("yy-md-img-block") || !!b.el.closest("blockquote, li, td, th, pre"));
        const ik = indentKey(b);
        const sameIndent = !noMdIndent && (ik === mIndent || mIndent > 0 && ik > 0 && Math.abs(ik - mIndent) <= 0.35 || b.indent === 0 && mIndent === 0 && b.literalIndent >= 1.5 && b.literalIndent <= 2.5 && b.len >= 20);
        if (sameIndent) {
          c.add("yy-i");
          if (b.leadSlices.length) {
            c.add("yy-i-literal");
            wrapLeadingIndent(b.leadSlices, false);
          }
        } else if (b.indent >= 1 && b.literalIndent >= 1 && b.leadSlices.length) {
          wrapLeadingIndent(b.leadSlices, true);
        }
        if (b.mt + "/" + b.mb === mMargins) c.add("yy-m");
        if (!b.boxed && b.ml + "/" + b.mr + "/" + b.pl + "/" + b.pr === mHInset && (b.ml > 0 || b.mr > 0 || b.pl > 0 || b.pr > 0)) {
          c.add("yy-hm");
        }
      }
    }
    for (const r of inlineRuns) {
      if (r.b.el === title || r.b.tag === "PRE") continue;
      r.el.classList.add(r.family === mFamily ? "yy-f" : "yy-f-pub");
      const tag = r.el.nodeName.toUpperCase();
      if (tag !== "B" && tag !== "STRONG" && !HEADING.test(r.b.tag) && r.weight === mWeight) {
        r.el.classList.add("yy-w");
      }
    }
  }
  function findTitle(content5, blocks) {
    const meta = content5.querySelector(".yy-meta");
    if (meta) {
      const prev = meta.previousElementSibling;
      if (prev) {
        for (const b of blocks) if (b.el === prev || prev.contains(b.el)) return b.el;
      }
    }
    const first = blocks[0];
    if (first && (HEADING.test(first.tag) || first.el.classList.contains("yy-title"))) return first.el;
    return null;
  }
  function hideLeadingBreaks(el2) {
    for (let n = el2.firstChild; n; n = n.nextSibling) {
      if (n.nodeType === 3) {
        if (/\S/.test(n.data)) return;
        continue;
      }
      if (n.nodeType !== 1) continue;
      const e = n;
      if (e.nodeName === "BR") e.classList.add("yy-hide");
      else if ((e.textContent || "").trim() || e.querySelector("img,svg,video")) return;
    }
  }

  // src/marks.ts
  var STYLES = ["yellow", "blue", "pink", "wave", "underline", "dotted"];
  var registry = () => {
    const css = window.CSS;
    return css && css.highlights ? css.highlights : null;
  };
  var Highlight = window.Highlight;
  function skipped(t, frag) {
    for (let p = t.parentNode; p && p !== frag; p = p.parentNode) {
      if (p.nodeName === "RT" || p.nodeName === "RP" || p.classList && (p.classList.contains("yy-noteref") || p.classList.contains("yy-md-task") || p.classList.contains("yy-md-img-fallback") || p.classList.contains("yy-md-net-img"))) {
        return true;
      }
    }
    return false;
  }
  function textNodes(s) {
    const out = [];
    for (const f of fragmentsOf(s)) {
      const w = document.createTreeWalker(f, NodeFilter.SHOW_TEXT, null);
      for (let t = w.nextNode(); t; t = w.nextNode()) if (!skipped(t, f)) out.push(t);
    }
    return out;
  }
  function sentenceText(s) {
    return textNodes(s).map((t) => t.data).join("");
  }
  function domPoint(p) {
    const nodes = textNodes(p.s);
    if (!nodes.length) return null;
    let left = Math.max(0, p.o);
    for (const t of nodes) {
      if (left <= t.data.length) return { node: t, offset: left };
      left -= t.data.length;
    }
    const last = nodes[nodes.length - 1];
    return { node: last, offset: last.data.length };
  }
  function rangeOf(start2, end2) {
    const a = domPoint(start2);
    const b = domPoint(end2);
    if (!a || !b) return null;
    const r = document.createRange();
    try {
      r.setStart(a.node, a.offset);
      r.setEnd(b.node, b.offset);
    } catch (e) {
      return null;
    }
    return r.collapsed ? null : r;
  }
  function textAt(node, offset, forward) {
    if (node.nodeType === 3) return { node, offset };
    const children = node.childNodes;
    let start2;
    if (forward) start2 = offset < children.length ? children[offset] : null;
    else start2 = offset > 0 ? children[offset - 1] : null;
    const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
    if (start2) {
      if (start2.nodeType === 3) return { node: start2, offset: forward ? 0 : start2.data.length };
      w.currentNode = start2;
      if (forward) {
        const t3 = w.nextNode();
        return t3 ? { node: t3, offset: 0 } : null;
      }
      let last = null;
      const inner = document.createTreeWalker(start2, NodeFilter.SHOW_TEXT, null);
      for (let t3 = inner.nextNode(); t3; t3 = inner.nextNode()) last = t3;
      if (last) return { node: last, offset: last.data.length };
      const t2 = w.previousNode();
      return t2 ? { node: t2, offset: t2.data.length } : null;
    }
    w.currentNode = node;
    const t = forward ? w.nextNode() : w.previousNode();
    if (!t) return null;
    return { node: t, offset: forward ? 0 : t.data.length };
  }
  function pointOf(node, offset, forward) {
    let here = textAt(node, offset, forward);
    const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
    while (here) {
      const s = sentenceOf(here.node.parentElement);
      if (s != null) {
        const nodes = textNodes(s);
        const i = nodes.indexOf(here.node);
        if (i >= 0) {
          let o = here.offset;
          for (let k = 0; k < i; k++) o += nodes[k].data.length;
          return { s, o };
        }
      }
      w.currentNode = here.node;
      const t = forward ? w.nextNode() : w.previousNode();
      here = t ? { node: t, offset: forward ? 0 : t.data.length } : null;
    }
    return null;
  }
  var before = (a, b) => a.s < b.s || a.s === b.s && a.o < b.o;
  var notAfter = (a, b) => !before(b, a);
  var samePoint = (a, b) => a.s === b.s && a.o === b.o;
  function textBetween(start2, end2) {
    if (!before(start2, end2)) return "";
    if (start2.s === end2.s) return sentenceText(start2.s).slice(start2.o, end2.o);
    const preOf = (s) => {
      const f = fragmentsOf(s)[0];
      return f ? f.closest("pre") : null;
    };
    const startPre = preOf(start2.s);
    if (startPre && startPre === preOf(end2.s)) {
      const r = rangeOf(start2, end2);
      if (r) return r.toString();
    }
    const blockOf3 = (s) => {
      const f = fragmentsOf(s)[0];
      return f ? f.closest("p, li, div, blockquote, td, th, pre, h1, h2, h3, h4, h5, h6") : null;
    };
    let out = sentenceText(start2.s).slice(start2.o);
    let prevBlock = blockOf3(start2.s);
    let prevPre = startPre;
    for (let s = start2.s + 1; s <= end2.s; s++) {
      const seg = s === end2.s ? sentenceText(s).slice(0, end2.o) : sentenceText(s);
      if (!seg) continue;
      const blk = blockOf3(s);
      const curPre = preOf(s);
      if (curPre && curPre === prevPre) {
        const prevFrags = fragmentsOf(s - 1);
        const curFrags = fragmentsOf(s);
        const lastPrev = prevFrags[prevFrags.length - 1];
        const firstCur = curFrags[0];
        if (lastPrev && firstCur) {
          const gap = document.createRange();
          gap.setStartAfter(lastPrev);
          gap.setEndBefore(firstCur);
          out += gap.toString() || "\n";
        } else if (!out.endsWith("\n")) {
          out += "\n";
        }
      } else if (blk && prevBlock && blk !== prevBlock && out && !out.endsWith("\n")) {
        out += "\n";
      }
      out += seg;
      prevBlock = blk;
      prevPre = curPre;
    }
    return out;
  }
  var marks = [];
  var FILLS = ["yellow", "blue", "pink"];
  function draw() {
    placeFills();
    const reg = registry();
    if (reg && Highlight) {
      const noteRanges = [];
      for (const m of marks) {
        if (!m.note || FILLS.indexOf(m.style) < 0) continue;
        const r = rangeOf(m.start, m.end);
        if (r) noteRanges.push(r);
      }
      for (const k of STYLES) reg.delete("yy-" + k);
      if (noteRanges.length) reg.set("yy-note", new Highlight(...noteRanges));
      else reg.delete("yy-note");
    }
    placeHandles();
  }
  var fillsEl = null;
  var linesEl = null;
  function placeFills() {
    const fillsOut = document.createDocumentFragment();
    const linesOut = document.createDocumentFragment();
    const dx = window.pageXOffset;
    const dy = window.pageYOffset;
    for (const m of marks) {
      const r = rangeOf(m.start, m.end);
      if (!r) continue;
      const boxes = lineBoxes(r);
      if (FILLS.indexOf(m.style) >= 0) {
        for (const b of boxes) {
          const i = document.createElement("i");
          i.className = "yy-" + m.style;
          i.style.cssText = "left:".concat(b.left + dx, "px;top:").concat(b.top + dy, "px;width:").concat(b.right - b.left, "px;height:").concat(b.bottom - b.top, "px");
          fillsOut.appendChild(i);
        }
      } else {
        for (const b of boxes) {
          const i = document.createElement("i");
          i.className = "yy-" + m.style;
          i.style.cssText = "left:".concat(b.left + dx, "px;top:").concat(b.bottom + dy + 0.5, "px;width:").concat(b.right - b.left, "px");
          linesOut.appendChild(i);
        }
        if (m.note && boxes.length) {
          const last = boxes[boxes.length - 1];
          const pip = document.createElement("i");
          pip.className = "yy-note-pip";
          pip.style.cssText = "left:".concat(last.right + dx + 1, "px;top:").concat(last.bottom + dy + 1, "px");
          linesOut.appendChild(pip);
        }
      }
    }
    if (!fillsEl) {
      if (fillsOut.childNodes.length) {
        fillsEl = document.createElement("yy-fills");
        fillsEl.setAttribute("aria-hidden", "true");
        document.documentElement.appendChild(fillsEl);
      }
    }
    if (fillsEl) {
      while (fillsEl.firstChild) fillsEl.removeChild(fillsEl.firstChild);
      fillsEl.appendChild(fillsOut);
    }
    if (!linesEl) {
      if (linesOut.childNodes.length) {
        linesEl = document.createElement("yy-lines");
        linesEl.setAttribute("aria-hidden", "true");
        document.documentElement.appendChild(linesEl);
      }
    }
    if (linesEl) {
      while (linesEl.firstChild) linesEl.removeChild(linesEl.firstChild);
      linesEl.appendChild(linesOut);
    }
  }
  function lineBoxes(r) {
    const rects = [];
    const root3 = r.commonAncestorContainer;
    const w = document.createTreeWalker(root3.nodeType === 3 ? root3.parentNode : root3, NodeFilter.SHOW_TEXT, null);
    const part = document.createRange();
    for (let t = w.nextNode(); t; t = w.nextNode()) {
      if (!r.intersectsNode(t)) continue;
      const p = t.parentNode;
      if (p && (p.nodeName === "RT" || p.nodeName === "RP")) continue;
      part.setStart(t, t === r.startContainer ? r.startOffset : 0);
      part.setEnd(t, t === r.endContainer ? r.endOffset : t.data.length);
      if (part.collapsed) continue;
      const rs = part.getClientRects();
      for (let k = 0; k < rs.length; k++) {
        const b = rs[k];
        if (b.width > 0 && b.height > 0) rects.push({ left: b.left, top: b.top, right: b.right, bottom: b.bottom });
      }
    }
    const lines = [];
    for (const b of rects) {
      const mid = (b.top + b.bottom) / 2;
      const same = lines.filter((l) => mid > l.top && mid < l.bottom && b.left <= l.right + 2 && b.right >= l.left - 2)[0];
      if (same) {
        same.left = Math.min(same.left, b.left);
        same.right = Math.max(same.right, b.right);
        same.top = Math.min(same.top, b.top);
        same.bottom = Math.max(same.bottom, b.bottom);
      } else lines.push({ left: b.left, top: b.top, right: b.right, bottom: b.bottom });
    }
    return lines;
  }
  function redraw() {
    draw();
    if (hits) {
      const { query, current } = hits;
      hits = null;
      setHits(query, current);
    }
    if (sourceSpan != null) setSourceSpan(sourceSpan.start, sourceSpan.end);
    else if (source != null) setSource(source);
  }
  function setMarks(list) {
    marks = (list || []).filter((m) => m && m.start && m.end && STYLES.indexOf(m.style) >= 0);
    if (activeMarkId && !marks.some((m) => m.id === activeMarkId)) activeMarkId = null;
    draw();
  }
  var PAGE_EDGE_WIDTH = 20;
  var PAGE_EDGE_HOLD_MS = 400;
  var activeMarkId = null;
  var handlesEl = null;
  var startHandleEl = null;
  var endHandleEl = null;
  var activeDrag = null;
  var lastDragEndAt = 0;
  var turnForHandle;
  var touchSelection = null;
  function isHandleEvent(target) {
    if (activeDrag) return true;
    if (Date.now() - lastDragEndAt < 180) return true;
    const el2 = target;
    return !!(el2 && el2.closest && el2.closest("yy-handles, yy-handle"));
  }
  function caretRangeAt(x, y) {
    const d = document;
    if (d.caretRangeFromPoint) return d.caretRangeFromPoint(x, y);
    if (d.caretPositionFromPoint) {
      const pos = d.caretPositionFromPoint(x, y);
      if (!pos) return null;
      const r = document.createRange();
      try {
        r.setStart(pos.offsetNode, pos.offset);
        r.collapse(true);
        return r;
      } catch (e) {
        return null;
      }
    }
    return null;
  }
  function pointAtViewport(clientX, clientY) {
    const w = window.innerWidth || 1;
    const h = window.innerHeight || 1;
    const rootStyle = getComputedStyle(document.documentElement);
    const margin2 = parseFloat(rootStyle.getPropertyValue("--yy-margin")) || 24;
    const cols = document.documentElement.getAttribute("data-yy-mode") === "scrolled" ? 1 : Math.max(1, parseInt(rootStyle.getPropertyValue("--yy-cols"), 10) || 1);
    const colW = w / cols;
    const colIdx = Math.max(0, Math.min(cols - 1, Math.floor(clientX / colW)));
    const minX = colIdx * colW + Math.min(margin2, colW / 4);
    const maxX = (colIdx + 1) * colW - Math.min(margin2, colW / 4);
    const probe = (px2, py) => {
      const r = caretRangeAt(px2, py);
      if (!r) return null;
      const n = r.startContainer;
      if (n.nodeType === 3 && sentenceOf(n.parentElement) != null) {
        return pointOf(n, r.startOffset, true);
      }
      return null;
    };
    const cx = Math.max(4, Math.min(w - 4, clientX));
    const cy = Math.max(4, Math.min(h - 4, clientY));
    const direct = probe(cx, cy);
    if (direct) return direct;
    const clampedX = Math.max(minX + 2, Math.min(maxX - 2, cx));
    for (const dy of [0, -6, 6, -12, 12]) {
      const py = Math.max(4, Math.min(h - 4, cy + dy));
      const hit = probe(clampedX, py);
      if (hit) return hit;
    }
    return null;
  }
  function ensureHandles() {
    if (handlesEl) return;
    handlesEl = document.createElement("yy-handles");
    handlesEl.setAttribute("aria-hidden", "true");
    handlesEl.style.display = "none";
    const make = (edge) => {
      const h = document.createElement("yy-handle");
      h.setAttribute("data-edge", edge);
      h.appendChild(document.createElement("i"));
      h.addEventListener("pointerdown", (e) => onHandleDown(e, edge));
      return h;
    };
    startHandleEl = make("start");
    endHandleEl = make("end");
    handlesEl.appendChild(startHandleEl);
    handlesEl.appendChild(endHandleEl);
    document.documentElement.appendChild(handlesEl);
  }
  function onHandleDown(e, edge) {
    const id = activeMarkId;
    const range2 = touchSelection || marks.find((m) => m.id === id);
    if (!range2 || activeDrag || !e.isPrimary || e.button !== 0) return;
    e.preventDefault();
    e.stopPropagation();
    if (!touchSelection) clearSelection();
    const el2 = e.currentTarget;
    el2.setAttribute("data-grabbed", "1");
    handlesEl == null ? void 0 : handlesEl.setAttribute("data-dragging", "1");
    try {
      el2.setPointerCapture(e.pointerId);
    } catch (e2) {
    }
    activeDrag = {
      id: touchSelection ? null : id,
      fixed: edge === "start" ? __spreadValues({}, range2.end) : __spreadValues({}, range2.start),
      origStart: __spreadValues({}, range2.start),
      origEnd: __spreadValues({}, range2.end),
      pointerId: e.pointerId,
      el: el2,
      edge: 0,
      edgeTimer: 0,
      turnedAtEdge: false
    };
    if (activeDrag.id !== null) post({ type: "markDrag", id: activeDrag.id, dragging: true });
    window.addEventListener("pointermove", onHandleMove, true);
    window.addEventListener("pointerup", onHandleUp, true);
    window.addEventListener("pointercancel", onHandleUp, true);
    el2.addEventListener("lostpointercapture", onHandleUp);
  }
  function onHandleMove(e) {
    const d = activeDrag;
    if (!d || e.pointerId !== d.pointerId) return;
    e.preventDefault();
    if (e.pointerType === "touch" && mode() === "paginated" && paging() === "native" && trackPageEdge(d, e.clientX)) return;
    const pt = pointAtViewport(e.clientX, e.clientY);
    if (pt) moveHandle(d, pt);
  }
  function trackPageEdge(d, x) {
    const edge = x <= PAGE_EDGE_WIDTH ? -1 : x >= window.innerWidth - PAGE_EDGE_WIDTH ? 1 : 0;
    if (edge === d.edge) return d.turnedAtEdge;
    clearTimeout(d.edgeTimer);
    d.edge = edge;
    d.turnedAtEdge = false;
    const from = currentPage();
    const target = from + edge;
    if (!edge || target < 0 || target >= state.pageCount) return false;
    d.edgeTimer = window.setTimeout(() => {
      if (activeDrag !== d || mode() !== "paginated" || paging() !== "native" || currentPage() !== from) return;
      d.turnedAtEdge = true;
      const entry = pageEntry(target, edge);
      turnForHandle(target);
      const pt = entry && pointOf(entry.node, entry.offset, edge > 0);
      if (pt) moveHandle(d, pt);
    }, PAGE_EDGE_HOLD_MS);
    return false;
  }
  function moveHandle(d, pt) {
    const range2 = d.id === null ? touchSelection : marks.find((m) => m.id === d.id);
    if (!range2) return;
    let candidate = pt;
    if (samePoint(candidate, d.fixed)) {
      const len = sentenceText(candidate.s).length;
      if (candidate.o > 0) candidate = { s: candidate.s, o: candidate.o - 1 };
      else if (candidate.o < len) candidate = { s: candidate.s, o: candidate.o + 1 };
      else return;
    }
    const nextStart = before(candidate, d.fixed) ? candidate : d.fixed;
    const nextEnd = before(candidate, d.fixed) ? d.fixed : candidate;
    if (samePoint(nextStart, range2.start) && samePoint(nextEnd, range2.end)) return;
    range2.start = nextStart;
    range2.end = nextEnd;
    if (d.id === null) placeHandles();
    else draw();
  }
  function onHandleUp(e) {
    if ((activeDrag == null ? void 0 : activeDrag.pointerId) === e.pointerId) finishHandleDrag();
  }
  function finishHandleDrag() {
    const d = activeDrag;
    if (!d) return;
    activeDrag = null;
    clearTimeout(d.edgeTimer);
    window.removeEventListener("pointermove", onHandleMove, true);
    window.removeEventListener("pointerup", onHandleUp, true);
    window.removeEventListener("pointercancel", onHandleUp, true);
    d.el.removeEventListener("lostpointercapture", onHandleUp);
    d.el.removeAttribute("data-grabbed");
    handlesEl == null ? void 0 : handlesEl.removeAttribute("data-dragging");
    try {
      d.el.releasePointerCapture(d.pointerId);
    } catch (e) {
    }
    lastDragEndAt = Date.now();
    if (d.id === null) {
      if (touchSelection) postSelection();
      return;
    }
    post({ type: "markDrag", id: d.id, dragging: false });
    const m = marks.find((x) => x.id === d.id);
    if (!m) return;
    const changed = !samePoint(m.start, d.origStart) || !samePoint(m.end, d.origEnd);
    if (!changed) return;
    const text = textBetween(m.start, m.end).trim();
    if (!text) {
      m.start = d.origStart;
      m.end = d.origEnd;
      draw();
      return;
    }
    post({
      type: "markRange",
      id: m.id,
      start: __spreadValues({}, m.start),
      end: __spreadValues({}, m.end),
      text,
      rect: markRect(m.id)
    });
  }
  function placeHandles(pulse = false) {
    const range2 = touchSelection || marks.find((m) => m.id === activeMarkId);
    const r = range2 ? rangeOf(range2.start, range2.end) : null;
    const boxes = r ? lineBoxes(r) : [];
    placeTouchSelection(touchSelection ? boxes : []);
    if (!boxes.length) {
      if (handlesEl) handlesEl.style.display = "none";
      return;
    }
    ensureHandles();
    const dx = window.pageXOffset;
    const dy = window.pageYOffset;
    const first = boxes[0];
    const last = boxes[boxes.length - 1];
    handlesEl.style.display = "";
    startHandleEl.style.cssText = "left:".concat(first.left + dx, "px;top:").concat(first.top + dy, "px;height:").concat(Math.max(12, first.bottom - first.top), "px");
    endHandleEl.style.cssText = "left:".concat(last.right + dx, "px;top:").concat(last.top + dy, "px;height:").concat(Math.max(12, last.bottom - last.top), "px");
    if (pulse) {
      startHandleEl.removeAttribute("data-pulse");
      endHandleEl.removeAttribute("data-pulse");
      void startHandleEl.offsetWidth;
      startHandleEl.setAttribute("data-pulse", "1");
      endHandleEl.setAttribute("data-pulse", "1");
    }
  }
  function setActiveMark(id, pulse = false) {
    activeMarkId = id && marks.some((m) => m.id === id) ? id : null;
    placeHandles(pulse);
  }
  function expandMarkToSentence(id) {
    const m = marks.find((x) => x.id === id);
    if (!m) return false;
    const firstRaw = sentenceText(m.start.s);
    const lastRaw = sentenceText(m.end.s);
    const leadTrim = firstRaw.length - firstRaw.replace(/^\s+/, "").length;
    const trailLen = lastRaw.replace(/\s+$/, "").length;
    const nextStart = { s: m.start.s, o: leadTrim };
    const nextEnd = { s: m.end.s, o: trailLen };
    if (!before(nextStart, nextEnd)) return false;
    if (samePoint(nextStart, m.start) && samePoint(nextEnd, m.end)) return false;
    m.start = nextStart;
    m.end = nextEnd;
    draw();
    const text = textBetween(m.start, m.end).trim();
    if (!text) return false;
    post({
      type: "markRange",
      id: m.id,
      start: __spreadValues({}, m.start),
      end: __spreadValues({}, m.end),
      text,
      rect: markRect(m.id)
    });
    return true;
  }
  function markAt(x, y) {
    if (!marks.length) return null;
    const d = document;
    const r = d.caretRangeFromPoint ? d.caretRangeFromPoint(x, y) : null;
    if (!r) return null;
    const p = pointOf(r.startContainer, r.startOffset, true);
    if (!p) return null;
    for (let i = marks.length - 1; i >= 0; i--) {
      const m = marks[i];
      if (notAfter(m.start, p) && before(p, m.end)) {
        const range2 = rangeOf(m.start, m.end);
        if (range2 && Array.prototype.some.call(range2.getClientRects(), (b) => x >= b.left - 1 && x <= b.right + 1 && y >= b.top - 2 && y <= b.bottom + 2))
          return m.id;
      }
    }
    return null;
  }
  var hits = null;
  function findHits(query) {
    const bySentence2 = [];
    const regular = Highlight ? new Highlight() : null;
    let count = 0;
    for (let s = 0; s < state.sentenceCount; s++) {
      const text = sentenceText(s).toLowerCase();
      let nth = 0;
      for (let k = text.indexOf(query); k >= 0; k = text.indexOf(query, k + query.length)) {
        const r = rangeOf({ s, o: k }, { s, o: k + query.length });
        if (r) {
          if (!bySentence2[s]) bySentence2[s] = [];
          bySentence2[s][nth] = r;
          regular == null ? void 0 : regular.add(r);
          count++;
        }
        nth++;
      }
    }
    return { query, bySentence: bySentence2, regular, count, current: null };
  }
  function setHits(query, current = null) {
    var _a, _b, _c, _d;
    const reg = registry();
    const q = (query || "").toLowerCase();
    if (!q) {
      hits = null;
      if (reg) {
        reg.delete("yy-hit");
        reg.delete("yy-hit-now");
      }
      return 0;
    }
    if (!hits || hits.query !== q) {
      hits = findHits(q);
      if (hits.regular) reg == null ? void 0 : reg.set("yy-hit", hits.regular);
    } else if (((_a = hits.current) == null ? void 0 : _a.s) === (current == null ? void 0 : current.s) && ((_b = hits.current) == null ? void 0 : _b.nth) === (current == null ? void 0 : current.nth)) {
      return hits.count;
    }
    if (reg && Highlight && hits.regular) {
      const prev = hits.current && ((_c = hits.bySentence[hits.current.s]) == null ? void 0 : _c[hits.current.nth]);
      const next2 = current && ((_d = hits.bySentence[current.s]) == null ? void 0 : _d[current.nth]);
      if (prev) hits.regular.add(prev);
      if (next2) hits.regular.delete(next2);
      reg.set("yy-hit-now", next2 ? new Highlight(next2) : new Highlight());
    }
    hits.current = current && { s: current.s, nth: current.nth };
    return hits.count;
  }
  var source = null;
  var sourceSpan = null;
  var fromEl = null;
  function setSource(s) {
    sourceSpan = null;
    source = s == null || s < 0 || s >= state.sentenceCount ? null : s;
    const reg = registry();
    if (reg && Highlight) {
      const r = source == null ? null : rangeOf({ s: source, o: 0 }, { s: source, o: sentenceText(source).length });
      if (r) reg.set("yy-source", new Highlight(r));
      else reg.delete("yy-source");
    }
    placeSource();
  }
  function setSourceSpan(start2, end2) {
    var _a;
    if (!start2 || !end2 || !before(start2, end2) || start2.s < 0 || start2.s >= state.sentenceCount) {
      sourceSpan = null;
      source = null;
      (_a = registry()) == null ? void 0 : _a.delete("yy-source");
      placeSource();
      return;
    }
    source = start2.s;
    sourceSpan = { start: { s: start2.s, o: start2.o }, end: { s: end2.s, o: end2.o } };
    const reg = registry();
    if (reg && Highlight) {
      const r = rangeOf(sourceSpan.start, sourceSpan.end) || rangeOf({ s: start2.s, o: 0 }, { s: start2.s, o: sentenceText(start2.s).length });
      if (r) reg.set("yy-source", new Highlight(r));
      else reg.delete("yy-source");
    }
    placeSource();
  }
  function placeSource() {
    let box = null;
    if (sourceSpan) {
      const r = rangeOf(sourceSpan.start, sourceSpan.end);
      if (r) {
        const rs = r.getClientRects();
        for (let k = 0; k < rs.length; k++) {
          if (rs[k].width > 0) {
            box = rs[k];
            break;
          }
        }
      }
    }
    if (!box && source != null) box = firstBox(source);
    if (!box) {
      if (fromEl) {
        fromEl.style.display = "none";
        fromEl.setAttribute("aria-hidden", "true");
      }
      return;
    }
    if (!fromEl) {
      fromEl = document.createElement("yy-from");
      fromEl.setAttribute("role", "status");
      document.documentElement.appendChild(fromEl);
    }
    const ui = document.documentElement.getAttribute("data-yy-ui");
    const label = ui === "en" ? "Source" : ui === "zh-Hant" ? "\u51FA\u8655" : "\u51FA\u5904";
    fromEl.textContent = label;
    fromEl.setAttribute("aria-label", ui === "en" ? "Book Companion cited source" : "\u4E66\u4F34\u539F\u6587\u51FA\u5904");
    fromEl.setAttribute("aria-hidden", "false");
    const root3 = getComputedStyle(document.documentElement);
    const m = parseFloat(root3.getPropertyValue("--yy-margin")) || 24;
    const x = box.left + window.pageXOffset;
    let left = m;
    if (document.documentElement.getAttribute("data-yy-mode") !== "scrolled" && state.W > 0) {
      const cols = Math.max(1, parseInt(root3.getPropertyValue("--yy-cols"), 10) || 1);
      const pitch = state.W / cols;
      left = Math.floor(x / pitch) * pitch + m;
    }
    fromEl.style.display = "";
    const w = fromEl.offsetWidth || 34;
    if (m < w + 7) {
      fromEl.style.display = "none";
      return;
    }
    fromEl.style.left = Math.max(left - m + w + 2, left - 5) + "px";
    fromEl.style.top = box.top + window.pageYOffset + box.height / 2 + "px";
  }
  function firstBox(s) {
    for (const f of fragmentsOf(s)) {
      const rs = f.getClientRects();
      for (let k = 0; k < rs.length; k++) if (rs[k].width > 0) return rs[k];
    }
    return null;
  }
  var posted = false;
  var timer = 0;
  var lastPointerType = "";
  var selectionEl = null;
  function hasTouchSelection() {
    return touchSelection !== null;
  }
  function placeTouchSelection(boxes) {
    if (!selectionEl && boxes.length) {
      selectionEl = document.createElement("yy-selection");
      selectionEl.setAttribute("aria-hidden", "true");
      document.documentElement.appendChild(selectionEl);
    }
    if (!selectionEl) return;
    const fills = document.createDocumentFragment();
    const dx = window.pageXOffset;
    const dy = window.pageYOffset;
    for (const b of boxes) {
      const fill = document.createElement("i");
      fill.style.cssText = "left:".concat(b.left + dx, "px;top:").concat(b.top + dy, "px;width:").concat(b.right - b.left, "px;height:").concat(b.bottom - b.top, "px");
      fills.appendChild(fill);
    }
    selectionEl.textContent = "";
    selectionEl.appendChild(fills);
  }
  function postSelection() {
    clearTimeout(timer);
    timer = 0;
    if (activeDrag) return;
    const sel = window.getSelection ? window.getSelection() : null;
    const r = touchSelection ? rangeOf(touchSelection.start, touchSelection.end) : sel && sel.rangeCount && !sel.isCollapsed ? sel.getRangeAt(0) : null;
    const text = touchSelection ? textBetween(touchSelection.start, touchSelection.end) : (sel == null ? void 0 : sel.toString()) || "";
    if (!r || !text.trim()) {
      if (posted) post({ type: "selection", start: null, end: null, text: null, rect: null });
      posted = false;
      return;
    }
    const start2 = (touchSelection == null ? void 0 : touchSelection.start) || pointOf(r.startContainer, r.startOffset, true);
    const end2 = (touchSelection == null ? void 0 : touchSelection.end) || pointOf(r.endContainer, r.endOffset, false);
    if (!start2 || !end2 || !before(start2, end2)) return;
    const boxes = Array.prototype.filter.call(
      r.getClientRects(),
      (b) => b.width > 0 && b.right > 0 && b.left < window.innerWidth
    );
    if (!boxes.length) return;
    let left = Infinity;
    let right = -Infinity;
    let top = Infinity;
    let bottom = -Infinity;
    for (const b of boxes) {
      left = Math.min(left, b.left);
      right = Math.max(right, b.right);
      top = Math.min(top, b.top);
      bottom = Math.max(bottom, b.bottom);
    }
    if (!touchSelection && lastPointerType === "touch" && mode() === "paginated" && paging() === "native") {
      touchSelection = { start: start2, end: end2 };
      sel == null ? void 0 : sel.removeAllRanges();
      placeHandles();
    }
    posted = true;
    post({
      type: "selection",
      start: start2,
      end: end2,
      text,
      rect: { x: Math.round(left), y: Math.round(top), width: Math.round(right - left), height: Math.round(bottom - top) }
    });
  }
  function schedule(delay) {
    if (timer) clearTimeout(timer);
    timer = window.setTimeout(postSelection, delay);
  }
  var pressing = false;
  function initSelection(turn) {
    turnForHandle = turn;
    document.addEventListener(
      "pointerdown",
      (e) => {
        if (!e.isPrimary || isHandleEvent(e.target)) return;
        lastPointerType = e.pointerType;
        if (e.pointerType === "mouse") pressing = true;
        if (touchSelection) {
          touchSelection = null;
          placeHandles();
          schedule(0);
        }
      },
      true
    );
    const released = () => {
      if (isHandleEvent(null)) {
        pressing = false;
        return;
      }
      pressing = false;
      schedule(30);
    };
    document.addEventListener("pointerup", released, true);
    document.addEventListener("pointercancel", released, true);
    window.addEventListener("blur", () => {
      pressing = false;
      finishHandleDrag();
    });
    document.addEventListener("selectionchange", () => {
      if (!pressing && !touchSelection) schedule(250);
    });
  }
  function clearSelection() {
    if (touchSelection) {
      touchSelection = null;
      finishHandleDrag();
      placeHandles();
    }
    const sel = window.getSelection ? window.getSelection() : null;
    if (sel) sel.removeAllRanges();
    posted = false;
  }
  function select(start2, end2) {
    const r = rangeOf(start2, end2);
    const sel = window.getSelection ? window.getSelection() : null;
    if (!r || !sel) return;
    if (touchSelection) clearSelection();
    sel.removeAllRanges();
    sel.addRange(r);
  }
  function markRect(id) {
    const m = marks.filter((x) => x.id === id)[0];
    const r = m ? rangeOf(m.start, m.end) : null;
    if (!r) return null;
    const boxes = Array.prototype.filter.call(r.getClientRects(), (b2) => b2.width > 0 && b2.right > 0 && b2.left < window.innerWidth);
    if (!boxes.length) return null;
    const b = boxes[0];
    return { x: Math.round(b.left), y: Math.round(b.top), width: Math.round(b.width), height: Math.round(b.height) };
  }

  // src/foreign.ts
  var LETTER = "A-Za-z\\u00C0-\\u024F\\u1E00-\\u1EFF\\u0370-\\u03FF\\u0400-\\u04FF";
  var WORDS = new RegExp("[" + LETTER + "](?:[" + LETTER + "]|['\\u2019\\-](?=[" + LETTER + "]))*", "g");
  var IS_LETTER = new RegExp("[" + LETTER + "]");
  var HAS_WORD = /[\p{L}\p{N}]/u;
  var lookupOn = false;
  var translateOnDoubleTap = false;
  function setLookup(on, translate = on) {
    lookupOn = !!on;
    translateOnDoubleTap = lookupOn && translate;
  }
  function translatesOnDoubleTap() {
    return translateOnDoubleTap;
  }
  document.addEventListener(
    "mousedown",
    (e) => {
      if (translateOnDoubleTap && e.detail >= 2) e.preventDefault();
    },
    true
  );
  function caretAt(x, y) {
    const d = document;
    if (d.caretRangeFromPoint) {
      const r = d.caretRangeFromPoint(x, y);
      return r ? { node: r.startContainer, offset: r.startOffset } : null;
    }
    if (d.caretPositionFromPoint) {
      const p = d.caretPositionFromPoint(x, y);
      return p ? { node: p.offsetNode, offset: p.offset } : null;
    }
    return null;
  }
  function wordAt(x, y) {
    if (!lookupOn) return null;
    const c = caretAt(x, y);
    if (!c || c.node.nodeType !== 3) return null;
    const t = c.node;
    if (sentenceOf(t.parentElement) == null) return null;
    const data = t.data;
    WORDS.lastIndex = 0;
    for (let m = WORDS.exec(data); m; m = WORDS.exec(data)) {
      const from = m.index;
      const to = from + m[0].length;
      if (c.offset < from || c.offset > to) continue;
      const r = document.createRange();
      r.setStart(t, from);
      r.setEnd(t, to);
      const boxes = Array.prototype.slice.call(r.getClientRects());
      const box = boxes.find((b) => x >= b.left - 2 && x <= b.right + 2 && y >= b.top - 3 && y <= b.bottom + 3);
      if (!box) return null;
      const start2 = pointOf(t, from, true);
      const end2 = pointOf(t, to, false);
      if (!start2 || !end2) return null;
      return {
        text: m[0].replace(/’/g, "'"),
        start: start2,
        end: end2,
        sentence: textNodes(start2.s).map((n) => n.data).join("").trim(),
        rect: { x: box.left, y: box.top, width: box.width, height: box.height }
      };
    }
    return null;
  }
  function setLooking(start2, end2) {
    const reg = registry();
    if (!reg || !Highlight) return;
    const r = start2 && end2 ? rangeOf(start2, end2) : null;
    if (r) reg.set("yy-look", new Highlight(r));
    else reg.delete("yy-look");
  }
  function forms(word) {
    const w = word.trim().toLowerCase();
    const out = [w];
    if (w.length < 3 || !/^[a-z]+$/.test(w)) return out;
    const add = (s) => {
      if (out.indexOf(s) < 0) out.push(s);
    };
    add(w + "s");
    add(w + "es");
    add(w + "ed");
    add(w + "ing");
    add(w + "'s");
    if (w.endsWith("e")) {
      add(w + "d");
      add(w.slice(0, -1) + "ing");
    }
    if (w.endsWith("y")) {
      add(w.slice(0, -1) + "ies");
      add(w.slice(0, -1) + "ied");
    }
    return out;
  }
  var vocab = {};
  function setVocab(words2) {
    vocab = {};
    for (const w of words2 || []) for (const f of forms(w)) vocab[f] = true;
    drawVocab();
  }
  function drawVocab() {
    const reg = registry();
    if (!reg || !Highlight) return;
    const ranges = [];
    if (Object.keys(vocab).length) {
      for (let s = 0; s < state.sentenceCount; s++) {
        for (const t of textNodes(s)) {
          if (!IS_LETTER.test(t.data)) continue;
          WORDS.lastIndex = 0;
          for (let m = WORDS.exec(t.data); m; m = WORDS.exec(t.data)) {
            if (!vocab[m[0].toLowerCase().replace(/’/g, "'")]) continue;
            const r = document.createRange();
            r.setStart(t, m.index);
            r.setEnd(t, m.index + m[0].length);
            ranges.push(r);
          }
        }
      }
    }
    if (ranges.length) reg.set("yy-vocab", new Highlight(...ranges));
    else reg.delete("yy-vocab");
  }
  var glosses = {};
  var glossLayer = null;
  function setGlosses(list) {
    glosses = {};
    for (const g of list || []) glosses[g.form] = g.gloss;
    drawGlosses();
  }
  function drawGlosses() {
    if (glossLayer) glossLayer.textContent = "";
    if (!Object.keys(glosses).length) return;
    if (!glossLayer) {
      glossLayer = document.createElement("yy-glosses");
      glossLayer.setAttribute("aria-hidden", "true");
      document.documentElement.appendChild(glossLayer);
    }
    const probe = document.createElement("yy-gl");
    probe.textContent = "\u6CE8";
    glossLayer.appendChild(probe);
    const size = probe.getBoundingClientRect().height || 9;
    glossLayer.removeChild(probe);
    const sx = window.pageXOffset;
    const sy = window.pageYOffset;
    const paged = document.documentElement.getAttribute("data-yy-mode") !== "scrolled" && state.W > 0;
    const cols = paged ? Math.max(1, parseInt(getComputedStyle(document.documentElement).getPropertyValue("--yy-cols"), 10) || 1) : 1;
    const pitch = paged ? state.W / cols : state.W || window.innerWidth;
    const out = document.createDocumentFragment();
    let lineTop = NaN;
    let lineCol = NaN;
    let lineRight = -Infinity;
    for (let s = 0; s < state.sentenceCount; s++) {
      for (const t of textNodes(s)) {
        if (!IS_LETTER.test(t.data)) continue;
        WORDS.lastIndex = 0;
        for (let m = WORDS.exec(t.data); m; m = WORDS.exec(t.data)) {
          const gloss = glosses[m[0].toLowerCase().replace(/’/g, "'")];
          if (!gloss) continue;
          const r = document.createRange();
          r.setStart(t, m.index);
          r.setEnd(t, m.index + m[0].length);
          const b = r.getClientRects()[0];
          if (!b || !b.width) continue;
          let units = 0;
          for (const ch of gloss) units += ch.charCodeAt(0) < 128 ? 0.6 : 1;
          const width = Math.ceil(units * size);
          const midDoc = b.left + sx + b.width / 2;
          const colStart = paged ? Math.floor(midDoc / pitch) * pitch : 0;
          const minX = colStart + 4;
          const maxX = colStart + pitch - 4;
          if (width > maxX - minX) continue;
          const clampedDoc = Math.max(minX + width / 2, Math.min(maxX - width / 2, midDoc));
          const mid = clampedDoc - sx;
          if (!(Math.abs(b.top - lineTop) <= 2) || colStart !== lineCol) {
            lineTop = b.top;
            lineCol = colStart;
            lineRight = -Infinity;
          }
          if (mid - width / 2 < lineRight + size / 2) continue;
          lineRight = mid + width / 2;
          const el2 = document.createElement("yy-gl");
          el2.textContent = gloss;
          el2.style.left = clampedDoc + "px";
          el2.style.top = b.top + sy - size * 1.05 + "px";
          out.appendChild(el2);
        }
      }
    }
    glossLayer.appendChild(out);
  }
  function blockOf(s) {
    const f = fragmentsOf(s)[0];
    if (!f) return null;
    let el2 = f.parentElement;
    while (el2 && el2 !== document.body) {
      const d = getComputedStyle(el2).display;
      if (d === "block" || d === "list-item" || d === "table-cell") return el2;
      el2 = el2.parentElement;
    }
    return null;
  }
  function paragraphs() {
    const out = [];
    let block = null;
    for (let s = 0; s < state.sentenceCount; s++) {
      const b = blockOf(s);
      const text = textNodes(s).map((n) => n.data).join("");
      if (b && b === block && out.length) {
        const p = out[out.length - 1];
        p.last = s;
        p.text += text;
      } else {
        out.push({ first: s, last: s, text });
        block = b;
      }
    }
    return out.map((p) => ({ first: p.first, last: p.last, text: p.text.replace(/\s+/g, " ").trim() })).filter((p) => HAS_WORD.test(p.text));
  }
  function setTranslations(list, only = false) {
    const old = document.querySelectorAll("yy-tr");
    for (let i = 0; i < old.length; i++) old[i].parentNode && old[i].parentNode.removeChild(old[i]);
    const prevSrc = document.querySelectorAll(".yy-tr-src");
    for (let i = 0; i < prevSrc.length; i++) prevSrc[i].classList.remove("yy-tr-src");
    if (!list || !list.length) {
      delete document.documentElement.dataset.yyTrMode;
      return;
    }
    document.documentElement.dataset.yyTrMode = only ? "only" : "bilingual";
    for (const item of list) {
      const b = blockOf(item.last);
      if (!b || !b.parentNode) continue;
      b.classList.add("yy-tr-src");
      const spans = b.querySelectorAll(".s[data-s]");
      let first = item.last;
      let last = item.last;
      for (let i = 0; i < spans.length; i++) {
        const idx = Number(spans[i].getAttribute("data-s"));
        if (idx >= 0) {
          if (idx < first) first = idx;
          if (idx > last) last = idx;
        }
      }
      const el2 = document.createElement("yy-tr");
      el2.setAttribute("lang", item.lang || "zh-Hans");
      el2.setAttribute("data-yy-first", String(first));
      el2.setAttribute("data-yy-last", String(last));
      el2.textContent = item.text;
      b.parentNode.insertBefore(el2, b.nextSibling);
    }
  }
  function translationBlockOf(s) {
    if (document.documentElement.dataset.yyTrMode !== "only") return null;
    const trs = document.querySelectorAll("yy-tr");
    for (let i = 0; i < trs.length; i++) {
      const el2 = trs[i];
      const first = Number(el2.getAttribute("data-yy-first"));
      const last = Number(el2.getAttribute("data-yy-last"));
      if (s >= first && s <= last) return { el: el2, first, last };
    }
    return null;
  }
  function setTranslationOnly(only) {
    if (!document.querySelector("yy-tr")) return;
    document.documentElement.dataset.yyTrMode = only ? "only" : "bilingual";
  }

  // src/ink.ts
  var active = null;
  var activeEls = [];
  var bars = [];
  var inkLayer = null;
  var total = 0;
  var spanScale = 1;
  var spanIndex = 0;
  var playing = false;
  var pending = false;
  var full = false;
  var currentStyle = "text";
  var base = 0;
  var at = 0;
  var events = [];
  var timers = [];
  var postedPage = -1;
  var readTextRuns = [];
  var readTextTotal = 0;
  var readTextShown = -1;
  var readTextTimer = 0;
  var now = () => {
    var _a;
    return typeof ((_a = window.performance) == null ? void 0 : _a.now) === "function" ? window.performance.now() : Date.now();
  };
  var reducedMotion = typeof window !== "undefined" && typeof window.matchMedia === "function" ? window.matchMedia("(prefers-reduced-motion: reduce)") : null;
  function inkStyle() {
    const v = document.documentElement.getAttribute("data-yy-ink-style");
    if (v === "fill" || v === "sweep" || v === "focus" || v === "line") return v;
    return "text";
  }
  function wantsReadText(style) {
    if (style === "text") return true;
    if (style === "focus") {
      return !!document.documentElement.style.getPropertyValue("--yy-read-l").trim();
    }
    return false;
  }
  function elapsed() {
    const e = playing ? base + (now() - at) : base;
    return Math.max(0, Math.min(total, e));
  }
  function visualTotal() {
    return total * spanScale;
  }
  function visualElapsed() {
    return total * spanIndex + elapsed();
  }
  function spokenLength(el2) {
    let n = 0;
    const w = document.createTreeWalker(el2, NodeFilter.SHOW_TEXT, null);
    for (let t = w.nextNode(); t; t = w.nextNode()) {
      let skip = false;
      for (let p = t.parentNode; p && p !== el2.parentNode; p = p.parentNode) {
        if (p.nodeName === "RT" || p.nodeName === "RP" || p.classList && p.classList.contains("yy-noteref")) {
          skip = true;
          break;
        }
      }
      if (!skip) n += t.data.replace(/\s+/g, " ").length;
    }
    return n;
  }
  function useFull() {
    const root3 = document.documentElement;
    return root3.getAttribute("data-yy-motion") === "reduced" || root3.getAttribute("data-yy-eink") === "1" || !!(reducedMotion && reducedMotion.matches) || typeof document.documentElement.animate !== "function";
  }
  function inkHeightPx() {
    const v = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--yy-ink-w"));
    return v > 0 ? v : 2;
  }
  function clearTimers() {
    for (const t of timers) clearTimeout(t);
    timers = [];
  }
  function buildTextRuns(nodes) {
    const runs = [];
    let length = 0;
    for (const node of nodes) {
      const text = node.data;
      if (!text) continue;
      let units = null;
      if (/[\uD800-\uDBFF][\uDC00-\uDFFF]/.test(text)) {
        units = [0];
        for (const ch of text) units.push(units[units.length - 1] + ch.length);
      }
      const start2 = length;
      length += units ? units.length - 1 : text.length;
      runs.push({ node, start: start2, end: length, units });
    }
    return { runs, length };
  }
  function stopReadText() {
    var _a;
    if (readTextTimer) clearTimeout(readTextTimer);
    readTextTimer = 0;
    readTextRuns = [];
    readTextTotal = 0;
    readTextShown = -1;
    (_a = registry()) == null ? void 0 : _a.delete("yy-read-text");
  }
  function computeSpokenChars(ve, vTotal) {
    const n = readTextTotal;
    if (n <= 0) return { chars: 0, nextInMs: -1 };
    if (full || ve >= vTotal) return { chars: n, nextInMs: -1 };
    if (ve <= 0 && !playing) return { chars: 0, nextInMs: -1 };
    if (spanScale === 1 && lastWords && lastWords.length >= 2) {
      const segs = [];
      const firstC = Math.max(0, Math.min(n, Math.floor(lastWords[0])));
      const firstT = Math.max(0, lastWords[1]);
      if (firstT > 0 && firstC > 0) {
        segs.push({ c0: 0, c1: firstC, t0: 0, t1: firstT });
      }
      for (let k = 0; k + 1 < lastWords.length; k += 2) {
        const c0 = Math.max(0, Math.min(n, Math.floor(lastWords[k])));
        const c1 = Math.max(c0, Math.min(n, k + 2 < lastWords.length ? Math.floor(lastWords[k + 2]) : n));
        const t0 = Math.max(0, lastWords[k + 1]);
        const t1 = Math.max(t0 + 1, k + 3 < lastWords.length ? lastWords[k + 3] : vTotal);
        segs.push({ c0, c1, t0, t1 });
      }
      for (const seg of segs) {
        if (ve < seg.t0) {
          return { chars: seg.c0, nextInMs: Math.max(16, seg.t0 - ve) };
        }
        if (ve < seg.t1) {
          const spanC = seg.c1 - seg.c0;
          const spanT = Math.max(1, seg.t1 - seg.t0);
          if (spanC <= 0) return { chars: seg.c1, nextInMs: Math.max(16, seg.t1 - ve) };
          const frac2 = Math.min(1, Math.max(0, (ve - seg.t0) / spanT));
          const local = ve <= seg.t0 ? 1 : Math.min(spanC, Math.max(1, Math.ceil(frac2 * spanC)));
          const chars2 = Math.min(n, seg.c0 + local);
          const nextAt2 = seg.t0 + local / spanC * spanT;
          return { chars: chars2, nextInMs: chars2 < n ? Math.max(16, nextAt2 - ve) : -1 };
        }
      }
      return { chars: n, nextInMs: -1 };
    }
    const dur = Math.max(1, vTotal);
    const frac = Math.min(1, Math.max(0, ve / dur));
    const chars = ve <= 0 ? 1 : Math.min(n, Math.max(1, Math.ceil(frac * n)));
    const nextAt = chars / n * dur;
    return { chars, nextInMs: chars < n ? Math.max(16, nextAt - ve) : -1 };
  }
  function showReadText() {
    if (readTextTimer) {
      clearTimeout(readTextTimer);
      readTextTimer = 0;
    }
    const reg = registry();
    if (!reg || !Highlight || !wantsReadText(currentStyle)) return;
    const { chars, nextInMs } = computeSpokenChars(visualElapsed(), visualTotal());
    if (chars !== readTextShown) {
      readTextShown = chars;
      const ranges = [];
      if (chars > 0) {
        for (const run of readTextRuns) {
          if (run.start >= chars) break;
          const localEnd = Math.min(run.end - run.start, chars - run.start);
          if (localEnd <= 0) continue;
          const uEnd = run.units ? run.units[localEnd] : localEnd;
          if (uEnd <= 0) continue;
          const r = document.createRange();
          r.setStart(run.node, 0);
          r.setEnd(run.node, uEnd);
          ranges.push(r);
        }
      }
      const hl = ranges.length ? new Highlight(...ranges) : new Highlight();
      try {
        hl.priority = 50;
      } catch (e) {
      }
      reg.set("yy-read-text", hl);
    }
    if (playing && !full && nextInMs >= 0) {
      readTextTimer = window.setTimeout(showReadText, nextInMs);
    }
  }
  function startReadText(nodes) {
    stopReadText();
    if (!wantsReadText(currentStyle)) return;
    if (!Highlight || !registry()) return;
    const built = buildTextRuns(nodes);
    readTextRuns = built.runs;
    readTextTotal = built.length;
    showReadText();
  }
  function teardown() {
    clearTimers();
    stopWords();
    stopReadText();
    document.documentElement.removeAttribute("data-yy-reading");
    for (const b of bars) if (b.anim) b.anim.cancel();
    bars = [];
    if (inkLayer) {
      inkLayer.textContent = "";
      inkLayer.classList.remove("yy-ink-lite", "yy-ink-fill", "yy-ink-sweep", "yy-ink-focus");
    }
    for (const el2 of activeEls) el2.classList.remove("yy-ink", "yy-ink-full", "yy-ink-pending", "yy-ink-lite", "yy-tr-ink");
    activeEls = [];
    events = [];
    pending = false;
  }
  function pageAt(e) {
    let page = events.length ? events[0].page : -1;
    for (const ev of events) {
      if (ev.t <= e) page = ev.page;
      else break;
    }
    return page;
  }
  function emit(page) {
    if (active == null || page < 0 || page === postedPage) return;
    postedPage = page;
    post({ type: "activePage", sentence: active, page });
  }
  function schedule2() {
    clearTimers();
    if (!playing || active == null) return;
    const e = elapsed();
    for (const ev of events) {
      if (ev.t <= e) continue;
      const page = ev.page;
      timers.push(window.setTimeout(() => emit(page), ev.t - e));
    }
  }
  function sync(b, e) {
    const a = b.anim;
    if (!a) return;
    const end2 = b.start + b.dur;
    a.currentTime = Math.max(0, Math.min(end2, e));
    if (playing && e < end2) {
      if (a.playState !== "running") a.play();
    } else if (a.playState !== "paused") {
      a.pause();
    }
  }
  var words = [];
  var lastWords = null;
  var wordShown = -1;
  var wordTimer = 0;
  function timedWords(frags2, list) {
    const runs = [];
    let length = 0;
    for (const frag of frags2) {
      const walker = document.createTreeWalker(frag, NodeFilter.SHOW_TEXT);
      for (let t = walker.nextNode(); t; t = walker.nextNode()) {
        const node = t;
        const text = node.data;
        if (!text) continue;
        let units = null;
        if (/[\uD800-\uDBFF][\uDC00-\uDFFF]/.test(text)) {
          units = [0];
          for (const ch of text) units.push(units[units.length - 1] + ch.length);
        }
        const start2 = length;
        length += units ? units.length - 1 : text.length;
        runs.push({ node, start: start2, end: length, units });
      }
    }
    const runAt = (character) => {
      let lo = 0;
      let hi = runs.length - 1;
      while (lo < hi) {
        const mid = lo + hi >>> 1;
        if (runs[mid].end <= character) lo = mid + 1;
        else hi = mid;
      }
      return runs[lo];
    };
    const timed = [];
    for (let k = 0; k + 1 < list.length; k += 2) {
      const a = Math.max(0, Math.floor(list[k]));
      const b = Math.min(length, k + 2 < list.length ? Math.floor(list[k + 2]) : length);
      if (!(a < b)) continue;
      const first = runAt(a);
      const last = b <= first.end ? first : runAt(b - 1);
      const range2 = document.createRange();
      range2.setStart(first.node, first.units ? first.units[a - first.start] : a - first.start);
      range2.setEnd(last.node, last.units ? last.units[b - last.start] : b - last.start);
      timed.push({ range: range2, t: list[k + 1] });
    }
    return timed;
  }
  function showWord() {
    if (wordTimer) {
      clearTimeout(wordTimer);
      wordTimer = 0;
    }
    const hl = registry();
    const H = Highlight;
    if (!hl || !H || full || !words.length) return;
    const e = elapsed();
    let i = -1;
    for (let k = 0; k < words.length && words[k].t <= e; k++) i = k;
    if (i !== wordShown) {
      wordShown = i;
      if (i >= 0) {
        const h = new H(words[i].range);
        try {
          h.priority = 60;
        } catch (e2) {
        }
        hl.set("yy-word", h);
      } else hl.delete("yy-word");
    }
    if (playing && i + 1 < words.length) {
      wordTimer = window.setTimeout(showWord, Math.max(0, words[i + 1].t - e));
    }
  }
  function stopWords() {
    var _a;
    if (wordTimer) clearTimeout(wordTimer);
    wordTimer = 0;
    words = [];
    wordShown = -1;
    (_a = registry()) == null ? void 0 : _a.delete("yy-word");
  }
  function sameTiming(a, b) {
    return a === b || a !== null && b !== null && a.length === b.length && a.every((t, i) => t === b[i]);
  }
  function startWords(frags2, list) {
    var _a;
    stopWords();
    lastWords = (_a = list == null ? void 0 : list.slice()) != null ? _a : null;
    if (!full && list && list.length >= 4) words = timedWords(frags2, list);
    for (const f of frags2) f.classList.toggle("yy-ink-lite", words.length > 0);
    inkLayer == null ? void 0 : inkLayer.classList.toggle("yy-ink-lite", words.length > 0);
    showWord();
  }
  function ensureInkLayer() {
    if (!inkLayer) {
      inkLayer = document.createElement("yy-ink");
      inkLayer.setAttribute("aria-hidden", "true");
      document.documentElement.appendChild(inkLayer);
    }
    return inkLayer;
  }
  function fragmentBoxes(el2) {
    const r = document.createRange();
    r.selectNodeContents(el2);
    const lbs = lineBoxes(r);
    if (lbs.length) {
      return lbs.map((b) => ({
        left: b.left,
        top: b.top,
        right: b.right,
        bottom: b.bottom,
        page: pageOfRect({ left: b.left, right: b.right, top: b.top, bottom: b.bottom })
      }));
    }
    const rs = el2.getClientRects();
    const out = [];
    for (let k = 0; k < rs.length; k++) {
      if (rs[k].width <= 0 || rs[k].height <= 0) continue;
      out.push({
        left: rs[k].left,
        top: rs[k].top,
        right: rs[k].right,
        bottom: rs[k].bottom,
        page: pageOfRect(rs[k])
      });
    }
    return out;
  }
  function setActive(s, opts) {
    var _a;
    const o = opts || {};
    if (s == null || !(s >= 0) || !fragmentsOf(s).length) {
      teardown();
      active = null;
      lastWords = null;
      total = 0;
      spanScale = 1;
      spanIndex = 0;
      base = 0;
      postedPage = -1;
      return;
    }
    const e = o.elapsedMs != null && o.elapsedMs >= 0 ? o.elapsedMs : 0;
    const play = o.playing != null ? !!o.playing : true;
    const pend = o.durationMs != null && o.durationMs === 0 && !play && e === 0;
    const frags2 = fragmentsOf(s);
    const dur = o.durationMs != null && o.durationMs > 0 ? o.durationMs : Math.max(1800, frags2.reduce((n, f) => n + spokenLength(f), 0) * 120);
    const style = inkStyle();
    if (s === active && dur === total && pend === pending && full === useFull() && style === currentStyle) {
      base = Math.min(dur, e);
      at = now();
      playing = play;
      const ve = visualElapsed();
      for (const g of bars) sync(g, ve);
      schedule2();
      const times = o.words;
      if (times !== void 0 && !sameTiming(times, lastWords)) {
        startWords(spanScale === 1 ? frags2 : [], times);
      } else if (words.length) {
        showWord();
      }
      if (wantsReadText(currentStyle)) showReadText();
      emit(pageAt(base));
      return;
    }
    if (s !== active) postedPage = -1;
    build(s, dur, e, play, o.words === void 0 && s === active ? lastWords : (_a = o.words) != null ? _a : null, true, pend);
  }
  function textNodesIn(el2) {
    const out = [];
    const w = document.createTreeWalker(el2, NodeFilter.SHOW_TEXT, null);
    for (let t = w.nextNode(); t; t = w.nextNode()) out.push(t);
    return out;
  }
  function build(s, dur, e, play, list, announce = true, pend = false) {
    teardown();
    const rawFrags = fragmentsOf(s);
    const tr = rawFrags.every((f) => f.getClientRects().length === 0) ? translationBlockOf(s) : null;
    const frags2 = tr ? [tr.el] : rawFrags;
    spanScale = tr ? Math.max(1, tr.last - tr.first + 1) : 1;
    spanIndex = tr ? Math.max(0, Math.min(spanScale - 1, s - tr.first)) : 0;
    const lens = frags2.map(spokenLength);
    const chars = lens.reduce((a, b) => a + b, 0);
    active = s;
    activeEls = tr ? [...rawFrags, tr.el] : frags2.slice();
    total = dur;
    base = Math.min(dur, e);
    at = now();
    playing = play;
    pending = pend;
    full = useFull();
    currentStyle = inkStyle();
    const hasHighlightApi = !!(Highlight && registry());
    document.documentElement.setAttribute("data-yy-reading", "1");
    if (tr) {
      tr.el.classList.add("yy-tr-ink");
      if (pend && !full) tr.el.classList.add("yy-ink-pending");
    }
    for (const el2 of rawFrags) {
      el2.classList.add("yy-ink");
      if (pend && !full) el2.classList.add("yy-ink-pending");
      if ((full || !hasHighlightApi) && (currentStyle === "line" || currentStyle === "text")) {
        el2.classList.add("yy-ink-full");
      }
    }
    if (tr && (full || !hasHighlightApi) && (currentStyle === "line" || currentStyle === "text")) {
      tr.el.classList.add("yy-ink", "yy-ink-full");
    }
    let acc = 0;
    const vDur = visualTotal();
    const sentenceOffsetMs = dur * spanIndex;
    const h = inkHeightPx();
    const dx = window.pageXOffset;
    const dy = window.pageYOffset;
    const out = document.createDocumentFragment();
    const useBoxes = currentStyle === "fill" || currentStyle === "sweep" || currentStyle === "focus";
    frags2.forEach((el2, i) => {
      const share = chars > 0 ? lens[i] / chars : 1 / frags2.length;
      const segStart = vDur * acc;
      const segDur = Math.max(1, vDur * share);
      acc += share;
      if (useBoxes) {
        const boxes = fragmentBoxes(el2);
        let sum = 0;
        for (const b of boxes) sum += b.right - b.left;
        let before2 = 0;
        for (const b of boxes) {
          const w = b.right - b.left;
          const bh = b.bottom - b.top;
          const boxStart = segStart + (sum > 0 ? segDur * before2 / sum : 0);
          const boxDur = Math.max(1, sum > 0 ? segDur * w / sum : segDur);
          if (boxStart + boxDur >= sentenceOffsetMs && boxStart <= sentenceOffsetMs + dur) {
            const localStart = Math.max(0, boxStart - sentenceOffsetMs);
            const last = events[events.length - 1];
            if (!last || last.page !== b.page) events.push({ t: localStart, page: b.page });
          }
          before2 += w;
          const padX = 3;
          const padY = 1;
          const cssRect = "left:".concat(b.left + dx - padX, "px;top:").concat(b.top + dy - padY, "px;width:").concat(w + padX * 2, "px;height:").concat(bh + padY * 2, "px");
          if (full) {
            const box = document.createElement("i");
            box.className = "yy-ink-box";
            box.style.cssText = cssRect;
            out.appendChild(box);
          } else {
            const clip = document.createElement("u");
            clip.className = "yy-ink-clip";
            clip.style.cssText = cssRect;
            const bar = document.createElement("i");
            bar.className = "yy-ink-bar";
            clip.appendChild(bar);
            out.appendChild(clip);
            bars.push({ el: bar, start: boxStart, dur: boxDur, anim: null });
          }
        }
      } else {
        const rs = el2.getClientRects();
        const boxes = [];
        let sum = 0;
        for (let k = 0; k < rs.length; k++) {
          if (rs[k].width <= 0) continue;
          boxes.push({ left: rs[k].left, bottom: rs[k].bottom, w: rs[k].width, page: pageOfRect(rs[k]) });
          sum += rs[k].width;
        }
        let before2 = 0;
        for (const b of boxes) {
          const boxStart = segStart + (sum > 0 ? segDur * before2 / sum : 0);
          const boxDur = Math.max(1, sum > 0 ? segDur * b.w / sum : segDur);
          if (boxStart + boxDur >= sentenceOffsetMs && boxStart <= sentenceOffsetMs + dur) {
            const localStart = Math.max(0, boxStart - sentenceOffsetMs);
            const last = events[events.length - 1];
            if (!last || last.page !== b.page) events.push({ t: localStart, page: b.page });
          }
          before2 += b.w;
          if (currentStyle === "line" && !full) {
            const bar = document.createElement("i");
            bar.style.cssText = "left:".concat(b.left + dx, "px;top:").concat(b.bottom + dy - h, "px;width:").concat(b.w, "px;height:").concat(h, "px");
            out.appendChild(bar);
            bars.push({ el: bar, start: boxStart, dur: boxDur, anim: null });
          }
        }
      }
    });
    if (out.childNodes.length) {
      const layer = ensureInkLayer();
      if (currentStyle === "fill") layer.classList.add("yy-ink-fill");
      else if (currentStyle === "sweep") layer.classList.add("yy-ink-sweep");
      else if (currentStyle === "focus") layer.classList.add("yy-ink-focus");
      layer.appendChild(out);
      for (const g of bars) {
        g.anim = g.el.animate([{ transform: "scaleX(0)" }, { transform: "scaleX(1)" }], {
          duration: g.dur,
          delay: g.start,
          fill: "both",
          easing: "linear"
        });
      }
    }
    const ve = visualElapsed();
    for (const g of bars) sync(g, ve);
    schedule2();
    startWords(tr ? [] : rawFrags, list);
    startReadText(tr ? textNodesIn(tr.el) : textNodes(s));
    const page = pageAt(base);
    if (announce) emit(page);
    else if (page >= 0) postedPage = page;
  }
  function setPlaying(p) {
    if (active == null) {
      playing = !!p;
      return;
    }
    if (!!p === playing) return;
    base = elapsed();
    at = now();
    playing = !!p;
    const ve = visualElapsed();
    for (const g of bars) sync(g, ve);
    schedule2();
    if (words.length) showWord();
    if (wantsReadText(currentStyle)) showReadText();
  }
  function refresh() {
    if (active != null) build(active, total, elapsed(), playing, lastWords, false, pending);
  }
  if (reducedMotion && reducedMotion.addEventListener) {
    reducedMotion.addEventListener("change", () => refresh());
  }
  function inkState() {
    return {
      sentence: active,
      elapsed: elapsed(),
      duration: total,
      playing,
      full,
      style: currentStyle,
      events: events.slice(),
      pageCount: state.pageCount
    };
  }

  // src/settings.ts
  var ATTRS = {
    paper: { attr: "data-yy-paper", kind: "enum", values: ["plain", "dark", "kami", "kaminight", "sage", "eink"], def: "plain" },
    mode: { attr: "data-yy-mode", kind: "enum", values: ["paginated", "scrolled"], def: "paginated" },
    paging: { attr: "data-yy-paging", kind: "enum", values: ["native", "snap"], def: "native" },
    justify: { attr: "data-yy-justify", kind: "tri", def: "auto" },
    indent: { attr: "data-yy-indent", kind: "tri", def: "auto" },
    compress: { attr: "data-yy-compress", kind: "bool", def: "1" },
    texture: { attr: "data-yy-texture", kind: "enum", values: ["grain", "xuan", "linen"], def: null },
    motion: { attr: "data-yy-motion", kind: "enum", values: ["full", "reduced"], def: "full" },
    eink: { attr: "data-yy-eink", kind: "bool", def: "0" },
    einkGray: { attr: "data-yy-eink-gray", kind: "bool", def: "0" },
    tint: { attr: "data-yy-tint", kind: "enum", values: ["camel", "sage", "mist", "blush", "blue", "ink"], def: null },
    inkStyle: { attr: "data-yy-ink-style", kind: "enum", values: ["line", "fill", "sweep", "focus"], def: null }
  };
  var VARS = {
    fontSize: ["--yy-fs", "px", "18px"],
    lineHeight: ["--yy-lh", "", null],
    paragraphSpacing: ["--yy-ps", "em", null],
    margin: ["--yy-margin", "px", "24px"],
    top: ["--yy-top", "px", "56px"],
    bottom: ["--yy-bottom", "px", "88px"],
    cols: ["--yy-cols", "", "1"]
  };
  var PAPER_PROPS = [
    "--yy-p-bg",
    "--yy-p-ink",
    "--yy-p-ink-2",
    "--yy-p-line",
    "--yy-p-accent",
    "--yy-p-hl",
    "--yy-p-wave",
    "--yy-p-glass",
    "--yy-p-main",
    "--yy-p-on-main",
    "--yy-p-pa",
    "color-scheme"
  ];
  var INK_PROPS = ["--yy-read-l", "--yy-read-d", "--yy-read-bg-l", "--yy-read-bg-d"];
  var FONTS = {
    sans: ["var(--yy-sans)", "var(--yy-sans)"],
    serif: ["var(--yy-serif)", "var(--yy-latin-serif)"],
    // 楷体 is the system's own; 霞鹜文楷 is downloaded, and core adds its @font-face once it is.
    kai: ["var(--yy-kaiti)", "var(--yy-latin-serif)"],
    wenkai: ["var(--yy-wenkai)", "var(--yy-latin-serif)"],
    mono: ["var(--yy-mono)", "var(--yy-mono)"]
  };
  var isAuto = (v) => v == null || v === "auto" || v === "";
  function flag(v) {
    return v === true || v === 1 || v === "1" || v === "true" || v === "on" ? "1" : "0";
  }
  function withUnit(v, unit) {
    if (typeof v === "number") return isFinite(v) ? v + unit : null;
    const t = String(v).trim();
    if (/^-?\d*\.?\d+$/.test(t)) return t + unit;
    return t || null;
  }
  function applyToRoot(s) {
    const root3 = document.documentElement;
    let changed = false;
    const setAttr = (name, value) => {
      if (root3.getAttribute(name) === value) return;
      if (value == null) root3.removeAttribute(name);
      else root3.setAttribute(name, value);
      changed = true;
    };
    const setVar2 = (name, value) => {
      if ((root3.style.getPropertyValue(name).trim() || null) === value) return;
      if (value == null) root3.style.removeProperty(name);
      else root3.style.setProperty(name, value);
      changed = true;
    };
    const src = s;
    for (const key in ATTRS) {
      if (!(key in src)) continue;
      const a = ATTRS[key];
      const v = src[key];
      let value;
      if (a.kind === "tri") value = isAuto(v) ? "auto" : flag(v);
      else if (a.kind === "bool") value = v == null ? a.def : flag(v);
      else value = v != null && a.values.indexOf(String(v)) >= 0 ? String(v) : a.def;
      setAttr(a.attr, value);
    }
    for (const key in VARS) {
      if (!(key in src)) continue;
      const [name, unit, def] = VARS[key];
      const v = src[key];
      let value = isAuto(v) ? def : withUnit(v, unit);
      if (key === "cols" && value != null) value = String(Math.max(1, Math.min(2, parseInt(value, 10) || 1)));
      setVar2(name, value);
    }
    if ("paperStyle" in src) {
      const own = {};
      for (const part of String(src.paperStyle || "").split(";")) {
        const i = part.indexOf(":");
        const name = part.slice(0, i).trim();
        if (i > 0 && PAPER_PROPS.indexOf(name) >= 0) own[name] = part.slice(i + 1).trim();
      }
      for (const name of PAPER_PROPS) setVar2(name, own[name] || null);
    }
    if ("inkColors" in src) {
      const own = {};
      for (const part of String(src.inkColors || "").split(";")) {
        const i = part.indexOf(":");
        const name = part.slice(0, i).trim();
        if (i > 0 && INK_PROPS.indexOf(name) >= 0) own[name] = part.slice(i + 1).trim();
      }
      for (const name of INK_PROPS) setVar2(name, own[name] || null);
    }
    if ("fontWeight" in src) {
      const fw = src.fontWeight;
      if (isAuto(fw)) {
        setVar2("--yy-fw", null);
        setAttr("data-yy-fw", null);
      } else {
        const n = Math.round(Number(fw));
        if (isFinite(n) && n >= 100 && n <= 900) {
          setVar2("--yy-fw", String(n));
          setAttr("data-yy-fw", "1");
        } else {
          setVar2("--yy-fw", null);
          setAttr("data-yy-fw", null);
        }
      }
    }
    if ("font" in src) {
      const f = src.font;
      if (isAuto(f)) {
        setVar2("--yy-font", null);
        setVar2("--yy-font-en", null);
        setAttr("data-yy-font", null);
      } else if (String(f) === "publisher") {
        setVar2("--yy-font", null);
        setVar2("--yy-font-en", null);
        setAttr("data-yy-font", "publisher");
      } else {
        const str = String(f);
        const k = FONTS[str] ? str : keywordOf(str);
        setVar2("--yy-font", k ? FONTS[k][0] : str);
        setVar2("--yy-font-en", k ? FONTS[k][1] : latinStackOf(str));
        setAttr("data-yy-font", "1");
      }
    }
    return changed;
  }
  function keywordOf(stack) {
    const t = stack.replace(/\s+/g, "");
    for (const k in FONTS) if (FONTS[k][0] === t) return k;
    return null;
  }
  function latinStackOf(stack) {
    return stack.replace(/,\s*var\(--yy-(?:serif|kaiti|wenkai|p-font)\)\s*$/, ", var(--yy-latin-serif)");
  }
  function normalizeRoot() {
    const root3 = document.documentElement;
    const fw = root3.style.getPropertyValue("--yy-fw").trim();
    if (fw) root3.setAttribute("data-yy-fw", "1");
    else root3.removeAttribute("data-yy-fw");
    const f = root3.style.getPropertyValue("--yy-font").trim();
    if (!f) {
      if (root3.getAttribute("data-yy-font") !== "publisher") {
        root3.removeAttribute("data-yy-font");
      }
      return;
    }
    root3.setAttribute("data-yy-font", "1");
    if (root3.style.getPropertyValue("--yy-font-en").trim()) return;
    const k = keywordOf(f);
    root3.style.setProperty("--yy-font-en", k ? FONTS[k][1] : latinStackOf(f));
  }
  function currentSettings() {
    const root3 = document.documentElement;
    const out = {};
    for (const key in ATTRS) out[key] = root3.getAttribute(ATTRS[key].attr);
    for (const key in VARS) out[key] = root3.style.getPropertyValue(VARS[key][0]).trim() || null;
    const f = root3.style.getPropertyValue("--yy-font").trim();
    out.font = f ? keywordOf(f) || f : root3.getAttribute("data-yy-font") === "publisher" ? "publisher" : null;
    out.fontWeight = root3.style.getPropertyValue("--yy-fw").trim() || null;
    return out;
  }

  // src/bubbles.ts
  var original = null;
  var OPEN = '\u201C"\u300C\u300E';
  var CLOSE = '\u201D"\u300D\u300F';
  var BLOCKS = ["P", "DIV", "LI", "BLOCKQUOTE", "DD"];
  function content2() {
    return document.getElementById("yy-content") || document.body;
  }
  function utf16(text, chars) {
    let n = 0;
    let k = 0;
    for (const ch of text) {
      if (k >= chars) break;
      n += ch.length;
      k++;
    }
    return n;
  }
  function place(s, o) {
    const nodes = textNodes(s);
    let left = o;
    for (const t of nodes) {
      if (left <= t.data.length) return { node: t, offset: left };
      left -= t.data.length;
    }
    const last = nodes[nodes.length - 1];
    return last ? { node: last, offset: last.data.length } : null;
  }
  function blockOf2(n) {
    const root3 = content2();
    for (let el2 = n.parentElement; el2 && el2 !== root3; el2 = el2.parentElement) {
      if (BLOCKS.indexOf(el2.nodeName) >= 0) return el2;
    }
    return null;
  }
  function quoteRange(l) {
    const first = sentenceText(l.first);
    let from = utf16(first, Math.max(0, l.start - 1));
    if (!OPEN.includes(first.charAt(from))) from = utf16(first, l.start);
    let to;
    let endS = l.first;
    if (l.last === l.first) {
      to = utf16(first, l.end);
      if (CLOSE.includes(first.charAt(to))) to += 1;
    } else {
      endS = l.last;
      const last = sentenceText(l.last);
      let k = -1;
      for (const c of CLOSE) {
        const i = last.indexOf(c);
        if (i >= 0 && (k < 0 || i < k)) k = i;
      }
      to = k >= 0 ? k + 1 : last.length;
    }
    const a = place(l.first, from);
    const b = place(endS, to);
    return a && b ? { a, b } : null;
  }
  function cut(r, block) {
    let f = r.cloneContents();
    let n = r.commonAncestorContainer;
    if (n.nodeType !== Node.ELEMENT_NODE) n = n.parentNode;
    for (; n && n !== block; n = n.parentNode) {
      const wrap = n.cloneNode(false);
      wrap.appendChild(f);
      f = document.createDocumentFragment();
      f.appendChild(wrap);
    }
    return f;
  }
  function textOf(f) {
    return (f.textContent || "").replace(/\s+/g, "");
  }
  function isTag(text) {
    return text.length > 0 && text.length <= 14 && /[：:，,]$/.test(text) && !/[。！？.!?]/.test(text);
  }
  function boldName(f, who) {
    const w = document.createTreeWalker(f, NodeFilter.SHOW_TEXT, null);
    for (let t = w.nextNode(); t; t = w.nextNode()) {
      const i = t.data.indexOf(who);
      if (i < 0) continue;
      const r = document.createRange();
      r.setStart(t, i);
      r.setEnd(t, i + who.length);
      r.surroundContents(document.createElement("b"));
      return true;
    }
    return false;
  }
  function el(tag, cls) {
    const e = document.createElement(tag);
    e.className = cls;
    return e;
  }
  function hideChar(t, index) {
    if (index < 0 || index >= t.data.length) return;
    const r = document.createRange();
    r.setStart(t, index);
    r.setEnd(t, index + 1);
    const span = document.createElement("span");
    span.className = "yy-bq-q";
    r.surroundContents(span);
  }
  function hideOuterQuotes(f) {
    const nodes = [];
    const w = document.createTreeWalker(f, NodeFilter.SHOW_TEXT, null);
    for (let t = w.nextNode(); t; t = w.nextNode()) {
      if (t.data.length) nodes.push(t);
    }
    if (!nodes.length) return;
    const first = nodes.find((t) => t.data.trim().length > 0);
    const last = [...nodes].reverse().find((t) => t.data.trim().length > 0);
    if (!first || !last) return;
    const openIdx = first.data.search(/\S/);
    const closeMatch = last.data.match(/(\S)\s*$/);
    const closeIdx = closeMatch ? last.data.lastIndexOf(closeMatch[1]) : -1;
    const hasOpen = openIdx >= 0 && OPEN.includes(first.data.charAt(openIdx));
    const hasClose = closeIdx >= 0 && CLOSE.includes(last.data.charAt(closeIdx));
    if (hasClose && !(first === last && closeIdx === openIdx)) hideChar(last, closeIdx);
    if (hasOpen) hideChar(first, openIdx);
  }
  function hideTagDelimiter(f) {
    const nodes = [];
    const w = document.createTreeWalker(f, NodeFilter.SHOW_TEXT, null);
    for (let t = w.nextNode(); t; t = w.nextNode()) {
      if (t.data.trim().length) nodes.push(t);
    }
    const last = nodes[nodes.length - 1];
    if (!last) return;
    const m = last.data.match(/([：:，,])\s*$/);
    if (!m) return;
    const idx = last.data.lastIndexOf(m[1]);
    if (idx >= 0) hideChar(last, idx);
  }
  function bubble(l, index, quote, tag, cont) {
    const who = l.who;
    const q = el("div", "yy-bq" + (l.right ? " yy-bq-r" : "") + (cont ? " yy-bq-cont" : ""));
    q.setAttribute("data-yy-line", String(index));
    q.style.setProperty("--yy-c", l.color);
    if (!cont || tag) {
      const nm = el("div", "yy-bq-nm");
      if (tag) {
        hideTagDelimiter(tag);
        if (!boldName(tag, who)) {
          const b = el("b", "yy-bq-who");
          b.textContent = who;
          nm.appendChild(b);
        }
        nm.appendChild(tag);
      } else {
        const b = el("b", "yy-bq-who");
        b.textContent = who;
        nm.appendChild(b);
      }
      q.appendChild(nm);
    }
    const av = el("span", "yy-bq-av");
    av.setAttribute("aria-hidden", "true");
    av.textContent = l.avatar;
    const bx = el("div", "yy-bq-bx");
    const bu = el("div", "yy-bq-bu");
    hideOuterQuotes(quote);
    bu.appendChild(quote);
    bx.appendChild(bu);
    q.appendChild(av);
    q.appendChild(bx);
    return q;
  }
  function rebuild(block, lines) {
    const out = [];
    const cursor = document.createRange();
    cursor.setStart(block, 0);
    let lastWho;
    const narration = (f) => {
      if (!textOf(f)) return;
      const p = block.cloneNode(false);
      p.removeAttribute("id");
      p.classList.add("yy-bn");
      p.appendChild(f);
      out.push(p);
      lastWho = void 0;
    };
    for (const { l, i } of lines) {
      const q = quoteRange(l);
      if (!q) continue;
      const before2 = document.createRange();
      before2.setStart(cursor.startContainer, cursor.startOffset);
      before2.setEnd(q.a.node, q.a.offset);
      const pre = cut(before2, block);
      const preText = textOf(pre);
      let tag = null;
      if (preText && l.who && isTag(preText)) tag = pre;
      else narration(pre);
      const qr = document.createRange();
      qr.setStart(q.a.node, q.a.offset);
      qr.setEnd(q.b.node, q.b.offset);
      const cont = !tag && lastWho !== void 0 && lastWho === l.who && !!l.who;
      out.push(bubble(l, i, cut(qr, block), tag, cont));
      lastWho = l.who;
      cursor.setStart(q.b.node, q.b.offset);
    }
    const after = document.createRange();
    after.setStart(cursor.startContainer, cursor.startOffset);
    after.setEnd(block, block.childNodes.length);
    narration(cut(after, block));
    if (!out.length) return;
    if (block.id) out[0].id = block.id;
    block.replaceWith(...out);
  }
  function bubbleHit(target) {
    if (!target || !target.closest) return null;
    const q = target.closest(".yy-bq");
    if (!q) return null;
    const line = Number(q.getAttribute("data-yy-line"));
    if (!isFinite(line)) return null;
    if (target.closest(".yy-bq-av") || target.closest(".yy-bq-who")) return { line, choice: null };
    return null;
  }
  function setBubbles(lines) {
    const root3 = content2();
    const restored = original != null;
    if (original != null) {
      root3.innerHTML = original;
      original = null;
      document.documentElement.removeAttribute("data-yy-bubbles");
      if (!lines || !lines.length) return true;
      reindex();
    }
    if (!lines || !lines.length) return false;
    const attributed = lines.map((l, i) => ({ l, i })).filter(({ l }) => Boolean(l.who && l.who.trim()));
    if (!attributed.length) return restored;
    original = root3.innerHTML;
    document.documentElement.setAttribute("data-yy-bubbles", "1");
    const byBlock = /* @__PURE__ */ new Map();
    for (const { l, i } of attributed.sort((x, y) => x.l.first - y.l.first || x.l.start - y.l.start)) {
      const q = quoteRange(l);
      if (!q) continue;
      const b = blockOf2(q.a.node);
      if (!b || b !== blockOf2(q.b.node)) continue;
      if (!byBlock.has(b)) byBlock.set(b, []);
      byBlock.get(b).push({ l, i });
    }
    if (!byBlock.size) {
      original = null;
      document.documentElement.removeAttribute("data-yy-bubbles");
      return restored;
    }
    byBlock.forEach((ls, b) => rebuild(b, ls));
    return true;
  }

  // src/summary.ts
  function copyForUi() {
    const ui = document.documentElement.getAttribute("data-yy-ui") || "zh";
    if (ui === "en") {
      return {
        title: "Chapter Summary",
        subtitle: "Quick guide",
        loadingSub: "Reading\u2026",
        generate: "Summarize this chapter",
        regen: "Redo",
        remove: "Remove",
        hideAll: "Hide all",
        noShow: "Hide all",
        collapse: "Collapse",
        stop: "Stop",
        retry: "Retry",
        expand: "Chapter summary"
      };
    }
    if (ui === "zh-Hant") {
      return {
        title: "\u672C\u7AE0\u6458\u8981",
        subtitle: "\u66F8\u4F34\u901F\u89BD",
        loadingSub: "\u6B63\u5728\u68B3\u7406\u2026",
        generate: "\u751F\u6210\u672C\u7AE0\u6458\u8981",
        regen: "\u91CD\u5BEB",
        remove: "\u79FB\u9664",
        hideAll: "\u5168\u90E8\u96B1\u85CF",
        noShow: "\u5168\u90E8\u96B1\u85CF",
        collapse: "\u6536\u8D77",
        stop: "\u505C\u6B62",
        retry: "\u91CD\u8A66",
        expand: "\u5C55\u958B\u672C\u7AE0\u6458\u8981"
      };
    }
    return {
      title: "\u672C\u7AE0\u6458\u8981",
      subtitle: "\u4E66\u4F34\u901F\u89C8",
      loadingSub: "\u6B63\u5728\u68B3\u7406\u2026",
      generate: "\u751F\u6210\u672C\u7AE0\u6458\u8981",
      regen: "\u91CD\u5199",
      remove: "\u79FB\u9664",
      hideAll: "\u5168\u90E8\u9690\u85CF",
      noShow: "\u5168\u90E8\u9690\u85CF",
      collapse: "\u6536\u8D77",
      stop: "\u505C\u6B62",
      retry: "\u91CD\u8BD5",
      expand: "\u5C55\u5F00\u672C\u7AE0\u6458\u8981"
    };
  }
  var currentState = null;
  var cardEl = null;
  var lastMode = "none";
  var lastRenderKey = "";
  function contentEl() {
    return document.getElementById("yy-content") || document.body;
  }
  function canMount(content5) {
    if (content5.getAttribute("data-kind") === "image") return false;
    return !!content5.querySelector(".s");
  }
  function mountAnchor(content5) {
    const meta = content5.querySelector(".yy-meta");
    if (meta && content5.contains(meta)) {
      const parent = meta.parentElement;
      if (parent && parent !== content5 && parent.nodeName === "HEADER") return parent;
      return meta;
    }
    const title = content5.querySelector(".yy-t");
    if (title && content5.contains(title)) {
      const parent = title.parentElement;
      if (parent && parent !== content5 && parent.nodeName === "HEADER") return parent;
      return title;
    }
    const first = content5.firstElementChild;
    if (first && (/^H[1-6]$/.test(first.nodeName) || first.nodeName === "HEADER")) {
      return first;
    }
    return null;
  }
  function ensureMounted(content5) {
    if (cardEl && content5.contains(cardEl)) return cardEl;
    const existing = content5.querySelector("aside.yy-ch-summary");
    if (existing) {
      cardEl = existing;
      return existing;
    }
    const el2 = document.createElement("aside");
    el2.className = "yy-ch-summary";
    el2.setAttribute("data-yy-summary", "1");
    el2.setAttribute("contenteditable", "false");
    const anchor = mountAnchor(content5);
    if (anchor) anchor.insertAdjacentElement("afterend", el2);
    else content5.insertBefore(el2, content5.firstChild);
    cardEl = el2;
    return el2;
  }
  function removeCard() {
    const existing = cardEl || contentEl().querySelector("aside.yy-ch-summary");
    cardEl = null;
    lastMode = "none";
    lastRenderKey = "";
    if (existing && existing.parentNode) {
      existing.parentNode.removeChild(existing);
      return true;
    }
    return false;
  }
  function makeSummaryIcon(size, loading) {
    const icon = document.createElement("span");
    icon.className = (size === "sm" ? "yy-ch-sum-icon yy-ch-sum-icon-sm" : "yy-ch-sum-icon") + (loading ? " yy-ch-sum-icon-pulse" : "");
    icon.setAttribute("aria-hidden", "true");
    for (let i = 0; i < 3; i++) {
      icon.appendChild(document.createElement("i"));
    }
    return icon;
  }
  function makeActionButton(label, action, extraClass = "") {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = extraClass ? "yy-ch-sum-btn ".concat(extraClass) : "yy-ch-sum-btn";
    btn.setAttribute("data-yy-summary-action", action);
    btn.textContent = label;
    return btn;
  }
  function setChapterSummary(state2) {
    currentState = state2;
    return render();
  }
  function remountChapterSummary() {
    if (!currentState || !currentState.enabled) return;
    cardEl = null;
    lastMode = "none";
    lastRenderKey = "";
    render();
  }
  function render() {
    const content5 = contentEl();
    if (!currentState || !currentState.enabled || !canMount(content5)) {
      return removeCard();
    }
    const text = (currentState.text || "").trim();
    const loading = !!currentState.loading;
    const error = (currentState.error || "").trim();
    const collapsed = !!currentState.collapsed && !loading && !error;
    const copy = copyForUi();
    const wantPill = !text && !loading && !error || !!text && collapsed;
    const nextMode = wantPill ? "pill" : "card";
    const el2 = ensureMounted(content5);
    const prevHeight = el2.offsetHeight;
    if (nextMode === "card" && lastMode === "card" && loading && text) {
      const body = el2.querySelector(".yy-ch-sum-text");
      if (body && el2.getAttribute("data-yy-sum-state") === "streaming") {
        if (body.textContent !== text) body.textContent = text;
        return Math.abs(el2.offsetHeight - prevHeight) > 1;
      }
    }
    const renderKey = "".concat(nextMode, "|").concat(loading ? 1 : 0, "|").concat(collapsed ? 1 : 0, "|").concat(error, "|").concat(text, "|").concat(copy.title);
    if (renderKey === lastRenderKey && el2.childNodes.length > 0) {
      return false;
    }
    lastRenderKey = renderKey;
    lastMode = nextMode;
    el2.textContent = "";
    if (nextMode === "pill") {
      el2.className = "yy-ch-summary yy-ch-summary-pill-row";
      el2.setAttribute("data-yy-sum-state", text ? "collapsed" : "empty");
      const pill = document.createElement("button");
      pill.type = "button";
      pill.className = "yy-ch-sum-pill";
      pill.setAttribute("data-yy-summary-action", text ? "expand" : "generate");
      pill.appendChild(makeSummaryIcon("sm", false));
      const lbl = document.createElement("span");
      lbl.className = "yy-ch-sum-pill-lbl";
      lbl.textContent = text ? copy.expand : copy.generate;
      pill.appendChild(lbl);
      el2.appendChild(pill);
      el2.appendChild(makeActionButton(copy.noShow, "hideAll", "yy-ch-sum-pill-hide"));
      return Math.abs(el2.offsetHeight - prevHeight) > 1 || prevHeight === 0;
    }
    el2.className = "yy-ch-summary yy-ch-summary-card";
    el2.setAttribute("data-yy-sum-state", loading ? text ? "streaming" : "skeleton" : error ? "error" : "ready");
    const wave = document.createElement("span");
    wave.className = "yy-ch-sum-wave";
    wave.setAttribute("aria-hidden", "true");
    el2.appendChild(wave);
    const head = document.createElement("div");
    head.className = "yy-ch-sum-head";
    const brand = document.createElement("div");
    brand.className = "yy-ch-sum-brand";
    brand.appendChild(makeSummaryIcon("md", loading));
    const titleWrap = document.createElement("div");
    titleWrap.className = "yy-ch-sum-titles";
    const title = document.createElement("span");
    title.className = "yy-ch-sum-title";
    title.textContent = copy.title;
    titleWrap.appendChild(title);
    const sub = document.createElement("span");
    sub.className = "yy-ch-sum-sub";
    sub.textContent = loading ? copy.loadingSub : copy.subtitle;
    titleWrap.appendChild(sub);
    brand.appendChild(titleWrap);
    head.appendChild(brand);
    const actions = document.createElement("div");
    actions.className = loading || error ? "yy-ch-sum-actions yy-ch-sum-actions-always" : "yy-ch-sum-actions";
    if (loading) {
      actions.appendChild(makeActionButton(copy.stop, "cancel"));
    } else if (error) {
      actions.appendChild(makeActionButton(copy.retry, "generate"));
      actions.appendChild(makeActionButton(copy.collapse, "collapse"));
    } else {
      actions.appendChild(makeActionButton(copy.regen, "regenerate"));
      actions.appendChild(makeActionButton(copy.remove, "delete", "yy-ch-sum-btn-danger"));
      actions.appendChild(makeActionButton(copy.hideAll, "hideAll"));
      actions.appendChild(makeActionButton(copy.collapse, "collapse"));
    }
    head.appendChild(actions);
    el2.appendChild(head);
    if (loading && !text) {
      const sk = document.createElement("div");
      sk.className = "yy-ch-sum-skel";
      sk.innerHTML = '<span style="width:100%"></span><span style="width:86%"></span><span style="width:60%"></span>';
      el2.appendChild(sk);
    } else if (error) {
      const err = document.createElement("p");
      err.className = "yy-ch-sum-error";
      err.textContent = error;
      el2.appendChild(err);
    } else {
      const p = document.createElement("p");
      p.className = "yy-ch-sum-text";
      p.textContent = text;
      el2.appendChild(p);
    }
    return Math.abs(el2.offsetHeight - prevHeight) > 1 || prevHeight === 0;
  }
  var VALID_ACTIONS = /* @__PURE__ */ new Set([
    "generate",
    "regenerate",
    "delete",
    "collapse",
    "expand",
    "hideAll",
    "cancel"
  ]);
  function summaryHit(el2) {
    if (!el2 || !el2.closest) return { inside: false, action: null };
    const box = el2.closest(".yy-ch-summary");
    if (!box) return { inside: false, action: null };
    const btn = el2.closest("[data-yy-summary-action]");
    const raw = btn ? btn.getAttribute("data-yy-summary-action") : null;
    const action = raw && VALID_ACTIONS.has(raw) ? raw : null;
    return { inside: true, action };
  }

  // src/taps.ts
  var LONG_PRESS_MS = 500;
  var DOUBLE_CLICK_MS = 280;
  var DOUBLE_CLICK_DIST_MOUSE = 12;
  var DOUBLE_CLICK_DIST_TOUCH = 28;
  var content3;
  var down = null;
  var pending2 = null;
  var lastStepTap = null;
  var isScrollAnimating = () => false;
  var now2 = () => window.performance && performance.now ? performance.now() : Date.now();
  function scrollableTableOf(el2) {
    if (!el2 || !(el2 instanceof Element)) return null;
    const wrap = el2.closest(".yy-md-table-x, .yy-md-table-scroll");
    if (!wrap) return null;
    if (wrap.scrollWidth > wrap.clientWidth + 1 || wrap.scrollHeight > wrap.clientHeight + 1) return wrap;
    return null;
  }
  function canScrollTableAt(x, y, dx = 0) {
    const el2 = document.elementFromPoint(x, y);
    const wrap = scrollableTableOf(el2);
    if (!wrap) return false;
    const maxX = wrap.scrollWidth - wrap.clientWidth;
    if (maxX <= 1) return false;
    if (dx > 0) return wrap.scrollLeft < maxX - 1;
    if (dx < 0) return wrap.scrollLeft > 1;
    return true;
  }
  function onWheel(e) {
    const wrap = scrollableTableOf(e.target);
    if (!wrap) return;
    const absX = Math.abs(e.deltaX);
    const absY = Math.abs(e.deltaY);
    if (absX > absY && absX > 0) {
      const maxX = wrap.scrollWidth - wrap.clientWidth;
      if (maxX > 1) {
        const canConsume = e.deltaX > 0 && wrap.scrollLeft < maxX - 1 || e.deltaX < 0 && wrap.scrollLeft > 1;
        if (canConsume) {
          wrap.scrollLeft = Math.max(0, Math.min(maxX, wrap.scrollLeft + e.deltaX));
          e.preventDefault();
          e.stopPropagation();
        }
      }
    } else if (absY > 0 && wrap.classList.contains("yy-md-table-scroll")) {
      const maxY2 = wrap.scrollHeight - wrap.clientHeight;
      if (maxY2 > 1) {
        const canConsume = e.deltaY > 0 && wrap.scrollTop < maxY2 - 1 || e.deltaY < 0 && wrap.scrollTop > 1;
        if (canConsume) {
          wrap.scrollTop = Math.max(0, Math.min(maxY2, wrap.scrollTop + e.deltaY));
          e.preventDefault();
          e.stopPropagation();
        }
      }
    }
  }
  function hasSelection() {
    if (hasTouchSelection()) return true;
    const s = window.getSelection ? window.getSelection() : null;
    return !!s && !s.isCollapsed && s.toString().length > 0;
  }
  function linkOf(el2) {
    const a = el2 && el2.closest ? el2.closest("a") : null;
    if (!a) return null;
    const target = a.getAttribute("data-yy-target");
    if (target != null) {
      if (!a.classList.contains("yy-noteref")) return { target };
      return { target, note: { label: (a.textContent || "").trim(), before: wordsBefore(a) } };
    }
    const ext = a.getAttribute("data-yy-external");
    if (ext != null) return { external: ext };
    return null;
  }
  function wordsBefore(a) {
    const block = a.closest("p, li, div, blockquote, td, h1, h2, h3, h4, h5, h6");
    if (!block) return "";
    const range2 = document.createRange();
    range2.setStart(block, 0);
    range2.setEndBefore(a.closest("sup") || a);
    const text = range2.toString().replace(/\s+/g, " ").replace(/ $/, "");
    const cut2 = Math.max(...["\uFF0C", "\u3002", "\uFF1B", "\uFF1A", "\uFF01", "\uFF1F", "\u3001", ",", ".", ";", ":", "!", "?", "\u201C", "\u201D", '"'].map((p) => text.lastIndexOf(p)));
    const words2 = text.slice(cut2 + 1).trim();
    return words2.length > 16 ? "\u2026" + words2.slice(-16) : words2;
  }
  function caretNode(x, y) {
    const d = document;
    if (d.caretRangeFromPoint) {
      const r = d.caretRangeFromPoint(x, y);
      return r ? r.startContainer : null;
    }
    if (d.caretPositionFromPoint) {
      const p = d.caretPositionFromPoint(x, y);
      return p ? p.offsetNode : null;
    }
    return null;
  }
  function sentenceAt(target, x, y) {
    const direct = sentenceOf(target);
    if (direct != null) return direct;
    if (!target || target === content3 || !content3.contains(target)) return null;
    const n = caretNode(x, y);
    const el2 = n ? n.nodeType === 1 ? n : n.parentElement : null;
    if (!el2 || !target.contains(el2)) return null;
    return sentenceOf(el2);
  }
  function onDown(e) {
    if (isHandleEvent(e.target)) {
      down = null;
      return;
    }
    if (!e.isPrimary) {
      down = null;
      if (pending2 != null) {
        clearTimeout(pending2.timer);
        pending2 = null;
      }
      lastStepTap = null;
      return;
    }
    down = null;
    const previous2 = lastStepTap;
    lastStepTap = null;
    if (previous2 && e.button === 0 && e.pointerType === "mouse" && now2() - previous2.at <= DOUBLE_CLICK_MS && document.documentElement.getAttribute("data-yy-step") === "1" && Math.hypot(previous2.x - e.clientX, previous2.y - e.clientY) <= 6) {
      const target = e.target;
      if (!linkOf(target) && !bubbleHit(target) && sentenceAt(target, e.clientX, e.clientY) === previous2.sentence) {
        post({ type: "doubleTap", sentence: previous2.sentence, x: Math.round(e.clientX), y: Math.round(e.clientY) });
        return;
      }
    }
    if (pending2 != null) {
      const prev = pending2;
      clearTimeout(prev.timer);
      pending2 = null;
      const maxDist = prev.type === "mouse" ? DOUBLE_CLICK_DIST_MOUSE : DOUBLE_CLICK_DIST_TOUCH;
      if (e.button === 0 && Math.hypot(e.clientX - prev.x, e.clientY - prev.y) <= maxDist) {
        const target = e.target;
        if (summaryHit(target).inside) return;
        post({ type: "doubleTap", sentence: sentenceAt(target, e.clientX, e.clientY), x: Math.round(e.clientX), y: Math.round(e.clientY) });
        return;
      }
    }
    if (e.button > 0 || hasSelection()) return;
    const table = scrollableTableOf(e.target);
    down = {
      id: e.pointerId,
      x: e.clientX,
      y: e.clientY,
      t: now2(),
      sx: window.pageXOffset,
      sy: window.pageYOffset,
      table,
      tsx: table ? table.scrollLeft : 0,
      tsy: table ? table.scrollTop : 0,
      type: e.pointerType || "mouse",
      moved: false
    };
  }
  function slop(d) {
    return d.type === "mouse" ? 6 : 10;
  }
  function onMove(e) {
    const d = down;
    if (!d || e.pointerId !== d.id || d.moved) return;
    if (Math.abs(e.clientX - d.x) > slop(d) || Math.abs(e.clientY - d.y) > slop(d)) d.moved = true;
  }
  function onUp(e) {
    if (isHandleEvent(e.target)) {
      down = null;
      return;
    }
    const d = down;
    down = null;
    if (!d || e.pointerId !== d.id) return;
    if (d.moved || now2() - d.t > LONG_PRESS_MS || hasSelection()) return;
    if (Math.abs(e.clientX - d.x) > slop(d) || Math.abs(e.clientY - d.y) > slop(d)) return;
    const root3 = document.documentElement;
    const androidPaged = root3.getAttribute("data-yy-android") === "1" && root3.getAttribute("data-yy-mode") !== "scrolled";
    const movedX = !androidPaged && Math.abs(window.pageXOffset - d.sx) > 4;
    const movedY = Math.abs(window.pageYOffset - d.sy) > 4;
    const tableMoved = !!d.table && (Math.abs(d.table.scrollLeft - d.tsx) > 2 || Math.abs(d.table.scrollTop - d.tsy) > 2);
    if (tableMoved || (movedX || movedY) && !isScrollAnimating()) return;
    const target = e.target;
    const sumHit = summaryHit(target);
    if (sumHit.inside) {
      if (sumHit.action) {
        const sec = parseInt(content3.getAttribute("data-section") || "0", 10) || 0;
        post({ type: "chapterSummary", section: sec, action: sumHit.action });
      }
      return;
    }
    const hit = bubbleHit(target);
    if (hit) {
      post({ type: "bubble", line: hit.line, choice: hit.choice, x: Math.round(e.clientX), y: Math.round(e.clientY) });
      return;
    }
    const link = linkOf(target);
    const msg = {
      type: "tap",
      x: Math.round(e.clientX),
      y: Math.round(e.clientY),
      width: window.innerWidth,
      height: window.innerHeight,
      sentence: link ? sentenceOf(target) : sentenceAt(target, e.clientX, e.clientY),
      link,
      mark: link ? null : markAt(e.clientX, e.clientY),
      word: link ? null : wordAt(e.clientX, e.clientY)
    };
    const stepImmediate = root3.getAttribute("data-yy-step") === "1" && d.type === "mouse" && !translatesOnDoubleTap();
    if (!link && msg.sentence != null && stepImmediate) {
      post(msg);
      lastStepTap = { sentence: msg.sentence, x: e.clientX, y: e.clientY, at: now2() };
    } else if (!link && msg.sentence != null && (d.type === "mouse" || translatesOnDoubleTap())) {
      const timer2 = window.setTimeout(() => {
        pending2 = null;
        if (!hasSelection()) post(msg);
      }, DOUBLE_CLICK_MS);
      pending2 = { timer: timer2, x: e.clientX, y: e.clientY, type: d.type };
    } else {
      post(msg);
    }
  }
  function onCancel(e) {
    if (down && e.pointerId === down.id) down = null;
  }
  function stopLink(e) {
    const t = e.target;
    if (t && t.closest && t.closest("a")) e.preventDefault();
  }
  function onContext(e) {
    const doc = document;
    const r = doc.caretRangeFromPoint ? doc.caretRangeFromPoint(e.clientX, e.clientY) : null;
    const p = r ? pointOf(r.startContainer, r.startOffset, true) : null;
    const t = e.target;
    post({ type: "context", sentence: p ? p.s : sentenceOf(t), offset: p ? p.o : null, x: e.clientX, y: e.clientY });
  }
  function initTaps(c, animating2) {
    content3 = c;
    isScrollAnimating = animating2;
    document.addEventListener("pointerdown", onDown, true);
    document.addEventListener("pointermove", onMove, true);
    document.addEventListener("pointerup", onUp, true);
    document.addEventListener("pointercancel", onCancel, true);
    document.addEventListener("wheel", onWheel, { passive: false, capture: true });
    document.addEventListener("click", stopLink, true);
    document.addEventListener("auxclick", stopLink, true);
    document.addEventListener("dragstart", () => down = null, true);
    window.addEventListener("blur", () => down = null);
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) down = null;
    });
    document.addEventListener("contextmenu", onContext, true);
  }

  // src/compress.ts
  var OPENING = /[“‘「『（《〈【〔〖［｛]/;
  var CW = 320;
  var CH = 240;
  var PEN = 100;
  var BASE = 160;
  var ctx;
  function context() {
    if (ctx === void 0) {
      const c = document.createElement("canvas");
      c.width = CW;
      c.height = CH;
      ctx = c.getContext ? c.getContext("2d", { willReadFrequently: true }) : null;
    }
    return ctx;
  }
  function measure2(font, ch) {
    const c = context();
    if (!c) return null;
    c.font = font;
    const m = c.measureText(ch);
    const w = m.width / 100;
    if (typeof m.actualBoundingBoxRight === "number") {
      const l = -m.actualBoundingBoxLeft / 100;
      const r = m.actualBoundingBoxRight / 100;
      if (l > 5e-3 || r < w - 5e-3) return { w, l, r };
    }
    return raster(c, ch, w);
  }
  function raster(c, ch, w) {
    c.clearRect(0, 0, CW, CH);
    c.fillStyle = "#000";
    c.textBaseline = "alphabetic";
    c.fillText(ch, PEN, BASE);
    let d;
    try {
      d = c.getImageData(0, 0, CW, CH).data;
    } catch (e) {
      return null;
    }
    let lo = CW;
    let hi = -1;
    for (let y = 0; y < CH; y++) {
      const row = y * CW * 4 + 3;
      for (let x = 0; x < lo; x++) {
        if (d[row + x * 4] > 24) {
          lo = x;
          break;
        }
      }
      for (let x = CW - 1; x > hi; x--) {
        if (d[row + x * 4] > 24) {
          hi = x;
          break;
        }
      }
    }
    if (hi < 0) return null;
    return { w, l: (lo - PEN) / 100, r: (hi + 1 - PEN) / 100 };
  }
  var cache = {};
  var fonts = document.fonts;
  if (fonts && fonts.addEventListener) {
    fonts.addEventListener("loadingdone", () => {
      cache = {};
    });
  }
  function nextChar(el2, root3) {
    const w = document.createTreeWalker(root3, NodeFilter.SHOW_TEXT, null);
    w.currentNode = el2;
    for (let t = w.nextNode(); t; t = w.nextNode()) {
      if (el2.contains(t)) continue;
      const m = /\S/.exec(t.data);
      if (m) return m[0];
    }
    return "";
  }
  function fitCompression(content5) {
    if (document.documentElement.getAttribute("data-yy-compress") !== "1") return;
    const els = content5.querySelectorAll(".pz-r, .pz-l");
    if (!els.length) return;
    const memo = fonts && fonts.status === "loading" ? {} : cache;
    const inkOf = (font, ch) => {
      const k = font + "|" + ch;
      return k in memo ? memo[k] : memo[k] = measure2(font, ch);
    };
    const changes = [];
    for (let i = 0; i < els.length; i++) {
      const el2 = els[i];
      const ch = (el2.textContent || "").trim();
      if (!ch) continue;
      const cs = getComputedStyle(el2);
      const font = cs.fontStyle + " " + cs.fontWeight + " 100px " + cs.fontFamily;
      const g = inkOf(font, ch);
      let keep = false;
      if (g) {
        if (el2.classList.contains("pz-r")) {
          keep = g.w - g.r < 0.48;
          const next2 = keep ? "" : nextChar(el2, content5);
          if (next2 && OPENING.test(next2)) {
            const n = inkOf(font, next2);
            keep = !!n && n.l < 0.3;
          }
        } else {
          keep = g.l < 0.48;
        }
      }
      if (el2.classList.contains("yy-pz-keep") !== keep) changes.push(el2);
    }
    for (const el2 of changes) el2.classList.toggle("yy-pz-keep");
  }

  // src/colors.ts
  var layers = [];
  var activeNames = [];
  var styleEl = null;
  var fillsEl2 = null;
  var SAFE_COLOR = /^(?:#[0-9a-fA-F]{6}|rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}(?:\s*,\s*(?:0|1|0?\.\d+))?\s*\))$/;
  function safeColor(v, fallback) {
    const s = String(v || "").trim();
    return SAFE_COLOR.test(s) ? s : fallback;
  }
  function clearHighlights() {
    const reg = registry();
    if (reg) {
      for (const name of activeNames) reg.delete(name);
    }
    activeNames = [];
  }
  function updateStyleSheet() {
    if (!layers.length) {
      if (styleEl) styleEl.textContent = "";
      return;
    }
    if (!styleEl) {
      styleEl = document.createElement("style");
      styleEl.id = "yy-color-rules";
      (document.head || document.documentElement).appendChild(styleEl);
    }
    const rules = [];
    const rootLightVars = [];
    const rootDarkVars = [];
    layers.forEach((layer, idx) => {
      const name = "yy-cr-".concat(idx);
      const lc = safeColor(layer.lightColor, "#255899");
      const dc = safeColor(layer.darkColor, "#7BAEE8");
      const lb = safeColor(layer.lightBg, "rgba(37,88,153,0.14)");
      const db = safeColor(layer.darkBg, "rgba(123,174,232,0.22)");
      const extra = layer.style === "underline" ? ";text-decoration:underline solid currentColor;text-decoration-thickness:1px;text-underline-offset:.22em" : "";
      rules.push("::highlight(".concat(name, "){color:").concat(lc).concat(extra, "}"));
      rules.push(
        'html[data-yy-paper="dark"] ::highlight('.concat(name, '),html[data-yy-paper="kaminight"] ::highlight(').concat(name, "){color:").concat(dc).concat(extra, "}")
      );
      rules.push('html[data-yy-eink="1"] ::highlight('.concat(name, "){color:#000000").concat(extra, "}"));
      if (layer.style === "tint") {
        rootLightVars.push("--yy-cr-bg-".concat(idx, ":").concat(lb));
        rootDarkVars.push("--yy-cr-bg-".concat(idx, ":").concat(db));
      }
    });
    if (rootLightVars.length) {
      rules.push("html{".concat(rootLightVars.join(";"), "}"));
      rules.push('html[data-yy-paper="dark"],html[data-yy-paper="kaminight"]{'.concat(rootDarkVars.join(";"), "}"));
    }
    styleEl.textContent = rules.join("\n");
  }
  function draw2() {
    clearHighlights();
    updateStyleSheet();
    placeFills2();
    const reg = registry();
    const H = Highlight;
    if (!reg || !H || !layers.length) return;
    layers.forEach((layer, idx) => {
      const ranges = [];
      for (const sp of layer.spans) {
        const r = rangeOf(sp.start, sp.end);
        if (r) ranges.push(r);
      }
      if (!ranges.length) return;
      const name = "yy-cr-".concat(idx);
      const hl = new H(...ranges);
      if (typeof layer.priority === "number" && isFinite(layer.priority)) {
        try {
          hl.priority = layer.priority;
        } catch (e) {
        }
      }
      reg.set(name, hl);
      activeNames.push(name);
    });
  }
  function placeFills2() {
    const out = document.createDocumentFragment();
    const dx = window.pageXOffset;
    const dy = window.pageYOffset;
    layers.forEach((layer, idx) => {
      if (layer.style !== "tint") return;
      for (const sp of layer.spans) {
        const r = rangeOf(sp.start, sp.end);
        if (!r) continue;
        for (const b of lineBoxes(r)) {
          const i = document.createElement("i");
          i.style.cssText = "left:".concat(b.left + dx - 1.5, "px;top:").concat(b.top + dy - 1, "px;width:").concat(b.right - b.left + 3, "px;height:").concat(b.bottom - b.top + 2, "px;background-color:var(--yy-cr-bg-").concat(idx, ")");
          out.appendChild(i);
        }
      }
    });
    if (!fillsEl2) {
      if (!out.childNodes.length) return;
      fillsEl2 = document.createElement("yy-cr-fills");
      fillsEl2.setAttribute("aria-hidden", "true");
      document.documentElement.appendChild(fillsEl2);
    }
    while (fillsEl2.firstChild) fillsEl2.removeChild(fillsEl2.firstChild);
    fillsEl2.appendChild(out);
  }
  function setColorLayers(list) {
    layers = Array.isArray(list) ? list.slice() : [];
    draw2();
  }
  function redraw2() {
    if (layers.length || activeNames.length) draw2();
  }

  // src/visible.ts
  function isHiddenElement(el2, content5) {
    let cur = el2;
    while (cur && cur !== content5.parentElement) {
      if (cur.nodeName === "RT" || cur.nodeName === "RP" || cur.nodeName === "YY-TR" || cur.classList && (cur.classList.contains("yy-noteref") || cur.classList.contains("yy-tr") || cur.classList.contains("yy-meta") || cur.classList.contains("yy-ch-summary") || cur.classList.contains("yy-footnote") || cur.classList.contains("yy-md-task") || cur.classList.contains("yy-md-img-fallback") || cur.classList.contains("yy-md-net-img") || cur.classList.contains("yy-continuous-preview"))) {
        return true;
      }
      const cs = getComputedStyle(cur);
      if (cs.display === "none" || cs.visibility === "hidden" || parseFloat(cs.opacity || "1") <= 0.05) {
        return true;
      }
      if (cur === content5) break;
      cur = cur.parentElement;
    }
    return false;
  }
  function activeViewport(content5) {
    if (isPreview) return null;
    if (document.visibilityState === "hidden") return null;
    if (document.documentElement.getAttribute("data-yy-tr-mode") === "only") return null;
    const vw = window.innerWidth;
    const vh = window.innerHeight;
    if (vw <= 2 || vh <= 2) return null;
    if (mode() === "scrolled") {
      const b = band();
      const contentRect = content5.getBoundingClientRect();
      const top = Math.max(b.top, contentRect.top);
      const bottom = Math.min(b.bottom, contentRect.bottom);
      if (bottom - top <= 1) return null;
      return { left: 1, right: vw - 1, top, bottom };
    }
    return { left: 1, right: vw - 1, top: 0, bottom: vh };
  }
  function rectIntersects(r, vp) {
    return r.width > 0.5 && r.height > 0.5 && r.right > vp.left && r.left < vp.right && r.bottom > vp.top && r.top < vp.bottom;
  }
  function getOccludedRects() {
    const els = document.querySelectorAll('[data-yy-occluded="1"]');
    const rects = [];
    for (let i = 0; i < els.length; i++) {
      const r = els[i].getBoundingClientRect();
      if (r.width > 1 && r.height > 1) rects.push(r);
    }
    return rects;
  }
  function rectConservativelyInside(r, vp, occluded) {
    if (r.width <= 0.25 || r.height <= 0.25) return false;
    const cx = (r.left + r.right) * 0.5;
    const cy = (r.top + r.bottom) * 0.5;
    if (cx < vp.left || cx > vp.right || cy < vp.top || cy > vp.bottom) return false;
    for (let i = 0; i < occluded.length; i++) {
      const o = occluded[i];
      if (cx >= o.left && cx <= o.right && cy >= o.top && cy <= o.bottom) return false;
    }
    const ow = Math.min(r.right, vp.right) - Math.max(r.left, vp.left);
    const oh = Math.min(r.bottom, vp.bottom) - Math.max(r.top, vp.top);
    return ow >= r.width * 0.5 && oh >= r.height * 0.5;
  }
  function utf16Step(data, idx) {
    const c = data.charCodeAt(idx);
    if (c >= 55296 && c <= 56319 && idx + 1 < data.length) {
      const next2 = data.charCodeAt(idx + 1);
      if (next2 >= 56320 && next2 <= 57343) return 2;
    }
    return 1;
  }
  function visibleRunsInTextNode(t, vp, occluded, probe) {
    const data = t.data;
    const len = data.length;
    if (len === 0) return [];
    probe.setStart(t, 0);
    probe.setEnd(t, len);
    const bbox = probe.getBoundingClientRect();
    if (!rectIntersects(bbox, vp)) return [];
    const rects = probe.getClientRects();
    if (rects.length > 0) {
      let allIn = true;
      let anyIn = false;
      for (let k = 0; k < rects.length; k++) {
        const r = rects[k];
        if (r.width <= 0.25 || r.height <= 0.25) continue;
        if (rectConservativelyInside(r, vp, occluded)) anyIn = true;
        else allIn = false;
      }
      if (anyIn && allIn) return [[0, len]];
      if (!anyIn) {
        let anyHit = false;
        for (let k = 0; k < rects.length; k++) {
          if (rectIntersects(rects[k], vp)) {
            anyHit = true;
            break;
          }
        }
        if (!anyHit) return [];
      }
    }
    const runs = [];
    let runStart = -1;
    let runEnd = 0;
    function finishRun() {
      if (runStart >= 0) runs.push([runStart, runEnd]);
      runStart = -1;
    }
    function scan(lo, hi) {
      if (hi - lo > 32) {
        probe.setStart(t, lo);
        probe.setEnd(t, hi);
        const box = probe.getBoundingClientRect();
        if (box.right < vp.left || box.left > vp.right || box.bottom < vp.top || box.top > vp.bottom) {
          if (runStart >= 0 && /\S/.test(data.slice(lo, hi))) finishRun();
          return;
        }
        if (box.left < vp.left || box.right > vp.right || box.top < vp.top || box.bottom > vp.bottom) {
          let mid = lo + Math.floor((hi - lo) / 2);
          if (utf16Step(data, mid - 1) === 2) mid++;
          scan(lo, mid);
          scan(mid, hi);
          return;
        }
      }
      for (let i = lo; i < hi; ) {
        const next2 = i + utf16Step(data, i);
        if (data.slice(i, next2).trim()) {
          probe.setStart(t, i);
          probe.setEnd(t, next2);
          const rs = probe.getClientRects();
          let visible = false;
          for (let k = 0; k < rs.length; k++) {
            if (rectConservativelyInside(rs[k], vp, occluded)) {
              visible = true;
              break;
            }
          }
          if (visible) {
            if (runStart < 0) runStart = i;
            runEnd = next2;
          } else {
            finishRun();
          }
        }
        i = next2;
      }
    }
    scan(0, len);
    finishRun();
    return runs;
  }
  function computeVisibleSpans(content5) {
    const vp = activeViewport(content5);
    if (!vp) return [];
    const { first, last } = viewportSentences();
    if (last < first) return [];
    const occluded = getOccludedRects();
    const probe = document.createRange();
    const raw = [];
    const sentenceLengths = [];
    for (let s = first; s <= last; s++) {
      const frags2 = fragmentsOf(s);
      if (!frags2.length) {
        sentenceLengths[s] = 0;
        continue;
      }
      let maybeVisible = false;
      for (const f of frags2) {
        if (!content5.contains(f)) continue;
        const r = f.getBoundingClientRect();
        if (rectIntersects(r, vp)) {
          maybeVisible = true;
          break;
        }
      }
      if (!maybeVisible) continue;
      let baseOff = 0;
      for (const t of textNodes(s)) {
        const nodeLen = t.data.length;
        if (nodeLen > 0 && content5.contains(t) && !isHiddenElement(t.parentElement, content5)) {
          const runs = visibleRunsInTextNode(t, vp, occluded, probe);
          for (const [lo, hi] of runs) {
            if (hi > lo) {
              raw.push({
                start: { s, o: baseOff + lo },
                end: { s, o: baseOff + hi }
              });
            }
          }
        }
        baseOff += nodeLen;
      }
      sentenceLengths[s] = baseOff;
    }
    if (!raw.length) return [];
    const merged = [raw[0]];
    for (let k = 1; k < raw.length; k++) {
      const cur = raw[k];
      const prev = merged[merged.length - 1];
      let touching2 = false;
      if (cur.start.s < prev.end.s || cur.start.s === prev.end.s && cur.start.o <= prev.end.o) {
        touching2 = true;
      } else if (cur.start.s > prev.end.s && cur.start.o === 0) {
        const prevLen = sentenceLengths[prev.end.s] || 0;
        if (prev.end.o >= prevLen) {
          touching2 = true;
          for (let mid = prev.end.s + 1; mid < cur.start.s; mid++) {
            const length = sentenceLengths[mid];
            const hasText = length === void 0 ? textNodes(mid).some((t) => t.length > 0) : length > 0;
            if (hasText) {
              touching2 = false;
              break;
            }
          }
        }
      }
      if (touching2) {
        if (cur.end.s > prev.end.s || cur.end.s === prev.end.s && cur.end.o > prev.end.o) {
          prev.end = cur.end;
        }
      } else {
        merged.push(cur);
      }
    }
    return merged;
  }

  // src/main.ts
  var VERSION = "0.1.0";
  var root2 = document.documentElement;
  var content4 = document.getElementById("yy-content") || document.body;
  var section = parseInt(content4.getAttribute("data-section") || "0", 10) || 0;
  var ready = false;
  var lastGeometry = "";
  var layoutGeneration = 0;
  var lastVisibleKey = "";
  var lastConfirmedVisibleKey = "";
  var dwellTimer = 0;
  function dwellThresholdMs() {
    const custom = window.__yyDwellMs;
    return typeof custom === "number" && custom >= 0 ? custom : 1e3;
  }
  function cancelDwellTimer() {
    if (dwellTimer) {
      clearTimeout(dwellTimer);
      dwellTimer = 0;
    }
  }
  function scheduleDwellConfirm(gen) {
    cancelDwellTimer();
    if (!ready || isPreview || document.visibilityState === "hidden") return;
    dwellTimer = window.setTimeout(() => {
      dwellTimer = 0;
      if (!ready || isPreview || document.visibilityState === "hidden") return;
      if (gen !== layoutGeneration) return;
      const spans = computeVisibleSpans(content4);
      if (!spans.length) return;
      const key = layoutGeneration + "|" + JSON.stringify(spans);
      if (key === lastConfirmedVisibleKey) return;
      lastConfirmedVisibleKey = key;
      post({ type: "visibleTextRanges", section, layoutGeneration, spans, confirmed: true });
    }, dwellThresholdMs());
  }
  var lastAnchor = null;
  var settled = { x: 0, y: 0 };
  var pinnedToStart = true;
  function isAtStart() {
    return mode() === "paginated" ? window.pageXOffset <= 1 : window.pageYOffset <= start() + 1;
  }
  function geometry() {
    const s = state;
    return {
      section,
      pageCount: s.pageCount,
      pageWidth: s.W,
      pageHeight: s.H,
      sentencePages: s.sentencePages.slice(),
      pageFirstSentence: s.pageFirstSentence.slice(),
      layoutGeneration
    };
  }
  function postVisibleTextRanges(force = false) {
    if (!ready || isPreview) return;
    const spans = computeVisibleSpans(content4);
    const key = layoutGeneration + "|" + JSON.stringify(spans);
    if (!force && key === lastVisibleKey) return;
    lastVisibleKey = key;
    post({ type: "visibleTextRanges", section, layoutGeneration, spans, confirmed: false });
    scheduleDwellConfirm(layoutGeneration);
  }
  function anchorNow() {
    if (lastAnchor && document.contains(lastAnchor.node)) return lastAnchor;
    if (ready && mode() === "paginated") return captureAnchor(Math.round(settled.x / state.W));
    return captureAnchor();
  }
  function measure3() {
    fitCompression(content4);
    measure();
  }
  function relayout(anchor, always, keepAtStart = false) {
    cancelPending();
    const t0 = performance.now();
    measure3();
    if (keepAtStart && pinnedToStart) {
      if (mode() === "paginated") scrollToPage(0, false);
      else window.scrollTo(0, start());
      lastAnchor = null;
    } else {
      restoreAnchor(anchor);
      lastAnchor = anchor;
    }
    settled = { x: window.pageXOffset, y: window.pageYOffset };
    clearTarget();
    onResize();
    refresh();
    placeSource();
    placeFills();
    placeHandles();
    placeFills2();
    drawGlosses();
    if (ready && mode() === "scrolled") postScroll(true);
    layoutGeneration += 1;
    const g = geometry();
    const key = JSON.stringify(__spreadProps(__spreadValues({}, g), { layoutGeneration: 0 }));
    const changed = key !== lastGeometry;
    lastGeometry = key;
    if (ready && (always || changed)) post(__spreadValues({ type: "layout" }, g));
    if (ready) {
      postPageIfChanged();
      postVisibleTextRanges(true);
    }
    const ms = performance.now() - t0;
    if (ms > 100) log("debug", "relayout took " + Math.round(ms) + "ms for " + g.pageCount + " pages");
  }
  var pendingAnchor;
  var pendingKeepStart = false;
  var pendingTimer = 0;
  function cancelPending() {
    if (pendingTimer) clearTimeout(pendingTimer);
    pendingTimer = 0;
    pendingAnchor = void 0;
    pendingKeepStart = false;
  }
  function requestRelayout(delay, keepAtStart = false) {
    if (!ready) return;
    invalidateViewportSentences();
    if (keepAtStart && pinnedToStart && isAtStart()) pendingKeepStart = true;
    if (pendingAnchor === void 0) pendingAnchor = anchorNow();
    if (pendingTimer) return;
    pendingTimer = window.setTimeout(() => {
      const a = pendingAnchor === void 0 ? anchorNow() : pendingAnchor;
      const keepStart = pendingKeepStart;
      pendingTimer = 0;
      pendingAnchor = void 0;
      pendingKeepStart = false;
      relayout(a, false, keepStart);
    }, delay);
  }
  var settleTimer = 0;
  var postedPage2 = 0;
  var lastScrollPost = 0;
  var scrollPostTimer = 0;
  var lastScrollMsg = { sentence: null, progress: -1 };
  function postPageIfChanged() {
    if (mode() !== "paginated" || paging() !== "snap") return;
    const p = currentPage();
    if (p !== postedPage2) {
      postedPage2 = p;
      post({ type: "page", page: p });
    }
  }
  function scrollProgress() {
    const start2 = start();
    const max = end() - start2 - window.innerHeight;
    return max > 0 ? Math.max(0, Math.min(1, (window.pageYOffset - start2) / max)) : 0;
  }
  function postScroll(final) {
    lastScrollPost = performance.now();
    const sentence = firstVisibleSentence();
    const progress = Math.round(scrollProgress() * 1e4) / 1e4;
    const prev = lastScrollMsg;
    const moved = Math.abs(progress - prev.progress) >= (final ? 1e-4 : 0.01);
    if (sentence === prev.sentence && !moved) return;
    lastScrollMsg = { sentence, progress };
    post({ type: "scroll", sentence, progress });
  }
  function onSettle2() {
    settleTimer = 0;
    clearTarget();
    const x = window.pageXOffset;
    const y = window.pageYOffset;
    if (Math.abs(x - settled.x) > 0.5 || Math.abs(y - settled.y) > 0.5) {
      settled = { x, y };
      pinnedToStart = isAtStart();
      lastAnchor = pinnedToStart ? null : captureAnchor();
      if (pendingTimer) {
        pendingAnchor = lastAnchor || void 0;
        if (!pinnedToStart) pendingKeepStart = false;
      }
    }
    if (mode() === "scrolled") {
      onSettle();
      postScroll(true);
    } else postPageIfChanged();
    postVisibleTextRanges(false);
  }
  function onScroll2() {
    if (!ready) return;
    cancelDwellTimer();
    if (settleTimer) clearTimeout(settleTimer);
    settleTimer = window.setTimeout(onSettle2, 120);
    if (mode() !== "scrolled") return;
    onScroll();
    const since = performance.now() - lastScrollPost;
    if (since >= 150) postScroll(false);
    else if (!scrollPostTimer) {
      scrollPostTimer = window.setTimeout(() => {
        scrollPostTimer = 0;
        postScroll(false);
      }, 150 - since);
    }
  }
  function onScrollEnd() {
    if (!ready) return;
    if (settleTimer) clearTimeout(settleTimer);
    onSettle2();
  }
  function navigated(v) {
    lastAnchor = null;
    if (mode() === "paginated") {
      settled = { x: logicalPage() * state.W, y: 0 };
    }
    if (pendingTimer) pendingAnchor = void 0;
    if (ready) {
      cancelDwellTimer();
      if (settleTimer) clearTimeout(settleTimer);
      settleTimer = window.setTimeout(onSettle2, 120);
    }
    return v;
  }
  var alignOf2 = (o) => o && o.align === "top" ? "top" : "third";
  var api = {
    version: VERSION,
    applySettings(s) {
      if (!s || typeof s !== "object") return;
      if (isPreview) {
        if (applyToRoot(s)) fitCompression(content4);
        return;
      }
      const before2 = mode();
      const changingMode = "mode" in s && s.mode === "scrolled" !== (before2 === "scrolled");
      const anchor = changingMode ? before2 === "paginated" ? pageTopAnchor() : captureAnchor() : anchorNow();
      const changed = applyToRoot(s);
      const mode2 = mode();
      let toreDownContinuous = false;
      if (mode2 === "paginated" && document.documentElement.hasAttribute("data-yy-continuous"))
        toreDownContinuous = !!configure(content4, null, null);
      if (changed) applySettings(s);
      if (!changed && !toreDownContinuous) return;
      relayout(anchor, true);
      if (mode2 !== before2 && mode2 === "paginated") lastAnchor = captureAnchor();
    },
    setContinuousNeighbors(previous2, next2) {
      if (mode() !== "scrolled") return;
      const anchor = anchorNow();
      if (configure(content4, previous2, next2)) relayout(anchor, true);
    },
    scrollToSectionEdge(edge, carry) {
      if (mode() === "paginated") {
        pinnedToStart = edge === "start";
        navigated(scrollToPage(edge === "start" ? 0 : state.pageCount - 1, false));
        return 0;
      }
      clearTarget();
      pinnedToStart = edge === "start" && !(carry && carry > 1);
      const overflow = join(edge, carry != null ? carry : edge === "end" ? window.innerHeight : 0, carry != null);
      navigated(void 0);
      return overflow;
    },
    currentSentence() {
      return firstVisibleSentence();
    },
    scrollToPage(p, animated) {
      const landed = scrollToPage(p, !!animated);
      pinnedToStart = landed === 0;
      return navigated(landed);
    },
    nextPage(animated) {
      const ok = nextPage(!!animated);
      if (ok) pinnedToStart = false;
      return ok ? navigated(ok) : ok;
    },
    prevPage(animated) {
      const ok = prevPage(!!animated);
      if (ok) pinnedToStart = mode() === "paginated" ? logicalPage() === 0 : window.pageYOffset <= start() + 1;
      return ok ? navigated(ok) : ok;
    },
    // options.align: scrolled mode only, 'top' starts the band with the sentence's line (restoring a
    // reading position), 'third' (default) puts it a third of the way down (following the voice).
    scrollToSentence(s, animated, opts) {
      pinnedToStart = false;
      const p = navigated(scrollToSentence(s, !!animated, alignOf2(opts)));
      if (mode() === "paginated") {
        const a = sentenceAnchor(s);
        if (a) {
          lastAnchor = a;
          if (pendingTimer) pendingAnchor = a;
        }
      }
      return p;
    },
    scrollToAnchor(id, animated, opts) {
      pinnedToStart = false;
      const clean = String(id || "").replace(/^#/, "");
      const p = scrollToAnchor(clean, !!animated, alignOf2(opts));
      if (p < 0) return p;
      navigated(p);
      if (mode() === "paginated") {
        const s = anchorSentence(clean);
        if (s != null) {
          const a = sentenceAnchor(s);
          if (a) {
            lastAnchor = a;
            if (pendingTimer) pendingAnchor = a;
          }
        }
      }
      return p;
    },
    canScrollTableAt(x, y, dx) {
      return canScrollTableAt(x, y, dx || 0);
    },
    currentPage() {
      return logicalPage();
    },
    setActive(s, opts) {
      setActive(s, opts);
    },
    setPlaying(playing2) {
      setPlaying(!!playing2);
    },
    setStepMode(on) {
      if (on) root2.setAttribute("data-yy-step", "1");
      else root2.removeAttribute("data-yy-step");
    },
    setMarks(list) {
      setMarks(list);
    },
    setActiveMark(id, pulse = false) {
      setActiveMark(id, !!pulse);
    },
    expandMarkToSentence(id) {
      return expandMarkToSentence(id);
    },
    setColorLayers(list) {
      setColorLayers(list);
    },
    setHits(query, current) {
      return setHits(query, current);
    },
    setSource(s) {
      setSource(s);
    },
    setSourceSpan(start2, end2) {
      setSourceSpan(start2, end2);
    },
    visibleTextRanges() {
      return { section, layoutGeneration, spans: computeVisibleSpans(content4) };
    },
    setUi(ui) {
      const tag = ui === "en" ? "en" : ui === "zh-Hant" ? "zh-Hant" : "zh";
      document.documentElement.setAttribute("data-yy-ui", tag);
      placeSource();
    },
    setChapterSummary(state2) {
      const stayStart = pinnedToStart && isAtStart();
      const changed = setChapterSummary(state2);
      if (changed) {
        relayout(stayStart ? null : anchorNow(), true, stayStart);
      }
    },
    setLookup(on, translate) {
      setLookup(on, translate);
    },
    setLooking(start2, end2) {
      setLooking(start2, end2);
    },
    /** 有声书: the paragraphs holding sentences first…last get an amber line beside them, for a
     *  stretch the recording doesn't line up with; null takes it away. */
    setFlag(first, last) {
      var _a;
      document.querySelectorAll(".yy-flag").forEach((el2) => el2.classList.remove("yy-flag"));
      if (first == null || !(first >= 0)) return;
      const end2 = last != null && last >= first ? last : first;
      for (let s = first; s <= end2; s++) (_a = blockOf(s)) == null ? void 0 : _a.classList.add("yy-flag");
    },
    /** 有声书: the sentences the recording doesn't read, a shade lighter, `tag` after the last of
     *  each run of them; null (or an empty list) puts them back. The label is drawn by CSS, so no
     *  text moves and offsets stay. */
    setUnread(list, tag) {
      document.querySelectorAll(".yy-unread").forEach((el2) => {
        el2.classList.remove("yy-unread", "yy-unread-end");
        el2.removeAttribute("data-yy-tag");
      });
      if (!list || !list.length) return;
      const set = new Set(list);
      for (const s of list) {
        const frags2 = fragmentsOf(s);
        frags2.forEach((f) => f.classList.add("yy-unread"));
        const last = frags2[frags2.length - 1];
        if (last && !set.has(s + 1) && tag) {
          last.classList.add("yy-unread-end");
          last.setAttribute("data-yy-tag", tag);
        }
      }
    },
    /** 气泡模式: the section's dialogue as bubbles (§4, setBubbles); null puts it back. */
    setBubbles(lines) {
      const at2 = firstVisibleSentence();
      const atTop = mode() === "scrolled" && window.pageYOffset < 1;
      if (!setBubbles(lines)) return;
      remountChapterSummary();
      reindex();
      lastAnchor = null;
      redraw();
      redraw2();
      drawVocab();
      relayout(!atTop && at2 != null ? sentenceAnchor(at2) : null, true);
    },
    setVocab(words2) {
      setVocab(words2);
    },
    setGlosses(list) {
      setGlosses(list);
    },
    paragraphs() {
      return paragraphs();
    },
    setTranslations(list, only = false) {
      setTranslations(list, only);
      relayout(anchorNow(), true);
    },
    setTranslationOnly(only) {
      setTranslationOnly(only);
      relayout(anchorNow(), true);
    },
    clearSelection() {
      clearSelection();
    },
    select(start2, end2) {
      select(start2, end2);
    },
    markRect(id) {
      return markRect(id);
    },
    /** The word at a point, or (given a word) its first appearance on screen, as a click there would report it. */
    wordAt(x, y) {
      if (typeof x === "string") {
        const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
        const re = new RegExp("\\b" + x + "\\b");
        for (let t = w.nextNode(); t; t = w.nextNode()) {
          const m = re.exec(t.data);
          if (!m) continue;
          const r = document.createRange();
          r.setStart(t, m.index);
          r.setEnd(t, m.index + x.length);
          const b = Array.prototype.slice.call(r.getClientRects()).find((b2) => b2.right > 0 && b2.left < window.innerWidth);
          if (b) return wordAt(b.left + b.width / 2, b.top + b.height / 2);
        }
        return null;
      }
      return wordAt(x, y || 0);
    },
    // Not part of the contract; handy for the demo, tests and debugging from Web Inspector.
    anchor() {
      const a = anchorNow();
      return a ? { s: a.s, offset: a.offset, dy: a.dy == null ? null : a.dy, page: pageOfAnchor(a) } : null;
    },
    geometry,
    settings: currentSettings,
    ink: inkState,
    relayout() {
      relayout(anchorNow(), true);
    }
  };
  function fontsReady() {
    const fonts2 = document.fonts;
    if (!fonts2 || !fonts2.ready) return Promise.resolve();
    return new Promise((resolve) => {
      let done = false;
      const finish = () => {
        if (done) return;
        done = true;
        resolve();
      };
      fonts2.ready.then(finish, finish);
      const t0 = Date.now();
      const poll = () => {
        if (done) return;
        if (fonts2.status === "loaded" || Date.now() - t0 >= 3e3) finish();
        else setTimeout(poll, 20);
      };
      setTimeout(poll, 0);
    });
  }
  function boot() {
    var _a;
    normalizeRoot();
    const kind = content4.getAttribute("data-kind");
    if (kind) root2.setAttribute("data-yy-kind", kind);
    classify(content4);
    window.yy = api;
    if (isPreview) {
      applyToRoot({ mode: "scrolled" });
      fitCompression(content4);
      fontsReady().then(() => {
        fitCompression(content4);
        root2.setAttribute("data-yy-ready", "");
      });
      return;
    }
    initLayout(content4);
    initTaps(content4, animating);
    initSelection((p) => {
      api.scrollToPage(p, false);
      post({ type: "page", page: p });
    });
    measure3();
    window.addEventListener("resize", () => requestRelayout(0));
    window.addEventListener("scroll", onScroll2, { passive: true });
    window.addEventListener("scrollend", onScrollEnd);
    document.addEventListener(
      "load",
      (e) => {
        const t = e.target;
        if (t && (t.nodeName === "IMG" || t.nodeName === "image" || t.nodeName === "VIDEO")) requestRelayout(50, true);
      },
      true
    );
    document.addEventListener(
      "error",
      (e) => {
        const t = e.target;
        if (t && t.nodeName === "IMG") requestRelayout(50, true);
      },
      true
    );
    const finish = () => {
      var _a2;
      settled = { x: window.pageXOffset, y: window.pageYOffset };
      postedPage2 = currentPage();
      refresh();
      layoutGeneration += 1;
      const g = geometry();
      lastGeometry = JSON.stringify(__spreadProps(__spreadValues({}, g), { layoutGeneration: 0 }));
      ready = true;
      root2.setAttribute("data-yy-ready", "");
      post(__spreadValues({ type: "ready" }, g));
      postVisibleTextRanges(true);
      document.addEventListener("visibilitychange", () => {
        if (document.visibilityState === "hidden") cancelDwellTimer();
        else scheduleDwellConfirm(layoutGeneration);
      });
      (_a2 = document.fonts) == null ? void 0 : _a2.addEventListener("loadingdone", () => requestRelayout(0, true));
    };
    if (((_a = document.fonts) == null ? void 0 : _a.status) !== "loading") {
      finish();
      return;
    }
    fontsReady().then(() => {
      const stayStart = pinnedToStart && isAtStart();
      const anchor = stayStart ? null : anchorNow();
      measure3();
      if (stayStart) {
        if (mode() === "paginated") scrollToPage(0, false);
        else window.scrollTo(0, start());
        lastAnchor = null;
      } else {
        restoreAnchor(anchor);
        lastAnchor = anchor;
      }
      finish();
    });
  }
  try {
    boot();
  } catch (e) {
    log("error", "boot failed: " + (e && e.stack ? e.stack : String(e)));
    throw e;
  }
})();
