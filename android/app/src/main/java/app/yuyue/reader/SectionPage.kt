package app.yuyue.reader

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import uniffi.yuyue_core.PageGeometry
import uniffi.yuyue_core.Served
import uniffi.yuyue_core.YuyueCore
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.resume

/** A place in the text: sentence and UTF-16 offset (reader contract §8). */
data class TextPoint(val s: Int, val o: Int) {
    fun json() = JSONObject().put("s", s).put("o", o)
}

data class TextRect(val x: Double, val y: Double, val width: Double, val height: Double)

data class VisibleSpanRange(val start: TextPoint, val end: TextPoint)

/** A message from the reader script (docs/dev/reader-contract.md §5). */
class ReaderMessage(val json: JSONObject) {
    val type: String = json.optString("type")
    val section: Int? = json.optIntOrNull("section")
    val pageCount: Int? = json.optIntOrNull("pageCount")
    val pageWidth: Double? = json.optDoubleOrNull("pageWidth")
    val pageHeight: Double? = json.optDoubleOrNull("pageHeight")
    val sentence: Int? = json.optIntOrNull("sentence")
    val page: Int? = json.optIntOrNull("page")
    val progress: Double? = json.optDoubleOrNull("progress")
    val deltaY: Double? = json.optDoubleOrNull("deltaY")
    val offset: Int? = json.optIntOrNull("offset")
    val x: Double? = json.optDoubleOrNull("x")
    val y: Double? = json.optDoubleOrNull("y")
    val width: Double? = json.optDoubleOrNull("width")
    val height: Double? = json.optDoubleOrNull("height")
    val mark: String? = json.optStringOrNull("mark")
    val id: String? = json.optStringOrNull("id")
    val dragging: Boolean? = if (json.has("dragging") && !json.isNull("dragging")) json.optBoolean("dragging") else null
    val text: String? = json.optStringOrNull("text")
    val start: TextPoint? = json.optJSONObject("start")?.let { TextPoint(it.optInt("s"), it.optInt("o")) }
    val end: TextPoint? = json.optJSONObject("end")?.let { TextPoint(it.optInt("s"), it.optInt("o")) }
    val rect: TextRect? = json.optJSONObject("rect")?.rect()
    val link: JSONObject? = json.optJSONObject("link")
    val word: JSONObject? = json.optJSONObject("word")
    /** 气泡: which of the section's bubble lines, and the name picked on it ('' for 别人…). */
    val line: Int? = json.optIntOrNull("line")
    val choice: String? = json.optStringOrNull("choice")
    val sentencePages: List<Int> = json.optJSONArray("sentencePages").ints()
    val pageFirstSentence: List<Int> = json.optJSONArray("pageFirstSentence").ints()
    val layoutGeneration: Int? = json.optIntOrNull("layoutGeneration")
    val confirmed: Boolean = if (json.has("confirmed") && !json.isNull("confirmed")) json.optBoolean("confirmed") else false
    val spans: List<VisibleSpanRange> = json.optJSONArray("spans")?.let { arr ->
        (0 until arr.length()).mapNotNull { i ->
            val obj = arr.optJSONObject(i) ?: return@mapNotNull null
            val st = obj.optJSONObject("start") ?: return@mapNotNull null
            val en = obj.optJSONObject("end") ?: return@mapNotNull null
            VisibleSpanRange(TextPoint(st.optInt("s"), st.optInt("o")), TextPoint(en.optInt("s"), en.optInt("o")))
        }
    } ?: emptyList()

    companion object {
        fun JSONObject.optIntOrNull(k: String): Int? = if (has(k) && !isNull(k)) optInt(k) else null
        fun JSONObject.optDoubleOrNull(k: String): Double? = if (has(k) && !isNull(k)) optDouble(k) else null
        fun JSONObject.optStringOrNull(k: String): String? = if (has(k) && !isNull(k)) optString(k) else null
        fun JSONObject.rect() = TextRect(optDouble("x"), optDouble("y"), optDouble("width"), optDouble("height"))
        fun JSONArray?.ints(): List<Int> = this?.let { a -> List(a.length()) { a.optInt(it) } } ?: emptyList()
    }
}

/** Where the pages of a laid-out section fall (from `ready` / `layout`). */
data class SectionLayout(
    val pageCount: Int,
    val pageWidth: Double,
    val sentencePages: List<Int>,
    val pageFirstSentence: List<Int>,
    val pageHeight: Double = 0.0,
) {
    fun pageOf(sentence: Int): Int = sentencePages.getOrElse(sentence) { 0 }

    /** The sentence that stands for a page: the first one that starts on it (as on Apple). */
    fun firstSentence(page: Int): Int {
        var p = minOf(page, pageFirstSentence.size - 1)
        while (p >= 0 && pageFirstSentence[p] < 0) p--
        if (p < 0) return 0
        val first = pageFirstSentence[p]
        var s = first
        while (s in sentencePages.indices && sentencePages[s] <= p) {
            if (sentencePages[s] == p) return s
            s++
        }
        return first
    }

    companion object {
        fun of(m: ReaderMessage): SectionLayout? {
            val count = m.pageCount ?: return null
            return SectionLayout(maxOf(1, count), m.pageWidth ?: 0.0, m.sentencePages, m.pageFirstSentence, m.pageHeight ?: 0.0)
        }
    }
}

/** Where a newly loaded section should open. */
sealed interface Target {
    data object Start : Target
    data object End : Target
    data class Page(val page: Int) : Target
    data class Sentence(val sentence: Int, val align: String = "top") : Target
    data class Anchor(val id: String, val align: String = "top") : Target
}

/** One section of the book in its own WebView, shown by the pager (as `SectionPage` on Apple).
 *  The document is served by the core at the reader contract's origin. */
@SuppressLint("SetJavaScriptEnabled", "ViewConstructor")
class SectionPage(context: Context, private val core: YuyueCore, private val bookID: String, private val geometry: () -> PageGeometry, private val received: (SectionPage, ReaderMessage) -> Unit) {
    val webView = ReaderWebView(context)
    var section: Int? = null
        private set
    var layout: SectionLayout? = null
        private set
    /** The page showing, as far as native knows. */
    var page = 0
    /** In scrolled mode, the first sentence in view (from `scroll`). */
    var scrolledTo: Int? = null
    private var target: Target? = null
    private var settled = false
    var generation = 0
        private set
    var layoutGeneration = 0
        private set
    /** Called when a newly loaded section has been laid out and positioned. */
    var onReady: ((SectionPage) -> Unit)? = null
    /** Called when a main-frame load fails (e.g. missing section or WebView error). */
    var onLoadFailed: ((SectionPage, String?) -> Unit)? = null
    @Volatile
    private var lastLoadError: String? = null
    /** Called when Android kills or crashes this WebView's renderer process. */
    var onRendererGone: ((SectionPage) -> Unit)? = null

    init {
        // Debug builds can be looked into from Chrome; done here, not at launch, as it starts the WebView.
        if (app.yuyue.BuildConfig.DEBUG) WebView.setWebContentsDebuggingEnabled(true)
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = false
            allowFileAccess = false
            allowContentAccess = false
            useWideViewPort = true
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            mediaPlaybackRequiresUserGesture = true
            cacheMode = WebSettings.LOAD_DEFAULT
            textZoom = 100
        }
        webView.isHorizontalScrollBarEnabled = false
        webView.isVerticalScrollBarEnabled = false
        webView.overScrollMode = WebView.OVER_SCROLL_NEVER
        webView.setBackgroundColor(Color.TRANSPARENT)
        webView.addJavascriptInterface(Bridge(), "yyNative")
        webView.webViewClient = Client()
        webView.webChromeClient = object : android.webkit.WebChromeClient() {
            override fun onConsoleMessage(m: android.webkit.ConsoleMessage): Boolean {
                if (app.yuyue.BuildConfig.DEBUG) {
                    android.util.Log.d("yuyue-reader", "${m.messageLevel()} ${m.sourceId()}:${m.lineNumber()} ${m.message()}")
                }
                return true
            }
        }
    }

    fun setBackground(color: Int) = webView.setBackgroundColor(color)

    fun load(bookID: String, section: Int, target: Target) {
        generation++
        layoutGeneration = 0
        this.section = section
        this.target = target
        layout = null
        page = 0
        scrolledTo = null
        settled = false
        lastLoadError = null
        // Keep WebViews at alpha=1 at all times: Android's ViewGroup draw pass skips alpha=0
        // children and can stall Chromium's initial paint / `ready` callback. Visual masking while
        // a jump settles is handled by ReaderPager's overlay curtain instead.
        webView.alpha = 1f
        webView.stopLoading()
        webView.scrollTo(0, 0)
        webView.loadUrl("$ORIGIN/book/$bookID/s/$section.html?g=$generation")
    }

    /** Forget the section, so the view can be reused. */
    fun clear() {
        generation++
        section = null
        layout = null
        target = null
        scrolledTo = null
        settled = false
        lastLoadError = null
        webView.stopLoading()
        webView.loadUrl("about:blank")
    }

    /** Takes the pages a `ready` or `layout` message describes, as it arrives. */
    fun take(m: ReaderMessage) {
        if (m.type != "ready" && m.type != "layout") return
        layout = SectionLayout.of(m) ?: return
        m.layoutGeneration?.let { lg -> if (lg >= layoutGeneration) layoutGeneration = lg }
    }

    val isReady: Boolean get() = layout != null && target == null && settled

    /** After `take`: a newly loaded section goes to its target and shows itself (returns true);
     *  one laid out again learns which page the reader kept in view. */
    suspend fun settle(): Boolean {
        val layout = layout ?: return false
        val g = generation
        val t = target
        if (t != null) {
            target = null
            go(t)
            if (g != generation) return false
            settled = true
            webView.alpha = 1f
            onReady?.invoke(this)
            return true
        }
        if (!settled) return false
        (ask("yy.currentPage()") as? Number)?.toInt()?.let { if (g == generation) page = minOf(it, layout.pageCount - 1) }
        return false
    }

    /** Puts the page in view at once: the pager animates by moving the views, never the reader. */
    suspend fun go(t: Target) {
        val layout = layout ?: run { target = t; return }
        val g = generation
        val last = layout.pageCount - 1
        // Across pages the page only finds where the target is and the pager moves the view
        // (`render`): moved from both sides, the view adds one move to the other and lands a page
        // too far. Down a scrolled section the page's own move stands.
        fun find(expression: String) = "(function(){ const x = scrollX; const p = ($expression); scrollTo(x, scrollY); return p; })()"
        val landed = when (t) {
            Target.Start -> ask(find("yy.scrollToSectionEdge('start'), 0")) ?: 0
            Target.End -> ask(find("yy.scrollToSectionEdge('end'), $last")) ?: last
            is Target.Page -> t.page.coerceIn(0, last)
            is Target.Sentence -> ask(find("yy.scrollToSentence(${t.sentence}, false, {align: '${t.align}'})"))
            is Target.Anchor -> ask(find("yy.scrollToAnchor(${JSONObject.quote(t.id)}, false, {align: '${t.align}'})"))
        }
        val p = (landed as? Number)?.toInt() ?: return
        if (p >= 0 && g == generation) page = minOf(p, last)
    }

    /** Runs `expression` with `window.yy`. */
    fun call(expression: String) {
        webView.evaluateJavascript("if (window.yy) { $expression; }", null)
    }

    /** Like `call`, for calls whose answer matters: a number, string, boolean, or JSON. */
    suspend fun ask(expression: String): Any? = suspendCancellableCoroutine { cont ->
        webView.evaluateJavascript("(function(){ return window.yy ? ($expression) : null; })()") { raw ->
            if (!cont.isActive) return@evaluateJavascript
            val value = runCatching { JSONTokener(raw ?: "null").nextValue() }.getOrNull()
            cont.resume(if (value == JSONObject.NULL) null else value)
        }
    }

    private inner class Bridge {
        @JavascriptInterface
        fun postMessage(body: String) {
            val json = runCatching { JSONObject(body) }.getOrNull() ?: return
            webView.post {
                if (generationOfUrl(webView.url) != generation) return@post
                received(this@SectionPage, ReaderMessage(json))
            }
        }
    }

    private inner class Client : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url
            if (url.host != HOST) return blocked()
            val path = url.encodedPath ?: return notFound()
            if (path.startsWith("/app/")) {
                val name = path.removePrefix("/app/")
                if (name.contains("..")) return notFound()
                return runCatching {
                    val bytes = appAssetCache.getOrPut(name) {
                        view.context.assets.open(name).use { it.readBytes() }
                    }
                    WebResourceResponse(if (name.endsWith(".css")) "text/css" else "text/javascript", "utf-8", ByteArrayInputStream(bytes)).cacheable()
                }.getOrElse { notFound() }
            }
            val sectionNum = parseSectionIndex(path, bookID)
            if (sectionNum != null) {
                val first = runCatching { core.sectionDocument(bookID, sectionNum, geometry()) }
                val docResult = if (first.isFailure && app.yuyue.library.ExternalSourceCache.ensureMaterialized(view.context.applicationContext, core, bookID) != null) {
                    runCatching { core.sectionDocument(bookID, sectionNum, geometry()) }
                } else {
                    first
                }
                return docResult.fold(
                    onSuccess = { body ->
                        if (url.getQueryParameter("yy-preview") != "1") lastLoadError = null
                        buildHtmlResponse(body)
                    },
                    onFailure = { err ->
                        if (url.getQueryParameter("yy-preview") != "1") {
                            lastLoadError = Library.message(err)
                        }
                        notFound()
                    },
                )
            }
            var served = runCatching { core.serve(path, geometry()) }.getOrElse { Served.NotFound }
            if (served == Served.NotFound && path.startsWith("/book/$bookID/r/")) {
                if (app.yuyue.library.ExternalSourceCache.ensureMaterialized(view.context.applicationContext, core, bookID) != null) {
                    served = runCatching { core.serve(path, geometry()) }.getOrElse { Served.NotFound }
                }
            }
            return when (served) {
                is Served.Html -> buildHtmlResponse(served.body)
                is Served.File -> {
                    val f = File(served.path)
                    if (f.isFile) WebResourceResponse(served.mime.substringBefore(';'), null, FileInputStream(f)).cacheable() else notFound()
                }
                is Served.Bytes -> WebResourceResponse(served.mime.substringBefore(';'), null, ByteArrayInputStream(served.data)).cacheable()
                Served.NotFound -> notFound()
            }
        }

        private fun buildHtmlResponse(rawBody: String): WebResourceResponse {
            // Android WebView's wide-viewport quirk expands window.innerWidth to horizontal multi-column
            // overflow unless useWideViewPort is paired with a non-scalable scale=1 viewport meta.
            var html = rawBody.replace(
                "content=\"width=device-width, initial-scale=1, viewport-fit=cover\"",
                "content=\"width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover\"",
            )
            val own = runCatching { core.bookReaderSettings(bookID) }.getOrNull()
            val rs = own ?: runCatching { core.readerSettings() }.getOrNull()
            if (rs != null) {
                val resolved = PaperAppearance.resolveForThread(rs)
                if (resolved != PaperAppearance.raw(rs)) {
                    html = PaperAppearance.applyToHTML(html, resolved)
                }
            }
            val htmlAttrs = buildString {
                append("data-yy-android=\"1\" ")
                if (EInk.on) {
                    append("data-yy-eink=\"1\" ")
                    if (EInk.grayscale) append("data-yy-eink-gray=\"1\" ")
                }
            }
            html = html.replaceFirst("<html ", "<html $htmlAttrs")
            return WebResourceResponse("text/html", "utf-8", ByteArrayInputStream(html.toByteArray())).noStore()
        }

        /** Links never navigate the main frame: the reader posts them as taps. */
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
            if (request.isForMainFrame) true else request.url.host != HOST

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: android.webkit.WebResourceError) {
            if (request.isForMainFrame && generationOfUrl(request.url?.toString()) == generation) {
                onLoadFailed?.invoke(this@SectionPage, lastLoadError ?: t("无法读取此书，文件可能已损坏"))
            }
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, errorResponse: WebResourceResponse) {
            if (request.isForMainFrame && errorResponse.statusCode >= 400 && generationOfUrl(request.url?.toString()) == generation) {
                onLoadFailed?.invoke(this@SectionPage, lastLoadError ?: t("无法读取此书，文件可能已损坏"))
            }
        }

        override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
            onRendererGone?.invoke(this@SectionPage)
            return true
        }
    }

    companion object {
        const val HOST = "appassets.androidplatform.net"
        const val ORIGIN = "https://$HOST"
        private val appAssetCache = ConcurrentHashMap<String, ByteArray>()

        /** Parses `/book/<bookID>/s/<n>.html` into section index `n`. */
        internal fun parseSectionIndex(path: String, bookID: String): UInt? {
            val prefix = "/book/$bookID/s/"
            if (!path.startsWith(prefix) || !path.endsWith(".html")) return null
            val body = path.substring(prefix.length, path.length - ".html".length)
            if (body.isEmpty() || '/' in body) return null
            return body.toUIntOrNull()
        }

        /** Extracts the `?g=<n>` document generation from a loaded section URL, or null for `about:blank`/other URLs. */
        internal fun generationOfUrl(url: String?): Int? {
            if (url.isNullOrEmpty()) return null
            val query = url.substringAfter('?', "").substringBefore('#')
            if (query.isEmpty()) return null
            for (part in query.split('&')) {
                if (part.startsWith("g=")) return part.substring(2).toIntOrNull()
            }
            return null
        }

        private fun notFound() = WebResourceResponse("text/plain", "utf-8", 404, "Not Found", mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(ByteArray(0)))

        /** Nothing in a book needs to reach the network. */
        private fun blocked() = WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), ByteArrayInputStream(ByteArray(0)))

        private fun WebResourceResponse.noStore() = apply { responseHeaders = mapOf("Cache-Control" to "no-store") }

        private fun WebResourceResponse.cacheable() = apply { responseHeaders = mapOf("Cache-Control" to "private, max-age=3600") }
    }
}

/** The WebView of one section. Its own scrolling is off: the pager moves it. */
class ReaderWebView(context: Context) : WebView(context) {
    /** Text is selected on the page, so drags extend the selection instead of turning it. */
    var selecting = false

    /** A finger is on the page: what moves it now is the reader, not the ink line. */
    var touched = false
        private set

    /** How far down a scrolled section the page can go, in px. */
    val maxScrollY: Int get() = maxOf(0, computeVerticalScrollRange() - height)

    /** Up or down the page by this many px. */
    var scrolled: ((Int) -> Unit)? = null

    override fun dispatchTouchEvent(e: android.view.MotionEvent): Boolean {
        when (e.actionMasked) {
            android.view.MotionEvent.ACTION_DOWN -> touched = true
            android.view.MotionEvent.ACTION_UP, android.view.MotionEvent.ACTION_CANCEL -> touched = false
        }
        return super.dispatchTouchEvent(e)
    }

    /** Cleanly cancels an active touch/drag when handing off to an adjacent WebView slot. */
    fun cancelTouch() {
        if (!touched) return
        touched = false
        val now = android.os.SystemClock.uptimeMillis()
        val cancel = android.view.MotionEvent.obtain(now, now, android.view.MotionEvent.ACTION_CANCEL, 0f, 0f, 0)
        super.dispatchTouchEvent(cancel)
        cancel.recycle()
    }

    override fun onScrollChanged(l: Int, t: Int, oldl: Int, oldt: Int) {
        super.onScrollChanged(l, t, oldl, oldt)
        if (t != oldt) scrolled?.invoke(t - oldt)
    }

    /** Selected words get 语阅's own card (划线 · 想法 · 复制 …), not the system's toolbar over it;
     *  the selection and its handles stay. */
    override fun startActionMode(callback: android.view.ActionMode.Callback?, type: Int): android.view.ActionMode = NoToolbar(this)

    override fun startActionMode(callback: android.view.ActionMode.Callback?): android.view.ActionMode = NoToolbar(this)

    private class NoToolbar(private val view: android.view.View) : android.view.ActionMode() {
        override fun setTitle(title: CharSequence?) {}
        override fun setTitle(resId: Int) {}
        override fun setSubtitle(subtitle: CharSequence?) {}
        override fun setSubtitle(resId: Int) {}
        override fun setCustomView(view: android.view.View?) {}
        override fun invalidate() {}
        override fun finish() {}
        override fun getMenu(): android.view.Menu = android.widget.PopupMenu(view.context, view).menu
        override fun getTitle(): CharSequence? = null
        override fun getSubtitle(): CharSequence? = null
        override fun getCustomView(): android.view.View? = null
        override fun getMenuInflater(): android.view.MenuInflater = android.view.MenuInflater(view.context)
    }
}
