import SwiftUI
import WebKit

/// 完整释义: an MDict entry as the dictionary wrote it (HTML), in the card's own type and colours.
/// Its links and images stay inert; the entry is read, not browsed.
struct DictEntryView: View {
    let html: String
    let maxHeight: CGFloat
    @State private var contentHeight: CGFloat?

    var body: some View {
        EntryWeb(page: Self.page(html)) { contentHeight = $0 }
            .frame(height: min(maxHeight, contentHeight ?? min(96, maxHeight)))
    }

    static func page(_ html: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { color-scheme: light dark; }
        body { margin: 0; padding: 2px 2px 12px; font: 14px/1.6 -apple-system, "PingFang SC", sans-serif; color: #2A2B2E; background: transparent; overflow-wrap: anywhere; }
        @media (prefers-color-scheme: dark) { body { color: #E8E6E1; } a { color: #8FB0E0; } }
        img { max-width: 100%; height: auto; }
        a { color: #2B4C7E; pointer-events: none; text-decoration: none; }
        </style></head><body>\(html)<style>html,body{height:auto!important;max-height:none!important;min-height:0!important;overflow:visible!important;position:static!important}body *{max-height:none!important;overflow:visible!important;-webkit-overflow-scrolling:auto!important}</style></body></html>
        """
    }
}

#if os(macOS)
private struct EntryWeb: NSViewRepresentable {
    let page: String
    let measured: (CGFloat) -> Void

    func makeNSView(context: Context) -> EntryWebView {
        let web = EntryWebView(page: page, measured: measured)
        web.setValue(false, forKey: "drawsBackground")
        return web
    }

    func updateNSView(_ web: EntryWebView, context: Context) { web.measured = measured }
}
#else
private struct EntryWeb: UIViewRepresentable {
    let page: String
    let measured: (CGFloat) -> Void

    func makeUIView(context: Context) -> EntryWebView {
        let web = EntryWebView(page: page, measured: measured)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = true
        web.scrollView.alwaysBounceVertical = false
        web.scrollView.alwaysBounceHorizontal = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.showsVerticalScrollIndicator = true
        web.scrollView.delaysContentTouches = false
        web.scrollView.canCancelContentTouches = true
        return web
    }

    func updateUIView(_ web: EntryWebView, context: Context) { web.measured = measured }
}
#endif

private final class EntryWebView: WKWebView, WKNavigationDelegate {
    var measured: (CGFloat) -> Void
    private var loaded = false
    private var measuredWidth: CGFloat = 0

    init(page: String, measured: @escaping (CGFloat) -> Void) {
        self.measured = measured
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        super.init(frame: .zero, configuration: configuration)
        navigationDelegate = self
        loadHTMLString(page, baseURL: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        measureHeight()
    }

    #if os(macOS)
    override func layout() {
        super.layout()
        measureHeight()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        measureHeight()
    }
    #endif

    private func measureHeight() {
        let width = bounds.width
        guard loaded, width > 0, width != measuredWidth else { return }
        measuredWidth = width
        // Measure the body, since the document element is at least as tall as the viewport.
        let script = "Math.ceil(Math.max(document.body.getBoundingClientRect().height, document.body.scrollHeight))"
        evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.bounds.width == width,
                  let height = (try? result.get()) as? Double, height.isFinite, height > 0 else { return }
            self.measured(height)
        }
    }
}
