#if os(macOS)
import AppKit
import Foundation
import Network
import SwiftUI
import Testing
@testable import Yuyue

@MainActor
struct MacSettingsSearchTests {
    @Test func `every settings anchor is indexed exactly once and spans all pages`() {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let anchors = items.map(\.anchor)
        #expect(anchors.count == Set(anchors).count)
        #expect(Set(anchors) == Set(SettingsAnchor.allCases))

        let coveredPages = Set(items.map(\.page))
        #expect(coveredPages == Set(SettingsPage.allCases))
    }

    @Test func `liquid glass entry respects runtime platform support flag`() {
        let supported = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let unsupported = SettingsSearchIndex.allItems(liquidGlassSupported: false)
        #expect(supported.contains { $0.anchor == .appearanceLiquidGlass })
        #expect(!unsupported.contains { $0.anchor == .appearanceLiquidGlass })
    }

    @Test func `empty or whitespace query returns no search matches`() {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        #expect(SettingsSearchIndex.search("", in: items).isEmpty)
        #expect(SettingsSearchIndex.search("   \n\t  ", in: items).isEmpty)
    }

    @Test func `exact Chinese title match ranks first`() throws {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let hits = SettingsSearchIndex.search("纸色", in: items)
        let top = try #require(hits.first)
        #expect(top.item.anchor == .readingPaper)
        #expect(top.item.page == .reading)
    }

    @Test(arguments: [
        ("zs", SettingsAnchor.readingPaper),
        ("zhise", SettingsAnchor.readingPaper),
        ("fyfs", SettingsAnchor.readingLayoutMode),
        ("ziti", SettingsAnchor.readingFont),
        ("jgy", SettingsAnchor.syncWebDAV),
    ])
    func `pinyin and initials find expected settings`(query: String, expected: SettingsAnchor) {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let hits = SettingsSearchIndex.search(query, in: items)
        #expect(hits.contains { $0.item.anchor == expected })
    }

    @Test(arguments: [
        ("webdav", SettingsAnchor.syncWebDAV),
        ("s3", SettingsAnchor.syncS3),
        ("r2", SettingsAnchor.syncS3),
        ("koreader", SettingsAnchor.syncKosync),
        ("bookorbit", SettingsAnchor.syncKosync),
        ("obsidian", SettingsAnchor.notesObsidian),
        ("dark", SettingsAnchor.appearanceMode),
        ("snapshot", SettingsAnchor.dataSnapshots),
        ("mdx", SettingsAnchor.foreignMDict),
        ("deepseek", SettingsAnchor.companionProviders),
        ("privacy", SettingsAnchor.aboutPrivacy),
        ("left hand", SettingsAnchor.readingTapTurnZone),
    ])
    func `english keywords find corresponding settings`(query: String, expected: SettingsAnchor) {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let hits = SettingsSearchIndex.search(query, in: items)
        #expect(hits.contains { $0.item.anchor == expected })
    }

    @Test(arguments: [
        ("界面字体", SettingsAnchor.appearanceFont),
        ("ui font", SettingsAnchor.appearanceFont),
        ("文字大小", SettingsAnchor.appearanceTextScale),
        ("text size", SettingsAnchor.appearanceTextScale),
    ])
    func `appearance typography queries find font and text size settings`(query: String, expected: SettingsAnchor) {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let hits = SettingsSearchIndex.search(query, in: items)
        #expect(hits.contains { $0.item.anchor == expected })
    }

    @Test func `ui typography clamps scale, formats percentage, and updates active font and factor`() {
        let prevFont = UserDefaults.standard.string(forKey: UITypography.fontKey)
        let prevScale = UserDefaults.standard.object(forKey: UITypography.scaleKey)
        defer {
            if let prevFont { UserDefaults.standard.set(prevFont, forKey: UITypography.fontKey) }
            else { UserDefaults.standard.removeObject(forKey: UITypography.fontKey) }
            if let prevScale { UserDefaults.standard.set(prevScale, forKey: UITypography.scaleKey) }
            else { UserDefaults.standard.removeObject(forKey: UITypography.scaleKey) }
            UITypography.shared.reloadFromDefaults()
        }

        #expect(UITypography.clampScale(0) == 1.0)
        #expect(UITypography.clampScale(.nan) == 1.0)
        #expect(UITypography.clampScale(0.5) == 0.92)
        #expect(UITypography.clampScale(2.0) == 1.24)
        #expect(UITypography.clampScale(1.13) == 1.16)
        #expect(!UITypography.scaleLabel(1.16).isEmpty)

        UITypography.shared.setFont("serif")
        #expect(UITypography.shared.fontID == "serif")
        #expect(UITypography.shared.activeFamily == "Songti SC")

        UITypography.shared.setScale(1.16)
        #expect(abs(UITypography.shared.userScale - 1.16) < 0.001)
        #expect(abs(TextScale.shared.factor - 1.16) < 0.001)

        UITypography.shared.setFont("system")
        UITypography.shared.setScale(1.0)
        #expect(UITypography.shared.activeFamily == nil)
        #expect(abs(TextScale.shared.factor - 1.0) < 0.001)

        // Default UIFontRow preset is 资源圆体 (hanrounded) and stays separate from 阅读's FontRow.
        let prevUIRow = UserDefaults.standard.object(forKey: UIFontRow.key)
        defer {
            if let prevUIRow { UserDefaults.standard.set(prevUIRow, forKey: UIFontRow.key) }
            else { UserDefaults.standard.removeObject(forKey: UIFontRow.key) }
        }
        UserDefaults.standard.removeObject(forKey: UIFontRow.key)
        #expect(UIFontRow.ids() == ["hanrounded"])
        #expect(FontShelf.shared.info("hanrounded")?.files.first?.file == "ResourceHanRoundedCN-Medium.ttf")
    }

    @Test func `listening rate search item advertises 3x upper bound`() throws {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let rateItem = try #require(items.first { $0.anchor == .listeningRate })
        #expect(rateItem.detail.contains("3.0×"))
    }

    @Test func `multi-term query narrows across page and row terms`() throws {
        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let hits = SettingsSearchIndex.search("外文 发音", in: items)
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.item.page == .foreign })
        let anchors = Set(hits.map(\.item.anchor))
        #expect(anchors.contains(.foreignAutoSpeak) || anchors.contains(.foreignAccent))
    }

    @Test func `recent searches deduplicate, preserve order, and cap at four`() throws {
        let suite = "app.yuyue.tests.settings-search-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let items = SettingsSearchIndex.allItems(liquidGlassSupported: true)
        let sequence: [SettingsAnchor] = [
            .generalLanguage,
            .readingPaper,
            .syncWebDAV,
            .notesObsidian,
            .dataSnapshots,
            .readingPaper,
        ]
        for anchor in sequence {
            SettingsSearchIndex.recordRecent(anchor, defaults: defaults)
        }

        let recents = SettingsSearchIndex.recentItems(from: items, defaults: defaults)
        #expect(recents.map(\.anchor) == [
            .readingPaper,
            .dataSnapshots,
            .notesObsidian,
            .syncWebDAV,
        ])

        SettingsSearchIndex.clearRecent(defaults: defaults)
        #expect(SettingsSearchIndex.recentItems(from: items, defaults: defaults).isEmpty)
    }

    @Test func `highlighting marks matched characters for both direct and pinyin queries`() {
        let direct = SettingsSearchIndex.highlighted("书架封面大小", query: "封面", accent: .orange)
        let directRuns = direct.runs.filter { $0.foregroundColor != nil }
        #expect(!directRuns.isEmpty)

        let pinyin = SettingsSearchIndex.highlighted("纸色", query: "zs", accent: .orange)
        let pinyinRuns = pinyin.runs.filter { $0.foregroundColor != nil }
        #expect(!pinyinRuns.isEmpty)
    }

    @Test func `settings search corner and overlay render cleanly in light and dark modes`() throws {
        let previewDir = ProcessInfo.processInfo.environment["YY_SETTINGS_SEARCH_PREVIEW_DIR"]
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
        if let previewDir {
            try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
        }

        let cases: [(name: String, dark: Bool, view: AnyView)] = [
            ("corner-and-highlight-light", false, AnyView(
                HStack(alignment: .top, spacing: 0) {
                    SettingsSidebar(page: .constant(.appearance), tint: .byDefault)
                    VStack(spacing: 0) {
                        SettingsPageHeader(page: .appearance)
                        ScrollView {
                            AppearanceSettings()
                                .padding(.leading, 24)
                                .padding(.trailing, 18)
                                .padding(.top, 10)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(YYColor.bg)
                }
                .environment(\.settingsHighlightedAnchor, .appearanceTint)
                .overlay(alignment: .topTrailing) {
                    SettingsCorner(compact: true, searchOpen: .constant(false))
                        .padding(.trailing, 10)
                        .padding(.top, 13)
                }
            )),
            ("search-empty-light", false, AnyView(
                HStack(alignment: .top, spacing: 0) {
                    SettingsSidebar(page: .constant(.appearance), tint: .byDefault)
                    VStack(spacing: 0) {
                        SettingsPageHeader(page: .appearance)
                        AppearanceSettings().padding(.horizontal, 24).padding(.top, 10)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(YYColor.bg)
                }
                .overlay(alignment: .topTrailing) {
                    SettingsCorner(compact: true, searchOpen: .constant(true))
                        .padding(.trailing, 10)
                        .padding(.top, 13)
                }
                .overlay {
                    SettingsSearchOverlay(initialQuery: "", close: {}, jump: { _ in })
                }
            )),
            ("search-query-light", false, AnyView(
                ZStack {
                    YYColor.bg
                    SettingsSearchOverlay(initialQuery: "翻页", close: {}, jump: { _ in })
                }
            )),
            ("search-query-dark", true, AnyView(
                ZStack {
                    YYColor.bg
                    SettingsSearchOverlay(initialQuery: "webdav", close: {}, jump: { _ in })
                }
            )),
        ]

        for entry in cases {
            let size = NSSize(width: 960, height: 620)
            let framed = entry.view
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, entry.dark ? .dark : .light)
                .transaction { $0.disablesAnimations = true }
            let hosting = NSHostingView(rootView: framed)
            hosting.appearance = NSAppearance(named: entry.dark ? .darkAqua : .aqua)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            #expect(png.count > 1000)
            if let previewDir {
                try png.write(to: previewDir.appending(path: "\(entry.name).png"))
            }
        }
    }

    @Test func `non-sandboxed macOS snapshots folder stays inside library data dir`() throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "yuyue-snap-folder-\(UUID().uuidString)", directoryHint: .isDirectory)
        let prevDebugLib = UserDefaults.standard.string(forKey: "debugLibrary")
        defer {
            if let prevDebugLib { UserDefaults.standard.set(prevDebugLib, forKey: "debugLibrary") }
            else { UserDefaults.standard.removeObject(forKey: "debugLibrary") }
            try? FileManager.default.removeItem(at: scratch)
        }
        UserDefaults.standard.set(scratch.path(percentEncoded: false), forKey: "debugLibrary")
        let library = try Library()

        // Clear debugLibrary so Snapshots.folder evaluates the real macOS sandbox check.
        UserDefaults.standard.removeObject(forKey: "debugLibrary")
        let folder = Snapshots(library: library).folder.standardizedFileURL
        let expected = library.dataDir.appending(path: "snapshots", directoryHint: .isDirectory).standardizedFileURL
        if !Snapshots.isSandboxedMac {
            #expect(folder == expected)
            #expect(folder != URL.documentsDirectory.standardizedFileURL)
        }
    }

    @Test func `settings sidebar clicks switch to reading and data without leaking scroll views`() throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "yuyue-settings-perf-\(UUID().uuidString)", directoryHint: .isDirectory)
        let prevDebugLib = UserDefaults.standard.string(forKey: "debugLibrary")
        let prevPage = UserDefaults.standard.string(forKey: "settings.page")
        defer {
            if let prevDebugLib { UserDefaults.standard.set(prevDebugLib, forKey: "debugLibrary") }
            else { UserDefaults.standard.removeObject(forKey: "debugLibrary") }
            if let prevPage { UserDefaults.standard.set(prevPage, forKey: "settings.page") }
            else { UserDefaults.standard.removeObject(forKey: "settings.page") }
            try? FileManager.default.removeItem(at: scratch)
        }
        UserDefaults.standard.set(scratch.path(percentEncoded: false), forKey: "debugLibrary")
        let library = try Library()
        UserDefaults.standard.set(SettingsPage.general.rawValue, forKey: "settings.page")

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: MacSettings(library: library).environment(library))
        hosting.frame = NSRect(x: 0, y: 0, width: 1020, height: 640)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        func countSubviews(_ v: NSView) -> Int {
            1 + v.subviews.reduce(0) { $0 + countSubviews($1) }
        }

        // Cycle through every tab twice and verify persistent ScrollView prevents NSView accumulation.
        var pass1Peak = 0
        var pass2Peak = 0
        for pass in 1...2 {
            for p in SettingsPage.allCases {
                UserDefaults.standard.set(p.rawValue, forKey: "settings.page")
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
                window.layoutIfNeeded()
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let count = countSubviews(hosting)
                if pass == 1 {
                    pass1Peak = max(pass1Peak, count)
                } else {
                    pass2Peak = max(pass2Peak, count)
                }
            }
        }
        let peakViews = max(pass1Peak, pass2Peak)
        #expect(peakViews < 240)
        #expect(pass2Peak <= pass1Peak + 4)

        // Verify real mouse clicks on sidebar rows (especially 阅读 and 数据).
        UserDefaults.standard.set(SettingsPage.general.rawValue, forKey: "settings.page")
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        let clickTargets: [(SettingsPage, CGFloat)] = [
            (.appearance, 93),
            (.shortcuts, 125),
            (.reading, 185),
            (.foreign, 217),
            (.listening, 249),
            (.reading, 185),
            (.data, 492),
            (.reading, 185),
        ]
        for (expected, topY) in clickTargets {
            let winPt = NSPoint(x: 92, y: 640 - topY)
            let down = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: winPt,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            ))
            let up = try #require(NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: winPt,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.01,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 0
            ))
            window.sendEvent(down)
            window.sendEvent(up)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            window.layoutIfNeeded()
            window.displayIfNeeded()
            let nowPage = UserDefaults.standard.string(forKey: "settings.page")
            #expect(nowPage == expected.rawValue)
        }
    }

    @Test func `system voice queries on main thread do not block`() {
        let t0 = CFAbsoluteTimeGetCurrent()
        _ = SystemVoice.all(for: "zh")
        _ = SystemVoice.all(for: "en")
        _ = SystemVoice.best(for: "zh")
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        #expect(elapsedMs < 250)
    }

    @Test func companionModelListRefreshDoesNotStallMainThread() async throws {
        let prevPage = UserDefaults.standard.string(forKey: "settings.page")
        let prevLib = UserDefaults.standard.string(forKey: "debugLibrary")
        let prevNoKeychain = UserDefaults.standard.object(forKey: "debugNoKeychain")
        let prevAdded = UserDefaults.standard.stringArray(forKey: "companion.added")
        let prevProvider = UserDefaults.standard.string(forKey: "companion.provider")
        let prevOllamaUrl = UserDefaults.standard.string(forKey: "companion.url.ollama")
        let prevOllamaModel = UserDefaults.standard.string(forKey: "companion.model.ollama")
        let prevOllamaModels = UserDefaults.standard.stringArray(forKey: "companion.models.ollama")
        let scratch = FileManager.default.temporaryDirectory.appending(path: "yuyue-modellist-repro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        // Tiny in-process loopback HTTP server returning grouped `/v1/models` matching a gateway like magpie.
        let sampleModels = [
            "codex/gpt-5.6-luna", "codex/gpt-6-astra", "codex/gpt-6-luna",
            "codex/gpt-6-sol", "codex/gpt-6.1-sol", "codex/gpt-6.1-terra",
            "codex/gpt-6.2-astra", "codex/gpt-6.2-sol", "codex/gpt-6.3-astra",
            "grok/grok-4.7", "grok/grok-4.7@500k",
        ]
        let jsonBody = try JSONSerialization.data(withJSONObject: [
            "object": "list",
            "data": sampleModels.map { ["id": $0, "object": "model"] },
        ])
        let httpResponse = Data(
            ("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(jsonBody.count)\r\nConnection: close\r\n\r\n").utf8
        ) + jsonBody

        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "yuyue.test.modellist.server")
        final class ResumeOnce: @unchecked Sendable { var done = false }
        let once = ResumeOnce()
        let readyPort: UInt16 = try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { state in
                guard !once.done else { return }
                switch state {
                case .ready:
                    once.done = true
                    cont.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let err):
                    once.done = true
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { conn in
                conn.start(queue: queue)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                    conn.send(content: httpResponse, completion: .contentProcessed { _ in
                        conn.cancel()
                    })
                }
            }
            listener.start(queue: queue)
        }
        defer {
            listener.cancel()
            CompanionFocus.shared.page = nil
            CompanionFocus.shared.sheet = nil
            if let prevLib { UserDefaults.standard.set(prevLib, forKey: "debugLibrary") }
            else { UserDefaults.standard.removeObject(forKey: "debugLibrary") }
            if let prevNoKeychain { UserDefaults.standard.set(prevNoKeychain, forKey: "debugNoKeychain") }
            else { UserDefaults.standard.removeObject(forKey: "debugNoKeychain") }
            if let prevPage { UserDefaults.standard.set(prevPage, forKey: "settings.page") }
            else { UserDefaults.standard.removeObject(forKey: "settings.page") }
            if let prevAdded { UserDefaults.standard.set(prevAdded, forKey: "companion.added") }
            else { UserDefaults.standard.removeObject(forKey: "companion.added") }
            if let prevProvider { UserDefaults.standard.set(prevProvider, forKey: "companion.provider") }
            else { UserDefaults.standard.removeObject(forKey: "companion.provider") }
            if let prevOllamaUrl { UserDefaults.standard.set(prevOllamaUrl, forKey: "companion.url.ollama") }
            else { UserDefaults.standard.removeObject(forKey: "companion.url.ollama") }
            if let prevOllamaModel { UserDefaults.standard.set(prevOllamaModel, forKey: "companion.model.ollama") }
            else { UserDefaults.standard.removeObject(forKey: "companion.model.ollama") }
            if let prevOllamaModels { UserDefaults.standard.set(prevOllamaModels, forKey: "companion.models.ollama") }
            else { UserDefaults.standard.removeObject(forKey: "companion.models.ollama") }
            try? FileManager.default.removeItem(at: scratch)
        }
        #expect(readyPort > 0)

        UserDefaults.standard.set(true, forKey: "debugNoKeychain")
        UserDefaults.standard.set(scratch.path(percentEncoded: false), forKey: "debugLibrary")
        UserDefaults.standard.set(SettingsPage.companion.rawValue, forKey: "settings.page")
        UserDefaults.standard.set(["ollama"], forKey: "companion.added")
        UserDefaults.standard.set("ollama", forKey: "companion.provider")
        UserDefaults.standard.set("http://127.0.0.1:\(readyPort)/v1", forKey: "companion.url.ollama")
        UserDefaults.standard.set("codex/gpt-6.2-sol", forKey: "companion.model.ollama")
        UserDefaults.standard.removeObject(forKey: "companion.models.ollama")
        CompanionFocus.shared.reload()

        let library = try Library()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: MacSettings(library: library).environment(library))
        hosting.frame = NSRect(x: 0, y: 0, width: 1020, height: 640)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        try await Task.sleep(for: .milliseconds(100))
        CompanionFocus.shared.page = .models("ollama")
        hosting.layoutSubtreeIfNeeded()

        var maxTickMs: Double = 0
        for i in 0..<24 {
            let t0 = CFAbsoluteTimeGetCurrent()
            try await Task.sleep(for: .milliseconds(40))
            if i == 8 {
                window.layoutIfNeeded()
                hosting.layoutSubtreeIfNeeded()
            }
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            maxTickMs = max(maxTickMs, dt)
        }
        #expect(ModelNames.cached("ollama").count == sampleModels.count)
        #expect(maxTickMs < 400)
    }
}
#endif
