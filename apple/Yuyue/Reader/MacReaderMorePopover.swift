#if os(macOS)
import SwiftUI
import YuyueCore

/// macOS reader brightness & eye-care preference keys (shared with iOS; on macOS drives soft window overlays).
enum MacReaderBrightness {
    static let followKey = "reader.brightnessFollowSystem"
    static let valueKey = "reader.brightness"
    static let eyeCareKey = "reader.eyeCare"
}

/// The macOS reader window's top-right `···` popover (280pt wide):
/// Focused strictly on high-frequency mid-reading actions (one-time preferences live in `Aa › 更多` and `设置 › 阅读`):
/// 1. Display: Day/Night polarity, window brightness bar, Eye-Care warmth
/// 2. Reading session: Unified Timer, Focus Reading (⌃⌘F), Dialogue Bubbles
/// 3. Book tools: Cast & Audio Drama, Color Rules, Replace Rules, Export Notes, Book Info (⌘I), TXT Encoding, Reading Settings (⌘,)
struct MacReaderMorePopover: View {
    @Bindable var model: ReaderModel
    let openInfo: () -> Void
    var openListen: () -> Void = {}
    let dismiss: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.openSettings) private var openSettings
    @AppStorage(MacReaderBrightness.followKey) private var followSystem = true
    @AppStorage(MacReaderBrightness.valueKey) private var readerBrightness = 0.72
    @AppStorage(MacReaderBrightness.eyeCareKey) private var eyeCare = false
    @AppStorage(EInk.key) private var einkOn = false
    @State private var activeRuleCount = 0
    @State private var activeColorRuleCount = 0
    @State private var castEnabled = false
    @State private var castMode: CastMode = .off
    @State private var castCharCount = 0
    @State private var theatreSceneCount = 0
    @State private var timerOpen = false

    private var dark: Bool { scheme == .dark }
    private var format: BookFormat? { model.detail?.summary.format }
    private var isPdf: Bool { format == .pdf }
    private var isTxt: Bool { format == .txt }
    private var resolvedPaper: PaperAppearance.Resolved { PaperAppearance.shared.resolve(model.settings) }

    // Pure paper-and-ink desktop palette aligned with TypesetCard & finalized prototype.
    private var cardBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#3A3C43") : Color(hex: "#FFFFFF")) }
    private var insetBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#27292E") : Color(hex: "#ECE8E0")) }
    private var lineColor: Color { einkOn ? YYColor.t1 : (dark ? Color.white.opacity(0.08) : Color.black.opacity(0.075)) }
    private var ink: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#EDEDEE") : Color(hex: "#262523")) }
    private var ink2: Color { einkOn ? YYColor.t2 : (dark ? Color(hex: "#9A9895") : Color(hex: "#736E67")) }
    private var ink3: Color { einkOn ? YYColor.t3 : (dark ? Color(hex: "#6E6E73") : Color(hex: "#9C968E")) }
    private var rowHover: Color { einkOn ? YYColor.inset : (dark ? Color.white.opacity(0.07) : Color.black.opacity(0.048)) }
    private var switchOnTrack: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#E6E4DF") : Color(hex: "#3B3936")) }
    private var switchOnKnob: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#1C1D20") : Color(hex: "#FFFFFF")) }
    private var switchOffTrack: Color { einkOn ? YYColor.line : (dark ? Color(hex: "#3A3C44") : Color(hex: "#DBD6CC")) }

    var body: some View {
        Group {
            if timerOpen {
                ReaderTimerView(
                    player: model.player,
                    unit: format == .podcast ? String(localized: "集") : String(localized: "章"),
                    chapterMinutesLeft: model.chapterMinutesLeft,
                    initialTab: .rest,
                    backTitle: String(localized: "更多"),
                    onBack: {
                        withAnimation(YYMotion.layout) { timerOpen = false }
                    }
                )
            } else {
                mainMenu
            }
        }
        .frame(width: timerOpen ? 304 : 280)
        .padding(12)
        .animation(YYMotion.layout, value: timerOpen)
        .task(id: model.bookID) {
            guard !isPdf else { return }
            let mine = (try? model.core.replaceRules(book: model.bookID)) ?? []
            let shared = (try? model.core.replaceRules(book: nil)) ?? []
            activeRuleCount = mine.filter(\.enabled).count + shared.filter(\.enabled).count
            let colorMine = (try? model.core.colorRules(book: model.bookID)) ?? []
            let colorShared = (try? model.core.colorRules(book: nil)) ?? []
            activeColorRuleCount = colorMine.filter(\.enabled).count + colorShared.filter(\.enabled).count
            if model.hasDialogue {
                let sec = model.section ?? 0
                let cfg = try? model.core.castConfig(bookId: model.bookID)
                castEnabled = (cfg?.enabled == true && cfg?.mode != .off)
                castMode = (cfg?.enabled == true) ? (cfg?.mode ?? .off) : .off
                let chars = (try? model.core.castCharacters(bookId: model.bookID, uptoSection: sec)) ?? []
                castCharCount = chars.count
                let ep = try? model.core.theatreEpisode(bookId: model.bookID, section: sec)
                theatreSceneCount = ep?.scenes.count ?? 0
            }
        }
    }

    private var mainMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Section 1: Display (Day/Night + Brightness + Eye-Care Warmth)
            VStack(spacing: 10) {
                if !einkOn { paperStrip }
                brightnessSection
                if !einkOn {
                    MacPopoverToggleRow(
                        icon: "eye",
                        title: String(localized: "护眼柔光"),
                        shortcut: nil,
                        isOn: eyeCare,
                        ink: ink,
                        ink2: ink2,
                        ink3: ink3,
                        hoverBg: rowHover,
                        onTrack: switchOnTrack,
                        onKnob: switchOnKnob,
                        offTrack: switchOffTrack
                    ) {
                        eyeCare.toggle()
                    }
                    .padding(.top, -2)
                }
            }
            .padding(.bottom, 8)

            divider

            // Section 2: Mid-Reading Controls (high-frequency only; one-time preferences live in 设置 › 阅读)
            VStack(spacing: 4) {
                let timerActive = ReaderTimerSummary.isAnyActive(player: model.player)
                let timerUnit = format == .podcast ? String(localized: "集") : String(localized: "章")
                MacPopoverActionRow(
                    icon: "timer",
                    iconColor: timerActive ? YYTint.standard.accent : ink2,
                    title: String(localized: "定时"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    HStack(spacing: 4) {
                        Text(ReaderTimerSummary.unifiedDetail(player: model.player, unit: timerUnit))
                            .font(.yy(size: 11, weight: timerActive ? .semibold : .regular))
                            .foregroundStyle(timerActive ? YYTint.standard.accent : ink3)
                            .monospacedDigit()
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(ink3)
                    }
                } action: {
                    withAnimation(YYMotion.layout) { timerOpen = true }
                }
                MacPopoverToggleRow(
                    icon: "viewfinder",
                    title: String(localized: "沉浸阅读"),
                    shortcut: "⌃⌘F",
                    isOn: model.immersive,
                    ink: ink,
                    ink2: ink2,
                    ink3: ink3,
                    hoverBg: rowHover,
                    onTrack: switchOnTrack,
                    onKnob: switchOnKnob,
                    offTrack: switchOffTrack
                ) {
                    let next = !model.immersive
                    if next { dismiss() }
                    model.immersive = next
                }
                if model.hasDialogue {
                    MacPopoverToggleRow(
                        icon: "bubble.left.and.bubble.right",
                        title: String(localized: "对话气泡"),
                        shortcut: nil,
                        isOn: model.bubbles,
                        ink: ink,
                        ink2: ink2,
                        ink3: ink3,
                        hoverBg: rowHover,
                        onTrack: switchOnTrack,
                        onKnob: switchOnKnob,
                        offTrack: switchOffTrack
                    ) {
                        model.bubbles.toggle()
                    }
                }
            }
            .padding(.vertical, 6)

            divider

            // Section 3: Book Tools
            actionRows
                .padding(.top, 4)

            divider
                .padding(.top, 4)

            MacPopoverActionRow(
                icon: "slider.horizontal.3",
                iconColor: ink2,
                title: String(localized: "更多阅读设置"),
                ink: ink,
                hoverBg: rowHover
            ) {
                HStack(spacing: 5) {
                    Text("翻页 · 底栏")
                        .font(.yy(size: 11))
                        .foregroundStyle(ink3)
                    Text("⌘,")
                        .font(.yy(size: 10.5))
                        .foregroundStyle(ink3)
                }
            } action: {
                dismiss()
                UserDefaults.standard.set(SettingsPage.reading.rawValue, forKey: "settings.page")
                openSettings()
            }
            .padding(.top, 2)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(lineColor)
            .frame(height: 0.5)
            .padding(.horizontal, -2)
            .padding(.vertical, 2)
    }

    // MARK: 1. Paper & Brightness

    private var paperStrip: some View {
        let isDark = resolvedPaper.isDark
        let items: [(String, String, Bool)] = [
            (String(localized: "日间"), "sun.max", false),
            (String(localized: "夜间"), "moon", true),
        ]
        return HStack(spacing: 4) {
            ForEach(items, id: \.2) { label, icon, wantDark in
                let on = isDark == wantDark
                Button {
                    if isDark != wantDark {
                        PaperAppearance.shared.togglePolarity(in: model.settings) { model.update($0) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.yy(size: 12, weight: .medium))
                            .foregroundStyle(on ? ink : ink2)
                        Text(label)
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(on ? ink : ink2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .background(on ? cardBg : .clear, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    .shadow(color: on ? .black.opacity(0.09) : .clear, radius: 2, y: 1)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(insetBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var brightnessSection: some View {
        let clamped = min(max(readerBrightness, 0.35), 1.0)
        let displayFraction = followSystem ? 0.78 : clamped
        let pct = Int((clamped * 100).rounded())
        return VStack(spacing: 6) {
            HStack {
                Text("屏幕亮度")
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(ink2)
                Spacer()
                Button {
                    followSystem.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Text("跟随系统")
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(followSystem ? ink : ink2)
                        MacMoreMiniSwitch(
                            isOn: followSystem,
                            onTrack: switchOnTrack,
                            onKnob: switchOnKnob,
                            offTrack: switchOffTrack
                        )
                    }
                    .padding(.vertical, 2)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)

            GeometryReader { g in
                let innerWidth = max(0, g.size.width - 4)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(insetBg)
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(cardBg)
                        .opacity(followSystem ? 0.58 : 0.96)
                        .shadow(color: einkOn ? .clear : .black.opacity(0.06), radius: 2, y: 1)
                        .frame(width: max(20, innerWidth * displayFraction))
                        .padding(2)
                    HStack(spacing: 8) {
                        Image(systemName: "sun.max")
                            .font(.yy(size: 14, weight: .medium))
                            .foregroundStyle(ink2)
                        Text(followSystem ? String(localized: "跟随系统") : "\(pct)%")
                            .font(.yy(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(ink)
                    }
                    .padding(.horizontal, 12)
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(lineColor, lineWidth: einkOn ? 1 : 0.5))
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(value.location.x / max(1, g.size.width), 0), 1)
                            if followSystem { followSystem = false }
                            readerBrightness = min(max(0.35 + ratio * 0.65, 0.35), 1.0)
                        }
                )
            }
            .frame(height: 40)
            .help("拖动微调阅读窗口柔光亮度")
        }
    }

    // MARK: 2. Book Tools

    private var actionRows: some View {
        let pctRead = min(max(Int((model.bookFraction * 100).rounded()), 0), 100)
        let formatName: String = switch format {
        case .epub: "EPUB"
        case .txt: "TXT"
        case .markdown: "Markdown"
        case .pdf: "PDF"
        case .podcast: "PODCAST"
        default: "BOOK"
        }
        return VStack(spacing: 2) {
            if model.hasDialogue {
                let sec = model.section ?? 0
                let castDetail: String = switch castMode {
                case .dualVoice: String(localized: "双声")
                case .troupe: castCharCount > 0 ? String(localized: "多角色 · \(castCharCount) 人") : String(localized: "多角色")
                case .off: castCharCount > 0 ? String(localized: "\(castCharCount) 位人物") : String(localized: "关闭")
                }
                MacPopoverActionRow(
                    asset: "cast",
                    iconColor: castEnabled ? YYTint.standard.accent : ink2,
                    title: String(localized: "分角色朗读"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    HStack(spacing: 4) {
                        Text(castDetail)
                            .font(.yy(size: 11, weight: castEnabled ? .semibold : .regular))
                            .foregroundStyle(castEnabled ? YYTint.standard.accent : ink3)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(ink3)
                    }
                } action: {
                    dismiss()
                    model.panel = model.panel == .cast ? nil : .cast
                }

                let theatreBg = TheatreWorker.shared.backgroundStatusText(bookID: model.bookID, section: sec)
                let theatrePlaying = TheatreWorker.shared.isPlayingEpisode(bookID: model.bookID, section: sec)
                let theatreHighlighted = theatrePlaying || theatreBg != nil || theatreSceneCount > 0
                let theatreDetail: String = if let theatreBg {
                    theatreBg
                } else if theatrePlaying {
                    String(localized: "播放中")
                } else if theatreSceneCount > 0 {
                    String(localized: "\(theatreSceneCount) 场就绪")
                } else {
                    String(localized: "生成本章")
                }
                MacPopoverActionRow(
                    icon: "waveform",
                    iconColor: theatreHighlighted ? YYTint.standard.accent : ink2,
                    title: String(localized: "本章有声剧"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    HStack(spacing: 4) {
                        Text(theatreDetail)
                            .font(.yy(size: 11, weight: theatreHighlighted ? .semibold : .regular))
                            .foregroundStyle(theatreHighlighted ? YYTint.standard.accent : ink3)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(ink3)
                    }
                } action: {
                    dismiss()
                    model.panel = model.panel == .theatre ? nil : .theatre
                }
            }

            if !isPdf {
                MacPopoverActionRow(
                    icon: "paintbrush",
                    iconColor: ink2,
                    title: String(localized: "着色规则"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    HStack(spacing: 4) {
                        Text(activeColorRuleCount > 0 ? String(localized: "\(activeColorRuleCount) 条生效") : String(localized: "引号 · 词句"))
                            .font(.yy(size: 11))
                            .foregroundStyle(ink3)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(ink3)
                    }
                } action: {
                    dismiss()
                    model.colorRulesShown = true
                }
                MacPopoverActionRow(
                    icon: "arrow.left.arrow.right",
                    iconColor: ink2,
                    title: String(localized: "替换规则"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    HStack(spacing: 4) {
                        Text(activeRuleCount > 0 ? String(localized: "\(activeRuleCount) 条生效") : String(localized: "去广告 · 读音"))
                            .font(.yy(size: 11))
                            .foregroundStyle(ink3)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(ink3)
                    }
                } action: {
                    dismiss()
                    model.rulesFromSettings = false
                    model.rulesShown = true
                }
            }

            NoteExportMenu(
                sender: model.noteSender,
                markdown: notesMarkdown,
                name: String(localized: "\(model.detail?.summary.title ?? "") 笔记.md"),
                books: { exportBook.map { [$0] } ?? [] },
                book: model.detail?.summary,
                fullWidth: true
            ) {
                MacPopoverRowChrome(icon: "square.and.arrow.up", iconColor: ink2, title: String(localized: "导出笔记"), ink: ink, hoverBg: rowHover) {
                    HStack(spacing: 4) {
                        Text("MD · 分享")
                            .font(.yy(size: 11))
                            .foregroundStyle(ink3)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(ink3)
                    }
                }
                .frame(width: 280)
            }

            MacPopoverActionRow(
                icon: "info.circle",
                iconColor: ink2,
                title: String(localized: "书的信息"),
                ink: ink,
                hoverBg: rowHover
            ) {
                HStack(spacing: 6) {
                    Text("\(formatName) · \(pctRead)%")
                        .font(.yy(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(ink3)
                    Text("⌘I")
                        .font(.yy(size: 10.5))
                        .foregroundStyle(ink3)
                }
            } action: {
                dismiss()
                openInfo()
            }

            if isTxt {
                MacPopoverActionRow(
                    icon: "doc.text.magnifyingglass",
                    iconColor: ink2,
                    title: String(localized: "编码和目录"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    HStack(spacing: 4) {
                        Text("乱码 · 章节")
                            .font(.yy(size: 11))
                            .foregroundStyle(ink3)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(ink3)
                    }
                } action: {
                    dismiss()
                    model.txtShown = true
                }
            }
        }
    }

    private var exportBook: NoteExport.Book? {
        guard let book = model.detail?.summary, !model.marks.isEmpty else { return nil }
        var chapters: [(String, [Mark])] = []
        for m in model.marks {
            let title = model.detail?.chapterTitle(for: m.section) ?? book.title
            if chapters.last?.0 == title { chapters[chapters.count - 1].1.append(m) } else { chapters.append((title, [m])) }
        }
        return NoteExport.Book(id: book.id, title: book.title, author: book.author, chapters: chapters)
    }

    private var notesMarkdown: String {
        var out = String(localized: "# 《\(model.detail?.summary.title ?? "")》笔记\n")
        for (chapter, list) in exportBook?.chapters ?? [] {
            out += "\n## \(chapter)\n"
            for m in list {
                out += "\n> \(m.text)\n"
                if let note = m.note { out += "\n\(note)\n" }
            }
        }
        return out
    }
}

private struct MacMoreMiniSwitch: View {
    let isOn: Bool
    let onTrack: Color
    let onKnob: Color
    let offTrack: Color

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? onTrack : offTrack)
            Circle()
                .fill(isOn ? onKnob : .white)
                .shadow(color: .black.opacity(0.14), radius: 1, y: 0.5)
                .frame(width: 13, height: 13)
                .padding(2)
        }
        .frame(width: 30, height: 17)
        .animation(YYMotion.quick, value: isOn)
    }
}

private struct MacPopoverToggleRow: View {
    let icon: String
    let title: String
    let shortcut: String?
    let isOn: Bool
    let ink: Color
    let ink2: Color
    let ink3: Color
    let hoverBg: Color
    let onTrack: Color
    let onKnob: Color
    let offTrack: Color
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.yy(size: 13, weight: .medium))
                    .foregroundStyle(ink2)
                    .frame(width: 16)
                Text(title)
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let shortcut {
                    Text(shortcut)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(ink3)
                        .padding(.trailing, 2)
                }
                MacMoreMiniSwitch(isOn: isOn, onTrack: onTrack, onKnob: onKnob, offTrack: offTrack)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(hovered ? hoverBg : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct MacPopoverActionRow<Trailing: View>: View {
    var icon: String? = nil
    var asset: String? = nil
    let iconColor: Color
    let title: String
    let ink: Color
    let hoverBg: Color
    @ViewBuilder let trailing: () -> Trailing
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MacPopoverRowChrome(icon: icon, asset: asset, iconColor: iconColor, title: title, ink: ink, hoverBg: hoverBg, trailing: trailing)
        }
        .buttonStyle(.plain)
    }
}

private struct MacPopoverRowChrome<Trailing: View>: View {
    var icon: String? = nil
    var asset: String? = nil
    let iconColor: Color
    let title: String
    let ink: Color
    let hoverBg: Color
    @ViewBuilder let trailing: () -> Trailing

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let asset {
                    Image(asset)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 14.5, height: 14.5)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.yy(size: 13, weight: .medium))
                }
            }
            .foregroundStyle(iconColor)
            .frame(width: 16)
            Text(title)
                .font(.yy(size: 12.5, weight: .medium))
                .foregroundStyle(ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(hovered ? hoverBg : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .onHover { hovered = $0 }
    }
}

/// Compact 3-row macOS inline floating menu anchored to the toolbar `译` button:
/// contextual header (e.g. 文言 / 古文译白话 or 外文译中文) + 原文 / 双语对照 / 仅译文
/// styled as a clean arrowless floating card matching 书伴's inline menus.
struct MacReaderTranslatePopover: View {
    struct Option: Equatable, Sendable {
        let mode: TranslateMode
        let icon: String
        let title: String
    }

    @Bindable var model: ReaderModel
    var width: CGFloat = 212
    let dismiss: () -> Void

    static var options: [Option] {
        [
            Option(mode: .off, icon: "text.alignleft", title: String(localized: "原文")),
            Option(mode: .bilingual, icon: "translate", title: String(localized: "双语对照")),
            Option(mode: .only, icon: "text.quote", title: String(localized: "仅译文")),
        ]
    }

    nonisolated static func headerTitle(bookLanguage: String?, uiChinese: Bool) -> String {
        let prefix = bookLanguage?
            .lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init) ?? ""
        let isChineseOrUntagged = prefix.isEmpty || prefix == "zh" || prefix == "und"
        if uiChinese {
            return isChineseOrUntagged
                ? String(localized: "文言 / 古文译白话")
                : String(localized: "外文译中文")
        }
        return prefix == "en"
            ? String(localized: "外文译中文")
            : String(localized: "外文译英文")
    }

    var body: some View {
        let engines = MultiEngineTranslator.bilingualEngineOptions(core: model.core)
        let selectedEngine = TranslatePrefs.bilingualEngine
        let resolved = model.resolvedBilingualTarget()
        let canUseBaihua = !model.isForeign && CompanionConfig.current.isReady
        let langs = translateSupportedLanguages()
        MacReaderTranslateMenuContent(
            header: resolved.headerTitle,
            selectedMode: model.translateMode,
            selectedTargetLang: model.translateTargetLang,
            defaultTargetLabel: resolved.defaultLabel,
            activeTargetLabel: resolved.activeLabel,
            canUseBaihua: canUseBaihua,
            supportedLanguages: langs,
            engines: engines,
            selectedEngine: selectedEngine,
            progress: model.translateProgress,
            width: max(width, 236),
            onSelect: { mode in
                model.setTranslateMode(mode)
                dismiss()
            },
            onSelectTargetLang: { code in
                model.selectTranslateTargetLang(code)
                dismiss()
            },
            onSelectEngine: { engineID in
                model.selectBilingualEngine(engineID)
                dismiss()
            }
        )
    }
}

struct MacReaderTranslateMenuContent: View {
    let header: String
    let selectedMode: TranslateMode
    var selectedTargetLang: String = "auto"
    var defaultTargetLabel: String = ""
    var activeTargetLabel: String = ""
    var canUseBaihua: Bool = false
    var supportedLanguages: [TranslateLanguageOption] = []
    var engines: [(id: String, name: String, orb: TranslateBrandOrb.Source?)] = []
    var selectedEngine: String = "auto"
    var progress: ReaderModel.TranslateProgress? = nil
    var width: CGFloat = 212
    let onSelect: (TranslateMode) -> Void
    var onSelectTargetLang: ((String) -> Void)? = nil
    var onSelectEngine: ((String) -> Void)? = nil

    @State private var pickingLanguage = false
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage(EInk.key) private var einkOn = false

    private var dark: Bool { scheme == .dark }
    private var tint: YYTint { YYTint.resolve(tintID) }
    private var accent: Color { einkOn ? YYColor.t1 : (dark ? tint.paperAccentDark : tint.paperAccentLight) }
    private var rowHover: Color { einkOn ? YYColor.inset : YYColor.t1.opacity(dark ? 0.075 : 0.05) }

    var body: some View {
        YYInlineMenuCard(width: width) {
            if pickingLanguage, let onSelectTargetLang {
                VStack(alignment: .leading, spacing: 2) {
                    languagePickerBody(onSelectTargetLang: onSelectTargetLang)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    mainMenuBody
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(YYMotion.quick, value: pickingLanguage)
    }

    @ViewBuilder
    private var mainMenuBody: some View {
        if let progress {
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(accent)
                    .frame(width: 11, height: 11)
                Text(
                    progress.total > 0
                        ? String(localized: "正在翻译为 \(progress.targetLabel) · \(progress.completed)/\(progress.total)")
                        : String(localized: "正在翻译为 \(progress.targetLabel)…")
                )
                .font(.yy(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.top, 4)
            .padding(.bottom, 3)
        } else {
            Text(header)
                .font(.yy(size: 10.5, weight: .medium))
                .foregroundStyle(YYColor.t3)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.top, 4)
                .padding(.bottom, 3)
        }

        ForEach(MacReaderTranslatePopover.options, id: \.mode.rawValue) { item in
            MacTranslateOptionRow(
                icon: item.icon,
                title: item.title,
                selected: selectedMode == item.mode,
                accent: accent,
                hoverBg: rowHover
            ) {
                onSelect(item.mode)
            }
        }

        if onSelectTargetLang != nil, !supportedLanguages.isEmpty {
            Rectangle().fill(YYColor.line).frame(height: 0.5)
                .padding(.vertical, 4)
            MacTranslateNavRow(
                icon: "globe",
                title: String(localized: "目标语言"),
                value: selectedTargetLang == "auto"
                    ? (activeTargetLabel.isEmpty ? String(localized: "自动") : activeTargetLabel)
                    : activeTargetLabel,
                isCustom: selectedTargetLang != "auto",
                accent: accent,
                hoverBg: rowHover
            ) {
                pickingLanguage = true
            }
        }

        if !engines.isEmpty, let onSelectEngine {
            Rectangle().fill(YYColor.line).frame(height: 0.5)
                .padding(.vertical, 4)
            Text("翻译引擎")
                .font(.yy(size: 10.5, weight: .medium))
                .foregroundStyle(YYColor.t3)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.bottom, 2)
            ForEach(engines, id: \.id) { eng in
                MacTranslateEngineRow(
                    orb: eng.orb,
                    name: eng.name,
                    selected: selectedEngine == eng.id,
                    accent: accent,
                    hoverBg: rowHover
                ) {
                    onSelectEngine(eng.id)
                }
            }
        }
    }

    @ViewBuilder
    private func languagePickerBody(onSelectTargetLang: @escaping (String) -> Void) -> some View {
        Button {
            pickingLanguage = false
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(YYColor.t2)
                Text("目标语言")
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)

        Rectangle().fill(YYColor.line).frame(height: 0.5)
            .padding(.vertical, 3)

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 1) {
                MacTranslateLangRow(
                    title: String(localized: "自动（跟随默认）"),
                    subtitle: defaultTargetLabel.isEmpty ? nil : defaultTargetLabel,
                    selected: selectedTargetLang == "auto",
                    accent: accent,
                    hoverBg: rowHover
                ) {
                    onSelectTargetLang("auto")
                }

                if canUseBaihua {
                    MacTranslateLangRow(
                        title: String(localized: "现代白话文"),
                        subtitle: String(localized: "书伴 AI"),
                        selected: selectedTargetLang == "zh-baihua",
                        accent: accent,
                        hoverBg: rowHover
                    ) {
                        onSelectTargetLang("zh-baihua")
                    }
                }

                Rectangle().fill(YYColor.line).frame(height: 0.5)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)

                ForEach(supportedLanguages, id: \.code) { lang in
                    let sub: String? = lang.nativeName == lang.displayName ? nil : lang.displayName
                    MacTranslateLangRow(
                        title: lang.nativeName,
                        subtitle: sub,
                        selected: selectedTargetLang == lang.code,
                        accent: accent,
                        hoverBg: rowHover
                    ) {
                        onSelectTargetLang(lang.code)
                    }
                }
            }
        }
        .frame(maxHeight: 276)
    }
}

private struct MacTranslateNavRow: View {
    let icon: String
    let title: String
    let value: String
    let isCustom: Bool
    let accent: Color
    let hoverBg: Color
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isCustom ? accent : (hovered ? YYColor.t1 : YYColor.t2))
                    .frame(width: 16, height: 16)
                Text(title)
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(value)
                    .font(.yy(size: 11.5, weight: isCustom ? .semibold : .regular))
                    .foregroundStyle(isCustom ? accent : YYColor.t2)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(hovered ? hoverBg : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(YYMotion.quick, value: hovered)
    }
}

private struct MacTranslateEngineRow: View {
    let orb: TranslateBrandOrb.Source?
    let name: String
    let selected: Bool
    let accent: Color
    let hoverBg: Color
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let orb {
                    TranslateBrandOrb(source: orb, size: 16)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? accent : YYColor.t2)
                        .frame(width: 16, height: 16)
                }
                Text(name)
                    .font(.yy(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(accent)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(hovered ? hoverBg : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(YYMotion.quick, value: hovered)
    }
}

private struct MacTranslateLangRow: View {
    let title: String
    let subtitle: String?
    let selected: Bool
    let accent: Color
    let hoverBg: Color
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.yy(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(accent)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(hovered ? hoverBg : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(YYMotion.quick, value: hovered)
    }
}

private struct MacTranslateOptionRow: View {
    let icon: String
    let title: String
    let selected: Bool
    let accent: Color
    let hoverBg: Color
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: icon == "translate" ? 12.5 : 13, weight: .medium))
                    .foregroundStyle(selected ? accent : (hovered ? YYColor.t1 : YYColor.t2))
                    .frame(width: 16, height: 16, alignment: .center)
                Text(title)
                    .font(.yy(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(accent)
                    .frame(width: 14, height: 16)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(hovered ? hoverBg : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(YYMotion.quick, value: hovered)
        .animation(YYMotion.quick, value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
