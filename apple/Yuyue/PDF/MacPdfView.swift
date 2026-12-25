#if os(macOS)
import PDFKit
import QuartzCore
import SwiftUI
import YuyueCore

/// The PDF's window: the pages as printed on a quiet grey, the tools in the toolbar as in a
/// book's window — 目录, 笔记 and 书内搜索 open at the side, 显示 picks 连续滚动 / 左右翻页 / 双页翻页 and
/// 夜间. Selected text is marked up from the right-click menu, or with 1–4 as in a book; the
/// capsule at the bottom reads the pages aloud, the sentence being read lit up.
struct MacPdfView: View {
    @Bindable var model: PdfModel
    @Environment(\.openWindow) private var openWindow
    @State private var panel: Panel?
    @State private var showShown = false
    @State private var listenShown = false
    @State private var voicePickerShown = false
    @State private var hoverEdgeLeft = false
    @State private var hoverEdgeRight = false
    @State private var hoverPin = false
    @State private var hoverStop = false
    @AppStorage(MacReaderCapsulePrefs.pinnedKey) private var capsulePinned = false
    @AppStorage(MacPdfCapsulePrefs.hiddenKey) private var capsuleHidden = false
    @State private var peek = false
    @State private var bottomEdgeHovered = false
    @State private var capsuleHovered = false
    @State private var enterPeekTask: Task<Void, Never>?
    @State private var unpeekTask: Task<Void, Never>?
    @State private var briefPeekTask: Task<Void, Never>?
    @State private var windowWidth: CGFloat = 1040
    @AppStorage("reader.panelWidth") private var panelWidth = 320.0
    @FocusState private var searchFocused: Bool
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    @AppStorage(LiquidGlass.key) private var liquidChosen = false
    private var liquid: Bool { liquidChosen && LiquidGlass.supported }

    private var barAway: Bool {
        MacPdfCapsulePrefs.shouldHide(
            hidden: capsuleHidden,
            pinned: capsulePinned,
            peeking: peek,
            listenPopoverOpen: listenShown
        )
    }

    enum Panel { case toc, notes, search }

    var body: some View {
        let maxPanel = max(272.0, min(540.0, Double(windowWidth) * 0.50))
        let sideWidth = min(max(panelWidth, 272.0), maxPanel)
        HStack(spacing: 0) {
            PdfPages(model: model, accent: tint.accent)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) {
                    VStack(spacing: 8) {
                        if let toast = model.toast {
                            UndoToast(toast: toast) { model.undoToast() }
                                .transition(UndoToast.transition)
                                .id(toast.id)
                        }
                        if let e = model.elsewhere {
                            ElsewhereCard(elsewhere: e, tint: tint, stay: { model.elsewhere = nil }, jump: { model.jumpElsewhere() })
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .padding(.top, 10)
                    .animation(YYMotion.standard, value: model.elsewhere != nil)
                }
                .yyToastMotion(value: model.toast?.id)
                .overlay(alignment: .leading) {
                    if model.layout.isPaged && model.canTurnPrevious {
                        edgeTurnButton(forward: false, hovered: $hoverEdgeLeft)
                    }
                }
                .overlay(alignment: .trailing) {
                    if model.layout.isPaged && model.canTurnNext {
                        edgeTurnButton(forward: true, hovered: $hoverEdgeRight)
                    }
                }
                .overlay(alignment: .bottom) {
                    if !barAway {
                        capsule
                            .padding(.bottom, 18)
                            .onHover { over in
                                capsuleHovered = over
                                syncCapsuleHoverState()
                            }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(YYMotion.layout, value: barAway)
                .overlay(alignment: .bottom) {
                    if !capsuleHidden {
                        MacPdfBottomHoverSensor { inside in
                            if bottomEdgeHovered != inside {
                                bottomEdgeHovered = inside
                                syncCapsuleHoverState()
                            }
                        }
                        .frame(height: 88)
                    }
                }
                .background {
                    // Keep sentence/page stepping shortcuts active even while the bottom capsule is hidden.
                    HStack(spacing: 0) {
                        Button("") { step(forward: false) }.keyboardShortcut("[", modifiers: .command)
                        Button("") { step(forward: true) }.keyboardShortcut("]", modifiers: .command)
                    }
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .onChange(of: model.isPlaying) { _, playing in
                    if playing, !capsuleHidden { triggerBriefCapsulePeek(seconds: 2.2) }
                }
                .onChange(of: listenShown) { _, shown in
                    if !shown { syncCapsuleHoverState() }
                }
                .onChange(of: capsulePinned) { _, pinned in
                    if pinned { cancelCapsuleHoverTasks() } else { syncCapsuleHoverState() }
                }
                .onChange(of: capsuleHidden) { _, hidden in
                    if hidden {
                        cancelCapsuleHoverTasks()
                        peek = false
                        bottomEdgeHovered = false
                        capsuleHovered = false
                        listenShown = false
                    }
                }
                .onDisappear {
                    cancelCapsuleHoverTasks()
                }
            if let panel {
                YYResizeHandle(width: $panelWidth, minWidth: 272, maxWidth: maxPanel, defaultWidth: 320, chrome: .floatingCard)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
                side(panel)
                    .frame(width: sideWidth)
                    .padding(.trailing, 14)
                    .padding(.bottom, 14)
                    .padding(.top, 6)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .background((model.night ? Color(white: 0.13) : PdfDesk.color).ignoresSafeArea())
        .preferredColorScheme(model.night ? .dark : nil)
        .tint(tint.accent)
        .toolbar { toolbar }
        .yyHideWindowToolbarChrome()
        // As in the reading window.
        .trafficLights(CGPoint(x: 24, y: 29))
        .navigationTitle(model.title)
        .onAppear {
            #if DEBUG
            // `-debugPdfPage 3` · `-debugPdfPanel toc|search` · `-debugPdfQuery 词`.
            let d = UserDefaults.standard
            if d.object(forKey: "debugPdfPage") != nil { model.go(to: d.integer(forKey: "debugPdfPage")) }
            if d.string(forKey: "debugPdfPanel") == "toc" { panel = .toc }
            if let q = d.string(forKey: "debugPdfQuery") { panel = .search; model.query = q; model.search() }
            // `-debugPdfLayout double` · `-debugPdfNight 1` · `-debugPdfShow 1` opens 显示.
            if let l = d.string(forKey: "debugPdfLayout").flatMap(PdfModel.Layout.init) { model.layout = l }
            if d.object(forKey: "debugPdfNight") != nil { model.night = d.bool(forKey: "debugPdfNight") }
            if d.bool(forKey: "debugPdfShow") { showShown = true }
            // `-debugPdfMarks 1` · `-debugPdfNotes 1` opens 笔记.
            if d.bool(forKey: "debugPdfMarks") { model.debugMarks() }
            if d.bool(forKey: "debugPdfNotes") { panel = .notes }
            if d.bool(forKey: "debugPdfVoice") {
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    model.debugVoice()
                    peek = true
                }
            }
            if d.bool(forKey: "debugPdfMenu") {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    NotificationCenter.default.post(name: .init("debugPdfMenu"), object: nil)
                }
            }
            #endif
        }
        .sheet(item: $model.writing) { mark in
            ThoughtSheet(mark: mark, subtitle: model.title) { text in
                model.setNote(text, of: mark)
                model.writing = nil
            } cancel: {
                model.writing = nil
            }
        }
        .sheet(isPresented: $voicePickerShown) {
            if let player = model.player {
                ListenCard.voicePickerSheet(player: player) {
                    voicePickerShown = false
                }
            }
        }
        .bookFailure($model.failure, opened: model.opened)
        .yyPlayerFailureNotice(model.player)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ShelfButtonToolbar(liquid: liquid, ink: YYColor.t1, glass: YYColor.glass, line: YYColor.line) {
            openWindow(id: "library")
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(model.title)
                    .font(.yy(size: 13, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Text(subtitle)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t2)
                    .monospacedDigit()
            }
            .lineLimit(1)
            .frame(minWidth: 200, maxWidth: 360)
        }
        .withoutGlass()
        ToolbarItem(placement: .primaryAction) { tools }
            .withoutGlass()
    }

    /// The tool capsule, as in a book's window.
    private var tools: some View {
        HStack(spacing: MacToolbar.toolSpacing) {
            tool(String(localized: "目录"), "list.bullet", help: String(localized: "目录"), on: panel == .toc) { panel = panel == .toc ? nil : .toc }
            tool(String(localized: "笔记"), nil, asset: "tab-notes", help: String(localized: "划线和想法"), on: panel == .notes) { panel = panel == .notes ? nil : .notes }
            tool(String(localized: "书内搜索"), "magnifyingglass", help: String(localized: "书内搜索 ⌘F"), on: panel == .search) {
                if panel == .search {
                    panel = nil
                } else {
                    panel = .search
                    Task { searchFocused = true }
                }
            }
            .keyboardShortcut("f", modifiers: .command)
            GlassToolDivider(color: YYColor.line)
            if capsuleHidden, let player = model.player, player.spot != nil {
                tool(
                    model.isPlaying ? String(localized: "暂停") : String(localized: "继续"),
                    model.isPlaying ? "pause.fill" : "play.fill",
                    help: model.isPlaying ? String(localized: "暂停朗读") : String(localized: "继续朗读"),
                    on: model.isPlaying
                ) {
                    model.togglePlay()
                }
                tool(String(localized: "停止"), "stop.fill", help: String(localized: "停止朗读"), on: false) {
                    player.stop()
                }
            }
            tool(String(localized: "显示"), "doc.text.magnifyingglass", help: String(localized: "显示方式"), on: showShown) { showShown.toggle() }
                .popover(isPresented: $showShown, arrowEdge: .bottom) {
                    ShowCard(model: model, capsuleHidden: $capsuleHidden)
                        .presentationBackground(YYColor.card)
                }
        }
        .padding(.horizontal, MacToolbar.capsulePadX)
        .frame(height: MacToolbar.capsuleHeight)
        .yyGlass(Capsule(), fill: YYColor.glass, line: YYColor.line, shadow: 0.06, radius: 7, interactive: true)
    }

    private func tool(_ title: String, _ symbol: String?, asset: String? = nil, help: String, on: Bool, action: @escaping () -> Void) -> some View {
        GlassTool(title: title, symbol: symbol, asset: asset, help: help, on: on, accent: tint.accent, soft: tint.accentSoft,
                  ink: YYColor.t1, action: action)
    }

    // MARK: The reading capsule

    private var capsule: some View {
        let player = model.player
        let speaking = player?.spot != nil
        return HStack(spacing: 4) {
            Button { listenShown.toggle() } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(capsuleTitle)
                        .font(.yy(size: 12, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(speaking ? String(localized: "这一页还剩 \(model.minutesLeftOnPage) 分钟 · \(rateText)×") : String(localized: "点播放从这一页读起"))
                        .font(.yy(size: 10))
                        .foregroundStyle(YYColor.t2)
                }
                .monospacedDigit()
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(listenShown ? YYColor.line.opacity(0.8) : .clear, in: .rect(cornerRadius: 12))
                .contentShape(.rect)
            }
            .help("听：声音、速度、睡眠定时")
            .popover(isPresented: $listenShown, arrowEdge: .top) {
                ListenCard(
                    player: player,
                    rate: $model.rate,
                    minutesLeft: model.minutesLeftOnPage,
                    unit: String(localized: "页"),
                    openVoicePicker: {
                        listenShown = false
                        voicePickerShown = true
                    }
                )
                .presentationBackground(YYColor.card)
            }
            Button { step(forward: false) } label: {
                Image(systemName: "chevron.left").font(.yy(size: 13, weight: .semibold)).frame(width: 30, height: 36)
            }
            .help(speaking ? String(localized: "上一句 ⌘[") : String(localized: "上一页"))
            .accessibilityLabel(speaking ? Text("上一句") : Text("上一页"))
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    // ▶ and ❚❚ turn into each other.
                    .contentTransition(.symbolEffect(.replace))
                    .animation(YYMotion.quick, value: model.isPlaying)
                    .font(.yy(size: 14, weight: .semibold))
                    .foregroundStyle(YYColor.card)
                    .frame(width: 36, height: 36)
                    .background(YYColor.t1, in: .circle)
            }
            .help(model.isPlaying ? String(localized: "暂停") : String(localized: "朗读这一页"))
            .accessibilityLabel(model.isPlaying ? Text("暂停") : Text("朗读这一页"))
            .disabled(player == nil)
            Button { step(forward: true) } label: {
                Image(systemName: "chevron.right").font(.yy(size: 13, weight: .semibold)).frame(width: 30, height: 36)
            }
            .help(speaking ? String(localized: "下一句 ⌘]") : String(localized: "下一页"))
            .accessibilityLabel(speaking ? Text("下一句") : Text("下一页"))
            if speaking, let player {
                capsuleStopButton(player: player)
            }
            capsulePinButton
        }
        .buttonStyle(.plain)
        .foregroundStyle(YYColor.t1)
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(width: speaking ? 368 : 336)
        .animation(YYMotion.standard, value: speaking)
        .yyGlass(Capsule(), fill: .clear, line: YYColor.line, shadow: model.night ? 0.4 : 0.1)
        .colorScheme(model.night ? .dark : .light)
        .accessibilityIdentifier("yy.pdf.capsule")
        .contextMenu {
            if speaking, let player {
                Button(String(localized: "停止朗读"), systemImage: "stop.fill") {
                    stopPlayback(player)
                }
            }
            Button(
                capsulePinned ? String(localized: "移开自动隐藏") : String(localized: "锁定常驻"),
                systemImage: capsulePinned ? "pin.slash" : "pin"
            ) {
                capsulePinned.toggle()
            }
            Divider()
            Button(String(localized: "隐藏底部朗读条"), systemImage: "eye.slash") {
                capsuleHidden = true
            }
        }
    }

    private func stopPlayback(_ player: Player) {
        player.stop()
        if !capsulePinned, !listenShown {
            cancelCapsuleHoverTasks()
            peek = false
            bottomEdgeHovered = false
            capsuleHovered = false
        }
    }

    private func capsuleStopButton(player: Player) -> some View {
        Button {
            stopPlayback(player)
        } label: {
            Image(systemName: "xmark")
                .font(.yy(size: 11, weight: .semibold))
                .foregroundStyle(hoverStop ? YYColor.t1 : YYColor.t2)
                .frame(width: 26, height: 26)
                .background(hoverStop ? YYColor.t1.opacity(model.night ? 0.12 : 0.07) : .clear, in: .circle)
                .frame(width: 28, height: 36)
                .contentShape(.rect)
        }
        .onHover { hoverStop = $0 }
        .animation(YYMotion.quick, value: hoverStop)
        .help(String(localized: "停止朗读"))
        .accessibilityLabel(Text("停止朗读"))
        .accessibilityIdentifier("yy.pdf.capsule.stop")
    }

    private var capsulePinButton: some View {
        let pinFill: Color = if capsulePinned {
            tint.accentSoft
        } else if hoverPin {
            YYColor.t1.opacity(model.night ? 0.12 : 0.07)
        } else {
            .clear
        }
        return Button {
            capsulePinned.toggle()
        } label: {
            Image(systemName: capsulePinned ? "pin.fill" : "pin")
                .font(.yy(size: 11.5, weight: .semibold))
                .foregroundStyle(capsulePinned ? tint.accent : (hoverPin ? YYColor.t1 : YYColor.t2))
                .rotationEffect(.degrees(capsulePinned ? 0 : 35))
                .frame(width: 28, height: 28)
                .background(pinFill, in: .circle)
                .frame(width: 30, height: 36)
                .contentShape(.rect)
        }
        .onHover { hoverPin = $0 }
        .animation(YYMotion.quick, value: capsulePinned)
        .animation(YYMotion.quick, value: hoverPin)
        .help(capsulePinned ? String(localized: "取消锁定：移开鼠标自动隐藏") : String(localized: "锁定胶囊：常驻显示"))
        .accessibilityLabel(capsulePinned ? Text("取消锁定胶囊") : Text("锁定底部胶囊"))
        .accessibilityIdentifier("yy.pdf.capsule.pin")
    }

    private func cancelCapsuleHoverTasks() {
        enterPeekTask?.cancel()
        enterPeekTask = nil
        unpeekTask?.cancel()
        unpeekTask = nil
        briefPeekTask?.cancel()
        briefPeekTask = nil
    }

    private func triggerBriefCapsulePeek(seconds: Double) {
        guard !capsulePinned, !capsuleHidden else { return }
        enterPeekTask?.cancel()
        enterPeekTask = nil
        unpeekTask?.cancel()
        unpeekTask = nil
        peek = true
        briefPeekTask?.cancel()
        briefPeekTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            briefPeekTask = nil
            syncCapsuleHoverState()
        }
    }

    private func syncCapsuleHoverState() {
        guard !capsulePinned, !capsuleHidden else {
            cancelCapsuleHoverTasks()
            return
        }
        let hovering = bottomEdgeHovered || capsuleHovered
        if hovering || listenShown {
            unpeekTask?.cancel()
            unpeekTask = nil
            if peek || capsuleHovered || listenShown {
                enterPeekTask?.cancel()
                enterPeekTask = nil
                if !peek { peek = true }
            } else if enterPeekTask == nil {
                enterPeekTask = Task {
                    try? await Task.sleep(for: .milliseconds(65))
                    guard !Task.isCancelled else { return }
                    enterPeekTask = nil
                    if bottomEdgeHovered || capsuleHovered { peek = true }
                }
            }
            return
        }
        enterPeekTask?.cancel()
        enterPeekTask = nil
        if briefPeekTask != nil { return }
        guard peek, unpeekTask == nil else { return }
        unpeekTask = Task {
            try? await Task.sleep(for: .milliseconds(480))
            guard !Task.isCancelled else { return }
            unpeekTask = nil
            if !(bottomEdgeHovered || capsuleHovered || listenShown || briefPeekTask != nil) {
                peek = false
            }
        }
    }

    private var capsuleTitle: String {
        if let r = model.reading { return String(localized: "第 \(model.label(of: r.page)) 页 · 第 \(r.sentence + 1) / \(r.count) 句") }
        return String(localized: "第 \(model.label(of: model.page)) / \(model.pageCount) 页")
    }

    private var rateText: String {
        model.rate.formatted(.number.precision(.fractionLength(1)))
    }

    private func step(forward: Bool) {
        if let player = model.player, player.spot != nil {
            player.skip(forward: forward)
        } else if model.turn(forward: forward) {
            PageTurnSound.shared.play()
        }
    }

    private func edgeTurnButton(forward: Bool, hovered: Binding<Bool>) -> some View {
        Button { step(forward: forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.yy(size: 14, weight: .semibold))
                .foregroundStyle(YYColor.t1)
                .frame(width: 34, height: 34)
                .yyGlass(Circle(), fill: YYColor.glass, line: YYColor.line, shadow: model.night ? 0.35 : 0.1)
                .opacity(hovered.wrappedValue ? 0.94 : 0)
                .frame(width: 52, height: 140)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered.wrappedValue = $0 }
        .animation(YYMotion.quick, value: hovered.wrappedValue)
        .help(forward ? String(localized: "下一页 →") : String(localized: "上一页 ←"))
        .accessibilityLabel(forward ? Text("下一页") : Text("上一页"))
        .padding(forward ? .trailing : .leading, 6)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let author = model.author { parts.append(author) }
        if let chapter = model.chapter, model.chapters.count > 1 { parts.append(chapter.title) }
        if model.pageCount > 0 { parts.append(String(localized: "第 \(model.label(of: model.page)) / \(model.pageCount) 页")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func side(_ which: Panel) -> some View {
        Group {
            switch which {
            case .toc: PdfToc(model: model)
            case .notes: PdfNotes(model: model)
            case .search: PdfSearch(model: model, focused: $searchFocused) { panel = nil }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .yyFloatCard(.rect(cornerRadius: YYRadius.card), shadow: model.night ? YYShadow.floatDark : YYShadow.floatLight)
    }
}

/// 显示: how the pages lie, and 夜间.
private struct ShowCard: View {
    @Bindable var model: PdfModel
    @Binding var capsuleHidden: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("显示").font(.yy(size: 13, weight: .bold)).foregroundStyle(YYColor.t1)
            HStack(spacing: 8) {
                ForEach(PdfModel.Layout.allCases, id: \.self) { l in
                    Button { model.layout = l } label: {
                        VStack(spacing: 6) {
                            Image(systemName: l.symbol).font(.yy(size: 17))
                            Text(l.name).font(.yy(size: 11))
                        }
                        .foregroundStyle(model.layout == l ? YYColor.t1 : YYColor.t2)
                        .frame(width: 76, height: 58)
                        .background(model.layout == l ? YYColor.inset : .clear, in: .rect(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(model.layout == l ? YYColor.t1.opacity(0.6) : YYColor.line, lineWidth: model.layout == l ? 1.2 : 0.75))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            Picker("页面缩放", selection: $model.fit) {
                ForEach(PdfFit.allCases, id: \.self) { fit in Text(fit.name).tag(fit) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            SettingsCard {
                SettingsRow(String(localized: "自动切白边"), detail: String(localized: "裁去页边空白，放大正文")) { SettingsSwitch(isOn: $model.cropMargins) }
                SettingsRow(String(localized: "夜间"), detail: String(localized: "白纸变黑，字变浅")) { SettingsSwitch(isOn: $model.night) }
                SettingsRow(String(localized: "底部朗读条"), detail: String(localized: "移至底边唤出，关闭后不再浮现")) {
                    SettingsSwitch(isOn: Binding(get: { !capsuleHidden }, set: { capsuleHidden = !$0 }))
                }
            }
        }
        .padding(16)
        .frame(width: 276)
    }
}

/// 目录: the PDF's own bookmarks; without them, nothing to pretend.
private struct PdfToc: View {
    let model: PdfModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("目录").font(.yy(size: 14, weight: .bold)).foregroundStyle(YYColor.t1)
                Spacer()
                Text("\(model.pageCount) 页").font(.yy(size: 11)).foregroundStyle(YYColor.t3).monospacedDigit()
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            if model.chapters.isEmpty {
                VStack(spacing: 6) {
                    Text("这个 PDF 没有目录").font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t2)
                    Text("可以用书内搜索找内容").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                }
                .frame(maxWidth: .infinity).padding(.top, 60)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(model.chapters) { c in
                                row(c, current: c.id == model.chapter?.id)
                            }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 10)
                    }
                    .onAppear { if let id = model.chapter?.id { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }

    private func row(_ c: PdfModel.Chapter, current: Bool) -> some View {
        Button { model.go(to: c.page) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(c.title)
                    .font(.yy(size: c.depth == 0 ? 13 : 12.5, weight: current ? .semibold : (c.depth == 0 ? .medium : .regular)))
                    .foregroundStyle(current ? YYColor.t1 : (c.depth == 0 ? YYColor.t1 : YYColor.t2))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text(model.label(of: c.page)).font(.yy(size: 11)).foregroundStyle(YYColor.t3).monospacedDigit()
            }
            .padding(.leading, 10 + CGFloat(c.depth) * 14).padding(.trailing, 10).padding(.vertical, 7)
            .background(current ? YYColor.inset : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(c.id)
    }
}

/// 笔记: the PDF's highlights and thoughts, page by page.
private struct PdfNotes: View {
    let model: PdfModel
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("笔记").font(.yy(size: 14, weight: .bold)).foregroundStyle(YYColor.t1)
                Spacer()
                if !model.marks.isEmpty {
                    Text("\(model.marks.count) 条划线").font(.yy(size: 11)).foregroundStyle(YYColor.t3).monospacedDigit()
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
            if model.marks.isEmpty {
                VStack(spacing: 6) {
                    Text("暂无划线").font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t2)
                    Text("选中文字，按 1–4 就划上，右键还能写想法").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                }
                .frame(maxWidth: .infinity).padding(.top, 60)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(model.marks.enumerated()), id: \.element.id) { i, mark in
                                if i > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                                item(mark).id(mark.id)
                            }
                        }
                        .padding(.horizontal, 12).padding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                    .onAppear {
                        if let here = model.marks.first(where: { Int($0.start.sentence) >= model.page }) { proxy.scrollTo(here.id, anchor: .center) }
                    }
                }
            }
        }
    }

    private func item(_ mark: Mark) -> some View {
        let here = Int(mark.start.sentence) == model.page
        return Button { model.go(to: mark) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(here ? String(localized: "第 \(model.label(of: Int(mark.start.sentence))) 页 · 这一页") : String(localized: "第 \(model.label(of: Int(mark.start.sentence))) 页"))
                    .font(.yy(size: 10.5, weight: here ? .semibold : .regular))
                    .foregroundStyle(here ? tint.accent : YYColor.t3)
                MarkText(mark: mark)
                    .font(YYUI.serif(13))
                    .foregroundStyle(YYColor.t1)
                    .lineSpacing(5)
                    .multilineTextAlignment(.leading)
                if let note = mark.note {
                    Text(note)
                        .font(.custom("Kaiti SC", size: 12.5).italic())
                        .foregroundStyle(YYColor.t1.opacity(0.92))
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
                        .padding(.top, 2)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(mark.note == nil ? String(localized: "写想法…") : String(localized: "编辑想法…")) { model.writing = mark }
            Menu("更改样式") {
                ForEach(MarkStyle.colours + MarkStyle.lines, id: \.self) { style in
                    Button(style.name) { model.setStyle(style, of: mark) }
                }
            }
            Button("从此处朗读") { readFrom(mark) }
            Divider()
            Button("删除划线", role: .destructive) { model.deleteMark(mark) }
        }
    }

    private func readFrom(_ mark: Mark) {
        let p = Int(mark.start.sentence)
        let i = model.sentences(on: p).lastIndex { $0.start <= mark.start.offset } ?? 0
        model.read(from: p, sentence: i)
    }
}

/// 书内搜索: every place the words appear, with a little of what is around them.
private struct PdfSearch: View {
    @Bindable var model: PdfModel
    var focused: FocusState<Bool>.Binding
    let close: () -> Void
    @State private var picked: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                TextField("在这个 PDF 里找", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.yy(size: 13))
                    .focused(focused)
                    .onSubmit { model.search() }
                    .onKeyPress(.escape) { close(); return .handled }
                if !model.query.isEmpty {
                    Button { model.query = ""; model.search() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(YYColor.t3)
                    }
                    .accessibilityLabel(Text("清空"))
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(YYColor.inset, in: .rect(cornerRadius: 9))
            .padding(12)
            .task(id: model.query) {
                if model.query.isEmpty {
                    model.search()
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(300))
                    model.search()
                } catch {}
            }

            if model.searching {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 30)
            } else if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(model.hits.isEmpty ? String(localized: "未找到匹配内容") : model.hits.count >= 300 ? String(localized: "300 多处") : String(localized: "\(model.hits.count) 处"))
                    .font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                    .padding(.horizontal, 16).padding(.bottom, 6)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.hits) { hit in
                            Button {
                                picked = hit.id
                                model.go(to: hit.page, range: hit.range)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("第 \(model.label(of: hit.page)) 页").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                                    (Text(hit.before) + Text(hit.match).foregroundStyle(YYColor.t1).bold() + Text(hit.after))
                                        .font(.yy(size: 12.5)).foregroundStyle(YYColor.t2).lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(picked == hit.id ? YYColor.inset : .clear, in: .rect(cornerRadius: 8))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 10)
                }
            }
        }
    }
}

/// The pages themselves.
private struct PdfPages: NSViewRepresentable {
    let model: PdfModel
    let accent: Color

    final class Coordinator: NSObject {
        let model: PdfModel
        let painter = MarkPainter()
        var placed = false
        var layout: PdfModel.Layout?
        var fit: PdfFit?
        var night: Bool?
        var cropRevision = 0
        var reading: PdfModel.Reading?
        var observer: NSObjectProtocol?
        #if DEBUG
        var debugObserver: NSObjectProtocol?
        #endif

        init(model: PdfModel) { self.model = model }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    static func dismantleNSView(_ view: MarkingPDFView, coordinator: Coordinator) {
        coordinator.observer.map(NotificationCenter.default.removeObserver)
        coordinator.observer = nil
        #if DEBUG
        coordinator.debugObserver.map(NotificationCenter.default.removeObserver)
        coordinator.debugObserver = nil
        #endif
        MarkedPage.setNight(false, for: view.document)
    }

    private static var nightFilters: [CIFilter] {
        let soften = CIFilter(name: "CIColorMatrix", parameters: [
            // In linear light: paper about #1f1f21, ink about #dcd6cc.
            "inputRVector": CIVector(x: 0.70, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.66, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.58, w: 0),
            "inputBiasVector": CIVector(x: 0.013, y: 0.013, z: 0.015, w: 0),
        ])
        return [CIFilter(name: "CIColorInvert"), CIFilter(name: "CIHueAdjust", parameters: [kCIInputAngleKey: Double.pi]), soften].compactMap { $0 }
    }

    func makeNSView(context: Context) -> MarkingPDFView {
        let view = MarkingPDFView()
        view.model = model
        view.painter = context.coordinator.painter
        view.document = model.document
        view.displayDirection = .vertical
        // The pages draw their own rounded edge; a square shadow behind would show at the corners.
        view.pageShadowsEnabled = false
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        view.wantsLayer = true
        view.layerUsesCoreImageFilters = model.night
        #if DEBUG
        context.coordinator.debugObserver = NotificationCenter.default.addObserver(forName: .init("debugPdfMenu"), object: nil, queue: .main) { [weak view] _ in
            MainActor.assumeIsolated { view?.debugMenus() }
        }
        #endif
        let model = model
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { note in
            let pdfView = note.object as? PDFView
            MainActor.assumeIsolated {
                guard let pdfView, let page = pdfView.currentPage, let doc = pdfView.document else { return }
                let index = doc.index(for: page)
                model.shown(index)
            }
        }
        return view
    }

    func updateNSView(_ view: MarkingPDFView, context: Context) {
        let c = context.coordinator
        c.painter.paint(model.marks, night: model.night, in: model, view: view)
        if c.layout != model.layout || c.fit != model.fit {
            let layoutChanged = c.layout != model.layout
            let anchorPage = view.currentPage ?? model.document?.page(at: model.page)
            c.fit = model.fit
            c.layout = model.layout
            switch model.layout {
            case .scroll:
                view.displayMode = .singlePageContinuous
                view.displayDirection = .vertical
            case .single:
                view.displayMode = .singlePage
                view.displayDirection = .horizontal
            case .double:
                view.displayMode = .twoUp
                view.displayDirection = .horizontal
                view.displaysAsBook = true
            }
            view.fitted = true
            if layoutChanged, c.placed, let anchorPage {
                view.go(to: anchorPage)
            }
        }
        if c.night != model.night {
            c.night = model.night
            c.painter.refresh(view, night: model.night)
            // Turned round, the hues put back so a red stays red, then softened: the paper a deep
            // grey rather than black, the ink a warm light grey rather than white.
            // The filters take in the grey round the pages too: light here comes out dark.
            view.backgroundColor = model.night ? NSColor(white: 0.989, alpha: 1) : NSColor(PdfDesk.color)
            view.layerUsesCoreImageFilters = model.night
            view.contentFilters = model.night ? Self.nightFilters : []
        }
        if c.cropRevision != model.cropRevision {
            c.cropRevision = model.cropRevision
            let curPage = view.currentPage ?? model.document?.page(at: model.page)
            view.layoutDocumentView()
            view.fitted = true
            if let curPage { view.go(to: curPage) }
        }
        if !c.placed, let page = model.document?.page(at: model.page) {
            c.placed = true
            let startPage = model.page
            Task {
                // The first page from the very top, its margin above it showing, not tucked under the bar.
                // (Only plain NSView calls here: the scroller inside PDFView is its own class.)
                if startPage == 0, let doc = view.documentView {
                    doc.scrollToVisible(NSRect(x: doc.bounds.midX, y: doc.isFlipped ? doc.bounds.minY : doc.bounds.maxY - 1, width: 1, height: 1))
                } else {
                    view.go(to: page)
                }
            }
        }
        if c.reading != model.reading {
            c.reading = model.reading
            // The spoken portion of the sentence, lit up softly in the accent.
            if let r = model.reading, r.range.length > 0, let page = model.document?.page(at: r.page), let line = page.selection(for: r.range) {
                line.color = NSColor(accent).withAlphaComponent(0.22)
                view.highlightedSelections = [line]
            } else {
                view.highlightedSelections = nil
            }
        }
        if let target = model.target, let page = model.document?.page(at: target.page) {
            let range = target.range
            let turnDir = target.turnDirection
            let model = model
            Task {
                model.target = nil
                if let range, range.length > 0, let selection = page.selection(for: range) {
                    selection.color = .findHighlightColor
                    view.highlightedSelections = [selection]
                    view.go(to: selection)
                } else {
                    if model.reading == nil { view.highlightedSelections = nil }
                    if turnDir != 0 && model.layout.isPaged {
                        view.turnAnimated(to: page, forward: turnDir > 0)
                    } else {
                        view.go(to: page)
                    }
                }
            }
        }
    }
}

/// The pages, with 1–4 to highlight the selection, right-click marking, and horizontal paging
/// (trackpad swipe, mouse wheel, edge clicks, and keyboard) in 左右翻页 / 双页翻页 mode.
final class MarkingPDFView: PDFView {
    var model: PdfModel?
    var painter: MarkPainter?

    private var swipeAccumX: CGFloat = 0
    private var swipeFired = false
    private var lastWheelTurnAt: CFTimeInterval = 0
    private var mouseDownPoint: CGPoint?
    private var hadSelectionOnMouseDown = false
    private var handledClickOnMouseDown = false

    var fitted = true { didSet { if fitted { fitPage(model?.fit ?? .width) } } }

    override func layout() {
        super.layout()
        if fitted { fitPage(model?.fit ?? .width) }
    }

    // Zoomed by hand: the size is the reader's until the layout changes.
    override func magnify(with event: NSEvent) {
        fitted = false
        super.magnify(with: event)
    }

    override func zoomIn(_ sender: Any?) {
        fitted = false
        super.zoomIn(sender)
    }

    override func zoomOut(_ sender: Any?) {
        fitted = false
        super.zoomOut(sender)
    }

    private var scrollMetrics: (canScrollX: Bool, canScrollY: Bool, atLeft: Bool, atRight: Bool) {
        guard let docView = documentView, let scrollView = docView.enclosingScrollView else {
            return (false, false, true, true)
        }
        let docBounds = docView.bounds
        let visRect = scrollView.contentView.documentVisibleRect
        let canScrollX = docBounds.width > visRect.width + 2
        let canScrollY = docBounds.height > visRect.height + 2
        let atLeft = visRect.minX <= docBounds.minX + 2
        let atRight = visRect.maxX >= docBounds.maxX - 2
        return (canScrollX, canScrollY, atLeft, atRight)
    }

    func turnAnimated(to page: PDFPage, forward: Bool) {
        if !YYMotion.reduce, let clipView = documentView?.enclosingScrollView?.contentView {
            clipView.wantsLayer = true
            let transition = CATransition()
            transition.type = .push
            transition.subtype = forward ? .fromRight : .fromLeft
            transition.duration = 0.2
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clipView.layer?.add(transition, forKey: "pdfPageTurn")
        }
        go(to: page)
    }

    private func performManualTurn(forward: Bool) {
        guard let model, let doc = document, doc.pageCount > 0 else { return }
        let curIdx = currentPage.map(doc.index(for:)) ?? model.page
        let nextIdx = PdfPaging.stepPage(from: curIdx, forward: forward, twoUp: model.layout == .double, pageCount: doc.pageCount)
        guard nextIdx != curIdx, let nextPage = doc.page(at: nextIdx) else { return }
        turnAnimated(to: nextPage, forward: forward)
        PageTurnSound.shared.play()
    }

    override func scrollWheel(with event: NSEvent) {
        if model?.layout.isPaged == true,
           event.modifierFlags.intersection([.command, .control]).isEmpty {
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            if !event.phase.isEmpty || !event.momentumPhase.isEmpty {
                if !event.momentumPhase.isEmpty {
                    if swipeFired || (!scrollMetrics.canScrollX && abs(dx) > abs(dy)) { return }
                    super.scrollWheel(with: event)
                    return
                }
                if event.phase == .began {
                    swipeAccumX = 0
                    swipeFired = false
                } else if event.phase == .changed {
                    if abs(dx) > abs(dy) * 1.2 {
                        let m = scrollMetrics
                        let allowTurn = !m.canScrollX || (dx < 0 && m.atRight) || (dx > 0 && m.atLeft)
                        if allowTurn {
                            if !swipeFired {
                                swipeAccumX += dx
                                if abs(swipeAccumX) >= 44 {
                                    swipeFired = true
                                    performManualTurn(forward: swipeAccumX < 0)
                                }
                            }
                            if !m.canScrollX { return }
                        }
                    }
                } else if event.phase == .ended || event.phase == .cancelled {
                    swipeAccumX = 0
                    swipeFired = false
                }
                super.scrollWheel(with: event)
                return
            }

            // Stepped mouse wheel (no gesture phase).
            let m = scrollMetrics
            let now = CACurrentMediaTime()
            if abs(dx) > abs(dy), abs(dx) > 0,
               (!m.canScrollX || (dx < 0 && m.atRight) || (dx > 0 && m.atLeft)) {
                if now - lastWheelTurnAt >= 0.22 {
                    lastWheelTurnAt = now
                    performManualTurn(forward: dx < 0)
                }
                return
            }
            if abs(dy) > 0, !m.canScrollY {
                if now - lastWheelTurnAt >= 0.22 {
                    lastWheelTurnAt = now
                    performManualTurn(forward: dy < 0)
                }
                return
            }
        }
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard model?.layout.isPaged == true,
              event.clickCount == 1,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            mouseDownPoint = nil
            handledClickOnMouseDown = false
            super.mouseDown(with: event)
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        hadSelectionOnMouseDown = (chosen != nil)
        handledClickOnMouseDown = false
        super.mouseDown(with: event)
        // PDFView.mouseDown may track to mouseUp internally; handle clean edge clicks when it does.
        if let endEvent = window?.currentEvent, endEvent.type == .leftMouseUp {
            handledClickOnMouseDown = true
            let upPoint = convert(endEvent.locationInWindow, from: nil)
            handlePagedClickIfEligible(upPoint: upPoint)
            mouseDownPoint = nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if !handledClickOnMouseDown {
            let upPoint = convert(event.locationInWindow, from: nil)
            handlePagedClickIfEligible(upPoint: upPoint)
        }
        mouseDownPoint = nil
        handledClickOnMouseDown = false
    }

    private func handlePagedClickIfEligible(upPoint: CGPoint) {
        guard let model, model.layout.isPaged,
              let downPoint = mouseDownPoint,
              !hadSelectionOnMouseDown,
              chosen == nil else { return }
        guard hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y) < 5 else { return }
        if let page = page(for: upPoint, nearest: false) {
            let pagePt = convert(upPoint, to: page)
            if painter?.mark(at: pagePt, on: page) != nil { return }
            if let ann = page.annotation(at: pagePt),
               ann.action != nil || ann.url != nil || ann.destination != nil {
                return
            }
        }
        switch PdfPaging.desktopTapAction(x: upPoint.x, width: bounds.width, swapHorizontal: PageTurnPrefs.tapSwap) {
        case .prev: performManualTurn(forward: false)
        case .next: performManualTurn(forward: true)
        case .menu: break
        }
    }

    override func keyDown(with event: NSEvent) {
        let keys = event.charactersIgnoringModifiers ?? ""
        if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           let n = Int(keys), (1...4).contains(n), let selection = chosen, let model {
            model.mark(selection, style: MarkStyle.colours[n - 1])
            clearSelection()
            return
        }
        if model?.layout.isPaged == true {
            let store = ShortcutStore.shared
            if store.matches(event, actionID: "prev_page") {
                performManualTurn(forward: false)
                return
            }
            if store.matches(event, actionID: "next_page") {
                performManualTurn(forward: true)
                return
            }
            if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                switch event.keyCode {
                case 116: // Page Up
                    performManualTurn(forward: false)
                    return
                case 121: // Page Down
                    performManualTurn(forward: true)
                    return
                case 126 where !scrollMetrics.canScrollY: // Up arrow when page fits vertically
                    performManualTurn(forward: false)
                    return
                case 125 where !scrollMetrics.canScrollY: // Down arrow when page fits vertically
                    performManualTurn(forward: true)
                    return
                default:
                    break
                }
            }
        }
        super.keyDown(with: event)
    }

    /// The selection, when there are words in it.
    private var chosen: PDFSelection? {
        guard let s = currentSelection, let text = s.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let standard = super.menu(for: event)
        guard let model else { return standard }
        let point = convert(event.locationInWindow, from: nil)
        var items: [NSMenuItem] = []
        if let page = page(for: point, nearest: false),
           let id = painter?.mark(at: convert(point, to: page), on: page),
           let mark = model.marks.first(where: { $0.id == id }) {
            items = markItems(mark, model)
        } else if let selection = chosen {
            items = selectionItems(selection, model)
        }
        guard !items.isEmpty else { return standard }
        let menu = NSMenu()
        items.forEach(menu.addItem)
        let rest = standard?.items ?? []
        if !rest.isEmpty {
            menu.addItem(.separator())
            for item in rest {
                standard?.removeItem(item)
                menu.addItem(item)
            }
        }
        return menu
    }

    #if DEBUG
    /// `-debugPdfMenu 1`: the menus a right-click on the first highlight, and on a selection,
    /// would open, written to the log.
    func debugMenus() {
        guard let model, let mark = model.marks.first, let piece = model.selections(of: mark).first?.selectionsByLine().first,
              let page = piece.pages.first, let window else { return }
        let r = piece.bounds(for: page)
        let inView = convert(CGPoint(x: r.midX, y: r.midY), from: page)
        let at = convert(inView, to: nil)
        func dump(_ title: String) {
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            let items = menu(for: event)?.items.map { $0.isSeparatorItem ? "—" : $0.title + ($0.submenu.map { " ▸ " + $0.items.map(\.title).joined(separator: "/") } ?? "") } ?? []
            NSLog("debugPdfMenu %@: %@", title, items.joined(separator: " | "))
        }
        dump("mark")
        if let words = page.selection(for: NSRange(location: 0, length: 4)) { currentSelection = words }
        let saved = painter
        painter = nil
        dump("selection")
        painter = saved
        clearSelection()
    }
    #endif

    private func selectionItems(_ selection: PDFSelection, _ model: PdfModel) -> [NSMenuItem] {
        [
            MenuAction(String(localized: "划线"), symbol: "highlighter") { [weak self] in
                model.mark(selection)
                self?.clearSelection()
            },
            styles(current: nil) { [weak self] style in
                model.mark(selection, style: style)
                self?.clearSelection()
            },
            MenuAction(String(localized: "写想法…"), symbol: "pencil") { [weak self] in
                model.writeNote(on: selection)
                self?.clearSelection()
            },
            MenuAction(String(localized: "从此处朗读"), symbol: "speaker.wave.2") { [weak self] in
                if let at = model.sentence(at: selection) { model.read(from: at.page, sentence: at.sentence) }
                self?.clearSelection()
            },
        ]
    }

    private func markItems(_ mark: Mark, _ model: PdfModel) -> [NSMenuItem] {
        let delete = MenuAction(String(localized: "删除划线"), symbol: "trash") { model.deleteMark(mark) }
        delete.attributedTitle = NSAttributedString(string: String(localized: "删除划线"), attributes: [.foregroundColor: NSColor.systemRed])
        return [
            MenuAction(mark.note == nil ? String(localized: "写想法…") : String(localized: "编辑想法…"), symbol: "pencil") { model.writing = mark },
            styles(current: mark.style) { model.setStyle($0, of: mark) },
            MenuAction(String(localized: "复制"), symbol: "doc.on.doc") { model.copy(mark.text) },
            MenuAction(String(localized: "从此处朗读"), symbol: "speaker.wave.2") {
                let p = Int(mark.start.sentence)
                let i = model.sentences(on: p).lastIndex { $0.start <= mark.start.offset } ?? 0
                model.read(from: p, sentence: i)
            },
            .separator(),
            delete,
        ]
    }

    private func styles(current: MarkStyle?, pick: @escaping (MarkStyle) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: current == nil ? String(localized: "划线样式") : String(localized: "更改样式"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "drop.halffull", accessibilityDescription: nil)
        let menu = NSMenu()
        for (i, style) in (MarkStyle.colours + MarkStyle.lines).enumerated() {
            let choice = MenuAction(style.name, symbol: nil) { pick(style) }
            if i < 4, current == nil { choice.keyEquivalent = "\(i + 1)"; choice.keyEquivalentModifierMask = [] }
            choice.state = style == (current ?? model?.lastStyle) ? .on : .off
            menu.addItem(choice)
        }
        item.submenu = menu
        return item
    }
}

/// A menu item that runs a closure.
private func MenuAction(_ title: String, symbol: String?, _ work: @escaping () -> Void) -> NSMenuItem {
    let runner = MenuRunner(work)
    let item = NSMenuItem(title: title, action: #selector(MenuRunner.run), keyEquivalent: "")
    item.target = runner
    // The item keeps its runner alive; a menu's target is held weakly.
    item.representedObject = runner
    if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
}

private final class MenuRunner: NSObject {
    private let work: () -> Void
    init(_ work: @escaping () -> Void) { self.work = work }
    @objc func run() { work() }
}

/// Click-through AppKit tracking strip along the bottom edge of the macOS PDF canvas.
/// Detects pointer entry/exit without intercepting clicks, scrolling, or text selection.
private struct MacPdfBottomHoverSensor: NSViewRepresentable {
    var onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> SensorNSView {
        let view = SensorNSView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: SensorNSView, context: Context) {
        nsView.onHoverChange = onHoverChange
    }

    final class SensorNSView: NSView {
        var onHoverChange: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?
        private var isInside = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            setInside(true)
        }

        override func mouseMoved(with event: NSEvent) {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            setInside(true)
        }

        override func mouseExited(with event: NSEvent) {
            setInside(false)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { setInside(false) }
            super.viewWillMove(toWindow: newWindow)
        }

        private func setInside(_ next: Bool) {
            guard isInside != next else { return }
            isInside = next
            onHoverChange?(next)
        }
    }
}
#endif

/// Shared preference and visibility rules for the macOS PDF reader's floating bottom capsule.
enum MacPdfCapsulePrefs {
    nonisolated static let hiddenKey = "pdf.capsuleHidden"

    nonisolated static func shouldHide(
        hidden: Bool,
        pinned: Bool,
        peeking: Bool,
        listenPopoverOpen: Bool
    ) -> Bool {
        if hidden { return true }
        return MacReaderCapsulePrefs.shouldHide(
            pinned: pinned,
            peeking: peeking,
            listenPopoverOpen: listenPopoverOpen,
            listenOnly: false,
            capsuleModeActive: false,
            hasAlert: false,
            stepGuideOpen: false
        )
    }
}
