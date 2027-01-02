import SwiftUI
import YuyueCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Pure Book Progress Navigation Logic (Unit-Testable)

/// A visual chapter segment along the 0–1 whole-book scrubber.
nonisolated struct ProgressSegment: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
    let startFraction: Double
    let endFraction: Double
    let weight: Double

    /// Fill ratio (0–1) of this segment for a given book fraction.
    func fillRatio(at fraction: Double) -> Double {
        let span = endFraction - startFraction
        guard span > 0.00001 else { return fraction >= endFraction ? 1 : 0 }
        return min(1, max(0, (fraction - startFraction) / span))
    }
}

/// Resolved target for a user's progress jump query.
nonisolated enum ProgressJumpUnit: String, Equatable, Sendable {
    case page
    case percent
}

nonisolated enum ProgressJumpError: Equatable, Sendable {
    case invalidFormat
    case pageOutOfRange(maxPages: Int)
    case percentOutOfRange
    case chapterOutOfRange(maxChapters: Int)
}

nonisolated enum ProgressJumpResolution: Equatable, Sendable {
    case empty
    case page(Int, fraction: Double)
    case percent(Int, fraction: Double)
    case chapter(index: Int)
    case invalid(ProgressJumpError)
}

/// Direction from current reading position back to the saved return origin.
nonisolated enum ProgressReturnDirection: Equatable, Sendable {
    case up
    case down
}

/// What the quiet reading footer displays on the trailing side (shared across all four platforms).
nonisolated enum ReaderFooterMode: String, CaseIterable, Equatable, Sendable {
    case bookPage
    case chapterRemain
    case bookRemain

    static let storageKey = "reader.footerMode"

    static func of(_ raw: String) -> ReaderFooterMode {
        ReaderFooterMode(rawValue: raw) ?? .bookPage
    }

    var next: ReaderFooterMode {
        switch self {
        case .bookPage: .chapterRemain
        case .chapterRemain: .bookRemain
        case .bookRemain: .bookPage
        }
    }

    var shortLabel: String {
        switch self {
        case .bookPage: String(localized: "页数")
        case .chapterRemain: String(localized: "本章")
        case .bookRemain: String(localized: "剩余")
        }
    }
}

/// Pure, deterministic math for book-wide scrubbing, segmented tracks, and page/%/chapter parsing.
nonisolated enum ReaderProgressNav {
    static let maxVisualSegments = 24
    static let fallbackUnitsPerPage = 450.0

    struct SectionSpan: Equatable, Sendable {
        let index: UInt32
        let units: UInt32
        let sentences: UInt32
        let isCounted: Bool
    }

    struct ChapterSpan: Equatable, Sendable {
        let id: Int
        let title: String
        let startFraction: Double
        let endFraction: Double
    }

    /// Maps a 0–1 whole-book fraction to `(section, sentence)` using the same unit weighting as `ReaderModel.fraction`.
    static func resolvePosition(fraction rawFraction: Double, sections: [SectionSpan]) -> (section: UInt32, sentence: Int)? {
        let counted = sections.filter(\.isCounted)
        guard let firstCounted = counted.first, let lastCounted = counted.last else {
            return sections.first.map { ($0.index, 0) }
        }
        let f = min(1, max(0, rawFraction))
        let total = counted.reduce(0.0) { $0 + Double($1.units) }
        guard total > 0 else {
            let idx = min(counted.count - 1, max(0, Int((f * Double(counted.count)).rounded(.down))))
            return (counted[idx].index, 0)
        }
        if f <= 0 { return (firstCounted.index, 0) }
        if f >= 1 {
            return (lastCounted.index, max(0, Int(lastCounted.sentences) - 1))
        }
        let targetUnits = f * total
        var running = 0.0
        for s in counted {
            let u = Double(s.units)
            if targetUnits <= running + u || s.index == lastCounted.index {
                let within = u > 0 ? min(1, max(0, (targetUnits - running) / u)) : 0
                let count = Int(s.sentences)
                let sent = count > 1 ? min(count - 1, max(0, Int((within * Double(count)).rounded(.down)))) : 0
                return (s.index, sent)
            }
            running += u
        }
        return (lastCounted.index, max(0, Int(lastCounted.sentences) - 1))
    }

    /// Builds visual segments for the segmented book track.
    /// Keeps individual chapters when `<= 24`; coalesces long books into balanced buckets so gaps never crowd out segments.
    static func buildSegments(chapters: [ChapterSpan]) -> [ProgressSegment] {
        guard !chapters.isEmpty else {
            return [ProgressSegment(id: 0, title: "", startFraction: 0, endFraction: 1, weight: 1)]
        }
        if chapters.count <= maxVisualSegments {
            return chapters.enumerated().map { idx, c in
                let start = min(1, max(0, c.startFraction))
                let end = min(1, max(start, c.endFraction))
                let w = max(0.015, end - start)
                return ProgressSegment(id: idx, title: c.title, startFraction: start, endFraction: end, weight: w)
            }
        }
        var result: [ProgressSegment] = []
        result.reserveCapacity(maxVisualSegments)
        let total = chapters.count
        for bucket in 0 ..< maxVisualSegments {
            let lo = (bucket * total) / maxVisualSegments
            let hi = max(lo + 1, ((bucket + 1) * total) / maxVisualSegments)
            let start = min(1, max(0, chapters[lo].startFraction))
            let end = min(1, max(start, chapters[min(total - 1, hi - 1)].endFraction))
            let w = max(0.015, end - start)
            result.append(ProgressSegment(id: bucket, title: chapters[lo].title, startFraction: start, endFraction: end, weight: w))
        }
        return result
    }

    /// Normalizes full-width ASCII digits and percent symbols typed with CJK IMEs.
    static func normalizeQuery(_ raw: String) -> String {
        var out = String()
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0xFF10 ... 0xFF19: // ０–９
                if let ascii = UnicodeScalar(scalar.value - 0xFF10 + 0x30) { out.unicodeScalars.append(ascii) }
            case 0xFF05: // ％
                out.append("%")
            case 0xFF0E, 0x3002: // ． 。
                out.append(".")
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses user jump input (`180`, `45%`, `第8章`, `ch 8`) into a typed resolution.
    static func parseJump(
        _ raw: String,
        unit: ProgressJumpUnit,
        totalPages: Int,
        chapterCount: Int
    ) -> ProgressJumpResolution {
        let s = normalizeQuery(raw)
        guard !s.isEmpty else { return .empty }

        // Explicit chapter syntax: 第8章 / 8章 / 8回 / ch 8 / chapter 8
        if let m = s.firstMatch(of: /(?i)^(?:第\s*(\d{1,5})\s*[章回节卷部篇集话]?|(\d{1,5})\s*[章回节卷部篇集话]|(?:ch|chapter)\.?\s*(\d{1,5}))$/) {
            let digits = m.1 ?? m.2 ?? m.3
            if let num = digits.flatMap({ Int($0) }) {
                guard chapterCount > 0, num >= 1, num <= chapterCount else {
                    return .invalid(.chapterOutOfRange(maxChapters: max(0, chapterCount)))
                }
                return .chapter(index: num - 1)
            }
        }

        // Percentage syntax (explicit `%` or unit == .percent)
        let explicitPercent = s.contains("%")
        if explicitPercent || unit == .percent {
            let cleaned = s.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
            if let val = Double(cleaned), val.isFinite {
                guard val >= 0, val <= 100 else { return .invalid(.percentOutOfRange) }
                let clamped = min(1, max(0, val / 100.0))
                return .percent(Int(val.rounded()), fraction: clamped)
            }
            return .invalid(.invalidFormat)
        }

        // Default page number syntax
        if s.allSatisfy(\.isNumber), let page = Int(s) {
            let maxP = max(1, totalPages)
            guard page >= 1, page <= maxP else { return .invalid(.pageOutOfRange(maxPages: maxP)) }
            let frac = maxP <= 1 ? 0 : Double(page - 1) / Double(maxP - 1)
            return .page(page, fraction: min(1, max(0, frac)))
        }

        return .invalid(.invalidFormat)
    }

    /// Estimated total book pages given unit total and current units-per-page estimate.
    static func totalEstimatedPages(totalUnits: Double, unitsPerPage: Double?) -> Int {
        guard totalUnits > 0 else { return 1 }
        let perPage = (unitsPerPage ?? fallbackUnitsPerPage) > 0 ? (unitsPerPage ?? fallbackUnitsPerPage) : fallbackUnitsPerPage
        return max(1, Int((totalUnits / perPage).rounded(.up)))
    }

    /// Estimated page number (1-based) at a given 0–1 fraction.
    static func estimatedPage(at fraction: Double, totalPages: Int) -> Int {
        let maxP = max(1, totalPages)
        let f = min(1, max(0, fraction))
        return min(maxP, max(1, Int((f * Double(maxP - 1)).rounded()) + 1))
    }

    /// Direction from current reading position back to saved origin.
    static func returnDirection(originFraction: Double, currentFraction: Double) -> ProgressReturnDirection {
        originFraction <= currentFraction ? .up : .down
    }

    /// Subtle edge rubber-band formula (Apple Fluid Interfaces).
    static func rubberband(overshoot: CGFloat, dimension: CGFloat, constant: CGFloat = 0.45) -> CGFloat {
        guard dimension > 0 else { return 0 }
        return (overshoot * dimension * constant) / (dimension + constant * abs(overshoot))
    }
}

// MARK: - ReaderModel Progress Seeking Extensions

extension ReaderModel {
    private func progressNavCache() -> (navigable: [TocChapter], starts: [Double], segments: [ProgressSegment]) {
        if let cached = cachedProgressNav { return cached }
        let all = tocChapters
        let main = all.filter { !$0.isBoilerplate }
        let chapters = main.isEmpty ? all : main
        let starts: [Double] = chapters.map { c in
            fraction(section: c.item.section, sentence: Int(c.item.sentence ?? 0))
        }
        let spans: [ReaderProgressNav.ChapterSpan] = chapters.enumerated().map { idx, c in
            let start = starts[idx]
            let end = idx + 1 < chapters.count ? max(start, starts[idx + 1]) : 1.0
            return ReaderProgressNav.ChapterSpan(id: c.id, title: c.title, startFraction: start, endFraction: end)
        }
        let segments = ReaderProgressNav.buildSegments(chapters: spans)
        let built = (chapters, starts, segments)
        cachedProgressNav = built
        return built
    }

    /// Total estimated pages in the book under the current typography layout (calibrated by `yuyue-core`).
    var totalEstimatedPages: Int {
        guard detail != nil else { return 1 }
        return max(1, Int(bookPageEstimateResult.totalPages))
    }

    /// Non-boilerplate TOC chapters used for segmented scrubber and chapter stepping.
    var navigableChapters: [TocChapter] {
        progressNavCache().navigable
    }

    /// Visual segments along the whole-book scrubber bar.
    var progressSegments: [ProgressSegment] {
        progressNavCache().segments
    }

    /// Chapter title matching any 0–1 whole-book fraction (for live scrubbing previews without reloading WebView).
    func chapter(atFraction rawFraction: Double) -> TocChapter? {
        let cache = progressNavCache()
        let chapters = cache.navigable
        guard !chapters.isEmpty else { return nil }
        let limit = min(1, max(0, rawFraction)) + 0.0005
        var lo = 0
        var hi = chapters.count - 1
        var bestIdx = 0
        while lo <= hi {
            let mid = lo + ((hi - lo) >> 1)
            if cache.starts[mid] <= limit {
                bestIdx = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return chapters[bestIdx]
    }

    /// Fraction (0–1) of the saved return origin, when present.
    var returnOriginFraction: Double? {
        guard let back = returnTo else { return nil }
        return fraction(section: back.position.section, sentence: Int(back.position.sentence))
    }

    /// Direction from current position back to `returnTo`.
    var returnDirection: ProgressReturnDirection {
        guard let origin = returnOriginFraction else { return .up }
        return ReaderProgressNav.returnDirection(originFraction: origin, currentFraction: bookFraction)
    }

    /// Steps cleanly to the previous or next chapter (recording `returnTo` once).
    func stepNavigableChapter(forward: Bool) {
        let chapters = navigableChapters
        guard !chapters.isEmpty else {
            leaving()
            goToChapter(forward: forward)
            return
        }
        let curID = currentChapter(in: chapters)
        let curIdx = curID.flatMap { id in chapters.firstIndex(where: { $0.id == id }) } ?? 0
        if !forward, within(chapters[curIdx]) > 0.08 {
            go(to: chapters[curIdx].item)
            return
        }
        let targetIdx = min(chapters.count - 1, max(0, curIdx + (forward ? 1 : -1)))
        guard targetIdx != curIdx else { return }
        go(to: chapters[targetIdx].item)
    }

    /// Applies a resolved jump target (page, percentage, or chapter).
    func applyJump(_ resolution: ProgressJumpResolution) {
        switch resolution {
        case .page(_, let frac), .percent(_, let frac):
            seek(toFraction: frac)
        case .chapter(let idx):
            let chapters = navigableChapters
            if chapters.indices.contains(idx) {
                go(to: chapters[idx].item)
            }
        case .empty, .invalid:
            break
        }
    }
}

// MARK: - Native Tactile Feedback (Silent Hardware Haptics Only)

enum ReaderProgressHaptics {
    static func chapterBoundary() {
        #if os(iOS)
        let gen = UISelectionFeedbackGenerator()
        gen.selectionChanged()
        #elseif os(macOS)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        #endif
    }
}

// MARK: - Segmented Book Progress Scrubber (TOC Header & Jump Popover)

/// Clean micro-gapped chapter-segmented progress bar with 1:1 drag scrubbing, active-segment swell,
/// origin hollow anchor ring, and compact floating preview pill above the bar.
struct SegmentedBookProgressBar: View {
    let segments: [ProgressSegment]
    let fraction: Double
    let originFraction: Double?
    let accent: Color
    let trackColor: Color
    let surfaceColor: Color
    let previewText: (Double) -> (chapter: String, stat: String)
    var showPreviewPill: Bool = true
    var onScrubbingChanged: ((Double?) -> Void)? = nil
    let onCommit: (Double) -> Void

    @State private var draggingFraction: Double?
    @State private var hoverFraction: Double?
    @State private var lastChapterSegmentID: Int?
    @State private var overshootX: CGFloat = 0

    private var activeFraction: Double {
        draggingFraction ?? min(1, max(0, fraction))
    }

    private var isDragging: Bool { draggingFraction != nil }

    private func segmentIndex(at f: Double) -> Int? {
        segments.firstIndex { f >= $0.startFraction && f <= $0.endFraction } ?? segments.indices.last
    }

    var body: some View {
        let totalWeight = max(0.001, segments.reduce(0.0) { $0 + $1.weight })
        let highlightedIdx: Int? = if let d = draggingFraction {
            segmentIndex(at: d)
        } else if let h = hoverFraction {
            segmentIndex(at: h)
        } else {
            nil
        }

        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let gap: CGFloat = segments.count > 1 ? 2.5 : 0
            let usableWidth = max(1, width - gap * CGFloat(max(0, segments.count - 1)))

            ZStack(alignment: .leading) {
                HStack(spacing: gap) {
                    ForEach(Array(segments.enumerated()), id: \.element.id) { idx, seg in
                        let segWidth = max(2, usableWidth * CGFloat(seg.weight / totalWeight))
                        let fill = seg.fillRatio(at: activeFraction)
                        let isHot = highlightedIdx == idx
                        let barHeight: CGFloat = if isHot {
                            9
                        } else if isDragging || hoverFraction != nil {
                            5.5
                        } else {
                            4
                        }

                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(isHot ? accent.opacity(0.24) : trackColor)
                            Capsule()
                                .fill(accent)
                                .frame(width: segWidth * fill)
                        }
                        .frame(width: segWidth, height: barHeight)
                        .animation(YYMotion.reduce ? nil : .spring(duration: 0.2, bounce: 0.15), value: barHeight)
                    }
                }
                .offset(x: overshootX)

                if let origin = originFraction, abs(origin - activeFraction) > 0.015 {
                    Circle()
                        .fill(surfaceColor)
                        .overlay(Circle().strokeBorder(accent, lineWidth: 2))
                        .frame(width: 8, height: 8)
                        .position(x: min(width - 4, max(4, width * origin)), y: geo.size.height / 2)
                        .allowsHitTesting(false)
                        .transition(YYMotion.reduce ? .opacity : .scale(scale: 0.90).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .overlay(alignment: .topLeading) {
                if showPreviewPill, let d = draggingFraction {
                    let info = previewText(d)
                    HStack(spacing: 6) {
                        Text(info.chapter)
                            .font(.yy(size: 11, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Circle()
                            .fill(YYColor.t3.opacity(0.6))
                            .frame(width: 3, height: 3)
                        Text(info.stat)
                            .font(.yy(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(accent)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(YYColor.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                    .fixedSize()
                    .transition(YYMotion.popoverTransition(anchor: .bottom))
                    .offset(
                        x: min(max(0, width * d - 88), max(0, width - 176)),
                        y: -30
                    )
                    .allowsHitTesting(false)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let rawX = value.location.x
                        if rawX < 0 {
                            overshootX = -ReaderProgressNav.rubberband(overshoot: -rawX, dimension: 110) * 0.22
                        } else if rawX > width {
                            overshootX = ReaderProgressNav.rubberband(overshoot: rawX - width, dimension: 110) * 0.22
                        } else {
                            overshootX = 0
                        }
                        let f = min(1, max(0, Double(rawX / width)))
                        let idx = segmentIndex(at: f)
                        if let idx, let prev = lastChapterSegmentID, idx != prev {
                            ReaderProgressHaptics.chapterBoundary()
                        }
                        lastChapterSegmentID = idx
                        draggingFraction = f
                        onScrubbingChanged?(f)
                    }
                    .onEnded { value in
                        let f = min(1, max(0, Double(value.location.x / width)))
                        withAnimation(YYMotion.quick) {
                            overshootX = 0
                            draggingFraction = nil
                        }
                        lastChapterSegmentID = nil
                        onScrubbingChanged?(nil)
                        onCommit(f)
                    }
            )
            #if os(macOS)
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    hoverFraction = min(1, max(0, Double(pt.x / width)))
                case .ended:
                    hoverFraction = nil
                }
            }
            #endif
        }
        .frame(height: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "全书阅读进度"))
        .accessibilityValue(String(localized: "\(Int((activeFraction * 100).rounded()))%"))
        .accessibilityAdjustableAction { dir in
            let delta = dir == .increment ? 0.05 : -0.05
            onCommit(min(1, max(0, fraction + delta)))
        }
    }
}

// MARK: - Minimal 3-Row Progress Jump Card (macOS Titlebar Popover & iOS Top Bar Drop Card)

/// Ultra-clean 3-row progress jump card:
/// 1) Chapter title + live estimated page & percentage (switches to live parse preview when typing)
/// 2) Segmented chapter progress bar
/// 3) `‹ 上一章` | `跳至 X 页 · Y%` (morphs in-place into borderless numeric input with 页/% toggle) | `下一章 ›`
struct ProgressJumpCard: View {
    let model: ReaderModel
    let paper: YYPaper
    let tint: YYTint
    var initialEditing: Bool = false
    let onDismiss: () -> Void

    @State private var scrubbingFraction: Double?
    @State private var editing: Bool
    @State private var inputText = ""
    @State private var unit: ProgressJumpUnit = .page
    @FocusState private var inputFocused: Bool

    init(model: ReaderModel, paper: YYPaper, tint: YYTint, initialEditing: Bool = false, onDismiss: @escaping () -> Void) {
        self.model = model
        self.paper = paper
        self.tint = tint
        self.initialEditing = initialEditing
        self.onDismiss = onDismiss
        _editing = State(initialValue: initialEditing)
    }

    private var accent: Color {
        paper.isEink ? paper.ink : (paper.isDark ? tint.paperAccentDark : tint.paperAccentLight)
    }

    private var displayFraction: Double {
        scrubbingFraction ?? model.bookFraction
    }

    private var totalPages: Int { model.totalEstimatedPages }

    private var displayPage: Int {
        if scrubbingFraction == nil, let p = model.bookPage {
            return min(totalPages, max(1, p))
        }
        return ReaderProgressNav.estimatedPage(at: displayFraction, totalPages: totalPages)
    }

    private var displayPercent: Int {
        Int((displayFraction * 100).rounded())
    }

    private var displayChapterTitle: String {
        if let f = scrubbingFraction, let ch = model.chapter(atFraction: f) {
            return ch.title
        }
        return model.chapterTitle ?? model.detail?.summary.title ?? ""
    }

    private var parsedInput: ProgressJumpResolution {
        ReaderProgressNav.parseJump(
            inputText,
            unit: unit,
            totalPages: totalPages,
            chapterCount: model.navigableChapters.count
        )
    }

    private var canSubmit: Bool {
        switch parsedInput {
        case .page, .percent, .chapter: true
        case .empty, .invalid: false
        }
    }

    private var headerTitle: String {
        guard editing else { return displayChapterTitle }
        switch parsedInput {
        case .page(_, let f), .percent(_, let f):
            return model.chapter(atFraction: f)?.title ?? displayChapterTitle
        case .chapter(let idx):
            return model.navigableChapters[safe: idx]?.title ?? displayChapterTitle
        case .empty, .invalid:
            return displayChapterTitle
        }
    }

    private var headerStat: String {
        guard editing else {
            return String(localized: "第 \(displayPage) / \(totalPages) 页 · \(displayPercent)%")
        }
        switch parsedInput {
        case .page(let p, let f):
            return String(localized: "→ 第 \(p) 页 · \(Int((f * 100).rounded()))%")
        case .percent(let pct, let f):
            let p = ReaderProgressNav.estimatedPage(at: f, totalPages: totalPages)
            return String(localized: "→ \(pct)% · 约 \(p) 页")
        case .chapter(let idx):
            let ch = model.navigableChapters[safe: idx]
            let f = ch.map { model.fraction(section: $0.item.section, sentence: Int($0.item.sentence ?? 0)) } ?? 0
            let p = ReaderProgressNav.estimatedPage(at: f, totalPages: totalPages)
            return String(localized: "→ 第 \(p) 页 · \(Int((f * 100).rounded()))%")
        case .empty:
            return String(localized: "第 \(displayPage) / \(totalPages) 页 · \(displayPercent)%")
        case .invalid(let err):
            switch err {
            case .pageOutOfRange(let maxP): return String(localized: "估算共 \(maxP) 页")
            case .percentOutOfRange: return String(localized: "请输入 0–100%")
            case .chapterOutOfRange(let maxC): return String(localized: "共 \(maxC) 章")
            case .invalidFormat: return String(localized: "输入页码或 %")
            }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            // Row 1: Chapter title + live page/percent readout (or parse preview)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(headerTitle)
                    .font(.yy(size: 13, weight: .semibold))
                    .foregroundStyle(paper.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(headerStat)
                    .font(.yy(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .contentTransition(.numericText(value: Double(displayPercent)))
            }

            // Row 2: Segmented chapter progress bar
            SegmentedBookProgressBar(
                segments: model.progressSegments,
                fraction: model.bookFraction,
                originFraction: model.returnOriginFraction,
                accent: accent,
                trackColor: paper.ink.opacity(paper.isDark ? 0.14 : 0.11),
                surfaceColor: paper.bg,
                previewText: { f in
                    let title = model.chapter(atFraction: f)?.title ?? ""
                    let p = ReaderProgressNav.estimatedPage(at: f, totalPages: totalPages)
                    return (title, String(localized: "\(p) 页 · \(Int((f * 100).rounded()))%"))
                },
                showPreviewPill: false,
                onScrubbingChanged: { f in
                    if f != nil, editing {
                        editing = false
                        inputFocused = false
                    }
                    scrubbingFraction = f
                },
                onCommit: { f in
                    scrubbingFraction = nil
                    model.seek(toFraction: f)
                }
            )

            // Row 3: Serene action bar morphing in-place between Nav and Inline Jump Input
            ZStack {
                if editing {
                    editRow
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                } else {
                    navRow
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .frame(height: 34)
            .animation(YYMotion.quick, value: editing)
        }
        .padding(.horizontal, 15)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .yyGlass(
            RoundedRectangle(cornerRadius: 20, style: .continuous),
            fill: paper.glass,
            line: paper.line,
            shadow: paper.isDark ? 0.48 : 0.14,
            radius: 20,
            y: 8,
            liquid: !paper.isEink
        )
        .onAppear {
            if editing {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    inputFocused = true
                }
            }
        }
    }

    private var navRow: some View {
        HStack(spacing: 8) {
            Button {
                model.stepNavigableChapter(forward: false)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.yy(size: 10.5, weight: .semibold))
                    Text("上一章")
                        .font(.yy(size: 12, weight: .medium))
                }
                .foregroundStyle(paper.ink2)
                .padding(.horizontal, 9)
                .frame(height: 32)
                .contentShape(.rect(cornerRadius: 10))
            }
            .buttonStyle(YYPressStyle(scale: 0.95))

            Button {
                inputText = ""
                withAnimation(YYMotion.quick) { editing = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    inputFocused = true
                }
            } label: {
                HStack(spacing: 5) {
                    Text("跳至")
                        .font(.yy(size: 11))
                        .foregroundStyle(paper.ink2)
                    Text("\(displayPage) 页 · \(displayPercent)%")
                        .font(.yy(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .contentTransition(.numericText(value: Double(displayPage)))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(paper.ink.opacity(paper.isDark ? 0.08 : 0.05), in: Capsule())
                .overlay(Capsule().strokeBorder(paper.ink.opacity(paper.isDark ? 0.10 : 0.07), lineWidth: 0.5))
            }
            .buttonStyle(YYPressStyle(scale: 0.97))

            Button {
                model.stepNavigableChapter(forward: true)
            } label: {
                HStack(spacing: 3) {
                    Text("下一章")
                        .font(.yy(size: 12, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(paper.ink2)
                .padding(.horizontal, 9)
                .frame(height: 32)
                .contentShape(.rect(cornerRadius: 10))
            }
            .buttonStyle(YYPressStyle(scale: 0.95))
        }
    }

    private var editRow: some View {
        HStack(spacing: 5) {
            TextField(
                unit == .page ? String(localized: "输入 1–\(totalPages) 页") : String(localized: "输入 0–100%"),
                text: $inputText
            )
            .textFieldStyle(.plain)
            .font(.yy(size: 12.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(paper.ink)
            .focused($inputFocused)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .onSubmit { submitJump() }
            .onKeyPress(.escape) {
                cancelEdit()
                return .handled
            }

            HStack(spacing: 2) {
                unitChip(String(localized: "页"), target: .page)
                unitChip("%", target: .percent)
            }
            .padding(2)
            .background(paper.ink.opacity(paper.isDark ? 0.09 : 0.06), in: Capsule())

            Button(action: submitJump) {
                Image(systemName: "arrow.right")
                    .font(.yy(size: 11, weight: .bold))
                    .foregroundStyle(paper.onMain)
                    .frame(width: 26, height: 26)
                    .background(accent, in: Circle())
                    .opacity(canSubmit ? 1 : 0.30)
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .disabled(!canSubmit)
            .accessibilityLabel(String(localized: "前往"))

            Button(action: cancelEdit) {
                Image(systemName: "xmark")
                    .font(.yy(size: 10, weight: .semibold))
                    .foregroundStyle(paper.ink2)
                    .frame(width: 24, height: 24)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "取消"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: 34)
        .background(paper.ink.opacity(paper.isDark ? 0.08 : 0.05), in: Capsule())
        .overlay(Capsule().strokeBorder(accent.opacity(0.45), lineWidth: 1))
    }

    private func unitChip(_ label: String, target: ProgressJumpUnit) -> some View {
        let on = unit == target
        return Button {
            unit = target
        } label: {
            Text(label)
                .font(.yy(size: 11, weight: on ? .semibold : .medium))
                .foregroundStyle(on ? paper.ink : paper.ink2)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(on ? paper.glass : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func submitJump() {
        guard canSubmit else { return }
        let res = parsedInput
        inputFocused = false
        editing = false
        inputText = ""
        model.applyJump(res)
        onDismiss()
    }

    private func cancelEdit() {
        inputFocused = false
        inputText = ""
        withAnimation(YYMotion.quick) { editing = false }
    }
}

// MARK: - Scrolled-Mode Right-Edge Pure Native Interactive Scrollbar (Option 3)

/// Pure native interactive right-edge hairline scrubber shown ONLY in scrolled reading mode.
/// Idle: hidden; Scrolling: 3pt subtle bar; Hover (macOS): 5.5pt; Dragging: 8pt warm accent bar +
/// spring-coupled floating chapter/page capsule beside the bar. Zero protruding handles or wires.
struct ScrolledEdgeScrubber: View {
    let model: ReaderModel
    let paper: YYPaper
    let tint: YYTint
    var topInset: CGFloat = 18
    var bottomInset: CGFloat = 86

    @State private var awake = false
    @State private var hovered = false
    @State private var draggingFraction: Double?
    @State private var grabOffsetY: CGFloat = 0
    @State private var lastChapterID: Int?
    @State private var hideTask: Task<Void, Never>?

    private var accent: Color {
        paper.isEink ? paper.ink : (paper.isDark ? tint.paperAccentDark : tint.paperAccentLight)
    }

    private var isDragging: Bool { draggingFraction != nil }
    private var visibleFraction: Double { draggingFraction ?? model.bookFraction }

    private var barWidth: CGFloat {
        if isDragging { return 8 }
        if hovered { return 5.5 }
        return 3
    }

    private var barHeight: CGFloat {
        if isDragging { return 56 }
        if hovered { return 46 }
        return 42
    }

    private var barColor: Color {
        if isDragging { return accent }
        if hovered { return paper.ink.opacity(paper.isDark ? 0.42 : 0.36) }
        return paper.ink.opacity(paper.isDark ? 0.28 : 0.24)
    }

    private var showBar: Bool {
        isDragging || hovered || awake
    }

    var body: some View {
        GeometryReader { geo in
            let railTop = topInset + 24
            let railBottom = max(railTop + 80, geo.size.height - bottomInset - 24)
            let railHeight = max(80, railBottom - railTop)
            let thumbY = railTop + CGFloat(min(1, max(0, visibleFraction))) * railHeight
            let bubbleY = min(railBottom - 20, max(railTop + 20, thumbY))

            ZStack(alignment: .topTrailing) {
                // Spring-coupled floating chapter/page pill (visible ONLY while actively dragging)
                if let d = draggingFraction {
                    let chTitle = model.chapter(atFraction: d)?.title ?? model.detail?.summary.title ?? ""
                    let totalP = model.totalEstimatedPages
                    let pageNum = ReaderProgressNav.estimatedPage(at: d, totalPages: totalP)
                    let pct = Int((d * 100).rounded())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(chTitle)
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(paper.ink)
                            .lineLimit(1)
                        Text(String(localized: "约第 \(pageNum) 页 · \(pct)%"))
                            .font(.yy(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(accent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .frame(maxWidth: 210, alignment: .leading)
                    .yyGlass(
                        RoundedRectangle(cornerRadius: 14, style: .continuous),
                        fill: paper.glass,
                        line: paper.line,
                        shadow: paper.isDark ? 0.42 : 0.12,
                        radius: 14,
                        y: 4,
                        liquid: !paper.isEink
                    )
                    .padding(.trailing, 20)
                    .offset(y: max(railTop, bubbleY - 24))
                    .animation(YYMotion.reduce ? nil : .spring(duration: 0.18, bounce: 0), value: bubbleY)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
                }

                // Pure 3pt -> 8pt vertical hairline capsule with generous 34×64 invisible hit area
                Color.clear
                    .frame(width: 34, height: 64)
                    .overlay(alignment: .trailing) {
                        Capsule()
                            .fill(barColor)
                            .frame(width: barWidth, height: barHeight)
                            .padding(.trailing, 4)
                            .opacity(showBar ? 1 : 0)
                            .animation(
                                YYMotion.reduce ? .easeOut(duration: 0.16) : .spring(duration: 0.22, bounce: 0.14),
                                value: barWidth
                            )
                            .animation(.easeOut(duration: 0.24), value: showBar)
                    }
                    .contentShape(.rect)
                    .position(x: geo.size.width - 17, y: thumbY)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("yyEdgeScrubSpace"))
                            .onChanged { value in
                                if draggingFraction == nil {
                                    grabOffsetY = value.startLocation.y - thumbY
                                    lastChapterID = model.chapter(atFraction: model.bookFraction)?.id
                                    hideTask?.cancel()
                                }
                                let rawY = value.location.y - grabOffsetY - railTop
                                let f = min(1, max(0, Double(rawY / railHeight)))
                                if let chID = model.chapter(atFraction: f)?.id {
                                    if let prev = lastChapterID, prev != chID {
                                        ReaderProgressHaptics.chapterBoundary()
                                    }
                                    lastChapterID = chID
                                }
                                draggingFraction = f
                            }
                            .onEnded { value in
                                let rawY = value.location.y - grabOffsetY - railTop
                                let f = min(1, max(0, Double(rawY / railHeight)))
                                withAnimation(YYMotion.quick) {
                                    draggingFraction = nil
                                }
                                lastChapterID = nil
                                model.seek(toFraction: f)
                                wakeTemporarily()
                            }
                    )
                    #if os(macOS)
                    .onHover { over in
                        hovered = over
                        if over {
                            hideTask?.cancel()
                        } else if !isDragging {
                            wakeTemporarily(after: 1.4)
                        }
                    }
                    #endif
            }
            .coordinateSpace(name: "yyEdgeScrubSpace")
        }
        .onChange(of: model.bookFraction) { _, _ in
            guard !isDragging else { return }
            wakeTemporarily()
        }
        .onDisappear {
            hideTask?.cancel()
        }
    }

    private func wakeTemporarily(after seconds: Double = 1.8) {
        awake = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, !isDragging, !hovered else { return }
            awake = false
        }
    }
}

// MARK: - PDF Progress Jump Card (Identical 3-Row Card for Original PDF Mode)

/// Mirrors `ProgressJumpCard` for original PDF reading: chapter/title + page & percent readout,
/// segmented PDF outline scrubber, and prev/next step with inline page/% jump input.
struct PdfProgressJumpCard: View {
    let model: PdfModel
    let paper: YYPaper
    let tint: YYTint
    var initialEditing: Bool = false
    let onDismiss: () -> Void

    @State private var scrubbingFraction: Double?
    @State private var editing: Bool
    @State private var inputText = ""
    @State private var unit: ProgressJumpUnit = .page
    @FocusState private var inputFocused: Bool

    init(model: PdfModel, paper: YYPaper, tint: YYTint, initialEditing: Bool = false, onDismiss: @escaping () -> Void) {
        self.model = model
        self.paper = paper
        self.tint = tint
        self.initialEditing = initialEditing
        self.onDismiss = onDismiss
        _editing = State(initialValue: initialEditing)
    }

    private var accent: Color {
        paper.isEink ? paper.ink : (paper.isDark ? tint.paperAccentDark : tint.paperAccentLight)
    }

    private var displayFraction: Double {
        scrubbingFraction ?? model.bookFraction
    }

    private var totalPages: Int { max(1, model.pageCount) }

    private var displayPageIndex: Int {
        if let f = scrubbingFraction {
            return model.pageIndex(atFraction: f)
        }
        return min(totalPages - 1, max(0, model.page))
    }

    private var displayPercent: Int {
        Int((displayFraction * 100).rounded())
    }

    private var displayChapterTitle: String {
        if let f = scrubbingFraction, let ch = model.chapter(atFraction: f) {
            return ch.title
        }
        return model.chapter?.title ?? model.title
    }

    private var parsedInput: ProgressJumpResolution {
        ReaderProgressNav.parseJump(
            inputText,
            unit: unit,
            totalPages: totalPages,
            chapterCount: model.chapters.count
        )
    }

    private var canSubmit: Bool {
        switch parsedInput {
        case .page, .percent, .chapter: true
        case .empty, .invalid: false
        }
    }

    private var headerTitle: String {
        guard editing else { return displayChapterTitle }
        switch parsedInput {
        case .page(let p, _):
            return model.chapters.last(where: { $0.page <= max(0, p - 1) })?.title ?? displayChapterTitle
        case .percent(_, let f):
            return model.chapter(atFraction: f)?.title ?? displayChapterTitle
        case .chapter(let idx):
            return model.chapters.indices.contains(idx) ? model.chapters[idx].title : displayChapterTitle
        case .empty, .invalid:
            return displayChapterTitle
        }
    }

    private var headerStat: String {
        guard editing else {
            return String(localized: "第 \(model.label(of: displayPageIndex)) / \(totalPages) 页 · \(displayPercent)%")
        }
        switch parsedInput {
        case .page(let p, let f):
            return String(localized: "→ 第 \(p) 页 · \(Int((f * 100).rounded()))%")
        case .percent(let pct, let f):
            let p = model.pageIndex(atFraction: f) + 1
            return String(localized: "→ \(pct)% · 第 \(p) 页")
        case .chapter(let idx):
            let p = model.chapters.indices.contains(idx) ? model.chapters[idx].page : 0
            let pct = totalPages > 1 ? Int((Double(p) / Double(totalPages - 1) * 100).rounded()) : 0
            return String(localized: "→ 第 \(p + 1) 页 · \(pct)%")
        case .empty:
            return String(localized: "第 \(model.label(of: displayPageIndex)) / \(totalPages) 页 · \(displayPercent)%")
        case .invalid(let err):
            switch err {
            case .pageOutOfRange(let maxP): return String(localized: "共 \(maxP) 页")
            case .percentOutOfRange: return String(localized: "请输入 0–100%")
            case .chapterOutOfRange(let maxC): return String(localized: "共 \(maxC) 章")
            case .invalidFormat: return String(localized: "输入页码或 %")
            }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(headerTitle)
                    .font(.yy(size: 13, weight: .semibold))
                    .foregroundStyle(paper.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(headerStat)
                    .font(.yy(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .contentTransition(.numericText(value: Double(displayPercent)))
            }

            SegmentedBookProgressBar(
                segments: model.progressSegments,
                fraction: model.bookFraction,
                originFraction: nil,
                accent: accent,
                trackColor: paper.ink.opacity(paper.isDark ? 0.14 : 0.11),
                surfaceColor: paper.bg,
                previewText: { f in
                    let p = model.pageIndex(atFraction: f)
                    let title = model.chapter(atFraction: f)?.title ?? model.title
                    return (title, String(localized: "第 \(model.label(of: p)) 页 · \(Int((f * 100).rounded()))%"))
                },
                showPreviewPill: false,
                onScrubbingChanged: { f in
                    if f != nil, editing {
                        editing = false
                        inputFocused = false
                    }
                    scrubbingFraction = f
                },
                onCommit: { f in
                    scrubbingFraction = nil
                    model.seek(toFraction: f)
                }
            )

            ZStack {
                if editing {
                    editRow
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                } else {
                    navRow
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .frame(height: 34)
            .animation(YYMotion.quick, value: editing)
        }
        .padding(.horizontal, 15)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .yyGlass(
            RoundedRectangle(cornerRadius: 20, style: .continuous),
            fill: paper.glass,
            line: paper.line,
            shadow: paper.isDark ? 0.48 : 0.14,
            radius: 20,
            y: 8,
            liquid: !paper.isEink
        )
        .onAppear {
            if editing {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    inputFocused = true
                }
            }
        }
    }

    private var hasChapters: Bool { !model.chapters.isEmpty }

    private var navRow: some View {
        HStack(spacing: 8) {
            Button {
                model.stepChapter(forward: false)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.yy(size: 10.5, weight: .semibold))
                    Text(hasChapters ? String(localized: "上一章") : String(localized: "上一页"))
                        .font(.yy(size: 12, weight: .medium))
                }
                .foregroundStyle(paper.ink2)
                .padding(.horizontal, 9)
                .frame(height: 32)
                .contentShape(.rect(cornerRadius: 10))
            }
            .buttonStyle(YYPressStyle(scale: 0.95))

            Button {
                inputText = ""
                withAnimation(YYMotion.quick) { editing = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    inputFocused = true
                }
            } label: {
                HStack(spacing: 5) {
                    Text("跳至")
                        .font(.yy(size: 11))
                        .foregroundStyle(paper.ink2)
                    Text("\(displayPageIndex + 1) 页 · \(displayPercent)%")
                        .font(.yy(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .contentTransition(.numericText(value: Double(displayPageIndex + 1)))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(paper.ink.opacity(paper.isDark ? 0.08 : 0.05), in: Capsule())
                .overlay(Capsule().strokeBorder(paper.ink.opacity(paper.isDark ? 0.10 : 0.07), lineWidth: 0.5))
            }
            .buttonStyle(YYPressStyle(scale: 0.97))

            Button {
                model.stepChapter(forward: true)
            } label: {
                HStack(spacing: 3) {
                    Text(hasChapters ? String(localized: "下一章") : String(localized: "下一页"))
                        .font(.yy(size: 12, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(paper.ink2)
                .padding(.horizontal, 9)
                .frame(height: 32)
                .contentShape(.rect(cornerRadius: 10))
            }
            .buttonStyle(YYPressStyle(scale: 0.95))
        }
    }

    private var editRow: some View {
        HStack(spacing: 5) {
            TextField(
                unit == .page ? String(localized: "输入 1–\(totalPages) 页") : String(localized: "输入 0–100%"),
                text: $inputText
            )
            .textFieldStyle(.plain)
            .font(.yy(size: 12.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(paper.ink)
            .focused($inputFocused)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .onSubmit { submitJump() }
            .onKeyPress(.escape) {
                cancelEdit()
                return .handled
            }

            HStack(spacing: 2) {
                unitChip(String(localized: "页"), target: .page)
                unitChip("%", target: .percent)
            }
            .padding(2)
            .background(paper.ink.opacity(paper.isDark ? 0.09 : 0.06), in: Capsule())

            Button(action: submitJump) {
                Image(systemName: "arrow.right")
                    .font(.yy(size: 11, weight: .bold))
                    .foregroundStyle(paper.onMain)
                    .frame(width: 26, height: 26)
                    .background(accent, in: Circle())
                    .opacity(canSubmit ? 1 : 0.30)
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .disabled(!canSubmit)
            .accessibilityLabel(String(localized: "前往"))

            Button(action: cancelEdit) {
                Image(systemName: "xmark")
                    .font(.yy(size: 10, weight: .semibold))
                    .foregroundStyle(paper.ink2)
                    .frame(width: 24, height: 24)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "取消"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: 34)
        .background(paper.ink.opacity(paper.isDark ? 0.08 : 0.05), in: Capsule())
        .overlay(Capsule().strokeBorder(accent.opacity(0.45), lineWidth: 1))
    }

    private func unitChip(_ label: String, target: ProgressJumpUnit) -> some View {
        let on = unit == target
        return Button {
            unit = target
        } label: {
            Text(label)
                .font(.yy(size: 11, weight: on ? .semibold : .medium))
                .foregroundStyle(on ? paper.ink : paper.ink2)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(on ? paper.glass : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func submitJump() {
        guard canSubmit else { return }
        let res = parsedInput
        inputFocused = false
        editing = false
        inputText = ""
        model.applyJump(res)
        onDismiss()
    }

    private func cancelEdit() {
        inputFocused = false
        inputText = ""
        withAnimation(YYMotion.quick) { editing = false }
    }
}
