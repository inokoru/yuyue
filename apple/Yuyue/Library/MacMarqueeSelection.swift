#if os(macOS)
import AppKit
import SwiftUI

enum MarqueeSelectionMode: Sendable {
    case replace
    case add
    case toggle
}

enum MarqueeMath {
    static let dragThreshold: CGFloat = 5
    static let autoScrollEdge: CGFloat = 36
    static let autoScrollMaxStep: CGFloat = 18

    static func mode(for flags: NSEvent.ModifierFlags) -> MarqueeSelectionMode {
        if flags.contains(.command) { return .toggle }
        if flags.contains(.shift) { return .add }
        return .replace
    }

    static func exceededThreshold(from start: CGPoint, to current: CGPoint, threshold: CGFloat = dragThreshold) -> Bool {
        let dx = current.x - start.x
        let dy = current.y - start.y
        return (dx * dx) + (dy * dy) >= (threshold * threshold)
    }

    static func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        let left = min(a.x, b.x)
        let top = min(a.y, b.y)
        let right = max(a.x, b.x)
        let bottom = max(a.y, b.y)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    static func intersects(marquee: CGRect, item: CGRect) -> Bool {
        guard item.width > 0, item.height > 0 else { return false }
        let overlapX = marquee.width > 0
            ? (item.minX < marquee.maxX && item.maxX > marquee.minX)
            : (item.minX <= marquee.minX && item.maxX >= marquee.minX)
        let overlapY = marquee.height > 0
            ? (item.minY < marquee.maxY && item.maxY > marquee.minY)
            : (item.minY <= marquee.minY && item.maxY >= marquee.minY)
        return overlapX && overlapY
    }

    static func selection(
        initial: Set<String>,
        items: [String: CGRect],
        marquee: CGRect,
        mode: MarqueeSelectionMode
    ) -> Set<String> {
        var hits: Set<String> = []
        for (id, rect) in items where intersects(marquee: marquee, item: rect) {
            hits.insert(id)
        }
        switch mode {
        case .replace:
            return hits
        case .add:
            return initial.union(hits)
        case .toggle:
            return initial.symmetricDifference(hits)
        }
    }

    static func autoScrollDelta(
        pointerY: CGFloat,
        viewportHeight: CGFloat,
        edgeMargin: CGFloat = autoScrollEdge,
        maxStep: CGFloat = autoScrollMaxStep
    ) -> CGFloat {
        guard viewportHeight > 0, edgeMargin > 0, maxStep > 0 else { return 0 }
        let effectiveMargin = min(edgeMargin, viewportHeight * 0.35)
        guard effectiveMargin > 0 else { return 0 }

        let minStep: CGFloat = 2
        let span = max(0, maxStep - minStep)

        if pointerY < effectiveMargin {
            let dist = effectiveMargin - pointerY
            let ratio = min(max(dist / effectiveMargin, 0), 2.5)
            return -(minStep + ratio * span)
        }

        let bottomStart = viewportHeight - effectiveMargin
        if pointerY > bottomStart {
            let dist = pointerY - bottomStart
            let ratio = min(max(dist / effectiveMargin, 0), 2.5)
            return minStep + ratio * span
        }

        return 0
    }

    static func rangeSelection(ordered: [String], anchor: String?, target: String) -> [String] {
        guard let anchor,
              let a = ordered.firstIndex(of: anchor),
              let b = ordered.firstIndex(of: target) else {
            return [target]
        }
        let lo = min(a, b)
        let hi = max(a, b)
        return Array(ordered[lo...hi])
    }
}

/// Shared state for a single macOS marquee-selectable scroll surface.
/// Geometry registries are `@ObservationIgnored` so normal scrolling never triggers SwiftUI re-renders.
@Observable
final class MacMarqueeController {
    var selectionRect: CGRect?

    @ObservationIgnored let coordinateSpaceName = "yy-marquee-\(UUID().uuidString)"
    @ObservationIgnored var itemFrames: [String: CGRect] = [:]
    @ObservationIgnored var excludedFrames: [String: CGRect] = [:]
    @ObservationIgnored var excludedViewportFrames: [String: CGRect] = [:]
    @ObservationIgnored var viewportFrameGlobal: CGRect = .zero
    @ObservationIgnored var contentOriginGlobal: CGPoint = .zero
    @ObservationIgnored var contentSize: CGSize = .zero
    @ObservationIgnored weak var scrollView: NSScrollView?
    @ObservationIgnored var isEnabled: Bool = true
    @ObservationIgnored var onContentScrolled: (() -> Void)?

    func updateItem(id: String, frame: CGRect) {
        if frame.width > 0, frame.height > 0 {
            itemFrames[id] = frame
        } else {
            itemFrames.removeValue(forKey: id)
        }
    }

    func removeItem(id: String) {
        itemFrames.removeValue(forKey: id)
    }

    func updateExcluded(id: String, frame: CGRect) {
        if frame.width > 0, frame.height > 0 {
            excludedFrames[id] = frame
        } else {
            excludedFrames.removeValue(forKey: id)
        }
    }

    func removeExcluded(id: String) {
        excludedFrames.removeValue(forKey: id)
    }

    func updateExcludedViewport(id: String, frame: CGRect) {
        if frame.width > 0, frame.height > 0 {
            excludedViewportFrames[id] = frame
        } else {
            excludedViewportFrames.removeValue(forKey: id)
        }
    }

    func removeExcludedViewport(id: String) {
        excludedViewportFrames.removeValue(forKey: id)
    }

    func isPointInExcludedViewport(_ globalPoint: CGPoint) -> Bool {
        excludedViewportFrames.values.contains(where: { $0.contains(globalPoint) })
    }

    func updateContentGeometry(originGlobal: CGPoint, size: CGSize) {
        let moved = abs(contentOriginGlobal.x - originGlobal.x) > 0.25
            || abs(contentOriginGlobal.y - originGlobal.y) > 0.25
        contentOriginGlobal = originGlobal
        contentSize = size
        if moved, selectionRect != nil {
            onContentScrolled?()
        }
    }

    func isPointInItemOrExcluded(_ contentPoint: CGPoint) -> Bool {
        if itemFrames.values.contains(where: { $0.contains(contentPoint) }) {
            return true
        }
        if excludedFrames.values.contains(where: { $0.contains(contentPoint) }) {
            return true
        }
        return false
    }
}

/// Captures the enclosing `NSScrollView` for smooth edge auto-scrolling during marquee drags.
private struct MacMarqueeScrollAnchor: NSViewRepresentable {
    let controller: MacMarqueeController

    final class AnchorView: NSView {
        weak var controller: MacMarqueeController?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachScrollView()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attachScrollView()
        }

        private func attachScrollView() {
            guard let controller else { return }
            if let sv = enclosingScrollView {
                controller.scrollView = sv
            }
        }
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.controller = controller
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.controller = controller
        if let sv = view.enclosingScrollView {
            controller.scrollView = sv
        }
    }
}

/// Local AppKit event monitor driving marquee drags without interfering with buttons, scrollbars, or cover drags.
private struct MacMarqueeMouseHost: NSViewRepresentable {
    let controller: MacMarqueeController
    let isEnabled: Bool
    let currentSelection: () -> Set<String>
    let onBegin: () -> Void
    let onUpdate: (Set<String>) -> Void
    let onFinish: (Set<String>) -> Void
    let onCancel: (Set<String>) -> Void
    let onEmptyClick: () -> Void
    let onSelectAll: (() -> Void)?

    final class HostView: NSView {
        var controller: MacMarqueeController?
        var currentSelection: () -> Set<String> = { [] }
        var onBegin: () -> Void = {}
        var onUpdate: (Set<String>) -> Void = { _ in }
        var onFinish: (Set<String>) -> Void = { _ in }
        var onCancel: (Set<String>) -> Void = { _ in }
        var onEmptyClick: () -> Void = {}
        var onSelectAll: (() -> Void)?

        nonisolated(unsafe) private var monitor: Any?
        nonisolated(unsafe) private var autoScrollTimer: Timer?

        private var pending = false
        private var active = false
        private var mode: MarqueeSelectionMode = .replace
        private var startGlobal: CGPoint = .zero
        private var lastGlobal: CGPoint = .zero
        private var anchorContent: CGPoint = .zero
        private var initialSelection: Set<String> = []
        private var lastAppliedSelection: Set<String> = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            teardownMonitor()
            guard window != nil else {
                reset(clearSelectionBox: true)
                return
            }
            controller?.onContentScrolled = { [weak self] in
                self?.updateMarquee()
            }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .keyDown]
            ) { [weak self] event in
                let consume = MainActor.assumeIsolated { () -> Bool in
                    guard let self else { return false }
                    return self.handle(event)
                }
                return consume ? nil : event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            autoScrollTimer?.invalidate()
        }

        func syncEnabled(_ enabled: Bool) {
            controller?.isEnabled = enabled
            if !enabled && (pending || active) {
                let restore = initialSelection
                let wasActive = active
                reset(clearSelectionBox: true)
                if wasActive { onCancel(restore) }
            }
        }

        private func teardownMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            stopAutoScroll()
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let controller, let window = self.window else { return false }
            guard event.window === window else { return false }
            guard NSApp.modalWindow == nil, window.attachedSheet == nil else {
                if pending || active {
                    let restore = initialSelection
                    let wasActive = active
                    reset(clearSelectionBox: true)
                    if wasActive { onCancel(restore) }
                }
                return false
            }

            switch event.type {
            case .leftMouseDown:
                return handleMouseDown(event, window: window, controller: controller)
            case .leftMouseDragged:
                return handleMouseDragged(event, window: window)
            case .leftMouseUp:
                return handleMouseUp(event, window: window)
            case .scrollWheel:
                if active {
                    Task { @MainActor [weak self] in
                        self?.updateMarquee()
                    }
                }
                return false
            case .keyDown:
                if active && event.keyCode == 53 { // Escape
                    let restore = initialSelection
                    reset(clearSelectionBox: true)
                    onCancel(restore)
                    return true
                }
                if !active, controller.isEnabled, let onSelectAll,
                   event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                   event.charactersIgnoringModifiers?.lowercased() == "a",
                   !(window.firstResponder is NSTextView) {
                    onSelectAll()
                    return true
                }
                return false
            default:
                return false
            }
        }

        private func handleMouseDown(_ event: NSEvent, window: NSWindow, controller: MacMarqueeController) -> Bool {
            guard !pending && !active else { return false }
            guard controller.isEnabled, !controller.itemFrames.isEmpty else { return false }
            // Control+Click opens context menus on macOS.
            guard !event.modifierFlags.contains(.control) else { return false }
            guard let pGlobal = globalPoint(for: event, in: window) else { return false }
            guard controller.viewportFrameGlobal.contains(pGlobal) else { return false }
            guard !controller.isPointInExcludedViewport(pGlobal) else { return false }

            if let content = window.contentView,
               let hit = content.hitTest(event.locationInWindow),
               Self.isInteractiveAppKitView(hit) {
                return false
            }

            let pContent = CGPoint(
                x: pGlobal.x - controller.contentOriginGlobal.x,
                y: pGlobal.y - controller.contentOriginGlobal.y
            )
            guard !controller.isPointInItemOrExcluded(pContent) else { return false }

            pending = true
            active = false
            mode = MarqueeMath.mode(for: event.modifierFlags)
            startGlobal = pGlobal
            lastGlobal = pGlobal
            anchorContent = pContent
            return false
        }

        private func handleMouseDragged(_ event: NSEvent, window: NSWindow) -> Bool {
            guard pending || active else { return false }
            guard let pGlobal = globalPoint(for: event, in: window) else { return false }
            lastGlobal = pGlobal

            if pending && !active {
                guard MarqueeMath.exceededThreshold(from: startGlobal, to: pGlobal) else {
                    return false
                }
                pending = false
                active = true
                initialSelection = currentSelection()
                lastAppliedSelection = initialSelection
                onBegin()
                startAutoScroll()
            }

            updateMarquee()
            return true
        }

        private func handleMouseUp(_ event: NSEvent, window: NSWindow) -> Bool {
            guard pending || active else { return false }
            if active {
                if let pGlobal = globalPoint(for: event, in: window) {
                    lastGlobal = pGlobal
                    updateMarquee()
                }
                let finalSel = lastAppliedSelection
                reset(clearSelectionBox: true)
                onFinish(finalSel)
                return true
            }

            let clickMode = mode
            reset(clearSelectionBox: true)
            if clickMode == .replace {
                onEmptyClick()
            }
            return false
        }

        private func updateMarquee() {
            guard active, let controller else { return }
            let vp = controller.viewportFrameGlobal
            let origin = controller.contentOriginGlobal
            let maxX = max(vp.width, controller.contentSize.width)
            let maxY = max(vp.height, controller.contentSize.height)
            let curContent = CGPoint(
                x: min(max(lastGlobal.x - origin.x, 0), maxX),
                y: min(max(lastGlobal.y - origin.y, 0), maxY)
            )
            let contentRect = MarqueeMath.normalizedRect(from: anchorContent, to: curContent)
            let vpRect = CGRect(
                x: contentRect.minX + origin.x - vp.minX,
                y: contentRect.minY + origin.y - vp.minY,
                width: max(1, contentRect.width),
                height: max(1, contentRect.height)
            )
            controller.selectionRect = vpRect

            let next = MarqueeMath.selection(
                initial: initialSelection,
                items: controller.itemFrames,
                marquee: contentRect,
                mode: mode
            )
            if next != lastAppliedSelection {
                lastAppliedSelection = next
                onUpdate(next)
            }
        }

        private func startAutoScroll() {
            stopAutoScroll()
            autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.tickAutoScroll()
                }
            }
        }

        private func stopAutoScroll() {
            autoScrollTimer?.invalidate()
            autoScrollTimer = nil
        }

        private func tickAutoScroll() {
            guard active, let controller, let scrollView = controller.scrollView,
                  let docView = scrollView.documentView else { return }

            let vp = controller.viewportFrameGlobal
            let pointerY = lastGlobal.y - vp.minY
            let dy = MarqueeMath.autoScrollDelta(pointerY: pointerY, viewportHeight: vp.height)
            guard abs(dy) >= 0.1 else { return }

            let clipView = scrollView.contentView
            let visible = clipView.bounds
            let docBounds = docView.bounds
            let signedDelta = docView.isFlipped ? dy : -dy
            let minY = docBounds.minY
            let maxY = max(minY, docBounds.maxY - visible.height)
            let nextY = min(max(visible.origin.y + signedDelta, minY), maxY)
            guard abs(nextY - visible.origin.y) >= 0.5 else { return }

            clipView.scroll(to: NSPoint(x: visible.origin.x, y: nextY))
            scrollView.reflectScrolledClipView(clipView)
            updateMarquee()
        }

        private func reset(clearSelectionBox: Bool) {
            stopAutoScroll()
            pending = false
            active = false
            initialSelection = []
            lastAppliedSelection = []
            if clearSelectionBox {
                controller?.selectionRect = nil
            }
        }

        private func globalPoint(for event: NSEvent, in window: NSWindow) -> CGPoint? {
            guard let content = window.contentView else { return nil }
            var p = content.convert(event.locationInWindow, from: nil)
            if !content.isFlipped {
                p.y = content.bounds.height - p.y
            }
            return p
        }

        private static func isInteractiveAppKitView(_ view: NSView) -> Bool {
            var cur: NSView? = view
            while let v = cur {
                if v is NSScroller || v is NSControl || v is NSTextView {
                    return true
                }
                cur = v.superview
            }
            return false
        }
    }

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: HostView) {
        view.controller = controller
        view.currentSelection = currentSelection
        view.onBegin = onBegin
        view.onUpdate = onUpdate
        view.onFinish = onFinish
        view.onCancel = onCancel
        view.onEmptyClick = onEmptyClick
        view.onSelectAll = onSelectAll
        view.syncEnabled(isEnabled)
    }
}

private struct MacMarqueeBoxOverlay: View {
    let controller: MacMarqueeController
    let tint: YYTint
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let rect = controller.selectionRect {
                RoundedRectangle(cornerRadius: 3)
                    .fill(tint.accent.opacity(scheme == .dark ? 0.22 : 0.14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(tint.accent.opacity(scheme == .dark ? 0.86 : 0.80), lineWidth: 1)
                    }
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }
}

extension View {
    /// Marks the scrollable content root inside a `ScrollView` for marquee hit-testing and auto-scroll.
    func marqueeContent(_ controller: MacMarqueeController) -> some View {
        self
            .coordinateSpace(name: controller.coordinateSpaceName)
            .background(MacMarqueeScrollAnchor(controller: controller))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                controller.updateContentGeometry(originGlobal: rect.origin, size: rect.size)
            }
    }

    /// Registers a selectable card/tile in content-space coordinates.
    func marqueeItem(id: String, in controller: MacMarqueeController) -> some View {
        self
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(controller.coordinateSpaceName)) } action: { rect in
                controller.updateItem(id: id, frame: rect)
            }
            .onDisappear {
                controller.removeItem(id: id)
            }
    }

    /// Marks an interactive non-selectable region (header, filter strip, import card) so dragging on it never starts a marquee.
    func marqueeExcluded(id: String, in controller: MacMarqueeController) -> some View {
        self
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(controller.coordinateSpaceName)) } action: { rect in
                controller.updateExcluded(id: id, frame: rect)
            }
            .onDisappear {
                controller.removeExcluded(id: id)
            }
    }

    /// Marks a viewport-pinned overlay (such as a floating selection header/dock) so clicking or dragging on it
    /// never starts a marquee or triggers `onEmptyClick` even after the underlying scroll view has scrolled.
    func marqueeExcludedViewport(id: String, in controller: MacMarqueeController) -> some View {
        self
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                controller.updateExcludedViewport(id: id, frame: rect)
            }
            .onDisappear {
                controller.removeExcludedViewport(id: id)
            }
    }

    /// Attaches the marquee mouse monitor and visual selection box overlay onto a `ScrollView` viewport.
    func marqueeViewport(
        _ controller: MacMarqueeController,
        tint: YYTint,
        isEnabled: Bool = true,
        currentSelection: @escaping () -> Set<String>,
        onBegin: @escaping () -> Void = {},
        onUpdate: @escaping (Set<String>) -> Void,
        onFinish: @escaping (Set<String>) -> Void = { _ in },
        onCancel: @escaping (Set<String>) -> Void,
        onEmptyClick: @escaping () -> Void = {},
        onSelectAll: (() -> Void)? = nil
    ) -> some View {
        self
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                controller.viewportFrameGlobal = rect
            }
            .overlay {
                MacMarqueeBoxOverlay(controller: controller, tint: tint)
            }
            .background {
                MacMarqueeMouseHost(
                    controller: controller,
                    isEnabled: isEnabled,
                    currentSelection: currentSelection,
                    onBegin: onBegin,
                    onUpdate: onUpdate,
                    onFinish: onFinish,
                    onCancel: onCancel,
                    onEmptyClick: onEmptyClick,
                    onSelectAll: onSelectAll
                )
            }
    }
}
#endif
