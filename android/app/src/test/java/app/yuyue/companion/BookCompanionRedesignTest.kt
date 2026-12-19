package app.yuyue.companion

import app.yuyue.speech.AlignedPlaybackCoverage
import uniffi.yuyue_core.SyncBy
import uniffi.yuyue_core.SyncRow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.yuyue_core.CompanionCapability
import uniffi.yuyue_core.CompanionScope
import uniffi.yuyue_core.CompanionTurnRequest
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.compareVersions
import java.io.File
import java.nio.file.Files

class BookCompanionRedesignTest {
    @Test fun companionDefaultsRespectCustomModelsAndEndpoints() {
        assumeTrue("Native yuyue_core library required", nativeCoreAvailable())
        val openAI = requireNotNull(CompanionProvider.find("openai"))
        val claude = requireNotNull(CompanionProvider.find("claude"))
        assertEquals("gpt-5.4-mini", openAI.defaultFastModel)
        assertEquals("claude-haiku-4-5", claude.defaultFastModel)
        val empty = CompanionConfig(openAI, "", "", "")
        assertEquals("gpt-5.4-mini", empty.resolvingSavedModels().model)
        assertEquals("max_completion_tokens", empty.completionLimitKey)
        val old = empty.copy(model = "gpt-5-mini", fastModel = "gpt-5-mini", url = "https://api.openai.com/v1")
        assertEquals("gpt-5.4-mini", old.resolvingSavedModels().model)
        assertEquals("gpt-5.4-mini", old.resolvingSavedModels().fastModel)
        val gateway = old.copy(url = "https://example.invalid/v1/")
        assertEquals(gateway, gateway.resolvingSavedModels())
        assertEquals("max_tokens", gateway.completionLimitKey)
        val sonnet = empty.copy(provider = claude, model = "claude-sonnet-4-5")
        assertEquals("claude-sonnet-4-6", sonnet.resolvingSavedModels().model)
        val custom = sonnet.copy(model = "claude-haiku-4-5")
        assertEquals(custom, custom.resolvingSavedModels())
        val router = empty.copy(provider = requireNotNull(CompanionProvider.find("openrouter")), model = "openai/gpt-5.4")
        assertEquals("openai/gpt-5.4-mini", router.resolvedFastModel)
        assertEquals("anthropic/claude-haiku-4.5", router.copy(model = "anthropic/claude-sonnet-4.6").resolvedFastModel)
        assertEquals("google/gemini-2.5-flash", router.copy(model = "google/gemini-2.5-pro").resolvedFastModel)
        val parsed = uniffi.yuyue_core.companionParseModelList(
            "openai",
            """{"data":[{"id":"babbage-002","created":1692634615},{"id":"text-embedding-3-small","created":1705948997},{"id":"gpt-5.6-mini","created":1793500000}]}""",
        )
        assertEquals("gpt-5.6-mini", parsed.suggestedModel)
        val err = runCatching {
            Companion.throwHttpError(404, """{"error":{"code":"model_not_found","message":"retired"}}""", isModelRequest = true)
        }.exceptionOrNull() as? CompanionError
        assertEquals(CompanionError.Kind.ModelUnavailable, err?.kind)
        val listErr = runCatching {
            Companion.throwHttpError(404, """{"error":{"message":"not found"}}""", isModelRequest = false)
        }.exceptionOrNull() as? CompanionError
        assertEquals(CompanionError.Kind.Other, listErr?.kind)
    }

    @Test fun seekIntoAlignedSentenceDoesNotConfirmIt() {
        fun row(sentence: UInt, start: UInt, end: UInt, by: SyncBy = SyncBy.AUTO) =
            SyncRow(0u, sentence, start, end, by, 255u, false)
        val playback = AlignedPlaybackCoverage(listOf(
            row(0u, 0u, 800u), row(1u, 2000u, 2500u), row(2u, 2500u, 2600u), row(3u, 2600u, 2700u, SyncBy.SPREAD)
        ))
        assertTrue(playback.completed(0.0, 0.2).isEmpty())
        playback.reset()
        assertEquals(listOf(2u), playback.completed(2.2, 2.8).map { it.sentence })
        assertTrue(playback.completed(2.8, 3.0).isEmpty())
        playback.reset()
        assertEquals(listOf(0u), playback.completed(0.0, 0.8).map { it.sentence })
    }


    private fun repoRoot(): File {
        var dir: File? = File(System.getProperty("user.dir")).canonicalFile
        while (dir != null) {
            if (File(dir, "fixtures/companion/novel-sample.txt").isFile) return dir
            dir = dir.parentFile
        }
        error("Could not locate repo root from ${System.getProperty("user.dir")}")
    }

    private fun nativeCoreAvailable(): Boolean = try {
        compareVersions("0.1.0", "0.1.0") == 0
    } catch (_: UnsatisfiedLinkError) {
        false
    } catch (_: NoClassDefFoundError) {
        false
    }

    @Test
    fun openAISSEAccumulatorReassemblesChunkedToolCalls() {
        val acc = CompanionOpenAISSEAccumulator()
        val chunks = listOf(
            """{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"search_","arguments":"{\"qu"}}]}}]}""",
            """{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"book","arguments":"ery\":\"铜钥匙\"}"}}]}}]}""",
            """{"choices":[{"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":120,"completion_tokens":30,"prompt_tokens_details":{"cached_tokens":20}}}""",
        )
        for (c in chunks) acc.ingest(c)
        val res = acc.finalize()
        assertEquals(1, res.toolCalls.size)
        assertEquals("call_1", res.toolCalls[0].callId)
        assertEquals("search_book", res.toolCalls[0].name)
        assertEquals("""{"query":"铜钥匙"}""", res.toolCalls[0].argumentsJson)
        assertEquals(100, res.inputTokens)
        assertEquals(30, res.outputTokens)
        assertEquals(20, res.cachedTokens)
    }

    @Test
    fun anthropicSSEAccumulatorReassemblesInputJsonDeltas() {
        val acc = CompanionAnthropicSSEAccumulator()
        val events = listOf(
            """{"type":"message_start","message":{"usage":{"input_tokens":80,"cache_read_input_tokens":40}}}""",
            """{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"read_passage","input":{}}}""",
            """{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"passageId\":"}}""",
            """{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\"p1\"}"}}""",
            """{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":18}}""",
        )
        for (e in events) acc.ingest(e)
        val res = acc.finalize()
        assertEquals(1, res.toolCalls.size)
        assertEquals("toolu_1", res.toolCalls[0].callId)
        assertEquals("read_passage", res.toolCalls[0].name)
        assertEquals("""{"passageId":"p1"}""", res.toolCalls[0].argumentsJson)
        assertEquals(80, res.inputTokens)
        assertEquals(40, res.cachedTokens)
        assertEquals(18, res.outputTokens)
    }

    @Test
    fun evidenceCitationParsingSupportsNewAndLegacyFormats() {
        val segs = BookCompanion.richSegments("林岚留下铜钥匙 [e1]，后文再次印证 [2]。")
        assertTrue(BookCompanion.RichSegment.Citation(1) in segs)
        assertTrue(BookCompanion.RichSegment.Citation(2) in segs)
        assertEquals("林岚留下铜钥匙，后文再次印证。", BookCompanion.noteText("林岚留下铜钥匙 [e1]，后文再次印证 [2]。"))
        val (preview, _) = BookCompanion.streamingPreview("这里有一句 [e1")
        assertEquals("这里有一句", preview)
    }

    @Test
    fun fakeProviderToolLoopEnforcesCanaryGuardRepairAndSingleDowngrade() = runBlocking {
        assumeTrue("Host libyuyue_core required", nativeCoreAvailable())
        val root = repoRoot()
        val work = Files.createTempDirectory("yuyue-android-companion-").toFile()
        val core = YuyueCore.open(work.absolutePath, "TestAndroid", "android")
        try {
            val book = core.importBook(File(root, "fixtures/companion/novel-sample.txt").absolutePath)
            core.confirmReadUpTo(book.id, Position(1u, 2u), "zh")

            val cfg = CompanionConfig(
                provider = CompanionProvider.catalog.first(),
                key = "test-key",
                model = "test-model",
                fastModel = "",
                url = "https://example.invalid/v1/",
            )

            // 1. Multi-round tool loop + invalid citation repair + zero canary leakage.
            var round = 0
            val transport = CompanionChatTurnTransport { _, messages, tools, _, _ ->
                for (m in messages) {
                    assertFalse("Unread canary leaked into prompt", m.content.contains("CANARY_CH3_BODY_BETRAYAL"))
                    assertFalse("Unread title canary leaked into prompt", m.content.contains("CANARY_CH3_TITLE_SPOILER"))
                }
                round++
                when (round) {
                    1 -> {
                        assertTrue(tools.isNotEmpty())
                        CompanionTurnStepResult(
                            text = "",
                            toolCalls = listOf(CompanionToolCall("c1", "search_book", """{"query":"铜钥匙"}""")),
                            finishReason = "tool_calls",
                            inputTokens = 100, outputTokens = 20, cachedTokens = 0, estimated = false,
                        )
                    }
                    2 -> {
                        val toolMsg = messages.last { it.role == CompanionChatMessage.Role.Tool }
                        @Suppress("UNCHECKED_CAST")
                        val hits = CompanionJson.parseObject(toolMsg.content)?.get("hits") as List<Map<String, Any?>>
                        val pid = hits[0]["passageId"] as String
                        CompanionTurnStepResult(
                            text = "",
                            toolCalls = listOf(CompanionToolCall("c2", "read_passage", """{"passageId":"$pid"}""")),
                            finishReason = "tool_calls",
                            inputTokens = 120, outputTokens = 20, cachedTokens = 0, estimated = false,
                        )
                    }
                    3 -> {
                        val toolMsg = messages.last { it.role == CompanionChatMessage.Role.Tool }
                        val eid = CompanionJson.parseObject(toolMsg.content)?.get("evidenceId") as String
                        CompanionTurnStepResult(
                            text = "林岚把铜钥匙交给了林舟 [$eid]，另外有虚构编号 [e99]。",
                            toolCalls = emptyList(),
                            finishReason = "stop",
                            inputTokens = 150, outputTokens = 40, cachedTokens = 0, estimated = false,
                        )
                    }
                    else -> {
                        CompanionTurnStepResult(
                            text = "林岚把铜钥匙交给了林舟 [e1]。\n接着问：他为何带着钥匙？｜书房里还有什么？",
                            toolCalls = emptyList(),
                            finishReason = "stop",
                            inputTokens = 160, outputTokens = 30, cachedTokens = 0, estimated = false,
                        )
                    }
                }
            }

            val ans = BookCompanion.executeTurn(
                core = core,
                config = cfg,
                makeRequest = { cap ->
                    CompanionTurnRequest(
                        bookId = book.id,
                        attemptId = "a1",
                        question = "铜钥匙是谁给的？",
                        actionKind = null,
                        scope = CompanionScope.READ_ONLY,
                        capability = cap,
                        selectionSpan = null,
                        selectionText = null,
                        anchor = Position(1u, 2u),
                        strictTextOnlyInherited = false,
                        priorTurns = emptyList(),
                        uiLang = "zh",
                        globalPrompt = null,
                        contextCharBudget = null,
                        isCloudModel = true,
                        retryOfTurnId = null,
                    )
                },
                initialCapability = CompanionCapability.TOOL_CALLING,
                estimatePage = { _, _ -> 1 },
                here = Position(1u, 2u),
                transport = transport,
            )
            assertEquals(4, round)
            assertTrue(ans.text.contains("[e1]"))
            assertFalse(ans.text.contains("[e99]"))
            assertNotNull(ans.sources[1])
            assertEquals(2, ans.next?.size)

            // 2. Endpoint rejects tools -> downgrades once to PLAIN_TEXT on the same endpoint.
            var downgradeCalls = 0
            val downgradeTransport = CompanionChatTurnTransport { _, _, tools, _, _ ->
                downgradeCalls++
                if (downgradeCalls == 1) {
                    assertTrue(tools.isNotEmpty())
                    throw ToolsUnsupportedException("tools are not supported")
                }
                assertTrue(tools.isEmpty())
                CompanionTurnStepResult(
                    text = "这是降级为纯文本后的回答。",
                    toolCalls = emptyList(),
                    finishReason = "stop",
                    inputTokens = 50, outputTokens = 20, cachedTokens = 0, estimated = false,
                )
            }
            val ans2 = BookCompanion.executeTurn(
                core = core,
                config = cfg,
                makeRequest = { cap ->
                    CompanionTurnRequest(
                        bookId = book.id,
                        attemptId = "a2",
                        question = "前两章氛围如何？",
                        actionKind = null,
                        scope = CompanionScope.READ_ONLY,
                        capability = cap,
                        selectionSpan = null,
                        selectionText = null,
                        anchor = Position(1u, 2u),
                        strictTextOnlyInherited = false,
                        priorTurns = emptyList(),
                        uiLang = "zh",
                        globalPrompt = null,
                        contextCharBudget = null,
                        isCloudModel = true,
                        retryOfTurnId = null,
                    )
                },
                initialCapability = CompanionCapability.TOOL_CALLING,
                estimatePage = { _, _ -> 1 },
                here = Position(1u, 2u),
                transport = downgradeTransport,
            )
            assertEquals(2, downgradeCalls)
            assertEquals("这是降级为纯文本后的回答。", ans2.text)

            // 3. Multi-book comparative reading ("对照阅读"): isolation, search, passage reading, notes, revocation.
            val book2 = core.importBook(File(repoRoot(), "fixtures/companion/concept-sample.txt").absolutePath)
            core.confirmReadUpTo(book2.id, Position(0u, 2u), "zh")
            val research = core.companionResearchBegin(
                listOf(
                    uniffi.yuyue_core.ResearchBookSpec(book.id, CompanionScope.READ_ONLY),
                    uniffi.yuyue_core.ResearchBookSpec(book2.id, CompanionScope.READ_ONLY),
                ),
                "比较两本书", "zh",
            )
            val groups = core.companionResearchSearch(research.sessionId, "铜钥匙").groups
            assertEquals(2, groups.size)
            val hit = groups.first { it.bookId == book.id }.hits.first()
            val evidence = core.companionResearchReadPassage(research.sessionId, hit.passageId)
            assertEquals(book.id, evidence.bookId)
            val citation = uniffi.yuyue_core.ResearchNoteCitation(evidence.bookId, evidence.bookTitle, evidence.sectionLabel, evidence.span, evidence.text, false)
            val note = core.companionResearchSaveNote(null, "对照笔记", "对比结论", listOf(citation))
            assertTrue(core.companionResearchExportNoteMarkdown(note.id, "zh").contains("对照笔记"))
            assertTrue(core.companionResearchRevokeBook(research.sessionId, book.id).first { it.bookId == book.id }.revoked)

            // 4. executeMultiBookTurn runs search_books -> read_passage -> rewrites [b1:e1] citations with book metadata.
            var multiRound = 0
            var capturedPassageId = ""
            var capturedEvidenceId = ""
            val multiTransport = CompanionChatTurnTransport { _, messages, _, _, _ ->
                multiRound++
                when (multiRound) {
                    1 -> CompanionTurnStepResult(
                        text = "",
                        toolCalls = listOf(CompanionToolCall("mc1", "search_books", """{"query":"铜钥匙"}""")),
                        finishReason = "tool_calls",
                        inputTokens = 100, outputTokens = 20, cachedTokens = 0, estimated = false,
                    )
                    2 -> {
                        val toolMsg = messages.last().content
                        val pidMatch = Regex(""""passageId":"([^"]+)"""").find(toolMsg)
                        capturedPassageId = pidMatch?.groupValues?.get(1).orEmpty()
                        assertTrue(capturedPassageId.isNotEmpty())
                        CompanionTurnStepResult(
                            text = "",
                            toolCalls = listOf(CompanionToolCall("mc2", "read_passage", """{"passageId":"$capturedPassageId"}""")),
                            finishReason = "tool_calls",
                            inputTokens = 120, outputTokens = 20, cachedTokens = 0, estimated = false,
                        )
                    }
                    else -> {
                        val evMatch = Regex(""""evidenceId":"([^"]+)"""").find(messages.last().content)
                        capturedEvidenceId = evMatch?.groupValues?.get(1).orEmpty()
                        assertTrue(capturedEvidenceId.isNotEmpty())
                        CompanionTurnStepResult(
                            text = "两书对照中，铜钥匙出现在这里 [$capturedEvidenceId]。",
                            toolCalls = emptyList(),
                            finishReason = "stop",
                            inputTokens = 140, outputTokens = 30, cachedTokens = 0, estimated = false,
                        )
                    }
                }
            }
            val multiAns = BookCompanion.executeMultiBookTurn(
                core = core,
                config = cfg,
                currentBookId = book2.id,
                referencedBooks = listOf(
                    BookCompanion.ReferencedBook(book2.id, book2.title),
                    BookCompanion.ReferencedBook(book.id, book.title),
                ),
                question = "铜钥匙在另一本书里怎么出现？",
                quote = null,
                effectiveScope = BookCompanion.Scope.Read,
                initialCapability = CompanionCapability.TOOL_CALLING,
                uiLang = "zh",
                globalPrompt = null,
                estimatePage = { _, _ -> 1 },
                here = Position(0u, 1u),
                transport = multiTransport,
            )
            assertEquals(3, multiRound)
            assertTrue(multiAns.text.contains("[1]"))
            assertFalse(multiAns.text.contains(capturedEvidenceId))
            assertEquals(book.id, multiAns.sources[1]?.bookId)
            assertEquals(book.title, multiAns.sources[1]?.bookTitle)
            assertEquals("compare", multiAns.context?.queryKind)

            // search_notes tool retrieval + spoiler fence + noteText propagation on Android
            val s0 = core.sentences(book.id, 0u)
            val mark = core.addMark(
                book.id,
                0u,
                uniffi.yuyue_core.TextPoint(1u, 0u),
                uniffi.yuyue_core.TextPoint(1u, s0[1].length.toUInt()),
                s0[1],
                uniffi.yuyue_core.MarkStyle.YELLOW,
                "这把铜钥匙一定是后续的关键伏笔。",
            )
            val s2 = core.sentences(book.id, 2u)
            core.addMark(
                book.id,
                2u,
                uniffi.yuyue_core.TextPoint(1u, 0u),
                uniffi.yuyue_core.TextPoint(1u, s2[1].length.toUInt()),
                s2[1],
                uniffi.yuyue_core.MarkStyle.PINK,
                "CANARY_UNREAD_ANDROID_THOUGHT",
            )
            var notesRound = 0
            var sawSearchNotes = false
            val notesAns = BookCompanion.executeTurn(
                core = core,
                config = cfg,
                makeRequest = { cap ->
                    CompanionTurnRequest(
                        bookId = book.id,
                        attemptId = "android-notes-1",
                        question = "我写过关于伏笔的想法吗？",
                        actionKind = "notes",
                        scope = CompanionScope.READ_ONLY,
                        capability = cap,
                        selectionSpan = null,
                        selectionText = null,
                        anchor = Position(1u, 2u),
                        strictTextOnlyInherited = false,
                        priorTurns = emptyList(),
                        uiLang = "zh",
                        globalPrompt = null,
                        contextCharBudget = null,
                        isCloudModel = true,
                        retryOfTurnId = null,
                        anchorMarkId = null,
                        includeNotes = true,
                    )
                },
                initialCapability = CompanionCapability.TOOL_CALLING,
                estimatePage = { _, _ -> 1 },
                here = Position(1u, 2u),
                transport = CompanionChatTurnTransport { _, messages, tools, _, _ ->
                    for (m in messages) {
                        assertFalse(m.content.contains("CANARY_UNREAD_ANDROID_THOUGHT"))
                    }
                    notesRound++
                    if (notesRound == 1) {
                        sawSearchNotes = tools.any { it.name == "search_notes" }
                        CompanionTurnStepResult(
                            text = "",
                            toolCalls = listOf(CompanionToolCall("sn1", "search_notes", """{"query":"伏笔"}""")),
                            finishReason = "tool_calls",
                            inputTokens = 90, outputTokens = 18, cachedTokens = 0, estimated = false,
                        )
                    } else {
                        val toolMsg = messages.last { it.role == CompanionChatMessage.Role.Tool }
                        val evMatch = Regex(""""evidenceId":"([^"]+)"""").find(toolMsg.content)
                        val eid = evMatch?.groupValues?.get(1).orEmpty()
                        assertTrue(eid.isNotEmpty())
                        CompanionTurnStepResult(
                            text = "你之前记过关于关键伏笔的想法 [$eid]。",
                            toolCalls = emptyList(),
                            finishReason = "stop",
                            inputTokens = 130, outputTokens = 28, cachedTokens = 0, estimated = false,
                        )
                    }
                },
            )
            assertTrue(sawSearchNotes)
            assertEquals(mark.id, notesAns.sources[1]?.markId)
            assertTrue(notesAns.sources[1]?.noteText?.contains("关键伏笔") == true)
            assertEquals(1, notesAns.context?.noteCount)

            val parsedNotes = CompanionCommand.parse("/notes 铜钥匙")
            assertEquals(CompanionCommand.Action.Notes, parsedNotes?.command?.action)
            assertEquals("铜钥匙", parsedNotes?.argument)
        } finally {
            core.close()
            work.deleteRecursively()
        }
    }
}
