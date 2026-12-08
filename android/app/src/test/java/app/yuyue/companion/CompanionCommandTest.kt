package app.yuyue.companion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CompanionCommandTest {

    @Test
    fun slashQueryDetectsLeadingSlashAndStopsOnWhitespace() {
        assertNull(CompanionCommand.slashQuery(""))
        assertNull(CompanionCommand.slashQuery("普通问题"))
        assertNull(CompanionCommand.slashQuery("什么是 /recap"))
        assertEquals("", CompanionCommand.slashQuery("/"))
        assertEquals("", CompanionCommand.slashQuery("／"))
        assertEquals("re", CompanionCommand.slashQuery("/re"))
        assertEquals("人物", CompanionCommand.slashQuery("/人物"))
        assertNull(CompanionCommand.slashQuery("/characters 闰土"))
        assertNull(CompanionCommand.slashQuery("/recap\n第二行"))
    }

    @Test
    fun slashMatchingSupportsEnglishNamesAndChineseKeywords() {
        assertEquals(CompanionCommand.all.size, CompanionCommand.matching("").size)

        val byPrefix = CompanionCommand.matching("re")
        assertEquals(listOf("recap", "read"), byPrefix.take(2).map { it.name })

        val byChineseTitle = CompanionCommand.matching("人物")
        assertEquals("characters", byChineseTitle.firstOrNull()?.name)

        val byKeyword = CompanionCommand.matching("剧透")
        assertTrue(byKeyword.any { it.name == "whole" })

        assertTrue(CompanionCommand.matching("zzzz-no-match").isEmpty())
    }

    @Test
    fun slashParsingExtractsCommandAndMultilineArgument() {
        val clear = CompanionCommand.parse("/clear")
        assertNotNull(clear)
        assertEquals(CompanionCommand.Action.Clear, clear!!.command.action)
        assertEquals("", clear.argument)

        val fullWidth = CompanionCommand.parse("／人物关系 闰土")
        assertNotNull(fullWidth)
        assertEquals(CompanionCommand.Action.Characters, fullWidth!!.command.action)
        assertEquals("闰土", fullWidth.argument)
        val prompt = fullWidth.command.question(fullWidth.argument, hasQuote = false, chapterTitle = "故乡")
        assertTrue(prompt?.contains("闰土") == true)

        val multiline = CompanionCommand.parse("/whole 结局是什么\n还有伏笔吗")
        assertNotNull(multiline)
        assertEquals(CompanionCommand.Action.Scope(BookCompanion.Scope.Whole), multiline!!.command.action)
        assertEquals("结局是什么\n还有伏笔吗", multiline.argument)

        assertNull(CompanionCommand.parse("/unknown something"))
        assertNull(CompanionCommand.parse("第一行\n第二行"))
    }

    @Test
    fun streamingCleanersAndThoughtCompositionMatchAppleBehavior() {
        val thinking = BookCompanion.streamingPreview("<think>先核对上下文")
        assertEquals("", thinking.first)
        assertTrue(thinking.second)

        val mid = BookCompanion.streamingPreview("<think>ok</think>\n这里用了白描手法 [e1]，对比很深 [e2")
        assertFalse(mid.second)
        assertEquals("这里用了白描手法 [e1]，对比很深", mid.first)

        val proseMentionsFollowUp = BookCompanion.streamingPreview("他在文中接着问了一句为什么。\n第二段应该保留。\n接着问：后续如何？")
        assertEquals("他在文中接着问了一句为什么。\n第二段应该保留。", proseMentionsFollowUp.first)

        val enFollowUp = BookCompanion.streamingPreview("Main answer.\nFollow-up: Why did he leave?")
        assertEquals("Main answer.", enFollowUp.first)

        val normalNextLine = BookCompanion.streamingPreview("Step 1.\nNext: he leaves the city.")
        assertEquals("Step 1.\nNext: he leaves the city.", normalNextLine.first)

        assertEquals("第一点。\n第二点。", BookCompanion.noteText("第一点 [e1]。\n第二点 [2]。"))
        assertEquals("已有想法\n\n第一点。", BookCompanion.mergeNote("已有想法", "第一点。"))
        assertEquals("已有想法\n\n第一点。", BookCompanion.mergeNote("已有想法\n\n第一点。", "第一点。"))

        val mdReply = "* **神经症的根源在于性格结构**：人格紊乱是精神疾病的根源 [e1]。\n* **文化因素**：不同于前人 [2]。"
        val segs = BookCompanion.richSegments(mdReply)
        assertTrue(BookCompanion.RichSegment.Bullet in segs)
        assertTrue(BookCompanion.RichSegment.Bold("神经症的根源在于性格结构") in segs)
        assertTrue(BookCompanion.RichSegment.Citation(1) in segs)
        assertEquals("• 神经症的根源在于性格结构：人格紊乱是精神疾病的根源。\n• 文化因素：不同于前人。", BookCompanion.noteText(mdReply))

        val t1 = BookCompanion.Turn(
            id = "t1",
            question = "这一章讲了什么？",
            quote = null,
            scope = BookCompanion.Scope.Read,
            answer = BookCompanion.Answer("* **核心观点**：性格冲突 [e1]。", emptyMap(), "m", null),
        )
        val t2 = BookCompanion.Turn(
            id = "t2",
            question = "那弗洛伊德怎么看？",
            quote = null,
            scope = BookCompanion.Scope.Read,
            answer = BookCompanion.Answer("他更强调本能 [e2]。", emptyMap(), "m", null),
        )
        val answersOnly = BookCompanion.composedThought(
            listOf(t1, t2),
            setOf(
                BookCompanion.MessagePick("t1", BookCompanion.MessagePick.Role.Answer),
                BookCompanion.MessagePick("t2", BookCompanion.MessagePick.Role.Answer),
            ),
        )
        assertEquals("• 核心观点：性格冲突。\n\n他更强调本能。", answersOnly)

        val qaMixed = BookCompanion.composedThought(
            listOf(t1, t2),
            setOf(
                BookCompanion.MessagePick("t1", BookCompanion.MessagePick.Role.Question),
                BookCompanion.MessagePick("t1", BookCompanion.MessagePick.Role.Answer),
                BookCompanion.MessagePick("t2", BookCompanion.MessagePick.Role.Question),
            ),
        )
        assertEquals("问：这一章讲了什么？\n答：• 核心观点：性格冲突。\n\n问：那弗洛伊德怎么看？", qaMixed)
    }

    @Test
    fun paragraphTranslationDetectsScriptsAndParsesNumberedBatches() {
        assertEquals(
            app.yuyue.reader.ParagraphTranslation.Target.ZhModern,
            app.yuyue.reader.ParagraphTranslation.target(listOf("北冥有鱼，其名为鲲。"), "zh", uiChinese = true),
        )
        assertEquals(
            app.yuyue.reader.ParagraphTranslation.Target.ZhHans,
            app.yuyue.reader.ParagraphTranslation.target(listOf("国境の長いトンネルを抜けると雪国であった。"), "ja", uiChinese = true),
        )
        assertEquals(
            app.yuyue.reader.ParagraphTranslation.Target.ZhHans,
            app.yuyue.reader.ParagraphTranslation.target(listOf("It is a truth universally acknowledged."), "en", uiChinese = true),
        )
        assertEquals(
            app.yuyue.reader.ParagraphTranslation.Target.En,
            app.yuyue.reader.ParagraphTranslation.target(listOf("北冥有鱼，其名为鲲。"), "zh", uiChinese = false),
        )

        val raw = """
            <think>逐段翻译</think>
            [1] 北海里有一条鱼，它的名字叫鲲。
            鲲的体型非常巨大。

            【2】：它变化成为鸟，名字叫鹏。
        """.trimIndent()
        val parsed = app.yuyue.reader.ParagraphTranslation.parseNumbered(raw, count = 3)
        assertEquals("北海里有一条鱼，它的名字叫鲲。\n鲲的体型非常巨大。", parsed[0])
        assertEquals("它变化成为鸟，名字叫鹏。", parsed[1])
        assertNull(parsed[2])
        assertEquals(listOf("单段译文"), app.yuyue.reader.ParagraphTranslation.parseNumbered("单段译文", count = 1))
    }

    @Test
    fun selectionTranslationPlanHandlesJapaneseKanjiAndScriptsCorrectly() {
        val jpMixed = app.yuyue.reader.selectionTranslationPlan("熾烈な", "ja", uiChinese = true, uiTraditional = false)
        assertEquals("ja", jpMixed.sourceLang)
        assertEquals("zh", jpMixed.targetLang)
        assertEquals("简体中文", jpMixed.targetLabel)

        val jpNoMeta = app.yuyue.reader.selectionTranslationPlan("熾烈な", null, uiChinese = true, uiTraditional = false)
        assertEquals("ja", jpNoMeta.sourceLang)
        assertEquals("zh", jpNoMeta.targetLang)

        val jpPureKanji = app.yuyue.reader.selectionTranslationPlan("熾烈", "ja-JP", uiChinese = true, uiTraditional = true)
        assertEquals("ja", jpPureKanji.sourceLang)
        assertEquals("zh", jpPureKanji.targetLang)
        assertEquals("繁體中文", jpPureKanji.targetLabel)

        val jpEnUi = app.yuyue.reader.selectionTranslationPlan("熾烈な", "ja", uiChinese = false, uiTraditional = false)
        assertEquals("ja", jpEnUi.sourceLang)
        assertEquals("en", jpEnUi.targetLang)
        assertEquals("English", jpEnUi.targetLabel)

        val zhSource = app.yuyue.reader.selectionTranslationPlan("背影是散文", "zh-CN", uiChinese = true, uiTraditional = false)
        assertEquals("zh", zhSource.sourceLang)
        assertEquals("en", zhSource.targetLang)
        assertEquals("English", zhSource.targetLabel)

        val enInZhBook = app.yuyue.reader.selectionTranslationPlan("Hello", "zh", uiChinese = true, uiTraditional = false)
        assertEquals("en", enInZhBook.sourceLang)
        assertEquals("zh", enInZhBook.targetLang)
    }

    @Test
    fun customPromptsDeduplicateSanitizeCapAndWireIntoSlashCommands() {
        assertEquals(listOf("grammar", "baihua", "logic"), CompanionPrompts.defaults.map { it.command })

        var items = emptyList<CompanionPrompts.Item>()
        items = CompanionPrompts.upserting(
            CompanionPrompts.Item(id = "a", command = "  /Syntax  ", prompt = "  拆解这句长难句  "),
            items,
        )
        items = CompanionPrompts.upserting(
            CompanionPrompts.Item(id = "dup", command = "other", prompt = "拆解这句长难句"),
            items,
        )
        items = CompanionPrompts.upserting(
            CompanionPrompts.Item(id = "b", command = "", prompt = "文言译白话"),
            items,
        )
        assertEquals(listOf("syntax", "ask1"), items.map { it.command })
        assertEquals(listOf("拆解这句长难句", "文言译白话"), items.map { it.prompt })

        items = CompanionPrompts.upserting(
            CompanionPrompts.Item(id = "b", command = "/recap", prompt = "文言译白话"),
            items,
        )
        assertEquals("recap2", items[1].command)

        for (i in 1..10) {
            items = CompanionPrompts.upserting(
                CompanionPrompts.Item(id = "item-$i", command = "", prompt = "问题 $i"),
                items,
            )
        }
        assertEquals(CompanionPrompts.MAX_COUNT, items.size)
        items = CompanionPrompts.removing("b", items)
        assertEquals(CompanionPrompts.MAX_COUNT - 1, items.size)

        val cmds = CompanionCommand.customCommands(
            listOf(
                CompanionPrompts.Item(id = "1", command = "grammar", prompt = "拆解这句长难句"),
                CompanionPrompts.Item(id = "2", command = "fy", prompt = "文言译白话"),
            ),
        )
        assertEquals(listOf("grammar", "fy"), cmds.map { it.name })
        val matched = CompanionCommand.matching("文言", cmds)
        assertEquals(CompanionCommand.Action.Custom("文言译白话"), matched.firstOrNull()?.action)
        val parsed = CompanionCommand.parse("/grammar 注意倒装", cmds)
        assertEquals("拆解这句长难句\n注意倒装", parsed?.command?.question(parsed.argument, hasQuote = true, chapterTitle = null))

        val longBody = "请逐句分析逻辑结构并结合上下文给出例证。".repeat(20)
        assertTrue(longBody.length > 300)
        val titled = CompanionPrompts.upserting(
            CompanionPrompts.Item(id = "long1", command = "deep", prompt = longBody, title = "深度精读"),
            emptyList(),
        )
        assertEquals(1, titled.size)
        assertEquals(longBody, titled[0].prompt)
        assertEquals("深度精读", titled[0].displayTitle)
        assertEquals("深度精读", CompanionCommand.customCommands(titled).first().title)

        assertNull(CompanionPrompts.resolvedSelectionPrompt("", titled))
        assertEquals(CompanionCommand.Action.Explain, CompanionPrompts.resolvedSelectionPrompt("explain", titled)?.commandAction)
        assertEquals("深度精读", CompanionPrompts.resolvedSelectionPrompt("prompt:long1", titled)?.displayTitle)
        assertNull(CompanionPrompts.resolvedSelectionPrompt("prompt:missing", titled))
    }

    @Test
    fun readingHeatmapAlignsMondayAndComputesStreaks() {
        val jan1 = java.time.LocalDate.of(2026, 1, 1) // Thursday -> 3 leading pads
        val yearDays = (0L until 365L).map { jan1.plusDays(it) }
        val today = java.time.LocalDate.of(2026, 6, 1)
        val times = listOf(
            uniffi.yuyue_core.DayTime("2026-01-02", "b1", 600u, 0u),
            uniffi.yuyue_core.DayTime("2026-01-03", "b1", 1200u, 700u),
            uniffi.yuyue_core.DayTime("2026-01-04", "b2", 3600u, 0u),
            uniffi.yuyue_core.DayTime("2026-02-10", "b1", 300u, 0u),
        )
        val map = app.yuyue.me.ReadingHeatmap.build(yearDays, times, today)
        assertEquals(53, map.weeks.size)
        assertTrue(map.weeks.all { it.size == 7 })
        assertNull(map.weeks[0][0].date)
        assertNull(map.weeks[0][2].date)
        assertEquals("2026-01-01", map.weeks[0][3].dayKey)
        assertEquals(4, map.activeDays)
        assertEquals(3, map.longestStreak)
        assertEquals(0, app.yuyue.me.ReadingHeatmap.levelFor(0))
        assertEquals(1, app.yuyue.me.ReadingHeatmap.levelFor(600))
        assertEquals(2, app.yuyue.me.ReadingHeatmap.levelFor(1500))
        assertEquals(3, app.yuyue.me.ReadingHeatmap.levelFor(2400))
        assertEquals(4, app.yuyue.me.ReadingHeatmap.levelFor(4000))
    }

    @Test
    fun mentionQueryDetectsAtBoundariesRemovesTokenAndRanksReadableBooks() {
        assertNull(CompanionMention.activeQuery(""))
        assertNull(CompanionMention.activeQuery("email@example.com"))
        assertNull(CompanionMention.activeQuery("对比 @三体 的视角"))

        val emptyAt = CompanionMention.activeQuery("@")
        assertNotNull(emptyAt)
        assertEquals("", emptyAt!!.query)
        assertEquals(0, emptyAt.start)
        assertEquals(1, emptyAt.end)

        val midAt = CompanionMention.activeQuery("对比 @三体 和本书", cursor = 6)
        assertNotNull(midAt)
        assertEquals("三体", midAt!!.query)
        val (removed, nextCaret) = CompanionMention.removing(midAt, "对比 @三体 和本书")
        assertEquals("对比  和本书", removed)
        assertEquals(3, nextCaret)

        val fullWidth = CompanionMention.activeQuery("结合，＠红楼")
        assertNotNull(fullWidth)
        assertEquals("红楼", fullWidth!!.query)

        fun book(
            id: String,
            title: String,
            author: String = "",
            format: uniffi.yuyue_core.BookFormat = uniffi.yuyue_core.BookFormat.EPUB,
            status: uniffi.yuyue_core.ReadingStatus = uniffi.yuyue_core.ReadingStatus.WANT,
            record: Boolean = false,
        ) = uniffi.yuyue_core.BookSummary(
            id = id,
            title = title,
            authors = if (author.isEmpty()) emptyList() else listOf(author),
            language = "zh",
            format = format,
            coverPath = null,
            addedAt = 0L,
            openedAt = null,
            finishedAt = null,
            progress = 0.0,
            status = status,
            collections = emptyList(),
            readMinutes = 0u,
            listenMinutes = 0u,
            available = true,
            page = 0u,
            record = record,
        )

        val shelf = listOf(
            book("other", "围城", "钱钟书", status = uniffi.yuyue_core.ReadingStatus.FINISHED),
            book("reading", "三体", "刘慈欣", status = uniffi.yuyue_core.ReadingStatus.READING),
            book("current", "红楼梦", "曹雪芹", status = uniffi.yuyue_core.ReadingStatus.READING),
            book("audio", "有声三体", format = uniffi.yuyue_core.BookFormat.AUDIO),
            book("podcast", "播客三体", format = uniffi.yuyue_core.BookFormat.PODCAST),
            book("paper", "纸书三体", record = true),
        )

        val all = CompanionMention.matching("", shelf, currentBookId = "current")
        assertEquals(listOf("current", "reading", "other"), all.map { it.id })

        val byAuthor = CompanionMention.matching("刘慈欣", shelf, currentBookId = "current")
        assertEquals(listOf("reading"), byAuthor.map { it.id })
    }
}
