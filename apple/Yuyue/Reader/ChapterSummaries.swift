import Foundation
import SwiftUI
import YuyueCore

/// Global reading preference controlling whether chapter-top summary headnotes appear at the start
/// of chapters. Turning this off hides the headnote across every chapter and every book while
/// keeping generated summaries intact in the TOC "摘要" tab and Book Companion.
nonisolated enum ChapterSummaryPrefs {
    static let showAtTopKey = "reader.chapterSummaryAtTop"
    static let showAtTopChanged = Notification.Name("yuyue.chapterSummaryAtTopChanged")

    static var showAtTop: Bool {
        if UserDefaults.standard.object(forKey: showAtTopKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: showAtTopKey)
    }

    static func setShowAtTop(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: showAtTopKey)
        NotificationCenter.default.post(name: showAtTopChanged, object: nil)
    }
}

/// Snapshot pushed into `window.yy.setChapterSummary(...)` for a single section WebView.
nonisolated struct ChapterSummaryHeadnoteState: Equatable, Sendable {
    let enabled: Bool
    let text: String?
    let loading: Bool
    let collapsed: Bool
    let error: String?

    var jsPayload: [String: Any] {
        [
            "enabled": enabled,
            "text": text ?? NSNull(),
            "loading": loading,
            "collapsed": collapsed,
            "error": error ?? NSNull(),
        ]
    }
}

/// Manages CRDT-synced per-chapter AI summaries for an open book: loading from Rust core,
/// streaming single-chapter or batch generation via the user's configured Companion LLM,
/// deletion, and synchronizing chapter-top headnotes with `ReaderPager`.
@Observable
final class ChapterSummaryController {
    private(set) var records: [UInt32: ChapterSummaryRecord] = [:]
    private(set) var generatingSection: UInt32?
    private(set) var streamingText: String = ""
    private(set) var errors: [UInt32: String] = [:]
    private(set) var collapsedSections: Set<UInt32> = []
    private(set) var batchActive = false
    private(set) var batchCompleted = 0
    private(set) var batchTotal = 0

    @ObservationIgnored weak var model: ReaderModel?
    @ObservationIgnored var customAnswer: (@Sendable (_ system: String, _ prompt: String, _ onStream: @escaping @Sendable (String) -> Void) async throws -> String)?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var batchTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generationID = UUID()
    @ObservationIgnored private var lastStreamPush = Date.distantPast

    var isSupported: Bool {
        guard let format = model?.detail?.summary.format else { return false }
        return format != .pdf && format != .podcast && format != .audio
    }

    var isBusy: Bool {
        generatingSection != nil || batchActive
    }

    func load() {
        loadTask?.cancel()
        loadTask = nil
        guard let model, isSupported else {
            records = [:]
            return
        }
        let core = model.core, bookID = model.bookID, lang = BookCompanion.currentUILang
        loadTask = Task { [weak self] in
            let list = await Self.readSummaries(core, bookID: bookID, lang: lang)
            guard let self, !Task.isCancelled else { return }
            self.loadTask = nil
            guard let list else { return }
            self.records = Dictionary(uniqueKeysWithValues: list.map { ($0.section, $0) })
            self.syncPager()
        }
    }

    @concurrent nonisolated private static func readSummaries(_ core: YuyueCore, bookID: String, lang: String) async -> [ChapterSummaryRecord]? {
        try? core.chapterSummaries(bookId: bookID, uiLang: lang)
    }

    func record(for section: UInt32) -> ChapterSummaryRecord? {
        records[section]
    }

    func state(for section: UInt32) -> ChapterSummaryHeadnoteState {
        guard isSupported, ChapterSummaryPrefs.showAtTop else {
            return ChapterSummaryHeadnoteState(enabled: false, text: nil, loading: false, collapsed: false, error: nil)
        }
        if let detail = model?.detail, detail.sections[safe: Int(section)]?.kind != .text {
            return ChapterSummaryHeadnoteState(enabled: false, text: nil, loading: false, collapsed: false, error: nil)
        }
        if generatingSection == section {
            let live = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
            return ChapterSummaryHeadnoteState(
                enabled: true,
                text: live.isEmpty ? nil : live,
                loading: true,
                collapsed: false,
                error: nil
            )
        }
        if let err = errors[section] {
            return ChapterSummaryHeadnoteState(enabled: true, text: nil, loading: false, collapsed: false, error: err)
        }
        if let rec = records[section] {
            return ChapterSummaryHeadnoteState(
                enabled: true,
                text: rec.summary,
                loading: false,
                collapsed: collapsedSections.contains(section),
                error: nil
            )
        }
        return ChapterSummaryHeadnoteState(enabled: true, text: nil, loading: false, collapsed: false, error: nil)
    }

    func syncPager() {
        model?.pager.refreshChapterSummaries()
    }

    func handleWebAction(_ action: String, section: UInt32) {
        switch action {
        case "generate", "regenerate":
            generate(section: section)
        case "delete":
            delete(section: section)
        case "collapse":
            errors.removeValue(forKey: section)
            collapsedSections.insert(section)
            model?.pager.refreshChapterSummary(section: section)
        case "expand":
            collapsedSections.remove(section)
            model?.pager.refreshChapterSummary(section: section)
        case "hideAll":
            ChapterSummaryPrefs.setShowAtTop(false)
            model?.show(Library.Toast(
                icon: "eye.slash",
                title: String(localized: "已隐藏所有章首摘要"),
                detail: String(localized: "可在「设置 › 阅读」重新开启")
            ))
        case "cancel":
            cancelAll()
        default:
            break
        }
    }

    func generate(section: UInt32) {
        guard isSupported else { return }
        cancelAll()
        let id = generationID
        activeTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.runGeneration(section: section, id: id)
        }
    }

    func fillMissing(chapters: [TocChapter]) {
        guard isSupported else { return }
        cancelAll()
        batchActive = true
        batchCompleted = 0
        batchTotal = 0
        let id = generationID
        batchTask = Task { [weak self] in
            guard let self, self.generationID == id else { return }
            defer {
                if self.generationID == id {
                    self.batchActive = false
                    self.batchTask = nil
                    self.generatingSection = nil
                    self.streamingText = ""
                    self.syncPager()
                }
            }
            while let load = self.loadTask {
                await load.value
                guard self.generationID == id else { return }
            }
            var seen: Set<UInt32> = []
            let targets: [UInt32] = chapters.compactMap { chapter in
                guard !chapter.isBoilerplate else { return nil }
                let sec = chapter.item.section
                guard seen.insert(sec).inserted else { return nil }
                if let detail = self.model?.detail, detail.sections[safe: Int(sec)]?.kind != .text { return nil }
                guard self.records[sec] == nil else { return nil }
                return sec
            }
            self.batchTotal = targets.count
            for sec in targets {
                if Task.isCancelled { break }
                let ok = await self.runGeneration(section: sec, id: id)
                if Task.isCancelled { break }
                if ok {
                    self.batchCompleted += 1
                } else if !CompanionConfig.current.isReady && self.customAnswer == nil {
                    break
                }
            }
            if !Task.isCancelled, self.batchCompleted > 0 {
                self.model?.show(Library.Toast(
                    icon: "checkmark.circle",
                    title: String(localized: "已生成 \(self.batchCompleted) 章摘要"),
                    detail: ""
                ))
            }
        }
    }

    func delete(section: UInt32) {
        guard let model else { return }
        if generatingSection == section {
            cancelAll()
        }
        do {
            try model.core.deleteChapterSummary(bookId: model.bookID, section: section)
            records.removeValue(forKey: section)
            if loadTask != nil { load() }
            errors.removeValue(forKey: section)
            collapsedSections.remove(section)
            model.pager.refreshChapterSummary(section: section)
            model.show(Library.Toast(icon: "trash", title: String(localized: "已移除本章摘要"), detail: ""))
        } catch {
            errors[section] = Library.userMessage(for: error, fallback: String(localized: "移除摘要失败，请稍后重试"))
            model.pager.refreshChapterSummary(section: section)
        }
    }

    func close() {
        loadTask?.cancel()
        loadTask = nil
        cancelAll()
    }

    func cancelAll() {
        generationID = UUID()
        batchTask?.cancel()
        batchTask = nil
        activeTask?.cancel()
        activeTask = nil
        let prev = generatingSection
        batchActive = false
        generatingSection = nil
        streamingText = ""
        if let prev {
            model?.pager.refreshChapterSummary(section: prev)
        } else {
            syncPager()
        }
    }

    @discardableResult
    private func runGeneration(section: UInt32, id: UUID) async -> Bool {
        guard generationID == id, !Task.isCancelled, let model else { return false }
        let config = CompanionConfig.current
        guard config.isReady || customAnswer != nil else {
            let reason: String = if config.isUnconfiguredFallback {
                {
                    #if os(macOS)
                    String(localized: "尚未配置 AI 模型，请先前往「设置 · 书伴」添加服务商")
                    #else
                    String(localized: "尚未配置 AI 模型，请先前往「我的 › 书伴」添加服务商")
                    #endif
                }()
            } else if config.provider == .apple {
                Companion.appleAvailability ?? CompanionError.notReady.errorDescription ?? String(localized: "AI 暂不可用")
            } else {
                CompanionError.notReady.errorDescription ?? String(localized: "请先配置 AI 模型")
            }
            errors[section] = reason
            collapsedSections.remove(section)
            model.pager.refreshChapterSummary(section: section)
            return false
        }

        let uiLang = BookCompanion.currentUILang
        let plan: ChapterSummaryPromptPlan?
        do {
            plan = try model.core.companionPrepareChapterSummary(
                bookId: model.bookID,
                section: section,
                onlyReadSpans: false,
                uiLang: uiLang
            )
        } catch {
            errors[section] = Library.userMessage(for: error, fallback: String(localized: "读取本章正文失败，请稍后重试"))
            collapsedSections.remove(section)
            model.pager.refreshChapterSummary(section: section)
            return false
        }

        guard let plan else {
            errors[section] = String(localized: "本章暂无可总结的正文")
            collapsedSections.remove(section)
            model.pager.refreshChapterSummary(section: section)
            return false
        }

        errors.removeValue(forKey: section)
        collapsedSections.remove(section)
        generatingSection = section
        streamingText = ""
        lastStreamPush = .distantPast
        model.pager.refreshChapterSummary(section: section)

        let maxTokens = Int(max(256, min(plan.maxOutputTokens, 768)))
        let streamHandler: @Sendable (String) -> Void = { [weak self] partial in
            let preview = BookCompanion.streamingPreview(from: partial).visible
            guard !preview.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.generationID == id, self.generatingSection == section else { return }
                self.streamingText = preview
                let now = Date()
                if now.timeIntervalSince(self.lastStreamPush) >= 0.08 {
                    self.lastStreamPush = now
                    self.model?.pager.refreshChapterSummary(section: section)
                }
            }
        }
        do {
            let raw: String = if let customAnswer {
                try await customAnswer(plan.systemPrompt, plan.userPrompt, streamHandler)
            } else {
                try await Companion.answer(
                    config,
                    system: plan.systemPrompt,
                    prompt: plan.userPrompt,
                    maxTokens: maxTokens,
                    fast: true,
                    source: .companion,
                    onStream: streamHandler
                )
            }
            try Task.checkCancellation()
            let clean = Self.cleanSummaryOutput(raw)
            guard !clean.isEmpty else {
                throw CompanionError.empty
            }
            let saved = try model.core.saveChapterSummary(
                bookId: model.bookID,
                section: section,
                summary: clean,
                source: .ai,
                revisionDigest: plan.revisionDigest,
                coveredSpans: plan.coveredSpans,
                uiLang: uiLang
            )
            records[section] = saved
            if loadTask != nil { load() }
            errors.removeValue(forKey: section)
            generatingSection = nil
            streamingText = ""
            model.pager.refreshChapterSummary(section: section)
            return true
        } catch is CancellationError {
            guard generationID == id else { return false }
            if generatingSection == section {
                generatingSection = nil
                streamingText = ""
                model.pager.refreshChapterSummary(section: section)
            }
            return false
        } catch {
            guard generationID == id else { return false }
            if generatingSection == section {
                generatingSection = nil
                streamingText = ""
            }
            errors[section] = Companion.message(for: error)
            model.pager.refreshChapterSummary(section: section)
            return false
        }
    }

    nonisolated static func cleanSummaryOutput(_ raw: String) -> String {
        var text = BookCompanion.streamingPreview(from: raw).visible
        if text.isEmpty {
            text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Strip accidental markdown code fences and leading label prefixes while preserving structured lines.
        text = text.replacingOccurrences(of: #"^```[a-zA-Z]*\s*"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"^(?:本章摘要|章节摘要|章節摘要|一句话总结|一句話總結|核心摘要|摘要|Chapter Summary|One-sentence summary|Summary|Overview)\s*[:：]\s*"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts the single-line lead overview from a structured or legacy summary for compact TOC previews.
    nonisolated static func previewLine(from summary: String) -> String {
        let cleaned = cleanSummaryOutput(summary)
        let firstLine = cleaned
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? cleaned
        return firstLine.replacingOccurrences(of: "**", with: "")
    }
}

// MARK: - Shared TOC Chapter Summary List (macOS & iOS)

/// Calm paper-and-ink chapter summary index used inside both the macOS `TocPanel` and iOS `TocList`.
/// Read-only AI summaries: supports per-chapter generation, batch fill-missing with cancel,
/// regenerate/remove via context menu, and one-click jump to the chapter.
struct ChapterSummaryTocView: View {
    let model: ReaderModel
    let isMobile: Bool
    var onJump: () -> Void = {}

    @State private var hoveredSection: UInt32?
    private let tint = YYTint.standard

    private var entries: [TocChapter] {
        var seen: Set<UInt32> = []
        return model.tocChapters.filter { c in
            guard !c.isBoilerplate else { return false }
            if let detail = model.detail, detail.sections[safe: Int(c.item.section)]?.kind != .text {
                return false
            }
            return seen.insert(c.item.section).inserted
        }
    }

    private var summarizedCount: Int {
        entries.filter { model.chapterSummaries.record(for: $0.item.section) != nil }.count
    }

    private var missingCount: Int {
        max(0, entries.count - summarizedCount)
    }

    var body: some View {
        let items = entries
        let current = model.currentChapter(in: model.tocChapters)
        let summaries = model.chapterSummaries
        if items.isEmpty {
            VStack(spacing: 6) {
                Text("暂无章节")
                    .font(.yy(size: 13, weight: .semibold))
                    .foregroundStyle(YYColor.t2)
                Text("这本书没有可总结的正文章节")
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 56)
        } else {
            VStack(alignment: .leading, spacing: isMobile ? YYUI.s(10) : 8) {
                actionStrip(items: items, summaries: summaries)
                    .padding(.horizontal, isMobile ? YYUI.s(16) : 2)

                let numberWidth = ChapterTitle.columnWidth(
                    for: items.map(\.title),
                    minWidth: isMobile ? 46 : 44,
                    maxWidth: 82,
                    charWidth: 11.5
                )

                ScrollViewReader { proxy in
                    ScrollView {
                        Group {
                            if isMobile {
                                LazyVStack(spacing: 0) {
                                    ForEach(Array(items.enumerated()), id: \.element.id) { index, c in
                                        if index > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                                        row(c, currentID: current, numberWidth: numberWidth, summaries: summaries)
                                            .id(c.id)
                                    }
                                }
                                .padding(.horizontal, YYUI.s(12))
                                .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(14)))
                                .overlay(RoundedRectangle(cornerRadius: YYUI.s(14)).strokeBorder(YYColor.line, lineWidth: 0.5))
                                .padding(.horizontal, YYUI.s(14))
                                .padding(.bottom, YYUI.s(20))
                            } else {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(items.enumerated()), id: \.element.id) { index, c in
                                        row(c, currentID: current, numberWidth: numberWidth, summaries: summaries)
                                            .id(c.id)
                                        if c.id != current, index < items.count - 1, items[index + 1].id != current {
                                            Rectangle().fill(YYColor.line).frame(height: 0.5)
                                        }
                                    }
                                }
                                .padding(.bottom, 12)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .padding(.horizontal, isMobile ? 0 : -6)
                    .onAppear {
                        if let current { proxy.scrollTo(current, anchor: .center) }
                    }
                }
            }
        }
    }

    private func actionStrip(items: [TocChapter], summaries: ChapterSummaryController) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "text.alignleft")
                .font(.yy(size: 11.5, weight: .medium))
                .foregroundStyle(YYColor.t2)
            if summaries.batchActive {
                Text(String(localized: "生成中 \(summaries.batchCompleted)/\(summaries.batchTotal)"))
                    .font(.yy(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t2)
            } else {
                Text(String(localized: "已生成 \(summarizedCount) / \(items.count) 章"))
                    .font(.yy(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
            }
            Spacer(minLength: 4)
            if summaries.batchActive {
                Button(String(localized: "停止")) {
                    summaries.cancelAll()
                }
                .font(.yy(size: 11, weight: .medium))
                .foregroundStyle(YYColor.t2)
                .buttonStyle(.plain)
            } else if missingCount > 0 {
                Button(String(localized: "补齐 \(missingCount) 章")) {
                    summaries.fillMissing(chapters: items)
                }
                .font(.yy(size: 11, weight: .medium))
                .foregroundStyle(YYColor.t2)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(YYColor.inset, in: .capsule)
                .buttonStyle(.plain)
            }
        }
    }

    private func row(
        _ c: TocChapter,
        currentID: Int?,
        numberWidth: CGFloat,
        summaries: ChapterSummaryController
    ) -> some View {
        let sec = c.item.section
        let current = c.id == currentID
        let t = ChapterTitle(c.title)
        let record = summaries.record(for: sec)
        let isGenerating = summaries.generatingSection == sec
        let error = summaries.errors[sec]
        let hovered = hoveredSection == sec

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let number = t.number {
                    Text(number)
                        .font(.yy(size: 11, weight: current ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(current ? tint.accent : YYColor.t3)
                        .lineLimit(1)
                        .frame(width: isMobile ? YYUI.s(numberWidth) : numberWidth, alignment: .leading)
                }
                Text(t.name)
                    .font(.yy(size: current ? 12.5 : 12, weight: current ? .semibold : .regular))
                    .foregroundStyle(current ? tint.accent : YYColor.t1)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if isGenerating {
                    Button(String(localized: "停止")) {
                        summaries.cancelAll()
                    }
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t3)
                    .buttonStyle(.plain)
                } else if record == nil {
                    Button(error == nil ? String(localized: "生成") : String(localized: "重试")) {
                        summaries.generate(section: sec)
                    }
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(YYColor.inset, in: .capsule)
                    .buttonStyle(.plain)
                    .opacity(isMobile || hovered || error != nil ? 1 : 0.6)
                }
            }

            if isGenerating {
                if !summaries.streamingText.isEmpty {
                    Text(ChapterSummaryController.previewLine(from: summaries.streamingText))
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t2)
                        .lineSpacing(3)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                } else {
                    Text("正在梳理本章…")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                }
            } else if let error {
                Text(error)
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(2)
            } else if let record {
                Text(ChapterSummaryController.previewLine(from: record.summary))
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t2)
                    .lineSpacing(3)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            } else {
                Text(String(localized: "约 \(model.minutes(of: c)) 分钟 · 暂无摘要"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3.opacity(0.8))
            }
        }
        .padding(.horizontal, isMobile ? 0 : 8)
        .padding(.vertical, isMobile ? YYUI.s(11) : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(!isMobile && current ? tint.accentSoft : .clear, in: .rect(cornerRadius: 11))
        .contentShape(.rect)
        .onTapGesture {
            model.go(to: c.item)
            onJump()
        }
        #if os(macOS)
        .onHover { on in
            hoveredSection = on ? sec : (hoveredSection == sec ? nil : hoveredSection)
        }
        #endif
        .contextMenu {
            if record != nil {
                Button(String(localized: "重写摘要"), systemImage: "arrow.clockwise") {
                    summaries.generate(section: sec)
                }
                Button(String(localized: "移除摘要"), systemImage: "trash", role: .destructive) {
                    summaries.delete(section: sec)
                }
            } else {
                Button(String(localized: "生成摘要"), systemImage: "text.alignleft") {
                    summaries.generate(section: sec)
                }
            }
        }
    }
}
