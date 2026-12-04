#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Display mode for macOS 书伴: floating glass panel over the reader, or docked right-hand sidebar.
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

/// Pure geometry & rubber-band math for 书伴's floating/sidebar layout (unit-testable without views).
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
    static let defaultFloatHeight: CGFloat = 600
    static let minSidebarWidth: CGFloat = 320
    static let maxSidebarWidthCap: CGFloat = 680
    static let minReaderWidthWhenDocked: CGFloat = 360
    static let defaultSidebarWidth: CGFloat = 392
    static let dockArmDistance: CGFloat = 38
    static let floatRadius: CGFloat = 16
    static let sidebarRadius: CGFloat = 14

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
}

/// Display-link driven damped-spring physics controller for macOS 书伴:
/// handles interruptible floating ⇄ sidebar morphs, flick momentum, edge rubber-banding,
/// right-edge dock ghost preview, and 8-directional resizing.
@Observable
final class CompanionPanelLayout {
    private enum Keys {
        static let mode = "companion.panel.mode.v1"
        static let floatW = "companion.panel.floatW.v1"
        static let floatH = "companion.panel.floatH.v1"
        static let floatX = "companion.panel.floatX.v1"
        static let floatY = "companion.panel.floatY.v1"
        static let sidebarW = "companion.panel.sidebarW.v1"
    }

    private struct DragSample {
        let x: CGFloat
        let y: CGFloat
        let time: CFTimeInterval
    }

    private struct ActiveDrag {
        let startScreen: NSPoint
        let startPanelOrigin: CGPoint
        let startPanelSize: CGSize
        let grabLocal: CGPoint
        var grabRatioX: CGFloat
        var grabOffsetY: CGFloat
        var cursorContainer: CGPoint
        var live: Bool = false
        var samples: [DragSample] = []
    }

    // Persisted user preferences
    private(set) var mode: CompanionDisplayMode
    private(set) var floatWidth: CGFloat
    private(set) var floatHeight: CGFloat
    private(set) var floatX: CGFloat?
    private(set) var floatY: CGFloat?
    private(set) var sidebarWidth: CGFloat

    // Live animated geometry (SwiftUI container coordinates, top-left origin)
    private(set) var x: CGFloat = 0
    private(set) var y: CGFloat = 0
    private(set) var width: CGFloat = CompanionGeometry.defaultFloatWidth
    private(set) var height: CGFloat = CompanionGeometry.defaultFloatHeight
    private(set) var cornerRadius: CGFloat = CompanionGeometry.floatRadius
    private(set) var scale: CGFloat = 1
    private(set) var opacity: CGFloat = 0

    // Interaction state
    private(set) var isOpen: Bool = false
    private(set) var isMounted: Bool = false
    private(set) var isDragging: Bool = false
    private(set) var isResizing: Bool = false
    private(set) var dockArmed: Bool = false
    private(set) var containerSize: CGSize = CGSize(width: 1040, height: 720)

    // Spring targets & velocities (not observed by SwiftUI directly to avoid redundant diffs)
    @ObservationIgnored private var tx: CGFloat = 0
    @ObservationIgnored private var ty: CGFloat = 0
    @ObservationIgnored private var tw: CGFloat = CompanionGeometry.defaultFloatWidth
    @ObservationIgnored private var th: CGFloat = CompanionGeometry.defaultFloatHeight
    @ObservationIgnored private var tr: CGFloat = CompanionGeometry.floatRadius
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
        let sbw = defaults.double(forKey: Keys.sidebarW)
        self.sidebarWidth = sbw >= CompanionGeometry.minSidebarWidth ? CGFloat(sbw) : CompanionGeometry.defaultSidebarWidth
    }

    /// Trailing space reserved on the reader page when docked in sidebar mode.
    var dockedPageInset: CGFloat {
        guard isOpen, mode == .sidebar else { return 0 }
        let rect = CompanionGeometry.sidebarRect(sidebarWidth: sidebarWidth, container: containerSize)
        return rect.width + CompanionGeometry.sidebarTrailing + CompanionGeometry.sidebarGutter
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
            let r = rect(for: mode)
            snapGeometry(to: r)
            if isOpen {
                // Begin fresh open animation from slightly scaled-down/offset state.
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
        guard changed, !isDragging, !isResizing else { return }
        let r = rect(for: mode)
        snapGeometry(to: r)
    }

    func setOpen(_ open: Bool) {
        guard open != isOpen || (open && !isMounted) else { return }
        isOpen = open
        if open {
            let wasMounted = isMounted
            isMounted = true
            guard hasLaidOut else { return }
            let r = rect(for: mode)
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
            if YYMotion.reduce || !isMounted {
                opacity = 0
                scale = 0.94
                to = 0
                ts = 0.94
                isMounted = false
                needsAnimation = false
                return
            }
            animateTo(rect: nil, scale: 0.94, opacity: 0, stiffness: 440, dampingRatio: 1.0)
        }
    }

    func setMode(_ newMode: CompanionDisplayMode, animated: Bool = true) {
        mode = newMode
        persist()
        let r = rect(for: newMode)
        if !animated || YYMotion.reduce {
            snapGeometry(to: r)
            scale = 1
            ts = 1
            vs = 0
            return
        }
        animateTo(
            rect: r,
            scale: 1,
            opacity: isOpen ? 1 : 0,
            stiffness: newMode == .floating ? 340 : 300,
            dampingRatio: 0.84
        )
    }

    func toggleMode() {
        setMode(mode == .sidebar ? .floating : .sidebar)
    }

    // MARK: - Header Drag (Move / Undock / Dock / Flick)

    func beginHeaderDrag(startScreen: NSPoint, grabLocalInPanel: CGPoint) {
        let startOrigin = CGPoint(x: x, y: y)
        let startSize = CGSize(width: width, height: height)
        let ratioX = CompanionGeometry.clamp(grabLocalInPanel.x / max(1, startSize.width), 0.05, 0.95)
        let cursor = CGPoint(x: startOrigin.x + grabLocalInPanel.x, y: startOrigin.y + grabLocalInPanel.y)
        drag = ActiveDrag(
            startScreen: startScreen,
            startPanelOrigin: startOrigin,
            startPanelSize: startSize,
            grabLocal: grabLocalInPanel,
            grabRatioX: ratioX,
            grabOffsetY: max(4, min(48, grabLocalInPanel.y)),
            cursorContainer: cursor,
            live: false,
            samples: [DragSample(x: cursor.x, y: cursor.y, time: CACurrentMediaTime())]
        )
    }

    func updateHeaderDrag(currentScreen: NSPoint) {
        guard var d = drag else { return }
        let dx = currentScreen.x - d.startScreen.x
        let dy = -(currentScreen.y - d.startScreen.y)
        let cursor = CGPoint(
            x: d.startPanelOrigin.x + d.grabLocal.x + dx,
            y: d.startPanelOrigin.y + d.grabLocal.y + dy
        )
        d.cursorContainer = cursor
        let now = CACurrentMediaTime()
        d.samples.append(DragSample(x: cursor.x, y: cursor.y, time: now))
        while d.samples.count > 2, now - d.samples[0].time > 0.09 {
            d.samples.removeFirst()
        }

        if !d.live {
            if hypot(dx, dy) < 4 {
                drag = d
                return
            }
            d.live = true
            isDragging = true
            if mode != .floating {
                // Undock from sidebar: morph to floating size anchored under the pointer.
                mode = .floating
                persist()
                let f = rect(for: .floating)
                stiffness = 320
                dampingRatio = 0.82
                tw = f.width
                th = f.height
                tr = f.cornerRadius
                d.grabRatioX = CompanionGeometry.clamp(d.grabRatioX, 0.15, 0.85)
            }
            ts = YYMotion.reduce ? 1 : 1.012
            stiffness = max(stiffness, 320)
        }

        drag = d

        // Direct 1:1 follow with soft rubber-banding near edges.
        applyDragPosition(d)

        let armed = cursor.x > containerSize.width - CompanionGeometry.dockArmDistance
        if armed != dockArmed {
            dockArmed = armed
        }
        kick()
    }

    func endHeaderDrag() {
        guard let d = drag else { return }
        drag = nil
        let wasLive = d.live
        let shouldDock = dockArmed
        isDragging = false
        dockArmed = false
        guard wasLive else { return }

        var releaseVX: CGFloat = 0
        var releaseVY: CGFloat = 0
        if let first = d.samples.first, let last = d.samples.last, last.time > first.time {
            let pause = CACurrentMediaTime() - last.time
            if pause <= 0.08 {
                let dt = CGFloat(last.time - first.time)
                releaseVX = CompanionGeometry.clamp((last.x - first.x) / dt, -2600, 2600)
                releaseVY = CompanionGeometry.clamp((last.y - first.y) / dt, -2600, 2600)
            }
        }

        ts = 1
        if shouldDock {
            vx = releaseVX * 0.4
            vy = releaseVY * 0.4
            setMode(.sidebar)
            return
        }

        let minX = CompanionGeometry.margin
        let maxX = max(minX, containerSize.width - tw - CompanionGeometry.margin)
        let minY = CompanionGeometry.topInset + CompanionGeometry.margin
        let maxY = max(minY, containerSize.height - th - CompanionGeometry.margin)
        let targetX = CompanionGeometry.clamp(x + releaseVX * 0.18, minX, maxX)
        let targetY = CompanionGeometry.clamp(y + releaseVY * 0.18, minY, maxY)
        floatX = targetX
        floatY = targetY
        persist()

        if YYMotion.reduce {
            x = targetX
            y = targetY
            tx = targetX
            ty = targetY
            scale = 1
            vx = 0
            vy = 0
            vs = 0
            return
        }

        vx = releaseVX
        vy = releaseVY
        tx = targetX
        ty = targetY
        stiffness = 190
        dampingRatio = 1.0
        kick()
    }

    private func applyDragPosition(_ d: ActiveDrag) {
        let rawX = d.cursorContainer.x - d.grabRatioX * width
        let rawY = d.cursorContainer.y - d.grabOffsetY
        let minX = CompanionGeometry.margin
        let maxX = max(minX, containerSize.width - width - CompanionGeometry.margin)
        let minY = CompanionGeometry.topInset + CompanionGeometry.margin
        let maxY = max(minY, containerSize.height - height - CompanionGeometry.margin)
        x = CompanionGeometry.rubberBand(rawX, min: minX, max: maxX)
        y = CompanionGeometry.rubberBand(rawY, min: minY, max: maxY)
        tx = x
        ty = y
        vx = 0
        vy = 0
    }

    // MARK: - Resizing (8 Directions in Floating, Left Edge in Sidebar)

    func beginResize() -> CGRect {
        isResizing = true
        return CGRect(x: x, y: y, width: width, height: height)
    }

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
            let resized = CompanionGeometry.resizedFloatingRect(
                edge: edge,
                start: startRect,
                dx: dx,
                dy: dy,
                container: containerSize
            )
            floatX = resized.minX
            floatY = resized.minY
            floatWidth = resized.width
            floatHeight = resized.height
            x = resized.minX
            y = resized.minY
            width = resized.width
            height = resized.height
            tx = resized.minX
            ty = resized.minY
            tw = resized.width
            th = resized.height
            vx = 0
            vy = 0
            vw = 0
            vh = 0
        }
    }

    func endResize() {
        guard isResizing else { return }
        isResizing = false
        persist()
    }

    func resetSizeForCurrentMode() {
        switch mode {
        case .floating:
            floatWidth = CompanionGeometry.defaultFloatWidth
            floatHeight = CompanionGeometry.defaultFloatHeight
            persist()
            let r = rect(for: .floating)
            animateTo(rect: r, scale: 1, opacity: opacity, stiffness: 300, dampingRatio: 0.84)
        case .sidebar:
            sidebarWidth = CompanionGeometry.defaultSidebarWidth
            persist()
            let r = rect(for: .sidebar)
            animateTo(rect: r, scale: 1, opacity: opacity, stiffness: 300, dampingRatio: 0.84)
        }
    }

    // MARK: - Spring Integration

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

    /// Advances the spring physics by one display frame. Returns `true` while further frames are needed.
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
            if !(drag?.live ?? false) {
                integrate(&x, &vx, target: tx, tol: 0.08)
                integrate(&y, &vy, target: ty, tol: 0.08)
            }
            integrate(&width, &vw, target: tw, tol: 0.08)
            integrate(&height, &vh, target: th, tol: 0.08)
            integrate(&cornerRadius, &vr, target: tr, tol: 0.08)
        }
        integrate(&scale, &vs, target: ts, tol: 0.0008)
        integrate(&opacity, &vo, target: to, tol: 0.001)

        if let d = drag, d.live {
            applyDragPosition(d)
            moving = true
        }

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
        d.set(Double(sidebarWidth.rounded()), forKey: Keys.sidebarW)
    }
}

// MARK: - MacCompanionDeck (Overlay Host in MacReaderView)

/// Hosts the single persistent `CompanionPanel` instance across `.floating` and `.sidebar` modes,
/// rendering the dock ghost preview, layered glass/paper elevation, 8-directional resize strips,
/// and live `W × H` resize badge.
struct MacCompanionDeck<Content: View>: View {
    @Bindable var layout: CompanionPanelLayout
    let paper: YYPaper
    let tint: YYTint
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var scheme
    @AppStorage(LiquidGlass.key) private var liquidChosen = false
    @AppStorage(EInk.key) private var eink = false

    private var flatMode: Bool { eink || paper.isEink }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Invisible frame-synced display link anchor (paused whenever idle).
            CompanionDisplayLinkAnchor(layout: layout)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)

            // Interaction shield during live drag/resize so the WKWebView underneath never steals cursor or selection.
            if layout.isDragging || layout.isResizing {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
            }

            // Right-edge dashed dock ghost preview while dragging floating panel near the right margin.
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

            if layout.isMounted {
                let shape = RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous)
                ZStack {
                    panelSurface(shape: shape) {
                        content()
                    }
                    CompanionResizeOverlay(layout: layout, tint: tint)

                    if layout.isResizing {
                        Text("\(Int(layout.width.rounded())) × \(Int(layout.height.rounded()))")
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
    private func panelSurface<Inner: View>(shape: RoundedRectangle, @ViewBuilder inner: () -> Inner) -> some View {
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
                .glassEffect(.regular.tint(YYColor.card.opacity(layout.mode == .floating ? 0.72 : 0.80)), in: shape)
                .shadow(
                    color: .black.opacity(layout.isDragging ? (scheme == .dark ? 0.50 : 0.24) : (scheme == .dark ? 0.34 : 0.14)),
                    radius: layout.isDragging ? 32 : 20,
                    y: layout.isDragging ? 18 : 10
                )
        } else {
            let fillOpacity: Double = layout.mode == .floating ? (scheme == .dark ? 0.90 : 0.92) : (scheme == .dark ? 0.94 : 0.96)
            let ringColor: Color = scheme == .dark ? Color.white.opacity(layout.isDragging ? 0.13 : 0.10) : Color(yy: YYRGBA(60, 45, 30, layout.isDragging ? 0.18 : 0.13))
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
                    color: scheme == .dark
                        ? .black.opacity(layout.isDragging ? 0.62 : 0.46)
                        : Color(yy: YYRGBA(60, 40, 20, layout.isDragging ? 0.26 : 0.18)),
                    radius: layout.isDragging ? 34 : 22,
                    y: layout.isDragging ? 18 : 10
                )
                .shadow(
                    color: scheme == .dark
                        ? .black.opacity(0.32)
                        : Color(yy: YYRGBA(60, 40, 20, 0.08)),
                    radius: 4,
                    y: 1
                )
                .animation(YYMotion.quick, value: layout.isDragging)
        }
    }
}

// MARK: - Header Drag & Double-Click AppKit Layer

/// Transparent AppKit gesture overlay placed on the draggable portion of 书伴's header.
/// Tracks screen-space coordinates directly so panel movement never oscillates with its own frame.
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
        private var notifiedStart = false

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
            let local = convert(event.locationInWindow, from: nil)
            dragging = true
            notifiedStart = false
            NSCursor.closedHand.push()
            layout?.beginHeaderDrag(startScreen: NSEvent.mouseLocation, grabLocalInPanel: local)
        }

        override func mouseDragged(with event: NSEvent) {
            guard dragging else { return }
            if !notifiedStart {
                notifiedStart = true
                onDragStart?()
            }
            layout?.updateHeaderDrag(currentScreen: NSEvent.mouseLocation)
        }

        override func mouseUp(with event: NSEvent) {
            guard dragging else { return }
            dragging = false
            notifiedStart = false
            NSCursor.pop()
            layout?.endHeaderDrag()
        }
    }
}

// MARK: - 8-Directional Resize Overlay

private struct CompanionResizeOverlay: View {
    @Bindable var layout: CompanionPanelLayout
    let tint: YYTint
    @State private var hoverSidebarEdge = false

    private let edgeThickness: CGFloat = 8
    private let cornerSize: CGFloat = 16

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
                    // Edges
                    CompanionResizeStrip(edge: .n, layout: layout)
                        .frame(width: max(0, w - cornerSize * 2), height: edgeThickness)
                        .offset(x: cornerSize, y: -edgeThickness / 2)

                    CompanionResizeStrip(edge: .s, layout: layout)
                        .frame(width: max(0, w - cornerSize * 2), height: edgeThickness)
                        .offset(x: cornerSize, y: h - edgeThickness / 2)

                    CompanionResizeStrip(edge: .w, layout: layout)
                        .frame(width: edgeThickness, height: max(0, h - cornerSize * 2))
                        .offset(x: -edgeThickness / 2, y: cornerSize)

                    CompanionResizeStrip(edge: .e, layout: layout)
                        .frame(width: edgeThickness, height: max(0, h - cornerSize * 2))
                        .offset(x: w - edgeThickness / 2, y: cornerSize)

                    // Corners
                    CompanionResizeStrip(edge: .nw, layout: layout)
                        .frame(width: cornerSize, height: cornerSize)
                        .offset(x: -4, y: -4)

                    CompanionResizeStrip(edge: .ne, layout: layout)
                        .frame(width: cornerSize, height: cornerSize)
                        .offset(x: w - cornerSize + 4, y: -4)

                    CompanionResizeStrip(edge: .sw, layout: layout)
                        .frame(width: cornerSize, height: cornerSize)
                        .offset(x: -4, y: h - cornerSize + 4)

                    CompanionResizeStrip(edge: .se, layout: layout)
                        .frame(width: cornerSize, height: cornerSize)
                        .offset(x: w - cornerSize + 4, y: h - cornerSize + 4)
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
        private var startScreen: NSPoint = .zero
        private var startRect: CGRect = .zero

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
            guard let layout else { return }
            isDragging = true
            startScreen = NSEvent.mouseLocation
            startRect = layout.beginResize()
            edge.cursor.push()
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDragging, let layout else { return }
            let now = NSEvent.mouseLocation
            let dx = now.x - startScreen.x
            let dy = -(now.y - startScreen.y)
            layout.updateResize(edge: edge, startRect: startRect, dx: dx, dy: dy)
        }

        override func mouseUp(with event: NSEvent) {
            guard isDragging else { return }
            isDragging = false
            NSCursor.pop()
            layout?.endResize()
            if let winPt = window?.mouseLocationOutsideOfEventStream {
                let pt = convert(winPt, from: nil)
                if !bounds.contains(pt) { onHover?(false) }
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
