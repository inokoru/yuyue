import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Transparent `WKWebView` bridge hosting the shared `reader/dist/caption.html` 17-style renderer.
/// Used both in the macOS floating desktop panel and inside macOS/iOS Settings live `样张` previews.
final class CaptionWebBridge: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var loaded = false
    private var pendingStateJSON: String?
    private var pendingPlaying: Bool?
    private var pendingProgress: Double?
    private var pendingLit: Bool?
    private var pendingAltPeek: Bool?
    private var pendingDemo: Bool?

    init(allowInteraction: Bool = false) {
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = false
        let wv = WKWebView(frame: .zero, configuration: config)
        self.webView = wv
        super.init()
        wv.navigationDelegate = self
        #if os(macOS)
        wv.setValue(false, forKey: "drawsBackground")
        wv.wantsLayer = true
        wv.layer?.backgroundColor = NSColor.clear.cgColor
        if !allowInteraction {
            // Ensure mouse events flow smoothly to our native SwiftUI drag/double-click/hover wrapper.
            wv.allowsMagnification = false
        }
        #elseif os(iOS)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.isOpaque = false
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.isScrollEnabled = false
        wv.scrollView.bounces = false
        wv.isUserInteractionEnabled = allowInteraction
        #endif
        loadCaptionBundle()
    }

    private static let cachedDocumentHTML: String? = {
        guard let dist = Bundle.main.resourceURL?.appending(path: "dist", directoryHint: .isDirectory),
              let css = try? String(contentsOf: dist.appending(path: "caption.css"), encoding: .utf8),
              let js = try? String(contentsOf: dist.appending(path: "caption.js"), encoding: .utf8) else {
            return nil
        }
        let safeJS = js.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
          <style>\(css)</style>
        </head>
        <body>
          <div id="caption-root" data-lit="false"><div id="caption-host" data-vertical="false"></div></div>
          <script>\(safeJS)</script>
        </body>
        </html>
        """
    }()

    private func loadCaptionBundle() {
        if let html = Self.cachedDocumentHTML {
            let base = Bundle.main.resourceURL?.appending(path: "dist", directoryHint: .isDirectory)
            webView.loadHTMLString(html, baseURL: base)
        } else if let htmlURL = Bundle.main.url(forResource: "caption", withExtension: "html", subdirectory: "dist") {
            let dir = htmlURL.deletingLastPathComponent()
            webView.loadFileURL(htmlURL, allowingReadAccessTo: dir)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        if let json = pendingStateJSON {
            pendingStateJSON = nil
            eval("window.yyCaption && window.yyCaption.updateState(\(json));")
        }
        if let playing = pendingPlaying {
            pendingPlaying = nil
            eval("window.yyCaption && window.yyCaption.setPlaying(\(playing ? "true" : "false"));")
        }
        if let lit = pendingLit {
            pendingLit = nil
            eval("window.yyCaption && window.yyCaption.setLit(\(lit ? "true" : "false"));")
        }
        if let alt = pendingAltPeek {
            pendingAltPeek = nil
            eval("window.yyCaption && window.yyCaption.setAltPeek(\(alt ? "true" : "false"));")
        }
        if let p = pendingProgress {
            pendingProgress = nil
            eval(String(format: "window.yyCaption && window.yyCaption.setProgress(%.4f);", p))
        }
        if let demo = pendingDemo {
            pendingDemo = nil
            eval("window.yyCaption && window.yyCaption.setDemo(\(demo ? "true" : "false"));")
        }
    }

    func updateState(json: String) {
        if !loaded {
            pendingStateJSON = json
            return
        }
        eval("window.yyCaption && window.yyCaption.updateState(\(json));")
    }

    func setPlaying(_ playing: Bool) {
        if !loaded {
            pendingPlaying = playing
            return
        }
        eval("window.yyCaption && window.yyCaption.setPlaying(\(playing ? "true" : "false"));")
    }

    func setProgress(_ progress: Double) {
        if !loaded {
            pendingProgress = progress
            return
        }
        eval(String(format: "window.yyCaption && window.yyCaption.setProgress(%.4f);", progress))
    }

    func setLit(_ lit: Bool) {
        if !loaded {
            pendingLit = lit
            return
        }
        eval("window.yyCaption && window.yyCaption.setLit(\(lit ? "true" : "false"));")
    }

    func setAltPeek(_ peek: Bool) {
        if !loaded {
            pendingAltPeek = peek
            return
        }
        eval("window.yyCaption && window.yyCaption.setAltPeek(\(peek ? "true" : "false"));")
    }

    func setDemo(_ enabled: Bool) {
        if !loaded {
            pendingDemo = enabled
            return
        }
        eval("window.yyCaption && window.yyCaption.setDemo(\(enabled ? "true" : "false"));")
    }

    private func eval(_ js: String) {
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

#if os(macOS)
/// Transparent non-interactive WKWebView wrapper so mouse events pass cleanly to native SwiftUI gestures.
private final class PassThroughCaptionHostView: NSView {
    let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct CaptionWebCanvasView: NSViewRepresentable {
    let stateJSON: String
    var playing: Bool = true
    let progress: Double
    let lit: Bool
    let altPeek: Bool
    var demoLoop: Bool = false

    final class Coordinator {
        let bridge = CaptionWebBridge(allowInteraction: false)
        var lastJSON = ""
        var lastPlaying = true
        var lastLit = false
        var lastAlt = false
        var lastDemo = false
        var lastProgress = -1.0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(
            width: max(1, proposal.width ?? 300),
            height: max(1, proposal.height ?? 100)
        )
    }

    func makeNSView(context: Context) -> NSView {
        let c = context.coordinator
        let host = PassThroughCaptionHostView(webView: c.bridge.webView)
        c.bridge.updateState(json: stateJSON)
        c.lastJSON = stateJSON
        c.bridge.setPlaying(playing)
        c.lastPlaying = playing
        c.bridge.setLit(lit)
        c.lastLit = lit
        c.bridge.setAltPeek(altPeek)
        c.lastAlt = altPeek
        if demoLoop {
            c.bridge.setDemo(true)
            c.lastDemo = true
        } else {
            c.bridge.setProgress(progress)
            c.lastProgress = progress
        }
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let c = context.coordinator
        let stateChanged = c.lastJSON != stateJSON
        if stateChanged {
            c.lastJSON = stateJSON
            c.bridge.updateState(json: stateJSON)
        }
        if stateChanged || c.lastPlaying != playing {
            c.lastPlaying = playing
            c.bridge.setPlaying(playing)
        }
        if stateChanged || c.lastLit != lit {
            c.lastLit = lit
            c.bridge.setLit(lit)
        }
        if stateChanged || c.lastAlt != altPeek {
            c.lastAlt = altPeek
            c.bridge.setAltPeek(altPeek)
        }
        if c.lastDemo != demoLoop {
            c.lastDemo = demoLoop
            c.bridge.setDemo(demoLoop)
        }
        if !demoLoop && (stateChanged || abs(c.lastProgress - progress) > 0.001) {
            c.lastProgress = progress
            c.bridge.setProgress(progress)
        }
    }
}
#elseif os(iOS)
struct CaptionWebCanvasView: UIViewRepresentable {
    let stateJSON: String
    var playing: Bool = true
    let progress: Double
    let lit: Bool
    let altPeek: Bool
    var demoLoop: Bool = false

    final class Coordinator {
        let bridge = CaptionWebBridge(allowInteraction: false)
        var lastJSON = ""
        var lastPlaying = true
        var lastLit = false
        var lastAlt = false
        var lastDemo = false
        var lastProgress = -1.0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let c = context.coordinator
        c.bridge.updateState(json: stateJSON)
        c.lastJSON = stateJSON
        c.bridge.setPlaying(playing)
        c.lastPlaying = playing
        c.bridge.setLit(lit)
        c.lastLit = lit
        c.bridge.setAltPeek(altPeek)
        c.lastAlt = altPeek
        if demoLoop {
            c.bridge.setDemo(true)
            c.lastDemo = true
        } else {
            c.bridge.setProgress(progress)
            c.lastProgress = progress
        }
        return c.bridge.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let c = context.coordinator
        let stateChanged = c.lastJSON != stateJSON
        if stateChanged {
            c.lastJSON = stateJSON
            c.bridge.updateState(json: stateJSON)
        }
        if stateChanged || c.lastPlaying != playing {
            c.lastPlaying = playing
            c.bridge.setPlaying(playing)
        }
        if stateChanged || c.lastLit != lit {
            c.lastLit = lit
            c.bridge.setLit(lit)
        }
        if stateChanged || c.lastAlt != altPeek {
            c.lastAlt = altPeek
            c.bridge.setAltPeek(altPeek)
        }
        if c.lastDemo != demoLoop {
            c.lastDemo = demoLoop
            c.bridge.setDemo(demoLoop)
        }
        if !demoLoop && (stateChanged || abs(c.lastProgress - progress) > 0.001) {
            c.lastProgress = progress
            c.bridge.setProgress(progress)
        }
    }
}
#endif
