#if os(macOS)
import AppKit
import SwiftUI
import YuyueCore

@MainActor
private func openCaptionSettingsWindow() {
    CaptionEngine.shared.openCaptionSettings()
}

// MARK: - Borderless Non-Activating Transparent Floating Panel

private final class FloatingCaptionPanel: NSPanel {
    /// Temporarily enabled while the Book Picker popover is open so its search field accepts typing
    /// without activating or raising the main Yuyue window.
    var allowKeyFocus = false
    override var canBecomeKey: Bool { allowKeyFocus }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isFloatingPanel = true
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }
}

/// Plain container `NSView` wrapping `NSHostingView` so AppKit never triggers
/// `NSHostingView.updateAnimatedWindowSize(_:)` recursion on the borderless `NSPanel`,
/// and so all transparent shadow padding / popover headroom passes clicks straight through.
private final class CaptionPanelContainerView: NSView {
    weak var controller: MacCaptionPanelController?
    weak var engine: CaptionEngine?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let controller, let engine else { return super.hitTest(point) }
        if engine.locked { return nil }
        if engine.presentationMode == .island {
            let geo = controller.currentNotchGeometry
            let hasSub = controller.islandHasSubLine
            let size = MacNotchGeometry.contentSize(
                geometry: geo,
                shape: engine.islandShape,
                compact: engine.islandCompact,
                expanded: controller.islandExpanded,
                speedStripOpen: controller.islandSpeedStripOpen,
                bookPickerOpen: controller.islandBookPickerOpen,
                settingsOpen: controller.islandSettingsOpen,
                isIdle: !engine.isSessionActive,
                hasSubLine: hasSub
            )
            let shoulder: CGFloat = engine.islandShape == .notch ? 14 : 0
            let totalW = size.width + shoulder * 2
            let topPad: CGFloat = engine.islandShape == .notch ? 0 : 6
            let rect = NSRect(
                x: (bounds.width - totalW) * 0.5,
                y: bounds.height - topPad - size.height,
                width: totalW,
                height: size.height
            )
            return rect.contains(point) ? super.hitTest(point) : nil
        }
        if !controller.hasOpenPopover {
            let cardSize = MacCaptionPanelController.cardSize(
                for: engine.settings,
                showCover: engine.effectiveShowCover,
                isIdle: !engine.isSessionActive,
                overrideWidthPx: controller.liveResizeWidthPx
            )
            let resizeMargin: CGFloat = engine.settings.style.isVertical ? 0 : 14
            let cardX = (bounds.width - cardSize.width) * 0.5 - resizeMargin
            let cardRect = NSRect(
                x: cardX,
                y: MacCaptionPanelController.shadowPadBottom,
                width: cardSize.width + resizeMargin * 2,
                height: cardSize.height
            )
            if !cardRect.contains(point) {
                return nil
            }
        }
        return super.hitTest(point)
    }
}

enum CaptionPopoverKind: Equatable {
    case none
    case quickSheet
    case bookPicker
}

/// Manages the macOS floating desktop book-lyrics `NSPanel`, drag/snap positioning,
/// click-through lock, Cursor Dodge (16% fade), Option-key bilingual peek, and hotkeys.
@Observable
final class MacCaptionPanelController {
    static let shared = MacCaptionPanelController()

    static let shadowPadH: CGFloat = 20
    static let shadowPadTop: CGFloat = 16
    static let shadowPadBottom: CGFloat = 24
    static let quickSheetWidth: CGFloat = 432
    /// Fallback before the popover reports its real height.
    static let quickSheetExtraHeight: CGFloat = 498
    /// Transparent room kept above the popover for its soft shadow.
    static let quickSheetTopPad: CGFloat = 20
    static let quickSheetGap: CGFloat = 10

    /// Real height of the active popover (QuickSheet or BookPicker), reported by SwiftUI layout.
    @ObservationIgnored var popoverHeight: CGFloat = 0
    /// Cached measured heights per popover kind so subsequent opens avoid a double `NSPanel.setFrame`.
    @ObservationIgnored private var measuredPopoverHeights: [CaptionPopoverKind: CGFloat] = [:]

    func notePopoverHeight(_ h: CGFloat) {
        guard h > 0 else { return }
        if activePopover != .none {
            measuredPopoverHeights[activePopover] = h
        }
        guard abs(h - popoverHeight) > 1.5 else { return }
        popoverHeight = h
        if hasOpenPopover { schedulePanelGeometrySync() }
    }

    private var popoverExtra: Double {
        guard popoverHeight > 0 else { return Double(Self.quickSheetExtraHeight) }
        return Double(popoverHeight + Self.quickSheetGap + Self.quickSheetTopPad - Self.shadowPadTop)
    }

    @ObservationIgnored private weak var engine: CaptionEngine?
    @ObservationIgnored private var panel: FloatingCaptionPanel?
    @ObservationIgnored private var hostingView: NSHostingView<MacCaptionOverlayRoot>?

    // Monitors
    @ObservationIgnored private var mouseMoveMonitor: Any?
    @ObservationIgnored private var flagsGlobalMonitor: Any?
    @ObservationIgnored private var flagsLocalMonitor: Any?
    @ObservationIgnored private var keyLocalMonitor: Any?
    @ObservationIgnored private var keyGlobalMonitor: Any?
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []

    var isHovered = false
    var activePopover: CaptionPopoverKind = .none
    var quickSheetOpen: Bool {
        get { activePopover == .quickSheet }
        set { setPopover(newValue ? .quickSheet : (activePopover == .quickSheet ? .none : activePopover)) }
    }
    var bookPickerOpen: Bool {
        get { activePopover == .bookPicker }
        set { setPopover(newValue ? .bookPicker : (activePopover == .bookPicker ? .none : activePopover)) }
    }
    var hasOpenPopover: Bool { activePopover != .none }
    var isCoverFlipped = false
    var cursorDodging = false
    var snapGuideX = false
    var snapGuideY = false
    /// Transient width during interactive edge resize so SQLite & WKWebView aren't rebuilt on every drag pixel.
    var liveResizeWidthPx: UInt16?
    /// True while an attached dropdown panel (e.g. `1×` speed menu) is open above the card.
    var hasActiveChildPanel: Bool {
        !(panel?.childWindows?.isEmpty ?? true)
    }

    // Notch / Dynamic Island interactive state
    var islandExpanded = false
    var islandSpeedStripOpen = false
    var islandBookPickerOpen = false
    var islandSettingsOpen = false
    var currentNotchGeometry = MacNotchGeometry(
        hasHardwareNotch: false,
        notchWidth: 0,
        notchHeight: 34,
        menuBarHeight: 28,
        screenFrame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 872)
    )

    var islandHasSubLine: Bool {
        guard let engine, engine.isSessionActive, engine.settings.rows >= 2 else { return false }
        let live = engine.displayLine
        switch engine.settings.subMode {
        case .translation: return !live.translation.isEmpty
        case .nextLine: return !live.nextText.isEmpty
        case .meta: return !live.bookTitle.isEmpty || !live.chapterTitle.isEmpty
        case .auto: return !live.translation.isEmpty || !live.nextText.isEmpty
        }
    }

    @ObservationIgnored private var dragOriginPanelFrame: NSRect = .zero
    @ObservationIgnored private var dragOriginScreenPoint: NSPoint = .zero
    @ObservationIgnored private var resizeStartWidth: Double = 576
    @ObservationIgnored private var resizeStartScreenX: CGFloat = 0
    @ObservationIgnored private var geometrySyncScheduled = false

    private init() {}

    func attach(engine: CaptionEngine) {
        self.engine = engine
        engine.appIsActive = NSApp?.isActive ?? true
        engine.onVisibilityChanged = { [weak self] visible in
            self?.applyVisibility(visible)
        }
        engine.onLockStateChanged = { [weak self] locked in
            self?.applyLock(locked)
        }
        engine.onLineOrSettingsChanged = { [weak self] _ in
            self?.schedulePanelGeometrySync()
            self?.syncCollectionBehavior()
        }
        engine.onRequestBookPicker = { [weak self] in
            self?.openBookPicker()
        }
        installObservers()
        if NSApp != nil {
            installMonitors()
            applyVisibility(engine.shouldDisplayOverlay)
        }
    }

    private func installObservers() {
        guard appObservers.isEmpty else { return }
        let nc = NotificationCenter.default
        appObservers = [
            nc.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.engine?.appIsActive = NSApp?.isActive ?? true
                    self.installMonitors()
                    if let engine = self.engine {
                        self.applyVisibility(engine.shouldDisplayOverlay)
                    }
                }
            },
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.engine?.appIsActive = true }
            },
            nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.engine?.appIsActive = false }
            },
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedulePanelGeometrySync() }
            },
        ]
    }

    private func installMonitors() {
        if mouseMoveMonitor == nil {
            mouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleGlobalMouseMoved() }
            }
        }
        if flagsGlobalMonitor == nil {
            flagsGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                let opt = event.modifierFlags.contains(.option)
                MainActor.assumeIsolated { self?.engine?.altPeek = opt }
            }
        }
        if flagsLocalMonitor == nil {
            flagsLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                let opt = event.modifierFlags.contains(.option)
                MainActor.assumeIsolated { self?.engine?.altPeek = opt }
                return event
            }
        }
        if keyLocalMonitor == nil {
            keyLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated {
                    self?.handleShortcut(event) == true
                }
                return handled ? nil : event
            }
        }
        if keyGlobalMonitor == nil {
            keyGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated {
                    _ = self?.handleShortcut(event)
                }
            }
        }
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, panel?.isVisible == true {
            if engine?.presentationMode == .island {
                if islandBookPickerOpen {
                    closeIslandBookPicker()
                    return true
                }
                if islandSettingsOpen {
                    closeIslandSettings()
                    return true
                }
                if islandSpeedStripOpen {
                    closeIslandSpeedStrip()
                    return true
                }
                if islandExpanded {
                    setIslandExpanded(false)
                    return true
                }
            } else if hasOpenPopover {
                closePopover()
                return true
            }
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods == [.option, .shift] else { return false }
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), let engine else { return false }
        switch chars {
        case "d":
            engine.toggleEnabledFromUI()
            return true
        case "l":
            engine.locked.toggle()
            engine.showToast(engine.locked ? String(localized: "已锁定穿透 · ⌥⇧L 解锁") : String(localized: "已解锁交互"))
            return true
        case "m":
            if engine.isSessionActive {
                engine.triggerMarkHeard()
                return true
            }
            return false
        case "b":
            if engine.isSessionActive {
                engine.triggerJumpToSource()
                return true
            }
            return false
        default:
            return false
        }
    }

    private func handleGlobalMouseMoved() {
        guard let engine, let panel, panel.isVisible else {
            if cursorDodging { setCursorDodging(false) }
            return
        }
        guard engine.locked, engine.settings.cursorDodge else {
            if cursorDodging { setCursorDodging(false) }
            return
        }
        let loc = NSEvent.mouseLocation
        if engine.presentationMode == .island {
            let size = MacNotchGeometry.contentSize(
                geometry: currentNotchGeometry,
                shape: engine.islandShape,
                compact: engine.islandCompact,
                expanded: islandExpanded,
                speedStripOpen: islandSpeedStripOpen,
                bookPickerOpen: islandBookPickerOpen,
                settingsOpen: islandSettingsOpen,
                isIdle: !engine.isSessionActive,
                hasSubLine: islandHasSubLine
            )
            let shoulder: CGFloat = engine.islandShape == .notch ? 14 : 0
            let totalW = size.width + shoulder * 2
            let topPad: CGFloat = engine.islandShape == .notch ? 0 : 6
            let islandFrame = NSRect(
                x: panel.frame.midX - totalW * 0.5,
                y: panel.frame.maxY - topPad - size.height,
                width: totalW,
                height: size.height
            ).insetBy(dx: -8, dy: -8)
            setCursorDodging(islandFrame.contains(loc))
            return
        }
        let cardSize = Self.cardSize(
            for: engine.settings,
            showCover: engine.effectiveShowCover,
            isIdle: !engine.isSessionActive,
            overrideWidthPx: liveResizeWidthPx
        )
        let cardFrame = NSRect(
            x: panel.frame.midX - cardSize.width * 0.5,
            y: panel.frame.minY + Self.shadowPadBottom,
            width: cardSize.width,
            height: cardSize.height
        ).insetBy(dx: -8, dy: -8)
        setCursorDodging(cardFrame.contains(loc))
    }

    private func setCursorDodging(_ dodging: Bool) {
        guard cursorDodging != dodging else { return }
        cursorDodging = dodging
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            panel.animator().alphaValue = dodging ? 0.16 : 1.0
        }
    }

    private func ensurePanel() -> FloatingCaptionPanel? {
        guard let engine else { return nil }
        if let panel { return panel }
        let frame = computePanelNSRect()
        let p = FloatingCaptionPanel(contentRect: frame)

        let container = CaptionPanelContainerView(frame: NSRect(origin: .zero, size: frame.size))
        container.controller = self
        container.engine = engine
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        container.autoresizingMask = [.width, .height]

        let root = MacCaptionOverlayRoot(engine: engine, controller: self)
        let hv = NSHostingView(rootView: root)
        hv.sizingOptions = []
        hv.safeAreaRegions = []
        hv.wantsLayer = true
        hv.layer?.backgroundColor = NSColor.clear.cgColor
        hv.translatesAutoresizingMaskIntoConstraints = true
        hv.autoresizingMask = [.width, .height]
        hv.frame = container.bounds
        container.addSubview(hv)

        p.contentView = container
        panel = p
        hostingView = hv
        syncCollectionBehavior()
        applyLock(engine.locked)
        return p
    }

    private func syncCollectionBehavior() {
        guard let engine, let panel else { return }
        panel.collectionBehavior = engine.settings.allSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            : [.fullScreenAuxiliary, .ignoresCycle]
    }

    private func applyLock(_ locked: Bool) {
        if locked {
            setPopover(.none)
            isHovered = false
            isCoverFlipped = false
            islandExpanded = false
            islandSpeedStripOpen = false
            islandBookPickerOpen = false
            islandSettingsOpen = false
        }
        panel?.ignoresMouseEvents = locked
        if !locked {
            setCursorDodging(false)
        }
        schedulePanelGeometrySync()
    }

    private func applyVisibility(_ visible: Bool) {
        if visible {
            guard let panel = ensurePanel() else { return }
            schedulePanelGeometrySync()
            if !panel.isVisible {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                panel.animator().alphaValue = cursorDodging ? 0.16 : 1.0
            }
        } else if let panel, panel.isVisible {
            setPopover(.none)
            isCoverFlipped = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                panel.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated {
                    if self.engine?.shouldDisplayOverlay != true {
                        panel.orderOut(nil)
                    }
                }
            }
        }
    }

    // MARK: - Geometry & Magnetic Snap (Core `caption_clamp_frame`)

    /// Visual overlay bounds (excluding minimal transparent outer padding).
    static func cardSize(
        for settings: CaptionSettings,
        showCover: Bool = true,
        isIdle: Bool = false,
        overrideWidthPx: UInt16? = nil
    ) -> CGSize {
        let style = settings.style
        let resolvedWidthPx = overrideWidthPx ?? settings.widthPx
        if isIdle {
            if style.isVertical {
                return CGSize(width: 128, height: 224)
            }
            let w = CGFloat(max(556, min(860, Int(resolvedWidthPx))))
            return CGSize(width: w, height: 128)
        }
        if style.isVertical {
            return CGSize(width: showCover ? 176 : 116, height: 428)
        }
        let w = CGFloat(max(556, min(860, Int(resolvedWidthPx))))
        let fontExtra = max(0, CGFloat(Int(settings.fontSize) - 24)) * 2.2
        if showCover {
            let base: CGFloat = switch style {
            case .stage: 244
            case .depth: 228
            default: 210
            }
            return CGSize(width: w, height: base + min(36, fontExtra))
        }
        let base: CGFloat = switch style {
        case .stage: 216
        case .depth: 196
        case .typewriter, .cinema, .quote, .swiss: settings.rows <= 1 ? 168 : 196
        default: settings.rows <= 1 ? 156 : 186
        }
        return CGSize(width: w, height: base + min(40, fontExtra))
    }

    private func basePanelDimensions() -> (width: Double, height: Double) {
        let card = engine.map {
            Self.cardSize(
                for: $0.settings,
                showCover: $0.effectiveShowCover,
                isIdle: !$0.isSessionActive,
                overrideWidthPx: liveResizeWidthPx
            )
        } ?? CGSize(width: 576, height: 128)
        let w = Double(card.width + Self.shadowPadH * 2)
        let h = Double(card.height + Self.shadowPadTop + Self.shadowPadBottom)
        return (w, h)
    }

    private func activeScreen() -> NSScreen {
        if let panel, let s = panel.screen { return s }
        return NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
    }

    private func computePanelNSRect(snap: Bool = false) -> NSRect {
        let screen = activeScreen()
        let geo = MacNotchGeometry.resolve(for: screen)
        if currentNotchGeometry != geo {
            currentNotchGeometry = geo
        }
        if let engine, engine.presentationMode == .island {
            let size = MacNotchGeometry.contentSize(
                geometry: geo,
                shape: engine.islandShape,
                compact: engine.islandCompact,
                expanded: islandExpanded,
                speedStripOpen: islandSpeedStripOpen,
                bookPickerOpen: islandBookPickerOpen,
                settingsOpen: islandSettingsOpen,
                isIdle: !engine.isSessionActive,
                hasSubLine: islandHasSubLine
            )
            let isNotch = engine.islandShape == .notch
            let shoulder: CGFloat = isNotch ? 14 : 0
            let topPad: CGFloat = isNotch ? 0 : 6
            let panelW = size.width + shoulder * 2 + 36
            let panelH = topPad + size.height + 28
            let topAnchorY = isNotch ? geo.screenFrame.maxY : (geo.visibleFrame.maxY - 4)
            let panelX = geo.screenFrame.midX - panelW * 0.5
            let panelY = topAnchorY - panelH
            snapGuideX = false
            snapGuideY = false
            return NSRect(x: panelX, y: panelY, width: panelW, height: panelH)
        }

        let full = screen.frame
        let vis = screen.visibleFrame
        let insetTop = max(0, Double(full.maxY - vis.maxY))
        let insetBottom = max(0, Double(vis.minY - full.minY))
        let base = basePanelDimensions()

        let clamped = engine?.clampedFrame(
            width: base.width,
            height: base.height,
            screenWidth: Double(full.width),
            screenHeight: Double(full.height),
            insetTop: insetTop,
            insetBottom: insetBottom,
            snapCenter: snap
        ) ?? CaptionFrame(
            xRatio: 0.5, yRatio: 0.78,
            left: Double(full.width - base.width) * 0.5,
            top: Double(full.height - base.height) * 0.78,
            width: base.width, height: base.height,
            snappedX: false, snappedY: false
        )

        let nextSnapX = snap && clamped.snappedX
        let nextSnapY = snap && clamped.snappedY
        if snapGuideX != nextSnapX { snapGuideX = nextSnapX }
        if snapGuideY != nextSnapY { snapGuideY = nextSnapY }

        let nsX = full.minX + clamped.left
        let nsY = full.maxY - clamped.top - clamped.height

        if hasOpenPopover {
            let neededW = max(clamped.width, Double(Self.quickSheetWidth + Self.shadowPadH * 2))
            let centeredX = nsX - (neededW - clamped.width) * 0.5
            let minX = Double(vis.minX)
            let maxX = max(minX, Double(vis.maxX) - neededW)
            let finalX = max(minX, min(maxX, centeredX))
            let wantedH = clamped.height + popoverExtra
            var finalY = nsY
            var expandedH = wantedH
            // Keep the sheet's top inside the visible screen: first grow upward, then slide the
            // whole panel down (card included) if the menu bar / screen top is in the way.
            let topLimit = Double(vis.maxY) - 4.0
            if finalY + expandedH > topLimit {
                finalY -= (finalY + expandedH) - topLimit
                finalY = max(finalY, Double(vis.minY))
                expandedH = min(expandedH, topLimit - finalY)
            }
            return NSRect(x: finalX, y: finalY, width: neededW, height: max(expandedH, clamped.height))
        }
        return NSRect(x: nsX, y: nsY, width: clamped.width, height: clamped.height)
    }

    /// Defers non-drag window frame updates to the next run-loop turn so `setFrame` never runs
    /// synchronously inside an active SwiftUI / AppKit display-cycle layout pass.
    func schedulePanelGeometrySync() {
        guard panel != nil, !geometrySyncScheduled else { return }
        geometrySyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.geometrySyncScheduled = false
            self.syncPanelGeometry(snap: false)
        }
    }

    func syncPanelGeometry(snap: Bool) {
        guard let panel else { return }
        let isIsland = engine?.presentationMode == .island
        let wantsNotchLevel = isIsland && (engine?.islandShape == .notch)
        let targetLevel: NSWindow.Level = wantsNotchLevel
            ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
            : .floating
        if panel.level != targetLevel {
            panel.level = targetLevel
        }
        let needsKey = (activePopover == .bookPicker) || (isIsland && islandBookPickerOpen)
        if panel.allowKeyFocus != needsKey {
            panel.allowKeyFocus = needsKey
            if !needsKey && panel.isKeyWindow {
                panel.resignKey()
            }
        }
        let target = computePanelNSRect(snap: snap)
        let sizeChanged = abs(panel.frame.size.width - target.size.width) > 0.5
            || abs(panel.frame.size.height - target.size.height) > 0.5
        let originChanged = abs(panel.frame.origin.x - target.origin.x) > 0.5
            || abs(panel.frame.origin.y - target.origin.y) > 0.5
        if sizeChanged {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                ctx.allowsImplicitAnimation = false
                panel.setFrame(target, display: false, animate: false)
            }
        } else if originChanged {
            panel.setFrameOrigin(target.origin)
        }
    }

    func beginDrag() {
        guard let panel else { return }
        dragOriginPanelFrame = panel.frame
        dragOriginScreenPoint = NSEvent.mouseLocation
    }

    func updateDrag() {
        guard let engine else { return }
        let cur = NSEvent.mouseLocation
        let dx = cur.x - dragOriginScreenPoint.x
        let dy = cur.y - dragOriginScreenPoint.y
        let screen = activeScreen()
        let full = screen.frame
        let vis = screen.visibleFrame
        let insetTop = max(0, Double(full.maxY - vis.maxY))
        let insetBottom = max(0, Double(vis.minY - full.minY))
        let edgePad = min(12.0, Double(full.width) * 0.05)

        let base = basePanelDimensions()
        // The visual card sits horizontally centered at the bottom of `panel.frame`, even when
        // QuickSheet widens or expands the panel upward. Recover the card's own origin before
        // inverting `caption_clamp_frame`, and clamp vertical travel so `yRatio` never drifts
        // past the QuickSheet top limit.
        let cardOriginX = dragOriginPanelFrame.origin.x + (dragOriginPanelFrame.width - CGFloat(base.width)) * 0.5
        let rawX = Double(cardOriginX + dx)
        var rawY = Double(dragOriginPanelFrame.origin.y + dy)
        if hasOpenPopover {
            let maxY = Double(vis.maxY) - 4.0 - (base.height + popoverExtra)
            rawY = min(rawY, max(Double(vis.minY), maxY))
        }

        let usableW = max(160.0, Double(full.width) - edgePad * 2.0)
        let usableH = max(64.0, Double(full.height) - insetTop - insetBottom)
        let clampedW = min(base.width, usableW)
        let clampedH = min(base.height, usableH)
        let rawTop = Double(full.maxY) - (rawY + clampedH)
        let rawLeft = rawX - Double(full.minX)
        let spanX = max(1.0, usableW - clampedW)
        let spanY = max(1.0, usableH - clampedH)

        let nextX = max(0, min(1, (rawLeft - edgePad) / spanX))
        let nextY = max(0, min(1, (rawTop - insetTop) / spanY))
        engine.setPositionTransient(x: nextX, y: nextY)
        syncPanelGeometry(snap: true)
    }

    func endDrag() {
        if snapGuideX { snapGuideX = false }
        if snapGuideY { snapGuideY = false }
        engine?.persistPosition()
    }

    func beginResize() {
        guard let engine else { return }
        resizeStartWidth = Double(
            Self.cardSize(
                for: engine.settings,
                showCover: engine.effectiveShowCover,
                isIdle: !engine.isSessionActive,
                overrideWidthPx: liveResizeWidthPx
            ).width
        )
        resizeStartScreenX = NSEvent.mouseLocation.x
    }

    func updateResize(isRightEdge: Bool) {
        let delta = Double(NSEvent.mouseLocation.x - resizeStartScreenX) * (isRightEdge ? 2.0 : -2.0)
        let next = UInt16(max(556, min(860, Int((resizeStartWidth + delta).rounded()))))
        if liveResizeWidthPx != next {
            liveResizeWidthPx = next
            syncPanelGeometry(snap: false)
        }
    }

    func endResize() {
        guard let finalWidth = liveResizeWidthPx else { return }
        liveResizeWidthPx = nil
        if let engine, engine.settings.widthPx != finalWidth {
            engine.updateSettings { $0.widthPx = finalWidth }
        }
    }

    private func estimatedPopoverHeight(for kind: CaptionPopoverKind) -> CGFloat {
        if let cached = measuredPopoverHeights[kind], cached > 0 {
            return cached
        }
        switch kind {
        case .none:
            return 0
        case .quickSheet:
            return Self.quickSheetExtraHeight
        case .bookPicker:
            let count = engine?.catalogBooks.count ?? 0
            if count == 0 { return 214 }
            let rowsH: CGFloat = min(268, CGFloat(min(count, 5)) * 56)
            // Header + search bar (30) + porcelain filter chip row (31) + rows + footer
            return 184 + rowsH
        }
    }

    private func setPopover(_ next: CaptionPopoverKind) {
        guard activePopover != next else { return }
        if next == .bookPicker {
            engine?.refreshCatalogInBackground()
        }
        popoverHeight = estimatedPopoverHeight(for: next)
        if let panel {
            let needsKey = (next == .bookPicker)
            panel.allowKeyFocus = needsKey
            if !needsKey && panel.isKeyWindow {
                panel.resignKey()
            }
        }
        // Sync panel bounds without forcing synchronous display flush inside button mouseUp.
        if next != .none {
            activePopover = next
            syncPanelGeometry(snap: false)
        } else {
            activePopover = .none
            schedulePanelGeometrySync()
        }
    }

    func toggleQuickSheet() {
        setPopover(activePopover == .quickSheet ? .none : .quickSheet)
    }

    func toggleBookPicker() {
        setPopover(activePopover == .bookPicker ? .none : .bookPicker)
    }

    func openBookPicker() {
        if engine?.presentationMode == .island {
            openIslandBookPicker()
            return
        }
        setPopover(.bookPicker)
    }

    func setIslandExpanded(_ expanded: Bool) {
        if !expanded {
            islandSpeedStripOpen = false
            islandBookPickerOpen = false
            islandSettingsOpen = false
        }
        guard islandExpanded != expanded else { return }
        islandExpanded = expanded
        schedulePanelGeometrySync()
    }

    func toggleIslandSpeedStrip() {
        if !islandExpanded { islandExpanded = true }
        islandBookPickerOpen = false
        islandSettingsOpen = false
        islandSpeedStripOpen.toggle()
        schedulePanelGeometrySync()
    }

    func closeIslandSpeedStrip() {
        guard islandSpeedStripOpen else { return }
        islandSpeedStripOpen = false
        schedulePanelGeometrySync()
    }

    func toggleIslandBookPicker() {
        if islandBookPickerOpen {
            closeIslandBookPicker()
        } else {
            openIslandBookPicker()
        }
    }

    func openIslandBookPicker() {
        engine?.refreshCatalogInBackground()
        islandExpanded = true
        islandSpeedStripOpen = false
        islandSettingsOpen = false
        islandBookPickerOpen = true
        syncPanelGeometry(snap: false)
    }

    func closeIslandBookPicker() {
        guard islandBookPickerOpen else { return }
        islandBookPickerOpen = false
        schedulePanelGeometrySync()
    }

    func toggleIslandSettings() {
        if islandSettingsOpen {
            closeIslandSettings()
        } else {
            islandExpanded = true
            islandSpeedStripOpen = false
            islandBookPickerOpen = false
            islandSettingsOpen = true
            syncPanelGeometry(snap: false)
        }
    }

    func closeIslandSettings() {
        guard islandSettingsOpen else { return }
        islandSettingsOpen = false
        schedulePanelGeometrySync()
    }

    func closePopover() {
        setPopover(.none)
    }

    func toggleCoverFlip() {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            isCoverFlipped.toggle()
        }
    }
}

// MARK: - Curated Frosted Glass Backdrop (5 Presets · Behind-Window Vibrancy)

private struct CaptionFrostedBackdrop: NSViewRepresentable {
    let dark: Bool
    var cornerRadius: CGFloat = 20

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.state = .active
        v.isEmphasized = false
        v.material = dark ? .hudWindow : .popover
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        let target: NSVisualEffectView.Material = dark ? .hudWindow : .popover
        if nsView.material != target {
            nsView.material = target
        }
        let targetApp = NSAppearance(named: dark ? .darkAqua : .aqua)
        if nsView.appearance?.name != targetApp?.name {
            nsView.appearance = targetApp
        }
        nsView.state = .active
        if nsView.layer?.cornerRadius != cornerRadius {
            nsView.layer?.cornerRadius = cornerRadius
            nsView.layer?.cornerCurve = .continuous
            nsView.layer?.masksToBounds = true
        }
    }
}

/// Hardware-accelerated analytical `CGPath` drop shadow so CoreAnimation never re-blurs
/// the live `NSVisualEffectView` + `WKWebView` bitmap on every hover or caption tick.
private final class AnalyticalCardShadowNSView: NSView {
    var cornerRadius: CGFloat = 20 { didSet { updateShadowPath() } }
    var shadowBlurRadius: CGFloat = 12 { didSet { layer?.shadowRadius = shadowBlurRadius } }
    var shadowYOffset: CGFloat = 5 { didSet { layer?.shadowOffset = CGSize(width: 0, height: -shadowYOffset) } }
    var shadowNSColor: NSColor = NSColor.black.withAlphaComponent(0.24) {
        didSet { layer?.shadowColor = shadowNSColor.cgColor }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false
        layer?.backgroundColor = nil
        layer?.shadowOpacity = 1.0
        layer?.shadowRadius = shadowBlurRadius
        layer?.shadowOffset = CGSize(width: 0, height: -shadowYOffset)
        layer?.shadowColor = shadowNSColor.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        updateShadowPath()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.shadowColor = shadowNSColor.cgColor
    }

    private func updateShadowPath() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let r = min(cornerRadius, min(bounds.width, bounds.height) * 0.5)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
    }
}

private struct CaptionCardShadowView: NSViewRepresentable {
    let color: Color
    var cornerRadius: CGFloat = 20
    var radius: CGFloat = 12
    var yOffset: CGFloat = 5

    func makeNSView(context: Context) -> AnalyticalCardShadowNSView {
        let v = AnalyticalCardShadowNSView(frame: .zero)
        v.cornerRadius = cornerRadius
        v.shadowBlurRadius = radius
        v.shadowYOffset = yOffset
        v.shadowNSColor = NSColor(color)
        return v
    }

    func updateNSView(_ nsView: AnalyticalCardShadowNSView, context: Context) {
        nsView.cornerRadius = cornerRadius
        nsView.shadowBlurRadius = radius
        nsView.shadowYOffset = yOffset
        nsView.shadowNSColor = NSColor(color)
    }
}

// MARK: - SwiftUI Overlay Root (Frosted Glass Desktop Lyrics + Spotless Standing Hardcover)

private struct MacCaptionOverlayRoot: View {
    let engine: CaptionEngine
    let controller: MacCaptionPanelController
    @Environment(\.colorScheme) private var scheme

    @State private var hoverLeaveTask: Task<Void, Never>?
    @State private var isDragging = false
    @State private var isResizing = false
    @State private var coverImage: CGImage?

    private var activeLine: CaptionLiveLine {
        engine.displayLine
    }

    private var effectivePlaying: Bool {
        engine.isSessionActive && engine.isPlaying
    }

    private var showQuietActions: Bool {
        !engine.locked && (controller.isHovered || controller.hasOpenPopover || controller.isCoverFlipped)
    }

    private var palette: CaptionBackdropPalette {
        CaptionBackdropPalette.resolve(
            preset: engine.backdrop,
            systemDark: scheme == .dark,
            opacity: engine.backdropOpacity,
            hovered: showQuietActions,
            customHex: engine.customBgColorHex,
            textTheme: engine.bgTextTheme
        )
    }

    private func ruleInk(for p: CaptionBackdropPalette) -> Color {
        let custom = engine.settings.accentHex.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? p.defaultAccent : Color(hexCaption: custom)
    }

    var body: some View {
        let _ = engine.stateRevision
        let _ = engine.catalogRevision
        if engine.presentationMode == .island {
            MacCaptionIslandOverlayView(engine: engine, controller: controller)
        } else {
            cardOverlayBody
        }
    }

    @ViewBuilder
    private var cardOverlayBody: some View {
        let _ = engine.stateRevision
        let _ = engine.catalogRevision
        let style = engine.settings.style
        let isIdle = !engine.isSessionActive
        let showCover = engine.effectiveShowCover
        let p = palette
        let cardSize = MacCaptionPanelController.cardSize(
            for: engine.settings,
            showCover: showCover,
            isIdle: isIdle,
            overrideWidthPx: controller.liveResizeWidthPx
        )
        let live = activeLine
        let visual = engine.resolvedBookVisual(for: live)
        let tone = CaptionClothTone.forKey(live.bookTitle.isEmpty ? "yuyue" : live.bookTitle)
        let accent = ruleInk(for: p)
        let displayCover = coverImage ?? Thumbnail.cached(visual.coverPath, maxPixels: 380)
        let json = engine.structuralBridgeJSON(
            lightBg: !p.darkSurface,
            centered: !showCover && !style.isVertical
        )
        let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                Spacer(minLength: 0)

                if controller.quickSheetOpen && !engine.locked {
                    MacCaptionQuickSheet(
                        engine: engine,
                        onPickBook: { controller.openBookPicker() },
                        onClose: { controller.closePopover() }
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        controller.notePopoverHeight(h)
                    }
                    .padding(.bottom, 10)
                } else if controller.bookPickerOpen && !engine.locked {
                    MacCaptionBookPicker(
                        engine: engine,
                        onClose: { controller.closePopover() }
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        controller.notePopoverHeight(h)
                    }
                    .padding(.bottom, 10)
                }

                ZStack {
                    ZStack {
                        // Drag + double-click live ONLY on the background hit layer behind buttons so
                        // buttons never wait for double-tap disambiguation or lose clicks to DragGesture.
                        Color.clear
                            .contentShape(cardShape)
                            .gesture(
                                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                                    .onChanged { _ in
                                        guard !engine.locked else { return }
                                        if !isDragging {
                                            isDragging = true
                                            controller.beginDrag()
                                        }
                                        controller.updateDrag()
                                    }
                                    .onEnded { _ in
                                        isDragging = false
                                        controller.endDrag()
                                    }
                            )
                            .onTapGesture(count: 2) {
                                engine.triggerDoubleClick()
                            }

                        Group {
                            if isIdle {
                                if style.isVertical {
                                    verticalIdleCard(palette: p, accent: accent)
                                } else {
                                    horizontalIdleCard(palette: p, accent: accent)
                                }
                            } else if style.isVertical {
                                verticalMarginCard(
                                    live: live,
                                    author: visual.author,
                                    cover: displayCover,
                                    tone: tone,
                                    accent: accent,
                                    palette: p,
                                    json: json,
                                    showCover: showCover
                                )
                            } else {
                                horizontalBookCard(
                                    live: live,
                                    author: visual.author,
                                    cover: displayCover,
                                    tone: tone,
                                    accent: accent,
                                    palette: p,
                                    json: json,
                                    showCover: showCover
                                )
                            }
                        }
                    }
                    .frame(width: cardSize.width, height: cardSize.height)
                    // Liquid frosted glass backdrop with analytical CGPath shadow (zero live blur re-rasterization).
                    .background {
                        ZStack {
                            CaptionCardShadowView(color: p.shadowColor, cornerRadius: 20, radius: 12, yOffset: 5)
                            CaptionFrostedBackdrop(dark: p.darkSurface, cornerRadius: 20)
                            cardShape.fill(p.fillColor)
                            if let file = engine.bgImage {
                                ZStack {
                                    PaperBackgroundImageView(
                                        file: file,
                                        mode: engine.bgImageMode,
                                        opacity: engine.bgImageOpacity,
                                        maxPixel: 960
                                    )
                                    (p.darkSurface
                                        ? Color(red: 12 / 255, green: 14 / 255, blue: 18 / 255)
                                        : Color(red: 252 / 255, green: 250 / 255, blue: 246 / 255))
                                    .opacity(0.26)
                                }
                                .clipShape(cardShape)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                    .overlay(
                        cardShape
                            .strokeBorder(p.borderColor, lineWidth: 0.9)
                            .allowsHitTesting(false)
                    )
                    .overlay(
                        cardShape
                            .inset(by: 0.75)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [p.specularColor, .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                ),
                                lineWidth: 0.75
                            )
                            .allowsHitTesting(false)
                    )
                    .contextMenu {
                        captionContextMenu(isVertical: style.isVertical)
                    }
                    .overlay {
                        if controller.snapGuideX {
                            Rectangle()
                                .fill(p.primaryInk.opacity(0.28))
                                .frame(width: 1)
                                .allowsHitTesting(false)
                        }
                    }

                    if showQuietActions && !style.isVertical {
                        HStack {
                            CaptionEdgeResizeHandle(isRight: false, mutedInk: p.mutedInk, isResizing: $isResizing, controller: controller)
                            Spacer()
                            CaptionEdgeResizeHandle(isRight: true, mutedInk: p.mutedInk, isResizing: $isResizing, controller: controller)
                        }
                        .frame(width: cardSize.width + 18, height: 58)
                    }
                }
            }
            .padding(.bottom, MacCaptionPanelController.shadowPadBottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { inside in
            guard !engine.locked else { return }
            hoverLeaveTask?.cancel()
            if inside {
                withAnimation(.easeOut(duration: 0.14)) {
                    controller.isHovered = true
                }
            } else {
                hoverLeaveTask = Task {
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled else { return }
                    if !controller.hasOpenPopover && !controller.hasActiveChildPanel && !controller.isCoverFlipped && !isDragging && !isResizing {
                        withAnimation(.easeOut(duration: 0.16)) {
                            controller.isHovered = false
                        }
                    }
                }
            }
        }
        .task(id: visual.coverPath) {
            guard let path = visual.coverPath, !path.isEmpty else {
                coverImage = nil
                return
            }
            if let hit = Thumbnail.cached(path, maxPixels: 380) {
                coverImage = hit
            } else {
                let loaded = await Thumbnail.load(path, maxPixels: 380)
                guard !Task.isCancelled else { return }
                coverImage = loaded
            }
        }
    }

    // MARK: - Honest Idle Launchpad (No Unsolicited Random Book)

    private func horizontalIdleCard(palette p: CaptionBackdropPalette, accent: Color) -> some View {
        let hasBooks = engine.hasPlayableBooks
        let pillBg = p.darkSurface
            ? Color.white.opacity(0.14)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.085)
        let pillBorder = p.darkSurface
            ? Color.white.opacity(0.18)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.12)
        let iconBg = p.darkSurface
            ? Color.white.opacity(0.09)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.055)

        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                if let toast = engine.toastText {
                    Text(toast)
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(p.primaryInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            (p.darkSurface ? Color.black.opacity(0.42) : Color.white.opacity(0.84)),
                            in: Capsule()
                        )
                        .lineLimit(1)
                } else {
                    Text("桌面书词")
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(p.mutedInk)
                }
                Spacer(minLength: 6)
                if !engine.locked {
                    HStack(spacing: 2) {
                        quietCornerButton(
                            "slider.horizontal.3",
                            active: controller.quickSheetOpen,
                            palette: p,
                            help: String(localized: "样式与背景调校")
                        ) {
                            controller.toggleQuickSheet()
                        }
                        quietCornerButton(
                            "xmark",
                            active: false,
                            palette: p,
                            help: String(localized: "隐藏桌面书词")
                        ) {
                            engine.hideTemporarily()
                        }
                    }
                }
            }
            .frame(height: 24)

            Spacer(minLength: 6)

            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(iconBg)
                        .frame(width: 40, height: 40)
                    CaptionShelfIcon(filled: false, size: 17)
                        .foregroundStyle(accent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(hasBooks ? String(localized: "暂未朗读") : String(localized: "书架暂无可朗读的书"))
                        .font(.yy(size: 15, weight: .semibold))
                        .foregroundStyle(p.primaryInk)
                        .lineLimit(1)
                    Text(hasBooks
                         ? String(localized: "选一本书，不必打开阅读窗即可在桌面伴听")
                         : String(localized: "导入书籍后，即可在桌面伴听并显示书词"))
                        .font(.yy(size: 12))
                        .foregroundStyle(p.mutedInk)
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                if !engine.locked {
                    Button {
                        if hasBooks {
                            controller.toggleBookPicker()
                        } else {
                            engine.onOpenShelf?()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if hasBooks {
                                CaptionShelfIcon(filled: controller.bookPickerOpen, size: 12.5)
                            } else {
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            Text(hasBooks ? String(localized: "选书听书") : String(localized: "打开书架"))
                                .font(.yy(size: 12.5, weight: .medium))
                            if hasBooks {
                                Image(systemName: controller.bookPickerOpen ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .opacity(0.72)
                            }
                        }
                        .foregroundStyle(p.primaryInk)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(
                            controller.bookPickerOpen ? accent.opacity(p.darkSurface ? 0.24 : 0.16) : pillBg,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                controller.bookPickerOpen ? accent.opacity(0.65) : pillBorder,
                                lineWidth: 0.85
                            )
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(hasBooks ? String(localized: "从书单挑选书籍直接后台朗读") : String(localized: "打开书架导入书籍"))
                }
            }

            Spacer(minLength: 6)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private func verticalIdleCard(palette p: CaptionBackdropPalette, accent: Color) -> some View {
        let hasBooks = engine.hasPlayableBooks
        let pillBg = p.darkSurface
            ? Color.white.opacity(0.14)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.085)
        let pillBorder = p.darkSurface
            ? Color.white.opacity(0.18)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.12)

        return VStack(spacing: 10) {
            if !engine.locked {
                HStack(spacing: 2) {
                    quietCornerButton(
                        "slider.horizontal.3",
                        active: controller.quickSheetOpen,
                        palette: p,
                        help: String(localized: "样式与背景调校")
                    ) { controller.toggleQuickSheet() }
                    quietCornerButton(
                        "xmark",
                        active: false,
                        palette: p,
                        help: String(localized: "隐藏桌面书词")
                    ) { engine.hideTemporarily() }
                }
            }

            Spacer(minLength: 0)

            CaptionShelfIcon(filled: false, size: 18)
                .foregroundStyle(accent)

            Text(hasBooks ? String(localized: "暂未朗读") : String(localized: "暂无书籍"))
                .font(.yy(size: 12.5, weight: .semibold))
                .foregroundStyle(p.primaryInk)

            if !engine.locked {
                Button {
                    if hasBooks {
                        controller.toggleBookPicker()
                    } else {
                        engine.onOpenShelf?()
                    }
                } label: {
                    Text(hasBooks ? String(localized: "选书听书") : String(localized: "打开书架"))
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(p.primaryInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            controller.bookPickerOpen ? accent.opacity(p.darkSurface ? 0.24 : 0.16) : pillBg,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                controller.bookPickerOpen ? accent.opacity(0.65) : pillBorder,
                                lineWidth: 0.85
                            )
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
    }

    // MARK: - Horizontal Desktop Lyrics + Optional Floating Standing Hardcover

    private func horizontalBookCard(
        live: CaptionLiveLine,
        author: String,
        cover: CGImage?,
        tone: CaptionClothTone,
        accent: Color,
        palette p: CaptionBackdropPalette,
        json: String,
        showCover: Bool
    ) -> some View {
        let kickerText = [live.bookTitle, live.chapterTitle]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let hasToast = engine.toastText != nil

        return HStack(alignment: .center, spacing: showCover ? 26 : 0) {
            if showCover {
                VStack(spacing: 0) {
                    StandingHardcoverView(
                        title: live.bookTitle,
                        author: author,
                        cover: cover,
                        tone: tone,
                        accent: accent,
                        darkSurface: p.darkSurface,
                        isFlipped: controller.isCoverFlipped,
                        isMarked: engine.isMarkedHeard,
                        canMark: engine.canMarkHeard,
                        isLocked: engine.locked,
                        bookPickerOpen: controller.bookPickerOpen,
                        jumpLabel: engine.shortJumpLabel,
                        onToggleFlip: { controller.toggleCoverFlip() },
                        onHideCover: {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                controller.isCoverFlipped = false
                                engine.showCover = false
                            }
                        },
                        onMark: { engine.triggerMarkHeard() },
                        onLock: {
                            engine.locked.toggle()
                            engine.showToast(String(localized: "已锁定穿透 · ⌥⇧L 解锁"))
                        },
                        onJump: { engine.triggerJumpToSource() },
                        onPickBook: { controller.toggleBookPicker() }
                    )

                    // Yuyue single-ink horizon progress rule + timestamp (fades in on hover; isolated 30Hz ticks)
                    CaptionLiveProgressFooter(
                        engine: engine,
                        timeLabel: live.timeLabel,
                        seqLabel: live.seqLabel,
                        inkColor: accent,
                        mutedInk: p.mutedInk,
                        darkSurface: p.darkSurface
                    )
                    .opacity(showQuietActions ? 1 : 0)
                    .animation(.easeOut(duration: 0.14), value: showQuietActions)
                }
                .frame(width: 118)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            VStack(alignment: showCover ? .leading : .center, spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    if let toast = engine.toastText {
                        Text(toast)
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(p.primaryInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(
                                (p.darkSurface ? Color.black.opacity(0.42) : Color.white.opacity(0.84)),
                                in: Capsule()
                            )
                            .lineLimit(1)
                            .transition(.opacity)
                    } else {
                        Button {
                            controller.toggleBookPicker()
                        } label: {
                            HStack(spacing: 4) {
                                Text(kickerText.isEmpty ? String(localized: "桌面书词") : kickerText)
                                    .font(.yy(size: 12, weight: .regular))
                                    .foregroundStyle(p.mutedInk)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Image(systemName: controller.bookPickerOpen ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundStyle(p.mutedInk.opacity(0.8))
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "切换书籍 / 书单"))
                        .opacity(showQuietActions ? 1 : 0)
                        .allowsHitTesting(showQuietActions)
                    }

                    Spacer(minLength: 6)

                    if engine.settings.style == .prism && showQuietActions {
                        Text("按住 ⌥ 看译文")
                            .font(.yy(size: 10, weight: .medium))
                            .foregroundStyle(p.primaryInk.opacity(0.76))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .overlay(Capsule().strokeBorder(p.borderColor, lineWidth: 0.75))
                            .transition(.opacity)
                    }

                    HStack(spacing: 2) {
                        quietCornerButton(
                            "asset." + (controller.bookPickerOpen ? PhoneTabIcon.shelf : PhoneTabIcon.shelfLine),
                            active: controller.bookPickerOpen,
                            palette: p,
                            help: String(localized: "切换书籍 / 书单")
                        ) {
                            controller.toggleBookPicker()
                        }
                        quietCornerButton(
                            "slider.horizontal.3",
                            active: controller.quickSheetOpen,
                            palette: p,
                            help: String(localized: "样式与背景调校")
                        ) {
                            controller.toggleQuickSheet()
                        }
                        quietCornerButton(
                            "xmark",
                            active: false,
                            palette: p,
                            help: String(localized: "隐藏桌面书词")
                        ) {
                            engine.hideTemporarily()
                        }
                    }
                    .opacity(showQuietActions ? 1 : 0)
                    .allowsHitTesting(showQuietActions)
                }
                .frame(height: 22)
                .opacity(showQuietActions || hasToast ? 1 : 0)
                .animation(.easeOut(duration: 0.14), value: showQuietActions)

                CaptionLiveWebCanvas(
                    engine: engine,
                    stateJSON: json,
                    playing: effectivePlaying,
                    lit: showQuietActions
                )
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
                .allowsHitTesting(false)
                .padding(.vertical, 2)

                ZStack {
                    HStack(spacing: 4) {
                        CaptionTransportButton(systemName: "backward.end", size: 29, iconSize: 12, darkSurface: p.darkSurface, help: String(localized: "上一句")) {
                            engine.stepPreviewOrLive(delta: -1)
                        }
                        .disabled(!engine.isSessionActive)
                        .opacity(engine.isSessionActive ? 1 : 0.36)
                        CaptionPlayPillButton(
                            isPlaying: effectivePlaying,
                            size: 31,
                            iconSize: 11,
                            darkSurface: p.darkSurface,
                            help: effectivePlaying ? String(localized: "暂停") : String(localized: "继续播放")
                        ) {
                            engine.togglePreviewOrLivePlay()
                        }
                        CaptionTransportButton(systemName: "forward.end", size: 29, iconSize: 12, darkSurface: p.darkSurface, help: String(localized: "下一句")) {
                            engine.stepPreviewOrLive(delta: 1)
                        }
                        .disabled(!engine.isSessionActive)
                        .opacity(engine.isSessionActive ? 1 : 0.36)
                    }
                    .frame(maxWidth: .infinity, alignment: showCover ? .leading : .center)
                    .offset(x: showCover ? -6 : 0)

                    HStack {
                        Spacer(minLength: 8)
                        CaptionSpeedPillButton(rate: engine.playbackRate, darkSurface: p.darkSurface) { engine.setRate($0) }
                    }
                }
                .frame(height: 32)
                .opacity(showQuietActions ? 1 : 0)
                .allowsHitTesting(showQuietActions)
                .animation(.easeOut(duration: 0.14), value: showQuietActions)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.leading, showCover ? 22 : 24)
        .padding(.trailing, 24)
        .padding(.top, showCover ? 14 : 12)
        .padding(.bottom, showCover ? 12 : 10)
    }

    // MARK: - Dedicated Vertical 竖笺 (margin) Side Ribbon

    private func verticalMarginCard(
        live: CaptionLiveLine,
        author: String,
        cover: CGImage?,
        tone: CaptionClothTone,
        accent: Color,
        palette p: CaptionBackdropPalette,
        json: String,
        showCover: Bool
    ) -> some View {
        let hairline = p.borderColor
        let subMeta = engine.toastText ?? (!live.timeLabel.isEmpty ? live.timeLabel : live.seqLabel)

        return VStack(spacing: 0) {
            Group {
                if controller.isCoverFlipped {
                    HStack(spacing: 0) {
                        miniToolButton(
                            "asset." + (controller.bookPickerOpen ? PhoneTabIcon.shelf : PhoneTabIcon.shelfLine),
                            active: controller.bookPickerOpen,
                            palette: p,
                            help: String(localized: "切换书籍 / 书单")
                        ) { controller.toggleBookPicker() }
                        Spacer(minLength: 0)
                        miniToolButton(
                            engine.isMarkedHeard ? "bookmark.fill" : "bookmark",
                            active: engine.isMarkedHeard,
                            palette: p,
                            help: engine.canMarkHeard ? String(localized: "金句划线 (⌥⇧M)") : String(localized: "开始朗读后可一键金句划线")
                        ) { engine.triggerMarkHeard() }
                        .disabled(!engine.canMarkHeard)
                        .opacity(engine.canMarkHeard ? 1 : 0.38)
                        Spacer(minLength: 0)
                        miniToolButton(
                            engine.locked ? "lock.fill" : "lock",
                            active: engine.locked,
                            palette: p,
                            help: String(localized: "锁定穿透 (⌥⇧L)")
                        ) {
                            engine.locked.toggle()
                            engine.showToast(String(localized: "已锁定穿透"))
                        }
                        Spacer(minLength: 0)
                        miniToolButton(
                            "slider.horizontal.3",
                            active: controller.quickSheetOpen,
                            palette: p,
                            help: String(localized: "样式与背景调校")
                        ) { controller.toggleQuickSheet() }
                        Spacer(minLength: 0)
                        miniToolButton(
                            "xmark",
                            active: false,
                            palette: p,
                            help: String(localized: "返回封面")
                        ) { controller.toggleCoverFlip() }
                    }
                    .frame(height: 44)
                    .transition(.opacity)
                } else if showCover {
                    HStack(alignment: .center, spacing: 8) {
                        MiniStandingCoverButton(
                            title: live.bookTitle,
                            author: author,
                            cover: cover,
                            tone: tone,
                            action: { controller.toggleCoverFlip() }
                        )

                        Button {
                            controller.toggleBookPicker()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(live.bookTitle.isEmpty ? String(localized: "桌面书词") : live.bookTitle)
                                    .font(.yy(size: 11.5, weight: .semibold))
                                    .foregroundStyle(p.primaryInk)
                                    .lineLimit(1)
                                Text(subMeta.isEmpty ? String(localized: "点此换书") : subMeta)
                                    .font(.yy(size: 10, weight: engine.toastText != nil ? .medium : .regular).monospacedDigit())
                                    .foregroundStyle(engine.toastText != nil ? p.primaryInk : p.mutedInk)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "切换书籍 / 书单"))
                        .opacity(showQuietActions ? 1 : 0)

                        if showQuietActions {
                            quietCornerButton("xmark", active: false, palette: p, help: String(localized: "隐藏桌面书词")) {
                                engine.hideTemporarily()
                            }
                            .transition(.opacity)
                        }
                    }
                    .frame(height: 44)
                    .transition(.opacity)
                } else {
                    HStack(spacing: 2) {
                        quietCornerButton(
                            "asset." + (controller.bookPickerOpen ? PhoneTabIcon.shelf : PhoneTabIcon.shelfLine),
                            active: controller.bookPickerOpen,
                            palette: p,
                            help: String(localized: "切换书籍 / 书单")
                        ) { controller.toggleBookPicker() }
                        quietCornerButton(
                            "slider.horizontal.3",
                            active: controller.quickSheetOpen,
                            palette: p,
                            help: String(localized: "样式与背景调校")
                        ) { controller.toggleQuickSheet() }
                        quietCornerButton("xmark", active: false, palette: p, help: String(localized: "隐藏桌面书词")) {
                            engine.hideTemporarily()
                        }
                    }
                    .frame(height: 26)
                    .opacity(showQuietActions ? 1 : 0)
                    .allowsHitTesting(showQuietActions)
                }
            }
            .padding(.bottom, 8)
            .animation(.easeOut(duration: 0.14), value: showQuietActions)

            CaptionLiveReadingRule(engine: engine, inkColor: accent, darkSurface: p.darkSurface)
                .opacity(showQuietActions ? 1 : 0)
                .animation(.easeOut(duration: 0.14), value: showQuietActions)

            CaptionLiveWebCanvas(
                engine: engine,
                stateJSON: json,
                playing: effectivePlaying,
                lit: showQuietActions
            )
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .allowsHitTesting(false)
            .padding(.vertical, 6)

            Rectangle().fill(hairline).frame(height: 0.75)
                .opacity(showQuietActions ? 1 : 0)

            HStack(spacing: 1) {
                CaptionTransportButton(systemName: "backward.end", size: 24, iconSize: 10.5, darkSurface: p.darkSurface, help: String(localized: "上一句")) {
                    engine.stepPreviewOrLive(delta: -1)
                }
                .disabled(!engine.isSessionActive)
                .opacity(engine.isSessionActive ? 1 : 0.36)
                CaptionPlayPillButton(
                    isPlaying: effectivePlaying,
                    size: 26,
                    iconSize: 9.5,
                    darkSurface: p.darkSurface,
                    help: effectivePlaying ? String(localized: "暂停") : String(localized: "继续播放")
                ) {
                    engine.togglePreviewOrLivePlay()
                }
                CaptionTransportButton(systemName: "forward.end", size: 24, iconSize: 10.5, darkSurface: p.darkSurface, help: String(localized: "下一句")) {
                    engine.stepPreviewOrLive(delta: 1)
                }
                .disabled(!engine.isSessionActive)
                .opacity(engine.isSessionActive ? 1 : 0.36)
                if showCover {
                    Spacer(minLength: 2)
                    CaptionSpeedPillButton(rate: engine.playbackRate, compact: true, darkSurface: p.darkSurface) { engine.setRate($0) }
                }
            }
            .padding(.top, 8)
            .opacity(showQuietActions ? 1 : 0)
            .allowsHitTesting(showQuietActions)
            .animation(.easeOut(duration: 0.14), value: showQuietActions)
        }
        .padding(.horizontal, showCover ? 14 : 10)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private func quietCornerButton(_ symbol: String, active: Bool, palette p: CaptionBackdropPalette, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if symbol.hasPrefix("asset.") {
                    Image(String(symbol.dropFirst(6)))
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 12.5, height: 12.5)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .light))
                }
            }
            .foregroundStyle(active ? p.primaryInk : p.mutedInk)
            .frame(width: 24, height: 24)
            .background(
                active ? p.primaryInk.opacity(p.darkSurface ? 0.14 : 0.08) : .clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func miniToolButton(_ symbol: String, active: Bool, palette p: CaptionBackdropPalette, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if symbol.hasPrefix("asset.") {
                    Image(String(symbol.dropFirst(6)))
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 13, height: 13)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5, weight: .light))
                }
            }
            .foregroundStyle(active ? p.primaryInk : p.primaryInk.opacity(0.76))
            .frame(width: 28, height: 28)
            .background(
                active ? p.primaryInk.opacity(p.darkSurface ? 0.14 : 0.08) : .clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder
    private func captionContextMenu(isVertical: Bool) -> some View {
        if engine.isSessionActive {
            Button(effectivePlaying ? String(localized: "暂停朗读") : String(localized: "继续朗读")) {
                engine.togglePreviewOrLivePlay()
            }
        }
        Button(engine.isSessionActive ? String(localized: "切换书籍 / 书单…") : String(localized: "选书开始伴听…")) {
            controller.openBookPicker()
        }
        if engine.effectiveShowCover {
            Button(String(localized: "翻转伴听工具")) {
                controller.toggleCoverFlip()
            }
        }
        if engine.canMarkHeard {
            Button(String(localized: "一键金句划线 (⌥⇧M)")) {
                engine.triggerMarkHeard()
            }
        }
        Button(engine.isSessionActive ? String(localized: "跳回原书定位 (⌥⇧B)") : engine.jumpActionLabel) {
            engine.triggerJumpToSource()
        }
        Divider()
        if isVertical {
            let isLeftDock = (engine.styleParamsDict()["dockSide"] as? String) == "left"
            Button(isLeftDock ? String(localized: "进度丝放右侧") : String(localized: "进度丝放左侧")) {
                engine.updateStyleParam("dockSide", value: isLeftDock ? "right" : "left")
            }
        }
        Button(String(localized: "切换为灵动岛")) {
            controller.closePopover()
            engine.setPresentationMode(.island)
        }
        Button(String(localized: "切换样式与调校…")) {
            controller.toggleQuickSheet()
        }
        Button(engine.locked ? String(localized: "解锁交互 (⌥⇧L)") : String(localized: "锁定鼠标穿透 (⌥⇧L)")) {
            engine.locked.toggle()
        }
        Button(String(localized: "桌面书词完整设置…")) {
            openCaptionSettingsWindow()
        }
        Divider()
        Button(String(localized: "隐藏桌面书词")) {
            engine.hideTemporarily()
        }
    }
}

/// Edge resize handle with balanced `NSCursor.push()` / `pop()` tracking across hover and disappear.
private struct CaptionEdgeResizeHandle: View {
    let isRight: Bool
    let mutedInk: Color
    @Binding var isResizing: Bool
    let controller: MacCaptionPanelController
    @State private var cursorPushed = false

    var body: some View {
        Capsule()
            .fill(mutedInk.opacity(0.35))
            .frame(width: 2.5, height: 30)
            .padding(.horizontal, 5)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { _ in
                        if !isResizing {
                            isResizing = true
                            controller.beginResize()
                        }
                        controller.updateResize(isRightEdge: isRight)
                    }
                    .onEnded { _ in
                        isResizing = false
                        controller.endResize()
                    }
            )
            .onHover { inside in
                if inside, !cursorPushed {
                    cursorPushed = true
                    NSCursor.resizeLeftRight.push()
                } else if !inside, cursorPushed {
                    cursorPushed = false
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if cursorPushed {
                    cursorPushed = false
                    NSCursor.pop()
                }
            }
            .help(String(localized: "拖拽调整卡片宽度"))
    }
}

// MARK: - Option 2: Clean Standing Hardcover (1px Blind-Deboss Crease + Tight White Edge + Bottom Floor Line)

private struct CaptionFlipFaceModifier: ViewModifier, @preconcurrency Animatable {
    var angle: Double
    let isBack: Bool

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let visible = isBack ? angle > 90 : angle <= 90
        content
            .rotation3DEffect(.degrees(isBack ? 180 : 0), axis: (x: 0, y: 1, z: 0))
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.46)
    }
}

private struct StandingHardcoverView: View {
    let title: String
    let author: String
    let cover: CGImage?
    let tone: CaptionClothTone
    let accent: Color
    let darkSurface: Bool
    let isFlipped: Bool
    let isMarked: Bool
    let canMark: Bool
    let isLocked: Bool
    let bookPickerOpen: Bool
    let jumpLabel: String
    let onToggleFlip: () -> Void
    let onHideCover: () -> Void
    let onMark: () -> Void
    let onLock: () -> Void
    let onJump: () -> Void
    let onPickBook: () -> Void

    @State private var hovering = false

    var body: some View {
        let angle = isFlipped ? 180.0 : 0.0
        VStack(spacing: 0) {
            ZStack {
                frontFace
                    .modifier(CaptionFlipFaceModifier(angle: angle, isBack: false))
                backFace
                    .modifier(CaptionFlipFaceModifier(angle: angle, isBack: true))
            }
            .frame(width: 113, height: 152)
            .shadow(
                color: .black.opacity(darkSurface ? 0.38 : 0.18),
                radius: 9,
                y: 4
            )
            .offset(y: hovering && !isFlipped ? -2 : 0)
            .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24), value: hovering)

            // Pinpoint bottom shelf contact shadow ONLY
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: darkSurface
                            ? [.black.opacity(0.55), .clear]
                            : [.black.opacity(0.18), .black.opacity(0.04), .clear],
                        center: .center,
                        startRadius: 1,
                        endRadius: 52
                    )
                )
                .frame(width: 102, height: 4)
                .blur(radius: 1.5)
                .opacity(hovering && !isFlipped ? 0.65 : 1.0)
                .offset(y: -0.5)
                .allowsHitTesting(false)
        }
        .onHover { hovering = $0 }
    }

    private var frontFace: some View {
        let coverShape = UnevenRoundedRectangle(
            topLeadingRadius: 2.5,
            bottomLeadingRadius: 2.5,
            bottomTrailingRadius: 6,
            topTrailingRadius: 6,
            style: .continuous
        )
        let edgeShape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 2,
            topTrailingRadius: 2,
            style: .continuous
        )
        let coverBorder = darkSurface
            ? Color.white.opacity(0.14)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.10)
        let pageFill = darkSurface
            ? Color(red: 44 / 255, green: 47 / 255, blue: 54 / 255)
            : Color(red: 248 / 255, green: 247 / 255, blue: 244 / 255)
        let pageBorder = darkSurface
            ? Color.white.opacity(0.16)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.14)

        return ZStack(alignment: .leading) {
            // Clean tight 3.5pt solid recessed paper fore-edge (zero dark detached overhang bracket)
            edgeShape
                .fill(pageFill)
                .overlay(edgeShape.strokeBorder(pageBorder, lineWidth: 0.6))
                .frame(width: 4.5, height: 147)
                .offset(x: 108.5)

            ZStack(alignment: .leading) {
                if let cover {
                    Image(decorative: cover, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    CaptionFallbackCoverView(title: title, author: author, tone: tone, mini: false)
                }

                // Single whisper-fine 1px blind-deboss spine crease (zero glossy plastic band)
                HStack(spacing: 0) {
                    Rectangle().fill(.black.opacity(0.16)).frame(width: 0.9)
                    Rectangle().fill(.white.opacity(0.18)).frame(width: 0.75)
                }
                .padding(.leading, 6.5)
                .allowsHitTesting(false)
            }
            .frame(width: 110, height: 152)
            .clipShape(coverShape)
            .overlay(coverShape.strokeBorder(coverBorder, lineWidth: 0.75))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.2.squarepath")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.black.opacity(0.48), in: .circle)
                    .padding(7)
                    .opacity(hovering ? 1 : 0)
                    .animation(.easeOut(duration: 0.14), value: hovering)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(coverShape)
        .onTapGesture { onToggleFlip() }
        .help(String(localized: "点击翻转查看伴听工具"))
    }

    private var backFace: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 6,
            bottomLeadingRadius: 6,
            bottomTrailingRadius: 2.5,
            topTrailingRadius: 2.5,
            style: .continuous
        )
        let trayBg = darkSurface
            ? Color(red: 28 / 255, green: 30 / 255, blue: 37 / 255).opacity(0.94)
            : Color(red: 250 / 255, green: 250 / 255, blue: 252 / 255).opacity(0.96)
        let trayBorder = darkSurface
            ? Color.white.opacity(0.12)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.09)
        let muted = darkSurface
            ? Color(red: 226 / 255, green: 232 / 255, blue: 240 / 255).opacity(0.66)
            : Color(red: 30 / 255, green: 31 / 255, blue: 34 / 255).opacity(0.60)

        return VStack(spacing: 0) {
            HStack {
                Text("伴听工具")
                    .font(.yy(size: 9, weight: .medium))
                    .foregroundStyle(muted)
                Spacer()
                Button(action: onToggleFlip) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(muted)
                        .frame(width: 16, height: 16)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help(String(localized: "翻回封面"))
            }
            .padding(.horizontal, 1)

            let cols = [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)]
            LazyVGrid(columns: cols, spacing: 5) {
                trayTile(icon: isMarked ? "bookmark.fill" : "bookmark", label: String(localized: "摘录"), active: isMarked, enabled: canMark, action: onMark)
                    .help(canMark ? String(localized: "一键金句划线 (⌥⇧M)") : String(localized: "开始朗读后可一键金句划线"))
                trayTile(icon: "asset." + (bookPickerOpen ? PhoneTabIcon.shelf : PhoneTabIcon.shelfLine), label: String(localized: "换书"), active: bookPickerOpen, enabled: true, action: onPickBook)
                    .help(String(localized: "切换书籍 / 书单"))
                trayTile(icon: "book", label: jumpLabel, active: false, enabled: true, action: onJump)
                trayTile(icon: isLocked ? "lock.fill" : "lock", label: String(localized: "穿透"), active: isLocked, enabled: true, action: onLock)
            }
            .padding(.top, 5)
            .padding(.bottom, 3)

            Spacer(minLength: 0)

            Button(action: onHideCover) {
                HStack(spacing: 3) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 8.5, weight: .regular))
                    Text("隐藏封面")
                        .font(.yy(size: 9.5, weight: .regular))
                }
                .foregroundStyle(muted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(String(localized: "隐藏封面（可在调校面板恢复）"))
        }
        .padding(.horizontal, 8)
        .padding(.top, 7)
        .padding(.bottom, 5)
        .frame(width: 110, height: 152)
        .background(trayBg, in: shape)
        .overlay(shape.strokeBorder(trayBorder, lineWidth: 0.75))
    }

    private func trayTile(icon: String, label: String, active: Bool, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        let baseInk = darkSurface
            ? Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255)
            : Color(red: 30 / 255, green: 31 / 255, blue: 34 / 255)
        let tileBg = active
            ? baseInk.opacity(darkSurface ? 0.16 : 0.08)
            : (darkSurface ? Color.white.opacity(0.07) : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.045))
        let tileBorder = active
            ? baseInk.opacity(0.28)
            : (darkSurface ? Color.white.opacity(0.09) : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.08))

        return Button(action: action) {
            VStack(spacing: 3.5) {
                if icon.hasPrefix("asset.") {
                    Image(String(icon.dropFirst(6)))
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 12.5, height: 12.5)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .light))
                }
                Text(label)
                    .font(.yy(size: 9.5, weight: active ? .medium : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? accent : baseInk)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(tileBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(tileBorder, lineWidth: 0.6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
    }
}

private struct MiniStandingCoverButton: View {
    let title: String
    let author: String
    let cover: CGImage?
    let tone: CaptionClothTone
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 1.5,
            bottomLeadingRadius: 1.5,
            bottomTrailingRadius: 4,
            topTrailingRadius: 4,
            style: .continuous
        )
        let border = scheme == .dark
            ? Color.white.opacity(0.12)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.10)
        let pageFill = scheme == .dark
            ? Color(red: 44 / 255, green: 47 / 255, blue: 54 / 255)
            : Color(red: 248 / 255, green: 247 / 255, blue: 244 / 255)

        Button(action: action) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(pageFill)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(border, lineWidth: 0.5))
                    .frame(width: 3, height: 42)
                    .offset(x: 30.5)

                Group {
                    if let cover {
                        Image(decorative: cover, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        CaptionFallbackCoverView(title: title, author: author, tone: tone, mini: true)
                    }
                }
                .frame(width: 32, height: 46)
                .clipShape(shape)
                .overlay(shape.strokeBorder(border, lineWidth: 0.6))
            }
            .frame(width: 34, height: 46, alignment: .leading)
            .offset(y: hovering ? -1 : 0)
            .animation(.easeOut(duration: 0.14), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(String(localized: "点击展开伴听工具"))
    }
}

/// Matte editorial fallback cover matching the quiet inset-rule book jackets on Yuyue's shelf.
private struct CaptionFallbackCoverView: View {
    let title: String
    let author: String
    let tone: CaptionClothTone
    let mini: Bool

    private var isShortCJK: Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 6 else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    var body: some View {
        let bg = Color(red: tone.midRGB.0, green: tone.midRGB.1, blue: tone.midRGB.2)
        let ink = Color(red: tone.inkRGB.0, green: tone.inkRGB.1, blue: tone.inkRGB.2)
        let label = title.isEmpty ? String(localized: "语阅") : title

        ZStack {
            bg
            if mini {
                Text(String(label.prefix(2)))
                    .font(YYFontFamily.serif.font(size: 9.5, weight: .medium))
                    .foregroundStyle(ink.opacity(0.92))
            } else {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .strokeBorder(ink.opacity(0.22), lineWidth: 0.65)
                    .padding(7.5)

                VStack(spacing: 0) {
                    Spacer(minLength: 10)
                    if isShortCJK {
                        VStack(spacing: 3) {
                            ForEach(Array(label.enumerated()), id: \.offset) { _, ch in
                                Text(String(ch))
                                    .font(YYFontFamily.serif.font(size: 14, weight: .medium))
                                    .foregroundStyle(ink.opacity(0.94))
                            }
                        }
                    } else {
                        Text(label)
                            .font(YYFontFamily.serif.font(size: label.count > 9 ? 11.5 : 13.5, weight: .medium))
                            .foregroundStyle(ink.opacity(0.94))
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .lineLimit(4)
                            .padding(.horizontal, 14)
                    }
                    Spacer(minLength: 8)
                    if !author.isEmpty {
                        Text(author)
                            .font(YYFontFamily.serif.font(size: 7.5, weight: .regular))
                            .foregroundStyle(ink.opacity(0.68))
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 13)
                    } else {
                        Spacer().frame(height: 10)
                    }
                }
            }
        }
    }
}

// MARK: - Isolated 30Hz Progress Leaves (Keep Popovers & Card Chrome Out of Tick Re-Renders)

private struct CaptionLiveWebCanvas: View {
    let engine: CaptionEngine
    let stateJSON: String
    let playing: Bool
    let lit: Bool

    var body: some View {
        let _ = engine.progressTick
        let progress = engine.isSessionActive ? engine.progress : 0.0
        CaptionWebCanvasView(
            stateJSON: stateJSON,
            playing: playing,
            progress: progress,
            lit: lit,
            altPeek: engine.altPeek,
            demoLoop: false
        )
    }
}

private struct CaptionLiveReadingRule: View {
    let engine: CaptionEngine
    let inkColor: Color
    let darkSurface: Bool

    var body: some View {
        let _ = engine.progressTick
        CaptionReadingRule(
            progress: engine.isSessionActive ? engine.progress : 0.0,
            inkColor: inkColor,
            darkSurface: darkSurface
        )
    }
}

private struct CaptionLiveProgressFooter: View {
    let engine: CaptionEngine
    let timeLabel: String
    let seqLabel: String
    let inkColor: Color
    let mutedInk: Color
    let darkSurface: Bool

    var body: some View {
        let _ = engine.progressTick
        let progress = engine.isSessionActive ? engine.progress : 0.0
        let underBookLabel = !timeLabel.isEmpty
            ? timeLabel
            : (seqLabel.isEmpty ? "\(Int((progress * 100).rounded()))%" : seqLabel)
        VStack(spacing: 0) {
            CaptionReadingRule(progress: progress, inkColor: inkColor, darkSurface: darkSurface)
                .frame(width: 112)
                .padding(.top, 7)

            Text(underBookLabel)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(mutedInk)
                .lineLimit(1)
                .padding(.top, 4)
        }
    }
}

// MARK: - Yuyue Signature Single-Ink Horizon Progress Rule & Fine-Line Controls

private struct CaptionReadingRule: View {
    let progress: Double
    let inkColor: Color
    let darkSurface: Bool

    var body: some View {
        let clamped = max(0, min(1, progress))
        let track = darkSurface ? Color.white.opacity(0.18) : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.14)
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(track).frame(height: 1)
                Capsule().fill(inkColor).frame(width: max(2, g.size.width * clamped), height: 1.85)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 2)
    }
}

private struct CaptionTransportButton: View {
    let systemName: String
    let size: CGFloat
    let iconSize: CGFloat
    let darkSurface: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let primary = darkSurface
            ? Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255)
            : Color(red: 30 / 255, green: 31 / 255, blue: 34 / 255)
        let hoverBg = darkSurface
            ? Color.white.opacity(0.14)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.08)

        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .light))
                .foregroundStyle(hovering ? primary : primary.opacity(0.76))
                .frame(width: size, height: size)
                .background(hovering ? hoverBg : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct CaptionPlayPillButton: View {
    let isPlaying: Bool
    let size: CGFloat
    let iconSize: CGFloat
    let darkSurface: Bool
    var help: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let fg = darkSurface
            ? Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255)
            : Color(red: 30 / 255, green: 31 / 255, blue: 34 / 255)
        let bg = darkSurface
            ? Color.white.opacity(hovering ? 0.20 : 0.14)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(hovering ? 0.14 : 0.085)

        Button(action: action) {
            Image(systemName: isPlaying ? "pause" : "play")
                .font(.system(size: iconSize, weight: .regular))
                .foregroundStyle(fg)
                .offset(x: isPlaying ? 0 : 0.7)
                .frame(width: size, height: size)
                .background(bg, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? (isPlaying ? String(localized: "暂停") : String(localized: "继续播放")))
    }
}

/// The caption's only speed control: tap → preset menu (`YYSpeedMenu`), the rate in use ticked.
private struct CaptionSpeedPillButton: View {
    let rate: Double
    var compact = false
    let darkSurface: Bool
    let choose: (Double) -> Void
    @State private var hovering = false

    var body: some View {
        let fg = darkSurface
            ? Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255)
            : Color(red: 30 / 255, green: 31 / 255, blue: 34 / 255)
        let border = darkSurface
            ? Color.white.opacity(0.18)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.15)
        let hoverBg = darkSurface
            ? Color.white.opacity(0.14)
            : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.08)

        YYSpeedMenu(rate: rate, align: .center, choose: choose) {
            Text(YYPlaybackRate.label(rate))
                .font(.system(size: compact ? 10.5 : 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(fg)
                .padding(.horizontal, compact ? 7 : 9)
                .frame(height: compact ? 24 : 26)
                .background(hovering ? hoverBg : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(border, lineWidth: 0.75))
                .contentShape(.rect)
        }
        .onIslandScrollStep { dir in
            let presets = YYPlaybackRate.presets
            if dir > 0, let next = presets.first(where: { $0 > rate + 0.04 }) {
                choose(next)
            } else if dir < 0, let prev = presets.last(where: { $0 < rate - 0.04 }) {
                choose(prev)
            }
        }
        .onHover { hovering = $0 }
        .help(String(localized: "点击选倍速，或滚轮直接切换"))
    }
}

// MARK: - On-Demand Quick Sheet Popover (shared style cards)

private struct MacCaptionQuickSheet: View {
    let engine: CaptionEngine
    let onPickBook: () -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme


    var body: some View {
        let activeLine = engine.displayLine
        let titleText: String = {
            if !engine.isSessionActive {
                return String(localized: "语阅 · 桌面书词")
            }
            return activeLine.chapterTitle.isEmpty
                ? "《\(activeLine.bookTitle)》"
                : "《\(activeLine.bookTitle)》· \(activeLine.chapterTitle)"
        }()
        let subtitleText: String = engine.isSessionActive
            ? String(localized: "点击书封翻转伴听工具 · 双击卡片回原书")
            : String(localized: "当前未在朗读 · 点「选书」直接从书单挑一本书后台伴听")
        let border = YYColor.line

        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(subtitleText)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Button {
                    onPickBook()
                } label: {
                    HStack(spacing: 4) {
                        CaptionShelfIcon(filled: false, size: 11)
                        Text(engine.isSessionActive ? String(localized: "换书") : String(localized: "选书"))
                    }
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)

                Button {
                    onClose()
                    engine.triggerJumpToSource()
                } label: {
                    HStack(spacing: 3) {
                        Text(engine.jumpActionLabel)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }

            CaptionStylePicker(columns: 4)

            Rectangle().fill(border).frame(height: 0.5)

            backdropSection(border: border)

            Rectangle().fill(border).frame(height: 0.5)

            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    sheetMiniBtn("A-") { engine.adjustFontSize(delta: -2) }
                    Text("\(engine.settings.fontSize)px")
                        .font(.yy(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 32)
                    sheetMiniBtn("A+") { engine.adjustFontSize(delta: 2) }
                }
                .padding(2)
                .fixedSize()
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 0.75))

                let coverBg: Color = engine.showCover
                    ? YYColor.t1.opacity(scheme == .dark ? 0.10 : 0.05)
                    : .clear
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        engine.showCover.toggle()
                    }
                } label: {
                    Text(engine.showCover ? String(localized: "封面：开") : String(localized: "封面：关"))
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            coverBg,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)

                Button {
                    onClose()
                    engine.setPresentationMode(.island)
                } label: {
                    Text(String(localized: "切灵动岛"))
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .help(String(localized: "切换至顶部刘海 / 灵动岛样式"))

                Spacer(minLength: 4)

                Button {
                    onClose()
                    openCaptionSettingsWindow()
                } label: {
                    HStack(spacing: 3) {
                        Text(String(localized: "完整设置"))
                            .lineLimit(1)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .help(String(localized: "打开桌面书词完整设置与字样册"))
            }
        }
        .padding(14)
        .frame(width: MacCaptionPanelController.quickSheetWidth)
        .overlay(RoundedRectangle(cornerRadius: YYUI.sheetRadius, style: .continuous).strokeBorder(border, lineWidth: 1))
        // The outer shadow lives on the sheet's own background shape only. A `.shadow` on the
        // whole sheet would also be cast by every opaque child, giving each style card a big
        // soft shadow that the settings grid does not have.
        .background(
            RoundedRectangle(cornerRadius: YYUI.sheetRadius, style: .continuous)
                .fill(YYColor.bg)
                .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.10), radius: 16, y: 7)
        )
    }

    private func backdropSection(border: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("背景材质")
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                Spacer()
                Text("透明度 \(Int((engine.backdropOpacity * 100).rounded()))%")
                    .font(.yy(size: 11).monospacedDigit())
                    .foregroundStyle(YYColor.t2)
            }

            HStack(spacing: 6) {
                ForEach(CaptionBackdropPreset.allCases) { preset in
                    backdropSwatchButton(preset: preset, border: border)
                }
            }

            HStack(spacing: 8) {
                Text("清透")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t2)
                Slider(
                    value: Binding(
                        get: { engine.backdropOpacity },
                        set: { engine.backdropOpacity = $0 }
                    ),
                    in: 0.45...0.96
                )
                .controlSize(.small)
                Text("凝实")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t2)
            }
        }
    }

    private func backdropSwatchButton(preset: CaptionBackdropPreset, border: Color) -> some View {
        let selected = engine.backdrop == preset
        let accent = CaptionChromePalette.accent(scheme)
        let strokeColor: Color = selected ? accent : border
        let bgFill: Color = selected ? accent.opacity(0.06) : .clear
        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                engine.backdrop = preset
            }
        } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(CaptionBackdropPalette.swatchGradient(for: preset, customHex: engine.customBgColorHex))
                    .frame(width: 28, height: 17)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
                    )
                Text(preset.displayName)
                    .font(.yy(size: 10.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(bgFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: selected ? 1.15 : 0.75)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func sheetMiniBtn(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.yy(size: 11, weight: .medium))
                .foregroundStyle(YYColor.t1)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - On-Demand Book & Booklist Switcher Popover (书单切书面板)

private struct MacCaptionBookPicker: View {
    let engine: CaptionEngine
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let border = YYColor.line
        CaptionBookPickerPanel(
            engine: engine,
            maxListHeight: 272,
            onSelectBook: { bookID in
                onClose()
                engine.switchToBook(bookID)
            },
            onOpenShelf: {
                onClose()
                engine.onOpenShelf?()
            },
            onClose: onClose
        )
        .padding(14)
        .frame(width: MacCaptionPanelController.quickSheetWidth)
        .overlay(RoundedRectangle(cornerRadius: YYUI.sheetRadius, style: .continuous).strokeBorder(border, lineWidth: 1))
        .background(
            RoundedRectangle(cornerRadius: YYUI.sheetRadius, style: .continuous)
                .fill(YYColor.bg)
                .shadow(color: .black.opacity(scheme == .dark ? 0.42 : 0.10), radius: 16, y: 7)
        )
    }
}
#endif
