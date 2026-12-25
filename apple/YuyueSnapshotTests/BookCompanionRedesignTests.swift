import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif
import Testing
import YuyueCore
@testable import Yuyue

/// Phase C & D verification on Apple:
/// - Chunked partial-JSON SSE tool-call accumulators (OpenAI & Anthropic)
/// - Fake-provider end-to-end tool loop verifying zero canary leaks, verified citations,
///   automatic single-pass repair on invalid citation IDs, tool-rejection downgrade to plain text
///   on the same endpoint, and Forum #30 3-turn sequence.
struct BookCompanionRedesignTests {
    @MainActor @Test func companionDefaults() throws {
        let openAI = try #require(CompanionProvider.find("openai"))
        let claude = try #require(CompanionProvider.find("claude"))
        #expect(openAI.defaultFastModel == "gpt-5.4-mini")
        #expect(claude.defaultFastModel == "claude-haiku-4-5")
        var config = CompanionConfig(provider: openAI, key: "", model: "", url: "")
        #expect(config.resolvingSavedModels().model == "gpt-5.4-mini")
        #expect(config.completionLimitKey == "max_completion_tokens")
        config.model = "gpt-5-mini"
        config.fastModel = config.model
        config.url = "https://api.openai.com/v1"
        #expect(config.resolvingSavedModels().model == "gpt-5.4-mini")
        #expect(config.resolvingSavedModels().fastModel == "gpt-5.4-mini")
        config.url = "https://example.invalid/v1/"
        #expect(config.resolvingSavedModels() == config)
        #expect(config.completionLimitKey == "max_tokens")
        config = CompanionConfig(provider: claude, key: "", model: "claude-sonnet-4-5", url: "")
        #expect(config.resolvingSavedModels().model == "claude-sonnet-4-6")
        config.model = "claude-haiku-4-5"
        #expect(config.resolvingSavedModels() == config)
        #expect(ModelNames.recommended["openai"]?.map { $0.id } == ["gpt-5.4", "gpt-5.4-mini"])
        #expect(ModelNames.recommended["claude"]?.contains { $0.id == "claude-sonnet-4-5" } == false)
        // Core single source of truth: word-token fast-model pairing, smart /models parsing, and 404 classification.
        let router = CompanionConfig(provider: try #require(CompanionProvider.find("openrouter")), key: "", model: "google/gemini-2.5-pro", url: "")
        #expect(router.resolvedFastModel == "google/gemini-2.5-flash")
        let parsed = companionParseModelList(
            providerId: "openai",
            rawJson: #"{"data":[{"id":"babbage-002","created":1692634615},{"id":"text-embedding-3-small","created":1705948997},{"id":"gpt-5.6-mini","created":1793500000}]}"#
        )
        #expect(parsed.suggestedModel == "gpt-5.6-mini")
        let dashscopeFallback = ModelNames.resolvedRecommendations(for: "dashscope", available: [])
        #expect(dashscopeFallback.map(\.id) == ["qwen-plus", "qwen-turbo"])
        do {
            try Companion.check(404, Data(#"{"error":{"code":"model_not_found","message":"retired"}}"#.utf8))
            Issue.record("Expected modelUnavailable error")
        } catch CompanionError.modelUnavailable(let detail) {
            #expect(detail == "retired")
        }
        do {
            try Companion.check(404, Data(#"{"error":{"message":"not found"}}"#.utf8), isModelRequest: false)
            Issue.record("Expected generic status error for /models 404")
        } catch CompanionError.status(let code, _) {
            #expect(code == 404)
        }
    }

    @Test func `seeking into an aligned sentence does not confirm it`() {
        func row(_ sentence: UInt32, _ start: UInt32, _ end: UInt32, _ by: SyncBy = .auto) -> SyncRow {
            SyncRow(section: 0, sentence: sentence, t0Ms: start, t1Ms: end, by: by, conf: 255, noGap: false)
        }
        var playback = AlignedPlaybackCoverage(rows: [
            row(0, 0, 800), row(1, 2000, 2500), row(2, 2500, 2600), row(3, 2600, 2700, .spread)
        ])
        #expect(playback.completed(from: 0, to: 0.2).isEmpty)
        playback.reset()
        #expect(playback.completed(from: 2.2, to: 2.8).map(\.sentence) == [2])
        #expect(playback.completed(from: 2.8, to: 3.0).isEmpty)
        playback.reset()
        #expect(playback.completed(from: 0, to: 0.8).map(\.sentence) == [0])
    }

    private static func repoRoot() -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func makeTempCore(_ name: String) throws -> (YuyueCore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-comp-apple-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let core = try YuyueCore.open(dataDir: dir.path, deviceName: "Test Mac", platform: "macos")
        return (core, dir)
    }

    @MainActor
    private static func testConfig() -> CompanionConfig {
        CompanionConfig(
            provider: CompanionProvider.catalog.first { $0.id == "openai" }!,
            key: "sk-fake",
            model: "gpt-5.4-mini",
            url: "https://example.invalid/v1/",
            fastModel: "gpt-5.4-mini"
        )
    }

    @Test func `OpenAI SSE accumulator reassembles chunked partial JSON tool calls and usage`() {
        var acc = CompanionOpenAISSEAccumulator()
        acc.ingest(event: [
            "choices": [[
                "delta": [
                    "tool_calls": [[
                        "index": 0,
                        "id": "call_abc",
                        "type": "function",
                        "function": ["name": "search_", "arguments": "{\"qu"]
                    ]]
                ]
            ]]
        ])
        acc.ingest(event: [
            "choices": [[
                "delta": [
                    "tool_calls": [[
                        "index": 0,
                        "function": ["name": "book", "arguments": "ery\":\"铜钥匙\"}"]
                    ]]
                ],
                "finish_reason": "tool_calls"
            ]],
            "usage": [
                "prompt_tokens": 180,
                "completion_tokens": 24,
                "prompt_tokens_details": ["cached_tokens": 40]
            ]
        ])
        let res = acc.finalize()
        #expect(res.toolCalls.count == 1)
        #expect(res.toolCalls[0].callID == "call_abc")
        #expect(res.toolCalls[0].name == "search_book")
        #expect(res.toolCalls[0].argumentsJSON == #"{"query":"铜钥匙"}"#)
        #expect(res.inputTokens == 140)
        #expect(res.cachedTokens == 40)
        #expect(res.outputTokens == 24)
        #expect(res.finishReason == "tool_calls")
    }

    @Test func `Anthropic SSE accumulator reassembles input_json_delta tool_use blocks and text`() {
        var acc = CompanionAnthropicSSEAccumulator()
        acc.ingest(event: [
            "type": "message_start",
            "message": [
                "usage": ["input_tokens": 100, "cache_creation_input_tokens": 20, "cache_read_input_tokens": 50]
            ]
        ])
        acc.ingest(event: [
            "type": "content_block_start",
            "index": 0,
            "content_block": ["type": "tool_use", "id": "toolu_01", "name": "read_passage", "input": [:]]
        ])
        acc.ingest(event: [
            "type": "content_block_delta",
            "index": 0,
            "delta": ["type": "input_json_delta", "partial_json": "{\"passageId\":"]
        ])
        acc.ingest(event: [
            "type": "content_block_delta",
            "index": 0,
            "delta": ["type": "input_json_delta", "partial_json": "\"p2\"}"]
        ])
        acc.ingest(event: [
            "type": "message_delta",
            "delta": ["stop_reason": "tool_use"],
            "usage": ["output_tokens": 19]
        ])
        let res = acc.finalize()
        #expect(res.toolCalls.count == 1)
        #expect(res.toolCalls[0].callID == "toolu_01")
        #expect(res.toolCalls[0].name == "read_passage")
        #expect(res.toolCalls[0].argumentsJSON == #"{"passageId":"p2"}"#)
        #expect(res.inputTokens == 120)
        #expect(res.cachedTokens == 50)
        #expect(res.outputTokens == 19)
        #expect(res.finishReason == "tool_use")
    }

    @MainActor
    @Test func `Fake provider multi-turn loop never receives unread canaries, verifies citations, and repairs invalid IDs`() async throws {
        let (core, dir) = try Self.makeTempCore("tool-loop")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookPath = Self.repoRoot().appending(path: "fixtures/companion/novel-sample.txt").path
        let book = try core.importBook(path: bookPath)
        _ = try core.confirmReadUpTo(bookId: book.id, position: Position(section: 0, sentence: 5), uiLang: "zh")

        let canaries = ["CANARY_CH3_TITLE_SPOILER", "CANARY_CH3_BODY_BETRAYAL", "CANARY_CH4_ENDING_SECRET"]

        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var callCount = 0
            var capturedPayloads: [String] = []
            func record(_ messages: [CompanionChatMessage]) -> Int {
                lock.lock(); defer { lock.unlock() }
                callCount += 1
                capturedPayloads.append(messages.map(\.content).joined(separator: "\n"))
                return callCount
            }
        }
        let rec = Recorder()
        let transport: Companion.ChatTurnTransport = { _, messages, tools, _, _ in
            let step = rec.record(messages)
            switch step {
            case 1:
                #expect(!tools.isEmpty)
                return CompanionTurnStepResult(
                    text: "",
                    toolCalls: [CompanionToolCall(callID: "tc1", name: "search_book", argumentsJSON: #"{"query":"铜钥匙"}"#)],
                    finishReason: "tool_calls",
                    inputTokens: 90, outputTokens: 15, cachedTokens: 0, estimated: false
                )
            case 2:
                // Parse passageId returned by core tool.
                let toolMsg = messages.last?.content ?? "{}"
                let parsed = (try? JSONSerialization.jsonObject(with: Data(toolMsg.utf8))) as? [String: Any]
                let hits = parsed?["hits"] as? [[String: Any]] ?? []
                let pid = hits.first?["passageId"] as? String ?? "p1"
                return CompanionTurnStepResult(
                    text: "",
                    toolCalls: [CompanionToolCall(callID: "tc2", name: "read_passage", argumentsJSON: "{\"passageId\":\"\(pid)\"}")],
                    finishReason: "tool_calls",
                    inputTokens: 120, outputTokens: 14, cachedTokens: 0, estimated: false
                )
            case 3:
                // Intentionally emit one valid [e1] and one hallucinated [e99] to exercise repair pass!
                return CompanionTurnStepResult(
                    text: "林岚把铜钥匙交给了林舟 [e1]，后来另有隐情 [e99]。",
                    toolCalls: [],
                    finishReason: "stop",
                    inputTokens: 160, outputTokens: 25, cachedTokens: 0, estimated: false
                )
            default:
                // Repair pass fixes the invalid citation!
                return CompanionTurnStepResult(
                    text: "在已读内容里，林岚把旧铜钥匙交给了林舟 [e1]。\n接着问：铜钥匙用来开什么？｜老钟是谁？",
                    toolCalls: [],
                    finishReason: "stop",
                    inputTokens: 170, outputTokens: 28, cachedTokens: 0, estimated: false
                )
            }
        }

        let answer = try await BookCompanion.executeTurn(
            core: core,
            config: Self.testConfig(),
            makeRequest: { cap in
                CompanionTurnRequest(
                    bookId: book.id,
                    attemptId: "apple-test-1",
                    question: "铜钥匙是谁交给林舟的？",
                    actionKind: nil,
                    scope: .readOnly,
                    capability: cap,
                    selectionSpan: nil,
                    selectionText: nil,
                    anchor: Position(section: 0, sentence: 0),
                    strictTextOnlyInherited: false,
                    priorTurns: [],
                    uiLang: "zh",
                    globalPrompt: nil,
                    contextCharBudget: nil,
                    isCloudModel: true,
                    retryOfTurnId: nil
                )
            },
            initialCapability: .toolCalling,
            detail: try core.book(id: book.id),
            estimatePage: { _, _ in 1 },
            here: Position(section: 0, sentence: 0),
            transport: transport
        )

        #expect(rec.callCount == 4)
        for payload in rec.capturedPayloads {
            for canary in canaries {
                #expect(!payload.contains(canary), "Leaked canary \(canary) into provider request!")
            }
        }
        #expect(answer.text.contains("[e1]"))
        #expect(!answer.text.contains("[e99]"))
        #expect(answer.sources[1]?.quoteText?.contains("铜钥匙") == true)
        #expect(answer.context?.toolCallsUsed == 2)
        #expect(answer.context?.inputTokens == 90 + 120 + 160 + 170)
        #expect(answer.next?.count == 2)
    }

    @MainActor
    @Test func `Resume keeps verified sources when micro-budget searches produce no final text`() async throws {
        let (core, dir) = try Self.makeTempCore("resume-budget")
        defer { try? FileManager.default.removeItem(at: dir) }
        let book = try core.importBook(path: Self.repoRoot().appending(path: "fixtures/companion/novel-sample.txt").path)
        let stop = Position(section: 0, sentence: 5)
        _ = try core.confirmReadUpTo(bookId: book.id, position: stop, uiLang: "zh")
        let answer = try await BookCompanion.executeTurn(
            core: core, config: Self.testConfig(),
            makeRequest: { capability in
                CompanionTurnRequest(
                    bookId: book.id, attemptId: "resume-budget", question: "帮我回顾上次读到的内容",
                    actionKind: "recap", scope: .readOnly, capability: capability, selectionSpan: nil,
                    selectionText: nil, anchor: stop, strictTextOnlyInherited: false, priorTurns: [],
                    uiLang: "zh", globalPrompt: nil, contextCharBudget: nil, isCloudModel: true, retryOfTurnId: nil
                )
            },
            initialCapability: .toolCalling, detail: try core.book(id: book.id),
            estimatePage: { _, _ in 1 }, here: stop,
            transport: { _, messages, tools, _, _ in
                let searched = messages.filter { $0.role == .tool }.count
                // Single-section 5-sentence scope uses the Micro budget (2 tool rounds + 1 forced synthesis).
                #expect(tools.isEmpty == (searched == 2))
                #expect(!messages.contains { $0.content.contains("CANARY_CH3") })
                let calls = tools.isEmpty ? [] : [
                    CompanionToolCall(callID: "lookup-\(searched)", name: "search_book", argumentsJSON: #"{"query":"未知人名"}"#)
                ]
                return CompanionTurnStepResult(
                    text: "", toolCalls: calls, finishReason: calls.isEmpty ? "stop" : "tool_calls",
                    inputTokens: 1, outputTokens: 0, cachedTokens: 0, estimated: false
                )
            }
        )
        #expect(answer.context?.inputTokens == 3)
        #expect(answer.context?.toolCallsUsed == 2)
        #expect(answer.text.contains("核对出处"))
        #expect(answer.sources[1]?.quoteText?.isEmpty == false)
    }

    @MainActor
    @Test func `Tool protocol rejection degrades once to plain text on the same endpoint`() async throws {
        let (core, dir) = try Self.makeTempCore("downgrade")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookPath = Self.repoRoot().appending(path: "fixtures/companion/concept-sample.txt").path
        let book = try core.importBook(path: bookPath)
        _ = try core.confirmReadUpTo(bookId: book.id, position: Position(section: 0, sentence: 2), uiLang: "zh")

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var n = 0
            func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
        }
        let counter = Counter()
        let transport: Companion.ChatTurnTransport = { _, _, tools, _, _ in
            let step = counter.next()
            if step == 1 {
                #expect(!tools.isEmpty)
                throw CompanionError.toolsUnsupported("tools not supported")
            }
            #expect(tools.isEmpty)
            return CompanionTurnStepResult(
                text: "作者这里提到法兰克福学派的早期文化工业讨论 [e1]，尚未表态是否认同。",
                toolCalls: [],
                finishReason: "stop",
                inputTokens: 110, outputTokens: 22, cachedTokens: 0, estimated: false
            )
        }

        let answer = try await BookCompanion.executeTurn(
            core: core,
            config: Self.testConfig(),
            makeRequest: { cap in
                CompanionTurnRequest(
                    bookId: book.id,
                    attemptId: "apple-downgrade-1",
                    question: "作者在这里认同法兰克福学派吗？",
                    actionKind: nil,
                    scope: .readOnly,
                    capability: cap,
                    selectionSpan: nil,
                    selectionText: nil,
                    anchor: Position(section: 0, sentence: 1),
                    strictTextOnlyInherited: false,
                    priorTurns: [],
                    uiLang: "zh",
                    globalPrompt: nil,
                    contextCharBudget: nil,
                    isCloudModel: true,
                    retryOfTurnId: nil
                )
            },
            initialCapability: .toolCalling,
            detail: try core.book(id: book.id),
            estimatePage: { _, _ in 1 },
            here: Position(section: 0, sentence: 1),
            transport: transport
        )

        #expect(counter.n == 2)
        #expect(answer.text.contains("尚未表态"))
        #expect(answer.sources[1] != nil)
        #expect(BookCompanion.richSegments(from: answer.text).contains(.citation(1)))
        #expect(!BookCompanion.noteText(from: answer.text).contains("[e1]"))
    }

    @MainActor
    @Test func `BookCompanion multi-book @ mention turn searches both books within read scope and cites cross-book sources`() async throws {
        let (core, dir) = try Self.makeTempCore("multibook")
        defer { try? FileManager.default.removeItem(at: dir) }

        let novelPath = Self.repoRoot().appending(path: "fixtures/companion/novel-sample.txt").path
        let conceptPath = Self.repoRoot().appending(path: "fixtures/companion/concept-sample.txt").path
        let b1 = try core.importBook(path: novelPath)
        let b2 = try core.importBook(path: conceptPath)
        _ = try core.confirmReadUpTo(bookId: b1.id, position: Position(section: 0, sentence: 3), uiLang: "zh")
        _ = try core.confirmReadUpTo(bookId: b2.id, position: Position(section: 0, sentence: 2), uiLang: "zh")

        final class Stepper: @unchecked Sendable {
            private let lock = NSLock()
            var n = 0
            func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
        }
        let stepper = Stepper()
        let transport: Companion.ChatTurnTransport = { _, messages, tools, _, _ in
            switch stepper.next() {
            case 1:
                #expect(tools.contains(where: { $0.name == "search_books" }))
                return CompanionTurnStepResult(
                    text: "",
                    toolCalls: [CompanionToolCall(callID: "mc1", name: "search_books", argumentsJSON: #"{"query":"铜钥匙"}"#)],
                    finishReason: "tool_calls",
                    inputTokens: 80, outputTokens: 12, cachedTokens: 0, estimated: false
                )
            case 2:
                let toolMsg = messages.last?.content ?? "{}"
                let parsed = (try? JSONSerialization.jsonObject(with: Data(toolMsg.utf8))) as? [String: Any]
                let groups = parsed?["groups"] as? [[String: Any]] ?? []
                let hits = groups.flatMap { ($0["hits"] as? [[String: Any]]) ?? [] }
                let pid = hits.first?["passageId"] as? String ?? "p1"
                return CompanionTurnStepResult(
                    text: "",
                    toolCalls: [CompanionToolCall(callID: "mc2", name: "read_passage", argumentsJSON: "{\"passageId\":\"\(pid)\"}")],
                    finishReason: "tool_calls",
                    inputTokens: 100, outputTokens: 12, cachedTokens: 0, estimated: false
                )
            default:
                return CompanionTurnStepResult(
                    text: "在两本书的已读范围内，铜钥匙出现在第一本书里 [b1:e1]，第二本书未展开相关内容。",
                    toolCalls: [],
                    finishReason: "stop",
                    inputTokens: 120, outputTokens: 20, cachedTokens: 0, estimated: false
                )
            }
        }

        let answer = try await BookCompanion.executeMultiBookTurn(
            core: core,
            config: Self.testConfig(),
            currentBookID: b1.id,
            referencedBooks: [
                BookCompanion.ReferencedBook(summary: b1),
                BookCompanion.ReferencedBook(summary: b2),
            ],
            question: "比较两本书里的铜钥匙",
            quote: nil,
            effectiveScope: .read,
            initialCapability: .toolCalling,
            uiLang: "zh",
            globalPrompt: nil,
            estimatePage: { _, _ in 1 },
            here: Position(section: 0, sentence: 0),
            transport: transport
        )
        #expect(answer.text.contains("[1]"))
        #expect(answer.sources[1]?.bookID == b1.id)
        #expect(answer.context?.queryKind == "compare")
        #expect(answer.context?.toolCallsUsed == 2)
    }

    @MainActor
    @Test func `multi-book replies arriving after a coverage reset are discarded`() async throws {
        let (core, dir) = try Self.makeTempCore("multibook-reset")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixtures = Self.repoRoot().appending(path: "fixtures/companion")
        let novel = try core.importBook(path: fixtures.appending(path: "novel-sample.txt").path)
        let concepts = try core.importBook(path: fixtures.appending(path: "concept-sample.txt").path)
        let here = Position(section: 0, sentence: 3)
        _ = try core.confirmReadUpTo(bookId: novel.id, position: here, uiLang: "zh")

        let transport: Companion.ChatTurnTransport = { _, _, _, _, stream in
            _ = try core.clearReadCoverage(bookId: novel.id, uiLang: "zh")
            stream?("迟到的正文")
            return CompanionTurnStepResult(
                text: "迟到的正文", toolCalls: [], finishReason: "stop",
                inputTokens: 10, outputTokens: 4, cachedTokens: 0, estimated: false
            )
        }
        do {
            _ = try await BookCompanion.executeMultiBookTurn(
                core: core, config: Self.testConfig(), currentBookID: novel.id,
                referencedBooks: [novel, concepts].map(BookCompanion.ReferencedBook.init(summary:)),
                question: "铜钥匙", quote: nil, effectiveScope: .read, initialCapability: .plainText,
                uiLang: "zh", globalPrompt: nil, estimatePage: { _, _ in nil }, here: here,
                transport: transport, onStream: { _ in Issue.record("撤权后仍显示了流式正文") }
            )
            Issue.record("撤权后的回答仍然提交成功")
        } catch let error as CoreError {
            guard case .NotFound = error else { throw error }
        }
    }

    @Test func `CompanionMention parses @ and full-width queries at caret and removes cleanly`() throws {
        let m1 = try #require(CompanionMention.activeQuery(in: "@朝花"))
        #expect(m1.query == "朝花")
        #expect(CompanionMention.removing(m1, from: "@朝花").text == "")

        let sentence = "对比一下，＠鲁迅 的写法"
        let caretAfterQuery = ("对比一下，＠鲁迅" as NSString).length
        let m2 = try #require(CompanionMention.activeQuery(in: sentence, cursorUTF16: caretAfterQuery))
        #expect(m2.query == "鲁迅")
        let removed = CompanionMention.removing(m2, from: sentence)
        #expect(removed.text == "对比一下， 的写法")
        #expect(removed.cursorUTF16 == ("对比一下，" as NSString).length)

        // Mid-word email address must not trigger book mentions
        #expect(CompanionMention.activeQuery(in: "user@example") == nil)
    }

    @MainActor
    @Test func `BookCompanion searches reader thoughts via search_notes tool and surfaces noteText on cited sources`() async throws {
        let (core, dir) = try Self.makeTempCore("search-notes")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookPath = Self.repoRoot().appending(path: "fixtures/companion/novel-sample.txt").path
        let book = try core.importBook(path: bookPath)
        let here = Position(section: 1, sentence: 2)
        _ = try core.confirmReadUpTo(bookId: book.id, position: here, uiLang: "zh")

        let s0 = try core.sentences(bookId: book.id, section: 0)
        let mark = try core.addMark(
            book: book.id,
            section: 0,
            start: TextPoint(sentence: 1, offset: 0),
            end: TextPoint(sentence: 1, offset: UInt32((s0[1] as NSString).length)),
            text: s0[1],
            style: .yellow,
            note: "这把铜钥匙一定是后续剧情的关键伏笔。"
        )
        let s2 = try core.sentences(bookId: book.id, section: 2)
        _ = try core.addMark(
            book: book.id,
            section: 2,
            start: TextPoint(sentence: 1, offset: 0),
            end: TextPoint(sentence: 1, offset: UInt32((s2[1] as NSString).length)),
            text: s2[1],
            style: .pink,
            note: "CANARY_UNREAD_APPLE_THOUGHT"
        )

        final class Box: @unchecked Sendable {
            var round = 0
            var sawSearchNotesTool = false
        }
        let box = Box()

        let transport: Companion.ChatTurnTransport = { _, messages, tools, _, _ in
            for m in messages {
                #expect(!m.content.contains("CANARY_UNREAD_APPLE_THOUGHT"))
            }
            box.round += 1
            if box.round == 1 {
                box.sawSearchNotesTool = tools.contains(where: { $0.name == "search_notes" })
                return CompanionTurnStepResult(
                    text: "",
                    toolCalls: [CompanionToolCall(callID: "sn1", name: "search_notes", argumentsJSON: #"{"query":"伏笔"}"#)],
                    finishReason: "tool_calls",
                    inputTokens: 100, outputTokens: 20, cachedTokens: 0, estimated: false
                )
            }
            let toolMsg = try #require(messages.last(where: { $0.role == .tool }))
            let json = try JSONSerialization.jsonObject(with: Data(toolMsg.content.utf8)) as? [String: Any]
            let notes = try #require(json?["notes"] as? [[String: Any]])
            let eid = try #require(notes.first?["evidenceId"] as? String)
            return CompanionTurnStepResult(
                text: "你在前文写过关于关键伏笔的想法 [\(eid)]。",
                toolCalls: [],
                finishReason: "stop",
                inputTokens: 140, outputTokens: 32, cachedTokens: 0, estimated: false
            )
        }

        let answer = try await BookCompanion.executeTurn(
            core: core,
            config: Self.testConfig(),
            makeRequest: { cap in
                CompanionTurnRequest(
                    bookId: book.id,
                    attemptId: "apple-notes-1",
                    question: "我之前关于伏笔写过什么想法？",
                    actionKind: "notes",
                    scope: .readOnly,
                    capability: cap,
                    selectionSpan: nil,
                    selectionText: nil,
                    anchor: here,
                    strictTextOnlyInherited: false,
                    priorTurns: [],
                    uiLang: "zh",
                    globalPrompt: nil,
                    contextCharBudget: nil,
                    isCloudModel: true,
                    retryOfTurnId: nil,
                    anchorMarkId: nil,
                    includeNotes: true
                )
            },
            initialCapability: .toolCalling,
            detail: nil,
            estimatePage: { _, _ in nil },
            here: here,
            transport: transport
        )

        #expect(box.sawSearchNotesTool)
        #expect(answer.sources[1]?.markID == mark.id)
        #expect(answer.sources[1]?.noteText?.contains("关键伏笔") == true)
        #expect(answer.context?.noteCount == 1)

        let parsedNotes = try #require(CompanionCommand.parse("/notes 铜钥匙"))
        #expect(parsedNotes.command.action == .notes)
        #expect(parsedNotes.argument == "铜钥匙")
    }

    #if os(macOS)
    @Test func `CompanionGeometry clamps floating, sidebar, rubber-band, and 8-direction resize bounds`() {
        let container = CGSize(width: 1100, height: 760)
        let f = CompanionGeometry.floatingRect(width: 200, height: 150, x: -50, y: 900, container: container)
        #expect(f.width == CompanionGeometry.minFloatWidth)
        #expect(f.height == CompanionGeometry.minFloatHeight)
        #expect(f.x == CompanionGeometry.margin)
        #expect(f.y == container.height - f.height - CompanionGeometry.margin)

        let s = CompanionGeometry.sidebarRect(sidebarWidth: 999, container: container)
        #expect(s.width == CompanionGeometry.maxSidebarWidth(for: container.width))
        #expect(s.x == container.width - s.width - CompanionGeometry.sidebarTrailing)
        #expect(s.y == CompanionGeometry.sidebarTop)

        // West resize keeps east edge anchored
        let start = CGRect(x: 500, y: 100, width: 400, height: 500)
        let westResized = CompanionGeometry.resizedFloatingRect(edge: .w, start: start, dx: -50, dy: 0, container: container)
        #expect(westResized.width == 450)
        #expect(westResized.maxX == start.maxX)

        // North-west corner resize keeps south-east corner anchored and clamps minimum height
        let nwClamped = CompanionGeometry.resizedFloatingRect(edge: .nw, start: start, dx: 200, dy: 300, container: container)
        #expect(nwClamped.width == CompanionGeometry.minFloatWidth)
        #expect(nwClamped.height == CompanionGeometry.minFloatHeight)
        #expect(nwClamped.maxX == start.maxX)
        #expect(nwClamped.maxY == start.maxY)

        // Rubber-band resists monotonically outside bounds without jumping inside
        #expect(CompanionGeometry.rubberBand(50, min: 10, max: 100) == 50)
        let pastMin = CompanionGeometry.rubberBand(-90, min: 10, max: 100)
        #expect(pastMin < 10 && pastMin > -90)
    }

    @MainActor
    @Test func `CompanionPanelLayout switches between floating and sidebar and updates dockedPageInset`() {
        let suiteName = "yuyue.test.companion.layout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let layout = CompanionPanelLayout(defaults: defaults)
        layout.updateContainerSize(CGSize(width: 1200, height: 800))
        layout.setOpen(true)
        #expect(layout.mode == .floating)
        #expect(layout.dockedPageInset == 0)

        layout.setMode(.sidebar, animated: false)
        #expect(layout.mode == .sidebar)
        #expect(layout.dockedPageInset > 320)

        layout.toggleMode()
        #expect(layout.mode == .floating)
        #expect(layout.dockedPageInset == 0)
        #expect(layout.isFloatingWindowActive == true)
        #expect(layout.isSidebarMounted == false)
    }

    @Test func `CompanionGeometry places floating window outside reader when screen permits and supports multi-monitor bounds`() {
        let primary = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        let secondary = CGRect(x: 1920, y: 0, width: 1920, height: 1055)
        let reader = CGRect(x: 200, y: 180, width: 1040, height: 720)

        // Default placement sits outside to the right of the reader window so reading text is never covered
        let placedRight = CompanionGeometry.floatingScreenFrame(
            width: 404,
            height: 600,
            screenX: nil,
            screenY: nil,
            readerFrame: reader,
            visibleFrames: [primary, secondary]
        )
        #expect(placedRight.minX == reader.maxX + CompanionGeometry.exteriorGap)
        #expect(placedRight.width == 404)

        // When reader sits near right edge of a single display, default placement moves outside to the left
        let rightAlignedReader = CGRect(x: 780, y: 180, width: 1040, height: 720)
        let placedLeft = CompanionGeometry.floatingScreenFrame(
            width: 404,
            height: 600,
            screenX: nil,
            screenY: nil,
            readerFrame: rightAlignedReader,
            visibleFrames: [primary]
        )
        #expect(placedLeft.maxX == rightAlignedReader.minX - CompanionGeometry.exteriorGap)

        // Saved position on secondary display stays on secondary display
        let savedOnSecond = CompanionGeometry.floatingScreenFrame(
            width: 420,
            height: 640,
            screenX: 2300,
            screenY: 220,
            readerFrame: reader,
            visibleFrames: [primary, secondary]
        )
        #expect(savedOnSecond.minX == 2300)
        #expect(savedOnSecond.minY == 220)

        // If secondary display is unplugged, clamps safely back onto primary display
        let recovered = CompanionGeometry.floatingScreenFrame(
            width: 420,
            height: 640,
            screenX: 2300,
            screenY: 220,
            readerFrame: reader,
            visibleFrames: [primary]
        )
        #expect(recovered.maxX <= primary.maxX - CompanionGeometry.screenEdgeMargin)
        #expect(recovered.minX >= primary.minX + CompanionGeometry.screenEdgeMargin)

        // Dragging past reader's right edge (outside the window) disarms docking instead of snapping back
        #expect(CompanionGeometry.shouldArmRightEdgeDock(cursorScreen: CGPoint(x: reader.maxX - 18, y: 420), readerFrame: reader) == true)
        #expect(CompanionGeometry.shouldArmRightEdgeDock(cursorScreen: CGPoint(x: reader.maxX + 24, y: 420), readerFrame: reader) == false)

        // Screen-space South resize keeps top (maxY) anchored
        let startScreen = CGRect(x: 1260, y: 260, width: 404, height: 560)
        let southExpanded = CompanionGeometry.resizedScreenFrame(edge: .s, start: startScreen, dx: 0, dyScreen: -50, visibleFrame: primary)
        #expect(southExpanded.maxY == startScreen.maxY)
        #expect(southExpanded.height == 610)
    }

    @MainActor
    @Test func `CompanionFloatingPanel keeps default height on first open without stretching to full screen`() async throws {
        let (core, dir) = try Self.makeTempCore("float-height")
        defer { try? FileManager.default.removeItem(at: dir) }
        let suiteName = "yuyue.test.companion.height.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appearance = ReaderMediaAppearance(core: core)
        let controller = MediaReaderController(core: core, appearance: appearance)
        let layout = CompanionPanelLayout(defaults: defaults)

        let readerWin = NSWindow(
            contentRect: NSRect(x: 232, y: 239, width: 1102, height: 796),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let deck = MacCompanionDeck(
            layout: layout,
            paper: appearance.paper,
            tint: .standard,
            onClose: { layout.setOpen(false) }
        ) {
            CompanionPanel(model: controller, layout: layout, onClose: { layout.setOpen(false) })
        }
        let host = NSHostingView(rootView: deck)
        readerWin.contentView = host
        readerWin.makeKeyAndOrderFront(nil)
        defer {
            layout.setOpen(false)
            readerWin.orderOut(nil)
            readerWin.close()
        }

        try await Task.sleep(for: .milliseconds(80))
        layout.setOpen(true)
        try await Task.sleep(for: .milliseconds(350))

        let frame = try #require(layout.floatingPanelFrameForTesting)
        let expected = layout.resolvedFloatingScreenFrame()
        #expect(frame.width == CompanionGeometry.defaultFloatWidth)
        #expect(frame.height == expected.height)
        #expect(frame.height <= CompanionGeometry.defaultFloatHeight)
        #expect(frame.height >= CompanionGeometry.minFloatHeight)
    }
    #endif

    @Test func `ChapterSummaryController cleans reasoning tags, code fences, and redundant headings`() {
        let raw = "<think>先梳理一下人物和情节</think>\n```markdown\n本章摘要：林舟雨夜在渡口接过旧铜钥匙。\n```"
        #expect(ChapterSummaryController.cleanSummaryOutput(raw) == "林舟雨夜在渡口接过旧铜钥匙。")
        #expect(ChapterSummaryController.cleanSummaryOutput("Chapter Summary: Lin Zhou receives the key.") == "Lin Zhou receives the key.")
        let structured = "一句话总结：鲁迅回溯弃医从文与成书缘由。\n\n要点：\n1. **家道中落**：奔走质铺与药店。"
        #expect(ChapterSummaryController.cleanSummaryOutput(structured) == "鲁迅回溯弃医从文与成书缘由。\n\n要点：\n1. **家道中落**：奔走质铺与药店。")
        #expect(ChapterSummaryController.previewLine(from: structured) == "鲁迅回溯弃医从文与成书缘由。")
    }

    @MainActor
    @Test func `ChapterSummaryPrefs global toggle hides chapter-top headnote while preserving saved summaries`() throws {
        let prev = UserDefaults.standard.object(forKey: ChapterSummaryPrefs.showAtTopKey)
        defer {
            if let prev { UserDefaults.standard.set(prev, forKey: ChapterSummaryPrefs.showAtTopKey) }
            else { UserDefaults.standard.removeObject(forKey: ChapterSummaryPrefs.showAtTopKey) }
        }

        let (core, dir) = try Self.makeTempCore("chapter-summary")
        defer { try? FileManager.default.removeItem(at: dir) }
        let book = try core.importBook(path: Self.repoRoot().appending(path: "fixtures/companion/novel-sample.txt").path)
        let plan = try #require(try core.companionPrepareChapterSummary(bookId: book.id, section: 0, onlyReadSpans: false, uiLang: "zh"))
        let saved = try core.saveChapterSummary(
            bookId: book.id, section: 0, summary: "林舟在渡口接过铜钥匙。", source: .ai,
            revisionDigest: plan.revisionDigest, coveredSpans: plan.coveredSpans, uiLang: "zh"
        )
        #expect(saved.summary == "林舟在渡口接过铜钥匙。")

        let loaded = try core.chapterSummaries(bookId: book.id, uiLang: "zh")
        #expect(loaded.count == 1)

        ChapterSummaryPrefs.setShowAtTop(false)
        #expect(ChapterSummaryPrefs.showAtTop == false)
        // Persisted CRDT summary remains accessible even when chapter-top display is globally off.
        #expect(try core.chapterSummaries(bookId: book.id, uiLang: "zh").first?.summary == "林舟在渡口接过铜钥匙。")

        try core.deleteChapterSummary(bookId: book.id, section: 0)
        #expect(try core.chapterSummaries(bookId: book.id, uiLang: "zh").isEmpty)
    }

    #if os(macOS)
    @MainActor
    @Test func `ChapterSummaryController batch cancel and immediate restart keeps new batch active`() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-summary-restart-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let oldDebugLib = UserDefaults.standard.string(forKey: "debugLibrary")
        UserDefaults.standard.set(dir.path(percentEncoded: false), forKey: "debugLibrary")
        let library = try Library()
        if let oldDebugLib {
            UserDefaults.standard.set(oldDebugLib, forKey: "debugLibrary")
        } else {
            UserDefaults.standard.removeObject(forKey: "debugLibrary")
        }

        let book = try library.core.importBook(path: Self.repoRoot().appending(path: "fixtures/companion/novel-sample.txt").path)
        let model = ReaderModel(library: library, bookID: book.id)
        defer { model.close() }

        let chapters = Array(model.tocChapters.filter { !$0.isBoilerplate }.prefix(2))
        try #require(chapters.count == 2)
        let firstSec = chapters[0].item.section
        let secondSec = chapters[1].item.section

        actor Gate {
            private var callCount = 0
            private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
            private var released: Set<Int> = []
            private var started: [Int: CheckedContinuation<Void, Never>] = [:]
            private var seen: Set<Int> = []

            func nextCall() -> Int {
                callCount += 1
                let n = callCount
                seen.insert(n)
                started.removeValue(forKey: n)?.resume()
                return n
            }

            func waitUntilStarted(_ n: Int) async {
                if seen.contains(n) { return }
                await withCheckedContinuation { started[n] = $0 }
            }

            func waitForRelease(_ n: Int) async {
                if released.contains(n) { return }
                await withCheckedContinuation { waiting[n] = $0 }
            }

            func release(_ n: Int) {
                released.insert(n)
                waiting.removeValue(forKey: n)?.resume()
            }
        }

        let gate = Gate()
        let controller = model.chapterSummaries
        controller.customAnswer = { _, _, _ in
            let n = await gate.nextCall()
            await gate.waitForRelease(n)
            return "第 \(n) 次生成的章节摘要。"
        }

        // Start batch 1 and wait until its first generation suspends.
        controller.fillMissing(chapters: chapters)
        await gate.waitUntilStarted(1)
        #expect(controller.batchActive)
        #expect(controller.generatingSection == firstSec)

        // Immediately restart batch 2 (which cancels batch 1) and wait until batch 2 enters generation.
        controller.fillMissing(chapters: chapters)
        await gate.waitUntilStarted(2)
        #expect(controller.batchActive)
        #expect(controller.generatingSection == firstSec)

        // Let the cancelled batch 1 finish and execute its defer while batch 2 is still running.
        await gate.release(1)
        for _ in 0..<5 { await Task.yield() }
        #expect(controller.batchActive, "old cancelled batch defer must not clear the newly restarted batch")
        #expect(controller.generatingSection == firstSec)

        // Release batch 2's chapters and wait for completion.
        await gate.release(2)
        await gate.waitUntilStarted(3)
        await gate.release(3)
        let deadline = ContinuousClock.now + .seconds(3)
        while controller.batchActive, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!controller.batchActive)
        #expect(controller.batchCompleted == 2)
        #expect(controller.record(for: firstSec) != nil)
        #expect(controller.record(for: secondSec) != nil)
    }

    @MainActor
    @Test func `ReaderModel resumes recording visible text after a script change`() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-script-reload-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let oldDebugLib = UserDefaults.standard.string(forKey: "debugLibrary")
        UserDefaults.standard.set(dir.path(percentEncoded: false), forKey: "debugLibrary")
        let library = try Library()
        if let oldDebugLib {
            UserDefaults.standard.set(oldDebugLib, forKey: "debugLibrary")
        } else {
            UserDefaults.standard.removeObject(forKey: "debugLibrary")
        }

        let file = dir.appending(path: "测试.md")
        try "读者看见阳光照进树林。".write(to: file, atomically: true, encoding: .utf8)
        let book = try library.core.importBook(path: file.path)
        let model = ReaderModel(library: library, bookID: book.id)
        defer { model.close() }
        let section = try #require(model.detail?.start)
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        hostWindow.contentView = model.pager
        model.pager.setFrameSize(NSSize(width: 640, height: 480))
        model.pager.open(section: section, target: .start)
        defer { hostWindow.contentView = nil }
        let originalPage = try #require(model.pager.current)
        let originalGeneration = originalPage.generation
        let oldRevision = try library.core.bookTextRevision(bookId: book.id).digest
        func span(_ start: UInt32, _ end: UInt32) -> TextSpan {
            TextSpan(section: section, start: TextPoint(sentence: 0, offset: start),
                     end: TextPoint(sentence: 0, offset: end))
        }
        model.pager(model.pager, visibleSpans: [span(0, 1)], section: section)
        await Task.yield()
        model.script = .traditional
        let deadline = ContinuousClock.now + .seconds(3)
        while model.pager.current === originalPage && originalPage.generation == originalGeneration, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let reloaded = try #require(model.pager.current)
        try #require(reloaded !== originalPage || reloaded.generation != originalGeneration)
        model.pager(model.pager, visibleSpans: [span(2, 3)], section: section)
        await model.flushReadCoverageAsync()
        let coverage = try library.core.readCoverageSummary(bookId: book.id, uiLang: "zh")
        #expect(coverage.revision.digest != oldRevision)
        #expect(coverage.sections.first { $0.section == section }?.spans == [span(2, 3)])
    }

    @MainActor
    @Test func `PanelTextEditor aligns caret and hides idle scroller until content overflows`() async throws {
        func findTextViews(in root: NSView) -> [NSTextView] {
            var found: [NSTextView] = []
            if let tv = root as? NSTextView { found.append(tv) }
            for sub in root.subviews {
                found.append(contentsOf: findTextViews(in: sub))
            }
            return found
        }

        func renderWindow(_ view: some View) async throws -> (NSWindow, NSHostingView<AnyView>, NSTextView, NSScrollView) {
            let wrapped = AnyView(
                view
                    .frame(width: 304, alignment: .topLeading)
                    .padding(.vertical, 12)
                    .background(Color(nsColor: SettingsSidebar.header))
                    .environment(\.colorScheme, .light)
            )
            let hosting = NSHostingView(rootView: wrapped)
            hosting.appearance = NSAppearance(named: .aqua)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 304, height: 480),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = hosting
            hosting.frame = NSRect(x: 0, y: 0, width: 304, height: 480)
            window.makeKeyAndOrderFront(nil)
            hosting.layoutSubtreeIfNeeded()
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(30))
                hosting.layoutSubtreeIfNeeded()
            }
            let textViews = findTextViews(in: hosting)
            let tv = try #require(textViews.first)
            let scroll = try #require(tv.enclosingScrollView)
            return (window, hosting, tv, scroll)
        }

        // 1. Empty "添加常用提问": zero lineFragmentPadding, no idle vertical scroller, auto-focused.
        do {
            let (win, _, tv, scroll) = try await renderWindow(CompanionPromptPanel(promptID: "new"))
            defer { win.orderOut(nil); win.contentView = nil }
            #expect(tv.textContainer?.lineFragmentPadding == 0)
            #expect(tv.textContainerInset == NSSize(width: 2, height: 2))
            #expect(!scroll.hasVerticalScroller)
            #expect(scroll.scrollerStyle == .overlay)
            #expect(scroll.autohidesScrollers)
        }

        // 2. Existing 1-line "/logic": flush-left alignment, no idle vertical scroller.
        do {
            let (win, _, tv, scroll) = try await renderWindow(CompanionPromptPanel(promptID: "default-logic"))
            defer { win.orderOut(nil); win.contentView = nil }
            #expect(tv.string == String(localized: "提炼核心论点与逻辑"))
            #expect(tv.textContainer?.lineFragmentPadding == 0)
            #expect(!scroll.hasVerticalScroller)
            #expect(scroll.scrollerStyle == .overlay)
        }

        // 3. Overflowing multiline text enables overlay scroller; clearing hides it again & keeps typography.
        do {
            var boundText = ""
            var boundFocused = true
            let editor = VStack(alignment: .leading, spacing: 6) {
                Text("提问内容").font(.yy(size: 12.5))
                PanelTextEditor(
                    text: Binding(get: { boundText }, set: { boundText = $0 }),
                    placeholder: "例如：拆解这句语法与长难句（可粘贴长模板，不限字数）",
                    minHeight: 110,
                    maxHeight: 240,
                    focused: Binding(get: { boundFocused }, set: { boundFocused = $0 })
                )
            }
            .padding(13)
            let (win, hosting, tv, scroll) = try await renderWindow(editor)
            defer { win.orderOut(nil); win.contentView = nil }
            #expect(!scroll.hasVerticalScroller)

            let longPrompt = (1...30).map { "第 \($0) 行：请逐段分析论证结构并举例说明。" }.joined(separator: "\n")
            tv.string = longPrompt
            tv.didChangeText()
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(30))
                hosting.layoutSubtreeIfNeeded()
            }
            #expect(boundText == longPrompt)
            #expect(scroll.hasVerticalScroller)
            #expect(scroll.scrollerStyle == .overlay)
            #expect(scroll.autohidesScrollers)

            tv.string = ""
            tv.didChangeText()
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(30))
                hosting.layoutSubtreeIfNeeded()
            }
            #expect(boundText.isEmpty)
            #expect(!scroll.hasVerticalScroller)
            let para = tv.typingAttributes[.paragraphStyle] as? NSParagraphStyle
            #expect(para?.lineSpacing == 3)
        }

        // 4. Global prompt panel also renders cleanly without idle scroller.
        do {
            let (win, _, tv, scroll) = try await renderWindow(CompanionGlobalPromptPanel())
            defer { win.orderOut(nil); win.contentView = nil }
            #expect(tv.textContainer?.lineFragmentPadding == 0)
            #expect(!scroll.hasVerticalScroller)
            #expect(scroll.scrollerStyle == .overlay)
        }
    }
    #endif
}
