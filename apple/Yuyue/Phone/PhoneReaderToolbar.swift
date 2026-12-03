import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Every reader tool that can be placed onto the mobile reader's top bar or detached bottom thumb orb.
/// Shares canonical raw IDs and normalization rules with Android (`ReaderToolbar.kt`).
enum ReaderTool: String, CaseIterable, Identifiable, Hashable, Sendable {
    case search
    case bookmark
    case companion
    case notes
    case translate
    case daynight
    case immersive
    case eyecare

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: String(localized: "搜索")
        case .bookmark: String(localized: "书签")
        case .companion: String(localized: "AI 书伴")
        case .notes: String(localized: "本书笔记")
        case .translate: String(localized: "双语译文")
        case .daynight: String(localized: "日夜切换")
        case .immersive: String(localized: "沉浸阅读")
        case .eyecare: String(localized: "护眼柔光")
        }
    }

    /// Short 2-character label for the compact bottom thumb orb and summary text.
    var shortTitle: String {
        switch self {
        case .search: String(localized: "搜索")
        case .bookmark: String(localized: "书签")
        case .companion: String(localized: "书伴")
        case .notes: String(localized: "笔记")
        case .translate: String(localized: "译文")
        case .daynight: String(localized: "日夜")
        case .immersive: String(localized: "沉浸")
        case .eyecare: String(localized: "护眼")
        }
    }

    var subtitle: String {
        switch self {
        case .search: String(localized: "书内全文检索")
        case .bookmark: String(localized: "收藏或移除当前页")
        case .companion: String(localized: "随时提问 · 总结与追问")
        case .notes: String(localized: "查看划线与想法")
        case .translate: String(localized: "原文 / 双语对照切换")
        case .daynight: String(localized: "一键切换日间 / 夜间")
        case .immersive: String(localized: "隐藏栏位专注阅读")
        case .eyecare: String(localized: "暖色滤蓝光开关")
        }
    }

    var sfSymbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .bookmark: "bookmark"
        case .companion: "sparkle"
        case .notes: "doc.text"
        case .translate: "translate"
        case .daynight: "moon"
        case .immersive: "viewfinder"
        case .eyecare: "eye"
        }
    }

    /// Whether this tool is applicable for the active book format and display mode.
    func isAvailable(isPdf: Bool, isPodcast: Bool, eink: Bool) -> Bool {
        switch self {
        case .companion: !isPdf
        case .translate: !isPdf && !isPodcast
        case .daynight, .eyecare: !eink
        case .search, .bookmark, .notes, .immersive: true
        }
    }
}

/// Which side of the bottom capsule the optional one-handed quick thumb orb docks to.
enum ThumbSide: String, CaseIterable, Identifiable, Hashable, Sendable {
    case left
    case right

    var id: String { rawValue }

    var title: String {
        switch self {
        case .left: String(localized: "左手侧")
        case .right: String(localized: "右手侧")
        }
    }

    static func of(_ raw: String?) -> ThumbSide {
        raw?.trimmingCharacters(in: .whitespacesAndNewlines) == Self.left.rawValue ? .left : .right
    }
}

/// Immutable snapshot of the mobile reader's customizable chrome:
/// - `top`: 0..3 tools shown to the left of the pinned `···` button.
/// - `thumb`: optional single one-handed shortcut orb docked beside the bottom capsule.
/// - `thumbSide`: physical left or right side of the bottom capsule for `thumb`.
///
/// Strict mutual exclusion invariant: `thumb` never appears in `top`.
struct ReaderToolbarConfig: Equatable, Sendable {
    let top: [ReaderTool]
    let thumb: ReaderTool?
    let thumbSide: ThumbSide

    init(
        top: [ReaderTool] = ReaderToolbarPrefs.defaultTop,
        thumb: ReaderTool? = nil,
        thumbSide: ThumbSide = .right
    ) {
        self.top = top
        self.thumb = thumb
        self.thumbSide = thumbSide
    }
}

/// Persistence, normalization, mutual exclusion, and mutation helpers for `ReaderToolbarConfig`.
enum ReaderToolbarPrefs {
    static let topKey = "reader.toolbar.top"
    static let thumbKey = "reader.toolbar.thumb"
    static let thumbSideKey = "reader.toolbar.thumbSide"
    static let maxTop = 3

    static let defaultTop: [ReaderTool] = [.search, .bookmark]
    static let defaultTopRaw = serializeTop(defaultTop)
    static let defaultThumbRaw = ""
    static let defaultThumbSide: ThumbSide = .right
    static let defaultThumbSideRaw = defaultThumbSide.rawValue
    static let defaultConfig = ReaderToolbarConfig(top: defaultTop, thumb: nil, thumbSide: defaultThumbSide)

    static func serializeTop(_ tools: [ReaderTool]) -> String {
        tools.map(\.rawValue).joined(separator: ",")
    }

    static func serializeThumb(_ tool: ReaderTool?) -> String {
        tool?.rawValue ?? ""
    }

    /// Parses top bar tools:
    /// - `nil` -> `defaultTop`
    /// - empty/blank string -> empty array (user intentionally removed every top shortcut; `···` stays pinned)
    /// - non-blank string with only unknown tokens -> fallback to `defaultTop`
    /// - deduplicated and clamped to `maxTop`
    static func parseTop(_ raw: String?) -> [ReaderTool] {
        guard let raw else { return defaultTop }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        var seen = Set<ReaderTool>()
        var result: [ReaderTool] = []
        for token in trimmed.split(separator: ",") {
            let name = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if let tool = ReaderTool(rawValue: name), seen.insert(tool).inserted {
                result.append(tool)
                if result.count == maxTop { break }
            }
        }
        return result.isEmpty ? defaultTop : result
    }

    static func parseThumb(_ raw: String?) -> ReaderTool? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return ReaderTool(rawValue: trimmed)
    }

    static func config(topRaw: String?, thumbRaw: String?, thumbSideRaw: String?) -> ReaderToolbarConfig {
        let top = parseTop(topRaw)
        let rawThumb = parseThumb(thumbRaw)
        let thumb = rawThumb.flatMap { top.contains($0) ? nil : $0 }
        let side = ThumbSide.of(thumbSideRaw)
        return ReaderToolbarConfig(top: top, thumb: thumb, thumbSide: side)
    }

    static func addToTop(_ tool: ReaderTool, in config: ReaderToolbarConfig) -> ReaderToolbarConfig {
        guard !config.top.contains(tool), config.top.count < maxTop else { return config }
        let nextThumb = config.thumb == tool ? nil : config.thumb
        return ReaderToolbarConfig(top: config.top + [tool], thumb: nextThumb, thumbSide: config.thumbSide)
    }

    static func removeFromTop(_ tool: ReaderTool, in config: ReaderToolbarConfig) -> ReaderToolbarConfig {
        guard config.top.contains(tool) else { return config }
        return ReaderToolbarConfig(top: config.top.filter { $0 != tool }, thumb: config.thumb, thumbSide: config.thumbSide)
    }

    static func moveInTop(from source: Int, to destination: Int, in config: ReaderToolbarConfig) -> ReaderToolbarConfig {
        guard source != destination, config.top.indices.contains(source), config.top.indices.contains(destination) else {
            return config
        }
        var out = config.top
        let item = out.remove(at: source)
        out.insert(item, at: destination)
        return ReaderToolbarConfig(top: out, thumb: config.thumb, thumbSide: config.thumbSide)
    }

    /// Assigns or clears the bottom thumb shortcut, automatically removing it from `top`.
    static func setThumb(_ tool: ReaderTool?, in config: ReaderToolbarConfig) -> ReaderToolbarConfig {
        guard let tool else {
            return ReaderToolbarConfig(top: config.top, thumb: nil, thumbSide: config.thumbSide)
        }
        return ReaderToolbarConfig(
            top: config.top.filter { $0 != tool },
            thumb: tool,
            thumbSide: config.thumbSide
        )
    }

    static func setThumbSide(_ side: ThumbSide, in config: ReaderToolbarConfig) -> ReaderToolbarConfig {
        ReaderToolbarConfig(top: config.top, thumb: config.thumb, thumbSide: side)
    }

    static func isOnLevel1(_ tool: ReaderTool, in config: ReaderToolbarConfig) -> Bool {
        config.top.contains(tool) || config.thumb == tool
    }

    /// Default tools (`搜索`, `书签`) that were removed from both the top bar and thumb orb.
    /// Automatically surfaced at the top of `PhoneReaderMoreSheet` so they are never unreachable.
    static func foldedDefaults(_ config: ReaderToolbarConfig) -> [ReaderTool] {
        defaultTop.filter { !isOnLevel1($0, in: config) }
    }

    /// Tools currently stored inside 「更多」 (disjoint from both `top` and `thumb`).
    static func availableInMore(_ config: ReaderToolbarConfig) -> [ReaderTool] {
        ReaderTool.allCases.filter { !config.top.contains($0) && config.thumb != $0 }
    }

    static func visibleTop(_ config: ReaderToolbarConfig, isPdf: Bool, isPodcast: Bool, eink: Bool) -> [ReaderTool] {
        config.top.filter { $0.isAvailable(isPdf: isPdf, isPodcast: isPodcast, eink: eink) }
    }

    static func visibleThumb(_ config: ReaderToolbarConfig, isPdf: Bool, isPodcast: Bool, eink: Bool) -> ReaderTool? {
        config.thumb.flatMap { $0.isAvailable(isPdf: isPdf, isPodcast: isPodcast, eink: eink) ? $0 : nil }
    }

    static func isDefault(_ config: ReaderToolbarConfig) -> Bool {
        config == defaultConfig
    }

    static func summary(_ config: ReaderToolbarConfig) -> String {
        if isDefault(config) { return String(localized: "默认") }
        let all = config.top + (config.thumb.map { [$0] } ?? [])
        if all.isEmpty { return String(localized: "仅更多") }
        return all.map(\.shortTitle).joined(separator: " · ")
    }
}

#if os(iOS)
// MARK: - 自定义阅读栏 (Telegram Two-Section List)

/// Sheet wrapper presented directly from `PhoneReaderMoreSheet` inside the reader.
struct PhoneReaderToolbarSheet: View {
    var previewPaper: YYPaper? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PhoneReaderToolbarSettings(previewPaper: previewPaper, onDone: { dismiss() })
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

/// Telegram-style two-section customizer for the mobile reader toolbar:
/// - Sticky 1:1 warm-paper live preview pinned above the scrolling list
/// - Section 1: 显示在顶栏 (red − remove, vertical ≡ drag handle reorder, pinned locked 更多)
/// - Section 2: 底栏单手快捷位 (single-row native Menu picker + conditional 左手侧/右手侧)
/// - Section 3: 收纳在「更多」中 (clean green + rows only, zero duplicate side buttons)
struct PhoneReaderToolbarSettings: View {
    var previewPaper: YYPaper? = nil
    var onDone: (() -> Void)? = nil

    @AppStorage(ReaderToolbarPrefs.topKey) private var topRaw = ReaderToolbarPrefs.defaultTopRaw
    @AppStorage(ReaderToolbarPrefs.thumbKey) private var thumbRaw = ReaderToolbarPrefs.defaultThumbRaw
    @AppStorage(ReaderToolbarPrefs.thumbSideKey) private var thumbSideRaw = ReaderToolbarPrefs.defaultThumbSideRaw
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage(EInk.key) private var eink = false
    @Environment(\.colorScheme) private var scheme

    @State private var draggingTool: ReaderTool?
    @State private var dragStartY: CGFloat = 0
    @State private var dragOffsetY: CGFloat = 0
    @State private var rowHeight: CGFloat = 54
    @State private var toastMsg: String?
    @State private var toastTask: Task<Void, Never>?

    private var tint: YYTint { YYTint.all.first { $0.id == tintID } ?? .byDefault }
    private var config: ReaderToolbarConfig {
        ReaderToolbarPrefs.config(topRaw: topRaw, thumbRaw: thumbRaw, thumbSideRaw: thumbSideRaw)
    }
    private var isDefault: Bool { ReaderToolbarPrefs.isDefault(config) }
    private var available: [ReaderTool] { ReaderToolbarPrefs.availableInMore(config) }
    private var topFull: Bool { config.top.count >= ReaderToolbarPrefs.maxTop }
    private var paper: YYPaper {
        if let previewPaper { return previewPaper }
        if eink { return EInk.paper }
        return scheme == .dark ? .dark : .kami
    }
    private var cardStroke: Color {
        scheme == .dark ? Color.white.opacity(0.06) : YYColor.line
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // Sticky 1:1 live warm-paper preview
                livePreview
                    .padding(.horizontal, YYUI.s(14))
                    .padding(.top, YYUI.s(6))
                    .padding(.bottom, YYUI.s(10))
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                    .background(YYColor.bg)

                Rectangle()
                    .fill(YYColor.line)
                    .frame(height: 0.5)

                ScrollView {
                    VStack(spacing: YYUI.s(14)) {
                        topSection
                        thumbSection
                        moreSection
                    }
                    .padding(.horizontal, YYUI.s(14))
                    .padding(.top, YYUI.s(12))
                    .padding(.bottom, YYUI.s(36))
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                }
                .scrollDisabled(draggingTool != nil)
                .background(YYColor.bg)
            }

            if let msg = toastMsg {
                Text(msg)
                    .font(YYUI.font(10.5, .medium))
                    .foregroundStyle(Color(yy: YYRGBA(247, 244, 238)))
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color(yy: YYRGBA(28, 27, 25, 0.92)), in: .capsule)
                    .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
                    .padding(.bottom, 16)
                    .padding(.horizontal, 20)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(YYColor.bg)
        .navigationTitle("自定义阅读栏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onDone {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { onDone() }
                        .font(YYUI.font(11.5, .medium))
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("恢复默认") {
                    commit(ReaderToolbarPrefs.defaultConfig)
                }
                .font(YYUI.font(11.5, .medium))
                .foregroundStyle(tint.accent)
                .disabled(isDefault)
            }
        }
        .onDisappear {
            toastTask?.cancel()
            toastTask = nil
        }
    }

    // MARK: Section 1 — Top Bar

    private var topSection: some View {
        VStack(alignment: .leading, spacing: YYUI.s(6)) {
            sectionHeader(
                title: String(localized: "显示在顶栏（\(config.top.count)/\(ReaderToolbarPrefs.maxTop)）"),
                hint: config.top.count > 1 ? String(localized: "拖右侧 ≡ 可调顺序") : String(localized: "最多放 3 个")
            )
            VStack(spacing: 0) {
                ForEach(Array(config.top.enumerated()), id: \.element.id) { index, tool in
                    let isDragging = draggingTool == tool
                    if index > 0 {
                        Rectangle()
                            .fill(YYColor.line)
                            .frame(height: 0.5)
                            .padding(.leading, 52)
                            .padding(.trailing, YYUI.s(12))
                    }
                    topRow(tool: tool, index: index, isDragging: isDragging)
                }

                if !config.top.isEmpty {
                    Rectangle()
                        .fill(YYColor.line)
                        .frame(height: 0.5)
                        .padding(.leading, 52)
                        .padding(.trailing, YYUI.s(12))
                }

                // Always-pinned locked 「更多」 row
                HStack(spacing: 8) {
                    Image(systemName: "lock")
                        .font(.yy(size: 10.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                        .frame(width: 22, height: 22)
                        .background(YYColor.inset, in: .circle)
                        .frame(width: 34, height: 34)
                    toolIconBadge(symbol: "ellipsis", muted: true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("更多")
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text("始终固定在顶栏最右侧")
                            .font(YYUI.font(10))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, YYUI.s(8))
                .padding(.trailing, YYUI.s(12))
                .padding(.vertical, YYUI.s(6))
                .frame(minHeight: 50)
                .opacity(0.68)
            }
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous).strokeBorder(cardStroke, lineWidth: 0.5))
            .coordinateSpace(name: "topBarReorder")
            .animation(YYMotion.layout, value: config.top)
        }
    }

    private func topRow(tool: ReaderTool, index: Int, isDragging: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                commit(ReaderToolbarPrefs.removeFromTop(tool, in: config))
            } label: {
                ZStack {
                    Circle()
                        .fill(eink ? YYColor.bg : YYColor.danger)
                        .frame(width: 22, height: 22)
                        .overlay {
                            if eink {
                                Circle().strokeBorder(YYColor.t1, lineWidth: 1)
                            }
                        }
                    Image(systemName: "minus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(eink ? YYColor.t1 : .white)
                }
                .frame(width: 34, height: 34)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("从顶栏移除"))

            toolIconBadge(symbol: tool.sfSymbol, muted: false)

            VStack(alignment: .leading, spacing: 1) {
                Text(tool.title)
                    .font(YYUI.font(12, .medium))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Text(tool.subtitle)
                    .font(YYUI.font(10))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if config.top.count > 1 {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isDragging ? YYColor.t1 : YYColor.t3)
                    .frame(width: 38, height: 38)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("topBarReorder"))
                            .onChanged { value in
                                if draggingTool != tool {
                                    draggingTool = tool
                                    dragStartY = value.startLocation.y
                                }
                                let deltaY = value.location.y - dragStartY
                                dragOffsetY = deltaY
                                guard let curIdx = config.top.firstIndex(of: tool) else { return }
                                let threshold = max(24, rowHeight * 0.55)
                                if deltaY > threshold, curIdx < config.top.count - 1 {
                                    applyMove(from: curIdx, to: curIdx + 1)
                                    dragStartY += rowHeight
                                    dragOffsetY = value.location.y - dragStartY
                                } else if deltaY < -threshold, curIdx > 0 {
                                    applyMove(from: curIdx, to: curIdx - 1)
                                    dragStartY -= rowHeight
                                    dragOffsetY = value.location.y - dragStartY
                                }
                            }
                            .onEnded { _ in
                                withAnimation(YYMotion.quick) {
                                    draggingTool = nil
                                    dragOffsetY = 0
                                }
                            }
                    )
                    .accessibilityLabel(Text("拖动调整顺序"))
            }
        }
        .padding(.leading, YYUI.s(8))
        .padding(.trailing, YYUI.s(6))
        .padding(.vertical, YYUI.s(4))
        .frame(minHeight: 52)
        .background(isDragging ? YYColor.card : .clear)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
            if h > 0 { rowHeight = h }
        }
        .offset(y: isDragging ? dragOffsetY : 0)
        .scaleEffect(isDragging && !eink ? 1.015 : 1.0)
        .shadow(color: isDragging && !eink ? .black.opacity(0.12) : .clear, radius: 10, y: 4)
        .zIndex(isDragging ? 2 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("上移")) {
            if index > 0 { applyMove(from: index, to: index - 1) }
        }
        .accessibilityAction(named: Text("下移")) {
            if index < config.top.count - 1 { applyMove(from: index, to: index + 1) }
        }
        .accessibilityAction(named: Text("从顶栏移除")) {
            commit(ReaderToolbarPrefs.removeFromTop(tool, in: config))
        }
    }

    // MARK: Section 2 — Bottom One-Handed Thumb Shortcut

    private var thumbSection: some View {
        VStack(alignment: .leading, spacing: YYUI.s(6)) {
            sectionHeader(
                title: String(localized: "底栏单手快捷位"),
                hint: String(localized: "拇指直达 · 可选 1 个")
            )
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("快捷按钮")
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(YYColor.t1)
                        Text(config.thumb == nil ? String(localized: "关闭时保持底栏原有宽度") : String(localized: "独立圆钮停靠底栏侧边，单手直达"))
                            .font(YYUI.font(10))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Menu {
                        Button {
                            commit(ReaderToolbarPrefs.setThumb(nil, in: config))
                        } label: {
                            if config.thumb == nil {
                                Label(String(localized: "关闭（保持底栏原宽）"), systemImage: "checkmark")
                            } else {
                                Text("关闭（保持底栏原宽）")
                            }
                        }
                        Divider()
                        ForEach(ReaderTool.allCases) { tool in
                            let selected = config.thumb == tool
                            let inTop = config.top.contains(tool)
                            Button {
                                let feedback = inTop ? String(localized: "已将「\(tool.title)」移至底栏快捷位") : nil
                                commit(ReaderToolbarPrefs.setThumb(tool, in: config), feedback: feedback)
                            } label: {
                                let labelText = inTop ? String(localized: "\(tool.title)（从顶栏移来）") : tool.title
                                Label(labelText, systemImage: selected ? "checkmark" : tool.sfSymbol)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if let thumb = config.thumb {
                                Image(systemName: thumb.sfSymbol)
                                    .font(.yy(size: 12.5, weight: .medium))
                            }
                            Text(config.thumb?.title ?? String(localized: "关闭"))
                                .font(YYUI.font(11.5, .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(config.thumb != nil && !eink ? tint.accent : YYColor.t2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            config.thumb != nil && !eink ? tint.accentSoft : YYColor.inset,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, YYUI.s(12))
                .padding(.vertical, YYUI.s(10))
                .frame(minHeight: 50)

                if config.thumb != nil {
                    Rectangle()
                        .fill(YYColor.line)
                        .frame(height: 0.5)
                        .padding(.horizontal, YYUI.s(12))

                    HStack(spacing: 10) {
                        Text("停靠侧")
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(YYColor.t1)
                        Spacer(minLength: 8)
                        YYSegments(
                            items: [
                                (ThumbSide.left, ThumbSide.left.title),
                                (.right, ThumbSide.right.title),
                            ],
                            selection: Binding(
                                get: { config.thumbSide },
                                set: { commit(ReaderToolbarPrefs.setThumbSide($0, in: config)) }
                            ),
                            small: true
                        )
                        .fixedSize()
                    }
                    .padding(.horizontal, YYUI.s(12))
                    .padding(.vertical, YYUI.s(8))
                    .frame(minHeight: 46)
                }
            }
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous).strokeBorder(cardStroke, lineWidth: 0.5))
            .animation(YYMotion.layout, value: config.thumb)
        }
    }

    // MARK: Section 3 — Available in 「更多」

    private var moreSection: some View {
        VStack(alignment: .leading, spacing: YYUI.s(6)) {
            sectionHeader(
                title: String(localized: "收纳在「更多」中"),
                hint: topFull ? String(localized: "顶栏已满，可先点上方 − 收起") : String(localized: "点 + 添加到顶栏")
            )
            VStack(spacing: 0) {
                if available.isEmpty {
                    Text("全部工具都已放到阅读栏上")
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, YYUI.s(14))
                        .padding(.vertical, YYUI.s(16))
                } else {
                    ForEach(Array(available.enumerated()), id: \.element.id) { index, tool in
                        if index > 0 {
                            Rectangle()
                                .fill(YYColor.line)
                                .frame(height: 0.5)
                                .padding(.leading, 52)
                                .padding(.trailing, YYUI.s(12))
                        }
                        Button {
                            if topFull {
                                showToast(String(localized: "顶栏最多放 3 个按钮，可先点上方 − 收起"))
                            } else {
                                commit(ReaderToolbarPrefs.addToTop(tool, in: config))
                            }
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .fill(eink ? YYColor.bg : YYColor.ok)
                                        .frame(width: 22, height: 22)
                                        .overlay {
                                            if eink {
                                                Circle().strokeBorder(YYColor.t1, lineWidth: 1)
                                            }
                                        }
                                    Image(systemName: "plus")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(eink ? YYColor.t1 : .white)
                                }
                                .opacity(topFull ? 0.32 : 1)

                                toolIconBadge(symbol: tool.sfSymbol, muted: false)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(tool.title)
                                        .font(YYUI.font(12, .medium))
                                        .foregroundStyle(YYColor.t1)
                                        .lineLimit(1)
                                    Text(tool.subtitle)
                                        .font(YYUI.font(10))
                                        .foregroundStyle(YYColor.t3)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, YYUI.s(12))
                            .padding(.vertical, YYUI.s(9))
                            .frame(minHeight: 52)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(tool.title))
                        .accessibilityHint(Text("添加到顶栏"))
                    }
                }
            }
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous).strokeBorder(cardStroke, lineWidth: 0.5))
            .animation(YYMotion.layout, value: available)

            YYNote(String(localized: "移除「搜索」或「书签」后，它们会自动出现在「更多」最顶部，随时可用。"))
        }
    }

    // MARK: Live 1:1 Reading Preview

    private var livePreview: some View {
        let glassBg = eink ? paper.bg : paper.glass.opacity(0.94)
        let glassBorder = eink ? paper.ink : (paper.isDark ? Color.white.opacity(0.10) : paper.line)
        let accent = eink ? paper.ink : tint.accent
        let strokeW: CGFloat = eink ? 1 : 0.5

        return VStack(spacing: 9) {
            // Mini Top Bar
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(paper.ink)
                    .frame(width: 30, height: 30)
                    .background(glassBg, in: .circle)
                    .overlay(Circle().strokeBorder(glassBorder, lineWidth: strokeW))

                Text("故乡")
                    .font(.yy(size: 10.5, weight: .semibold))
                    .foregroundStyle(paper.ink)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(glassBg, in: .capsule)
                    .overlay(Capsule().strokeBorder(glassBorder, lineWidth: strokeW))

                HStack(spacing: 1) {
                    ForEach(config.top) { tool in
                        Image(systemName: tool.sfSymbol)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(tool == .companion ? accent : paper.ink)
                            .frame(width: 24, height: 24)
                    }
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(paper.ink)
                        .frame(width: 24, height: 24)
                        .background(paper.ink.opacity(0.08), in: .circle)
                }
                .padding(.horizontal, 4)
                .frame(height: 30)
                .background(glassBg, in: .capsule)
                .overlay(Capsule().strokeBorder(glassBorder, lineWidth: strokeW))
            }

            // Subtle 2-line sample prose
            Text("我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。")
                .font(YYUI.serif(10.5))
                .lineSpacing(4)
                .foregroundStyle(paper.ink.opacity(0.42))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)

            // Mini Bottom Capsule + Optional Detached Thumb Orb
            HStack(spacing: 7) {
                if let thumb = config.thumb, config.thumbSide == .left {
                    previewThumbOrb(tool: thumb, glassBg: glassBg, accent: accent)
                }
                HStack(spacing: 5) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    HStack(spacing: 4) {
                        Image(systemName: "headphones")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(paper.ink2)
                        Text(verbatim: "12%")
                            .font(.yy(size: 9.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(paper.ink2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .background(paper.ink.opacity(paper.isDark ? 0.09 : 0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(paper.onMain)
                        .frame(width: 26, height: 26)
                        .background(tint.play(on: paper), in: .circle)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    Text(verbatim: "Aa")
                        .font(.yy(size: 10.5, weight: .semibold))
                        .foregroundStyle(paper.ink)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(glassBg, in: .capsule)
                .overlay(Capsule().strokeBorder(glassBorder, lineWidth: strokeW))

                if let thumb = config.thumb, config.thumbSide == .right {
                    previewThumbOrb(tool: thumb, glassBg: glassBg, accent: accent)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(10)
        .background(paper.bg, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(eink ? paper.ink : YYColor.line, lineWidth: eink ? 1 : 0.5)
        )
        .animation(YYMotion.quick, value: config)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("阅读栏预览"))
    }

    private func previewThumbOrb(tool: ReaderTool, glassBg: Color, accent: Color) -> some View {
        VStack(spacing: 1) {
            Image(systemName: tool.sfSymbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(accent)
            Text(tool.shortTitle)
                .font(.yy(size: 8, weight: .medium))
                .foregroundStyle(paper.ink)
                .lineLimit(1)
        }
        .frame(width: 40, height: 40)
        .background(glassBg, in: .circle)
        .overlay(
            Circle().strokeBorder(eink ? paper.ink : accent.opacity(0.35), lineWidth: eink ? 1 : 0.75)
        )
    }

    // MARK: Helpers

    private func sectionHeader(title: String, hint: String) -> some View {
        HStack {
            Text(title)
                .font(YYUI.font(10.5, .medium))
                .foregroundStyle(YYColor.t2)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(hint)
                .font(YYUI.font(10))
                .foregroundStyle(YYColor.t3)
                .lineLimit(1)
        }
        .padding(.horizontal, YYUI.s(4))
    }

    private func toolIconBadge(symbol: String, muted: Bool) -> some View {
        Image(systemName: symbol)
            .font(.yy(size: 14, weight: .medium))
            .foregroundStyle(muted ? YYColor.t3 : YYColor.t1)
            .frame(width: 30, height: 30)
            .background(eink ? YYColor.bg : YYColor.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if eink {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(YYColor.line, lineWidth: 0.75)
                }
            }
    }

    private func write(_ next: ReaderToolbarConfig) {
        topRaw = ReaderToolbarPrefs.serializeTop(next.top)
        thumbRaw = ReaderToolbarPrefs.serializeThumb(next.thumb)
        thumbSideRaw = next.thumbSide.rawValue
    }

    private func commit(_ next: ReaderToolbarConfig, feedback: String? = nil) {
        write(next)
        UISelectionFeedbackGenerator().selectionChanged()
        if let feedback { showToast(feedback) }
    }

    private func applyMove(from source: Int, to destination: Int) {
        let moved = ReaderToolbarPrefs.moveInTop(from: source, to: destination, in: config)
        guard moved != config else { return }
        write(moved)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(YYMotion.quick) { toastMsg = message }
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(YYMotion.quick) { toastMsg = nil }
        }
    }
}
#endif
