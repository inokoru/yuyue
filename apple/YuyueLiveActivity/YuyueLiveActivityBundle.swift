import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct YuyueLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        YuyueCaptionLiveActivityWidget()
    }
}

// MARK: - Baseline Visual Primitives (Matches Yuyue v0.29 Confirmed Prototype, Zero Highlight)

private enum LiveActivityClothPalette {
    static let tones: [(bg: Color, ink: Color)] = [
        (Color(red: 26 / 255, green: 36 / 255, blue: 29 / 255), Color(red: 236 / 255, green: 234 / 255, blue: 225 / 255)),
        (Color(red: 207 / 255, green: 196 / 255, blue: 182 / 255), Color(red: 30 / 255, green: 26 / 255, blue: 22 / 255)),
        (Color(red: 39 / 255, green: 50 / 255, blue: 61 / 255), Color(red: 238 / 255, green: 240 / 255, blue: 243 / 255)),
        (Color(red: 66 / 255, green: 30 / 255, blue: 34 / 255), Color(red: 242 / 255, green: 235 / 255, blue: 224 / 255)),
        (Color(red: 38 / 255, green: 40 / 255, blue: 45 / 255), Color(red: 238 / 255, green: 239 / 255, blue: 242 / 255)),
    ]

    static func resolve(_ index: Int) -> (bg: Color, ink: Color) {
        let safe = ((index % tones.count) + tones.count) % tones.count
        return tones[safe]
    }

    static func accentColor(hex: String) -> Color {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        if clean.count == 6, let v = UInt64(clean, radix: 16) {
            return Color(
                red: Double((v >> 16) & 0xFF) / 255.0,
                green: Double((v >> 8) & 0xFF) / 255.0,
                blue: Double(v & 0xFF) / 255.0
            )
        }
        return Color(red: 159 / 255, green: 211 / 255, blue: 174 / 255) // Baseline #9FD3AE
    }
}

private struct LiveActivityBookCover: View {
    let monogram: String
    let toneIndex: Int
    let width: CGFloat
    let height: CGFloat
    let isSquareAudio: Bool

    var body: some View {
        let tone = LiveActivityClothPalette.resolve(toneIndex)
        let radius: CGFloat = isSquareAudio ? 5 : 3.5
        ZStack(alignment: .leading) {
            tone.bg
            Text(monogram.isEmpty ? "语" : monogram)
                .font(.system(size: width < 18 ? 6 : 9, weight: .medium, design: .serif))
                .foregroundStyle(tone.ink.opacity(0.92))
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !isSquareAudio {
                Rectangle()
                    .fill(Color.black.opacity(0.24))
                    .frame(width: 0.75)
                    .padding(.leading, max(2, width * 0.14))
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
        )
    }
}

private struct LiveActivityEqualizer: View {
    let playing: Bool
    let tint: Color
    var height: CGFloat = 12

    var body: some View {
        let ratios: [CGFloat] = playing ? [0.46, 1.0, 0.72, 0.36] : [0.28, 0.36, 0.30, 0.24]
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<4, id: \.self) { i in
                Capsule()
                    .fill(tint.opacity(playing ? 0.95 : 0.45))
                    .frame(width: 2, height: max(2.5, height * ratios[i]))
            }
        }
        .frame(height: height)
    }
}

private struct LiveActivityTickBar: View {
    let currentIndex: Int
    let totalLines: Int
    let accent: Color

    var body: some View {
        let total = max(1, totalLines)
        let tickCount = min(24, total)
        let activeTick: Int = {
            if total <= tickCount { return max(0, min(tickCount - 1, currentIndex)) }
            let ratio = Double(max(0, min(total - 1, currentIndex))) / Double(max(1, total - 1))
            return Int((ratio * Double(tickCount - 1)).rounded())
        }()

        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<tickCount, id: \.self) { i in
                let isCurrent = i == activeTick
                let isDone = i < activeTick
                RoundedRectangle(cornerRadius: isCurrent ? 2 : 1.5, style: .continuous)
                    .fill(isCurrent ? accent : (isDone ? Color.white.opacity(0.88) : Color.white.opacity(0.24)))
                    .frame(maxWidth: .infinity)
                    .frame(height: isCurrent ? 8 : 3)
            }
        }
        .frame(height: 10)
    }
}

private struct LiveActivityAudiobookBar: View {
    let chapterIndex: Int
    let weights: [Double]
    let progress: Double
    let accent: Color

    var body: some View {
        let slice = weights.isEmpty ? [1.0] : weights
        let cur = max(0, min(slice.count - 1, chapterIndex))
        let sum = max(1.0, slice.reduce(0, +))
        GeometryReader { geo in
            let gap: CGFloat = 2.5
            let usable = max(20, geo.size.width - gap * CGFloat(max(0, slice.count - 1)))
            HStack(spacing: gap) {
                ForEach(0..<slice.count, id: \.self) { i in
                    let w = max(5, usable * CGFloat(slice[i] / sum))
                    let fill: CGFloat = i < cur ? 1.0 : (i == cur ? CGFloat(max(0.06, min(1.0, progress))) : 0.0)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.16))
                        if fill > 0 {
                            Capsule()
                                .fill(i == cur ? accent : Color.white.opacity(0.45))
                                .frame(width: w * fill)
                        }
                    }
                    .frame(width: w, height: i == cur ? 4 : 3)
                }
            }
        }
        .frame(height: 8)
    }
}

private struct LiveActivityControlsRow: View {
    let state: YuyueCaptionActivityAttributes.ContentState
    let accent: Color

    var body: some View {
        ZStack {
            // Centered 3 restrained buttons (NO 划线 button)
            HStack(spacing: 16) {
                Button(intent: CaptionPreviousSentenceIntent()) {
                    Image(systemName: state.isUnpairedAudiobook ? "gobackward.15" : "backward.end")
                        .font(.system(size: 13, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)

                Button(intent: CaptionTogglePlayIntent()) {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white)
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)

                Button(intent: CaptionNextSentenceIntent()) {
                    Image(systemName: state.isUnpairedAudiobook ? "goforward.30" : "forward.end")
                        .font(.system(size: 13, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }

            // Left: Convenient 1-tap `− · 1.2× · +` speed switcher directly on Lock Screen & Dynamic Island
            HStack {
                HStack(spacing: 2) {
                    Button(intent: CaptionStepRateIntent(delta: -1)) {
                        Text("−")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
                            .frame(width: 20, height: 24)
                    }
                    .buttonStyle(.plain)

                    Button(intent: CaptionCycleRateIntent()) {
                        Text(state.rateLabel)
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(accent)
                            .padding(.horizontal, 4)
                            .frame(height: 24)
                    }
                    .buttonStyle(.plain)

                    Button(intent: CaptionStepRateIntent(delta: 1)) {
                        Text("+")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
                            .frame(width: 20, height: 24)
                    }
                    .buttonStyle(.plain)
                }
                .background(Color.white.opacity(0.10), in: Capsule())

                Spacer(minLength: 8)
            }
        }
        .frame(height: 34)
    }
}

// MARK: - Live Activity Widget Configuration

struct YuyueCaptionLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: YuyueCaptionActivityAttributes.self) { context in
            // Lock Screen / StandBy `.la` Banner
            let state = context.state
            let accent = LiveActivityClothPalette.accentColor(hex: state.accentHex)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    LiveActivityBookCover(
                        monogram: state.coverMonogram,
                        toneIndex: state.coverToneIndex,
                        width: state.isUnpairedAudiobook ? 34 : 28,
                        height: state.isUnpairedAudiobook ? 34 : 40,
                        isSquareAudio: state.isUnpairedAudiobook
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headerText(for: state))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.94))
                            .lineLimit(1)
                        Text(metaText(for: state))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.60))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    LiveActivityEqualizer(playing: state.isPlaying, tint: accent, height: 12)
                }

                Text(state.text)
                    .font(.system(size: 14.5, weight: .medium, design: .serif))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineSpacing(3)
                    .lineLimit(2)

                if !state.subText.isEmpty {
                    Text(state.subText)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .lineLimit(1)
                }

                if state.isUnpairedAudiobook {
                    LiveActivityAudiobookBar(
                        chapterIndex: state.lineIndex,
                        weights: state.chapterWeights,
                        progress: state.chapterProgress,
                        accent: accent
                    )
                } else if state.totalLines > 0 {
                    LiveActivityTickBar(
                        currentIndex: state.lineIndex,
                        totalLines: state.totalLines,
                        accent: accent
                    )
                }

                LiveActivityControlsRow(state: state, accent: accent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .activityBackgroundTint(Color(red: 14 / 255, green: 17 / 255, blue: 15 / 255).opacity(0.92))
            .activitySystemActionForegroundColor(accent)
        } dynamicIsland: { context in
            let state = context.state
            let accent = LiveActivityClothPalette.accentColor(hex: state.accentHex)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LiveActivityBookCover(
                        monogram: state.coverMonogram,
                        toneIndex: state.coverToneIndex,
                        width: state.isUnpairedAudiobook ? 32 : 26,
                        height: state.isUnpairedAudiobook ? 32 : 38,
                        isSquareAudio: state.isUnpairedAudiobook
                    )
                    .padding(.leading, 4)
                    .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    LiveActivityEqualizer(playing: state.isPlaying, tint: accent, height: 12)
                        .padding(.trailing, 6)
                        .padding(.top, 8)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headerText(for: state))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.94))
                            .lineLimit(1)
                        Text(metaText(for: state))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.60))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(state.text)
                            .font(.system(size: 14, weight: .medium, design: .serif))
                            .foregroundStyle(Color.white.opacity(0.95))
                            .lineSpacing(2.5)
                            .lineLimit(2)

                        if state.isUnpairedAudiobook {
                            LiveActivityAudiobookBar(
                                chapterIndex: state.lineIndex,
                                weights: state.chapterWeights,
                                progress: state.chapterProgress,
                                accent: accent
                            )
                        } else if state.totalLines > 0 {
                            LiveActivityTickBar(
                                currentIndex: state.lineIndex,
                                totalLines: state.totalLines,
                                accent: accent
                            )
                        }

                        LiveActivityControlsRow(state: state, accent: accent)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                }
            } compactLeading: {
                LiveActivityBookCover(
                    monogram: state.coverMonogram,
                    toneIndex: state.coverToneIndex,
                    width: state.isUnpairedAudiobook ? 16 : 13,
                    height: state.isUnpairedAudiobook ? 16 : 19,
                    isSquareAudio: state.isUnpairedAudiobook
                )
                .padding(.leading, 2)
            } compactTrailing: {
                LiveActivityEqualizer(playing: state.isPlaying, tint: accent, height: 11)
                    .padding(.trailing, 2)
            } minimal: {
                LiveActivityBookCover(
                    monogram: state.coverMonogram,
                    toneIndex: state.coverToneIndex,
                    width: state.isUnpairedAudiobook ? 14 : 11,
                    height: state.isUnpairedAudiobook ? 14 : 16,
                    isSquareAudio: state.isUnpairedAudiobook
                )
            }
            .keylineTint(accent.opacity(0.55))
        }
    }

    private func headerText(for state: YuyueCaptionActivityAttributes.ContentState) -> String {
        if state.chapterTitle.isEmpty { return state.bookTitle }
        return "\(state.bookTitle) · \(state.chapterTitle)"
    }

    private func metaText(for state: YuyueCaptionActivityAttributes.ContentState) -> String {
        if state.isUnpairedAudiobook {
            var parts: [String] = []
            if !state.timeLabel.isEmpty { parts.append(state.timeLabel) }
            if state.totalLines > 0 {
                parts.append(String(localized: "第 \(state.lineIndex + 1) / \(state.totalLines) 章"))
            }
            if state.remainingMinutes > 0 {
                parts.append(String(localized: "还剩 \(state.remainingMinutes) 分钟"))
            }
            return parts.joined(separator: " · ")
        }
        var parts: [String] = []
        if state.totalLines > 0 {
            parts.append(String(localized: "第 \(state.lineIndex + 1) / \(state.totalLines) 句"))
        }
        if state.remainingMinutes > 0 {
            parts.append(String(localized: "还剩 \(state.remainingMinutes) 分钟"))
        } else if !state.timeLabel.isEmpty {
            parts.append(state.timeLabel)
        }
        return parts.isEmpty ? String(localized: "正在伴听") : parts.joined(separator: " · ")
    }
}
