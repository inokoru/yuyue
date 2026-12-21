#if os(iOS)
import SwiftUI
import YuyueCore

/// The reader's top-right `···` quick control bottom sheet:
/// 1. Screen brightness light-bar with a slim "Follow System" micro-switch header + 3 quick paper cards
/// 2. 2×2 core stage (left: compact charcoal toggle switches for Focus & Bilingual; right: AI Companion & Book Notes)
/// 3. Page turn animation strip + sound toggle
/// 4. Bottom 3-card (4-card for TXT) bookstore tool row (Replace Rules, Export Notes, Book Info, Encoding)
struct PhoneReaderMoreSheet: View {
    @Bindable var model: ReaderModel
    let openNotes: () -> Void
    let openInfo: () -> Void
    let openImmersiveSettings: () -> Void
    let openCompanion: () -> Void
    let openRules: () -> Void
    let openColorRules: () -> Void
    let openTxtLayout: () -> Void
    let exportMarkdown: () -> Void
    var openSearch: () -> Void = {}
    var openToolbarSettings: () -> Void = {}
    var openTranslateSettings: () -> Void = {}
    let dismiss: () -> Void

    @Environment(\.colorScheme) private var scheme
    @AppStorage(ReaderBrightness.followKey) private var followSystem = true
    @AppStorage(ReaderBrightness.valueKey) private var readerBrightness = 0.6
    @AppStorage(ReaderBrightness.eyeCareKey) private var eyeCare = false
    @AppStorage(PageTurnPrefs.key) private var pageTurnRaw = PageTurn.slide.rawValue
    @AppStorage(PageTurnPrefs.tapZoneKey) private var tapTurnZoneRaw = TapTurnZone.horizontal.rawValue
    @AppStorage(PageTurnPrefs.tapSwapKey) private var tapTurnSwap = false
    @AppStorage(PageTurnPrefs.soundKey) private var pageTurnSound = false
    @AppStorage(PageTurnPrefs.soundStyleKey) private var pageTurnSoundStyleRaw = PageTurnSoundStyle.softPaper.rawValue
    @AppStorage(PageTurnPrefs.hapticKey) private var pageTurnHaptic = false
    @AppStorage(EInk.key) private var einkOn = false
    @AppStorage(ChapterSummaryPrefs.showAtTopKey) private var showChapterSummaryAtTop = true
    @AppStorage(ReaderToolbarPrefs.topKey) private var toolbarTopRaw = ReaderToolbarPrefs.defaultTopRaw
    @AppStorage(TranslatePrefs.bilingualEngineKey) private var bilingualEngine = "auto"
    @AppStorage(ReaderToolbarPrefs.thumbKey) private var toolbarThumbRaw = ReaderToolbarPrefs.defaultThumbRaw
    @AppStorage(ReaderToolbarPrefs.thumbSideKey) private var toolbarThumbSideRaw = ReaderToolbarPrefs.defaultThumbSideRaw
    @State private var activeRuleCount = 0
    @State private var activeColorRuleCount = 0
    @State private var measuredHeight: CGFloat = 0
    @State private var dramaNotice: DramaUnavailableFeature?
    @State private var timerOpen = false
    @State private var engineSubpageOpen = false
    @State private var languageSubpageOpen = false

    private var dark: Bool { scheme == .dark }
    private var format: BookFormat? { model.detail?.summary.format }
    private var isPdf: Bool { format == .pdf }
    private var isTxt: Bool { format == .txt }
    private var showTranslate: Bool { !isPdf && format != .podcast }
    private var showTurn: Bool { model.effectiveMode == .paginated }
    private var resolvedPaper: PaperAppearance.Resolved { PaperAppearance.shared.resolve(model.settings) }
    private var toolbarConfig: ReaderToolbarConfig {
        ReaderToolbarPrefs.config(topRaw: toolbarTopRaw, thumbRaw: toolbarThumbRaw, thumbSideRaw: toolbarThumbSideRaw)
    }
    private var foldedDefaults: [ReaderTool] {
        ReaderToolbarPrefs.foldedDefaults(toolbarConfig)
    }
    private var estimatedHeight: CGFloat {
        let foldedExtra: CGFloat = foldedDefaults.isEmpty ? 0 : 48
        let toggleCount = (!einkOn ? 1 : 0) + 1 + (model.hasDialogue ? 1 : 0) + (model.chapterSummaries.isSupported ? 1 : 0)
        let toggleRows = (toggleCount + 1) / 2
        let coreHeight: CGFloat = CGFloat(toggleRows) * 60 + 114
        let translateExtra: CGFloat = showTranslate ? (model.translateProgress != nil ? 86 : 54) : 0
        let tapSwapExtra: CGFloat = TapTurnZone.of(tapTurnZoneRaw) == .vertical ? 0 : 48
        let turnExtra: CGFloat = showTurn ? ((einkOn ? 54 : (pageTurnSound ? 254 : 100)) + tapSwapExtra) : 0
        let headerAndFooter: CGFloat = einkOn ? 190 : 244
        return headerAndFooter + foldedExtra + coreHeight + translateExtra + turnExtra
    }
    private var sheetHeight: CGFloat {
        measuredHeight > 0 ? measuredHeight : estimatedHeight
    }

    // Palette tuned to warm paper-and-ink clarity matching the finalized prototype.
    private var sheetBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#1C1D20") : Color(hex: "#F4F1EA")) }
    private var cardBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#272930") : Color(hex: "#FFFFFF")) }
    private var insetBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#2F3137") : Color(hex: "#ECE8DF")) }
    private var recessedBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#212227") : Color(hex: "#E9E4DB")) }
    private var lightTrackBg: Color { einkOn ? YYColor.inset : (dark ? Color(hex: "#2C2E34") : Color(hex: "#E8E3D8")) }
    private var lightFillBg: Color { einkOn ? YYColor.card : (dark ? Color(hex: "#3A3D45") : Color(hex: "#FFFFFF")) }
    private var borderColor: Color { einkOn ? YYColor.t1 : (dark ? Color.white.opacity(0.08) : Color.black.opacity(0.075)) }
    private var ink: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#EDEDEE") : Color(hex: "#262523")) }
    private var ink2: Color { einkOn ? YYColor.t2 : (dark ? Color(hex: "#9A9895") : Color(hex: "#736E67")) }
    private var switchOnTrack: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#E6E4DF") : Color(hex: "#3B3936")) }
    private var switchOnKnob: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#1C1D20") : Color(hex: "#FFFFFF")) }
    private var switchOffTrack: Color { einkOn ? YYColor.line : (dark ? Color(hex: "#363840") : Color(hex: "#DDD8CE")) }
    private var iconActiveBg: Color { einkOn ? YYColor.inset : (dark ? Color(hex: "#343740") : Color(hex: "#F0ECE4")) }
    private var companionIconBg: Color { einkOn ? YYColor.inset : (dark ? Color(hex: "#303137") : Color(hex: "#F2EEE8")) }
    private var companionIconFg: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#D1C4B2") : Color(hex: "#6B5A46")) }
    private var notesNumFg: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#E2E0DA") : Color(hex: "#2F3339")) }
    private var strokeWidth: CGFloat { einkOn ? 1 : 0.5 }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            Group {
                if timerOpen {
                    ReaderTimerView(
                        player: model.player,
                        unit: format == .podcast ? String(localized: "集") : String(localized: "章"),
                        chapterMinutesLeft: model.chapterMinutesLeft,
                        initialTab: .rest,
                        backTitle: String(localized: "更多"),
                        onBack: {
                            withAnimation(YYMotion.standard) { timerOpen = false }
                        }
                    )
                    .padding(.top, 2)
                } else if languageSubpageOpen {
                    translateLanguageSubpage
                        .padding(.top, 2)
                } else if engineSubpageOpen {
                    translateEngineSubpage
                        .padding(.top, 2)
                } else {
                    VStack(spacing: 10) {
                        // 0. Auto-surfaced folded defaults (搜索 / 书签) when removed from both top bar and thumb orb
                        if !foldedDefaults.isEmpty {
                            foldedDefaultsRow
                        }

                        // 1. Brightness micro-header + full-width luminous light-bar + Day/Night
                        VStack(spacing: 8) {
                            brightnessSection
                            if !einkOn {
                                paperRow
                            }
                        }

                        // 2. Compact 2-column switches (Eye-Care, Focus, Bubbles, Chapter Summary) & Entries (AI Companion, Notes, Timer, Toolbar)
                        coreStage

                        // 3. Translation 3-mode strip (原文 / 对照 / 仅译文) + collapsible engine picker + Page Turn strip
                        if showTranslate {
                            translationStrip
                        }
                        if showTurn {
                            pageTurnStrip
                        }

                        // 4. Bottom 3-Card (4-Card for TXT) Bookstore Tool Footer
                        footerRow
                    }
                }
            }
            .animation(YYMotion.standard, value: timerOpen)
            .animation(YYMotion.standard, value: engineSubpageOpen)
            .animation(YYMotion.standard, value: languageSubpageOpen)
            .padding(.horizontal, 16)
            .padding(.top, YYUI.sheetGrabberTop)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                let rounded = ceil(h)
                if rounded > 0, abs(rounded - measuredHeight) > 0.5 {
                    measuredHeight = rounded
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(sheetBg.ignoresSafeArea())
        .presentationDetents([.height(sheetHeight)])
        .presentationDragIndicator(.visible)
        .presentationBackground(sheetBg)
        .presentationBackgroundInteraction(.enabled)
        .task(id: model.bookID) {
            guard !isPdf else { return }
            let mine = (try? model.core.replaceRules(book: model.bookID)) ?? []
            let shared = (try? model.core.replaceRules(book: nil)) ?? []
            activeRuleCount = mine.filter(\.enabled).count + shared.filter(\.enabled).count
            let colorMine = (try? model.core.colorRules(book: model.bookID)) ?? []
            let colorShared = (try? model.core.colorRules(book: nil)) ?? []
            activeColorRuleCount = colorMine.filter(\.enabled).count + colorShared.filter(\.enabled).count
        }
        .dramaUnavailableAlert($dramaNotice)
    }

    // MARK: 0. Folded Defaults & Customize Row

    private var foldedDefaultsRow: some View {
        HStack(spacing: 8) {
            Text("已收起")
                .font(.yy(size: 11, weight: .medium))
                .foregroundStyle(ink2)
                .padding(.leading, 4)
            ForEach(foldedDefaults) { tool in
                let bookmarked = tool == .bookmark && model.bookmarkHere != nil
                Button {
                    switch tool {
                    case .search:
                        dismiss()
                        openSearch()
                    case .bookmark:
                        model.toggleBookmark()
                    default:
                        break
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: bookmarked ? "bookmark.fill" : tool.sfSymbol)
                            .font(.yy(size: 13, weight: .medium))
                            .foregroundStyle(bookmarked && !einkOn ? YYTint.standard.accent : ink)
                        Text(bookmarked ? String(localized: "已加书签") : tool.title)
                            .font(.yy(size: 12, weight: .semibold))
                            .foregroundStyle(bookmarked && !einkOn ? YYTint.standard.accent : ink)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(cardBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
            }
        }
    }

    // MARK: 1. Brightness & Papers

    private var brightnessSection: some View {
        VStack(spacing: 6) {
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
                        MoreMiniSwitch(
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
                .accessibilityLabel(Text("亮度跟随系统"))
                .accessibilityValue(Text(followSystem ? "已开启" : "已关闭"))
            }
            .padding(.horizontal, 4)

            // Full-width 48pt horizontal light-bar
            let displayFraction = min(max(followSystem ? 0.78 : readerBrightness, 0.05), 1.0)
            let pct = Int((min(max(readerBrightness, 0.05), 1.0) * 100).rounded())
            GeometryReader { g in
                let innerWidth = max(0, g.size.width - 4)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(lightTrackBg)
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(lightFillBg)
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
                    .padding(.horizontal, 14)
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
                .contentShape(.rect)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(value.location.x / max(1, g.size.width), 0), 1)
                            if followSystem { followSystem = false }
                            readerBrightness = min(max(0.05 + ratio * 0.95, 0.05), 1.0)
                        }
                )
            }
            .frame(height: 48)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("屏幕亮度"))
            .accessibilityValue(Text(followSystem ? String(localized: "跟随系统") : "\(pct)%"))
            .accessibilityAdjustableAction { direction in
                followSystem = false
                switch direction {
                case .increment: readerBrightness = min(1.0, readerBrightness + 0.1)
                case .decrement: readerBrightness = max(0.05, readerBrightness - 0.1)
                @unknown default: break
                }
            }
        }
    }

    private var paperRow: some View {
        let isDark = resolvedPaper.isDark
        let items: [(String, String, Bool)] = [
            (String(localized: "日间"), "sun.max", false),
            (String(localized: "夜间"), "moon", true),
        ]
        return HStack(spacing: 8) {
            ForEach(items, id: \.2) { label, icon, wantDark in
                let selected = isDark == wantDark
                Button {
                    if isDark != wantDark {
                        PaperAppearance.shared.togglePolarity(in: model.settings) { model.update($0) }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: icon)
                            .font(.yy(size: 14, weight: .medium))
                            .foregroundStyle(selected ? ink : ink2)
                        Text(label)
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(selected ? ink : ink2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(selected ? cardBg : recessedBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(selected ? borderColor : .clear, lineWidth: 0.5)
                    )
                    .shadow(color: selected ? .black.opacity(0.08) : .clear, radius: 4, y: 2)
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: 2. Core Switches & Entries

    private struct CompactToggleItem: Identifiable {
        let id: String
        let icon: String
        let title: String
        let accessibilityLabel: String
        let subtitle: String
        let isOn: Bool
        let onTap: () -> Void
        let onLongPress: (() -> Void)?
    }

    private var compactToggleItems: [CompactToggleItem] {
        var items: [CompactToggleItem] = []
        if !einkOn {
            items.append(CompactToggleItem(
                id: "eyeCare",
                icon: "eye",
                title: String(localized: "护眼柔光"),
                accessibilityLabel: String(localized: "护眼柔光"),
                subtitle: eyeCare ? String(localized: "已开启") : String(localized: "暖色滤蓝光"),
                isOn: eyeCare,
                onTap: { eyeCare.toggle() },
                onLongPress: nil
            ))
        }
        items.append(CompactToggleItem(
            id: "immersive",
            icon: "viewfinder",
            title: String(localized: "沉浸阅读"),
            accessibilityLabel: String(localized: "沉浸阅读"),
            subtitle: model.immersive ? String(localized: "已开启") : String(localized: "无打扰模式"),
            isOn: model.immersive,
            onTap: {
                model.chromeShown = false
                model.immersive.toggle()
            },
            onLongPress: {
                dismiss()
                openImmersiveSettings()
            }
        ))
        if model.hasDialogue {
            let bubblesOn = !DramaSynth.temporarilyUnavailable && model.bubbles
            items.append(CompactToggleItem(
                id: "bubbles",
                icon: "bubble.left.and.bubble.right",
                title: String(localized: "对话气泡"),
                accessibilityLabel: String(localized: "对话气泡"),
                subtitle: bubblesOn ? String(localized: "已开启") : String(localized: "聊天气泡"),
                isOn: bubblesOn,
                onTap: {
                    if DramaSynth.temporarilyUnavailable {
                        dramaNotice = .bubbles
                    } else {
                        model.bubbles.toggle()
                    }
                },
                onLongPress: nil
            ))
        }
        if model.chapterSummaries.isSupported {
            items.append(CompactToggleItem(
                id: "chapterSummary",
                icon: "text.alignleft",
                title: String(localized: "章首摘要"),
                accessibilityLabel: String(localized: "章首显示摘要"),
                subtitle: showChapterSummaryAtTop ? String(localized: "已开启") : String(localized: "章节开头"),
                isOn: showChapterSummaryAtTop,
                onTap: { ChapterSummaryPrefs.setShowAtTop(!showChapterSummaryAtTop) },
                onLongPress: nil
            ))
        }
        return items
    }

    private var coreStage: some View {
        let toggles = compactToggleItems
        let togglePairs = stride(from: 0, to: toggles.count, by: 2).map { i in
            Array(toggles[i ..< min(i + 2, toggles.count)])
        }
        let timerActive = ReaderTimerSummary.isAnyActive(player: model.player)
        let timerUnit = format == .podcast ? String(localized: "集") : String(localized: "章")
        let timerDetail = ReaderTimerSummary.unifiedDetail(player: model.player, unit: timerUnit)
        let activeTint = einkOn ? ink : YYTint.standard.accent

        return VStack(spacing: 8) {
            // Compact 2-column grid for reading switches (Eye-Care, Focus, Bubbles, Chapter Summary)
            ForEach(Array(togglePairs.enumerated()), id: \.offset) { _, pair in
                HStack(spacing: 8) {
                    ForEach(pair) { item in
                        switchCard(
                            icon: item.icon,
                            title: item.title,
                            accessibilityLabel: item.accessibilityLabel,
                            subtitle: item.subtitle,
                            isOn: item.isOn,
                            onTap: item.onTap,
                            onLongPress: item.onLongPress
                        )
                    }
                }
            }

            // Book Entries (AI Companion + Book Notes)
            HStack(spacing: 8) {
                if !isPdf {
                    Button {
                        dismiss()
                        openCompanion()
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "sparkle")
                                .font(.yy(size: 14, weight: .medium))
                                .foregroundStyle(companionIconFg)
                                .frame(width: 30, height: 30)
                                .background(companionIconBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("AI 书伴")
                                    .font(.yy(size: 12, weight: .semibold))
                                    .foregroundStyle(ink)
                                    .lineLimit(1)
                                Text("总结 · 追问")
                                    .font(.yy(size: 10.5))
                                    .foregroundStyle(ink2)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 11)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.97))
                }

                Button {
                    dismiss()
                    openNotes()
                } label: {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("本书笔记")
                                .font(.yy(size: 12, weight: .semibold))
                                .foregroundStyle(ink)
                                .lineLimit(1)
                            Text("划线与想法")
                                .font(.yy(size: 10.5))
                                .foregroundStyle(ink2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text("\(model.marks.count)")
                            .font(YYUI.serif(19, .bold))
                            .monospacedDigit()
                            .foregroundStyle(notesNumFg)
                    }
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
                }
                .buttonStyle(YYPressStyle(scale: 0.97))
            }

            // Utility Entries (Timer + Customize Reader Toolbar)
            HStack(spacing: 8) {
                compactNavCard(
                    icon: "timer",
                    iconTint: timerActive ? activeTint : ink2,
                    iconBg: timerActive && !einkOn ? YYTint.standard.accentSoft : insetBg,
                    title: String(localized: "定时"),
                    subtitle: timerActive ? timerDetail : String(localized: "睡眠 · 休息"),
                    subtitleTint: timerActive ? activeTint : ink2,
                    subtitleBold: timerActive
                ) {
                    withAnimation(YYMotion.standard) { timerOpen = true }
                }

                compactNavCard(
                    icon: "slider.horizontal.3",
                    iconTint: ink2,
                    iconBg: insetBg,
                    title: String(localized: "自定义阅读栏"),
                    subtitle: ReaderToolbarPrefs.summary(toolbarConfig),
                    subtitleTint: ink2,
                    subtitleBold: false
                ) {
                    dismiss()
                    openToolbarSettings()
                }
            }
        }
    }

    private func compactNavCard(
        icon: String,
        iconTint: Color,
        iconBg: Color,
        title: String,
        subtitle: String,
        subtitleTint: Color,
        subtitleBold: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.yy(size: 13.5, weight: .medium))
                    .foregroundStyle(iconTint)
                    .frame(width: 28, height: 28)
                    .background(iconBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.yy(size: 12, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(subtitle)
                        .font(.yy(size: 10.5, weight: subtitleBold ? .semibold : .regular))
                        .foregroundStyle(subtitleTint)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(ink2)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.97))
    }

    private var translationStrip: some View {
        let modes: [(TranslateMode, String)] = [
            (.off, String(localized: "原文")),
            (.bilingual, String(localized: "对照")),
            (.only, String(localized: "仅译文")),
        ]
        let engines = MultiEngineTranslator.bilingualEngineOptions(core: model.core)
        let currentEngine = bilingualEngine
        let activeEngine = engines.first(where: { $0.id == currentEngine })
        let enginePinned = currentEngine != "auto"
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("译文")
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(ink2)
                    .padding(.leading, 4)
                HStack(spacing: 3) {
                    ForEach(modes, id: \.0.rawValue) { mode, label in
                        let on = model.translateMode == mode
                        Button {
                            withAnimation(YYMotion.standard) {
                                model.setTranslateMode(mode)
                            }
                        } label: {
                            Text(label)
                                .font(.yy(size: 12, weight: on ? .semibold : .medium))
                                .foregroundStyle(on ? ink : ink2)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(on ? cardBg : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .shadow(color: on ? .black.opacity(0.07) : .clear, radius: 1.5, y: 1)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(insetBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                Button {
                    withAnimation(YYMotion.standard) { engineSubpageOpen = true }
                } label: {
                    Group {
                        if let orb = activeEngine?.orb {
                            TranslateBrandOrb(source: orb, size: 16)
                        } else {
                            Image(systemName: "gearshape")
                                .font(.yy(size: 13.5, weight: .medium))
                                .foregroundStyle(enginePinned && !einkOn ? YYTint.standard.accent : ink2)
                        }
                    }
                    .frame(width: 34, height: 32)
                    .background(
                        enginePinned && !einkOn ? YYTint.standard.accentSoft : insetBg,
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(enginePinned && !einkOn ? YYTint.standard.accent.opacity(0.35) : .clear, lineWidth: 0.5)
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel(Text("翻译引擎"))
                .accessibilityValue(Text(activeEngine?.name ?? String(localized: "自动选择（免费优先）")))
            }
            .padding(.horizontal, 8)
            .frame(height: 44)

            if let prog = model.translateProgress {
                Rectangle()
                    .fill(borderColor)
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.7)
                        .tint(einkOn ? ink : YYTint.standard.accent)
                        .frame(width: 14, height: 14)
                    Text(
                        prog.total > 0
                            ? String(localized: "正在翻译为 \(prog.targetLabel) · \(prog.engineName) \(prog.completed)/\(prog.total)")
                            : String(localized: "正在翻译为 \(prog.targetLabel) · \(prog.engineName)…")
                    )
                    .font(.yy(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(einkOn ? ink : YYTint.standard.accent)
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(YYMotion.standard) { model.setTranslateMode(.off) }
                    } label: {
                        Text("停止")
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(ink2)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(cardBg, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
        .animation(YYMotion.standard, value: model.translateProgress != nil)
    }

    private var translateDirectionHint: String {
        model.resolvedBilingualTarget().headerTitle
    }

    private var translateEngineSubpage: some View {
        let providers = MultiEngineTranslator.enabledProviders(core: model.core)
        let aiReady = CompanionConfig.current.isReady
        let currentEngine = bilingualEngine
        let accent = einkOn ? ink : YYTint.standard.accent
        let resolved = model.resolvedBilingualTarget()

        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Text("翻译引擎")
                    .font(.yy(size: 14, weight: .semibold))
                    .foregroundStyle(ink)
                HStack {
                    Button {
                        withAnimation(YYMotion.standard) { engineSubpageOpen = false }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.yy(size: 12, weight: .semibold))
                            Text("更多")
                                .font(.yy(size: 13, weight: .medium))
                        }
                        .foregroundStyle(accent)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                    Spacer()
                    Button {
                        dismiss()
                        openTranslateSettings()
                    } label: {
                        Text("管理")
                            .font(.yy(size: 13, weight: .medium))
                            .foregroundStyle(accent)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                }
            }

            Button {
                withAnimation(YYMotion.standard) { languageSubpageOpen = true }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "globe")
                        .font(.yy(size: 13.5, weight: .medium))
                        .foregroundStyle(model.translateTargetLang == "auto" ? ink2 : accent)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("目标语言")
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(ink)
                        Text(translateDirectionHint)
                            .font(.yy(size: 11))
                            .foregroundStyle(ink2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(resolved.activeLabel)
                        .font(.yy(size: 12, weight: model.translateTargetLang == "auto" ? .regular : .semibold))
                        .foregroundStyle(model.translateTargetLang == "auto" ? ink2 : accent)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ink2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
                .contentShape(.rect)
            }
            .buttonStyle(YYPressStyle(scale: 0.98))

            VStack(spacing: 0) {
                engineOptionRow(
                    id: "auto",
                    orb: nil,
                    name: String(localized: "自动选择（免费优先）"),
                    badge: nil,
                    subtitle: (!model.isForeign && aiReady)
                        ? String(localized: "中文书优先书伴白话，外文按顺序调用免费引擎")
                        : String(localized: "按顺序自动调用已启用的免费引擎"),
                    selected: currentEngine == "auto",
                    accent: accent
                )

                ForEach(providers, id: \.id) { prov in
                    Rectangle().fill(borderColor).frame(height: 0.5).padding(.leading, 48)
                    engineOptionRow(
                        id: prov.id,
                        orb: .provider(prov.kind),
                        name: prov.name,
                        badge: translateProviderPricing(kind: prov.kind),
                        subtitle: translateProviderSubtitle(prov),
                        selected: currentEngine == prov.id,
                        accent: accent
                    )
                }

                if aiReady {
                    Rectangle().fill(borderColor).frame(height: 0.5).padding(.leading, 48)
                    engineOptionRow(
                        id: "companion_ai",
                        orb: .companionAI,
                        name: String(localized: "书伴 AI（\(CompanionConfig.current.provider.title)）"),
                        badge: nil,
                        subtitle: String(localized: "支持文言译白话与文学精翻"),
                        selected: currentEngine == "companion_ai",
                        accent: accent
                    )
                }
            }
            .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))

            Button {
                dismiss()
                openTranslateSettings()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.yy(size: 13.5, weight: .medium))
                        .foregroundStyle(ink2)
                        .frame(width: 20)
                    Text("管理翻译引擎与目标语言")
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(ink)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ink2)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(cardBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
                .contentShape(.rect)
            }
            .buttonStyle(YYPressStyle(scale: 0.98))
        }
    }

    private var translateLanguageSubpage: some View {
        let langs = translateSupportedLanguages()
        let resolved = model.resolvedBilingualTarget()
        let canUseBaihua = !model.isForeign && CompanionConfig.current.isReady
        let current = model.translateTargetLang
        let accent = einkOn ? ink : YYTint.standard.accent

        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Text("目标语言")
                    .font(.yy(size: 14, weight: .semibold))
                    .foregroundStyle(ink)
                HStack {
                    Button {
                        withAnimation(YYMotion.standard) { languageSubpageOpen = false }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.yy(size: 12, weight: .semibold))
                            Text("翻译引擎")
                                .font(.yy(size: 13, weight: .medium))
                        }
                        .foregroundStyle(accent)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                    Spacer()
                }
            }

            VStack(spacing: 0) {
                languageOptionRow(
                    title: String(localized: "自动（跟随默认）"),
                    subtitle: resolved.defaultLabel,
                    selected: current == "auto",
                    accent: accent
                ) {
                    model.selectTranslateTargetLang("auto")
                    withAnimation(YYMotion.standard) { languageSubpageOpen = false }
                }

                if canUseBaihua {
                    Rectangle().fill(borderColor).frame(height: 0.5).padding(.leading, 14)
                    languageOptionRow(
                        title: String(localized: "现代白话文"),
                        subtitle: String(localized: "书伴 AI"),
                        selected: current == "zh-baihua",
                        accent: accent
                    ) {
                        model.selectTranslateTargetLang("zh-baihua")
                        withAnimation(YYMotion.standard) { languageSubpageOpen = false }
                    }
                }

                ForEach(langs, id: \.code) { lang in
                    Rectangle().fill(borderColor).frame(height: 0.5).padding(.leading, 14)
                    languageOptionRow(
                        title: lang.nativeName,
                        subtitle: lang.nativeName == lang.displayName ? nil : lang.displayName,
                        selected: current == lang.code,
                        accent: accent
                    ) {
                        model.selectTranslateTargetLang(lang.code)
                        withAnimation(YYMotion.standard) { languageSubpageOpen = false }
                    }
                }
            }
            .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
        }
    }

    private func languageOptionRow(
        title: String,
        subtitle: String?,
        selected: Bool,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.yy(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.yy(size: 11.5))
                        .foregroundStyle(ink2)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 42)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func engineOptionRow(
        id: String,
        orb: TranslateBrandOrb.Source?,
        name: String,
        badge: TranslatePricingInfo?,
        subtitle: String,
        selected: Bool,
        accent: Color
    ) -> some View {
        Button {
            model.selectBilingualEngine(id)
        } label: {
            HStack(spacing: 10) {
                if let orb {
                    TranslateBrandOrb(source: orb, size: 24)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? accent : ink2)
                        .frame(width: 24, height: 24)
                        .background(selected && !einkOn ? YYTint.standard.accentSoft : insetBg, in: .circle)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(name)
                            .font(.yy(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                        if let badge {
                            TranslatePricingBadge(info: badge, compact: true)
                        }
                    }
                    Text(subtitle)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(ink2)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected ? accent : ink2.opacity(0.35))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func switchCard(
        icon: String,
        title: String,
        accessibilityLabel: String? = nil,
        subtitle: String,
        isOn: Bool,
        onTap: @escaping () -> Void,
        onLongPress: (() -> Void)?
    ) -> some View {
        let a11yLabel = accessibilityLabel ?? title
        let content = HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.yy(size: 13.5, weight: .medium))
                .foregroundStyle(isOn ? ink : ink2)
                .frame(width: 28, height: 28)
                .background(isOn ? iconActiveBg : insetBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(subtitle)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            MoreMiniSwitch(
                isOn: isOn,
                onTrack: switchOnTrack,
                onKnob: switchOnKnob,
                offTrack: switchOffTrack
            )
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
        .contentShape(.rect)

        if let onLongPress {
            content
                .onTapGesture(perform: onTap)
                .onLongPressGesture(perform: onLongPress)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(a11yLabel))
                .accessibilityValue(Text(subtitle))
                .accessibilityAddTraits(.isButton)
        } else {
            Button(action: onTap) { content }
                .buttonStyle(YYPressStyle(scale: 0.97))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(a11yLabel))
                .accessibilityValue(Text(subtitle))
        }
    }

    // MARK: 3. Page Turn Strip + Sound

    private var pageTurnStrip: some View {
        let current = PageTurn.of(pageTurnRaw)
        let currentTapZone = TapTurnZone.of(tapTurnZoneRaw)
        let turns: [(PageTurn, String)] = [
            (.slide, String(localized: "滑动")),
            (.cover, String(localized: "覆盖")),
            (.curl, String(localized: "仿真")),
            (.none, String(localized: "无")),
        ]
        return VStack(spacing: 0) {
            if !einkOn {
                HStack(spacing: 8) {
                    Text("翻页")
                        .font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(ink2)
                        .padding(.leading, 4)
                    HStack(spacing: 3) {
                        ForEach(turns, id: \.0.rawValue) { pt, label in
                            let on = current == pt
                            Button {
                                pageTurnRaw = pt.rawValue
                                model.pager.pageTurn = pt
                            } label: {
                                Text(label)
                                    .font(.yy(size: 12, weight: on ? .semibold : .medium))
                                    .foregroundStyle(on ? ink : ink2)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 28)
                                    .background(on ? cardBg : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .shadow(color: on ? .black.opacity(0.07) : .clear, radius: 1.5, y: 1)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(insetBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                    Button {
                        let next = !pageTurnHaptic
                        pageTurnHaptic = next
                        if next {
                            PageTurnHaptics.shared.preview()
                        }
                    } label: {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .font(.yy(size: 13.5, weight: .medium))
                            .foregroundStyle(pageTurnHaptic ? YYTint.standard.accent : ink2)
                            .frame(width: 34, height: 32)
                            .background(pageTurnHaptic ? YYTint.standard.accentSoft : insetBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(pageTurnHaptic ? YYTint.standard.accent.opacity(0.35) : .clear, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(Text("翻页轻震"))
                    .accessibilityValue(Text(pageTurnHaptic ? "已开启" : "已关闭"))

                    Button {
                        let next = !pageTurnSound
                        pageTurnSound = next
                        if next {
                            PageTurnSound.shared.previewSelection(pageTurnSoundStyleRaw)
                        }
                    } label: {
                        Image(systemName: pageTurnSound ? "speaker.wave.2" : "speaker.slash")
                            .font(.yy(size: 13.5, weight: .medium))
                            .foregroundStyle(pageTurnSound ? YYTint.standard.accent : ink2)
                            .frame(width: 34, height: 32)
                            .background(pageTurnSound ? YYTint.standard.accentSoft : insetBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(pageTurnSound ? YYTint.standard.accent.opacity(0.35) : .clear, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(Text("翻页音效"))
                    .accessibilityValue(Text(pageTurnSound ? PageTurnPrefs.displayName(for: pageTurnSoundStyleRaw) : String(localized: "已关闭")))
                }
                .padding(.horizontal, 8)
                .frame(height: 46)

                Rectangle()
                    .fill(borderColor)
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)
            }

            HStack(spacing: 8) {
                Text("点击翻页")
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(ink2)
                    .padding(.leading, 4)
                HStack(spacing: 3) {
                    ForEach(TapTurnZone.allCases, id: \.rawValue) { zone in
                        let on = currentTapZone == zone
                        Button {
                            PageTurnPrefs.setTapZone(zone)
                        } label: {
                            Text(zone.title)
                                .font(.yy(size: 11.5, weight: on ? .semibold : .medium))
                                .foregroundStyle(on ? ink : ink2)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 26)
                                .background(on ? cardBg : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .shadow(color: on && !einkOn ? .black.opacity(0.07) : .clear, radius: 1.5, y: 1)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(insetBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(.horizontal, 8)
            .frame(height: 44)

            if currentTapZone != .vertical {
                Rectangle()
                    .fill(borderColor)
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)
                Button {
                    PageTurnPrefs.setTapSwap(!tapTurnSwap)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("左右点击互换")
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(ink)
                            Text("点击左侧翻到下一页，适合左手阅读")
                                .font(.yy(size: 10))
                                .foregroundStyle(ink2)
                        }
                        .padding(.leading, 4)
                        Spacer(minLength: 8)
                        MoreMiniSwitch(
                            isOn: tapTurnSwap,
                            onTrack: switchOnTrack,
                            onKnob: switchOnKnob,
                            offTrack: switchOffTrack
                        )
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("左右点击互换"))
                .accessibilityValue(Text(tapTurnSwap ? "已开启" : "已关闭"))
                .transition(.opacity)
            }

            if !einkOn, pageTurnSound {
                Rectangle()
                    .fill(borderColor)
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("翻页音效")
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(ink2)
                        Spacer()
                        Text("点按试听")
                            .font(.yy(size: 10.5))
                            .foregroundStyle(ink2.opacity(0.8))
                    }
                    .padding(.horizontal, 2)
                    PageTurnSoundStyleGrid(
                        selectedRaw: $pageTurnSoundStyleRaw,
                        showSubtitle: false,
                        compact: false,
                        cardBg: cardBg,
                        insetBg: insetBg,
                        ink: ink,
                        ink2: ink2,
                        borderColor: borderColor,
                        eink: einkOn
                    )
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(cardBg, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
        .animation(YYMotion.standard, value: pageTurnSound)
        .animation(YYMotion.standard, value: currentTapZone == .vertical)
    }

    // MARK: 4. Bookstore Tool Footer Cards

    private var footerRow: some View {
        let pctRead = min(max(Int((model.bookFraction * 100).rounded()), 0), 100)
        let formatName: String = switch format {
        case .epub: "EPUB"
        case .txt: "TXT"
        case .markdown: "Markdown"
        case .pdf: "PDF"
        default: "BOOK"
        }
        return HStack(spacing: 8) {
            if !isPdf {
                footerToolCard(
                    icon: "arrow.left.arrow.right",
                    title: String(localized: "替换规则"),
                    subtitle: activeRuleCount > 0 ? String(localized: "\(activeRuleCount) 条生效") : String(localized: "去广告 · 读音"),
                    accent: false
                ) {
                    dismiss()
                    openRules()
                }
                footerToolCard(
                    icon: "paintbrush",
                    title: String(localized: "着色规则"),
                    subtitle: activeColorRuleCount > 0 ? String(localized: "\(activeColorRuleCount) 条生效") : String(localized: "引号 · 词句"),
                    accent: false
                ) {
                    dismiss()
                    openColorRules()
                }
            }

            Menu {
                Button("Markdown", systemImage: "doc.plaintext") {
                    dismiss()
                    exportMarkdown()
                }
                Divider()
                NoteSendItems(sender: model.noteSender, books: {
                    guard let library = model.library else { return [] }
                    return NotedBook.load(library, only: [model.bookID]).map(\.export)
                }, book: model.detail?.summary)
            } label: {
                footerToolCardLabel(
                    icon: "square.and.arrow.up",
                    title: String(localized: "导出笔记"),
                    subtitle: String(localized: "MD · 分享"),
                    accent: true
                )
            }
            .buttonStyle(.plain)

            footerToolCard(
                icon: "info.circle",
                title: String(localized: "书的信息"),
                subtitle: "\(formatName) · \(pctRead)%",
                accent: false
            ) {
                dismiss()
                openInfo()
            }

            if isTxt {
                footerToolCard(
                    icon: "doc.text.magnifyingglass",
                    title: String(localized: "编码目录"),
                    subtitle: String(localized: "乱码 · 章节"),
                    accent: false
                ) {
                    dismiss()
                    openTxtLayout()
                }
            }
        }
    }

    private func footerToolCard(
        icon: String,
        title: String,
        subtitle: String,
        accent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            footerToolCardLabel(icon: icon, title: title, subtitle: subtitle, accent: accent)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }

    private func footerToolCardLabel(
        icon: String,
        title: String,
        subtitle: String,
        accent: Bool
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.yy(size: 13, weight: .medium))
                .foregroundStyle(accent && !einkOn ? YYTint.standard.accent : ink)
                .frame(width: 28, height: 28)
                .background(accent && !einkOn ? YYTint.standard.accentSoft : insetBg, in: Circle())
            Text(title)
                .font(.yy(size: 11, weight: .semibold))
                .foregroundStyle(ink)
                .lineLimit(1)
            Text(subtitle)
                .font(.yy(size: 10))
                .foregroundStyle(ink2)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 68)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(borderColor, lineWidth: strokeWidth))
    }
}

private struct MoreMiniSwitch: View {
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
                .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                .frame(width: 16, height: 16)
                .padding(2)
        }
        .frame(width: 34, height: 20)
        .animation(YYMotion.quick, value: isOn)
    }
}
#endif
