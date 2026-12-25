package app.yuyue.reader

import app.yuyue.speech.AudiobookLiveTranscript
import app.yuyue.speech.AudiobookTranscriptLine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.ReadHighlightStyle
import java.io.File
import uniffi.yuyue_core.TextPoint as CoreTextPoint

class MediaReaderHTMLBuilderTest {

    @Test
    fun `escapeHtml escapes all five HTML metacharacters`() {
        val raw = """<script>alert("x" & 'y')</script>"""
        assertEquals(
            "&lt;script&gt;alert(&quot;x&quot; &amp; &#39;y&#39;)&lt;/script&gt;",
            MediaReaderHTMLBuilder.escapeHtml(raw),
        )
    }

    @Test
    fun `formatClock handles zero negative minutes and hours`() {
        assertEquals("00:00", MediaReaderHTMLBuilder.formatClock(-5.0))
        assertEquals("00:00", MediaReaderHTMLBuilder.formatClock(0.0))
        assertEquals("00:59", MediaReaderHTMLBuilder.formatClock(59.9))
        assertEquals("05:07", MediaReaderHTMLBuilder.formatClock(307.2))
        assertEquals("1:02:05", MediaReaderHTMLBuilder.formatClock(3725.8))
    }

    @Test
    fun `buildAudiobookLines groups paragraphs by gap sentence count and char ceiling`() {
        val raw = listOf(
            AudiobookTranscriptLine("l0", 0.0, 2.0, "  第一句很短。  "),
            AudiobookTranscriptLine("l1", 2.2, 4.0, "第二句接着说。"),
            // Gap >= 1.35s forces paragraph break
            AudiobookTranscriptLine("l2", 5.5, 8.0, "停顿很久之后开启新段。" + "字".repeat(45)),
            AudiobookTranscriptLine("l3", 8.1, 10.0, "第二句继续。" + "字".repeat(45)),
            AudiobookTranscriptLine("l4", 10.2, 12.0, "第三句凑满字数。"),
            // 3 sentences & >= 95 chars accumulated -> break before l5
            AudiobookTranscriptLine("l5", 12.3, 14.0, "甲".repeat(170)),
            // >= 165 chars in previous paragraph -> break before l6
            AudiobookTranscriptLine("l6", 14.1, 15.0, "最后一句。"),
        )

        val built = MediaReaderHTMLBuilder.buildAudiobookLines(raw, forceParagraphEvery = 3)
        assertEquals(7, built.size)
        assertEquals("第一句很短。", built[0].text)
        assertTrue(built[0].paragraphBreakBefore)
        assertFalse(built[1].paragraphBreakBefore)
        assertTrue(built[2].paragraphBreakBefore)
        assertFalse(built[3].paragraphBreakBefore)
        assertFalse(built[4].paragraphBreakBefore)
        assertTrue(built[5].paragraphBreakBefore)
        assertTrue(built[6].paragraphBreakBefore)
    }

    @Test
    fun `renderSentenceInnerHtml wraps fillers only when markFillers is enabled`() {
        val zh = "呃，其实那个，就是说我们嗯、怎么说呢，出发吧。"
        assertEquals(zh, MediaReaderHTMLBuilder.renderSentenceInnerHtml(zh, markFillers = false))
        val markedZh = MediaReaderHTMLBuilder.renderSentenceInnerHtml(zh, markFillers = true)
        assertTrue(markedZh.contains("<span class=\"yy-filler\">呃，</span>"))
        assertTrue(markedZh.contains("<span class=\"yy-filler\">那个，</span>"))
        assertTrue(markedZh.contains("<span class=\"yy-filler\">就是说</span>"))
        assertTrue(markedZh.contains("<span class=\"yy-filler\">嗯、</span>"))
        assertTrue(markedZh.contains("<span class=\"yy-filler\">怎么说呢，</span>"))

        val en = "Well, um, You know, like this is <great>."
        val markedEn = MediaReaderHTMLBuilder.renderSentenceInnerHtml(en, markFillers = true)
        assertTrue(markedEn.contains("<span class=\"yy-filler\">um, </span>"))
        assertTrue(markedEn.contains("<span class=\"yy-filler\">You know, </span>"))
        assertTrue(markedEn.contains("<span class=\"yy-filler\">like </span>"))
        assertTrue(markedEn.contains("&lt;great&gt;"))
    }

    @Test
    fun `buildBodyInnerHtml renders audiobook prose paragraphs and chapter header`() {
        val doc = MediaReaderDocument(
            docKey = "ab-1-ch0-map",
            kind = MediaReaderKind.Audiobook,
            section = 0u,
            lang = "zh-CN",
            kicker = "呐喊 · 鲁迅",
            title = "狂人日记",
            subtitle = "原声对齐",
            isSoloPodcast = false,
            chapterNumber = "01",
            lines = listOf(
                MediaReaderLine(0, "s0", 0.0, 2.0, "今天晚上，很好的月光。", paragraphBreakBefore = true),
                MediaReaderLine(1, "s1", 2.1, 4.0, "我不见他，已是三十多年。", paragraphBreakBefore = false),
                MediaReaderLine(2, "s2", 6.0, 8.0, "今天见了，精神分外爽快。", paragraphBreakBefore = true),
            ),
        )
        val body = MediaReaderHTMLBuilder.buildBodyInnerHtml(doc)
        assertTrue(body.contains("<header class=\"yy-media-head yy-ab-head\">"))
        assertTrue(body.contains("<span class=\"yy-ab-num\">01</span>"))
        assertTrue(body.contains("<h1 class=\"yy-media-title\">狂人日记</h1>"))
        assertTrue(body.contains("<span class=\"yy-ab-credit\">呐喊 · 鲁迅</span>"))
        assertTrue(body.contains("<div class=\"yy-ab-prose\">"))
        assertEquals(2, Regex("""<p class="yy-media-block">""").findAll(body).count())
        assertTrue(body.contains("<span class=\"yy-ab-breath\" aria-hidden=\"true\"><i></i><i></i><i></i></span>"))
        assertTrue(body.contains("<span class=\"s\" data-s=\"0\">今天晚上，很好的月光。</span><span class=\"s\" data-s=\"1\">我不见他，已是三十多年。</span></p>"))
    }

    @Test
    fun `buildBodyInnerHtml renders multi-speaker podcast turns ads bookrefs and coach cards`() {
        val doc = MediaReaderDocument(
            docKey = "pod-ep1-COACH-FULL",
            kind = MediaReaderKind.Podcast,
            section = 0u,
            lang = "en",
            kicker = "Tech Talk · 42 分",
            title = "AI & <Books>",
            subtitle = "双语助教",
            isSoloPodcast = false,
            showMonogram = "Tech Talk",
            lines = listOf(
                MediaReaderLine(
                    index = 0,
                    id = "p0",
                    startSec = 10.0,
                    endSec = 14.0,
                    text = "Hello world.",
                    speaker = "Host A",
                    speakerSlot = 0,
                    speakerRole = "主播",
                    paragraphBreakBefore = true,
                    adNoticeBefore = "已静默折叠赞助口播（00:00 · 00:10）",
                    markFillers = true,
                    translationText = "你好世界。",
                    coachNote = "开场问候",
                    bookRefTitle = "Sapiens",
                ),
                MediaReaderLine(
                    index = 1,
                    id = "p1",
                    startSec = 14.0,
                    endSec = 18.0,
                    text = "Welcome back!",
                    speaker = "Host A",
                    speakerSlot = 0,
                    paragraphBreakBefore = false,
                    bookRefTitle = "Sapiens", // duplicate inside same turn should be deduplicated
                ),
                MediaReaderLine(
                    index = 2,
                    id = "p2",
                    startSec = 19.0,
                    endSec = 23.0,
                    text = "um, Thanks for having me.",
                    speaker = "Guest <B>",
                    speakerSlot = 5, // wraps modulo 4 -> slot 1
                    paragraphBreakBefore = true,
                    markFillers = true,
                ),
            ),
        )
        val body = MediaReaderHTMLBuilder.buildBodyInnerHtml(doc)
        assertTrue(body.contains("<div class=\"yy-pod-emblem\" aria-hidden=\"true\"><span class=\"yy-pod-emblem-k\">POD</span><span class=\"yy-pod-emblem-t\">Tech Talk</span></div>"))
        assertTrue(body.contains("<h1 class=\"yy-media-title\">AI &amp; &lt;Books&gt;</h1>"))
        assertTrue(body.contains("<div class=\"yy-pod-ad\"><span class=\"yy-pod-ad-pill\">已静默折叠赞助口播（00:00 · 00:10）</span></div>"))
        assertTrue(body.contains("<div class=\"yy-media-block yy-pod-turn\" data-speaker-slot=\"0\">"))
        assertTrue(body.contains("<span class=\"yy-pod-speaker-pill\">Host A</span>"))
        assertTrue(body.contains("<span class=\"yy-pod-speaker-role\">主播</span>"))
        assertTrue(body.contains("<span class=\"yy-pod-time\">00:10</span>"))
        // Adjacent ASCII lines receive a space separator
        assertTrue(body.contains("<span class=\"s\" data-s=\"0\">Hello world.</span> <span class=\"s\" data-s=\"1\">Welcome back!</span>"))
        // Deduplicated book ref
        assertEquals(1, Regex("""yy-pod-bookref""").findAll(body).count() - 1) // minus row container class
        assertTrue(body.contains("<span class=\"yy-pod-bookref\">《Sapiens》</span>"))
        assertTrue(body.contains("<div class=\"yy-pod-coach-card\"><div>你好世界。</div><div class=\"yy-pod-coach-note\">开场问候</div></div>"))
        // Second turn slot wraps 5 % 4 = 1 and escapes speaker HTML
        assertTrue(body.contains("<div class=\"yy-media-block yy-pod-turn\" data-speaker-slot=\"1\">"))
        assertTrue(body.contains("<span class=\"yy-pod-speaker-pill\">Guest &lt;B&gt;</span>"))
        assertTrue(body.contains("<span class=\"yy-filler\">um, </span>Thanks for having me."))
    }

    @Test
    fun `buildBodyInnerHtml renders solo podcast with CJK monogram and section titles`() {
        val doc = MediaReaderDocument(
            docKey = "pod-solo",
            kind = MediaReaderKind.Podcast,
            section = 0u,
            lang = "zh-CN",
            kicker = "书房电台 · 18 分",
            title = "每周读后感",
            subtitle = "",
            isSoloPodcast = true,
            showMonogram = "书房电台",
            lines = listOf(
                MediaReaderLine(0, "s0", 65.0, 72.0, "第一部分先谈背景。", sectionTitle = "一、背景", paragraphBreakBefore = true),
                MediaReaderLine(1, "s1", 72.5, 78.0, "接着展开讨论。", paragraphBreakBefore = false),
            ),
        )
        val body = MediaReaderHTMLBuilder.buildBodyInnerHtml(doc)
        assertTrue(body.contains("<span class=\"yy-pod-emblem-t is-cjk\">书房</span>"))
        assertTrue(body.contains("<div class=\"yy-media-block yy-pod-solo\">"))
        assertTrue(body.contains("<span class=\"yy-pod-solo-dot\" aria-hidden=\"true\"></span>"))
        assertTrue(body.contains("<span class=\"yy-pod-time\">01:05</span>"))
        assertTrue(body.contains("<span class=\"yy-pod-speaker-role\">一、背景</span>"))
        assertFalse(body.contains("yy-pod-speaker-pill"))
    }

    @Test
    fun `findSearchHits finds case-insensitive and multiple matches per line`() {
        val lines = listOf(
            MediaReaderLine(0, "l0", 1.0, 3.0, "Reading books makes reading joyful."),
            MediaReaderLine(1, "l1", 4.0, 6.0, "No match here."),
            MediaReaderLine(2, "l2", 7.0, 9.0, "READING aloud helps memory."),
        )
        val hits = MediaReaderHTMLBuilder.findSearchHits(lines, "reading")
        assertEquals(3, hits.size)
        assertEquals("0-0", hits[0].id)
        assertEquals("Reading", hits[0].matched)
        assertEquals(0, hits[0].nth)
        assertEquals("0-1", hits[1].id)
        assertEquals("reading", hits[1].matched)
        assertEquals(1, hits[1].nth)
        assertEquals("2-0", hits[2].id)
        assertEquals("READING", hits[2].matched)
        assertEquals(7.0, hits[2].startSec, 0.001)
        assertTrue(MediaReaderHTMLBuilder.findSearchHits(lines, "   ").isEmpty())
    }

    @Test
    fun `buildFullDocument sets all Android reader root attributes assets and custom CSS`() {
        val doc = MediaReaderDocument(
            docKey = "pod-full",
            kind = MediaReaderKind.Podcast,
            section = 2u,
            lang = "zh-CN",
            kicker = "Show",
            title = "Title",
            subtitle = "",
            isSoloPodcast = true,
            lines = listOf(MediaReaderLine(0, "a", 0.0, 1.0, "测试句子", paragraphBreakBefore = true)),
        )
        val html = MediaReaderHTMLBuilder.buildFullDocument(
            doc = doc,
            paperId = "kami",
            fontSize = 19.0,
            readHighlightStyle = ReadHighlightStyle.SWEEP,
            hasCustomFont = true,
            topInset = 16.0,
            bottomInset = 92.0,
            sideMargin = 28.0,
            audioFocus = true,
            cleanFillers = true,
            blindBlur = true,
            einkOn = false,
            einkGray = false,
            fontsCss = "@font-face{font-family:\"yy-test\";src:url(\"/fonts/test.ttf\")}",
            cssVersion = "abc1",
            jsVersion = "def2",
            systemSansCss = SystemSans.css("sans-serif"),
        )
        assertTrue(html.contains("""data-yy-android="1""""))
        assertTrue(html.contains("""data-yy-paper="kami""""))
        assertTrue(html.contains("""data-yy-mode="scrolled""""))
        assertTrue(html.contains("""data-yy-kind="podcast""""))
        assertTrue(html.contains("""data-yy-font="1""""))
        assertTrue(html.contains("""data-yy-ink-style="sweep""""))
        assertTrue(html.contains("""data-yy-audio-focus="1""""))
        assertTrue(html.contains("""data-yy-clean-fillers="1""""))
        assertTrue(html.contains("""data-yy-blind="1""""))
        assertTrue(html.contains("""--yy-fs:19px;--yy-margin:28px;--yy-top:16px;--yy-bottom:92px;--yy-cols:1"""))
        assertTrue(html.contains("""href="/app/reader.css?v=abc1""""))
        assertTrue(html.contains("""src="/app/reader.js?v=def2""""))
        assertTrue(html.contains("""<style id="yy-fonts">@font-face{font-family:"yy-test";src:url("/fonts/test.ttf")}</style>"""))
        assertTrue(html.contains("""<style id="yy-system-sans">:root{--yy-sans:"sans-serif",sans-serif}</style>"""))
        assertTrue(html.contains("""<main id="yy-content" class="yy-section" data-section="2" data-kind="podcast">"""))

        val einkHtml = MediaReaderHTMLBuilder.buildFullDocument(
            doc = doc,
            paperId = "kami",
            fontSize = 18.0,
            einkOn = true,
            einkGray = true,
        )
        assertTrue(einkHtml.contains("""data-yy-paper="eink""""))
        assertTrue(einkHtml.contains("""data-yy-eink="1" data-yy-eink-gray="1""""))
    }

    @Test
    fun `buildFocusFirstSlices starts with 25s anchor then 45s forward then wrap-around`() {
        val slices = AudiobookLiveTranscript.buildFocusFirstSlices(
            chStart = 100.0,
            chDuration = 200.0,
            anchorInChapter = 63.0,
        )
        // anchor floored to 10s -> 60s -> focus = 160.0
        assertEquals(160.0 to 185.0, slices[0])
        assertEquals(185.0 to 230.0, slices[1])
        assertEquals(230.0 to 275.0, slices[2])
        assertEquals(275.0 to 300.0, slices[3])
        // Wrap around from chapter start (100.0) to focus (160.0)
        assertEquals(100.0 to 145.0, slices[4])
        assertEquals(145.0 to 160.0, slices[5])
        assertEquals(6, slices.size)
    }

    @Test
    fun `MediaMarksStore roundtrips audio-bound marks cleanly`() {
        val tmp = File.createTempFile("media_marks_test_", ".json")
        try {
            val marks = listOf(
                MediaReaderMark(
                    id = "m1",
                    section = 2u,
                    start = CoreTextPoint(3u, 0u),
                    end = CoreTextPoint(3u, 12u),
                    text = "很好的月光",
                    style = MarkStyle.BLUE,
                    note = "开篇点题",
                    startSec = 12.5,
                    endSec = 15.8,
                    createdAt = 1_700_000_000_000L,
                ),
            )
            MediaMarksStore.save(tmp, marks)
            val loaded = MediaMarksStore.load(tmp)
            assertEquals(marks, loaded)
        } finally {
            tmp.delete()
        }
    }
}
