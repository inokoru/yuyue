#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Display mode for macOS 书伴: detached OS floating window, or docked right-hand sidebar.
nonisolated enum CompanionDisplayMode: String, Codable, Equatable, Sendable {
    case floating
    case sidebar
}

/// Edges and corners for interactive 8-directional resizing of 书伴.
nonisolated enum CompanionResizeEdge: CaseIterable, Equatable, Sendable {
    case n, s, e, w, nw, ne, sw, se

    var hasNorth: Bool { self == .n || self == .nw || self == .ne }
    var hasSouth: Bool { self == .s || self == .sw || self == .se }
    var hasEast: Bool { self == .e || self == .ne || self == .se }
    var hasWest: Bool { self == .w || self == .nw || self == .sw }

    @MainActor var cursor: NSCursor {
        switch self {
        case .n, .s:
            return .resizeUpDown
        case .e, .w:
            return .resizeLeftRight
        case .nw, .se:
            if #available(macOS 15.0, *) {
                return .frameResize(position: .topLeft, directions: .all)
            }
            return Self.nwseFallbackCursor
        case .ne, .sw:
            if #available(macOS 15.0, *) {
                return .frameResize(position: .topRight, directions: .all)
            }
            return Self.neswFallbackCursor
        }
    }

    @MainActor private static let nwseFallbackCursor: NSCursor = makeDiagonalCursor(nwse: true)
    @MainActor private static let neswFallbackCursor: NSCursor = makeDiagonalCursor(nwse: false)

    @MainActor private static func makeDiagonalCursor(nwse: Bool) -> NSCursor {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let ctx = NSGraphicsContext.current?.cgContext
            ctx?.saveGState()
            if !nwse {
                ctx?.translateBy(x: rect.width, y: 0)
                ctx?.scaleBy(x: -1, y: 1)
            }
            // Arrow from top-left (3,15) to bottom-right (15,3) in non-flipped coordinates.
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 3.5, y: 14.5))
            path.line(to: NSPoint(x: 9.5, y: 14.5))
            path.line(to: NSPoint(x: 7.2, y: 12.2))
            path.line(to: NSPoint(x: 12.2, y: 7.2))
            path.line(to: NSPoint(x: 14.5, y: 9.5))
            path.line(to: NSPoint(x: 14.5, y: 3.5))
            path.line(to: NSPoint(x: 8.5, y: 3.5))
            path.line(to: NSPoint(x: 10.8, y: 5.8))
            path.line(to: NSPoint(x: 5.8, y: 10.8))
            path.line(to: NSPoint(x: 3.5, y: 8.5))
            path.close()
            NSColor.white.setStroke()
            path.lineWidth = 2.2
            path.lineJoinStyle = .round
            path.stroke()
            NSColor.black.setFill()
            path.fill()
            ctx?.restoreGState()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
    }
}

/// Pure geometry & screen-placement math for 书伴's floating window and docked sidebar layout (unit-testable without views).
nonisolated enum CompanionGeometry {
    static let margin: CGFloat = 10
    static let topInset: CGFloat = 6
    static let sidebarTop: CGFloat = 6
    static let sidebarTrailing: CGFloat = 14
    static let sidebarBottom: CGFloat = 14
    static let sidebarGutter: CGFloat = 8
    static let minFloatWidth: CGFloat = 340
    static let minFloatHeight: CGFloat = 400
    static let defaultFloatWidth: CGFloat = 404
    static let defaultFloatHeight: CGFloat = 700
    static let minSidebarWidth: CGFloat = 320
    static let maxSidebarWidthCap: CGFloat = 680
    static let minReaderWidthWhenDocked: CGFloat = 360
    static let defaultSidebarWidth: CGFloat = 392
    static let dockArmDistance: CGFloat = 38
    static let floatRadius: CGFloat = 12
    static let sidebarRadius: CGFloat = 14
    static let exteriorGap: CGFloat = 12
    static let screenEdgeMargin: CGFloat = 8

    struct PanelRect: Equatable, Sendable {
        var x: CGFloat
        var y: CGFloat
        var width: CGFloat
        var height: CGFloat
        var cornerRadius: CGFloat
    }

    static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        let hi = max(lower, upper)
        return min(max(value, lower), hi)
    }

    /// Apple-style progressive edge resistance (`d * dim * 0.55 / (dim + 0.55 * d)`).
    static func rubberBand(_ value: CGFloat, min minVal: CGFloat, max maxVal: CGFloat, dimension: CGFloat = 140) -> CGFloat {
        let hi = max(minVal, maxVal)
        func band(_ distance: CGFloat) -> CGFloat {
            dimension * (1 - 1 / (distance / dimension * 0.55 + 1))
        }
        if value < minVal { return minVal - band(minVal - value) }
        if value > hi { return hi + band(value - hi) }
        return value
    }

    static func maxSidebarWidth(for containerWidth: CGFloat) -> CGFloat {
        max(minSidebarWidth, min(maxSidebarWidthCap, containerWidth - minReaderWidthWhenDocked))
    }

    static func sidebarRect(sidebarWidth: CGFloat, container: CGSize) -> PanelRect {
        let safeW = max(container.width, minSidebarWidth + sidebarTrailing + margin)
        let safeH = max(container.height, minFloatHeight + sidebarTop + sidebarBottom)
        let w = clamp(sidebarWidth, minSidebarWidth, maxSidebarWidth(for: safeW))
        let x = max(margin, safeW - w - sidebarTrailing)
        let y = sidebarTop
        let h = max(minFloatHeight, safeH - sidebarTop - sidebarBottom)
        return PanelRect(x: x, y: y, width: w, height: h, cornerRadius: sidebarRadius)
    }

    static func floatingRect(
        width storedW: CGFloat,
        height storedH: CGFloat,
        x storedX: CGFloat?,
        y storedY: CGFloat?,
        container: CGSize
    ) -> PanelRect {
        let safeW = max(container.width, minFloatWidth + 2 * margin)
        let safeH = max(container.height, minFloatHeight + topInset + 2 * margin)
        let maxW = max(minFloatWidth, safeW - 2 * margin)
        let maxH = max(minFloatHeight, safeH - topInset - 2 * margin)
        let w = clamp(storedW, minFloatWidth, maxW)
        let h = clamp(storedH, minFloatHeight, maxH)
        let minX = margin
        let maxX = max(minX, safeW - w - margin)
        let minY = topInset + margin
        let maxY = max(minY, safeH - h - margin)
        let x = storedX.map { clamp($0, minX, maxX) } ?? clamp(safeW - w - 20, minX, maxX)
        let y = storedY.map { clamp($0, minY, maxY) } ?? clamp(safeH - h - 20, minY, maxY)
        return PanelRect(x: x, y: y, width: w, height: h, cornerRadius: floatRadius)
    }

    static func resizedFloatingRect(
        edge: CompanionResizeEdge,
        start: CGRect,
        dx: CGFloat,
        dy: CGFloat,
        container: CGSize
    ) -> CGRect {
        var x = start.minX
        var y = start.minY
        var w = start.width
        var h = start.height

        if edge.hasEast {
            let maxW = max(minFloatWidth, container.width - start.minX - margin)
            w = clamp(start.width + dx, minFloatWidth, maxW)
        }
        if edge.hasWest {
            let maxW = max(minFloatWidth, start.maxX - margin)
            w = clamp(start.width - dx, minFloatWidth, maxW)
            x = start.maxX - w
        }
        if edge.hasSouth {
            let maxH = max(minFloatHeight, container.height - start.minY - margin)
            h = clamp(start.height + dy, minFloatHeight, maxH)
        }
        if edge.hasNorth {
            let maxH = max(minFloatHeight, start.maxY - (topInset + margin))
            h = clamp(start.height - dy, minFloatHeight, maxH)
            y = start.maxY - h
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - OS Screen-Space Floating Window Math (AppKit bottom-left origin)

    /// Resolves the detached floating window frame in AppKit screen coordinates (bottom-left origin).
    /// When no saved screen position exists, prefers placing 书伴 right outside the reader window
    /// (trailing side first, then leading side) so it never covers reading text when display space permits.
    static func floatingScreenFrame(
        width storedW: CGFloat,
        height storedH: CGFloat,
        screenX: CGFloat?,
        screenY: CGFloat?,
        readerFrame: CGRect,
        visibleFrames: [CGRect]
    ) -> CGRect {
        let fallbackScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let readerScreen = bestVisibleFrame(for: readerFrame, in: visibleFrames) ?? fallbackScreen

        if let sx = screenX, let sy = screenY {
            let candidate = CGRect(x: sx, y: sy, width: max(minFloatWidth, storedW), height: max(minFloatHeight, storedH))
            let targetScreen = bestVisibleFrame(for: candidate, in: visibleFrames) ?? readerScreen
            let maxW = max(minFloatWidth, targetScreen.width - screenEdgeMargin * 2)
            let maxH = max(minFloatHeight, targetScreen.height - screenEdgeMargin * 2)
            let w = clamp(storedW, minFloatWidth, maxW).rounded()
            let h = clamp(storedH, minFloatHeight, maxH).rounded()
            let minX = targetScreen.minX + screenEdgeMargin
            let maxX = max(minX, targetScreen.maxX - w - screenEdgeMargin)
            let minY = targetScreen.minY + screenEdgeMargin
            let maxY = max(minY, targetScreen.maxY - h - screenEdgeMargin)
            return CGRect(
                x: clamp(sx, minX, maxX).rounded(),
                y: clamp(sy, minY, maxY).rounded(),
                width: w,
                height: h
            )
        }

        let maxW = max(minFloatWidth, readerScreen.width - screenEdgeMargin * 2)
        let maxH = max(minFloatHeight, readerScreen.height - screenEdgeMargin * 2)
        let w = clamp(storedW, minFloatWidth, maxW).rounded()
        let h = min(
            clamp(storedH, minFloatHeight, maxH),
            max(minFloatHeight, min(readerFrame.height - 24, maxH))
        ).rounded()

        let x: CGFloat
        let rightCandidate = readerFrame.maxX + exteriorGap
        let leftCandidate = readerFrame.minX - w - exteriorGap
        if rightCandidate + w <= readerScreen.maxX - screenEdgeMargin {
            x = rightCandidate
        } else if leftCandidate >= readerScreen.minX + screenEdgeMargin {
            x = leftCandidate
        } else {
            let minX = readerScreen.minX + screenEdgeMargin
            let maxX = max(minX, readerScreen.maxX - w - screenEdgeMargin)
            x = clamp(readerFrame.maxX - w - 20, minX, maxX)
        }

        let minY = readerScreen.minY + screenEdgeMargin
        let maxY = max(minY, readerScreen.maxY - h - screenEdgeMargin)
        let desiredTop = min(readerFrame.maxY - 36, readerScreen.maxY - screenEdgeMargin)
        let y = clamp(desiredTop - h, minY, maxY)

        return CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
    }

    /// Clamps a freely dragged screen frame so the window's top header remains reachable on an active display,
    /// without restricting movement to the reader window's bounds.
    static func clampedDraggedScreenOrigin(
        origin: CGPoint,
        size: CGSize,
        cursorScreen: CGPoint,
        visibleFrames: [CGRect]
    ) -> CGPoint {
        guard !visibleFrames.isEmpty else {
            return CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
        }
        let targetScreen = visibleFrames.first(where: { $0.contains(cursorScreen) })
            ?? bestVisibleFrame(for: CGRect(origin: origin, size: size), in: visibleFrames)
            ?? visibleFrames[0]

        let headerKeepVisible: CGFloat = 64
        let minX = targetScreen.minX - size.width + headerKeepVisible
        let maxX = targetScreen.maxX - headerKeepVisible
        let minY = targetScreen.minY - size.height + 48
        let maxY = targetScreen.maxY - size.height
        return CGPoint(
            x: clamp(origin.x, minX, maxX).rounded(),
            y: clamp(origin.y, minY, max(minY, maxY)).rounded()
        )
    }

    /// 8-directional resize in AppKit screen coordinates (`minY` is bottom, `maxY` is top, `+dyScreen` is upward).
    static func resizedScreenFrame(
        edge: CompanionResizeEdge,
        start: CGRect,
        dx: CGFloat,
        dyScreen: CGFloat,
        visibleFrame: CGRect
    ) -> CGRect {
        var x = start.minX
        var y = start.minY
        var w = start.width
        var h = start.height

        if edge.hasEast {
            let maxW = max(minFloatWidth, visibleFrame.maxX - start.minX)
            w = clamp(start.width + dx, minFloatWidth, maxW)
        }
        if edge.hasWest {
            let maxW = max(minFloatWidth, start.maxX - visibleFrame.minX)
            w = clamp(start.width - dx, minFloatWidth, maxW)
            x = start.maxX - w
        }
        if edge.hasNorth {
            let maxH = max(minFloatHeight, visibleFrame.maxY - start.minY)
            h = clamp(start.height + dyScreen, minFloatHeight, maxH)
        }
        if edge.hasSouth {
            let maxH = max(minFloatHeight, start.maxY - visibleFrame.minY)
            h = clamp(start.height - dyScreen, minFloatHeight, maxH)
            y = start.maxY - h
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())
    }

    /// True when the global screen cursor sits inside the reader window's inner right-edge dock strip.
    /// Dragging past `readerFrame.maxX + 8` (outside the reader window to the right) returns `false`
    /// so placing 书伴 beside the reader window never accidentally re-docks it.
    static func shouldArmRightEdgeDock(cursorScreen: CGPoint, readerFrame: CGRect) -> Bool {
        guard readerFrame.width > 120, readerFrame.height > 120 else { return false }
        let inVerticalSpan = cursorScreen.y >= readerFrame.minY + 20 && cursorScreen.y <= readerFrame.maxY - 28
        let inRightStrip = cursorScreen.x >= readerFrame.maxX - dockArmDistance && cursorScreen.x <= readerFrame.maxX + 8
        return inVerticalSpan && inRightStrip
    }

    static func isNearRightEdgeDockZone(cursorScreen: CGPoint, readerFrame: CGRect, extraMargin: CGFloat = 16) -> Bool {
        guard readerFrame.width > 120, readerFrame.height > 120 else { return false }
        let inVerticalSpan = cursorScreen.y >= readerFrame.minY - extraMargin && cursorScreen.y <= readerFrame.maxY + extraMargin
        let inRightStrip = cursorScreen.x >= readerFrame.maxX - dockArmDistance - extraMargin
            && cursorScreen.x <= readerFrame.maxX + 8 + extraMargin
        return inVerticalSpan && inRightStrip
    }

    private static func bestVisibleFrame(for rect: CGRect, in visibleFrames: [CGRect]) -> CGRect? {
        guard !visibleFrames.isEmpty else { return nil }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var bestArea: CGFloat = 0
        var best: CGRect?
        for frame in visibleFrames {
            let inter = frame.intersection(rect)
            if !inter.isNull, !inter.isEmpty {
                let area = inter.width * inter.height
                if area > bestArea {
                    bestArea = area
                    best = frame
                }
            }
        }
        if let best { return best }
        if let containing = visibleFrames.first(where: { $0.contains(center) }) {
            return containing
        }
        return visibleFrames.min { a, b in
            hypot(a.midX - center.x, a.midY - center.y) < hypot(b.midX - center.x, b.midY - center.y)
        }
    }
}

/// Controller for macOS 书伴 layout across `.sidebar` (docked inside the reader window)
/// and `.floating` (an independent OS floating `NSPanel` movable anywhere on any display).
@Observable
final class CompanionPanelLayout {
    private enum Keys {
        static let mode = "companion.panel.mode.v1"
        static let floatW = "companion.panel.floatW.v2"
        static let floatH = "companion.panel.floatH.v2"
        static let floatX = "companion.panel.floatX.v1"
        static let floatY = "companion.panel.floatY.v1"
        static let screenX = "companion.panel.screenX.v1"
        static let screenY = "companion.panel.screenY.v1"
        static let sidebarW = "companion.panel.sidebarW.v1"
    }

    private struct ActiveDrag {
        var startScreen: NSPoint
        var startScreenFrame: CGRect
        var grabRatioX: CGFloat
        var grabTopOffset: CGFloat
        var startedInSidebar: Bool
        var leftDockZone: Bool
        var live: Bool = false
    }

    // Persisted user preferences
    private(set) var mode: CompanionDisplayMode
    private(set) var floatWidth: CGFloat
    private(set) var floatHeight: CGFloat
    private(set) var floatX: CGFloat?
    private(set) var floatY: CGFloat?
    private(set) var screenX: CGFloat?
    private(set) var screenY: CGFloat?
    private(set) var sidebarWidth: CGFloat

    // Live animated sidebar geometry (SwiftUI container coordinates, top-left origin)
    private(set) var x: CGFloat = 0
    private(set) var y: CGFloat = 0
    private(set) var width: CGFloat = CompanionGeometry.defaultFloatWidth
    private(set) var height: CGFloat = CompanionGeometry.defaultFloatHeight
    private(set) var cornerRadius: CGFloat = CompanionGeometry.sidebarRadius
    private(set) var scale: CGFloat = 1
    private(set) var opacity: CGFloat = 0

    // Interaction state
    private(set) var isOpen: Bool = false
    private(set) var isMounted: Bool = false
    private(set) var isDragging: Bool = false
    private(set) var isResizing: Bool = false
    private(set) var dockArmed: Bool = false
    private(set) var containerSize: CGSize = CGSize(width: 1040, height: 720)
    /// Incremented whenever programmatic floating-window frame changes (open, mode switch, reset size).
    private(set) var floatingFrameRevision: Int = 0

    // Preserved composer state across Sidebar ⇄ Floating host switches
    @ObservationIgnored var composerDraft: String = ""
    @ObservationIgnored var composerContextBookIDs: [String] = []
    @ObservationIgnored var composerActiveCommand: CompanionCommand? = nil

    // Window hooks set by `CompanionFloatingWindowHost`
    @ObservationIgnored fileprivate weak var readerWindow: NSWindow?
    @ObservationIgnored fileprivate weak var floatingPanel: CompanionFloatingPanel?

    // Spring targets & velocities for docked sidebar transitions
    @ObservationIgnored private var tx: CGFloat = 0
    @ObservationIgnored private var ty: CGFloat = 0
    @ObservationIgnored private var tw: CGFloat = CompanionGeometry.defaultSidebarWidth
    @ObservationIgnored private var th: CGFloat = CompanionGeometry.defaultFloatHeight
    @ObservationIgnored private var tr: CGFloat = CompanionGeometry.sidebarRadius
    @ObservationIgnored private var ts: CGFloat = 1
    @ObservationIgnored private var to: CGFloat = 0

    @ObservationIgnored private var vx: CGFloat = 0
    @ObservationIgnored private var vy: CGFloat = 0
    @ObservationIgnored private var vw: CGFloat = 0
    @ObservationIgnored private var vh: CGFloat = 0
    @ObservationIgnored private var vr: CGFloat = 0
    @ObservationIgnored private var vs: CGFloat = 0
    @ObservationIgnored private var vo: CGFloat = 0

    @ObservationIgnored private var stiffness: CGFloat = 380
    @ObservationIgnored private var dampingRatio: CGFloat = 0.86
    @ObservationIgnored private var lastTickTime: CFTimeInterval = 0
    @ObservationIgnored private var drag: ActiveDrag?
    @ObservationIgnored private var hasLaidOut = false
    @ObservationIgnored private var wakeDisplayLink: (() -> Void)?
    @ObservationIgnored private(set) var needsAnimation = false
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Keys.mode), let saved = CompanionDisplayMode(rawValue: raw) {
            self.mode = saved
        } else {
            self.mode = .floating
        }
        let fw = defaults.double(forKey: Keys.floatW)
        self.floatWidth = fw >= CompanionGeometry.minFloatWidth ? CGFloat(fw) : CompanionGeometry.defaultFloatWidth
        let fh = defaults.double(forKey: Keys.floatH)
        self.floatHeight = fh >= CompanionGeometry.minFloatHeight ? CGFloat(fh) : CompanionGeometry.defaultFloatHeight
        self.floatX = defaults.object(forKey: Keys.floatX).map { _ in CGFloat(defaults.double(forKey: Keys.floatX)) }
        self.floatY = defaults.object(forKey: Keys.floatY).map { _ in CGFloat(defaults.double(forKey: Keys.floatY)) }
        self.screenX = defaults.object(forKey: Keys.screenX).map { _ in CGFloat(defaults.double(forKey: Keys.screenX)) }
        self.screenY = defaults.object(forKey: Keys.screenY).map { _ in CGFloat(defaults.double(forKey: Keys.screenY)) }
        let sbw = defaults.double(forKey: Keys.sidebarW)
        self.sidebarWidth = sbw >= CompanionGeometry.minSidebarWidth ? CGFloat(sbw) : CompanionGeometry.defaultSidebarWidth
    }

    /// Trailing space reserved on the reader page when docked in sidebar mode.
    var dockedPageInset: CGFloat {
        guard isOpen, mode == .sidebar else { return 0 }
        let rect = CompanionGeometry.sidebarRect(sidebarWidth: sidebarWidth, container: containerSize)
        return rect.width + CompanionGeometry.sidebarTrailing + CompanionGeometry.sidebarGutter
    }

    /// True when the docked sidebar card inside `MacReaderView` should be rendered.
    var isSidebarMounted: Bool {
        mode == .sidebar && isMounted
    }

    /// True when the detached OS floating `NSPanel` should be visible.
    var isFloatingWindowActive: Bool {
        isOpen && mode == .floating
    }

    var dockGhostRect: CompanionGeometry.PanelRect {
        CompanionGeometry.sidebarRect(sidebarWidth: sidebarWidth, container: containerSize)
    }

    func rect(for targetMode: CompanionDisplayMode) -> CompanionGeometry.PanelRect {
        switch targetMode {
        case .sidebar:
            CompanionGeometry.sidebarRect(sidebarWidth: sidebarWidth, container: containerSize)
        case .floating:
            CompanionGeometry.floatingRect(
                width: floatWidth,
                height: floatHeight,
                x: floatX,
                y: floatY,
                container: containerSize
            )
        }
    }

    @MainActor
    var floatingPanelFrameForTesting: CGRect? {
        floatingPanel?.frame
    }

    @MainActor
    func resolvedFloatingScreenFrame() -> CGRect {
        let readerFrame = readerWindow?.frame ?? CGRect(x: 200, y: 140, width: containerSize.width, height: containerSize.height)
        let screens = NSScreen.screens.map(\.visibleFrame)
        return CompanionGeometry.floatingScreenFrame(
            width: floatWidth,
            height: floatHeight,
            screenX: screenX,
            screenY: screenY,
            readerFrame: readerFrame,
            visibleFrames: screens
        )
    }

    func bindDisplayLink(wake: @escaping () -> Void) {
        wakeDisplayLink = wake
        if needsAnimation {
            wake()
        }
    }

    func updateContainerSize(_ newSize: CGSize) {
        guard newSize.width > 100, newSize.height > 100 else { return }
        let changed = abs(newSize.width - containerSize.width) > 0.5 || abs(newSize.height - containerSize.height) > 0.5
        containerSize = newSize
        if !hasLaidOut {
            hasLaidOut = true
            let r = rect(for: .sidebar)
            snapGeometry(to: r)
            if isOpen, mode == .sidebar {
                isMounted = true
                if YYMotion.reduce {
                    scale = 1
                    opacity = 1
                    ts = 1
                    to = 1
                } else {
                    y = r.y + 12
                    scale = 0.94
                    opacity = 0
                    animateTo(rect: r, scale: 1, opacity: 1, stiffness: 420, dampingRatio: 0.82)
                }
            }
            return
        }
        guard changed, mode == .sidebar, !isDragging, !isResizing else { return }
        let r = rect(for: .sidebar)
        snapGeometry(to: r)
    }

    func setOpen(_ open: Bool) {
        guard open != isOpen || (open && mode == .sidebar && !isMounted) else { return }
        isOpen = open
        if open {
            if mode == .floating {
                isMounted = false
                scale = 1
                opacity = 1
                ts = 1
                to = 1
                floatingFrameRevision &+= 1
                return
            }
            let wasMounted = isMounted
            isMounted = true
            guard hasLaidOut else { return }
            let r = rect(for: .sidebar)
            if !wasMounted {
                snapGeometry(to: r)
                if !YYMotion.reduce {
                    y = r.y + 12
                    scale = 0.94
                    opacity = 0
                }
            }
            animateTo(rect: r, scale: 1, opacity: 1, stiffness: 420, dampingRatio: 0.82)
        } else {
            dockArmed = false
            isDragging = false
            isResizing = false
            drag = nil
            if mode == .floating || YYMotion.reduce || !isMounted {
                opacity = 0
                scale = 0.94
                to = 0
                ts = 0.94
                isMounted = false
                needsAnimation = false
                floatingFrameRevision &+= 1
                return
            }
            animateTo(rect: nil, scale: 0.94, opacity: 0, stiffness: 440, dampingRatio: 1.0)
        }
    }

    func setMode(_ newMode: CompanionDisplayMode, animated: Bool = true) {
        guard mode != newMode else { return }
        mode = newMode
        dockArmed = false
        persist()

        if newMode == .floating {
            isMounted = false
            needsAnimation = false
            width = floatWidth
            height = floatHeight
            scale = 1
            opacity = isOpen ? 1 : 0
            ts = 1
            to = opacity
            floatingFrameRevision &+= 1
            return
        }

        // Switching to docked sidebar
        let r = rect(for: .sidebar)
        if isOpen {
            isMounted = true
            snapGeometry(to: r)
            if !animated || YYMotion.reduce {
                scale = 1
                opacity = 1
                ts = 1
                to = 1
                vs = 0
                vo = 0
                return
            }
            scale = 0.97
            opacity = 0.25
            animateTo(rect: r, scale: 1, opacity: 1, stiffness: 360, dampingRatio: 0.86)
        } else {
            snapGeometry(to: r)
        }
    }

    func toggleMode() {
        setMode(mode == .sidebar ? .floating : .sidebar)
    }

    // MARK: - Header Drag (Free Multi-Monitor Move / Undock from Sidebar / Dock to Right Edge)

    @MainActor
    func beginHeaderDrag(startScreen: NSPoint, grabLocalInPanel: CGPoint) {
        let currentW = mode == .sidebar ? width : (floatingPanel?.frame.width ?? floatWidth)
        let currentH = mode == .sidebar ? height : (floatingPanel?.frame.height ?? floatHeight)
        let ratioX = CompanionGeometry.clamp(grabLocalInPanel.x / max(1, currentW), 0.10, 0.90)
        let topOffset = CompanionGeometry.clamp(grabLocalInPanel.y, 4, 46)
        let initialScreenFrame = floatingPanel?.frame ?? resolvedFloatingScreenFrame()
        let rFrame = readerWindow?.frame ?? .zero
        let startedInSidebar = (mode == .sidebar)
        let startsOutsideDockZone = !startedInSidebar
            && !CompanionGeometry.isNearRightEdgeDockZone(cursorScreen: startScreen, readerFrame: rFrame)

        drag = ActiveDrag(
            startScreen: startScreen,
            startScreenFrame: CGRect(
                x: initialScreenFrame.origin.x,
                y: initialScreenFrame.origin.y,
                width: currentW,
                height: currentH
            ),
            grabRatioX: ratioX,
            grabTopOffset: topOffset,
            startedInSidebar: startedInSidebar,
            leftDockZone: startsOutsideDockZone,
            live: false
        )
    }

    @MainActor
    func updateHeaderDrag(currentScreen: NSPoint) {
        guard var d = drag else { return }
        let dx = currentScreen.x - d.startScreen.x
        let dy = currentScreen.y - d.startScreen.y

        if !d.live {
            if hypot(dx, dy) < 4 {
                return
            }
            d.live = true
            isDragging = true

            if mode == .sidebar {
                // Tear off from right sidebar directly into an OS floating window anchored under the pointer.
                let w = max(CompanionGeometry.minFloatWidth, floatWidth)
                let h = max(CompanionGeometry.minFloatHeight, floatHeight)
                let grabRatio = CompanionGeometry.clamp(d.grabRatioX, 0.15, 0.85)
                let rawOrigin = CGPoint(
                    x: currentScreen.x - grabRatio * w,
                    y: currentScreen.y + d.grabTopOffset - h
                )
                let screens = NSScreen.screens.map(\.visibleFrame)
                let clampedOrigin = CompanionGeometry.clampedDraggedScreenOrigin(
                    origin: rawOrigin,
                    size: CGSize(width: w, height: h),
                    cursorScreen: currentScreen,
                    visibleFrames: screens
                )
                let tearOffFrame = CGRect(origin: clampedOrigin, size: CGSize(width: w, height: h))
                screenX = tearOffFrame.origin.x
                screenY = tearOffFrame.origin.y
                width = w
                height = h
                mode = .floating
                isMounted = false
                needsAnimation = false
                persist()

                d.startScreen = currentScreen
                d.startScreenFrame = tearOffFrame
                d.grabRatioX = grabRatio
                d.leftDockZone = false
                drag = d

                if let panel = floatingPanel {
                    panel.setFrame(tearOffFrame, display: true)
                    if !panel.isVisible {
                        panel.makeKeyAndOrderFront(nil)
                    }
                }
                floatingFrameRevision &+= 1
                return
            }
        }

        let rawOrigin = CGPoint(
            x: d.startScreenFrame.origin.x + dx,
            y: d.startScreenFrame.origin.y + dy
        )
        let screens = NSScreen.screens.map(\.visibleFrame)
        let clampedOrigin = CompanionGeometry.clampedDraggedScreenOrigin(
            origin: rawOrigin,
            size: d.startScreenFrame.size,
            cursorScreen: currentScreen,
            visibleFrames: screens
        )
        screenX = clampedOrigin.x
        screenY = clampedOrigin.y
        floatingPanel?.setFrameOrigin(clampedOrigin)

        if let rWin = readerWindow, rWin.isVisible, !rWin.isMiniaturized {
            let rFrame = rWin.frame
            if !d.leftDockZone, !CompanionGeometry.isNearRightEdgeDockZone(cursorScreen: currentScreen, readerFrame: rFrame) {
                d.leftDockZone = true
            }
            let armed = d.leftDockZone && CompanionGeometry.shouldArmRightEdgeDock(cursorScreen: currentScreen, readerFrame: rFrame)
            if armed != dockArmed {
                dockArmed = armed
            }
        } else if dockArmed {
            dockArmed = false
        }

        drag = d
    }

    @MainActor
    func endHeaderDrag() {
        guard let d = drag else { return }
        drag = nil
        let wasLive = d.live
        let shouldDock = dockArmed
        isDragging = false
        dockArmed = false
        guard wasLive else { return }

        if shouldDock {
            setMode(.sidebar)
            readerWindow?.makeKeyAndOrderFront(nil)
            return
        }

        if let panel = floatingPanel {
            screenX = panel.frame.origin.x.rounded()
            screenY = panel.frame.origin.y.rounded()
        }
        persist()
    }

    // MARK: - Resizing (8 Directions in Floating Window, Left Edge in Docked Sidebar)

    @MainActor
    func beginResize() -> CGRect {
        isResizing = true
        if mode == .floating, let panel = floatingPanel {
            let f = panel.frame
            width = f.width
            height = f.height
            return f
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    @MainActor
    func updateResize(edge: CompanionResizeEdge, startRect: CGRect, dx: CGFloat, dy: CGFloat) {
        guard isResizing else { return }
        if mode == .sidebar {
            let maxW = CompanionGeometry.maxSidebarWidth(for: containerSize.width)
            let newW = CompanionGeometry.clamp(startRect.width - dx, CompanionGeometry.minSidebarWidth, maxW)
            let newX = max(CompanionGeometry.margin, containerSize.width - newW - CompanionGeometry.sidebarTrailing)
            sidebarWidth = newW
            x = newX
            width = newW
            tx = newX
            tw = newW
            vx = 0
            vw = 0
        } else {
            // `dy` passed from `StripView` is top-down (`-(now.y - start.y)`), so `-dy` is AppKit upward `dyScreen`.
            let dyScreen = -dy
            let vis = NSScreen.screens.first(where: { $0.frame.intersects(startRect) })?.visibleFrame
                ?? NSScreen.main?.visibleFrame
                ?? CGRect(x: 0, y: 0, width: 2560, height: 1440)
            let resized = CompanionGeometry.resizedScreenFrame(
                edge: edge,
                start: startRect,
                dx: dx,
                dyScreen: dyScreen,
                visibleFrame: vis
            )
            screenX = resized.origin.x
            screenY = resized.origin.y
            floatWidth = resized.width
            floatHeight = resized.height
            width = resized.width
            height = resized.height
            floatingPanel?.setFrame(resized, display: true)
        }
    }

    func endResize() {
        guard isResizing else { return }
        isResizing = false
        persist()
    }

    /// Syncs live native AppKit window frame resizing (`NSWindow.didResizeNotification`).
    @MainActor
    fileprivate func beginNativeWindowLiveResize(frame: CGRect) {
        isResizing = true
        width = frame.width.rounded()
        height = frame.height.rounded()
    }

    @MainActor
    fileprivate func syncNativeWindowResize(frame: CGRect) {
        guard mode == .floating else { return }
        let w = max(CompanionGeometry.minFloatWidth, frame.width.rounded())
        let h = max(CompanionGeometry.minFloatHeight, frame.height.rounded())
        floatWidth = w
        floatHeight = h
        screenX = frame.origin.x.rounded()
        screenY = frame.origin.y.rounded()
        width = w
        height = h
    }

    @MainActor
    fileprivate func endNativeWindowLiveResize(frame: CGRect) {
        syncNativeWindowResize(frame: frame)
        isResizing = false
        persist()
    }

    @MainActor
    func resetSizeForCurrentMode() {
        switch mode {
        case .floating:
            let oldFrame = floatingPanel?.frame ?? resolvedFloatingScreenFrame()
            let newW = CompanionGeometry.defaultFloatWidth
            let newH = CompanionGeometry.defaultFloatHeight
            // Keep top-left corner anchored while resetting size, clamped to screen visibleFrame.
            let newOriginY = oldFrame.maxY - newH
            floatWidth = newW
            floatHeight = newH
            screenX = oldFrame.minX
            screenY = newOriginY
            let resolved = resolvedFloatingScreenFrame()
            screenX = resolved.origin.x
            screenY = resolved.origin.y
            floatWidth = resolved.width
            floatHeight = resolved.height
            width = resolved.width
            height = resolved.height
            persist()
            floatingPanel?.setFrame(resolved, display: true, animate: !YYMotion.reduce)
            floatingFrameRevision &+= 1
        case .sidebar:
            sidebarWidth = CompanionGeometry.defaultSidebarWidth
            persist()
            let r = rect(for: .sidebar)
            animateTo(rect: r, scale: 1, opacity: opacity, stiffness: 300, dampingRatio: 0.84)
        }
    }

    // MARK: - Spring Integration (Docked Sidebar)

    private func snapGeometry(to r: CompanionGeometry.PanelRect) {
        x = r.x; tx = r.x; vx = 0
        y = r.y; ty = r.y; vy = 0
        width = r.width; tw = r.width; vw = 0
        height = r.height; th = r.height; vh = 0
        cornerRadius = r.cornerRadius; tr = r.cornerRadius; vr = 0
    }

    private func animateTo(
        rect r: CompanionGeometry.PanelRect?,
        scale newScale: CGFloat,
        opacity newOpacity: CGFloat,
        stiffness k: CGFloat,
        dampingRatio z: CGFloat
    ) {
        if let r {
            tx = r.x; ty = r.y; tw = r.width; th = r.height; tr = r.cornerRadius
        }
        ts = newScale
        to = newOpacity
        stiffness = k
        dampingRatio = z

        if YYMotion.reduce {
            x = tx; y = ty; width = tw; height = th; cornerRadius = tr; scale = ts; opacity = to
            vx = 0; vy = 0; vw = 0; vh = 0; vr = 0; vs = 0; vo = 0
            if !isOpen { isMounted = false }
            needsAnimation = false
            return
        }
        kick()
    }

    private func kick() {
        needsAnimation = true
        wakeDisplayLink?()
    }

    /// Advances the sidebar spring physics by one display frame. Returns `true` while further frames are needed.
    @discardableResult
    func tick(timestamp: CFTimeInterval) -> Bool {
        let dt: CGFloat
        if lastTickTime > 0 {
            dt = CGFloat(min(0.048, max(0.001, timestamp - lastTickTime)))
        } else {
            dt = 1.0 / 60.0
        }
        lastTickTime = timestamp

        let c = 2 * dampingRatio * sqrt(stiffness)
        let steps = max(1, Int(ceil(dt * 240)))
        let h = dt / CGFloat(steps)

        var moving = false
        func integrate(_ s: inout CGFloat, _ v: inout CGFloat, target t: CGFloat, tol: CGFloat) {
            for _ in 0 ..< steps {
                let a = -stiffness * (s - t) - c * v
                v += a * h
                s += v * h
            }
            if abs(s - t) < tol && abs(v) < tol * 4 {
                s = t
                v = 0
            } else {
                moving = true
            }
        }

        if !isResizing {
            integrate(&x, &vx, target: tx, tol: 0.08)
            integrate(&y, &vy, target: ty, tol: 0.08)
            integrate(&width, &vw, target: tw, tol: 0.08)
            integrate(&height, &vh, target: th, tol: 0.08)
            integrate(&cornerRadius, &vr, target: tr, tol: 0.08)
        }
        integrate(&scale, &vs, target: ts, tol: 0.0008)
        integrate(&opacity, &vo, target: to, tol: 0.001)

        if !moving {
            lastTickTime = 0
            needsAnimation = false
            if !isOpen {
                isMounted = false
            }
        }
        return moving
    }

    private func persist() {
        let d = defaults
        d.set(mode.rawValue, forKey: Keys.mode)
        d.set(Double(floatWidth.rounded()), forKey: Keys.floatW)
        d.set(Double(floatHeight.rounded()), forKey: Keys.floatH)
        if let fx = floatX { d.set(Double(fx.rounded()), forKey: Keys.floatX) }
        if let fy = floatY { d.set(Double(fy.rounded()), forKey: Keys.floatY) }
        if let sx = screenX { d.set(Double(sx.rounded()), forKey: Keys.screenX) }
        if let sy = screenY { d.set(Double(sy.rounded()), forKey: Keys.screenY) }
        d.set(Double(sidebarWidth.rounded()), forKey: Keys.sidebarW)
    }
}

// MARK: - MacCompanionDeck (Reader Host + Detached OS Floating Window Bridge)

/// Coordinates 书伴 between docked `.sidebar` mode inside `MacReaderView` and detached `.floating` mode
/// hosted in its own OS `NSPanel` so it can move freely outside the reader window and across displays.
struct MacCompanionDeck<Content: View>: View {
    @Bindable var layout: CompanionPanelLayout
    var model: ReaderModel? = nil
    let paper: YYPaper
    let tint: YYTint
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var scheme
    @AppStorage(LiquidGlass.key) private var liquidChosen = false
    @AppStorage(EInk.key) private var eink = false

    private var flatMode: Bool { eink || paper.isEink }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Invisible frame-synced display link anchor for docked sidebar spring transitions.
            CompanionDisplayLinkAnchor(layout: layout)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)

            // Detached OS floating NSPanel lifecycle & frame bridge.
            CompanionFloatingWindowHost(
                layout: layout,
                model: model,
                paper: paper,
                tint: tint,
                flatMode: flatMode,
                onClose: onClose,
                content: content
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)

            // Interaction shield during live sidebar resize so WKWebView underneath never steals cursor.
            if layout.mode == .sidebar && (layout.isDragging || layout.isResizing) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
            }

            // Right-edge dashed dock ghost preview inside the reader window while dragging floating window near right edge.
            if layout.dockArmed {
                let ghost = layout.dockGhostRect
                RoundedRectangle(cornerRadius: ghost.cornerRadius, style: .continuous)
                    .fill(tint.accent.opacity(scheme == .dark ? 0.11 : 0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: ghost.cornerRadius, style: .continuous)
                            .strokeBorder(
                                tint.accent.opacity(0.55),
                                style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                            )
                    )
                    .frame(width: ghost.width, height: ghost.height)
                    .offset(x: ghost.x, y: ghost.y)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            if layout.isSidebarMounted {
                let shape = RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous)
                ZStack {
                    sidebarSurface(shape: shape) {
                        content()
                    }
                    CompanionResizeOverlay(layout: layout, tint: tint)

                    if layout.isResizing {
                        CompanionSizeBadge(width: layout.width, height: layout.height)
                    }
                }
                .frame(width: max(1, layout.width), height: max(1, layout.height))
                .scaleEffect(layout.scale, anchor: .top)
                .opacity(Double(CompanionGeometry.clamp(layout.opacity, 0, 1)))
                .offset(x: layout.x, y: layout.y)
                .allowsHitTesting(layout.isOpen)
                .animation(YYMotion.quick, value: layout.isResizing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(YYMotion.quick, value: layout.dockArmed)
    }

    @ViewBuilder
    private func sidebarSurface<Inner: View>(shape: RoundedRectangle, @ViewBuilder inner: () -> Inner) -> some View {
        let base = inner()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(shape)
            .environment(\.yyButtonOnPaper, false)

        if flatMode {
            base
                .background(YYColor.card, in: shape)
                .overlay(shape.strokeBorder(YYColor.line, lineWidth: 0.75))
        } else if liquidChosen, #available(macOS 26, *) {
            base
                .glassEffect(.regular.tint(YYColor.card.opacity(0.80)), in: shape)
                .shadow(
                    color: .black.opacity(scheme == .dark ? 0.34 : 0.14),
                    radius: 20,
                    y: 10
                )
        } else {
            let fillOpacity: Double = scheme == .dark ? 0.94 : 0.96
            let ringColor: Color = scheme == .dark ? Color.white.opacity(0.10) : Color(yy: YYRGBA(60, 45, 30, 0.13))
            base
                .background {
                    shape
                        .fill(YYColor.card.opacity(fillOpacity))
                        .background(.regularMaterial, in: shape)
                }
                .overlay(
                    shape.strokeBorder(ringColor, lineWidth: 0.5)
                )
                .compositingGroup()
                .shadow(
                    color: scheme == .dark ? .black.opacity(0.46) : Color(yy: YYRGBA(60, 40, 20, 0.18)),
                    radius: 22,
                    y: 10
                )
                .shadow(
                    color: scheme == .dark ? .black.opacity(0.32) : Color(yy: YYRGBA(60, 40, 20, 0.08)),
                    radius: 4,
                    y: 1
                )
        }
    }
}

private struct CompanionSizeBadge: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Text("\(Int(width.rounded())) × \(Int(height.rounded()))")
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(YYColor.card)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(YYColor.t1.opacity(0.86), in: .rect(cornerRadius: 6))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(10)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

// MARK: - Detached OS Floating NSPanel & SwiftUI Host

fileprivate final class CompanionFloatingPanel: NSPanel {
    var onRequestClose: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func tidyChrome() {
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isMovable = false
        isMovableByWindowBackground = false
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        standardWindowButton(.closeButton)?.superview?.isHidden = true
    }

    override func performClose(_ sender: Any?) {
        onRequestClose?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "j" || chars == "w" {
                onRequestClose?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Plain `NSView` wrapper around `NSHostingView` so `CompanionFloatingPanel.contentView` is never
/// directly an `NSHostingView` (which otherwise triggers `NSHostingView.windowDidLayout()` ->
/// `updateAnimatedWindowSize(_:)` +32pt/frame feedback growth with `.titled` + `.fullSizeContentView`).
fileprivate final class CompanionPanelContainerView: NSView {
    override func layout() {
        super.layout()
        for subview in subviews where subview.frame != bounds {
            subview.frame = bounds
        }
    }
}

private struct CompanionFloatingWindowRoot<Content: View>: View {
    @Bindable var layout: CompanionPanelLayout
    let model: ReaderModel?
    let paper: YYPaper
    let tint: YYTint
    let flatMode: Bool
    let content: Content

    var body: some View {
        let isDark = paper.isDark
        let ringColor: Color = flatMode
            ? YYColor.line
            : (isDark ? Color.white.opacity(0.11) : Color(yy: YYRGBA(60, 45, 30, 0.14)))

        ZStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.yyButtonOnPaper, false)
                .background {
                    if flatMode {
                        YYColor.card
                    } else {
                        ZStack {
                            Rectangle().fill(.regularMaterial)
                            YYColor.card.opacity(isDark ? 0.90 : 0.93)
                        }
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: CompanionGeometry.floatRadius, style: .continuous)
                        .strokeBorder(ringColor, lineWidth: flatMode ? 0.75 : 0.5)
                        .allowsHitTesting(false)
                }

            CompanionResizeOverlay(layout: layout, tint: tint)

            if layout.isResizing {
                CompanionSizeBadge(width: layout.width, height: layout.height)
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(isDark ? .dark : .light)
        .tint(tint.accent)
        .focusedSceneValue(\.reader, model)
        .animation(YYMotion.quick, value: layout.isResizing)
    }
}

private struct CompanionFloatingWindowHost<Content: View>: NSViewRepresentable {
    let layout: CompanionPanelLayout
    let model: ReaderModel?
    let paper: YYPaper
    let tint: YYTint
    let flatMode: Bool
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        let coordinator = context.coordinator
        view.onWindowChanged = { [weak coordinator] win in
            coordinator?.attachReaderWindow(win)
        }
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        let _ = layout.isOpen
        let _ = layout.mode
        let _ = layout.floatingFrameRevision
        context.coordinator.update(
            layout: layout,
            model: model,
            paper: paper,
            tint: tint,
            flatMode: flatMode,
            onClose: onClose,
            content: content(),
            anchorWindow: nsView.window
        )
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: Coordinator) {
        nsView.onWindowChanged = nil
        coordinator.tearDown()
    }

    final class AnchorView: NSView {
        var onWindowChanged: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        private var panel: CompanionFloatingPanel?
        private var hosting: NSHostingView<AnyView>?
        private weak var readerWindow: NSWindow?
        private weak var layout: CompanionPanelLayout?
        private var onClose: (() -> Void)?
        private var readerObservers: [NSObjectProtocol] = []
        private var panelObservers: [NSObjectProtocol] = []
        private var appObservers: [NSObjectProtocol] = []
        private var lastAppliedRevision: Int = -1
        private var wasShowing: Bool = false
        private weak var lastRootModel: ReaderModel?
        private var lastRootPaper: YYPaper?
        private var lastRootTintID: String?
        private var lastRootFlatMode: Bool?

        func attachReaderWindow(_ window: NSWindow?) {
            if readerWindow !== window {
                removeReaderObservers()
                readerWindow = window
                layout?.readerWindow = window
                if let window {
                    installReaderObservers(for: window)
                }
            }
            syncVisibilityAndOrdering()
        }

        func update<C: View>(
            layout: CompanionPanelLayout,
            model: ReaderModel?,
            paper: YYPaper,
            tint: YYTint,
            flatMode: Bool,
            onClose: @escaping () -> Void,
            content: C,
            anchorWindow: NSWindow?
        ) {
            self.layout = layout
            self.onClose = onClose
            if anchorWindow !== readerWindow {
                attachReaderWindow(anchorWindow)
            } else {
                layout.readerWindow = readerWindow
            }

            let shouldShow = layout.isFloatingWindowActive && readerWindow != nil && !(readerWindow?.isMiniaturized ?? false)
            if shouldShow {
                let p = ensurePanel()
                p.onRequestClose = onClose
                let appearanceName: NSAppearance.Name = paper.isDark ? .darkAqua : .aqua
                if p.appearance?.name != appearanceName {
                    p.appearance = NSAppearance(named: appearanceName)
                }
                p.tidyChrome()

                let needsRootUpdate = !wasShowing
                    || lastRootModel !== model
                    || lastRootPaper != paper
                    || lastRootTintID != tint.id
                    || lastRootFlatMode != flatMode
                if needsRootUpdate {
                    lastRootModel = model
                    lastRootPaper = paper
                    lastRootTintID = tint.id
                    lastRootFlatMode = flatMode
                    hosting?.rootView = AnyView(
                        CompanionFloatingWindowRoot(
                            layout: layout,
                            model: model,
                            paper: paper,
                            tint: tint,
                            flatMode: flatMode,
                            content: content
                        )
                    )
                }

                var appliedFrame: CGRect?
                if !wasShowing || lastAppliedRevision != layout.floatingFrameRevision {
                    lastAppliedRevision = layout.floatingFrameRevision
                    if !layout.isDragging && !layout.isResizing {
                        let targetFrame = layout.resolvedFloatingScreenFrame()
                        appliedFrame = targetFrame
                        p.setFrame(targetFrame, display: true)
                    }
                }
                if !p.isVisible {
                    syncFloatingLevel()
                    if !wasShowing {
                        p.makeKeyAndOrderFront(nil)
                        if let appliedFrame, p.frame != appliedFrame {
                            p.setFrame(appliedFrame, display: true)
                        }
                    } else {
                        p.orderFront(nil)
                    }
                } else {
                    syncFloatingLevel()
                }
                wasShowing = true
            } else {
                if let p = panel, p.isVisible {
                    p.orderOut(nil)
                }
                wasShowing = false
            }
        }

        private func ensurePanel() -> CompanionFloatingPanel {
            if let panel { return panel }
            let initialFrame = layout?.resolvedFloatingScreenFrame()
                ?? CGRect(x: 240, y: 180, width: CompanionGeometry.defaultFloatWidth, height: CompanionGeometry.defaultFloatHeight)
            let p = CompanionFloatingPanel(
                contentRect: initialFrame,
                styleMask: [.titled, .fullSizeContentView, .resizable],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = .floating
            p.hidesOnDeactivate = true
            p.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.minSize = NSSize(width: CompanionGeometry.minFloatWidth, height: CompanionGeometry.minFloatHeight)
            p.isReleasedWhenClosed = false
            p.tidyChrome()

            let container = CompanionPanelContainerView(frame: NSRect(origin: .zero, size: initialFrame.size))
            container.autoresizingMask = [.width, .height]

            let host = NSHostingView(rootView: AnyView(EmptyView()))
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.translatesAutoresizingMaskIntoConstraints = true
            host.autoresizingMask = [.width, .height]
            host.frame = container.bounds
            container.addSubview(host)
            p.contentView = container

            self.panel = p
            self.hosting = host
            self.layout?.floatingPanel = p
            installPanelObservers(for: p)
            installAppKeyObservers()
            return p
        }

        private func syncVisibilityAndOrdering() {
            guard let layout else { return }
            guard layout.isFloatingWindowActive, let rWin = readerWindow, rWin.isVisible, !rWin.isMiniaturized else {
                if let p = panel, p.isVisible {
                    p.orderOut(nil)
                }
                return
            }
            if let p = panel, !p.isVisible {
                syncFloatingLevel()
                p.orderFront(nil)
            }
        }

        /// Keeps 书伴 floating cleanly above its reader window when the reader (or 书伴 itself / its popovers)
        /// is active, while stepping down to `.normal` level when another app window (e.g. 设置 or 书架) is key
        /// so Settings or Shelf windows are never covered by a background book's floating 书伴.
        private func syncFloatingLevel() {
            guard let p = panel else { return }
            guard let keyWin = NSApp.keyWindow else { return }
            let belongsToReaderContext = (keyWin === readerWindow)
                || (keyWin === p)
                || (keyWin.parent === p)
                || (keyWin.sheetParent === readerWindow)
            let desired: NSWindow.Level = belongsToReaderContext ? .floating : .normal
            if p.level != desired {
                p.level = desired
            }
        }

        private func installReaderObservers(for window: NSWindow) {
            let nc = NotificationCenter.default
            readerObservers = [
                nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.panel?.orderOut(nil)
                    }
                },
                nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.syncVisibilityAndOrdering()
                    }
                },
                nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.tearDown()
                    }
                },
            ]
        }

        private func installPanelObservers(for p: CompanionFloatingPanel) {
            let nc = NotificationCenter.default
            panelObservers = [
                nc.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: p, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let panel = self.panel else { return }
                        self.layout?.beginNativeWindowLiveResize(frame: panel.frame)
                    }
                },
                nc.addObserver(forName: NSWindow.didResizeNotification, object: p, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let panel = self.panel else { return }
                        panel.tidyChrome()
                        if panel.inLiveResize {
                            self.layout?.syncNativeWindowResize(frame: panel.frame)
                        }
                    }
                },
                nc.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: p, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let panel = self.panel else { return }
                        self.layout?.endNativeWindowLiveResize(frame: panel.frame)
                    }
                },
            ]
        }

        private func installAppKeyObservers() {
            guard appObservers.isEmpty else { return }
            let nc = NotificationCenter.default
            appObservers = [
                nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
                    let sender = note.object as? NSWindow
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.panel?.tidyChrome()
                        self.syncFloatingLevel()
                        if sender === self.readerWindow,
                           self.layout?.isFloatingWindowActive == true,
                           let p = self.panel, !p.isVisible,
                           self.readerWindow?.isMiniaturized == false {
                            p.orderFront(nil)
                        }
                    }
                },
            ]
        }

        private func removeReaderObservers() {
            for token in readerObservers { NotificationCenter.default.removeObserver(token) }
            readerObservers.removeAll()
        }

        func tearDown() {
            removeReaderObservers()
            for token in panelObservers { NotificationCenter.default.removeObserver(token) }
            panelObservers.removeAll()
            for token in appObservers { NotificationCenter.default.removeObserver(token) }
            appObservers.removeAll()

            if let p = panel {
                p.onRequestClose = nil
                p.orderOut(nil)
                p.close()
            }
            hosting = nil
            panel = nil
            layout?.floatingPanel = nil
            layout?.readerWindow = nil
        }
    }
}

// MARK: - Header Drag & Double-Click AppKit Layer

/// Transparent AppKit gesture overlay placed on the draggable portion of 书伴's header.
/// Uses a modal `trackEvents` loop in screen space so tearing off from Sidebar into the detached
/// OS floating window continues tracking 1:1 without dropping a single drag frame.
struct CompanionHeaderDragOverlay: NSViewRepresentable {
    let layout: CompanionPanelLayout
    var onDragStart: (() -> Void)? = nil

    func makeNSView(context: Context) -> DragSurfaceView {
        let view = DragSurfaceView()
        view.layout = layout
        view.onDragStart = onDragStart
        return view
    }

    func updateNSView(_ nsView: DragSurfaceView, context: Context) {
        nsView.layout = layout
        nsView.onDragStart = onDragStart
    }

    final class DragSurfaceView: NSView {
        var layout: CompanionPanelLayout?
        var onDragStart: (() -> Void)?
        private var tracking: NSTrackingArea?
        private var dragging = false

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func cursorUpdate(with event: NSEvent) {
            (dragging ? NSCursor.closedHand : NSCursor.openHand).set()
        }

        override func mouseEntered(with event: NSEvent) {
            if !dragging { NSCursor.openHand.set() }
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                layout?.toggleMode()
                return
            }
            guard let layout, let trackWindow = self.window else { return }
            let local = convert(event.locationInWindow, from: nil)
            let dragStartHook = onDragStart
            var notifiedStart = false
            dragging = true
            NSCursor.closedHand.push()
            layout.beginHeaderDrag(startScreen: NSEvent.mouseLocation, grabLocalInPanel: local)

            trackWindow.trackEvents(
                matching: [.leftMouseDragged, .leftMouseUp],
                timeout: NSEvent.foreverDuration,
                mode: .eventTracking
            ) { [weak self] dragEvent, stop in
                guard let dragEvent else { return }
                switch dragEvent.type {
                case .leftMouseDragged:
                    if !notifiedStart {
                        notifiedStart = true
                        dragStartHook?()
                    }
                    layout.updateHeaderDrag(currentScreen: NSEvent.mouseLocation)
                case .leftMouseUp:
                    self?.dragging = false
                    NSCursor.pop()
                    layout.endHeaderDrag()
                    stop.pointee = true
                default:
                    break
                }
            }
        }
    }
}

// MARK: - Resize Overlay (Sidebar Left-Edge + Floating Double-Click Reset & Inner Edge Drag)

private struct CompanionResizeOverlay: View {
    @Bindable var layout: CompanionPanelLayout
    let tint: YYTint
    @State private var hoverSidebarEdge = false

    private let edgeThickness: CGFloat = 6
    private let cornerSize: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack(alignment: .topLeading) {
                if layout.mode == .sidebar {
                    ZStack {
                        Capsule()
                            .fill(layout.isResizing ? tint.accent.opacity(0.75) : YYColor.t3.opacity(hoverSidebarEdge ? 0.42 : 0))
                            .frame(width: 3.5, height: layout.isResizing ? 44 : 36)
                            .animation(YYMotion.quick, value: hoverSidebarEdge)
                            .animation(YYMotion.quick, value: layout.isResizing)
                    }
                    .frame(width: 10, height: h)
                    .overlay {
                        CompanionResizeStrip(edge: .w, layout: layout, onHover: { hoverSidebarEdge = $0 })
                    }
                    .offset(x: -4, y: 0)
                } else {
                    // Inner edges & corners complement native NSPanel `.resizable` and support double-click size reset.
                    CompanionResizeStrip(edge: .n, layout: layout)
                        .frame(width: max(0, w - cornerSize * 2), height: edgeThickness)
                        .offset(x: cornerSize, y: 0)

                    CompanionResizeStrip(edge: .s, layout: layout)
                        .frame(width: max(0, w - cornerSize * 2), height: edgeThickness)
                        .offset(x: cornerSize, y: max(0, h - edgeThickness))

                    CompanionResizeStrip(edge: .w, layout: layout)
                        .frame(width: edgeThickness, height: max(0, h - cornerSize * 2))
                        .offset(x: 0, y: cornerSize)

                    CompanionResizeStrip(edge: .e, layout: layout)
                        .frame(width: edgeThickness, height: max(0, h - cornerSize * 2))
                        .offset(x: max(0, w - edgeThickness), y: cornerSize)

                    CompanionResizeStrip(edge: .nw, layout: layout)
                        .frame(width: cornerSize, height: cornerSize)
                        .offset(x: 0, y: 0)

                    CompanionResizeStrip(edge: .ne, layout: layout)
                        .frame(width: cornerSize, height: cornerSize)
                        .offset(x: max(0, w - cornerSize), y: 0)

                    CompanionResizeStrip(edge: .sw, layout: layout)
                        .frame(width: cornerSize, height: cornerSize)
                        .offset(x: 0, y: max(0, h - cornerSize))

                    CompanionResizeStrip(edge: .se, layout: layout)
                        .frame(width: cornerSize, height: cornerSize)
                        .offset(x: max(0, w - cornerSize), y: max(0, h - cornerSize))
                }
            }
        }
    }
}

private struct CompanionResizeStrip: NSViewRepresentable {
    let edge: CompanionResizeEdge
    let layout: CompanionPanelLayout
    var onHover: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> StripView {
        let v = StripView()
        v.edge = edge
        v.layout = layout
        v.onHover = onHover
        return v
    }

    func updateNSView(_ nsView: StripView, context: Context) {
        nsView.edge = edge
        nsView.layout = layout
        nsView.onHover = onHover
    }

    final class StripView: NSView {
        var edge: CompanionResizeEdge = .w
        var layout: CompanionPanelLayout?
        var onHover: ((Bool) -> Void)?

        private var tracking: NSTrackingArea?
        private var isDragging = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: edge.cursor)
        }

        override func cursorUpdate(with event: NSEvent) {
            edge.cursor.set()
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
            edge.cursor.set()
        }

        override func mouseExited(with event: NSEvent) {
            if !isDragging { onHover?(false) }
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                layout?.resetSizeForCurrentMode()
                return
            }
            guard let layout, let trackWindow = self.window else { return }
            isDragging = true
            let startScreen = NSEvent.mouseLocation
            let startRect = layout.beginResize()
            let resizeEdge = edge
            edge.cursor.push()

            trackWindow.trackEvents(
                matching: [.leftMouseDragged, .leftMouseUp],
                timeout: NSEvent.foreverDuration,
                mode: .eventTracking
            ) { [weak self] dragEvent, stop in
                guard let dragEvent else { return }
                switch dragEvent.type {
                case .leftMouseDragged:
                    let now = NSEvent.mouseLocation
                    let dx = now.x - startScreen.x
                    let dy = -(now.y - startScreen.y)
                    layout.updateResize(edge: resizeEdge, startRect: startRect, dx: dx, dy: dy)
                case .leftMouseUp:
                    self?.isDragging = false
                    NSCursor.pop()
                    layout.endResize()
                    if let self, let winPt = self.window?.mouseLocationOutsideOfEventStream {
                        let pt = self.convert(winPt, from: nil)
                        if !self.bounds.contains(pt) { self.onHover?(false) }
                    }
                    stop.pointee = true
                default:
                    break
                }
            }
        }
    }
}

// MARK: - CADisplayLink Host (Zero Idle CPU, ProMotion 120Hz Ready)

private struct CompanionDisplayLinkAnchor: NSViewRepresentable {
    let layout: CompanionPanelLayout

    func makeNSView(context: Context) -> LinkView {
        let view = LinkView()
        view.layout = layout
        return view
    }

    func updateNSView(_ nsView: LinkView, context: Context) {
        nsView.layout = layout
        nsView.bind()
    }

    final class LinkView: NSView {
        weak var layout: CompanionPanelLayout?
        private var displayLink: CADisplayLink?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                tearDown()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            setupIfNeeded()
            bind()
        }

        func bind() {
            layout?.bindDisplayLink { [weak self] in
                self?.wake()
            }
            if layout?.needsAnimation == true {
                wake()
            }
        }

        private func setupIfNeeded() {
            guard displayLink == nil else { return }
            let link = self.displayLink(target: self, selector: #selector(step(_:)))
            link.isPaused = true
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        private func wake() {
            setupIfNeeded()
            displayLink?.isPaused = false
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let layout else {
                link.isPaused = true
                return
            }
            let keepGoing = layout.tick(timestamp: link.targetTimestamp)
            if !keepGoing {
                link.isPaused = true
            }
        }

        private func tearDown() {
            displayLink?.invalidate()
            displayLink = nil
        }

        deinit {
            MainActor.assumeIsolated {
                displayLink?.invalidate()
            }
        }
    }
}
#endif
