import SwiftUI
import YuyueCore

#if os(macOS)
import ServiceManagement
import UniformTypeIdentifiers

/// Keeps a weak reference to the settings `NSWindow` so confirmation alerts don't lose the parent window.
@MainActor
private final class SettingsWindowBox {
    weak var window: NSWindow?
}

/// 设置 (⌘,): the pages down a sidebar on the left, the page in the middle, and on the right what
/// was last changed, each change undoable, with a sample of the page where there's something to
/// see. Changes take at once; there is no 应用 button.
struct MacSettings: View {
    let library: Library
    @Environment(\.openWindow) private var openWindow
    @AppStorage("settings.page") private var page = SettingsPage.general
    /// Opened again for a new language: the old window's picture, swept away once this one is in its place.
    @State private var sweep = AppLanguage.pendingSweep
    @State private var pendingLanguage: AppLanguage?
    @State private var windowBox = SettingsWindowBox()

    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    /// Default height for Settings, while allowing the user to resize freely.
    private var height: CGFloat {
        min(650, (NSScreen.main?.visibleFrame.height ?? 800) - 130)
    }

    @State private var windowWidth: CGFloat = 1020
    @State private var searchOpen = false
    @State private var searchInitialQuery = ""
    @State private var pendingReveal: SettingsReveal?
    @State private var highlightedAnchor: SettingsAnchor?
    private static let scrollTopID = "__settings_scroll_top__"

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(page: $page, tint: tint)
                .ignoresSafeArea(.container, edges: .top)
                .zIndex(1)
            VStack(spacing: 0) {
                if page == .listening, ListeningFocus.shared.source != nil {
                    // Subpage owns its own pinned header & scroll (voices).
                    ListeningPage(library: library)
                        .padding(.leading, 24)
                        .padding(.trailing, 24)
                        .padding(.top, 20)
                        .padding(.bottom, 12)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .buttonStyle(SettingsActionStyle())
                        .ignoresSafeArea(.container, edges: .top)
                } else if page == .tools, ToolsFocus.shared.module != nil {
                    // Subpage inside 工具 owns its own pinned header & scroll (多引擎翻译 / 搜索引擎 / 桌面书词).
                    ToolsSettings(library: library)
                        .padding(.leading, 24)
                        .padding(.trailing, 18)
                        .padding(.top, 20)
                        .padding(.bottom, 12)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .buttonStyle(SettingsActionStyle())
                        .ignoresSafeArea(.container, edges: .top)
                } else if page == .update {
                    MacUpdateSettings(reveal: pendingReveal)
                        .buttonStyle(SettingsActionStyle())
                        .ignoresSafeArea(.container, edges: .top)
                } else {
                    SettingsPageHeader(page: page)
                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            Color.clear
                                .frame(height: 0)
                                .id(Self.scrollTopID)
                            content(page)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        // The scroller keeps clear of the line by the right column.
                        .padding(.trailing, 6)
                        .onChange(of: page) { _, _ in
                            scrollProxy.scrollTo(Self.scrollTopID, anchor: .top)
                        }
                        .task(id: pendingReveal?.id) {
                            guard let reveal = pendingReveal, reveal.anchor.page == page else { return }
                            try? await Task.sleep(for: .milliseconds(30))
                            guard !Task.isCancelled else { return }
                            withAnimation(YYMotion.standard) {
                                scrollProxy.scrollTo(reveal.anchor, anchor: .center)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // Rows slide under the header softly instead of being cut at its edge.
                    // Lightweight top fade overlay over solid YYColor.bg avoids full-ScrollView offscreen .mask passes.
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [YYColor.bg, YYColor.fade0], startPoint: .top, endPoint: .bottom)
                            .frame(height: 14)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .background(YYColor.bg.ignoresSafeArea())
            if page.hasInspector {
                SettingsInspector(page: page, library: library, windowWidth: windowWidth, searchOpen: $searchOpen)
                    .ignoresSafeArea(.container, edges: .top)
                    .zIndex(1)
            }
        }
        .environment(\.settingsHighlightedAnchor, highlightedAnchor)
        // Nothing for the right column: the page takes the width, the corner stays where it was.
        .overlay(alignment: .topTrailing) {
            if !page.hasInspector {
                SettingsCorner(compact: true, searchOpen: $searchOpen)
                    .padding(.trailing, 10)
                    .padding(.top, 13)
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .overlay {
            if searchOpen {
                SettingsSearchOverlay(initialQuery: searchInitialQuery) {
                    closeSearch()
                } jump: { item in
                    jumpToSetting(item)
                }
                .zIndex(20)
            }
        }
        // The title bar is see-through over the three columns; no toolbar, no title in it.
        .yyHideWindowToolbarChrome()
        .frame(minWidth: 860, idealWidth: 1020, maxWidth: .infinity, minHeight: 540, idealHeight: height, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { min(1084, $0.size.width.rounded()) } action: { windowWidth = $0 }
        .tint(tint.accent)
        // Keep the window title fixed (hidden visually; the sidebar names the page) so tab
        // switches don't trigger AppKit titlebar relayout and reset the traffic lights.
        .navigationTitle(String(localized: "设置"))
        .airTrafficScreen(page == .update ? "About" : "Settings")
        .background(SettingsTitlebar { windowBox.window = $0 })
        // At the top of the sidebar, as in the shelf window.
        .trafficLights(CGPoint(x: 22, y: 20))
        .onAppear {
            if MacMenuBar.openWindow == nil {
                MacMenuBar.openWindow = openWindow
            }
            SettingsLog.shared.library = library
            Task { _ = await LoginItem.refresh() }
            if CaptionEngine.shared.consumePendingOpenSettings() {
                page = .tools
                ToolsFocus.shared.open(.caption)
            } else if let mod = ToolsFocus.shared.consumePendingOpenModule() {
                page = .tools
                ToolsFocus.shared.open(mod)
            }
            #if DEBUG
            if let q = UserDefaults.standard.string(forKey: "debugSettingsSearch") {
                searchInitialQuery = q
                searchOpen = true
            }
            #endif
        }
        .task(id: pendingReveal?.id) {
            guard let reveal = pendingReveal else { return }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            withAnimation(YYMotion.standard) {
                highlightedAnchor = reveal.anchor
            }
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            withAnimation(YYMotion.layout) {
                highlightedAnchor = nil
            }
        }
        .background(SettingsWindowKeys(
            onSearch: { openSearch() },
            onStepPage: { delta in stepPage(delta) }
        ))
        // Opened again in the new language: the old words swept away.
        .overlay(alignment: .top) {
            if let note = library.toast {
                UndoToast(toast: note, undo: { library.undo() })
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .transition(UndoToast.transition)
                    .id(note.id)
            }
        }
        .yyToastMotion(value: library.toast?.id)
        .alert(
            pendingLanguage.map(AppLanguage.restartPromptTitle(for:)) ?? "",
            isPresented: Binding(
                get: { pendingLanguage != nil },
                set: { if !$0 { pendingLanguage = nil } }
            ),
            presenting: pendingLanguage
        ) { pending in
            Button("立即重启") {
                let from = MacLanguageCard.name(AppLanguage.chosen)
                AppLanguage.choose(pending)
                SettingsLog.shared.flash = .init(
                    date: .now,
                    title: String(localized: "语言"),
                    to: MacLanguageCard.name(pending),
                    from: from
                )
                pendingLanguage = nil
                NotificationCenter.default.post(name: .relaunchForLanguage, object: pending.effective)
            }
            Button("取消", role: .cancel) {
                pendingLanguage = nil
            }
        } message: { _ in
            Text("切换界面语言会重新启动语阅，并自动回到当前设置页。")
        }
        .overlay {
            if let sweep {
                InkSweep(old: Image(nsImage: sweep.picture), forward: sweep.forward, delay: 0.05) { self.sweep = nil }
                    .ignoresSafeArea()
                    .background(LanguageTakeOver())
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .confirmLanguageRelaunch)) { note in
            guard let to = note.object as? AppLanguage else { return }
            pendingLanguage = to
        }
        // A new language: a new 语阅 takes this window's place, and the words are swept into it.
        .onReceive(NotificationCenter.default.publisher(for: .relaunchForLanguage)) { note in
            guard let to = note.object as? AppLanguage,
                  let window = windowBox.window ?? NSApp.keyWindow ?? NSApp.mainWindow else { return }
            AppLanguage.handOverWhenClear(window, to: to)
        }
        .onChange(of: page) { old, next in
            if old == .listening, next != .listening {
                ListeningFocus.shared.close()
            }
            if old == .tools, next != .tools {
                ToolsFocus.shared.close()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openCaptionSettings)) { _ in
            _ = CaptionEngine.shared.consumePendingOpenSettings()
            page = .tools
            ToolsFocus.shared.open(.caption)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openToolsSettings)) { _ in
            if let mod = ToolsFocus.shared.consumePendingOpenModule() {
                page = .tools
                ToolsFocus.shared.open(mod)
            } else {
                page = .tools
            }
        }
    }

    @ViewBuilder private func content(_ p: SettingsPage) -> some View {
        Group {
            switch p {
            case .general: GeneralSettings(library: library)
            case .appearance: AppearanceSettings()
            case .shortcuts: MacShortcutsSettings()
            case .reading: ReadingSettings(library: library)
            case .listening: ListeningPage(library: library)
            case .foreign: ForeignSettings(library: library)
            case .companion: CompanionSettings(library: library)
            case .tools: ToolsSettings(library: library)
            case .notes: NoteExportSettings()
            case .sync: SyncSettings(library: library)
            case .storage: StorageSettings(library: library)
            case .data: DataSettings(library: library)
            case .update: MacUpdateSettings()
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 18)
        .padding(.top, 10)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .top)
        // Two kinds of button in 设置: the one solid main action a page may have sets its own
        // style; every other action is words, no fill, no border.
        .buttonStyle(SettingsActionStyle())
    }

    private func stepPage(_ delta: Int) -> Bool {
        if searchOpen { return false }
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }
        let all = SettingsPage.allCases
        guard let i = all.firstIndex(of: page) else { return false }
        let nextIndex = i + delta
        guard all.indices.contains(nextIndex) else { return true }
        let next = all[nextIndex]
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { page = next }
        return true
    }

    private func openSearch() {
        searchInitialQuery = ""
        searchOpen = true
    }

    private func closeSearch() {
        searchOpen = false
        searchInitialQuery = ""
    }

    private func jumpToSetting(_ item: SettingsSearchItem) {
        closeSearch()
        var targetAnchor = item.anchor

        switch item.anchor {
        case .listeningCloneVoice:
            ListeningFocus.shared.open(.neutts)
        case .listeningSources, .listeningAddSource, .listeningRate, .listeningHighlight, .listeningAsr:
            ListeningFocus.shared.close()
        case .toolsTranslate:
            ToolsFocus.shared.open(.translate)
        case .toolsSearch:
            ToolsFocus.shared.open(.search)
        case .toolsCaption:
            ToolsFocus.shared.open(.caption)
        case .syncICloud:
            SyncFocus.shared.selected = .icloud
        case .syncWebDAV:
            SyncFocus.shared.selected = .webdav
        case .syncS3:
            SyncFocus.shared.selected = .s3
        case .syncGoogleDrive:
            if GoogleAuth.clientID != nil { SyncFocus.shared.selected = .googleDrive }
        case .syncOneDrive:
            if OneDriveAuth.clientID != nil { SyncFocus.shared.selected = .oneDrive }
        case .syncKosync:
            SyncFocus.shared.kosyncFocused = true
        case .notesObsidian:
            NotesFocus.shared.target = .obsidian
        case .notesNotion:
            NotesFocus.shared.target = .notion
        case .notesFlomo:
            NotesFocus.shared.target = .flomo
        case .notesXinzhi:
            NotesFocus.shared.target = .xinzhi
        case .readingPageTurnAnimation, .readingTapTurnZone, .readingPageTurnSound:
            let readerMode = (try? library.core.readerSettings().mode) ?? .paginated
            if readerMode != .paginated {
                targetAnchor = .readingLayoutMode
            }
        default:
            break
        }

        if page != item.page {
            page = item.page
        }
        highlightedAnchor = nil
        pendingReveal = SettingsReveal(anchor: targetAnchor)
    }
}

#endif

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, appearance, shortcuts, reading, foreign, listening, companion, tools, sync, notes, storage, data, update

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "通用")
        case .appearance: String(localized: "外观")
        case .shortcuts: String(localized: "快捷键")
        case .reading: String(localized: "阅读")
        case .foreign: String(localized: "外文")
        case .listening: String(localized: "朗读")
        case .companion: String(localized: "书伴")
        case .tools: String(localized: "工具")
        case .sync: String(localized: "同步")
        case .notes: String(localized: "笔记导出")
        case .storage: String(localized: "存储")
        case .data: String(localized: "数据")
        case .update: String(localized: "关于")
        }
    }

    /// Whether the right column has anything for this page (a sample, a card); without, it isn't shown.
    var hasInspector: Bool {
        switch self {
        case .general, .appearance, .shortcuts, .update: false
        default: true
        }
    }

    /// Under the page's name in its header: what the page is for, in a line.
    var summary: String {
        switch self {
        case .general: String(localized: "语言、启动行为与导入方式")
        case .appearance: String(localized: "应用界面的外观、字体与文字大小；书页纸色在「阅读」中设置")
        case .shortcuts: String(localized: "自定义阅读、听书与窗口的键盘快捷键")
        case .reading: String(localized: "默认排版；单本书可在阅读页 Aa 中单独调整")
        case .foreign: String(localized: "查词、MDict 词典、难词注释与生词")
        case .listening: String(localized: "朗读、查词发音与播客音色")
        case .companion: String(localized: "阅读问答与播客撰稿所用的大模型")
        case .tools: String(localized: "多引擎翻译、搜索引擎、桌面书词与扩展工具")
        case .sync: String(localized: "通过个人云盘在多台设备间同步")
        case .notes: String(localized: "将划线与想法发送到常用笔记软件")
        case .storage: String(localized: "书库、有声书与本地缓存占用的空间")
        case .data: String(localized: "本地备份快照与阅读记录导出")
        case .update: String(localized: "版本、更新和作者")
        }
    }

    /// The small grey line over a group of pages in the sidebar; 通用, 外观 and 快捷键 stand alone at the top.
    var group: String? {
        switch self {
        case .general, .appearance, .shortcuts: nil
        case .reading, .foreign, .listening: String(localized: "阅读与朗读")
        case .companion, .tools, .sync, .notes: String(localized: "连接")
        case .storage, .data, .update: String(localized: "数据与关于")
        }
    }

    /// One set: SF Symbols, all line drawings of one weight.
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .appearance: "sun.max"
        case .shortcuts: "keyboard"
        case .reading: "book"
        case .foreign: "character.book.closed"
        case .listening: "headphones"
        case .companion: "text.bubble"
        case .tools: "square.grid.2x2"
        case .sync: "arrow.triangle.2.circlepath"
        case .notes: "square.and.arrow.up"
        case .storage: "internaldrive"
        case .data: "shippingbox"
        case .update: "info.circle"
        }
    }
}

#if os(macOS)
/// The page's name and what it's for, fixed over the page as it scrolls.
struct SettingsPageHeader: View {
    let page: SettingsPage

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(page.title).font(.yy(size: 16, weight: .semibold)).foregroundStyle(YYColor.t1)
            Text(page.summary).font(.yy(size: 11.5)).foregroundStyle(YYColor.t2).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Level with the first row of the sidebar, clear of the title bar.
        .padding(.leading, 24 + 16)
        .padding(.trailing, 24)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Every action but a page's main one: words in ink, red for one that throws something away,
/// faint while it can't be used.
struct SettingsActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration)
    }

    private struct Label: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.yy(size: 12.5, weight: .medium))
                .foregroundStyle(configuration.role == .destructive ? YYColor.danger : YYColor.t1)
                .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.55 : 1)
                .contentShape(.rect)
        }
    }
}

/// ⌘Z in 设置 takes back the last change in 最近改过 (unless a text field is being typed in);
/// ⌘F and ⌘K open Settings Search inside this window instead of leaking to the background shelf;
/// ↑ and ↓ step between sidebar pages when no text field is active.
private struct SettingsWindowKeys: NSViewRepresentable {
    var onSearch: () -> Void
    var onStepPage: (Int) -> Bool

    final class Host: NSView {
        var onSearch: (() -> Void)?
        var onStepPage: ((Int) -> Bool)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let recording = MainActor.assumeIsolated { ShortcutStore.shared.isRecording }
                if recording { return event }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                // Arrow-key page stepping without needing `.focusable()` on the sidebar container.
                let nonArrowMods = mods.subtracting([.numericPad, .function])
                if nonArrowMods.isEmpty, (event.keyCode == 126 || event.keyCode == 125) {
                    let delta = event.keyCode == 126 ? -1 : 1
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard let window = self?.window, event.window === window,
                              window.attachedSheet == nil,
                              !(window.firstResponder is NSText) else { return false }
                        return self?.onStepPage?(delta) ?? false
                    }
                    return handled ? nil : event
                }
                guard mods == .command,
                      let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
                if key == "f" || key == "k" {
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard let window = self?.window, event.window === window,
                              window.attachedSheet == nil else { return false }
                        self?.onSearch?()
                        return true
                    }
                    return handled ? nil : event
                }
                guard key == "z" else { return event }
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let window = self?.window, event.window === window,
                          !(window.firstResponder is NSText),
                          let last = SettingsLog.shared.entries.first(where: { $0.undo != nil && $0.undone != true }) else { return false }
                    SettingsLog.shared.undo(last)
                    return true
                }
                return handled ? nil : event
            }
        }

        deinit { monitor.map(NSEvent.removeMonitor) }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.onSearch = onSearch
        host.onStepPage = onStepPage
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        host.onSearch = onSearch
        host.onStepPage = onStepPage
    }
}

/// The title bar is drawn over the three columns, see-through, with no line under it and no title
/// in it (the sidebar says which page this is). SwiftUI puts its own title and toolbar back
/// whenever it likes, and a toolbar is taller than the title bar, so every window update takes
/// them off again.
private struct SettingsTitlebar: NSViewRepresentable {
    var onWindow: ((NSWindow) -> Void)?

    final class Host: NSView {
        var onWindow: ((NSWindow) -> Void)?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        private var toolbarObservation: NSKeyValueObservation?
        private var titleObservation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            toolbarObservation?.invalidate()
            toolbarObservation = nil
            titleObservation?.invalidate()
            titleObservation = nil
            guard let window else { return }
            onWindow?(window)
            tidy(window)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.tidy(window)
            }
            for name in [NSWindow.didBecomeMainNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] note in
                    guard let window = note.object as? NSWindow else { return }
                    MainActor.assumeIsolated { self?.tidy(window) }
                })
            }
            toolbarObservation = window.observe(\.toolbar, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    if window.toolbar != nil { self?.tidy(window) }
                }
            }
            titleObservation = window.observe(\.titleVisibility, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    if window.titleVisibility != .hidden { self?.tidy(window) }
                }
            }
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        func tidy(_ window: NSWindow) {
            if window.toolbar != nil { window.toolbar = nil }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
            if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
            if let zoom = window.standardWindowButton(.zoomButton), !zoom.isEnabled { zoom.isEnabled = true }
            if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
            if window.backgroundColor !== SettingsSidebar.header { window.backgroundColor = SettingsSidebar.header }
        }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.onWindow = onWindow
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        host.onWindow = onWindow
        if let window = host.window {
            onWindow?(window)
            if window.toolbar != nil || window.titleVisibility != .hidden {
                host.tidy(window)
            }
        }
    }
}

// MARK: - Traffic lights

extension View {
    /// Puts the window's close, minimise and zoom buttons where the design has them: the
    /// close button's middle `close` from the window's top-left corner, the others after it at the
    /// system's spacing. AppKit lays them out again whenever it likes, so they are
    /// put back on every window update.
    func trafficLights(_ close: CGPoint, hidden: Bool = false) -> some View {
        trafficLights(x: close.x, y: close.y, hidden: hidden)
    }

    /// Puts the window's traffic lights at horizontal midpoint `x` from the window's leading edge.
    /// When `y` is `nil`, the buttons center vertically in the titlebar (`bar.bounds.height / 2`)
    /// so they stay level with unified toolbar pills regardless of titlebar height.
    func trafficLights(x: CGFloat, y: CGFloat? = nil, hidden: Bool = false) -> some View {
        background(TrafficLights(closeX: x, closeY: y, hidden: hidden))
    }
}

/// Pure geometry helper for `TrafficLights` placement, extracted for unit testing.
enum TrafficLightsLayout {
    nonisolated static func targetMidY(requestedY: CGFloat?, barHeight: CGFloat, isFlipped: Bool) -> CGFloat {
        let fromTop = requestedY ?? (barHeight / 2)
        return isFlipped ? fromTop : (barHeight - fromTop)
    }

    nonisolated static func origins(
        closeMidX: CGFloat,
        midY: CGFloat,
        step: CGFloat,
        sizes: [CGSize]
    ) -> [NSPoint] {
        sizes.enumerated().map { i, size in
            NSPoint(
                x: (closeMidX + CGFloat(i) * step - size.width / 2).rounded(),
                y: (midY - size.height / 2).rounded()
            )
        }
    }
}

private struct TrafficLights: NSViewRepresentable {
    let closeX: CGFloat
    let closeY: CGFloat?
    /// Faded away, as the shelf's are while its sidebar is put away; they fade back with it.
    var hidden = false

    final class Host: NSView {
        var closeX: CGFloat = 0
        var closeY: CGFloat?
        var lightsHidden = false
        private var shownHidden: Bool?
        private var isPlacing = false
        private var deferredPlacePending = false
        private var step: CGFloat?
        private weak var observedBar: NSView?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        nonisolated(unsafe) private var barObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            barObserver.map(NotificationCenter.default.removeObserver)
            barObserver = nil
            observedBar = nil
            step = nil
            deferredPlacePending = false
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] note in
                    guard let window = note.object as? NSWindow else { return }
                    MainActor.assumeIsolated { self?.place(in: window) }
                })
            }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
            captureStep(buttons)
            for b in buttons {
                b.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: b, queue: nil) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window, !self.isPlacing else { return }
                        self.place(in: window)
                    }
                })
            }
            place(in: window)
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
            barObserver.map(NotificationCenter.default.removeObserver)
        }

        private func captureStep(_ buttons: [NSButton]) {
            guard step == nil, buttons.count == 3 else { return }
            let d01 = buttons[1].frame.minX - buttons[0].frame.minX
            let d12 = buttons[2].frame.minX - buttons[1].frame.minX
            if d01 > 0, abs(d01 - d12) < 1 { step = d01 }
        }

        private func observeBar(_ bar: NSView, in window: NSWindow) {
            guard observedBar !== bar else { return }
            barObserver.map(NotificationCenter.default.removeObserver)
            observedBar = bar
            bar.postsFrameChangedNotifications = true
            barObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: bar, queue: nil) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window, !self.isPlacing else { return }
                    self.place(in: window)
                }
            }
        }

        private func scheduleDeferredPlace(in window: NSWindow) {
            guard !deferredPlacePending else { return }
            deferredPlacePending = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self else { return }
                self.deferredPlacePending = false
                guard let window, self.window === window else { return }
                self.place(in: window, allowDefer: false)
            }
        }

        func place(in window: NSWindow, allowDefer: Bool = true) {
            guard !isPlacing, !window.styleMask.contains(.fullScreen) else { return }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
            guard buttons.count == 3, let bar = buttons[0].superview else { return }
            observeBar(bar, in: window)
            captureStep(buttons)
            let fromTop = closeY ?? (bar.bounds.height / 2)
            // A button below the title bar shows but can't be clicked: such a window needs a
            // toolbar, which makes the bar 52 high (SwiftUI owns it, so it isn't added here).
            guard bar.bounds.height >= fromTop + buttons[0].frame.height / 2 else { return }
            let step = self.step ?? max(20, buttons[1].frame.minX - buttons[0].frame.minX)
            // The middle of the close button, in the bar's own coordinates (height-relative so
            // live resizes never jump before AppKit repositions the title bar container).
            let midX = bar.convert(NSPoint(x: closeX, y: 0), from: nil).x
            let midY = TrafficLightsLayout.targetMidY(requestedY: closeY, barHeight: bar.bounds.height, isFlipped: bar.isFlipped)
            let targets = TrafficLightsLayout.origins(
                closeMidX: midX,
                midY: midY,
                step: step,
                sizes: buttons.map { $0.frame.size }
            )
            isPlacing = true
            var anyDropped = false
            for (b, origin) in zip(buttons, targets) {
                if b.frame.origin != origin {
                    b.setFrameOrigin(origin)
                    // AppKit silently drops re-entrant setFrameOrigin() on a button that is
                    // currently posting NSView.frameDidChangeNotification (leaving the last
                    // button — zoom/green — stranded until the next resize). Detect that and
                    // re-apply once AppKit finishes its layout pass.
                    if b.frame.origin != origin { anyDropped = true }
                }
            }
            isPlacing = false
            if anyDropped, allowDefer {
                scheduleDeferredPlace(in: window)
            }
            fade(buttons)
        }

        /// The first time they just are as they should; after that they fade with the sidebar.
        private func fade(_ buttons: [NSButton]) {
            guard lightsHidden != shownHidden else { return }
            let first = shownHidden == nil
            shownHidden = lightsHidden
            let hide = lightsHidden
            if !hide { buttons.forEach { $0.isHidden = false } }
            if first {
                buttons.forEach { $0.alphaValue = hide ? 0 : 1; $0.isHidden = hide }
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                buttons.forEach { $0.animator().alphaValue = hide ? 0 : 1 }
            } completionHandler: {
                MainActor.assumeIsolated {
                    if self.shownHidden == true { buttons.forEach { $0.isHidden = true } }
                }
            }
        }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.closeX = closeX
        host.closeY = closeY
        host.lightsHidden = hidden
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        let changed = host.closeX != closeX || host.closeY != closeY || host.lightsHidden != hidden
        host.closeX = closeX
        host.closeY = closeY
        host.lightsHidden = hidden
        if changed, let window = host.window {
            host.place(in: window)
        }
    }
}

// MARK: - Pieces

/// A white card of rows, lines only between them.
struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        YYDividedVStack(inset: 16) { content }
            .background(YYColor.card, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(scheme == .dark ? Color(yy: YYRGBA(255, 255, 255, 0.06)) : YYColor.line, lineWidth: 0.5))
        .shadow(color: scheme == .dark ? .clear : Color(yy: YYRGBA(51, 46, 41, 0.04)), radius: 1, y: 1)
    }
}

/// A row: what it is and a line under it on the left, the control on the right.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var detail: String?
    /// A list of switches, 38 high.
    var compact = false
    /// Allows wide trailing controls (e.g. segmented bars, sliders) to stack cleanly below the
    /// label when the column narrows, rather than crushing text or clipping controls.
    var stackWhenNarrow = false
    @ViewBuilder let trailing: Trailing

    init(_ title: String, detail: String? = nil, compact: Bool = false, stackWhenNarrow: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.compact = compact
        self.stackWhenNarrow = stackWhenNarrow
        self.trailing = trailing()
    }

    var body: some View {
        // 12.5 over 10.5, at least 46 high.
        Group {
            if stackWhenNarrow {
                YYAdaptiveRowLayout(horizontalSpacing: 16, verticalSpacing: 8) {
                    header
                    trailing
                        // A switch on the right says what it switches to VoiceOver: the row's title.
                        .environment(\.settingsRowTitle, title)
                }
            } else {
                horizontal
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, compact ? 8 : 10)
        .frame(minHeight: compact ? 38 : 46)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.yy(size: 12.5, weight: .medium))
                .foregroundStyle(YYColor.t1)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(.yy(size: 10.5))
                    .lineSpacing(2)
                    .foregroundStyle(YYColor.t3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var horizontal: some View {
        HStack(alignment: .center, spacing: 0) {
            header
            Spacer(minLength: 16)
            trailing
                // A switch on the right says what it switches to VoiceOver: the row's title.
                .environment(\.settingsRowTitle, title)
        }
    }

    private var vertical: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
                .environment(\.settingsRowTitle, title)
        }
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(_ title: String, detail: String? = nil) {
        self.init(title, detail: detail) { EmptyView() }
    }
}

/// A switch in the theme colour.
extension EnvironmentValues {
    /// The title of the settings row a control sits in.
    @Entry var settingsRowTitle = ""
}

struct SettingsSwitch: View {
    @Binding var isOn: Bool
    @Environment(\.settingsRowTitle) private var title

    var body: some View {
        YYMacSwitchControl(isOn: $isOn, label: title, tint: YYTint.standard.fill)
    }
}

/// The small grey heading over a card.
struct SettingsHeading: View {
    let text: String
    /// A quiet line at the right end, as 点一个，进去听它的声音.
    var note: String? = nil
    init(_ text: String, note: String? = nil) { self.text = text; self.note = note }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text)
                .font(.yy(size: 11.5, weight: .semibold))
                .foregroundStyle(YYColor.t2)
            if let note {
                Spacer(minLength: 8)
                Text(note)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, note == nil ? 0 : 12)
        .padding(.top, 6)
        .padding(.bottom, -6)
    }
}

// MARK: - 通用

private final class TriggerBottomBox {
    var value: CGFloat = 44
}

private struct GeneralSettings: View {
    let library: Library
    @AppStorage("general.reopenLast") private var reopenLast = true
    @AppStorage("general.keepAwake") private var keepAwake = true
    private enum SourceFormMode: Identifiable {
        case add
        case edit(RemoteSource)

        var id: String {
            switch self {
            case .add: "add"
            case .edit(let s): s.id
            }
        }

        var source: RemoteSource? {
            switch self {
            case .add: nil
            case .edit(let s): s
            }
        }
    }

    @State private var langChoice = AppLanguage.chosen
    @State private var langLater = false
    @State private var langMenuOpen = false
    @State private var langTriggerBottom: CGFloat = 44
    @State private var triggerBottomBox = TriggerBottomBox()
    @State private var sourceForm: SourceFormMode?
    @State private var confirming: YYConfirm?
    @State private var watchPickerShown = false
    @Environment(\.openWindow) private var openWindow

    private var canRelaunch: Bool {
        let library = SettingsLog.shared.library
        return library?.nowPlaying?.isPlaying != true && library?.audiobooks.job == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                MacLanguageCard(
                    choice: $langChoice,
                    later: $langLater,
                    menuOpen: $langMenuOpen,
                    onTriggerBottomChange: { bottom in
                        triggerBottomBox.value = bottom
                        if langMenuOpen, abs(langTriggerBottom - bottom) > 0.5 {
                            langTriggerBottom = bottom
                        }
                    }
                )
                .settingsAnchor(.generalLanguage)
                SettingsRow(String(localized: "启动时继续上次阅读"), detail: String(localized: "关闭则进入书架")) {
                    SettingsSwitch(isOn: $reopenLast)
                }
                .settingsAnchor(.generalReopenLast)
                LoginItemRow()
                    .settingsAnchor(.generalLoginItem)
                SettingsRow(String(localized: "朗读时防止系统休眠"), detail: String(localized: "合上屏幕仍会暂停朗读")) {
                    SettingsSwitch(isOn: $keepAwake)
                }
                .settingsAnchor(.generalKeepAwake)
            }
            SettingsHeading(String(localized: "导入"))
            SettingsCard {
                SettingsRow(String(localized: "拖入书架即可导入"), detail: String(localized: "拖入默认复制到书库；如需保留在原位置，可使用「关联原文件…」(⌥⌘O)")) {
                    Text(verbatim: "EPUB PDF MOBI AZW3 TXT MD ZIP").font(.yy(size: 11, design: .monospaced)).foregroundStyle(YYColor.t3)
                        .lineLimit(1).fixedSize()
                }
                .settingsAnchor(.generalImport)
                SettingsRow(
                    String(localized: "自动导入文件夹"),
                    detail: library.watched.name.map { String(localized: "已开启自动导入「\($0)」，返回语阅时自动扫描新书") }
                        ?? String(localized: "放进这个文件夹的书，下次打开语阅时自动导入")
                ) {
                    HStack(spacing: 10) {
                        Button(library.watched.name == nil ? String(localized: "选择文件夹") : String(localized: "更换文件夹")) {
                            watchPickerShown = true
                        }
                        if library.watched.name != nil {
                            Button(String(localized: "停止自动导入"), role: .destructive) {
                                library.watched.stop(in: library)
                            }
                        }
                    }
                }
                if library.watched.name != nil {
                    SettingsRow(
                        String(localized: "仅关联原文件（不复制）"),
                        detail: String(localized: "保留书籍在原文件夹中，支持 EPUB / PDF / TXT / MD / MOBI 与 ZIP 压缩包；移除书籍不会删除原文件")
                    ) {
                        SettingsSwitch(isOn: Binding(
                            get: { library.watched.linkSource },
                            set: { library.watched.setLinkSource($0, into: library) }
                        ))
                    }
                }
            }
            SettingsHeading(
                String(localized: "书库来源"),
                note: library.sources.all.isEmpty ? nil : String(localized: "\(library.sources.all.count) 个")
            )
            SettingsCard {
                ForEach(library.sources.all) { source in
                    SettingsRow(source.name, detail: source.line) {
                        HStack(spacing: 12) {
                            Button("浏览") {
                                openWindow(id: "library")
                                NotificationCenter.default.post(name: .showRemoteSource, object: source.id)
                            }
                            Button("修改") { sourceForm = .edit(source) }
                            Button("删除", role: .destructive) {
                                confirming = YYConfirm(
                                    title: String(localized: "删除“\(source.name)”？"),
                                    message: String(localized: "只删这个来源的地址和登录信息，已经下载到书架的书不受影响。"),
                                    button: String(localized: "删除")
                                ) {
                                    library.sources.remove(source)
                                }
                            }
                        }
                    }
                }
                SettingsRow(
                    String(localized: "远程书库"),
                    detail: String(localized: "Calibre、Kavita、Komga 用 OPDS；坚果云、群晖、NAS 用 WebDAV")
                ) {
                    Button { sourceForm = .add } label: { YYOpenLabel(String(localized: "添加书库")) }
                }
            }
            .settingsAnchor(.generalRemoteSources)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 520, alignment: .top)
        .coordinateSpace(name: "generalSettings")
        .overlay(alignment: .topTrailing) {
            if langMenuOpen {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(.rect)
                        .onTapGesture {
                            withAnimation(YYMotion.quick) { langMenuOpen = false }
                        }
                    Button("") {
                        withAnimation(YYMotion.quick) { langMenuOpen = false }
                    }
                    .buttonStyle(.plain)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .keyboardShortcut(.cancelAction)

                    LanguagePaperDropdownMenu(selected: langChoice) { picked in
                        withAnimation(YYMotion.quick) { langMenuOpen = false }
                        pickLanguage(picked)
                    }
                    .transition(YYMotion.popoverTransition(anchor: .topTrailing))
                    .padding(.top, triggerBottomBox.value + 6)
                    .padding(.trailing, 16)
                }
            }
        }
        .onChange(of: langMenuOpen) { _, open in
            if open { langTriggerBottom = triggerBottomBox.value }
        }
        .onDisappear { langMenuOpen = false }
        .sheet(item: $sourceForm) { mode in
            MacRemoteSourceSheet(library: library, source: mode.source)
                .paperWindow()
                .buttonStyle(.automatic)
        }
        .yyConfirm($confirming)
        .fileImporter(isPresented: $watchPickerShown, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let folder = urls.first else { return }
            Task {
                do {
                    try await library.watched.choose(folder, into: library)
                } catch {
                    library.alert = Library.message(for: error)
                }
            }
        }
    }

    private func pickLanguage(_ l: AppLanguage) {
        guard langChoice != l else { return }
        let prev = langChoice
        guard l.effective != AppLanguage.running else {
            langLater = false
            langChoice = l
            AppLanguage.choose(l)
            SettingsLog.shared.flash = .init(date: .now, title: String(localized: "语言"), to: MacLanguageCard.name(l), from: MacLanguageCard.name(prev))
            return
        }
        if canRelaunch {
            // Keep langChoice unchanged until confirmation so cancelling never flickers and InkSweep snapshots cleanly.
            NotificationCenter.default.post(name: .confirmLanguageRelaunch, object: l)
        } else {
            langLater = true
            langChoice = l
            AppLanguage.choose(l)
            SettingsLog.shared.flash = .init(date: .now, title: String(localized: "语言"), to: MacLanguageCard.name(l), from: MacLanguageCard.name(prev))
        }
    }
}

// MARK: - 外观

struct AppearanceSettings: View {
    @AppStorage(AppAppearance.key) private var mode = AppAppearance.system
    @AppStorage("shelf.coverSize") private var coverSize = 100.0
    @AppStorage("shelf.showProgress") private var showProgress = true
    @AppStorage(ShelfStylePrefs.viewKey) private var viewStyleRaw = ShelfViewStyle.grid.rawValue
    @AppStorage(ShelfStylePrefs.woodKey) private var woodLedge = false
    @AppStorage(LiquidGlass.key) private var liquid = false

    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage(YYTint.customTintLastKey) private var lastCustomTint = YYTint.defaultCustomHex
    @AppStorage(AppIconChoice.storageKey) private var iconID = AppIconChoice.fish.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    private var activeIcon: AppIconChoice { AppIconChoice(rawValue: iconID) ?? .fish }
    @Environment(\.colorScheme) private var scheme
    @State private var customTintColor: Color = Color(hex: YYTint.defaultCustomHex)
    @State private var customTintOpen = false
    @State private var fontRow = UIFontRow.ids()
    @State private var fontBook = false
    private var typography: UITypography { UITypography.shared }

    private var fontTileIDs: [String] {
        var list = UIFontRow.builtIn + fontRow.filter { !UIFontRow.builtIn.contains($0) }
        if !list.contains(typography.fontID) { list.append(typography.fontID) }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                // What 界面 covers is the page header's line; the card only chooses.
                HStack(alignment: .center) {
                    Text("界面").font(.yy(size: 12.5, weight: .medium)).foregroundStyle(YYColor.t1)
                    Spacer()
                    HStack(spacing: 10) {
                        ForEach(AppAppearance.allCases) { m in modeChoice(m) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .settingsAnchor(.appearanceMode, card: true)
            SettingsCard {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("主题色").font(.yy(size: 13, weight: .medium)).foregroundStyle(YYColor.t1)
                            if tint.isCustom {
                                Text(verbatim: tint.id)
                                    .font(.yy(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(tint.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(tint.accentSoft, in: .capsule)
                                    .overlay(Capsule().strokeBorder(tint.edge.opacity(0.6), lineWidth: 0.5))
                            }
                        }
                        Text("用于按钮、开关与进度标记").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                    }
                    Spacer()
                    HStack(spacing: 14) {
                        ForEach(YYTint.all) { t in tintChoice(t) }
                        customTintChoice()
                    }
                }
                .padding(16)
            }
            .settingsAnchor(.appearanceTint, card: true)
            .onChange(of: tintID) { _, next in
                let resolved = YYTint.resolve(next)
                if resolved.isCustom {
                    customTintColor = Color(hex: resolved.id)
                    if lastCustomTint != resolved.id { lastCustomTint = resolved.id }
                }
            }
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("界面字体").font(.yy(size: 12.5, weight: .medium)).foregroundStyle(YYColor.t1)
                        Text("用于书架、设置与控制栏；书页正文排版在「阅读」中设置").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 92), spacing: 8)], spacing: 8) {
                        ForEach(fontTileIDs, id: \.self) { id in
                            FontTile(
                                id: id,
                                selected: typography.fontID == id,
                                pick: { typography.setFont(id) },
                                remove: UIFontRow.builtIn.contains(id) ? nil : { removeUIFontFromRow(id) }
                            )
                        }
                        MoreFontsTile { fontBook = true }
                    }
                }
                .padding(16)
                .animation(YYMotion.layout, value: fontRow)
                .settingsAnchor(.appearanceFont)
                .sheet(isPresented: $fontBook) {
                    FontBook(choose: { id in
                        UIFontRow.add(id)
                        fontRow = UIFontRow.ids()
                        typography.setFont(id)
                    }, current: typography.fontID, uiMode: true)
                    .paperWindow()
                }
                SettingsRow(String(localized: "文字大小"), detail: String(localized: "调整书架、设置与控制栏的文字大小"), stackWhenNarrow: true) {
                    YYTextSizeSlider(
                        selectedIndex: UITypography.stopIndex(for: typography.userScale),
                        accent: tint.fill
                    ) { idx in
                        typography.setStopIndex(idx)
                    }
                    .frame(width: 220)
                }
                .settingsAnchor(.appearanceTextScale)
            }
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("应用图标").font(.yy(size: 13, weight: .medium)).foregroundStyle(YYColor.t1)
                            Text("运行语阅时应用于程序坞，退出后显示默认图标").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                        }
                        Spacer()
                        Text(activeIcon.title).font(.yy(size: 11.5, weight: .medium)).foregroundStyle(YYColor.t2)
                    }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 68, maximum: 88), spacing: 12)],
                        spacing: 12
                    ) {
                        ForEach(AppIconChoice.allCases) { option in iconChoice(option) }
                    }
                }
                .padding(16)
            }
            .settingsAnchor(.appearanceIcon, card: true)
            SettingsCard {
                SettingsRow(String(localized: "书架封面大小"), detail: String(localized: "每行本数随窗口宽度自动排布")) {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5).fill(YYColor.tint).frame(width: 8, height: 11)
                        Slider(value: $coverSize, in: 80 ... 130, step: 10)
                            .tint(tint.fill)
                            .frame(width: 180)
                        RoundedRectangle(cornerRadius: 2).fill(YYColor.tint).frame(width: 11, height: 16)
                    }
                }
                .settingsAnchor(.appearanceCoverSize)
                SettingsRow(String(localized: "封面下显示进度"), detail: String(localized: "关闭后仅显示书名")) {
                    SettingsSwitch(isOn: $showProgress)
                }
                .settingsAnchor(.appearanceShowProgress)
                SettingsRow(String(localized: "书架样式"), stackWhenNarrow: true) {
                    YYSegments(
                        items: [
                            (ShelfViewStyle.grid, String(localized: "封面")),
                            (.list, String(localized: "列表")),
                            (.spine, String(localized: "书脊")),
                        ],
                        selection: Binding(get: { ShelfViewStyle.of(viewStyleRaw) }, set: { viewStyleRaw = $0.rawValue }),
                        small: true
                    )
                    .frame(minWidth: 180).fixedSize()
                }
                .settingsAnchor(.appearanceShelfStyle)
                SettingsRow(String(localized: "浅木层板"), detail: String(localized: "为书架每排加上浅木层板与柔和投影")) {
                    SettingsSwitch(isOn: $woodLedge)
                }
                .settingsAnchor(.appearanceWoodLedge)
            }
            if LiquidGlass.supported {
                SettingsCard {
                    SettingsRow(String(localized: "液态玻璃效果"), detail: String(localized: "浮动工具栏与提示条使用系统液态玻璃，关闭则为毛玻璃")) {
                        SettingsSwitch(isOn: $liquid)
                    }
                    .settingsAnchor(.appearanceLiquidGlass)
                }
            }
            Spacer(minLength: 0)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFontRow.changed)) { _ in fontRow = UIFontRow.ids() }
        .onChange(of: mode) { AppAppearance.apply() }
        .onChange(of: iconID) { AppIconChoice.applyMacDockIcon() }
    }

    private func removeUIFontFromRow(_ id: String) {
        UIFontRow.remove(id)
        fontRow = UIFontRow.ids()
        if typography.fontID == id {
            typography.setFont(UITypography.defaultFontID)
        }
    }

    private func iconChoice(_ option: AppIconChoice) -> some View {
        AppearanceIconTile(
            option: option,
            selected: activeIcon == option,
            accent: tint.accent,
            dark: scheme == .dark
        ) {
            guard option != activeIcon else { return }
            iconID = option.id
            AppIconChoice.applyMacDockIcon(for: option)
        }
    }

    private func modeChoice(_ m: AppAppearance) -> some View {
        AppearanceModeTile(
            mode: m,
            selected: mode == m,
            accent: tint.accent
        ) {
            mode = m
        }
    }

    private static let lightEnv: EnvironmentValues = EnvironmentValues().with(\.colorScheme, .light)

    private func tintChoice(_ t: YYTint) -> some View {
        let on = tintID == t.id
        let swatchColor = Color(t.accent.resolve(in: Self.lightEnv))
        return VStack(spacing: 6) {
            Circle()
                .fill(swatchColor)
                .frame(width: 26, height: 26).padding(3)
                .overlay(Circle().strokeBorder(on ? t.accent : .clear, lineWidth: 2))
                .animation(YYMotion.quick, value: on)
            Text(t.name).font(.yy(size: 11.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
        }
        .contentShape(.rect)
        .onTapGesture { tintID = t.id }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(t.name)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { tintID = t.id }
    }

    private func customTintChoice() -> some View {
        let on = tint.isCustom
        let activeSwatch = Color(tint.accent.resolve(in: Self.lightEnv))
        return VStack(spacing: 6) {
            Circle()
                .fill(
                    AngularGradient(
                        colors: [
                            Color(hex: "#E86A5E"), Color(hex: "#E8B05C"), Color(hex: "#5DBB88"),
                            Color(hex: "#4B9CE2"), Color(hex: "#9B72CF"), Color(hex: "#E86A5E"),
                        ],
                        center: .center
                    )
                )
                .frame(width: 26, height: 26)
                .overlay {
                    if on {
                        Circle()
                            .fill(activeSwatch)
                            .frame(width: 15, height: 15)
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .padding(3)
                .overlay(Circle().strokeBorder(on ? tint.accent : .clear, lineWidth: 2))
                .animation(YYMotion.quick, value: on)
            Text("自选")
                .font(.yy(size: 11.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
        }
        .contentShape(.rect)
        .onTapGesture {
            let hex = tint.isCustom ? tint.id : lastCustomTint
            customTintColor = Color(hex: hex)
            customTintOpen = true
        }
        .popover(isPresented: $customTintOpen, arrowEdge: .bottom) {
            HStack(spacing: 10) {
                Text("自定义主题色").font(.yy(size: 12, weight: .medium)).foregroundStyle(YYColor.t1)
                ColorPicker("", selection: Binding(
                    get: { customTintColor },
                    set: { next in
                        customTintColor = next
                        let hex = YYHexColor.hexString(from: next)
                        if lastCustomTint != hex { lastCustomTint = hex }
                        if tintID != hex { tintID = hex }
                    }
                ), supportsOpacity: false)
                .labelsHidden()
            }
            .padding(12)
        }
        .help(on ? "\(String(localized: "自定义主题色")) \(tint.id)" : String(localized: "自定义主题色"))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("自定义主题色"))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            let hex = tint.isCustom ? tint.id : lastCustomTint
            customTintColor = Color(hex: hex)
            customTintOpen = true
        }
    }
}

/// Isolated tile so hovering an icon only invalidates that tile and reuses a cached 104px bitmap
/// instead of synchronously decoding 512×512 16-bit PNGs on MainActor.
private struct AppearanceIconTile: View {
    let option: AppIconChoice
    let selected: Bool
    let accent: Color
    let dark: Bool
    let action: () -> Void
    @State private var hovered = false
    @State private var thumb: CGImage?

    private static let cache = NSCache<NSString, CGImage>()

    private static func cachedThumb(for assetName: String) -> CGImage? {
        cache.object(forKey: assetName as NSString)
    }

    @concurrent nonisolated private static func decodeThumb(assetName: String) async -> CGImage? {
        guard let nsImage = NSImage(named: assetName) else { return nil }
        let px = 104
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        var rect = CGRect(x: 0, y: 0, width: px, height: px)
        guard let cg = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: rect)
        return ctx.makeImage()
    }

    var body: some View {
        let strokeColor: Color = selected ? accent : (hovered ? YYColor.line : .clear)
        let strokeWidth: CGFloat = selected ? 1.75 : 1
        let shownThumb = thumb ?? Self.cachedThumb(for: option.previewAssetName)
        VStack(spacing: 6) {
            Group {
                if let shownThumb {
                    Image(decorative: shownThumb, scale: 2)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(YYColor.inset)
                }
            }
            .frame(width: 52, height: 52)
            .shadow(
                color: dark ? .clear : Color.black.opacity(0.14),
                radius: 1,
                x: 0,
                y: 0.5
            )
            .padding(3)
            .overlay(
                RoundedRectangle(cornerRadius: 16.5, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: strokeWidth)
            )
            Text(option.title)
                .font(.yy(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected || hovered ? YYColor.t1 : YYColor.t2)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .onTapGesture(perform: action)
        .onHover { hovered = $0 }
        .task(id: option.previewAssetName) {
            let name = option.previewAssetName
            if let hit = Self.cachedThumb(for: name) {
                thumb = hit
                return
            }
            if let decoded = await Self.decodeThumb(assetName: name) {
                Self.cache.setObject(decoded, forKey: name as NSString)
                thumb = decoded
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(option.title)
        .accessibilityHint(selected ? String(localized: "当前正在使用的应用图标") : String(localized: "点击切换应用图标"))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { action() }
        .accessibilityIdentifier("appearance.icon.\(option.id)")
    }
}

private struct AppearanceModeTile: View {
    let mode: AppAppearance
    let selected: Bool
    let accent: Color
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let strokeColor: Color = selected ? accent : (hovered ? YYColor.line : .clear)
        let strokeWidth: CGFloat = selected ? 1.75 : 1
        VStack(spacing: 6) {
            ModeThumbnail(mode: mode, accent: accent)
                .frame(width: 84, height: 54)
                .padding(2.5)
                .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(strokeColor, lineWidth: strokeWidth))
            Text(mode.title)
                .font(.yy(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected || hovered ? YYColor.t1 : YYColor.t2)
                // 跟随系统 on one line, not broken in two under its picture.
                .fixedSize()
        }
        .contentShape(.rect)
        .onTapGesture(perform: action)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { action() }
    }
}

private extension EnvironmentValues {
    func with<V>(_ path: WritableKeyPath<EnvironmentValues, V>, _ value: V) -> EnvironmentValues {
        var copy = self
        copy[keyPath: path] = value
        return copy
    }
}

/// 三帧缩略书页: miniature warm/night book leaves for 浅色, 深色, and a diagonal split for 跟随系统.
private struct ModeThumbnail: View {
    let mode: AppAppearance
    let accent: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            switch mode {
            case .light:
                fullLeaf(dark: false)
            case .dark:
                fullLeaf(dark: true)
            case .system:
                splitLeaf
            }
        }
        .clipShape(.rect(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(scheme == .dark || mode == .dark ? Color.white.opacity(0.12) : Color(yy: YYRGBA(42, 43, 46, 0.11)), lineWidth: 0.5)
        )
    }

    private func fullLeaf(dark: Bool) -> some View {
        let bg = dark ? Color(yy: YYRGBA(29, 30, 33)) : Color(yy: YYRGBA(246, 243, 235))
        let titleInk = dark ? Color(yy: YYRGBA(237, 237, 238, 0.84)) : Color(yy: YYRGBA(42, 43, 46, 0.76))
        let rule = dark ? Color(yy: YYRGBA(154, 152, 149, 0.44)) : Color(yy: YYRGBA(138, 134, 130, 0.38))

        return ZStack(alignment: .topLeading) {
            bg
            LinearGradient(
                colors: [.black.opacity(dark ? 0.30 : 0.05), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 4.5)
            .frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 5.5) {
                Capsule().fill(titleInk).frame(width: 24, height: 3)
                VStack(alignment: .leading, spacing: 3.5) {
                    Capsule().fill(rule).frame(width: 50, height: 2)
                    Capsule().fill(rule).frame(width: 46, height: 2)
                    Capsule().fill(rule).frame(width: 34, height: 2)
                }
            }
            .padding(.leading, 12)
            .padding(.top, 12)

            Capsule()
                .fill(rule.opacity(0.7))
                .frame(width: 10, height: 1.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.leading, 12)
                .padding(.bottom, 8)

            UnevenRoundedRectangle(bottomLeadingRadius: 1.2, bottomTrailingRadius: 1.2)
                .fill(accent.opacity(dark ? 0.88 : 0.78))
                .frame(width: 3.5, height: 8.5)
                .frame(maxWidth: .infinity, alignment: .topTrailing)
                .padding(.trailing, 8)
        }
    }

    private var splitLeaf: some View {
        ZStack {
            fullLeaf(dark: false)
            fullLeaf(dark: true)
                .clipShape(DiagonalSplitHalf())
            DiagonalSplitRule()
                .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
        }
    }
}

private nonisolated struct DiagonalSplitHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX + rect.width * 0.60, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.40, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

private nonisolated struct DiagonalSplitRule: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX + rect.width * 0.60, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.40, y: rect.maxY))
        }
    }
}

// MARK: - 阅读

/// The settings every book uses unless it keeps its own (只用于这本书 under Aa).
private struct ReadingSettings: View {
    let library: Library
    @State private var settings: ReaderSettings
    @State private var defaultScript: Script?

    init(library: Library) {
        self.library = library
        _settings = State(initialValue: library.cachedReaderSettings())
    }
    @AppStorage("reader.twoColumns") private var twoColumns = true
    @AppStorage(PageTurnPrefs.key) private var pageTurnRaw = PageTurn.slide.rawValue
    @AppStorage(PageTurnPrefs.tapZoneKey) private var tapTurnZoneRaw = TapTurnZone.horizontal.rawValue
    @AppStorage(PageTurnPrefs.tapSwapKey) private var tapTurnSwap = false
    @AppStorage(PageTurnPrefs.soundKey) private var pageTurnSound = false
    @AppStorage(PageTurnPrefs.soundStyleKey) private var pageTurnSoundStyleRaw = PageTurnSoundStyle.softPaper.rawValue
    @AppStorage(ImmersivePrefs.lineKey) private var immersiveLine = true
    @AppStorage(ImmersivePrefs.marksKey) private var immersiveMarks = false
    @AppStorage(ImmersivePrefs.hintsKey) private var immersiveHints = true
    @AppStorage(ImmersivePrefs.alwaysKey) private var immersiveAlways = false
    @AppStorage(ImmersivePrefs.stillKey) private var immersiveStill = true
    @AppStorage(ImmersivePrefs.progressKey) private var immersiveProgress = true
    @AppStorage(ImmersivePrefs.chapterMetaKey) private var hideChapterMeta = false
    @AppStorage(ImmersivePrefs.footerKey) private var hideFooter = false
    @AppStorage(ImmersivePrefs.normalHairlineKey) private var showNormalHairline = false
    @AppStorage(MacReaderCapsulePrefs.pinnedKey) private var capsulePinned = false
    @AppStorage(ReaderFooterMode.storageKey) private var footerModeRaw = ReaderFooterMode.bookPage.rawValue
    @AppStorage(ChapterSummaryPrefs.showAtTopKey) private var showChapterSummaryAtTop = true
    @State private var row = FontRow.ids()
    @State private var fontBook = false
    @State private var editingPaper: PaperDraft?
    @State private var previewPaper: CustomPaper?
    @State private var renamingPaper: CustomPaper?
    @State private var newPaperName = ""
    @State private var confirming: YYConfirm?
    @State private var colorRulesShown = false
    @State private var colorRuleCount = 0

    var body: some View {
        let resolved = PaperAppearance.shared.resolve(settings)
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                // The papers and fonts as tiles, so each is seen before it's chosen.
                tiles(String(localized: "纸色"), columns: YYPaper.all.count, trailing: {
                    HStack(spacing: 8) {
                        Text("跟随外观").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                        SettingsSwitch(isOn: Binding(
                            get: { PaperAppearance.shared.follow },
                            set: { PaperAppearance.shared.setFollow($0, in: settings) { change($0) } }
                        ))
                    }
                }) {
                    ForEach(YYPaper.all) { paper in
                        SettingsPaperTile(paper: paper, texture: paper.hasNoiseTexture ? .grain : .none, name: paper.name, selected: resolved.choiceID == paper.id) {
                            if let id = Paper(id: paper.id) {
                                PaperAppearance.shared.pick(preset: id, in: settings) { change($0) }
                            }
                        }
                    }
                    ForEach(Papers.shared.list, id: \.id) { mine in
                        SettingsPaperTile(
                            paper: Papers.shared.tokens(for: mine.id) ?? YYPaper(custom: mine),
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
                .settingsAnchor(.readingPaper)
                // 字体: the built-in three, the faces picked before, and 更多字体 for the rest.
                tiles(String(localized: "字体"), columns: 5) {
                    ForEach(FontShelf.builtIn + row, id: \.self) { id in
                        FontTile(id: id, selected: FontShelf.id(of: settings) == id, pick: { useFace(id) },
                                 remove: FontShelf.builtIn.contains(id) ? nil : { removeFromRow(id) })
                    }
                    MoreFontsTile { fontBook = true }
                }
                .animation(YYMotion.layout, value: row)
                .settingsAnchor(.readingFont)
                #if DEBUG
                // `-debugFontBook 1` opens 字样册.
                .task { if UserDefaults.standard.bool(forKey: "debugFontBook") { try? await Task.sleep(for: .seconds(0.6)); fontBook = true } }
                #endif
                .sheet(isPresented: $fontBook) {
                    FontBook(choose: { id in
                        FontRow.add(id)
                        row = FontRow.ids()
                        useFace(id)
                    }, current: FontShelf.id(of: settings))
                    .paperWindow()
                }
                SettingsRow(String(localized: "字号"), stackWhenNarrow: true) {
                    HStack(spacing: 10) {
                        Slider(value: Binding(get: { settings.fontSize }, set: { v in change { $0.fontSize = v.rounded() } }),
                               in: TypesetCard.sizes)
                            .frame(width: 180)
                        Text("\(Int(settings.fontSize))").monospacedDigit().foregroundStyle(YYColor.t2).frame(width: 22)
                    }
                }
                .settingsAnchor(.readingFontSize)
                SettingsRow(String(localized: "字重"), stackWhenNarrow: true) {
                    YYSegments(
                        items: TypesetCard.weightItems,
                        selection: Binding(
                            get: { TypesetCard.normalizeWeight(settings.fontWeight) },
                            set: { v in change { $0.fontWeight = v } }
                        ),
                        small: true
                    )
                    .frame(minWidth: 210).fixedSize()
                }
                SettingsRow(String(localized: "书籍的简繁"), detail: String(localized: "已有的书和新加入的书都会按此显示，单本书可在阅读页 Aa 里单独调整"), stackWhenNarrow: true) {
                    YYSegments(
                        items: [(Script?.none, String(localized: "原样")), (.some(.simplified), String(localized: "简体")), (.some(.traditional), String(localized: "繁體"))],
                        selection: Binding(
                            get: { defaultScript },
                            set: { setDefaultScript($0) }
                        ),
                        small: true
                    )
                    .frame(minWidth: 170).fixedSize()
                }
                .settingsAnchor(.readingScript)
                SettingsRow(String(localized: "行距"), stackWhenNarrow: true) {
                    YYSegments(items: [(Double?.some(1.6), String(localized: "紧凑")), (nil, String(localized: "适中")), (.some(2.2), String(localized: "宽松"))],
                               selection: Binding(get: { settings.lineHeight }, set: { v in change { $0.lineHeight = v } }), small: true)
                        .frame(minWidth: 160).fixedSize()
                }
                .settingsAnchor(.readingLineHeight)
                SettingsRow(String(localized: "边距"), stackWhenNarrow: true) {
                    YYSegments(
                        items: TypesetCard.marginItems,
                        selection: Binding(
                            get: { settings.insets?.left == nil ? TypesetCard.normalizeBodyWidth(settings.bodyWidth) : -1 },
                            set: { v in change { $0.bodyWidth = v; $0.insets?.left = nil; $0.insets?.right = nil } }
                        ),
                        small: true
                    )
                    .frame(minWidth: 160).fixedSize()
                }
                .settingsAnchor(.readingMargin)
            }
            SettingsCard {
                SettingsRow(String(localized: "排版方向"), detail: String(localized: "竖排书自动从右向左翻页"), stackWhenNarrow: true) {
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
                    .frame(minWidth: 196).fixedSize()
                }
                .settingsAnchor(.readingWritingDirection)
                SettingsRow(String(localized: "翻页方式"), stackWhenNarrow: true) {
                    YYSegments(items: [(LayoutMode.paginated, String(localized: "左右翻页")), (.scrolled, String(localized: "上下滚动"))],
                               selection: Binding(get: { settings.mode }, set: { v in change { $0.mode = v } }), small: true)
                        .frame(minWidth: 160).fixedSize()
                }
                .settingsAnchor(.readingLayoutMode)
                if settings.mode == .paginated {
                    SettingsRow(String(localized: "翻页动画"), stackWhenNarrow: true) {
                        YYSegments(
                            items: [
                                (PageTurn.slide, String(localized: "滑动")),
                                (.cover, String(localized: "覆盖")),
                                (.curl, String(localized: "仿真")),
                                (.none, String(localized: "无动画")),
                            ],
                            selection: Binding(get: { PageTurn.of(pageTurnRaw) }, set: { pageTurnRaw = $0.rawValue }),
                            small: true
                        )
                        .frame(minWidth: 224).fixedSize()
                    }
                    .settingsAnchor(.readingPageTurnAnimation)
                    SettingsRow(String(localized: "点击翻页"), stackWhenNarrow: true) {
                        YYSegments(
                            items: TapTurnZone.allCases.map { ($0, $0.title) },
                            selection: Binding(get: { TapTurnZone.of(tapTurnZoneRaw) }, set: { PageTurnPrefs.setTapZone($0) }),
                            small: true
                        )
                        .frame(minWidth: 196).fixedSize()
                    }
                    .settingsAnchor(.readingTapTurnZone)
                    if TapTurnZone.of(tapTurnZoneRaw) != .vertical {
                        SettingsRow(String(localized: "左右点击互换"), detail: String(localized: "点击左侧翻到下一页，适合左手阅读")) {
                            SettingsSwitch(
                                isOn: Binding(get: { tapTurnSwap }, set: { PageTurnPrefs.setTapSwap($0) })
                            )
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsRow(String(localized: "翻页音效"), detail: String(localized: "手动翻页时播放，朗读时自动静音")) {
                            SettingsSwitch(
                                isOn: Binding(
                                    get: { pageTurnSound },
                                    set: { next in
                                        pageTurnSound = next
                                        if next { PageTurnSound.shared.previewSelection(pageTurnSoundStyleRaw) }
                                    }
                                )
                            )
                        }
                        if pageTurnSound {
                            PageTurnSoundStyleGrid(
                                selectedRaw: $pageTurnSoundStyleRaw,
                                showSubtitle: true,
                                compact: false,
                                eink: EInk.on
                            )
                            .padding(.horizontal, 14)
                            .padding(.bottom, 12)
                            .transition(.opacity)
                        }
                    }
                    .animation(YYMotion.standard, value: pageTurnSound)
                    .settingsAnchor(.readingPageTurnSound)
                }
                SettingsRow(String(localized: "宽窗口下双栏显示"), detail: String(localized: "左右并排显示两页")) {
                    SettingsSwitch(isOn: $twoColumns)
                }
                .settingsAnchor(.readingTwoColumns)
                SettingsRow(String(localized: "锁定底部胶囊"), detail: String(localized: "关闭后指针移至底部唤出，移开自动隐藏")) {
                    SettingsSwitch(isOn: $capsulePinned)
                }
                .settingsAnchor(.readingCapsulePinned)
                SettingsRow(String(localized: "底栏显示"), detail: String(localized: "页面底部的阅读进度展示方式"), stackWhenNarrow: true) {
                    YYSegments(
                        items: ReaderFooterMode.allCases.map { ($0, $0.shortLabel) },
                        selection: Binding(
                            get: { ReaderFooterMode.of(footerModeRaw) },
                            set: { footerModeRaw = $0.rawValue }
                        ),
                        small: true
                    )
                    .frame(minWidth: 168).fixedSize()
                }
                SettingsRow(String(localized: "章首显示摘要"), detail: String(localized: "在每章开头显示 AI 生成的章节梗概")) {
                    SettingsSwitch(
                        isOn: Binding(
                            get: { showChapterSummaryAtTop },
                            set: { ChapterSummaryPrefs.setShowAtTop($0) }
                        )
                    )
                }
                SettingsRow(String(localized: "两端对齐")) {
                    SettingsSwitch(isOn: Binding(get: { settings.justify ?? true }, set: { v in change { $0.justify = v } }))
                }
                .settingsAnchor(.readingJustify)
                SettingsRow(String(localized: "首行缩进两字")) {
                    SettingsSwitch(isOn: Binding(get: { settings.indent ?? true }, set: { v in change { $0.indent = v } }))
                }
                .settingsAnchor(.readingIndent)
                SettingsRow(String(localized: "中文标点挤压"), detail: String(localized: "收紧连续标点的留白")) {
                    SettingsSwitch(isOn: Binding(get: { settings.compress }, set: { v in change { $0.compress = v } }))
                }
                .settingsAnchor(.readingCompressPunctuation)
                SettingsRow(String(localized: "着色规则"), detail: String(localized: "按符号、词句或正则给正文着色，如修改“”内对话颜色")) {
                    Button {
                        colorRulesShown = true
                    } label: {
                        YYOpenLabel(colorRuleCount > 0 ? String(localized: "\(colorRuleCount) 条生效") : String(localized: "设置规则"))
                    }
                    .lineLimit(1).fixedSize()
                }
                .settingsAnchor(.readingColorRules)
            }
            SettingsHeading(String(localized: "书页显示"))
            SettingsCard {
                SettingsRow(String(localized: "显示章首读/听时长"), detail: String(localized: "在章节标题下方显示预计读、听分钟数")) {
                    SettingsSwitch(isOn: Binding(
                        get: { !hideChapterMeta },
                        set: {
                            hideChapterMeta = !$0
                            NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
                        }
                    ))
                }
                SettingsRow(String(localized: "显示底部章节与页码"), detail: String(localized: "在页面底部显示章节标题与阅读进度")) {
                    SettingsSwitch(isOn: Binding(get: { !hideFooter }, set: { hideFooter = !$0 }))
                }
                SettingsRow(String(localized: "显示底部进度细线"), detail: String(localized: "在页面底边显示一条极细进度线")) {
                    SettingsSwitch(isOn: $showNormalHairline)
                }
            }
            SettingsHeading(String(localized: "沉浸阅读"))
            SettingsCard {
                SettingsRow(String(localized: "进入与退出"), detail: String(localized: "全屏隐藏界面，指针移至底部唤出控制栏")) {
                    Text("⌃⌘F 或 Esc").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                        .lineLimit(1).fixedSize()
                }
                .settingsAnchor(.readingImmersiveShortcut)
                SettingsRow(String(localized: "打开书籍时自动进入")) { SettingsSwitch(isOn: $immersiveAlways) }
                    .settingsAnchor(.readingImmersiveAlways)
                SettingsRow(String(localized: "沉浸时隐藏底部进度"), detail: String(localized: "沉浸阅读时隐藏底部页码与剩余时间")) {
                    SettingsSwitch(isOn: $immersiveProgress)
                }
                SettingsRow(String(localized: "沉浸时保留底部细线"), detail: String(localized: "沉浸阅读隐藏底部进度后保留极细进度线")) { SettingsSwitch(isOn: $immersiveLine) }
                    .settingsAnchor(.readingImmersiveLine)
                SettingsRow(String(localized: "隐藏划线与想法"), detail: String(localized: "退出沉浸后恢复显示")) { SettingsSwitch(isOn: $immersiveMarks) }
                    .settingsAnchor(.readingImmersiveMarks)
                SettingsRow(String(localized: "隐藏书伴提示与难词注释")) { SettingsSwitch(isOn: $immersiveHints) }
                    .settingsAnchor(.readingImmersiveHints)
                SettingsRow(String(localized: "关闭翻页动画"), detail: String(localized: "直接切换整页，无滑动过渡")) { SettingsSwitch(isOn: $immersiveStill) }
                    .settingsAnchor(.readingImmersiveStill)
                SettingsRow(String(localized: "专注模式联动"), detail: String(localized: "在系统「阅读」专注模式中关联语阅")) {
                    Button {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension") { NSWorkspace.shared.open(url) }
                    } label: {
                        YYOpenLabel(String(localized: "专注模式设置"))
                    }
                    .lineLimit(1).fixedSize()
                }
                .settingsAnchor(.readingFocusMode)
            }
            Spacer(minLength: 0)
        }
        .task {
            let core = library.core
            let (loadedScript, loadedColorRules) = await Self.loadReadingExtras(core)
            guard !Task.isCancelled else { return }
            if defaultScript != loadedScript { defaultScript = loadedScript }
            if colorRuleCount != loadedColorRules { colorRuleCount = loadedColorRules }
        }
        .onReceive(NotificationCenter.default.publisher(for: .colorRulesChanged)) { _ in
            let core = library.core
            Task {
                let count = await Self.countActiveColorRules(core)
                if colorRuleCount != count { colorRuleCount = count }
            }
        }
        .sheet(isPresented: $colorRulesShown) {
            ColorRulesView(core: library.core, bookID: nil, bookTitle: nil, done: {
                colorRulesShown = false
            })
            .buttonStyle(.automatic)
        }
        .onReceive(NotificationCenter.default.publisher(for: FontRow.changed)) { _ in row = FontRow.ids() }
        // 撤销 in 最近改过 writes the old value back.
        .onReceive(NotificationCenter.default.publisher(for: .readerSettingsChanged)) { note in
            let next = library.cachedReaderSettings(refresh: (note.object as AnyObject?) !== library)
            if settings != next { settings = next }
        }
        .sheet(item: $editingPaper, onDismiss: { previewPaper = nil }) { draft in
            VStack(alignment: .leading, spacing: 12) {
                ReadingSample(settings: settings, preview: previewPaper ?? draft.paper, compact: true)
                PaperEditor(draft: draft.paper, backTitle: String(localized: "取消"), onPreview: { previewPaper = $0 }) { saved in
                    editingPaper = nil
                    previewPaper = nil
                    if let saved { choosePaper(saved) }
                }
            }
            .padding(16)
            .frame(width: 340)
            .paperWindow()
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

    /// A titled row of tiles in the card: what it is on top, the choices filling the width.
    private func tiles<Content: View>(_ title: String, detail: String? = nil, columns: Int, @ViewBuilder content: () -> Content) -> some View {
        tiles(title, detail: detail, columns: columns, trailing: { EmptyView() }, content: content)
    }

    private func tiles<Trailing: View, Content: View>(_ title: String, detail: String? = nil, columns: Int,
                                                      @ViewBuilder trailing: () -> Trailing,
                                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.yy(size: 12.5, weight: .medium)).foregroundStyle(YYColor.t1)
                    if let detail { Text(detail).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3) }
                }
                Spacer(minLength: 8)
                trailing()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) { content() }
        }
        .padding(16)
    }

    /// A face chosen: in the settings now, downloading if it must (the page reads in the built-in
    /// face of its kind until it's here).
    private func useFace(_ id: String) {
        change { FontShelf.shared.apply(id, to: &$0) }
        FontShelf.shared.ensure(id)
    }

    private func removeFromRow(_ id: String) {
        FontRow.remove(id)
        row = FontRow.ids()
        if FontShelf.id(of: settings) == id {
            let fallback = switch FontShelf.shared.kind(id) {
            case .song, .fang: "serif"
            case .kai, .hand: "kai"
            case .hei: "system"
            }
            useFace(fallback)
        }
    }

    private func setDefaultScript(_ script: Script?) {
        guard script != defaultScript else { return }
        defaultScript = script
        try? library.core.setDefaultScript(script: script)
        NotificationCenter.default.post(name: .replaceRulesChanged, object: nil)
    }

    @concurrent nonisolated private static func loadReadingExtras(_ core: YuyueCore) async -> (Script?, Int) {
        let script = try? core.defaultScript()
        let colorCount = ((try? core.colorRules(book: nil)) ?? []).filter(\.enabled).count
        return (script, colorCount)
    }

    @concurrent nonisolated private static func countActiveColorRules(_ core: YuyueCore) async -> Int {
        ((try? core.colorRules(book: nil)) ?? []).filter(\.enabled).count
    }

    private func change(_ edit: (inout ReaderSettings) -> Void) {
        var new = settings
        edit(&new)
        guard new != settings else { return }
        SettingsLog.shared.reader(from: settings, to: new)
        settings = new
        library.updateCachedReaderSettings(new)
        try? library.core.setReaderSettings(settings: new)
        NotificationCenter.default.post(name: .readerSettingsChanged, object: library)
    }
}

// MARK: - 朗读: MacVoicePicker.swift

// MARK: - 书伴

// MARK: - 数据

/// A line under a card, on the cards' one left edge: what to know, never something to click.
struct SettingsNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.yy(size: 11)).lineSpacing(2).foregroundStyle(YYColor.t3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
    }
}

/// 数据快照 and 导出阅读记录, as on iPhone: what goes in and how big, 生成快照,
/// 导入快照…, and the ones made before.
private struct DataSettings: View {
    let library: Library
    @State private var snapshots: Snapshots
    @State private var exporting = false
    @State private var importing: Importing?
    @State private var confirming: YYConfirm?

    struct Importing: Identifiable {
        let url: URL
        let info: SnapshotInfo
        var id: URL { url }
    }

    init(library: Library) {
        self.library = library
        _snapshots = State(initialValue: Snapshots(library: library))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(String(localized: "生成快照"))
            SettingsCard {
                part(String(localized: "进度和书签"), count: snapshots.counts.map { Snapshots.books($0.read) }, \.progress)
                part(String(localized: "笔记"), count: snapshots.counts.map { Snapshots.items($0.notes) }, \.notes)
                part(String(localized: "生词"), count: snapshots.counts.map { Snapshots.words($0.words) }, \.words)
                part(String(localized: "设置和替换规则"), count: nil, \.settings)
                part(String(localized: "书文件"), count: snapshots.counts.map { Snapshots.size($0.fileBytes) }, \.files)
                HStack(spacing: 12) {
                    (Text(snapshots.parts.files ? String(localized: "含书文件 · 约 ") : String(localized: "不含书文件 · 约 "))
                        + Text(snapshots.counts == nil ? "…" : StorageSettings.size(snapshots.estimate)).fontWeight(.semibold).foregroundStyle(YYColor.t1))
                        .font(.yy(size: 12).monospacedDigit()).foregroundStyle(YYColor.t3)
                    if let problem = snapshots.problem {
                        Text(problem).font(.yy(size: 11.5)).foregroundStyle(YYColor.danger).lineLimit(2)
                    }
                    Spacer()
                    Button { pick() } label: { YYOpenLabel(String(localized: "导入快照")) }
                        .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                    Button {
                        Task { await snapshots.make() }
                    } label: {
                        if snapshots.making { ProgressView().controlSize(.small) } else { Text("生成快照") }
                    }
                    .buttonStyle(YYButtonStyle(kind: .main, size: .small))
                    .disabled(snapshots.making)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }
            .settingsAnchor(.dataSnapshots, card: true)
            SettingsCard {
                SettingsRow(String(localized: "快照超出大小上限时")) { policyMenu }
            }
            SettingsCard {
                SettingsRow(String(localized: "导出阅读记录"), detail: String(localized: "导出想读、在读、读完状态与完成日期（CSV），可导入 Goodreads 或 StoryGraph")) {
                    Button { exporting = true } label: { YYOpenLabel(String(localized: "导出")) }
                        .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                        .lineLimit(1).fixedSize()
                }
                .settingsAnchor(.dataReadingExport)
            }
            if !snapshots.saved.isEmpty {
                SettingsHeading(String(localized: "历史快照"))
                SettingsCard {
                    ForEach(snapshots.saved) { s in
                        SettingsRow(Snapshots.when(s.about.madeAt),
                                    detail: ([Snapshots.from(s.about)] + (s.about.parts.files ? [String(localized: "含书文件")] : []) + [Snapshots.size(s.about.bytes)]).joined(separator: " · ")) {
                            HStack(spacing: 8) {
                                Button("导入") { open(s.url) }
                                ShareLink(item: s.url) { Image(systemName: "square.and.arrow.up").font(.yy(size: 12)) }
                                    .help("分享")
                            }
                            .lineLimit(1).fixedSize()
                        }
                        .contextMenu {
                            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([s.url]) }
                            Divider()
                            Button("删除…", role: .destructive) {
                                confirming = YYConfirm(title: String(localized: "删除这份快照？"),
                                                       message: String(localized: "\(Snapshots.when(s.about.madeAt)) 生成的快照文件将被删除，当前书库数据不受影响。"),
                                                       button: String(localized: "删除")) { snapshots.delete(s) }
                            }
                        }
                    }
                }
            }
            SettingsNote(String(localized: "快照为单个 .yuyue 文件，在各端设备上的语阅中打开即可恢复书库。"))
            Spacer(minLength: 0)
        }
        .task { await snapshots.load() }
        .onReceive(NotificationCenter.default.publisher(for: .snapshotsChanged)) { note in
            if note.object as AnyObject? !== snapshots { Task { await snapshots.load() } }
        }
        // The sheets keep their own buttons, not 设置's words.
        .sheet(isPresented: $exporting) { ReadingExportSheet(library: library).buttonStyle(.automatic) }
        .sheet(item: $importing) { SnapshotImportSheet(snapshots: snapshots, url: $0.url, info: $0.info).buttonStyle(.automatic) }
        .yyConfirm($confirming)
    }

    private func part(_ title: String, count: String?, _ key: WritableKeyPath<SnapshotParts, Bool>) -> some View {
        SettingsRow(title, detail: count) {
            SettingsSwitch(isOn: Binding { snapshots.parts[keyPath: key] } set: { snapshots.parts[keyPath: key] = $0 })
        }
    }

    private var policyMenu: some View {
        Menu {
            ForEach(Array(Snapshots.policyOptions.enumerated()), id: \.offset) { _, option in
                Button {
                    snapshots.setPolicy(option)
                } label: {
                    if snapshots.policy == option {
                        Label(Snapshots.policyTitle(option), systemImage: "checkmark")
                    } else {
                        Text(Snapshots.policyTitle(option))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(Snapshots.policyTitle(snapshots.policy))
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(YYColor.inset, in: .capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text(String(localized: "快照超出大小上限时")))
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.yuyueSnapshot]
        panel.prompt = String(localized: "导入")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    private func open(_ url: URL) {
        do {
            let (local, info) = try snapshots.preview(url)
            importing = Importing(url: local, info: info)
        } catch {
            snapshots.problem = Library.message(for: error)
        }
    }
}

// MARK: - 存储

private struct StorageSettings: View {
    let library: Library
    @State private var usage: StorageUsage?
    @State private var cleaning = false
    @State private var confirming: YYConfirm?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("已用空间").font(.yy(size: 13)).foregroundStyle(YYColor.t2)
                        Text(usage.map { Self.size($0.total) } ?? "…")
                            .font(.yy(size: 22, weight: .bold)).monospacedDigit().foregroundStyle(YYColor.t1)
                        Spacer()
                        if let free = usage?.free {
                            Text("本机可用 \(Self.size(free))").font(.yy(size: 11.5)).monospacedDigit().foregroundStyle(YYColor.t3)
                        }
                    }
                    if let usage { bar(usage) }
                }
                .padding(16)
                .settingsAnchor(.storageOverview)
                SettingsRow(String(localized: "最近删除 · \(usage?.deleted.count ?? 0) 本（\(Self.size(usage?.deletedBytes ?? 0))）"),
                            detail: String(localized: "保留 30 天以便恢复，到期自动清理")) {
                    Button("立即清空", role: .destructive) {
                        let n = max(usage?.deleted.count ?? 0, usage?.unpurgedCount ?? 0)
                        confirming = YYConfirm(title: String(localized: "清空最近删除的 \(n) 本书？"),
                                               message: String(localized: "清空后文件将彻底删除，无法恢复。"),
                                               button: String(localized: "立即清空")) { purge() }
                    }
                    .lineLimit(1).fixedSize()
                    .disabled(((usage?.deleted.isEmpty ?? true) && (usage?.unpurgedCount ?? 0) == 0) || cleaning)
                }
                .monospacedDigit()
                .settingsAnchor(.storageDeleted)
                if let deleted = usage?.deleted, !deleted.isEmpty {
                    ForEach(deleted) { item in
                        HStack(spacing: 10) {
                            BookCover(book: item.summary)
                                .frame(width: 24, height: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.summary.title)
                                    .font(.yy(size: 12.5, weight: .medium))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                                if !item.summary.authors.isEmpty {
                                    Text(item.summary.authors.joined(separator: " / "))
                                        .font(.yy(size: 10.5))
                                        .foregroundStyle(YYColor.t3)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(Self.size(item.bytes))
                                .font(.yy(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(YYColor.t2)
                                .lineLimit(1)
                                .fixedSize()
                            Button("恢复") { restore(item.summary) }
                                .lineLimit(1)
                                .fixedSize()
                                .disabled(cleaning)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    }
                }
                if let usage, usage.voiceModelBytes > 0 {
                    SettingsRow(String(localized: "离线朗读模型"), detail: String(localized: "NeuTTS / Kokoro 离线语音模型；移除后可在朗读设置中重新下载")) {
                        HStack(spacing: 10) {
                            Text(Self.size(usage.voiceModelBytes))
                                .font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t2)
                            Button("移除", role: .destructive) {
                                confirming = YYConfirm(title: String(localized: "移除离线朗读模型？"),
                                                       message: String(localized: "移除后将改用系统或云端声音朗读，随时可以在朗读设置中重新下载。"),
                                                       button: String(localized: "移除")) {
                                    let dir = library.dataDir
                                    Task {
                                        await StorageUsage.removeVoiceModelsAsync(in: dir)
                                        KokoroDownload.shared.refresh()
                                        NeuTtsDownload.shared.refresh()
                                        PokkaDownload.shared.refresh()
                                        MiliDownload.shared.refresh()
                                        await measure()
                                    }
                                }
                            }
                            .disabled({
                                if case .downloading = KokoroDownload.shared.phase { return true }
                                if case .downloading = NeuTtsDownload.shared.phase { return true }
                                if PokkaDownload.shared.isDownloadingAny { return true }
                                if MiliDownload.shared.isDownloading { return true }
                                return false
                            }())
                        }
                        .lineLimit(1).fixedSize()
                    }
                }
                if let usage, usage.cohereBytes > 0 {
                    SettingsRow(String(localized: "Cohere 2.0 离线识别模型"), detail: String(localized: "用于播客字幕、说话人分离、静音降噪与有声书转写；移除后可在朗读设置中重新下载")) {
                        HStack(spacing: 10) {
                            Text(Self.size(usage.cohereBytes))
                                .font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t2)
                            Button("移除", role: .destructive) {
                                confirming = YYConfirm(title: String(localized: "移除离线语音识别模型？"),
                                                       message: String(localized: "已生成的播客字幕与有声书文字版不受影响；移除后可随时重新下载。"),
                                                       button: String(localized: "移除")) {
                                    let dir = library.dataDir
                                    Task {
                                        await StorageUsage.removeCohereAsync(in: dir)
                                        await measure()
                                    }
                                }
                            }
                        }
                        .lineLimit(1).fixedSize()
                    }
                }
                SettingsRow(String(localized: "阅读排版缓存"), detail: String(localized: "仅清理章节排版与分句缓存，不影响书籍原文件、进度和笔记，下次打开自动重建")) {
                    HStack(spacing: 10) {
                        Text(Self.size(usage?.sectionCacheClearableBytes ?? 0))
                            .font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t2)
                        Button("清理", role: .destructive) {
                            confirming = YYConfirm(title: String(localized: "清理阅读排版缓存？"),
                                                   message: String(localized: "仅清理章节排版与分句缓存，不影响书籍原文件、进度和笔记，下次打开书籍时会自动重新生成。"),
                                                   button: String(localized: "清理")) {
                                clearSectionCache()
                            }
                        }
                        .disabled((usage?.sectionCacheClearableBytes ?? 0) == 0 || cleaning)
                    }
                    .lineLimit(1).fixedSize()
                }
                SettingsRow(String(localized: "书伴问答缓存"), detail: String(localized: "同章节重复提问直接读取本地缓存，不重复调用模型")) {
                    HStack(spacing: 10) {
                        Text(Self.size(companionBytes))
                            .font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t2)
                        Button("清理", role: .destructive) {
                            confirming = YYConfirm(title: String(localized: "清理书伴问答缓存？"),
                                                   message: String(localized: "将清理此设备保存的书伴问答缓存。"),
                                                   button: String(localized: "清理")) {
                                let dir = companionDir
                                Task {
                                    await Self.clearDir(dir)
                                    companionBytes = await Self.bytesAsync(in: dir)
                                }
                            }
                        }
                        .disabled(companionBytes == 0)
                    }
                    .lineLimit(1).fixedSize()
                }
                SettingsRow(String(localized: "笔记搜索索引"), detail: String(localized: "用于加速全部笔记列表与全局搜索；若章节名或条目未同步，可手动重建")) {
                    HStack(spacing: 10) {
                        if let rebuiltMarkCount {
                            Text("已索引 \(rebuiltMarkCount) 条")
                                .font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t2)
                        }
                        Button("重建索引") {
                            rebuildMarkIndex()
                        }
                        .disabled(rebuildingIndex)
                    }
                    .lineLimit(1).fixedSize()
                }
                .settingsAnchor(.storageCache)
            }
            if let usage, !usage.books.isEmpty {
                SettingsHeading(String(localized: "各书占用空间"))
                SettingsCard {
                    ForEach(usage.books.prefix(12), id: \.id) { b in
                        SettingsRow(b.title) {
                            Text(Self.size(b.bytes)).monospacedDigit().foregroundStyle(YYColor.t2)
                                .lineLimit(1).fixedSize()
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .task {
            async let m: Void = measure()
            companionBytes = await Self.bytesAsync(in: companionDir)
            await m
        }
        .yyConfirm($confirming)
    }

    @State private var companionBytes: Int64 = 0
    @State private var rebuildingIndex = false
    @State private var rebuiltMarkCount: UInt32?
    private var companionDir: URL { library.dataDir.appending(path: "companion", directoryHint: .isDirectory) }

    @concurrent nonisolated private static func bytesAsync(in dir: URL) async -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    @concurrent nonisolated private static func clearDir(_ dir: URL) async {
        try? FileManager.default.removeItem(at: dir)
    }

    private func bar(_ u: StorageUsage) -> some View {
        let parts = u.chartParts(tint: YYTint.standard.fill)
        let visible = parts.filter { $0.1 > 0 }
        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                let gap = CGFloat(max(0, visible.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(visible, id: \.0) { p in
                        Rectangle().fill(p.2)
                            .frame(width: max(3, max(0, g.size.width - gap) * Double(p.1) / Double(max(1, u.total))))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 8)
            .clipShape(.capsule)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], alignment: .leading, spacing: 6) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 5) {
                        Circle().fill(p.2).frame(width: 7, height: 7)
                        Text("\(p.0) \(Self.size(p.1))").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.t2).lineLimit(1)
                    }
                }
            }
        }
    }

    private func measure() async {
        let dir = library.dataDir
        let core = library.core
        let active = Dictionary(library.books.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        usage = await StorageUsage.measure(dir: dir, active: active, core: core)
    }

    private func restore(_ book: BookSummary) {
        library.restoreBook(book)
        Task { await measure() }
    }

    private func clearSectionCache() {
        cleaning = true
        let core = library.core
        Task {
            await StorageUsage.clearSectionCache(core: core)
            await measure()
            cleaning = false
        }
    }

    private func rebuildMarkIndex() {
        rebuildingIndex = true
        let core = library.core
        Task {
            if let count = await MarkIndexStore.rebuild(core: core) {
                rebuiltMarkCount = count
                NotificationCenter.default.post(name: .notesChanged, object: nil)
            }
            rebuildingIndex = false
        }
    }

    private func purge() {
        cleaning = true
        let core = library.core
        Task {
            await Self.purgeOffMain(core)
            await measure()
            cleaning = false
        }
    }

    @concurrent nonisolated private static func purgeOffMain(_ core: YuyueCore) async {
        _ = try? core.purgeDeleted(olderThanMs: 0)
        LinkedSourceAccess.pruneForgotten(using: core)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

#endif

/// 界面 light · dark · following the system, kept in `appearance.mode`.
enum AppAppearance: String, CaseIterable, Identifiable {
    case light, dark, system

    var id: String { rawValue }
    var title: String {
        switch self {
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        case .system: String(localized: "跟随系统")
        }
    }

    static let key = "appearance.mode"

    static var current: AppAppearance {
        UserDefaults.standard.string(forKey: key).flatMap(AppAppearance.init) ?? .system
    }

    #if os(macOS)
    /// Puts every window in the chosen appearance and refreshes the running Dock icon.
    static func apply() {
        switch current {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
        PaperAppearance.shared.refreshAppearance()
        AppIconChoice.applyMacDockIcon()
    }
    #endif

    #if os(iOS)
    var scheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
    #endif
}


/// Where the library's space goes.
nonisolated struct StorageUsage: Sendable {
    struct Book: Sendable {
        let id: String
        let title: String
        let bytes: Int64
    }

    struct DeletedBook: Sendable, Identifiable {
        let summary: BookSummary
        let bytes: Int64
        var id: String { summary.id }
    }

    var total: Int64 = 0
    var free: Int64?
    var books: [Book] = []
    var deleted: [DeletedBook] = []
    var unpurgedCount: Int = 0
    var deletedBytes: Int64 = 0
    var audioBytes: Int64 = 0
    var cohereBytes: Int64 = 0
    var voiceModelBytes: Int64 = 0
    var fontBytes: Int64 = 0
    var sectionCacheBytes: Int64 = 0
    var sectionCacheClearableBytes: Int64 = 0
    var bookBytes: Int64 { books.reduce(0) { $0 + $1.bytes } }
    var otherBytes: Int64 { max(0, total - bookBytes - sectionCacheClearableBytes - deletedBytes - audioBytes - cohereBytes - voiceModelBytes - fontBytes) }

    /// Always show books in the legend, even for an empty library.
    @MainActor func chartParts(tint: Color) -> [(String, Int64, Color)] {
        let books = (String(localized: "书文件"), bookBytes, tint)
        let categories: [(String, Int64, Color)] = [
            (String(localized: "排版缓存"), sectionCacheClearableBytes, YYColor.t2.opacity(0.55)),
            (String(localized: "有声书录音"), audioBytes, tint.opacity(0.6)),
            (String(localized: "朗读模型"), voiceModelBytes, YYColor.t2),
            (String(localized: "识别模型"), cohereBytes, tint.opacity(0.45)),
            (String(localized: "字体"), fontBytes, tint.opacity(0.35)),
            (String(localized: "已删除"), deletedBytes, YYColor.danger.opacity(0.7)),
            (String(localized: "其他"), otherBytes, YYColor.tint),
        ]
        return [books] + categories.filter { $0.1 > 0 }
    }

    @concurrent nonisolated static func measure(dir: URL, active: [String: String], core: YuyueCore? = nil) async -> StorageUsage {
        let deletedBooks = (try? core?.deletedBooks()) ?? []
        let sectionStats: SectionCacheStats?
        #if os(macOS)
        sectionStats = LinkedSourceAccess.withAllAccess { try? core?.sectionCacheStats() }
        #else
        sectionStats = try? core?.sectionCacheStats()
        #endif
        let clearableBookIDs = Set((sectionStats?.clearableEntries ?? []).map(\.bookId))
        var u = measureSync(dir: dir, active: active, deletedBooks: deletedBooks, clearableBookIDs: clearableBookIDs)
        if let sectionStats {
            u.sectionCacheBytes = Int64(sectionStats.totalBytes)
        }
        return u
    }

    @concurrent nonisolated static func clearSectionCache(core: YuyueCore) async {
        #if os(macOS)
        _ = LinkedSourceAccess.withAllAccess {
            try? core.pruneSectionCache(maxBooks: 0, maxBytes: 0)
        }
        #else
        _ = try? core.pruneSectionCache(maxBooks: 0, maxBytes: 0)
        #endif
    }

    nonisolated private static func measureSync(
        dir: URL,
        active: [String: String],
        deletedBooks: [BookSummary],
        clearableBookIDs: Set<String>
    ) -> StorageUsage {
        var u = StorageUsage()
        let baseComps = dir.standardizedFileURL.pathComponents
        let baseCount = baseComps.count
        let cohereFiles = Set(CohereListener.allManagedModelFiles.flatMap { [$0, ".\($0).part"] })
        var bookFileSizes: [String: Int64] = [:]
        var bookCacheSizes: [String: Int64] = [:]
        var modelsBytes: Int64 = 0

        if let e = FileManager.default.enumerator(at: dir.standardizedFileURL, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) {
            for case let item as URL in e {
                let v = try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
                guard v?.isRegularFile == true else { continue }
                let sz = Int64(v?.totalFileAllocatedSize ?? 0)
                u.total += sz
                let comps = item.standardizedFileURL.pathComponents
                guard comps.count > baseCount else { continue }
                switch comps[baseCount] {
                case "books":
                    if comps.count > baseCount + 1 {
                        let id = comps[baseCount + 1]
                        if !id.hasPrefix(".") {
                            let isSectionCache = comps.count > baseCount + 2
                                && (comps[baseCount + 2] == "sections.pak" || comps[baseCount + 2] == "s")
                            if isSectionCache {
                                bookCacheSizes[id, default: 0] += sz
                            } else {
                                bookFileSizes[id, default: 0] += sz
                            }
                        }
                    }
                case "audiobooks":
                    u.audioBytes += sz
                case "models":
                    modelsBytes += sz
                    if comps.count > baseCount + 1 {
                        let top = comps[baseCount + 1]
                        if cohereFiles.contains(top) {
                            u.cohereBytes += sz
                        }
                    }
                case "fonts":
                    u.fontBytes += sz
                default:
                    break
                }
            }
        }
        // Include empty book folders in books/ so deleted count matches previous behavior.
        let booksDir = dir.appending(path: "books", directoryHint: .isDirectory)
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: booksDir.path(percentEncoded: false))) ?? []
        u.deleted = deletedBooks.map {
            let totalSize = (bookFileSizes[$0.id] ?? 0) + (bookCacheSizes[$0.id] ?? 0)
            return DeletedBook(summary: $0, bytes: totalSize)
        }
        for id in ids where !id.hasPrefix(".") {
            let fileSize = bookFileSizes[id] ?? 0
            let cacheSize = bookCacheSizes[id] ?? 0
            if let title = active[id] {
                if clearableBookIDs.contains(id) {
                    u.books.append(Book(id: id, title: title, bytes: fileSize))
                    u.sectionCacheClearableBytes += cacheSize
                } else {
                    u.books.append(Book(id: id, title: title, bytes: fileSize + cacheSize))
                }
            } else {
                u.unpurgedCount += 1
                u.deletedBytes += fileSize + cacheSize
            }
        }
        u.books.sort { $0.bytes > $1.bytes }
        u.voiceModelBytes = max(0, modelsBytes - u.cohereBytes)
        u.free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        return u
    }

    @concurrent nonisolated static func removeCohereAsync(in dir: URL) async {
        removeCohere(in: dir)
    }

    @concurrent nonisolated static func removeVoiceModelsAsync(in dir: URL) async {
        removeVoiceModels(in: dir)
    }

    /// Removes offline Cohere ASR, Silero VAD, and Sortformer diarization models.
    nonisolated static func removeCohere(in dir: URL) {
        CohereListener.deleteModel(dir)
        CohereListener.deleteVad(dir)
        CohereListener.deleteDiarize(dir)
    }

    /// Removes local TTS models (Mili + Pokka + NeuTTS + Kokoro + any legacy model remnants), leaving Cohere ASR untouched.
    nonisolated static func removeVoiceModels(in dir: URL) {
        Task {
            await KokoroEngine.shared.close()
            await NeuTtsEngineHost.shared.close()
            await PokkaEngineHost.shared.close()
            await MiliEngineHost.shared.close()
        }
        let modelsDir = Aligner.folder(dir)
        let targets = [
            MiliModel.folder(dir),
            modelsDir.appending(path: ".\(MiliModel.folderName).zip.part"),
            PokkaModel.folder(dir, tier: .mini),
            modelsDir.appending(path: ".\(PokkaModel.miniFolderName).zip.part"),
            PokkaModel.folder(dir, tier: .standard),
            modelsDir.appending(path: ".\(PokkaModel.standardFolderName).zip.part"),
            NeuTtsModel.folder(dir),
            modelsDir.appending(path: ".\(NeuTtsModel.folderName).zip.part"),
            KokoroModel.folder(dir),
            modelsDir.appending(path: ".\(KokoroModel.folderName).zip.part"),
            modelsDir.appending(path: ".kokoro-stage"),
            // Clean up any legacy model remnants if present on disk.
            modelsDir.appending(path: "live-zipvoice-1"),
            modelsDir.appending(path: ".live-zipvoice-1.zip.part"),
            modelsDir.appending(path: "voices-1"),
            modelsDir.appending(path: ".voices-1.zip.part"),
            modelsDir.appending(path: "MMSAligner.mlmodelc"),
            modelsDir.appending(path: ".MMSAligner.mlmodelc.zip.part"),
        ]
        for url in targets {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

#if os(macOS)
/// 设置 · 通用 · 开机时打开语阅. Shows are written at their time only while 语阅 runs.
struct LoginItemRow: View {
    @State private var status: SMAppService.Status = LoginItem.cached
    @State private var problem: String?

    private var atLogin: Bool { status == .enabled || status == .requiresApproval }
    private var needsApproval: Bool { status == .requiresApproval }

    private var detail: String {
        if let problem { return problem }
        if needsApproval { return String(localized: "需在「系统设置 › 通用 › 登录项」中允许") }
        return String(localized: "常驻菜单栏，不弹出窗口，按时生成播客")
    }

    var body: some View {
        SettingsRow(String(localized: "登录时后台启动"), detail: detail) {
            HStack(spacing: 10) {
                if needsApproval {
                    Button("打开设置") { LoginItem.openSettings() }
                        .lineLimit(1).fixedSize()
                }
                SettingsSwitch(isOn: Binding(get: { atLogin }, set: { on in
                    let previous = status
                    status = on ? .enabled : .notRegistered
                    problem = nil
                    Task {
                        do {
                            status = try await LoginItem.set(on)
                            problem = nil
                        } catch {
                            status = previous
                            problem = String(localized: "无法修改登录启动项，请前往「系统设置 › 通用 › 登录项」手动调整")
                        }
                    }
                }))
            }
        }
        .task { status = await LoginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { status = await LoginItem.refresh() }
        }
    }
}
#endif
