import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import YuyueCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Shared visual primitives for Yuyue's warm-paper Podcast interface:
/// - Warm-paper surfaces (`#EFECE4` typographic covers, `#E2DCD2` hairline rules, pure `#FFFFFF` cards
///   with `0.5px` ring + soft shadow instead of heavy borders).
/// - Borderless warm-paper primary pills (`tint.soft` fill + `tint.accent` ink, zero harsh outline).
/// - Refined Songti / Georgia medium-weight editorial typography.
enum PodcastStyle {
    /// Warm inner book-leaf surface inside stationery cards (`#FAF8F3` in light, muted charcoal in dark).
    static func leafSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(yy: YYRGBA(28, 27, 24)) : Color(yy: YYRGBA(250, 248, 243))
    }

    /// Subtle 0.5pt pill hairline ring.
    static func pillBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color(yy: YYRGBA(60, 50, 38, 0.16))
    }

    /// Soft shadow under porcelain white pills and circular icon buttons.
    static func pillShadow(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.32) : Color(yy: YYRGBA(30, 24, 18, 0.06))
    }

    /// Airy delicate active-row tint wash across all Yuyue tints.
    static func rowTintWash(_ tint: YYTint, _ scheme: ColorScheme) -> Color {
        tint.accent.opacity(scheme == .dark ? 0.14 : 0.095)
    }

    /// Soft hairline accent ring (28% accent).
    static func accentRing(_ tint: YYTint, _ scheme: ColorScheme) -> Color {
        tint.accent.opacity(scheme == .dark ? 0.36 : 0.28)
    }

    #if os(macOS)
    private static let hasSongtiLight = NSFont(name: "STSongti-SC-Light", size: 12) != nil
    private static let hasSongtiRegular = NSFont(name: "STSongti-SC-Regular", size: 12) != nil
    #elseif os(iOS)
    private static let hasSongtiLight = UIFont(name: "STSongti-SC-Light", size: 12) != nil
    private static let hasSongtiRegular = UIFont(name: "STSongti-SC-Regular", size: 12) != nil
    #endif

    /// Refined Songti serif for editorial headings and literary excerpts.
    /// macOS `Songti SC` ships Light/Regular/Bold/Black — `.semibold` jumps to heavy Bold,
    /// so `STSongti-SC-Regular` / `STSongti-SC-Light` preserves delicate bookroom typography.
    static func songti(_ size: CGFloat, light: Bool = false) -> SwiftUI.Font {
        let s = size * TextScale.shared.factor
        #if os(macOS) || os(iOS)
        if light ? hasSongtiLight : hasSongtiRegular {
            return .custom(light ? "STSongti-SC-Light" : "STSongti-SC-Regular", fixedSize: s)
        }
        #endif
        return YYUI.serif(size, .regular)
    }

    /// Delicate stationery hairline.
    static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.085) : Color(yy: YYRGBA(45, 40, 34, 0.095))
    }

    /// Ultra-soft row divider.
    static func softDivider(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.05) : Color(yy: YYRGBA(45, 40, 34, 0.06))
    }

    /// Refined editorial serif for excerpts and clips.
    static func editorialFont(for text: String, size: CGFloat, weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
        songti(size, light: false)
    }
}

/// Thin-stroke geometric icons for Podcast navigation and controls.
enum PodcastGlyph: Sendable {
    case allGrid
    case openBook
    case waves
    case weekly
    case roundtable
    case vocab
    case link
    case bookmark
    case bookmarkFilled
    case waveform
    case transcriptLines
    case plus
    case refresh
    case xmark
    case chevronDown
    case trash
    case subscriptionsList
}

struct PodcastGlyphView: View {
    let glyph: PodcastGlyph
    var size: CGFloat = 15
    var lineWidth: CGFloat = 1.45

    var body: some View {
        Group {
            switch glyph {
            case .bookmarkFilled:
                PodcastGlyphPath(glyph: .bookmark)
                    .fill(style: FillStyle(eoFill: false))
                    .overlay(
                        PodcastGlyphPath(glyph: .bookmark)
                            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    )
            default:
                PodcastGlyphPath(glyph: glyph)
                    .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
    }
}

private nonisolated struct PodcastGlyphPath: Shape {
    let glyph: PodcastGlyph

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let sx = rect.width / 16
        let sy = rect.height / 16
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        switch glyph {
        case .allGrid:
            for (x, y) in [(2.5, 2.5), (9.1, 2.5), (2.5, 9.1), (9.1, 9.1)] {
                p.addRoundedRect(
                    in: CGRect(x: rect.minX + x * sx, y: rect.minY + y * sy, width: 4.4 * sx, height: 4.4 * sy),
                    cornerSize: CGSize(width: 1.0 * sx, height: 1.0 * sy)
                )
            }
        case .openBook:
            // Open book left & right pages + center spine
            p.move(to: pt(2.4, 4.2))
            p.addQuadCurve(to: pt(8, 4.8), control: pt(5.4, 3.4))
            p.addQuadCurve(to: pt(13.6, 4.2), control: pt(10.6, 3.4))
            p.addLine(to: pt(13.6, 12.1))
            p.addQuadCurve(to: pt(8, 12.7), control: pt(10.6, 11.3))
            p.addQuadCurve(to: pt(2.4, 12.1), control: pt(5.4, 11.3))
            p.closeSubpath()
            p.move(to: pt(8, 4.8))
            p.addLine(to: pt(8, 12.7))
        case .waves:
            p.move(to: pt(2.5, 6.2))
            p.addQuadCurve(to: pt(8.0, 6.2), control: pt(5.2, 4.4))
            p.addQuadCurve(to: pt(13.5, 6.2), control: pt(10.8, 8.0))
            p.move(to: pt(2.5, 10.2))
            p.addQuadCurve(to: pt(8.0, 10.2), control: pt(5.2, 8.4))
            p.addQuadCurve(to: pt(13.5, 10.2), control: pt(10.8, 12.0))
        case .weekly:
            p.move(to: pt(3, 4.5)); p.addLine(to: pt(13, 4.5))
            p.move(to: pt(3, 8)); p.addLine(to: pt(10, 8))
            p.move(to: pt(3, 11.5)); p.addLine(to: pt(8, 11.5))
            p.addEllipse(in: CGRect(x: rect.minX + 10 * sx, y: rect.minY + 8.5 * sy, width: 4 * sx, height: 4 * sy))
        case .roundtable:
            p.addEllipse(in: CGRect(x: rect.minX + 2.7 * sx, y: rect.minY + 4.9 * sy, width: 6.2 * sx, height: 6.2 * sy))
            p.addEllipse(in: CGRect(x: rect.minX + 7.1 * sx, y: rect.minY + 4.9 * sy, width: 6.2 * sx, height: 6.2 * sy))
        case .vocab:
            // 文 on left
            p.move(to: pt(2.6, 4.6)); p.addLine(to: pt(7.8, 4.6))
            p.move(to: pt(5.2, 3.0)); p.addLine(to: pt(5.2, 4.6))
            p.move(to: pt(7.0, 4.6))
            p.addQuadCurve(to: pt(3.2, 11.4), control: pt(6.2, 8.6))
            p.move(to: pt(4.2, 6.4))
            p.addQuadCurve(to: pt(7.8, 11.0), control: pt(5.6, 9.2))
            // A on right
            p.move(to: pt(9.5, 12.2)); p.addLine(to: pt(11.6, 5.4)); p.addLine(to: pt(13.7, 12.2))
            p.move(to: pt(10.3, 10.0)); p.addLine(to: pt(12.9, 10.0))
        case .link:
            // Interlocking diagonal links
            p.move(to: pt(6.6, 9.4)); p.addLine(to: pt(9.4, 6.6))
            p.move(to: pt(5.3, 7.6))
            p.addLine(to: pt(3.8, 9.1))
            p.addCurve(to: pt(7.0, 12.3), control1: pt(2.5, 10.4), control2: pt(5.7, 13.6))
            p.addLine(to: pt(8.5, 10.8))
            p.move(to: pt(10.7, 8.4))
            p.addLine(to: pt(12.2, 6.9))
            p.addCurve(to: pt(9.0, 3.7), control1: pt(13.5, 5.6), control2: pt(10.3, 2.4))
            p.addLine(to: pt(7.5, 5.2))
        case .bookmark, .bookmarkFilled:
            p.move(to: pt(4.6, 3.0))
            p.addLine(to: pt(11.4, 3.0))
            p.addQuadCurve(to: pt(12.2, 3.8), control: pt(12.2, 3.0))
            p.addLine(to: pt(12.2, 13.2))
            p.addLine(to: pt(8.0, 10.4))
            p.addLine(to: pt(3.8, 13.2))
            p.addLine(to: pt(3.8, 3.8))
            p.addQuadCurve(to: pt(4.6, 3.0), control: pt(3.8, 3.0))
            p.closeSubpath()
        case .waveform:
            for (x, y0, y1) in [(2.8, 6.6, 9.4), (5.4, 4.0, 12.0), (8.0, 5.4, 10.6), (10.6, 3.2, 12.8), (13.2, 6.2, 9.8)] {
                p.move(to: pt(x, y0)); p.addLine(to: pt(x, y1))
            }
        case .transcriptLines:
            p.move(to: pt(3.0, 4.8)); p.addLine(to: pt(13.0, 4.8))
            p.move(to: pt(3.0, 8.0)); p.addLine(to: pt(10.6, 8.0))
            p.move(to: pt(3.0, 11.2)); p.addLine(to: pt(8.4, 11.2))
        case .plus:
            p.move(to: pt(8, 3.2)); p.addLine(to: pt(8, 12.8))
            p.move(to: pt(3.2, 8)); p.addLine(to: pt(12.8, 8))
        case .refresh:
            p.addArc(center: pt(8, 8), radius: 4.7 * sx, startAngle: .degrees(-45), endAngle: .degrees(260), clockwise: false)
            p.move(to: pt(11.2, 3.2)); p.addLine(to: pt(11.6, 5.6)); p.addLine(to: pt(9.2, 5.4))
        case .xmark:
            p.move(to: pt(4.5, 4.5)); p.addLine(to: pt(11.5, 11.5))
            p.move(to: pt(11.5, 4.5)); p.addLine(to: pt(4.5, 11.5))
        case .chevronDown:
            p.move(to: pt(4.2, 6.2)); p.addLine(to: pt(8.0, 10.0)); p.addLine(to: pt(11.8, 6.2))
        case .trash:
            p.move(to: pt(3.2, 4.6)); p.addLine(to: pt(12.8, 4.6))
            p.move(to: pt(6.2, 4.6)); p.addLine(to: pt(6.2, 3.2)); p.addLine(to: pt(9.8, 3.2)); p.addLine(to: pt(9.8, 4.6))
            p.move(to: pt(4.5, 4.6)); p.addLine(to: pt(5.1, 12.8)); p.addLine(to: pt(10.9, 12.8)); p.addLine(to: pt(11.5, 4.6))
        case .subscriptionsList:
            p.move(to: pt(5.5, 4.4)); p.addLine(to: pt(13.0, 4.4))
            p.move(to: pt(5.5, 8.0)); p.addLine(to: pt(13.0, 8.0))
            p.move(to: pt(5.5, 11.6)); p.addLine(to: pt(13.0, 11.6))
            p.move(to: pt(2.8, 4.4)); p.addLine(to: pt(3.3, 4.4))
            p.move(to: pt(2.8, 8.0)); p.addLine(to: pt(3.3, 8.0))
            p.move(to: pt(2.8, 11.6)); p.addLine(to: pt(3.3, 11.6))
        }
        return p
    }
}

// MARK: - Harmonized Yuyue Stationery & Circular Controls (Shared Mac + iPhone)

/// Crisp 0.5pt stationery white card used for Podcast groups and the tabletop listening readout.
struct PodcastStationeryCard<Content: View>: View {
    var cornerRadius: CGFloat = 13
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(PodcastStyle.hairline(scheme), lineWidth: 0.5)
            )
            .shadow(
                color: scheme == .dark ? Color.black.opacity(0.24) : Color(yy: YYRGBA(36, 32, 26, 0.035)),
                radius: 2,
                y: 1
            )
    }
}

/// Tactile stationery button (`细笔清框`, `9pt` continuous radius — matches full-app button chrome).
struct PodcastPaperPill: View {
    let title: String
    var symbol: String? = nil
    var glyph: PodcastGlyph? = nil
    var accent = false
    var selected = false
    var height: CGFloat = 26
    var horizontalPadding: CGFloat = 11
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    var body: some View {
        let role: YYPillChrome.Role = selected ? .selected : (accent ? .primary : .secondary)
        let fg: Color = (selected || accent)
            ? YYPillLift.primaryInk(tint: tint, scheme: scheme)
            : YYColor.t1
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let glyph {
                    PodcastGlyphView(glyph: glyph, size: 11.5, lineWidth: 1.4)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .medium))
                }
                Text(title)
                    .font(.yy(size: 11.5, weight: selected ? .semibold : (accent ? .medium : .regular)))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(fg)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
        }
        .buttonStyle(YYPillChrome(role: role))
    }
}

/// Tactile circular icon button (`32pt` top-right, `36pt` right-edge drawer, `40pt` desk quick-launch).
struct PodcastCircleIconButton: View {
    var symbol: String? = nil
    var glyph: PodcastGlyph? = nil
    var size: CGFloat = 32
    var iconSize: CGFloat? = nil
    var active = false
    var accent = false
    var showDot = false
    var accessibilityLabel: String = ""
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    var body: some View {
        let tinted = active || accent
        let glyphSize = iconSize ?? size * 0.43
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let glyph {
                        PodcastGlyphView(glyph: glyph, size: glyphSize, lineWidth: 1.45)
                    } else if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: glyphSize, weight: .medium))
                    }
                }
                .foregroundStyle(tinted ? tint.accent : YYColor.t2)
                .frame(width: size, height: size)
                .background(
                    Circle().fill(tinted ? PodcastStyle.rowTintWash(tint, scheme) : YYColor.card)
                )
                .overlay(
                    Circle().strokeBorder(
                        tinted ? PodcastStyle.accentRing(tint, scheme) : PodcastStyle.pillBorder(scheme),
                        lineWidth: 0.5
                    )
                )
                .shadow(
                    color: tinted ? .clear : PodcastStyle.pillShadow(scheme),
                    radius: size >= 36 ? 4 : 2.5,
                    y: size >= 36 ? 2 : 1
                )

                if showDot {
                    Circle()
                        .fill(tint.accent)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().strokeBorder(YYColor.card, lineWidth: 1.2))
                        .offset(x: -5, y: 5)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(YYPressStyle(scale: 0.95))
        .accessibilityLabel(accessibilityLabel.isEmpty ? (symbol ?? "") : accessibilityLabel)
    }
}

/// Minimalist 19–32pt show bookplate mark: loads real show artwork when available, otherwise renders
/// a refined muted literary monogram (or open-book emblem for 书房电台).
struct PodcastShowMark: View {
    let title: String
    var artworkURL: String? = nil
    var isStudio = false
    var size: CGFloat = 22

    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    private var cornerRadius: CGFloat {
        size >= 30 ? 8 : (size <= 20 ? 5 : 6)
    }

    private var palette: (bg: Color, fg: Color) {
        if isStudio {
            return (PodcastStyle.leafSurface(scheme), YYColor.t2)
        }
        let tones: [(YYRGBA, YYRGBA)] = [
            (YYRGBA(38, 41, 46), YYRGBA(245, 242, 235)),   // Ink slate
            (YYRGBA(94, 48, 53), YYRGBA(248, 240, 236)),   // Literary burgundy
            (YYRGBA(38, 64, 62), YYRGBA(236, 244, 241)),   // Deep spruce
            (YYRGBA(47, 71, 91), YYRGBA(238, 243, 248)),   // Slate blue
            (YYRGBA(82, 65, 48), YYRGBA(246, 240, 231)),   // Warm umber
        ]
        var hash: UInt64 = 5381
        for b in title.utf8 { hash = ((hash << 5) &+ hash) &+ UInt64(b) }
        let pick = tones[Int(hash % UInt64(tones.count))]
        return (Color(yy: pick.0), Color(yy: pick.1))
    }

    private var glyph: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "P" }
        return String(first).uppercased()
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(palette.bg)
            if !isStudio, let artworkURL, let url = URL(string: artworkURL) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        monogram
                    }
                }
            } else {
                monogram
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    isStudio
                        ? PodcastStyle.hairline(scheme)
                        : (scheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)),
                    lineWidth: 0.5
                )
        )
    }

    @ViewBuilder
    private var monogram: some View {
        if isStudio {
            PodcastGlyphView(glyph: .openBook, size: size * 0.56, lineWidth: 1.45)
                .foregroundStyle(palette.fg)
        } else {
            Text(glyph)
                .font(PodcastStyle.songti(size * 0.52))
                .foregroundStyle(palette.fg)
        }
    }
}

/// Recessed matte-inset segmented control for `原声 / 原声线中文 / 双语`.
struct PodcastTrackSegmentedControl: View {
    let selection: PodcastTrack
    var compact = false
    let onSelect: (PodcastTrack) -> Void

    @Namespace private var trackNS
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    private let options: [(PodcastTrack, String)] = [
        (.original, String(localized: "原声")),
        (.dub, String(localized: "原声线中文")),
        (.coach, String(localized: "双语")),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { track, label in
                let isOn = selection == track
                Button {
                    withAnimation(YYMotion.quick) { onSelect(track) }
                } label: {
                    Text(label)
                        .font(.yy(size: compact ? 10.5 : 11, weight: isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? YYColor.t1 : YYColor.t3)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, compact ? 7 : 8.5)
                        .frame(height: 22)
                        .background {
                            if isOn {
                                Capsule()
                                    .fill(YYColor.card)
                                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                                    .shadow(color: PodcastStyle.pillShadow(scheme), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "trackPill", in: trackNS)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(YYColor.inset, in: Capsule())
        .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Quiet 3-bar audio equalizer indicator for actively playing rows.
struct PodcastEqualizerBars: View {
    var active = true
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    @State private var pulse = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            Capsule().fill(tint.accent).frame(width: 2, height: active && pulse ? 9 : 4)
            Capsule().fill(tint.accent).frame(width: 2, height: active && !pulse ? 10 : 5)
            Capsule().fill(tint.accent).frame(width: 2, height: active && pulse ? 7 : 3)
        }
        .frame(height: 11, alignment: .bottom)
        .onAppear {
            guard active, !YYMotion.reduce else { return }
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

/// Shared tab identifier for the floating Mac side drawer & iPhone bottom sheet.
enum PodcastDrawerTab: Hashable {
    case clips, later, voices, local
}

/// Shared stationery drawer content used by both Mac right-edge drawer and iPhone bottom sheet.
struct PodcastDrawerContentView: View {
    let library: Library
    @Binding var tab: PodcastDrawerTab
    var isCompact = false
    let onOpenIssue: (String) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    @Namespace private var tabNS

    @State private var clipNotes: [String: String] = [:]
    @State private var playingVoiceID: String?
    @State private var auditionTask: Task<Void, Never>?
    @State private var downloadsManagerShown = false

    private var hub: PodcastHub { library.podcastHub }

    private var savedLaterIssues: [PodcastIssue] {
        hub.archiveIssues + hub.newsstandIssues
    }

    private struct VoiceItem: Identifiable {
        let id: String
        let name: String
        let role: String
        let sample: String
        let auditionText: String
        let isStudio: Bool
        let isSelf: Bool
    }

    private var voiceItems: [VoiceItem] {
        var items: [VoiceItem] = [
            VoiceItem(
                id: "studio-lin",
                name: String(localized: "林深 · 书房主播"),
                role: String(localized: "本地声卡 · 沉静温和"),
                sample: String(localized: "书房电台默认主讲"),
                auditionText: String(localized: "欢迎回到书房电台，所有内容都严格停在你读到的页码之前。"),
                isStudio: true,
                isSelf: false
            ),
            VoiceItem(
                id: "studio-su",
                name: String(localized: "苏晚 · 理性对谈"),
                role: String(localized: "本地声卡 · 清晰克制"),
                sample: String(localized: "跨书圆桌搭档"),
                auditionText: String(localized: "把同一件事放进另一本书的语境里重说一遍，理解才会真正立体起来。"),
                isStudio: true,
                isSelf: false
            ),
        ]
        for entry in ClonedVoices.entries() {
            items.append(VoiceItem(
                id: "clone-\(entry.id)",
                name: entry.name,
                role: String(localized: "嘉宾声纹 · 本机提取"),
                sample: entry.subtitle,
                auditionText: String(localized: "已在本机存储就绪，支持跨期自动复用该声纹。"),
                isStudio: false,
                isSelf: false
            ))
        }
        items.append(VoiceItem(
            id: "self-clone",
            name: String(localized: "我的声纹（本机克隆）"),
            role: String(localized: "仅存本机存储 · 不上传"),
            sample: String(localized: "可在周刊中播报自己的批注"),
            auditionText: String(localized: "录制或导入个人声纹后，周刊会用你的声音轻声读出你留下的批注。"),
            isStudio: false,
            isSelf: true
        ))
        return items
    }

    private var visibleTabs: [(PodcastDrawerTab, String)] {
        if isCompact {
            return [
                (.clips, String(localized: "书摘")),
                (.later, String(localized: "稍后听")),
                (.voices, String(localized: "声卡")),
                (.local, String(localized: "本机")),
            ]
        }
        if tab == .clips || tab == .later {
            return [
                (.clips, String(localized: "原声书摘 · \(hub.clips.count)")),
                (.later, String(localized: "稍后听 · \(savedLaterIssues.count)")),
            ]
        }
        return [
            (.voices, String(localized: "声音卡 · \(voiceItems.count)")),
            (.local, String(localized: "本机整理")),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(visibleTabs, id: \.0) { item, title in
                        let on = tab == item
                        Button {
                            withAnimation(YYMotion.quick) { tab = item }
                        } label: {
                            Text(title)
                                .font(.yy(size: 11.5, weight: on ? .semibold : .medium))
                                .foregroundStyle(on ? YYColor.t1 : YYColor.t3)
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .background {
                                    if on {
                                        Capsule()
                                            .fill(YYColor.card)
                                            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                                            .shadow(color: PodcastStyle.pillShadow(scheme), radius: 1.5, y: 1)
                                            .matchedGeometryEffect(id: "drawerTab", in: tabNS)
                                    }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(YYColor.inset, in: Capsule())
                .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))

                Spacer()

                Button(action: onClose) {
                    PodcastGlyphView(glyph: .xmark, size: 13.5, lineWidth: 1.5)
                        .foregroundStyle(YYColor.t3)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "关闭"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch tab {
                    case .clips: clipsList
                    case .later: laterList
                    case .voices: voicesList
                    case .local: localStatusList
                    }
                }
                .padding(16)
            }
            .scrollIndicators(.never)
        }
        .background(YYColor.card)
        .onDisappear {
            auditionTask?.cancel()
            hub.stopAudition()
            playingVoiceID = nil
        }
    }

    @ViewBuilder
    private var clipsList: some View {
        if hub.clips.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("暂无原声书摘")
                    .font(YYUI.serif(14.5, .medium))
                    .foregroundStyle(YYColor.t1)
                #if os(macOS)
                Text("逐句模式下按 H，即可截取当前句子的原声片段永久留存，整集音频清理后也不丢失。")
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t3)
                    .lineSpacing(4)
                #else
                Text("听播客时轻点「摘录」，即可截取当前句子的原声片段永久留存，整集音频清理后也不丢失。")
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t3)
                    .lineSpacing(4)
                #endif
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PodcastStyle.leafSurface(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
        } else {
            ForEach(hub.clips, id: \.id) { clip in
                let isPlaying = hub.playingClipID == clip.id
                let dur = max(1, clip.t1 - clip.t0)
                let noteBinding = Binding<String>(
                    get: { clipNotes[clip.id] ?? clip.thought ?? "" },
                    set: { clipNotes[clip.id] = $0 }
                )
                VStack(alignment: .leading, spacing: 8) {
                    Text("「\(clip.quoteText)」")
                        .font(PodcastStyle.editorialFont(for: clip.quoteText, size: 13.5, weight: .regular))
                        .foregroundStyle(YYColor.t1)
                        .lineSpacing(4)

                    HStack(spacing: 8) {
                        Text("\(clip.showTitle) · \(PodcastFormat.clock(clip.t0))")
                            .font(.yy(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                        Spacer()
                        PodcastPaperPill(
                            title: isPlaying ? String(localized: "播放中…") : String(format: "%.1fs", dur),
                            symbol: isPlaying ? "stop.fill" : "play.fill",
                            accent: isPlaying,
                            height: 23,
                            horizontalPadding: 9
                        ) {
                            hub.replayClip(clip)
                        }
                        Button {
                            onClose()
                            onOpenIssue(clip.issueId)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(YYColor.t3)
                                .frame(width: 23, height: 23)
                                .background(Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "回到原句"))
                    }

                    // Dashed divider + inline thought input (`.clip-note-in`)
                    PodcastDashedRule()
                        .stroke(YYColor.line, style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .frame(height: 1)
                        .padding(.top, 2)

                    TextField(
                        "",
                        text: noteBinding,
                        prompt: Text(String(localized: "添一句随想…")).foregroundStyle(YYColor.t3.opacity(0.85))
                    )
                    .textFieldStyle(.plain)
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t2)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 12)
                .background(PodcastStyle.leafSurface(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
                .contextMenu {
                    Button(String(localized: "跳到原句")) {
                        onClose()
                        onOpenIssue(clip.issueId)
                    }
                    Button(String(localized: "删除书摘"), role: .destructive) {
                        hub.deleteClip(clip)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var laterList: some View {
        if savedLaterIssues.isEmpty {
            Text("「稍后听」暂无内容 · 在搜索条粘贴单集链接或点书签即可存到这里")
                .font(.yy(size: 12.5))
                .foregroundStyle(YYColor.t3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(savedLaterIssues.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 { Rectangle().fill(PodcastStyle.softDivider(scheme)).frame(height: 0.5) }
                    HStack(alignment: .top, spacing: 10) {
                        PodcastShowMark(title: item.showTitle, artworkURL: item.artworkUrl, isStudio: item.studioKind != nil, size: 22)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.yy(size: 13, weight: .medium))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(2)
                            Text("\(item.showTitle) · \(PodcastFormat.compactDuration(item.durationSec))")
                                .font(.yy(size: 11.5))
                                .foregroundStyle(YYColor.t3)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .onTapGesture {
                            onClose()
                            onOpenIssue(item.id)
                        }

                        HStack(spacing: 3) {
                            Button {
                                hub.move(item, to: .desk)
                                hub.selectAndPlay(item)
                                onClose()
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(YYColor.t3)
                                    .frame(width: 24, height: 24)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "立即收听"))

                            Button {
                                hub.move(item, to: .desk)
                            } label: {
                                PodcastGlyphView(glyph: .xmark, size: 11, lineWidth: 1.5)
                                    .foregroundStyle(YYColor.t3)
                                    .frame(width: 24, height: 24)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "移出稍后听"))
                        }
                    }
                    .padding(.vertical, 11)
                }
            }
        }
    }

    @ViewBuilder
    private var voicesList: some View {
        VStack(spacing: 0) {
            ForEach(Array(voiceItems.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 { Rectangle().fill(PodcastStyle.softDivider(scheme)).frame(height: 0.5) }
                let isPlaying = playingVoiceID == item.id
                HStack(alignment: .center, spacing: 10) {
                    PodcastShowMark(
                        title: item.name,
                        isStudio: item.isStudio,
                        size: 22
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.yy(size: 13, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text("\(item.role) · \(item.sample)")
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        PodcastPaperPill(
                            title: isPlaying ? String(localized: "试听中") : String(localized: "试听"),
                            accent: isPlaying,
                            height: 24,
                            horizontalPadding: 9
                        ) {
                            auditionVoice(item)
                        }

                        if !item.isSelf {
                            Toggle("", isOn: Binding(
                                get: { hub.isVoiceRemembered(item.id) },
                                set: { hub.setVoiceRemembered(item.id, $0) }
                            ))
                            .labelsHidden()
                            #if os(macOS)
                            .toggleStyle(YYMacSwitchToggleStyle(tint: tint.fill))
                            #else
                            .toggleStyle(.switch)
                            .tint(tint.fill)
                            #endif
                            .help(String(localized: "跨期记住声纹"))
                        }
                    }
                    .fixedSize()
                }
                .padding(.vertical, 11)
            }
        }
    }

    private func auditionVoice(_ item: VoiceItem) {
        auditionTask?.cancel()
        hub.stopAudition()
        if playingVoiceID == item.id {
            playingVoiceID = nil
            return
        }
        playingVoiceID = item.id
        auditionTask = Task {
            await hub.auditionVoiceCard(id: item.id, text: item.auditionText, language: "zh-CN")
            if !Task.isCancelled, playingVoiceID == item.id {
                playingVoiceID = nil
            }
        }
    }

    @ViewBuilder
    private var localStatusList: some View {
        let dlPhase = KokoroDownload.shared.phase
        VStack(alignment: .leading, spacing: 9) {
            statusCard(
                title: String(localized: "本机播客书库"),
                detail: String(localized: "已订阅 \(hub.channels.count) 档频道 · 收听台 \(hub.deskIssues.count) 期 · 原声书摘 \(hub.clips.count) 条")
            )
            let managed = hub.listDownloadedEpisodes()
            Button {
                downloadsManagerShown = true
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("下载与字幕管理")
                            .font(.yy(size: 13, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                        Text(PodcastHub.managedEpisodesSummary(managed))
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t3)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 10, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PodcastStyle.leafSurface(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $downloadsManagerShown) {
                PodcastDownloadsManagerSheet(hub: hub) {
                    downloadsManagerShown = false
                }
                #if os(macOS)
                .paperWindow()
                #else
                .presentationDetents([.medium, .large])
                .presentationBackground(YYColor.bg)
                #endif
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(KokoroModel.isInstalled
                         ? String(localized: "本机语音引擎已就绪")
                         : String(localized: "系统朗读回退模式"))
                        .font(.yy(size: 13, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    if !KokoroModel.isInstalled {
                        switch dlPhase {
                        case .downloading(let frac):
                            Text("\(Int((frac * 100).rounded()))%")
                                .font(.yy(size: 11.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(tint.accent)
                        case .idle, .failed:
                            PodcastPaperPill(
                                title: dlPhase == .failed ? String(localized: "重试下载") : String(localized: "下载本机声音"),
                                accent: true,
                                height: 22,
                                horizontalPadding: 9
                            ) {
                                KokoroDownload.shared.start()
                            }
                        default:
                            EmptyView()
                        }
                    }
                }
                Text(KokoroModel.isInstalled
                     ? String(localized: "书房电台与双语中文配音均使用本机离线 Kokoro 语音合成，不经过云端。")
                     : String(localized: "未安装本机离线语音时，书房电台自动使用系统双人语音朗读；下载 Kokoro 后自动切换为本机自然人声。"))
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t3)
                    .lineSpacing(3)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PodcastStyle.leafSurface(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))

            statusCard(
                title: String(localized: "本地优先 · 无账号"),
                detail: String(localized: "不设推荐信息流、不弹未读红点；书摘、声音卡与私人电台全部保存在你的设备里。")
            )
        }
    }

    private func statusCard(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.yy(size: 13, weight: .medium))
                .foregroundStyle(YYColor.t1)
            Text(detail)
                .font(.yy(size: 11.5))
                .foregroundStyle(YYColor.t3)
                .lineSpacing(3)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PodcastStyle.leafSurface(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
    }
}

private nonisolated struct PodcastDashedRule: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

// MARK: - Podcast Episode 3-Card Paper Export Modal & Managed Downloads/Subtitles Sheet

struct PodcastExportTarget: Identifiable, Equatable, Sendable {
    let issueID: String
    let title: String
    let audioURL: URL?
    let hasAudio: Bool
    let isAudioDownloaded: Bool
    let hasTranscript: Bool
    let issue: PodcastIssue?

    var id: String { issueID }

    var audioExtension: String {
        if let local = audioURL, !local.pathExtension.isEmpty {
            return local.pathExtension.lowercased()
        }
        if let localPath = issue?.localAudioPath, !localPath.isEmpty {
            let ext = URL(filePath: localPath).pathExtension.lowercased()
            if !ext.isEmpty { return ext }
        }
        if let remoteStr = issue?.audioUrl, let remote = URL(string: remoteStr) {
            let ext = remote.pathExtension.lowercased()
            if !ext.isEmpty && ext.count <= 5 { return ext }
        }
        return "mp3"
    }

    var audioFormatBadge: String {
        audioExtension.uppercased()
    }

    @MainActor
    init(hub: PodcastHub, issue: PodcastIssue, hasTranscript: Bool? = nil) {
        let localURL: URL? = {
            if let local = issue.localAudioPath, !local.isEmpty, FileManager.default.fileExists(atPath: local) {
                return URL(filePath: local)
            }
            return hub.downloadedAudioURL(for: issue.id)
        }()
        let hasRemote = issue.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        self.issueID = issue.id
        self.title = issue.title
        self.audioURL = localURL
        self.hasAudio = localURL != nil || hasRemote
        self.isAudioDownloaded = localURL != nil
        self.hasTranscript = hasTranscript ?? hub.hasSavedTranscript(for: issue.id)
        self.issue = issue
    }

    init(episode: PodcastHub.DownloadedEpisode) {
        self.issueID = episode.issueID
        self.title = episode.title
        self.audioURL = episode.url
        self.hasAudio = episode.hasAudio
        self.isAudioDownloaded = episode.hasOfflineAudio
        self.hasTranscript = episode.hasTranscript
        self.issue = episode.issue
    }
}

/// 3-card paper export modal for podcast episodes, visually matching `ChapterAudioExportSheet` 1:1.
struct PodcastEpisodeExportSheet: View {
    enum ExportContent: String, CaseIterable, Hashable, Sendable {
        case audioAndLrc
        case audioOnly
        case lrcOnly

        var title: String {
            switch self {
            case .audioAndLrc: String(localized: "音频与字幕")
            case .audioOnly: String(localized: "仅音频")
            case .lrcOnly: String(localized: "仅字幕")
            }
        }
    }

    let hub: PodcastHub
    let target: PodcastExportTarget
    var onToast: ((String) -> Void)? = nil
    let onClose: () -> Void

    @State private var content: ExportContent
    @State private var isExporting = false
    @State private var errorMessage: String?
    @State private var exportTask: Task<Void, Never>?
    #if os(iOS)
    @State private var shareURLs: [URL]?
    #endif

    @MainActor
    init(
        hub: PodcastHub,
        issue: PodcastIssue,
        hasTranscript: Bool? = nil,
        onToast: ((String) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        let resolved = PodcastExportTarget(hub: hub, issue: issue, hasTranscript: hasTranscript)
        self.hub = hub
        self.target = resolved
        self.onToast = onToast
        self.onClose = onClose
        _content = State(initialValue: Self.defaultSelection(for: resolved))
    }

    init(
        hub: PodcastHub,
        target: PodcastExportTarget,
        onToast: ((String) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.hub = hub
        self.target = target
        self.onToast = onToast
        self.onClose = onClose
        _content = State(initialValue: Self.defaultSelection(for: target))
    }

    private static func defaultSelection(for target: PodcastExportTarget) -> ExportContent {
        if target.hasAudio && target.hasTranscript { return .audioAndLrc }
        if target.hasAudio { return .audioOnly }
        return .lrcOnly
    }

    private func isEnabled(_ item: ExportContent) -> Bool {
        switch item {
        case .audioAndLrc: target.hasAudio && target.hasTranscript
        case .audioOnly: target.hasAudio
        case .lrcOnly: target.hasTranscript
        }
    }

    private var previewFileNames: [String] {
        let base = ChapterAudioExporter.sanitize(target.title).isEmpty ? target.issueID : ChapterAudioExporter.sanitize(target.title)
        switch content {
        case .audioAndLrc: return ["\(base).\(target.audioExtension)", "\(base).lrc"]
        case .audioOnly: return ["\(base).\(target.audioExtension)"]
        case .lrcOnly: return ["\(base).lrc"]
        }
    }

    private func optionSummary(for item: ExportContent) -> String {
        switch item {
        case .audioAndLrc:
            if !target.hasAudio || !target.hasTranscript {
                return String(localized: "需同时有音频与字幕")
            }
            return String(localized: "同时导出音频文件与同步字幕")
        case .audioOnly:
            if !target.hasAudio {
                return String(localized: "暂无可导出的音频")
            }
            return target.isAudioDownloaded
                ? String(localized: "仅导出本集完整音频文件")
                : String(localized: "将先下载音频后导出")
        case .lrcOnly:
            return target.hasTranscript
                ? String(localized: "仅导出带时间轴的同步字幕")
                : String(localized: "尚无字幕")
        }
    }

    private func optionBadges(for item: ExportContent) -> [String] {
        switch item {
        case .audioAndLrc: [target.audioFormatBadge, "LRC"]
        case .audioOnly: [target.audioFormatBadge]
        case .lrcOnly: ["LRC"]
        }
    }

    private var finishedToast: String {
        switch content {
        case .audioAndLrc: String(localized: "已导出音频与 LRC 字幕")
        case .audioOnly: String(localized: "已导出音频")
        case .lrcOnly: String(localized: "已导出 LRC 字幕")
        }
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 12) {
            YYSheetHeader(
                title: String(localized: "导出音频与字幕"),
                subtitle: target.title,
                close: closeSheet
            )

            contentBody

            Spacer(minLength: 4)

            VStack(alignment: .leading, spacing: 10) {
                Rectangle()
                    .fill(YYColor.line)
                    .frame(height: 0.5)
                HStack(spacing: 8) {
                    Spacer(minLength: 8)
                    Button("取消", action: closeSheet)
                        .buttonStyle(YYButtonStyle(kind: .ghost, size: .regular))
                        .keyboardShortcut(.cancelAction)
                    Button("选择文件夹并导出", action: pickFolderAndExportOnMac)
                        .buttonStyle(YYButtonStyle(kind: .main, size: .regular))
                        .keyboardShortcut(.defaultAction)
                        .disabled(isExporting || !isEnabled(content))
                }
            }
        }
        .padding(.horizontal, YYUI.s(18))
        .padding(.top, YYUI.sheetGrabberTop)
        .padding(.bottom, YYUI.s(14))
        .frame(width: 440, height: 360, alignment: .topLeading)
        .background(YYColor.bg)
        .onDisappear { exportTask?.cancel() }
        #else
        NavigationStack {
            YYPage {
                VStack(alignment: .leading, spacing: 12) {
                    contentBody
                    Button("导出", action: startIOSExport)
                        .buttonStyle(YYButtonStyle(kind: .main, size: .large, wide: true))
                        .disabled(isExporting || !isEnabled(content))
                }
                .padding(.top, YYUI.s(10))
            }
            .navigationTitle(String(localized: "导出音频与字幕"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: closeSheet)
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .onDisappear { exportTask?.cancel() }
        .sheet(isPresented: Binding(
            get: { shareURLs != nil },
            set: { if !$0 { shareURLs = nil } }
        )) {
            if let urls = shareURLs {
                ActivitySheet(items: urls)
            }
        }
        #endif
    }

    @ViewBuilder
    private var contentBody: some View {
        if isExporting {
            exportOptionCard(content)
                .disabled(true)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(content != .lrcOnly && !target.isAudioDownloaded
                     ? String(localized: "正在下载音频并准备导出…")
                     : String(localized: "正在导出…"))
                    .font(.yy(size: PanelScale.k * 12, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(YYColor.line, lineWidth: 0.5)
            )
        } else {
            VStack(spacing: 8) {
                ForEach(ExportContent.allCases, id: \.self) { item in
                    exportOptionCard(item)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("将保存为")
                    .font(.yy(size: PanelScale.k * 11))
                    .foregroundStyle(YYColor.t3)
                    .fixedSize()
                Spacer(minLength: 4)
                Text(previewFileNames.joined(separator: " · "))
                    .font(.yy(size: PanelScale.k * 11, design: .monospaced))
                    .foregroundStyle(YYColor.t2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 2)

            if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.yy(size: PanelScale.k * 12))
                        .foregroundStyle(YYColor.danger)
                    Text(errorMessage)
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.danger)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(YYColor.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(YYColor.danger.opacity(0.32), lineWidth: 0.75)
                )
            }
        }
    }

    private func exportOptionCard(_ item: ExportContent) -> some View {
        let enabled = isEnabled(item)
        let selected = content == item && enabled
        return Button {
            guard enabled else { return }
            withAnimation(YYMotion.quick) {
                content = item
                errorMessage = nil
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    if selected {
                        Circle()
                            .fill(YYColor.ok)
                            .frame(width: 17, height: 17)
                        Image(systemName: "checkmark")
                            .font(.yy(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Circle()
                            .strokeBorder(YYColor.t3.opacity(0.45), lineWidth: 1.25)
                            .frame(width: 17, height: 17)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.yy(size: PanelScale.k * 12.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(optionSummary(for: item))
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    ForEach(optionBadges(for: item), id: \.self) { badge in
                        Text(badge)
                            .font(.yy(size: PanelScale.k * 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(selected ? YYColor.ok.opacity(0.45) : YYColor.line, lineWidth: selected ? 1 : 0.5)
            )
            .opacity(enabled ? 1 : 0.48)
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.985))
        .disabled(!enabled)
    }

    private func stageSelectedFiles() async throws -> [URL] {
        let includeAudio = content != .lrcOnly
        let includeLRC = content != .audioOnly
        if includeAudio && target.audioURL == nil, let issue = target.issue {
            return try await hub.stageExportFiles(issue: issue, includeAudio: true, includeLRC: includeLRC)
        }
        return try hub.stageExportFiles(
            issueID: target.issueID,
            title: target.title,
            localAudioURL: target.audioURL,
            includeAudio: includeAudio,
            includeLRC: includeLRC
        )
    }

    #if os(macOS)
    private func pickFolderAndExportOnMac() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "导出")
        panel.message = String(localized: "选择保存音频与 LRC 字幕的文件夹")
        guard panel.runModal() == .OK, let dir = panel.url else { return }

        isExporting = true
        errorMessage = nil
        exportTask?.cancel()
        exportTask = Task {
            do {
                let staged = try await stageSelectedFiles()
                try Task.checkCancellation()
                let fm = FileManager.default
                var saved: [URL] = []
                for src in staged {
                    let dst = dir.appending(path: src.lastPathComponent)
                    try? fm.removeItem(at: dst)
                    try fm.copyItem(at: src, to: dst)
                    saved.append(dst)
                }
                if let stagingDir = staged.first?.deletingLastPathComponent() {
                    try? fm.removeItem(at: stagingDir)
                }
                isExporting = false
                if !saved.isEmpty {
                    NSWorkspace.shared.activateFileViewerSelecting(saved)
                }
                onToast?(finishedToast)
                onClose()
            } catch is CancellationError {
                isExporting = false
            } catch {
                isExporting = false
                errorMessage = Library.userMessage(for: error, fallback: String(localized: "导出失败，请重试"))
            }
        }
    }
    #else
    private func startIOSExport() {
        isExporting = true
        errorMessage = nil
        exportTask?.cancel()
        exportTask = Task {
            do {
                let staged = try await stageSelectedFiles()
                try Task.checkCancellation()
                isExporting = false
                shareURLs = staged
            } catch is CancellationError {
                isExporting = false
            } catch {
                isExporting = false
                errorMessage = Library.userMessage(for: error, fallback: String(localized: "导出失败，请重试"))
            }
        }
    }
    #endif

    private func closeSheet() {
        exportTask?.cancel()
        onClose()
    }
}

/// Shared podcast offline audio & LRC transcript management sheet (macOS + iOS).
struct PodcastDownloadsManagerSheet: View {
    let hub: PodcastHub
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var notice: String?
    @State private var exportTarget: PodcastExportTarget?

    var body: some View {
        let episodes = hub.listDownloadedEpisodes()
        VStack(spacing: 0) {
            YYSheetHeader(
                title: String(localized: "下载与字幕管理"),
                subtitle: episodes.isEmpty ? nil : PodcastHub.managedEpisodesSummary(episodes),
                close: onClose
            )
            .padding(.horizontal, YYUI.s(18))
            .padding(.top, YYUI.sheetTop)
            .padding(.bottom, YYUI.s(8))

            if let notice {
                Text(notice)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, YYUI.s(18))
                    .padding(.bottom, YYUI.s(8))
            }

            if episodes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(YYColor.t3)
                    Text("暂无已下载音频或转写字幕")
                        .font(.yy(size: 13))
                        .foregroundStyle(YYColor.t3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 48)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(episodes) { ep in
                            episodeCard(ep)
                        }
                    }
                    .padding(.horizontal, YYUI.s(16))
                    .padding(.bottom, YYUI.s(18))
                }
            }
        }
        #if os(macOS)
        .frame(width: 520, height: 460)
        #endif
        .background(YYColor.bg)
        .sheet(item: $exportTarget) { target in
            PodcastEpisodeExportSheet(
                hub: hub,
                target: target,
                onToast: { msg in notice = msg },
                onClose: { exportTarget = nil }
            )
            #if os(macOS)
            .paperWindow()
            #else
            .presentationDetents([.medium])
            .presentationBackground(YYColor.bg)
            #endif
        }
    }

    private func episodeCard(_ ep: PodcastHub.DownloadedEpisode) -> some View {
        let sizeText = ByteCountFormatter.string(fromByteCount: ep.fileSize, countStyle: .file)
        let isDownloading = hub.downloadingAudioIDs.contains(ep.issueID)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(ep.title)
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(ep.showTitle)
                            .lineLimit(1)
                        if ep.hasOfflineAudio {
                            SettingsPill(String(localized: "离线音频 · \(sizeText)"), tone: .ok)
                        }
                        if ep.hasTranscript {
                            SettingsPill("LRC", tone: .quiet)
                        }
                    }
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                }
                Spacer(minLength: 6)
                if ep.isCachedAudio {
                    Button {
                        hub.removeDownloadedAudio(ep.issueID)
                        notice = String(localized: "已移除离线音频")
                    } label: {
                        Image(systemName: "trash")
                            .font(.yy(size: 12))
                            .foregroundStyle(YYColor.danger)
                            .frame(width: 28, height: 28)
                            .background(YYColor.inset, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "移除离线音频"))
                    .accessibilityLabel(String(localized: "移除离线音频"))
                }
            }

            HStack(spacing: 8) {
                Button {
                    exportTarget = PodcastExportTarget(episode: ep)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.yy(size: 10.5, weight: .medium))
                        Text("导出…")
                    }
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(YYColor.inset, in: Capsule())
                }
                .buttonStyle(.plain)

                if !ep.hasOfflineAudio, ep.hasRemoteAudio, let issue = ep.issue {
                    Button {
                        guard !isDownloading else { return }
                        Task {
                            do {
                                _ = try await hub.downloadEpisodeAudio(issue)
                                notice = String(localized: "已下载离线音频")
                            } catch {
                                notice = Library.userMessage(for: error, fallback: String(localized: "下载音频失败，请重试"))
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isDownloading {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.down.circle")
                                    .font(.yy(size: 10.5, weight: .medium))
                            }
                            Text(isDownloading ? String(localized: "正在下载音频…") : String(localized: "下载音频"))
                        }
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(YYColor.inset, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isDownloading)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(PodcastStyle.leafSurface(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
    }
}

// MARK: - Subscription Management & Unsubscribe Confirmation (Shared Mac + iOS)

struct PodcastUnsubscribeTarget: Identifiable {
    let channel: PodcastChannel
    let impact: PodcastUnsubscribeImpact
    var id: String { channel.id }
}

enum PodcastUnsubscribeCopy {
    static func impactMessage(_ impact: PodcastUnsubscribeImpact) -> String {
        let removable = Int(impact.removableEpisodes)
        let clips = Int(impact.preservedClips)
        if removable > 0 && clips > 0 {
            return String(localized: "取消订阅后，不再自动获取该频道的新节目，并从「收听台」移除 \(removable) 期未收听的单集。已保存的 \(clips) 条「原声书摘」将始终保留。")
        } else if removable > 0 {
            return String(localized: "取消订阅后，不再自动获取该频道的新节目，并从「收听台」移除 \(removable) 期未收听的单集。")
        } else if clips > 0 {
            return String(localized: "取消订阅后，不再自动获取该频道的新节目。已保存的 \(clips) 条「原声书摘」将始终保留。")
        } else {
            return String(localized: "取消订阅后，不再自动获取该频道的新节目。")
        }
    }

    static func toastTitle(_ receipt: PodcastUnsubscribeReceipt) -> String {
        String(localized: "已取消订阅《\(receipt.channelTitle)》")
    }

    static func toastDetail(_ receipt: PodcastUnsubscribeReceipt) -> String {
        let clips = Int(receipt.preservedClipCount)
        let kept = Int(receipt.keptEpisodeCount)
        if clips > 0 && kept > 0 {
            return String(localized: "已保留 \(clips) 条原声书摘与 \(kept) 期已存单集")
        } else if clips > 0 {
            return String(localized: "已保留 \(clips) 条原声书摘")
        } else if kept > 0 {
            return String(localized: "已保留 \(kept) 期已存单集")
        }
        return ""
    }

    static func copyRSSLink(for channel: PodcastChannel) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(channel.feedUrl, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = channel.feedUrl
        #endif
    }
}

/// Crisp arrowless warm-paper dropdown menu for channel actions (`立即刷新频道` / `复制 RSS 链接` / red `取消订阅`),
/// matching the approved prototype's floating card 1:1.
struct PodcastChannelActionPopover: View {
    let onRefresh: () -> Void
    let onCopyRSS: () -> Void
    let onUnsubscribe: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            PodcastActionMenuRow(title: String(localized: "立即刷新频道"), glyph: .refresh, danger: false, action: onRefresh)
            PodcastActionMenuRow(title: String(localized: "复制 RSS 链接"), glyph: .link, danger: false, action: onCopyRSS)
            Rectangle()
                .fill(scheme == .dark ? Color.white.opacity(0.12) : Color(yy: YYRGBA(45, 40, 34, 0.12)))
                .frame(height: 0.5)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            PodcastActionMenuRow(title: String(localized: "取消订阅"), glyph: .trash, danger: true, action: onUnsubscribe)
        }
        .padding(5)
        .frame(width: 176)
    }
}

private struct PodcastActionMenuRow: View {
    let title: String
    let glyph: PodcastGlyph
    let danger: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.yy(size: 12.5))
                Spacer(minLength: 8)
                PodcastGlyphView(glyph: glyph, size: 12.5, lineWidth: 1.45)
            }
            .foregroundStyle(danger ? YYColor.danger : YYColor.t1)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovered ? (danger ? YYColor.danger.opacity(0.09) : YYColor.inset) : Color.clear)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in hovered = over }
    }
}

private struct PodcastSubRowActionButton: View {
    let title: String
    var danger = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.yy(size: 11))
                .foregroundStyle(danger && hovered ? YYColor.danger : (danger ? YYColor.t2 : YYColor.t1))
                .padding(.horizontal, 8.5)
                .frame(height: 23)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            danger
                                ? (hovered ? YYColor.danger.opacity(0.09) : Color.clear)
                                : (hovered ? PodcastStyle.leafSurface(scheme) : YYColor.card)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            danger && hovered ? YYColor.danger.opacity(0.35) : PodcastStyle.pillBorder(scheme),
                            lineWidth: 0.5
                        )
                )
                .shadow(color: danger ? .clear : PodcastStyle.pillShadow(scheme), radius: 1, y: 0.5)
                .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .onHover { over in hovered = over }
    }
}

private struct PodcastGhostRefreshButton: View {
    let title: String
    let disabled: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                PodcastGlyphView(glyph: .refresh, size: 11, lineWidth: 1.45)
                Text(title)
                    .font(.yy(size: 11))
            }
            .foregroundStyle(hovered ? YYColor.t1 : YYColor.t2)
            .padding(.horizontal, 8)
            .frame(height: 23)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovered ? YYColor.inset : Color.clear)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { over in hovered = over }
    }
}

private struct PodcastSubManagerRow: View {
    let channel: PodcastChannel
    let showKey: String
    let meta: String
    let isActive: Bool
    let onSelect: () -> Void
    let onUnsubscribe: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 9) {
            Button(action: onSelect) {
                HStack(spacing: 9) {
                    PodcastShowMark(title: showKey, artworkURL: channel.artworkUrl, size: 26)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(showKey)
                            .font(.yy(size: 12.5, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text(meta)
                            .font(.yy(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            PodcastSubRowActionButton(title: String(localized: "查看"), danger: false, action: onSelect)

            PodcastSubRowActionButton(title: String(localized: "退订"), danger: true, action: onUnsubscribe)
                .accessibilityIdentifier("yy.podcast.unsubscribe.\(channel.id)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isActive ? YYColor.inset : (hovered ? YYColor.inset.opacity(0.55) : Color.clear))
        )
        .onHover { over in hovered = over }
    }
}

/// Lists all subscribed channels with quick filter jump, refresh all, and unsubscribe triggers.
struct PodcastSubscriptionsManagerView: View {
    let hub: PodcastHub
    var activeShowKey: String? = nil
    let onSelectShow: (String) -> Void
    let onRefreshAll: () -> Void
    let onRequestUnsubscribe: (PodcastChannel) -> Void
    var onClose: (() -> Void)? = nil

    @State private var refreshing = false

    private func syncedCount(for channel: PodcastChannel) -> Int {
        hub.allIssues.filter { $0.channelId == channel.id }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(String(localized: "已订阅频道（\(hub.channels.count)）"))
                    .font(PodcastStyle.songti(14))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 8)
                if !hub.channels.isEmpty {
                    PodcastGhostRefreshButton(
                        title: refreshing ? String(localized: "刷新中…") : String(localized: "全部刷新"),
                        disabled: refreshing
                    ) {
                        guard !refreshing else { return }
                        refreshing = true
                        onRefreshAll()
                        Task {
                            await hub.refreshAllChannels()
                            refreshing = false
                        }
                    }
                }
                if let onClose {
                    Button(action: onClose) {
                        PodcastGlyphView(glyph: .xmark, size: 12, lineWidth: 1.6)
                            .foregroundStyle(YYColor.t3)
                            .frame(width: 26, height: 26)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "关闭"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 8)

            if hub.channels.isEmpty {
                Text("暂无已订阅频道")
                    .font(.yy(size: 12.5))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                let rows = VStack(spacing: 1) {
                    ForEach(hub.channels, id: \.id) { ch in
                        let showKey = ch.title.isEmpty ? ch.id : ch.title
                        let epCount = syncedCount(for: ch)
                        let meta = [String(localized: "已同步 \(epCount) 期"), ch.author.trimmingCharacters(in: .whitespacesAndNewlines)]
                            .filter { !$0.isEmpty }
                            .joined(separator: " · ")

                        PodcastSubManagerRow(
                            channel: ch,
                            showKey: showKey,
                            meta: meta,
                            isActive: activeShowKey == showKey,
                            onSelect: { onSelectShow(showKey) },
                            onUnsubscribe: { onRequestUnsubscribe(ch) }
                        )
                    }
                }
                if hub.channels.count > 6 {
                    ScrollView(.vertical) {
                        rows
                    }
                    .scrollIndicators(.never)
                    .frame(height: 312)
                } else {
                    rows
                }
            }
        }
        .padding(8)
    }
}

/// Confirmation dialog before unsubscribing, keeping saved episodes optional and clips always preserved.
struct PodcastUnsubscribeConfirmSheet: View {
    let target: PodcastUnsubscribeTarget
    let onCancel: () -> Void
    let onConfirm: (Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var keepSaved = true

    private var tint: YYTint { YYTint.resolve(tintID) }

    var body: some View {
        let ch = target.channel
        let impact = target.impact
        let showTitle = ch.title.isEmpty ? ch.id : ch.title
        let subtitle = [
            ch.author.trimmingCharacters(in: .whitespacesAndNewlines),
            String(localized: "已同步 \(Int(impact.totalEpisodes)) 期"),
        ].filter { !$0.isEmpty }.joined(separator: " · ")

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 11) {
                PodcastShowMark(title: showTitle, artworkURL: ch.artworkUrl, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "取消订阅《\(showTitle)》"))
                        .font(PodcastStyle.songti(17))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.yy(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            Text(PodcastUnsubscribeCopy.impactMessage(impact))
                .font(.yy(size: 12.5))
                .foregroundStyle(YYColor.t2)
                .lineSpacing(4.5)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                keepSaved.toggle()
            } label: {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: keepSaved ? "checkmark.square.fill" : "square")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(keepSaved ? tint.accent : YYColor.t3)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("保留已下载音频、有进度及「稍后听」单集")
                            .font(.yy(size: 12, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                        Text(
                            impact.keptSavedEpisodes > 0
                                ? String(localized: "当前有 \(Int(impact.keptSavedEpisodes)) 期符合条件，取消订阅后仍可在本地继续收听")
                                : String(localized: "当前暂无已下载或「稍后听」单集")
                        )
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(PodcastStyle.leafSurface(scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PodcastStyle.hairline(scheme), lineWidth: 0.5)
                )
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("yy.podcast.unsubscribe.keepSaved")

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                PodcastPaperPill(title: String(localized: "取消"), height: 30, horizontalPadding: 14, action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button {
                    onConfirm(keepSaved)
                } label: {
                    Text("取消订阅")
                        .font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(YYColor.danger, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(YYPressStyle(scale: 0.97))
                .accessibilityIdentifier("yy.podcast.unsubscribe.confirm")
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 16)
        #if os(macOS)
        .frame(width: 404)
        #else
        .frame(maxWidth: .infinity)
        #endif
        .background(YYColor.card)
    }
}
