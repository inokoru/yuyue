import SwiftUI
#if os(iOS)
import AVFoundation
import UIKit
#else
import AppKit
#endif

/// Apple-style 16-segment pill volume capsule (`12` base segments 0–100% + hairline detent at 100% +
/// `4` loudness-boost segments 101–150%) paired with Yuyue's compact「跟随系统」toggle.
///
/// Mirrors「屏幕亮度」:
/// - Default: `followSystem = true` (100% pass-through of system media volume).
/// - Tapping or dragging anywhere on the segmented bar immediately switches off `followSystem`
///   and adjusts this book's independent volume (`0%–150%`) with magnetic snap at `100%`.
struct BookVolumeControl: View {
    let followSystem: Bool
    let volume: Float
    let onFollowSystemChange: (Bool) -> Void
    let onVolumeChange: (Float) -> Void
    let onToggleMute: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var scrubbing = false
    @State private var lastSnapped100 = false

    private let baseSegments = BookVolumeStore.baseSegments
    private let boostSegments = BookVolumeStore.boostSegments
    private let totalSegments = BookVolumeStore.totalSegments
    private let tint = YYTint.standard

    private var clamped: Float { BookVolumeStore.clamp(volume) }
    private var pct: Int { Int((clamped * 100).rounded()) }
    private var isMuted: Bool { !followSystem && pct == 0 }
    private var isBoosted: Bool { !followSystem && pct > 100 }

    private var systemFraction: Float {
        #if os(iOS)
        let v = AVAudioSession.sharedInstance().outputVolume
        return v.isNaN ? 0.75 : min(1, max(0, v))
        #else
        return 0.75
        #endif
    }

    private var visualLevel: Float { followSystem ? systemFraction : clamped }

    private var boostColor: Color {
        scheme == .dark
            ? Color(red: 0.878, green: 0.643, blue: 0.388) // #E0A463
            : Color(red: 0.718, green: 0.431, blue: 0.133) // #B76E22
    }

    private var speakerSymbol: String {
        if isMuted || visualLevel <= 0.005 { return "speaker.slash.fill" }
        if visualLevel <= 0.34 { return "speaker.wave.1.fill" }
        if visualLevel <= 0.72 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func triggerDetentHaptic() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #else
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        #endif
    }

    private func applyBarRatio(_ ratio: Float) {
        let next = BookVolumeStore.volumeFromBarRatio(ratio, snapTo100: true)
        let at100 = Int((next * 100).rounded()) == 100
        if at100, !lastSnapped100 { triggerDetentHaptic() }
        lastSnapped100 = at100
        onVolumeChange(next)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Header row: 音量 [68% / 135% 响度增强] ---- 跟随系统 [mini switch]
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("音量")
                        .font(.yy(size: 11.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    if !followSystem {
                        Text(pct == 0 ? String(localized: "静音") : "\(pct)%")
                            .font(.yy(size: 15.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(pct == 0 ? YYColor.t3 : YYColor.t1)
                        if isBoosted {
                            Text("响度增强")
                                .font(.yy(size: 10, weight: .medium))
                                .foregroundStyle(tint.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(tint.accentSoft, in: .rect(cornerRadius: 5))
                                .fixedSize()
                        }
                    }
                }
                Spacer()
                Button {
                    onFollowSystemChange(!followSystem)
                } label: {
                    HStack(spacing: 6) {
                        Text("跟随系统")
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(followSystem ? YYColor.t1 : YYColor.t2)
                        VolumeMiniSwitch(
                            isOn: followSystem,
                            onTrack: scheme == .dark ? Color.white.opacity(0.36) : YYColor.t1,
                            offTrack: YYColor.line
                        )
                    }
                    .padding(.vertical, 2)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("音量跟随系统"))
                .accessibilityValue(Text(followSystem ? String(localized: "开") : String(localized: "关")))
            }
            .padding(.horizontal, 2)

            // Full-pill 12 | 4 Apple volume capsule
            HStack(spacing: 10) {
                Button {
                    onToggleMute()
                } label: {
                    Image(systemName: speakerSymbol)
                        .font(.system(size: 14.5, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(followSystem || isMuted ? YYColor.t3 : (isBoosted ? boostColor : YYColor.t1))
                        .frame(width: 24, height: 24)
                        .contentShape(.circle)
                }
                .buttonStyle(YYPressStyle(scale: 0.9))
                .accessibilityLabel(Text(isMuted ? String(localized: "恢复声音") : String(localized: "静音")))

                segmentedTrack
            }
            .padding(.leading, 12)
            .padding(.trailing, 15)
            #if os(iOS)
            .frame(height: 44)
            #else
            .frame(height: 38)
            #endif
            .background(YYColor.inset, in: .capsule)
            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
            .scaleEffect(scrubbing ? 1.01 : 1.0)
            .animation(YYMotion.quick, value: scrubbing)
        }
    }

    private var segmentedTrack: some View {
        let activeColor: Color = followSystem
            ? YYColor.t3.opacity(0.48)
            : (isMuted ? YYColor.t3 : tint.fill)
        let emptyColor: Color = YYColor.t1.opacity(scheme == .dark ? 0.14 : 0.10)
        let dividerColor: Color = (!followSystem && pct == 100) ? tint.accent : YYColor.t3.opacity(0.45)
        let barH: CGFloat = scrubbing ? 6.5 : 5.0

        return GeometryReader { g in
            Canvas { ctx, size in
                let gap: CGFloat = 2
                let detentSlot: CGFloat = 5
                let innerR: CGFloat = 1.5
                let capR = barH / 2
                let totalGaps = gap * CGFloat(totalSegments - 2) + detentSlot
                let segW = max(1, (size.width - totalGaps) / CGFloat(totalSegments))
                let y = (size.height - barH) / 2

                let baseProgress = CGFloat(min(1, max(0, visualLevel))) * CGFloat(baseSegments)
                let boostProgress: CGFloat = followSystem
                    ? 0
                    : CGFloat(min(0.5, max(0, visualLevel - 1))) / 0.5 * CGFloat(boostSegments)

                var cursorX: CGFloat = 0
                for i in 0 ..< totalSegments {
                    if i == baseSegments {
                        // Crisp 100% magnetic detent hairline divider between base and boost
                        let divX = cursorX - gap + detentSlot / 2
                        let divH: CGFloat = 11
                        let divY = (size.height - divH) / 2
                        var line = Path()
                        line.move(to: CGPoint(x: divX, y: divY))
                        line.addLine(to: CGPoint(x: divX, y: divY + divH))
                        ctx.stroke(line, with: .color(dividerColor), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                        cursorX = cursorX - gap + detentSlot
                    }

                    let x = cursorX
                    let leftR = i == 0 ? capR : innerR
                    let rightR = i == totalSegments - 1 ? capR : innerR
                    let rect = CGRect(x: x, y: y, width: segW, height: barH)
                    let bg = Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(
                        topLeading: leftR,
                        bottomLeading: leftR,
                        bottomTrailing: rightR,
                        topTrailing: rightR
                    ))
                    ctx.fill(bg, with: .color(emptyColor))

                    let isBoostSeg = i >= baseSegments
                    let segFill: CGFloat = if !isBoostSeg {
                        min(1, max(0, baseProgress - CGFloat(i)))
                    } else {
                        min(1, max(0, boostProgress - CGFloat(i - baseSegments)))
                    }
                    if segFill > 0.005 {
                        let fillW = segW * segFill
                        let fillRightR = segFill >= 0.99 ? rightR : min(innerR, fillW / 2)
                        let fillRect = CGRect(x: x, y: y, width: fillW, height: barH)
                        let fg = Path(roundedRect: fillRect, cornerRadii: RectangleCornerRadii(
                            topLeading: leftR,
                            bottomLeading: leftR,
                            bottomTrailing: fillRightR,
                            topTrailing: fillRightR
                        ))
                        ctx.fill(fg, with: .color(isBoostSeg ? boostColor : activeColor))
                    }

                    cursorX += segW + gap
                }
            }
            .contentShape(.rect)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !scrubbing { scrubbing = true }
                        let ratio = Float(min(1, max(0, value.location.x / max(1, g.size.width))))
                        applyBarRatio(ratio)
                    }
                    .onEnded { _ in
                        scrubbing = false
                    }
            )
            .onTapGesture(count: 2) {
                lastSnapped100 = true
                onVolumeChange(1.0)
            }
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel(Text("音量"))
        .accessibilityValue(Text(followSystem ? String(localized: "跟随系统") : (pct == 0 ? String(localized: "静音") : "\(pct)%")))
        .accessibilityAdjustableAction { direction in
            let step: Float = 0.08
            let base = followSystem ? systemFraction : clamped
            switch direction {
            case .increment: onVolumeChange(min(BookVolumeStore.maxVolume, base + step))
            case .decrement: onVolumeChange(max(0, base - step))
            @unknown default: break
            }
        }
    }
}

/// Lightweight entry button for `BookVolumeControl` (iOS top bar & macOS toolbar).
///
/// - Default (`followSystem == true`): quiet speaker icon.
/// - Custom (`followSystem == false`): soft-accent capsule showing speaker icon + `125%` / `静音`.
struct BookVolumeButton: View {
    let followSystem: Bool
    let volume: Float
    var active: Bool = false
    let action: () -> Void

    #if os(macOS)
    @State private var hovering = false
    #endif

    private var tint: YYTint { YYTint.standard }
    private var clamped: Float { BookVolumeStore.clamp(volume) }
    private var pct: Int { Int((clamped * 100).rounded()) }
    private var custom: Bool { !followSystem }
    private var isMuted: Bool { custom && pct == 0 }

    private var symbol: String {
        if isMuted { return "speaker.slash" }
        if !custom { return "speaker.wave.2" }
        if clamped <= 0.34 { return "speaker.wave.1" }
        if clamped <= 0.72 { return "speaker.wave.2" }
        return "speaker.wave.3"
    }

    private var stateText: String {
        if followSystem { return String(localized: "跟随系统") }
        return isMuted ? String(localized: "静音") : "\(pct)%"
    }

    var body: some View {
        #if os(macOS)
        Button(action: action) {
            Group {
                if custom {
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                            .font(.yy(size: 13.5, weight: .semibold))
                        Text(isMuted ? String(localized: "静音") : "\(pct)%")
                            .font(.yy(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(tint.accent)
                    .padding(.horizontal, 9)
                    .frame(height: MacToolbar.toolHeight)
                    .background(tint.accentSoft, in: .capsule)
                } else {
                    Image(systemName: symbol)
                        .font(.yy(size: 15, weight: .medium))
                        .foregroundStyle(active ? tint.accent : YYColor.t1.opacity(hovering ? 1.0 : 0.82))
                        .frame(width: MacToolbar.toolWidth, height: MacToolbar.toolHeight)
                        .background(active ? tint.accentSoft : (hovering ? YYColor.t1.opacity(0.06) : .clear), in: .capsule)
                }
            }
            .contentShape(.capsule)
            .animation(YYMotion.quick, value: active)
            .animation(YYMotion.quick, value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, MacToolbar.capsulePadX)
        .frame(height: MacToolbar.capsuleHeight)
        .yyGlass(Capsule(), fill: YYColor.glass, line: YYColor.line, shadow: 0.06, radius: 7, interactive: true)
        .accessibilityLabel(Text("音量"))
        .accessibilityValue(Text(stateText))
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("\(String(localized: "音量")) · \(stateText)")
        #else
        Button(action: action) {
            Group {
                if custom {
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(isMuted ? String(localized: "静音") : "\(pct)%")
                            .font(.yy(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(tint.accent)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(tint.accentSoft, in: .capsule)
                    .frame(minHeight: 40)
                    .contentShape(.rect)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(active ? tint.accent : YYColor.t1)
                        .frame(width: 40, height: 40)
                        .background(active ? tint.accentSoft : .clear, in: .circle)
                        .contentShape(.circle)
                }
            }
        }
        .buttonStyle(YYPressStyle(scale: 0.92))
        .accessibilityLabel(Text("音量"))
        .accessibilityValue(Text(stateText))
        #endif
    }
}

/// Compact 34×20pt switch matching MacMoreMiniSwitch / Android MoreMiniSwitch.
private struct VolumeMiniSwitch: View {
    let isOn: Bool
    let onTrack: Color
    let offTrack: Color

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? onTrack : offTrack)
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.14), radius: 1, y: 0.5)
                .frame(width: 16, height: 16)
                .padding(2)
        }
        .frame(width: 34, height: 20)
        .animation(YYMotion.quick, value: isOn)
    }
}
