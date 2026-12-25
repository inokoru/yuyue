#if os(macOS)
import AppKit
import SwiftUI
import YuyueCore

// MARK: - Physical Notch Geometry & Island Sizing

/// Describes the active screen's top notch / menu-bar geometry so the macOS Island
/// seamlessly straddles the MacBook camera housing or anchors cleanly on external displays.
struct MacNotchGeometry: Equatable {
    let hasHardwareNotch: Bool
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let menuBarHeight: CGFloat
    let screenFrame: NSRect
    let visibleFrame: NSRect

    static func resolve(for screen: NSScreen) -> MacNotchGeometry {
        let full = screen.frame
        let vis = screen.visibleFrame
        let menuBarH = max(24, full.maxY - vis.maxY)
        let topSafe = screen.safeAreaInsets.top

        if topSafe > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea,
           right.minX > left.maxX + 40 {
            return MacNotchGeometry(
                hasHardwareNotch: true,
                notchWidth: right.minX - left.maxX,
                notchHeight: max(32, topSafe),
                menuBarHeight: menuBarH,
                screenFrame: full,
                visibleFrame: vis
            )
        }
        return MacNotchGeometry(
            hasHardwareNotch: false,
            notchWidth: 0,
            notchHeight: max(32, min(38, menuBarH)),
            menuBarHeight: menuBarH,
            screenFrame: full,
            visibleFrame: vis
        )
    }

    static func contentSize(
        geometry: MacNotchGeometry,
        shape: CaptionIslandShape,
        compact: CaptionIslandCompactMode,
        expanded: Bool,
        speedStripOpen: Bool,
        bookPickerOpen: Bool,
        settingsOpen: Bool = false,
        isIdle: Bool,
        hasSubLine: Bool
    ) -> CGSize {
        let flushNotch = (shape == .notch)
        let earBarH: CGFloat = (geometry.hasHardwareNotch && flushNotch) ? geometry.notchHeight : 34

        if expanded {
            let w: CGFloat = max(448, geometry.hasHardwareNotch && flushNotch ? geometry.notchWidth + 244 : 448)
            if bookPickerOpen {
                return CGSize(width: w, height: earBarH + 292)
            }
            if settingsOpen {
                return CGSize(width: w, height: earBarH + 230)
            }
            if isIdle {
                return CGSize(width: w, height: earBarH + 114)
            }
            let baseH: CGFloat = earBarH + (hasSubLine ? 226 : 196)
            let extraSpeed: CGFloat = speedStripOpen ? 40 : 0
            return CGSize(width: w, height: baseH + extraSpeed)
        }

        if isIdle {
            let w: CGFloat = (geometry.hasHardwareNotch && flushNotch) ? max(280, geometry.notchWidth + 112) : 216
            return CGSize(width: w, height: earBarH)
        }

        switch compact {
        case .minimal:
            let w: CGFloat = (geometry.hasHardwareNotch && flushNotch) ? max(284, geometry.notchWidth + 104) : 204
            return CGSize(width: w, height: earBarH)
        case .lyrics:
            let w: CGFloat = max(356, geometry.hasHardwareNotch && flushNotch ? geometry.notchWidth + 166 : 368)
            return CGSize(width: w, height: earBarH + 34)
        }
    }
}

// MARK: - Concave-Shoulder Notch Shape

/// Top-flush notch silhouette with gentle concave fillets at the top shoulders (macOS hardware style)
/// or a clean rounded capsule when `topFlush == false`.
nonisolated struct MacNotchIslandShape: InsettableShape {
    var topFlush: Bool
    var topShoulder: CGFloat = 14
    var bottomRadius: CGFloat = 20
    var insetAmount: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topShoulder, bottomRadius) }
        set {
            topShoulder = newValue.first
            bottomRadius = newValue.second
        }
    }

    func inset(by amount: CGFloat) -> MacNotchIslandShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rawRect: CGRect) -> Path {
        let rect = rawRect.insetBy(dx: insetAmount, dy: insetAmount)
        guard topFlush else {
            return RoundedRectangle(cornerRadius: max(0, bottomRadius - insetAmount), style: .continuous).path(in: rect)
        }
        let s = min(topShoulder, rect.width * 0.14, rect.height * 0.45)
        let r = min(max(4, bottomRadius - insetAmount), (rect.width - s * 2) * 0.45, max(8, rect.height - s))

        var p = Path()
        // Top-left concave outer tip
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Concave left shoulder curving down into the left vertical wall
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + s, y: rect.minY + s),
            control: CGPoint(x: rect.minX + s, y: rect.minY)
        )
        // Left vertical edge down to bottom-left corner
        p.addLine(to: CGPoint(x: rect.minX + s, y: rect.maxY - r))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + s + r, y: rect.maxY),
            control: CGPoint(x: rect.minX + s, y: rect.maxY)
        )
        // Bottom edge
        p.addLine(to: CGPoint(x: rect.maxX - s - r, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - s, y: rect.maxY - r),
            control: CGPoint(x: rect.maxX - s, y: rect.maxY)
        )
        // Right vertical edge up to concave right shoulder
        p.addLine(to: CGPoint(x: rect.maxX - s, y: rect.minY + s))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - s, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - Scroll-Wheel Speed Adjuster (Hover-Scoped Local Event Monitor)

/// Listens to vertical scroll-wheel / trackpad gestures strictly while the pointer hovers over the
/// speed control, without intercepting clicks or `Menu` taps in SwiftUI hit-testing.
private struct IslandScrollWheelModifier: ViewModifier {
    let onStep: (Int) -> Void
    @State private var hovering = false
    @State private var monitor: Any?
    @State private var accumulated: CGFloat = 0
    @State private var lastStepAt: TimeInterval = 0

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovering = inside
                if inside {
                    installMonitor()
                } else {
                    removeMonitor()
                }
            }
            .onDisappear {
                removeMonitor()
            }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        accumulated = 0
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated {
                guard hovering else { return }
                let delta = event.scrollingDeltaY
                guard abs(delta) > 0.2 else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if event.hasPreciseScrollingDeltas {
                    accumulated += delta
                    if abs(accumulated) >= 14, now - lastStepAt > 0.12 {
                        let dir = accumulated > 0 ? 1 : -1
                        accumulated = 0
                        lastStepAt = now
                        onStep(dir)
                    }
                } else if now - lastStepAt > 0.08 {
                    lastStepAt = now
                    onStep(delta > 0 ? 1 : -1)
                }
            }
            return hovering ? nil : event
        }
    }

    private func removeMonitor() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        accumulated = 0
    }
}

extension View {
    func onIslandScrollStep(_ onStep: @escaping (Int) -> Void) -> some View {
        modifier(IslandScrollWheelModifier(onStep: onStep))
    }
}

// MARK: - Pure-Baseline 4-Bar Equalizer (`#9FD3AE`)

struct IslandEqualizerView: View {
    let playing: Bool
    let tint: Color
    var barWidth: CGFloat = 2
    var maxHeight: CGFloat = 11

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !playing || YYMotion.reduce)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<4, id: \.self) { idx in
                    let h = barHeight(index: idx, time: t)
                    RoundedRectangle(cornerRadius: barWidth * 0.5)
                        .fill(tint)
                        .frame(width: barWidth, height: h)
                }
            }
            .frame(height: maxHeight)
        }
    }

    private func barHeight(index: Int, time: TimeInterval) -> CGFloat {
        guard playing else {
            let rest: [CGFloat] = [0.28, 0.42, 0.32, 0.24]
            return max(2.5, maxHeight * rest[index % rest.count])
        }
        let phases: [Double] = [0.0, 1.35, 2.6, 3.85]
        let speeds: [Double] = [5.2, 6.4, 5.7, 4.9]
        let wave = (sin(time * speeds[index] + phases[index]) + 1.0) * 0.5
        return max(3.0, maxHeight * (0.28 + 0.72 * CGFloat(wave)))
    }
}

// MARK: - Portrait 2:3 Book Cover (Square only for Unpaired Raw Audiobook)

private struct IslandBookCoverThumb: View {
    let title: String
    let cover: CGImage?
    let tone: CaptionClothTone
    let width: CGFloat
    let height: CGFloat
    let isSquareAudio: Bool
    let darkSurface: Bool

    var body: some View {
        let radius: CGFloat = isSquareAudio ? 6 : 4
        let borderCol = darkSurface ? Color.white.opacity(0.16) : Color.black.opacity(0.12)
        ZStack(alignment: .leading) {
            if let cover {
                Image(decorative: cover, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                let bg = Color(red: tone.midRGB.0, green: tone.midRGB.1, blue: tone.midRGB.2)
                let ink = Color(red: tone.inkRGB.0, green: tone.inkRGB.1, blue: tone.inkRGB.2)
                ZStack {
                    bg
                    Text(String((title.isEmpty ? String(localized: "语阅") : title).prefix(2)))
                        .font(YYFontFamily.serif.font(size: width < 22 ? 6.5 : 9, weight: .medium))
                        .foregroundStyle(ink.opacity(0.92))
                        .lineLimit(1)
                }
            }

            if !isSquareAudio {
                Rectangle()
                    .fill(Color.black.opacity(0.24))
                    .frame(width: 0.75)
                    .padding(.leading, max(2.5, width * 0.14))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(borderCol, lineWidth: 0.6)
        )
    }
}

// MARK: - Native Live Token-Sweeping Lyric Text (Zero WebView Flash on Expand/Collapse)

private struct IslandLiveSweepText: View {
    let engine: CaptionEngine
    let text: String
    let primaryInk: Color
    let unreadInk: Color
    let accent: Color
    let fontSize: CGFloat
    let lineLimit: Int
    let alignment: TextAlignment

    var body: some View {
        let _ = engine.progressTick
        let progress = engine.isSessionActive ? engine.progress : 0.0
        let spans = engine.tokenSpans
        let font = resolvedFont(size: fontSize)

        if !spans.isEmpty && engine.line.text == text {
            Text(attributedSweep(spans: spans, progress: progress))
                .font(font)
                .multilineTextAlignment(alignment)
                .lineSpacing(fontSize * 0.22)
                .lineLimit(lineLimit)
                .truncationMode(.tail)
        } else {
            Text(text)
                .font(font)
                .foregroundStyle(primaryInk)
                .multilineTextAlignment(alignment)
                .lineSpacing(fontSize * 0.22)
                .lineLimit(lineLimit)
                .truncationMode(.tail)
        }
    }

    private func resolvedFont(size: CGFloat) -> SwiftUI.Font {
        let weight: SwiftUI.Font.Weight = switch engine.settings.weightMode {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .auto: .medium
        }
        switch engine.settings.fontId {
        case "serif", "kai", "wenkai":
            return YYFontFamily.serif.font(size: size, weight: weight)
        default:
            return .yy(size: size, weight: weight)
        }
    }

    private func attributedSweep(spans: [CaptionTokenSpan], progress: Double) -> AttributedString {
        var result = AttributedString()
        for span in spans {
            var part = AttributedString(span.text)
            if progress >= span.endRatio - 0.001 {
                part.foregroundColor = primaryInk
            } else if progress > span.startRatio {
                part.foregroundColor = accent
            } else {
                part.foregroundColor = unreadInk
            }
            result.append(part)
        }
        return result
    }
}

// MARK: - Pure-Baseline Horizontal Sentence Tick Bar (`.la .tk2` · Zero Highlight Dots) & Audiobook Segmented Bar

struct IslandSentenceTickBar: View {
    let currentIndex: Int
    let totalLines: Int
    let accent: Color
    let doneColor: Color
    let unreadColor: Color
    let canSeek: Bool
    let onSeek: (Int) -> Void

    @State private var hoveredTick: Int? = nil
    private static let maxTicks = 24

    var body: some View {
        let total = max(1, totalLines)
        let tickCount = min(Self.maxTicks, total)
        let activeTick: Int = {
            if total <= tickCount { return max(0, min(tickCount - 1, currentIndex)) }
            let ratio = Double(max(0, min(total - 1, currentIndex))) / Double(max(1, total - 1))
            return Int((ratio * Double(tickCount - 1)).rounded())
        }()

        HStack(alignment: .center, spacing: 2.5) {
            ForEach(0..<tickCount, id: \.self) { i in
                let isCurrent = i == activeTick
                let isDone = i < activeTick
                let isHovered = canSeek && hoveredTick == i
                let mapped: Int = {
                    if total <= tickCount { return i }
                    let ratio = Double(i) / Double(max(1, tickCount - 1))
                    return Int((ratio * Double(total - 1)).rounded())
                }()
                let barH: CGFloat = isCurrent ? 8.5 : (isHovered ? 5.5 : 3.0)
                let col: Color = isCurrent
                    ? accent
                    : (isHovered ? accent.opacity(0.75) : (isDone ? doneColor : unreadColor))

                Button {
                    guard canSeek else { return }
                    onSeek(mapped)
                } label: {
                    RoundedRectangle(cornerRadius: isCurrent ? 2.5 : 1.5, style: .continuous)
                        .fill(col)
                        .frame(maxWidth: .infinity)
                        .frame(height: barH)
                        .frame(height: 18, alignment: .center)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!canSeek)
                .onHover { inside in
                    hoveredTick = inside ? i : (hoveredTick == i ? nil : hoveredTick)
                }
                .help(canSeek ? String(localized: "跳至第 \(mapped + 1) 句") : "")
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.12), value: hoveredTick)
    }
}

private struct IslandAudiobookSegmentsBar: View {
    let chapterIndex: Int
    let chapterWeights: [Double]
    let chapterProgress: Double
    let accent: Color
    let doneColor: Color
    let trackColor: Color
    let canSeek: Bool
    let onSeekChapter: (Int) -> Void

    var body: some View {
        let weights = chapterWeights.isEmpty ? [1.0] : chapterWeights
        let total = weights.count
        let clampedCur = max(0, min(total - 1, chapterIndex))
        let maxVisible = 14
        let startIdx: Int = total <= maxVisible ? 0 : max(0, min(total - maxVisible, clampedCur - maxVisible / 2))
        let endIdx: Int = min(total, startIdx + maxVisible)
        let slice = Array(weights[startIdx..<endIdx])
        let sum = max(1.0, slice.reduce(0, +))

        GeometryReader { geo in
            let gap: CGFloat = 3
            let usableW = max(20, geo.size.width - gap * CGFloat(max(0, slice.count - 1)))
            HStack(spacing: gap) {
                ForEach(0..<slice.count, id: \.self) { offset in
                    let absIdx = startIdx + offset
                    let frac = CGFloat(slice[offset] / sum)
                    let segW = max(6, usableW * frac)
                    let fillFrac: CGFloat = if absIdx < clampedCur {
                        1.0
                    } else if absIdx == clampedCur {
                        CGFloat(max(0.05, min(1.0, chapterProgress)))
                    } else {
                        0.0
                    }
                    Button {
                        if canSeek { onSeekChapter(absIdx) }
                    } label: {
                        ZStack(alignment: .leading) {
                            Capsule().fill(trackColor)
                            if fillFrac > 0 {
                                Capsule()
                                    .fill(absIdx == clampedCur ? accent : doneColor)
                                    .frame(width: segW * fillFrac)
                            }
                        }
                        .frame(width: segW, height: absIdx == clampedCur ? 5.0 : 3.2)
                        .frame(height: 18, alignment: .center)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSeek)
                    .help(canSeek ? String(localized: "跳至第 \(absIdx + 1) 章") : "")
                }
            }
        }
        .frame(height: 18)
    }
}

// MARK: - Main macOS Notch / Dynamic Island Overlay View

struct MacCaptionIslandOverlayView: View {
    let engine: CaptionEngine
    let controller: MacCaptionPanelController
    @Environment(\.colorScheme) private var scheme

    @State private var coverImage: CGImage?
    @State private var hoverEnterTask: Task<Void, Never>?
    @State private var hoverLeaveTask: Task<Void, Never>?
    @State private var pickerQuery: String = ""
    @State private var pickerFilter: CaptionBookFilter = .all

    private var activeLine: CaptionLiveLine { engine.displayLine }
    private var isIdle: Bool { !engine.isSessionActive }
    private var effectivePlaying: Bool { engine.isSessionActive && engine.isPlaying }
    private var isNotchShape: Bool { engine.islandShape == .notch }

    private var notchGeometry: MacNotchGeometry { controller.currentNotchGeometry }

    /// Resolves the Island surface palette. On a physical black MacBook notch, `.frost` in light mode
    /// uses deep obsidian pine glass so the island merges seamlessly into the hardware camera bezel,
    /// while explicit presets (`paper`, `pine`, `indigo`, `obsidian`, `custom`) honor the user's pick.
    private var islandPalette: CaptionBackdropPalette {
        let effectivePreset: CaptionBackdropPreset = {
            if isNotchShape && notchGeometry.hasHardwareNotch && engine.backdrop == .frost && scheme != .dark {
                return .obsidian
            }
            return engine.backdrop
        }()
        let op = isNotchShape && notchGeometry.hasHardwareNotch
            ? max(0.92, engine.backdropOpacity)
            : max(0.84, engine.backdropOpacity)
        return CaptionBackdropPalette.resolve(
            preset: effectivePreset,
            systemDark: scheme == .dark || (isNotchShape && notchGeometry.hasHardwareNotch),
            opacity: op,
            hovered: controller.islandExpanded,
            customHex: engine.customBgColorHex,
            textTheme: engine.bgTextTheme
        )
    }

    private func islandAccent(for p: CaptionBackdropPalette) -> Color {
        let custom = engine.settings.accentHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return Color(hexCaption: custom) }
        // Calm sage pine green (`#9FD3AE`) on dark pine/obsidian islands (matches baseline prototype)
        if p.darkSurface && (engine.backdrop == .pine || engine.backdrop == .obsidian || engine.backdrop == .frost) {
            return Color(red: 159 / 255, green: 211 / 255, blue: 174 / 255)
        }
        return p.defaultAccent
    }

    private var hasSubLine: Bool {
        guard !isIdle, engine.settings.rows >= 2 else { return false }
        return !resolvedSubLine(for: activeLine).isEmpty
    }

    private func resolvedSubLine(for live: CaptionLiveLine) -> String {
        switch engine.settings.subMode {
        case .translation:
            return live.translation
        case .nextLine:
            return live.nextText
        case .meta:
            return [live.bookTitle, live.chapterTitle].filter { !$0.isEmpty }.joined(separator: " · ")
        case .auto:
            return !live.translation.isEmpty ? live.translation : live.nextText
        }
    }

    var body: some View {
        let _ = engine.stateRevision
        let _ = engine.catalogRevision
        let geo = notchGeometry
        let p = islandPalette
        let accent = islandAccent(for: p)
        let live = activeLine
        let visual = engine.resolvedBookVisual(for: live)
        let tone = CaptionClothTone.forKey(live.bookTitle.isEmpty ? "yuyue" : live.bookTitle)
        let displayCover = coverImage ?? Thumbnail.cached(visual.coverPath, maxPixels: 240)
        let expanded = controller.islandExpanded
        let contentSize = MacNotchGeometry.contentSize(
            geometry: geo,
            shape: engine.islandShape,
            compact: engine.islandCompact,
            expanded: expanded,
            speedStripOpen: controller.islandSpeedStripOpen,
            bookPickerOpen: controller.islandBookPickerOpen,
            settingsOpen: controller.islandSettingsOpen,
            isIdle: isIdle,
            hasSubLine: hasSubLine
        )
        let shoulder: CGFloat = isNotchShape ? 14 : 0
        let totalW = contentSize.width + shoulder * 2
        let shape = MacNotchIslandShape(
            topFlush: isNotchShape,
            topShoulder: shoulder,
            bottomRadius: expanded ? 24 : 18
        )

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if expanded {
                    expandedContent(
                        live: live,
                        cover: displayCover,
                        tone: tone,
                        palette: p,
                        accent: accent,
                        geo: geo
                    )
                } else {
                    compactContent(
                        live: live,
                        cover: displayCover,
                        tone: tone,
                        palette: p,
                        accent: accent,
                        geo: geo
                    )
                }
            }
            .padding(.horizontal, shoulder)
            .frame(width: totalW, height: contentSize.height, alignment: .top)
            .background {
                ZStack {
                    if !(isNotchShape && geo.hasHardwareNotch) {
                        IslandFrostedBackdrop(dark: p.darkSurface)
                    }
                    p.fillColor
                    if let file = engine.bgImage {
                        PaperBackgroundImageView(
                            file: file,
                            mode: engine.bgImageMode,
                            opacity: engine.bgImageOpacity,
                            maxPixel: 720
                        )
                        (p.darkSurface
                            ? Color(red: 12 / 255, green: 14 / 255, blue: 18 / 255)
                            : Color(red: 252 / 255, green: 250 / 255, blue: 246 / 255))
                        .opacity(0.32)
                    }
                }
                .clipShape(shape)
                .shadow(
                    color: p.shadowColor.opacity(expanded ? 1.0 : 0.72),
                    radius: expanded ? 18 : 10,
                    y: expanded ? 9 : 4
                )
            }
            .overlay(
                shape.strokeBorder(
                    p.borderColor.opacity(isNotchShape && geo.hasHardwareNotch ? 0.55 : 0.9),
                    lineWidth: 0.75
                )
            )
            .contentShape(shape)
            .contextMenu {
                islandContextMenu()
            }
            .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24), value: expanded)
            .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.18), value: controller.islandSpeedStripOpen)
            .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.20), value: controller.islandBookPickerOpen)
            .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.20), value: controller.islandSettingsOpen)

            Spacer(minLength: 0)
        }
        .padding(.top, isNotchShape ? 0 : 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onHover { inside in
            guard !engine.locked else { return }
            hoverEnterTask?.cancel()
            hoverLeaveTask?.cancel()
            if inside {
                if engine.islandHoverExpand && !controller.islandExpanded {
                    hoverEnterTask = Task {
                        try? await Task.sleep(for: .milliseconds(140))
                        guard !Task.isCancelled else { return }
                        controller.setIslandExpanded(true)
                    }
                }
            } else {
                hoverLeaveTask = Task {
                    try? await Task.sleep(for: .milliseconds(260))
                    guard !Task.isCancelled else { return }
                    if !controller.islandBookPickerOpen && !controller.islandSettingsOpen {
                        controller.setIslandExpanded(false)
                    }
                }
            }
        }
        .task(id: visual.coverPath) {
            guard let path = visual.coverPath, !path.isEmpty else {
                coverImage = nil
                return
            }
            if let hit = Thumbnail.cached(path, maxPixels: 240) {
                coverImage = hit
            } else {
                let loaded = await Thumbnail.load(path, maxPixels: 240)
                guard !Task.isCancelled else { return }
                coverImage = loaded
            }
        }
    }

    // MARK: - Compact Ears / Live Lyric Chin

    @ViewBuilder
    private func compactContent(
        live: CaptionLiveLine,
        cover: CGImage?,
        tone: CaptionClothTone,
        palette p: CaptionBackdropPalette,
        accent: Color,
        geo: MacNotchGeometry
    ) -> some View {
        let earBarH: CGFloat = (geo.hasHardwareNotch && isNotchShape) ? geo.notchHeight : 34
        let showChin = !isIdle && engine.islandCompact == .lyrics
        let cameraGap: CGFloat = (geo.hasHardwareNotch && isNotchShape) ? max(160, geo.notchWidth + 6) : 0

        Button {
            guard !engine.locked else { return }
            controller.setIslandExpanded(true)
        } label: {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                // Left ear: 2:3 portrait cover (or standby icon when idle)
                if isIdle {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(p.mutedInk.opacity(0.6))
                            .frame(width: 6, height: 6)
                        Text(String(localized: "语阅伴听"))
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(p.primaryInk.opacity(0.88))
                            .lineLimit(1)
                    }
                } else {
                    HStack(spacing: 7) {
                        IslandBookCoverThumb(
                            title: live.bookTitle,
                            cover: cover,
                            tone: tone,
                            width: live.isUnpairedAudiobook ? 18 : 14,
                            height: live.isUnpairedAudiobook ? 18 : 20,
                            isSquareAudio: live.isUnpairedAudiobook,
                            darkSurface: p.darkSurface
                        )
                        if !(geo.hasHardwareNotch && isNotchShape) && !showChin {
                            Text(live.bookTitle.isEmpty ? String(localized: "语阅") : live.bookTitle)
                                .font(.yy(size: 11, weight: .medium))
                                .foregroundStyle(p.primaryInk.opacity(0.9))
                                .lineLimit(1)
                                .frame(maxWidth: 96, alignment: .leading)
                        }
                    }
                }

                if cameraGap > 0 {
                    Spacer(minLength: cameraGap)
                } else {
                    Spacer(minLength: 10)
                }

                // Right ear: 4-bar calm equalizer (or idle label)
                if isIdle {
                    Text(String(localized: "选书"))
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        if showChin && !(geo.hasHardwareNotch && isNotchShape) {
                            Text(YYPlaybackRate.label(engine.playbackRate))
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(p.mutedInk)
                        }
                        IslandEqualizerView(playing: effectivePlaying, tint: accent, barWidth: 2, maxHeight: 11)
                    }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: earBarH)

            if showChin {
                IslandLiveSweepText(
                    engine: engine,
                    text: live.text,
                    primaryInk: p.primaryInk,
                    unreadInk: p.primaryInk.opacity(Double(engine.settings.unreadOpacity) / 100.0),
                    accent: accent,
                    fontSize: 13.5,
                    lineLimit: 1,
                    alignment: .center
                )
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .frame(height: 30, alignment: .center)
                .padding(.bottom, 4)
            }
        }
        .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Expanded Baseline `.la` Card (NO 划线 / Highlight)

    @ViewBuilder
    private func expandedContent(
        live: CaptionLiveLine,
        cover: CGImage?,
        tone: CaptionClothTone,
        palette p: CaptionBackdropPalette,
        accent: Color,
        geo: MacNotchGeometry
    ) -> some View {
        let earBarH: CGFloat = (geo.hasHardwareNotch && isNotchShape) ? geo.notchHeight : 30
        let cameraGap: CGFloat = (geo.hasHardwareNotch && isNotchShape) ? max(156, geo.notchWidth + 4) : 8

        VStack(spacing: 0) {
            // Top slim strip straddling the hardware notch
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(effectivePlaying ? accent : p.mutedInk.opacity(0.6))
                        .frame(width: 6, height: 6)
                    if let toast = engine.toastText {
                        Text(toast)
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(p.primaryInk)
                            .lineLimit(1)
                    } else if controller.islandSettingsOpen {
                        Button {
                            controller.closeIslandSettings()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 8, weight: .semibold))
                                Text(String(localized: "返回伴听"))
                                    .font(.yy(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(p.primaryInk.opacity(0.88))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(p.primaryInk.opacity(p.darkSurface ? 0.10 : 0.06), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            controller.toggleIslandBookPicker()
                        } label: {
                            HStack(spacing: 3) {
                                Text(controller.islandBookPickerOpen
                                     ? String(localized: "返回伴听")
                                     : (isIdle ? String(localized: "选书听书") : String(localized: "换书")))
                                    .font(.yy(size: 10.5, weight: .medium))
                                Image(systemName: controller.islandBookPickerOpen ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .foregroundStyle(p.primaryInk.opacity(0.84))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(p.primaryInk.opacity(p.darkSurface ? 0.10 : 0.06), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: cameraGap)

                HStack(spacing: 4) {
                    Button {
                        engine.triggerJumpToSource()
                    } label: {
                        Text(isIdle ? String(localized: "书架") : String(localized: "回书页"))
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(p.mutedInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    Button {
                        controller.setIslandExpanded(false)
                        engine.setPresentationMode(.card)
                    } label: {
                        Text(String(localized: "切浮卡"))
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(p.mutedInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "切换回自由浮卡样式"))
                }
            }
            .padding(.horizontal, 14)
            .frame(height: earBarH)

            if controller.islandBookPickerOpen {
                inlineBookPicker(palette: p, accent: accent)
            } else if controller.islandSettingsOpen {
                inlineQuickSettings(palette: p, accent: accent)
            } else if isIdle {
                expandedIdleBody(palette: p, accent: accent)
            } else {
                expandedActiveBody(live: live, cover: cover, tone: tone, palette: p, accent: accent)
            }
        }
    }

    @ViewBuilder
    private func expandedIdleBody(palette p: CaptionBackdropPalette, accent: Color) -> some View {
        let hasBooks = engine.hasPlayableBooks
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(p.primaryInk.opacity(p.darkSurface ? 0.10 : 0.06))
                    .frame(width: 38, height: 38)
                CaptionShelfIcon(filled: false, size: 16)
                    .foregroundStyle(accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(hasBooks ? String(localized: "暂未朗读") : String(localized: "书架暂无可朗读的书"))
                    .font(.yy(size: 13.5, weight: .semibold))
                    .foregroundStyle(p.primaryInk)
                Text(hasBooks
                     ? String(localized: "点右侧「选书听书」，直接在灵动岛伴听")
                     : String(localized: "导入书籍后即可开启灵动岛伴听"))
                    .font(.yy(size: 11))
                    .foregroundStyle(p.mutedInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button {
                if hasBooks {
                    controller.toggleIslandBookPicker()
                } else {
                    engine.onOpenShelf?()
                }
            } label: {
                Text(hasBooks ? String(localized: "选书听书") : String(localized: "打开书架"))
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(p.primaryInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(accent.opacity(p.darkSurface ? 0.24 : 0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(accent.opacity(0.55), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private func expandedActiveBody(
        live: CaptionLiveLine,
        cover: CGImage?,
        tone: CaptionClothTone,
        palette p: CaptionBackdropPalette,
        accent: Color
    ) -> some View {
        let headerTitle = [live.bookTitle, live.chapterTitle]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let metaLine = buildMetaLine(for: live)
        let subLine = engine.settings.rows >= 2 ? resolvedSubLine(for: live) : ""
        let blurPrism = engine.settings.style == .prism && !engine.altPeek && !controller.islandExpanded

        VStack(alignment: .leading, spacing: 0) {
            // Row 1 (`.la .r1`): 2:3 Portrait Cover + Title/Chapter + Meta + 4-bar Equalizer
            HStack(alignment: .center, spacing: 11) {
                IslandBookCoverThumb(
                    title: live.bookTitle,
                    cover: cover,
                    tone: tone,
                    width: live.isUnpairedAudiobook ? 38 : 30,
                    height: live.isUnpairedAudiobook ? 38 : 44,
                    isSquareAudio: live.isUnpairedAudiobook,
                    darkSurface: p.darkSurface
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(headerTitle.isEmpty ? String(localized: "语阅伴听") : headerTitle)
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(p.primaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(metaLine)
                        .font(.yy(size: 10.5).monospacedDigit())
                        .foregroundStyle(p.mutedInk)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                IslandEqualizerView(playing: effectivePlaying, tint: accent, barWidth: 2.2, maxHeight: 13)
            }
            .padding(.top, 6)

            // Row 2 (`.la .sent`): Live Token-Sweeping Book Lyrics
            VStack(alignment: .leading, spacing: 5) {
                IslandLiveSweepText(
                    engine: engine,
                    text: live.text,
                    primaryInk: p.primaryInk,
                    unreadInk: p.primaryInk.opacity(Double(engine.settings.unreadOpacity) / 100.0),
                    accent: accent,
                    fontSize: 15,
                    lineLimit: 2,
                    alignment: .leading
                )
                if !subLine.isEmpty {
                    Text(subLine)
                        .font(.yy(size: 11.5))
                        .italic(engine.settings.style == .prism)
                        .foregroundStyle(p.mutedInk)
                        .blur(radius: blurPrism ? 3.5 : 0)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, minHeight: hasSubLine ? 68 : 44, alignment: .leading)
            .padding(.top, 10)
            .padding(.bottom, 4)

            // Row 3 (`.la .tk2` / `.v-ls-seg`): Clean Horizontal Sentence Tick Bar OR Audiobook Segmented Chapter Bar
            Group {
                if live.isUnpairedAudiobook {
                    IslandAudiobookSegmentsBar(
                        chapterIndex: live.lineIndex,
                        chapterWeights: live.chapterWeights,
                        chapterProgress: live.chapterProgress,
                        accent: accent,
                        doneColor: p.primaryInk.opacity(0.45),
                        trackColor: p.primaryInk.opacity(0.16),
                        canSeek: engine.onSeekLine != nil,
                        onSeekChapter: { engine.seekLine($0) }
                    )
                } else {
                    IslandSentenceTickBar(
                        currentIndex: live.lineIndex,
                        totalLines: max(1, live.totalLines),
                        accent: accent,
                        doneColor: p.primaryInk.opacity(p.darkSurface ? 0.86 : 0.62),
                        unreadColor: p.primaryInk.opacity(0.22),
                        canSeek: engine.onSeekLine != nil,
                        onSeek: { engine.seekLine($0) }
                    )
                }
            }
            .padding(.top, 4)

            // Inline 1-Tap Speed Preset Strip (opens smoothly right inside the Island — zero external popups)
            if controller.islandSpeedStripOpen {
                inlineSpeedStrip(palette: p, accent: accent)
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Row 4 (`.la .ctl`): Speed Pill (left) · Centered Prev / Play-Pause / Next · Quick Settings (right)
            ZStack {
                // Centered 3 restrained baseline transport controls (NO 划线 button)
                HStack(spacing: 12) {
                    Button {
                        engine.stepPreviewOrLive(delta: -1)
                    } label: {
                        Image(systemName: live.isUnpairedAudiobook ? "gobackward.15" : "backward.end")
                            .font(.system(size: 13, weight: .light))
                            .foregroundStyle(p.primaryInk.opacity(0.84))
                            .frame(width: 30, height: 30)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(live.isUnpairedAudiobook ? String(localized: "后退 15 秒") : String(localized: "上一句"))

                    Button {
                        engine.togglePreviewOrLivePlay()
                    } label: {
                        Image(systemName: effectivePlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(p.primaryInk)
                            .offset(x: effectivePlaying ? 0 : 0.8)
                            .frame(width: 34, height: 34)
                            .background(
                                p.primaryInk.opacity(p.darkSurface ? 0.16 : 0.10),
                                in: Circle()
                            )
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .help(effectivePlaying ? String(localized: "暂停") : String(localized: "继续播放"))

                    Button {
                        engine.stepPreviewOrLive(delta: 1)
                    } label: {
                        Image(systemName: live.isUnpairedAudiobook ? "goforward.30" : "forward.end")
                            .font(.system(size: 13, weight: .light))
                            .foregroundStyle(p.primaryInk.opacity(0.84))
                            .frame(width: 30, height: 30)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(live.isUnpairedAudiobook ? String(localized: "快进 30 秒") : String(localized: "下一句"))
                }

                // Left & right utility pills
                HStack(spacing: 6) {
                    // Convenient speed control: click for 1-tap inline preset strip, or scroll wheel to step directly!
                    Button {
                        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.18)) {
                            controller.toggleIslandSpeedStrip()
                        }
                    } label: {
                        let openFill: Color = p.darkSurface
                            ? Color.white.opacity(0.16)
                            : Color.white.opacity(0.95)
                        let openBorder: Color = p.darkSurface
                            ? Color.white.opacity(0.14)
                            : Color.black.opacity(0.08)
                        HStack(spacing: 3) {
                            Text(YYPlaybackRate.label(engine.playbackRate))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            Image(systemName: controller.islandSpeedStripOpen ? "chevron.down" : "chevron.up")
                                .font(.system(size: 7.5, weight: .semibold))
                                .opacity(0.75)
                        }
                        .foregroundStyle(controller.islandSpeedStripOpen ? p.primaryInk : p.primaryInk.opacity(0.9))
                        .padding(.horizontal, 8)
                        .frame(height: 25)
                        .background(
                            controller.islandSpeedStripOpen
                                ? openFill
                                : p.primaryInk.opacity(p.darkSurface ? 0.09 : 0.06),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                controller.islandSpeedStripOpen ? openBorder : p.borderColor,
                                lineWidth: controller.islandSpeedStripOpen ? 0.5 : 0.75
                            )
                        )
                        .shadow(
                            color: controller.islandSpeedStripOpen ? .black.opacity(p.darkSurface ? 0.22 : 0.06) : .clear,
                            radius: 1.5,
                            y: 0.5
                        )
                    }
                    .buttonStyle(.plain)
                    .onIslandScrollStep { dir in
                        engine.stepRate(delta: dir)
                    }
                    .help(String(localized: "点击展开快捷倍速条，或直接滚动滚轮调节倍速"))

                    Spacer(minLength: 8)

                    Button {
                        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.20)) {
                            controller.toggleIslandSettings()
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11.5, weight: controller.islandSettingsOpen ? .semibold : .light))
                            .foregroundStyle(controller.islandSettingsOpen ? accent : p.mutedInk)
                            .frame(width: 26, height: 26)
                            .background(
                                controller.islandSettingsOpen
                                    ? accent.opacity(p.darkSurface ? 0.18 : 0.12)
                                    : .clear,
                                in: Circle()
                            )
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "灵动岛快捷设置"))

                    Button {
                        engine.hideTemporarily()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .light))
                            .foregroundStyle(p.mutedInk)
                            .frame(width: 24, height: 24)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "隐藏灵动岛"))
                }
            }
            .frame(height: 36)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Inline 1-Tap Speed Strip (`−` · 0.8×..3.0× · `+`)

    private func inlineSpeedStrip(palette p: CaptionBackdropPalette, accent: Color) -> some View {
        let cur = engine.playbackRate
        let activeFill = p.darkSurface ? Color.white.opacity(0.16) : Color.white.opacity(0.95)
        let activeBorder = p.darkSurface ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        return HStack(spacing: 4) {
            Button {
                engine.nudgeRate(delta: -0.1)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(p.mutedInk)
                    .frame(width: 24, height: 24)
                    .background(p.primaryInk.opacity(p.darkSurface ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(String(localized: "减慢 0.1×"))

            HStack(spacing: 2) {
                ForEach(YYPlaybackRate.presets, id: \.self) { rate in
                    let selected = YYPlaybackRate.matches(rate, cur)
                    Button {
                        engine.setRate(rate)
                        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.16)) {
                            controller.closeIslandSpeedStrip()
                        }
                    } label: {
                        Text(YYPlaybackRate.label(rate))
                            .font(.system(size: 11, weight: selected ? .semibold : .regular).monospacedDigit())
                            .foregroundStyle(selected ? p.primaryInk : p.primaryInk.opacity(p.darkSurface ? 0.72 : 0.66))
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                        .fill(activeFill)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                                .strokeBorder(activeBorder, lineWidth: 0.5)
                                        )
                                        .shadow(color: .black.opacity(p.darkSurface ? 0.25 : 0.07), radius: 1.5, y: 0.5)
                                }
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }

            Button {
                engine.nudgeRate(delta: 0.1)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(p.mutedInk)
                    .frame(width: 24, height: 24)
                    .background(p.primaryInk.opacity(p.darkSurface ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(String(localized: "加快 0.1×"))
        }
        .padding(3.5)
        .background(p.primaryInk.opacity(p.darkSurface ? 0.07 : 0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(p.borderColor.opacity(0.65), lineWidth: 0.5)
        )
    }

    // MARK: - Inline Quick Settings inside Expanded Island (Restrained Yuyue Editorial Style)

    @ViewBuilder
    private func inlineQuickSettings(palette p: CaptionBackdropPalette, accent: Color) -> some View {
        let trackBg = p.primaryInk.opacity(p.darkSurface ? 0.08 : 0.055)
        let activePillBg: Color = p.darkSurface
            ? Color.white.opacity(0.17)
            : Color.white.opacity(0.92)
        let activePillBorder: Color = p.darkSurface
            ? Color.white.opacity(0.14)
            : Color.black.opacity(0.08)
        let ringColor: Color = p.darkSurface ? accent.opacity(0.85) : p.primaryInk.opacity(0.58)

        VStack(alignment: .leading, spacing: 9) {
            // Row 1: 贴合刘海 / 悬浮胶囊
            HStack(spacing: 10) {
                Text(String(localized: "顶部样式"))
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(p.mutedInk)
                    .frame(width: 48, alignment: .leading)
                islandSegmentTrack(trackBg: trackBg) {
                    islandSegmentItem(
                        String(localized: "贴合刘海"),
                        active: engine.islandShape == .notch,
                        activeBg: activePillBg,
                        activeBorder: activePillBorder,
                        palette: p
                    ) { engine.setIslandShape(.notch) }
                    islandSegmentItem(
                        String(localized: "悬浮胶囊"),
                        active: engine.islandShape == .floating,
                        activeBg: activePillBg,
                        activeBorder: activePillBorder,
                        palette: p
                    ) { engine.setIslandShape(.floating) }
                }
            }

            // Row 2: 收起时显示
            HStack(spacing: 10) {
                Text(String(localized: "收起时"))
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(p.mutedInk)
                    .frame(width: 48, alignment: .leading)
                islandSegmentTrack(trackBg: trackBg) {
                    islandSegmentItem(
                        String(localized: "单行书词"),
                        active: engine.islandCompact == .lyrics,
                        activeBg: activePillBg,
                        activeBorder: activePillBorder,
                        palette: p
                    ) { engine.setIslandCompact(.lyrics) }
                    islandSegmentItem(
                        String(localized: "仅封面与声波"),
                        active: engine.islandCompact == .minimal,
                        activeBg: activePillBg,
                        activeBorder: activePillBorder,
                        palette: p
                    ) { engine.setIslandCompact(.minimal) }
                }
            }

            // Row 3: 行数 (compact recessed segment) + 悬停展开 (quiet mini toggle switch)
            HStack(spacing: 10) {
                Text(String(localized: "行数"))
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(p.mutedInk)
                    .frame(width: 42, alignment: .leading)
                islandSegmentTrack(trackBg: trackBg) {
                    islandSegmentItem(
                        String(localized: "单行"),
                        active: engine.settings.rows <= 1,
                        activeBg: activePillBg,
                        activeBorder: activePillBorder,
                        palette: p
                    ) { engine.updateSettings { $0.rows = 1 } }
                    islandSegmentItem(
                        String(localized: "双行"),
                        active: engine.settings.rows >= 2,
                        activeBg: activePillBg,
                        activeBorder: activePillBorder,
                        palette: p
                    ) { engine.updateSettings { $0.rows = 2 } }
                }
                .frame(width: 148)

                Spacer(minLength: 8)

                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        engine.setIslandHoverExpand(!engine.islandHoverExpand)
                    }
                } label: {
                    HStack(spacing: 7) {
                        Text(String(localized: "悬停展开"))
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(p.mutedInk)
                        islandMiniSwitch(isOn: engine.islandHoverExpand, palette: p, accent: accent)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }

            // Row 4: 材质 — visual color swatch tiles (matches Yuyue QuickSheet editorial craft)
            HStack(alignment: .center, spacing: 10) {
                Text(String(localized: "材质"))
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(p.mutedInk)
                    .frame(width: 42, alignment: .leading)
                HStack(spacing: 6) {
                    ForEach([CaptionBackdropPreset.frost, .obsidian, .paper, .pine, .indigo], id: \.self) { preset in
                        let selected = engine.backdrop == preset
                        Button {
                            engine.backdrop = preset
                        } label: {
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .fill(islandSwatchPreviewFill(preset))
                                    .frame(height: 15)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                            .strokeBorder(Color.black.opacity(preset == .paper || preset == .frost ? 0.14 : 0.22), lineWidth: 0.5)
                                    )
                                Text(preset.displayName)
                                    .font(.yy(size: 9.5, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? p.primaryInk : p.mutedInk)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity)
                            .background(
                                selected ? activePillBg : trackBg.opacity(0.7),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(selected ? ringColor : .clear, lineWidth: 1.2)
                            )
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Rectangle()
                .fill(p.borderColor.opacity(0.65))
                .frame(height: 0.5)
                .padding(.top, 2)

            // Footer actions: restrained ghost links (zero chunky pills)
            HStack(spacing: 8) {
                Button {
                    controller.setIslandExpanded(false)
                    engine.setPresentationMode(.card)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 10, weight: .regular))
                        Text(String(localized: "切换为自由浮卡"))
                            .font(.yy(size: 11, weight: .medium))
                    }
                    .foregroundStyle(p.mutedInk)
                    .padding(.vertical, 3)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Button {
                    controller.closeIslandSettings()
                    engine.openCaptionSettings()
                } label: {
                    HStack(spacing: 3) {
                        Text(String(localized: "完整设置"))
                            .font(.yy(size: 11, weight: .medium))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .medium))
                    }
                    .foregroundStyle(p.primaryInk.opacity(0.88))
                    .padding(.vertical, 3)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func islandSegmentTrack<Content: View>(
        trackBg: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 2) {
            content()
        }
        .padding(2.5)
        .background(trackBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func islandSegmentItem(
        _ title: String,
        active: Bool,
        activeBg: Color,
        activeBorder: Color,
        palette p: CaptionBackdropPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.yy(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? p.primaryInk : p.mutedInk)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(activeBg)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(activeBorder, lineWidth: 0.5)
                            )
                            .shadow(
                                color: p.darkSurface ? .clear : Color.black.opacity(0.06),
                                radius: 1.5,
                                y: 1
                            )
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func islandMiniSwitch(isOn: Bool, palette p: CaptionBackdropPalette, accent: Color) -> some View {
        let onFill: Color = p.darkSurface
            ? accent.opacity(0.88)
            : Color(red: 42 / 255, green: 43 / 255, blue: 46 / 255).opacity(0.82)
        let offFill: Color = p.primaryInk.opacity(p.darkSurface ? 0.16 : 0.14)
        return ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? onFill : offFill)
                .frame(width: 30, height: 17)
            Circle()
                .fill(Color.white)
                .frame(width: 13, height: 13)
                .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
                .padding(.horizontal, 2)
        }
    }

    private func islandSwatchPreviewFill(_ preset: CaptionBackdropPreset) -> Color {
        switch preset {
        case .frost: Color(red: 238 / 255, green: 241 / 255, blue: 245 / 255)
        case .obsidian: Color(red: 22 / 255, green: 24 / 255, blue: 28 / 255)
        case .paper: Color(red: 245 / 255, green: 241 / 255, blue: 232 / 255)
        case .pine: Color(red: 24 / 255, green: 42 / 255, blue: 33 / 255)
        case .indigo: Color(red: 24 / 255, green: 33 / 255, blue: 52 / 255)
        case .custom: Color(hexCaption: engine.customBgColorHex)
        }
    }

    // MARK: - Inline Book Switcher inside Expanded Island

    @ViewBuilder
    private func inlineBookPicker(palette p: CaptionBackdropPalette, accent: Color) -> some View {
        let books = CaptionEngine.filterCatalog(engine.catalogBooks, filter: pickerFilter, query: pickerQuery)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(p.mutedInk)
                TextField(
                    "",
                    text: $pickerQuery,
                    prompt: Text(String(localized: "搜索书名或作者…"))
                        .foregroundStyle(p.mutedInk.opacity(0.88))
                )
                .textFieldStyle(.plain)
                .font(.yy(size: 12))
                .foregroundStyle(p.primaryInk)
                .tint(accent)
                if !pickerQuery.isEmpty {
                    Button { pickerQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(p.mutedInk)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(p.primaryInk.opacity(p.darkSurface ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(p.borderColor.opacity(0.65), lineWidth: 0.6)
            )
            .environment(\.colorScheme, p.darkSurface ? .dark : .light)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    pickerChip(String(localized: "全部"), filter: .all, palette: p, accent: accent)
                    pickerChip(String(localized: "在读"), filter: .reading, palette: p, accent: accent)
                    pickerChip(String(localized: "有声书"), filter: .audiobook, palette: p, accent: accent)
                    ForEach(engine.catalogCollections) { col in
                        pickerChip(col.name, filter: .collection(col.id), palette: p, accent: accent)
                    }
                }
            }

            if books.isEmpty {
                Spacer(minLength: 8)
                Text(engine.catalogBooks.isEmpty ? String(localized: "书架还没有可朗读的书") : String(localized: "没有找到匹配的书籍"))
                    .font(.yy(size: 11.5))
                    .foregroundStyle(p.mutedInk)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 8)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(books) { book in
                            let isActive = engine.activeBookID == book.id
                            let isPlayingBook = isActive && engine.isPlaying
                            Button {
                                controller.closeIslandBookPicker()
                                _ = engine.switchToBook(book.id)
                            } label: {
                                HStack(spacing: 9) {
                                    let bTone = CaptionClothTone.forKey(book.title)
                                    IslandBookCoverThumb(
                                        title: book.title,
                                        cover: Thumbnail.cached(book.coverPath, maxPixels: 120),
                                        tone: bTone,
                                        width: 22,
                                        height: 31,
                                        isSquareAudio: book.format == .audio,
                                        darkSurface: p.darkSurface
                                    )
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(book.title)
                                            .font(.yy(size: 12, weight: isActive ? .semibold : .medium))
                                            .foregroundStyle(isActive ? accent : p.primaryInk)
                                            .lineLimit(1)
                                        Text(book.metaLabel)
                                            .font(.yy(size: 10))
                                            .foregroundStyle(p.mutedInk)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: isPlayingBook ? "pause.fill" : "play.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(isActive ? accent : p.mutedInk)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    isActive ? accent.opacity(p.darkSurface ? 0.16 : 0.10) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity)
    }

    private func pickerChip(_ title: String, filter: CaptionBookFilter, palette p: CaptionBackdropPalette, accent: Color) -> some View {
        let on = pickerFilter == filter
        return Button {
            pickerFilter = (on && filter != .all) ? .all : filter
        } label: {
            Text(title)
                .font(.yy(size: 10.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? p.primaryInk : p.mutedInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                    on ? accent.opacity(p.darkSurface ? 0.24 : 0.14) : p.primaryInk.opacity(p.darkSurface ? 0.08 : 0.05),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers & Context Menu

    private func buildMetaLine(for live: CaptionLiveLine) -> String {
        if live.isUnpairedAudiobook {
            var parts: [String] = []
            if !live.timeLabel.isEmpty { parts.append(live.timeLabel) }
            if live.totalLines > 0 {
                parts.append(String(localized: "第 \(live.lineIndex + 1) / \(live.totalLines) 章"))
            }
            if let rem = live.remainingSeconds, rem > 0 {
                parts.append("−\(formatDurationShort(rem))")
            }
            return parts.joined(separator: " · ")
        }
        var parts: [String] = []
        if live.totalLines > 0 {
            parts.append(String(localized: "第 \(live.lineIndex + 1) / \(live.totalLines) 句"))
        } else if !live.seqLabel.isEmpty {
            parts.append(live.seqLabel)
        }
        if let rem = live.remainingSeconds, rem > 0 {
            let mins = max(1, Int((Double(rem) / 60.0).rounded()))
            parts.append(String(localized: "还剩 \(mins) 分钟"))
        } else if !live.timeLabel.isEmpty {
            parts.append(live.timeLabel)
        }
        return parts.isEmpty ? String(localized: "正在朗读") : parts.joined(separator: " · ")
    }

    private func formatDurationShort(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let m = s / 60
        let rem = s % 60
        return String(format: "%d:%02d", m, rem)
    }

    @ViewBuilder
    private func islandContextMenu() -> some View {
        if engine.isSessionActive {
            Button(effectivePlaying ? String(localized: "暂停朗读") : String(localized: "继续朗读")) {
                engine.togglePreviewOrLivePlay()
            }
        }
        Button(engine.isSessionActive ? String(localized: "切换书籍 / 书单…") : String(localized: "选书开始伴听…")) {
            controller.openIslandBookPicker()
        }
        Menu(String(localized: "朗读倍速 (\(YYPlaybackRate.label(engine.playbackRate)))")) {
            ForEach(YYPlaybackRate.presets, id: \.self) { rate in
                Button {
                    engine.setRate(rate)
                } label: {
                    if YYPlaybackRate.matches(rate, engine.playbackRate) {
                        Label(YYPlaybackRate.label(rate), systemImage: "checkmark")
                    } else {
                        Text(YYPlaybackRate.label(rate))
                    }
                }
            }
        }
        Divider()
        Button(engine.islandCompact == .lyrics ? String(localized: "收起时仅显示封面与声波") : String(localized: "收起时显示单行书词")) {
            engine.setIslandCompact(engine.islandCompact == .lyrics ? .minimal : .lyrics)
        }
        Button(engine.islandShape == .notch ? String(localized: "切换为悬浮胶囊") : String(localized: "切换为贴合刘海")) {
            engine.setIslandShape(engine.islandShape == .notch ? .floating : .notch)
        }
        Button(String(localized: "切换为自由浮卡")) {
            controller.setIslandExpanded(false)
            engine.setPresentationMode(.card)
        }
        Divider()
        Button(String(localized: "桌面书词完整设置…")) {
            engine.openCaptionSettings()
        }
        Button(String(localized: "隐藏灵动岛")) {
            engine.hideTemporarily()
        }
    }
}

private struct IslandFrostedBackdrop: NSViewRepresentable {
    let dark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.state = .active
        v.isEmphasized = false
        v.material = dark ? .hudWindow : .popover
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        let target: NSVisualEffectView.Material = dark ? .hudWindow : .popover
        if nsView.material != target { nsView.material = target }
        let app = NSAppearance(named: dark ? .darkAqua : .aqua)
        if nsView.appearance?.name != app?.name { nsView.appearance = app }
        nsView.state = .active
    }
}
#endif
