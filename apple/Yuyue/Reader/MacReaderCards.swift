import SwiftUI
import YuyueCore

// MARK: - 排版

/// The card under Aa: paper, typeface, size, line spacing and columns, whether this book keeps
/// its own, and the rest under 更多. The page changes as it is set.
struct TypesetCard: View {
    @State private var confirming: YYConfirm?
    let model: ReaderModel
    @AppStorage("reader.twoColumns") private var twoColumns = true
    @AppStorage(EInk.key) private var einkOn = false
    @AppStorage(PageTurnPrefs.key) private var pageTurnRaw = PageTurn.slide.rawValue
    @AppStorage(PageTurnPrefs.soundKey) private var pageTurnSound = false
    @AppStorage(PageTurnPrefs.soundStyleKey) private var pageTurnSoundStyleRaw = PageTurnSoundStyle.softPaper.rawValue
    let openSpacing: () -> Void
    @State private var more = false
    /// 全部纸张, when presets + 我的纸 exceed three rows.
    @State private var all = false
    /// 调纸 open on this paper (a new one has no id yet).
    @State private var editing: CustomPaper?
    /// 重命名 asked for this paper.
    @State private var renaming: CustomPaper?
    @State private var newName = ""
    #if os(macOS)
    @State private var fontRow = FontRow.ids()
    #endif
    private let tint = YYTint.standard

    static let sizes = 12.0 ... 34.0
    /// 紧 · 适中 · 松; nil is the paper's own.
    private static let spacings: [Double?] = [1.6, nil, 2.2]
    private static var spacingItems: [(Int, String)] {
        [
            (0, String(localized: "紧凑")),
            (1, String(localized: "适中")),
            (2, String(localized: "宽松")),
        ]
    }
    /// 窄 · 适中 · 宽: `bodyWidth` 1.0 = narrow margin (wide text), 0.5 = balanced, 0.0 = wide margin.
    static var marginItems: [(Double, String)] {
        [
            (1.0, String(localized: "窄")),
            (0.5, String(localized: "适中")),
            (0.0, String(localized: "宽")),
        ]
    }
    static func normalizeBodyWidth(_ raw: Double) -> Double {
        if raw >= 0.75 { return 1.0 }
        if raw <= 0.25 { return 0.0 }
        return 0.5
    }
    /// 细 · 常规 · 中 · 偏粗 · 粗; nil is the default regular weight (400).
    static var weightItems: [(UInt16?, String)] {
        [
            (300, String(localized: "细")),
            (nil, String(localized: "常规")),
            (500, String(localized: "中")),
            (600, String(localized: "偏粗")),
            (700, String(localized: "粗")),
        ]
    }
    static func normalizeWeight(_ raw: UInt16?) -> UInt16? {
        guard let w = raw else { return nil }
        switch w {
        case ..<350: return 300
        case 350 ..< 450: return nil
        case 450 ..< 550: return 500
        case 550 ..< 650: return 600
        default: return 700
        }
    }
    static func swiftWeight(_ raw: UInt16?) -> SwiftUI.Font.Weight {
        switch normalizeWeight(raw) {
        case 300: .light
        case 500: .medium
        case 600: .semibold
        case 700: .bold
        default: .regular
        }
    }

    var body: some View {
        settings
        // 304 wide in all.
        #if os(macOS)
        .frame(width: 272)
        #endif
        .padding(.horizontal, 16)
        .padding(.top, YYUI.sheetCardTop)
        #if os(iOS)
        .padding(.bottom, 14)
        #else
        .padding(.bottom, more || all || editing != nil ? 16 : 6)
        #endif
        .animation(YYMotion.layout, value: more)
        .animation(YYMotion.layout, value: all)
        .animation(YYMotion.layout, value: editing == nil)
        .yyPrompt(String(localized: "重命名"), text: $newName, prompt: String(localized: "名称"),
                  isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                  confirm: String(localized: "保存")) {
            if let renaming { Papers.shared.rename(renaming, to: String(newName.prefix(20))) }
            renaming = nil
        }
        .yyConfirm($confirming)
    }

    @ViewBuilder private var settings: some View {
        // One page at a time: the old page has faded out before the new one fades in (see
        // `YYMotion.sheetPage`). A plain cross-fade showed both pages' rows at once, because
        // the pages are transparent over the card. Heights still follow the layout spring.
        if let editing {
            PaperEditor(model: model, draft: editing) { saved in
                self.editing = nil
                if let saved { choose(saved) }
            }
            .id(editing.id)
            .transition(YYMotion.sheetPage)
        } else if more {
            moreSettings.transition(YYMotion.sheetPage)
        } else if all {
            allPapers.transition(YYMotion.sheetPage)
        } else {
            main.transition(YYMotion.sheetPage)
        }
    }

    private var main: some View {
        #if os(iOS)
        let stackSpacing: CGFloat = 10
        #else
        let stackSpacing: CGFloat = 12
        #endif
        return VStack(alignment: .leading, spacing: stackSpacing) {
            papers
            fonts
            HStack(spacing: 12) {
                Text("A").font(YYUI.serif(12)).foregroundStyle(YYColor.t1)
                Slider(value: binding(\.fontSize), in: Self.sizes, step: 1)
                    .controlSize(.small)
                    .accessibilityLabel(Text("字号"))
                    .accessibilityValue(Text("\(Int(model.settings.fontSize))"))
                    // A popover doesn't take the window's tint: without it the slider is system blue.
                    .tint(YYTint.standard.fill)
                Text("A").font(YYUI.serif(18)).foregroundStyle(YYColor.t1)
                Text("\(Int(model.settings.fontSize))")
                    .font(.yy(size: 12, weight: .bold))
                    .monospacedDigit()
                    .frame(minWidth: 26).frame(height: 26)
                    .background(YYColor.card, in: .rect(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
            }
            .padding(.leading, 6).padding(.trailing, 4)
            .frame(height: 34)
            .background(YYColor.inset, in: .rect(cornerRadius: 12))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("字重").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                    Segments(
                        items: Self.weightItems,
                        selection: Binding(
                            get: { Self.normalizeWeight(model.settings.fontWeight) },
                            set: { w in model.update { $0.fontWeight = w } }
                        ),
                        small: true
                    ) { w, title in
                        Text(title)
                            .font(.yy(size: 11, weight: Self.swiftWeight(w)))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                GridRow {
                    Text("行距").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                    Segments(
                        items: Self.spacingItems,
                        selection: Binding(
                            get: { Self.spacings.firstIndex(of: model.settings.lineHeight) ?? -1 },
                            set: { i in model.update { $0.lineHeight = Self.spacings[i] } }
                        ),
                        small: true
                    ) { _, title in
                        Text(title).lineLimit(1)
                    }
                }
                GridRow {
                    Text("边距").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                    Segments(
                        items: Self.marginItems,
                        selection: Binding(
                            get: { model.settings.insets?.left == nil ? Self.normalizeBodyWidth(model.settings.bodyWidth) : -1 },
                            set: { w in model.update { $0.bodyWidth = w; $0.insets?.left = nil; $0.insets?.right = nil } }
                        ),
                        small: true
                    ) { _, title in
                        Text(title).lineLimit(1)
                    }
                }
                GridRow {
                    Text("翻页").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                    Segments(
                        items: [(LayoutMode.paginated, String(localized: "左右翻页")), (.scrolled, String(localized: "上下滚动"))],
                        selection: binding(\.mode),
                        small: true
                    ) { _, title in
                        Text(title).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .disabled(model.isVertical)
                    .opacity(model.isVertical ? 0.5 : 1)
                }
                if showsColumnToggle {
                    GridRow {
                        Text("分栏").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                        Segments(
                            items: [(false, String(localized: "单栏")), (true, String(localized: "双栏"))],
                            selection: Binding(get: { twoColumns }, set: {
                                twoColumns = $0
                                model.pager.prefersTwoColumns = $0
                            }),
                            small: true
                        ) { two, title in
                            HStack(spacing: 4) {
                                Image(systemName: two ? "book.pages" : "doc.plaintext")
                                Text(title).lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                        .disabled(model.effectiveMode == .scrolled)
                    }
                }
            }
            VStack(spacing: 0) {
                Button(action: openSpacing) {
                    HStack {
                        Label("间距微调", systemImage: "slider.horizontal.3").foregroundStyle(tint.fill)
                        Spacer()
                        Text("行距、段距、页边距").font(.yy(size: 11)).foregroundStyle(YYColor.t2)
                        Image(systemName: "chevron.right").foregroundStyle(YYColor.t3)
                    }.font(.yy(size: 12.5)).frame(height: 40).contentShape(.rect)
                }.buttonStyle(.plain)
                switchRow(String(localized: "只用于这本书"), Binding(get: { model.ownSettings }, set: { model.setOwnSettings($0) }))
                    .frame(height: 38)
                    .overlay(alignment: .top) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                Button { more = true } label: {
                    HStack(spacing: 8) {
                        Text("更多").font(.yy(size: 12.5)).foregroundStyle(YYColor.t1)
                        Spacer()
                        HStack(spacing: 3) {
                            Text("竖排 · 简繁 · 动画与段落")
                            Image(systemName: "chevron.right").font(.yy(size: 9, weight: .semibold))
                        }
                        .font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                    }
                    .frame(height: 38)
                    .overlay(alignment: .top) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, -2)
        }
    }

    private var showsColumnToggle: Bool {
        guard model.detail?.summary.format != .podcast, !model.isVertical else { return false }
        #if os(macOS)
        return true
        #else
        return (UIDevice.current.userInterfaceIdiom == .pad || model.pager.spread)
            && model.effectiveMode == .paginated
        #endif
    }

    private var supportsWritingDirection: Bool {
        guard let f = model.detail?.summary.format else { return true }
        return f != .pdf && f != .audio && f != .podcast
    }

    private var moreSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { more = false } label: {
                Label("排版", systemImage: "chevron.left")
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(tint.accent)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if supportsWritingDirection {
                row(String(localized: "排版方向")) {
                    Segments(
                        items: [
                            (WritingDirection.auto, String(localized: "跟随原书")),
                            (.horizontal, String(localized: "横排")),
                            (.vertical, String(localized: "竖排")),
                        ],
                        selection: Binding(
                            get: { model.settings.writing ?? .auto },
                            set: { v in model.update { $0.writing = v == .auto ? nil : v } }
                        ),
                        small: true
                    ) { _, t in Text(t).lineLimit(1).minimumScaleFactor(0.75) }
                        .frame(width: 170)
                }
            }
            if model.isChinese {
                row(String(localized: "简繁")) {
                    Segments(
                        items: [(Script?.none, String(localized: "原样")), (.some(.simplified), String(localized: "简体")), (.some(.traditional), String(localized: "繁體"))],
                        selection: Binding(get: { model.script }, set: { model.script = $0 }),
                        small: true
                    ) { _, t in Text(t) }
                        .frame(width: 170)
                }
            }
            if model.effectiveMode == .paginated {
                row(String(localized: "翻页动画")) {
                    Segments(
                        items: [
                            (PageTurn.slide, String(localized: "滑动")),
                            (.cover, String(localized: "覆盖")),
                            (.curl, String(localized: "仿真")),
                            (.none, String(localized: "无")),
                        ],
                        selection: Binding(get: { PageTurn.of(pageTurnRaw) }, set: { pageTurnRaw = $0.rawValue; model.pager.pageTurn = $0 }),
                        small: true
                    ) { _, t in Text(t) }
                        .frame(width: 170)
                }
                switchRow(
                    String(localized: "翻页音效"),
                    Binding(
                        get: { pageTurnSound },
                        set: { next in
                            pageTurnSound = next
                            if next { PageTurnSound.shared.previewSelection(pageTurnSoundStyleRaw) }
                        }
                    )
                )
                if pageTurnSound {
                    PageTurnSoundStyleGrid(
                        selectedRaw: $pageTurnSoundStyleRaw,
                        showSubtitle: false,
                        compact: true,
                        eink: einkOn
                    )
                    .transition(.opacity)
                }
            }
            row(String(localized: "段距")) {
                Segments(items: [(Double?.some(0), String(localized: "无")), (nil, String(localized: "适中")), (.some(1.6), String(localized: "宽"))], selection: binding(\.paragraphSpacing)) { _, t in Text(t) }
                    .frame(width: 170)
            }
            row(String(localized: "首行缩进")) {
                Segments(items: [(Bool?.none, String(localized: "跟随原书")), (.some(true), String(localized: "缩进")), (.some(false), String(localized: "不缩进"))], selection: binding(\.indent)) { _, t in Text(t) }
                    .frame(width: 170)
            }
            row(String(localized: "两端对齐")) {
                Segments(items: [(Bool?.none, String(localized: "跟随原书")), (.some(true), String(localized: "两端对齐")), (.some(false), String(localized: "左对齐"))], selection: binding(\.justify)) { _, t in Text(t) }
                    .frame(width: 170)
            }
            switchRow(String(localized: "中文标点挤压"), binding(\.compress))
            if model.detail?.summary.format != .pdf {
                Button {
                    model.rulesFromSettings = true
                    model.settingsShown = false
                    #if os(macOS)
                    model.rulesShown = true
                    #endif
                } label: {
                    HStack {
                        Text("替换规则").font(.yy(size: 12.5)).foregroundStyle(YYColor.t1)
                        Spacer()
                        Text("去广告、改读音").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                        Image(systemName: "chevron.right").font(.yy(size: 10, weight: .semibold)).foregroundStyle(YYColor.t3)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if model.detail?.summary.format == .txt {
                Button {
                    model.settingsShown = false
                    model.txtShown = true
                } label: {
                    HStack {
                        Text("编码和目录").font(.yy(size: 12.5)).foregroundStyle(YYColor.t1)
                        Spacer()
                        Text("乱码、章节异常").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                        Image(systemName: "chevron.right").font(.yy(size: 10, weight: .semibold)).foregroundStyle(YYColor.t3)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func switchRow(_ title: String, _ on: Binding<Bool>) -> some View {
        row(title) {
            YYSwitch(isOn: on, label: title)
        }
    }

    private func row(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Text(title).font(.yy(size: 12.5)).foregroundStyle(YYColor.t1)
            Spacer()
            content()
        }
    }

    /// 字体: the same 永 tiles and download feel as 设置 › 阅读, with 更多字体 at the end.
    @ViewBuilder private var fonts: some View {
        #if os(iOS)
        PhoneFontTiles(selected: FontShelf.id(of: model.settings), titled: false, strip: true) { id in
            useFace(id)
        }
        #else
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
            ForEach(macFontIDs, id: \.self) { id in
                FontTile(id: id, selected: FontShelf.id(of: model.settings) == id, pick: { useFace(id) },
                         remove: FontShelf.builtIn.contains(id) ? nil : { removeFontFromRow(id) },
                         compact: true)
            }
            MoreFontsTile(open: { model.fontBookShown = true }, compact: true)
        }
        .animation(YYMotion.layout, value: fontRow)
        .onAppear { fontRow = FontRow.ids() }
        .onReceive(NotificationCenter.default.publisher(for: .fontsChanged)) { _ in fontRow = FontRow.ids() }
        .onReceive(NotificationCenter.default.publisher(for: FontRow.changed)) { _ in fontRow = FontRow.ids() }
        #endif
    }

    private func useFace(_ id: String) {
        model.update { FontShelf.shared.apply(id, to: &$0) }
        FontShelf.shared.ensure(id)
    }

    #if os(macOS)
    /// Built-in three, the faces in the row, and this book's own face when it is another.
    private var macFontIDs: [String] {
        var ids = FontShelf.builtIn + fontRow.filter { !FontShelf.builtIn.contains($0) }
        let now = FontShelf.id(of: model.settings)
        if !ids.contains(now) { ids.append(now) }
        return ids
    }

    private func removeFontFromRow(_ id: String) {
        FontRow.remove(id)
        fontRow = FontRow.ids()
        if FontShelf.id(of: model.settings) == id {
            let fallback = switch FontShelf.shared.kind(id) {
            case .song, .fang: "serif"
            case .kai, .hand: "kai"
            case .hei: "system"
            }
            useFace(fallback)
        }
    }
    #endif

    private var resolvedPaper: PaperAppearance.Resolved { PaperAppearance.shared.resolve(model.settings) }

    private var followAppearance: Binding<Bool> {
        Binding(
            get: { PaperAppearance.shared.follow },
            set: { PaperAppearance.shared.setFollow($0, in: model.settings) { model.update($0) } }
        )
    }

    private var paperHeader: some View {
        HStack(spacing: 8) {
            Text("纸色").font(.yy(size: 11, weight: .semibold)).foregroundStyle(YYColor.t2)
            Spacer()
            Text("跟随外观").font(.yy(size: 11)).foregroundStyle(YYColor.t2)
            YYSwitch(isOn: followAppearance, label: String(localized: "跟随外观"))
        }
        .opacity(einkOn ? 0.45 : 1)
        .disabled(einkOn)
    }

    #if os(iOS)
    /// The phone keeps the strip: the presets, then 我的纸, a finger swipes along them; ＋ stays
    /// pinned at the right so making one is always in sight.
    private var papers: some View {
        let choice = resolvedPaper.choiceID
        return VStack(alignment: .leading, spacing: 8) {
            if einkOn {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                        .font(.yy(size: 11))
                    Text("墨水屏模式已接管纸色，关闭后恢复原纸色")
                        .font(.yy(size: 11))
                }
                .foregroundStyle(YYColor.t2)
            }
            paperHeader
            HStack(alignment: .top, spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(YYPaper.all) { paper in
                                PaperTile(paper: paper, texture: paper.hasNoiseTexture ? .grain : .none, name: paper.name, selected: choice == paper.id) {
                                    if let id = Paper(id: paper.id) {
                                        PaperAppearance.shared.pick(preset: id, in: model.settings) { model.update($0) }
                                    }
                                }
                                .id(paper.id)
                            }
                            ForEach(Papers.shared.list, id: \.id) { mine in
                                PaperTile(
                                    paper: YYPaper(custom: mine),
                                    texture: mine.texture,
                                    bgImage: mine.bgImage,
                                    bgImageMode: mine.bgImageMode ?? .cover,
                                    bgImageOpacity: mine.bgImageOpacity ?? 1.0,
                                    name: mine.name,
                                    selected: choice == mine.id
                                ) { choose(mine) }
                                    .id(mine.id)
                                    // 长按 / 右键: a menu card, 删除 in red in a group of its own.
                                    .contextMenu {
                                        Button(String(localized: "调整颜色"), systemImage: "drop.halffull") { editing = mine }
                                        Button(String(localized: "重命名"), systemImage: "pencil") { newName = mine.name; renaming = mine }
                                        Button(String(localized: "复制纸张"), systemImage: "plus.square.on.square") { duplicate(mine) }
                                        Divider()
                                        Button(String(localized: "删除…"), systemImage: "trash", role: .destructive) { confirming = YYConfirm(title: String(localized: "删除“\(mine.name)”？"), message: String(localized: "正在使用这张纸的书将恢复为相近的预设纸色。"), button: String(localized: "删除")) { delete(mine) } }
                                    }
                            }
                        }
                        .padding(.leading, 16).padding(.trailing, 12)
                    }
                    .scrollIndicators(.never)
                    // The paper the page is on stays in sight, a new one too.
                    .onAppear { proxy.scrollTo(choice, anchor: .center) }
                    .onChange(of: choice) { _, id in withAnimation(YYMotion.standard) { proxy.scrollTo(id, anchor: .center) } }
                }
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .leading, endPoint: .trailing).frame(width: 20)
                    }
                }
                Button { editing = newPaper() } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.yy(size: 15, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 46, height: 38)
                            .background(YYColor.inset, in: .rect(cornerRadius: 10))
                            .padding(2)
                        Text("新建").font(.yy(size: 10.5)).foregroundStyle(YYColor.t2).lineLimit(1)
                    }
                    .padding(.leading, 6)
                    .overlay(alignment: .leading) { Rectangle().fill(YYColor.line).frame(width: 0.5).padding(.vertical, 4) }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(Text("自定义纸张"))
                .accessibilityLabel(Text("自定义纸张"))
            }
            .padding(.leading, -16)
            .opacity(einkOn ? 0.45 : 1)
            .disabled(einkOn)
        }
    }
    #else
    /// 纸张选择: presets, 我的纸, and the standalone ＋ 新建 tile share a five-column grid so
    /// every preset stays visible on desktop while ＋ 新建 matches mobile's standalone tile style.
    /// Up to three rows (15 cells): past that the last cell is 全部, opening a scrollable page of
    /// every paper; the currently active custom paper always stays visible in the grid.
    private var papers: some View {
        let mine = Papers.shared.list
        let visibleMine = Self.visibleMacCustomPapers(mine, activeID: resolvedPaper.choiceID)
        let hasOverflow = mine.count > Self.macMaxInlineCustomPapers
        return VStack(alignment: .leading, spacing: 10) {
            if einkOn {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                        .font(.yy(size: 10.5))
                    Text("墨水屏模式已接管纸色，关闭后恢复原纸色")
                        .font(.yy(size: 10.5))
                }
                .foregroundStyle(YYColor.t2)
            }
            paperHeader
            paperGrid {
                ForEach(YYPaper.all) { presetTile($0) }
                ForEach(visibleMine, id: \.id) { mineTile($0) }
                addTile
                if hasOverflow { allTile(mine.count) }
            }
            .animation(YYMotion.layout, value: mine.map(\.id))
            .opacity(einkOn ? 0.45 : 1)
            .disabled(einkOn)
        }
    }

    #endif

    /// Three rows of five (15 cells) shared by the presets, 我的纸, ＋ 新建, and optional 全部:
    /// with 6 presets, up to 8 custom papers + 新建 fit directly; 9+ show 7 custom + 新建 + 全部.
    static let macMaxInlineCustomPapers = max(1, 15 - YYPaper.all.count - 1)

    static func visibleMacCustomPapers(_ mine: [CustomPaper], activeID: String) -> [CustomPaper] {
        guard mine.count > macMaxInlineCustomPapers else { return mine }
        var head = Array(mine.prefix(macMaxInlineCustomPapers - 1))
        if let on = mine.firstIndex(where: { $0.id == activeID }), on >= head.count, !head.isEmpty {
            head[head.count - 1] = mine[on]
        }
        return head
    }

    /// 全部纸张: the same kind of page as 更多, every paper, scrolling when they're many.
    private var allPapers: some View {
        let mine = Papers.shared.list
        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Text("全部纸张").font(.yy(size: 12.5, weight: .semibold)).foregroundStyle(YYColor.t1)
                HStack {
                    Button { all = false } label: {
                        Label("排版", systemImage: "chevron.left")
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(tint.accent)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        groupTitle(String(localized: "自带"), nil)
                        paperGrid { ForEach(YYPaper.all) { presetTile($0) } }
                        groupTitle(String(localized: "我的纸"), String(localized: "\(mine.count) 张"))
                        paperGrid {
                            ForEach(mine, id: \.id) { mineTile($0) }
                            addTile
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
                .onAppear { proxy.scrollTo(resolvedPaper.choiceID, anchor: .center) }
            }
            Text("右键一张自己调的纸：调整颜色、重命名、复制、删除。")
                .font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
        }
    }

    private func groupTitle(_ title: String, _ count: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.yy(size: 10.5, weight: .semibold)).foregroundStyle(YYColor.t2)
            if let count { Text(count).font(.yy(size: 10.5)).monospacedDigit().foregroundStyle(YYColor.t3) }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, -4)
    }

    /// Five columns.
    private func paperGrid(@ViewBuilder _ content: () -> some View) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), alignment: .center, spacing: 10, content: content)
    }

    private func presetTile(_ paper: YYPaper) -> some View {
        PaperTile(paper: paper, texture: paper.hasNoiseTexture ? .grain : .none, name: paper.name, selected: resolvedPaper.choiceID == paper.id) {
            if let id = Paper(id: paper.id) {
                PaperAppearance.shared.pick(preset: id, in: model.settings) { model.update($0) }
            }
        }
        .id(paper.id)
    }

    private func mineTile(_ mine: CustomPaper) -> some View {
        PaperTile(
            paper: YYPaper(custom: mine),
            texture: mine.texture,
            bgImage: mine.bgImage,
            bgImageMode: mine.bgImageMode ?? .cover,
            bgImageOpacity: mine.bgImageOpacity ?? 1.0,
            name: mine.name,
            selected: resolvedPaper.choiceID == mine.id
        ) { choose(mine) }
            .id(mine.id)
            // 长按 / 右键: a menu card, 删除 in red in a group of its own.
            .contextMenu {
                Button(String(localized: "调整颜色"), systemImage: "drop.halffull") { editing = mine }
                Button(String(localized: "重命名"), systemImage: "pencil") { newName = mine.name; renaming = mine }
                Button(String(localized: "复制纸张"), systemImage: "plus.square.on.square") { duplicate(mine) }
                Divider()
                Button(String(localized: "删除…"), systemImage: "trash", role: .destructive) { confirming = YYConfirm(title: String(localized: "删除“\(mine.name)”？"), message: String(localized: "正在使用这张纸的书将恢复为相近的预设纸色。"), button: String(localized: "删除")) { delete(mine) } }
            }
    }

    private var addTile: some View {
        PaperCellButton(title: String(localized: "新建"), help: String(localized: "自定义纸张")) {
            editing = newPaper()
        } face: {
            Image(systemName: "plus").font(.yy(size: 15, weight: .medium)).foregroundStyle(YYColor.t2)
        }
    }

    private func allTile(_ count: Int) -> some View {
        PaperCellButton(title: String(localized: "全部"), help: String(localized: "全部纸张")) {
            all = true
        } face: {
            Text("\(count)").font(.yy(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(YYColor.t1)
        }
    }

    private func choose(_ mine: CustomPaper) {
        PaperAppearance.shared.pick(custom: mine, in: model.settings) { model.update($0) }
    }

    private func newPaper() -> CustomPaper { Papers.shared.newDraft(from: model.settings) }

    /// 复制一张: straight onto the shelf of papers, named 豆沙绿 2 and so on, and on the page.
    private func duplicate(_ mine: CustomPaper) {
        if let saved = Papers.shared.duplicate(mine) { choose(saved) }
    }

    /// 删除, with 撤销 for a few seconds.
    private func delete(_ mine: CustomPaper) {
        let wasOn = resolvedPaper.custom?.id == mine.id || model.settings.customPaper == mine.id
        if model.settings.customPaper == mine.id { model.update { $0.customPaper = nil } }
        PaperAppearance.shared.forget(mine.id)
        Papers.shared.delete(mine.id)
        model.show(Library.Toast(icon: "trash", danger: true, title: String(localized: "已删除“\(mine.name)”"), detail: "", undo: { [model] in
            Papers.shared.restore(mine.id)
            if wasOn {
                PaperAppearance.shared.pick(custom: mine, in: model.settings) { model.update($0) }
            }
        }))
    }

    private func binding<T>(_ key: WritableKeyPath<ReaderSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: key] }, set: { value in model.update { $0[keyPath: key] = value } })
    }
}

/// Standalone paper-sized action tile (＋ 新建 / 全部) matching `PaperTile` and mobile's 新建 button.
private struct PaperCellButton<Face: View>: View {
    let title: String
    let help: String
    let action: () -> Void
    @ViewBuilder let face: () -> Face
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                face()
                    .frame(width: 46, height: 38)
                    .background(YYColor.inset, in: .rect(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(
                                hovered ? YYColor.t3.opacity(0.5) : (scheme == .dark ? Color.white.opacity(0.12) : YYColor.line),
                                lineWidth: 0.5
                            )
                    )
                    .brightness(hovered ? (scheme == .dark ? 0.04 : -0.025) : 0)
                    .padding(2)
                Text(title)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(hovered ? YYColor.t1 : YYColor.t2)
                    .lineLimit(1)
                    .frame(maxWidth: 50)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(Text(help))
        .accessibilityLabel(Text(help))
    }
}

/// A row of choices on an inset track, the chosen one lifted on a white chip. `small` is
/// The one beside 导出 in a shelf header.
struct Segments<T: Hashable, Label: View>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var small = false
    @ViewBuilder let label: (T, String) -> Label

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { value, title in
                let on = selection == value
                let ink: Color = on ? YYColor.t1 : YYColor.t2
                let chip: Color = on ? YYColor.card : .clear
                let shade: Double = on ? 0.07 : 0
                let size: CGFloat = small ? 11 : 12
                let height: CGFloat = small ? 24 : 30
                let corner: CGFloat = small ? 7 : 9
                Button { selection = value } label: {
                    label(value, title)
                        .font(.yy(size: size, weight: on ? .semibold : .regular))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(small ? 0.5 : 0.75)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: height)
                        .background(chip, in: .rect(cornerRadius: corner))
                        .shadow(color: .black.opacity(shade), radius: 1.5, y: 0.5)
                        .animation(YYMotion.quick, value: on)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(YYColor.inset, in: .rect(cornerRadius: small ? 10 : 12))
    }
}

// MARK: - 听书

/// The card over the reading capsule: the voice and 试听, speed (the pitch stays), the sleep
/// timer, and 逐句模式 · 只听.
struct ListenCard: View {
    let player: Player?
    @Binding var rate: Float
    /// Minutes of listening left in the chapter (or the PDF's page) at this speed.
    let minutesLeft: Int
    /// 只听, for a book; a PDF has no text of its own to hide.
    var listenOnly: Binding<Bool>?
    /// What a section is here: 章, or 页 in a PDF.
    var unit = String(localized: "章")
    /// 本书上下文：用于试听下一句原文与加载本书声音（PDF 为空）。
    var castBook: (core: YuyueCore, bookID: String, section: UInt32)?
    /// The open book, when this card is the reader's (used for the highlight-style subpage).
    private let reader: ReaderModel?
    private let onTogglePlay: (() -> Void)?
    private let openVoicePicker: (() -> Void)?
    private let openShadowing: (() -> Void)?
    private let openCast: (() -> Void)?
    private let openTheatre: (() -> Void)?
    private let openChapterExport: (() -> Void)?
    @State private var voicePickerShown = false
    @State private var sleepOpen = false
    @State private var highlightOpen = false
    @State private var mainHeight: CGFloat = 0
    @State private var castConfig = CastConfig(enabled: false, mode: .off, troupePreset: "cloud_director", narratorVoice: nil, dialogueVoice: nil, skipSpeechTags: false)
    @State private var castCharacters: [CastCharacter] = []
    @State private var currentTheatreEpisode: TheatreEpisode? = nil
    private let tint = YYTint.standard

    init(
        model: ReaderModel,
        openVoicePicker: (() -> Void)? = nil,
        openShadowing: (() -> Void)? = nil,
        openCast: (() -> Void)? = nil,
        openTheatre: (() -> Void)? = nil,
        openChapterExport: (() -> Void)? = nil
    ) {
        reader = model
        onTogglePlay = nil
        player = model.player
        _rate = Binding(get: { model.rate }, set: { model.rate = $0 })
        minutesLeft = Self.minutesLeft(model)
        listenOnly = Binding(get: { model.listenOnly }, set: { model.listenOnly = $0 })
        if let section = model.player?.spot?.section ?? model.section { castBook = (model.core, model.bookID, section) }
        self.openVoicePicker = openVoicePicker
        self.openShadowing = openShadowing
        self.openCast = openCast
        self.openTheatre = openTheatre
        self.openChapterExport = openChapterExport
    }

    init(
        player: Player?,
        rate: Binding<Float>,
        minutesLeft: Int,
        unit: String,
        openVoicePicker: (() -> Void)? = nil,
        openShadowing: (() -> Void)? = nil,
        onTogglePlay: (() -> Void)? = nil
    ) {
        reader = nil
        self.onTogglePlay = onTogglePlay
        self.player = player
        _rate = rate
        self.minutesLeft = minutesLeft
        self.unit = unit
        self.openVoicePicker = openVoicePicker
        self.openShadowing = openShadowing
        self.openCast = nil
        self.openTheatre = nil
        self.openChapterExport = nil
    }

    /// The speed track's marks.
    private static let rates: [Float] = [0.8, 1.0, 1.5, 2.0, 2.5, 3.0]

    var body: some View {
        Group {
            if let player, sleepOpen {
                ReaderTimerView(
                    player: player,
                    unit: unit,
                    chapterMinutesLeft: minutesLeft,
                    initialTab: .sleep,
                    backTitle: String(localized: "听书"),
                    onBack: {
                        withAnimation(YYMotion.standard) { sleepOpen = false }
                    }
                )
                .frame(minHeight: mainHeight, alignment: .top)
                .transition(
                    YYMotion.reduce
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        )
                )
            } else if let reader, highlightOpen {
                ReadHighlightListenSubpage(model: reader) {
                    withAnimation(YYMotion.standard) { highlightOpen = false }
                }
                .frame(minHeight: mainHeight, alignment: .top)
                .transition(
                    YYMotion.reduce
                        ? .opacity
                        : .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        )
                )
            } else {
                mainContent
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                        if h > 0, !sleepOpen, !highlightOpen { mainHeight = ceil(h) }
                    }
                    .transition(
                        YYMotion.reduce
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .leading).combined(with: .opacity),
                                removal: .move(edge: .leading).combined(with: .opacity)
                            )
                    )
            }
        }
        .clipped()
        .animation(YYMotion.standard, value: sleepOpen)
        .animation(YYMotion.standard, value: highlightOpen)
        .padding(.horizontal, 16)
        #if os(iOS)
        .padding(.top, 20)
        .padding(.bottom, 18)
        #else
        .padding(.vertical, 14)
        .frame(width: 454)
        // Let macOS NSPopover grow past `mainHeight` when a taller subpage (e.g. 朗读高亮) opens.
        .fixedSize(horizontal: false, vertical: true)
        #endif
        .onDisappear { Voices.stopPreview() }
        .onAppear { reloadCastAndTheatre() }
        .onReceive(NotificationCenter.default.publisher(for: CastScriptWorker.updated)) { _ in reloadCastAndTheatre() }
        .onReceive(NotificationCenter.default.publisher(for: TheatreWorker.updated)) { _ in reloadCastAndTheatre() }
        .task {
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "debugVoicePicker") { try? await Task.sleep(for: .seconds(0.8)); presentVoicePicker() }
            if UserDefaults.standard.bool(forKey: "debugListenHighlight") {
                try? await Task.sleep(for: .seconds(0.8))
                withAnimation(YYMotion.standard) { highlightOpen = true }
            }
            #endif
        }
        .sheet(isPresented: $voicePickerShown) {
            if let player {
                Self.voicePickerSheet(player: player, castBook: castBook) {
                    voicePickerShown = false
                }
            }
        }
    }

    private func presentVoicePicker() {
        if let openVoicePicker { openVoicePicker() } else { voicePickerShown = true }
    }

    @ViewBuilder
    static func voicePickerSheet(
        player: Player,
        castBook: (core: YuyueCore, bookID: String, section: UInt32)? = nil,
        onClose: @escaping () -> Void
    ) -> some View {
        let lang = player.language
        let fallback = VoicePickerSheet.sampleText(for: lang)
        let bookLine = castBook.map {
            CloneVoiceView.nextBookSentence(core: $0.core, bookID: $0.bookID, section: $0.section, player: player, language: lang)
        }
        VoicePickerSheet(
            title: String(localized: "声音"),
            language: lang,
            bookID: castBook?.bookID,
            selectedID: player.currentVoice(for: lang)?.id,
            sampleText: fallback,
            previewSentence: bookLine,
            sampleSource: castBook == nil ? nil : player.bookTitle,
            readyVoiceID: player.readyOfflineVoice?.id,
            // 指着试听: the sentence the book stopped on, in the voice pointed at.
            onPreview: { v in player.preview(v, text: bookLine.flatMap { $0.isEmpty ? nil : $0 } ?? fallback) },
            onSelect: { v in player.choose(v, for: lang) },
            onClose: {
                onClose()
                player.dismissReadyOfflineVoice()
            }
        )
        .presentationBackground(YYColor.bg)
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(macOS)
            HStack(spacing: 6) {
                Text(String(localized: "听书")).font(.yy(size: 13.5, weight: .bold)).foregroundStyle(YYColor.t1)
                if let player, (reader != nil || onTogglePlay != nil) {
                    if player.spot != nil {
                        Button {
                            if let reader { reader.stopListening() } else { player.stop() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "stop.fill")
                                    .font(.yy(size: 9, weight: .semibold))
                                Text("停止朗读")
                                    .font(.yy(size: 11, weight: .medium))
                            }
                            .foregroundStyle(YYColor.danger)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(YYColor.danger.opacity(0.11), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "停止朗读"))
                    } else {
                        Button {
                            if let reader { reader.togglePlay() } else { onTogglePlay?() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                    .font(.yy(size: 9, weight: .semibold))
                                Text("开始朗读")
                                    .font(.yy(size: 11, weight: .medium))
                            }
                            .foregroundStyle(YYColor.t1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(YYColor.inset, in: .capsule)
                            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "开始朗读"))
                    }
                }
                Spacer()
                if let player, player.stepMode {
                    HStack(spacing: 4) {
                        Key("↑")
                        Key("↓")
                        Text("上下句").padding(.trailing, 3)
                        Key("←")
                        Text("重播").padding(.trailing, 3)
                        Key("→")
                        Text("句末停").padding(.trailing, 3)
                        Key("H")
                        Text("划线")
                    }
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                } else {
                    HStack(spacing: 4) {
                        Key(String(localized: "空格"))
                        Text("暂停").padding(.trailing, 4)
                        Key("⌘[")
                        Key("⌘]")
                        Text("上一句 / 下一句")
                    }
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                }
            }
            #else
            if let player {
                HStack(alignment: .center, spacing: 8) {
                    Text(String(localized: "听书"))
                        .font(.yy(size: 15, weight: .bold))
                        .foregroundStyle(YYColor.t1)
                    if reader != nil || onTogglePlay != nil {
                        if player.spot != nil {
                            Button {
                                if let reader { reader.stopListening() } else { player.stop() }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "stop.fill")
                                        .font(.yy(size: 9.5, weight: .semibold))
                                    Text("停止朗读")
                                        .font(.yy(size: 11.5, weight: .semibold))
                                }
                                .foregroundStyle(YYColor.danger)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(YYColor.danger.opacity(0.11), in: .capsule)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                if let reader { reader.togglePlay() } else { onTogglePlay?() }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "play.fill")
                                        .font(.yy(size: 9.5, weight: .semibold))
                                    Text("开始朗读")
                                        .font(.yy(size: 11.5, weight: .semibold))
                                }
                                .foregroundStyle(YYColor.t1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(YYColor.inset, in: .capsule)
                                .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer()
                    if castBook != nil, let openChapterExport, player.currentVoice(for: player.language) != nil {
                        Button(action: openChapterExport) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.yy(size: 13, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                                .frame(width: 32, height: 32)
                                .background(YYColor.inset, in: .circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("导出本章音频与字幕"))
                    }
                    sleepToggleButton(player)
                }
                .padding(.horizontal, 2)
            }
            #endif
            if let player {
                if player.recording != nil { narrator(player) }
                if let hotNotice = player.thermalNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "thermometer.medium")
                            .font(.yy(size: 12))
                            .foregroundStyle(YYColor.warn)
                        Text(hotNotice)
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(YYColor.warn.opacity(0.10), in: .rect(cornerRadius: 11))
                }
                voice(player)
                if !player.narrated, case .downloading = KokoroDownload.shared.phase, CardVoice.supportsLanguage(player.language) {
                    KokoroPrepBanner(language: player.language, alwaysShowIdle: false)
                }
                speed(player)
                BookVolumeControl(
                    followSystem: player.followSystemVolume,
                    volume: player.bookVolume,
                    onFollowSystemChange: { player.setFollowSystemVolume($0) },
                    onVolumeChange: { player.setBookVolume($0) },
                    onToggleMute: { player.toggleMute() }
                )
                if let reader {
                    ReadHighlightListenRow(model: reader) {
                        withAnimation(YYMotion.standard) { highlightOpen = true }
                    }
                }
                if let castBook, let openTheatre {
                    theatreEntryBar(castBook: castBook, openTheatre: openTheatre)
                }
                tiles(player)
            }
        }
    }

    @ViewBuilder private func tiles(_ player: Player) -> some View {
        let items = Group {
            if let reader, reader.hasDialogue {
                Tile(
                    icon: "bubble.left.and.bubble.right",
                    title: String(localized: "对话气泡"),
                    detail: reader.bubbles ? String(localized: "开") : String(localized: "关"),
                    on: reader.bubbles
                ) {
                    reader.bubbles.toggle()
                }
                .help(String(localized: "书页对话排成气泡，点头像可原地改说话人"))
            }
            Tile(
                icon: "arrow.down.to.line",
                title: String(localized: "逐句模式"),
                detail: player.stepMode ? String(localized: "每句停下") : String(localized: "关"),
                on: player.stepMode
            ) {
                player.stepMode.toggle()
            }
            .help("每句朗读完毕自动暂停，按下一句继续")
            if let listenOnly {
                Tile(icon: "eye.slash", title: String(localized: "只听"), detail: String(localized: "隐藏原文"), on: listenOnly.wrappedValue) {
                    listenOnly.wrappedValue.toggle()
                }
            }
            #if os(macOS)
            Tile(
                icon: "captions.bubble",
                title: String(localized: "桌面书词"),
                detail: CaptionEngine.shared.shouldDisplayOverlay ? CaptionEngine.shared.settings.style.displayName : String(localized: "关"),
                on: CaptionEngine.shared.shouldDisplayOverlay
            ) {
                CaptionEngine.shared.toggleEnabledFromUI()
            }
            .help(String(localized: "开启或关闭桌面悬浮书词 (⌥⇧D)"))
            #elseif os(iOS)
            Tile(
                icon: "pip",
                title: String(localized: "悬浮书词"),
                detail: IOSCaptionPiPController.shared.isPiPActive ? String(localized: "画中画开") : CaptionEngine.shared.settings.style.displayName,
                on: IOSCaptionPiPController.shared.isPiPActive
            ) {
                IOSCaptionPiPController.shared.togglePiP()
            }
            #endif
            #if os(macOS)
            let timerOn = ReaderTimerSummary.isAnyActive(player: player)
            Tile(
                icon: player.sleep != .off ? "moon.zzz.fill" : "timer",
                title: String(localized: "定时"),
                detail: ReaderTimerSummary.unifiedDetail(player: player, unit: unit),
                on: timerOn
            ) {
                withAnimation(YYMotion.standard) { sleepOpen.toggle() }
            }
            .help(String(localized: "定时：睡眠定时与休息提醒"))
            #endif
            if ShadowingFeature.enabled, openShadowing != nil || reader != nil {
                Tile(
                    icon: "waveform.and.mic",
                    title: String(localized: "跟读"),
                    detail: String(localized: "专注练句"),
                    on: false
                ) {
                    if let openShadowing {
                        openShadowing()
                    } else {
                        reader?.openBookShadowingStream()
                    }
                }
                .help(String(localized: "打开专注跟读练习页，逐句听读与评分"))
            }
        }
        #if os(iOS)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            items
        }
        #else
        let cols = macTileColumns
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: cols), spacing: 6) {
            items
        }
        #endif
    }

    #if os(macOS)
    private var macTileColumns: Int {
        var count = 3
        if reader?.hasDialogue == true { count += 1 }
        if listenOnly != nil { count += 1 }
        if ShadowingFeature.enabled && (openShadowing != nil || reader != nil) { count += 1 }
        return max(3, min(6, count))
    }
    #endif

    private func voice(_ player: Player) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let castBook, openCast != nil {
                castModeSegmentBar(player: player, castBook: castBook)
            }
            if castBook != nil, let openCast, castConfig.mode == .dualVoice {
                let narV = castConfig.narratorVoice.flatMap { Voices.find($0, bookID: castBook?.bookID) } ?? player.currentVoice(for: player.language)
                let dlgV = castConfig.dialogueVoice.flatMap { Voices.find($0, bookID: castBook?.bookID) } ?? player.currentVoice(for: player.language)
                Button(action: openCast) {
                    HStack(spacing: 10) {
                        SpeakingBars(color: YYColor.t1, paused: player.state != .playing)
                            .frame(width: 32, height: 32)
                            .background(YYColor.card, in: .rect(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(YYColor.line, lineWidth: 0.5))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "旁白与对白"))
                                .font(.yy(size: 12.5, weight: .semibold))
                                .foregroundStyle(YYColor.t1)
                            Text(String(localized: "旁白 \(narV.map(Voices.title) ?? "默认") · 对白 \(dlgV.map(Voices.title) ?? "默认")"))
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 3) {
                            Text(String(localized: "更换声音"))
                            Image(systemName: "chevron.right").font(.yy(size: 9, weight: .semibold))
                        }
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t2)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else if let castBook, let openCast, castConfig.mode == .troupe {
                let active = castCharacters.filter { $0.linesHere > 0 }.sorted { $0.linesHere > $1.linesHere }
                let names = active.prefix(4).map(\.name).joined(separator: "、") + (active.count > 4 ? String(localized: " 等") : "")
                let castState = CastScriptWorker.shared.state(for: castBook.bookID)
                let isRunning: Bool = {
                    if case .running = castState { return true }
                    return false
                }()
                let runDetail: String? = {
                    if case .running(_, _, _, let applied, let totalQ) = castState {
                        if active.isEmpty {
                            return String(localized: "正在分析本章对白，角色将逐一出现")
                        }
                        return totalQ > 0
                            ? String(localized: "已发现 \(active.count) 位 · 匹配 \(applied) / \(totalQ) 句")
                            : names
                    }
                    return nil
                }()
                let stopReason: String? = {
                    if case .stopped(let msg) = castState { return msg }
                    return nil
                }()
                HStack(spacing: 8) {
                    Button(action: openCast) {
                        HStack(spacing: 10) {
                            if isRunning && active.isEmpty {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 26, height: 26)
                                    .background(YYColor.card, in: .circle)
                            } else {
                                HStack(spacing: -6) {
                                    if active.isEmpty {
                                        CastGhostAvatar(glyph: String(localized: "旁"), size: 26, active: false)
                                    } else {
                                        ForEach(active.prefix(4), id: \.id) { ch in
                                            CastAvatarCircle(avatar: ch.avatar, hex: ch.color, size: 26, active: false)
                                        }
                                    }
                                }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(
                                        isRunning
                                            ? (active.isEmpty ? String(localized: "正在识别本章角色…") : String(localized: "识别中 · 已发现 \(active.count) 位角色"))
                                            : (active.isEmpty ? String(localized: "全角色朗读") : String(localized: "本章 \(active.count) 位出场角色"))
                                    )
                                    .font(.yy(size: 12.5, weight: .semibold))
                                    .foregroundStyle(YYColor.t1)
                                    if isRunning && !active.isEmpty {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.75)
                                    }
                                }
                                Text(stopReason ?? runDetail ?? (active.isEmpty ? String(localized: "点右侧查看或分配角色声音") : names))
                                    .font(.yy(size: 10.5))
                                    .foregroundStyle(stopReason != nil ? YYColor.danger : YYColor.t2)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if stopReason == nil {
                                HStack(spacing: 3) {
                                    Text(String(localized: "演员表"))
                                    Image(systemName: "chevron.right").font(.yy(size: 9, weight: .semibold))
                                }
                                .font(.yy(size: 11))
                                .foregroundStyle(YYColor.t2)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    if stopReason != nil {
                        Button(String(localized: "重试")) {
                            CastScriptWorker.shared.ensureAttributed(
                                core: castBook.core,
                                bookID: castBook.bookID,
                                section: castBook.section,
                                prefetchNext: true,
                                userInitiated: true
                            )
                        }
                        .font(.yy(size: 11, weight: .semibold))
                        .foregroundStyle(YYColor.danger)
                        .buttonStyle(.plain)
                    }
                }
            } else {
                voiceRowInner(player)
            }
        }
        .padding(.horizontal, 8).padding(.top, 7).padding(.bottom, 8)
        .background(YYColor.inset, in: .rect(cornerRadius: 13))
    }

    private func theatreEntryBar(
        castBook: (core: YuyueCore, bookID: String, section: UInt32),
        openTheatre: @escaping () -> Void
    ) -> some View {
        let worker = TheatreWorker.shared
        let busyText = worker.backgroundStatusText(bookID: castBook.bookID, section: castBook.section)
        let isReady = currentTheatreEpisode?.status == .ready
        let sceneCount = currentTheatreEpisode?.scenes.count ?? 0
        let subText: String = if let busyText {
            String(localized: "后台生成中 · \(busyText)")
        } else if isReady {
            String(localized: "已就绪 · \(sceneCount) 段")
        } else {
            String(localized: "本章未生成 · 改编为多人演绎")
        }
        let actText: String = if busyText != nil {
            String(localized: "看进度")
        } else if isReady {
            String(localized: "去收听")
        } else {
            String(localized: "生成")
        }
        return Button(action: openTheatre) {
            HStack(spacing: 10) {
                Image(systemName: "headphones")
                    .font(.yy(size: 14, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .frame(width: 32, height: 32)
                    .background(YYColor.card, in: .rect(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(YYColor.line, lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(String(localized: "声剧"))
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                        if isReady {
                            Text(String(localized: "已就绪"))
                                .font(.yy(size: 9.5, weight: .medium))
                                .foregroundStyle(YYColor.ok)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(YYColor.ok.opacity(0.12), in: .rect(cornerRadius: 4))
                        }
                    }
                    Text(subText)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Text(actText)
                    Image(systemName: "chevron.right").font(.yy(size: 9, weight: .semibold))
                }
                .font(.yy(size: 11.5, weight: .medium))
                .foregroundStyle(YYColor.t1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7.5)
            .background(YYColor.inset, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.985))
    }

    private func castModeSegmentBar(
        player: Player,
        castBook: (core: YuyueCore, bookID: String, section: UInt32)
    ) -> some View {
        let items: [(CastMode, String)] = [
            (.off, String(localized: "单声")),
            (.dualVoice, String(localized: "旁白对白")),
            (.troupe, String(localized: "全角色")),
        ]
        return HStack(spacing: 2) {
            ForEach(items, id: \.0) { mode, label in
                let on = castConfig.mode == mode
                Button {
                    withAnimation(YYMotion.quick) {
                        var next = castConfig
                        next.mode = mode
                        next.enabled = mode != .off
                        castConfig = next
                        try? castBook.core.castSetConfig(bookId: castBook.bookID, config: next)
                        if mode == .troupe {
                            CastScriptWorker.shared.ensureAttributed(core: castBook.core, bookID: castBook.bookID, section: castBook.section, prefetchNext: true, userInitiated: true)
                        }
                        player.speakersChanged()
                        NotificationCenter.default.post(name: CastScriptWorker.updated, object: castBook.bookID)
                    }
                } label: {
                    Text(label)
                        .font(.yy(size: 11, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(YYColor.card)
                                    .shadow(color: .black.opacity(0.07), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(YYColor.t1.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func reloadCastAndTheatre() {
        guard let castBook else { return }
        if let cfg = try? castBook.core.castConfig(bookId: castBook.bookID) {
            castConfig = cfg
        }
        castCharacters = (try? castBook.core.castCharacters(bookId: castBook.bookID, uptoSection: castBook.section)) ?? []
        currentTheatreEpisode = try? castBook.core.theatreEpisode(bookId: castBook.bookID, section: castBook.section)
    }

    private func voiceRowInner(_ player: Player) -> some View {
        let language = player.language
        let current = player.currentVoice(for: language)
        let preview = PreviewState.shared
        let previewLoading = current.map { preview.voiceID == $0.id && preview.started == nil } ?? false
        let previewPlaying = current.map { preview.voiceID == $0.id && preview.started != nil } ?? false
        let previewActive = previewLoading || previewPlaying
        let previewFailed = current.map { preview.failedID == $0.id } ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                // Animated speaking bars: they move while the voice reads or previews.
                SpeakingBars(color: YYColor.t1, paused: player.state != .playing && !previewPlaying)
                    .frame(width: 32, height: 32)
                    .background(YYColor.card, in: .rect(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(YYColor.line, lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(current.map(Voices.title) ?? String(localized: "没有能读的声音"))
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                        if current is SystemVoice {
                            Text("系统自带")
                                .font(.yy(size: 9.5, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(YYColor.t1.opacity(0.06), in: .rect(cornerRadius: 4))
                                .fixedSize()
                        }
                    }
                    Text(voiceLine(player, current))
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t2)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                if let current {
                    Button {
                        if previewActive {
                            Voices.stopPreview()
                        } else {
                            player.preview(current, text: sample(language))
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Group {
                                if previewLoading {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.72)
                                        .tint(YYColor.t2)
                                } else if previewPlaying {
                                    Image(systemName: "stop.fill")
                                        .font(.yy(size: 8))
                                        .foregroundStyle(tint.accent)
                                } else {
                                    Image(systemName: "play.fill")
                                        .font(.yy(size: 8.5))
                                        .foregroundStyle(YYColor.t1)
                                }
                            }
                            .frame(width: 11, height: 11)
                            Text(previewPlaying ? String(localized: "停止") : String(localized: "试听"))
                                .foregroundStyle(previewLoading ? YYColor.t2 : YYColor.t1)
                        }
                        .font(.yy(size: 11, weight: .semibold))
                        .padding(.leading, 8).padding(.trailing, 10)
                        .frame(height: 26)
                        .background(YYColor.card, in: .capsule)
                        .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
                        .animation(YYMotion.quick, value: previewLoading)
                        .animation(YYMotion.quick, value: previewPlaying)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                    .fixedSize()
                    .accessibilityLabel(previewLoading ? String(localized: "准备中") : previewPlaying ? String(localized: "停止试听") : String(localized: "试听"))
                }
                Button { presentVoicePicker() } label: {
                    HStack(spacing: 3) {
                        if player.readyOfflineVoice != nil {
                            Circle()
                                .fill(YYColor.ok)
                                .frame(width: 6, height: 6)
                        }
                        Text("换声音")
                        Image(systemName: "chevron.right").font(.yy(size: 9, weight: .semibold))
                    }
                    .font(.yy(size: 11))
                    .foregroundStyle(player.readyOfflineVoice != nil ? YYColor.t1 : YYColor.t2)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .padding(.trailing, 2)
            }
            if previewFailed {
                Text(preview.failedMessage ?? String(localized: "试听暂不可用，请检查网络或稍后再试"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.danger)
                    .padding(.leading, 42)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .animation(YYMotion.quick, value: previewFailed)
    }

    /// Under the voice's name: while a better offline voice downloads and a fallback voice stands in,
    /// tell the user it will prompt when ready; otherwise 正在朗读 and where it reads from.
    private func voiceLine(_ player: Player, _ current: (any Voice)?) -> String {
        if let ready = player.readyOfflineVoice {
            return String(localized: "离线声音「\(Voices.title(ready))」已就绪 · 点击右侧切换声音")
        }
        let isOfflineDownloading: Bool = switch KokoroDownload.shared.phase {
        case .downloading: true
        default: false
        }
        let isFallbackVoice = current is SystemVoice || (current as? CloudVoice)?.provider == .free
        if isFallbackVoice, !player.hasSavedVoice(for: player.language),
           CardVoice.supportsLanguage(player.language),
           isOfflineDownloading {
            return String(localized: "离线旁白下载中，下载完成后将提示切换")
        }
        let parts = [player.state == .playing ? String(localized: "正在朗读") : nil,
                     languageName(player.language),
                     current?.isOffline == false ? String(localized: "云端（已读内容本地缓存）") : String(localized: "本地离线")]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// 原声: a recording is laid against this book; off reads it in the voice below instead.
    private func narrator(_ player: Player) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "person.wave.2")
                .font(.yy(size: 15, weight: .medium))
                .foregroundStyle(player.usesRecording ? tint.accent : YYColor.t1)
                .frame(width: 36, height: 36)
                .background(player.usesRecording ? tint.accentSoft : YYColor.card, in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text("原声").font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t1)
                Text(player.usesRecording ? String(localized: "播放有声书原声，缺失处自动补读；若高亮错位，选中正在念的句子点「对准」") : String(localized: "已关闭，使用下方朗读音色"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t2)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            YYSwitch(isOn: Binding(get: { player.usesRecording }, set: { player.usesRecording = $0 }), label: String(localized: "原声"))
        }
        .padding(10)
        .background(YYColor.inset, in: .rect(cornerRadius: 14))
    }

    private func speed(_ player: Player) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("速度").font(.yy(size: 11.5, weight: .semibold)).foregroundStyle(YYColor.t1)
                Text(rateText(rate) + "×").font(.yy(size: 17, weight: .bold)).foregroundStyle(YYColor.t1)
                HStack(spacing: 4) {
                    Button {
                        rate = max(0.8, ((rate - 0.1) * 10).rounded() / 10)
                    } label: {
                        Text("−")
                            .font(.yy(size: 13, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                            .frame(width: 22, height: 22)
                            .background(YYColor.inset, in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(Text(String(localized: "减速")))

                    Button {
                        rate = min(3.0, ((rate + 0.1) * 10).rounded() / 10)
                    } label: {
                        Text("+")
                            .font(.yy(size: 13, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                            .frame(width: 22, height: 22)
                            .background(YYColor.inset, in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(Text(String(localized: "加速")))
                }
                if abs(rate - 1.0) > 0.02 {
                    Button(String(localized: "重置")) { rate = 1.0 }
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .buttonStyle(.plain)
                } else {
                    Text("不变调")
                        .font(.yy(size: 10, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(YYColor.inset, in: .rect(cornerRadius: 5))
                }
                Spacer()
                Text("本\(unit)约剩 \(minutesLeft) 分钟")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
            }
            .monospacedDigit()
            .padding(.horizontal, 2)
            VStack(spacing: 2) {
            Slider(value: Binding(get: { min(3.0, max(0.8, Double(rate))) }, set: { rate = Float(($0 * 10).rounded() / 10) }), in: 0.8 ... 3.0)
                .controlSize(.small)
                .accessibilityLabel(Text("速度"))
                .accessibilityValue(Text(String(format: "%.1f×", rate)))
                .tint(YYColor.t1)
            GeometryReader { g in
                ForEach(Self.rates, id: \.self) { mark in
                    Button { rate = mark } label: {
                        Text(rateText(mark))
                            .font(.yy(size: 10, weight: abs(rate - mark) < 0.05 ? .bold : .regular))
                            .foregroundStyle(abs(rate - mark) < 0.05 ? YYColor.t1 : YYColor.t3)
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .position(x: 8 + (g.size.width - 16) * CGFloat((mark - 0.8) / 2.2), y: 7)
                }
            }
            .frame(height: 14)
            }
            .padding(.horizontal, 9).padding(.top, 2)
        }
    }

    #if !os(macOS)
    private func sleepToggleButton(_ player: Player) -> some View {
        let sleepOn = player.sleep != .off
        let restOn = RestReminderManager.shared.enabled
        let on = sleepOn || restOn
        let highlighted = on || sleepOpen
        let badge = ReaderTimerSummary.sleepBadge(player: player, unit: unit)
            ?? ReaderTimerSummary.restBadge(isSleepArmed: sleepOn)
        let iconName = sleepOn ? "moon.zzz.fill" : (restOn ? "cup.and.saucer" : "timer")
        return Button {
            withAnimation(YYMotion.standard) { sleepOpen.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.yy(size: 13, weight: .medium))
                if let badge {
                    Text(badge)
                        .font(.yy(size: 11, weight: .semibold))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(highlighted ? tint.accent : YYColor.t2)
            .padding(.horizontal, badge != nil ? 10 : 0)
            .frame(minWidth: 32, minHeight: 32)
            .background(highlighted ? tint.accentSoft : YYColor.inset, in: .capsule)
            .overlay(Capsule().strokeBorder(highlighted ? tint.accent.opacity(0.26) : YYColor.line, lineWidth: 0.5))
            .contentShape(Capsule().inset(by: -4))
            .animation(YYMotion.quick, value: highlighted)
            .animation(YYMotion.quick, value: on)
        }
        .buttonStyle(YYPressStyle(scale: 0.92))
        .fixedSize()
        .help(String(localized: "定时：睡眠定时与休息提醒"))
        .accessibilityLabel(String(localized: "定时"))
        .accessibilityValue(ReaderTimerSummary.unifiedDetail(player: player, unit: unit))
    }
    #endif

    /// Minutes of listening left in the chapter at this speed (about 220 characters a minute at 1×).
    private static func minutesLeft(_ model: ReaderModel) -> Int {
        guard let section = model.section, let s = model.detail?.sections[safe: Int(section)] else { return 0 }
        let n = max(1, Int(s.sentences))
        let left = Double(s.units) * Double(n - model.sentence) / Double(n)
        return max(1, Int((left / 220 / Double(max(0.5, model.rate))).rounded()))
    }

    private func rateText(_ rate: Float) -> String {
        rate.formatted(.number.precision(.fractionLength(1)))
    }

    private func languageName(_ tag: String) -> String {
        let t = tag.lowercased()
        if t.hasPrefix("zh") { return t.contains("hant") || t.contains("tw") || t.contains("hk") ? String(localized: "繁体中文") : String(localized: "中文") }
        return Locale(identifier: "zh-Hans").localizedString(forLanguageCode: tag) ?? tag
    }

    private func sample(_ tag: String) -> String {
        if tag.lowercased().hasPrefix("zh") { return "你好，我来给你读这本书。" }
        return "Hello, I'll read this book to you."
    }
}

/// A key cap: 空格 · ⌘[.
private struct Key: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.yy(size: 10, weight: .semibold))
            .foregroundStyle(YYColor.t1)
            .padding(.horizontal, 4)
            .frame(minWidth: 18).frame(height: 17)
            .background(YYColor.inset, in: .rect(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(YYColor.line, lineWidth: 0.5))
    }
}

private struct Tile: View {
    let icon: String
    let title: String
    let detail: String
    let on: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            #if os(macOS)
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.yy(size: 13.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Text(title)
                    .font(.yy(size: 10.5, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Text(detail)
                    .font(.yy(size: 9.5))
                    .foregroundStyle(YYColor.t2)
                    .lineLimit(1)
            }
            .opacity(enabled ? 1 : 0.45)
            .padding(.horizontal, 4)
            .frame(height: 54)
            .frame(maxWidth: .infinity)
            .background(on ? YYColor.card : YYColor.inset, in: .rect(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(on ? YYColor.line : Color.clear, lineWidth: 0.5)
            )
            .shadow(color: on ? Color.black.opacity(0.07) : Color.clear, radius: 4, y: 1.5)
            .animation(YYMotion.quick, value: on)
            .contentShape(.rect)
            #else
            HStack(spacing: 9) {
                Image(systemName: icon).font(.yy(size: 14, weight: .medium)).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.yy(size: 11.5, weight: .semibold))
                    Text(detail).font(.yy(size: 10)).foregroundStyle(YYColor.t2)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(YYColor.t1)
            .opacity(enabled ? 1 : 0.45)
            .padding(.horizontal, 10)
            .frame(height: 44)
            .frame(maxWidth: .infinity)
            .background(on ? YYColor.card : YYColor.inset, in: .rect(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(on ? YYColor.line : Color.clear, lineWidth: 0.5)
            )
            .shadow(color: on ? Color.black.opacity(0.07) : Color.clear, radius: 4, y: 1.5)
            .animation(YYMotion.quick, value: on)
            .contentShape(.rect)
            #endif
        }
        .buttonStyle(YYPressStyle(scale: 0.97))
    }
}

/// Independent paper sheet for exporting the current chapter's TTS audio and/or synchronized `.lrc`
/// subtitles. Lives outside transient `ListenCard` popovers so choosing a destination folder and
/// tracking synthesis progress never get cancelled on popover dismissal.
struct ChapterAudioExportSheet: View {
    let core: YuyueCore
    let bookID: String
    let section: UInt32
    let bookTitle: String
    let chapterTitle: String
    let language: String
    let voice: any Voice
    let onClose: () -> Void

    @State private var exporter = ChapterAudioExporter()
    @State private var content: ChapterAudioExporter.ExportContent = .audioAndLrc
    @State private var overrideVoice: (any Voice)?
    @State private var voicePickerOpen = false
    @State private var availableVoices: [any Voice] = []
    @State private var chosenDir: URL?
    #if os(iOS)
    @State private var shareURLs: [URL]?
    #endif

    private var activeVoice: any Voice {
        overrideVoice ?? voice
    }

    private var isVoiceOverridden: Bool {
        guard let ov = overrideVoice else { return false }
        return ov.id != voice.id
    }

    private var subtitleText: String {
        let ch = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return ch.isEmpty ? bookTitle : ch
    }

    private func finishedTitle(for res: ChapterAudioExporter.ExportResult) -> String {
        switch res.content {
        case .audioAndLrc: String(localized: "已导出音频与 LRC 字幕")
        case .audioOnly: String(localized: "已导出音频")
        case .lrcOnly: String(localized: "已导出 LRC 字幕")
        }
    }

    var body: some View {
        #if os(macOS)
        Group {
            if voicePickerOpen && !exporter.isRunning {
                VStack(alignment: .leading, spacing: 12) {
                    YYSheetHeader(
                        title: String(localized: "选择本次导出声音"),
                        subtitle: String(localized: "仅本次"),
                        back: {
                            withAnimation(YYMotion.quick) { voicePickerOpen = false }
                        },
                        close: closeSheet
                    )

                    ExportVoiceInlinePicker(
                        voices: availableVoices,
                        defaultVoiceID: voice.id,
                        selectedVoiceID: activeVoice.id,
                        fillsAvailableHeight: true
                    ) { picked in
                        withAnimation(YYMotion.quick) {
                            overrideVoice = picked.id == voice.id ? nil : picked
                            voicePickerOpen = false
                        }
                    }

                    HStack(spacing: 8) {
                        Text("仅本次导出生效，不影响当前朗读")
                            .font(.yy(size: PanelScale.k * 11))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if isVoiceOverridden {
                            Button("恢复默认") {
                                withAnimation(YYMotion.quick) {
                                    overrideVoice = nil
                                    voicePickerOpen = false
                                }
                            }
                            .font(.yy(size: PanelScale.k * 11, weight: .medium))
                            .foregroundStyle(YYColor.ok)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 2)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    YYSheetHeader(
                        title: String(localized: "导出本章音频与字幕"),
                        subtitle: subtitleText,
                        close: closeSheet
                    )

                    contentBody

                    Spacer(minLength: 4)

                    VStack(alignment: .leading, spacing: 10) {
                        Rectangle()
                            .fill(YYColor.line)
                            .frame(height: 0.5)
                        HStack(spacing: 8) {
                            Spacer(minLength: 8)
                            macFooterButtons
                        }
                    }
                }
            }
        }
        .padding(.horizontal, YYUI.s(18))
        .padding(.top, YYUI.sheetGrabberTop)
        .padding(.bottom, YYUI.s(14))
        .frame(width: 440, height: 400, alignment: .topLeading)
        .background(YYColor.bg)
        .onAppear { loadAvailableVoices() }
        .onDisappear { exporter.cancel() }
        #else
        NavigationStack {
            Group {
                if voicePickerOpen && !exporter.isRunning {
                    VStack(alignment: .leading, spacing: 10) {
                        ExportVoiceInlinePicker(
                            voices: availableVoices,
                            defaultVoiceID: voice.id,
                            selectedVoiceID: activeVoice.id,
                            fillsAvailableHeight: true
                        ) { picked in
                            withAnimation(YYMotion.quick) {
                                overrideVoice = picked.id == voice.id ? nil : picked
                                voicePickerOpen = false
                            }
                        }

                        HStack(spacing: 8) {
                            Text("仅本次导出生效，不影响当前朗读")
                                .font(.yy(size: PanelScale.k * 11))
                                .foregroundStyle(YYColor.t3)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if isVoiceOverridden {
                                Button("恢复默认") {
                                    withAnimation(YYMotion.quick) {
                                        overrideVoice = nil
                                        voicePickerOpen = false
                                    }
                                }
                                .font(.yy(size: PanelScale.k * 11, weight: .medium))
                                .foregroundStyle(YYColor.ok)
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                    .padding(.horizontal, YYUI.s(16))
                    .padding(.top, YYUI.s(10))
                    .padding(.bottom, YYUI.s(16))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(YYColor.bg.ignoresSafeArea())
                } else {
                    YYPage {
                        VStack(alignment: .leading, spacing: 12) {
                            contentBody
                            iosPrimaryAction
                        }
                        .padding(.top, YYUI.s(10))
                    }
                }
            }
            .navigationTitle(voicePickerOpen ? String(localized: "选择本次导出声音") : String(localized: "导出本章音频与字幕"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if voicePickerOpen {
                        Button {
                            withAnimation(YYMotion.quick) { voicePickerOpen = false }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.yy(size: 13, weight: .semibold))
                                Text("返回")
                            }
                        }
                    } else {
                        Button("关闭", action: closeSheet)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { loadAvailableVoices() }
        .onDisappear { exporter.cancel() }
        .sheet(isPresented: Binding(
            get: { shareURLs != nil },
            set: { if !$0 { shareURLs = nil } }
        )) {
            if let urls = shareURLs {
                ActivitySheet(items: urls)
            }
        }
        .onChange(of: exporter.phase) { _, next in
            if case .finished(let res) = next {
                shareURLs = res.exportedURLs
            }
        }
        #endif
    }

    private var audioExtPreview: String {
        activeVoice is CloudVoice ? "mp3" : "wav"
    }

    private var audioFormatBadge: String {
        activeVoice is CloudVoice ? "MP3" : "WAV"
    }

    private var previewFileNames: [String] {
        let base = ChapterAudioExporter.exportFileBase(bookTitle: bookTitle, chapterTitle: chapterTitle, section: section)
        switch content {
        case .audioAndLrc: return ["\(base).\(audioExtPreview)", "\(base).lrc"]
        case .audioOnly: return ["\(base).\(audioExtPreview)"]
        case .lrcOnly: return ["\(base).lrc"]
        }
    }

    private func optionSummary(for item: ChapterAudioExporter.ExportContent) -> String {
        switch item {
        case .audioAndLrc: String(localized: "同时导出朗读音频与同步字幕")
        case .audioOnly: String(localized: "仅导出本章完整朗读音频")
        case .lrcOnly: String(localized: "仅导出带时间轴的同步字幕")
        }
    }

    private func optionBadges(for item: ChapterAudioExporter.ExportContent) -> [String] {
        switch item {
        case .audioAndLrc: [audioFormatBadge, "LRC"]
        case .audioOnly: [audioFormatBadge]
        case .lrcOnly: ["LRC"]
        }
    }

    private func runningTitle(done: Int, total: Int) -> String {
        switch content {
        case .audioOnly: String(localized: "正在生成音频（\(done) / \(total)）")
        case .lrcOnly: String(localized: "正在生成 LRC 字幕（\(done) / \(total)）")
        case .audioAndLrc: String(localized: "正在生成音频与字幕（\(done) / \(total)）")
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        // Clickable voice row: swaps in place to the temporary per-export voice picker
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard !exporter.isRunning else { return }
                withAnimation(YYMotion.quick) {
                    voicePickerOpen = true
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.yy(size: PanelScale.k * 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 22, height: 22)
                        .background(YYColor.inset, in: .circle)
                    Text("朗读声音")
                        .font(.yy(size: PanelScale.k * 12))
                        .foregroundStyle(YYColor.t2)
                        .fixedSize()
                    if isVoiceOverridden {
                        Text("仅本次")
                            .font(.yy(size: PanelScale.k * 10, weight: .medium))
                            .foregroundStyle(YYColor.ok)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(YYColor.ok.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .fixedSize()
                    }
                    Spacer(minLength: 6)
                    Text(Voices.title(activeVoice))
                        .font(.yy(size: PanelScale.k * 12, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.yy(size: PanelScale.k * 10, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(YYColor.line, lineWidth: 0.5)
                )
                .contentShape(.rect)
            }
            .buttonStyle(YYPressStyle(scale: 0.99))
            .disabled(exporter.isRunning)

            if isVoiceOverridden {
                HStack(spacing: 8) {
                    Text("仅本次导出生效，不影响当前朗读")
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("恢复默认") {
                        withAnimation(YYMotion.quick) { overrideVoice = nil }
                    }
                    .font(.yy(size: PanelScale.k * 11, weight: .medium))
                    .foregroundStyle(YYColor.ok)
                    .buttonStyle(.plain)
                    .disabled(exporter.isRunning)
                }
                .padding(.horizontal, 4)
            }
        }

        if case .idle = exporter.phase {
            // Three clean selectable cards with semantic green check indicator (zero black, zero beige flood)
            VStack(spacing: 8) {
                ForEach(ChapterAudioExporter.ExportContent.allCases, id: \.self) { item in
                    exportOptionCard(item)
                }
            }

            // Live output filename preview
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("将保存为")
                    .font(.yy(size: PanelScale.k * 11))
                    .foregroundStyle(YYColor.t3)
                    .fixedSize()
                Spacer(minLength: 4)
                Text(previewFileNames.joined(separator: " · "))
                    .font(.yy(size: PanelScale.k * 11, design: .monospaced))
                    .foregroundStyle(YYColor.t2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 2)
        } else {
            exportOptionCard(content)
                .disabled(true)
        }

        switch exporter.phase {
        case .idle:
            EmptyView()

        case .running(let done, let total):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(runningTitle(done: done, total: total))
                        .font(.yy(size: PanelScale.k * 12, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .monospacedDigit()
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if total > 0 {
                        Text("\(Int((Double(done) / Double(total) * 100).rounded()))%")
                            .font(.yy(size: PanelScale.k * 11, design: .monospaced))
                            .foregroundStyle(YYColor.t2)
                            .monospacedDigit()
                    }
                }
                if total > 0 {
                    let frac: CGFloat = CGFloat(min(1.0, max(0.0, Double(done) / Double(total))))
                    Capsule()
                        .fill(YYColor.inset)
                        .frame(height: 4)
                        .overlay(alignment: .leading) {
                            GeometryReader { g in
                                Capsule()
                                    .fill(YYColor.ok)
                                    .frame(width: g.size.width * frac)
                                    .animation(YYMotion.quick, value: done)
                            }
                        }
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(YYColor.line, lineWidth: 0.5)
            )

        case .finished(let res):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.yy(size: PanelScale.k * 13))
                        .foregroundStyle(YYColor.ok)
                    Text(finishedTitle(for: res))
                        .font(.yy(size: PanelScale.k * 12, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                }
                ForEach(res.exportedURLs, id: \.self) { url in
                    Text(url.lastPathComponent)
                        .font(.yy(size: PanelScale.k * 11, design: .monospaced))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(YYColor.ok.opacity(0.32), lineWidth: 0.75)
            )

        case .failed(let msg):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.yy(size: PanelScale.k * 12.5))
                    .foregroundStyle(YYColor.danger)
                Text(msg)
                    .font(.yy(size: PanelScale.k * 11.5))
                    .foregroundStyle(YYColor.danger)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(YYColor.danger.opacity(0.32), lineWidth: 0.75)
            )
        }
    }

    private func exportOptionCard(_ item: ChapterAudioExporter.ExportContent) -> some View {
        let selected = content == item
        return Button {
            withAnimation(YYMotion.quick) { content = item }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    if selected {
                        Circle()
                            .fill(YYColor.ok)
                            .frame(width: 17, height: 17)
                        Image(systemName: "checkmark")
                            .font(.yy(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Circle()
                            .strokeBorder(YYColor.t3.opacity(0.45), lineWidth: 1.25)
                            .frame(width: 17, height: 17)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.yy(size: PanelScale.k * 12.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(optionSummary(for: item))
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    ForEach(optionBadges(for: item), id: \.self) { badge in
                        Text(badge)
                            .font(.yy(size: PanelScale.k * 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(selected ? YYColor.ok.opacity(0.45) : YYColor.line, lineWidth: selected ? 1 : 0.5)
            )
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.985))
    }

    #if os(macOS)
    @ViewBuilder
    private var macFooterButtons: some View {
        switch exporter.phase {
        case .idle:
            Button("取消", action: closeSheet)
                .buttonStyle(YYButtonStyle(kind: .ghost, size: .regular))
                .keyboardShortcut(.cancelAction)
            Button("选择文件夹并导出", action: pickFolderAndStart)
                .buttonStyle(YYButtonStyle(kind: .main, size: .regular))
                .keyboardShortcut(.defaultAction)

        case .running:
            Button("取消") { exporter.cancel() }
                .buttonStyle(YYButtonStyle(kind: .ghost, size: .regular))

        case .finished(let res):
            Button("完成", action: closeSheet)
                .buttonStyle(YYButtonStyle(kind: .ghost, size: .regular))
                .keyboardShortcut(.cancelAction)
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting(res.exportedURLs)
            }
            .buttonStyle(YYButtonStyle(kind: .main, size: .regular))
            .keyboardShortcut(.defaultAction)

        case .failed:
            Button("关闭", action: closeSheet)
                .buttonStyle(YYButtonStyle(kind: .ghost, size: .regular))
                .keyboardShortcut(.cancelAction)
            Button("重试") {
                if let dir = chosenDir {
                    startExport(to: dir)
                } else {
                    pickFolderAndStart()
                }
            }
            .buttonStyle(YYButtonStyle(kind: .main, size: .regular))
            .keyboardShortcut(.defaultAction)
        }
    }

    private func pickFolderAndStart() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "导出")
        panel.message = String(localized: "选择保存音频与 LRC 字幕的文件夹")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        chosenDir = dir
        startExport(to: dir)
    }
    #else
    @ViewBuilder
    private var iosPrimaryAction: some View {
        switch exporter.phase {
        case .idle:
            Button("导出本章音频与字幕", action: startIOSExport)
                .buttonStyle(YYButtonStyle(kind: .main, size: .large, wide: true))
        case .running:
            Button("取消") { exporter.cancel() }
                .buttonStyle(YYButtonStyle(kind: .ghost, size: .large, wide: true))
        case .finished(let res):
            Button("导出音频与 LRC") { shareURLs = res.exportedURLs }
                .buttonStyle(YYButtonStyle(kind: .main, size: .large, wide: true))
        case .failed:
            Button("重试", action: startIOSExport)
                .buttonStyle(YYButtonStyle(kind: .main, size: .large, wide: true))
        }
    }

    private func startIOSExport() {
        let staging = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-chapter-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        startExport(to: staging)
    }
    #endif

    private func loadAvailableVoices() {
        var all = Voices.all(for: language, bookID: bookID)
        if !all.contains(where: { $0.id == voice.id }) {
            all.insert(voice, at: 0)
        } else if let idx = all.firstIndex(where: { $0.id == voice.id }), idx > 0 {
            let cur = all.remove(at: idx)
            all.insert(cur, at: 0)
        }
        availableVoices = all
    }

    private func startExport(to dir: URL) {
        voicePickerOpen = false
        exporter.start(
            core: core,
            bookID: bookID,
            section: section,
            chapterTitle: chapterTitle,
            bookTitle: bookTitle,
            language: language,
            voice: activeVoice,
            content: content,
            destinationDir: dir
        )
    }

    private func closeSheet() {
        exporter.cancel()
        onClose()
    }
}

private struct ExportVoiceInlinePicker: View {
    let voices: [any Voice]
    let defaultVoiceID: String
    let selectedVoiceID: String
    var fillsAvailableHeight: Bool = false
    let onSelect: (any Voice) -> Void

    @State private var query = ""
    @State private var selectedSource: String? = nil

    private func sourceLabel(for v: any Voice) -> String {
        if let cloud = v as? CloudVoice { return cloud.provider.title }
        if v is SystemVoice { return String(localized: "系统自带") }
        return String(localized: "本机离线")
    }

    private var sourceFilters: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for v in voices {
            let label = sourceLabel(for: v)
            if seen.insert(label).inserted {
                result.append(label)
            }
        }
        return result
    }

    private var filteredVoices: [any Voice] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return voices.filter { v in
            if let src = selectedSource, sourceLabel(for: v) != src { return false }
            if q.isEmpty { return true }
            let haystack = "\(v.name) \(v.qualityName ?? "") \(sourceLabel(for: v))".lowercased()
            return haystack.contains(q)
        }
    }

    var body: some View {
        let filters = sourceFilters
        let items = filteredVoices
        VStack(alignment: .leading, spacing: 8) {
            if voices.count > 6 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.t3)
                    TextField(String(localized: "搜索声音名称或来源"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.yy(size: PanelScale.k * 11.5))
                        .foregroundStyle(YYColor.t1)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.yy(size: PanelScale.k * 11.5))
                                .foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if filters.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        filterChip(title: String(localized: "全部"), active: selectedSource == nil) {
                            selectedSource = nil
                        }
                        ForEach(filters, id: \.self) { src in
                            filterChip(title: src, active: selectedSource == src) {
                                selectedSource = (selectedSource == src) ? nil : src
                            }
                        }
                    }
                }
            }

            if items.isEmpty {
                Text("未找到匹配的声音")
                    .font(.yy(size: PanelScale.k * 11.5))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity, maxHeight: fillsAvailableHeight ? .infinity : nil)
                    .padding(.vertical, 14)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 3) {
                        ForEach(items, id: \.id) { item in
                            voiceRow(item)
                        }
                    }
                }
                .frame(maxHeight: fillsAvailableHeight ? .infinity : 204)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: fillsAvailableHeight ? .infinity : nil, alignment: .topLeading)
        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(YYColor.line, lineWidth: 0.5)
        )
    }

    private func filterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.yy(size: PanelScale.k * 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? YYColor.ok : YYColor.t2)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    active ? YYColor.ok.opacity(0.12) : YYColor.inset,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private func voiceRow(_ item: any Voice) -> some View {
        let selected = item.id == selectedVoiceID
        let isDefault = item.id == defaultVoiceID
        let formatBadge = item is CloudVoice ? "MP3" : "WAV"
        return Button {
            onSelect(item)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(item.name)
                            .font(.yy(size: PanelScale.k * 12, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        if isDefault {
                            Text("当前")
                                .font(.yy(size: PanelScale.k * 9.5, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    Text(item.qualityName ?? sourceLabel(for: item))
                        .font(.yy(size: PanelScale.k * 10.5))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(formatBadge)
                    .font(.yy(size: PanelScale.k * 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(YYColor.t2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                if selected {
                    ZStack {
                        Circle()
                            .fill(YYColor.ok)
                            .frame(width: 16, height: 16)
                        Image(systemName: "checkmark")
                            .font(.yy(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                } else {
                    Color.clear.frame(width: 16, height: 16)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                selected ? YYColor.ok.opacity(0.11) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

#if os(macOS)
// MARK: - 书伴

/// ✦ 书伴: ask about the book without leaving the page. Answers point back at the
/// sentences they lean on; a click on one turns the page there and marks it 出处.
struct CompanionPanel: View {
    let model: any CompanionHost
    var layout: CompanionPanelLayout? = nil
    var onOpenSettings: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var draft = ""
    @State private var cursorUTF16 = 0
    @State private var selectionRequestTick = 0
    @State private var selectionRequestLoc = 0
    @State private var contextBookIDs: [String] = []
    @State private var activeCommand: CompanionCommand? = nil
    @State private var shelfBooks: [BookSummary] = []

    @State private var modelPickerOpen = false
    @State private var scopePickerOpen = false
    @State private var modePickerOpen = false
    @State private var moreMenuOpen = false
    @State private var slashManualOpen = false
    @State private var slashDismissedForDraft: String?
    @State private var mentionManualOpen = false
    @State private var mentionDismissedForDraft: String?
    @State private var menuIndex = 0

    @State private var composerHeight: CGFloat = 22
    @State private var focusRequest = 0
    /// Measured height of the bottom composer block so `/` and `@` pickers & undo toast float cleanly above it.
    @State private var askHeight: CGFloat = 112
    @State private var panelSize: CGSize = .zero
    @State private var modeBtnRect: CGRect = .zero
    @State private var moreBtnRect: CGRect = .zero
    @State private var scopeBtnRect: CGRect = .zero
    @State private var typing = false
    @State private var headerHover = false

    @State private var pickingThought = false
    @State private var pickedMessages: Set<BookCompanion.MessagePick> = []
    @State private var previewMerged = false
    @State private var expandedPrompts: Set<UUID> = []
    @State private var expandedContexts: Set<UUID> = []
    @State private var expandedWholeTurns: Set<UUID> = []
    @State private var scopeDetailOpen = false
    @State private var scopeMenuCovOpen = false

    @State private var undoSnapshot: [BookCompanion.Turn]? = nil
    @State private var undoToastMessage: String? = nil
    @State private var undoDismissTask: Task<Void, Never>? = nil
    @State private var isClearingThread = false

    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.yyButtonOnPaper) private var onPaper
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    private var companion: BookCompanion { model.companion }
    private var focus: CompanionFocus { .shared }

    // MARK: Active Mention & Slash Menus

    private var mentionMatch: CompanionMention.Match? {
        guard mentionDismissedForDraft != draft else { return nil }
        return CompanionMention.activeQuery(in: draft, cursorUTF16: cursorUTF16)
    }

    private var mentionQuery: String? {
        if let m = mentionMatch { return m.query }
        return mentionManualOpen ? "" : nil
    }

    private var mentionMatches: [BookSummary] {
        guard let q = mentionQuery else { return [] }
        return CompanionMention.matching(q, books: allReadableBooks, currentBookID: model.bookID)
    }

    private var mentionMenuOpen: Bool { mentionQuery != nil }

    private var slashQuery: String? {
        guard !mentionMenuOpen, activeCommand == nil else { return nil }
        if let q = CompanionCommand.slashQuery(in: draft) {
            return slashDismissedForDraft == draft ? nil : q
        }
        return slashManualOpen ? "" : nil
    }

    private var slashMatches: [CompanionCommand] {
        guard let q = slashQuery else { return [] }
        return CompanionCommand.matching(q)
    }

    private var slashMenuOpen: Bool { !slashMatches.isEmpty }

    private var allReadableBooks: [BookSummary] {
        let base = shelfBooks.isEmpty ? (model.library?.books ?? []) : shelfBooks
        if let current = model.companionSummary, !base.contains(where: { $0.id == current.id }) {
            return [current] + base
        }
        return base
    }

    private var resolvedContextBooks: [BookSummary] {
        let lookup = Dictionary(uniqueKeysWithValues: allReadableBooks.map { ($0.id, $0) })
        return contextBookIDs.compactMap { id -> BookSummary? in
            if let hit = lookup[id] { return hit }
            if id == model.bookID { return model.companionSummary }
            return nil
        }
    }

    private var headerSubtitle: String {
        let bookTitle = model.companionSummary?.title ?? ""
        if let ch = model.chapterTitle, !ch.isEmpty, ch != bookTitle {
            let short = ChapterTitle(ch).number ?? ch
            return bookTitle.isEmpty ? short : "\(bookTitle) · \(short)"
        }
        return bookTitle
    }

    private var currentBookChipSubtitle: String {
        if let ch = model.chapterTitle, !ch.isEmpty {
            let short = ChapterTitle(ch).number ?? ch
            return String(localized: "本书 · 读到\(short)")
        }
        return String(localized: "本书")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle()
                .fill(YYColor.line)
                .frame(height: 0.5)
                .padding(.horizontal, 12)
            statusStrip
            chat
            if pickingThought {
                pickBar
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
            } else {
                input
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .padding(.bottom, 10)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { askHeight = $0 }
            }
        }
        .coordinateSpace(name: "companionPanel")
        .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
        .overlay {
            if !pickingThought, mentionMenuOpen || slashMenuOpen {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { dismissAllPickers() }

                Group {
                    if mentionMenuOpen {
                        CompanionMentionCard(
                            books: mentionMatches,
                            currentBookID: model.bookID,
                            attachedIDs: Set(contextBookIDs),
                            query: mentionQuery ?? "",
                            selectedIndex: min(menuIndex, max(0, mentionMatches.count - 1)),
                            accent: tint.accent,
                            accentSoft: tint.accentSoft,
                            onHover: { menuIndex = $0 },
                            onSelect: { pickMentionBook($0) }
                        )
                    } else {
                        CompanionSlashCard(
                            commands: slashMatches,
                            selectedIndex: min(menuIndex, max(0, slashMatches.count - 1)),
                            currentScope: companion.scope,
                            busy: companion.busy,
                            accent: tint.accent,
                            accentSoft: tint.accentSoft,
                            onHover: { menuIndex = $0 },
                            onSelect: { pickSlashCommand($0, asChip: true) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.horizontal, 10)
                .padding(.bottom, askHeight + 6)
                .transition(YYMotion.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)))
            }
        }
        .overlay {
            inlinePopoversOverlay
        }
        .overlay(alignment: .bottom) {
            if let message = undoToastMessage, !pickingThought {
                HStack(spacing: 10) {
                    Text(message)
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.card)
                    if undoSnapshot != nil {
                        Button(String(localized: "撤销")) {
                            undoClearChat()
                        }
                        .font(.yy(size: 11.5, weight: .semibold))
                        .foregroundStyle(YYColor.card)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(YYColor.card.opacity(0.18), in: .capsule)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 13)
                .padding(.trailing, undoSnapshot != nil ? 6 : 13)
                .frame(height: 34)
                .background(YYColor.t1, in: .capsule)
                .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.18), radius: 12, y: 4)
                .padding(.bottom, askHeight + 10)
                .transition(YYMotion.reduce ? .opacity : .opacity.combined(with: .move(edge: .bottom)).combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(YYMotion.quick, value: undoToastMessage)
        .animation(YYMotion.quick, value: mentionMenuOpen || slashMenuOpen)
        .animation(YYMotion.quick, value: modePickerOpen)
        .animation(YYMotion.quick, value: moreMenuOpen)
        .animation(YYMotion.quick, value: scopePickerOpen)
        .onKeyPress(.escape) {
            if modePickerOpen || moreMenuOpen || scopePickerOpen {
                closeAllPopovers()
                return .handled
            }
            if mentionMenuOpen || slashMenuOpen {
                dismissAllPickers()
                return .handled
            }
            return .ignored
        }
        .onChange(of: modelPickerOpen) { _, on in
            if on {
                scopePickerOpen = false
                modePickerOpen = false
                moreMenuOpen = false
                dismissAllPickers()
            }
        }
        .onChange(of: scopePickerOpen) { _, on in
            if on {
                modelPickerOpen = false
                modePickerOpen = false
                moreMenuOpen = false
                dismissAllPickers()
            } else {
                scopeMenuCovOpen = false
            }
        }
        .onChange(of: modePickerOpen) { _, on in
            if on {
                modelPickerOpen = false
                scopePickerOpen = false
                moreMenuOpen = false
                dismissAllPickers()
            }
        }
        .onChange(of: moreMenuOpen) { _, on in
            if on {
                modelPickerOpen = false
                scopePickerOpen = false
                modePickerOpen = false
                dismissAllPickers()
            }
        }
        .onAppear {
            if let layout {
                if !layout.composerDraft.isEmpty && draft.isEmpty {
                    draft = layout.composerDraft
                }
                if !layout.composerContextBookIDs.isEmpty {
                    contextBookIDs = layout.composerContextBookIDs
                } else if contextBookIDs.isEmpty {
                    contextBookIDs = [model.bookID]
                }
                if activeCommand == nil, let savedCmd = layout.composerActiveCommand {
                    activeCommand = savedCmd
                }
            } else if contextBookIDs.isEmpty {
                contextBookIDs = [model.bookID]
            }
            refreshShelfBooks()
            companion.refreshIncludeNotes()
            companion.refreshCoverageSummary()
            if layout?.isOpen ?? true {
                Task {
                    try? await Task.sleep(for: .milliseconds(70))
                    focusRequest += 1
                }
            }
        }
        .onChange(of: layout?.isOpen ?? true) { _, open in
            if open {
                Task {
                    try? await Task.sleep(for: .milliseconds(70))
                    focusRequest += 1
                }
            } else {
                closeAllPopovers()
                dismissAllPickers()
            }
        }
        .onChange(of: model.bookID) { _, newID in
            contextBookIDs = [newID]
            layout?.composerContextBookIDs = [newID]
            refreshShelfBooks()
            companion.refreshIncludeNotes()
            companion.refreshCoverageSummary()
        }
        .onReceive(NotificationCenter.default.publisher(for: CompanionPrompts.changed)) { _ in
            companion.refreshIncludeNotes()
        }
        .onChange(of: contextBookIDs) { _, ids in
            layout?.composerContextBookIDs = ids
        }
        .onChange(of: activeCommand) { _, cmd in
            layout?.composerActiveCommand = cmd
        }
        .onChange(of: draft) { _, new in
            layout?.composerDraft = new
            if slashDismissedForDraft != new { slashDismissedForDraft = nil }
            if mentionDismissedForDraft != new { mentionDismissedForDraft = nil }
            if CompanionMention.activeQuery(in: new, cursorUTF16: cursorUTF16) != nil {
                mentionManualOpen = false
                slashManualOpen = false
                closeAllPopovers()
            } else if CompanionCommand.slashQuery(in: new) != nil {
                slashManualOpen = false
                mentionManualOpen = false
                closeAllPopovers()
            } else if !new.isEmpty {
                slashManualOpen = false
                mentionManualOpen = false
            }
        }
        .onChange(of: slashMatches.map(\.id)) { _, _ in menuIndex = 0 }
        .onChange(of: mentionMatches.map(\.id)) { _, _ in menuIndex = 0 }
        .onDisappear {
            undoDismissTask?.cancel()
            model.clearCompanionSourceHighlight()
        }
    }

    private func refreshShelfBooks() {
        if let libBooks = model.library?.books, !libBooks.isEmpty {
            shelfBooks = libBooks
        } else if let loaded = try? model.core.books() {
            shelfBooks = loaded
        }
    }

    private var allSelectablePicks: Set<BookCompanion.MessagePick> {
        var out = Set<BookCompanion.MessagePick>()
        for turn in companion.turns {
            if !turn.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.insert(.init(turnID: turn.id, role: .question))
            }
            if turn.answer != nil {
                out.insert(.init(turnID: turn.id, role: .answer))
            }
        }
        return out
    }

    private func enterPicking(initial: BookCompanion.MessagePick? = nil) {
        closeAllPopovers()
        dismissAllPickers()
        pickedMessages = initial.map { [$0] } ?? []
        previewMerged = false
        withAnimation(YYMotion.quick) { pickingThought = true }
    }

    private func exitPicking() {
        withAnimation(YYMotion.quick) {
            pickingThought = false
            previewMerged = false
            pickedMessages.removeAll()
        }
    }

    private func togglePick(_ pick: BookCompanion.MessagePick) {
        withAnimation(YYMotion.quick) {
            if pickedMessages.contains(pick) {
                pickedMessages.remove(pick)
                if pickedMessages.isEmpty { previewMerged = false }
            } else {
                pickedMessages.insert(pick)
            }
        }
    }

    // MARK: Header (Draggable, Clear Moved Out, Floating/Sidebar Switcher)

    private var header: some View {
        ZStack(alignment: .top) {
            // Subtle floating grip pill along top center (visible on hover in floating mode / dragging)
            if let layout, layout.mode == .floating || layout.isDragging {
                Capsule()
                    .fill(YYColor.t3)
                    .frame(width: 36, height: 3.5)
                    .padding(.top, 5)
                    .opacity(layout.isDragging ? 0.50 : (headerHover ? 0.28 : 0))
                    .animation(YYMotion.quick, value: headerHover)
                    .animation(YYMotion.quick, value: layout.isDragging)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 4) {
                if pickingThought {
                    let all = allSelectablePicks
                    let allChosen = !all.isEmpty && pickedMessages == all
                    Text(pickedMessages.isEmpty ? String(localized: "勾选要存的消息") : String(localized: "已选 \(pickedMessages.count) 条"))
                        .font(.yy(size: 13.5, weight: .bold))
                        .foregroundStyle(YYColor.t1)
                        .monospacedDigit()
                        .padding(.leading, 12)
                    Spacer()
                    Button(allChosen ? String(localized: "取消全选") : String(localized: "全选")) {
                        withAnimation(YYMotion.quick) {
                            pickedMessages = allChosen ? [] : all
                            if allChosen { previewMerged = false }
                        }
                    }
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(tint.accent)
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                    Button(String(localized: "取消")) { exitPicking() }
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t2)
                        .buttonStyle(.plain)
                        .padding(.trailing, 4)
                } else {
                    // Draggable title/spacer area (starts at x=0 for exact local drag coordinates)
                    HStack(spacing: 8) {
                        Image(systemName: "sparkle")
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(tint.accent)
                            .frame(width: 26, height: 26)
                            .background(
                                LinearGradient(
                                    colors: [tint.accentSoft, tint.accentSoft.opacity(0.65)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                in: .rect(cornerRadius: 8)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(tint.accent.opacity(0.22), lineWidth: 0.5)
                            )

                        VStack(alignment: .leading, spacing: 0.5) {
                            Text("书伴")
                                .font(.yy(size: 13.5, weight: .semibold))
                                .foregroundStyle(YYColor.t1)
                            if !headerSubtitle.isEmpty {
                                Text(headerSubtitle)
                                    .font(.yy(size: 10.5))
                                    .foregroundStyle(YYColor.t3)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.leading, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .overlay {
                        if let layout {
                            CompanionHeaderDragOverlay(layout: layout) {
                                closeAllPopovers()
                                dismissAllPickers()
                            }
                        }
                    }

                    // Promoted top-level Clear Conversation button ("清空对话移出来")
                    CompanionHeaderIconButton(
                        systemName: "trash",
                        help: String(localized: "清空对话"),
                        accessibilityLabel: String(localized: "清空对话"),
                        disabled: companion.turns.isEmpty && !companion.busy
                    ) {
                        clearChatWithUndo()
                    }

                    // Floating ⇄ Sidebar display mode switcher
                    if let layout {
                        modeSwitcherMenu(layout: layout)
                    }

                    // Secondary actions menu (inline floating card)
                    Button {
                        withAnimation(YYMotion.quick) { moreMenuOpen.toggle() }
                    } label: {
                        CompanionHeaderIconLabel(systemName: "ellipsis", active: moreMenuOpen)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.90))
                    .fixedSize()
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("companionPanel")) } action: { moreBtnRect = $0 }
                    .help(String(localized: "更多操作"))
                    .accessibilityLabel(Text("更多操作"))

                    if let onClose {
                        CompanionHeaderIconButton(
                            systemName: "xmark",
                            help: String(localized: "收起 ⌘J"),
                            accessibilityLabel: String(localized: "收起")
                        ) {
                            onClose()
                        }
                    }
                }
            }
            .padding(.trailing, 8)
            .frame(height: 48)
        }
        .onHover { headerHover = $0 }
    }

    private func closeAllPopovers() {
        modelPickerOpen = false
        scopePickerOpen = false
        modePickerOpen = false
        moreMenuOpen = false
    }

    private func modeSwitcherMenu(layout: CompanionPanelLayout) -> some View {
        Button {
            withAnimation(YYMotion.quick) { modePickerOpen.toggle() }
        } label: {
            CompanionModeButtonLabel(mode: layout.mode, active: modePickerOpen)
        }
        .buttonStyle(YYPressStyle(scale: 0.92))
        .fixedSize()
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("companionPanel")) } action: { modeBtnRect = $0 }
        .help(String(localized: "切换悬浮 / 侧边栏（也可双击标题栏或拖到右边缘停靠）"))
        .accessibilityLabel(Text("显示方式"))
    }

    // MARK: Inline Floating Menus (Access-Permission Menu + Visual Mode Picker)

    @ViewBuilder
    private var inlinePopoversOverlay: some View {
        let anyOpen = !pickingThought && (modePickerOpen || moreMenuOpen || scopePickerOpen)
        let modeWidth: CGFloat = 224
        let modeRawX = modeBtnRect.width > 0 ? modeBtnRect.maxX - modeWidth : max(10, panelSize.width - modeWidth - 44)
        let modeX = min(max(10, modeRawX), max(10, panelSize.width - modeWidth - 10))
        let modeY = modeBtnRect.height > 0 ? modeBtnRect.maxY + 6 : 48

        let moreWidth: CGFloat = 174
        let moreRawX = moreBtnRect.width > 0 ? moreBtnRect.maxX - moreWidth : max(10, panelSize.width - moreWidth - 14)
        let moreX = min(max(10, moreRawX), max(10, panelSize.width - moreWidth - 10))
        let moreY = moreBtnRect.height > 0 ? moreBtnRect.maxY + 6 : 48

        let scopeWidth: CGFloat = 258
        let scopeRawX = scopeBtnRect.width > 0 ? scopeBtnRect.minX : 62
        let scopeX = min(max(10, scopeRawX), max(10, panelSize.width - scopeWidth - 10))
        let scopeBottomPad = scopeBtnRect.height > 0 && panelSize.height > 0
            ? max(12, panelSize.height - scopeBtnRect.minY + 6)
            : 50

        ZStack {
            if anyOpen {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture {
                        withAnimation(YYMotion.quick) { closeAllPopovers() }
                    }
            }

            ZStack(alignment: .topLeading) {
                Color.clear
                if !pickingThought, modePickerOpen, let layout {
                    modePopoverCard(layout: layout, width: modeWidth)
                        .transition(YYMotion.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
                }
            }
            .padding(.leading, modeX)
            .padding(.top, modeY)
            .allowsHitTesting(!pickingThought && modePickerOpen)

            ZStack(alignment: .topLeading) {
                Color.clear
                if !pickingThought, moreMenuOpen {
                    morePopoverCard(width: moreWidth)
                        .transition(YYMotion.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.95, anchor: .topTrailing)))
                }
            }
            .padding(.leading, moreX)
            .padding(.top, moreY)
            .allowsHitTesting(!pickingThought && moreMenuOpen)

            ZStack(alignment: .bottomLeading) {
                Color.clear
                if !pickingThought, scopePickerOpen {
                    scopePopoverCard(width: scopeWidth)
                        .transition(YYMotion.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.95, anchor: .bottomLeading)))
                }
            }
            .padding(.leading, scopeX)
            .padding(.bottom, scopeBottomPad)
            .allowsHitTesting(!pickingThought && scopePickerOpen)
        }
        .allowsHitTesting(anyOpen)
    }

    private func inlineMenuCard<Content: View>(width: CGFloat, padding: CGFloat = 5, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            content()
        }
        .padding(padding)
        .frame(width: width)
        .background(YYColor.card, in: .rect(cornerRadius: 12))
        .ring(YYColor.line, radius: 12)
        .shadow(
            color: scheme == .dark ? .black.opacity(0.54) : Color(yy: YYRGBA(30, 24, 16, 0.14)),
            radius: 18,
            y: 7
        )
    }

    private func modePopoverCard(layout: CompanionPanelLayout, width: CGFloat) -> some View {
        inlineMenuCard(width: width) {
            HStack {
                Text(String(localized: "显示方式"))
                    .font(.yy(size: 10.5, weight: .medium))
                    .foregroundStyle(YYColor.t3)
                Spacer(minLength: 4)
                Text(String(localized: "双击标题栏"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3.opacity(0.85))
            }
            .padding(.horizontal, 9)
            .padding(.top, 4)
            .padding(.bottom, 3)

            CompanionModeOptionRow(
                mode: .sidebar,
                title: String(localized: "侧边栏"),
                description: String(localized: "贴右停靠，正文自动让位"),
                selected: layout.mode == .sidebar,
                accent: tint.accent
            ) {
                withAnimation(YYMotion.quick) { modePickerOpen = false }
                layout.setMode(.sidebar)
            }

            CompanionModeOptionRow(
                mode: .floating,
                title: String(localized: "悬浮窗口"),
                description: String(localized: "自由拖动，支持缩放"),
                selected: layout.mode == .floating,
                accent: tint.accent
            ) {
                withAnimation(YYMotion.quick) { modePickerOpen = false }
                layout.setMode(.floating)
            }
        }
    }

    private func morePopoverCard(width: CGFloat) -> some View {
        inlineMenuCard(width: width) {
            CompanionPopoverActionRow(
                icon: "checklist",
                title: String(localized: "多选存为想法"),
                disabled: companion.turns.isEmpty
            ) {
                withAnimation(YYMotion.quick) { moreMenuOpen = false }
                enterPicking()
            }
            Rectangle()
                .fill(YYColor.line)
                .frame(height: 0.5)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
            CompanionPopoverActionRow(
                icon: "gearshape",
                title: String(localized: "书伴设置…")
            ) {
                withAnimation(YYMotion.quick) { moreMenuOpen = false }
                openCompanionSettings()
            }
        }
    }

    private func scopePopoverCard(width: CGFloat) -> some View {
        let summary = companion.coverageSummary
        let hasSections = summary?.sections.isEmpty == false
        let coveredCount = summary?.coveredSections ?? 0
        let totalCount = max(1, summary?.totalSections ?? 1)
        let headerCoverage: String = coveredCount > 0
            ? String(localized: "已读 \(coveredCount)/\(totalCount) 节")
            : String(localized: "尚无已读记录")

        return inlineMenuCard(width: width) {
            HStack {
                Text(String(localized: "正文访问权限"))
                    .font(.yy(size: 10.5, weight: .medium))
                    .foregroundStyle(YYColor.t3)
                Spacer(minLength: 4)
                Text(headerCoverage)
                    .font(.yy(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3.opacity(0.85))
            }
            .padding(.horizontal, 9)
            .padding(.top, 4)
            .padding(.bottom, 3)

            CompanionPermissionOptionRow(
                icon: "shield",
                title: String(localized: "仅限已读"),
                description: String(localized: "防剧透，仅访问你读过的部分"),
                selected: companion.scope == .read,
                elevated: false
            ) {
                withAnimation(YYMotion.quick) { scopePickerOpen = false }
                companion.selectScope(.read)
                showTransientToast(String(localized: "已切回仅限已读"))
            }

            CompanionPermissionOptionRow(
                icon: "lock.open",
                title: String(localized: "仅本次查全书"),
                description: String(localized: "临时访问全书，回答后恢复防剧透"),
                selected: companion.scope == .wholeOnce,
                elevated: true
            ) {
                withAnimation(YYMotion.quick) { scopePickerOpen = false }
                companion.selectScope(.wholeOnce)
            }

            CompanionPermissionOptionRow(
                icon: "exclamationmark.triangle",
                title: String(localized: "本书总是查全书"),
                description: String(localized: "开放整本书访问权限，可能剧透"),
                selected: companion.scope == .whole,
                elevated: true
            ) {
                withAnimation(YYMotion.quick) { scopePickerOpen = false }
                companion.selectScope(.whole)
                showTransientToast(String(localized: "本书改为查全书（可能剧透）"))
            }

            Rectangle()
                .fill(YYColor.line)
                .frame(height: 0.5)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)

            CompanionPermissionOptionRow(
                icon: "pencil.and.outline",
                title: String(localized: "查阅我的划线与想法"),
                description: companion.includeNotes
                    ? String(localized: "已开启 · 自动检索已授权范围内的想法与划线")
                    : String(localized: "已关闭 · 仅查正文，不读取你的划线与想法"),
                selected: companion.includeNotes,
                elevated: false
            ) {
                let next = !companion.includeNotes
                companion.setIncludeNotes(next)
                showTransientToast(next ? String(localized: "已允许书伴查阅划线与想法") : String(localized: "已禁止书伴查阅划线与想法"))
            }

            if companion.scope == .read, let sum = summary, hasSections {
                Rectangle()
                    .fill(YYColor.line)
                    .frame(height: 0.5)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)

                CompanionPopoverActionRow(
                    icon: "list.bullet",
                    title: scopeMenuCovOpen ? String(localized: "收起已读范围") : String(localized: "查看已读范围"),
                    trailingValue: "\(sum.coveredSections)/\(max(1, sum.totalSections)) 节"
                ) {
                    withAnimation(YYMotion.quick) {
                        scopeMenuCovOpen.toggle()
                    }
                }

                if scopeMenuCovOpen {
                    Text(sum.sections.prefix(8).map { $0.full ? $0.label : "\($0.label)（部分）" }.joined(separator: "、"))
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(YYColor.inset, in: .rect(cornerRadius: 7.5))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .transition(.opacity)
                }

                if sum.coveredSections > 0 {
                    CompanionPopoverActionRow(
                        icon: "arrow.counterclockwise",
                        title: String(localized: "清除已读范围"),
                        destructive: true
                    ) {
                        withAnimation(YYMotion.quick) { scopePickerOpen = false }
                        companion.clearReadCoverage()
                    }
                }
            }
        }
    }

    // MARK: Conditional Status & Evidence Preview Strip

    @ViewBuilder
    private var statusStrip: some View {
        let summary = companion.coverageSummary
        let hasTopMeta = companion.strictTextOnly || model.companionReturnSpot != nil
        let hasScopeDetail = scopeDetailOpen && (summary?.sections.isEmpty == false)
        let hasConflict = (summary?.hasConflict == true) && !companion.scope.isWhole
        let hasLegacy = (summary?.needsLegacyConfirm == true) && !companion.scope.isWhole
        let hasPreview = companion.previewingSource != nil

        if hasTopMeta || hasScopeDetail || hasConflict || hasLegacy || hasPreview {
            VStack(alignment: .leading, spacing: 6) {
                if hasTopMeta {
                    HStack(spacing: 6) {
                        if companion.strictTextOnly {
                            Text("只据原文")
                                .font(.yy(size: 10, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                                .padding(.horizontal, 7)
                                .frame(height: 22)
                                .background(YYColor.inset, in: .capsule)
                        }
                        Spacer(minLength: 2)
                        if model.companionReturnSpot != nil {
                            Button {
                                model.returnFromCompanionSource()
                            } label: {
                                Label(String(localized: "返回提问处"), systemImage: "arrow.uturn.backward")
                                    .font(.yy(size: 10.5, weight: .medium))
                                    .foregroundStyle(tint.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if hasScopeDetail, let sum = summary {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(String(localized: "本机已确认可读区间（共 \(sum.coveredSections)/\(max(1, sum.totalSections)) 节）："))
                                .font(.yy(size: 10, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                            Spacer()
                            Button(String(localized: "收起")) {
                                withAnimation(YYMotion.quick) { scopeDetailOpen = false }
                            }
                            .font(.yy(size: 10))
                            .foregroundStyle(YYColor.t3)
                            .buttonStyle(.plain)
                        }
                        Text(sum.sections.prefix(6).map { $0.full ? $0.label : "\($0.label)（部分）" }.joined(separator: "、"))
                            .font(.yy(size: 10))
                            .foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(YYColor.inset, in: .rect(cornerRadius: 8))
                }

                if hasConflict {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.warn)
                        Text(String(localized: "设备间的阅读范围不同（当前仅开放交集）"))
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button(String(localized: "合并范围")) {
                            companion.mergeCoverageBranches(mode: "union")
                        }
                        .font(.yy(size: 10.5, weight: .semibold))
                        .foregroundStyle(tint.accent)
                        .buttonStyle(.plain)
                        .fixedSize()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(YYColor.warn.opacity(0.12), in: .rect(cornerRadius: 9))
                }

                if hasLegacy {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t2)
                        Text(String(localized: "检测到旧版阅读断点，尚未计入已读范围"))
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button(String(localized: "把开头到这里计入已读")) {
                            companion.confirmLegacyReadUpTo()
                        }
                        .font(.yy(size: 10.5, weight: .semibold))
                        .foregroundStyle(tint.accent)
                        .buttonStyle(.plain)
                        .fixedSize()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(YYColor.inset, in: .rect(cornerRadius: 9))
                }

                if let preview = companion.previewingSource {
                    let isExternalBook = preview.bookID != nil && preview.bookID != model.bookID
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Label(
                                preview.sectionLabel ?? (preview.page.map { String(localized: "第 \($0) 页") } ?? String(localized: "原文出处")),
                                systemImage: "quote.opening"
                            )
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                            Spacer(minLength: 4)
                            if !isExternalBook {
                                Button(String(localized: "回听这一句")) {
                                    companion.replaySourceAudio(preview)
                                }
                                .font(.yy(size: 10.5, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                                .buttonStyle(.plain)
                                Button(String(localized: "到原文")) {
                                    companion.jumpToSource(preview)
                                }
                                .font(.yy(size: 10.5, weight: .semibold))
                                .foregroundStyle(tint.accent)
                                .padding(.horizontal, 9)
                                .frame(height: 22)
                                .buttonStyle(YYPillChrome(role: .primary))
                            }
                            Button {
                                companion.previewingSource = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.yy(size: 9.5, weight: .bold))
                                    .foregroundStyle(YYColor.t3)
                            }
                            .buttonStyle(.plain)
                        }
                        if let q = preview.quoteText, !q.isEmpty {
                            Text(q)
                                .font(YYUI.serif(11.5))
                                .foregroundStyle(YYColor.t1)
                                .lineSpacing(4)
                                .lineLimit(5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let note = preview.noteText, !note.isEmpty {
                            HStack(alignment: .top, spacing: 5) {
                                Image(systemName: "pencil.line")
                                    .font(.yy(size: 10, weight: .semibold))
                                    .foregroundStyle(tint.accent)
                                    .padding(.top, 2)
                                Text(String(localized: "你的想法：\(note)"))
                                    .font(.yy(size: 11))
                                    .foregroundStyle(YYColor.t2)
                                    .lineSpacing(3)
                                    .lineLimit(4)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(YYColor.inset, in: .rect(cornerRadius: 7))
                        }
                    }
                    .padding(9)
                    .background(YYColor.card, in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(YYColor.line, lineWidth: 0.7))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
    }

    private var pickBar: some View {
        let previewText = previewMerged && !pickedMessages.isEmpty
            ? BookCompanion.composedThought(from: companion.turns, picks: pickedMessages)
            : ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(localized: "可同时勾选你的提问与多条回答，合并存为 1 条想法"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !pickedMessages.isEmpty {
                    Button(previewMerged ? String(localized: "收起预览") : String(localized: "预览合并")) {
                        withAnimation(YYMotion.quick) { previewMerged.toggle() }
                    }
                    .font(.yy(size: 11, weight: .semibold))
                    .foregroundStyle(tint.accent)
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
            if !previewText.isEmpty {
                ScrollView {
                    Text(previewText)
                        .font(.yy(size: 11.5))
                        .lineSpacing(4)
                        .foregroundStyle(YYColor.t2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 116)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(YYColor.inset, in: .rect(cornerRadius: 10))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            HStack(spacing: 8) {
                Button(String(localized: "取消")) { exitPicking() }
                    .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                Spacer(minLength: 4)
                Button(pickedMessages.count > 1 ? String(localized: "合并存为想法 (\(pickedMessages.count))") : String(localized: "存为想法 (\(pickedMessages.count))")) {
                    if companion.saveThought(picks: pickedMessages) {
                        exitPicking()
                    }
                }
                .buttonStyle(YYButtonStyle(kind: .main, size: .small))
                .disabled(pickedMessages.isEmpty)
            }
        }
        .padding(10)
        .background(YYColor.card, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(YYColor.line, lineWidth: 0.5))
    }

    // MARK: Turns

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if companion.turns.isEmpty { welcome.transition(.opacity) }
                    ForEach(companion.turns) { turn in
                        VStack(alignment: .leading, spacing: 10) {
                            selectableMessage(pick: .init(turnID: turn.id, role: .question), enabled: pickingThought) {
                                bubble(turn)
                            }
                            selectableMessage(
                                pick: .init(turnID: turn.id, role: .answer),
                                enabled: pickingThought && turn.answer != nil
                            ) {
                                reply(turn).transition(.opacity)
                            }
                        }
                        // 正在翻阅原文… gives way to the answer (or the failure) with a fade.
                        .animation(YYMotion.standard, value: turn.answer != nil || turn.failed != nil)
                        .transition(.opacity.combined(with: .offset(y: 6)))
                        .id(turn.id)
                    }
                }
                .opacity(isClearingThread ? 0 : 1)
                .offset(y: isClearingThread && !YYMotion.reduce ? -8 : 0)
                .animation(YYMotion.quick, value: isClearingThread)
                .animation(YYMotion.standard, value: companion.turns.map(\.id))
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .onChange(of: companion.turns.map(\.id)) {
                if let last = companion.turns.last { withAnimation(YYMotion.standard) { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onChange(of: companion.busy) {
                if let last = companion.turns.last { withAnimation(YYMotion.standard) { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onChange(of: companion.turns.last?.streaming) {
                if let last = companion.turns.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var welcome: some View {
        let _ = focus.tick
        let config = CompanionConfig.current
        VStack(alignment: .center, spacing: 12) {
            VStack(spacing: 6) {
                Text("读到哪儿，问到哪儿")
                    .font(.yy(size: 14.5, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Text("回答标着出处，点一下就翻到那句\n输入 @ 对照书架上的其他书 · / 使用快捷指令")
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t3)
                    .lineSpacing(4)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 14)

            // Quick starter pills matching Dia prototype
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    starterPill(icon: "arrow.counterclockwise", title: String(localized: "回顾前情")) {
                        if let cmd = CompanionCommand.all.first(where: { $0.id == "recap" }) {
                            executeCommand(cmd, argument: "")
                        }
                    }
                    starterPill(icon: "person.2", title: String(localized: "人物关系")) {
                        if let cmd = CompanionCommand.all.first(where: { $0.id == "characters" }) {
                            executeCommand(cmd, argument: "")
                        }
                    }
                }
                HStack(spacing: 6) {
                    starterPill(icon: "books.vertical", title: String(localized: "多书对照")) {
                        insertAtTrigger()
                    }
                    starterPill(icon: "questionmark.bubble", title: String(localized: "考考我")) {
                        if let cmd = CompanionCommand.all.first(where: { $0.id == "quiz" }) {
                            executeCommand(cmd, argument: "")
                        }
                    }
                }
            }
            .padding(.top, 2)

            if !config.isReady {
                CompanionSetupCard(config: config, tint: tint, action: openCompanionSettings)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func starterPill(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.yy(size: 11, weight: .medium))
                Text(title)
                    .font(.yy(size: 11.5, weight: .medium))
            }
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(YYColor.card, in: .capsule)
            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }

    @ViewBuilder
    private func selectableMessage<Content: View>(
        pick: BookCompanion.MessagePick,
        enabled: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if enabled {
            let selected = pickedMessages.contains(pick)
            Button { togglePick(pick) } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.yy(size: 15, weight: .medium))
                        .foregroundStyle(selected ? tint.accent : YYColor.t3)
                        .padding(.top, 6)
                    content()
                        .allowsHitTesting(false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(selected ? tint.accentSoft.opacity(0.45) : .clear, in: .rect(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(selected ? tint.accent.opacity(0.32) : .clear, lineWidth: 1)
                )
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            content()
        }
    }

    private func bubble(_ turn: BookCompanion.Turn) -> some View {
        let hasLong = turn.displayQuestion != nil || turn.question.count > 160
        let expanded = expandedPrompts.contains(turn.id)
        let shownText: String = if expanded {
            turn.question
        } else if let short = turn.displayQuestion {
            short
        } else if turn.question.count > 160 {
            String(turn.question.prefix(140)) + "…"
        } else {
            turn.question
        }
        let showBookRefs = turn.referencedBooks.count > 1
            || (turn.referencedBooks.count == 1 && turn.referencedBooks[0].id != model.bookID)
        return VStack(alignment: .trailing, spacing: 5) {
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .leading, spacing: 5) {
                    if let quote = turn.quote, !quote.isEmpty {
                        Text(quote)
                            .font(YYUI.serif(11))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(2)
                            .padding(.leading, 7)
                            .overlay(alignment: .leading) { Rectangle().fill(tint.accent.opacity(0.8)).frame(width: 1.5) }
                    }
                    Text(shownText)
                        .font(.yy(size: 12.5))
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(YYColor.t1)
                        .textSelection(.enabled)
                    if hasLong {
                        Button {
                            withAnimation(YYMotion.quick) {
                                if expanded { expandedPrompts.remove(turn.id) } else { expandedPrompts.insert(turn.id) }
                            }
                        } label: {
                            Text(expanded ? String(localized: "收起完整提问") : String(localized: "查看完整提问（\(turn.question.count) 字）"))
                                .font(.yy(size: 10.5, weight: .medium))
                                .foregroundStyle(tint.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background {
                    let bubbleShape = UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14)
                    bubbleShape
                        .fill(scheme == .dark ? YYColor.inset : YYColor.card)
                        .overlay(bubbleShape.strokeBorder(scheme == .dark ? Color.white.opacity(0.10) : YYColor.line, lineWidth: 1))
                }
            }
            if showBookRefs {
                let lookup = Dictionary(uniqueKeysWithValues: allReadableBooks.map { ($0.id, $0) })
                HStack(spacing: 4) {
                    Spacer(minLength: 24)
                    ForEach(turn.referencedBooks) { ref in
                        HStack(spacing: 5) {
                            if let summary = lookup[ref.id] {
                                BookCover(book: summary, bleed: true)
                                    .frame(width: 13, height: 17)
                                    .clipShape(.rect(cornerRadius: 2))
                            } else {
                                Image(systemName: "book.closed")
                                    .font(.yy(size: 9.5))
                                    .foregroundStyle(YYColor.t3)
                            }
                            Text(ref.title)
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t2)
                                .lineLimit(1)
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, 7)
                        .frame(height: 22)
                        .background(YYColor.card, in: .rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(YYColor.line, lineWidth: 0.5))
                    }
                }
            }
        }
    }

    @ViewBuilder private func reply(_ turn: BookCompanion.Turn) -> some View {
        if turn.collapsedWhole && !expandedWholeTurns.contains(turn.id), turn.answer != nil {
            Button {
                withAnimation(YYMotion.quick) { _ = expandedWholeTurns.insert(turn.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                        .font(.yy(size: 10.5))
                    Text(String(localized: "含全书内容 · 已在仅限已读模式折叠（点击查看）"))
                        .font(.yy(size: 11))
                }
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(YYColor.inset, in: .rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
        } else if let answer = turn.answer {
            VStack(alignment: .leading, spacing: 6) {
                Text(cited(answer.text, sources: answer.sources))
                    .font(.yy(size: 12.5))
                    .lineSpacing(9)
                    .foregroundStyle(YYColor.t1)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        if let n = Int(url.host() ?? ""), let source = answer.sources[n] { companion.show(source) }
                        return .handled
                    })
                if let note = answer.coverageNote, !note.isEmpty {
                    Text(note)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                }
                if answer.offerWholeOnce == true, !pickingThought {
                    Button {
                        companion.ask(turn.question, quote: turn.quote, scope: .wholeOnce, anchor: turn.anchor, displayQuestion: turn.displayQuestion)
                    } label: {
                        HStack(spacing: 6) {
                            Text(String(localized: "这次查全书 · 可能剧透"))
                                .font(.yy(size: 11, weight: .semibold))
                                .foregroundStyle(YYColor.t1)
                            Image(systemName: "exclamationmark.triangle")
                                .font(.yy(size: 10))
                                .foregroundStyle(YYColor.warn)
                        }
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(YYColor.card, in: .capsule)
                        .overlay(Capsule().strokeBorder(YYColor.line))
                    }
                    .buttonStyle(.plain)
                    .disabled(companion.busy)
                }
                if !pickingThought {
                    HStack(spacing: 6) {
                        saveThoughtButton(turn)
                        copyAnswerButton(answer)
                        multiPickButton(turn)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 2)
                }
                HStack(spacing: 4) {
                    Image(systemName: turn.scope.isWhole ? "book" : "sparkle").font(.yy(size: 9))
                    Text(turn.scope.isWhole ? answer.label + String(localized: " · 用了全书") : answer.label)
                        .truncationMode(.middle)
                }
                .font(.yy(size: 10)).foregroundStyle(YYColor.t3)
                .lineLimit(1)
                if let ctx = answer.context, !pickingThought {
                    contextDisclosure(turnID: turn.id, context: ctx)
                }
            }
        } else if turn.incomplete {
            VStack(alignment: .leading, spacing: 6) {
                if let partial = turn.streaming, !partial.isEmpty {
                    Text(cited(partial, sources: [:], streaming: true))
                        .font(.yy(size: 12.5))
                        .lineSpacing(9)
                        .foregroundStyle(YYColor.t2)
                }
                HStack(spacing: 8) {
                    Label(String(localized: "已停止 · 未完成"), systemImage: "stop.circle")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                    Button(String(localized: "重试")) {
                        companion.retry(turnID: turn.id)
                    }
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(tint.accent)
                    .buttonStyle(.plain)
                    .disabled(companion.busy)
                }
            }
        } else if let failed = turn.failed {
            VStack(alignment: .leading, spacing: 8) {
                Label(failed, systemImage: "exclamationmark.circle")
                    .font(.yy(size: 11.5)).foregroundStyle(YYColor.danger)
                HStack(spacing: 8) {
                    Button(String(localized: "重试")) {
                        companion.retry(turnID: turn.id)
                    }
                    .font(.yy(size: 11.5, weight: .medium)).foregroundStyle(tint.accent)
                    .padding(.horizontal, 11).frame(height: 27)
                    .background(YYColor.card, in: .capsule)
                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                    .buttonStyle(.plain)
                    .disabled(companion.busy)

                    if turn.modelUnavailable {
                        Button { modelPickerOpen = true } label: {
                            HStack(spacing: 5) {
                                Text("切换模型")
                                Image(systemName: "chevron.right").font(.yy(size: 9.5, weight: .semibold))
                            }
                            .font(.yy(size: 11.5, weight: .medium)).foregroundStyle(YYColor.t1)
                            .padding(.horizontal, 11).frame(height: 27)
                            .background(YYColor.card, in: .capsule)
                            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    } else if turn.id == companion.turns.last?.id, !CompanionConfig.current.isReady {
                        Button(action: openCompanionSettings) {
                            HStack(spacing: 5) {
                                Text("去配置模型")
                                Image(systemName: "chevron.right").font(.yy(size: 9.5, weight: .semibold))
                            }
                            .font(.yy(size: 11.5, weight: .medium)).foregroundStyle(YYColor.t1)
                            .padding(.horizontal, 11).frame(height: 27)
                            .background(YYColor.card, in: .capsule)
                            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } else if let streaming = turn.streaming, !streaming.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(cited(streaming, sources: [:], streaming: true))
                    .font(.yy(size: 12.5))
                    .lineSpacing(9)
                    .foregroundStyle(YYColor.t1)
                    .textSelection(.enabled)
                if let status = turn.toolStatus, !status.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(status).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(turn.toolStatus ?? (turn.thinking ? String(localized: "正在思考…") : String(localized: "正在生成回答…")))
                    .font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
            }
        }
    }

    private func saveThoughtButton(_ turn: BookCompanion.Turn) -> some View {
        let saved = turn.savedMarkID != nil
        return Button { companion.saveThought(for: turn.id) } label: {
            HStack(spacing: 4) {
                Image(systemName: saved ? "checkmark" : "square.and.pencil")
                    .font(.yy(size: 10, weight: .semibold))
                Text(saved ? String(localized: "已存想法") : String(localized: "存为想法"))
                    .font(.yy(size: 11, weight: saved ? .semibold : .medium))
            }
            .foregroundStyle(saved ? YYColor.ok : YYColor.t1)
            .padding(.horizontal, 10)
            .frame(height: 25)
            .background(saved ? YYColor.ok.opacity(0.12) : YYColor.card, in: .capsule)
            .overlay(Capsule().strokeBorder(saved ? YYColor.ok.opacity(0.32) : YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
        .help(saved ? String(localized: "跳到这条想法") : String(localized: "把这段回答存进划线想法"))
    }

    private func copyAnswerButton(_ answer: BookCompanion.Answer) -> some View {
        Button {
            let clean = BookCompanion.noteText(from: answer.text)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(clean, forType: .string)
            model.show(Library.Toast(icon: "checkmark", title: String(localized: "已复制"), detail: ""))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.on.doc")
                    .font(.yy(size: 9.5, weight: .medium))
                Text(String(localized: "复制"))
                    .font(.yy(size: 11, weight: .medium))
            }
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 9)
            .frame(height: 25)
            .background(YYColor.card, in: .capsule)
            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
        .help(String(localized: "复制回答内容"))
    }

    private func multiPickButton(_ turn: BookCompanion.Turn) -> some View {
        Button {
            enterPicking(initial: .init(turnID: turn.id, role: .answer))
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: "checklist")
                    .font(.yy(size: 9.5, weight: .medium))
                Text(String(localized: "多选"))
                    .font(.yy(size: 11, weight: .medium))
            }
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 9)
            .frame(height: 25)
            .background(YYColor.card, in: .capsule)
            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
        .help(String(localized: "勾选你的提问和多条回答，合并存为一条想法"))
    }

    /// Renders Markdown (bold, lists, headings, inline code) and turns each `[n]` into a clickable `第 N 页` tag.
    private func cited(_ text: String, sources: [Int: BookCompanion.Source], streaming: Bool = false) -> AttributedString {
        var out = AttributedString()
        for segment in BookCompanion.richSegments(from: text, streaming: streaming) {
            switch segment {
            case .text(let s):
                out += AttributedString(s)
            case .bold(let s):
                var part = AttributedString(s)
                part.font = .yy(size: 12.5, weight: .semibold)
                out += part
            case .italic(let s):
                var part = AttributedString(s)
                part.font = .yy(size: 12.5).italic()
                out += part
            case .code(let s):
                var part = AttributedString(" \(s) ")
                part.font = .yy(size: 11.5, design: .monospaced)
                part.backgroundColor = YYColor.inset
                out += part
            case .strike(let s):
                var part = AttributedString(s)
                part.strikethroughStyle = .single
                part.foregroundColor = YYColor.t3
                out += part
            case .bullet:
                var dot = AttributedString("•\u{00A0}")
                dot.font = .yy(size: 12.5, weight: .bold)
                dot.foregroundColor = tint.accent
                out += dot
            case .quoteBar:
                var bar = AttributedString("▎\u{00A0}")
                bar.foregroundColor = YYColor.t3
                out += bar
            case .heading(let s):
                var part = AttributedString(s)
                part.font = .yy(size: 13, weight: .semibold)
                out += part
            case .citation(let n):
                if let source = sources[n] {
                    let place: String = if let bookTitle = source.bookTitle, let bid = source.bookID, bid != model.bookID {
                        "《\(bookTitle)》"
                    } else if let page = source.page {
                        String(localized: "第 \(page) 页")
                    } else {
                        String(localized: "出处")
                    }
                    let label = " " + place + (source.later == true ? String(localized: " · 未读") : "") + " "
                    var tag = AttributedString(label.replacingOccurrences(of: " ", with: "\u{00A0}"))
                    tag.font = .yy(size: 10, weight: .semibold)
                    if source.later == true, companion.shown != source {
                        tag.foregroundColor = tint.accent
                        tag.underlineStyle = Text.LineStyle(pattern: .dash, color: tint.accent)
                    } else {
                        tag.foregroundColor = companion.shown == source ? YYColor.card : tint.accent
                        tag.backgroundColor = companion.shown == source ? tint.accent : tint.accentSoft
                    }
                    tag.link = URL(string: "yuyue-cite://\(n)")
                    out += AttributedString(" ") + tag
                }
            case .newline:
                out += AttributedString("\n")
            }
        }
        return out
    }

    // MARK: Asking

    private func quoted(_ quote: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(quote)
                .font(YYUI.serif(11.5))
                .foregroundStyle(YYColor.t2)
                .lineLimit(2)
                .padding(.leading, 8)
                .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
            Spacer(minLength: 0)
            Button { model.clearCompanionQuote() } label: {
                Image(systemName: "xmark").font(.yy(size: 9, weight: .bold)).foregroundStyle(YYColor.t3)
            }
            .buttonStyle(.plain)
            .help("不带这句")
        }
        .padding(.bottom, 8)
    }

    private func contextDisclosure(turnID: UUID, context: BookCompanion.ContextInfo) -> some View {
        let open = expandedContexts.contains(turnID)
        let summaryText = String(localized: "参考 \(context.excerptCount) 段（\(context.excerptChars) 字）· \(CompanionUsage.formatCount(context.totalInputTokens))↑ \(CompanionUsage.formatCount(context.outputTokens))↓\(context.estimated ? " 估" : "")")
        let scopeLabel = context.scope
        var detailParts: [String] = [scopeLabel]
        if let ranges = context.coveredRanges, !ranges.isEmpty { detailParts.append(ranges) }
        if let calls = context.toolCallsUsed, calls > 0 { detailParts.append(String(localized: "翻书 \(calls) 次")) }
        if context.excerptCount > 0 { detailParts.append(String(localized: "原文 \(context.excerptCount) 段 / \(context.excerptChars) 字")) }
        if let notes = context.noteCount, notes > 0 { detailParts.append(String(localized: "含想法 \(notes) 条")) }
        if context.quoteChars > 0 { detailParts.append(String(localized: "选文 \(context.quoteChars) 字")) }
        if context.historyTurns > 0 { detailParts.append(String(localized: "对话历史 \(context.historyTurns) 轮")) }
        if context.hasGlobalPrompt { detailParts.append(String(localized: "已附全局提示词")) }
        if context.cachedTokens > 0 { detailParts.append(String(localized: "提示词缓存命中 \(CompanionUsage.formatCount(context.cachedTokens))")) }
        let detailSummary = detailParts.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(YYMotion.quick) {
                    if open { expandedContexts.remove(turnID) } else { expandedContexts.insert(turnID) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.yy(size: 9))
                    Text(summaryText)
                        .lineLimit(1)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.yy(size: 8.5, weight: .semibold))
                }
                .font(.yy(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(YYColor.inset, in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)

            if open {
                VStack(alignment: .leading, spacing: 6) {
                    Text(detailSummary)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t2)
                        .fixedSize(horizontal: false, vertical: true)

                    if !context.excerpts.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(context.excerpts) { ex in
                                Button {
                                    companion.show(BookCompanion.Source(
                                        section: ex.section,
                                        sentence: ex.sentence,
                                        page: ex.page,
                                        later: ex.later,
                                        sectionLabel: ex.chapter,
                                        quoteText: ex.text,
                                        markID: ex.markID,
                                        noteText: ex.noteText
                                    ))
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text("[\(ex.index)]")
                                                .font(.yy(size: 10, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(tint.accent)
                                            if let ch = ex.chapter, !ch.isEmpty {
                                                Text(ch)
                                                    .font(.yy(size: 10, weight: .medium))
                                                    .foregroundStyle(YYColor.t2)
                                                    .lineLimit(1)
                                            }
                                            if let pg = ex.page {
                                                Text(String(localized: "第 \(pg) 页"))
                                                    .font(.yy(size: 10))
                                                    .foregroundStyle(YYColor.t3)
                                            }
                                            if ex.later == true {
                                                Text(String(localized: "未读"))
                                                    .font(.yy(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(YYColor.warn)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        Text(ex.text)
                                            .font(YYUI.serif(10.5))
                                            .foregroundStyle(YYColor.t3)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        if let note = ex.noteText, !note.isEmpty {
                                            Text(String(localized: "想法：\(note)"))
                                                .font(.yy(size: 10))
                                                .foregroundStyle(tint.accent)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(YYColor.card, in: .rect(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(YYColor.inset, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(YYColor.line, lineWidth: 0.5))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.top, 2)
    }

    private var parsedDraft: CompanionCommand.Parsed? { CompanionCommand.parse(draft) }

    private var canSubmitDraft: Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if activeCommand != nil {
            return !companion.busy
        }
        guard !trimmed.isEmpty else { return false }
        if let parsed = parsedDraft, parsed.command.category == .control, parsed.argument.isEmpty {
            return true
        }
        return !companion.busy
    }

    private var hasContextChips: Bool {
        activeCommand != nil || !resolvedContextBooks.isEmpty
    }

    private var composerPlaceholder: String {
        if let cmd = activeCommand {
            return String(localized: "补充说明（可选），↩ 直接\(cmd.title)")
        }
        if resolvedContextBooks.count > 1 {
            return String(localized: "问问这几本书的异同…")
        }
        if !companion.turns.isEmpty {
            return String(localized: "继续问…  / 指令 · @ 加书")
        }
        return String(localized: "问问这本书…  / 指令 · @ 加书对照")
    }

    private var compactScopeTitle: String {
        switch companion.scope {
        case .read:
            if let sum = companion.coverageSummary, sum.coveredSections > 0 {
                if sum.coveredSections == 1 {
                    return String(localized: "仅限已读 · 1 节")
                }
                return String(localized: "仅限已读 · \(sum.coveredSections) 节")
            }
            return String(localized: "仅限已读")
        case .wholeOnce:
            return String(localized: "仅本次查全书")
        case .whole:
            return String(localized: "本书查全书")
        }
    }

    private var input: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if hasContextChips {
                contextChipsStrip
            }

            if let quote = model.companionQuote {
                quoted(quote)
                    .padding(.horizontal, 10)
                    .padding(.top, hasContextChips ? 4 : 9)
                    .padding(.bottom, 2)
            }

            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(composerPlaceholder)
                        .font(.yy(size: 12.5))
                        .foregroundStyle(YYColor.t3)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                }
                CompanionComposerField(
                    text: $draft,
                    height: $composerHeight,
                    typing: $typing,
                    cursorUTF16: $cursorUTF16,
                    focusRequest: focusRequest,
                    selectionRequestTick: selectionRequestTick,
                    selectionRequestLoc: selectionRequestLoc,
                    accentColor: tint.accent,
                    scheme: scheme,
                    onReturn: { handleReturnKey() },
                    onArrow: { delta in handleMenuArrow(delta) },
                    onTab: { handleMenuTab() },
                    onEscape: { handleMenuEscape() },
                    onBackspaceAtStart: { handleBackspaceAtStart() }
                )
                .frame(height: composerHeight)
            }
            .padding(.horizontal, 9)
            .padding(.top, hasContextChips || model.companionQuote != nil ? 6 : 10)
            .padding(.bottom, 4)

            HStack(spacing: 3) {
                CompanionTokenButton(
                    glyph: "@",
                    active: mentionMenuOpen,
                    accent: tint.accent,
                    help: String(localized: "提及书架上的书（多书对照）"),
                    accessibilityLabel: String(localized: "提及书籍")
                ) {
                    toggleMentionMenu()
                }

                CompanionTokenButton(
                    glyph: "/",
                    active: slashMenuOpen,
                    accent: tint.accent,
                    help: String(localized: "快捷指令 (/)"),
                    accessibilityLabel: String(localized: "快捷指令")
                ) {
                    toggleSlashMenu()
                }

                Rectangle()
                    .fill(YYColor.line)
                    .frame(width: 0.5, height: 13)
                    .padding(.horizontal, 2)

                scopePillMenu

                CompanionModelPill(open: $modelPickerOpen, openSettings: openCompanionSettings, compact: true)
                    .layoutPriority(-1)

                Spacer(minLength: 4)

                if !companion.busy {
                    OfflineVoiceMicButton(compact: true) { spoken in
                        if draft.isEmpty {
                            draft = spoken
                        } else {
                            draft += (draft.hasSuffix(" ") ? "" : " ") + spoken
                        }
                    }
                }

                if companion.busy {
                    Button { companion.stop() } label: {
                        Image(systemName: "stop.fill")
                            .font(.yy(size: 10, weight: .bold))
                            .foregroundStyle(YYColor.card)
                            .frame(width: 28, height: 28)
                            .background(YYColor.t1, in: .rect(cornerRadius: 9))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.90))
                    .help(String(localized: "停止生成"))
                    .accessibilityLabel(Text("停止"))
                } else {
                    Button { submitDraft() } label: {
                        Image(systemName: "arrow.up")
                            .font(.yy(size: 12, weight: .bold))
                            .foregroundStyle(YYColor.card)
                            .frame(width: 28, height: 28)
                            .background(YYColor.t1, in: .rect(cornerRadius: 9))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.90))
                    .opacity(canSubmitDraft ? 1 : 0.28)
                    .disabled(!canSubmitDraft)
                    .help(String(localized: "发送 ↩"))
                    .accessibilityLabel(Text("发送"))
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
            .padding(.top, 2)

            if companion.needsCloudDisclosure {
                Text(String(localized: "首次使用云端模型说明：发送时会将问题、当前对话记录、本轮引用的原文片段及获准查阅的划线与想法发给所选服务商。"))
                    .font(.yy(size: 9.5))
                    .foregroundStyle(YYColor.t3)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 7)
            }
        }
        .background(YYColor.card, in: shape)
        .overlay(
            shape.strokeBorder(
                typing ? tint.accent.opacity(0.48) : YYColor.line,
                lineWidth: typing ? 1 : 0.5
            )
        )
        .shadow(
            color: typing
                ? tint.accent.opacity(scheme == .dark ? 0.16 : 0.12)
                : .black.opacity(scheme == .dark ? 0.22 : 0.06),
            radius: typing ? 6 : 4,
            y: typing ? 0 : 2
        )
        .animation(YYMotion.quick, value: typing)
    }

    private var contextChipsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let cmd = activeCommand {
                    CompanionCommandChip(command: cmd, accent: tint.accent, accentSoft: tint.accentSoft) {
                        withAnimation(YYMotion.quick) { activeCommand = nil }
                        focusRequest += 1
                    }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }

                ForEach(resolvedContextBooks) { book in
                    let isCurrent = book.id == model.bookID
                    let subtitle: String = if isCurrent {
                        currentBookChipSubtitle
                    } else {
                        Self.externalBookSubtitle(book)
                    }
                    CompanionBookChip(book: book, subtitle: subtitle) {
                        withAnimation(YYMotion.quick) {
                            contextBookIDs.removeAll { $0 == book.id }
                        }
                        focusRequest += 1
                    }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }

                if resolvedContextBooks.count > 1 {
                    Text(String(localized: "\(resolvedContextBooks.count) 本对照"))
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(YYColor.inset, in: .rect(cornerRadius: 6))
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .padding(.top, 9)
            .padding(.bottom, 2)
            .padding(.leading, 8)
            .padding(.trailing, 12)
        }
        .animation(YYMotion.quick, value: contextBookIDs)
        .animation(YYMotion.quick, value: activeCommand?.id)
    }

    private var scopePillMenu: some View {
        let isWhole = companion.scope.isWhole
        let summary = companion.coverageSummary
        return Button {
            withAnimation(YYMotion.quick) { scopePickerOpen.toggle() }
        } label: {
            CompanionScopePillLabel(scope: companion.scope, title: compactScopeTitle, active: scopePickerOpen)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize(horizontal: true, vertical: true)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("companionPanel")) } action: { scopeBtnRect = $0 }
        .help(summary?.scopeLabel ?? (isWhole ? String(localized: "当前开放全书访问权限（可能剧透），点击切换") : String(localized: "正文访问权限：点击切换仅限已读或全书")))
        .accessibilityLabel(Text("正文访问权限"))
    }

    private static func externalBookSubtitle(_ book: BookSummary) -> String {
        let pct = Int((book.progress * 100).rounded())
        let status: String = if book.status == .finished || pct >= 100 {
            String(localized: "已读完")
        } else {
            String(localized: "已读 \(pct)%")
        }
        if let author = book.authors.first, !author.isEmpty {
            return "\(author) · \(status)"
        }
        return status
    }

    // MARK: Clear + Undo

    private func clearChatWithUndo() {
        guard !companion.turns.isEmpty || companion.busy else { return }
        let count = companion.turns.count
        let performClear: () -> Void = {
            let snap = companion.clearWithUndo()
            if !snap.isEmpty {
                undoSnapshot = snap
                showToast(String(localized: "已清空 \(max(1, count)) 轮对话"), withUndo: true)
            }
            focusRequest += 1
        }
        if YYMotion.reduce {
            performClear()
            return
        }
        isClearingThread = true
        Task {
            try? await Task.sleep(for: .milliseconds(140))
            performClear()
            isClearingThread = false
        }
    }

    private func undoClearChat() {
        guard let snap = undoSnapshot else { return }
        undoSnapshot = nil
        undoDismissTask?.cancel()
        undoToastMessage = nil
        companion.restore(turns: snap)
        focusRequest += 1
    }

    private func showTransientToast(_ message: String) {
        showToast(message, withUndo: false)
    }

    private func showToast(_ message: String, withUndo: Bool) {
        undoDismissTask?.cancel()
        if !withUndo { undoSnapshot = nil }
        undoToastMessage = message
        undoDismissTask = Task {
            try? await Task.sleep(for: .seconds(withUndo ? 5.0 : 1.8))
            guard !Task.isCancelled else { return }
            undoToastMessage = nil
            if withUndo { undoSnapshot = nil }
        }
    }

    // MARK: `@` Mention & `/` Slash Menu Actions

    private func dismissAllPickers() {
        dismissSlashMenu()
        dismissMentionMenu()
    }

    private func toggleMentionMenu() {
        closeAllPopovers()
        slashManualOpen = false
        if mentionMenuOpen {
            if let match = mentionMatch, match.query.isEmpty {
                let res = CompanionMention.removing(match, from: draft)
                draft = res.text
                setComposerSelection(res.cursorUTF16)
            }
            dismissMentionMenu()
            return
        }
        refreshShelfBooks()
        insertAtTrigger()
    }

    private func insertAtTrigger() {
        closeAllPopovers()
        slashManualOpen = false
        mentionDismissedForDraft = nil
        refreshShelfBooks()

        let clamped = min(max(0, cursorUTF16), draft.utf16.count)
        let idx = draft.utf16.index(draft.utf16.startIndex, offsetBy: clamped).samePosition(in: draft) ?? draft.endIndex
        let prefix = String(draft[..<idx])
        let suffix = String(draft[idx...])
        let needsSpace = !prefix.isEmpty && !(prefix.last?.isWhitespace ?? false)
        let insertion = (needsSpace ? " " : "") + "@"
        draft = prefix + insertion + suffix
        let nextCaret = (prefix + insertion).utf16.count
        cursorUTF16 = nextCaret
        setComposerSelection(nextCaret)
        focusRequest += 1
    }

    private func dismissMentionMenu() {
        mentionManualOpen = false
        if CompanionMention.activeQuery(in: draft, cursorUTF16: cursorUTF16) != nil {
            mentionDismissedForDraft = draft
        }
    }

    private func pickMentionBook(_ book: BookSummary) {
        if let match = mentionMatch {
            let res = CompanionMention.removing(match, from: draft)
            draft = res.text
            cursorUTF16 = res.cursorUTF16
            setComposerSelection(res.cursorUTF16)
        }
        withAnimation(YYMotion.quick) {
            if let idx = contextBookIDs.firstIndex(of: book.id) {
                if book.id != model.bookID {
                    contextBookIDs.remove(at: idx)
                }
            } else {
                contextBookIDs.append(book.id)
            }
        }
        mentionManualOpen = false
        mentionDismissedForDraft = nil
        focusRequest += 1
    }

    private func toggleSlashMenu() {
        closeAllPopovers()
        mentionManualOpen = false
        if slashMenuOpen {
            if draft == "/" || draft == "／" { draft = "" }
            dismissSlashMenu()
            return
        }
        slashDismissedForDraft = nil
        activeCommand = nil
        if draft.isEmpty {
            draft = "/"
            cursorUTF16 = 1
            setComposerSelection(1)
            focusRequest += 1
        } else {
            slashManualOpen = true
            focusRequest += 1
        }
    }

    private func dismissSlashMenu() {
        slashManualOpen = false
        if CompanionCommand.slashQuery(in: draft) != nil {
            slashDismissedForDraft = draft
        }
    }

    private func setComposerSelection(_ loc: Int) {
        selectionRequestLoc = loc
        selectionRequestTick += 1
    }

    private func pickSlashCommand(_ cmd: CompanionCommand, asChip: Bool) {
        let stripped: String
        if let first = draft.first, first == "/" || first == "／" {
            let body = draft.dropFirst()
            if let ws = body.firstIndex(where: \.isWhitespace) {
                stripped = String(body[ws...]).trimmingCharacters(in: .whitespaces)
            } else {
                stripped = ""
            }
        } else {
            stripped = draft
        }
        slashManualOpen = false
        slashDismissedForDraft = nil

        if cmd.category == .control {
            draft = stripped
            executeCommand(cmd, argument: "")
            return
        }

        if asChip {
            draft = stripped
            withAnimation(YYMotion.quick) { activeCommand = cmd }
            focusRequest += 1
        } else {
            draft = stripped
            executeCommand(cmd, argument: stripped)
        }
    }

    private func handleReturnKey() {
        if mentionMenuOpen, !mentionMatches.isEmpty {
            let index = min(max(0, menuIndex), mentionMatches.count - 1)
            pickMentionBook(mentionMatches[index])
            return
        }
        if slashMenuOpen, !slashMatches.isEmpty {
            let index = min(max(0, menuIndex), slashMatches.count - 1)
            pickSlashCommand(slashMatches[index], asChip: true)
            return
        }
        submitDraft()
    }

    private func handleMenuArrow(_ delta: Int) -> Bool {
        if mentionMenuOpen, !mentionMatches.isEmpty {
            let count = mentionMatches.count
            menuIndex = (menuIndex + delta + count) % count
            return true
        }
        if slashMenuOpen, !slashMatches.isEmpty {
            let count = slashMatches.count
            menuIndex = (menuIndex + delta + count) % count
            return true
        }
        return false
    }

    private func handleMenuTab() -> Bool {
        if mentionMenuOpen, !mentionMatches.isEmpty {
            let index = min(max(0, menuIndex), mentionMatches.count - 1)
            pickMentionBook(mentionMatches[index])
            return true
        }
        if slashMenuOpen, !slashMatches.isEmpty {
            let index = min(max(0, menuIndex), slashMatches.count - 1)
            pickSlashCommand(slashMatches[index], asChip: true)
            return true
        }
        return false
    }

    private func handleMenuEscape() -> Bool {
        if modePickerOpen || moreMenuOpen || scopePickerOpen {
            withAnimation(YYMotion.quick) { closeAllPopovers() }
            return true
        }
        if mentionMenuOpen || slashMenuOpen {
            dismissAllPickers()
            return true
        }
        return false
    }

    private func handleBackspaceAtStart() -> Bool {
        if activeCommand != nil {
            withAnimation(YYMotion.quick) { activeCommand = nil }
            return true
        }
        if contextBookIDs.count > 1 || (contextBookIDs.count == 1 && contextBookIDs[0] != model.bookID) {
            withAnimation(YYMotion.quick) {
                _ = contextBookIDs.popLast()
            }
            return true
        }
        return false
    }

    private func submitDraft() {
        if let cmd = activeCommand {
            let arg = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            activeCommand = nil
            executeCommand(cmd, argument: arg)
            return
        }
        if let parsed = CompanionCommand.parse(draft) {
            executeCommand(parsed.command, argument: parsed.argument)
            return
        }
        send(draft)
    }

    private func executeCommand(_ command: CompanionCommand, argument: String) {
        let arg = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        switch command.action {
        case .recap, .chapter, .characters, .explain, .quote, .quiz, .notes, .custom:
            guard !companion.busy else { return }
            if let q = command.question(argument: arg, hasQuote: model.companionQuote != nil, chapterTitle: model.chapterTitle) {
                slashManualOpen = false
                slashDismissedForDraft = nil
                let display: String? = if case .custom = command.action {
                    arg.isEmpty ? command.title : "\(command.title)：\(arg)"
                } else {
                    nil
                }
                send(q, action: command.action, displayQuestion: display)
            }
        case .scope(let target):
            slashManualOpen = false
            slashDismissedForDraft = nil
            companion.selectScope(target)
            draft = ""
            showTransientToast(target.isWhole ? String(localized: "本书改为查全书（可能剧透）") : String(localized: "已切回仅限已读"))
            if !arg.isEmpty, !companion.busy {
                let refs = resolvedContextBooks.map(BookCompanion.ReferencedBook.init(summary:))
                companion.ask(arg, quote: model.companionQuote, scope: target, anchor: model.companionAnchor, referencedBooks: refs)
                model.clearCompanionQuote()
            }
        case .model:
            slashManualOpen = false
            slashDismissedForDraft = nil
            draft = ""
            if CompanionConfig.current.isUnconfiguredFallback {
                openCompanionSettings()
            } else {
                modelPickerOpen = true
            }
        case .clear:
            slashManualOpen = false
            slashDismissedForDraft = nil
            draft = ""
            clearChatWithUndo()
        case .settings:
            slashManualOpen = false
            slashDismissedForDraft = nil
            draft = ""
            openCompanionSettings()
        }
    }

    private func send(_ text: String, action: CompanionCommand.Action? = nil, displayQuestion: String? = nil) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !companion.busy else { return }
        let refs = resolvedContextBooks.map(BookCompanion.ReferencedBook.init(summary:))
        companion.ask(
            q,
            quote: model.companionQuote,
            anchor: model.companionAnchor,
            action: action,
            displayQuestion: displayQuestion,
            referencedBooks: refs
        )
        draft = ""
        cursorUTF16 = 0
        activeCommand = nil
        slashManualOpen = false
        slashDismissedForDraft = nil
        mentionManualOpen = false
        mentionDismissedForDraft = nil
        // Reset extra @ books back to current book after submitting (matching Dia prototype).
        if contextBookIDs.contains(model.bookID) {
            contextBookIDs = [model.bookID]
        } else if contextBookIDs.count > 1 {
            contextBookIDs = [model.bookID]
        }
        model.clearCompanionQuote()
    }

    private func openCompanionSettings() {
        UserDefaults.standard.set(SettingsPage.companion.rawValue, forKey: "settings.page")
        if let onOpenSettings {
            onOpenSettings()
        } else {
            openSettings()
        }
    }
}

// MARK: - Companion Controls & Context Chips

private struct CompanionHeaderIconButton: View {
    let systemName: String
    let help: String
    let accessibilityLabel: String
    var disabled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.yy(size: 12.5, weight: .medium))
                .foregroundStyle(hover && !disabled ? YYColor.t1 : YYColor.t2)
                .frame(width: 28, height: 28)
                .background(hover && !disabled ? YYColor.t1.opacity(0.07) : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(YYPressStyle(scale: 0.90))
        .opacity(disabled ? 0.34 : 1)
        .disabled(disabled)
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct CompanionHeaderIconLabel: View {
    let systemName: String
    var active = false
    @State private var hover = false

    var body: some View {
        Image(systemName: systemName)
            .font(.yy(size: 12.5, weight: .medium))
            .foregroundStyle(hover || active ? YYColor.t1 : YYColor.t2)
            .frame(width: 28, height: 28)
            .background(hover || active ? YYColor.t1.opacity(0.07) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
            .onHover { hover = $0 }
            .animation(YYMotion.quick, value: hover)
    }
}

private struct CompanionModeButtonLabel: View {
    let mode: CompanionDisplayMode
    var active = false
    @State private var hover = false

    var body: some View {
        HStack(spacing: 4) {
            CompanionModeGlyph(mode: mode)
                .frame(width: 15, height: 15)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(YYColor.t3)
        }
        .foregroundStyle(hover || active ? YYColor.t1 : YYColor.t2)
        .padding(.horizontal, 7)
        .frame(height: 28)
        .background(hover || active ? YYColor.t1.opacity(0.07) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect(cornerRadius: 8))
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

/// Semantic amber-rust palette for elevated access indicators
/// (cleaner and crisper than muddy yellow on both warm paper and dark backgrounds).
private enum CompanionPermissionStyle {
    static let warn = Color.yyDynamic(
        light: YYRGBA(200, 100, 40),
        dark: YYRGBA(229, 142, 73)
    )
}

/// Access-permission menu row:
/// bare left linear icon + 2-line title/description + right-aligned checkmark.
private struct CompanionPermissionOptionRow: View {
    let icon: String
    let title: String
    let description: String
    let selected: Bool
    let elevated: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false

    private var iconColor: Color {
        if elevated && (selected || hover) {
            return CompanionPermissionStyle.warn
        }
        return selected ? YYColor.t1 : YYColor.t2
    }

    private var titleColor: Color {
        if elevated && selected {
            return CompanionPermissionStyle.warn
        }
        return YYColor.t1
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 16, height: 16)
                    .padding(.top, 1.5)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.yy(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)
                    Text(description)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(elevated ? CompanionPermissionStyle.warn : YYColor.t1)
                    .frame(width: 14, height: 16)
                    .padding(.top, 1.5)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                hover ? YYColor.t1.opacity(scheme == .dark ? 0.075 : 0.05) : .clear,
                in: .rect(cornerRadius: 8)
            )
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

/// Clean 2-line display-mode row matching the access-permission menu:
/// bare left layout glyph + title/description + right-aligned checkmark.
private struct CompanionModeOptionRow: View {
    let mode: CompanionDisplayMode
    let title: String
    let description: String
    let selected: Bool
    let accent: Color
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                CompanionModeGlyph(mode: mode)
                    .frame(width: 16, height: 16)
                    .foregroundStyle(selected ? accent : (hover ? YYColor.t1 : YYColor.t2))
                    .padding(.top, 1.5)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.yy(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(description)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(accent)
                    .frame(width: 14, height: 16)
                    .padding(.top, 1.5)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                hover ? YYColor.t1.opacity(scheme == .dark ? 0.075 : 0.05) : .clear,
                in: .rect(cornerRadius: 8)
            )
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

/// Single-line action row inside 书伴's inline floating menus.
private struct CompanionPopoverActionRow: View {
    let icon: String
    let title: String
    var trailingValue: String? = nil
    var destructive = false
    var disabled = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(destructive ? YYColor.danger : YYColor.t2)
                    .frame(width: 15)
                Text(title)
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(destructive ? YYColor.danger : YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let trailingValue, !trailingValue.isEmpty {
                    Text(trailingValue)
                        .font(.yy(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(
                hover && !disabled
                    ? (destructive ? YYColor.danger.opacity(scheme == .dark ? 0.14 : 0.09) : YYColor.t1.opacity(scheme == .dark ? 0.075 : 0.05))
                    : .clear,
                in: .rect(cornerRadius: 8)
            )
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .opacity(disabled ? 0.38 : 1)
        .disabled(disabled)
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

/// Two-tone vector layout icon for 书伴's top display-mode trigger.
private struct CompanionModeGlyph: View {
    let mode: CompanionDisplayMode

    var body: some View {
        Canvas { ctx, size in
            let strokeStyle = StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
            let frameRect = CGRect(x: 1.2, y: 2.0, width: size.width - 2.4, height: size.height - 4.0)
            let outer = RoundedRectangle(cornerRadius: 2.6).path(in: frameRect)
            if mode == .sidebar {
                let divX = size.width * 0.60
                let paneRect = CGRect(x: divX, y: 2.0, width: frameRect.maxX - divX, height: frameRect.height)
                var paneCtx = ctx
                paneCtx.opacity = 0.18
                paneCtx.fill(
                    UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 2.6, topTrailingRadius: 2.6).path(in: paneRect),
                    with: .foreground
                )
                ctx.stroke(outer, with: .foreground, style: strokeStyle)
                var div = Path()
                div.move(to: CGPoint(x: divX, y: 2.0))
                div.addLine(to: CGPoint(x: divX, y: frameRect.maxY))
                ctx.stroke(div, with: .foreground, style: strokeStyle)
            } else {
                ctx.stroke(outer, with: .foreground, style: strokeStyle)
                let floatRect = CGRect(x: size.width * 0.48, y: size.height * 0.44, width: size.width * 0.34, height: size.height * 0.32)
                ctx.fill(RoundedRectangle(cornerRadius: 1.2).path(in: floatRect), with: .foreground)
            }
        }
    }
}

/// Attached book context chip inside 书伴's composer (cover + title + chapter/progress + hover `×` badge).
private struct CompanionBookChip: View {
    let book: BookSummary
    let subtitle: String
    let onRemove: () -> Void
    @State private var hoverChip = false
    @State private var hoverClose = false

    private var showRemove: Bool { hoverChip || hoverClose }

    var body: some View {
        HStack(spacing: 8) {
            BookCover(book: book, bleed: true)
                .frame(width: 24, height: 32)
                .clipShape(.rect(cornerRadius: 3.5))
                .overlay(
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.16), radius: 1.5, y: 1)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(book.title)
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 0, alignment: .leading)
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(height: 44)
        .frame(maxWidth: 210, alignment: .leading)
        .background(YYColor.inset, in: .rect(cornerRadius: 10))
        .onHover { hoverChip = $0 }
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(YYColor.card)
                    .frame(width: 17, height: 17)
                    .background(hoverClose ? YYColor.t1 : YYColor.t2, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .onHover { hoverClose = $0 }
            .offset(x: 5, y: -5)
            .opacity(showRemove ? 1 : 0)
            .scaleEffect(showRemove ? 1 : 0.72)
            .animation(YYMotion.quick, value: showRemove)
            .help(String(localized: "移出这本书"))
            .accessibilityLabel(String(localized: "移出\(book.title)"))
        }
    }
}

/// Attached `/` command chip inside 书伴's composer.
private struct CompanionCommandChip: View {
    let command: CompanionCommand
    let accent: Color
    let accentSoft: Color
    let onRemove: () -> Void
    @State private var hoverChip = false
    @State private var hoverClose = false

    private var showRemove: Bool { hoverChip || hoverClose }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: command.icon)
                .font(.yy(size: 12, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 28, height: 28)
                .background(YYColor.card, in: .rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 1.5) {
                Text(command.title)
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                Text(String(localized: "\(command.slashName) · 可补充说明"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(accent.opacity(0.75))
                    .lineLimit(1)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(height: 44)
        .background(accentSoft, in: .rect(cornerRadius: 10))
        .onHover { hoverChip = $0 }
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(YYColor.card)
                    .frame(width: 17, height: 17)
                    .background(hoverClose ? YYColor.t1 : YYColor.t2, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .onHover { hoverClose = $0 }
            .offset(x: 5, y: -5)
            .opacity(showRemove ? 1 : 0)
            .scaleEffect(showRemove ? 1 : 0.72)
            .animation(YYMotion.quick, value: showRemove)
            .help(String(localized: "取消指令"))
        }
    }
}

/// Compact `@` / `/` trigger button in the composer bottom bar.
private struct CompanionTokenButton: View {
    let glyph: String
    let active: Bool
    let accent: Color
    let help: String
    let accessibilityLabel: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(glyph)
                .font(.system(size: YYUI.s(13.5), weight: .semibold, design: .rounded))
                .foregroundStyle(active ? accent : (hover ? YYColor.t1 : YYColor.t2))
                .frame(width: 26, height: 26)
                .background(active || hover ? YYColor.inset : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(YYPressStyle(scale: 0.92))
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Flat inline access-permission trigger (`🛡 仅限已读 ⌄` / `⚠ 本书查全书 ⌄`).
/// Completely borderless and background-free at rest; switches cleanly to semantic amber-rust when elevated.
private struct CompanionScopePillLabel: View {
    let scope: BookCompanion.Scope
    let title: String
    var active = false
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false

    private var iconName: String {
        switch scope {
        case .read: "shield"
        case .wholeOnce: "lock.open"
        case .whole: "exclamationmark.triangle"
        }
    }

    private var isElevated: Bool { scope.isWhole }

    var body: some View {
        HStack(spacing: 4.5) {
            Image(systemName: iconName)
                .font(.system(size: 11.5, weight: .medium))
            Text(title)
                .font(.yy(size: 11.5, weight: .medium))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .opacity(0.6)
        }
        .foregroundStyle(
            isElevated
                ? CompanionPermissionStyle.warn
                : (hover || active ? YYColor.t1 : YYColor.t2)
        )
        .padding(.horizontal, 6.5)
        .frame(height: 26)
        .background(
            hover || active
                ? (isElevated
                    ? CompanionPermissionStyle.warn.opacity(scheme == .dark ? 0.14 : 0.09)
                    : YYColor.t1.opacity(scheme == .dark ? 0.08 : 0.055))
                : .clear,
            in: .rect(cornerRadius: 7)
        )
        .contentShape(.rect(cornerRadius: 7))
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

/// Clean elevated setup call-to-action card shown below the intro block when no AI model is ready.
private struct CompanionSetupCard: View {
    let config: CompanionConfig
    let tint: YYTint
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false

    private var title: String {
        if config.isUnconfiguredFallback {
            String(localized: "添加 AI 服务商即可开始")
        } else if config.provider == .apple {
            String(localized: "开启或添加 AI 服务商")
        } else {
            String(localized: "完成 \(config.provider.title) 配置")
        }
    }

    private var subtitle: String {
        if config.isUnconfiguredFallback {
            String(localized: "支持 DeepSeek、通义千问、Claude、OpenAI、Ollama 等")
        } else if config.provider == .apple {
            Companion.appleAvailability ?? String(localized: "开启 Apple 智能，或添加其他服务商")
        } else {
            String(localized: "填入 API 密钥后即可开始问答")
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                if config.provider == .apple {
                    Image(systemName: "sparkles")
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(tint.accent)
                        .frame(width: 30, height: 30)
                        .background(tint.accentSoft, in: .rect(cornerRadius: 9))
                } else {
                    ServiceTile(mark: .provider(config.provider), size: 30)
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(title)
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 3) {
                    Text("去配置")
                        .font(.yy(size: 11.5, weight: .semibold))
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(tint.accent)
                .fixedSize()
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
            .background(hover ? YYColor.inset : YYColor.card, in: .rect(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(hover ? tint.accent.opacity(0.32) : YYColor.line, lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.18 : 0.04), radius: 4, y: 1.5)
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(YYPressStyle(scale: 0.985))
        .onHover { hover = $0 }
        .animation(YYMotion.quick, value: hover)
    }
}

/// Floating `@` book-mention picker above 书伴's composer (for multi-book comparative reading).
private struct CompanionMentionCard: View {
    let books: [BookSummary]
    let currentBookID: String
    let attachedIDs: Set<String>
    let query: String
    let selectedIndex: Int
    let accent: Color
    let accentSoft: Color
    let onHover: (Int) -> Void
    let onSelect: (BookSummary) -> Void

    private var currentBooks: [(offset: Int, book: BookSummary)] {
        books.enumerated().filter { $0.element.id == currentBookID }.map { ($0.offset, $0.element) }
    }

    private var shelfBooks: [(offset: Int, book: BookSummary)] {
        books.enumerated().filter { $0.element.id != currentBookID }.map { ($0.offset, $0.element) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if books.isEmpty {
                Text(query.isEmpty ? String(localized: "书架上暂时没有可对照的书籍") : String(localized: "书架上没有找到「\(query)」"))
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if !currentBooks.isEmpty {
                                sectionHeader(title: String(localized: "本书"), hint: String(localized: "选中后加入对照"))
                                ForEach(currentBooks, id: \.book.id) { item in
                                    bookRow(item.book, index: item.offset)
                                }
                            }
                            if !shelfBooks.isEmpty {
                                sectionHeader(
                                    title: String(localized: "书架"),
                                    hint: currentBooks.isEmpty ? String(localized: "选中后加入对照") : nil
                                )
                                ForEach(shelfBooks, id: \.book.id) { item in
                                    bookRow(item.book, index: item.offset)
                                }
                            }
                        }
                        .padding(5)
                    }
                    .scrollIndicators(.never)
                    .frame(maxHeight: 280)
                    .onChange(of: selectedIndex) { _, new in
                        if books.indices.contains(new) {
                            proxy.scrollTo(books[new].id)
                        }
                    }
                }
            }
        }
        .background(YYColor.card, in: .rect(cornerRadius: 14))
        .ring(YYColor.line, radius: 14)
        .shadow(color: Color(yy: YYRGBA(40, 30, 20, 0.20)), radius: 18, y: 10)
    }

    private func sectionHeader(title: String, hint: String?) -> some View {
        HStack {
            Text(title)
                .font(.yy(size: 10.5, weight: .semibold))
                .foregroundStyle(YYColor.t3)
            Spacer(minLength: 4)
            if let hint {
                Text(hint)
                    .font(.yy(size: 10))
                    .foregroundStyle(YYColor.t3)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 3)
    }

    private func bookRow(_ book: BookSummary, index: Int) -> some View {
        let selected = index == selectedIndex
        let inCtx = attachedIDs.contains(book.id)
        let pct = min(100, max(0, Int((book.progress * 100).rounded())))
        let status = (book.status == .finished || pct >= 100) ? String(localized: "已读完") : String(localized: "已读 \(pct)%")
        let author = book.authors.first ?? ""
        let sub = [author, status].filter { !$0.isEmpty }.joined(separator: " · ")

        return Button {
            onSelect(book)
        } label: {
            HStack(spacing: 10) {
                BookCover(book: book, bleed: true)
                    .frame(width: 26, height: 35)
                    .clipShape(.rect(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(highlighted(book.title, query: query))
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(highlighted(sub, query: query))
                        .font(.yy(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if inCtx {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .background(accentSoft, in: .rect(cornerRadius: 5))
                } else {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(YYColor.line)
                            Capsule()
                                .fill(accent.opacity(0.55))
                                .frame(width: g.size.width * CGFloat(pct) / 100.0)
                        }
                    }
                    .frame(width: 44, height: 3)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(selected ? YYColor.inset : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in if hovering { onHover(index) } }
        .id(book.id)
    }

    private func highlighted(_ text: String, query: String) -> AttributedString {
        var attr = AttributedString(text)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let range = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return attr
        }
        if let lower = AttributedString.Index(range.lowerBound, within: attr),
           let upper = AttributedString.Index(range.upperBound, within: attr)
        {
            attr[lower ..< upper].foregroundColor = accent
        }
        return attr
    }
}

/// Floating `/` command palette above 书伴's composer (grouped into 提问 & 控制).
private struct CompanionSlashCard: View {
    let commands: [CompanionCommand]
    let selectedIndex: Int
    let currentScope: BookCompanion.Scope
    let busy: Bool
    let accent: Color
    let accentSoft: Color
    let onHover: (Int) -> Void
    let onSelect: (CompanionCommand) -> Void

    private var askCommands: [(offset: Int, cmd: CompanionCommand)] {
        commands.enumerated().filter { $0.element.category == .ask }.map { ($0.offset, $0.element) }
    }

    private var controlCommands: [(offset: Int, cmd: CompanionCommand)] {
        commands.enumerated().filter { $0.element.category == .control }.map { ($0.offset, $0.element) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !askCommands.isEmpty {
                            HStack(spacing: 6) {
                                Text("提问")
                                    .font(.yy(size: 10.5, weight: .semibold))
                                    .foregroundStyle(YYColor.t3)
                                Spacer(minLength: 4)
                                ViewThatFits(in: .horizontal) {
                                    Text("↑↓ 选择 · Tab 补全 · ↩ 执行")
                                        .font(.yy(size: 10))
                                        .foregroundStyle(YYColor.t3)
                                        .fixedSize()
                                    Text("↑↓ · ↩ 执行")
                                        .font(.yy(size: 10))
                                        .foregroundStyle(YYColor.t3)
                                        .fixedSize()
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.top, 6)
                            .padding(.bottom, 3)

                            ForEach(askCommands, id: \.cmd.id) { item in
                                commandRow(item.cmd, index: item.offset)
                            }
                        }

                        if !controlCommands.isEmpty {
                            HStack {
                                Text("控制")
                                    .font(.yy(size: 10.5, weight: .semibold))
                                    .foregroundStyle(YYColor.t3)
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.top, askCommands.isEmpty ? 6 : 8)
                            .padding(.bottom, 3)

                            ForEach(controlCommands, id: \.cmd.id) { item in
                                commandRow(item.cmd, index: item.offset)
                            }
                        }
                    }
                    .padding(5)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 280)
                .onChange(of: selectedIndex) { _, new in
                    if commands.indices.contains(new) {
                        proxy.scrollTo(commands[new].id)
                    }
                }
            }
        }
        .background(YYColor.card, in: .rect(cornerRadius: 14))
        .ring(YYColor.line, radius: 14)
        .shadow(color: Color(yy: YYRGBA(40, 30, 20, 0.20)), radius: 18, y: 10)
    }

    private func commandRow(_ cmd: CompanionCommand, index: Int) -> some View {
        let selected = index == selectedIndex
        let disabled = busy && cmd.category == .ask
        let isCurrentScope: Bool = {
            if case .scope(let s) = cmd.action { return s == currentScope }
            return false
        }()
        return Button {
            if !disabled { onSelect(cmd) }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: cmd.icon)
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(selected ? accent : YYColor.t2)
                    .frame(width: 26, height: 26)
                    .background(selected ? YYColor.card : YYColor.inset, in: .rect(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(selected ? YYColor.line : .clear, lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(cmd.slashName)
                            .font(.system(size: YYUI.s(11.5), weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                            .fixedSize()
                        Text(cmd.title)
                            .font(.yy(size: 12, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                    }
                    Text(cmd.subtitle)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isCurrentScope {
                    Text("当前")
                        .font(.yy(size: 9.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(YYColor.inset, in: .rect(cornerRadius: 5))
                } else if selected && !disabled {
                    Text("↩")
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(YYColor.t3)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(selected ? YYColor.inset : .clear, in: .rect(cornerRadius: 9))
            .opacity(disabled ? 0.42 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in if hovering { onHover(index) } }
        .id(cmd.id)
    }
}

/// Multiline auto-growing NSTextView for Mac 书伴:
/// - `Return` (or `⌘↩`) sends or picks from `@`/`/` menus.
/// - `Shift+Return` / `Option+Return` / `Control+Return` inserts a newline.
/// - `↑`/`↓`/`Tab`/`Esc` drive the `@` and `/` palettes without interfering with Chinese IME composition.
/// - `Backspace` at index 0 pops the active command or last extra book context chip.
struct CompanionComposerField: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var typing: Bool
    @Binding var cursorUTF16: Int
    let focusRequest: Int
    let selectionRequestTick: Int
    let selectionRequestLoc: Int
    let accentColor: Color
    let scheme: ColorScheme
    let onReturn: () -> Void
    let onArrow: (Int) -> Bool
    let onTab: () -> Bool
    let onEscape: () -> Bool
    let onBackspaceAtStart: () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            height: $height,
            typing: $typing,
            cursorUTF16: $cursorUTF16,
            onReturn: onReturn,
            onArrow: onArrow,
            onTab: onTab,
            onEscape: onEscape,
            onBackspaceAtStart: onBackspaceAtStart
        )
    }

    func makeNSView(context: Context) -> CompanionComposerScrollView {
        let scroll = CompanionComposerScrollView()
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets()

        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(containerSize: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 4
        layoutManager.addTextContainer(container)

        let tv = CompanionNSTextView(frame: .zero, textContainer: container)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.allowsUndo = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.delegate = context.coordinator

        let font = NSFont.systemFont(ofSize: YYUI.s(12.5))
        let ink = NSColor(YYColor.t1)
        tv.font = font
        tv.textColor = ink
        tv.typingAttributes = [.font: font, .foregroundColor: ink]
        tv.insertionPointColor = NSColor(accentColor)
        tv.string = text

        tv.onFocusChange = { [weak coordinator = context.coordinator] focused in
            DispatchQueue.main.async {
                guard let coordinator, coordinator.typing.wrappedValue != focused else { return }
                coordinator.typing.wrappedValue = focused
            }
        }
        tv.onCommandReturn = { [weak coordinator = context.coordinator] in
            coordinator?.onReturn()
        }

        scroll.documentView = tv
        scroll.onLayout = { [weak coordinator = context.coordinator, weak tv] in
            guard let tv else { return }
            coordinator?.recalculateHeight(tv)
        }
        context.coordinator.recalculateHeight(tv)
        return scroll
    }

    func updateNSView(_ scroll: CompanionComposerScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.height = $height
        coordinator.typing = $typing
        coordinator.cursorUTF16 = $cursorUTF16
        coordinator.onReturn = onReturn
        coordinator.onArrow = onArrow
        coordinator.onTab = onTab
        coordinator.onEscape = onEscape
        coordinator.onBackspaceAtStart = onBackspaceAtStart

        guard let tv = scroll.documentView as? CompanionNSTextView else { return }
        let font = NSFont.systemFont(ofSize: YYUI.s(12.5))
        let ink = NSColor(YYColor.t1)
        if tv.font != font { tv.font = font }
        tv.textColor = ink
        tv.typingAttributes = [.font: font, .foregroundColor: ink]
        tv.insertionPointColor = NSColor(accentColor)

        var textUpdated = false
        if tv.string != text, !tv.hasMarkedText() {
            tv.string = text
            textUpdated = true
            let len = (text as NSString).length
            let loc = selectionRequestTick != coordinator.lastSelectionTick
                ? min(max(0, selectionRequestLoc), len)
                : len
            tv.setSelectedRange(NSRange(location: loc, length: 0))
            coordinator.recalculateHeight(tv)
            tv.scrollRangeToVisible(NSRange(location: loc, length: 0))
        }

        if selectionRequestTick != coordinator.lastSelectionTick {
            coordinator.lastSelectionTick = selectionRequestTick
            if !textUpdated {
                let len = (tv.string as NSString).length
                let loc = min(max(0, selectionRequestLoc), len)
                tv.setSelectedRange(NSRange(location: loc, length: 0))
                tv.scrollRangeToVisible(NSRange(location: loc, length: 0))
            }
        }

        if focusRequest != coordinator.lastFocusRequest {
            coordinator.lastFocusRequest = focusRequest
            let targetLoc = selectionRequestLoc
            let hasExplicitSelection = selectionRequestTick > 0
            DispatchQueue.main.async {
                guard let window = scroll.window else { return }
                if window.firstResponder !== tv {
                    window.makeFirstResponder(tv)
                }
                let len = (tv.string as NSString).length
                let loc = hasExplicitSelection ? min(max(0, targetLoc), len) : len
                tv.setSelectedRange(NSRange(location: loc, length: 0))
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var height: Binding<CGFloat>
        var typing: Binding<Bool>
        var cursorUTF16: Binding<Int>
        var onReturn: () -> Void
        var onArrow: (Int) -> Bool
        var onTab: () -> Bool
        var onEscape: () -> Bool
        var onBackspaceAtStart: () -> Bool
        var lastFocusRequest = 0
        var lastSelectionTick = 0
        private var lastReportedHeight: CGFloat = 0

        init(
            text: Binding<String>,
            height: Binding<CGFloat>,
            typing: Binding<Bool>,
            cursorUTF16: Binding<Int>,
            onReturn: @escaping () -> Void,
            onArrow: @escaping (Int) -> Bool,
            onTab: @escaping () -> Bool,
            onEscape: @escaping () -> Bool,
            onBackspaceAtStart: @escaping () -> Bool
        ) {
            self.text = text
            self.height = height
            self.typing = typing
            self.cursorUTF16 = cursorUTF16
            self.onReturn = onReturn
            self.onArrow = onArrow
            self.onTab = onTab
            self.onEscape = onEscape
            self.onBackspaceAtStart = onBackspaceAtStart
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let loc = tv.selectedRange().location
            if cursorUTF16.wrappedValue != loc {
                cursorUTF16.wrappedValue = loc
            }
            if text.wrappedValue != tv.string {
                text.wrappedValue = tv.string
            }
            recalculateHeight(tv)
            tv.scrollRangeToVisible(tv.selectedRange())
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let loc = tv.selectedRange().location
            if cursorUTF16.wrappedValue != loc {
                DispatchQueue.main.async { [weak self] in
                    self?.cursorUTF16.wrappedValue = loc
                }
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() { return false }

            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
                if flags.contains(.shift) || flags.contains(.option) || flags.contains(.control) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                onReturn()
                return true

            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                return false

            case #selector(NSResponder.moveUp(_:)):
                return onArrow(-1)

            case #selector(NSResponder.moveDown(_:)):
                return onArrow(1)

            case #selector(NSResponder.insertTab(_:)):
                return onTab()

            case #selector(NSResponder.cancelOperation(_:)):
                return onEscape()

            case #selector(NSResponder.deleteBackward(_:)):
                let range = textView.selectedRange()
                if range.location == 0 && range.length == 0 {
                    return onBackspaceAtStart()
                }
                return false

            default:
                return false
            }
        }

        func recalculateHeight(_ tv: NSTextView) {
            guard let layoutManager = tv.layoutManager,
                  let textContainer = tv.textContainer
            else { return }
            let font = tv.font ?? NSFont.systemFont(ofSize: YYUI.s(12.5))
            let lineHeight = ceil(font.ascender - font.descender + font.leading)
            let insetY = tv.textContainerInset.height
            let minH = lineHeight + insetY * 2
            let maxH = lineHeight * 5 + insetY * 2

            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            let extra = layoutManager.extraLineFragmentRect
            let contentH = max(used.maxY, extra.maxY)
            let clamped = min(max(ceil(contentH + insetY * 2), minH), maxH)

            guard abs(clamped - lastReportedHeight) > 0.5 else { return }
            lastReportedHeight = clamped
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if abs(self.height.wrappedValue - clamped) > 0.5 {
                    self.height.wrappedValue = clamped
                }
            }
        }
    }
}

final class CompanionComposerScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    private var lastWidth: CGFloat = 0

    override func layout() {
        super.layout()
        let targetWidth = contentSize.width
        if let tv = documentView as? NSTextView, targetWidth > 0, abs(tv.frame.width - targetWidth) > 0.5 {
            tv.frame.size.width = targetWidth
            tv.textContainer?.containerSize.width = targetWidth
        }
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            onLayout?()
        }
    }
}

private final class CompanionNSTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?
    var onCommandReturn: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(),
           event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        {
            onCommandReturn?()
            return
        }
        super.keyDown(with: event)
    }
}

#endif

// MARK: - 只听

/// Thin-line headphones (`42×42` prototype `headsetLg`: `M11 27v-7.4a10 10 0 0 1 20 0V27` +
/// `M8 22.5h5v9H8z` + `M29 22.5h5v9h-5z`) shared across book, audiobook, and podcast listen-only covers.
nonisolated struct ListenOnlyHeadsetIcon: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        var p = Path()
        let k = min(rect.width, rect.height) / 42
        let ox = (rect.width - 42 * k) / 2
        let oy = (rect.height - 42 * k) / 2
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * k, y: oy + y * k) }
        p.move(to: pt(11, 27))
        p.addLine(to: pt(11, 19.6))
        p.addArc(center: pt(21, 19.6), radius: 10 * k, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: pt(31, 27))
        p.addRect(CGRect(x: ox + 8 * k, y: oy + 22.5 * k, width: 5 * k, height: 9 * k))
        p.addRect(CGRect(x: ox + 29 * k, y: oy + 22.5 * k, width: 5 * k, height: 9 * k))
        return p
    }
}

/// Shared minimalist listen-only cover: thin-line headset, bold serif title, quiet subtitle, and
/// raised 「显示原文」 button. Tapping empty paper crossfades to depth-of-field 3-line lyrics.
struct ListenOnlyCoverStage: View {
    let paper: YYPaper
    let title: String
    let lines: (prev: String?, current: String?, next: String?)
    var emptyHint: String = String(localized: "轻按下方播放开始听书")
    var onBeforeToggleLyrics: (() -> Bool)? = nil
    var onSeekPrev: (() -> Void)? = nil
    var onSeekNext: (() -> Void)? = nil
    let onShowText: () -> Void
    @State private var showLyrics = false

    var body: some View {
        let scale = TextScale.shared.factor

        ZStack {
            paper.bg.ignoresSafeArea()

            // Default serene prototype composition: headsetLg + bold Songti title + subtitle + 显示原文
            VStack(spacing: 14) {
                ListenOnlyHeadsetIcon()
                    .stroke(
                        paper.ink2,
                        style: StrokeStyle(lineWidth: 1.6 * scale, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: 42 * scale, height: 42 * scale)
                    .accessibilityHidden(true)
                Text(title)
                    .font(YYUI.serif(17, .bold))
                    .tracking(17 * 0.04 * scale)
                    .foregroundStyle(paper.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Text("纯听模式 · 已隐藏正文")
                    .font(.yy(size: 12))
                    .foregroundStyle(paper.ink2)
                Button("显示原文", action: onShowText)
                    .buttonStyle(YYButtonStyle(kind: .raised, size: .small, height: 32 / YYUI.k))
                    .accessibilityIdentifier("yy.listenOnly.showText")
                    .padding(.top, 6)
            }
            .padding(.vertical, 24)
            .opacity(showLyrics ? 0 : 1)
            .scaleEffect(showLyrics && !YYMotion.reduce ? 0.965 : 1)
            .blur(radius: showLyrics && !YYMotion.reduce ? 4 : 0)
            .allowsHitTesting(!showLyrics)

            // Tap-to-reveal depth-of-field 3-line literary lyrics
            VStack(spacing: 18) {
                if !title.isEmpty {
                    Text(title)
                        .font(.yy(size: 11))
                        .tracking(1.4)
                        .foregroundStyle(paper.ink2.opacity(0.65))
                        .lineLimit(1)
                }
                if let prev = lines.prev, !prev.isEmpty {
                    adjacentLine(prev, action: onSeekPrev)
                }
                Text(lines.current ?? emptyHint)
                    .font(YYUI.serif(20, .medium))
                    .foregroundStyle(paper.ink)
                    .lineSpacing(7)
                    .lineLimit(4)
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                    .animation(YYMotion.standard, value: lines.current)
                if let next = lines.next, !next.isEmpty {
                    adjacentLine(next, action: onSeekNext)
                }
                Text("再点一次纸面归于留白")
                    .font(.yy(size: 11))
                    .foregroundStyle(paper.ink2.opacity(0.5))
                    .padding(.top, 4)
            }
            .frame(maxWidth: 500)
            .padding(.horizontal, 32)
            .padding(.bottom, 48)
            .opacity(showLyrics ? 1 : 0)
            .scaleEffect(showLyrics || YYMotion.reduce ? 1 : 0.965)
            .blur(radius: showLyrics || YYMotion.reduce ? 0 : 4)
            .allowsHitTesting(showLyrics)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let onBeforeToggleLyrics, !onBeforeToggleLyrics() {
                return
            }
            withAnimation(YYMotion.reduce ? .easeOut(duration: 0.16) : .spring(duration: 0.34, bounce: 0)) {
                showLyrics.toggle()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.yyButtonOnPaper, paper.id == "sage")
    }

    @ViewBuilder
    private func adjacentLine(_ text: String, action: (() -> Void)?) -> some View {
        let label = Text(text)
            .font(YYUI.serif(14.5))
            .foregroundStyle(paper.ink2.opacity(0.38))
            .blur(radius: YYMotion.reduce ? 0 : 0.8)
            .lineLimit(2)
            .multilineTextAlignment(.center)
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
        } else {
            label
        }
    }
}

/// The page covered while 只听 is on: preserves the quiet minimalist composition.
/// Tapping the empty paper softly crossfades to depth-of-field 3-line lyrics (tap again to return
/// to stillness).
struct ListenOnlyCover: View {
    let model: ReaderModel

    var body: some View {
        ListenOnlyCoverStage(
            paper: model.paperTokens,
            title: model.chapterTitle ?? model.detail?.summary.title ?? "",
            lines: model.focusListeningLines(),
            onBeforeToggleLyrics: {
                if model.capsuleMode != .idle {
                    model.dismissCapsuleMode()
                    return false
                }
                return true
            },
            onShowText: { model.listenOnly = false }
        )
    }
}


#if os(macOS)
// NSPopover keeps its own material and shadow even with a clear presentation background.
// Keep the slider in place and fade only the card behind it while tracking the mouse.
struct MacSpacingCard: View {
    let model: ReaderModel
    let original: ReaderSettings
    let width: CGFloat
    let done: () -> Void
    let back: () -> Void
    @State private var focused = false
    @State private var contentHeight: CGFloat?

    var body: some View {
        ScrollView {
            SpacingPanel(model: model, original: original, transparent: $focused, done: done, back: back)
                .padding(16)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(width: width)
        .frame(maxHeight: contentHeight)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(YYColor.card)
                .ring(YYColor.line, radius: 20)
                .shadow(color: .black.opacity(model.paperTokens.isEink ? 0 : 0.14), radius: 14, y: 5)
                .opacity(focused ? 0 : 1)
                .animation(YYMotion.quick, value: focused)
        }
        .padding(.bottom, 12)
    }
}
#else
// iOS 26+ partial sheets keep their Liquid Glass frosted backdrop and rim even with
// `.presentationBackground(Color.clear)`. Present spacing adjustment in an in-window
// floating card (mirroring `MacSpacingCard`) so the card surface, grabber, and shadow
// fade completely away while dragging a slider or holding `按住对比`.
struct PhoneSpacingCard: View {
    let model: ReaderModel
    let original: ReaderSettings
    @Binding var focused: Bool
    let done: () -> Void
    let back: () -> Void
    @State private var contentHeight: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        GeometryReader { proxy in
            let maxCardHeight = max(280, proxy.size.height - proxy.safeAreaInsets.top - 92)
            let panelHeight = contentHeight > 0 ? min(contentHeight, maxCardHeight) : min(410, maxCardHeight)
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .allowsHitTesting(!focused)
                    .onTapGesture {
                        done()
                    }

                VStack(spacing: 0) {
                    // Sheet-style grabber band; swiping down dismisses without competing with sliders.
                    Capsule()
                        .fill(YYColor.t3.opacity(0.32))
                        .frame(width: 36, height: 4)
                        .padding(.top, 9)
                        .padding(.bottom, 5)
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                        .opacity(focused ? 0 : 1)
                        .animation(YYMotion.quick, value: focused)
                        .gesture(
                            DragGesture(minimumDistance: 6)
                                .onChanged { value in
                                    guard !focused else { return }
                                    dragOffset = max(0, value.translation.height)
                                }
                                .onEnded { value in
                                    guard !focused else {
                                        dragOffset = 0
                                        return
                                    }
                                    if value.translation.height > 72 || value.predictedEndTranslation.height > 140 {
                                        done()
                                    } else {
                                        withAnimation(YYMotion.quick) { dragOffset = 0 }
                                    }
                                }
                        )

                    ScrollView(.vertical) {
                        SpacingPanel(model: model, original: original, transparent: $focused, done: done, back: back)
                            .padding(.horizontal, 16)
                            .padding(.top, 2)
                            .padding(.bottom, 14)
                            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { h in
                                if h > 0, abs(contentHeight - h) > 0.5 {
                                    contentHeight = h
                                }
                            }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(.hidden)
                    .frame(height: panelHeight)
                }
                .frame(maxWidth: sizeClass == .regular ? 440 : .infinity)
                .background {
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(YYColor.card)
                        .overlay(
                            RoundedRectangle(cornerRadius: 30, style: .continuous)
                                .strokeBorder(YYColor.line, lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(model.paperTokens.isEink ? 0 : 0.14), radius: 18, y: 4)
                        .opacity(focused ? 0 : 1)
                        .animation(YYMotion.quick, value: focused)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, proxy.safeAreaInsets.bottom > 0 ? 4 : 8)
                .offset(y: dragOffset)
                .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}
#endif

// Dragging previews the page. Save the final value only, never the comparison.
private struct SpacingPanel: View {
    private var accent: Color { model.paperTokens.isEink ? YYColor.t1 : YYTint.standard.accent }
    let model: ReaderModel
    let original: ReaderSettings
    @Binding var transparent: Bool
    let back: () -> Void
    private let done: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ReaderSettings
    @State private var dragging: String?
    @State private var comparing = false
    @GestureState private var pressingCompare = false

    init(model: ReaderModel, original: ReaderSettings, transparent: Binding<Bool>,
         done: (() -> Void)? = nil, back: @escaping () -> Void) {
        self.model = model
        self.original = original
        self._transparent = transparent
        self.done = done
        self.back = back
        self._draft = State(initialValue: original)
    }

    private var edges: ReaderInsets {
        draft.insets ?? ReaderInsets(left: nil, right: nil, top: 22, bottom: 22, splitSides: false, splitVertical: false)
    }
    private var pitch: Double { max(1, Double(model.pager.bounds.width)) / Double(max(1, model.activeColumns)) }
    private var limit: Double { max(7, floor((pitch - 196) / 2)) }
    private var automatic: Double { Double(model.activeSideMargin) }
    private var left: Double { min(limit, edges.left ?? automatic) }
    private var right: Double { edges.splitSides ? min(limit, edges.right ?? automatic) : left }
    private var chars: Int { max(1, Int((pitch - left - right) / max(1, draft.fontSize))) }

    private func save() {
        let value = draft
        model.update {
            $0.lineHeight = value.lineHeight
            $0.paragraphSpacing = value.paragraphSpacing
            $0.bodyWidth = value.bodyWidth
            $0.insets = value.insets
        }
    }

    private func updateEdges(_ change: (inout ReaderInsets) -> Void) {
        var next = edges
        change(&next)
        draft.insets = next
    }

    private func visibility(_ key: String = "") -> Double {
        comparing || (dragging != nil && dragging != key) ? 0 : 1
    }

    private func adjust(_ key: String, _ title: LocalizedStringKey, _ value: Double, _ range: ClosedRange<Double>,
                        _ step: Double = 1, _ set: @escaping (Double) -> Void) -> some View {
        let binding = Binding<Double>(get: { value }, set: { raw in
            guard raw.isFinite else { return }
            set(min(range.upperBound, max(range.lowerBound, (raw / step).rounded() * step)))
        })
        let active = dragging == key
        return HStack(spacing: 5) {
            Text(title).lineLimit(1).minimumScaleFactor(0.75).frame(width: 44, alignment: .leading)
            Button { binding.wrappedValue -= step } label: {
                Image(systemName: "minus").foregroundStyle(YYColor.t2).frame(width: 24, height: 38).contentShape(.rect)
            }
            .disabled(value <= range.lowerBound).accessibilityLabel(Text("减少") + Text(title))
            SpacingSlider(value: binding, range: range, step: step, title: title, accent: accent) { on in
                dragging = on ? key : nil
                transparent = on || comparing
                if on {
                    model.previewSpacing(draft, guide: key)
                } else {
                    save()
                    model.previewSpacing(model.settings)
                }
            }
            Button { binding.wrappedValue += step } label: {
                Image(systemName: "plus").foregroundStyle(YYColor.t2).frame(width: 24, height: 38).contentShape(.rect)
            }
            .disabled(value >= range.upperBound).accessibilityLabel(Text("增加") + Text(title))
            TextField(title, value: binding, format: .number.precision(.fractionLength(0...2)).grouping(.never))
                .textFieldStyle(.plain).multilineTextAlignment(.center)
                .font(.yy(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundStyle(YYColor.t1)
                .frame(width: 42, height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 8).fill(YYColor.card)
                        .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
                }
        }
        .padding(.leading, 11).padding(.trailing, 7).frame(height: 43)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(active ? YYColor.card : YYColor.inset)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(YYColor.line.opacity(active ? 1 : 0), lineWidth: 0.5))
                .shadow(color: .black.opacity(active && !model.paperTokens.isEink ? 0.15 : 0), radius: 7, y: 2)
        }
        .opacity(visibility(key))
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Button(action: back) {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left").font(.yy(size: 11))
                        Text("排版")
                    }.frame(minHeight: 32).contentShape(.rect)
                }
                Spacer()
                Button("恢复默认") {
                    draft.lineHeight = nil
                    draft.paragraphSpacing = nil
                    draft.bodyWidth = 0.5
                    draft.insets = nil
                }
            }
            .foregroundStyle(YYColor.t2).font(.yy(size: 12.5, weight: .medium))
            .overlay { Text("间距微调").font(.yy(size: 14, weight: .semibold)).foregroundStyle(YYColor.t1) }
            .padding(.bottom, 4).opacity(visibility())
            adjust("line", "行距", draft.lineHeight ?? model.paperTokens.text.lineHeight, 1.3...2.6, 0.05) { draft.lineHeight = $0 }
            adjust("gap", "段距", draft.paragraphSpacing ?? model.paperTokens.text.paragraphSpacingEm, 0...2, 0.05) { draft.paragraphSpacing = $0 }
            if edges.splitSides {
                adjust("left", "左边距", left, 6...limit) { n in updateEdges { $0.left = n; $0.right = $0.right ?? right } }
                adjust("right", "右边距", right, 6...limit) { n in updateEdges { $0.right = n; $0.left = $0.left ?? left } }
            } else {
                adjust("side", "左右", left, 6...limit) { n in updateEdges { $0.left = n; $0.right = n } }
            }
            if edges.splitVertical {
                adjust("top", "上边距", edges.top, 0...96) { n in updateEdges { $0.top = n } }
                adjust("bottom", "下边距", edges.bottom, 0...96) { n in updateEdges { $0.bottom = n } }
            } else {
                adjust("both", "上下", edges.top, 0...96) { n in updateEdges { $0.top = n; $0.bottom = n } }
            }
            footer.opacity(visibility())
        }
        .font(.yy(size: 12.5)).foregroundStyle(YYColor.t1).buttonStyle(.plain)
        .animation(YYMotion.quick, value: transparent)
        .onChange(of: pressingCompare) { _, active in
            comparing = active
            transparent = active || dragging != nil
            if active {
                model.previewSpacing(original)
            } else if let dragging {
                model.previewSpacing(draft, guide: dragging)
            } else {
                model.previewSpacing(draft)
            }
        }
        .onChange(of: draft) { _, value in
            if let dragging { model.previewSpacing(value, guide: dragging) } else { save() }
        }
        .onDisappear {
            transparent = false
            if comparing || dragging != nil { model.previewSpacing(model.settings) }
        }
    }

    private func splitRow(_ title: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                #if os(macOS)
                .toggleStyle(YYMacSwitchToggleStyle(tint: accent))
                #else
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(accent)
                #endif
        }
        .frame(minHeight: 40)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            HStack {
                Text("每行约 \(chars) 字")
                Spacer()
                if edges.left == nil && draft.bodyWidth == 0.5 {
                    Label("自动左右边距", systemImage: "checkmark")
                } else {
                    Button("恢复自动边距") {
                        draft.bodyWidth = 0.5
                        updateEdges { $0.left = nil; $0.right = nil }
                    }
                }
            }.font(.yy(size: 11.5)).foregroundStyle(YYColor.t2).frame(minHeight: 34)
            YYColor.line.frame(height: 0.5)
            splitRow("分别调整左右边距", isOn: Binding(get: { edges.splitSides }, set: { split in
                updateEdges {
                    if !split && $0.left != nil {
                        $0.left = ((left + right) / 2).rounded()
                        $0.right = $0.left
                    }
                    $0.splitSides = split
                }
            }))
            YYColor.line.frame(height: 0.5)
            splitRow("分别调整上下边距", isOn: Binding(get: { edges.splitVertical }, set: { split in
                updateEdges {
                    if !split { $0.top = (($0.top + $0.bottom) / 2).rounded(); $0.bottom = $0.top }
                    $0.splitVertical = split
                }
            }))
            YYColor.line.frame(height: 0.5)
            HStack {
                Button("撤销本次") { draft = original }.disabled(draft == original)
                Spacer()
                Button("完成") {
                    save()
                    if let done { done() } else { dismiss() }
                }
                .font(.yy(size: 12.5, weight: .semibold))
                .foregroundStyle(YYColor.t1)
            }
            .frame(minHeight: 40)
            .overlay {
                Label("按住对比", systemImage: "rectangle.split.2x1")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 38)
                    .contentShape(.rect)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0)
                            .updating($pressingCompare) { _, state, _ in
                                state = true
                            }
                    )
            }
            .font(.yy(size: 12.5, weight: .medium)).foregroundStyle(YYColor.t2)
        }
    }
}

private struct SpacingSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let title: LocalizedStringKey
    let accent: Color
    let editing: (Bool) -> Void
    #if os(macOS)
    @State private var tracking = false
    #endif

    private var nativeSlider: some View {
        Slider(value: $value, in: range, step: step, onEditingChanged: editing)
            .accessibilityLabel(Text(title))
            .tint(accent)
    }

    var body: some View {
        #if os(macOS)
        GeometryReader { proxy in
            let radius: CGFloat = 8.5
            let travel = max(1, proxy.size.width - 2 * radius)
            let span = range.upperBound - range.lowerBound
            let x = travel * min(1, max(0, (value - range.lowerBound) / span))
            ZStack(alignment: .leading) {
                Capsule().fill(YYColor.t2.opacity(0.22)).frame(height: 5)
                Capsule().fill(accent).frame(width: x + radius, height: 5)
                Circle().fill(.white)
                    .frame(width: radius * 2, height: radius * 2)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                if !tracking {
                    tracking = true
                    editing(true)
                }
                let fraction = min(1, max(0, (drag.location.x - radius) / travel))
                value = range.lowerBound + fraction * span
            }.onEnded { _ in
                tracking = false
                editing(false)
            })
        }
        .frame(height: 34)
        .focusable(true, interactions: .activate)
        .onKeyPress(.leftArrow) { value -= step; return .handled }
        .onKeyPress(.rightArrow) { value += step; return .handled }
        .accessibilityRepresentation { nativeSlider }
        #else
        nativeSlider
        #endif
    }
}
