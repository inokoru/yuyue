import Foundation
import SwiftUI
import WebKit
import YuyueCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Unified Media Document Model (Shared by Audiobook & Podcast)

enum MediaReaderKind: String, Equatable, Sendable {
    case audiobook
    case podcast
}

/// One time-aligned spoken sentence rendered inside `reader/dist/reader.js` as `<span class="s" data-s="index">`.
struct MediaReaderLine: Identifiable, Equatable, Sendable {
    let index: Int
    let id: String
    let startSec: Double
    let endSec: Double
    let text: String
    var speaker: String? = nil
    var speakerSlot: Int? = nil
    var speakerRole: String? = nil
    var sectionTitle: String? = nil
    var paragraphBreakBefore: Bool = false
    var adNoticeBefore: String? = nil
    var markFillers: Bool = false
    var translationText: String? = nil
    var coachNote: String? = nil
    var bookRefTitle: String? = nil
}

/// Complete section/episode document served into `MediaReaderController`'s `WKWebView`.
struct MediaReaderDocument: Equatable, Sendable {
    /// Stable identity for the chapter/episode/source-mode. Changing `docKey` loads a fresh page;
    /// keeping `docKey` while appending `lines` updates `#yy-content` incrementally without flash.
    let docKey: String
    let kind: MediaReaderKind
    let section: UInt32
    let lang: String
    let kicker: String
    let title: String
    let subtitle: String
    let isSoloPodcast: Bool
    var showMonogram: String? = nil
    var chapterNumber: String? = nil
    var metaBadges: [String] = []
    let lines: [MediaReaderLine]

    var isEmpty: Bool { lines.isEmpty }
}

/// Unified audio-bound highlight rendered via `yy.setMarks(...)` and shown in the Notes split pane.
struct MediaReaderMark: Identifiable, Equatable, Sendable {
    let id: String
    let section: UInt32
    let start: TextPoint
    let end: TextPoint
    let text: String
    let style: MarkStyle
    let note: String?
    let startSec: Double?
    let endSec: Double?
    let createdAt: Int64

    var coreMark: Mark {
        Mark(
            id: id,
            section: section,
            start: start,
            end: end,
            text: text,
            style: style,
            note: note,
            at: createdAt,
            heard: true
        )
    }
}

struct MediaReaderOpenMark: Equatable {
    let mark: MediaReaderMark
    let anchor: CGPoint
    let rect: CGRect?
}

struct MediaReaderSearchHit: Identifiable, Equatable, Sendable {
    let id: String
    let lineIndex: Int
    let nth: Int
    let startSec: Double
    let snippet: String
    let matched: String
}

// MARK: - Editorial HTML Builder (Contract-Exact Match to `core/yuyue-core/src/document.rs`)

enum MediaReaderHTMLBuilder {
    private static let csp =
        "default-src 'none'; script-src 'self' yuyue:; style-src 'self' 'unsafe-inline' yuyue:; img-src 'self' data: yuyue:; font-src 'self' data: yuyue:; media-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'"

    static func escapeHTML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 8)
        for ch in text {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&#39;")
            default: out.append(ch)
            }
        }
        return out
    }

    static func formatClock(_ sec: Double) -> String {
        let total = max(0, Int(sec.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// Groups flat audiobook lines into natural editorial paragraphs (~3–4 sentences or ~130 CJK chars)
    /// so raw ASR and aligned lines read like a real typeset book rather than ragged one-line fragments.
    static func buildAudiobookLines(
        from raw: [AudiobookTranscriptLine],
        forceParagraphEvery: Int = 3
    ) -> [MediaReaderLine] {
        var out: [MediaReaderLine] = []
        out.reserveCapacity(raw.count)
        var paraSentences = 0
        var paraChars = 0
        var prevEnd: Double?

        for (idx, line) in raw.enumerated() {
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let gap = prevEnd.map { line.startSec - $0 } ?? 0
            let breakBefore: Bool = if idx == 0 {
                true
            } else if gap >= 1.35 {
                true
            } else if paraSentences >= forceParagraphEvery && paraChars >= 95 {
                true
            } else if paraChars >= 165 {
                true
            } else {
                false
            }
            if breakBefore {
                paraSentences = 0
                paraChars = 0
            }
            out.append(MediaReaderLine(
                index: idx,
                id: line.id,
                startSec: line.startSec,
                endSec: line.endSec,
                text: trimmed.isEmpty ? line.text : trimmed,
                paragraphBreakBefore: breakBefore
            ))
            paraSentences += 1
            paraChars += trimmed.count
            prevEnd = line.endSec
        }
        return out
    }

    /// Wraps common spoken verbal fillers in `<span class="yy-filler">...</span>` for Podcast
    /// "去口水顺读" mode while keeping exact character offsets intact when the toggle is off.
    private static func renderSentenceInnerHTML(_ raw: String, markFillers: Bool) -> String {
        let escaped = escapeHTML(raw)
        guard markFillers else { return escaped }
        let patterns = [
            "(呃[，,、]?)",
            "(嗯[，,、]?)",
            "(那个[，,、])",
            "(就是说[，,、]?)",
            "(怎么说呢[，,、]?)",
            "(\\b(?:um|uh|you know|like),?\\s+)"
        ]
        var result = escaped
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) {
                let ns = result as NSString
                let range = NSRange(location: 0, length: ns.length)
                result = regex.stringByReplacingMatches(
                    in: result,
                    options: [],
                    range: range,
                    withTemplate: "<span class=\"yy-filler\">$1</span>"
                )
            }
        }
        return result
    }

    static func buildBodyInnerHTML(for doc: MediaReaderDocument) -> String {
        var html = ""
        html.reserveCapacity(max(1024, doc.lines.count * 120))

        if doc.kind == .podcast {
            html += "<header class=\"yy-media-head\">"
            let badgeText = (doc.showMonogram?.isEmpty == false ? doc.showMonogram! : doc.kicker.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
            let isCJKBadge = badgeText.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            let shortBadge = isCJKBadge ? String(badgeText.prefix(2)) : String(badgeText.prefix(10))
            html += "<div class=\"yy-pod-head-row\">"
            if !shortBadge.isEmpty {
                let badgeClass = isCJKBadge ? "yy-pod-emblem-t is-cjk" : "yy-pod-emblem-t"
                html += "<div class=\"yy-pod-emblem\" aria-hidden=\"true\"><span class=\"yy-pod-emblem-k\">POD</span><span class=\"\(badgeClass)\">\(escapeHTML(shortBadge))</span></div>"
            }
            html += "<div class=\"yy-pod-head-meta\">"
            if !doc.title.isEmpty {
                html += "<h1 class=\"yy-media-title\">\(escapeHTML(doc.title))</h1>"
            }
            if !doc.kicker.isEmpty {
                html += "<p class=\"yy-media-kicker\">\(escapeHTML(doc.kicker))</p>"
            }
            if !doc.subtitle.isEmpty {
                html += "<p class=\"yy-media-sub\">\(escapeHTML(doc.subtitle))</p>"
            }
            html += "</div></div></header>"
        } else {
            html += "<header class=\"yy-media-head yy-ab-head\">"
            if let num = doc.chapterNumber, !num.isEmpty {
                html += "<span class=\"yy-ab-num\">\(escapeHTML(num))</span>"
            }
            if !doc.title.isEmpty {
                html += "<h1 class=\"yy-media-title\">\(escapeHTML(doc.title))</h1>"
            }
            if !doc.kicker.isEmpty {
                html += "<span class=\"yy-ab-credit\">\(escapeHTML(doc.kicker))</span>"
            }
            if !doc.subtitle.isEmpty {
                html += "<p class=\"yy-media-sub\" style=\"flex-basis:100%\">\(escapeHTML(doc.subtitle))</p>"
            }
            html += "</header>"
        }

        guard !doc.lines.isEmpty else {
            return html
        }

        switch doc.kind {
        case .audiobook:
            html += "<div class=\"yy-ab-prose\">\n"
            var inPara = false
            for line in doc.lines {
                if line.paragraphBreakBefore || !inPara {
                    if inPara { html += "</p>\n" }
                    html += "<p class=\"yy-media-block\"><span class=\"yy-ab-breath\" aria-hidden=\"true\"><i></i><i></i><i></i></span>"
                    inPara = true
                }
                let inner = renderSentenceInnerHTML(line.text, markFillers: false)
                html += "<span class=\"s\" data-s=\"\(line.index)\">\(inner)</span>"
            }
            if inPara { html += "</p>\n" }
            html += "</div>\n"

        case .podcast:
            func appendPodcastTurnExtras(bookRefs: [String], translations: [String], coachNotes: [String]) {
                if !bookRefs.isEmpty {
                    html += "<div class=\"yy-pod-bookref-row\">"
                    for title in bookRefs {
                        html += "<span class=\"yy-pod-bookref\">《\(escapeHTML(title))》</span>"
                    }
                    html += "</div>"
                }
                if !translations.isEmpty || !coachNotes.isEmpty {
                    html += "<div class=\"yy-pod-coach-card\">"
                    if !translations.isEmpty {
                        html += "<div>\(escapeHTML(translations.joined(separator: " ")))</div>"
                    }
                    if !coachNotes.isEmpty {
                        html += "<div class=\"yy-pod-coach-note\">\(escapeHTML(coachNotes.joined(separator: " · ")))</div>"
                    }
                    html += "</div>"
                }
            }

            if doc.isSoloPodcast {
                // Solo show: matches the approved airy editorial card rhythm without repeating a show pill on every block.
                var inBlock = false
                var blockBooks: [String] = []
                var blockTrans: [String] = []
                var blockCoach: [String] = []
                func closeSoloBlock() {
                    guard inBlock else { return }
                    html += "</p>"
                    appendPodcastTurnExtras(bookRefs: blockBooks, translations: blockTrans, coachNotes: blockCoach)
                    html += "</div>\n"
                    inBlock = false
                    blockBooks.removeAll(keepingCapacity: true)
                    blockTrans.removeAll(keepingCapacity: true)
                    blockCoach.removeAll(keepingCapacity: true)
                }

                for (i, line) in doc.lines.enumerated() {
                    if let ad = line.adNoticeBefore, !ad.isEmpty {
                        closeSoloBlock()
                        html += "<div class=\"yy-pod-ad\"><span class=\"yy-pod-ad-pill\">\(escapeHTML(ad))</span></div>\n"
                    }
                    let startNew = i == 0 || line.paragraphBreakBefore || line.sectionTitle != nil
                    if startNew {
                        closeSoloBlock()
                        html += "<div class=\"yy-media-block yy-pod-solo\">"
                        html += "<div class=\"yy-pod-speaker-row\">"
                        html += "<span class=\"yy-pod-solo-dot\" aria-hidden=\"true\"></span>"
                        html += "<span class=\"yy-pod-time\">\(formatClock(line.startSec))</span>"
                        if let sec = line.sectionTitle, !sec.isEmpty {
                            html += "<span class=\"yy-pod-speaker-role\">\(escapeHTML(sec))</span>"
                        }
                        html += "<span class=\"yy-pod-eq\" aria-hidden=\"true\"><i></i><i></i><i></i></span>"
                        html += "</div><p class=\"yy-pod-body\">"
                        inBlock = true
                    }
                    let inner = renderSentenceInnerHTML(line.text, markFillers: line.markFillers)
                    let sep = (inBlock && !startNew && needsSpaceBetween(doc.lines[i - 1].text, line.text)) ? " " : ""
                    html += "\(sep)<span class=\"s\" data-s=\"\(line.index)\">\(inner)</span>"
                    if let b = line.bookRefTitle, !b.isEmpty, !blockBooks.contains(b) { blockBooks.append(b) }
                    if let tr = line.translationText, !tr.isEmpty { blockTrans.append(tr) }
                    if let cn = line.coachNote, !cn.isEmpty { blockCoach.append(cn) }
                }
                closeSoloBlock()
            } else {
                // Multi-speaker Airy Editorial Transcript (清透访谈录 · 柔和声部标):
                // Soft mineral pastel speaker pill + quiet role + right-aligned tabular time + subtle active halo.
                var inTurn = false
                var currentSpeaker: String?
                var turnBooks: [String] = []
                var turnTrans: [String] = []
                var turnCoach: [String] = []
                func closeTurn() {
                    guard inTurn else { return }
                    html += "</p>"
                    appendPodcastTurnExtras(bookRefs: turnBooks, translations: turnTrans, coachNotes: turnCoach)
                    html += "</div>\n"
                    inTurn = false
                    currentSpeaker = nil
                    turnBooks.removeAll(keepingCapacity: true)
                    turnTrans.removeAll(keepingCapacity: true)
                    turnCoach.removeAll(keepingCapacity: true)
                }

                for (i, line) in doc.lines.enumerated() {
                    if let ad = line.adNoticeBefore, !ad.isEmpty {
                        closeTurn()
                        html += "<div class=\"yy-pod-ad\"><span class=\"yy-pod-ad-pill\">\(escapeHTML(ad))</span></div>\n"
                    }
                    let speaker = line.speaker ?? ""
                    let startNew = !inTurn || speaker != currentSpeaker || line.paragraphBreakBefore
                    if startNew {
                        closeTurn()
                        let slot = abs(line.speakerSlot ?? 0) % 4
                        html += "<div class=\"yy-media-block yy-pod-turn\" data-speaker-slot=\"\(slot)\">"
                        html += "<div class=\"yy-pod-speaker-row\">"
                        if !speaker.isEmpty {
                            html += "<span class=\"yy-pod-speaker-pill\">\(escapeHTML(speaker))</span>"
                        }
                        if let role = line.speakerRole, !role.isEmpty {
                            html += "<span class=\"yy-pod-speaker-role\">\(escapeHTML(role))</span>"
                        }
                        html += "<span class=\"yy-pod-time\">\(formatClock(line.startSec))</span>"
                        html += "<span class=\"yy-pod-eq\" aria-hidden=\"true\"><i></i><i></i><i></i></span>"
                        html += "</div><p class=\"yy-pod-body\">"
                        inTurn = true
                        currentSpeaker = speaker
                    }
                    let inner = renderSentenceInnerHTML(line.text, markFillers: line.markFillers)
                    let sep = (!startNew && i > 0 && needsSpaceBetween(doc.lines[i - 1].text, line.text)) ? " " : ""
                    html += "\(sep)<span class=\"s\" data-s=\"\(line.index)\">\(inner)</span>"
                    if let b = line.bookRefTitle, !b.isEmpty, !turnBooks.contains(b) { turnBooks.append(b) }
                    if let tr = line.translationText, !tr.isEmpty { turnTrans.append(tr) }
                    if let cn = line.coachNote, !cn.isEmpty { turnCoach.append(cn) }
                }
                closeTurn()
            }
        }
        return html
    }

    private static func needsSpaceBetween(_ a: String, _ b: String) -> Bool {
        guard let last = a.last, let first = b.first else { return false }
        return last.isASCII && first.isASCII
    }

    @MainActor
    static func installedFontsCSS() -> String {
        let shelf = FontShelf.shared
        var css = ""
        for pack in shelf.catalog where shelf.installed.contains(pack.id) {
            let family = pack.id == "wenkai" ? "\"LXGW WenKai\"" : "\"yy-\(pack.id)\""
            for file in pack.files {
                guard let encoded = file.file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { continue }
                let weight = file.weight.isEmpty ? "font-weight:100 900;" : "font-weight:\(file.weight);"
                css += "@font-face{font-family:\(family);src:url(\"/fonts/\(encoded)\");\(weight)font-display:swap}"
            }
        }
        for name in shelf.files {
            guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { continue }
            let clean = name.filter { !["\"", "\\", "<", ">", ";", "{", "}"].contains($0) }
            css += "@font-face{font-family:\"yy-file:\(clean)\";src:url(\"/fonts/\(encoded)\");font-weight:100 900;font-display:swap}"
        }
        return css
    }

    @MainActor
    static func buildFullDocument(
        doc: MediaReaderDocument,
        appearance: ReaderMediaAppearance,
        topInset: Double,
        bottomInset: Double,
        sideMargin: Double,
        audioFocus: Bool,
        cleanFillers: Bool,
        blindBlur: Bool
    ) -> String {
        let resolved = appearance.resolvedPaper
        let s = appearance.settings
        let paperID = appearance.einkOn ? "eink" : resolved.preset.tokens.id
        let readHl = s.readHighlight ?? .text
        let inkAttr = readHl == .text ? "" : " data-yy-ink-style=\"\(readHl.cssName)\""
        let einkAttr = appearance.einkOn ? " data-yy-eink=\"1\"" : ""
        let focusAttr = audioFocus ? " data-yy-audio-focus=\"1\"" : ""
        let fillerAttr = cleanFillers ? " data-yy-clean-fillers=\"1\"" : ""
        let blindAttr = blindBlur ? " data-yy-blind=\"1\"" : ""
        let fontAttr = (s.font == nil && s.fontFace == nil) ? "" : " data-yy-font=\"1\""
        let fontCSS = installedFontsCSS()
        let fontStyleTag = fontCSS.isEmpty ? "" : "\n<style id=\"yy-fonts\">\(fontCSS)</style>"
        let body = buildBodyInnerHTML(for: doc)
        let style = "--yy-fs:\(Int(s.fontSize.rounded()))px;--yy-margin:\(Int(sideMargin.rounded()))px;--yy-top:\(Int(topInset.rounded()))px;--yy-bottom:\(Int(bottomInset.rounded()))px;--yy-cols:1"

        return """
        <!DOCTYPE html>
        <html lang="\(escapeHTML(doc.lang))" data-yy-paper="\(paperID)" data-yy-mode="scrolled" data-yy-paging="native" data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full" data-yy-kind="\(doc.kind.rawValue)"\(fontAttr)\(inkAttr)\(einkAttr)\(focusAttr)\(fillerAttr)\(blindAttr) style="\(style)">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <link rel="stylesheet" href="/app/reader.css">\(fontStyleTag)
        </head>
        <body>
        <yy-bg></yy-bg>
        <main id="yy-content" class="yy-section" data-section="\(doc.section)" data-kind="\(doc.kind.rawValue)">\(body)</main>
        <script src="/app/reader.js"></script>
        </body>
        </html>
        """
    }
}

private extension ReadHighlightStyle {
    var cssName: String {
        switch self {
        case .text: "text"
        case .fill: "fill"
        case .sweep: "sweep"
        case .focus: "focus"
        case .line: "line"
        }
    }
}

// MARK: - Media WKURLSchemeHandler & Message Proxy

private final class MediaSchemeHandler: NSObject, WKURLSchemeHandler {
    private static let bundle = Bundle.main.resourceURL!.appending(path: "dist", directoryHint: .isDirectory)
    private static var assetCache: [String: Data] = [:]
    var currentHTML: (() -> String)?
    var core: YuyueCore?

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let path = url.path(percentEncoded: true)
        if path.hasPrefix("/app/") {
            let name = String(path.dropFirst("/app/".count))
            guard !name.contains("..") else { return respond(task, url, status: 404) }
            let data: Data
            if let cached = Self.assetCache[name] {
                data = cached
            } else if let loaded = try? Data(contentsOf: Self.bundle.appending(path: name)) {
                Self.assetCache[name] = loaded
                data = loaded
            } else {
                return respond(task, url, status: 404)
            }
            let mime = name.hasSuffix(".css") ? "text/css; charset=utf-8" : "text/javascript; charset=utf-8"
            respond(task, url, data: data, mime: mime, cacheable: true)
            return
        }
        if path.hasPrefix("/media/"), let html = currentHTML?() {
            respond(task, url, data: Data(html.utf8), mime: "text/html; charset=utf-8", cacheable: false)
            return
        }
        // Serve installed custom fonts (`/fonts/...`) and custom paper textures/backgrounds (`/papers/...`)
        // via YuyueCore's exact `serve()` contract, matching `SchemeHandler` in `SectionPage.swift`.
        if (path.hasPrefix("/fonts/") || path.hasPrefix("/papers/")), let core {
            let geom = PageGeometry(paging: .snap, margin: 44, top: 44, bottom: 72, columns: 1, reducedMotion: false)
            switch core.serve(path: path, geometry: geom) {
            case .file(let file, let mime):
                if let data = try? Data(contentsOf: URL(filePath: file), options: .mappedIfSafe) {
                    respond(task, url, data: data, mime: mime, cacheable: true)
                    return
                }
            case .bytes(let data, let mime):
                respond(task, url, data: data, mime: mime, cacheable: true)
                return
            default:
                break
            }
        }
        respond(task, url, status: 404)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private func respond(
        _ task: any WKURLSchemeTask,
        _ url: URL,
        status: Int = 200,
        data: Data = Data(),
        mime: String = "text/plain",
        cacheable: Bool = false
    ) {
        let headers = [
            "Content-Type": mime,
            "Content-Length": String(data.count),
            "Cache-Control": (cacheable && status == 200) ? "private, max-age=3600" : "no-store",
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }
}

private final class MediaMessageProxy: NSObject, WKScriptMessageHandler {
    weak var owner: MediaReaderController?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = ReaderMessage(body: message.body) else { return }
        owner?.receive(m)
    }
}

// MARK: - Unified MediaReaderController (Powers Both Audiobook & Podcast)

@MainActor @Observable
final class MediaReaderController: NSObject, WKNavigationDelegate, CompanionHost, SelectionCardHost, WordCardHost {
    enum DetachDirection: Equatable {
        case above, below
    }

    let core: YuyueCore
    let appearance: ReaderMediaAppearance
    weak var library: Library?

    @ObservationIgnored let webView: ReaderWebView
    @ObservationIgnored private let schemeHandler = MediaSchemeHandler()
    @ObservationIgnored private let messageProxy = MediaMessageProxy()
    @ObservationIgnored let translator = Translator()

    private(set) var document: MediaReaderDocument?
    private(set) var isReady = false
    private(set) var activeIndex: Int?
    private(set) var isPlaying = false
    private(set) var scrollProgress: Double = 0
    private(set) var visibleSentence: Int = 0

    // Craft Detail ②: Smart Scroll-Detach + Elastic "Return to Voice" Pill
    private(set) var isUserDetached = false
    private(set) var detachDirection: DetachDirection = .above
    @ObservationIgnored private var suppressDetachUntil: Date = .distantPast
    @ObservationIgnored private var lastAutoScrolledIndex: Int?

    // Real Reader Surface State (100% shared types powering real SelectionCard, WordCard, SentenceCard, CompanionPanel!)
    var selection: TextSelection?
    var openMark: MediaReaderOpenMark?
    var markDragging = false
    var lookup: WordLookup?
    var fullDefinitionShown = false
    var sentenceTranslation: SentenceTranslation?
    var lastStyle: MarkStyle = .yellow
    private(set) var mediaMarks: [MediaReaderMark] = []
    var marks: [Mark] { mediaMarks.map(\.coreMark) }

    // Real BookCompanion Host State
    let companion = BookCompanion()
    var bookID: String = ""
    var companionDetail: BookDetail?
    var companionSummary: BookSummary?
    var chapterTitle: String?
    var companionQuote: String?
    var companionAnchor: CompanionAnchor?
    var companionReturnSpot: Position?
    var failure: String?
    @ObservationIgnored var companionMediaContext: (() -> (title: String, window: String))?

    var translateMode: TranslateMode = .off
    var translateTargetLang: String = "auto"
    private(set) var isTranslating = false
    private(set) var translateProgress: (completed: Int, total: Int)?
    private(set) var translateError: String?
    @ObservationIgnored private var translateTask: Task<Void, Never>?
    @ObservationIgnored private var cachedTranslations: [String: [[String: Any]]] = [:]

    var searchShown = false
    var searchQuery = ""
    private(set) var searchHits: [MediaReaderSearchHit] = []
    private(set) var activeHitIndex: Int?

    // Craft Reading Mode Toggles
    @ObservationIgnored private let audioFocusKey: String
    var audioFocus: Bool {
        didSet {
            UserDefaults.standard.set(audioFocus, forKey: audioFocusKey)
            syncRootFlag("data-yy-audio-focus", on: audioFocus)
        }
    }
    var cleanFillers: Bool = false {
        didSet { syncRootFlag("data-yy-clean-fillers", on: cleanFillers) }
    }
    var blindBlur: Bool = false {
        didSet { syncRootFlag("data-yy-blind", on: blindBlur) }
    }

    // Host Callbacks
    @ObservationIgnored var onSeekSentence: ((Int) -> Void)?
    @ObservationIgnored var onSaveMark: ((TextSelection, MarkStyle, String?) -> Mark?)?
    @ObservationIgnored var onThoughtSelection: ((TextSelection) -> Void)?
    @ObservationIgnored var onUpdateMarkStyle: ((Mark, MarkStyle) -> Void)?
    @ObservationIgnored var onUpdateMarkNote: ((Mark, String?) -> Void)?
    @ObservationIgnored var onUpdateMarkRange: ((Mark, TextPoint, TextPoint, String) -> Void)?
    @ObservationIgnored var onDeleteMark: ((Mark) -> Void)?
    @ObservationIgnored var onReloadNotes: (() -> Void)?
    @ObservationIgnored var onOpenCompanion: ((String?, CompanionAnchor?) -> Void)?
    @ObservationIgnored var onMultiTranslate: ((String) -> Void)?
    @ObservationIgnored var onShadowSelection: ((String, String?, ShadowingWordInfo?, Bool) -> Void)?
    @ObservationIgnored var onJumpToPosition: ((Position) -> Void)?
    @ObservationIgnored var onPlayFromPosition: ((Position) -> Void)?
    @ObservationIgnored var onShowToast: ((Library.Toast) -> Void)?
    @ObservationIgnored var onToast: ((String) -> Void)?
    @ObservationIgnored var onErrorToast: ((String) -> Void)?
    #if os(macOS)
    @ObservationIgnored var onKeyEvent: ((NSEvent) -> Bool)?
    #endif

    @ObservationIgnored private var loadedDocKey: String?
    @ObservationIgnored private var loadedLines: [MediaReaderLine] = []
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var pendingPlayback: (index: Int?, elapsedMs: Double, durationMs: Double, playing: Bool)?
    @ObservationIgnored private var cachedHTML = ""
    @ObservationIgnored private var topInset: Double
    @ObservationIgnored private var bottomInset: Double = 96
    @ObservationIgnored private var lastViewportWidth: CGFloat = 760
    @ObservationIgnored private var sideMargin: Double = 44

    init(
        core: YuyueCore,
        appearance: ReaderMediaAppearance,
        topInset: Double? = nil,
        audioFocusKey: String = "media.audioFocus",
        defaultAudioFocus: Bool = true
    ) {
        self.core = core
        self.appearance = appearance
        self.audioFocusKey = audioFocusKey
        self.audioFocus = UserDefaults.standard.object(forKey: audioFocusKey) as? Bool ?? defaultAudioFocus
        #if os(macOS)
        self.topInset = topInset ?? 82
        #else
        self.topInset = topInset ?? 18
        #endif

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: SchemeHandler.scheme)
        config.userContentController.add(messageProxy, name: "yy")
        config.suppressesIncrementalRendering = true
        config.websiteDataStore = .nonPersistent()
        #if os(iOS)
        config.dataDetectorTypes = []
        config.allowsInlineMediaPlayback = true
        #endif

        self.webView = ReaderWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 700), configuration: config)
        super.init()

        companion.host = self
        messageProxy.owner = self
        schemeHandler.core = core
        schemeHandler.currentHTML = { [weak self] in self?.cachedHTML ?? "" }
        webView.navigationDelegate = self
        webView.allowsLinkPreview = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        #if os(macOS)
        webView.onScrollWheel = { [weak self] _ in
            self?.userInteractedWithScroll()
        }
        webView.onKey = { [weak self] event in
            guard let self else { return false }
            if self.handleCardOrMarkKey(event) { return true }
            return self.onKeyEvent?(event) ?? false
        }
        webView.menuItems = { [weak self] in
            self?.buildContextMenuItems() ?? []
        }
        #else
        webView.isOpaque = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.showsHorizontalScrollIndicator = false
        #endif
        updateWebBackground()
    }

    deinit {
        translateTask?.cancel()
    }

    // MARK: Document Loading & Zero-Flash Incremental Streaming

    func syncDocument(_ doc: MediaReaderDocument, viewportWidth: CGFloat = 760) {
        if viewportWidth > 100 { lastViewportWidth = viewportWidth }
        document = doc
        let computedMargin = computeSideMargin(viewportWidth: lastViewportWidth)
        let marginChanged = abs(computedMargin - sideMargin) >= 4
        sideMargin = computedMargin

        if loadedDocKey != doc.docKey {
            loadedDocKey = doc.docKey
            loadedLines = doc.lines
            isReady = false
            isUserDetached = false
            lastAutoScrolledIndex = nil
            selection = nil
            openMark = nil
            lookup = nil
            fullDefinitionShown = false
            sentenceTranslation = nil
            loadGeneration &+= 1
            cachedHTML = MediaReaderHTMLBuilder.buildFullDocument(
                doc: doc,
                appearance: appearance,
                topInset: topInset,
                bottomInset: bottomInset,
                sideMargin: sideMargin,
                audioFocus: audioFocus,
                cleanFillers: cleanFillers,
                blindBlur: blindBlur
            )
            let safeKey = doc.docKey.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "media"
            if let url = URL(string: "\(SchemeHandler.origin)/media/\(safeKey).html?g=\(loadGeneration)") {
                webView.load(URLRequest(url: url))
            }
            if !searchQuery.isEmpty {
                recomputeSearchHits()
            }
            return
        }

        // Same chapter/episode: incrementally update DOM in-place without flashing or resetting scroll!
        if doc.lines != loadedLines {
            loadedLines = doc.lines
            let newBody = MediaReaderHTMLBuilder.buildBodyInnerHTML(for: doc)
            if isReady {
                patchBodyInPlace(newBody)
            } else {
                cachedHTML = MediaReaderHTMLBuilder.buildFullDocument(
                    doc: doc,
                    appearance: appearance,
                    topInset: topInset,
                    bottomInset: bottomInset,
                    sideMargin: sideMargin,
                    audioFocus: audioFocus,
                    cleanFillers: cleanFillers,
                    blindBlur: blindBlur
                )
            }
            if !searchQuery.isEmpty {
                recomputeSearchHits()
            }
        } else if marginChanged, isReady {
            syncAppearance()
        }
    }

    func updateViewportWidth(_ width: CGFloat) {
        guard width > 100 else { return }
        lastViewportWidth = width
        let next = computeSideMargin(viewportWidth: width)
        guard abs(next - sideMargin) >= 2 else { return }
        sideMargin = next
        if isReady {
            call("yy.applySettings(s)", ["s": ["margin": sideMargin]])
        }
    }

    func setTopInset(_ inset: Double) {
        guard abs(inset - topInset) >= 1 else { return }
        topInset = inset
        if isReady {
            call("yy.applySettings(s)", ["s": ["top": topInset]])
        }
    }

    private func computeSideMargin(viewportWidth: CGFloat) -> Double {
        let w = max(320.0, Double(viewportWidth))
        let s = appearance.settings
        if let left = s.insets?.left, left > 0 {
            return Double(max(20.0, min(left, w * 0.35))).rounded()
        }
        var m = ReaderPager.sideMargin(
            width: w,
            fontSize: s.fontSize,
            columns: 1,
            bodyWidth: s.bodyWidth
        )
        #if os(macOS)
        if document?.kind == .audiobook {
            // Audiobook renders its delicate 1px resonance thread + breath hairs in the left margin gutter.
            m = max(44.0, m)
        } else if document?.kind == .podcast {
            // Podcast editorial transcript keeps a calm focused measure (~590pt at 适中) matching the approved prototype,
            // while still responding smoothly to `Aa` 窄 / 适中 / 宽.
            let norm = TypesetCard.normalizeBodyWidth(s.bodyWidth)
            let capWidth: Double = norm >= 0.75 ? 740.0 : (norm <= 0.25 ? 500.0 : 596.0)
            let capMargin = max(44.0, ((w - capWidth) / 2.0).rounded())
            m = max(m, capMargin)
        }
        #endif
        return m
    }

    private func patchBodyInPlace(_ innerHTML: String) {
        let js = """
        const main = document.getElementById('yy-content');
        if (main) {
            main.innerHTML = html;
            main.setAttribute('data-yy-dirty', '1');
            if (window.yy) yy.relayout();
        }
        """
        webView.callAsyncJavaScript(js, arguments: ["html": innerHTML], in: nil, in: .page, completionHandler: nil)
        syncMarksToWebView()
        if let p = pendingPlayback {
            pushPlaybackToWebView(index: p.index, elapsedMs: p.elapsedMs, durationMs: p.durationMs, playing: p.playing)
        }
    }

    // MARK: Appearance & Flags

    func syncAppearance() {
        updateWebBackground()
        sideMargin = computeSideMargin(viewportWidth: lastViewportWidth)
        guard isReady else { return }
        syncFontsToWebView()
        let resolved = appearance.resolvedPaper
        var payload = appearance.settings.script(resolved: resolved, vertical: false)
        payload["mode"] = "scrolled"
        payload["writing"] = NSNull()
        payload["top"] = topInset
        payload["bottom"] = bottomInset
        payload["margin"] = sideMargin
        payload["eink"] = appearance.einkOn
        payload["einkGray"] = EInk.grayscale
        call("yy.applySettings(s)", ["s": payload])
        syncRootFlag("data-yy-audio-focus", on: audioFocus)
        syncRootFlag("data-yy-clean-fillers", on: cleanFillers)
        syncRootFlag("data-yy-blind", on: blindBlur)
    }

    func syncFontsToWebView() {
        guard isReady else { return }
        let css = MediaReaderHTMLBuilder.installedFontsCSS()
        let js = """
        let el = document.getElementById('yy-fonts');
        if (!css) { if (el) el.remove(); return; }
        if (!el) {
            el = document.createElement('style');
            el.id = 'yy-fonts';
            document.head.appendChild(el);
        }
        if (el.textContent !== css) el.textContent = css;
        """
        webView.callAsyncJavaScript(js, arguments: ["css": css], in: nil, in: .page, completionHandler: nil)
    }

    private func updateWebBackground() {
        let bg = appearance.paper.platformBackground
        #if os(macOS)
        webView.underPageBackgroundColor = bg
        #else
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        #endif
    }

    private func syncRootFlag(_ attr: String, on: Bool) {
        guard isReady else { return }
        let js = on
            ? "document.documentElement.setAttribute(a, '1');"
            : "document.documentElement.removeAttribute(a);"
        webView.callAsyncJavaScript(js, arguments: ["a": attr], in: nil, in: .page, completionHandler: nil)
    }

    // MARK: Live Playback Sync & Smart Scroll-Detach

    func syncPlayback(activeIndex: Int?, elapsedMs: Double, durationMs: Double, playing: Bool) {
        let prevIndex = self.activeIndex
        self.activeIndex = activeIndex
        self.isPlaying = playing
        pendingPlayback = (activeIndex, elapsedMs, durationMs, playing)
        guard isReady else { return }

        pushPlaybackToWebView(index: activeIndex, elapsedMs: elapsedMs, durationMs: durationMs, playing: playing)

        if let idx = activeIndex {
            if !isUserDetached, playing, (idx != prevIndex || idx != lastAutoScrolledIndex) {
                lastAutoScrolledIndex = idx
                scrollToSentence(idx, animated: true, align: "third", markAuto: true)
            } else if isUserDetached {
                refreshDetachDirection()
            }
        }
    }

    private func pushPlaybackToWebView(index: Int?, elapsedMs: Double, durationMs: Double, playing: Bool) {
        if let idx = index {
            let opts: [String: Any] = [
                "durationMs": max(800, durationMs),
                "elapsedMs": max(0, elapsedMs),
                "playing": playing,
            ]
            call("yy.setActive(s, o)", ["s": idx, "o": opts])
        } else {
            call("yy.setActive(null)")
        }
    }

    func scrollToSentence(_ index: Int, animated: Bool = true, align: String = "third", markAuto: Bool = false) {
        guard isReady else { return }
        if markAuto {
            suppressDetachUntil = Date().addingTimeInterval(0.75)
        }
        call("yy.scrollToSentence(s, a, { align })", ["s": index, "a": animated, "align": align])
    }

    func returnToVoice() {
        isUserDetached = false
        guard let idx = activeIndex else { return }
        lastAutoScrolledIndex = idx
        scrollToSentence(idx, animated: true, align: "third", markAuto: true)
    }

    private func userInteractedWithScroll() {
        guard isPlaying, activeIndex != nil else { return }
        if Date() > suppressDetachUntil {
            refreshDetachDirection()
        }
    }

    private func refreshDetachDirection() {
        guard let idx = activeIndex, let total = document?.lines.count, total > 0 else {
            isUserDetached = false
            return
        }
        let delta = visibleSentence - idx
        if abs(delta) >= 12 {
            isUserDetached = true
            detachDirection = delta > 0 ? .above : .below
        } else if abs(delta) <= 4 {
            isUserDetached = false
        }
    }

    // MARK: Highlights (Audio-Bound Marks) & Real SelectionCardHost / WordCardHost / CompanionHost

    func syncCompanionHost(
        library: Library,
        bookID: String,
        summary: BookSummary?,
        detail: BookDetail?,
        chapterTitle: String?,
        mediaContext: (() -> (title: String, window: String))?
    ) {
        let bookChanged = self.bookID != bookID
        self.library = library
        self.bookID = bookID
        self.companionSummary = summary
        self.companionDetail = detail
        self.chapterTitle = chapterTitle
        self.companionMediaContext = mediaContext
        if bookChanged {
            companion.loadBookState()
            companion.refreshCoverageSummary()
        }
    }

    func syncMarks(_ list: [MediaReaderMark]) {
        mediaMarks = list
        // Keep `openMark` live when style or note changes, or close it if deleted.
        if let om = openMark {
            if let updated = list.first(where: { $0.id == om.mark.id }) {
                openMark = MediaReaderOpenMark(mark: updated, anchor: om.anchor, rect: om.rect)
            } else {
                openMark = nil
            }
        }
        syncMarksToWebView()
    }

    private func syncMarksToWebView() {
        guard isReady else { return }
        let specs: [[String: Any]] = mediaMarks.map { m in
            [
                "id": m.id,
                "start": ["s": Int(m.start.sentence), "o": Int(m.start.offset)],
                "end": ["s": Int(m.end.sentence), "o": Int(m.end.offset)],
                "style": m.style.css,
            ]
        }
        call("yy.setMarks(m)", ["m": specs])
    }

    func clearSelection() {
        selection = nil
        if isReady { call("yy.clearSelection()") }
    }

    func dismissCards() {
        selection = nil
        openMark = nil
        lookup = nil
        fullDefinitionShown = false
        sentenceTranslation = nil
        if isReady {
            call("yy.clearSelection()")
            call("yy.setActiveMark(null)")
            call("yy.setLooking(null, null)")
        }
    }

    // MARK: SelectionCardHost

    var overlappingSelectionMark: Mark? {
        guard let sel = selection else { return nil }
        let s0 = UInt32(max(0, sel.start.s))
        let s1 = UInt32(max(0, sel.end.s))
        return mediaMarks.first { m in
            m.section == sel.section && m.start.sentence <= s1 && m.end.sentence >= s0
        }?.coreMark
    }

    var hasSpeakerContext: Bool { false }
    var canPin: Bool { false }

    @discardableResult
    func mark(_ style: MarkStyle? = nil, note: String? = nil) -> Mark? {
        guard let sel = selection else { return nil }
        let chosen = style ?? lastStyle
        lastStyle = chosen
        let created = onSaveMark?(sel, chosen, note)
        clearSelection()
        return created
    }

    func setStyle(_ style: MarkStyle, of mark: Mark) {
        lastStyle = style
        onUpdateMarkStyle?(mark, style)
    }

    func deleteMark(_ mark: Mark) {
        onDeleteMark?(mark)
        if openMark?.mark.id == mark.id {
            openMark = nil
            call("yy.setActiveMark(null)")
        }
    }

    func copySelection() {
        let text = selection?.text ?? openMark?.mark.text ?? ""
        guard !text.isEmpty else { return }
        copyText(text)
        dismissCards()
        show(Library.Toast(icon: "doc.on.doc", title: String(localized: "已复制所选文字"), detail: ""))
    }

    func copyText(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    func copyQuoteAndNote(_ mark: Mark) {
        let out = [mark.text, mark.note].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n\n")
        copyText(out)
        dismissCards()
        show(Library.Toast(icon: "doc.on.doc", title: String(localized: "已复制原文与想法"), detail: ""))
    }

    func readFromSelection() {
        if let sel = selection {
            onSeekSentence?(sel.start.s)
        }
        dismissCards()
    }

    func pickSpeakerFromMenu() {}
    func pinHere(section: UInt32, sentence: Int) {}

    // MARK: WordCardHost

    func say(_ text: String, language: String? = nil) {
        let lang = ShadowingTextSplitter.effectiveLanguage(language: language ?? document?.lang ?? "", text: text)
        ShadowingSpeaker.shared.speak(
            text: text,
            language: lang,
            voice: nil,
            rate: 1.0,
            onProgress: { _ in },
            onFinish: { _ in }
        )
    }

    func buildSelectionShadowingRequest(
        rawText: String,
        contextSentence: String? = nil,
        initialWordInfo: ShadowingWordInfo? = nil,
        forceWord: Bool = false,
        language: String? = nil,
        onPauseMedia: @escaping @MainActor () -> Void
    ) -> ShadowingPracticeRequest? {
        let classified = ShadowingTextSplitter.classify(rawText, forceWord: forceWord)
        guard !classified.items.isEmpty else { return nil }
        onPauseMedia()
        let resolvedLang = (language?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? language! : nil)
            ?? document?.lang
            ?? "auto"
        let trimmedCtx = contextSentence?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usableCtx: String? = (trimmedCtx != nil && trimmedCtx != classified.fullText && !(trimmedCtx?.isEmpty ?? true)) ? trimmedCtx : nil
        let targetBookID = bookID.isEmpty ? (document?.docKey ?? "media") : bookID
        let section = document?.section ?? 0
        let sentenceIdx = UInt32(max(0, activeIndex ?? 0))
        return ShadowingPracticeRequest(
            mode: classified.mode,
            items: classified.items,
            initialIndex: 0,
            fullText: classified.fullText,
            contextSentence: usableCtx,
            initialWordInfo: initialWordInfo,
            language: resolvedLang,
            dataDir: library?.dataDir ?? LiveVoiceModel.context?.dataDir,
            onPlayOriginal: { item, rate, _, progress, onFinish in
                onPauseMedia()
                let lang = ShadowingTextSplitter.effectiveLanguage(language: resolvedLang, text: item.text)
                ShadowingSpeaker.shared.speak(text: item.text, language: lang, voice: nil, rate: rate, onProgress: progress, onFinish: onFinish)
            },
            onStopOriginal: {
                ShadowingSpeaker.shared.stopSpeech()
            },
            onLookupWord: { [core] word in
                let clean = ShadowingTextSplitter.cleanLookupToken(word)
                guard !clean.isEmpty else { return nil }
                if let entry = (try? core.lookUp(word: clean)) ?? nil {
                    let sys = SystemDictionary.define(clean)
                    return ShadowingWordInfo(phonetic: sys?.phonetic, meaning: entry.summary)
                }
                if let sys = SystemDictionary.define(clean) {
                    let pos = sys.partOfSpeech.map { "\($0) " } ?? ""
                    return ShadowingWordInfo(phonetic: sys.phonetic, meaning: pos + sys.meaning)
                }
                return nil
            },
            isWordSaved: { [core] word in
                let clean = ShadowingTextSplitter.cleanLookupToken(word).lowercased()
                guard !clean.isEmpty else { return false }
                let words = (try? core.words()) ?? []
                return words.contains { $0.word.lowercased() == clean && !$0.known }
            },
            onToggleVocab: { [weak self, core] word, info, context, save in
                let clean = ShadowingTextSplitter.cleanLookupToken(word)
                guard !clean.isEmpty else { return false }
                if save {
                    _ = try? core.addWord(
                        word: clean,
                        phonetic: info?.phonetic,
                        meaning: info?.meaning ?? "",
                        book: targetBookID,
                        section: section,
                        sentence: sentenceIdx,
                        context: context ?? ""
                    )
                } else {
                    try? core.deleteWord(word: clean)
                }
                self?.syncVocab()
                NotificationCenter.default.post(name: .vocabChanged, object: nil)
                return save
            }
        )
    }

    func formatNotesMarkdown(title: String, subtitle: String? = nil, marks: [MediaReaderMark]) -> String {
        var out: [String] = []
        out.append("# \(title)")
        if let subtitle, !subtitle.isEmpty {
            out.append("_\(subtitle)_")
        }
        out.append("")
        for m in marks {
            let clock = m.startSec.map { "[\(MediaReaderHTMLBuilder.formatClock($0))] " } ?? ""
            out.append("> \(clock)\(m.text)")
            if let note = m.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                out.append("")
                out.append(note)
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    #if os(macOS)
    /// Handles shared Book-Reader mark/card keyboard shortcuts (`1–4` highlight styles, `Delete/Backspace` delete open mark, `Esc` dismiss).
    func handleCardOrMarkKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        if event.keyCode == 53 { // Esc
            if selection != nil || openMark != nil || lookup != nil || sentenceTranslation != nil {
                dismissCards()
                return true
            }
            if searchShown {
                closeSearch()
                return true
            }
            return false
        }
        if (event.keyCode == 51 || event.keyCode == 117),
           let target = openMark?.mark.coreMark ?? overlappingSelectionMark {
            deleteMark(target)
            return true
        }
        if let c = event.charactersIgnoringModifiers, let n = Int(c), (1 ... MarkStyle.colours.count).contains(n) {
            let style = MarkStyle.colours[n - 1]
            if selection != nil {
                _ = mark(style, note: nil)
                return true
            }
            if let open = openMark {
                if open.mark.style == style {
                    deleteMark(open.mark.coreMark)
                } else {
                    setStyle(style, of: open.mark.coreMark)
                }
                return true
            }
        }
        return false
    }
    #endif

    func openSelectionShadowing(
        _ rawText: String,
        contextSentence: String? = nil,
        initialWordInfo: ShadowingWordInfo? = nil,
        forceWord: Bool = false,
        section: UInt32? = nil,
        language: String? = nil
    ) {
        dismissCards()
        onShadowSelection?(rawText, contextSentence, initialWordInfo, forceWord)
    }

    func keep(_ on: Bool) {
        guard var l = lookup else { return }
        let targetBook = bookID.isEmpty ? (document?.docKey ?? "media") : bookID
        if !on {
            try? core.deleteWord(word: l.headword)
            l.kept = false
            show(Library.Toast(icon: "bookmark.slash", title: String(localized: "已从生词本移除「\(l.headword)」"), detail: ""))
        } else {
            let meaning = l.definition?.line ?? l.gloss ?? ""
            _ = try? core.addWord(
                word: l.headword,
                phonetic: l.definition?.phonetic,
                meaning: meaning,
                book: targetBook,
                section: l.section,
                sentence: UInt32(max(0, l.start.s)),
                context: l.context
            )
            l.kept = true
            show(Library.Toast(icon: "bookmark", title: String(localized: "已加入生词本「\(l.headword)」"), detail: ""))
        }
        lookup = l
        syncVocab()
        NotificationCenter.default.post(name: .vocabChanged, object: nil)
    }

    func closeLookup() {
        lookup = nil
        fullDefinitionShown = false
        if isReady { call("yy.setLooking(null, null)") }
    }

    // MARK: CompanionHost

    var companionListeningPosition: Position? {
        guard let sec = document?.section, let idx = activeIndex else { return nil }
        return Position(section: sec, sentence: UInt32(max(0, idx)))
    }

    var companionCurrentPosition: Position? {
        guard let sec = document?.section else { return nil }
        return Position(section: sec, sentence: UInt32(max(0, activeIndex ?? visibleSentence)))
    }

    func clearCompanionQuote() {
        companionQuote = nil
        companionAnchor = nil
    }

    func returnFromCompanionSource() {
        guard let spot = companionReturnSpot else { return }
        clearCompanionSourceHighlight()
        companion.shown = nil
        onJumpToPosition?(spot)
        companionReturnSpot = nil
    }

    func show(_ toast: Library.Toast) {
        if let onShowToast {
            onShowToast(toast)
        } else if toast.icon.hasPrefix("exclamationmark") {
            onErrorToast?(toast.title)
        } else {
            onToast?(toast.title)
        }
    }

    func clearCompanionSourceHighlight() {
        if isReady { call("yy.setSource(null)") }
    }

    func keepCompanionMarkShown(_ id: String) {
        if isReady { call("yy.setActiveMark(id)", ["id": id]) }
    }

    func reloadNotes() {
        onReloadNotes?()
    }

    func discardPendingReadSpans() {}
    func flushReadCoverageAsync() async {}
    func estimatedPage(section: UInt32, sentence: Int) -> Int? { nil }

    func jumpToCompanionSource(_ position: Position, span: TextSpan?) {
        if companionReturnSpot == nil, let cur = companionCurrentPosition {
            companionReturnSpot = cur
        }
        onJumpToPosition?(position)
        scrollToSentence(Int(position.sentence), animated: true, align: "third", markAuto: true)
    }

    func playFromCompanionSource(_ position: Position) {
        onPlayFromPosition?(position)
    }

    func goToMark(_ mark: Mark) {
        onJumpToPosition?(Position(section: mark.section, sentence: mark.start.sentence))
        scrollToSentence(Int(mark.start.sentence), animated: true, align: "third", markAuto: true)
    }

    func captureCompanionAnchor(from selection: TextSelection) -> CompanionAnchor {
        CompanionAnchor(
            markID: nil,
            section: selection.section,
            start: TextPoint(sentence: UInt32(max(0, selection.start.s)), offset: UInt32(max(0, selection.start.o))),
            end: TextPoint(sentence: UInt32(max(0, selection.end.s)), offset: UInt32(max(0, selection.end.o))),
            text: selection.text
        )
    }

    func captureCompanionAnchor(from mark: Mark) -> CompanionAnchor {
        CompanionAnchor(
            markID: mark.id,
            section: mark.section,
            start: mark.start,
            end: mark.end,
            text: mark.text
        )
    }

    // MARK: Vocabulary & Dictionary Lookup

    func syncVocab() {
        guard isReady else { return }
        let words = ((try? core.words()) ?? []).filter { !$0.known }.map(\.word)
        call("yy.setLookup(true, true, true)")
        call("yy.setVocab(w)", ["w": words])
    }

    func lookUpWord(
        _ raw: String,
        context: String,
        rect: CGRect,
        start: ReaderMessage.Point? = nil,
        end: ReaderMessage.Point? = nil,
        lang: String? = nil
    ) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        selection = nil
        openMark = nil
        fullDefinitionShown = false
        let entry = (try? core.lookUp(word: cleaned)) ?? nil
        let sysDef = SystemDictionary.define(cleaned)
        let def: WordDefinition? = if let entry {
            WordDefinition(
                headword: entry.headword,
                phonetic: sysDef?.phonetic,
                partOfSpeech: sysDef?.partOfSpeech,
                meaning: entry.summary
            )
        } else {
            sysDef
        }
        let headword = def?.headword ?? cleaned
        let saved = ((try? core.words()) ?? []).contains {
            $0.word.lowercased() == headword.lowercased() && !$0.known
        }
        let pt = start ?? ReaderMessage.Point(s: max(0, activeIndex ?? 0), o: 0)
        let endPt = end ?? pt
        let wl = WordLookup(
            word: cleaned,
            section: document?.section ?? 0,
            start: pt,
            end: endPt,
            context: context,
            rect: rect,
            definition: def,
            gloss: nil,
            readingGloss: nil,
            count: nil,
            kept: saved,
            dictionary: entry?.dictionary,
            html: entry?.html,
            lang: lang ?? document?.lang
        )
        lookup = wl
        if wl.definition == nil && wl.html == nil {
            let lookupID = wl.id
            Task { [weak self] in
                guard let self else { return }
                let (translated, _) = await self.translateSingleText(cleaned)
                if self.lookup?.id == lookupID {
                    self.lookup?.gloss = translated
                }
            }
        }
    }

    // MARK: Bilingual Paragraph & Sentence Translation

    func selectTranslateTargetLang(_ code: String) {
        let next = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next != translateTargetLang else { return }
        translateTargetLang = next.isEmpty ? "auto" : next
        cachedTranslations.removeAll()
        if translateMode == .off {
            setTranslateMode(.bilingual)
        } else {
            setTranslateMode(translateMode)
        }
    }

    func selectBilingualEngine(_ engineID: String) {
        TranslatePrefs.bilingualEngine = engineID
        cachedTranslations.removeAll()
        if translateMode == .off {
            setTranslateMode(.bilingual)
        } else {
            setTranslateMode(translateMode)
        }
    }

    func resolvedTranslateTargetLabel(sample: String? = nil) -> (header: String, defaultLabel: String, activeLabel: String, langCode: String) {
        let probe = sample ?? document?.lines.prefix(3).map(\.text).joined(separator: " ") ?? ""
        let looksZh = Self.looksMostlyChinese(probe)
        let defaultCode = looksZh ? "en" : "zh-Hans"
        let langs = translateSupportedLanguages()
        let defaultLabel = TranslateLanguageHelper.label(for: defaultCode, in: langs)
        let raw = translateTargetLang.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw == "zh-baihua" {
            return (String(localized: "中文文稿 · 书伴 AI 白话译解"), defaultLabel, String(localized: "现代白话文"), "zh-Hans")
        }
        if !raw.isEmpty && raw != "auto" {
            let label = TranslateLanguageHelper.label(for: raw, in: langs)
            return (String(localized: "译为 \(label)"), defaultLabel, label, raw)
        }
        return (String(localized: "译为 \(defaultLabel)"), defaultLabel, defaultLabel, defaultCode)
    }

    func toggleBilingual() {
        let next: TranslateMode = translateMode == .off ? .bilingual : .off
        setTranslateMode(next)
    }

    func setTranslateMode(_ mode: TranslateMode) {
        translateTask?.cancel()
        translateTask = nil
        translateError = nil
        translateMode = mode

        guard isReady else { return }
        guard mode != .off else {
            isTranslating = false
            translateProgress = nil
            call("yy.setTranslations(null)")
            return
        }

        let only = mode == .only
        let cacheKey = "\(loadedDocKey ?? "")|\(translateTargetLang)|\(TranslatePrefs.bilingualEngine)"
        if let cached = cachedTranslations[cacheKey], !cached.isEmpty {
            isTranslating = false
            translateProgress = nil
            call("yy.setTranslations(list, only)", ["list": cached, "only": only])
            return
        }

        isTranslating = true
        translateProgress = (0, 0)
        translateTask = Task { [weak self] in
            guard let self else { return }
            let raw = await self.ask("yy.paragraphs()")
            guard !Task.isCancelled else { return }
            guard let arr = raw as? [[String: Any]], !arr.isEmpty else {
                self.isTranslating = false
                self.translateProgress = nil
                return
            }
            let paras: [(last: Int, text: String)] = arr.compactMap { item in
                guard let last = item["last"] as? Int, let text = item["text"] as? String else { return nil }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : (last, trimmed)
            }
            guard !paras.isEmpty else {
                self.isTranslating = false
                self.translateProgress = nil
                return
            }

            let texts = paras.map(\.text)
            let sample = texts.prefix(3).joined(separator: " ")
            let targetInfo = self.resolvedTranslateTargetLabel(sample: sample)
            let targetLang = targetInfo.langCode
            self.translateProgress = (0, texts.count)

            let translated = await self.translateBatchTexts(texts, targetLang: targetLang) { [weak self] partial in
                guard let self, !Task.isCancelled else { return }
                let done = partial.reduce(0) { $0 + (($1?.isEmpty == false) ? 1 : 0) }
                self.translateProgress = (done, texts.count)
                let items = Self.makeTranslationPayload(paras: paras, translated: partial, lang: targetLang)
                if !items.isEmpty {
                    self.call("yy.setTranslations(list, only)", ["list": items, "only": self.translateMode == .only])
                }
            }
            guard !Task.isCancelled else { return }
            let finalItems = Self.makeTranslationPayload(paras: paras, translated: translated, lang: targetLang)
            self.isTranslating = false
            self.translateProgress = nil
            if !finalItems.isEmpty {
                self.cachedTranslations[cacheKey] = finalItems
                self.call("yy.setTranslations(list, only)", ["list": finalItems, "only": self.translateMode == .only])
            } else {
                let err = String(localized: "翻译暂未返回结果，可在「设置 › 工具」查看或切换翻译引擎")
                self.translateError = err
                if let onErr = self.onErrorToast { onErr(err) } else { self.onToast?(err) }
                self.translateMode = .off
            }
        }
    }

    func translateSelectionOrSentence(_ text: String, lineIndex: Int, anchor: CGPoint? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        selection = nil
        let pt = anchor ?? CGPoint(x: 320, y: 240)
        let pending = SentenceTranslation(
            section: document?.section ?? 0,
            sentence: lineIndex,
            text: trimmed,
            at: pt,
            translated: nil,
            engineName: nil,
            failed: nil
        )
        sentenceTranslation = pending
        Task { [weak self] in
            guard let self else { return }
            let (out, engine) = await self.translateSingleText(trimmed)
            guard self.sentenceTranslation?.text == trimmed && self.sentenceTranslation?.sentence == lineIndex else { return }
            if let out, !out.isEmpty {
                self.sentenceTranslation?.translated = out
                self.sentenceTranslation?.engineName = engine
            } else {
                self.sentenceTranslation?.failed = String(localized: "暂未获取到译文，请检查网络连接或翻译设置")
            }
        }
    }

    private func translateSingleText(_ text: String) async -> (String?, String?) {
        let targetLang = resolvedTranslateTargetLabel(sample: text).langCode
        let (batch, engine) = await translateBatchTextsWithEngine([text], targetLang: targetLang, onPartial: nil)
        return (batch.first ?? nil, engine)
    }

    private static var builtinFreeFallbackProviders: [TranslateProviderConfig] {
        [
            TranslateProviderConfig(
                id: "builtin-edge-free",
                name: String(localized: "微软翻译"),
                kind: .microsoftEdge,
                enabled: true,
                endpoint: "",
                httpMethod: "",
                headersJson: "",
                bodyTemplate: "",
                resultJsonPath: ""
            ),
            TranslateProviderConfig(
                id: "builtin-google-free",
                name: String(localized: "Google 翻译"),
                kind: .googleFree,
                enabled: true,
                endpoint: "",
                httpMethod: "",
                headersJson: "",
                bodyTemplate: "",
                resultJsonPath: ""
            ),
        ]
    }

    private func translateBatchTexts(
        _ texts: [String],
        targetLang: String,
        onPartial: (([String?]) -> Void)?
    ) async -> [String?] {
        await translateBatchTextsWithEngine(texts, targetLang: targetLang, onPartial: onPartial).0
    }

    private func translateBatchTextsWithEngine(
        _ texts: [String],
        targetLang: String,
        onPartial: (([String?]) -> Void)?
    ) async -> ([String?], String?) {
        let preferred = TranslatePrefs.bilingualEngine
        let isBaihua = translateTargetLang == "zh-baihua"
        let cfg = CompanionConfig.current

        func runAI() async -> ([String?], String?)? {
            guard cfg.isReady else { return nil }
            var out = [String?](repeating: nil, count: texts.count)
            let promptSpec = isBaihua
                ? "自然晓畅的现代简体白话文"
                : (targetLang == "en" ? "natural concise English" : "自然流畅的简体中文")
            for (i, t) in texts.enumerated() {
                if Task.isCancelled { break }
                if let reply = try? await Companion.answer(
                    cfg,
                    system: "You are a literary translator. Translate the user's text directly into \(promptSpec). Output only the translation.",
                    prompt: t,
                    maxTokens: 512,
                    fast: true,
                    source: .other
                ) {
                    let clean = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        out[i] = clean
                        onPartial?(out)
                    }
                }
            }
            return out.contains(where: { $0 != nil }) ? (out, String(localized: "书伴 AI")) : nil
        }

        if isBaihua || preferred == "companion_ai" {
            if let aiOut = await runAI() { return aiOut }
        }

        // 1. Try user-enabled providers (honoring selected bilingualEngine first)
        let configured = MultiEngineTranslator.enabledProviders(core: core)
        var queue: [TranslateProviderConfig] = []
        if let chosen = configured.first(where: { $0.id == preferred }) {
            queue.append(chosen)
        }
        for p in configured where !queue.contains(where: { $0.id == p.id }) {
            queue.append(p)
        }
        // 2. Append zero-key built-in free engines so translation works out of the box even before opening Settings!
        for fallback in Self.builtinFreeFallbackProviders where !queue.contains(where: { $0.kind == fallback.kind }) {
            queue.append(fallback)
        }

        for provider in queue {
            if Task.isCancelled { break }
            let res = await MultiEngineTranslator.translateBatch(
                provider: provider,
                texts: texts,
                targetLang: targetLang,
                onBatch: onPartial
            )
            if res.texts.contains(where: { $0 != nil }) {
                return (res.texts, provider.name)
            }
        }

        // 3. Fallback to Apple on-device Translator if language pack is installed
        let src = Locale.Language(identifier: targetLang == "en" ? "zh-Hans" : "en")
        let dst = Locale.Language(identifier: targetLang)
        if await Translator.pairStatus(from: src, to: dst) == .installed {
            let res = await translator.translate(texts, source: src, target: dst)
            if res.contains(where: { $0 != nil }) { return (res, String(localized: "Apple 翻译")) }
        }

        // 4. Final fallback to Companion AI if configured
        if let aiOut = await runAI() { return aiOut }

        return ([String?](repeating: nil, count: texts.count), nil)
    }

    private static func makeTranslationPayload(
        paras: [(last: Int, text: String)],
        translated: [String?],
        lang: String
    ) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for (i, p) in paras.enumerated() where i < translated.count {
            if let tr = translated[i], !tr.isEmpty {
                out.append(["last": p.last, "text": tr, "lang": lang])
            }
        }
        return out
    }

    private static func looksMostlyChinese(_ text: String) -> Bool {
        var cjk = 0
        var letters = 0
        for scalar in text.unicodeScalars {
            if (0x4E00 ... 0x9FFF).contains(scalar.value) { cjk += 1 }
            else if CharacterSet.letters.contains(scalar) { letters += 1 }
        }
        return cjk >= max(2, letters)
    }

    // MARK: Instant Full-Transcript Search (`⌘F`)

    func setSearchQuery(_ query: String) {
        searchQuery = query
        recomputeSearchHits()
    }

    func closeSearch() {
        searchShown = false
        searchQuery = ""
        searchHits = []
        activeHitIndex = nil
        if isReady { call("yy.setHits(null, null)") }
    }

    private func recomputeSearchHits() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let lines = document?.lines else {
            searchHits = []
            activeHitIndex = nil
            if isReady { call("yy.setHits(null, null)") }
            return
        }
        var hits: [MediaReaderSearchHit] = []
        for line in lines {
            var searchStart = line.text.startIndex
            var nth = 0
            while let r = line.text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart ..< line.text.endIndex) {
                hits.append(MediaReaderSearchHit(
                    id: "\(line.index)-\(nth)",
                    lineIndex: line.index,
                    nth: nth,
                    startSec: line.startSec,
                    snippet: line.text,
                    matched: String(line.text[r])
                ))
                nth += 1
                searchStart = r.upperBound
            }
        }
        searchHits = hits
        if hits.isEmpty {
            activeHitIndex = nil
            if isReady { call("yy.setHits(q, null)", ["q": q]) }
        } else {
            selectSearchHit(0, seekAudio: false)
        }
    }

    func selectSearchHit(_ index: Int, seekAudio: Bool = true) {
        guard searchHits.indices.contains(index) else { return }
        activeHitIndex = index
        let hit = searchHits[index]
        if isReady {
            call("yy.setHits(q, c)", ["q": searchQuery.trimmingCharacters(in: .whitespacesAndNewlines), "c": ["s": hit.lineIndex, "nth": hit.nth]])
            scrollToSentence(hit.lineIndex, animated: true, align: "third", markAuto: true)
        }
        if seekAudio {
            isUserDetached = false
            onSeekSentence?(hit.lineIndex)
        }
    }

    func stepSearchHit(forward: Bool) {
        guard !searchHits.isEmpty else { return }
        let cur = activeHitIndex ?? (forward ? -1 : searchHits.count)
        let next = (cur + (forward ? 1 : -1) + searchHits.count) % searchHits.count
        selectSearchHit(next, seekAudio: true)
    }

    // MARK: Bridge Receiving (`ReaderMessage`)

    fileprivate func receive(_ m: ReaderMessage) {
        switch m.type {
        case .ready:
            isReady = true
            syncAppearance()
            syncVocab()
            syncMarksToWebView()
            if !searchQuery.isEmpty { recomputeSearchHits() }
            if let p = pendingPlayback {
                pushPlaybackToWebView(index: p.index, elapsedMs: p.elapsedMs, durationMs: p.durationMs, playing: p.playing)
                if let idx = p.index, idx > 0 {
                    scrollToSentence(idx, animated: false, align: "third", markAuto: true)
                }
            }
            if translateMode != .off {
                setTranslateMode(translateMode)
            }

        case .scroll:
            if let s = m.sentence { visibleSentence = s }
            if let prog = m.progress { scrollProgress = min(1, max(0, prog)) }
            if Date() > suppressDetachUntil, isPlaying, activeIndex != nil {
                refreshDetachDirection()
            }

        case .selection:
            if let start = m.start, let end = m.end, let text = m.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let r = m.rect {
                openMark = nil
                lookup = nil
                fullDefinitionShown = false
                sentenceTranslation = nil
                selection = TextSelection(
                    section: document?.section ?? 0,
                    start: start,
                    end: end,
                    text: text,
                    rect: CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
                )
            } else {
                selection = nil
            }

        case .tap:
            selection = nil
            sentenceTranslation = nil
            if let markID = m.mark, let hitMark = mediaMarks.first(where: { $0.id == markID }) {
                lookup = nil
                fullDefinitionShown = false
                let pt = CGPoint(x: m.x ?? 200, y: m.y ?? 200)
                openMark = MediaReaderOpenMark(mark: hitMark, anchor: pt, rect: nil)
                call("yy.setActiveMark(id)", ["id": markID])
                Task { [weak self] in
                    guard let self,
                          let raw = await self.ask("yy.markRect(id)", ["id": markID]) as? [String: Any],
                          let x = raw["x"] as? Double, let y = raw["y"] as? Double,
                          let w = raw["width"] as? Double, let h = raw["height"] as? Double,
                          w > 0, h > 0,
                          self.openMark?.mark.id == markID else { return }
                    self.openMark = MediaReaderOpenMark(mark: self.openMark?.mark ?? hitMark, anchor: pt, rect: CGRect(x: x, y: y, width: w, height: h))
                }
                return
            }
            openMark = nil
            call("yy.setActiveMark(null)")
            if let word = m.word {
                let wr = CGRect(x: word.rect.x, y: word.rect.y, width: word.rect.width, height: word.rect.height)
                lookUpWord(word.text, context: word.sentence, rect: wr, start: word.start, end: word.end, lang: word.lang)
                return
            }
            lookup = nil
            fullDefinitionShown = false
            if let s = m.sentence, let lines = document?.lines, lines.indices.contains(s) {
                isUserDetached = false
                lastAutoScrolledIndex = s
                onSeekSentence?(s)
            }

        case .doubleTap:
            if let s = m.sentence, let lines = document?.lines, lines.indices.contains(s) {
                let pt = (m.x != nil && m.y != nil) ? CGPoint(x: m.x!, y: m.y!) : nil
                translateSelectionOrSentence(lines[s].text, lineIndex: s, anchor: pt)
            }

        case .markDrag:
            if let dragging = m.dragging {
                markDragging = dragging
            }

        case .markRange:
            if let id = m.id, let start = m.start, let end = m.end, let text = m.text,
               let existing = mediaMarks.first(where: { $0.id == id }) {
                let newStart = TextPoint(sentence: UInt32(max(0, start.s)), offset: UInt32(max(0, start.o)))
                let newEnd = TextPoint(sentence: UInt32(max(0, end.s)), offset: UInt32(max(0, end.o)))
                onUpdateMarkRange?(existing.coreMark, newStart, newEnd, text)
                if let r = m.rect, r.width > 0, r.height > 0, openMark?.mark.id == id {
                    let rect = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
                    openMark = MediaReaderOpenMark(mark: openMark?.mark ?? existing, anchor: CGPoint(x: rect.midX, y: rect.minY), rect: rect)
                }
            }

        default:
            break
        }
    }

    #if os(macOS)
    private func buildContextMenuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let sel = selection {
            items.append(ActionMenuItem(String(localized: "从这句听"), symbol: "play.fill") { [weak self] in
                guard let self else { return }
                self.readFromSelection()
            })
            items.append(ActionMenuItem(String(localized: "划线"), symbol: "highlighter") { [weak self] in
                guard let self else { return }
                _ = self.mark(self.lastStyle, note: nil)
            })
            items.append(ActionMenuItem(String(localized: "写想法"), symbol: "square.and.pencil") { [weak self] in
                guard let self else { return }
                self.onThoughtSelection?(sel)
            })
            items.append(ActionMenuItem(String(localized: "查词典"), symbol: "character.book.closed") { [weak self] in
                guard let self else { return }
                let ctx = self.document?.lines[safe: sel.start.s]?.text ?? sel.text
                self.lookUpWord(sel.text, context: ctx, rect: sel.rect, start: sel.start, end: sel.end)
            })
            items.append(ActionMenuItem(String(localized: "翻译所选"), symbol: "translate") { [weak self] in
                guard let self else { return }
                if let onMulti = self.onMultiTranslate {
                    onMulti(sel.text)
                    self.clearSelection()
                } else {
                    self.translateSelectionOrSentence(sel.text, lineIndex: sel.start.s, anchor: CGPoint(x: sel.rect.midX, y: sel.rect.maxY))
                }
            })
            items.append(ActionMenuItem(String(localized: "问书伴"), symbol: "sparkle") { [weak self] in
                guard let self else { return }
                let anchor = self.captureCompanionAnchor(from: sel)
                self.onOpenCompanion?(sel.text, anchor)
                self.clearSelection()
            })
            items.append(.separator())
            items.append(ActionMenuItem(String(localized: "复制"), symbol: "doc.on.doc") { [weak self] in
                self?.copySelection()
            })
        }
        return items
    }
    #endif

    // MARK: JS Bridge Helpers

    func call(_ expression: String, _ arguments: [String: Any] = [:]) {
        webView.callAsyncJavaScript("if (window.yy) \(expression);", arguments: arguments, in: nil, in: .page, completionHandler: nil)
    }

    func ask(_ expression: String, _ arguments: [String: Any] = [:]) async -> Any? {
        try? await webView.callAsyncJavaScript("return window.yy ? (\(expression)) : null;", arguments: arguments, contentWorld: .page)
    }
}

// MARK: - SwiftUI Host View (`NSViewRepresentable` / `UIViewRepresentable`)

#if os(macOS)
struct MediaReaderWebHost: NSViewRepresentable {
    let controller: MediaReaderController

    func makeNSView(context: Context) -> ReaderWebView {
        controller.webView
    }

    func updateNSView(_ nsView: ReaderWebView, context: Context) {}
}
#else
struct MediaReaderWebHost: UIViewRepresentable {
    let controller: MediaReaderController

    func makeUIView(context: Context) -> ReaderWebView {
        controller.webView
    }

    func updateUIView(_ uiView: ReaderWebView, context: Context) {}
}
#endif
