import SwiftUI
import WebKit
import YuyueCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 自定义搜索引擎查词偏好（设备本地 UI 行为偏好；引擎列表通过 Rust Core CRDT 跨端同步）。
enum WebSearchPrefs {
    static let placementKey = "webSearch.placement"
    static let openModeKey = "webSearch.openMode"
    static let smartLangKey = "webSearch.smartLang"

    enum Placement: String, CaseIterable, Hashable {
        /// 选词卡底缘极简品牌圆点栏（默认，保持原有 5 个主槽位不动）
        case rail
        /// 收纳在 `⌄` 展开抽屉中
        case drawer
        /// 关闭
        case off

        var title: String {
            switch self {
            case .rail: String(localized: "底栏")
            case .drawer: String(localized: "抽屉")
            case .off: String(localized: "关闭")
            }
        }
    }

    enum OpenMode: String, CaseIterable, Hashable {
        /// 应用内轻量网页浮窗（支持顶部圆点一键切引擎、摘录到想法）
        case inApp
        /// 直接跳转系统默认浏览器
        case external

        var title: String {
            switch self {
            case .inApp: String(localized: "应用内浮窗")
            case .external: String(localized: "外部浏览器")
            }
        }
    }

    static var placement: Placement {
        UserDefaults.standard.string(forKey: placementKey).flatMap(Placement.init(rawValue:)) ?? .rail
    }

    static var openMode: OpenMode {
        UserDefaults.standard.string(forKey: openModeKey).flatMap(OpenMode.init(rawValue:)) ?? .inApp
    }

    static var smartLang: Bool {
        UserDefaults.standard.object(forKey: smartLangKey) as? Bool ?? true
    }

    static func openExternal(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}

extension Notification.Name {
    static let webSearchChanged = Notification.Name("yuyue.webSearchChanged")
}

/// 活动中的网页查词会话。
struct WebSearchRequest: Identifiable, Equatable {
    let id = UUID()
    let query: String
    var engine: WebSearchEngine
}

/// 纯图标品牌圆点视觉定义（方向 ①：清透浅色底 + 品牌辨识色标，不使用暖纸与重黑胶囊）。
struct WebSearchBrandStyle {
    let glyph: String
    let tint: Color
    let serif: Bool

    static func style(for engine: WebSearchEngine, dark: Bool) -> WebSearchBrandStyle {
        let host = URL(string: engine.urlTemplate.replacingOccurrences(of: "{q}", with: "q"))?.host?.lowercased() ?? ""
        switch engine.id {
        case "bing":
            return .init(glyph: "b", tint: Color(hex: "#008373"), serif: false)
        case "google":
            return .init(glyph: "G", tint: Color(hex: "#4285F4"), serif: false)
        case "wiki", "enwiki":
            return .init(glyph: "W", tint: dark ? Color(hex: "#D4D7DD") : Color(hex: "#3A3D45"), serif: true)
        case "zhihu":
            return .init(glyph: "知", tint: Color(hex: "#0066FF"), serif: false)
        case "cambridge":
            return .init(glyph: "C", tint: Color(hex: "#C82333"), serif: true)
        case "eudic":
            return .init(glyph: "欧", tint: Color(hex: "#2563EB"), serif: false)
        case "baidu":
            return .init(glyph: "度", tint: Color(hex: "#2932E1"), serif: false)
        case "zdic":
            return .init(glyph: "汉", tint: Color(hex: "#2E6F5E"), serif: true)
        case "douban":
            return .init(glyph: "豆", tint: Color(hex: "#007722"), serif: false)
        case "merriam":
            return .init(glyph: "M", tint: Color(hex: "#1F4B7A"), serif: true)
        case "jisho":
            return .init(glyph: "辞", tint: Color(hex: "#56A93B"), serif: false)
        case "duckduckgo":
            return .init(glyph: "D", tint: Color(hex: "#DE5833"), serif: false)
        case "perplexity":
            return .init(glyph: "P", tint: Color(hex: "#1FB8CD"), serif: false)
        default:
            break
        }
        if host.contains("bing.com") { return .init(glyph: "b", tint: Color(hex: "#008373"), serif: false) }
        if host.contains("google.") { return .init(glyph: "G", tint: Color(hex: "#4285F4"), serif: false) }
        if host.contains("wikipedia.org") { return .init(glyph: "W", tint: dark ? Color(hex: "#D4D7DD") : Color(hex: "#3A3D45"), serif: true) }
        if host.contains("zhihu.com") { return .init(glyph: "知", tint: Color(hex: "#0066FF"), serif: false) }
        if host.contains("cambridge.org") { return .init(glyph: "C", tint: Color(hex: "#C82333"), serif: true) }
        if host.contains("eudic.net") { return .init(glyph: "欧", tint: Color(hex: "#2563EB"), serif: false) }

        let palette = [
            Color(hex: "#2563EB"),
            Color(hex: "#0EA5A4"),
            Color(hex: "#6366F1"),
            Color(hex: "#059669"),
            Color(hex: "#E11D48"),
            Color(hex: "#7C3AED"),
        ]
        let idx = Int(fnv1a(engine.id) % UInt64(palette.count))
        let first = engine.name.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init) ?? "?"
        return .init(glyph: first.uppercased(), tint: palette[idx], serif: false)
    }

    /// Deterministic FNV-1a 64-bit hash (never Swift `hashValue`).
    nonisolated static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}

/// 单个品牌圆点图标。
struct WebSearchBrandOrb: View {
    let engine: WebSearchEngine
    var size: CGFloat = 22
    var active: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let st = WebSearchBrandStyle.style(for: engine, dark: dark)
        ZStack {
            Circle()
                .fill(active ? st.tint : st.tint.opacity(dark ? 0.22 : 0.12))
            Circle()
                .strokeBorder(active ? st.tint : st.tint.opacity(dark ? 0.36 : 0.20), lineWidth: active ? 1 : 0.6)
            Text(st.glyph)
                .font(st.serif
                      ? .system(size: size * 0.50, weight: .bold, design: .serif)
                      : .system(size: size * 0.48, weight: .semibold, design: .rounded))
                .foregroundStyle(active ? Color.white : st.tint)
                .lineLimit(1)
        }
        .frame(width: size, height: size)
    }
}

/// 选词卡附加的极简品牌圆点查词条（Placement A 底栏 / Placement B 抽屉）。
struct WebSearchOrbsStrip: View {
    let core: YuyueCore
    let query: String
    let touch: Bool
    let onSelect: (WebSearchEngine) -> Void

    @AppStorage(WebSearchPrefs.smartLangKey) private var smartLang = true
    @State private var engines: [WebSearchEngine]
    @State private var hoveredID: String?

    init(core: YuyueCore, query: String, touch: Bool, onSelect: @escaping (WebSearchEngine) -> Void) {
        self.core = core
        self.query = query
        self.touch = touch
        self.onSelect = onSelect
        _engines = State(initialValue: (try? core.webSearchEngines()) ?? [])
    }

    var body: some View {
        let ranked = rankWebSearchEngines(engines: engines, text: query, smartLang: smartLang)
        Group {
            if !ranked.isEmpty {
                VStack(spacing: 0) {
                    Rectangle().fill(YYColor.line).frame(height: 0.5)
                    HStack(spacing: touch ? 8 : 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: touch ? 10.5 : 10, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .padding(.leading, touch ? 12 : 11)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: touch ? 8 : 6) {
                                ForEach(ranked, id: \.id) { engine in
                                    Button {
                                        onSelect(engine)
                                    } label: {
                                        WebSearchBrandOrb(
                                            engine: engine,
                                            size: touch ? 26 : 22,
                                            active: hoveredID == engine.id
                                        )
                                        .scaleEffect(hoveredID == engine.id ? 1.08 : 1)
                                        .frame(width: touch ? 30 : 25, height: touch ? 30 : 25)
                                        .contentShape(.circle)
                                    }
                                    .buttonStyle(YYPressStyle(scale: 0.92))
                                    .onHover { over in
                                        withAnimation(YYMotion.quick) {
                                            hoveredID = over ? engine.id : (hoveredID == engine.id ? nil : hoveredID)
                                        }
                                    }
                                    .help(engine.name)
                                    .accessibilityLabel(String(localized: "用\(engine.name)搜索"))
                                }
                            }
                            .padding(.trailing, 10)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: touch ? 40 : 34)
                }
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .webSearchChanged)) { _ in reload() }
    }

    private func reload() {
        engines = (try? core.webSearchEngines()) ?? []
    }
}

/// 跨平台内嵌网页视图（macOS / iOS 共享 WKWebView）。
struct WebSearchWebView: View {
    let url: URL
    let reloadToken: Int
    @Binding var isLoading: Bool
    @Binding var pageTitle: String

    var body: some View {
        PlatformWebSearchWebView(url: url, reloadToken: reloadToken, isLoading: $isLoading, pageTitle: $pageTitle)
    }
}

#if os(macOS)
private struct PlatformWebSearchWebView: NSViewRepresentable {
    let url: URL
    let reloadToken: Int
    @Binding var isLoading: Bool
    @Binding var pageTitle: String

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        context.coordinator.loadedURL = url
        context.coordinator.reloadToken = reloadToken
        web.load(URLRequest(url: url))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            context.coordinator.reloadToken = reloadToken
            web.load(URLRequest(url: url))
        } else if context.coordinator.reloadToken != reloadToken {
            context.coordinator.reloadToken = reloadToken
            web.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: PlatformWebSearchWebView
        var loadedURL: URL?
        var reloadToken = 0

        init(parent: PlatformWebSearchWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            if let title = webView.title, !title.isEmpty { parent.pageTitle = title }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }
    }
}
#else
private struct PlatformWebSearchWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    @Binding var isLoading: Bool
    @Binding var pageTitle: String

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        context.coordinator.loadedURL = url
        context.coordinator.reloadToken = reloadToken
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            context.coordinator.reloadToken = reloadToken
            web.load(URLRequest(url: url))
        } else if context.coordinator.reloadToken != reloadToken {
            context.coordinator.reloadToken = reloadToken
            web.reload()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: PlatformWebSearchWebView
        var loadedURL: URL?
        var reloadToken = 0

        init(parent: PlatformWebSearchWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            if let title = webView.title, !title.isEmpty { parent.pageTitle = title }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }
    }
}
#endif

/// 应用内轻量查词浮窗（顶部品牌圆点一键切引擎 + 外部打开 + 记入想法）。
struct WebSearchSheetView: View {
    let core: YuyueCore
    @State var request: WebSearchRequest
    var onClipToNote: ((String) -> Void)? = nil
    let onClose: () -> Void

    @AppStorage(WebSearchPrefs.smartLangKey) private var smartLang = true
    @State private var engines: [WebSearchEngine] = []
    @State private var isLoading = true
    @State private var pageTitle = ""
    @State private var reloadToken = 0

    private var resolvedURL: URL? {
        guard let str = try? resolveWebSearchUrl(urlTemplate: request.engine.urlTemplate, query: request.query) else {
            return nil
        }
        return URL(string: str)
    }

    var body: some View {
        let ranked = rankWebSearchEngines(engines: engines, text: request.query, smartLang: smartLang)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                WebSearchBrandOrb(engine: request.engine, size: 22, active: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(request.query)
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(pageTitle.isEmpty ? request.engine.name : "\(request.engine.name) · \(pageTitle)")
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Button { reloadToken += 1 } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(String(localized: "刷新"))

                if let url = resolvedURL {
                    Button { WebSearchPrefs.openExternal(url) } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 28, height: 28)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "在浏览器中打开"))
                }

                if let onClipToNote, let url = resolvedURL {
                    Button {
                        let snippet = "[\(request.engine.name)] \(request.query)\n\(url.absoluteString)"
                        onClipToNote(snippet)
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 28, height: 28)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "记入想法"))
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 28, height: 28)
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(YYPressStyle(scale: 0.94))
                .help(String(localized: "关闭"))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            if ranked.count > 1 {
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ranked, id: \.id) { eng in
                            let on = eng.id == request.engine.id
                            Button {
                                request = WebSearchRequest(query: request.query, engine: eng)
                                pageTitle = ""
                            } label: {
                                HStack(spacing: 5) {
                                    WebSearchBrandOrb(engine: eng, size: 18, active: on)
                                    Text(eng.name)
                                        .font(.yy(size: 11.5, weight: on ? .semibold : .regular))
                                        .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(on ? YYColor.inset : .clear, in: .capsule)
                                .contentShape(.capsule)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                }
            }

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            ZStack(alignment: .top) {
                if let url = resolvedURL {
                    WebSearchWebView(url: url, reloadToken: reloadToken, isLoading: $isLoading, pageTitle: $pageTitle)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 20))
                            .foregroundStyle(YYColor.t3)
                        Text("无效的搜索引擎链接模板")
                            .font(.yy(size: 13))
                            .foregroundStyle(YYColor.t2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(YYColor.t2)
                }
            }
        }
        .background(YYColor.card)
        .onAppear { engines = (try? core.webSearchEngines()) ?? [request.engine] }
    }
}

/// 根据用户偏好在应用内打开或直接跳转外部浏览器。
@MainActor
func performWebSearch(
    engine: WebSearchEngine,
    query: String,
    openInApp: (WebSearchRequest) -> Void
) {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if WebSearchPrefs.openMode == .external {
        if let raw = try? resolveWebSearchUrl(urlTemplate: engine.urlTemplate, query: trimmed),
           let url = URL(string: raw)
        {
            WebSearchPrefs.openExternal(url)
        }
    } else {
        openInApp(WebSearchRequest(query: trimmed, engine: engine))
    }
}

// MARK: - Native Settings Sheet Chrome (matches SettingsSidebar.header / CompanionProviderSheet)

var yySettingsSheetBackground: Color {
    #if os(macOS)
    Color(nsColor: SettingsSidebar.header)
    #else
    YYColor.bg
    #endif
}

#if os(macOS)
/// Strips the macOS sheet titlebar synchronously in `viewWillMove(toWindow:)` so the modal paints
/// directly on `SettingsSidebar.header` with zero frame-0 flicker or post-open window resize jump.
private struct YYSettingsSheetChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) { view.tidy(view.window) }

    final class ChromeView: NSView {
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            tidy(newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tidy(window)
        }

        func tidy(_ window: NSWindow?) {
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.styleMask.insert(.fullSizeContentView)
            window.standardWindowButton(.closeButton)?.isHidden = true
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
            window.standardWindowButton(.closeButton)?.superview?.isHidden = true
            window.backgroundColor = SettingsSidebar.header
            window.isMovableByWindowBackground = true
        }
    }
}
#endif

extension View {
    /// Applies Yuyue's native calm settings sheet surface (matches `SettingsSidebar.header` on macOS and `YYColor.bg` on iOS).
    @ViewBuilder func yySettingsSheetWindow() -> some View {
        #if os(macOS)
        toolbar(.hidden, for: .windowToolbar)
            .presentationBackground(yySettingsSheetBackground)
            .presentationCornerRadius(14)
            .yyPresentationSizingFitted()
            .background(YYSettingsSheetChrome())
            .buttonStyle(.automatic)
        #else
        presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(YYColor.bg)
        #endif
    }
}

/// Compact plain icon button for hover-revealed row ordering controls (`↑`, `↓`).
struct YYRowIconButton: View {
    let systemName: String
    let helpText: String
    var size: CGFloat = 22
    var iconSize: CGFloat = 9.5
    var disabled: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(disabled ? YYColor.t3.opacity(0.32) : (hovered ? YYColor.t1 : YYColor.t3))
                .frame(width: size, height: size)
                .background(
                    hovered && !disabled ? YYColor.t1.opacity(0.06) : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        #if os(macOS)
        .focusable(false)
        .onHover { hovered = $0 }
        .help(helpText)
        #endif
        .accessibilityLabel(helpText)
    }
}

/// Subtle `ServiceRow`-matched bottom row used inside a `SettingsCard` for adding a search or translation engine.
#if os(macOS)
struct ForeignAddServiceRow: View {
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Color.clear.frame(width: 12, height: 12)
                Image(systemName: "plus")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                    .frame(width: 26, height: 26)
                    .background(YYColor.inset, in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.yy(size: 12.5, weight: .regular))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                    Text(detail)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.yy(size: 9.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(hovered ? YYColor.t1.opacity(0.04) : .clear, in: .rect(cornerRadius: 9))
            .padding(4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
    }
}

/// Compact inspector back button (`‹ 样张`) returning from an engine panel to the default foreign sample.
struct ForeignInspectorBackButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "chevron.left")
                    .font(.yy(size: 10, weight: .semibold))
                Text("样张")
                    .font(.yy(size: 11.5))
            }
            .foregroundStyle(hovered ? YYColor.t1 : YYColor.t2)
            .padding(.vertical, 2)
            .padding(.trailing, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
    }
}

/// Live compact preview of the selection card's search-engine orb rail inside `SettingsInspector`.
struct ForeignSelectionPreviewSection: View {
    let core: YuyueCore
    var title: String = String(localized: "选词栏")
    var subtitle: String? = nil
    @State private var engines: [WebSearchEngine] = []
    @Environment(\.colorScheme) private var scheme

    private static let actions = [
        String(localized: "想法"),
        String(localized: "从这听"),
        String(localized: "问"),
        String(localized: "翻译"),
        String(localized: "着色"),
    ]

    var body: some View {
        let active = engines.filter(\.enabled)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 8)
                Text(subtitle ?? String(localized: "\(active.count) 个引擎"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Self.actions, id: \.self) { label in
                        Text(label)
                            .font(.yy(size: 9.5))
                            .foregroundStyle(YYColor.t2)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 7)

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                        if active.isEmpty {
                            Text("未开启")
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                        } else {
                            ForEach(active, id: \.id) { eng in
                                WebSearchBrandOrb(engine: eng, size: 19, active: false)
                            }
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                }
            }
            .background(YYColor.card, in: .rect(cornerRadius: 11))
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(scheme == .dark ? Color.white.opacity(0.06) : YYColor.line, lineWidth: 0.5)
            )
            .shadow(color: scheme == .dark ? .clear : Color(yy: YYRGBA(42, 38, 33, 0.06)), radius: 6, y: 3)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .webSearchChanged)) { _ in reload() }
    }

    private func reload() {
        engines = (try? core.webSearchEngines()) ?? []
    }
}
#endif

/// Stacked monospaced field row inside a `PanelCard` with optional trailing quick-insert chips.
struct PanelStackedField: View {
    let label: String
    @Binding var text: String
    var placeholder: String = ""
    var chips: [(String, () -> Void)] = []
    var caption: String? = nil
    var multiline: Bool = false
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                Text(label)
                    .font(.yy(size: PanelScale.k * 12))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 4)
                if !chips.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                            Button(action: chip.1) {
                                Text(chip.0)
                                    .font(.yy(size: 10, design: .monospaced))
                                    .foregroundStyle(YYColor.t2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(YYColor.inset, in: .rect(cornerRadius: 4.5))
                            }
                            .buttonStyle(.plain)
                            #if os(macOS)
                            .focusable(false)
                            #endif
                        }
                    }
                } else if let caption {
                    Text(caption)
                        .font(.yy(size: 10))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
            }

            if multiline {
                TextField("", text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(YYColor.t3), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.yy(size: PanelScale.k * 11, design: .monospaced))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(2 ... 4)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .focused($focused)
            } else {
                TextField("", text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(YYColor.t3))
                    .textFieldStyle(.plain)
                    .font(.yy(size: PanelScale.k * 11, design: .monospaced))
                    .foregroundStyle(YYColor.t1)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .focused($focused)
                    .onSubmit(onSubmit)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(focused ? YYColor.t1.opacity(0.05) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onTapGesture { focused = true }
    }
}

private func webSearchScopeLabel(_ s: WebSearchScope) -> String {
    switch s {
    case .all: String(localized: "通用")
    case .chinese: String(localized: "中文优先")
    case .foreign: String(localized: "外文优先")
    }
}

private func webSearchHostSummary(_ tpl: String) -> String {
    let sample = tpl
        .replacingOccurrences(of: "{q}", with: "q")
        .replacingOccurrences(of: "%s", with: "q")
        .replacingOccurrences(of: "@", with: "q")
    return URL(string: sample)?.host ?? (tpl.isEmpty ? String(localized: "未填写地址") : tpl)
}

// MARK: - Settings UI (macOS + iOS)

struct WebSearchSettingsSection: View {
    let core: YuyueCore
    let isPhone: Bool

    @AppStorage(WebSearchPrefs.placementKey) private var placementRaw = WebSearchPrefs.Placement.rail.rawValue
    @AppStorage(WebSearchPrefs.openModeKey) private var openModeRaw = WebSearchPrefs.OpenMode.inApp.rawValue
    @AppStorage(WebSearchPrefs.smartLangKey) private var smartLang = true
    @State private var engines: [WebSearchEngine] = []
    #if !os(macOS)
    @State private var editing: WebSearchEngine?
    #endif
    @State private var addingNew = false
    @State private var dropTargetID: String?
    @State private var errorMsg: String?

    private var placementBinding: Binding<WebSearchPrefs.Placement> {
        Binding(
            get: { WebSearchPrefs.Placement(rawValue: placementRaw) ?? .rail },
            set: { placementRaw = $0.rawValue; NotificationCenter.default.post(name: .webSearchChanged, object: nil) }
        )
    }

    private var openModeBinding: Binding<WebSearchPrefs.OpenMode> {
        Binding(
            get: { WebSearchPrefs.OpenMode(rawValue: openModeRaw) ?? .inApp },
            set: { openModeRaw = $0.rawValue; NotificationCenter.default.post(name: .webSearchChanged, object: nil) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(macOS)
            let focus = ForeignFocus.shared
            let _ = focus.tick
            SettingsCard {
                SettingsRow(String(localized: "选词栏入口"), detail: String(localized: "选中文字时显示品牌圆点快捷查词"), stackWhenNarrow: true) {
                    YYSegments(
                        items: WebSearchPrefs.Placement.allCases.map { ($0, $0.title) },
                        selection: placementBinding,
                        small: true
                    )
                    .frame(width: 174)
                }
                SettingsRow(String(localized: "打开方式"), detail: String(localized: "应用内轻量浮窗可一键切引擎、摘录到想法"), stackWhenNarrow: true) {
                    YYSegments(
                        items: WebSearchPrefs.OpenMode.allCases.map { ($0, $0.title) },
                        selection: openModeBinding,
                        small: true
                    )
                    .frame(width: 186)
                }
                SettingsRow(String(localized: "按选词语言智能排序"), detail: String(localized: "选英文优先显示词典，选中文优先显示百科与社区")) {
                    SettingsSwitch(isOn: $smartLang)
                }
            }
            SettingsCard {
                ForEach(Array(engines.enumerated()), id: \.element.id) { idx, engine in
                    WebSearchEngineRowMac(
                        engine: engine,
                        detail: "\(webSearchScopeLabel(engine.scope)) · \(webSearchHostSummary(engine.urlTemplate))",
                        selected: focus.selected == .search(engine.id),
                        canMoveUp: idx > 0,
                        canMoveDown: idx < engines.count - 1,
                        showReorder: engines.count > 1,
                        isDropTarget: dropTargetID == engine.id,
                        onMoveUp: { move(at: idx, by: -1) },
                        onMoveDown: { move(at: idx, by: 1) },
                        onSelect: { focus.selected = .search(engine.id) },
                        onToggle: { on in toggle(engine, enabled: on) },
                        onRemove: { remove(engine) }
                    )
                    .draggable(engine.id) {
                        HStack(spacing: 7) {
                            WebSearchBrandOrb(engine: engine, size: 18, active: true)
                            Text(engine.name)
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(YYColor.t1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.75))
                    }
                    .dropDestination(for: String.self) { ids, _ in
                        dropTargetID = nil
                        guard let draggedID = ids.first else { return false }
                        return reorder(draggedID: draggedID, ontoID: engine.id)
                    } isTargeted: { targeted in
                        dropTargetID = targeted ? engine.id : (dropTargetID == engine.id ? nil : dropTargetID)
                    }
                }
                ForeignAddServiceRow(
                    title: String(localized: "添加搜索引擎"),
                    detail: String(localized: "汉典、豆瓣、韦氏词典，或自定义链接…")
                ) {
                    addingNew = true
                }
            }
            #else
            YYGroup {
                VStack(alignment: .leading, spacing: YYUI.s(6)) {
                    Text("选词栏入口").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                    YYSegments(
                        items: WebSearchPrefs.Placement.allCases.map { ($0, $0.title) },
                        selection: placementBinding,
                        small: true
                    )
                }
                .padding(.vertical, YYUI.s(8))
                VStack(alignment: .leading, spacing: YYUI.s(6)) {
                    Text("打开方式").font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                    YYSegments(
                        items: WebSearchPrefs.OpenMode.allCases.map { ($0, $0.title) },
                        selection: openModeBinding,
                        small: true
                    )
                }
                .padding(.vertical, YYUI.s(8))
                YYRow(title: String(localized: "按选词语言智能排序")) {
                    YYSwitch(isOn: $smartLang, label: String(localized: "按选词语言智能排序"))
                }
            }
            YYGroup {
                ForEach(Array(engines.enumerated()), id: \.element.id) { idx, engine in
                    engineRowPhone(engine, index: idx)
                        .draggable(engine.id)
                        .dropDestination(for: String.self) { ids, _ in
                            dropTargetID = nil
                            guard let draggedID = ids.first else { return false }
                            return reorder(draggedID: draggedID, ontoID: engine.id)
                        } isTargeted: { targeted in
                            dropTargetID = targeted ? engine.id : (dropTargetID == engine.id ? nil : dropTargetID)
                        }
                }
                Button { addingNew = true } label: {
                    HStack(spacing: YYUI.s(10)) {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: YYUI.s(24), height: YYUI.s(24))
                            .background(YYColor.inset, in: .circle)
                        Text("添加搜索引擎")
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t2)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(YYUI.font(9.5, .semibold))
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.vertical, YYUI.s(8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            #endif
            if let errorMsg {
                Label(errorMsg, systemImage: "exclamationmark.circle")
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.danger)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .webSearchChanged)) { _ in reload() }
        .onChange(of: smartLang) { NotificationCenter.default.post(name: .webSearchChanged, object: nil) }
        .sheet(isPresented: $addingNew) {
            WebSearchAddSheet(core: core, existingURLs: Set(engines.map(\.urlTemplate))) { saved in
                reload()
                #if os(macOS)
                ForeignFocus.shared.selected = .search(saved.id)
                ForeignFocus.shared.tick &+= 1
                ForeignFocus.shared.flash(saved.name, String(localized: "已添加"))
                #endif
                NotificationCenter.default.post(name: .webSearchChanged, object: nil)
            } onClose: {
                addingNew = false
            }
            .yySettingsSheetWindow()
        }
        #if !os(macOS)
        .sheet(item: $editing) { eng in
            WebSearchEditSheet(core: core, existing: eng) {
                editing = nil
                reload()
                NotificationCenter.default.post(name: .webSearchChanged, object: nil)
            } onClose: {
                editing = nil
            }
            .yySettingsSheetWindow()
        }
        #endif
    }

    #if !os(macOS)
    private func engineRowPhone(_ engine: WebSearchEngine, index: Int) -> some View {
        HStack(spacing: YYUI.s(8)) {
            Button { editing = engine } label: {
                HStack(spacing: YYUI.s(8)) {
                    WebSearchBrandOrb(engine: engine, size: YYUI.s(24), active: false)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(engine.name).font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("\(webSearchScopeLabel(engine.scope)) · \(webSearchHostSummary(engine.urlTemplate))")
                            .font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if engines.count > 1 {
                HStack(spacing: 1) {
                    YYRowIconButton(
                        systemName: "chevron.up",
                        helpText: String(localized: "上移"),
                        size: 24,
                        iconSize: 10,
                        disabled: index == 0
                    ) { move(at: index, by: -1) }
                    YYRowIconButton(
                        systemName: "chevron.down",
                        helpText: String(localized: "下移"),
                        size: 24,
                        iconSize: 10,
                        disabled: index == engines.count - 1
                    ) { move(at: index, by: 1) }
                }
            }
            YYSwitch(isOn: Binding(
                get: { engine.enabled },
                set: { on in toggle(engine, enabled: on) }
            ), label: engine.name)
        }
        .padding(.vertical, YYUI.s(6))
        .overlay(alignment: .top) {
            if dropTargetID == engine.id {
                Capsule().fill(YYColor.t2).frame(height: 1.5)
            }
        }
        .contextMenu {
            if engines.count > 1 {
                Button("上移") { move(at: index, by: -1) }.disabled(index == 0)
                Button("下移") { move(at: index, by: 1) }.disabled(index == engines.count - 1)
                Divider()
            }
            Button("编辑") { editing = engine }
            Button("移除", role: .destructive) { remove(engine) }
        }
    }
    #endif

    private func reload() {
        engines = (try? core.webSearchEngines()) ?? []
    }

    private func toggle(_ engine: WebSearchEngine, enabled: Bool) {
        var next = engine
        next.enabled = enabled
        do {
            _ = try core.saveWebSearchEngine(engine: next)
            errorMsg = nil
            reload()
            #if os(macOS)
            ForeignFocus.shared.tick &+= 1
            ForeignFocus.shared.flash(engine.name, enabled ? String(localized: "已开启") : String(localized: "已停用"))
            #endif
            NotificationCenter.default.post(name: .webSearchChanged, object: nil)
        } catch {
            errorMsg = Library.message(for: error)
        }
    }

    private func move(at index: Int, by delta: Int) {
        let target = index + delta
        guard engines.indices.contains(index), engines.indices.contains(target) else { return }
        let movedName = engines[index].name
        var ids = engines.map(\.id)
        ids.swapAt(index, target)
        withAnimation(YYMotion.quick) {
            try? core.orderWebSearchEngines(ids: ids)
            reload()
        }
        #if os(macOS)
        ForeignFocus.shared.tick &+= 1
        ForeignFocus.shared.flash(movedName, String(localized: "顺序已更新"))
        #endif
        NotificationCenter.default.post(name: .webSearchChanged, object: nil)
    }

    private func reorder(draggedID: String, ontoID: String) -> Bool {
        guard draggedID != ontoID,
              let from = engines.firstIndex(where: { $0.id == draggedID }),
              let to = engines.firstIndex(where: { $0.id == ontoID })
        else { return false }
        let movedName = engines[from].name
        var ids = engines.map(\.id)
        let moved = ids.remove(at: from)
        ids.insert(moved, at: to)
        withAnimation(YYMotion.quick) {
            try? core.orderWebSearchEngines(ids: ids)
            reload()
        }
        #if os(macOS)
        ForeignFocus.shared.tick &+= 1
        ForeignFocus.shared.flash(movedName, String(localized: "顺序已更新"))
        #endif
        NotificationCenter.default.post(name: .webSearchChanged, object: nil)
        return true
    }

    private func remove(_ engine: WebSearchEngine) {
        withAnimation(YYMotion.quick) {
            try? core.removeWebSearchEngine(id: engine.id)
            reload()
        }
        #if os(macOS)
        if ForeignFocus.shared.selected == .search(engine.id) {
            ForeignFocus.shared.selected = nil
        }
        ForeignFocus.shared.tick &+= 1
        ForeignFocus.shared.flash(engine.name, String(localized: "已移除"))
        #endif
        NotificationCenter.default.post(name: .webSearchChanged, object: nil)
    }
}

#if os(macOS)
private struct WebSearchEngineRowMac: View {
    let engine: WebSearchEngine
    let detail: String
    let selected: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let showReorder: Bool
    let isDropTarget: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onSelect: () -> Void
    let onToggle: (Bool) -> Void
    let onRemove: () -> Void

    @State private var hovered = false

    private var showControls: Bool { hovered || selected }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onSelect) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(YYColor.t3)
                        .opacity(showControls ? 0.55 : 0)
                        .frame(width: 12)
                        .help(String(localized: "拖拽调整顺序"))

                    WebSearchBrandOrb(engine: engine, size: 26, active: false)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(engine.name)
                            .font(.yy(size: 12.5, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text(detail)
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focusable(false)

            if showReorder {
                HStack(spacing: 1) {
                    YYRowIconButton(
                        systemName: "chevron.up",
                        helpText: String(localized: "上移顺序"),
                        disabled: !canMoveUp,
                        action: onMoveUp
                    )
                    YYRowIconButton(
                        systemName: "chevron.down",
                        helpText: String(localized: "下移顺序"),
                        disabled: !canMoveDown,
                        action: onMoveDown
                    )
                }
                .opacity(showControls ? 1 : 0)
                .allowsHitTesting(showControls)
            }

            SettingsSwitch(isOn: Binding(
                get: { engine.enabled },
                set: onToggle
            ))
            .padding(.leading, 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .background(
            selected ? YYColor.t1.opacity(0.06) : hovered ? YYColor.t1.opacity(0.04) : .clear,
            in: .rect(cornerRadius: 9)
        )
        .padding(4)
        .overlay(alignment: .top) {
            if isDropTarget {
                Capsule()
                    .fill(YYColor.t2)
                    .frame(height: 1.5)
                    .padding(.horizontal, 14)
            }
        }
        .onHover { hovered = $0 }
        .contextMenu {
            if showReorder {
                Button("上移", action: onMoveUp).disabled(!canMoveUp)
                Button("下移", action: onMoveDown).disabled(!canMoveDown)
                Divider()
            }
            Button("在右侧编辑", action: onSelect)
            Button("移除", role: .destructive, action: onRemove)
        }
    }
}

/// Live-editing right-inspector panel matching `ServicePanel` in 设置 · 书伴.
struct WebSearchInspectorPanel: View {
    let core: YuyueCore
    let engineID: String
    let onBack: () -> Void

    @State private var name: String
    @State private var urlTemplate: String
    @State private var scope: WebSearchScope
    @State private var enabled: Bool
    @State private var lastSavedName: String
    @State private var lastSavedURL: String
    @State private var lastSavedScope: WebSearchScope
    @State private var exists: Bool

    init(core: YuyueCore, engineID: String, onBack: @escaping () -> Void) {
        self.core = core
        self.engineID = engineID
        self.onBack = onBack
        let found = (try? core.webSearchEngines())?.first(where: { $0.id == engineID })
        _name = State(initialValue: found?.name ?? "")
        _urlTemplate = State(initialValue: found?.urlTemplate ?? "")
        _scope = State(initialValue: found?.scope ?? .all)
        _enabled = State(initialValue: found?.enabled ?? true)
        _lastSavedName = State(initialValue: found?.name ?? "")
        _lastSavedURL = State(initialValue: found?.urlTemplate ?? "")
        _lastSavedScope = State(initialValue: found?.scope ?? .all)
        _exists = State(initialValue: found != nil)
    }

    private var previewEngine: WebSearchEngine {
        WebSearchEngine(
            id: engineID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "?" : name,
            urlTemplate: urlTemplate,
            scope: scope,
            enabled: enabled
        )
    }

    var body: some View {
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? String(localized: "未命名")
            : name.trimmingCharacters(in: .whitespacesAndNewlines)
        if exists {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    ForeignInspectorBackButton(action: onBack)
                    PanelHeader(
                        title: displayName,
                        detail: "\(enabled ? String(localized: "已开启") : String(localized: "已停用")) · \(webSearchHostSummary(urlTemplate))"
                    ) {
                        WebSearchBrandOrb(engine: previewEngine, size: 28, active: false)
                    }
                    WebSearchFormCard(
                        name: $name,
                        urlTemplate: $urlTemplate,
                        scope: $scope,
                        liveHint: true,
                        onSubmit: { persist(announce: true) },
                        onInsertToken: { persist(announce: true) }
                    )
                    PanelDestructive(String(localized: "移除 \(displayName)")) {
                        try? core.removeWebSearchEngine(id: engineID)
                        exists = false
                        ForeignFocus.shared.tick &+= 1
                        ForeignFocus.shared.flash(displayName, String(localized: "已移除"))
                        NotificationCenter.default.post(name: .webSearchChanged, object: nil)
                        onBack()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                ForeignSelectionPreviewSection(
                    core: core,
                    title: String(localized: "选词栏预览"),
                    subtitle: String(localized: "随排序同步")
                )
            }
            .onChange(of: name) { persist(announce: false) }
            .onChange(of: urlTemplate) { persist(announce: false) }
            .onChange(of: scope) { persist(announce: true) }
            .onChange(of: ForeignFocus.shared.tick) {
                if let current = (try? core.webSearchEngines())?.first(where: { $0.id == engineID }) {
                    enabled = current.enabled
                } else {
                    exists = false
                    onBack()
                }
            }
        } else {
            Color.clear.onAppear(perform: onBack)
        }
    }

    private func persist(announce: Bool) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              (try? resolveWebSearchUrl(urlTemplate: trimmedURL, query: "q")) != nil
        else { return }
        guard trimmedName != lastSavedName || trimmedURL != lastSavedURL || scope != lastSavedScope else {
            if announce { ForeignFocus.shared.flash(trimmedName, String(localized: "已保存")) }
            return
        }
        let next = WebSearchEngine(
            id: engineID,
            name: trimmedName,
            urlTemplate: trimmedURL,
            scope: scope,
            enabled: enabled
        )
        guard (try? core.saveWebSearchEngine(engine: next)) != nil else { return }
        lastSavedName = trimmedName
        lastSavedURL = trimmedURL
        lastSavedScope = scope
        ForeignFocus.shared.tick &+= 1
        if announce { ForeignFocus.shared.flash(trimmedName) }
        NotificationCenter.default.post(name: .webSearchChanged, object: nil)
    }
}
#endif

extension WebSearchEngine: @retroactive Identifiable {}

/// Shared `PanelCard` key-value form for search engines (inspector, add-custom step, and iOS edit sheet).
private struct WebSearchFormCard: View {
    @Binding var name: String
    @Binding var urlTemplate: String
    @Binding var scope: WebSearchScope
    var liveHint: Bool = false
    var onSubmit: () -> Void = {}
    var onInsertToken: () -> Void = {}

    var body: some View {
        let preview = try? resolveWebSearchUrl(urlTemplate: urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines), query: "fortune")
        VStack(alignment: .leading, spacing: 6) {
            PanelCard {
                PanelField(
                    label: String(localized: "名称"),
                    text: $name,
                    prompt: String(localized: "比如 汉典、豆瓣"),
                    mono: false,
                    submit: onSubmit
                )
                PanelStackedField(
                    label: String(localized: "搜索地址"),
                    text: $urlTemplate,
                    placeholder: "https://www.bing.com/search?q={q}",
                    chips: ["{q}", "%s", "@"].map { token in
                        (token, {
                            urlTemplate += token
                            onInsertToken()
                        })
                    },
                    onSubmit: onSubmit
                )
                PanelRow {
                    Text("优先语种")
                } trailing: {
                    YYSegments(
                        items: [
                            (WebSearchScope.all, String(localized: "通用")),
                            (.chinese, String(localized: "中文")),
                            (.foreign, String(localized: "外文")),
                        ],
                        selection: $scope,
                        small: true
                    )
                    .frame(width: 154)
                }
            }
            if let preview {
                Text(verbatim: preview)
                    .font(.yy(size: 10, design: .monospaced))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .padding(.horizontal, 6)
            } else {
                PanelHint(liveHint
                    ? String(localized: "在地址中放入 {q}、%s 或 @ 作为选中词占位符；修改即时生效。")
                    : String(localized: "在地址中放入 {q}、%s 或 @ 作为选中词占位符。"))
            }
        }
    }
}

/// Companion-style grouped preset grid + custom footer card modal for adding a search engine.
private struct WebSearchAddSheet: View {
    private enum Step { case pick, custom }

    private static let scopeOrder: [(WebSearchScope, String)] = [
        (.foreign, String(localized: "外文与词典")),
        (.chinese, String(localized: "中文与百科")),
        (.all, String(localized: "综合搜索")),
    ]

    #if os(macOS)
    private static let columns = 3
    #else
    private static let columns = 2
    #endif

    let core: YuyueCore
    let onAdded: (WebSearchEngine) -> Void
    let onClose: () -> Void

    @State private var step: Step = .pick
    @State private var query = ""
    @State private var existingURLs: Set<String>
    @State private var name = ""
    @State private var urlTemplate = ""
    @State private var scope: WebSearchScope = .all
    @State private var errorMsg: String?

    init(
        core: YuyueCore,
        existingURLs: Set<String>,
        onAdded: @escaping (WebSearchEngine) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.core = core
        self.onAdded = onAdded
        self.onClose = onClose
        _existingURLs = State(initialValue: existingURLs)
    }

    private var customValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (try? resolveWebSearchUrl(urlTemplate: urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines), query: "q")) != nil
    }

    var body: some View {
        Group {
            switch step {
            case .pick:
                pickerView.transition(YYMotion.swap)
            case .custom:
                customView.transition(YYMotion.swap)
            }
        }
        .animation(YYMotion.standard, value: step)
        .padding(.horizontal, YYUI.s(16))
        .padding(.bottom, YYUI.s(14))
        .padding(.top, YYUI.sheetGrabberTop)
        #if os(macOS)
        .frame(width: 480, height: 480, alignment: .top)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #endif
        .background(yySettingsSheetBackground)
    }

    private var pickerView: some View {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let allPresets = webSearchPresets().filter {
            q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.urlTemplate.localizedCaseInsensitiveContains(q)
        }
        return VStack(alignment: .leading, spacing: 0) {
            YYSheetHeader(title: String(localized: "添加搜索引擎"), subtitle: String(localized: "外文"), close: onClose)
            HStack(spacing: YYUI.s(6)) {
                Image(systemName: "magnifyingglass")
                    .font(YYUI.font(10.5, .medium))
                    .foregroundStyle(YYColor.t3)
                TextField("", text: $query, prompt: Text("搜索网站或词典").foregroundStyle(YYColor.t3))
                    .textFieldStyle(.plain)
                    .font(YYUI.font(11.5))
                    .foregroundStyle(YYColor.t1)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
            }
            .padding(.horizontal, YYUI.s(10))
            .frame(height: YYUI.s(32))
            .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(10)))
            .padding(.top, YYUI.s(10))

            ScrollView {
                VStack(alignment: .leading, spacing: YYUI.s(12)) {
                    ForEach(Self.scopeOrder, id: \.0) { groupScope, title in
                        let items = allPresets.filter { $0.scope == groupScope }
                        if !items.isEmpty {
                            VStack(alignment: .leading, spacing: YYUI.s(5)) {
                                Text(title)
                                    .font(YYUI.font(10, .semibold))
                                    .foregroundStyle(YYColor.t3)
                                    .padding(.leading, YYUI.s(4))
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: YYUI.s(6)), count: Self.columns),
                                    spacing: YYUI.s(6)
                                ) {
                                    ForEach(items, id: \.id) { preset in
                                        let added = existingURLs.contains(preset.urlTemplate)
                                        Button {
                                            addPreset(preset)
                                        } label: {
                                            HStack(spacing: YYUI.s(7)) {
                                                WebSearchBrandOrb(engine: preset, size: 19, active: false)
                                                Text(preset.name)
                                                    .font(YYUI.font(11))
                                                    .foregroundStyle(YYColor.t1)
                                                    .lineLimit(1)
                                                Spacer(minLength: 0)
                                                if added {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .foregroundStyle(YYColor.t3)
                                                }
                                            }
                                        }
                                        .buttonStyle(PickCard())
                                        .disabled(added)
                                        .opacity(added ? 0.56 : 1)
                                    }
                                }
                            }
                        }
                    }
                    if allPresets.isEmpty {
                        Text("未找到匹配预设，可在下方自定义添加")
                            .font(YYUI.font(11))
                            .foregroundStyle(YYColor.t3)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, YYUI.s(36))
                    }
                }
                .padding(.vertical, YYUI.s(12))
            }
            .scrollBounceBehavior(.basedOnSize)

            Button {
                errorMsg = nil
                step = .custom
            } label: {
                HStack(spacing: YYUI.s(10)) {
                    Image(systemName: "plus")
                        .font(YYUI.font(12, .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(22), height: YYUI.s(22))
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("自定义添加")
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t1)
                        Text("支持 {q}、%s 或 Via 风格 @ 占位符")
                            .font(YYUI.font(10))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(YYUI.font(9.5, .semibold))
                        .foregroundStyle(YYColor.t3)
                }
            }
            .buttonStyle(PickFooterCard())
            .padding(.top, YYUI.s(4))
        }
    }

    private var customView: some View {
        VStack(alignment: .leading, spacing: 12) {
            YYSheetHeader(
                title: String(localized: "自定义添加"),
                subtitle: String(localized: "外文"),
                back: { step = .pick },
                close: onClose
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    WebSearchFormCard(
                        name: $name,
                        urlTemplate: $urlTemplate,
                        scope: $scope,
                        onSubmit: { if customValid { saveCustom() } }
                    )
                    PanelCard {
                        PanelButton(systemImage: "plus", tint: YYColor.ok) {
                            Text("添加到搜索引擎").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 8)
                            if !customValid {
                                Text("先填名称与链接")
                                    .font(.yy(size: PanelScale.k * 10.5))
                                    .foregroundStyle(YYColor.t3)
                            }
                        } action: {
                            guard customValid else { return }
                            saveCustom()
                        }
                        .opacity(customValid ? 1 : 0.55)
                    }
                    if let errorMsg {
                        Text(errorMsg)
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.danger)
                            .padding(.horizontal, 6)
                    }
                }
                .padding(.top, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func addPreset(_ preset: WebSearchEngine) {
        guard !existingURLs.contains(preset.urlTemplate) else { return }
        let item = WebSearchEngine(
            id: preset.id,
            name: preset.name,
            urlTemplate: preset.urlTemplate,
            scope: preset.scope,
            enabled: true
        )
        if let saved = try? core.saveWebSearchEngine(engine: item) {
            existingURLs.insert(saved.urlTemplate)
            onAdded(saved)
        }
    }

    private func saveCustom() {
        let item = WebSearchEngine(
            id: "",
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            urlTemplate: urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines),
            scope: scope,
            enabled: true
        )
        do {
            let saved = try core.saveWebSearchEngine(engine: item)
            onAdded(saved)
            onClose()
        } catch {
            errorMsg = Library.message(for: error)
        }
    }
}

#if !os(macOS)
private struct WebSearchEditSheet: View {
    let core: YuyueCore
    let existing: WebSearchEngine
    let onSaved: () -> Void
    let onClose: () -> Void

    @State private var name: String
    @State private var urlTemplate: String
    @State private var scope: WebSearchScope
    @State private var errorMsg: String?

    init(
        core: YuyueCore,
        existing: WebSearchEngine,
        onSaved: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.core = core
        self.existing = existing
        self.onSaved = onSaved
        self.onClose = onClose
        _name = State(initialValue: existing.name)
        _urlTemplate = State(initialValue: existing.urlTemplate)
        _scope = State(initialValue: existing.scope)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (try? resolveWebSearchUrl(urlTemplate: urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines), query: "q")) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            YYSheetHeader(title: existing.name, subtitle: String(localized: "搜索引擎"), close: onClose)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    WebSearchFormCard(
                        name: $name,
                        urlTemplate: $urlTemplate,
                        scope: $scope,
                        onSubmit: { if canSave { save() } }
                    )
                    PanelCard {
                        PanelButton(systemImage: "checkmark", tint: YYColor.ok) {
                            Text("保存更改").foregroundStyle(YYColor.ok)
                        } action: {
                            guard canSave else { return }
                            save()
                        }
                        .opacity(canSave ? 1 : 0.55)
                    }
                    if let errorMsg {
                        Text(errorMsg)
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.danger)
                            .padding(.horizontal, 6)
                    }
                    PanelDestructive(String(localized: "移除 \(existing.name)")) {
                        try? core.removeWebSearchEngine(id: existing.id)
                        onSaved()
                    }
                }
                .padding(.top, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, YYUI.s(16))
        .padding(.bottom, YYUI.s(16))
        .padding(.top, YYUI.sheetGrabberTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(YYColor.bg)
    }

    private func save() {
        let model = WebSearchEngine(
            id: existing.id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            urlTemplate: urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines),
            scope: scope,
            enabled: existing.enabled
        )
        do {
            _ = try core.saveWebSearchEngine(engine: model)
            onSaved()
        } catch {
            errorMsg = Library.message(for: error)
        }
    }
}
#endif
