import SwiftUI
import UniformTypeIdentifiers
import YuyueCore
#if os(macOS)
import AppKit
#endif

// MARK: - StoryWeave Dual Surface Palette (封面氛围 / 素白浅雾)

enum TheatreSurfaceMode: String {
    case ambient
    case mist
}

private func theatreEstimatedMinutes(_ summary: SectionSummary) -> Int {
    if summary.units > 0 { return max(1, Int(round(Double(summary.units) / 260.0))) }
    if summary.sentences > 0 { return max(1, Int(round(Double(summary.sentences) / 12.0))) }
    return 10
}

private struct TheatreSurfaceTokens {
    let isAmbient: Bool
    let isDark: Bool
    let accentID: String
    let coverTone: CoverTones.Tone?

    var backgroundGradient: LinearGradient {
        if isAmbient {
            if let tone = coverTone, tone.saturation > 0.08 {
                let h = tone.hue / 360.0
                let s = min(0.22, max(0.14, tone.saturation * 0.45))
                return LinearGradient(
                    colors: [
                        Color(hue: h, saturation: s, brightness: 0.42),
                        Color(hue: h, saturation: s * 1.04, brightness: 0.34),
                        Color(hue: h, saturation: s * 1.06, brightness: 0.27),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
            switch accentID {
            case "mist":
                return LinearGradient(
                    colors: [Color(red: 0.286, green: 0.349, blue: 0.412), Color(red: 0.224, green: 0.278, blue: 0.337), Color(red: 0.173, green: 0.216, blue: 0.267)],
                    startPoint: .top, endPoint: .bottom
                )
            case "blush":
                return LinearGradient(
                    colors: [Color(red: 0.431, green: 0.322, blue: 0.345), Color(red: 0.345, green: 0.251, blue: 0.275), Color(red: 0.271, green: 0.196, blue: 0.216)],
                    startPoint: .top, endPoint: .bottom
                )
            default:
                return LinearGradient(
                    colors: [Color(red: 0.353, green: 0.392, blue: 0.329), Color(red: 0.275, green: 0.310, blue: 0.259), Color(red: 0.216, green: 0.247, blue: 0.204)],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        let bg = isDark ? Color(red: 0.098, green: 0.102, blue: 0.114) : Color(red: 0.922, green: 0.922, blue: 0.929)
        return LinearGradient(colors: [bg, bg], startPoint: .top, endPoint: .bottom)
    }

    var fg1: Color { (isAmbient || isDark) ? Color(red: 0.969, green: 0.969, blue: 0.961) : Color(red: 0.118, green: 0.125, blue: 0.141) }
    var fg2: Color { (isAmbient || isDark) ? Color.white.opacity(0.76) : Color(red: 0.361, green: 0.373, blue: 0.400) }
    var fg3: Color { (isAmbient || isDark) ? Color.white.opacity(0.52) : Color(red: 0.522, green: 0.533, blue: 0.565) }
    var cardFill: Color { isAmbient ? Color.white.opacity(0.115) : (isDark ? Color.white.opacity(0.075) : Color.white.opacity(0.64)) }
    var cardStroke: Color { isAmbient ? Color.white.opacity(0.14) : (isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.05)) }
    var cardShadow: Color { isAmbient ? Color.black.opacity(0.14) : (isDark ? Color.black.opacity(0.24) : Color.black.opacity(0.045)) }
    var secFill: Color { isAmbient ? Color.white.opacity(0.14) : (isDark ? Color.white.opacity(0.11) : Color(red: 0.094, green: 0.102, blue: 0.125).opacity(0.065)) }
    var secFg: Color { (isAmbient || isDark) ? Color.white : Color(red: 0.149, green: 0.157, blue: 0.176) }
    var priFill: Color { isDark && !isAmbient ? Color.white.opacity(0.95) : Color.white }
    var priFg: Color { Color(red: 0.110, green: 0.118, blue: 0.133) }
    var rowDiv: Color { (isAmbient || isDark) ? Color.white.opacity(0.11) : Color.black.opacity(0.07) }
    var roundFill: Color { isAmbient ? Color.white.opacity(0.14) : (isDark ? Color.white.opacity(0.12) : Color.white.opacity(0.78)) }
    var roundStroke: Color { isAmbient ? Color.white.opacity(0.18) : (isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)) }
    var switchOff: Color { (isAmbient || isDark) ? Color.white.opacity(0.18) : Color.black.opacity(0.16) }
    var switchOn: Color { isAmbient ? Color.white.opacity(0.40) : (isDark ? Color.white.opacity(0.36) : Color(red: 0.165, green: 0.173, blue: 0.192)) }
    var scrubTrack: Color { (isAmbient || isDark) ? Color.white.opacity(0.18) : Color.black.opacity(0.12) }
    var scrubDone: Color { (isAmbient || isDark) ? Color.white.opacity(0.50) : Color.black.opacity(0.42) }
    var scrubCur: Color { (isAmbient || isDark) ? Color.white : Color(red: 0.122, green: 0.129, blue: 0.145) }
}

private struct TheatreRingSpinner: View {
    let color: Color
    var size: CGFloat = 15
    var lineWidth: CGFloat = 1.6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.24), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: 0.68)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
        }
        .frame(width: size, height: size)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
    }
}

private struct TheatreCoverCard: View {
    let coverImage: CGImage?
    let bookTitle: String
    let width: CGFloat
    let height: CGFloat
    let isAmbient: Bool
    var cornerRadius: CGFloat = 9

    var body: some View {
        Group {
            if let coverImage {
                Image(decorative: coverImage, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(isAmbient ? 0.18 : 0.35), lineWidth: 0.5)
                    )
            } else {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(red: 0.992, green: 0.990, blue: 0.984))
                    Rectangle()
                        .fill(Color(red: 0.533, green: 0.624, blue: 0.541).opacity(0.88))
                        .frame(width: max(5, width * 0.08))
                    VStack {
                        Text(bookTitle)
                            .font(YYUI.serif(width >= 120 ? 19 : (width < 75 ? 11.5 : 14), .bold))
                            .foregroundStyle(Color(red: 0.125, green: 0.133, blue: 0.149))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.top, max(10, height * 0.14))
                            .padding(.horizontal, 8)
                        Spacer()
                        Text(String(localized: "声剧"))
                            .font(YYUI.font(width < 75 ? 8.5 : 10))
                            .foregroundStyle(Color(red: 0.51, green: 0.52, blue: 0.55))
                            .padding(.bottom, max(8, height * 0.09))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.leading, max(4, width * 0.06))
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        }
        .shadow(color: .black.opacity(isAmbient ? 0.28 : 0.15), radius: width >= 120 ? 18 : 12, y: width >= 120 ? 10 : 6)
    }
}

private struct TheatreEngineOption: Identifiable {
    let engine: TheatreEngine
    let name: String
    let icon: String
    let price: String
    let perChapterYuan: Double?
    let tags: [String]
    let supportsBgm: Bool
    var id: TheatreEngine { engine }

    static let all: [TheatreEngineOption] = [
        TheatreEngineOption(
            engine: .seedAudio15,
            name: "Seed Audio 1.5",
            icon: "music.note",
            price: String(localized: "约 ¥0.8 / 章"),
            perChapterYuan: 0.8,
            tags: [String(localized: "含配乐"), String(localized: "空间环境声"), String(localized: "自然气口")],
            supportsBgm: true
        ),
        TheatreEngineOption(
            engine: .gemini38Multi,
            name: String(localized: "Gemini 3.8 多角色"),
            icon: "sparkles",
            price: String(localized: "约 ¥0.4 / 章"),
            perChapterYuan: 0.4,
            tags: [String(localized: "纯多人对白"), String(localized: "中文读音准")],
            supportsBgm: false
        ),
        TheatreEngineOption(
            engine: .l2Sequential,
            name: String(localized: "多角色朗读拼接"),
            icon: "person.2",
            price: String(localized: "不额外计费"),
            perChapterYuan: 0,
            tags: [String(localized: "复用已配音色"), String(localized: "不含配乐")],
            supportsBgm: false
        ),
        TheatreEngineOption(
            engine: .elevenDialogue,
            name: String(localized: "ElevenLabs 对话"),
            icon: "waveform",
            price: String(localized: "按字数"),
            perChapterYuan: nil,
            tags: [String(localized: "纯多人对白"), String(localized: "毫秒对齐")],
            supportsBgm: false
        ),
        TheatreEngineOption(
            engine: .fishDrama3,
            name: "Fish Drama 3",
            icon: "headphones",
            price: String(localized: "按时长"),
            perChapterYuan: nil,
            tags: [String(localized: "纯多人对白"), String(localized: "最多 16 角色")],
            supportsBgm: false
        ),
    ]

    static func option(for engine: TheatreEngine) -> TheatreEngineOption {
        all.first(where: { $0.engine == engine }) ?? all[2]
    }
}

// MARK: - Theatre Root Sheet (05 Studio / 05b Chapters / 06 Progress / 07 Stage)

struct TheatreRootSheet: View {
    let core: YuyueCore
    let dataDir: URL
    let bookID: String
    let bookTitle: String
    let coverURL: URL?
    let sections: [SectionSummary]
    var toc: [TocItem] = []
    let currentSection: UInt32
    let language: String
    let player: Player?
    var onJumpToProse: ((UInt32, Int) -> Void)? = nil
    let onClose: () -> Void

    enum Route: Equatable {
        case make
        case chapters
        case engines
        case cast
        case progress(UInt32)
        case stage(UInt32)
    }

    @AppStorage("theatre.surface") private var surfaceRaw = TheatreSurfaceMode.ambient.rawValue
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @Environment(\.colorScheme) private var scheme

    @State private var route: Route = .make
    @State private var pickedSections: Set<UInt32> = []
    @State private var draftSections: Set<UInt32> = []
    @State private var selectedEngine: TheatreEngine = TheatreWorker.recommendedEngine()
    @State private var bgmOn = true
    @State private var macRightTab: MacRightTab = .chapters
    @State private var episodesBySection: [UInt32: TheatreEpisode] = [:]
    @State private var characters: [CastCharacter] = []
    @State private var castConfig = CastConfig(enabled: false, mode: .off, troupePreset: "cloud_director", narratorVoice: nil, dialogueVoice: nil, skipSpeechTags: false)
    @State private var auditionOpen = false
    @State private var auditionCharID: String? = nil
    @State private var coverImage: CGImage? = nil
    @State private var coverTone: CoverTones.Tone? = nil

    enum MacRightTab { case chapters, engines }

    private var tint: YYTint { YYTint.resolve(tintID) }

    private var surface: TheatreSurfaceTokens {
        TheatreSurfaceTokens(
            isAmbient: surfaceRaw == TheatreSurfaceMode.ambient.rawValue,
            isDark: scheme == .dark,
            accentID: tintID,
            coverTone: coverTone
        )
    }

    private var worker: TheatreWorker { TheatreWorker.shared }

    private var defaultNarratorID: String {
        player?.currentVoice(for: language)?.id
            ?? Voices.all(for: language, bookID: bookID).first?.id
            ?? ""
    }

    var body: some View {
        Group {
            switch route {
            case .make, .chapters, .engines:
                studioRouter
            case .cast:
                CastStudioSheet(
                    core: core,
                    dataDir: dataDir,
                    bookID: bookID,
                    bookTitle: bookTitle,
                    section: currentSection,
                    chapterTitle: sectionTitle(currentSection),
                    language: language,
                    player: player,
                    returnLabel: String(localized: "返回生成声剧"),
                    onChanged: { reloadState() },
                    onClose: { withAnimation(YYMotion.standard) { route = .make } }
                )
            case .progress(let sec):
                TheatreProgressView(
                    core: core,
                    dataDir: dataDir,
                    bookID: bookID,
                    bookTitle: bookTitle,
                    coverImage: coverImage,
                    coverTone: coverTone,
                    section: sec,
                    chapterTitle: sectionTitle(sec),
                    language: language,
                    defaultNarratorID: defaultNarratorID,
                    preferredEngine: selectedEngine,
                    episode: episodesBySection[sec],
                    onOpenStage: { readySec, sceneIdx in
                        if let ep = episodesBySection[readySec] {
                            worker.play(episode: ep, dataDir: dataDir, sceneIndex: sceneIdx, bookTitle: bookTitle)
                        }
                        withAnimation(YYMotion.standard) { route = .stage(readySec) }
                    },
                    onMinimize: onClose
                )
            case .stage(let sec):
                TheatreStageView(
                    core: core,
                    dataDir: dataDir,
                    bookID: bookID,
                    bookTitle: bookTitle,
                    coverImage: coverImage,
                    coverTone: coverTone,
                    section: sec,
                    chapterTitle: sectionTitle(sec),
                    language: language,
                    defaultNarratorID: defaultNarratorID,
                    episode: episodesBySection[sec],
                    episodesBySection: episodesBySection,
                    onOpenCast: { withAnimation(YYMotion.standard) { route = .cast } },
                    onJumpToProse: { s, sent in
                        onJumpToProse?(s, sent)
                        onClose()
                    },
                    onRefresh: { reloadState() },
                    onBack: onClose
                )
            }
        }
        .onAppear {
            pickedSections = [currentSection]
            draftSections = [currentSection]
            reloadState()
            decideInitialRoute()
            if characters.filter({ $0.linesHere > 0 }).isEmpty {
                CastScriptWorker.shared.ensureAttributed(core: core, bookID: bookID, section: currentSection, prefetchNext: false, userInitiated: false)
            }
        }
        .task(id: coverURL) {
            if let coverURL {
                let img = await Thumbnail.load(coverURL.path(percentEncoded: false), maxPixels: 320)
                coverImage = img
                if let img {
                    coverTone = CoverTones.measure(img)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: TheatreWorker.updated)) { _ in
            reloadState()
            if case .progress(let sec) = route,
               let ep = episodesBySection[sec],
               ep.status == .ready,
               !worker.isBusy(bookID: bookID, section: sec) {
                withAnimation(YYMotion.standard) { route = .stage(sec) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CastScriptWorker.updated)) { _ in
            reloadState()
        }
        .onDisappear { Voices.stopPreview() }
    }

    @ViewBuilder
    private var studioRouter: some View {
        #if os(macOS)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(surface.secFg)
                            .frame(width: 28, height: 28)
                            .background(surface.roundFill, in: .circle)
                            .overlay(Circle().strokeBorder(surface.roundStroke, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(String(localized: "关闭")))
                    Spacer()
                    Button {
                        withAnimation(YYMotion.standard) {
                            surfaceRaw = surface.isAmbient ? TheatreSurfaceMode.mist.rawValue : TheatreSurfaceMode.ambient.rawValue
                        }
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(surface.secFg)
                            .frame(width: 28, height: 28)
                            .background(surface.roundFill, in: .circle)
                            .overlay(Circle().strokeBorder(surface.roundStroke, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "切换封面氛围与素白浅雾背景"))
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 2)

                ScrollView(.vertical, showsIndicators: false) {
                    studioColumn(isMac: true)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                        .yyHideMacScrollbars()
                }
                .scrollIndicators(.hidden)
            }
            .frame(width: 324)
            .background(surface.backgroundGradient)

            Rectangle().fill(YYColor.line).frame(width: 0.5)

            VStack(spacing: 0) {
                HStack {
                    Text(macRightTab == .engines ? String(localized: "选择语音服务") : String(localized: "选择章节（全书 \(sections.count) 章）"))
                        .font(YYUI.font(13.5, .semibold))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    let rs = rangeSummary(pickedSections)
                    Text(macRightTab == .engines ? TheatreEngineOption.option(for: selectedEngine).price : rs.compactMeta)
                        .font(YYUI.font(11.5).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 8)

                ScrollView(.vertical, showsIndicators: false) {
                    if macRightTab == .engines {
                        enginePickerBody
                            .padding(.horizontal, 18)
                            .padding(.bottom, 18)
                            .yyHideMacScrollbars()
                    } else {
                        TheatreChapterPickerView(
                            sections: sections,
                            tocTitles: tocTitlesBySection,
                            currentSection: currentSection,
                            readySections: Set(episodesBySection.values.filter { $0.status == .ready }.map(\.section)),
                            selected: $pickedSections,
                            isMac: true
                        )
                        .padding(.horizontal, 18)
                        .padding(.bottom, 18)
                        .yyHideMacScrollbars()
                    }
                }
                .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity)
            .background(YYColor.card)
        }
        .frame(width: 748, height: 516)
        #else
        if route == .chapters {
            phoneChaptersScreen
        } else if route == .engines {
            phoneEnginesScreen
        } else {
            VStack(spacing: 0) {
                HStack {
                    Button(action: onClose) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(surface.secFg)
                            .frame(width: 34, height: 34)
                            .background(surface.roundFill, in: .circle)
                            .overlay(Circle().strokeBorder(surface.roundStroke, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button {
                        withAnimation(YYMotion.standard) {
                            surfaceRaw = surface.isAmbient ? TheatreSurfaceMode.mist.rawValue : TheatreSurfaceMode.ambient.rawValue
                        }
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(surface.secFg)
                            .frame(width: 34, height: 34)
                            .background(surface.roundFill, in: .circle)
                            .overlay(Circle().strokeBorder(surface.roundStroke, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)

                ScrollView {
                    studioColumn(isMac: false)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 36)
                }
            }
            .background(surface.backgroundGradient.ignoresSafeArea())
        }
        #endif
    }

    private func studioColumn(isMac: Bool) -> some View {
        let stats = rangeSummary(pickedSections)
        let engOpt = TheatreEngineOption.option(for: selectedEngine)
        let castList = auditionCharacters()

        return VStack(spacing: isMac ? 11 : 12) {
            // Centered Cover + Title + Meta + Audition Pill
            VStack(spacing: 0) {
                bookCoverCard(width: isMac ? 76 : 96, height: isMac ? 104 : 130)

                Text(String(localized: "同步声剧 · \(pickedSections.isEmpty ? String(localized: "待选章节") : "\(pickedSections.count) 章")"))
                    .font(YYUI.font(isMac ? 11 : 11.5))
                    .foregroundStyle(surface.fg3)
                    .kerning(1.0)
                    .padding(.top, isMac ? 10 : 14)

                Text(stats.heroTitle)
                    .font(YYUI.serif(isMac ? 18 : 21, .bold))
                    .foregroundStyle(surface.fg1)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.top, 3)

                Text(stats.metaLine)
                    .font(YYUI.font(isMac ? 11.5 : 12).monospacedDigit())
                    .foregroundStyle(surface.fg2)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)

                let castBusy = CastScriptWorker.shared.isRunning(for: bookID)
                Button {
                    withAnimation(YYMotion.popover) { auditionOpen.toggle() }
                    if !auditionOpen {
                        Voices.stopPreview()
                        auditionCharID = nil
                    }
                } label: {
                    HStack(spacing: isMac ? 6 : 8) {
                        if castBusy && castList.count <= 1 {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.75)
                                .tint(surface.fg2)
                        } else {
                            HStack(spacing: -5) {
                                ForEach(castList.prefix(5), id: \.id) { item in
                                    studioMiniAvatar(glyph: item.glyph, hex: item.hex, size: isMac ? 19 : 23)
                                }
                            }
                        }
                        Text(castBusy
                            ? String(localized: "正在识别角色（已发现 \(castList.count) 位）…")
                            : String(localized: "共 \(castList.count) 位角色 · \(auditionOpen ? String(localized: "收起试听") : String(localized: "试听台词"))"))
                            .font(YYUI.font(isMac ? 11 : 12))
                            .foregroundStyle(surface.fg2)
                        Image(systemName: auditionOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: isMac ? 9 : 10, weight: .semibold))
                            .foregroundStyle(surface.fg3)
                    }
                    .padding(.leading, isMac ? 5 : 6)
                    .padding(.trailing, isMac ? 10 : 12)
                    .frame(height: isMac ? 27 : 32)
                    .background(surface.secFill, in: .capsule)
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
                .padding(.top, isMac ? 9 : 12)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, isMac ? 2 : 4)

            // Expandable inline frosted audition drawer
            if auditionOpen {
                auditionDrawer(castList: castList)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }

            // StoryWeave 02:10 Core Frosted Glass Card: [ 演员表 ] + [ 🎧 开始生成 ]
            let cardRadius: CGFloat = isMac ? 15 : 20
            VStack(alignment: .leading, spacing: isMac ? 10 : 14) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "声剧制作"))
                            .font(YYUI.font(isMac ? 13 : 14.5, .semibold))
                            .foregroundStyle(surface.fg1)
                        Text(pickedSections.isEmpty
                            ? String(localized: "选择章节后即可开始后台生成")
                            : String(localized: "\(stats.shortTitle) · 后台生成期间可照常阅读"))
                            .font(YYUI.font(isMac ? 11 : 12))
                            .foregroundStyle(surface.fg2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if !isMac {
                        Button {
                            draftSections = pickedSections
                            withAnimation(YYMotion.standard) { route = .chapters }
                        } label: {
                            HStack(spacing: 3) {
                                Text(pickedSections.count <= 1 ? String(localized: "选多章") : String(localized: "改章节"))
                                    .font(YYUI.font(11.5, .medium))
                                Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold))
                            }
                            .foregroundStyle(surface.fg1)
                            .padding(.horizontal, 10)
                            .frame(height: 27)
                            .background(surface.secFill, in: .capsule)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.95))
                    }
                }

                // Twin Pills (exact 1 : 1.28 StoryWeave ratio): Frosted Secondary [演员表] + Pure-White Lifted Primary [🎧 开始生成]
                let btnH: CGFloat = isMac ? 38 : 44
                GeometryReader { geo in
                    let gap: CGFloat = isMac ? 8 : 10
                    let avail = max(140, geo.size.width - gap)
                    let leftW = floor(avail / 2.28)
                    let rightW = avail - leftW
                    HStack(spacing: gap) {
                        Button {
                            withAnimation(YYMotion.standard) { route = .cast }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "person.2")
                                    .font(.system(size: isMac ? 12 : 13.5, weight: .medium))
                                Text(String(localized: "演员表"))
                                    .font(YYUI.font(isMac ? 12 : 14, .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(surface.secFg)
                            .frame(width: leftW, height: btnH)
                            .background(surface.secFill, in: .capsule)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.968))

                        Button {
                            beginGeneration()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "headphones")
                                    .font(.system(size: isMac ? 12.5 : 14, weight: .semibold))
                                Text(stats.primaryButtonTitle)
                                    .font(YYUI.font(isMac ? 12.5 : 14.5, .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(surface.priFg)
                            .frame(width: rightW, height: btnH)
                            .background(surface.priFill, in: .capsule)
                            .shadow(color: .black.opacity(surface.isAmbient ? 0.14 : 0.07), radius: 3, y: 2)
                            .shadow(color: .black.opacity(surface.isAmbient ? 0.22 : 0.09), radius: 9, y: 4)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.968))
                        .disabled(pickedSections.isEmpty)
                        .opacity(pickedSections.isEmpty ? 0.38 : 1)
                    }
                }
                .frame(height: btnH)
            }
            .padding(isMac ? 12 : 15)
            .background(surface.cardFill, in: RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cardRadius, style: .continuous).strokeBorder(surface.cardStroke, lineWidth: 0.5))
            .shadow(color: surface.cardShadow, radius: surface.isAmbient ? 12 : 8, y: surface.isAmbient ? 5 : 3)

            // Frosted Grouped Settings Card (clean inset highlight pill so outer glass card stays intact on all 4 sides)
            let chapActive = isMac && macRightTab == .chapters
            let engActive = isMac && macRightTab == .engines
            VStack(spacing: isMac ? 2 : 0) {
                studioSettingsRow(
                    title: String(localized: "章节范围"),
                    value: stats.rowValue,
                    highlighted: chapActive,
                    isMac: isMac
                ) {
                    if isMac {
                        withAnimation(YYMotion.quick) { macRightTab = .chapters }
                    } else {
                        draftSections = pickedSections
                        withAnimation(YYMotion.standard) { route = .chapters }
                    }
                }
                if !isMac {
                    Rectangle().fill(surface.rowDiv).frame(height: 0.5).padding(.horizontal, 12)
                }
                studioSettingsRow(
                    title: String(localized: "语音服务"),
                    value: engOpt.name,
                    highlighted: engActive,
                    isMac: isMac
                ) {
                    if isMac {
                        withAnimation(YYMotion.quick) { macRightTab = .engines }
                    } else {
                        withAnimation(YYMotion.standard) { route = .engines }
                    }
                }
                if engOpt.supportsBgm {
                    Rectangle().fill(surface.rowDiv).frame(height: 0.5).padding(.horizontal, isMac ? 10 : 12)
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(String(localized: "背景配乐"))
                                .font(YYUI.font(isMac ? 12.5 : 13.5, .medium))
                                .foregroundStyle(surface.fg1)
                            Text(String(localized: "仅在情绪转折处克制加入"))
                                .font(YYUI.font(isMac ? 10.5 : 11.5))
                                .foregroundStyle(surface.fg3)
                        }
                        Spacer()
                        TheatreNeutralToggle(isOn: $bgmOn, offColor: surface.switchOff, onColor: surface.switchOn, luminousRim: surface.isAmbient || surface.isDark, compact: isMac)
                    }
                    .padding(.horizontal, isMac ? 10 : 12)
                    .padding(.vertical, isMac ? 8 : 11)
                }
            }
            .padding(isMac ? 4 : 3)
            .background(surface.cardFill, in: RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cardRadius, style: .continuous).strokeBorder(surface.cardStroke, lineWidth: 0.5))
            .shadow(color: surface.cardShadow, radius: surface.isAmbient ? 12 : 8, y: surface.isAmbient ? 5 : 3)
        }
    }

    private func studioSettingsRow(title: String, value: String, highlighted: Bool, isMac: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(YYUI.font(isMac ? 12.5 : 13.5, highlighted ? .semibold : .medium))
                    .foregroundStyle(surface.fg1)
                Spacer()
                Text(value)
                    .font(YYUI.font(isMac ? 11.5 : 12.5))
                    .foregroundStyle(surface.fg2)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: isMac ? 9.5 : 10.5, weight: .semibold))
                    .foregroundStyle(surface.fg3)
            }
            .padding(.horizontal, isMac ? 10 : 12)
            .frame(minHeight: isMac ? 36 : 46)
            .background(
                highlighted ? surface.secFill : Color.clear,
                in: RoundedRectangle(cornerRadius: isMac ? 11 : 14, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func auditionDrawer(castList: [(id: String, name: String, glyph: String, hex: String)]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                if let audID = auditionCharID,
                   let item = castList.first(where: { $0.id == audID }) {
                    let quote = CastVoiceHelper.sampleQuotes(core: core, bookID: bookID, section: currentSection, charID: audID).first?.text ?? ""
                    SpeakingBars(color: surface.fg1, paused: false)
                    Text("\(item.name)：\(quote)")
                        .font(YYUI.serif(12.5, .regular))
                        .foregroundStyle(surface.fg1)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(String(localized: "停止")) {
                        Voices.stopPreview()
                        auditionCharID = nil
                    }
                    .font(YYUI.font(11.5, .semibold))
                    .foregroundStyle(surface.priFg)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(surface.priFill, in: .capsule)
                    .buttonStyle(.plain)
                } else {
                    Text(String(localized: "点击任意角色试听一句真台词"))
                        .font(YYUI.font(12))
                        .foregroundStyle(surface.fg2)
                    Spacer()
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 6)], spacing: 6) {
                ForEach(castList, id: \.id) { item in
                    let playing = auditionCharID == item.id
                    Button {
                        if playing {
                            Voices.stopPreview()
                            auditionCharID = nil
                        } else {
                            let voice = CastVoiceHelper.resolvedVoice(for: item.id, bookID: bookID, language: language, config: castConfig, characters: characters, player: player)
                            guard let voice else { return }
                            let sample = CastVoiceHelper.sampleQuotes(core: core, bookID: bookID, section: currentSection, charID: item.id).first
                            auditionCharID = item.id
                            Voices.preview(voice, text: sample?.text ?? String(localized: "你好，这一段由我来读。"), language: language) {
                                if auditionCharID == item.id { auditionCharID = nil }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            studioMiniAvatar(glyph: item.glyph, hex: item.hex, onWhitePill: playing)
                            Text(item.name)
                                .font(YYUI.font(12, playing ? .semibold : .regular))
                                .foregroundStyle(playing ? surface.priFg : surface.fg1)
                                .lineLimit(1)
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, 9)
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                        .background(playing ? surface.priFill : surface.secFill, in: .capsule)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.95))
                }
            }
        }
        .padding(12)
        .background(surface.cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(surface.cardStroke, lineWidth: 0.5))
    }

    private func studioMiniAvatar(glyph: String, hex: String, size: CGFloat = 23, onWhitePill: Bool = false) -> some View {
        let base = Color(castHex: hex)
        return Text(glyph)
            .font(YYUI.serif(size * 0.46, .semibold))
            .foregroundStyle(onWhitePill ? base : (surface.isAmbient ? Color.white.opacity(0.94) : base))
            .frame(width: size, height: size)
            .background {
                if onWhitePill {
                    Circle().fill(base.opacity(0.20))
                } else if surface.isAmbient {
                    ZStack {
                        Circle().fill(Color(red: 0.102, green: 0.118, blue: 0.102).opacity(0.76))
                        Circle().fill(base.opacity(0.42))
                    }
                } else {
                    Circle().fill(base.opacity(0.18))
                }
            }
            .overlay(Circle().strokeBorder(Color.white.opacity(surface.isAmbient ? 0.22 : 0.48), lineWidth: 1.2))
    }

    private func bookCoverCard(width: CGFloat, height: CGFloat) -> some View {
        TheatreCoverCard(
            coverImage: coverImage,
            bookTitle: bookTitle,
            width: width,
            height: height,
            isAmbient: surface.isAmbient
        )
    }

    // iOS 05b Chapters Screen: Native iOS Symmetrical Top Bar (取消 | 选择章节+摘要 | 完成)
    private var phoneChaptersScreen: some View {
        let draftStats = rangeSummary(draftSections)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(String(localized: "取消")) {
                    withAnimation(YYMotion.standard) { route = .make }
                }
                .font(YYUI.font(14, .medium))
                .foregroundStyle(YYColor.t2)
                .frame(minWidth: 56, alignment: .leading)
                .buttonStyle(.plain)

                VStack(spacing: 1) {
                    Text(String(localized: "选择章节"))
                        .font(YYUI.font(15, .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(draftSections.isEmpty ? String(localized: "请至少选 1 章") : draftStats.shortMeta)
                        .font(YYUI.font(11).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)

                Button(String(localized: "完成")) {
                    pickedSections = draftSections
                    withAnimation(YYMotion.standard) { route = .make }
                }
                .font(YYUI.font(13, .semibold))
                .foregroundStyle(scheme == .dark ? Color(red: 0.094, green: 0.098, blue: 0.106) : YYColor.t1)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(scheme == .dark ? Color.white.opacity(0.92) : YYColor.card, in: .capsule)
                .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
                .disabled(draftSections.isEmpty)
                .opacity(draftSections.isEmpty ? 0.35 : 1)
                .buttonStyle(YYPressStyle(scale: 0.94))
                .frame(minWidth: 56, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            ScrollView {
                TheatreChapterPickerView(
                    sections: sections,
                    tocTitles: tocTitlesBySection,
                    currentSection: currentSection,
                    readySections: Set(episodesBySection.values.filter { $0.status == .ready }.map(\.section)),
                    selected: $draftSections,
                    isMac: false
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 36)
            }
        }
        .background(YYColor.bg.ignoresSafeArea())
    }

    private var phoneEnginesScreen: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(YYMotion.standard) { route = .make }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .frame(width: 34, height: 34)
                        .background(YYColor.card, in: .circle)
                }
                .buttonStyle(.plain)
                Spacer()
                Text(String(localized: "语音服务"))
                    .font(YYUI.font(15, .semibold))
                    .foregroundStyle(YYColor.t1)
                Spacer()
                Color.clear.frame(width: 34, height: 34)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            ScrollView {
                enginePickerBody
                    .padding(.horizontal, 16)
                    .padding(.bottom, 32)
            }
        }
        .background(YYColor.bg.ignoresSafeArea())
    }

    private var enginePickerBody: some View {
        let avail = TheatreEngineOption.all.filter { TheatreWorker.isEngineConfigured($0.engine) }
        let unavail = TheatreEngineOption.all.filter { !TheatreWorker.isEngineConfigured($0.engine) }
        return VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "当前可用"))
                .font(YYUI.font(12, .semibold))
                .foregroundStyle(YYColor.t2)
            VStack(spacing: 0) {
                ForEach(Array(avail.enumerated()), id: \.element.id) { idx, opt in
                    if idx > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 56) }
                    engineRow(opt, available: true)
                }
            }
            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if !unavail.isEmpty {
                HStack {
                    Text(String(localized: "更多可接入服务"))
                        .font(YYUI.font(12, .semibold))
                        .foregroundStyle(YYColor.t2)
                    Spacer()
                    Text(String(localized: "需在设置中填密钥"))
                        .font(YYUI.font(11))
                        .foregroundStyle(YYColor.t3)
                }
                VStack(spacing: 0) {
                    ForEach(Array(unavail.enumerated()), id: \.element.id) { idx, opt in
                        if idx > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 56) }
                        engineRow(opt, available: false)
                    }
                }
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func engineRow(_ opt: TheatreEngineOption, available: Bool) -> some View {
        let sel = opt.engine == selectedEngine
        return Button {
            guard available else { return }
            selectedEngine = opt.engine
            #if os(iOS)
            withAnimation(YYMotion.standard) { route = .make }
            #endif
        } label: {
            HStack(spacing: 11) {
                Image(systemName: opt.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(available ? YYColor.t1 : YYColor.t3)
                    .frame(width: 34, height: 34)
                    .background(YYColor.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(opt.name)
                            .font(YYUI.font(13.5, sel ? .semibold : .medium))
                            .foregroundStyle(available ? YYColor.t1 : YYColor.t2)
                        Spacer()
                        Text(opt.price)
                            .font(YYUI.font(11.5).monospacedDigit())
                            .foregroundStyle(YYColor.t2)
                    }
                    HStack(spacing: 5) {
                        ForEach(opt.tags, id: \.self) { tg in
                            Text(tg)
                                .font(YYUI.font(10.5))
                                .foregroundStyle(YYColor.t2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(YYColor.card, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                }
                if available && sel {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: Helpers & Actions

    private func reloadState() {
        let eps = (try? core.theatreListEpisodes(bookId: bookID)) ?? []
        var map: [UInt32: TheatreEpisode] = [:]
        for ep in eps { map[ep.section] = ep }
        episodesBySection = map
        characters = (try? core.castCharacters(bookId: bookID, uptoSection: currentSection)) ?? []
        if let cfg = try? core.castConfig(bookId: bookID) { castConfig = cfg }
    }

    private func decideInitialRoute() {
        #if DEBUG
        if let forced = UserDefaults.standard.string(forKey: "debugTheatreRoute") {
            switch forced {
            case "make": route = .make; return
            case "progress": route = .progress(currentSection); return
            case "stage", "stageText", "stageScenes": route = .stage(currentSection); return
            default: break
            }
        }
        #endif
        if worker.isBusy(bookID: bookID, section: currentSection) {
            route = .progress(currentSection)
        } else if let ep = episodesBySection[currentSection], ep.status == .ready {
            route = .stage(currentSection)
        } else if case .failed = worker.jobState(bookID: bookID, section: currentSection) {
            route = .progress(currentSection)
        } else {
            route = .make
        }
    }

    private func beginGeneration() {
        let sorted = pickedSections.sorted()
        guard let first = sorted.first else { return }
        let note: String? = (TheatreEngineOption.option(for: selectedEngine).supportsBgm && !bgmOn)
            ? "不要背景配乐，只保留人声与自然环境声。"
            : nil
        worker.generateChapters(
            core: core,
            dataDir: dataDir,
            bookID: bookID,
            sections: sorted,
            language: language,
            defaultNarratorID: defaultNarratorID,
            preferredEngine: selectedEngine,
            directorNote: note
        )
        withAnimation(YYMotion.standard) { route = .progress(first) }
    }

    private func auditionCharacters() -> [(id: String, name: String, glyph: String, hex: String)] {
        var out: [(String, String, String, String)] = [("nar", String(localized: "旁白"), String(localized: "旁"), "#797B82")]
        let active = characters.filter { $0.linesHere > 0 }.sorted { $0.linesHere > $1.linesHere }
        let others = characters.filter { $0.linesHere == 0 }.sorted { $0.linesSoFar > $1.linesSoFar }
        for c in (active + others).prefix(7) {
            out.append((c.id, c.name, c.avatar, c.color))
        }
        return out
    }

    private var tocTitlesBySection: [UInt32: String] {
        var map: [UInt32: String] = [:]
        for item in toc {
            let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, map[item.section] == nil {
                map[item.section] = trimmed
            }
        }
        return map
    }

    private func sectionTitle(_ sec: UInt32) -> String {
        let idx = Int(sec)
        if idx >= 0 && idx < sections.count, let t = sections[idx].title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        if let tocTitle = tocTitlesBySection[sec], !tocTitle.isEmpty { return tocTitle }
        return String(localized: "第 \(sec + 1) 章")
    }

    private struct RangeSummary {
        let heroTitle: String
        let rowValue: String
        let shortTitle: String
        let compactMeta: String
        let shortMeta: String
        let metaLine: String
        let primaryButtonTitle: String
    }

    private func rangeSummary(_ set: Set<UInt32>) -> RangeSummary {
        let sorted = set.sorted()
        let count = sorted.count
        let eng = TheatreEngineOption.option(for: selectedEngine)
        let mins: Int = sorted.reduce(0) { acc, sec in
            let idx = Int(sec)
            if idx >= 0 && idx < sections.count {
                return acc + theatreEstimatedMinutes(sections[idx])
            }
            return acc + 10
        }
        let durStr = count == 0 ? "—" : (mins >= 60 ? String(localized: "约 \(mins / 60) 小时 \(mins % 60) 分") : String(localized: "约 \(mins) 分钟"))
        let waitStr = count == 0 ? "—" : (count == 1 ? String(localized: "3–5 分钟") : String(localized: "约 \(count * 3) 分钟"))
        let costStr: String = if count == 0 {
            "—"
        } else if let per = eng.perChapterYuan {
            per == 0 ? String(localized: "不额外计费") : String(format: "约 ¥%.1f", per * Double(count))
        } else {
            eng.price
        }
        if count == 0 {
            return RangeSummary(
                heroTitle: String(localized: "请选择章节"),
                rowValue: String(localized: "尚未选择"),
                shortTitle: String(localized: "未选章节"),
                compactMeta: String(localized: "未选章节"),
                shortMeta: String(localized: "请至少选 1 章"),
                metaLine: String(localized: "请先选择要生成的章节"),
                primaryButtonTitle: String(localized: "先选章节")
            )
        }
        if count == 1, let only = sorted.first {
            let t = sectionTitle(only)
        let shortT: String = {
            if let first = t.split(whereSeparator: { $0 == " " || $0 == "·" || $0 == "　" }).first, !first.isEmpty {
                return String(first)
            }
            return t
        }()
        return RangeSummary(
                heroTitle: t,
                rowValue: only == currentSection ? String(localized: "仅本章") : shortT,
                shortTitle: shortT,
                compactMeta: "\(shortT) · \(durStr)",
                shortMeta: "\(shortT) · \(durStr) · \(costStr)",
                metaLine: String(localized: "成品\(durStr) · 耗时 \(waitStr) · \(costStr)"),
                primaryButtonTitle: String(localized: "开始生成")
            )
        }
        let isContig = zip(sorted, sorted.dropFirst()).allSatisfy { $1 == $0 + 1 }
        let span = isContig
            ? String(localized: "第 \(sorted.first! + 1)–\(sorted.last! + 1) 章")
            : String(localized: "已选 \(count) 章")
        return RangeSummary(
            heroTitle: isContig ? String(localized: "\(span) · 共 \(count) 章") : span,
            rowValue: "\(span)（\(count) 章）",
            shortTitle: span,
            compactMeta: "\(span) · \(durStr)",
            shortMeta: "\(span) · \(durStr) · \(costStr)",
            metaLine: String(localized: "成品\(durStr) · 耗时 \(waitStr) · \(costStr)"),
            primaryButtonTitle: String(localized: "生成 \(count) 章")
        )
    }
}

// MARK: - 05b 120-Chapter Grid / List Picker (Range + Multi + Drag Select)

private struct CellFrameKey: PreferenceKey {
    static let defaultValue: [UInt32: CGRect] = [:]
    static func reduce(value: inout [UInt32: CGRect], nextValue: () -> [UInt32: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct TheatreChapterPickerView: View {
    private struct IndexedSection: Identifiable {
        let index: UInt32
        let summary: SectionSummary
        var id: UInt32 { index }
        var title: String? { summary.title }
        var estMinutes: Int { theatreEstimatedMinutes(summary) }
    }

    let sections: [SectionSummary]
    var tocTitles: [UInt32: String] = [:]
    let currentSection: UInt32
    let readySections: Set<UInt32>
    @Binding var selected: Set<UInt32>
    let isMac: Bool

    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    enum ViewKind { case grid, list }
    enum PickMode: String, Hashable { case range, multi }

    @State private var query = ""
    @State private var viewKind: ViewKind = .grid
    @State private var pickMode: PickMode = .range
    @State private var skipDone = true
    @State private var pageIndex = 0
    @State private var rangeAnchor: UInt32? = nil
    @State private var focusSection: UInt32 = 0
    @State private var cellFrames: [UInt32: CGRect] = [:]
    @State private var dragStartID: UInt32? = nil
    @State private var dragAddValue = true

    private let pageSize = 20

    private func resolvedTitle(for index: UInt32, summary: SectionSummary) -> String {
        if let t = summary.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        if let t = tocTitles[index], !t.isEmpty { return t }
        return String(localized: "第 \(index + 1) 章")
    }

    private var indexedSections: [IndexedSection] {
        sections.enumerated().map { IndexedSection(index: UInt32($0.offset), summary: $0.element) }
    }

    private var totalPages: Int {
        max(1, (sections.count + pageSize - 1) / pageSize)
    }

    private var effectiveView: ViewKind {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? viewKind : .list
    }

    private var visibleSlice: [IndexedSection] {
        let all = indexedSections
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            return all.filter { sec in
                let numStr = "\(sec.index + 1)"
                let t = resolvedTitle(for: sec.index, summary: sec.summary)
                return numStr == q || t.localizedCaseInsensitiveContains(q)
            }
        }
        let start = min(pageIndex * pageSize, all.count)
        let end = min(start + pageSize, all.count)
        guard start < end else { return [] }
        return Array(all[start ..< end])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isMac ? 7 : 9) {
            // Search + Grid/List Toggle
            HStack(spacing: isMac ? 6 : 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: isMac ? 12 : 13))
                        .foregroundStyle(YYColor.t3)
                    TextField(String(localized: "搜章节名或数字"), text: $query)
                        .textFieldStyle(.plain)
                        .font(YYUI.font(isMac ? 12 : 13))
                        .foregroundStyle(YYColor.t1)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: isMac ? 30 : 36)
                .background(isMac ? YYColor.inset : YYColor.card, in: RoundedRectangle(cornerRadius: isMac ? 8 : 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: isMac ? 8 : 10, style: .continuous).strokeBorder(isMac ? Color.clear : YYColor.line, lineWidth: 0.5))

                HStack(spacing: 2) {
                    viewToggleBtn(icon: "square.grid.2x2", active: effectiveView == .grid) {
                        query = ""
                        viewKind = .grid
                    }
                    viewToggleBtn(icon: "list.bullet", active: effectiveView == .list) {
                        viewKind = .list
                    }
                }
                .padding(2)
                .background(isMac ? YYColor.inset : YYColor.card, in: RoundedRectangle(cornerRadius: isMac ? 8 : 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: isMac ? 8 : 9, style: .continuous).strokeBorder(isMac ? Color.clear : YYColor.line, lineWidth: 0.5))
            }

            // Pick Mode + Skip Done
            HStack(spacing: 8) {
                YYSegments(
                    items: [
                        (PickMode.range, String(localized: "连选区间")),
                        (PickMode.multi, String(localized: "逐章多选")),
                    ],
                    selection: Binding(
                        get: { pickMode },
                        set: { pickMode = $0; rangeAnchor = nil }
                    ),
                    small: true
                )
                .frame(width: isMac ? 148 : 172)

                Spacer()

                Button {
                    skipDone.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: skipDone ? "checkmark.square.fill" : "square")
                            .font(.system(size: isMac ? 12 : 13))
                            .foregroundStyle(skipDone ? YYColor.t1 : YYColor.t3)
                        Text(String(localized: "跳过已生成"))
                            .font(YYUI.font(isMac ? 11 : 11.5, skipDone ? .medium : .regular))
                            .foregroundStyle(skipDone ? YYColor.t1 : YYColor.t2)
                    }
                    .padding(.horizontal, 5)
                    .frame(height: 26)
                }
                .buttonStyle(.plain)
            }

            // Focused chapter hint + 仅本章 / 清空
            HStack(spacing: 8) {
                Text(hintLine)
                    .font(YYUI.font(isMac ? 11.5 : 12))
                    .foregroundStyle(YYColor.t2)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(String(localized: "仅本章")) {
                    selected = [currentSection]
                    rangeAnchor = nil
                    pageIndex = Int(currentSection) / pageSize
                    focusSection = currentSection
                }
                .font(YYUI.font(isMac ? 11 : 11.5, .medium))
                .foregroundStyle(YYColor.t1)
                .buttonStyle(.plain)

                if !selected.isEmpty {
                    Button(String(localized: "清空")) {
                        selected.removeAll()
                        rangeAnchor = nil
                    }
                    .font(YYUI.font(isMac ? 11 : 11.5))
                    .foregroundStyle(YYColor.t3)
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: isMac ? 30 : 36)
            .background(isMac ? YYColor.inset : YYColor.card, in: RoundedRectangle(cornerRadius: isMac ? 8 : 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: isMac ? 8 : 10, style: .continuous).strokeBorder(isMac ? Color.clear : YYColor.line, lineWidth: 0.5))

            // 20-chapter jump tabs
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && totalPages > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(0 ..< totalPages, id: \.self) { p in
                            let lo = UInt32(p * pageSize)
                            let hi = UInt32(min(sections.count, (p + 1) * pageSize))
                            let hasSel = selected.contains(where: { $0 >= lo && $0 < hi })
                            let active = p == pageIndex
                            Button {
                                pageIndex = p
                            } label: {
                                HStack(spacing: 4) {
                                    Text("\(lo + 1)–\(hi)")
                                        .font(YYUI.font(isMac ? 11 : 11.5, active ? .semibold : .regular).monospacedDigit())
                                        .foregroundStyle(active ? YYColor.t1 : YYColor.t2)
                                    if hasSel {
                                        Circle()
                                            .fill(YYColor.t1.opacity(0.65))
                                            .frame(width: 4.5, height: 4.5)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .frame(height: isMac ? 24 : 27)
                                .background(active ? YYColor.card : (isMac ? YYColor.inset : YYColor.card), in: RoundedRectangle(cornerRadius: isMac ? 7 : 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: isMac ? 7 : 8, style: .continuous).strokeBorder(active ? YYColor.line : (isMac ? Color.clear : YYColor.line), lineWidth: 0.5))
                                .shadow(color: active ? Color.black.opacity(0.07) : Color.clear, radius: 2.5, y: 1)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            // Grid or List
            if effectiveView == .grid {
                gridBody
                legendRow
            } else {
                listBody
            }

            let regenCount = selected.filter { readySections.contains($0) }.count
            if regenCount > 0 {
                Text(String(localized: "已选含 \(regenCount) 章已生成，确认后将重新制作。"))
                    .font(YYUI.font(11))
                    .foregroundStyle(YYColor.t2)
                    .padding(.top, 2)
            }
        }
        .onAppear {
            focusSection = currentSection
            pageIndex = Int(currentSection) / pageSize
            #if os(macOS)
            DispatchQueue.main.async {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
            #endif
        }
    }

    private var gridBody: some View {
        let gap: CGFloat = 6
        let cols = Array(repeating: GridItem(.flexible(), spacing: gap), count: isMac ? 6 : 5)
        let sortedSel = selected.sorted()
        let lo = sortedSel.first
        let hi = sortedSel.last
        let cellRadius: CGFloat = isMac ? 9 : 10
        return LazyVGrid(columns: cols, spacing: gap) {
            ForEach(visibleSlice, id: \.index) { sec in
                let on = selected.contains(sec.index)
                let done = readySections.contains(sec.index)
                let isCur = sec.index == currentSection
                let isEdge = pickMode == .range && on && (sec.index == lo || sec.index == hi)
                Button {
                    handleTap(sec.index)
                } label: {
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: isMac ? 2 : 2) {
                            Text("\(sec.index + 1)")
                                .font(YYUI.font(isMac ? 13 : 14, on ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(YYColor.t1)
                            Text(done ? String(localized: "已生成") : (isCur ? String(localized: "当前") : "\(sec.estMinutes)\(String(localized: "分"))"))
                                .font(YYUI.font(isMac ? 9.5 : 9.5))
                                .foregroundStyle(done ? YYColor.ok : (on ? YYColor.t2 : YYColor.t3))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: isMac ? 44 : 50)
                        if isCur {
                            Circle()
                                .fill(YYColor.t1.opacity(0.75))
                                .frame(width: 4.5, height: 4.5)
                                .padding(5)
                        }
                    }
                    .background(
                        (done && on) ? YYColor.ok.opacity(0.11)
                            : isEdge ? YYColor.t1.opacity(0.10)
                            : on ? YYColor.t1.opacity(0.06)
                            : done ? YYColor.ok.opacity(0.08)
                            : (isMac ? YYColor.inset : YYColor.card),
                        in: RoundedRectangle(cornerRadius: cellRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cellRadius, style: .continuous)
                            .strokeBorder(
                                isEdge ? YYColor.t1.opacity(0.62)
                                    : on ? YYColor.t1.opacity(0.32)
                                    : isCur ? YYColor.t1.opacity(0.24)
                                    : (isMac ? Color.clear : YYColor.line),
                                lineWidth: isEdge ? 1.3 : (on || isCur ? 1 : 0.5)
                            )
                    )
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: CellFrameKey.self, value: [sec.index: geo.frame(in: .named("chGrid"))])
                        }
                    )
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .onHover { hovering in
                    if hovering { focusSection = sec.index }
                }
                #endif
            }
        }
        .coordinateSpace(name: "chGrid")
        .onPreferenceChange(CellFrameKey.self) { cellFrames = $0 }
        .simultaneousGesture(
            DragGesture(minimumDistance: 12, coordinateSpace: .named("chGrid"))
                .onChanged { value in
                    guard let hit = hitCell(at: value.location) else { return }
                    if dragStartID == nil {
                        dragStartID = hitCell(at: value.startLocation) ?? hit
                        dragAddValue = !selected.contains(dragStartID!)
                    }
                    guard let start = dragStartID else { return }
                    focusSection = hit
                    if pickMode == .range {
                        rangeAnchor = nil
                        applyRange(start, hit)
                    } else {
                        let a = min(start, hit), b = max(start, hit)
                        for id in a ... b {
                            if dragAddValue {
                                if !(skipDone && readySections.contains(id)) { selected.insert(id) }
                            } else {
                                selected.remove(id)
                            }
                        }
                    }
                }
                .onEnded { _ in
                    dragStartID = nil
                }
        )
    }

    private var listBody: some View {
        VStack(spacing: 0) {
            if visibleSlice.isEmpty {
                Text(String(localized: "未找到包含「\(query)」的章节"))
                    .font(YYUI.font(12.5))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                ForEach(Array(visibleSlice.enumerated()), id: \.element.index) { idx, sec in
                    if idx > 0 {
                        Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 14)
                    }
                    let on = selected.contains(sec.index)
                    let done = readySections.contains(sec.index)
                    let isCur = sec.index == currentSection
                    Button {
                        handleTap(sec.index)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(resolvedTitle(for: sec.index, summary: sec.summary))
                                        .font(YYUI.font(isMac ? 12.5 : 13.5, on ? .semibold : .medium))
                                        .foregroundStyle(YYColor.t1)
                                        .lineLimit(1)
                                    if isCur {
                                        HStack(spacing: 4) {
                                            Circle().fill(YYColor.t1.opacity(0.75)).frame(width: 4.5, height: 4.5)
                                            Text(String(localized: "当前阅读"))
                                        }
                                        .font(YYUI.font(10.5, .medium))
                                        .foregroundStyle(YYColor.t2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
                                    }
                                    if done {
                                        Text(String(localized: "已生成"))
                                            .font(YYUI.font(10.5))
                                            .foregroundStyle(YYColor.t2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    }
                                }
                                Text(String(localized: "第 \(sec.index + 1) 章 · 约 \(sec.estMinutes) 分钟"))
                                    .font(YYUI.font(11).monospacedDigit())
                                    .foregroundStyle(YYColor.t3)
                            }
                            Spacer()
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 18))
                                .foregroundStyle(on ? YYColor.t1 : YYColor.t3.opacity(0.45))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(on ? YYColor.t1.opacity(0.04) : Color.clear)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .background(isMac ? YYColor.inset : YYColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(isMac ? Color.clear : YYColor.line, lineWidth: 0.5))
    }

    private var legendRow: some View {
        HStack(spacing: 12) {
            legendItem(color: YYColor.t1.opacity(0.75), label: String(localized: "当前阅读"), circle: true)
            legendItem(color: YYColor.ok, label: String(localized: "已生成"), circle: false)
            legendItem(color: YYColor.t1.opacity(0.55), label: String(localized: "已选"), circle: false)
            Spacer()
            Text(pickMode == .range ? String(localized: "点起止或拖划") : String(localized: "点选或拖划"))
                .font(YYUI.font(11))
                .foregroundStyle(YYColor.t3)
        }
        .padding(.top, 2)
    }

    private func legendItem(color: Color, label: String, circle: Bool) -> some View {
        HStack(spacing: 4) {
            if circle {
                Circle().fill(color).frame(width: 7, height: 7)
            } else {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(color.opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(color, lineWidth: 0.9))
                    .frame(width: 8, height: 8)
            }
            Text(label).font(YYUI.font(11)).foregroundStyle(YYColor.t3)
        }
    }

    private func viewToggleBtn(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: isMac ? 12 : 13, weight: .medium))
                .foregroundStyle(active ? YYColor.t1 : YYColor.t3)
                .frame(width: isMac ? 27 : 31, height: isMac ? 25 : 30)
                .background(active ? (isMac ? YYColor.card : YYColor.inset) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: (active && isMac) ? Color.black.opacity(0.07) : Color.clear, radius: 2.5, y: 1)
        }
        .buttonStyle(.plain)
    }

    private var hintLine: String {
        if pickMode == .range, let anchor = rangeAnchor {
            return String(localized: "已定起点第 \(anchor + 1) 章，再点终点即可连选")
        }
        let idx = Int(focusSection)
        if idx >= 0 && idx < sections.count {
            let sec = sections[idx]
            let title = resolvedTitle(for: focusSection, summary: sec)
            let mins = theatreEstimatedMinutes(sec)
            return "\(title)（\(mins) \(String(localized: "分"))）"
        }
        return String(localized: "点起止连选或按住拖划")
    }

    private func hitCell(at point: CGPoint) -> UInt32? {
        cellFrames.first(where: { $0.value.contains(point) })?.key
    }

    private func handleTap(_ id: UInt32) {
        focusSection = id
        if pickMode == .range {
            if let anchor = rangeAnchor {
                if anchor == id {
                    rangeAnchor = nil
                } else {
                    applyRange(anchor, id)
                    rangeAnchor = nil
                }
            } else {
                rangeAnchor = id
                selected = [id]
            }
        } else {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        }
    }

    private func applyRange(_ a: UInt32, _ b: UInt32) {
        let lo = min(a, b), hi = max(a, b)
        var next = Set<UInt32>()
        for id in lo ... hi {
            if skipDone && readySections.contains(id) { continue }
            next.insert(id)
        }
        if next.isEmpty { next.insert(b) }
        selected = next
    }
}

// MARK: - 06 Progress View (macOS: 方案 A 叙声双栏全宽清单 | iOS: 竖屏进度页)

struct TheatreProgressView: View {
    let core: YuyueCore
    let dataDir: URL
    let bookID: String
    let bookTitle: String
    var coverImage: CGImage? = nil
    var coverTone: CoverTones.Tone? = nil
    let section: UInt32
    let chapterTitle: String
    let language: String
    let defaultNarratorID: String
    let preferredEngine: TheatreEngine
    let episode: TheatreEpisode?
    let onOpenStage: (UInt32, UInt32) -> Void
    let onMinimize: () -> Void

    @AppStorage("theatre.surface") private var surfaceRaw = TheatreSurfaceMode.ambient.rawValue
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @Environment(\.colorScheme) private var scheme

    private var surface: TheatreSurfaceTokens {
        TheatreSurfaceTokens(
            isAmbient: surfaceRaw == TheatreSurfaceMode.ambient.rawValue,
            isDark: scheme == .dark,
            accentID: tintID,
            coverTone: coverTone
        )
    }

    private var shortChapterLabel: String {
        let t = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = t.split(whereSeparator: { $0 == " " || $0 == "·" || $0 == "　" }).first, !first.isEmpty {
            return String(first)
        }
        return t
    }

    private var worker: TheatreWorker { TheatreWorker.shared }

    private var job: TheatreWorker.JobState {
        worker.jobState(bookID: bookID, section: section)
    }

    private var isDebugProgressPreview: Bool {
        #if DEBUG
        if case .idle = job,
           episode?.status == .ready,
           UserDefaults.standard.string(forKey: "debugTheatreRoute") == "progress" {
            return true
        }
        #endif
        return false
    }

    private var readyScenes: [TheatreScene] {
        let all = episode?.scenes ?? []
        if isDebugProgressPreview {
            return Array(all.prefix(2))
        }
        return all.filter { TheatreWorker.playableRelPath(for: $0) != nil }
    }

    private var percent: Int {
        if isDebugProgressPreview { return 66 }
        switch job {
        case .scripting(let part, let total):
            return min(24, Int(Double(max(1, part)) / Double(max(1, total)) * 22.0))
        case .rendering(let done, let total, _):
            return min(96, 24 + Int((Double(done) + 0.45) / Double(max(1, total)) * 70.0))
        case .retaking:
            return 80
        case .failed:
            return max(15, Int(Double(readyScenes.count) / Double(max(1, episode?.scenes.count ?? 4)) * 90.0))
        case .idle:
            return episode?.status == .ready ? 100 : 12
        }
    }

    var body: some View {
        #if os(macOS)
        macSplitProgressBody
        #else
        phoneProgressBody
        #endif
    }

    #if os(macOS)
    private var macSplitProgressBody: some View {
        let scenes = episode?.scenes ?? []
        let engName = TheatreEngineOption.option(for: preferredEngine).name
        return HStack(spacing: 0) {
            // Left Ambient Cover & Pipeline Column (304pt, seamless continuation from 05 Studio)
            VStack(spacing: 0) {
                HStack {
                    Button(action: onMinimize) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(String(localized: "收起"))
                                .font(YYUI.font(12, .medium))
                        }
                        .foregroundStyle(surface.secFg)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(surface.roundFill, in: .capsule)
                        .overlay(Capsule().strokeBorder(surface.roundStroke, lineWidth: 0.5))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.95))

                    Spacer()

                    Menu {
                        Button {
                            withAnimation(YYMotion.standard) {
                                surfaceRaw = surface.isAmbient ? TheatreSurfaceMode.mist.rawValue : TheatreSurfaceMode.ambient.rawValue
                            }
                        } label: {
                            Label(
                                surface.isAmbient ? String(localized: "切至素白浅雾背景") : String(localized: "切至封面氛围背景"),
                                systemImage: "sparkles"
                            )
                        }
                        Divider()
                        Button(role: .destructive) {
                            worker.cancel(bookID: bookID, section: section)
                            onMinimize()
                        } label: {
                            Label(String(localized: "取消生成"), systemImage: "xmark")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(surface.secFg)
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 28, height: 28)
                    .background(surface.roundFill, in: .circle)
                    .overlay(Circle().strokeBorder(surface.roundStroke, lineWidth: 0.5))
                }
                .padding(.bottom, 8)

                VStack(spacing: 0) {
                    TheatreCoverCard(
                        coverImage: coverImage,
                        bookTitle: bookTitle,
                        width: 68,
                        height: 92,
                        isAmbient: surface.isAmbient,
                        cornerRadius: 7
                    )

                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(percent)")
                            .font(.system(size: 40, weight: .bold).monospacedDigit())
                            .foregroundStyle(surface.fg1)
                        Text("%")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(surface.fg2)
                    }
                    .padding(.top, 11)

                    Text(chapterTitle)
                        .font(YYUI.serif(14.5, .semibold))
                        .foregroundStyle(surface.fg1)
                        .lineLimit(1)
                        .padding(.top, 5)

                    Text(subtitleText)
                        .font(YYUI.font(11.5))
                        .foregroundStyle(surface.fg2)
                        .lineLimit(1)
                        .padding(.top, 3)

                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(surface.secFill)
                            Capsule()
                                .fill(isFailed ? YYColor.danger : (surface.isAmbient ? Color.white : YYColor.ok))
                                .frame(width: max(8, g.size.width * CGFloat(percent) / 100.0))
                        }
                    }
                    .frame(height: 3.5)
                    .padding(.top, 12)
                }
                .frame(maxWidth: .infinity)

                // Compact Frosted 4-step pipeline
                VStack(spacing: 0) {
                    macAmbientStageRow(title: String(localized: "读取章节"), state: stageState(0), value: shortChapterLabel)
                    Rectangle().fill(surface.rowDiv).frame(height: 0.5).padding(.leading, 34)
                    macAmbientStageRow(title: String(localized: "拆分段落"), state: stageState(1), value: episode.map { "\($0.scenes.count) 段" } ?? "")
                    Rectangle().fill(surface.rowDiv).frame(height: 0.5).padding(.leading, 34)
                    macAmbientStageRow(title: String(localized: "逐段生成"), state: stageState(2), value: renderingCounter)
                    Rectangle().fill(surface.rowDiv).frame(height: 0.5).padding(.leading, 34)
                    macAmbientStageRow(title: String(localized: "整理完成"), state: stageState(3), value: "")
                }
                .padding(.vertical, 3)
                .background(surface.cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(surface.cardStroke, lineWidth: 0.5))
                .padding(.top, 14)

                Spacer(minLength: 8)

                VStack(spacing: 8) {
                    if let firstReady = readyScenes.first {
                        Button {
                            onOpenStage(section, firstReady.sceneIndex)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill").font(.system(size: 10.5))
                                Text(percent >= 100 ? String(localized: "进入声剧舞台") : String(localized: "从第 1 段听起"))
                                    .font(YYUI.font(13, .semibold))
                            }
                            .foregroundStyle(surface.priFg)
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .background(surface.priFill, in: .capsule)
                            .shadow(color: .black.opacity(surface.isAmbient ? 0.22 : 0.08), radius: 9, y: 4)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.968))
                    }
                    Text(String(localized: "收起后可照常阅读，完成后保存在「有声」"))
                        .font(YYUI.font(11))
                        .foregroundStyle(surface.fg3)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 16)
            .frame(width: 304)
            .background(surface.backgroundGradient)

            Rectangle().fill(YYColor.line).frame(width: 0.5)

            // Right Pure White Full-Width Scene Track List (replaces cramped 2x2 grid!)
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(String(localized: "段落进度"))
                        .font(YYUI.font(13.5, .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(String(localized: "已有 \(readyScenes.count) / \(max(1, scenes.count)) 段可点听"))
                        .font(YYUI.font(11.5).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                    Spacer()
                    Text(engName)
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .padding(.horizontal, 18)
                .padding(.top, 15)
                .padding(.bottom, 10)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let batch = worker.batchByBook[bookID], batch.totalChapters > 1 {
                            HStack {
                                Text(String(localized: "正在处理第 \(batch.doneChapters + 1) / \(batch.totalChapters) 章 · \(chapterTitle)"))
                                    .font(YYUI.font(12, .medium))
                                    .foregroundStyle(YYColor.t1)
                                Spacer()
                                Text(String(localized: "后续 \(max(0, batch.totalChapters - batch.doneChapters - 1)) 章排队中"))
                                    .font(YYUI.font(11.5))
                                    .foregroundStyle(YYColor.t3)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .padding(.bottom, 4)
                        }

                        if case .failed(let msg) = job {
                            HStack(spacing: 10) {
                                Text(msg)
                                    .font(YYUI.font(12))
                                    .foregroundStyle(YYColor.t1)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button(String(localized: "重试")) {
                                    worker.renderMissingScenes(
                                        core: core,
                                        dataDir: dataDir,
                                        bookID: bookID,
                                        section: section,
                                        language: language,
                                        defaultNarratorID: defaultNarratorID,
                                        preferredEngine: preferredEngine
                                    )
                                }
                                .font(YYUI.font(12, .semibold))
                                .foregroundStyle(YYColor.danger)
                                .buttonStyle(.plain)
                            }
                            .padding(12)
                            .background(YYColor.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .padding(.bottom, 4)
                        }

                        ForEach(scenes, id: \.sceneIndex) { sc in
                            macProgressSceneRow(sc)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 16)
                    .yyHideMacScrollbars()
                }
                .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity)
            .background(YYColor.card)
        }
        .frame(width: 748, height: 504)
    }

    private func macAmbientStageRow(title: String, state: StageState, value: String) -> some View {
        HStack(spacing: 9) {
            Group {
                switch state {
                case .done:
                    ZStack {
                        Circle()
                            .fill(surface.isAmbient ? Color.white.opacity(0.24) : YYColor.ok)
                            .frame(width: 16, height: 16)
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                case .now:
                    TheatreRingSpinner(
                        color: surface.isAmbient ? .white : YYColor.ok,
                        size: 15,
                        lineWidth: 1.6
                    )
                case .fail:
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(YYColor.danger)
                case .wait:
                    Circle()
                        .strokeBorder(surface.rowDiv, lineWidth: 1.3)
                        .frame(width: 16, height: 16)
                }
            }
            .frame(width: 16, height: 16)

            Text(title)
                .font(YYUI.font(12.5))
                .foregroundStyle(state == .wait ? surface.fg3 : surface.fg1)
            Spacer()
            if !value.isEmpty {
                Text(value)
                    .font(YYUI.font(11.5).monospacedDigit())
                    .foregroundStyle(surface.fg3)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private func macProgressSceneRow(_ sc: TheatreScene) -> some View {
        let ready = isDebugProgressPreview ? sc.sceneIndex < 2 : (TheatreWorker.playableRelPath(for: sc) != nil)
        let active = isSceneActive(sc.sceneIndex)
        let cueBase = sc.ambienceCue.isEmpty ? sc.acousticSpace : sc.ambienceCue
        let durText = sc.durationMs > 0 ? String(format: "%d:%02d", Int(sc.durationMs / 1000) / 60, Int(sc.durationMs / 1000) % 60) : ""

        return Button {
            if ready { onOpenStage(section, sc.sceneIndex) }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if ready {
                        ZStack {
                            Circle().fill(YYColor.ok.opacity(0.11))
                            Image(systemName: "play.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(YYColor.ok)
                        }
                    } else if active {
                        ZStack {
                            Circle().fill(YYColor.card)
                            Circle().strokeBorder(YYColor.ok.opacity(0.38), lineWidth: 0.6)
                            TheatreRingSpinner(color: YYColor.ok, size: 14, lineWidth: 1.7)
                        }
                    } else {
                        ZStack {
                            Circle().fill(YYColor.inset)
                            Text("\(sc.sceneIndex + 1)")
                                .font(YYUI.font(12, .semibold).monospacedDigit())
                                .foregroundStyle(YYColor.t3)
                        }
                    }
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 7) {
                        Text("\(sc.sceneIndex + 1). \(TheatreStageView.cleanSceneTitle(sc.title))")
                            .font(YYUI.font(13.5, .semibold))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        if ready && !durText.isEmpty {
                            Text(durText)
                                .font(YYUI.font(11.5).monospacedDigit())
                                .foregroundStyle(YYColor.t3)
                        }
                    }
                    Text(active
                        ? "\(String(localized: "正在合成配音与环境声"))\(cueBase.isEmpty ? "" : " · \(cueBase)")"
                        : cueBase)
                        .font(YYUI.font(11.5))
                        .foregroundStyle(active ? YYColor.ok : YYColor.t2)
                        .lineLimit(1)
                    if active {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(YYColor.ok.opacity(0.18))
                                Capsule()
                                    .fill(YYColor.ok)
                                    .frame(width: max(10, g.size.width * (isDebugProgressPreview ? 0.38 : 0.52)))
                            }
                        }
                        .frame(height: 2.5)
                        .padding(.top, 4)
                    }
                }

                Spacer(minLength: 6)

                if ready {
                    HStack(spacing: 3) {
                        Text(String(localized: "试听"))
                            .font(YYUI.font(11.5, .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(YYColor.ok)
                } else if active {
                    Text(isDebugProgressPreview ? "38%" : String(localized: "生成中"))
                        .font(YYUI.font(11.5, .semibold).monospacedDigit())
                        .foregroundStyle(YYColor.ok)
                } else {
                    Text(String(localized: "等待中"))
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(active ? YYColor.ok.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(active ? YYColor.ok.opacity(0.38) : Color.clear, lineWidth: 1)
            )
            .opacity((!ready && !active) ? 0.62 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(ready)
    }
    #endif

    private var phoneProgressBody: some View {
        VStack(spacing: 0) {
            // Top bar: 收起 | 生成中 | ⋯
            HStack {
                Button(String(localized: "收起"), action: onMinimize)
                    .font(YYUI.font(13.5, .medium))
                    .foregroundStyle(YYColor.t2)
                    .frame(minWidth: 56, alignment: .leading)
                    .buttonStyle(.plain)

                VStack(spacing: 1) {
                    Text(percent >= 100 && !isFailed ? String(localized: "已就绪") : String(localized: "生成中"))
                        .font(YYUI.font(15, .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text("\(bookTitle) · \(String(localized: "声剧"))")
                        .font(YYUI.font(11))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)

                HStack {
                    Spacer(minLength: 0)
                    Menu {
                        Button(role: .destructive) {
                            worker.cancel(bookID: bookID, section: section)
                            onMinimize()
                        } label: {
                            Label(String(localized: "取消生成"), systemImage: "xmark")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .frame(width: 30, height: 30)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 30, height: 30)
                    .background(YYColor.card, in: .circle)
                    .overlay(Circle().strokeBorder(YYColor.line, lineWidth: 0.5))
                }
                .frame(minWidth: 56, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if let batch = worker.batchByBook[bookID], batch.totalChapters > 1 {
                        HStack {
                            Text(String(localized: "正在处理第 \(batch.doneChapters + 1) / \(batch.totalChapters) 章 · \(chapterTitle)"))
                                .font(YYUI.font(12, .medium))
                                .foregroundStyle(YYColor.t1)
                            Spacer()
                            Text(String(localized: "后续 \(max(0, batch.totalChapters - batch.doneChapters - 1)) 章排队中"))
                                .font(YYUI.font(11.5))
                                .foregroundStyle(YYColor.t3)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }

                    VStack(spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(percent)")
                                .font(.system(size: 40, weight: .bold).monospacedDigit())
                                .foregroundStyle(YYColor.t1)
                            Text("%")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(YYColor.t3)
                        }
                        Text(subtitleText)
                            .font(YYUI.font(12))
                            .foregroundStyle(YYColor.t2)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(YYColor.inset)
                                Capsule()
                                    .fill(isFailed ? YYColor.danger : YYColor.ok)
                                    .frame(width: max(8, g.size.width * CGFloat(percent) / 100.0))
                            }
                        }
                        .frame(height: 4)
                        .padding(.top, 9)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)

                    VStack(spacing: 0) {
                        stageRow(title: String(localized: "读取章节"), state: stageState(0), value: chapterTitle)
                        Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 14)
                        stageRow(title: String(localized: "拆分段落"), state: stageState(1), value: episode.map { "\($0.scenes.count) 段" } ?? "")
                        Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 14)
                        stageRow(title: String(localized: "逐段生成"), state: stageState(2), value: renderingCounter)
                        Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 14)
                        stageRow(title: String(localized: "整理完成"), state: stageState(3), value: "")
                    }
                    .background(YYColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))

                    if case .failed(let msg) = job {
                        HStack(spacing: 10) {
                            Text(msg)
                                .font(YYUI.font(12))
                                .foregroundStyle(YYColor.t1)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button(String(localized: "重试")) {
                                worker.renderMissingScenes(
                                    core: core,
                                    dataDir: dataDir,
                                    bookID: bookID,
                                    section: section,
                                    language: language,
                                    defaultNarratorID: defaultNarratorID,
                                    preferredEngine: preferredEngine
                                )
                            }
                            .font(YYUI.font(12, .semibold))
                            .foregroundStyle(YYColor.danger)
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                        .background(YYColor.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    let scenes = episode?.scenes ?? []
                    if !scenes.isEmpty {
                        HStack {
                            Text(String(localized: "\(scenes.count) 段进度"))
                                .font(YYUI.font(12.5, .semibold))
                                .foregroundStyle(YYColor.t2)
                            Spacer()
                            if let firstReady = readyScenes.first {
                                Button {
                                    onOpenStage(section, firstReady.sceneIndex)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "play.fill").font(.system(size: 9))
                                        Text(String(localized: "从第 1 段听起")).font(YYUI.font(11.5, .semibold))
                                    }
                                    .foregroundStyle(YYColor.t1)
                                    .padding(.horizontal, 10)
                                    .frame(height: 26)
                                    .background(YYColor.card, in: .capsule)
                                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                                    .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
                                }
                                .buttonStyle(YYPressStyle(scale: 0.94))
                            } else {
                                Text(String(localized: "准备中"))
                                    .font(YYUI.font(11.5))
                                    .foregroundStyle(YYColor.t3)
                            }
                        }

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                            ForEach(scenes, id: \.sceneIndex) { sc in
                                let ready = isDebugProgressPreview ? sc.sceneIndex < 2 : (TheatreWorker.playableRelPath(for: sc) != nil)
                                let active = isSceneActive(sc.sceneIndex)
                                Button {
                                    if ready { onOpenStage(section, sc.sceneIndex) }
                                } label: {
                                    HStack(spacing: 6) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(sc.sceneIndex + 1). \(TheatreStageView.cleanSceneTitle(sc.title))")
                                                .font(YYUI.font(12.5, .semibold))
                                                .foregroundStyle(ready ? YYColor.ok : YYColor.t1)
                                                .lineLimit(1)
                                            Text(ready ? String(localized: "已就绪 · 点击试听") : active ? (isDebugProgressPreview ? "\(String(localized: "生成中")) 38%" : String(localized: "生成中")) : String(localized: "等待中"))
                                                .font(YYUI.font(11))
                                                .foregroundStyle(ready ? YYColor.ok.opacity(0.88) : (active ? YYColor.ok : YYColor.t3))
                                        }
                                        Spacer(minLength: 2)
                                        if ready {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 10))
                                                .foregroundStyle(YYColor.ok)
                                        } else if active {
                                            ProgressView().controlSize(.mini)
                                        }
                                    }
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 9)
                                    .background((ready || active) ? YYColor.ok.opacity(0.09) : YYColor.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .strokeBorder(active ? YYColor.ok.opacity(0.75) : (ready ? YYColor.ok.opacity(0.38) : YYColor.line), lineWidth: active ? 1.2 : 0.6)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(!ready)
                            }
                        }
                    }

                    Text(String(localized: "点左上角「收起」可先去看书，任务在后台继续，完成后自动保存在「有声」中。"))
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
            .scrollIndicators(.hidden)
        }
        .background(YYColor.bg)
    }

    private var isFailed: Bool {
        if case .failed = job { return true }
        return false
    }

    private var subtitleText: String {
        if isDebugProgressPreview { return String(localized: "预计还需约 \(2) 分钟") }
        return switch job {
        case .scripting: String(localized: "正在编排声音导演分镜")
        case .rendering(let done, let total, _): String(localized: "预计还需约 \(max(1, total - done)) 分钟")
        case .retaking(let idx): String(localized: "正在重做第 \(idx + 1) 段")
        case .failed: String(localized: "部分段落暂时生成失败")
        case .idle: episode?.status == .ready ? String(localized: "全部段落已就绪") : String(localized: "正在准备任务")
        }
    }

    private var renderingCounter: String {
        if isDebugProgressPreview {
            let total = max(1, episode?.scenes.count ?? 4)
            return "\(min(total, 3)) / \(total)"
        }
        switch job {
        case .rendering(let done, let total, _):
            return "\(min(total, done + 1)) / \(total)"
        default:
            if let total = episode?.scenes.count, total > 0 {
                return "\(readyScenes.count) / \(total)"
            }
            return ""
        }
    }

    private enum StageState { case done, now, wait, fail }

    private func stageState(_ idx: Int) -> StageState {
        if isDebugProgressPreview {
            if idx < 2 { return .done }
            if idx == 2 { return .now }
            return .wait
        }
        let cur: Int = switch job {
        case .scripting: 1
        case .rendering, .retaking: 2
        case .failed: 2
        case .idle: episode?.status == .ready ? 4 : 0
        }
        if idx == 2 && isFailed { return .fail }
        if cur > idx { return .done }
        if cur == idx { return .now }
        return .wait
    }

    private func isSceneActive(_ sceneIdx: UInt32) -> Bool {
        if isDebugProgressPreview { return sceneIdx == 2 }
        if case .rendering(let done, _, _) = job { return UInt32(done) == sceneIdx }
        if case .retaking(let target) = job { return target == sceneIdx }
        return false
    }

    private func stageRow(title: String, state: StageState, value: String) -> some View {
        HStack(spacing: 10) {
            Group {
                switch state {
                case .done:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(YYColor.ok)
                case .now:
                    ProgressView().controlSize(.small)
                case .fail:
                    Image(systemName: "xmark.circle.fill").foregroundStyle(YYColor.danger)
                case .wait:
                    Circle().strokeBorder(YYColor.line, lineWidth: 1.5).frame(width: 16, height: 16)
                }
            }
            .frame(width: 18, height: 18)

            Text(title)
                .font(YYUI.font(13))
                .foregroundStyle(state == .wait ? YYColor.t3 : YYColor.t1)
            Spacer()
            if !value.isEmpty {
                Text(value)
                    .font(YYUI.font(12).monospacedDigit())
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 41)
    }
}

// MARK: - 07 Theatre Stage View (macOS: 方向 I 封面剧场左封右幕 | iOS: 竖屏无框舞台)

struct TheatreStageView: View {
    let core: YuyueCore
    let dataDir: URL
    let bookID: String
    let bookTitle: String
    var coverImage: CGImage? = nil
    var coverTone: CoverTones.Tone? = nil
    let section: UInt32
    let chapterTitle: String
    let language: String
    let defaultNarratorID: String
    let episode: TheatreEpisode?
    let episodesBySection: [UInt32: TheatreEpisode]
    let onOpenCast: () -> Void
    let onJumpToProse: (UInt32, Int) -> Void
    let onRefresh: () -> Void
    let onBack: () -> Void

    enum Tab: String, Hashable { case stage, text }
    enum MacTab: String, Hashable { case stage, text, scenes, cast }

    @AppStorage("theatre.surface") private var surfaceRaw = TheatreSurfaceMode.ambient.rawValue
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @Environment(\.colorScheme) private var scheme

    private var surface: TheatreSurfaceTokens {
        TheatreSurfaceTokens(
            isAmbient: surfaceRaw == TheatreSurfaceMode.ambient.rawValue,
            isDark: scheme == .dark,
            accentID: tintID,
            coverTone: coverTone
        )
    }

    @State private var tab: Tab = .stage
    @State private var macTab: MacTab = .stage
    @State private var activeSceneIdx: UInt32 = 0
    @State private var retakeTargetSceneIdx: UInt32 = 0
    @State private var scenesSheetShown = false
    @State private var retakeSheetShown = false
    @State private var exportSheetShown = false
    @State private var retakeDropBgm = false
    @State private var retakeNote = ""
    @State private var exportAllChapters = false
    @State private var exportError: String? = nil
    @State private var exporting = false
    @State private var proseSentences: [String] = []
    @State private var castColorsByName: [String: String] = [:]
    @State private var hoveredSceneIdx: UInt32? = nil
    #if os(iOS)
    @State private var exportShareURLs: [URL]? = nil
    #endif

    private var worker: TheatreWorker { TheatreWorker.shared }

    private var scenes: [TheatreScene] { episode?.scenes ?? [] }

    private var currentScene: TheatreScene? {
        scenes.first(where: { $0.sceneIndex == activeSceneIdx }) ?? scenes.first
    }

    private var isPlayingThisEpisode: Bool {
        worker.playingBookID == bookID && worker.playingSection == section && worker.isPlaying
    }

    var body: some View {
        Group {
            #if os(macOS)
            macCoverTheaterBody
            #else
            VStack(spacing: 0) {
                topBar
                stageOrTextBody
                transportFooter(isMac: false)
            }
            .background(YYColor.bg.ignoresSafeArea())
            #endif
        }
        .onAppear {
            #if DEBUG
            if let forced = UserDefaults.standard.string(forKey: "debugTheatreRoute") {
                if forced == "stageText" {
                    tab = .text
                    macTab = .text
                } else if forced == "stageScenes" {
                    macTab = .scenes
                }
            }
            #endif
            if let playing = worker.playingSceneIndex, worker.playingBookID == bookID, worker.playingSection == section {
                activeSceneIdx = playing
            } else if let withBackup = scenes.first(where: { $0.prevAudioRelPath?.isEmpty == false })?.sceneIndex {
                activeSceneIdx = withBackup
            } else if let first = scenes.first?.sceneIndex {
                activeSceneIdx = first
            }
            retakeTargetSceneIdx = activeSceneIdx
            proseSentences = (try? core.sentences(bookId: bookID, section: section)) ?? []
            if let chars = try? core.castCharacters(bookId: bookID, uptoSection: section) {
                var map: [String: String] = [:]
                for c in chars {
                    map[c.id] = c.color
                    map[c.name] = c.color
                }
                castColorsByName = map
            }
        }
        .onChange(of: worker.playingSceneIndex) { _, next in
            if let next, worker.playingBookID == bookID, worker.playingSection == section {
                activeSceneIdx = next
            }
        }
        .sheet(isPresented: $scenesSheetShown) {
            phoneScenesSheet
                .presentationDetents([.medium])
                .presentationBackground(YYColor.card)
        }
        .sheet(isPresented: $retakeSheetShown) {
            retakeSheet
                .presentationDetents([.medium])
                .presentationBackground(YYColor.bg)
        }
        .sheet(isPresented: $exportSheetShown) {
            exportSheet
                .presentationDetents([.medium])
                .presentationBackground(YYColor.bg)
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { exportShareURLs != nil }, set: { if !$0 { exportShareURLs = nil } })) {
            if let urls = exportShareURLs {
                ActivitySheet(items: urls)
            }
        }
        #endif
    }

    #if os(macOS)
    // Direction I: 封面剧场（左封右幕 · 852 × 556）
    private var macCoverTheaterBody: some View {
        let sc = currentScene
        let isRetaking: Bool = if case .retaking(let idx) = worker.jobState(bookID: bookID, section: section), idx == activeSceneIdx { true } else { false }
        let hasBackup = sc?.prevAudioRelPath?.isEmpty == false
        let curDur = max(1, worker.playingBookID == bookID && worker.playingSection == section ? worker.duration : Double(sc?.durationMs ?? 180_000) / 1000.0)
        let curTime = worker.playingBookID == bookID && worker.playingSection == section ? worker.currentTime : (sc.map { Double($0.durationMs) * 0.35 / 1000.0 } ?? 0)
        let totalSecs = scenes.reduce(0.0) { $0 + Double($1.durationMs) / 1000.0 }
        let activePos = (scenes.firstIndex(where: { $0.sceneIndex == activeSceneIdx }) ?? 0) + 1

        return HStack(spacing: 0) {
            // Left Ambient Cover + Integrated Playback Deck (316pt)
            VStack(spacing: 0) {
                HStack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(surface.secFg)
                            .frame(width: 28, height: 28)
                            .background(surface.roundFill, in: .circle)
                            .overlay(Circle().strokeBorder(surface.roundStroke, lineWidth: 0.5))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.93))
                    .help(String(localized: "返回阅读器"))

                    Spacer()

                    Button {
                        withAnimation(YYMotion.standard) {
                            surfaceRaw = surface.isAmbient ? TheatreSurfaceMode.mist.rawValue : TheatreSurfaceMode.ambient.rawValue
                        }
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(surface.secFg)
                            .frame(width: 28, height: 28)
                            .background(surface.roundFill, in: .circle)
                            .overlay(Circle().strokeBorder(surface.roundStroke, lineWidth: 0.5))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.93))
                    .help(String(localized: "切换封面氛围与素白浅雾背景"))
                }

                Spacer(minLength: 8)

                VStack(spacing: 0) {
                    TheatreCoverCard(
                        coverImage: coverImage,
                        bookTitle: bookTitle,
                        width: 136,
                        height: 184,
                        isAmbient: surface.isAmbient,
                        cornerRadius: 9
                    )

                    Text("\(shortChapterLabel) · \(String(localized: "第 \(activePos) / \(max(1, scenes.count)) 段"))")
                        .font(YYUI.font(11).monospacedDigit())
                        .foregroundStyle(surface.fg3)
                        .kerning(0.8)
                        .padding(.top, 15)

                    Text(sc.map { Self.cleanSceneTitle($0.title) } ?? chapterTitle)
                        .font(YYUI.serif(18, .bold))
                        .foregroundStyle(surface.fg1)
                        .lineLimit(1)
                        .padding(.top, 4)

                    if let sc {
                        Text(sc.ambienceCue.isEmpty ? sc.acousticSpace : sc.ambienceCue)
                            .font(YYUI.font(12))
                            .foregroundStyle(surface.fg2)
                            .lineLimit(1)
                            .padding(.top, 4)
                    }

                    if hasBackup && !isRetaking, let sc {
                        let showingV2 = sc.audioRelPath?.contains("_v2") == true
                        HStack(spacing: 6) {
                            Button {
                                _ = worker.swapSceneTake(core: core, dataDir: dataDir, bookID: bookID, section: section, sceneIndex: sc.sceneIndex)
                                onRefresh()
                            } label: {
                                Text(showingV2 ? String(localized: "第 2 版 · 切原版") : String(localized: "原版 · 切第 2 版"))
                                    .font(YYUI.font(11, .medium))
                                    .foregroundStyle(surface.fg1)
                                    .padding(.horizontal, 10)
                                    .frame(height: 24)
                                    .background(surface.secFill, in: .capsule)
                            }
                            .buttonStyle(YYPressStyle(scale: 0.95))

                            Button {
                                _ = worker.keepSceneTake(core: core, bookID: bookID, section: section, sceneIndex: sc.sceneIndex)
                                onRefresh()
                            } label: {
                                Text(String(localized: "采用"))
                                    .font(YYUI.font(11, .semibold))
                                    .foregroundStyle(surface.priFg)
                                    .padding(.horizontal, 10)
                                    .frame(height: 24)
                                    .background(surface.priFill, in: .capsule)
                            }
                            .buttonStyle(YYPressStyle(scale: 0.95))
                        }
                        .padding(.top, 10)
                    } else if isRetaking {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).scaleEffect(0.75).tint(surface.fg1)
                            Text(String(localized: "正在生成第 2 版"))
                                .font(YYUI.font(11))
                                .foregroundStyle(surface.fg2)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(surface.secFill, in: .capsule)
                        .padding(.top, 10)
                    }
                }
                .frame(maxWidth: .infinity)

                Spacer(minLength: 10)

                // Integrated Playback Deck
                VStack(spacing: 0) {
                    HStack(spacing: 4) {
                        ForEach(scenes, id: \.sceneIndex) { item in
                            let playable = TheatreWorker.playableRelPath(for: item) != nil
                            let fill: Double = item.sceneIndex < activeSceneIdx ? 1
                                : item.sceneIndex > activeSceneIdx ? 0
                                : min(1, max(0, curTime / curDur))
                            Button {
                                guard playable, let ep = episode else { return }
                                activeSceneIdx = item.sceneIndex
                                worker.play(episode: ep, dataDir: dataDir, sceneIndex: item.sceneIndex, bookTitle: bookTitle)
                            } label: {
                                GeometryReader { g in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(surface.scrubTrack)
                                        Capsule()
                                            .fill(item.sceneIndex == activeSceneIdx ? surface.scrubCur : surface.scrubDone)
                                            .frame(width: max(0, g.size.width * fill))
                                    }
                                }
                                .frame(height: item.sceneIndex == activeSceneIdx ? 4 : 3)
                                .padding(.vertical, 5)
                                .opacity(playable ? 1 : 0.35)
                            }
                            .buttonStyle(.plain)
                            .disabled(!playable)
                        }
                    }

                    HStack {
                        Text(formatClock(curTime))
                        Spacer()
                        Text("-\(formatClock(max(0, curDur - curTime)))")
                    }
                    .font(YYUI.font(10.5).monospacedDigit())
                    .foregroundStyle(surface.fg3)
                    .padding(.bottom, 10)

                    HStack(spacing: 16) {
                        Button { stepScene(-1) } label: {
                            Image(systemName: "backward.end.fill").font(.system(size: 13))
                                .foregroundStyle(surface.fg2)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)

                        Button { worker.seek(to: curTime - 15) } label: {
                            Image(systemName: "gobackward.15").font(.system(size: 16.5))
                                .foregroundStyle(surface.fg2)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)

                        Button {
                            guard let ep = episode else { return }
                            worker.togglePlayPause(episode: ep, dataDir: dataDir, bookTitle: bookTitle)
                        } label: {
                            Image(systemName: isPlayingThisEpisode ? "pause.fill" : "play.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(surface.priFg)
                                .frame(width: 44, height: 44)
                                .background(surface.priFill, in: .circle)
                                .shadow(color: .black.opacity(surface.isAmbient ? 0.24 : 0.10), radius: 10, y: 4)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.92))

                        Button { worker.seek(to: curTime + 30) } label: {
                            Image(systemName: "goforward.30").font(.system(size: 16.5))
                                .foregroundStyle(surface.fg2)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)

                        Button { stepScene(1) } label: {
                            Image(systemName: "forward.end.fill").font(.system(size: 13))
                                .foregroundStyle(surface.fg2)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                    }

                    Rectangle().fill(surface.rowDiv).frame(height: 0.5)
                        .padding(.top, 14)
                        .padding(.bottom, 10)

                    HStack {
                        Button {
                            worker.cyclePlaybackRate()
                        } label: {
                            Text(String(format: "%.1f×", worker.playbackRate))
                                .font(YYUI.font(11.5, .medium).monospacedDigit())
                                .foregroundStyle(surface.fg2)
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            retakeTargetSceneIdx = activeSceneIdx
                            retakeDropBgm = false
                            retakeNote = ""
                            retakeSheetShown = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.counterclockwise").font(.system(size: 11))
                                Text(String(localized: "重做这段")).font(YYUI.font(11.5, .medium))
                            }
                            .foregroundStyle(surface.fg2)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            exportError = nil
                            exportSheetShown = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "square.and.arrow.up").font(.system(size: 11))
                                Text(String(localized: "导出")).font(YYUI.font(11.5, .medium))
                            }
                            .foregroundStyle(surface.fg2)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 16)
            .frame(width: 316)
            .background(surface.backgroundGradient)

            Rectangle().fill(YYColor.line).frame(width: 0.5)

            // Right Editorial Paper Stage (536pt · 台词 / 原文 / 段落 / 演员 · Zero half-empty 3rd column!)
            VStack(spacing: 0) {
                HStack {
                    YYSegments(
                        items: [
                            (MacTab.stage, String(localized: "台词")),
                            (MacTab.text, String(localized: "原文")),
                            (MacTab.scenes, String(localized: "段落")),
                            (MacTab.cast, String(localized: "演员")),
                        ],
                        selection: $macTab,
                        small: true
                    )
                    .frame(width: 224)

                    Spacer()

                    if macTab == .text, let activeSent = worker.activeSourceSentence
                        ?? (currentScene?.events.first(where: { $0.kind == .dialogue })?.sourceSentence).map(Int.init) {
                        Button {
                            onJumpToProse(section, activeSent)
                        } label: {
                            Text(String(localized: "定位原文"))
                                .font(YYUI.font(11.5, .medium))
                                .foregroundStyle(YYColor.t2)
                                .padding(.horizontal, 10)
                                .frame(height: 25)
                                .background(YYColor.inset, in: .capsule)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(macTab == .stage
                            ? String(localized: "点击任意句跳播")
                            : (totalSecs > 0 ? "\(shortChapterLabel) · \(formatClock(totalSecs))" : shortChapterLabel))
                            .font(YYUI.font(11.5).monospacedDigit())
                            .foregroundStyle(YYColor.t3)
                    }
                }
                .padding(.horizontal, 24)
                .frame(height: 52)

                Group {
                    switch macTab {
                    case .stage:
                        editorialScriptBody
                    case .text:
                        proseFollowBody(showFloatingJump: false)
                    case .scenes:
                        macCleanSceneListBody
                    case .cast:
                        macCleanCastListBody
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .background(YYColor.card)
        }
        .frame(width: 852, height: 556)
    }

    private var editorialScriptBody: some View {
        Group {
            if let sc = currentScene {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(sc.events, id: \.eventIndex) { ev in
                                editorialEventRow(ev: ev, scene: sc)
                                    .id(ev.eventIndex)
                            }
                        }
                        .padding(.horizontal, 34)
                        .padding(.top, 18)
                        .padding(.bottom, 34)
                        .yyHideMacScrollbars()
                    }
                    .scrollIndicators(.hidden)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black, location: 0.06),
                                .init(color: .black, location: 0.90),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onChange(of: worker.activeEventIndex) { _, idx in
                        if let idx {
                            withAnimation(YYMotion.standard) {
                                proxy.scrollTo(idx, anchor: .center)
                            }
                        }
                    }
                }
            } else {
                Spacer()
                Text(String(localized: "暂无可播放段落"))
                    .font(YYUI.font(13))
                    .foregroundStyle(YYColor.t3)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func editorialEventRow(ev: TheatreEvent, scene: TheatreScene) -> some View {
        let liveIdx = (worker.playingBookID == bookID && worker.playingSection == section && worker.playingSceneIndex == scene.sceneIndex) ? worker.activeEventIndex : nil
        let defaultFocusIdx = scene.events.first(where: { $0.kind == .dialogue })?.eventIndex ?? scene.events.first?.eventIndex
        let focusIdx = liveIdx ?? defaultFocusIdx
        let isActive = focusIdx == ev.eventIndex
        let distance = focusIdx.map { Int(ev.eventIndex) - Int($0) } ?? 0
        let rowOpacity: Double = isActive ? 1.0 : (distance < 0 ? 0.42 : (distance == 1 ? 0.50 : 0.28))

        if ev.kind == .sfx {
            Text(ev.text)
                .font(YYUI.font(11.5))
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(YYColor.inset, in: .capsule)
                .padding(.leading, 15)
                .opacity(isActive ? 1 : 0.65)
        } else if ev.kind == .pause || ev.text.isEmpty {
            EmptyView()
        } else {
            let spk = scene.speakers.first(where: { $0.id == ev.speakerId })
            let name = spk?.name ?? String(localized: "旁白")
            let isNar = name == String(localized: "旁白")
            let glyph = String(name.prefix(1))
            let hex = speakerHexColor(id: ev.speakerId ?? "", name: name)
            let spColor = isNar ? YYColor.t2 : Color(castHex: hex)
            let isInner = ev.kind == .innerOs

            Button {
                if let ep = episode {
                    worker.seekToEvent(episode: ep, dataDir: dataDir, sceneIndex: scene.sceneIndex, event: ev, bookTitle: bookTitle)
                }
            } label: {
                HStack(alignment: .top, spacing: 13) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(isActive ? spColor : Color.clear)
                        .frame(width: 2.5)
                        .padding(.top, 3)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            if isNar {
                                CastGhostAvatar(glyph: glyph, size: 22, active: false)
                            } else {
                                CastAvatarCircle(avatar: glyph, hex: hex, size: 22, active: false)
                            }
                            Text(name)
                                .font(YYUI.font(12, .semibold))
                                .foregroundStyle(spColor)
                            if isInner {
                                Text("· \(String(localized: "内心"))")
                                    .font(YYUI.font(11.5))
                                    .foregroundStyle(YYColor.t3)
                            }
                            if !ev.direction.isEmpty {
                                Text("· \(ev.direction)")
                                    .font(YYUI.font(11.5))
                                    .foregroundStyle(YYColor.t3)
                                    .lineLimit(1)
                            }
                        }

                        Text(ev.text)
                            .font(YYUI.serif(isActive ? 21 : 16, isActive ? .medium : .regular))
                            .italic(isInner)
                            .foregroundStyle(isActive ? YYColor.t1 : (isInner ? YYColor.t2 : YYColor.t1.opacity(0.88)))
                            .lineSpacing(isActive ? 7 : 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .opacity(rowOpacity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var macCleanSceneListBody: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                ForEach(scenes, id: \.sceneIndex) { sc in
                    let playable = TheatreWorker.playableRelPath(for: sc) != nil
                    let isCur = sc.sceneIndex == activeSceneIdx
                    let cueText = [
                        sc.ambienceCue.isEmpty ? sc.acousticSpace : sc.ambienceCue,
                        sc.bgmCue?.isEmpty == false ? sc.bgmCue : nil,
                    ].compactMap { $0 }.joined(separator: " · ")

                    HStack(spacing: 12) {
                        Button {
                            guard playable, let ep = episode else { return }
                            activeSceneIdx = sc.sceneIndex
                            worker.play(episode: ep, dataDir: dataDir, sceneIndex: sc.sceneIndex, bookTitle: bookTitle)
                        } label: {
                            HStack(spacing: 12) {
                                Group {
                                    if isCur {
                                        SpeakingBars(color: YYColor.ok, paused: !isPlayingThisEpisode)
                                    } else {
                                        Text("\(sc.sceneIndex + 1)")
                                            .font(YYUI.font(12.5, .medium).monospacedDigit())
                                            .foregroundStyle(YYColor.t3)
                                    }
                                }
                                .frame(width: 20)

                                VStack(alignment: .leading, spacing: 2.5) {
                                    Text(Self.cleanSceneTitle(sc.title))
                                        .font(YYUI.font(14, isCur ? .semibold : .medium))
                                        .foregroundStyle(YYColor.t1)
                                        .lineLimit(1)
                                    Text(cueText)
                                        .font(YYUI.font(11.5))
                                        .foregroundStyle(YYColor.t3)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(!playable)

                        if isCur || hoveredSceneIdx == sc.sceneIndex {
                            Button {
                                retakeTargetSceneIdx = sc.sceneIndex
                                retakeDropBgm = false
                                retakeNote = ""
                                retakeSheetShown = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.counterclockwise").font(.system(size: 10.5))
                                    Text(String(localized: "重做")).font(YYUI.font(11.5))
                                }
                                .foregroundStyle(YYColor.t2)
                                .padding(.horizontal, 8)
                                .frame(height: 25)
                                .background(Color.clear, in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "重做第 \(sc.sceneIndex + 1) 段"))
                        }

                        if sc.durationMs > 0 {
                            Text(formatClock(Double(sc.durationMs) / 1000.0))
                                .font(YYUI.font(12).monospacedDigit())
                                .foregroundStyle(YYColor.t3)
                                .frame(minWidth: 34, alignment: .trailing)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(isCur ? YYColor.t1.opacity(0.06) : (hoveredSceneIdx == sc.sceneIndex ? YYColor.t1.opacity(0.03) : Color.clear), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .opacity(playable ? 1 : 0.45)
                    .onHover { over in
                        if over { hoveredSceneIdx = sc.sceneIndex } else if hoveredSceneIdx == sc.sceneIndex { hoveredSceneIdx = nil }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .yyHideMacScrollbars()
        }
        .scrollIndicators(.hidden)
    }

    private var macCleanCastListBody: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                if let sc = currentScene {
                    ForEach(sc.speakers, id: \.id) { sp in
                        let isNar = sp.name == String(localized: "旁白")
                        let hex = speakerHexColor(id: sp.id, name: sp.name)
                        let voiceTitle = sp.voiceId.flatMap { Voices.find($0, bookID: bookID) }.map(\.name)
                            ?? (sp.voicePersona.isEmpty ? String(localized: "默认声音") : sp.voicePersona)
                        Button(action: onOpenCast) {
                            HStack(spacing: 12) {
                                if isNar {
                                    CastGhostAvatar(glyph: String(sp.name.prefix(1)), size: 28, active: false)
                                } else {
                                    CastAvatarCircle(avatar: String(sp.name.prefix(1)), hex: hex, size: 28, active: false)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sp.name)
                                        .font(YYUI.font(14, .medium))
                                        .foregroundStyle(YYColor.t1)
                                    Text(voiceTitle)
                                        .font(YYUI.font(11.5))
                                        .foregroundStyle(YYColor.t3)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(YYColor.t3)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .yyHideMacScrollbars()
        }
        .scrollIndicators(.hidden)
    }
    #endif

    static func cleanSceneTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = trimmed.range(of: #"^\d+[\.、\s]+"#, options: .regularExpression) {
            let stripped = String(trimmed[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { return stripped }
        }
        return trimmed
    }

    private var shortChapterLabel: String {
        let t = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = t.split(whereSeparator: { $0 == " " || $0 == "·" || $0 == "　" }).first, !first.isEmpty {
            return String(first)
        }
        return t
    }

    private var topBar: some View {
        ZStack {
            HStack(spacing: 10) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .frame(width: 30, height: 30)
                        .background(YYColor.card, in: .circle)
                        .overlay(Circle().strokeBorder(YYColor.line, lineWidth: 0.5))
                }
                .buttonStyle(.plain)

                #if os(macOS)
                HStack(spacing: 6) {
                    Text(bookTitle)
                        .font(YYUI.font(13.5, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text("\(String(localized: "声剧")) · \(shortChapterLabel)")
                        .font(YYUI.font(12))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .frame(maxWidth: 320, alignment: .leading)
                #endif

                Spacer()

                #if os(macOS)
                Button {
                    worker.cyclePlaybackRate()
                } label: {
                    Text(String(format: "倍速 %.1f×", worker.playbackRate))
                        .font(YYUI.font(12.5, .medium).monospacedDigit())
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                #else
                Button(action: onOpenCast) {
                    Image(systemName: "person.2")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .frame(width: 32, height: 32)
                        .background(YYColor.card, in: .circle)
                }
                .buttonStyle(.plain)
                #endif
            }

            YYSegments(
                items: [(Tab.stage, String(localized: "舞台")), (Tab.text, String(localized: "原文"))],
                selection: $tab,
                small: true
            )
            .frame(width: 144)
        }
        .padding(.horizontal, 18)
        .frame(height: 46)
        .background(YYColor.bg)
    }

    @ViewBuilder
    private var stageOrTextBody: some View {
        if tab == .stage {
            stageTimelineBody
        } else {
            proseFollowBody(showFloatingJump: true)
        }
    }

    private var stageTimelineBody: some View {
        let sc = currentScene
        let isRetaking: Bool = if case .retaking(let idx) = worker.jobState(bookID: bookID, section: section), idx == activeSceneIdx { true } else { false }
        let hasBackup = sc?.prevAudioRelPath?.isEmpty == false

        return VStack(spacing: 0) {
            if let sc {
                VStack(spacing: 4) {
                    Text(String(localized: "第 \(sc.sceneIndex + 1) 段 · \(Self.cleanSceneTitle(sc.title))"))
                        .font(YYUI.font(15, .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(sc.ambienceCue.isEmpty ? sc.acousticSpace : sc.ambienceCue)
                        .font(YYUI.font(12))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)

                    if hasBackup && !isRetaking {
                        HStack(spacing: 8) {
                            let showingV2 = sc.audioRelPath?.contains("_v2") == true
                            Button {
                                _ = worker.swapSceneTake(core: core, dataDir: dataDir, bookID: bookID, section: section, sceneIndex: sc.sceneIndex)
                                onRefresh()
                            } label: {
                                Text(showingV2 ? String(localized: "当前第 2 版 · 切回原版") : String(localized: "当前原版 · 切至第 2 版"))
                                    .font(YYUI.font(11.5, .medium))
                                    .foregroundStyle(YYColor.t1)
                                    .padding(.horizontal, 11)
                                    .frame(height: 27)
                                    .background(YYColor.card, in: .capsule)
                                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                            }
                            .buttonStyle(YYPressStyle(scale: 0.96))

                            Button(String(localized: "采用此版")) {
                                _ = worker.keepSceneTake(core: core, bookID: bookID, section: section, sceneIndex: sc.sceneIndex)
                                onRefresh()
                            }
                            .font(YYUI.font(11.5, .semibold))
                            .foregroundStyle(YYColor.ok)
                            .padding(.horizontal, 11)
                            .frame(height: 27)
                            .background(YYColor.ok.opacity(0.11), in: .capsule)
                            .buttonStyle(YYPressStyle(scale: 0.95))
                        }
                        .padding(.top, 6)
                    }
                    if isRetaking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(String(localized: "正在生成第 2 版 · 当前照常播放原版"))
                                .font(YYUI.font(11.5))
                                .foregroundStyle(YYColor.t2)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(YYColor.card, in: .capsule)
                        .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 8)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(sc.events, id: \.eventIndex) { ev in
                                stageEventRow(ev: ev, scene: sc)
                                    .id(ev.eventIndex)
                            }
                        }
                        .frame(maxWidth: 504, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 32)
                        .padding(.vertical, 20)
                        .yyHideMacScrollbars()
                    }
                    .scrollIndicators(.hidden)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black, location: 0.06),
                                .init(color: .black, location: 0.92),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onChange(of: worker.activeEventIndex) { _, idx in
                        if let idx {
                            withAnimation(YYMotion.standard) {
                                proxy.scrollTo(idx, anchor: .center)
                            }
                        }
                    }
                }
            } else {
                Spacer()
                Text(String(localized: "暂无可播放段落"))
                    .font(YYUI.font(13))
                    .foregroundStyle(YYColor.t3)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func stageEventRow(ev: TheatreEvent, scene: TheatreScene) -> some View {
        let liveIdx = (worker.playingBookID == bookID && worker.playingSection == section && worker.playingSceneIndex == scene.sceneIndex) ? worker.activeEventIndex : nil
        let defaultFocusIdx = scene.events.first(where: { $0.kind == .dialogue })?.eventIndex ?? scene.events.first?.eventIndex
        let focusIdx = liveIdx ?? defaultFocusIdx
        let isActive = focusIdx == ev.eventIndex
        let distance = focusIdx.map { Int(ev.eventIndex) - Int($0) } ?? 0
        let rowOpacity: Double = isActive ? 1.0 : (abs(distance) <= 1 ? 0.58 : 0.36)
        if ev.kind == .sfx {
            Text(ev.text)
                .font(YYUI.font(11.5))
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(YYColor.card, in: .capsule)
                .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                .padding(.leading, 50)
                .opacity(isActive ? 1 : 0.62)
        } else if ev.kind == .pause || ev.text.isEmpty {
            EmptyView()
        } else {
            let spk = scene.speakers.first(where: { $0.id == ev.speakerId })
            let name = spk?.name ?? String(localized: "旁白")
            let glyph = String(name.prefix(1))
            let hex = speakerHexColor(id: ev.speakerId ?? "", name: name)
            let spColor = Color(castHex: hex)
            let isInner = ev.kind == .innerOs
            Button {
                if let ep = episode {
                    worker.seekToEvent(episode: ep, dataDir: dataDir, sceneIndex: scene.sceneIndex, event: ev, bookTitle: bookTitle)
                }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Group {
                        if name == String(localized: "旁白") {
                            CastGhostAvatar(glyph: glyph, size: isActive ? 38 : 28, active: isActive)
                        } else {
                            CastAvatarCircle(avatar: glyph, hex: hex, size: isActive ? 38 : 28, active: isActive)
                        }
                    }
                    .frame(width: 38, height: 38, alignment: .center)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(name)\(isInner ? " · \(String(localized: "内心"))" : "")\(ev.direction.isEmpty ? "" : " · \(ev.direction)")")
                            .font(YYUI.font(11.5, isActive ? .medium : .regular))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                        Text(ev.text)
                            .font(YYUI.serif(isActive ? 16 : 14.5, .regular))
                            .foregroundStyle(isActive ? YYColor.t1 : YYColor.t2)
                            .lineSpacing(4)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9.5)
                            .background(
                                isInner ? Color.clear : (isActive ? spColor.opacity(0.09) : YYColor.card.opacity(0.75)),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(
                                        isActive ? spColor.opacity(0.48) : (isInner ? YYColor.line : Color.clear),
                                        style: isInner ? StrokeStyle(lineWidth: 1, dash: [4, 3]) : StrokeStyle(lineWidth: 1)
                                    )
                            )
                    }
                    Spacer(minLength: 16)
                }
                .opacity(rowOpacity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func proseFollowBody(showFloatingJump: Bool) -> some View {
        let activeSentence = worker.activeSourceSentence
            ?? (currentScene?.events.first(where: { $0.kind == .dialogue })?.sourceSentence).map(Int.init)
        return ZStack(alignment: .topTrailing) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(proseSentences.enumerated()), id: \.offset) { idx, text in
                            let isCur = activeSentence == idx
                            let inActiveScene = currentScene.map { idx >= Int($0.firstSentence) && idx <= Int($0.lastSentence) } ?? false
                            Button {
                                onJumpToProse(section, idx)
                            } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(inActiveScene ? YYColor.ok.opacity(0.48) : YYColor.line.opacity(0.65))
                                        .frame(width: 2)
                                    Text(idx == 0 ? text : "　　\(text)")
                                        .font(YYUI.serif(idx == 0 ? 17.5 : 16, idx == 0 ? .semibold : .regular))
                                        .foregroundStyle(YYColor.t1)
                                        .lineSpacing(7.5)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(isCur ? YYColor.ok.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .id(idx)
                        }
                    }
                    .frame(maxWidth: 500, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 34)
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                    .yyHideMacScrollbars()
                }
                .scrollIndicators(.hidden)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.05),
                            .init(color: .black, location: 0.92),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onAppear {
                    if let activeSentence { proxy.scrollTo(activeSentence, anchor: .center) }
                }
            }

            if showFloatingJump, let activeSentence {
                Button {
                    onJumpToProse(section, activeSentence)
                } label: {
                    Text(String(localized: "定位原文"))
                        .font(YYUI.font(11.5, .medium))
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(YYColor.bg, in: .capsule)
                        .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
                .padding(.trailing, 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transportFooter(isMac: Bool) -> some View {
        let curDur = max(1, worker.playingBookID == bookID && worker.playingSection == section ? worker.duration : Double(currentScene?.durationMs ?? 180_000) / 1000.0)
        let curTime = worker.playingBookID == bookID && worker.playingSection == section ? worker.currentTime : (currentScene.map { Double($0.durationMs) * 0.35 / 1000.0 } ?? 0)
        return VStack(spacing: 8) {
            // Segmented scene scrub bar (v5-mac-07: completed dark neutral, active semantic green, future light track)
            HStack(spacing: 5) {
                ForEach(scenes, id: \.sceneIndex) { sc in
                    let playable = TheatreWorker.playableRelPath(for: sc) != nil
                    let fill: Double = sc.sceneIndex < activeSceneIdx ? 1
                        : sc.sceneIndex > activeSceneIdx ? 0
                        : min(1, max(0, curTime / curDur))
                    Button {
                        guard playable, let ep = episode else { return }
                        activeSceneIdx = sc.sceneIndex
                        worker.play(episode: ep, dataDir: dataDir, sceneIndex: sc.sceneIndex, bookTitle: bookTitle)
                    } label: {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(YYColor.inset)
                                Capsule()
                                    .fill(sc.sceneIndex == activeSceneIdx ? YYColor.ok : YYColor.t1.opacity(0.65))
                                    .frame(width: max(0, g.size.width * fill))
                            }
                        }
                        .frame(height: sc.sceneIndex == activeSceneIdx ? 4.5 : 3.5)
                        .padding(.vertical, 7)
                        .opacity(playable ? 1 : 0.32)
                    }
                    .buttonStyle(.plain)
                    .disabled(!playable)
                }
            }

            HStack {
                Text(formatClock(curTime))
                Spacer()
                Text("-\(formatClock(max(0, curDur - curTime)))")
            }
            .font(YYUI.font(11).monospacedDigit())
            .foregroundStyle(YYColor.t3)

            // Fixed aligned transport icons: |◀  ↺15  ▶/⏸  ↻30  ▶|
            HStack(spacing: isMac ? 32 : 24) {
                Button { stepScene(-1) } label: {
                    Image(systemName: "backward.end.fill").font(.system(size: 16))
                }
                .buttonStyle(.plain)
                .foregroundStyle(YYColor.t1)

                Button { worker.seek(to: curTime - 15) } label: {
                    Image(systemName: "gobackward.15").font(.system(size: 19))
                }
                .buttonStyle(.plain)
                .foregroundStyle(YYColor.t1)

                Button {
                    guard let ep = episode else { return }
                    worker.togglePlayPause(episode: ep, dataDir: dataDir, bookTitle: bookTitle)
                } label: {
                    Image(systemName: isPlayingThisEpisode ? "pause.fill" : "play.fill")
                        .font(.system(size: isMac ? 25 : 28))
                        .foregroundStyle(YYColor.t1)
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(YYPressStyle(scale: 0.92))

                Button { worker.seek(to: curTime + 30) } label: {
                    Image(systemName: "goforward.30").font(.system(size: 19))
                }
                .buttonStyle(.plain)
                .foregroundStyle(YYColor.t1)

                Button { stepScene(1) } label: {
                    Image(systemName: "forward.end.fill").font(.system(size: 16))
                }
                .buttonStyle(.plain)
                .foregroundStyle(YYColor.t1)
            }

            if !isMac {
                HStack(spacing: 0) {
                    phoneToolBtn(icon: "list.bullet", label: String(localized: "段落")) { scenesSheetShown = true }
                    phoneToolBtn(icon: "arrow.counterclockwise", label: String(localized: "重做这段")) {
                        retakeDropBgm = false
                        retakeNote = ""
                        retakeSheetShown = true
                    }
                    phoneToolBtn(text: String(format: "%.1f×", worker.playbackRate), label: String(localized: "倍速")) {
                        worker.cyclePlaybackRate()
                    }
                    phoneToolBtn(icon: "square.and.arrow.up", label: String(localized: "导出")) {
                        exportError = nil
                        exportSheetShown = true
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: isMac ? 540 : .infinity)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, isMac ? 36 : 20)
        .padding(.top, 4)
        .padding(.bottom, isMac ? 20 : 22)
    }

    private func phoneToolBtn(icon: String? = nil, text: String? = nil, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 16))
                } else if let text {
                    Text(text).font(YYUI.font(14, .semibold).monospacedDigit())
                }
                Text(label).font(YYUI.font(10.5))
            }
            .foregroundStyle(YYColor.t2)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
        }
        .buttonStyle(.plain)
    }

    private var sceneListBody: some View {
        VStack(spacing: 0) {
            ForEach(Array(scenes.enumerated()), id: \.element.sceneIndex) { idx, sc in
                if idx > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 36) }
                let playable = TheatreWorker.playableRelPath(for: sc) != nil
                let isCur = sc.sceneIndex == activeSceneIdx
                HStack(spacing: 6) {
                    Button {
                        guard playable, let ep = episode else { return }
                        activeSceneIdx = sc.sceneIndex
                        worker.play(episode: ep, dataDir: dataDir, sceneIndex: sc.sceneIndex, bookTitle: bookTitle)
                        scenesSheetShown = false
                    } label: {
                        HStack(spacing: 10) {
                            if isCur {
                                SpeakingBars(color: YYColor.ok, paused: !isPlayingThisEpisode)
                                    .frame(width: 18)
                            } else {
                                Text("\(sc.sceneIndex + 1)")
                                    .font(YYUI.font(12, .medium).monospacedDigit())
                                    .foregroundStyle(YYColor.t3)
                                    .frame(width: 18)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.cleanSceneTitle(sc.title))
                                    .font(YYUI.font(13, isCur ? .semibold : .regular))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                                Text(sc.ambienceCue.isEmpty ? sc.acousticSpace : sc.ambienceCue)
                                    .font(YYUI.font(11))
                                    .foregroundStyle(YYColor.t3)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if sc.durationMs > 0 {
                                Text(formatClock(Double(sc.durationMs) / 1000.0))
                                    .font(YYUI.font(11.5).monospacedDigit())
                                    .foregroundStyle(YYColor.t3)
                            }
                        }
                        .padding(.vertical, 10)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!playable)

                    Button {
                        retakeTargetSceneIdx = sc.sceneIndex
                        retakeDropBgm = false
                        retakeNote = ""
                        retakeSheetShown = true
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11.5))
                            .foregroundStyle(YYColor.t3)
                            .frame(width: 24, height: 24)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "重做第 \(sc.sceneIndex + 1) 段"))
                }
                .padding(.horizontal, 10)
                .opacity(playable ? 1 : 0.45)
            }
        }
        .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func speakerHexColor(id: String, name: String) -> String {
        if let hex = castColorsByName[id] ?? castColorsByName[name] { return hex }
        let palette = ["#5E7B95", "#8D6E7C", "#807958", "#5C8273", "#6E758C", "#8A6D5D"]
        var h: UInt64 = 14695981039346656037
        for b in name.utf8 { h ^= UInt64(b); h &*= 1099511628211 }
        return palette[Int(h % UInt64(palette.count))]
    }

    private var phoneScenesSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(String(localized: "段落")) · \(chapterTitle)")
                    .font(YYUI.font(15, .bold))
                    .foregroundStyle(YYColor.t1)
                Spacer()
                Button { scenesSheetShown = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 28, height: 28)
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(.plain)
            }
            ScrollView { sceneListBody }
        }
        .padding(18)
    }

    private var retakeSheet: some View {
        let targetIdx = retakeTargetSceneIdx
        let sc = scenes.first(where: { $0.sceneIndex == targetIdx }) ?? currentScene
        let engOpt = TheatreEngineOption.option(for: episode?.engine ?? .l2Sequential)
        let showBgm = engOpt.supportsBgm && (sc?.bgmCue?.isEmpty == false)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(String(localized: "重做第 \(targetIdx + 1) 段"))
                            .font(YYUI.font(16, .bold))
                            .foregroundStyle(YYColor.t1)
                        Text(String(localized: "保留原版"))
                            .font(YYUI.font(10.5, .medium))
                            .foregroundStyle(YYColor.ok)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(YYColor.ok.opacity(0.11), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    Text(String(localized: "\(sc?.title ?? "") · 完成前原版照常播放"))
                        .font(YYUI.font(12))
                        .foregroundStyle(YYColor.t3)
                }
                Spacer()
                Button { retakeSheetShown = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 28, height: 28)
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(.plain)
            }

            if showBgm, let bgm = sc?.bgmCue {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .font(.system(size: 14))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 28, height: 28)
                        .background(YYColor.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "本场配乐 · \(bgm)"))
                            .font(YYUI.font(13, .semibold))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text(retakeDropBgm ? String(localized: "第 2 版将去掉配乐，仅保留人声与环境声") : String(localized: "第 2 版保留当前配乐"))
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t3)
                    }
                    Spacer()
                    YYSwitch(isOn: Binding(get: { !retakeDropBgm }, set: { retakeDropBgm = !$0 }), label: String(localized: "保留配乐"))
                }
                .padding(11)
                .background(YYColor.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            TextField(String(localized: "补充调整说明，例如调整某位角色的语气或停顿节奏（可选）"), text: $retakeNote, axis: .vertical)
                .lineLimit(3 ... 5)
                .textFieldStyle(.plain)
                .font(YYUI.serif(14, .regular))
                .padding(12)
                .background(YYColor.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Spacer(minLength: 4)

            VStack(spacing: 8) {
                Text(String(localized: "当前服务：\(engOpt.name) · 预计 1–2 分钟"))
                    .font(YYUI.font(11.5))
                    .foregroundStyle(YYColor.t3)
                Button {
                    var noteParts: [String] = []
                    if showBgm && retakeDropBgm { noteParts.append("去掉背景配乐，只保留人声与环境声") }
                    if !retakeNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        noteParts.append(retakeNote.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    worker.retakeScene(
                        core: core,
                        dataDir: dataDir,
                        bookID: bookID,
                        section: section,
                        sceneIndex: targetIdx,
                        language: language,
                        defaultNarratorID: defaultNarratorID,
                        userNote: noteParts.isEmpty ? "微调表演节奏与语气自然度" : noteParts.joined(separator: "；")
                    )
                    retakeSheetShown = false
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 13.5, weight: .semibold))
                        Text(String(localized: "重新生成")).font(YYUI.font(14, .semibold))
                    }
                    .foregroundStyle(Color(red: 0.11, green: 0.118, blue: 0.133))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.white, in: .capsule)
                    .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                }
                .buttonStyle(YYPressStyle(scale: 0.968))
            }
        }
        .padding(18)
        #if os(macOS)
        .frame(width: 420, height: 340)
        #endif
    }

    private var exportSheet: some View {
        let readyEps = episodesBySection.values.filter { $0.status == .ready }.sorted { $0.section < $1.section }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "导出 M4B")).font(YYUI.font(16, .bold)).foregroundStyle(YYColor.t1)
                    Text("\(bookTitle) · \(exportAllChapters ? String(localized: "共 \(readyEps.count) 章") : chapterTitle).m4b")
                        .font(YYUI.font(12)).foregroundStyle(YYColor.t3)
                }
                Spacer()
                Button { exportSheetShown = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 28, height: 28)
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 0) {
                Button { exportAllChapters = false } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "仅导出本章")).font(YYUI.font(13.5, !exportAllChapters ? .semibold : .regular)).foregroundStyle(YYColor.t1)
                            Text("\(chapterTitle) · \(scenes.count) 段").font(YYUI.font(11.5)).foregroundStyle(YYColor.t3)
                        }
                        Spacer()
                        if !exportAllChapters { Image(systemName: "checkmark").foregroundStyle(YYColor.t1) }
                    }
                    .padding(13)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)

                if readyEps.count > 1 {
                    Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 13)
                    Button { exportAllChapters = true } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "已生成的全部章节")).font(YYUI.font(13.5, exportAllChapters ? .semibold : .regular)).foregroundStyle(YYColor.t1)
                                Text(String(localized: "共 \(readyEps.count) 章")).font(YYUI.font(11.5)).foregroundStyle(YYColor.t3)
                            }
                            Spacer()
                            if exportAllChapters { Image(systemName: "checkmark").foregroundStyle(YYColor.t1) }
                        }
                        .padding(13)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if let exportError {
                Text(exportError).font(YYUI.font(11.5)).foregroundStyle(YYColor.danger)
            }

            Spacer(minLength: 4)

            Button {
                runExport(sections: exportAllChapters ? readyEps.map(\.section) : [section])
            } label: {
                HStack(spacing: 7) {
                    if exporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 13.5, weight: .semibold))
                    }
                    Text(exporting ? String(localized: "正在导出") : String(localized: "导出 M4B")).font(YYUI.font(14, .semibold))
                }
                .foregroundStyle(Color(red: 0.11, green: 0.118, blue: 0.133))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Color.white, in: .capsule)
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
            }
            .buttonStyle(YYPressStyle(scale: 0.968))
            .disabled(exporting)
        }
        .padding(18)
        #if os(macOS)
        .frame(width: 410, height: 300)
        #endif
    }

    private func runExport(sections targetSections: [UInt32]) {
        let base = ChapterAudioExporter.sanitize(bookTitle).isEmpty ? "drama" : ChapterAudioExporter.sanitize(bookTitle)
        let filename = "\(base).m4b"
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        #else
        let dest = FileManager.default.temporaryDirectory.appending(path: filename)
        #endif
        exporting = true
        exportError = nil
        Task {
            do {
                if targetSections.count > 1 {
                    try await worker.exportBookM4B(core: core, dataDir: dataDir, bookID: bookID, sections: targetSections, destinationURL: dest)
                } else {
                    try await worker.exportM4B(core: core, dataDir: dataDir, bookID: bookID, section: targetSections.first ?? section, destinationURL: dest)
                }
                exporting = false
                exportSheetShown = false
                #if os(macOS)
                NSWorkspace.shared.activateFileViewerSelecting([dest])
                #else
                exportShareURLs = [dest]
                #endif
            } catch {
                exporting = false
                exportError = error.localizedDescription
            }
        }
    }

    private func stepScene(_ delta: Int) {
        guard let ep = episode,
              let pos = scenes.firstIndex(where: { $0.sceneIndex == activeSceneIdx }) else { return }
        let nextPos = pos + delta
        guard nextPos >= 0, nextPos < scenes.count else { return }
        let target = scenes[nextPos]
        guard TheatreWorker.playableRelPath(for: target) != nil else { return }
        activeSceneIdx = target.sceneIndex
        worker.play(episode: ep, dataDir: dataDir, sceneIndex: target.sceneIndex, bookTitle: bookTitle)
    }

    private func formatClock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - StoryWeave Neutral Switch (Luminous on Ambient/Dark, Charcoal on Light Mist)

private struct TheatreNeutralToggle: View {
    @Binding var isOn: Bool
    let offColor: Color
    let onColor: Color
    let luminousRim: Bool
    var compact: Bool = false

    var body: some View {
        let w: CGFloat = compact ? 36 : 42
        let h: CGFloat = compact ? 21 : 25
        let knob: CGFloat = compact ? 17 : 21
        Button {
            withAnimation(YYMotion.standard) { isOn.toggle() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? onColor : offColor)
                    .overlay {
                        if isOn && luminousRim {
                            Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
                        }
                    }
                    .frame(width: w, height: h)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.20), radius: 2, y: 1)
                    .frame(width: knob, height: knob)
                    .padding(2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(String(localized: "背景配乐")))
        .accessibilityValue(Text(isOn ? String(localized: "开") : String(localized: "关")))
    }
}
