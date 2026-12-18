package app.yuyue.pdf

import android.content.Context
import android.net.Uri
import android.util.LruCache
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineNode
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import java.io.File
import java.io.Writer
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * PDFBox-backed document index for Android (API 26+):
 * extracts bookmarks/outline, reading-order page text + normalized glyph boxes, and full-text search
 * consistently across all Android versions without native `.so` dependencies.
 */
class PdfDocumentIndex private constructor(
    private val doc: PDDocument,
) {
    private val lock = Any()
    private val layoutCache = LruCache<Int, PdfPageLayout>(20)
    private val textCache = LruCache<Int, String>(80)

    val pageCount: Int get() = synchronized(lock) { doc.numberOfPages }

    /** Flattens the PDF bookmark/outline tree up to depth 3 into [PdfChapter] entries. */
    fun extractOutline(): List<PdfChapter> = synchronized(lock) {
        val out = ArrayList<PdfChapter>()
        val root = runCatching { doc.documentCatalog?.documentOutline }.getOrNull() ?: return emptyList()
        val pages = doc.pages

        fun walk(node: PDOutlineNode, depth: Int) {
            var child: PDOutlineItem? = node.firstChild
            var guard = 0
            while (child != null && guard++ < 5000) {
                val title = child.title?.trim().orEmpty()
                if (title.isNotEmpty()) {
                    val destPage = runCatching { child.findDestinationPage(doc) }.getOrNull()
                    val pageIdx = if (destPage != null) pages.indexOf(destPage) else -1
                    if (pageIdx >= 0) {
                        out.add(PdfChapter(id = out.size, title = title, depth = depth, page = pageIdx))
                    }
                }
                if (depth < 2 && child.hasChildren()) {
                    walk(child, depth + 1)
                }
                child = child.nextSibling
            }
        }

        walk(root, 0)
        out
    }

    /** Extracts reading-order text and normalized top-down `(0..1)` glyph boxes for a 0-based page. */
    fun extractPageLayout(pageIndex: Int): PdfPageLayout {
        layoutCache.get(pageIndex)?.let { return it }
        val built = synchronized(lock) {
            layoutCache.get(pageIndex)?.let { return it }
            if (pageIndex < 0 || pageIndex >= doc.numberOfPages) return PdfPageLayout.empty(pageIndex)
            runCatching {
                val stripper = GlyphLayoutStripper(pageIndex)
                stripper.extract(doc)
            }.getOrElse { PdfPageLayout.empty(pageIndex) }
        }
        layoutCache.put(pageIndex, built)
        textCache.put(pageIndex, built.text)
        return built
    }

    fun extractPageText(pageIndex: Int): String {
        textCache.get(pageIndex)?.let { return it }
        return extractPageLayout(pageIndex).text
    }

    /** Full-text search across all pages with CJK/hyphen wrap normalization and cooperative cancellation. */
    fun search(query: String, limit: Int = 300, isCancelled: () -> Boolean = { false }): List<PdfSearchHit> {
        val q = query.trim()
        if (q.isEmpty()) return emptyList()
        val total = pageCount
        val hits = ArrayList<PdfSearchHit>()
        for (p in 0 until total) {
            if (isCancelled() || hits.size >= limit) break
            val pageText = extractPageText(p)
            if (pageText.isEmpty()) continue
            val matches = PdfLayoutMath.findNormalizedMatches(pageText, q)
            for ((origStart, origLen) in matches) {
                if (isCancelled() || hits.size >= limit) break
                val (before, match, after) = PdfLayoutMath.buildSnippet(pageText, origStart, origLen)
                hits.add(
                    PdfSearchHit(
                        id = hits.size,
                        page = p,
                        charOffset = origStart,
                        matchLen = origLen,
                        before = before,
                        match = match,
                        after = after,
                    ),
                )
            }
        }
        return hits
    }

    fun close() {
        synchronized(lock) {
            layoutCache.evictAll()
            textCache.evictAll()
            runCatching { doc.close() }
        }
    }

    private class GlyphLayoutStripper(private val pageIndex: Int) : PDFTextStripper() {
        private val sb = StringBuilder()
        private val glyphs = ArrayList<PdfGlyphRect>()
        private var prevEndX = Float.NaN
        private var prevBaseY = Float.NaN
        private var prevHeight = 10f

        init {
            sortByPosition = true
            startPage = pageIndex + 1
            endPage = pageIndex + 1
            output = NullWriter
        }

        fun extract(document: PDDocument): PdfPageLayout {
            writeText(document, NullWriter)
            return PdfPageLayout(pageIndex, sb.toString(), glyphs)
        }

        override fun writeString(text: String?, textPositions: MutableList<TextPosition>?) {
            if (textPositions.isNullOrEmpty()) return
            for (tp in textPositions) {
                val value = tp.unicode
                if (value.isNullOrEmpty()) continue
                val pw = max(1f, tp.pageWidth)
                val ph = max(1f, tp.pageHeight)
                val startX = tp.xDirAdj
                val w = max(tp.widthDirAdj, max(tp.heightDir, tp.fontSizeInPt.coerceAtLeast(8f)) * 0.25f)
                val endX = startX + w
                val baseY = tp.yDirAdj
                val h = max(tp.heightDir, tp.fontSizeInPt.coerceAtLeast(8f))
                val topY = baseY - h

                if (!prevBaseY.isNaN()) {
                    val dy = abs(baseY - prevBaseY)
                    val lineTol = max(prevHeight, h) * 0.55f
                    if (dy > lineTol) {
                        if (sb.isNotEmpty() && sb[sb.length - 1] != '\n') sb.append('\n')
                    } else {
                        val dx = startX - prevEndX
                        val prevChar = if (sb.isNotEmpty()) sb[sb.length - 1] else ' '
                        val cjk = PdfLayoutMath.isCjkOrFullWidth(prevChar) || PdfLayoutMath.isCjkOrFullWidth(value[0])
                        val spaceTol = max(prevHeight, h) * if (cjk) 1.15f else 0.22f
                        if (dx > spaceTol && sb.isNotEmpty() && !prevChar.isWhitespace() && !value[0].isWhitespace()) {
                            sb.append(' ')
                        }
                    }
                }

                val charStart = sb.length
                sb.append(value)
                val charEnd = sb.length

                val nx = (startX / pw).coerceIn(0f, 1f)
                val ny = (topY / ph).coerceIn(0f, 1f)
                val nw = (w / pw).coerceIn(0.001f, max(0.001f, 1f - nx))
                val nh = (h / ph).coerceIn(0.004f, max(0.004f, 1f - ny))
                glyphs.add(PdfGlyphRect(charStart, charEnd, nx, ny, nw, nh))

                prevEndX = endX
                prevBaseY = baseY
                prevHeight = h
            }
        }
    }

    private object NullWriter : Writer() {
        override fun write(cbuf: CharArray?, off: Int, len: Int) {}
        override fun flush() {}
        override fun close() {}
    }

    companion object {
        private val initialized = AtomicBoolean(false)

        private fun ensureInitialized(context: Context) {
            if (initialized.compareAndSet(false, true)) {
                runCatching { PDFBoxResourceLoader.init(context.applicationContext) }
            }
        }

        fun open(context: Context, file: File?, uri: Uri?): PdfDocumentIndex? {
            ensureInitialized(context)
            val mem = MemoryUsageSetting.setupMixed(32L * 1024L * 1024L)
            val doc = runCatching {
                when {
                    file != null && file.isFile -> PDDocument.load(file, mem)
                    uri != null -> context.contentResolver.openInputStream(uri)?.use { stream ->
                        PDDocument.load(stream, mem)
                    }
                    else -> null
                }
            }.getOrNull() ?: return null
            // `PDDocument.load` already rejects user-password-locked PDFs with InvalidPasswordException.
            // Owner-encrypted (permission-flagged, empty user password) PDFs load cleanly and must stay
            // searchable/selectable for reading highlights and copying just like Apple PDFKit.
            if (doc.isEncrypted) {
                runCatching { doc.isAllSecurityToBeRemoved = true }
            }
            return PdfDocumentIndex(doc)
        }
    }
}
