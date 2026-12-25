import SwiftUI
import YuyueCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Top & Bottom Safe-Zone Feather Masks

/// Paper-matched safe-zone mask at top and bottom of the reading canvas so scrolled text
/// softens cleanly before the macOS titlebar or quiet status footer instead of colliding with chrome.
struct MediaEdgeFeatherMasks: View {
    let paper: YYPaper
    var solidTopHeight: CGFloat = 0
    var topHeight: CGFloat = 24
    var bottomHeight: CGFloat = 76

    var body: some View {
        VStack(spacing: 0) {
            if solidTopHeight > 0 {
                paper.bg
                    .frame(height: solidTopHeight)
            }
            LinearGradient(
                colors: [paper.bg, paper.bg.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: topHeight)

            Spacer(minLength: 0)

            LinearGradient(
                colors: [paper.bg.opacity(0), paper.bg.opacity(0.92), paper.bg],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: bottomHeight)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Craft Detail ①: Magnetic Vertical Acoustic Margin Rail (左缘磁吸声轨脊)

/// Whisper-thin vertical hairline along the quiet left margin at rest, carrying live playback
/// position and warm amber highlight ticks. Hovering or dragging expands it into tactile
/// micro-waveform bars with a floating frosted peek card (`mm:ss · section · snippet`).
struct MediaAcousticMarginRail: View {
    let paper: YYPaper
    let tint: YYTint
    let lines: [MediaReaderLine]
    let activeIndex: Int?
    let highlightIndices: [Int]
    let onSeekLine: (Int) -> Void

    @State private var hovering = false
    @State private var dragging = false
    @State private var pointerRatio: CGFloat?

    private var accent: Color {
        paper.isEink ? paper.ink : (paper.isDark ? tint.paperAccentDark : tint.paperAccentLight)
    }

    private var activeRatio: CGFloat {
        guard !lines.isEmpty, let idx = activeIndex else { return 0 }
        return CGFloat(min(lines.count - 1, max(0, idx))) / CGFloat(max(1, lines.count - 1))
    }

    private var previewIndex: Int? {
        guard let r = pointerRatio, !lines.isEmpty else { return nil }
        return min(lines.count - 1, max(0, Int((r * CGFloat(lines.count - 1)).rounded())))
    }

    private var isExpanded: Bool { hovering || dragging }

    var body: some View {
        GeometryReader { geo in
            let height = max(120, geo.size.height)
            ZStack(alignment: .topLeading) {
                // Interactive slim silk-thread rail strip (whisper-thin 1pt at rest, expands on hover)
                ZStack(alignment: .top) {
                    Capsule()
                        .fill(isExpanded ? paper.ink.opacity(paper.isDark ? 0.08 : 0.045) : paper.line.opacity(0.7))
                        .overlay(
                            Capsule()
                                .strokeBorder(isExpanded ? paper.line : .clear, lineWidth: 0.5)
                        )
                        .frame(width: isExpanded ? 14 : 1)

                    // Progress fill along the silk thread
                    VStack(spacing: 0) {
                        Capsule()
                            .fill(accent.opacity(isExpanded ? 0.35 : 0.45))
                            .frame(width: isExpanded ? 14 : 1, height: max(4, height * activeRatio))
                        Spacer(minLength: 0)
                    }

                    // Micro-waveform energy ticks revealed on hover/drag
                    if isExpanded {
                        VStack(spacing: 0) {
                            ForEach(0..<34, id: \.self) { i in
                                let seed = sin(Double(i) * 1.7 + Double(lines.count) * 0.13) * 0.5 + 0.5
                                let w = CGFloat(3.0 + seed * 6.5)
                                let passed = CGFloat(i) / 33.0 <= activeRatio
                                Capsule()
                                    .fill(passed ? accent.opacity(0.85) : paper.ink2.opacity(0.35))
                                    .frame(width: w, height: 1.5)
                                if i < 33 { Spacer(minLength: 0) }
                            }
                        }
                        .padding(.vertical, 8)
                        .transition(.opacity)
                    }

                    // Warm amber highlight ticks
                    ForEach(Array(Set(highlightIndices)).sorted(), id: \.self) { idx in
                        if lines.indices.contains(idx) {
                            let ratio = CGFloat(idx) / CGFloat(max(1, lines.count - 1))
                            Capsule()
                                .fill(Color(hex: "#C98A2E"))
                                .frame(width: isExpanded ? 9 : 4.5, height: 2)
                                .offset(y: max(4, min(height - 6, height * ratio - 1)))
                        }
                    }

                    // Luminous 2pt silk filament at rest, tactile bead when expanded
                    if isExpanded {
                        Circle()
                            .fill(accent)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(paper.bg, lineWidth: 1.5))
                            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                            .offset(y: max(0, min(height - 9, height * activeRatio - 4.5)))
                    } else {
                        Capsule()
                            .fill(accent.opacity(0.92))
                            .frame(width: 2, height: 18)
                            .shadow(color: accent.opacity(0.28), radius: 3)
                            .offset(y: max(0, min(height - 18, height * activeRatio - 9)))
                    }
                }
                .frame(width: 28, height: height)
                .contentShape(Rectangle())
                #if os(macOS)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        if !hovering { withAnimation(YYMotion.quick) { hovering = true } }
                        pointerRatio = min(1, max(0, loc.y / height))
                    case .ended:
                        if !dragging {
                            withAnimation(YYMotion.quick) {
                                hovering = false
                                pointerRatio = nil
                            }
                        }
                    }
                }
                #endif
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !dragging { withAnimation(YYMotion.quick) { dragging = true } }
                            let r = min(1, max(0, value.location.y / height))
                            pointerRatio = r
                        }
                        .onEnded { value in
                            let r = min(1, max(0, value.location.y / height))
                            if !lines.isEmpty {
                                let idx = min(lines.count - 1, max(0, Int((r * CGFloat(lines.count - 1)).rounded())))
                                onSeekLine(idx)
                            }
                            withAnimation(YYMotion.quick) {
                                dragging = false
                                if !hovering { pointerRatio = nil }
                            }
                        }
                )

                // Floating frosted peek card anchored beside cursor
                if isExpanded, let idx = previewIndex, lines.indices.contains(idx) {
                    let line = lines[idx]
                    let yPos = max(34, min(height - 34, height * (pointerRatio ?? activeRatio)))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(MediaReaderHTMLBuilder.formatClock(line.startSec))
                                .font(.yy(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(accent)
                            if let sp = line.speaker ?? line.sectionTitle, !sp.isEmpty {
                                Text(sp)
                                    .font(.yy(size: 10.5))
                                    .foregroundStyle(paper.ink2)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Text("\(idx + 1)/\(lines.count)")
                                .font(.yy(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(paper.ink2.opacity(0.7))
                        }
                        Text(line.text)
                            .font(.yy(size: 12))
                            .foregroundStyle(paper.ink)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .frame(width: 236, alignment: .leading)
                    .background(paper.glass, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(paper.line, lineWidth: 0.75))
                    .shadow(color: .black.opacity(paper.isDark ? 0.35 : 0.12), radius: 14, y: 5)
                    .offset(x: 34, y: yPos - 30)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
                }
            }
        }
        .frame(width: 28)
        .animation(YYMotion.quick, value: isExpanded)
    }
}

// MARK: - Craft Detail ②: Elastic "Return to Voice" Pill (脱轨磁吸回声条)

/// Appears gracefully at the top (`↑`) or bottom (`↓`) safe edge whenever the user scrolls away
/// during active playback, so auto-scroll never fights manual reading. One tap springs back.
struct MediaVoiceReturnPill: View {
    let paper: YYPaper
    let tint: YYTint
    let direction: MediaReaderController.DetachDirection
    let timeText: String
    let snippet: String
    let isPlaying: Bool
    let onReturn: () -> Void

    private var accent: Color {
        paper.isEink ? paper.ink : (paper.isDark ? Color(hex: "#7FD0B5") : Color(hex: "#246858"))
    }

    var body: some View {
        Button(action: onReturn) {
            HStack(spacing: 7) {
                Image(systemName: direction == .above ? "arrow.up" : "arrow.down")
                    .font(.yy(size: 10.5, weight: .semibold))
                    .foregroundStyle(accent)

                Text(timeText)
                    .font(.yy(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(paper.ink2)

                Text("回到声音")
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(paper.glass, in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    paper.isEink ? paper.ink : accent.opacity(paper.isDark ? 0.34 : 0.28),
                    lineWidth: 0.6
                )
            )
            .shadow(color: .black.opacity(paper.isDark ? 0.30 : 0.08), radius: 10, y: 3)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rex-Style Weightless Floating Search Bar (`⌘F`)

struct MediaFloatingSearchBar: View {
    let paper: YYPaper
    let tint: YYTint
    @Bindable var controller: MediaReaderController
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t3)
                TextField(
                    String(localized: "搜索文稿关键词，回车跳播…"),
                    text: Binding(
                        get: { controller.searchQuery },
                        set: { controller.setSearchQuery($0) }
                    )
                )
                .textFieldStyle(.plain)
                .font(.yy(size: 12.5))
                .foregroundStyle(YYColor.t1)
                .focused($focused)
                .onSubmit { controller.stepSearchHit(forward: true) }

                if !controller.searchQuery.isEmpty {
                    let countLabel = controller.searchHits.isEmpty
                        ? "0"
                        : "\((controller.activeHitIndex ?? 0) + 1)/\(controller.searchHits.count)"
                    Text(countLabel)
                        .font(.yy(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)

                    Button { controller.stepSearchHit(forward: false) } label: {
                        Image(systemName: "chevron.up").font(.yy(size: 11, weight: .semibold)).foregroundStyle(YYColor.t2)
                    }
                    .buttonStyle(.plain)

                    Button { controller.stepSearchHit(forward: true) } label: {
                        Image(systemName: "chevron.down").font(.yy(size: 11, weight: .semibold)).foregroundStyle(YYColor.t2)
                    }
                    .buttonStyle(.plain)
                }

                Button { controller.closeSearch() } label: {
                    Image(systemName: "xmark")
                        .font(.yy(size: 11, weight: .semibold))
                        .foregroundStyle(YYColor.t2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            if !controller.searchQuery.isEmpty {
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                if controller.searchHits.isEmpty {
                    Text("本章/本集未找到匹配内容")
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t3)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(controller.searchHits.prefix(60).enumerated()), id: \.element.id) { i, hit in
                                let active = controller.activeHitIndex == i
                                Button { controller.selectSearchHit(i, seekAudio: true) } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(MediaReaderHTMLBuilder.formatClock(hit.startSec))
                                            .font(.yy(size: 11, weight: .medium))
                                            .monospacedDigit()
                                            .foregroundStyle(tint.accent)
                                            .frame(width: 42, alignment: .leading)
                                        Text(highlightedSnippet(hit))
                                            .font(YYUI.serif(12.5))
                                            .foregroundStyle(YYColor.t1)
                                            .lineLimit(2)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(active ? tint.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 220)
                }
            }
        }
        .frame(width: 326)
        .yyFloatCard(.rect(cornerRadius: YYRadius.block), shadow: scheme == .dark ? YYShadow.floatDark : YYShadow.floatLight)
        .onAppear { focused = true }
    }

    private func highlightedSnippet(_ hit: MediaReaderSearchHit) -> AttributedString {
        var out = AttributedString(hit.snippet)
        let q = hit.matched
        if !q.isEmpty, let r = out.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            out[r].foregroundColor = tint.accent
            out[r].font = YYUI.serif(12.5, .bold)
        }
        return out
    }
}

// MARK: - Unified Audio-Bound Notes & Vocab Split Pane (`笔记`)

struct MediaNotesPanel: View {
    enum Filter: String, CaseIterable {
        case all, highlights, thoughts, vocab

        var label: String {
            switch self {
            case .all: String(localized: "全部")
            case .highlights: String(localized: "划线")
            case .thoughts: String(localized: "想法")
            case .vocab: String(localized: "生词")
            }
        }
    }

    let paper: YYPaper
    let tint: YYTint
    let marks: [MediaReaderMark]
    let vocabWords: [VocabWord]
    var embedded: Bool = false
    let onJumpMark: (MediaReaderMark) -> Void
    var onEditNote: ((MediaReaderMark) -> Void)? = nil
    var onShareMark: ((MediaReaderMark) -> Void)? = nil
    var onExportNotes: (() -> Void)? = nil
    let onDeleteMark: (MediaReaderMark) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var filter: Filter = .all

    private var filteredMarks: [MediaReaderMark] {
        switch filter {
        case .all, .highlights: marks
        case .thoughts: marks.filter { !($0.note ?? "").isEmpty }
        case .vocab: []
        }
    }

    var body: some View {
        let tabs: [(Filter, String)] = Filter.allCases.map { ($0, $0.label) }
        let content = VStack(spacing: 0) {
            if !embedded {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("笔记")
                            .font(.yy(size: 13.5, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                        Text("\(marks.count) 条划线 · \(vocabWords.count) 个生词")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                    }
                    Spacer()
                    if let onExportNotes, !marks.isEmpty {
                        Button(action: onExportNotes) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.yy(size: 10.5, weight: .semibold))
                                .foregroundStyle(YYColor.t2)
                                .frame(width: 24, height: 24)
                                .background(YYColor.inset, in: .circle)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.92))
                        .help(String(localized: "导出 Markdown 笔记"))
                    }
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 24, height: 24)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .help(String(localized: "收起面板 Esc"))
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }

            YYSegments(items: tabs, selection: $filter, small: true)
                .padding(.horizontal, 12)
                .padding(.top, embedded ? 10 : 0)
                .padding(.bottom, 9)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if filter != .vocab {
                        if filteredMarks.isEmpty {
                            Text("在正文拖选任意文字即可划线，每条划线都会自动绑定对应原声时间戳。")
                                .font(.yy(size: 12))
                                .foregroundStyle(YYColor.t3)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 32)
                                .frame(maxWidth: .infinity)
                        } else {
                            ForEach(filteredMarks) { mark in
                                markRowView(mark)
                            }
                        }
                    }

                    if filter == .all || filter == .vocab {
                        if !vocabWords.isEmpty {
                            if filter == .all {
                                Text("生词本")
                                    .font(.yy(size: 11, weight: .semibold))
                                    .foregroundStyle(YYColor.t3)
                                    .padding(.top, 4)
                            }
                            ForEach(vocabWords, id: \.word) { w in
                                vocabRowView(w)
                            }
                        } else if filter == .vocab {
                            Text("点正文里任意词即可查词并收进生词本。")
                                .font(.yy(size: 12))
                                .foregroundStyle(YYColor.t3)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 32)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(12)
            }
            .scrollIndicators(.never)
        }
        if embedded {
            content
        } else {
            content
                .yyFloatCard(.rect(cornerRadius: YYRadius.card), shadow: scheme == .dark ? YYShadow.floatDark : YYShadow.floatLight)
        }
    }

    private func markRowView(_ mark: MediaReaderMark) -> some View {
        let accent = ReaderMediaPalette.accent(for: paper)
        let accentWash = ReaderMediaPalette.accentWash(for: paper)
        let highlightBg: Color = mark.style.fills ? mark.style.fill.opacity(0.6) : .clear
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let sec = mark.startSec {
                    Button { onJumpMark(mark) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill").font(.yy(size: 9))
                            Text(MediaReaderHTMLBuilder.formatClock(sec))
                                .font(.yy(size: 11, weight: .semibold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accentWash, in: Capsule())
                    }
                    .buttonStyle(YYPressStyle(scale: 0.95))
                }
                Spacer()
                if let onEditNote {
                    Button { onEditNote(mark) } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t3)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "编辑想法"))
                }
                if let onShareMark {
                    Button { onShareMark(mark) } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t3)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "分享金句卡片"))
                }
                Button { onDeleteMark(mark) } label: {
                    Image(systemName: "trash")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                }
                .buttonStyle(.plain)
                .help(String(localized: "删除划线"))
            }

            Text(mark.text)
                .font(.yy(size: 12.5))
                .foregroundStyle(YYColor.t1)
                .lineSpacing(3)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(highlightBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .onTapGesture { onJumpMark(mark) }

            if let note = mark.note, !note.isEmpty {
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                Text(note)
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t2)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YYColor.bg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
    }

    private func vocabRowView(_ w: VocabWord) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(w.word)
                .font(.yy(size: 13, weight: .semibold))
                .foregroundStyle(YYColor.t1)
            if let m = w.meaning, !m.isEmpty {
                Text(m)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t2)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YYColor.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
    }
}

// MARK: - Craft Detail ⑥: Upgraded `BookRecord`-Style Quick-TOC Popover (Shared Across E-book, Audiobook, Podcast)

struct QuickTocRow: Identifiable, Equatable {
    let id: Int
    let number: Int
    let badge: String
    let title: String
    let subtitle: String?
    let statusTag: String?
    let progress: Double // 0...1
    let depth: Int
    let isCurrent: Bool
    let isPast: Bool
}

/// Anchored Quick-TOC popover matching `BookRecord.swift`'s rich TOC card:
/// header (`目录 · 书名 · 共 N 章` + `右侧固定`), instant live search (`第几章，或章名里的字`),
/// range jump pills for long books, 2-line rows with hairline progress bar, and footer
/// (`读过/听过 X / N` + `➤ 读到/听到的地方`).
struct ReaderQuickTocPopover: View {
    let title: String
    let unitLabel: String
    let progressSummary: String
    let locateLabel: String
    let rows: [QuickTocRow]
    let tint: YYTint
    var onPinRight: (() -> Void)? = nil
    let onSelect: (QuickTocRow) -> Void

    @State private var query = ""
    @FocusState private var searching: Bool

    private var shown: [QuickTocRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { row in
            row.title.lowercased().contains(q)
                || row.badge.lowercased().contains(q)
                || String(row.number) == q
        }
    }

    private var currentRow: QuickTocRow? {
        rows.first(where: \.isCurrent)
    }

    private var ranges: [Range<Int>] {
        guard rows.count > 16 else { return [] }
        let step = rows.count > 120 ? 50 : (rows.count > 48 ? 20 : 10)
        var out: [Range<Int>] = []
        var i = 0
        while i < rows.count {
            out.append(i ..< min(rows.count, i + step))
            i += step
        }
        return out
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("目录")
                        .font(.yy(size: 14, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    if !title.isEmpty {
                        Text(title)
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("共 \(rows.count) \(unitLabel)")
                        .font(.yy(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                    if let onPinRight {
                        Button(action: onPinRight) {
                            HStack(spacing: 3) {
                                Text("右侧固定")
                                Image(systemName: "sidebar.right").font(.yy(size: 10))
                            }
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 13)
                .padding(.bottom, 9)

                // Live search box
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                    TextField(String(localized: "第几章，或章名里的字"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.yy(size: 12.5))
                        .focused($searching)
                        .onSubmit {
                            if let first = shown.first { onSelect(first) }
                        }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.yy(size: 12))
                                .foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.bottom, ranges.isEmpty ? 9 : 6)

                // Range pills for long books
                if query.isEmpty && !ranges.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 3) {
                            ForEach(ranges, id: \.lowerBound) { r in
                                let here = currentRow.map { r.contains($0.number - 1) } ?? false
                                Button {
                                    withAnimation(.smooth(duration: 0.24)) {
                                        proxy.scrollTo(rows[r.lowerBound].id, anchor: .top)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        if here { Circle().fill(tint.accent).frame(width: 5, height: 5) }
                                        Text("\(rows[r.lowerBound].number)–\(rows[r.upperBound - 1].number)")
                                    }
                                    .font(.yy(size: 11).monospacedDigit())
                                    .foregroundStyle(here ? tint.accent : YYColor.t2)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                                    .background(here ? tint.accentSoft : .clear, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .scrollIndicators(.never)
                    .padding(.bottom, 7)
                }

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                if shown.isEmpty {
                    Text(rows.isEmpty ? String(localized: "暂无目录") : String(localized: "没有找到匹配的章节"))
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t3)
                        .frame(maxWidth: .infinity, minHeight: 96)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(shown) { row in
                                tocRowView(row)
                                    .id(row.id)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .scrollIndicators(.never)
                    .frame(maxHeight: 332)
                    .onAppear {
                        if let currentRow {
                            proxy.scrollTo(currentRow.id, anchor: .center)
                        }
                    }
                }

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                // Footer
                HStack(spacing: 6) {
                    Text(progressSummary)
                        .font(.yy(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                    Spacer()
                    if let currentRow {
                        Button {
                            query = ""
                            withAnimation(.smooth(duration: 0.25)) {
                                proxy.scrollTo(currentRow.id, anchor: .center)
                            }
                        } label: {
                            Label(locateLabel, systemImage: "location")
                                .font(.yy(size: 11.5, weight: .medium))
                                .foregroundStyle(tint.accent)
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .frame(height: 36)
            }
        }
        .frame(width: 336)
    }

    private func tocRowView(_ row: QuickTocRow) -> some View {
        let titleColor: Color = row.isCurrent ? YYColor.t1 : (row.isPast ? YYColor.t2 : YYColor.t1)
        let leadingPad: CGFloat = CGFloat(min(row.depth, 3)) * 12 + 9
        return Button { onSelect(row) } label: {
            HStack(alignment: .top, spacing: 8) {
                if !row.badge.isEmpty {
                    Text(row.badge)
                        .font(.yy(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(row.isCurrent ? tint.accent : YYColor.t3)
                        .frame(minWidth: 42, alignment: .leading)
                        .padding(.top, 1)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(row.title)
                            .font(.yy(size: 12.5, weight: row.isCurrent ? .semibold : .regular))
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let tag = row.statusTag, !tag.isEmpty {
                            Text(tag)
                                .font(.yy(size: 10.5, weight: row.isCurrent ? .medium : .regular))
                                .foregroundStyle(row.isCurrent ? tint.accent : YYColor.t3)
                        }
                    }
                    if let sub = row.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.yy(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    if row.progress > 0.005 {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(YYColor.line)
                                Capsule()
                                    .fill(tint.accent)
                                    .frame(width: g.size.width * min(1, max(0, row.progress)))
                            }
                        }
                        .frame(height: 2.5)
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.leading, leadingPad)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .background(row.isCurrent ? YYColor.inset : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
