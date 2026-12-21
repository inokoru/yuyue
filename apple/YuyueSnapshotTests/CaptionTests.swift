import Foundation
import SwiftUI
import Testing
import YuyueCore
#if os(macOS)
import AppKit
#endif
@testable import Yuyue

struct CaptionTests {
    @MainActor @Test func all17CaptionStylesHaveDistinctKeysAndDisplayNames() {
        let styles = CaptionStyleId.allOrdered
        #expect(styles.count == 17)
        #expect(Set(styles.map(\.jsKey)).count == 17)
        #expect(styles.allSatisfy { !$0.displayName.isEmpty && !$0.shortTag.isEmpty && $0.signatureHex.hasPrefix("#") })
        #expect(captionDefaultSettings().accentHex.isEmpty)
        #expect(CaptionStyleId.margin.isVertical)
        #expect(!CaptionStyleId.classic.isVertical)
    }

    @MainActor @Test func captionSettingsPersistAndSyncAcrossCoreInstances() throws {
        let rootA = FileManager.default.temporaryDirectory.appending(path: "caption-a-\(UUID())")
        let rootB = FileManager.default.temporaryDirectory.appending(path: "caption-b-\(UUID())")
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }
        let coreA = try YuyueCore.open(dataDir: rootA.path, deviceName: "Mac", platform: "macos")
        let coreB = try YuyueCore.open(dataDir: rootB.path, deviceName: "iPhone", platform: "ios")

        var settings = captionDefaultSettings()
        settings.enabled = true
        settings.style = .prism
        settings.fontId = "serif"
        settings.fontSize = 34
        try coreA.setCaptionSettings(settings: settings)

        let vB = try coreB.syncVersion()
        let delta = try coreA.exportChanges(version: vB)
        _ = try coreB.importChanges(batch: delta)

        let synced = try coreB.captionSettings()
        #expect(synced.enabled)
        #expect(synced.style == .prism)
        #expect(synced.fontId == "serif")
        #expect(synced.fontSize == 34)
    }

    @MainActor @Test func captionTokenTimingsClampFrameAndSpeakerColorAreDeterministic() {
        let sentence = "天下真有这样标致的人物，我今儿才算见了！"
        let spans = captionTokenTimings(text: sentence)
        #expect(spans.map(\.text).joined() == sentence)
        #expect(spans.first?.startRatio == 0.0)
        #expect(spans.last?.endRatio == 1.0)

        let snapped = captionClampFrame(
            xRatio: 0.502, yRatio: 0.782, width: 640, height: 140,
            screenW: 1440, screenH: 900, insetTop: 28, insetBottom: 64, snapCenter: true
        )
        #expect(snapped.snappedX)
        #expect(snapped.snappedY)
        #expect(snapped.left >= 0 && snapped.left + snapped.width <= 1440)

        let c1 = captionSpeakerColorHex(speaker: "王熙凤")
        let c2 = captionSpeakerColorHex(speaker: "王熙凤")
        #expect(c1 == c2)
        #expect(c1.hasPrefix("#") && c1.count == 7)
    }

    @MainActor @Test func captionEngineBuildsValidBridgeJSONForAllStyles() throws {
        let engine = CaptionEngine.shared
        let expectedLabels = ["prismPeek", "prismBilingual", "nextLine", "reading", "prevLine", "brand"]
        for style in CaptionStyleId.allOrdered {
            let line = CaptionEngine.sampleLine(for: style)
            let json = engine.buildBridgeJSON(
                lightBg: false,
                lit: false,
                altPeek: false,
                animateLine: false,
                previewMode: true,
                overrideLine: line
            )
            let data = try #require(json.data(using: .utf8))
            let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(obj["style"] as? String != nil)
            #expect(obj["line"] as? [String: Any] != nil)
            // v2 contract: removed v1 frameless keys & excluded live progress from structural JSON
            #expect(obj["cardHosted"] == nil)
            #expect(obj["autoContrast"] == nil)
            #expect(obj["widthPx"] == nil)
            #expect(obj["progress"] == nil)
            let labels = try #require(obj["labels"] as? [String: String])
            for key in expectedLabels {
                #expect(!(labels[key] ?? "").isEmpty)
            }
        }
        #expect(CaptionStyleId.classic.defaultFontSize == 26)
        #expect(CaptionStyleId.stage.defaultFontSize == 16)
    }

    @MainActor @Test func captionV2ClampsWidthAndStripsV1Params() throws {
        var narrow = captionDefaultSettings()
        narrow.widthPx = 200
        narrow.styleParamsJson = #"{"outline":true,"cloud":true,"bilingual":true,"glow":true}"#
        let sanitizedNarrow = CaptionEngine.sanitizeSettings(narrow)
        #expect(sanitizedNarrow.widthPx == 556)
        let paramsData = try #require(sanitizedNarrow.styleParamsJson.data(using: .utf8))
        let params = try #require(JSONSerialization.jsonObject(with: paramsData) as? [String: Any])
        #expect(params["outline"] == nil)
        #expect(params["cloud"] == nil)
        #expect(params["bilingual"] as? Bool == true)
        #expect(params["glow"] as? Bool == true)

        var wide = sanitizedNarrow
        wide.widthPx = 1280
        let sanitizedWide = CaptionEngine.sanitizeSettings(wide)
        #expect(sanitizedWide.widthPx == 860)

        let engine = CaptionEngine.shared
        let original = engine.settings
        defer { engine.updateSettings { $0 = original } }
        engine.updateSettings {
            $0.widthPx = 200
            $0.styleParamsJson = #"{"outline":true,"cloud":true,"glow":true}"#
        }
        #expect(engine.settings.widthPx == 556)
        let exported = engine.styleParamsDict()
        #expect(exported["outline"] == nil)
        #expect(exported["cloud"] == nil)
        #expect(exported["glow"] as? Bool == true)
    }

    @MainActor @Test func captionProgressDoesNotInvalidateStructuralJSONAndHidePreservesSyncedEnabled() {
        let engine = CaptionEngine.shared
        let originalEnabled = engine.settings.enabled
        let originalShown = engine.manuallyShown
        let originalHidden = engine.manuallyHidden
        defer {
            engine.endPlayback(source: .book)
            engine.manuallyShown = originalShown
            engine.manuallyHidden = originalHidden
            engine.updateSettings { $0.enabled = originalEnabled }
        }

        engine.updateSettings { $0.enabled = true }
        let line = CaptionEngine.sampleLine(for: .classic)
        engine.updatePlayback(line: line, durationMs: 1000, elapsedMs: 100, playing: true, rate: 1.0)
        let first = engine.structuralBridgeJSON(lightBg: true)
        let firstProgress = engine.progress
        engine.updatePlayback(line: line, durationMs: 1000, elapsedMs: 850, playing: true, rate: 1.0)
        let second = engine.structuralBridgeJSON(lightBg: true)
        #expect(engine.progress > firstProgress)
        #expect(first == second)

        engine.manuallyShown = true
        engine.hideTemporarily()
        #expect(engine.settings.enabled == true)
        #expect(engine.manuallyHidden == true)
        #expect(!engine.manuallyShown)

        // Master UI switch ON must immediately show the overlay even while app is foreground & idle;
        // turning it OFF must hide it immediately.
        engine.endPlayback(source: .book)
        engine.appIsActive = true
        engine.setEnabledFromUI(true)
        #expect(engine.settings.enabled == true)
        #expect(engine.shouldDisplayOverlay == true)
        engine.setEnabledFromUI(false)
        #expect(engine.settings.enabled == false)
        #expect(engine.shouldDisplayOverlay == false)
    }

    @MainActor @Test func idleOverlayNeverForcesArbitraryBookAndBookPickerCatalogWorks() throws {
        // 1. Empty core resolves empty catalog, and displayLine stays honest idle (never arbitrary or fictional).
        let emptyRoot = FileManager.default.temporaryDirectory.appending(path: "caption-empty-\(UUID())")
        defer { try? FileManager.default.removeItem(at: emptyRoot) }
        let emptyCore = try YuyueCore.open(dataDir: emptyRoot.path, deviceName: "Mac", platform: "macos")
        let emptyCatalog = CaptionEngine.loadCatalog(from: emptyCore)
        #expect(emptyCatalog.books.isEmpty)
        #expect(emptyCatalog.collections.isEmpty)
        let emptyLine = CaptionEngine.emptyStandbyLine()
        #expect(emptyLine.bookID == nil)
        #expect(!emptyLine.bookTitle.contains("红楼梦"))
        #expect(!CaptionEngine.samplePool.contains(where: { $0.bookTitle.contains("红楼梦") }))

        // 2. Catalog filtering (all / reading / audiobook / collection + search by title & author).
        let sampleBooks: [CaptionBookItem] = [
            CaptionBookItem(id: "b1", title: "呐喊", author: "鲁迅", coverPath: nil, format: .epub, status: .reading, progress: 0.35, page: 0, openedAt: 300, addedAt: 100, collections: ["c1"]),
            CaptionBookItem(id: "b2", title: "三体", author: "刘慈欣", coverPath: nil, format: .audio, status: .want, progress: 0.0, page: 0, openedAt: nil, addedAt: 200, collections: ["c2"]),
            CaptionBookItem(id: "b3", title: "朝花夕拾", author: "鲁迅", coverPath: nil, format: .txt, status: .finished, progress: 1.0, page: 0, openedAt: 150, addedAt: 50, collections: ["c1"]),
        ]
        #expect(CaptionEngine.filterCatalog(sampleBooks, filter: .all, query: "").map(\.id) == ["b1", "b2", "b3"])
        #expect(CaptionEngine.filterCatalog(sampleBooks, filter: .reading, query: "").map(\.id) == ["b1"])
        #expect(CaptionEngine.filterCatalog(sampleBooks, filter: .audiobook, query: "").map(\.id) == ["b2"])
        #expect(CaptionEngine.filterCatalog(sampleBooks, filter: .collection("c1"), query: "").map(\.id) == ["b1", "b3"])
        #expect(CaptionEngine.filterCatalog(sampleBooks, filter: .all, query: "鲁迅").map(\.id) == ["b1", "b3"])
        #expect(CaptionEngine.filterCatalog(sampleBooks, filter: .all, query: "三体").map(\.id) == ["b2"])

        // 2b. In-memory catalog sync updates catalogRevision without invalidating stateRevision.
        let stateRevBefore = CaptionEngine.shared.stateRevision
        let catRevBefore = CaptionEngine.shared.catalogRevision
        CaptionEngine.shared.syncCatalog(books: [], collections: [])
        #expect(CaptionEngine.shared.stateRevision == stateRevBefore)
        #expect(CaptionEngine.shared.catalogRevision >= catRevBefore)

        // 3. Idle state never shows cover or allows markHeard; idle Play requests book picker (or shelf if empty) instead of silently picking a random book.
        let engine = CaptionEngine.shared
        let prevPlayBook = engine.onPlayBook
        let prevRequestPicker = engine.onRequestBookPicker
        let prevOpenBook = engine.onOpenBook
        let prevOpenShelf = engine.onOpenShelf
        defer {
            engine.onPlayBook = prevPlayBook
            engine.onRequestBookPicker = prevRequestPicker
            engine.onOpenBook = prevOpenBook
            engine.onOpenShelf = prevOpenShelf
        }
        engine.endPlayback()
        #expect(!engine.effectiveShowCover)
        #expect(!engine.canMarkHeard)
        #expect(engine.displayLine.bookID == nil)
        engine.triggerMarkHeard()
        #expect(!engine.isMarkedHeard)

        var playedBook: (String, Bool)?
        var pickerRequested = false
        var openedShelf = false
        engine.onPlayBook = { id, ensure in
            playedBook = (id, ensure)
            return true
        }
        engine.onRequestBookPicker = { pickerRequested = true }
        engine.onOpenBook = { _ in }
        engine.onOpenShelf = { openedShelf = true }

        engine.togglePreviewOrLivePlay()
        #expect(playedBook == nil)
        if engine.hasPlayableBooks {
            #expect(pickerRequested)
        } else {
            #expect(openedShelf)
        }

        // Explicit book selection via Book Picker triggers headless background playback immediately.
        #expect(engine.switchToBook("book-42"))
        #expect(playedBook?.0 == "book-42")
        #expect(playedBook?.1 == true)

        // Ending a previous book's playback must NOT clobber a newly switched book's active session.
        engine.updatePlayback(
            line: CaptionLiveLine(source: .book, bookID: "book-42", bookTitle: "新书", text: "第一句。"),
            durationMs: 2000,
            elapsedMs: 0,
            playing: true,
            rate: 1.0
        )
        engine.endPlayback(source: .book, bookID: "book-old")
        #expect(engine.isSessionActive)
        #expect(engine.activeBookID == "book-42")
        engine.endPlayback(source: .book, bookID: "book-42")
        #expect(!engine.isSessionActive)

        // 4. Backdrop preset & opacity clamp properly for Settings controls.
        let origBackdrop = engine.backdrop
        let origOpacity = engine.backdropOpacity
        defer {
            engine.backdrop = origBackdrop
            engine.backdropOpacity = origOpacity
        }
        engine.backdrop = .paper
        #expect(!CaptionBackdropPalette.resolve(preset: .paper, systemDark: true, opacity: 0.8, hovered: false).darkSurface)
        engine.backdrop = .pine
        #expect(CaptionBackdropPalette.resolve(preset: .pine, systemDark: false, opacity: 0.8, hovered: false).darkSurface)
        engine.backdropOpacity = 0.2
        #expect(engine.backdropOpacity == 0.45)
        engine.backdropOpacity = 1.5
        #expect(engine.backdropOpacity == 0.96)
    }

    @MainActor @Test func customBackdropColorImageAndTextPolarityWork() {
        let engine = CaptionEngine.shared
        let origBackdrop = engine.backdrop
        let origSettings = engine.settings
        defer {
            engine.backdrop = origBackdrop
            engine.updateSettings { $0 = origSettings }
        }

        engine.setCustomBgColor("#f4ead5")
        #expect(engine.backdrop == .custom)
        #expect(engine.customBgColorHex == "#F4EAD5")
        #expect(!CaptionBackdropPalette.resolve(preset: .custom, systemDark: true, opacity: 0.85, hovered: false, customHex: engine.customBgColorHex, textTheme: engine.bgTextTheme).darkSurface)

        engine.setCustomBgColor("#1E293B")
        #expect(CaptionBackdropPalette.resolve(preset: .custom, systemDark: false, opacity: 0.85, hovered: false, customHex: engine.customBgColorHex, textTheme: engine.bgTextTheme).darkSurface)

        engine.setBgImage("aabbccdd11223344.jpg", mode: .tile, opacity: 0.72)
        engine.setBgTextTheme("dark")
        #expect(engine.bgImage == "aabbccdd11223344.jpg")
        #expect(engine.bgImageMode == .tile)
        #expect(abs(engine.bgImageOpacity - 0.72) < 0.001)
        #expect(engine.bgTextTheme == "dark")
        #expect(!CaptionBackdropPalette.resolve(preset: .custom, systemDark: true, opacity: 0.85, hovered: false, customHex: engine.customBgColorHex, textTheme: engine.bgTextTheme).darkSurface)

        // Resetting style typography defaults and applying literary presets must preserve custom backdrop keys
        engine.resetCurrentStyleDefaults()
        #expect(engine.customBgColorHex == "#1E293B")
        #expect(engine.bgImage == "aabbccdd11223344.jpg")
        #expect(engine.bgImageMode == .tile)
        #expect(engine.bgTextTheme == "dark")

        if let firstPreset = CaptionPreset.all.first {
            engine.applyPreset(firstPreset)
            #expect(engine.customBgColorHex == "#1E293B")
            #expect(engine.bgImage == "aabbccdd11223344.jpg")
            #expect(engine.bgTextTheme == "dark")
        }

        engine.setBgImage(nil)
        engine.setBgTextTheme("auto")
        #expect(engine.bgImage == nil)
        #expect(engine.bgTextTheme == "auto")
    }

    #if os(macOS)
    @MainActor @Test func captionMacSettingsViewRendersWithoutLayoutOverflow() async throws {
        let composite = HStack(spacing: 0) {
            ScrollView {
                CaptionSettingsSections(isMac: true)
                    .padding(20)
            }
            .frame(width: 560, height: 700)
            .background(YYColor.bg)

            Rectangle().fill(YYColor.line).frame(width: 0.5)

            ScrollView {
                MacCaptionSettingsInspector()
            }
            .frame(width: 304, height: 700)
            .background(Color(nsColor: SettingsSidebar.header))
        }
        .frame(width: 864.5, height: 700)
        .environment(\.colorScheme, .light)

        let hosting = NSHostingView(rootView: composite)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = NSRect(x: 0, y: 0, width: 865, height: 700)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width > 0 && hosting.fittingSize.height > 0)

        if ProcessInfo.processInfo.environment["YY_CAPTURE_UI"] == "1" {
            let win = NSWindow(
                contentRect: hosting.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.appearance = NSAppearance(named: .aqua)
            win.contentView = hosting
            win.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            hosting.layoutSubtreeIfNeeded()
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("real-mac-caption-settings.png")
                    try png.write(to: url)
                    print("CAPTURED_UI_PATH=\(url.path)")
                }
            }
            win.orderOut(nil)

            // Also verify WKWebView bridge actually renders caption HTML/CSS/JS via takeSnapshot
            let bridge = CaptionWebBridge(allowInteraction: false)
            let wvWin = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 164),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            wvWin.backgroundColor = NSColor(srgbRed: 235/255, green: 240/255, blue: 246/255, alpha: 1)
            bridge.webView.frame = NSRect(x: 0, y: 0, width: 320, height: 164)
            wvWin.contentView = bridge.webView
            wvWin.displayIfNeeded()
            let json = CaptionEngine.shared.buildBridgeJSON(
                lightBg: true, lit: false, altPeek: false, animateLine: false,
                previewMode: true, overridePlaying: true
            )
            bridge.updateState(json: json)
            bridge.setProgress(0.45)
            try await Task.sleep(for: .milliseconds(1500))
            let hostLen = try await bridge.webView.evaluateJavaScript("document.getElementById('caption-host')?.innerHTML?.length ?? -1") as? Int ?? -1
            print("WKWEBVIEW_HOST_LEN=\(hostLen)")
            #expect(hostLen > 100)
            let img = try await bridge.webView.takeSnapshot(configuration: nil)
            if let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                let wvUrl = FileManager.default.temporaryDirectory.appendingPathComponent("real-mac-wkwebview-caption.png")
                try png.write(to: wvUrl)
                print("CAPTURED_WKWEBVIEW_PATH=\(wvUrl.path)")
            }
            wvWin.orderOut(nil)
        }
    }

    @MainActor @Test func floatingCaptionPanelDoesNotCrashOnLayoutAndQuickSheetToggle() async throws {
        let engine = CaptionEngine.shared
        let controller = MacCaptionPanelController.shared
        let originalStyle = engine.settings.style
        let originalShown = engine.manuallyShown
        let originalEnabled = engine.settings.enabled
        defer {
            controller.quickSheetOpen = false
            controller.isHovered = false
            engine.manuallyShown = originalShown
            engine.updateSettings {
                $0.style = originalStyle
                $0.enabled = originalEnabled
            }
        }

        // Show the real FloatingCaptionPanel, hover, open QuickSheet, switch to BookPicker, switch tall/vertical styles, and close.
        engine.manuallyShown = true
        try await Task.sleep(for: .milliseconds(150))
        controller.isHovered = true
        try await Task.sleep(for: .milliseconds(120))
        controller.toggleQuickSheet()
        #expect(controller.quickSheetOpen)
        #expect(!controller.bookPickerOpen)
        try await Task.sleep(for: .milliseconds(150))
        controller.toggleBookPicker()
        #expect(controller.bookPickerOpen)
        #expect(!controller.quickSheetOpen)
        try await Task.sleep(for: .milliseconds(150))
        for style in [CaptionStyleId.stage, .margin, .prism, .depth, .classic] {
            engine.updateSettings { $0.style = style }
            try await Task.sleep(for: .milliseconds(80))
        }
        controller.closePopover()
        try await Task.sleep(for: .milliseconds(120))
        controller.isHovered = false
        engine.manuallyShown = false
        try await Task.sleep(for: .milliseconds(250))
        #expect(!controller.hasOpenPopover)
    }

    @MainActor @Test func islandPresentationSettingsSpeedSteppingAndNotchSizingWork() async throws {
        let engine = CaptionEngine.shared
        let origSettings = engine.settings
        let origRate = engine.playbackRate
        let origSeek = engine.onSeekLine
        let origChangeRate = engine.onChangeRate
        defer {
            engine.endPlayback()
            engine.onSeekLine = origSeek
            engine.onChangeRate = origChangeRate
            engine.updateSettings { $0 = origSettings }
            engine.setRate(origRate)
        }

        // 1. Synced island presentation settings round-trip & survive style reset / presets.
        engine.setPresentationMode(.island)
        engine.setIslandShape(.floating)
        engine.setIslandCompact(.minimal)
        engine.setIslandHoverExpand(false)
        engine.setIslandMaxDodge(false)
        #expect(engine.presentationMode == .island)
        #expect(engine.islandShape == .floating)
        #expect(engine.islandCompact == .minimal)
        #expect(!engine.islandHoverExpand)
        #expect(!engine.islandMaxDodge)

        engine.resetCurrentStyleDefaults()
        #expect(engine.presentationMode == .island)
        #expect(engine.islandShape == .floating)
        #expect(engine.islandCompact == .minimal)
        #expect(!engine.islandHoverExpand)
        #expect(!engine.islandMaxDodge)

        if let firstPreset = CaptionPreset.all.first {
            engine.applyPreset(firstPreset)
            #expect(engine.presentationMode == .island)
            #expect(engine.islandShape == .floating)
            #expect(engine.islandCompact == .minimal)
        }

        // 2. Convenient speed stepping, fine nudging, cycling, and sentence seek hook.
        var appliedRates: [Double] = []
        engine.onChangeRate = { appliedRates.append($0) }
        engine.setRate(1.0)
        engine.stepRate(delta: 1)
        #expect(YYPlaybackRate.matches(engine.playbackRate, 1.2))
        engine.stepRate(delta: 1)
        #expect(YYPlaybackRate.matches(engine.playbackRate, 1.5))
        engine.stepRate(delta: -1)
        #expect(YYPlaybackRate.matches(engine.playbackRate, 1.2))
        engine.nudgeRate(delta: 0.1)
        #expect(abs(engine.playbackRate - 1.3) < 0.01)
        engine.setRate(3.0)
        engine.cycleRate()
        #expect(YYPlaybackRate.matches(engine.playbackRate, 0.8))
        #expect(appliedRates.count >= 5)

        var soughtIdx: Int?
        engine.onSeekLine = { soughtIdx = $0 }
        engine.updatePlayback(
            line: CaptionLiveLine(source: .book, bookID: "b-island", bookTitle: "呼兰河传", chapterTitle: "第一章", text: "花开了。", lineIndex: 2, totalLines: 12, remainingSeconds: 240),
            durationMs: 1800,
            elapsedMs: 200,
            playing: true,
            rate: 1.2
        )
        engine.seekLine(7)
        #expect(soughtIdx == 7)

        // 3. MacNotchGeometry sizing scales cleanly across compact, chin, expanded, and speed-strip states.
        let notched = MacNotchGeometry(
            hasHardwareNotch: true,
            notchWidth: 184,
            notchHeight: 34,
            menuBarHeight: 34,
            screenFrame: NSRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: NSRect(x: 0, y: 0, width: 1512, height: 948)
        )
        let miniSize = MacNotchGeometry.contentSize(geometry: notched, shape: .notch, compact: .minimal, expanded: false, speedStripOpen: false, bookPickerOpen: false, isIdle: false, hasSubLine: false)
        let chinSize = MacNotchGeometry.contentSize(geometry: notched, shape: .notch, compact: .lyrics, expanded: false, speedStripOpen: false, bookPickerOpen: false, isIdle: false, hasSubLine: false)
        let expSize = MacNotchGeometry.contentSize(geometry: notched, shape: .notch, compact: .lyrics, expanded: true, speedStripOpen: false, bookPickerOpen: false, isIdle: false, hasSubLine: true)
        let expSpeedSize = MacNotchGeometry.contentSize(geometry: notched, shape: .notch, compact: .lyrics, expanded: true, speedStripOpen: true, bookPickerOpen: false, isIdle: false, hasSubLine: true)
        #expect(miniSize.width > notched.notchWidth)
        #expect(chinSize.height > miniSize.height)
        #expect(expSize.height > chinSize.height)
        #expect(expSpeedSize.height > expSize.height)
    }
    #endif
}
