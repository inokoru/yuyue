#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import YuyueCore

// MARK: - Track B: Audio Drama Side Panel ("有声剧")

/// Docked reader side panel for Track B ("有声剧", macOS Stage A MVP).
/// Matches Yuyue's `NotesPanel` (`温润手账卡`) + `MacSettings` (`YYGroup`/`YYSwitch`) grammar.
struct MacTheatrePanel: View {
    let model: ReaderModel

    @Environment(\.openSettings) private var openSettings
    @State private var episode: TheatreEpisode?
    @State private var selectedEngine: TheatreEngine? = nil

    private var section: UInt32 { model.section ?? 0 }
    private var language: String { model.detail?.summary.language ?? "zh" }
    private var bookTitle: String? { model.detail?.summary.title }
    private var chapterTitle: String? { model.chapterTitle ?? model.detail?.summary.title }
    private var worker: TheatreWorker { TheatreWorker.shared }
    private var dataDir: URL {
        LiveVoiceModel.context?.dataDir ?? ClonedVoices.dir.deletingLastPathComponent()
    }
    private var hasLLM: Bool { CastScriptWorker.llmConfig != nil }

    private var upcomingTextSections: [UInt32] {
        guard let sections = model.detail?.sections, let cur = model.section else { return [] }
        let start = Int(cur) + 1
        guard start < sections.count else { return [] }
        var out: [UInt32] = []
        for idx in start ..< sections.count {
            let s = sections[idx]
            if s.linear && s.kind == .text && !s.continued {
                out.append(UInt32(idx))
                if out.count >= 3 { break }
            }
        }
        return out
    }

    private var defaultNarratorID: String {
        let cfg = try? model.core.castConfig(bookId: model.bookID)
        return cfg?.narratorVoice ?? Player.savedVoiceID(for: language) ?? ""
    }

    private var headerSubtitle: String {
        if let live = worker.backgroundStatusText(bookID: model.bookID, section: section) {
            return live
        }
        if let ep = episode, !ep.scenes.isEmpty {
            return String(localized: "\(ep.scenes.count) 场 · \(formatDuration(Double(ep.totalDurationMs) / 1000.0))")
        }
        return String(localized: "本章未制作")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            panelHeader

            ScrollView {
                MacTheatreContentView(
                    core: model.core,
                    bookID: model.bookID,
                    section: section,
                    language: language,
                    bookTitle: bookTitle,
                    chapterTitle: chapterTitle,
                    upcomingSections: upcomingTextSections,
                    defaultNarratorID: defaultNarratorID,
                    selectedEngine: $selectedEngine,
                    onJumpToSentence: { sec, sent in model.jump(section: sec, sentence: sent) },
                    onOpenCompanionSettings: { openSettingsPage(.companion) },
                    onOpenVoiceSettings: { openSettingsPage(.listening) },
                    onSwitchToCast: { model.panel = .cast }
                )
                .padding(.horizontal, 1)
                .padding(.vertical, 2)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: "\(model.bookID):\(section)") { reloadEpisode() }
        .onReceive(NotificationCenter.default.publisher(for: TheatreWorker.updated)) { _ in
            reloadEpisode()
        }
    }

    private var panelHeader: some View {
        let playingThis = worker.isPlayingEpisode(bookID: model.bookID, section: section)
        let busy = worker.isBusy(bookID: model.bookID, section: section)
        let hasReady = episode.map { !$0.scenes.isEmpty } ?? false

        return HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(String(localized: "有声剧"))
                    .font(.yy(size: 15, weight: .bold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Text(headerSubtitle)
                    .font(.yy(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let ep = episode, !ep.scenes.isEmpty {
                Button {
                    worker.togglePlayPause(episode: ep, dataDir: dataDir, bookTitle: bookTitle)
                } label: {
                    ShelfMenuPill(
                        title: playingThis ? "暂停" : "播放",
                        systemImage: playingThis ? "pause.fill" : "play.fill",
                        horizontalPadding: 10,
                        minWidth: 62,
                        active: playingThis
                    )
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
            }

            Menu {
                if hasReady && hasLLM && !busy {
                    Button {
                        worker.generateChapters(
                            core: model.core,
                            dataDir: dataDir,
                            bookID: model.bookID,
                            sections: [section],
                            language: language,
                            defaultNarratorID: defaultNarratorID,
                            preferredEngine: selectedEngine,
                            directorNote: nil
                        )
                    } label: {
                        Label(String(localized: "重新生成整章"), systemImage: "arrow.clockwise")
                    }
                    if !upcomingTextSections.isEmpty {
                        Button {
                            worker.generateChapters(
                                core: model.core,
                                dataDir: dataDir,
                                bookID: model.bookID,
                                sections: [section] + upcomingTextSections,
                                language: language,
                                defaultNarratorID: defaultNarratorID,
                                preferredEngine: selectedEngine,
                                directorNote: nil
                            )
                        } label: {
                            Label(String(localized: "连带生成下 \(upcomingTextSections.count) 章"), systemImage: "square.stack.3d.up")
                        }
                    }
                    Divider()
                }

                Button {
                    model.panel = .cast
                } label: {
                    Label(String(localized: "打开分角色朗读"), systemImage: "person.2.wave.2")
                }

                if hasReady {
                    Divider()
                    Button(role: .destructive) {
                        worker.deleteEpisode(core: model.core, bookID: model.bookID, section: section)
                        episode = nil
                    } label: {
                        Label(String(localized: "删除本章有声剧"), systemImage: "trash")
                    }
                }
            } label: {
                ShelfIconCircle(systemImage: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "有声剧更多操作"))
        }
    }

    private func reloadEpisode() {
        episode = try? model.core.theatreEpisode(bookId: model.bookID, section: section)
    }

    private func openSettingsPage(_ page: SettingsPage) {
        UserDefaults.standard.set(page.rawValue, forKey: "settings.page")
        openSettings()
    }

    private func formatDuration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - Core Content View

struct MacTheatreContentView: View {
    let core: YuyueCore
    let bookID: String
    let section: UInt32
    let language: String
    var bookTitle: String? = nil
    var chapterTitle: String? = nil
    var upcomingSections: [UInt32] = []
    let defaultNarratorID: String
    @Binding var selectedEngine: TheatreEngine?
    let onJumpToSentence: ((UInt32, Int) -> Void)?
    let onOpenCompanionSettings: (() -> Void)?
    var onOpenVoiceSettings: (() -> Void)? = nil
    var onSwitchToCast: (() -> Void)? = nil

    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var episode: TheatreEpisode?
    @State private var showEngines = false
    @State private var directorNote = ""
    @State private var includeNextThree = false
    @State private var retakingSceneIndex: UInt32? = nil
    @State private var retakeNote = ""
    @State private var seedKeyDraft = ""
    @State private var noticeText: String?
    @State private var exporting = false

    private var tint: YYTint { YYTint.resolve(tintID) }
    private var worker: TheatreWorker { TheatreWorker.shared }
    private var dataDir: URL {
        LiveVoiceModel.context?.dataDir ?? ClonedVoices.dir.deletingLastPathComponent()
    }
    private var hasLLM: Bool { CastScriptWorker.llmConfig != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let ep = episode, !ep.scenes.isEmpty {
                readyPlayerCard(ep)

                if worker.isBusy(bookID: bookID, section: section) {
                    YYGroup {
                        progressRow
                            .padding(.vertical, 10)
                    }
                    .frame(maxWidth: .infinity)
                }

                scenesSection(ep)
                engineDisclosure
            } else {
                emptyGenerateCard
                engineDisclosure
            }

            if case .failed(let err) = worker.jobState(bookID: bookID, section: section) {
                errorNote(err)
            } else if let epErr = episode?.errorMessage, !epErr.isEmpty, episode?.status == .failed {
                errorNote(epErr)
            }

            if let noticeText {
                Text(noticeText)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.ok)
                    .padding(.horizontal, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(bookID):\(section)") {
            reload()
            seedKeyDraft = TheatreWorker.seedAudioKey ?? ""
        }
        .onReceive(NotificationCenter.default.publisher(for: TheatreWorker.updated)) { _ in
            reload()
        }
    }

    // MARK: 1. Empty State — NotesPanel Card

    private var emptyGenerateCard: some View {
        let busy = worker.isBusy(bookID: bookID, section: section)
        let titleText = (chapterTitle?.isEmpty == false)
            ? chapterTitle!
            : String(localized: "本章有声剧")

        return CastJournalCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(hasLLM ? tint.accent : YYColor.t3)
                            .frame(width: 7, height: 7)
                        Text(String(localized: "本章有声剧"))
                            .font(.yy(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(YYColor.inset, in: .capsule)

                    Spacer(minLength: 4)

                    Text(currentEngineShortName)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(titleText)
                        .font(.yy(size: 13.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(2)
                    Text(String(localized: "按场景编排声场、语气与停顿，生成后保存在本地，可离线收听、单场重演或导出 M4B。"))
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if hasLLM {
                    TextField(
                        String(localized: "导演备注（可选，如：节奏慢一点、纯人声无配乐）"),
                        text: $directorNote
                    )
                    .textFieldStyle(.plain)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    if !upcomingSections.isEmpty && !busy {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(String(localized: "连带生成下 \(upcomingSections.count) 章"))
                                    .font(.yy(size: 12, weight: .medium))
                                    .foregroundStyle(YYColor.t1)
                                Text(String(localized: "后台按顺序制作，收起面板也能继续阅读"))
                                    .font(.yy(size: 10.5))
                                    .foregroundStyle(YYColor.t3)
                            }
                            Spacer(minLength: 6)
                            YYSwitch(
                                isOn: $includeNextThree,
                                label: String(localized: "连带生成下 \(upcomingSections.count) 章")
                            )
                        }
                        .padding(.top, 2)
                    }
                } else {
                    Text(String(localized: "需要配置书伴大模型才能编排本章场景与声音导演分镜。"))
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 12)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            if busy {
                progressRow
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            } else if hasLLM {
                HStack(spacing: 8) {
                    Button {
                        startGenerate(includeBatch: includeNextThree)
                    } label: {
                        Text(includeNextThree && !upcomingSections.isEmpty
                             ? String(localized: "生成本章及下 \(upcomingSections.count) 章有声剧")
                             : String(localized: "生成本章有声剧"))
                    }
                    .buttonStyle(YYButtonStyle(kind: .main, size: .regular, wide: true))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            } else {
                HStack(spacing: 2) {
                    if let onOpenCompanionSettings {
                        CastCardAction(symbol: "gearshape", title: String(localized: "去配置书伴"), tintColor: tint.accent) {
                            onOpenCompanionSettings()
                        }
                    }
                    if let onSwitchToCast {
                        CastCardAction(symbol: "person.2.wave.2", title: String(localized: "切到双声朗读")) {
                            onSwitchToCast()
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        }
    }

    // MARK: 2. Production Engine Disclosure (Real Wired Engines Only)

    private var engineDisclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(YYMotion.quick) { showEngines.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Text(String(localized: "制作引擎 · \(currentEngineShortName)"))
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                        .rotationEffect(.degrees(showEngines ? 180 : 0))
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if showEngines {
                YYGroup {
                    engineRow(
                        title: String(localized: "自动选择（推荐）"),
                        subtitle: String(localized: "自动选用当前已配置的最高规格原生剧场，否则回退多音色精编"),
                        badge: engineShortName(TheatreWorker.recommendedEngine()),
                        badgeOK: true,
                        checked: selectedEngine == nil
                    ) { selectedEngine = nil }

                    engineRow(
                        title: String(localized: "Seed Audio 1.5（豆包剧场）"),
                        subtitle: String(localized: "fal.ai 原生多角色声场剧场，支持音色卡参考克隆"),
                        badge: TheatreWorker.isEngineConfigured(.seedAudio15) ? String(localized: "已配置") : String(localized: "需密钥"),
                        badgeOK: TheatreWorker.isEngineConfigured(.seedAudio15),
                        checked: selectedEngine == .seedAudio15
                    ) { selectedEngine = .seedAudio15 }

                    if selectedEngine == .seedAudio15 || TheatreWorker.seedAudioKey != nil {
                        seedAudioKeyRow
                    }

                    engineRow(
                        title: String(localized: "Gemini 多角色剧场"),
                        subtitle: String(localized: "原生多角色同场对话演绎（复用书伴或朗读 Gemini 密钥）"),
                        badge: TheatreWorker.isEngineConfigured(.gemini38Multi) ? String(localized: "已配置") : String(localized: "需密钥"),
                        badgeOK: TheatreWorker.isEngineConfigured(.gemini38Multi),
                        checked: selectedEngine == .gemini38Multi
                    ) { selectedEngine = .gemini38Multi }

                    engineRow(
                        title: String(localized: "ElevenLabs 对话"),
                        subtitle: String(localized: "英文与多语种自然对话，附带精准句级时间戳"),
                        badge: TheatreWorker.isEngineConfigured(.elevenDialogue) ? String(localized: "已配置") : String(localized: "需密钥"),
                        badgeOK: TheatreWorker.isEngineConfigured(.elevenDialogue),
                        checked: selectedEngine == .elevenDialogue
                    ) { selectedEngine = .elevenDialogue }

                    engineRow(
                        title: String(localized: "Fish 剧场"),
                        subtitle: String(localized: "drama-3 多角色演绎，支持音色卡零样本声音克隆"),
                        badge: TheatreWorker.isEngineConfigured(.fishDrama3) ? String(localized: "已配置") : String(localized: "需密钥"),
                        badgeOK: TheatreWorker.isEngineConfigured(.fishDrama3),
                        checked: selectedEngine == .fishDrama3
                    ) { selectedEngine = .fishDrama3 }

                    engineRow(
                        title: String(localized: "多音色逐句精编"),
                        subtitle: String(localized: "使用你现有的任意朗读声音 + -18 LUFS 混音，通用且稳定"),
                        badge: String(localized: "随时可用"),
                        badgeOK: true,
                        checked: selectedEngine == .l2Sequential
                    ) { selectedEngine = .l2Sequential }

                    if let onOpenVoiceSettings {
                        Button(action: onOpenVoiceSettings) {
                            HStack {
                                Text(String(localized: "在「设置 · 朗读」管理云端语音密钥"))
                                    .font(.yy(size: 11.5))
                                    .foregroundStyle(YYColor.t2)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(YYColor.t3)
                            }
                            .padding(.vertical, 9)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                .transition(.opacity)
            }
        }
    }

    private var seedAudioKeyRow: some View {
        let saved = TheatreWorker.seedAudioKey != nil
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                SecureField(String(localized: "输入 fal.ai API Key（可选）"), text: $seedKeyDraft)
                    .textFieldStyle(.plain)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button(String(localized: "保存")) {
                    TheatreWorker.setSeedAudioKey(seedKeyDraft)
                    noticeText = seedKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? String(localized: "已清除 fal.ai 密钥")
                        : String(localized: "已保存 Seed Audio 1.5 密钥")
                }
                .buttonStyle(YYButtonStyle(kind: .plain, size: .small))

                if saved {
                    Button(String(localized: "清除")) {
                        seedKeyDraft = ""
                        TheatreWorker.setSeedAudioKey("")
                        noticeText = String(localized: "已清除 fal.ai 密钥")
                    }
                    .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func engineRow(
        title: String,
        subtitle: String,
        badge: String,
        badgeOK: Bool,
        checked: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.yy(size: 12, weight: checked ? .semibold : .medium))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text(badge)
                            .font(.yy(size: 9.5, weight: .medium))
                            .foregroundStyle(badgeOK ? YYColor.ok : YYColor.t3)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(YYColor.inset, in: .capsule)
                    }
                    Text(subtitle)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint.accent)
                }
            }
            .padding(.vertical, 9)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: 3. Ready State — NotesPanel Now-Playing Card

    private func readyPlayerCard(_ ep: TheatreEpisode) -> some View {
        let playingThis = worker.isPlayingEpisode(bookID: bookID, section: section)
        let loadedThis = worker.playingBookID == bookID && worker.playingSection == section && worker.duration > 0
        let activeScene = worker.playingSceneIndex.flatMap { idx in
            ep.scenes.first(where: { $0.sceneIndex == idx })
        }
        let statusLabel: String = if let activeScene {
            String(localized: "第 \(activeScene.sceneIndex + 1) 场")
        } else {
            String(localized: "共 \(ep.scenes.count) 场")
        }

        return CastJournalCard(highlighted: playingThis) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(playingThis ? tint.accent : YYColor.ok)
                            .frame(width: 7, height: 7)
                        Text(statusLabel)
                            .font(.yy(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(playingThis ? tint.accent : YYColor.t2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(playingThis ? tint.accentSoft : YYColor.inset, in: .capsule)

                    Spacer(minLength: 4)

                    YYSpeedMenu(rate: Double(worker.playbackRate)) { next in
                        worker.setPlaybackRate(Float(next))
                    } label: {
                        Text(formatRate(worker.playbackRate))
                            .font(.yy(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(abs(worker.playbackRate - 1.0) > 0.01 ? tint.accent : YYColor.t2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(YYColor.inset, in: .capsule)
                    }
                    .help(String(localized: "切换播放倍速"))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(activeScene?.title ?? ep.chapterTitle)
                        .font(.yy(size: 13.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(
                        !worker.activeSubtitle.isEmpty && loadedThis
                            ? worker.activeSubtitle
                            : String(localized: "总时长 \(formatTime(Double(ep.totalDurationMs) / 1000.0)) · 支持系统媒体键与倍速播放")
                    )
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t2)
                    .lineSpacing(3)
                    .lineLimit(2)
                }

                if loadedThis {
                    HStack(spacing: 8) {
                        Text(formatTime(worker.currentTime))
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                        Slider(
                            value: Binding(
                                get: { worker.currentTime },
                                set: { worker.seek(to: $0) }
                            ),
                            in: 0 ... max(0.1, worker.duration)
                        )
                        .controlSize(.small)
                        .tint(tint.fill)
                        Text(formatTime(worker.duration))
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 11)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            HStack(spacing: 2) {
                if let onJumpToSentence {
                    CastCardAction(symbol: "arrow.turn.up.left", title: String(localized: "跳回原文")) {
                        let targetSentence = worker.activeSourceSentence
                            ?? Int(activeScene?.firstSentence ?? ep.scenes.first?.firstSentence ?? 0)
                        onJumpToSentence(section, targetSentence)
                    }
                }

                CastCardAction(
                    symbol: "square.and.arrow.up",
                    title: exporting ? String(localized: "导出中…") : String(localized: "导出 M4B")
                ) {
                    if !exporting { exportChapterM4B(ep) }
                }
                .disabled(exporting)
                .help(String(localized: "导出带章节目录与封面的 M4B 有声书"))

                Spacer(minLength: 4)

                Text(engineShortName(activeScene?.engineUsed ?? ep.engine))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .padding(.trailing, 6)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private var progressRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(tint.fill)
            Text(progressLabel)
                .font(.yy(size: 11.5))
                .foregroundStyle(YYColor.t2)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button(String(localized: "停止")) {
                worker.cancel(bookID: bookID, section: section)
            }
            .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
        }
    }

    // MARK: 4. Scene Cards List (NotesPanel Card Style)

    private func scenesSection(_ ep: TheatreEpisode) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "分场"))
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(YYColor.t2)
                Spacer()
                Text(String(localized: "\(ep.scenes.count) 场"))
                    .font(.yy(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.horizontal, 2)
            .padding(.top, 2)

            ForEach(ep.scenes, id: \.sceneIndex) { scene in
                sceneCard(ep: ep, scene: scene)
            }
        }
    }

    private func sceneCard(ep: TheatreEpisode, scene: TheatreScene) -> some View {
        let isThisScene = worker.playingBookID == bookID
            && worker.playingSection == section
            && worker.playingSceneIndex == scene.sceneIndex
            && worker.isPlaying
        let isRetakeOpen = retakingSceneIndex == scene.sceneIndex
        let speakerSummary = scene.speakers.map(\.name).joined(separator: "、")
        let detailLine: String = if !scene.acousticSpace.isEmpty && !speakerSummary.isEmpty {
            "\(speakerSummary) · \(scene.acousticSpace)"
        } else if !scene.acousticSpace.isEmpty {
            scene.acousticSpace
        } else {
            speakerSummary
        }

        return CastJournalCard(highlighted: isThisScene) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(isThisScene ? tint.accent : YYColor.t3.opacity(0.65))
                            .frame(width: 7, height: 7)
                        Text(String(localized: "第 \(scene.sceneIndex + 1) 场"))
                            .font(.yy(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(isThisScene ? tint.accent : YYColor.t2)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(isThisScene ? tint.accentSoft : YYColor.inset, in: .capsule)

                    Spacer(minLength: 4)

                    if scene.durationMs > 0 {
                        Text(formatTime(Double(scene.durationMs) / 1000.0))
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(scene.title)
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(isThisScene ? tint.accent : YYColor.t1)
                        .lineLimit(1)
                    if !detailLine.isEmpty {
                        Text(detailLine)
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(2)
                    }
                }

                if isRetakeOpen {
                    VStack(alignment: .leading, spacing: 7) {
                        TextField(
                            String(localized: "修改意见（如：语气再冷一点、放慢节奏、去掉配乐）"),
                            text: $retakeNote
                        )
                        .textFieldStyle(.plain)
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                        HStack(spacing: 6) {
                            Spacer()
                            Button(String(localized: "取消")) {
                                withAnimation(YYMotion.quick) { retakingSceneIndex = nil }
                            }
                            .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))

                            Button(String(localized: "重新制作")) {
                                let note = retakeNote
                                retakingSceneIndex = nil
                                worker.retakeScene(
                                    core: core,
                                    dataDir: dataDir,
                                    bookID: bookID,
                                    section: section,
                                    sceneIndex: scene.sceneIndex,
                                    language: language,
                                    defaultNarratorID: defaultNarratorID,
                                    userNote: note
                                )
                            }
                            .buttonStyle(YYButtonStyle(kind: .main, size: .small))
                        }
                    }
                    .padding(.top, 2)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 10)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            HStack(spacing: 2) {
                CastCardAction(
                    symbol: isThisScene ? "pause.fill" : "play.fill",
                    title: isThisScene ? String(localized: "暂停") : String(localized: "播放"),
                    tintColor: isThisScene ? tint.accent : nil
                ) {
                    if isThisScene {
                        worker.togglePlayPause(episode: ep, dataDir: dataDir, bookTitle: bookTitle)
                    } else {
                        worker.play(episode: ep, dataDir: dataDir, sceneIndex: scene.sceneIndex, bookTitle: bookTitle)
                    }
                }
                .disabled(scene.audioRelPath == nil)

                if let onJumpToSentence {
                    CastCardAction(symbol: "text.alignleft", title: String(localized: "原文")) {
                        onJumpToSentence(section, Int(scene.firstSentence))
                    }
                }

                CastCardAction(
                    symbol: "arrow.clockwise",
                    title: String(localized: "重演"),
                    tintColor: isRetakeOpen ? tint.accent : nil
                ) {
                    withAnimation(YYMotion.quick) {
                        if isRetakeOpen {
                            retakingSceneIndex = nil
                        } else {
                            retakeNote = ""
                            retakingSceneIndex = scene.sceneIndex
                        }
                    }
                }
                .disabled(worker.isBusy(bookID: bookID, section: section))

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
    }

    private func errorNote(_ text: String) -> some View {
        Text(text)
            .font(.yy(size: 11.5))
            .foregroundStyle(YYColor.warn)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    // MARK: - Actions & Helpers

    private func startGenerate(includeBatch: Bool) {
        noticeText = nil
        let note = directorNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetSections = includeBatch ? ([section] + upcomingSections) : [section]
        worker.generateChapters(
            core: core,
            dataDir: dataDir,
            bookID: bookID,
            sections: targetSections,
            language: language,
            defaultNarratorID: defaultNarratorID,
            preferredEngine: selectedEngine,
            directorNote: note.isEmpty ? nil : note
        )
    }

    private func exportChapterM4B(_ ep: TheatreEpisode) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "m4b") ?? .mpeg4Audio]
        panel.nameFieldStringValue = "\(ep.chapterTitle).m4b"
        guard panel.runModal() == .OK, let dst = panel.url else { return }

        exporting = true
        noticeText = nil
        Task {
            defer { exporting = false }
            do {
                try await worker.exportM4B(
                    core: core,
                    dataDir: dataDir,
                    bookID: bookID,
                    section: section,
                    destinationURL: dst
                )
                noticeText = String(localized: "已导出 M4B 有声书（含章节目录与封面）")
            } catch {
                noticeText = error.localizedDescription
            }
        }
    }

    private func reload() {
        episode = try? core.theatreEpisode(bookId: bookID, section: section)
    }

    private var currentEngineShortName: String {
        if let selectedEngine {
            return engineShortName(selectedEngine)
        }
        return String(localized: "自动选择")
    }

    private var progressLabel: String {
        let activeSection = worker.batchByBook[bookID]?.activeSection ?? section
        let state = worker.jobState(bookID: bookID, section: activeSection)
        let stepText: String = switch state {
        case .scripting:
            String(localized: "分镜中…")
        case .rendering(let done, let total, let title):
            String(localized: "第 \(done + 1)/\(total) 场「\(title)」录制中…")
        case .retaking(let idx):
            String(localized: "重演第 \(idx + 1) 场…")
        case .idle, .failed:
            String(localized: "处理中…")
        }
        if let batch = worker.batchByBook[bookID], batch.totalChapters > 1 {
            return String(localized: "第 \(batch.doneChapters + 1)/\(batch.totalChapters) 章 · \(stepText)")
        }
        return stepText
    }

    private func engineShortName(_ engine: TheatreEngine) -> String {
        switch engine {
        case .seedAudio15: String(localized: "Seed Audio")
        case .elevenDialogue: String(localized: "ElevenLabs")
        case .fishDrama3: String(localized: "Fish 剧场")
        case .gemini38Multi: String(localized: "Gemini")
        case .qwenAudioNext: String(localized: "通义剧场")
        case .l2Sequential: String(localized: "多音色精编")
        }
    }

    private func formatRate(_ rate: Float) -> String {
        if abs(rate - Float(Int(rate))) < 0.01 {
            return String(format: "%.1f×", rate)
        }
        return String(format: "%.2g×", rate)
    }

    private func formatTime(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// Standalone modal sheet wrapper when opened outside the docked side panel.
struct MacTheatreSheet: View {
    let core: YuyueCore
    let bookID: String
    let section: UInt32
    let language: String
    var bookTitle: String? = nil
    var chapterTitle: String? = nil
    var upcomingSections: [UInt32] = []
    let defaultNarratorID: String
    let onJumpToSentence: ((UInt32, Int) -> Void)?
    let onClose: () -> Void

    @Environment(\.openSettings) private var openSettings
    @State private var selectedEngine: TheatreEngine? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "有声剧"))
                    .font(.yy(size: 15, weight: .bold))
                    .foregroundStyle(YYColor.t1)
                Spacer()
                Button(String(localized: "完成"), action: onClose)
                    .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            ScrollView {
                MacTheatreContentView(
                    core: core,
                    bookID: bookID,
                    section: section,
                    language: language,
                    bookTitle: bookTitle,
                    chapterTitle: chapterTitle,
                    upcomingSections: upcomingSections,
                    defaultNarratorID: defaultNarratorID,
                    selectedEngine: $selectedEngine,
                    onJumpToSentence: onJumpToSentence,
                    onOpenCompanionSettings: {
                        UserDefaults.standard.set(SettingsPage.companion.rawValue, forKey: "settings.page")
                        openSettings()
                    },
                    onOpenVoiceSettings: {
                        UserDefaults.standard.set(SettingsPage.listening.rawValue, forKey: "settings.page")
                        openSettings()
                    }
                )
                .padding(16)
            }
        }
        .background(YYColor.bg)
        .frame(width: 420, height: 540)
    }
}
#endif
