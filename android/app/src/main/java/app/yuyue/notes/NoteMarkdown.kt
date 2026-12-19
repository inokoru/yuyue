package app.yuyue.notes

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.BaselineShift
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import java.net.URI

/** Full CommonMark + GFM + reading-note Markdown AST parser (1:1 with Windows & Apple `NoteMarkdown`). */
object NoteMarkdown {
    enum class ListKind { Unordered, Ordered, Task }
    enum class TableAlign { Left, Center, Right }

    sealed interface Inline {
        data class Text(val value: String) : Inline
        data class Strong(val children: List<Inline>) : Inline
        data class Emphasis(val children: List<Inline>) : Inline
        data class Strike(val children: List<Inline>) : Inline
        data class Highlight(val children: List<Inline>) : Inline
        data class Underline(val children: List<Inline>) : Inline
        data class CodeSpan(val code: String) : Inline
        data class Link(val label: List<Inline>, val url: String) : Inline
        data class Image(val alt: String, val url: String) : Inline
        data class FootnoteRef(val label: String) : Inline
        data class Super(val value: String) : Inline
        data class Sub(val value: String) : Inline
        data object SoftBreak : Inline
    }

    sealed interface Block {
        data class Heading(val level: Int, val inlines: List<Inline>) : Block
        data class Paragraph(val inlines: List<Inline>) : Block
        data class ListItem(
            val kind: ListKind,
            val indent: Int,
            val marker: String,
            val checked: Boolean?,
            val inlines: List<Inline>,
        ) : Block
        data class BlockQuote(
            val children: List<Block>,
            val calloutType: String? = null,
            val calloutTitle: String? = null,
        ) : Block
        data class CodeBlock(val language: String?, val code: String) : Block
        data class Table(
            val alignments: List<TableAlign>,
            val headers: List<List<Inline>>,
            val rows: List<List<List<Inline>>>,
        ) : Block
        data object HorizontalRule : Block
        data class FootnoteDef(val label: String, val inlines: List<Inline>) : Block
    }

    private val atxHeadingRegex = Regex("""^[ ]{0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$""")
    private val setextH1Regex = Regex("""^[ ]{0,3}={2,}[ \t]*$""")
    private val setextH2Regex = Regex("""^[ ]{0,3}-{2,}[ \t]*$""")
    private val hrRegex = Regex("""^[ ]{0,3}(?:(\*[ \t]*){3,}|(-[ \t]*){3,}|(_[ \t]*){3,})$""")
    private val fenceOpenRegex = Regex("""^[ ]{0,3}(`{3,}|~{3,})[ \t]*([^\s`~]*).*$""")
    private val taskListRegex = Regex("""^([ \t]*)[-*+•][ \t]+\[([ xX])\][ \t]+(.*)$""")
    private val unorderedListRegex = Regex("""^([ \t]*)[-*+•][ \t]+(.*)$""")
    private val orderedListRegex = Regex("""^([ \t]*)(\d+)(?:([.)])[ \t]+|(、)[ \t]*)(.*)$""")
    private val quoteRegex = Regex("""^[ ]{0,3}>[ ]?(.*)$""")
    private val calloutRegex = Regex("""^\[!([A-Za-z]+)\][ \t]*(.*)$""")
    private val footnoteDefRegex = Regex("""^[ ]{0,3}\[\^([^\]]+)]:[ \t]*(.*)$""")
    private val tableDelimCellRegex = Regex("""^:?-{1,}:?$""")
    private val bareUrlRegex = Regex("""^https?://[^\s<>()""'，。；：！？、】）》]+""")
    private val htmlTagRegex = Regex("""^<(br\s*/?|u|mark|sup|sub|s|del|b|strong|i|em|code)>""", RegexOption.IGNORE_CASE)

    fun normalizeNewlines(raw: String?): String {
        if (raw.isNullOrEmpty()) return ""
        return if ('\r' in raw) raw.replace("\r\n", "\n").replace("\r", "\n") else raw
    }

    fun isSafeLinkUri(raw: String?): Boolean {
        if (raw.isNullOrBlank()) return false
        return runCatching {
            val scheme = URI(raw.trim()).scheme?.lowercase()
            scheme == "http" || scheme == "https" || scheme == "mailto"
        }.getOrDefault(false)
    }

    fun parse(rawText: String?): List<Block> {
        val normalized = normalizeNewlines(rawText)
        if (normalized.isBlank()) return emptyList()
        return parseLines(normalized.split("\n"), depth = 0)
    }

    fun parseInlines(text: String): List<Inline> {
        if (text.isEmpty()) return emptyList()
        val out = ArrayList<Inline>()
        parseInlineCore(text, 0, text.length, out, depth = 0)
        return out
    }

    private fun parseLines(lines: List<String>, depth: Int): List<Block> {
        val blocks = ArrayList<Block>()
        var i = 0
        val end = lines.size

        while (i < end) {
            val line = lines[i]
            if (line.isBlank()) {
                i++
                continue
            }

            // 1. Fenced code block
            val fm = fenceOpenRegex.matchEntire(line)
            if (fm != null) {
                val fence = fm.groupValues[1]
                val fenceChar = fence[0]
                val fenceLen = fence.length
                val lang = fm.groupValues[2].trim().ifEmpty { null }
                val codeLines = ArrayList<String>()
                i++
                while (i < end) {
                    val cur = lines[i]
                    val trimmedEnd = cur.trimEnd(' ', '\t')
                    val trimmedStart = trimmedEnd.trimStart(' ')
                    val leadingSpaces = trimmedEnd.length - trimmedStart.length
                    if (leadingSpaces <= 3 && trimmedStart.length >= fenceLen && trimmedStart.all { it == fenceChar }) {
                        i++
                        break
                    }
                    codeLines += cur
                    i++
                }
                blocks += Block.CodeBlock(lang, codeLines.joinToString("\n"))
                continue
            }

            // 2. ATX Heading
            val hm = atxHeadingRegex.matchEntire(line)
            if (hm != null) {
                val level = hm.groupValues[1].length
                val content = hm.groupValues[2].trim()
                if (content.isNotEmpty()) {
                    blocks += Block.Heading(level, parseInlines(content))
                }
                i++
                continue
            }

            // 3. Blockquote & optional [!callout]
            if (quoteRegex.matches(line)) {
                val quoteLines = ArrayList<String>()
                while (i < end) {
                    val qm = quoteRegex.matchEntire(lines[i]) ?: break
                    quoteLines += qm.groupValues[1]
                    i++
                }
                var calloutType: String? = null
                var calloutTitle: String? = null
                var bodyStart = 0
                if (quoteLines.isNotEmpty()) {
                    val cm = calloutRegex.matchEntire(quoteLines[0].trim())
                    if (cm != null) {
                        calloutType = cm.groupValues[1].uppercase()
                        calloutTitle = cm.groupValues[2].trim().ifEmpty { null }
                        bodyStart = 1
                    }
                }
                val innerLines = quoteLines.drop(bodyStart)
                val innerBlocks = if (depth < 4 && innerLines.isNotEmpty()) {
                    parseLines(innerLines, depth + 1)
                } else {
                    innerLines.filter { it.isNotBlank() }.map { Block.Paragraph(parseInlines(it)) }
                }
                blocks += Block.BlockQuote(innerBlocks, calloutType, calloutTitle)
                continue
            }

            // 4. GFM Pipe Table
            if (i + 1 < end) {
                val aligns = parseTableDelimiter(lines[i + 1])
                if (aligns != null) {
                    val headerCells = splitTableRow(line)
                    if (headerCells.isNotEmpty() && ('|' in line || headerCells.size == aligns.size)) {
                        val colCount = maxOf(aligns.size, headerCells.size)
                        val normAligns = List(colCount) { c -> aligns.getOrElse(c) { TableAlign.Left } }
                        val headers = List(colCount) { c -> parseInlines(headerCells.getOrElse(c) { "" }) }
                        val rows = ArrayList<List<List<Inline>>>()
                        i += 2
                        while (i < end && lines[i].isNotBlank() && '|' in lines[i] && !isBlockOpener(lines[i])) {
                            val cells = splitTableRow(lines[i])
                            rows += List(colCount) { c -> parseInlines(cells.getOrElse(c) { "" }) }
                            i++
                        }
                        blocks += Block.Table(normAligns, headers, rows)
                        continue
                    }
                }
            }

            // 5. Horizontal rule
            if (hrRegex.matches(line)) {
                blocks += Block.HorizontalRule
                i++
                continue
            }

            // 6. Footnote definition
            val fnm = footnoteDefRegex.matchEntire(line)
            if (fnm != null) {
                val label = fnm.groupValues[1].trim()
                val bodyLines = ArrayList<String>().apply { add(fnm.groupValues[2].trim()) }
                i++
                while (i < end && lines[i].isNotBlank() && (lines[i].startsWith("  ") || lines[i].startsWith("\t")) && !isBlockOpener(lines[i])) {
                    bodyLines += lines[i].trim()
                    i++
                }
                blocks += Block.FootnoteDef(label, parseParagraphLines(bodyLines))
                continue
            }

            // 7. List item
            val li = matchListItem(line)
            if (li != null) {
                val itemLines = ArrayList<String>().apply { add(li.body) }
                i++
                while (i < end && lines[i].isNotBlank() && (lines[i].startsWith("  ") || lines[i].startsWith("\t")) && !isBlockOpener(lines[i])) {
                    itemLines += lines[i].trim()
                    i++
                }
                blocks += Block.ListItem(li.kind, li.indent, li.marker, li.checked, parseParagraphLines(itemLines))
                continue
            }

            // 8. Setext Heading
            if (i + 1 < end && (setextH1Regex.matches(lines[i + 1]) || setextH2Regex.matches(lines[i + 1]))) {
                val level = if (setextH1Regex.matches(lines[i + 1])) 1 else 2
                blocks += Block.Heading(level, parseInlines(line.trim()))
                i += 2
                continue
            }

            // 9. Paragraph
            val paraLines = ArrayList<String>().apply { add(line) }
            i++
            while (i < end && lines[i].isNotBlank() && !isBlockOpener(lines[i])) {
                if (i + 1 < end && (parseTableDelimiter(lines[i + 1]) != null || setextH1Regex.matches(lines[i + 1]) || setextH2Regex.matches(lines[i + 1]))) {
                    break
                }
                paraLines += lines[i]
                i++
            }
            blocks += Block.Paragraph(parseParagraphLines(paraLines))
        }

        return blocks
    }

    private data class ListMatch(
        val kind: ListKind,
        val indent: Int,
        val marker: String,
        val checked: Boolean?,
        val body: String,
    )

    private fun computeIndent(ws: String): Int {
        var cols = 0
        for (c in ws) cols += if (c == '\t') 2 else 1
        return (cols / 2).coerceIn(0, 5)
    }

    private fun matchListItem(line: String): ListMatch? {
        taskListRegex.matchEntire(line)?.let { m ->
            val done = m.groupValues[2] == "x" || m.groupValues[2] == "X"
            return ListMatch(ListKind.Task, computeIndent(m.groupValues[1]), if (done) "☑" else "☐", done, m.groupValues[3])
        }
        unorderedListRegex.matchEntire(line)?.let { m ->
            val indent = computeIndent(m.groupValues[1])
            val marker = when (indent) {
                0 -> "•"
                1 -> "◦"
                else -> "▪"
            }
            return ListMatch(ListKind.Unordered, indent, marker, null, m.groupValues[2])
        }
        orderedListRegex.matchEntire(line)?.let { m ->
            val punct = m.groupValues[3].ifEmpty { m.groupValues[4] }
            return ListMatch(ListKind.Ordered, computeIndent(m.groupValues[1]), m.groupValues[2] + punct, null, m.groupValues[5])
        }
        return null
    }

    private fun isBlockOpener(line: String): Boolean =
        fenceOpenRegex.matches(line)
            || atxHeadingRegex.matches(line)
            || quoteRegex.matches(line)
            || hrRegex.matches(line)
            || footnoteDefRegex.matches(line)
            || matchListItem(line) != null

    private fun parseTableDelimiter(line: String): List<TableAlign>? {
        if (line.isBlank() || '-' !in line) return null
        val cells = splitTableRow(line)
        if (cells.isEmpty() || (cells.size == 1 && '|' !in line)) return null
        val out = ArrayList<TableAlign>(cells.size)
        for (raw in cells) {
            val c = raw.trim()
            if (!tableDelimCellRegex.matches(c)) return null
            val left = c.startsWith(':')
            val right = c.endsWith(':')
            out += when {
                left && right -> TableAlign.Center
                right -> TableAlign.Right
                else -> TableAlign.Left
            }
        }
        return out
    }

    private fun splitTableRow(line: String): List<String> {
        var s = line.trim()
        if (s.startsWith('|')) s = s.substring(1)
        if (s.endsWith('|') && !s.endsWith("""\|""")) s = s.dropLast(1)
        val cells = ArrayList<String>()
        val cur = StringBuilder()
        var i = 0
        while (i < s.length) {
            if (s[i] == '\\' && i + 1 < s.length && s[i + 1] == '|') {
                cur.append('|')
                i += 2
                continue
            }
            if (s[i] == '|') {
                cells += cur.toString().trim()
                cur.setLength(0)
                i++
                continue
            }
            cur.append(s[i])
            i++
        }
        cells += cur.toString().trim()
        return cells
    }

    private fun parseParagraphLines(lines: List<String>): List<Inline> {
        val out = ArrayList<Inline>()
        lines.forEachIndexed { idx, rawLine ->
            if (idx > 0) out += Inline.SoftBreak
            val line = when {
                rawLine.endsWith("  ") -> rawLine.trimEnd(' ')
                rawLine.endsWith('\\') && idx + 1 < lines.size -> rawLine.dropLast(1)
                else -> rawLine
            }
            parseInlineCore(line, 0, line.length, out, depth = 0)
        }
        return out
    }

    private fun isAsciiWordChar(c: Char): Boolean =
        (c in '0'..'9') || (c in 'A'..'Z') || (c in 'a'..'z')

    private fun isEscapable(c: Char): Boolean =
        c in """\`*_{}[]()#+-.!~=>|<"""

    private fun findMatchingBackticks(input: String, from: Int, end: Int, count: Int): Int {
        var i = from
        while (i < end) {
            if (input[i] == '`') {
                var run = 0
                while (i + run < end && input[i + run] == '`') run++
                if (run == count) return i
                i += run
                continue
            }
            i++
        }
        return -1
    }

    private fun findClosingDelimiter(input: String, from: Int, end: Int, delim: String, wordBoundary: Boolean): Int {
        if (from >= end || input[from].isWhitespace()) return -1
        var i = from
        val dLen = delim.length
        while (i <= end - dLen) {
            if (input[i] == '\\' && i + 1 < end) {
                i += 2
                continue
            }
            if (input[i] == '`') {
                var run = 0
                while (i + run < end && input[i + run] == '`') run++
                val close = findMatchingBackticks(input, i + run, end, run)
                i = if (close >= 0) close + run else i + run
                continue
            }
            if (input.regionMatches(i, delim, 0, dLen) && i > from && !input[i - 1].isWhitespace()) {
                val after = i + dLen
                if (!wordBoundary || after >= end || !isAsciiWordChar(input[after])) return i
            }
            i++
        }
        return -1
    }

    private fun findSingleClosingChar(input: String, from: Int, end: Int, marker: Char, wordBoundary: Boolean): Int {
        var i = from
        while (i < end) {
            if (input[i] == '\\' && i + 1 < end) {
                i += 2
                continue
            }
            if (input[i] == '`') {
                var run = 0
                while (i + run < end && input[i + run] == '`') run++
                val close = findMatchingBackticks(input, i + run, end, run)
                i = if (close >= 0) close + run else i + run
                continue
            }
            if (input[i] == marker) {
                if (i + 1 < end && input[i + 1] == marker) {
                    i += 2
                    continue
                }
                if (i > from && !input[i - 1].isWhitespace()) {
                    val after = i + 1
                    if (!wordBoundary || after >= end || !isAsciiWordChar(input[after])) return i
                }
            }
            i++
        }
        return -1
    }

    private data class LinkParse(val labelStart: Int, val labelEnd: Int, val url: String, val after: Int)

    private fun parseLinkOrImage(input: String, openBracket: Int, end: Int): LinkParse? {
        var depth = 0
        var labelEnd = -1
        var i = openBracket + 1
        while (i < end) {
            if (input[i] == '\\' && i + 1 < end) { i += 2; continue }
            if (input[i] == '[') depth++
            else if (input[i] == ']') {
                if (depth == 0) { labelEnd = i; break }
                depth--
            }
            i++
        }
        if (labelEnd < 0 || labelEnd + 1 >= end || input[labelEnd + 1] != '(') return null
        var parenDepth = 0
        val uStart = labelEnd + 2
        var uEnd = -1
        var j = uStart
        while (j < end) {
            if (input[j] == '\\' && j + 1 < end) { j += 2; continue }
            if (input[j] == '(') parenDepth++
            else if (input[j] == ')') {
                if (parenDepth == 0) { uEnd = j; break }
                parenDepth--
            }
            j++
        }
        if (uEnd <= uStart) return null
        var rawDest = input.substring(uStart, uEnd).trim()
        if (rawDest.startsWith('<')) {
            val gt = rawDest.indexOf('>')
            if (gt > 1) rawDest = rawDest.substring(1, gt)
        } else {
            val sp = rawDest.indexOfFirst { it == ' ' || it == '\t' }
            if (sp > 0) rawDest = rawDest.substring(0, sp)
        }
        if (rawDest.isEmpty()) return null
        return LinkParse(openBracket + 1, labelEnd, rawDest, uEnd + 1)
    }

    private fun parseInlineCore(input: String, start: Int, end: Int, out: MutableList<Inline>, depth: Int) {
        if (depth > 8) {
            if (start < end) out += Inline.Text(input.substring(start, end))
            return
        }
        val plain = StringBuilder()
        fun flushPlain() {
            if (plain.isNotEmpty()) {
                out += Inline.Text(plain.toString())
                plain.setLength(0)
            }
        }
        var i = start
        while (i < end) {
            val ch = input[i]

            if (ch == '\\' && i + 1 < end && isEscapable(input[i + 1])) {
                plain.append(input[i + 1])
                i += 2
                continue
            }

            if (ch == '`') {
                var run = 0
                while (i + run < end && input[i + run] == '`') run++
                val close = findMatchingBackticks(input, i + run, end, run)
                if (close >= i + run) {
                    flushPlain()
                    var code = input.substring(i + run, close)
                    if (code.length >= 2 && code.first() == ' ' && code.last() == ' ' && !code.all { it == ' ' }) {
                        code = code.substring(1, code.length - 1)
                    }
                    out += Inline.CodeSpan(code)
                    i = close + run
                    continue
                }
                plain.append(input, i, i + run)
                i += run
                continue
            }

            if (ch == '!' && i + 1 < end && input[i + 1] == '[') {
                val img = parseLinkOrImage(input, i + 1, end)
                if (img != null) {
                    flushPlain()
                    out += Inline.Image(input.substring(img.labelStart, img.labelEnd), img.url)
                    i = img.after
                    continue
                }
            }

            if (ch == '[') {
                if (i + 1 < end && input[i + 1] == '^') {
                    val closeBracket = input.indexOf(']', i + 2)
                    if (closeBracket > i + 2 && closeBracket < end) {
                        val fnLabel = input.substring(i + 2, closeBracket).trim()
                        if (fnLabel.isNotEmpty() && ' ' !in fnLabel) {
                            flushPlain()
                            out += Inline.FootnoteRef(fnLabel)
                            i = closeBracket + 1
                            continue
                        }
                    }
                }
                val link = parseLinkOrImage(input, i, end)
                if (link != null) {
                    flushPlain()
                    val labelNodes = ArrayList<Inline>()
                    parseInlineCore(input, link.labelStart, link.labelEnd, labelNodes, depth + 1)
                    out += Inline.Link(labelNodes, link.url)
                    i = link.after
                    continue
                }
            }

            if (ch == '<') {
                val gt = input.indexOf('>', i + 1)
                if (gt > i + 1 && gt < end) {
                    val inside = input.substring(i + 1, gt)
                    val lower = inside.lowercase()
                    if ((lower.startsWith("http://") || lower.startsWith("https://")) && inside.none { it.isWhitespace() }) {
                        flushPlain()
                        out += Inline.Link(listOf(Inline.Text(inside)), inside)
                        i = gt + 1
                        continue
                    }
                    if ('@' in inside && inside.none { it.isWhitespace() } && inside.indexOf('.') > inside.indexOf('@')) {
                        flushPlain()
                        out += Inline.Link(listOf(Inline.Text(inside)), "mailto:$inside")
                        i = gt + 1
                        continue
                    }
                }
                val htm = htmlTagRegex.find(input.substring(i, end))
                if (htm != null) {
                    val tag = htm.groupValues[1].lowercase().trimEnd('/', ' ')
                    if (tag == "br") {
                        flushPlain()
                        out += Inline.SoftBreak
                        i += htm.value.length
                        continue
                    }
                    val closeTag = "</$tag>"
                    val innerStart = i + htm.value.length
                    val closeIdx = input.indexOf(closeTag, startIndex = innerStart, ignoreCase = true)
                    if (closeIdx in innerStart until end) {
                        flushPlain()
                        when (tag) {
                            "code" -> out += Inline.CodeSpan(input.substring(innerStart, closeIdx))
                            "sup" -> out += Inline.Super(input.substring(innerStart, closeIdx))
                            "sub" -> out += Inline.Sub(input.substring(innerStart, closeIdx))
                            else -> {
                                val children = ArrayList<Inline>()
                                parseInlineCore(input, innerStart, closeIdx, children, depth + 1)
                                out += when (tag) {
                                    "u" -> Inline.Underline(children)
                                    "mark" -> Inline.Highlight(children)
                                    "s", "del" -> Inline.Strike(children)
                                    "b", "strong" -> Inline.Strong(children)
                                    else -> Inline.Emphasis(children)
                                }
                            }
                        }
                        i = closeIdx + closeTag.length
                        continue
                    }
                }
            }

            if ((ch == 'h' || ch == 'H') && i + 7 < end) {
                val m = bareUrlRegex.find(input.substring(i, end))
                if (m != null) {
                    val url = m.value.trimEnd('.', ',', ';', '!', '?')
                    if (url.length >= 10) {
                        flushPlain()
                        out += Inline.Link(listOf(Inline.Text(url)), url)
                        i += url.length
                        continue
                    }
                }
            }

            if ((ch == '*' || ch == '_') && i + 2 < end && input[i + 1] == ch && input[i + 2] == ch) {
                val blocked = ch == '_' && i > start && isAsciiWordChar(input[i - 1])
                if (!blocked) {
                    val delim = if (ch == '*') "***" else "___"
                    val close = findClosingDelimiter(input, i + 3, end, delim, wordBoundary = ch == '_')
                    if (close > i + 3) {
                        flushPlain()
                        val inner = ArrayList<Inline>()
                        parseInlineCore(input, i + 3, close, inner, depth + 1)
                        out += Inline.Strong(listOf(Inline.Emphasis(inner)))
                        i = close + 3
                        continue
                    }
                }
            }

            if ((ch == '*' || ch == '_') && i + 1 < end && input[i + 1] == ch) {
                val blocked = ch == '_' && i > start && isAsciiWordChar(input[i - 1])
                if (!blocked) {
                    val delim = if (ch == '*') "**" else "__"
                    val close = findClosingDelimiter(input, i + 2, end, delim, wordBoundary = ch == '_')
                    if (close > i + 2) {
                        flushPlain()
                        val inner = ArrayList<Inline>()
                        parseInlineCore(input, i + 2, close, inner, depth + 1)
                        out += Inline.Strong(inner)
                        i = close + 2
                        continue
                    }
                }
            }

            if (ch == '~' && i + 1 < end && input[i + 1] == '~') {
                val close = findClosingDelimiter(input, i + 2, end, "~~", wordBoundary = false)
                if (close > i + 2) {
                    flushPlain()
                    val inner = ArrayList<Inline>()
                    parseInlineCore(input, i + 2, close, inner, depth + 1)
                    out += Inline.Strike(inner)
                    i = close + 2
                    continue
                }
            }

            if (ch == '=' && i + 1 < end && input[i + 1] == '=') {
                val close = findClosingDelimiter(input, i + 2, end, "==", wordBoundary = false)
                if (close > i + 2) {
                    flushPlain()
                    val inner = ArrayList<Inline>()
                    parseInlineCore(input, i + 2, close, inner, depth + 1)
                    out += Inline.Highlight(inner)
                    i = close + 2
                    continue
                }
            }

            if ((ch == '*' || ch == '_') && (i + 1 >= end || input[i + 1] != ch)) {
                val blocked = ch == '_' && i > start && isAsciiWordChar(input[i - 1])
                if (!blocked && i + 1 < end && !input[i + 1].isWhitespace()) {
                    val close = findSingleClosingChar(input, i + 1, end, ch, wordBoundary = ch == '_')
                    if (close > i + 1) {
                        flushPlain()
                        val inner = ArrayList<Inline>()
                        parseInlineCore(input, i + 1, close, inner, depth + 1)
                        out += Inline.Emphasis(inner)
                        i = close + 1
                        continue
                    }
                }
            }

            plain.append(ch)
            i++
        }
        flushPlain()
    }
}

private data class NoteInlineStyle(
    val bold: Boolean = false,
    val italic: Boolean = false,
    val strike: Boolean = false,
    val underline: Boolean = false,
    val highlight: Boolean = false,
    val muted: Boolean = false,
)

@Composable
fun NoteRichText(
    text: String,
    modifier: Modifier = Modifier,
    fontSize: Float = 13f,
    color: Color = YY.c.t1,
    clamped: Boolean = false,
) {
    val blocks = remember(text) { NoteMarkdown.parse(text) }
    if (blocks.isEmpty()) {
        Text(
            NoteMarkdown.normalizeNewlines(text),
            style = YY.font(fontSize),
            color = color,
            maxLines = if (clamped) 4 else Int.MAX_VALUE,
            overflow = if (clamped) TextOverflow.Ellipsis else TextOverflow.Clip,
            modifier = modifier,
        )
        return
    }
    if (clamped) {
        Text(
            noteRichAnnotated(blocks, text, fontSize),
            style = YY.font(fontSize),
            color = color,
            maxLines = 4,
            overflow = TextOverflow.Ellipsis,
            modifier = modifier,
        )
        return
    }
    NoteBlocksColumn(blocks, fontSize, color, modifier)
}

@Composable
private fun NoteBlocksColumn(
    blocks: List<NoteMarkdown.Block>,
    fontSize: Float,
    bodyColor: Color,
    modifier: Modifier = Modifier,
) {
    val accent = YY.tint.accent
    val t1 = YY.c.t1
    val t2 = YY.c.t2
    val t3 = YY.c.t3
    val inset = YY.c.inset
    val line = YY.c.line
    val mkY = YY.c.mkY

    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        blocks.forEachIndexed { idx, block ->
            when (block) {
                is NoteMarkdown.Block.Heading -> {
                    val hSize = when (block.level) {
                        1 -> fontSize + 3.4f
                        2 -> fontSize + 2.0f
                        3 -> fontSize + 1.0f
                        4 -> fontSize + 0.3f
                        else -> fontSize
                    }
                    Text(
                        renderNoteInlines(block.inlines, hSize, accent, t1, t3, inset, mkY, NoteInlineStyle(bold = true)),
                        style = YY.font(hSize, weight = if (block.level == 1) FontWeight.Bold else FontWeight.SemiBold),
                        color = if (block.level >= 5) t2 else t1,
                        modifier = Modifier.padding(top = if (idx > 0) (if (block.level <= 2) 4.dp else 2.dp) else 0.dp),
                    )
                }

                is NoteMarkdown.Block.Paragraph -> {
                    Text(
                        renderNoteInlines(block.inlines, fontSize, accent, t1, t3, inset, mkY),
                        style = YY.font(fontSize),
                        color = bodyColor,
                    )
                }

                is NoteMarkdown.Block.ListItem -> {
                    Row(
                        modifier = Modifier.padding(start = (block.indent * 16).dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        when (block.kind) {
                            NoteMarkdown.ListKind.Task -> {
                                val done = block.checked == true
                                Box(
                                    modifier = Modifier
                                        .padding(top = 3.dp)
                                        .size(14.dp)
                                        .clip(RoundedCornerShape(3.dp))
                                        .background(if (done) accent else Color.Transparent)
                                        .border(1.2.dp, if (done) accent else t3, RoundedCornerShape(3.dp)),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    if (done) Icon(Icons.check, null, tint = Color.White, modifier = Modifier.size(9.dp))
                                }
                                Text(
                                    renderNoteInlines(block.inlines, fontSize, accent, t1, t3, inset, mkY, NoteInlineStyle(strike = done, muted = done)),
                                    style = YY.font(fontSize),
                                    color = if (done) t3 else bodyColor,
                                    modifier = Modifier.weight(1f),
                                )
                            }

                            NoteMarkdown.ListKind.Ordered -> {
                                Text(
                                    block.marker,
                                    style = YY.font(maxOf(11f, fontSize - 0.3f), weight = FontWeight.SemiBold, tnum = true),
                                    color = accent,
                                    textAlign = TextAlign.End,
                                    modifier = Modifier.widthIn(min = 16.dp),
                                )
                                Text(
                                    renderNoteInlines(block.inlines, fontSize, accent, t1, t3, inset, mkY),
                                    style = YY.font(fontSize),
                                    color = bodyColor,
                                    modifier = Modifier.weight(1f),
                                )
                            }

                            NoteMarkdown.ListKind.Unordered -> {
                                Text(
                                    block.marker,
                                    style = YY.font(fontSize, weight = FontWeight.Bold),
                                    color = if (block.indent == 0) accent else t2,
                                    textAlign = TextAlign.Center,
                                    modifier = Modifier.width(12.dp),
                                )
                                Text(
                                    renderNoteInlines(block.inlines, fontSize, accent, t1, t3, inset, mkY),
                                    style = YY.font(fontSize),
                                    color = bodyColor,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }

                is NoteMarkdown.Block.BlockQuote -> {
                    if (block.calloutType != null) {
                        val accentCol = when (block.calloutType) {
                            "TIP" -> YY.c.ok
                            "WARNING" -> YY.c.warn
                            "CAUTION", "DANGER" -> YY.c.danger
                            else -> accent
                        }
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(IntrinsicSize.Min)
                                .clip(RoundedCornerShape(6.dp))
                                .background(accentCol.copy(alpha = 0.08f))
                                .border(0.75.dp, accentCol.copy(alpha = 0.28f), RoundedCornerShape(6.dp)),
                        ) {
                            Box(Modifier.width(3.dp).fillMaxHeight().background(accentCol))
                            Column(
                                Modifier.weight(1f).padding(horizontal = 10.dp, vertical = 7.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Text(
                                    block.calloutTitle ?: block.calloutType,
                                    style = YY.font(maxOf(11.5f, fontSize - 0.6f), weight = FontWeight.SemiBold),
                                    color = accentCol,
                                )
                                if (block.children.isNotEmpty()) {
                                    NoteBlocksColumn(block.children, fontSize, t2)
                                }
                            }
                        }
                    } else {
                        Row(
                            modifier = Modifier.height(IntrinsicSize.Min),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(
                                Modifier
                                    .padding(vertical = 2.dp)
                                    .width(2.5.dp)
                                    .fillMaxHeight()
                                    .clip(RoundedCornerShape(2.dp))
                                    .background(accent.copy(alpha = 0.45f)),
                            )
                            NoteBlocksColumn(block.children, fontSize, t2, Modifier.weight(1f))
                        }
                    }
                }

                is NoteMarkdown.Block.CodeBlock -> {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(6.dp))
                            .background(inset)
                            .border(0.75.dp, line, RoundedCornerShape(6.dp))
                            .padding(horizontal = 10.dp, vertical = 7.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        block.language?.let { lang ->
                            Text(
                                lang,
                                fontFamily = FontFamily.Monospace,
                                fontSize = 10.5.sp,
                                color = t3,
                            )
                        }
                        Box(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())) {
                            Text(
                                block.code,
                                fontFamily = FontFamily.Monospace,
                                fontSize = maxOf(11f, fontSize - 1.1f).sp,
                                lineHeight = (maxOf(11f, fontSize - 1.1f) * 1.55f).sp,
                                color = t1,
                            )
                        }
                    }
                }

                is NoteMarkdown.Block.Table -> {
                    val cellSize = maxOf(11.5f, fontSize - 0.8f)
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                    ) {
                        Column(
                            modifier = Modifier
                                .clip(RoundedCornerShape(6.dp))
                                .border(0.75.dp, line, RoundedCornerShape(6.dp)),
                        ) {
                            Row(
                                modifier = Modifier
                                    .background(inset)
                                    .height(IntrinsicSize.Min),
                            ) {
                                block.headers.forEachIndexed { c, cell ->
                                    if (c > 0) Box(Modifier.width(0.75.dp).fillMaxHeight().background(line))
                                    val align = block.alignments.getOrElse(c) { NoteMarkdown.TableAlign.Left }
                                    Text(
                                        renderNoteInlines(cell, cellSize, accent, t1, t3, inset, mkY, NoteInlineStyle(bold = true)),
                                        style = YY.font(cellSize, weight = FontWeight.SemiBold),
                                        color = t1,
                                        textAlign = tableTextAlign(align),
                                        modifier = Modifier.widthIn(min = 64.dp).padding(horizontal = 9.dp, vertical = 5.dp),
                                    )
                                }
                            }
                            block.rows.forEach { row ->
                                HorizontalDivider(thickness = 0.75.dp, color = line)
                                Row(Modifier.height(IntrinsicSize.Min)) {
                                    row.forEachIndexed { c, cell ->
                                        if (c > 0) Box(Modifier.width(0.75.dp).fillMaxHeight().background(line))
                                        val align = block.alignments.getOrElse(c) { NoteMarkdown.TableAlign.Left }
                                        Text(
                                            renderNoteInlines(cell, cellSize, accent, t1, t3, inset, mkY),
                                            style = YY.font(cellSize),
                                            color = bodyColor,
                                            textAlign = tableTextAlign(align),
                                            modifier = Modifier.widthIn(min = 64.dp).padding(horizontal = 9.dp, vertical = 5.dp),
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                NoteMarkdown.Block.HorizontalRule -> {
                    HorizontalDivider(
                        thickness = 1.dp,
                        color = line,
                        modifier = Modifier.padding(vertical = 3.dp),
                    )
                }

                is NoteMarkdown.Block.FootnoteDef -> {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Top) {
                        Text(
                            "[${block.label}]",
                            style = YY.font(maxOf(10.5f, fontSize - 1.5f), weight = FontWeight.SemiBold),
                            color = accent,
                        )
                        Text(
                            renderNoteInlines(block.inlines, maxOf(11.5f, fontSize - 1f), accent, t1, t3, inset, mkY),
                            style = YY.font(maxOf(11.5f, fontSize - 1f)),
                            color = t2,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }
    }
}

private fun tableTextAlign(a: NoteMarkdown.TableAlign): TextAlign = when (a) {
    NoteMarkdown.TableAlign.Left -> TextAlign.Start
    NoteMarkdown.TableAlign.Center -> TextAlign.Center
    NoteMarkdown.TableAlign.Right -> TextAlign.End
}

@Composable
fun noteRichAnnotated(rawText: String, fontSize: Float = 12.5f): AnnotatedString {
    val blocks = remember(rawText) { NoteMarkdown.parse(rawText) }
    return noteRichAnnotated(blocks, rawText, fontSize)
}

@Composable
private fun noteRichAnnotated(
    blocks: List<NoteMarkdown.Block>,
    rawText: String,
    fontSize: Float = 12.5f,
): AnnotatedString {
    val accent = YY.tint.accent
    val t1 = YY.c.t1
    val t3 = YY.c.t3
    val inset = YY.c.inset
    val mkY = YY.c.mkY
    if (blocks.isEmpty()) return AnnotatedString(NoteMarkdown.normalizeNewlines(rawText))
    return remember(blocks, fontSize, accent, t1, t3, inset, mkY) { buildAnnotatedString {
        var needBreak = false
        fun appendBlock(block: NoteMarkdown.Block) {
            if (block is NoteMarkdown.Block.HorizontalRule) return
            if (needBreak) append("\n")
            needBreak = true
            when (block) {
                is NoteMarkdown.Block.Heading ->
                    appendInlines(block.inlines, NoteInlineStyle(bold = true), fontSize + 0.6f, accent, t1, t3, inset, mkY)
                is NoteMarkdown.Block.Paragraph ->
                    appendInlines(block.inlines, NoteInlineStyle(), fontSize, accent, t1, t3, inset, mkY)
                is NoteMarkdown.Block.ListItem -> {
                    val pad = if (block.indent > 0) "  ".repeat(block.indent) else ""
                    withStyle(SpanStyle(fontWeight = FontWeight.SemiBold, color = accent)) {
                        append("$pad${block.marker}\u00A0")
                    }
                    val done = block.kind == NoteMarkdown.ListKind.Task && block.checked == true
                    appendInlines(block.inlines, NoteInlineStyle(strike = done, muted = done), fontSize, accent, t1, t3, inset, mkY)
                }
                is NoteMarkdown.Block.BlockQuote -> {
                    withStyle(SpanStyle(color = t3)) { append("▎\u00A0") }
                    block.children.forEachIndexed { idx, child ->
                        if (idx > 0) append("\n")
                        needBreak = false
                        appendBlock(child)
                    }
                    needBreak = true
                }
                is NoteMarkdown.Block.CodeBlock -> {
                    withStyle(SpanStyle(fontFamily = FontFamily.Monospace, fontSize = maxOf(10.5f, fontSize - 1f).sp, background = inset, color = accent)) {
                        append(block.code.replace("\n", " "))
                    }
                }
                is NoteMarkdown.Block.Table -> {
                    block.headers.forEachIndexed { c, cell ->
                        if (c > 0) append(" · ")
                        appendInlines(cell, NoteInlineStyle(bold = true), fontSize, accent, t1, t3, inset, mkY)
                    }
                }
                NoteMarkdown.Block.HorizontalRule -> Unit
                is NoteMarkdown.Block.FootnoteDef -> {
                    withStyle(SpanStyle(fontWeight = FontWeight.SemiBold, color = accent)) { append("[${block.label}] ") }
                    appendInlines(block.inlines, NoteInlineStyle(muted = true), fontSize, accent, t1, t3, inset, mkY)
                }
            }
        }
        for (b in blocks) appendBlock(b)
    } }
}

private fun renderNoteInlines(
    inlines: List<NoteMarkdown.Inline>,
    fontSize: Float,
    accent: Color,
    t1: Color,
    t3: Color,
    inset: Color,
    mkY: Color,
    base: NoteInlineStyle = NoteInlineStyle(),
): AnnotatedString = buildAnnotatedString {
    appendInlines(inlines, base, fontSize, accent, t1, t3, inset, mkY)
}

private fun AnnotatedString.Builder.appendInlines(
    inlines: List<NoteMarkdown.Inline>,
    style: NoteInlineStyle,
    fontSize: Float,
    accent: Color,
    t1: Color,
    t3: Color,
    inset: Color,
    mkY: Color,
) {
    for (node in inlines) {
        when (node) {
            is NoteMarkdown.Inline.Text -> {
                val deco = when {
                    style.strike && style.underline -> TextDecoration.combine(listOf(TextDecoration.LineThrough, TextDecoration.Underline))
                    style.strike -> TextDecoration.LineThrough
                    style.underline -> TextDecoration.Underline
                    else -> null
                }
                val fg = when {
                    style.highlight -> t1
                    style.strike || style.muted -> t3
                    else -> Color.Unspecified
                }
                val span = SpanStyle(
                    fontWeight = if (style.bold) FontWeight.SemiBold else null,
                    fontStyle = if (style.italic) FontStyle.Italic else null,
                    textDecoration = deco,
                    color = fg,
                    background = if (style.highlight) mkY else Color.Unspecified,
                )
                withStyle(span) { append(node.value) }
            }

            is NoteMarkdown.Inline.Strong ->
                appendInlines(node.children, style.copy(bold = true), fontSize, accent, t1, t3, inset, mkY)

            is NoteMarkdown.Inline.Emphasis ->
                appendInlines(node.children, style.copy(italic = true), fontSize, accent, t1, t3, inset, mkY)

            is NoteMarkdown.Inline.Strike ->
                appendInlines(node.children, style.copy(strike = true), fontSize, accent, t1, t3, inset, mkY)

            is NoteMarkdown.Inline.Highlight ->
                appendInlines(node.children, style.copy(highlight = true), fontSize, accent, t1, t3, inset, mkY)

            is NoteMarkdown.Inline.Underline ->
                appendInlines(node.children, style.copy(underline = true), fontSize, accent, t1, t3, inset, mkY)

            is NoteMarkdown.Inline.CodeSpan -> {
                withStyle(
                    SpanStyle(
                        fontFamily = FontFamily.Monospace,
                        fontSize = maxOf(10.5f, fontSize - 1f).sp,
                        background = inset,
                        color = accent,
                        textDecoration = if (style.strike) TextDecoration.LineThrough else null,
                    ),
                ) {
                    append("\u00A0${node.code}\u00A0")
                }
            }

            is NoteMarkdown.Inline.Link -> {
                if (NoteMarkdown.isSafeLinkUri(node.url)) {
                    withLink(
                        LinkAnnotation.Url(
                            url = node.url.trim(),
                            styles = TextLinkStyles(SpanStyle(color = accent, textDecoration = TextDecoration.Underline)),
                        ),
                    ) {
                        appendInlines(node.label, style.copy(underline = true), fontSize, accent, t1, t3, inset, mkY)
                    }
                } else {
                    withStyle(SpanStyle(color = accent, textDecoration = TextDecoration.Underline)) {
                        appendInlines(node.label, style.copy(underline = true), fontSize, accent, t1, t3, inset, mkY)
                    }
                }
            }

            is NoteMarkdown.Inline.Image -> {
                val label = if (node.alt.isBlank()) app.yuyue.t("[图片]") else app.yuyue.t("[图片: %@]", node.alt)
                if (NoteMarkdown.isSafeLinkUri(node.url)) {
                    withLink(
                        LinkAnnotation.Url(
                            url = node.url.trim(),
                            styles = TextLinkStyles(SpanStyle(color = accent, fontSize = maxOf(11f, fontSize - 0.8f).sp)),
                        ),
                    ) { append(label) }
                } else {
                    withStyle(SpanStyle(color = t3, fontSize = maxOf(11f, fontSize - 0.8f).sp)) { append(label) }
                }
            }

            is NoteMarkdown.Inline.FootnoteRef -> {
                withStyle(SpanStyle(fontSize = maxOf(10f, fontSize - 2f).sp, fontWeight = FontWeight.SemiBold, color = accent)) {
                    append("[${node.label}]")
                }
            }

            is NoteMarkdown.Inline.Super -> {
                withStyle(SpanStyle(fontSize = maxOf(9.5f, fontSize - 2.5f).sp, baselineShift = BaselineShift.Superscript)) {
                    append(node.value)
                }
            }

            is NoteMarkdown.Inline.Sub -> {
                withStyle(SpanStyle(fontSize = maxOf(9.5f, fontSize - 2.5f).sp, baselineShift = BaselineShift.Subscript)) {
                    append(node.value)
                }
            }

            NoteMarkdown.Inline.SoftBreak -> append("\n")
        }
    }
}
