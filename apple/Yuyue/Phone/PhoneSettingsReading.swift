#if os(iOS)
import SwiftUI
@preconcurrency import Translation
import UIKit
import YuyueCore

// MARK: - 外观

/// 外观: light, dark or the system's; 墨蓝 or 墨黑; app icon; and a look at both.
struct PhoneAppearance: View {
    var collectionCount: Int = 0
    @AppStorage(AppAppearance.key) private var mode = AppAppearance.system
    @AppStorage("shelf.showProgress") private var showProgress = true
    @AppStorage("shelf.coverSize") private var coverSize = 100.0
    @AppStorage(ShelfStylePrefs.viewKey) private var viewStyleRaw = ShelfViewStyle.grid.rawValue
    @AppStorage(ShelfStylePrefs.woodKey) private var woodLedge = false
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage(LiquidGlass.key) private var liquid = false
    @AppStorage(BottomNavPrefs.key) private var bottomTabsRaw = BottomNavPrefs.defaultRaw
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var activeIcon = AppIconChoice.currentIOS
    @State private var switchingTo: AppIconChoice?
    @State private var iconError = false
    @State private var iconErrorDismissTask: Task<Void, Never>?
    private var tint: YYTint { YYTint.all.first { $0.id == tintID } ?? .byDefault }
    private var typography: UITypography { UITypography.shared }

    var body: some View {
        YYPage {
            PhoneSettingsLead(String(localized: "应用界面的外观、字体与文字大小；书页纸色在「阅读」或 Aa 中设置"))
                .padding(.bottom, YYUI.s(12))
            YYGroup {
                VStack(alignment: .leading, spacing: YYUI.s(10)) {
                    Text("界面").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                    HStack(spacing: YYUI.s(10)) {
                        ForEach(AppAppearance.allCases) { m in modeTile(m) }
                    }
                }
                .padding(.vertical, YYUI.s(12))
            }
            .padding(.bottom, YYUI.s(12))
            YYGroup {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("主题色").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("用于按钮、开关与进度标记").font(YYUI.font(10)).foregroundStyle(YYColor.t2)
                    }
                    Spacer(minLength: YYUI.s(6))
                    HStack(spacing: YYUI.s(6)) { ForEach(YYTint.all) { t in tintChoice(t) } }
                }
                .padding(.vertical, YYUI.s(12))
            }
            YYGroup {
                PhoneFontTiles(
                    selected: typography.fontID,
                    titled: true,
                    title: String(localized: "界面字体"),
                    detail: String(localized: "用于书架、设置与控制栏；书页正文排版在「阅读」或 Aa 中设置"),
                    fallbackID: UITypography.defaultFontID,
                    isUIFont: true
                ) { id in
                    typography.setFont(id)
                }
                VStack(alignment: .leading, spacing: YYUI.s(10)) {
                    HStack(alignment: .center, spacing: YYUI.s(8)) {
                        VStack(alignment: .leading, spacing: YYUI.s(2)) {
                            Text("文字大小").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                            Text(typography.followSystem ? String(localized: "当前跟随系统字号；拨动刻度可单独指定") : String(localized: "调整书架、设置与控制栏的文字大小"))
                                .font(YYUI.font(10)).foregroundStyle(YYColor.t2)
                        }
                        Spacer(minLength: YYUI.s(8))
                        HStack(spacing: YYUI.s(6)) {
                            Text("跟随系统").font(YYUI.font(10.5)).foregroundStyle(YYColor.t2)
                            Toggle(
                                String(localized: "跟随系统"),
                                isOn: Binding(
                                    get: { typography.followSystem },
                                    set: { typography.setFollowSystem($0) }
                                )
                            )
                            .labelsHidden()
                            .tint(YYTint.standard.fill)
                        }
                    }
                    YYTextSizeSlider(
                        selectedIndex: UITypography.stopIndex(
                            for: typography.followSystem ? Double(TextScale.shared.systemFactor) : typography.userScale
                        ),
                        dimmed: typography.followSystem,
                        accent: YYTint.standard.fill
                    ) { idx in
                        typography.setStopIndex(idx)
                    }
                }
                .padding(.vertical, YYUI.s(10))
            }
            .padding(.top, YYUI.s(12))
            if UIApplication.shared.supportsAlternateIcons {
                appIconCard
                    .padding(.top, YYUI.s(12))
            }
            YYGroup {
                VStack(alignment: .leading, spacing: YYUI.s(8)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("书架封面大小").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("随屏幕宽度自动排布").font(YYUI.font(10)).foregroundStyle(YYColor.t2)
                    }
                    HStack(spacing: YYUI.s(10)) {
                        RoundedRectangle(cornerRadius: 1.5).fill(YYColor.tint).frame(width: 8, height: 11)
                        Slider(value: $coverSize, in: 80 ... 130, step: 10).tint(YYTint.standard.fill)
                            .accessibilityLabel(Text("书架封面大小"))
                        RoundedRectangle(cornerRadius: 2).fill(YYColor.tint).frame(width: 11, height: 16)
                    }
                }
                .padding(.vertical, YYUI.s(10))
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("封面下显示进度").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("关闭后仅显示书名").font(YYUI.font(10)).foregroundStyle(YYColor.t2)
                    }
                    Spacer(minLength: YYUI.s(8))
                    YYSwitch(isOn: $showProgress, label: String(localized: "封面下显示进度"))
                }
                .padding(.vertical, YYUI.s(10))
                YYRow(title: String(localized: "书架样式")) {
                    YYSegments(
                        items: [
                            (ShelfViewStyle.grid, String(localized: "封面")),
                            (.list, String(localized: "列表")),
                            (.spine, String(localized: "书脊")),
                        ],
                        selection: Binding(get: { ShelfViewStyle.of(viewStyleRaw) }, set: { viewStyleRaw = $0.rawValue }),
                        small: true
                    )
                    .fixedSize()
                }
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("浅木层板").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("为书架每排加上浅木层板与柔和投影").font(YYUI.font(10)).foregroundStyle(YYColor.t2)
                    }
                    Spacer(minLength: YYUI.s(8))
                    YYSwitch(isOn: $woodLedge, label: String(localized: "浅木层板"))
                }
                .padding(.vertical, YYUI.s(10))
            }
            .padding(.top, YYUI.s(12))
            YYGroup {
                NavigationLink { PhoneBottomNavSettings(collectionCount: collectionCount) } label: {
                    YYRow(String(localized: "底部导航"), icon: "dock.rectangle", value: BottomNavPrefs.summary(bottomTabsRaw), chevron: true)
                }
                .buttonStyle(.plain)
                if LiquidGlass.supported {
                    HStack(spacing: YYUI.s(10)) {
                        VStack(alignment: .leading, spacing: YYUI.s(2)) {
                            Text("液态玻璃效果").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                            Text("浮动工具栏与提示条使用系统液态玻璃，关闭则为毛玻璃").font(YYUI.font(10)).foregroundStyle(YYColor.t2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: YYUI.s(8))
                        YYSwitch(isOn: $liquid, label: String(localized: "液态玻璃效果"))
                    }
                    .padding(.vertical, YYUI.s(10))
                }
            }
            .padding(.top, YYUI.s(12))
        }
        .navigationTitle("外观")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if switchingTo == nil {
                activeIcon = AppIconChoice.currentIOS
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, switchingTo == nil {
                activeIcon = AppIconChoice.currentIOS
            }
        }
        .onDisappear {
            iconErrorDismissTask?.cancel()
            iconErrorDismissTask = nil
        }
        .animation(YYMotion.quick, value: tintID)
        .animation(YYMotion.quick, value: activeIcon)
        .animation(YYMotion.quick, value: iconError)
        .animation(YYMotion.quick, value: switchingTo)
        .animation(YYMotion.standard, value: mode)
    }

    private var appIconCard: some View {
        let columnCount = horizontalSizeClass == .regular ? AppIconChoice.allCases.count : 3
        let columns = Array(repeating: GridItem(.flexible(), spacing: YYUI.s(10)), count: columnCount)

        return YYGroup {
            VStack(alignment: .leading, spacing: YYUI.s(12)) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text("应用图标")
                            .font(YYUI.font(11.5, .medium))
                            .foregroundStyle(YYColor.t1)
                        Text("点击即可更换主屏幕图标")
                            .font(YYUI.font(10))
                            .foregroundStyle(YYColor.t2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: YYUI.s(8))
                    Text(activeIcon.title)
                        .font(YYUI.font(10.5, .medium))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }

                LazyVGrid(columns: columns, spacing: YYUI.s(12)) {
                    ForEach(AppIconChoice.allCases) { option in
                        iconTile(option)
                    }
                }

                if iconError {
                    HStack(spacing: YYUI.s(5)) {
                        Image(systemName: "exclamationmark.circle")
                        Text("暂时无法更换图标，请稍后再试")
                    }
                    .font(YYUI.font(10.5))
                    .foregroundStyle(YYColor.danger)
                    .transition(.opacity)
                }
            }
            .padding(.vertical, YYUI.s(12))
        }
    }

    private func iconTile(_ option: AppIconChoice) -> some View {
        let on = activeIcon == option
        let loading = switchingTo == option
        let iconSize = YYUI.s(48)
        let iconRadius = iconSize * 0.26

        return Button { selectIcon(option) } label: {
            VStack(spacing: YYUI.s(5)) {
                ZStack {
                    Image(option.previewAssetName)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(width: iconSize, height: iconSize)
                        .shadow(
                            color: scheme == .dark ? .clear : Color.black.opacity(0.14),
                            radius: 1,
                            x: 0,
                            y: 0.5
                        )
                        .overlay {
                            if loading {
                                RoundedRectangle(cornerRadius: iconRadius, style: .continuous)
                                    .fill(Color.black.opacity(0.32))
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                                    .accessibilityLabel(Text("正在更换图标"))
                            }
                        }
                }
                .padding(YYUI.s(3))
                .overlay {
                    if on {
                        RoundedRectangle(cornerRadius: iconRadius + YYUI.s(3.5), style: .continuous)
                            .strokeBorder(tint.accentSoft, lineWidth: YYUI.s(2.5))
                        RoundedRectangle(cornerRadius: iconRadius + YYUI.s(2), style: .continuous)
                            .strokeBorder(tint.accent, lineWidth: 2)
                            .padding(YYUI.s(1.5))
                    }
                }
                Text(option.title)
                    .font(YYUI.font(10.5, on ? .semibold : .regular))
                    .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: YYUI.s(74))
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .disabled(switchingTo != nil)
        .accessibilityLabel(option.title)
        .accessibilityHint(on ? String(localized: "当前正在使用的应用图标") : String(localized: "轻点切换应用图标"))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("appearance.icon.\(option.id)")
    }

    private func selectIcon(_ target: AppIconChoice) {
        guard switchingTo == nil else { return }
        let current = AppIconChoice.currentIOS
        if current != activeIcon {
            activeIcon = current
        }
        guard target != activeIcon else { return }

        iconErrorDismissTask?.cancel()
        iconErrorDismissTask = nil
        iconError = false
        switchingTo = target

        Task { @MainActor in
            do {
                try await UIApplication.shared.setAlternateIconName(target.alternateIconName)
                switchingTo = nil
                activeIcon = AppIconChoice.currentIOS
                UISelectionFeedbackGenerator().selectionChanged()
            } catch {
                switchingTo = nil
                activeIcon = AppIconChoice.currentIOS
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                iconError = true
                iconErrorDismissTask?.cancel()
                iconErrorDismissTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    iconError = false
                }
            }
        }
    }

    /// A little page in light, dark, or both split down a slant; the chosen one ringed.
    private func modeTile(_ m: AppAppearance) -> some View {
        let on = m == mode
        let light = (bg: Color(yy: YYRGBA(246, 245, 243)), bar: Color.white, title: Color(yy: YYRGBA(42, 43, 46)).opacity(0.75))
        let dark = (bg: Color(yy: YYRGBA(16, 17, 18)), bar: Color(yy: YYRGBA(27, 28, 30)), title: Color(yy: YYRGBA(237, 237, 238)).opacity(0.75))
        func page(_ c: (bg: Color, bar: Color, title: Color)) -> some View {
            ZStack(alignment: .topLeading) {
                c.bg
                GeometryReader { g in
                    VStack(alignment: .leading, spacing: YYUI.s(5)) {
                        RoundedRectangle(cornerRadius: 3).fill(c.title).frame(width: g.size.width * 0.55, height: YYUI.s(7)).padding(.bottom, YYUI.s(3))
                        RoundedRectangle(cornerRadius: 3).fill(c.bar).frame(height: YYUI.s(9))
                        RoundedRectangle(cornerRadius: 3).fill(c.bar).frame(height: YYUI.s(9))
                    }
                }
                .padding(.top, YYUI.s(13)).padding(.horizontal, YYUI.s(11))
            }
        }
        return Button { mode = m } label: {
            VStack(spacing: YYUI.s(7)) {
                ZStack {
                    switch m {
                    case .light: page(light)
                    case .dark: page(dark)
                    case .system:
                        page(light)
                        page(dark).mask(Slant())
                    }
                }
                .frame(height: YYUI.s(74))
                .clipShape(.rect(cornerRadius: YYUI.s(13)))
                .overlay(RoundedRectangle(cornerRadius: YYUI.s(13)).strokeBorder(YYColor.line, lineWidth: 0.5))
                .padding(on ? YYUI.s(4.5) : 0)
                .overlay {
                    if on {
                        RoundedRectangle(cornerRadius: YYUI.s(13) + YYUI.s(4.5)).strokeBorder(tint.accentSoft, lineWidth: YYUI.s(2.5))
                        RoundedRectangle(cornerRadius: YYUI.s(13) + YYUI.s(2)).strokeBorder(tint.accent, lineWidth: YYUI.s(2)).padding(YYUI.s(2.5))
                    }
                }
                .padding(on ? 0 : YYUI.s(4.5))
                Text(m.title).font(YYUI.font(11, on ? .semibold : .regular)).foregroundStyle(on ? YYColor.t1 : YYColor.t2)
            }
            .padding(.horizontal, -YYUI.s(4.5))
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The dark half of 跟随系统: right of a line leaning 20° off upright.
    private nonisolated struct Slant: Shape {
        func path(in r: CGRect) -> Path {
            let lean = r.height * tan(.pi / 9) / 2
            var p = Path()
            p.move(to: CGPoint(x: r.midX + lean, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.midX - lean, y: r.maxY))
            p.closeSubpath()
            return p
        }
    }

    /// A colour, ringed when chosen, its name under it — as the Mac's 外观 has them.
    private func tintChoice(_ t: YYTint) -> some View {
        let on = tintID == t.id
        return Button { tintID = t.id } label: {
            VStack(spacing: YYUI.s(5)) {
                Circle().fill(t.accent)
                    .frame(width: YYUI.s(22), height: YYUI.s(22)).padding(YYUI.s(2.5))
                    .overlay(Circle().strokeBorder(on ? t.accent : .clear, lineWidth: 2))
                Text(t.name).font(YYUI.font(10, on ? .semibold : .regular))
                    .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                    .lineLimit(1).fixedSize()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - 阅读

/// 阅读, as the Mac's: what a book opens with — paper, font, size, spacing, how pages turn and
/// how the text sits — with a sample of 《故乡》 on top; a book's own Aa changes only that book.
/// 沉浸阅读 and 墨水屏 sit here too, as the Mac keeps them under 阅读.
struct PhoneReading: View {
    let library: Library
    @Environment(\.colorScheme) private var scheme
    @State private var settings = ReaderSettings.standard
    @State private var defaultScript: Script?
    @AppStorage(ImmersivePrefs.alwaysKey) private var immersiveAlways = false
    @AppStorage(ImmersivePrefs.lineKey) private var immersiveLine = true
    @AppStorage(ImmersivePrefs.marksKey) private var immersiveMarks = false
    @AppStorage(ImmersivePrefs.hintsKey) private var immersiveHints = true
    @AppStorage(ImmersivePrefs.stillKey) private var immersiveStill = true
    @AppStorage(ImmersivePrefs.statusKey) private var immersiveStatus = true
    @AppStorage(ImmersivePrefs.progressKey) private var immersiveProgress = true
    @AppStorage(EInk.key) private var einkOn = false
    @AppStorage(PageTurnPrefs.key) private var pageTurnRaw = PageTurn.slide.rawValue
    @AppStorage(PageTurnPrefs.tapZoneKey) private var tapTurnZoneRaw = TapTurnZone.horizontal.rawValue
    @AppStorage(PageTurnPrefs.soundKey) private var pageTurnSound = false
    @AppStorage(PageTurnPrefs.soundStyleKey) private var pageTurnSoundStyleRaw = PageTurnSoundStyle.softPaper.rawValue
    @AppStorage(PageTurnPrefs.hapticKey) private var pageTurnHaptic = false
    @AppStorage("reader.twoColumns") private var twoColumns = true
    @AppStorage(ReaderToolbarPrefs.topKey) private var toolbarTopRaw = ReaderToolbarPrefs.defaultTopRaw
    @AppStorage(ReaderToolbarPrefs.thumbKey) private var toolbarThumbRaw = ReaderToolbarPrefs.defaultThumbRaw
    @AppStorage(ReaderToolbarPrefs.thumbSideKey) private var toolbarThumbSideRaw = ReaderToolbarPrefs.defaultThumbSideRaw
    @State private var editingPaper: PaperDraft?
    @State private var previewPaper: CustomPaper?
    @State private var renamingPaper: CustomPaper?
    @State private var newPaperName = ""
    @State private var confirming: YYConfirm?
    @State private var colorRuleCount = 0

    var body: some View {
        let resolved = PaperAppearance.shared.resolve(settings)
        YYPage {
            PhoneSettingsLead(String(localized: "默认排版；单本书可在阅读页 Aa 中单独调整"))
            sample.padding(.top, YYUI.s(12))
            YYGroup {
                VStack(alignment: .leading, spacing: YYUI.s(6)) {
                    if einkOn {
                        HStack(spacing: YYUI.s(6)) {
                            Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                                .font(YYUI.font(10.5))
                            Text("墨水屏模式已接管纸色，关闭后恢复原纸色")
                                .font(YYUI.font(10.5))
                        }
                        .foregroundStyle(YYColor.t2)
                        .padding(.top, YYUI.s(10))
                    }
                    tiles(String(localized: "纸色"), columns: 3, trailing: {
                        HStack(spacing: YYUI.s(6)) {
                            Text("跟随外观").font(YYUI.font(10.5)).foregroundStyle(YYColor.t2)
                            YYSwitch(isOn: Binding(
                                get: { PaperAppearance.shared.follow },
                                set: { PaperAppearance.shared.setFollow($0, in: settings) { change($0) } }
                            ), label: String(localized: "跟随外观"))
                        }
                    }) {
                        ForEach(YYPaper.all) { paper in
                            SettingsPaperTile(paper: paper, texture: paper.hasNoiseTexture ? .grain : .none, name: paper.name,
                                              selected: resolved.choiceID == paper.id) {
                                if let id = Paper(id: paper.id) {
                                    PaperAppearance.shared.pick(preset: id, in: settings) { change($0) }
                                }
                            }
                        }
                        ForEach(Papers.shared.list, id: \.id) { mine in
                            SettingsPaperTile(
                                paper: YYPaper(custom: mine),
                                texture: mine.texture,
                                bgImage: mine.bgImage,
                                bgImageMode: mine.bgImageMode ?? .cover,
                                bgImageOpacity: mine.bgImageOpacity ?? 1.0,
                                name: mine.name,
                                selected: resolved.choiceID == mine.id
                            ) {
                                choosePaper(mine)
                            }
                            .contextMenu {
                                Button(String(localized: "调整颜色"), systemImage: "drop.halffull") {
                                    editingPaper = PaperDraft(paper: mine)
                                }
                                Button(String(localized: "重命名"), systemImage: "pencil") {
                                    newPaperName = mine.name
                                    renamingPaper = mine
                                }
                                Button(String(localized: "复制纸张"), systemImage: "plus.square.on.square") {
                                    if let saved = Papers.shared.duplicate(mine) { choosePaper(saved) }
                                }
                                Divider()
                                Button(String(localized: "删除…"), systemImage: "trash", role: .destructive) {
                                    confirming = YYConfirm(
                                        title: String(localized: "删除“\(mine.name)”？"),
                                        message: String(localized: "正在使用这张纸的书将恢复为相近的预设纸色。"),
                                        button: String(localized: "删除")
                                    ) { deletePaper(mine) }
                                }
                            }
                        }
                        SettingsNewPaperTile {
                            editingPaper = PaperDraft(paper: Papers.shared.newDraft(from: settings))
                        }
                    }
                    .animation(YYMotion.layout, value: Papers.shared.list.map(\.id))
                    .opacity(einkOn ? 0.45 : 1)
                    .disabled(einkOn)
                }
                PhoneFontTiles(selected: FontShelf.id(of: settings)) { id in
                    change { FontShelf.shared.apply(id, to: &$0) }
                    FontShelf.shared.ensure(id)
                }
                HStack(spacing: YYUI.s(10)) {
                    Text("字号").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                    Slider(value: Binding(get: { settings.fontSize }, set: { v in change { $0.fontSize = v.rounded() } }),
                           in: TypesetCard.sizes)
                        .tint(YYTint.standard.fill)
                    Text("\(Int(settings.fontSize))").font(YYUI.font(11).monospacedDigit()).foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(20), alignment: .trailing)
                }
                .frame(minHeight: YYUI.s(38))
                YYRow(title: String(localized: "字重")) {
                    YYSegments(
                        items: TypesetCard.weightItems,
                        selection: Binding(
                            get: { TypesetCard.normalizeWeight(settings.fontWeight) },
                            set: { v in change { $0.fontWeight = v } }
                        ),
                        small: true
                    )
                    .fixedSize()
                }
                YYRow(title: String(localized: "行距")) {
                    YYSegments(items: [(Double?.some(1.6), String(localized: "紧凑")), (nil, String(localized: "适中")), (.some(2.2), String(localized: "宽松"))],
                               selection: Binding(get: { settings.lineHeight }, set: { v in change { $0.lineHeight = v } }), small: true)
                        .fixedSize()
                }
                YYRow(title: String(localized: "边距")) {
                    YYSegments(
                        items: TypesetCard.marginItems,
                        selection: Binding(
                            get: { TypesetCard.normalizeBodyWidth(settings.bodyWidth) },
                            set: { v in change { $0.bodyWidth = v } }
                        ),
                        small: true
                    )
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: YYUI.s(8)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text(String(localized: "书籍的简繁")).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                        Text(String(localized: "已有的书和新加入的书都会按此显示，单本书可在阅读页 Aa 里单独调整")).font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    YYSegments(
                        items: [(Script?.none, String(localized: "原样")), (.some(.simplified), String(localized: "简体")), (.some(.traditional), String(localized: "繁體"))],
                        selection: Binding(get: { defaultScript }, set: { setDefaultScript($0) }),
                        small: true
                    )
                    .fixedSize()
                }
                .padding(.vertical, YYUI.s(8))
            }
            .padding(.top, YYUI.s(12))
            YYGroup {
                VStack(alignment: .leading, spacing: YYUI.s(8)) {
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text(String(localized: "排版方向")).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                        Text(String(localized: "竖排书自动从右向左翻页")).font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    YYSegments(
                        items: [
                            (WritingDirection.auto, String(localized: "跟随原书")),
                            (.horizontal, String(localized: "横排")),
                            (.vertical, String(localized: "竖排")),
                        ],
                        selection: Binding(
                            get: { settings.writing ?? .auto },
                            set: { v in change { $0.writing = v == .auto ? nil : v } }
                        ),
                        small: true
                    )
                    .fixedSize()
                }
                .padding(.vertical, YYUI.s(8))
                YYRow(title: String(localized: "翻页方式")) {
                    YYSegments(items: [(LayoutMode.paginated, String(localized: "左右翻页")), (.scrolled, String(localized: "上下滚动"))],
                               selection: Binding(get: { settings.mode }, set: { v in change { $0.mode = v } }), small: true)
                        .fixedSize()
                }
                if settings.mode == .paginated {
                    HStack(spacing: YYUI.s(10)) {
                        VStack(alignment: .leading, spacing: YYUI.s(1)) {
                            Text("宽屏双栏阅读").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                            Text("平板横屏或宽屏时左右并排显示两页").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: YYUI.s(8))
                        YYSwitch(isOn: $twoColumns, label: String(localized: "宽屏双栏阅读"))
                    }
                    .padding(.vertical, YYUI.s(8))
                    YYRow(title: String(localized: "翻页动画")) {
                        YYSegments(
                            items: [
                                (PageTurn.slide, String(localized: "滑动")),
                                (.cover, String(localized: "覆盖")),
                                (.curl, String(localized: "仿真")),
                                (.none, String(localized: "无")),
                            ],
                            selection: Binding(get: { PageTurn.of(pageTurnRaw) }, set: { pageTurnRaw = $0.rawValue }),
                            small: true
                        )
                        .fixedSize()
                    }
                    YYRow(title: String(localized: "点击翻页")) {
                        YYSegments(
                            items: TapTurnZone.allCases.map { ($0, $0.title) },
                            selection: Binding(get: { TapTurnZone.of(tapTurnZoneRaw) }, set: { PageTurnPrefs.setTapZone($0) }),
                            small: true
                        )
                        .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: YYUI.s(8)) {
                        HStack(spacing: YYUI.s(10)) {
                            VStack(alignment: .leading, spacing: YYUI.s(1)) {
                                Text("翻页音效").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                                Text("手动翻页时播放，朗读时自动静音").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                            }
                            Spacer(minLength: YYUI.s(8))
                            YYSwitch(
                                isOn: Binding(
                                    get: { pageTurnSound },
                                    set: { next in
                                        pageTurnSound = next
                                        if next { PageTurnSound.shared.previewSelection(pageTurnSoundStyleRaw) }
                                    }
                                ),
                                label: String(localized: "翻页音效")
                            )
                        }
                        if pageTurnSound {
                            PageTurnSoundStyleGrid(
                                selectedRaw: $pageTurnSoundStyleRaw,
                                showSubtitle: true,
                                compact: false,
                                eink: einkOn
                            )
                            .transition(.opacity)
                        }
                    }
                    .padding(.vertical, YYUI.s(8))
                    .animation(YYMotion.standard, value: pageTurnSound)
                    HStack(spacing: YYUI.s(10)) {
                        VStack(alignment: .leading, spacing: YYUI.s(1)) {
                            Text("翻页轻震").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                            Text("手动翻页时轻触震动，静音也可用").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: YYUI.s(8))
                        YYSwitch(
                            isOn: Binding(
                                get: { pageTurnHaptic },
                                set: { next in
                                    pageTurnHaptic = next
                                    if next { PageTurnHaptics.shared.preview() }
                                }
                            ),
                            label: String(localized: "翻页轻震")
                        )
                    }
                    .padding(.vertical, YYUI.s(8))
                }
                YYRow(title: String(localized: "两端对齐")) {
                    YYSwitch(isOn: Binding(get: { settings.justify ?? true }, set: { v in change { $0.justify = v } }), label: String(localized: "两端对齐"))
                }
                YYRow(title: String(localized: "首行缩进两字")) {
                    YYSwitch(isOn: Binding(get: { settings.indent ?? true }, set: { v in change { $0.indent = v } }), label: String(localized: "首行缩进两字"))
                }
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("中文标点挤压").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                        Text("收紧连续标点的留白").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: YYUI.s(8))
                    YYSwitch(isOn: Binding(get: { settings.compress }, set: { v in change { $0.compress = v } }), label: String(localized: "中文标点挤压"))
                }
                .padding(.vertical, YYUI.s(8))
                NavigationLink { ColorRulesView(core: library.core, bookID: nil, bookTitle: nil) } label: {
                    YYRow(
                        String(localized: "着色规则"),
                        icon: "paintbrush",
                        value: colorRuleCount > 0 ? String(localized: "\(colorRuleCount) 条生效") : String(localized: "引号 · 词句"),
                        chevron: true
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.top, YYUI.s(12))
            PhoneSettingsHeading(String(localized: "沉浸阅读"))
            YYGroup {
                detailRow(String(localized: "进入与退出"), String(localized: "双击屏幕边缘进出，轻点中央临时唤出控制栏")) { EmptyView() }
                detailRow(String(localized: "打开书籍时自动进入"), nil) {
                    YYSwitch(isOn: $immersiveAlways, label: String(localized: "打开书籍时自动进入"))
                }
                detailRow(String(localized: "底部保留进度细线"), nil) {
                    YYSwitch(isOn: $immersiveLine, label: String(localized: "底部保留进度细线"))
                }
                detailRow(String(localized: "隐藏划线与想法"), String(localized: "退出沉浸后恢复显示")) {
                    YYSwitch(isOn: $immersiveMarks, label: String(localized: "隐藏划线与想法"))
                }
                detailRow(String(localized: "隐藏书伴提示与难词注释"), nil) {
                    YYSwitch(isOn: $immersiveHints, label: String(localized: "隐藏书伴提示与难词注释"))
                }
                detailRow(String(localized: "关闭翻页动画"), String(localized: "直接切换整页，无滑动过渡")) {
                    YYSwitch(isOn: $immersiveStill, label: String(localized: "关闭翻页动画"))
                }
                // The phone's own: its status bar and the line of where you are.
                detailRow(String(localized: "隐藏状态栏、时间和电量"), nil) {
                    YYSwitch(isOn: $immersiveStatus, label: String(localized: "隐藏状态栏、时间和电量"))
                }
                detailRow(String(localized: "隐藏进度、页码和剩余时间"), nil) {
                    YYSwitch(isOn: $immersiveProgress, label: String(localized: "隐藏进度、页码和剩余时间"))
                }
                detailRow(String(localized: "专注模式联动"), String(localized: "iOS 暂不支持自动开启，请在系统「设置 › 专注模式」中添加「阅读」后从控制中心开启")) { EmptyView() }
            }
            YYGroup {
                NavigationLink { PhoneReaderToolbarSettings() } label: {
                    let toolbarConfig = ReaderToolbarPrefs.config(
                        topRaw: toolbarTopRaw,
                        thumbRaw: toolbarThumbRaw,
                        thumbSideRaw: toolbarThumbSideRaw
                    )
                    YYRow(
                        String(localized: "阅读栏"),
                        icon: "slider.horizontal.3",
                        value: ReaderToolbarPrefs.summary(toolbarConfig),
                        chevron: true
                    )
                }
                .buttonStyle(.plain)
                NavigationLink { PhoneEInk(library: library) } label: {
                    YYRow(String(localized: "墨水屏"), icon: "rectangle.portrait.on.rectangle.portrait", value: einkOn ? String(localized: "开") : String(localized: "关"), chevron: true)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, YYUI.s(12))
        }
        .navigationTitle("阅读")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            settings = (try? library.core.readerSettings()) ?? .standard
            defaultScript = try? library.core.defaultScript()
            colorRuleCount = ((try? library.core.colorRules(book: nil)) ?? []).filter(\.enabled).count
        }
        .onReceive(NotificationCenter.default.publisher(for: .colorRulesChanged)) { _ in
            colorRuleCount = ((try? library.core.colorRules(book: nil)) ?? []).filter(\.enabled).count
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerSettingsChanged)) { _ in
            settings = (try? library.core.readerSettings()) ?? settings
        }
        .sheet(item: $editingPaper, onDismiss: { previewPaper = nil }) { draft in
            ScrollView {
                PaperEditor(draft: draft.paper, backTitle: String(localized: "取消"), onPreview: { previewPaper = $0 }) { saved in
                    editingPaper = nil
                    previewPaper = nil
                    if let saved { choosePaper(saved) }
                }
                .padding(16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(YYColor.bg)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .yyPrompt(String(localized: "重命名"), text: $newPaperName, prompt: String(localized: "名称"),
                  isPresented: Binding(get: { renamingPaper != nil }, set: { if !$0 { renamingPaper = nil } }),
                  confirm: String(localized: "确定")) {
            if let mine = renamingPaper { Papers.shared.rename(mine, to: newPaperName) }
            renamingPaper = nil
        }
        .yyConfirm($confirming)
    }

    private func choosePaper(_ mine: CustomPaper) {
        PaperAppearance.shared.pick(custom: mine, in: settings) { change($0) }
    }

    private func deletePaper(_ mine: CustomPaper) {
        if settings.customPaper == mine.id { change { $0.customPaper = nil } }
        PaperAppearance.shared.forget(mine.id)
        Papers.shared.delete(mine.id)
    }

    /// A setting's name with a grey line under it, its control at the end — the Mac's SettingsRow.
    private func detailRow<C: View>(_ title: String, _ detail: String?, @ViewBuilder control: () -> C) -> some View {
        HStack(spacing: YYUI.s(10)) {
            VStack(alignment: .leading, spacing: YYUI.s(1)) {
                Text(title).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                if let detail {
                    Text(detail).font(YYUI.font(10)).foregroundStyle(YYColor.t3).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: YYUI.s(8))
            control()
        }
        .padding(.vertical, YYUI.s(detail == nil ? 4 : 8))
        .frame(minHeight: YYUI.s(38))
    }

    /// The opening of 《故乡》 on the chosen paper, in the chosen font, size and spacing.
    private var sample: some View {
        let paper = einkOn ? EInk.paper : (previewPaper.map { YYPaper(custom: $0) } ?? ReaderPaperOf.paper(settings))
        let texture: PaperTexture = einkOn ? .none : (previewPaper?.texture ?? ReaderPaperOf.texture(settings))
        let custom = einkOn ? nil : (previewPaper ?? PaperAppearance.shared.resolve(settings).custom)
        let size = (settings.fontSize * 0.8).rounded()
        let id = FontShelf.id(of: settings)
        let name = FontShelf.shared.family(id)
        let line = String(localized: "我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。")
        // A face still coming down: the few characters of the sample from it, until it's here.
        let preview = FontShelf.shared.isReady(id) ? nil : FontPreview.shared.font(id, text: line, size: size)
        let face: SwiftUI.Font = preview ?? name.map { .custom($0, fixedSize: size) } ?? .system(size: size)
        let lineHeight = settings.lineHeight ?? paper.text.lineHeight
        let hasCJK = line.unicodeScalars.contains { (0x4E00 ... 0x9FFF).contains($0.value) || (0x3400 ... 0x4DBF).contains($0.value) }
        let indent = (settings.indent ?? true) && hasCJK ? "\u{3000}\u{3000}" : ""
        return VStack(alignment: .leading, spacing: YYUI.s(8)) {
            HStack {
                Text("故乡")
                Spacer()
                Text(verbatim: "12 / 31").monospacedDigit()
            }
            .font(YYUI.font(8.5))
            .foregroundStyle(paper.ink.opacity(0.45))
            Text(indent + line)
                .font(face).fontWeight(TypesetCard.swiftWeight(settings.fontWeight)).lineSpacing(size * max(0, lineHeight - 1.25))
                .foregroundStyle(paper.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, YYUI.s(14)).padding(.vertical, YYUI.s(12))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background {
            paper.bg
                .overlay { PaperTextureView(texture: texture, dark: paper.isDark) }
                .overlay {
                    PaperBackgroundImageView(
                        file: custom?.bgImage,
                        mode: custom?.bgImageMode ?? .cover,
                        opacity: custom?.bgImageOpacity ?? 1.0,
                        maxPixel: 480
                    )
                }
        }
        .clipShape(.rect(cornerRadius: YYUI.s(12)))
        .overlay(RoundedRectangle(cornerRadius: YYUI.s(12)).strokeBorder(scheme == .dark ? Color.white.opacity(0.14) : YYColor.line, lineWidth: 0.5))
        .onAppear { if !FontShelf.shared.isReady(id) { FontPreview.shared.load(id, text: line) } }
        .onChange(of: id) { if !FontShelf.shared.isReady(id) { FontPreview.shared.load(id, text: line) } }
        .animation(previewPaper == nil ? YYMotion.standard : nil, value: PaperAppearance.shared.resolve(settings).choiceID)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("样张"))
    }

    private func tiles<Content: View>(_ title: String, columns: Int, @ViewBuilder content: () -> Content) -> some View {
        tiles(title, columns: columns, trailing: { EmptyView() }, content: content)
    }

    private func tiles<Trailing: View, Content: View>(_ title: String, columns: Int,
                                                      @ViewBuilder trailing: () -> Trailing,
                                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: YYUI.s(8)) {
            HStack(alignment: .center, spacing: YYUI.s(8)) {
                Text(title).font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                Spacer(minLength: YYUI.s(8))
                trailing()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: YYUI.s(6)), count: columns), spacing: YYUI.s(6)) { content() }
        }
        .padding(.vertical, YYUI.s(12))
    }

    private func setDefaultScript(_ script: Script?) {
        guard script != defaultScript else { return }
        defaultScript = script
        try? library.core.setDefaultScript(script: script)
        NotificationCenter.default.post(name: .replaceRulesChanged, object: nil)
    }

    private func change(_ edit: (inout ReaderSettings) -> Void) {
        var new = settings
        edit(&new)
        guard new != settings else { return }
        SettingsLog.shared.reader(from: settings, to: new)
        settings = new
        try? library.core.setReaderSettings(settings: new)
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
    }
}

// MARK: - 外文阅读

/// 外文阅读: saying a word aloud, 难词注释, the 生词 marks, and the
/// system's offline translation.
struct PhoneForeign: View {
    let library: Library
    @AppStorage(ForeignPrefs.speakKey) private var speak = true
    @AppStorage(ForeignPrefs.accentKey) private var accent = ForeignPrefs.Accent.british
    @AppStorage(ForeignPrefs.markKey) private var mark = true
    @AppStorage(ForeignPrefs.glossKey) private var gloss = true
    @AppStorage(ForeignPrefs.levelKey) private var level = 3
    @AppStorage(ForeignPrefs.glossVocabKey) private var glossVocab = false
    @AppStorage(ForeignPrefs.aiTranslateKey) private var aiTranslate = true

    var body: some View {
        YYPage {
            PhoneSettingsLead(String(localized: "查词、难词注释、生词与离线翻译"))
            groupLabel(String(localized: "查词")).padding(.top, YYUI.s(16))
            YYGroup {
                YYRow(title: String(localized: "查词时自动发音")) { YYSwitch(isOn: $speak, label: String(localized: "查词时自动发音")) }
                YYRow(title: String(localized: "英文发音")) {
                    YYSegments(items: [(ForeignPrefs.Accent.british, String(localized: "英音")), (ForeignPrefs.Accent.american, String(localized: "美音"))], selection: $accent, small: true)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.bottom, YYUI.s(14))
            groupLabel(String(localized: "MDict 词典"))
            PhoneMDictList(core: library.core)
            YYNote(String(localized: "按列表顺序优先查词，点右侧菜单或长按可调整顺序与移除。"))
                .padding(.bottom, YYUI.s(14))
            groupLabel(String(localized: "难词注释"))
            YYGroup {
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("难词行间释义").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                        Text("阅读英文书时，在较难词汇上方标注简短中文词义").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: YYUI.s(8))
                    YYSwitch(isOn: $gloss, label: String(localized: "难词行间释义"))
                }
                .padding(.vertical, YYUI.s(8))
                VStack(alignment: .leading, spacing: YYUI.s(6)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("词汇难度").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                        Text("等级越高，仅标注更生僻的词").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    let levelSegments = YYSegments(items: ForeignPrefs.levels.map { (Int($0.level), $0.name) }, selection: $level, small: true)
                    ViewThatFits(in: .horizontal) {
                        levelSegments
                        ScrollView(.horizontal, showsIndicators: false) {
                            levelSegments.fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .disabled(!gloss || glossVocab)
                    .opacity(!gloss || glossVocab ? 0.5 : 1)
                    .animation(YYMotion.quick, value: !gloss || glossVocab)
                }
                .padding(.vertical, YYUI.s(8))
                YYRow(title: String(localized: "仅标注生词本中的词")) { YYSwitch(isOn: $glossVocab, label: String(localized: "仅标注生词本中的词")).disabled(!gloss) }
                glossPreview
            }
            .padding(.bottom, YYUI.s(14))
            groupLabel(String(localized: "生词"))
            YYGroup {
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(3)) {
                        Text("在书中标记生词").font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1)
                        Text("…this truth is so well \(Text("fixed").foregroundStyle(YYColor.t1).underline(mark, pattern: .dot, color: YYTint.standard.accent)) in the minds…")
                            .font(.custom("Georgia", size: YYUI.s(11)))
                            .foregroundStyle(YYColor.t2)
                    }
                    Spacer(minLength: 0)
                    YYSwitch(isOn: $mark, label: String(localized: "在书中标记生词"))
                }
                .padding(.vertical, YYUI.s(8))
            }
            YYNote(String(localized: "「在学」生词在所有书中以虚线标出，标为「已掌握」后不再标记。"))
                .padding(.bottom, YYUI.s(14))
            groupLabel(String(localized: "翻译"))
            YYGroup {
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("优先用书伴模型翻译").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                        Text("已配置书伴时，用模型生成逐段译文对照（含文言译白话）并按章缓存；未配置时回退系统翻译").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    YYSwitch(isOn: $aiTranslate, label: String(localized: "优先用书伴模型翻译"))
                }
                .padding(.vertical, YYUI.s(8))
            }
            .padding(.bottom, YYUI.s(10))
            if #available(iOS 18.0, *) {
                PhoneTranslationSettingsSection()
            } else {
                YYGroup {
                    HStack(spacing: YYUI.s(10)) {
                        VStack(alignment: .leading, spacing: YYUI.s(1)) {
                            Text("系统离线翻译").font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1)
                            Text("本地离线运行，原文不上传；供整页译文与双击整句翻译使用").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Text("当前系统不支持").font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
                    }
                    .padding(.vertical, YYUI.s(8))
                }
            }
            YYNote(String(localized: "原文不出这台设备。"))
        }
        .navigationTitle("外文")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: "\(gloss)\(level)\(glossVocab)\(mark)") { NotificationCenter.default.post(name: .vocabChanged, object: nil) }
    }

    /// `.gl`: the small grey name over a group.
    /// The Mac's small heading over a card.
    private func groupLabel(_ text: String) -> some View {
        PhoneSettingsHeading(text).padding(.top, -YYUI.s(10))
    }

    /// A line of Austen with the gloss over the hard word, changing as the settings do.
    private var glossPreview: some View {
        VStack(alignment: .leading, spacing: YYUI.s(4)) {
            Text("预览").font(YYUI.font(10)).foregroundStyle(YYColor.t3).padding(.top, YYUI.s(6))
            HStack(alignment: .lastTextBaseline, spacing: 0) {
                Text(verbatim: "It is a truth universally ")
                VStack(spacing: 0) {
                    Text(verbatim: "公认").font(YYUI.font(9)).foregroundStyle(YYColor.t2)
                        .opacity(gloss && !glossVocab && level <= 4 ? 1 : 0)
                    Text(verbatim: "acknowledged")
                }
                Text(verbatim: ", that a…")
            }
            .font(.custom("Georgia", size: YYUI.s(12)))
            .foregroundStyle(YYColor.t1)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.bottom, YYUI.s(6))
        }
        .animation(YYMotion.standard, value: "\(gloss)\(level)\(glossVocab)")
    }
}

@available(iOS 18.0, *)
private struct PhoneTranslationSettingsSection: View {
    @State private var status: LanguageAvailability.Status?
    @State private var download: TranslationSession.Configuration?
    @State private var failed: String?

    var body: some View {
        YYGroup {
            HStack(spacing: YYUI.s(10)) {
                VStack(alignment: .leading, spacing: YYUI.s(1)) {
                    Text("系统离线翻译").font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1)
                    Text("本地离线运行，原文不上传；供整页译文与双击整句翻译使用").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                translationState
            }
            .padding(.vertical, YYUI.s(8))
            if let failed {
                Label(failed, systemImage: "exclamationmark.circle").font(YYUI.font(10.5)).foregroundStyle(YYColor.danger)
                    .frame(minHeight: YYUI.s(34))
                    .transition(.opacity)
            }
        }
        .animation(YYMotion.standard, value: failed)
        .task { await check() }
        .translationTask(download) { session in
            do {
                try await session.prepareTranslation()
                failed = nil
            } catch {
                failed = Translator.message(for: error)
            }
            download = nil
            await check()
        }
    }

    @ViewBuilder private var translationState: some View {
        switch status {
        case .installed?:
            Image(systemName: "checkmark").font(YYUI.font(11, .bold)).foregroundStyle(YYTint.standard.accent)
                .accessibilityLabel("英文 → 中文 已下载")
        case .supported?:
            Button("下载英文 → 中文") {
                download = .init(source: Locale.Language(identifier: "en"), target: Translator.target)
            }
            .buttonStyle(YYButtonStyle(kind: .soft, size: .small))
            .disabled(download != nil)
        case .unsupported?:
            Text("当前系统不支持").font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
        default:
            ProgressView().controlSize(.small)
        }
    }

    private func check() async {
        let s = await LanguageAvailability().status(from: Locale.Language(identifier: "en"), to: Translator.target)
        withAnimation(YYMotion.standard) { status = s }
    }
}

// MARK: - 通用

/// 通用, as the Mac's: what opening 语阅 does, and how books come in — 书库来源 and Wi‑Fi 传书
/// being the phone's ways in, where the Mac takes them dragged onto its window.
struct PhoneGeneral: View {
    let library: Library
    @AppStorage("general.reopenLast") private var reopenLast = true
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id

    @State private var language = AppLanguage.chosen
    @State private var pendingLanguage: AppLanguage?

    private var tint: YYTint { YYTint.all.first { $0.id == tintID } ?? .byDefault }
    private var pendingRestart: Bool { language.effective != AppLanguage.running }

    var body: some View {
        YYPage {
            YYGroup {
                languageRow
                HStack(spacing: YYUI.s(10)) {
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("启动时继续上次阅读").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                        Text("关闭则进入书架").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: YYUI.s(8))
                    YYSwitch(isOn: $reopenLast, label: String(localized: "启动时继续上次阅读"))
                }
                .padding(.vertical, YYUI.s(8))
            }
            .padding(.top, YYUI.s(12))
            PhoneSettingsHeading(String(localized: "导入"))
            YYGroup {
                VStack(alignment: .leading, spacing: YYUI.s(4)) {
                    Text("在「文件」中选择书籍，用语阅打开即可导入").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                    Text("文件会复制到书库，移动或删除原文件不受影响").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                    Text(verbatim: "EPUB  PDF  MOBI  AZW3  TXT  MD").font(YYUI.font(9.5, design: .monospaced)).foregroundStyle(YYColor.t2)
                        .padding(.top, YYUI.s(2))
                }
                .padding(.vertical, YYUI.s(10))
                NavigationLink { PhoneSources(library: library) } label: {
                    YYRow(String(localized: "书库来源"), icon: "server.rack",
                          value: library.sources.all.isEmpty ? nil : String(localized: "\(library.sources.all.count) 个"), chevron: true)
                }
                .buttonStyle(.plain)
                NavigationLink { PhoneWifi(library: library) } label: {
                    YYRow(String(localized: "Wi‑Fi 传书"), icon: "wifi", chevron: true)
                }
                .buttonStyle(.plain)
            }
        }
        .alert(
            pendingLanguage.map(AppLanguage.restartPromptTitle(for:)) ?? "",
            isPresented: Binding(
                get: { pendingLanguage != nil },
                set: { if !$0 { pendingLanguage = nil } }
            ),
            presenting: pendingLanguage
        ) { pending in
            Button("确定", role: .destructive) {
                language = pending
                AppLanguage.choose(pending)
                pendingLanguage = nil
            }
            Button("取消", role: .cancel) {
                pendingLanguage = nil
            }
        } message: { pending in
            Text({
                switch pending.effective {
                case .en:
                    String(localized: "下次打开语阅换成 English。想现在就换：从后台划掉语阅，再打开。")
                case .zhHant:
                    String(localized: "下次打开语阅换成繁體中文。想现在就换：从后台划掉语阅，再打开。")
                default:
                    String(localized: "下次打开语阅换成简体中文。想现在就换：从后台划掉语阅，再打开。")
                }
            }())
        }
        .navigationTitle("通用")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: language)
    }

    private func pickLanguage(_ picked: AppLanguage) {
        guard language != picked else { return }
        if picked.effective != AppLanguage.running {
            pendingLanguage = picked
        } else {
            language = picked
            AppLanguage.choose(picked)
        }
    }

    /// 设置 › 通用 › 语言.
    private var languageRow: some View {
        HStack(alignment: .center, spacing: YYUI.s(10)) {
            VStack(alignment: .leading, spacing: YYUI.s(1.5)) {
                Text("语言").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                Text(languageSubtitle)
                    .font(YYUI.font(10))
                    .foregroundStyle(pendingRestart ? tint.accent : YYColor.t3)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: YYUI.s(8))
            Menu {
                languageItem(.zh, title: "简体中文")
                languageItem(.zhHant, title: "繁體中文")
                languageItem(.en, title: "English")
                Divider()
                languageItem(.system, title: String(localized: "跟随系统（\(AppLanguage.systemDisplayName)）"))
            } label: {
                HStack(spacing: 6) {
                    Text(language.displayName)
                        .font(.yy(size: 12.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    if language == .system {
                        Text(AppLanguage.systemDisplayName)
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.yy(size: 9.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
            }
        }
        .padding(.vertical, YYUI.s(8))
        .frame(minHeight: YYUI.s(42))
    }

    @ViewBuilder private func languageItem(_ l: AppLanguage, title: String) -> some View {
        Button { pickLanguage(l) } label: {
            if language == l { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private var languageSubtitle: String {
        if pendingRestart {
            return String(localized: "待重开语阅后生效")
        }
        if language == .system {
            switch AppLanguage.systemLanguage {
            case .en:
                return String(localized: "当前：English · 切换需重新打开语阅")
            case .zhHant:
                return String(localized: "当前：繁體中文 · 切换需重新打开语阅")
            default:
                return String(localized: "当前：简体中文 · 切换需重新打开语阅")
            }
        }
        return String(localized: "切换需重新打开语阅")
    }
}

#endif
