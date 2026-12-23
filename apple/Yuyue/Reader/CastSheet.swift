import SwiftUI
import UniformTypeIdentifiers
import YuyueCore

// MARK: - In-Place Single-Line Speaker Pick (Tap Bubble Avatar / Name)

struct SpeakerPick: Equatable, Identifiable {
    let section: UInt32
    let line: BubbleLine
    let at: CGPoint
    var characters: [CastCharacter]
    var id: String { "\(section):\(line.first):\(line.quoteIndex)" }
}

struct AtPoint: ViewModifier {
    let point: CGPoint
    let size: CGSize
    @State private var card = CGSize(width: 224, height: 260)
    @State private var shown = false

    func body(content: Content) -> some View {
        let margin: CGFloat = 8
        let toLeft = point.x + 4 + card.width > size.width - margin
        let above = point.y + 4 + card.height > size.height - margin
        let rawX = toLeft ? point.x - card.width - 4 : point.x + 4
        let rawY = above ? point.y - card.height - 4 : point.y + 4
        let maxX = size.width - card.width - margin
        let maxY = size.height - card.height - margin
        let x = maxX >= margin ? min(max(rawX, margin), maxX) : max(0, (size.width - card.width) / 2)
        let y = maxY >= margin ? min(max(rawY, margin), maxY) : max(0, (size.height - card.height) / 2)
        let origin = UnitPoint(x: toLeft ? 1 : 0, y: above ? 1 : 0)
        return content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { card = $0 }
            .scaleEffect(shown || YYMotion.reduce ? 1 : 0.94, anchor: origin)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(YYMotion.standard) { shown = true } }
            .offset(x: x, y: y)
    }
}

struct SpeakerCard: View {
    let pick: SpeakerPick
    let choose: (CastLinePick) -> Void
    let others: () -> Void
    let openCast: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(String(localized: "这句是谁说的"))
                    .font(YYUI.font(13, .bold))
                    .foregroundStyle(YYColor.t1)
                Spacer()
                if let who = pick.line.who {
                    Text(who)
                        .font(YYUI.font(11))
                        .foregroundStyle(YYColor.t3)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 6)

            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 12)

            ForEach(pick.characters.prefix(6), id: \.id) { ch in
                row(title: ch.name, symbol: pick.line.roleId == ch.id ? "checkmark" : "person") {
                    choose(.character(id: ch.id))
                }
            }

            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 12).padding(.vertical, 4)

            row(title: String(localized: "众人"), symbol: "person.3") { choose(.group) }
            row(title: String(localized: "不是台词（改回旁白）"), symbol: "text.alignleft") { choose(.notSpeech) }
            row(title: String(localized: "其他角色或新建…"), symbol: "magnifyingglass") { others() }
            if let openCast {
                row(title: String(localized: "管理全部角色"), symbol: "slider.horizontal.3") { openCast() }
            }
        }
        .padding(.bottom, 6)
        .frame(width: YYUI.s(226))
        .yyFloatCard(.rect(cornerRadius: YYRadius.block), shadow: scheme == .dark ? YYShadow.floatDark : YYShadow.floatLight)
    }

    private func row(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(YYUI.font(12.5)).lineLimit(1)
                Spacer(minLength: 10)
                Image(systemName: symbol).font(YYUI.font(12.5)).foregroundStyle(YYColor.t3)
            }
            .foregroundStyle(YYColor.t1)
            .padding(.horizontal, 14)
            .frame(height: YYUI.s(30))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct SpeakerOthersSheet: ViewModifier {
    let model: ReaderModel

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { model.speakerOthers }, set: { model.speakerOthers = $0 })) { pick in
            NewOrPickCharacterSheet(
                core: model.core,
                bookID: model.bookID,
                section: pick.section,
                onPick: { choice in
                    model.setSpeaker(choice, section: pick.section, line: pick.line)
                },
                onClose: { model.speakerOthers = nil }
            )
            .presentationBackground(YYColor.bg)
        }
    }
}

private struct NewOrPickCharacterSheet: View {
    let core: YuyueCore
    let bookID: String
    let section: UInt32
    let onPick: (CastLinePick) -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var newGender: CharacterGender = .unknown
    @State private var allChars: [CastCharacter] = []

    private var filtered: [CastCharacter] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return allChars }
        return allChars.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.aliases.contains { $0.localizedCaseInsensitiveContains(q) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "指定说话人")).font(YYUI.font(15, .bold)).foregroundStyle(YYColor.t1)
                Spacer()
                Button(String(localized: "取消"), action: onClose)
                    .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(YYUI.font(12))
                    .foregroundStyle(YYColor.t3)
                TextField(String(localized: "搜索角色名，或直接输入新名字"), text: $query)
                    .textFieldStyle(.plain)
                    .font(YYUI.font(12.5))
                    .foregroundStyle(YYColor.t1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !allChars.contains(where: { $0.name == trimmed }) {
                YYGroup {
                    HStack(spacing: 8) {
                        YYSegments(
                            items: [
                                (CharacterGender.unknown, String(localized: "未定")),
                                (CharacterGender.m, String(localized: "男")),
                                (CharacterGender.f, String(localized: "女")),
                            ],
                            selection: $newGender,
                            small: true
                        )
                        .frame(maxWidth: 144)
                        Spacer()
                        Button(String(localized: "新建「\(trimmed)」")) {
                            onPick(.newCharacter(name: trimmed, gender: newGender))
                            onClose()
                        }
                        .buttonStyle(YYButtonStyle(kind: .main, size: .small))
                    }
                    .padding(.vertical, 8)
                }
            }

            ScrollView {
                YYGroup {
                    ForEach(filtered, id: \.id) { ch in
                        Button {
                            onPick(.character(id: ch.id))
                            onClose()
                        } label: {
                            HStack(spacing: 10) {
                                CastAvatarCircle(avatar: ch.avatar, hex: ch.color, size: 26)
                                Text(ch.name).font(YYUI.font(13, .medium)).foregroundStyle(YYColor.t1)
                                Spacer()
                                Text(String(localized: "\(ch.linesSoFar) 句"))
                                    .font(YYUI.font(11).monospacedDigit())
                                    .foregroundStyle(YYColor.t3)
                            }
                            .padding(.vertical, 9)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 320, minHeight: 360)
        .task {
            allChars = (try? core.castCharacters(bookId: bookID, uptoSection: section)) ?? []
        }
    }
}

// MARK: - Track A: Multi-Voice Read-Aloud ("分角色朗读")

struct CastSheet: View {
    let core: YuyueCore
    let bookID: String
    let section: UInt32
    let player: Player?
    let language: String
    var bookTitle: String? = nil
    var bubbles: Binding<Bool>? = nil
    var isReadingAloud: Bool = false
    var onTogglePlay: (() -> Void)? = nil
    var onOpenTheatre: (() -> Void)? = nil
    let close: () -> Void

    var body: some View {
        CastContentView(
            core: core,
            bookID: bookID,
            section: section,
            player: player,
            language: language,
            bookTitle: bookTitle,
            bubbles: bubbles,
            isReadingAloud: isReadingAloud,
            embeddedInFloatCard: false,
            onTogglePlay: onTogglePlay,
            onOpenTheatre: onOpenTheatre,
            onClose: close
        )
        #if os(macOS)
        .frame(width: 400, height: 560)
        #endif
    }
}

#if os(macOS)
struct CastPanel: View {
    let model: ReaderModel

    var body: some View {
        CastContentView(
            core: model.core,
            bookID: model.bookID,
            section: model.section ?? 0,
            player: model.player,
            language: model.detail?.summary.language ?? "zh",
            bookTitle: model.detail?.summary.title,
            bubbles: model.hasDialogue ? Binding(get: { model.bubbles }, set: { model.bubbles = $0 }) : nil,
            isReadingAloud: model.player?.state == .playing,
            embeddedInFloatCard: true,
            onTogglePlay: { model.togglePlay() },
            onOpenTheatre: { model.panel = .theatre },
            onClose: nil
        )
    }
}
#endif

private struct CastContentView: View {
    let core: YuyueCore
    let bookID: String
    let section: UInt32
    let player: Player?
    let language: String
    let bookTitle: String?
    let bubbles: Binding<Bool>?
    let isReadingAloud: Bool
    let embeddedInFloatCard: Bool
    let onTogglePlay: (() -> Void)?
    let onOpenTheatre: (() -> Void)?
    let onClose: (() -> Void)?

    private enum ActiveMode: Hashable {
        case dual
        case troupe
    }

    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    private struct MergeSource: Identifiable {
        let character: CastCharacter
        var id: String { character.id }
    }

    private struct PersonaTarget: Identifiable {
        let character: CastCharacter
        var id: String { character.id }
    }

    @State private var config = CastConfig(
        enabled: false,
        mode: .off,
        troupePreset: "cloud_director",
        narratorVoice: nil,
        dialogueVoice: nil,
        skipSpeechTags: false
    )
    @State private var activeMode: ActiveMode = .dual
    @State private var initializedMode = false
    @State private var status: CastSectionStatus?
    @State private var characters: [CastCharacter] = []
    @State private var pickingVoiceFor: VoiceTarget?
    @State private var mergingSource: MergeSource?
    @State private var editingPersona: PersonaTarget?
    @State private var personaDraft = ""
    @State private var importingScript = false
    @State private var exportingDoc: YyScriptDocument?
    @State private var noticeText: String?
    @State private var auditioningKey: String?

    private var hasLLM: Bool { CastScriptWorker.llmConfig != nil }
    private var isCastEnabled: Bool { config.enabled && config.mode != .off }

    private var modeCaption: String {
        guard isCastEnabled else {
            return String(localized: "开启后可为旁白与不同角色分别配音，仍 100% 照原文高亮直读。")
        }
        switch activeMode {
        case .dual:
            return String(localized: "旁白与引号里的对白分两个声音，免配置直接听。")
        case .troupe:
            return String(localized: "AI 识别本章人物并逐句配音，仍 100% 照原文高亮直读。")
        }
    }

    enum VoiceTarget: Identifiable {
        case bookDefault
        case narrator
        case dialogue
        case character(CastCharacter)

        var id: String {
            switch self {
            case .bookDefault: "bookDefault"
            case .narrator: "narrator"
            case .dialogue: "dialogue"
            case .character(let c): "char.\(c.id)"
            }
        }

        var title: String {
            switch self {
            case .bookDefault: String(localized: "选择朗读声音")
            case .narrator: String(localized: "选择旁白声音")
            case .dialogue: String(localized: "选择对白声音")
            case .character(let c): String(localized: "为「\(c.name)」选择声音")
            }
        }

        var allowReset: Bool {
            switch self {
            case .bookDefault: false
            case .narrator, .dialogue, .character: true
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            panelHeader

            VStack(alignment: .leading, spacing: 7) {
                if isCastEnabled {
                    CastPanelTabs(
                        items: [
                            (.dual, String(localized: "双声")),
                            (.troupe, String(localized: "多角色")),
                        ],
                        selection: Binding(
                            get: { activeMode },
                            set: { selectActiveMode($0) }
                        )
                    )
                }

                Text(modeCaption)
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if !isCastEnabled {
                        offModeBody
                    } else {
                        switch activeMode {
                        case .dual:
                            dualModeBody
                        case .troupe:
                            troupeModeBody
                        }
                    }

                    if let noticeText {
                        Text(noticeText)
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.ok)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 1)
                .padding(.vertical, 2)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(embeddedInFloatCard ? Color.clear : YYColor.bg)
        .onDisappear { Voices.stopPreview() }
        .task(id: "\(bookID):\(section)") { reload() }
        .onReceive(NotificationCenter.default.publisher(for: CastScriptWorker.updated)) { note in
            if note.object == nil || (note.object as? String) == bookID {
                reload()
            }
        }
        .sheet(item: $pickingVoiceFor) { target in
            voicePickerView(for: target)
                .presentationBackground(YYColor.bg)
        }
        .sheet(item: $mergingSource) { src in
            MergeCharacterSheet(source: src.character, candidates: characters.filter { $0.id != src.id }) { targetID in
                try? core.castEditCharacter(bookId: bookID, op: .merge(sourceId: src.id, targetId: targetID))
                mergingSource = nil
                notifyChanged()
            } onClose: {
                mergingSource = nil
            }
            .presentationBackground(YYColor.bg)
        }
        .yyPrompt(
            String(localized: "声音特点"),
            text: $personaDraft,
            prompt: String(localized: "例如：清朗少年、温和沉稳、语速偏慢"),
            isPresented: Binding(get: { editingPersona != nil }, set: { if !$0 { editingPersona = nil } }),
            confirm: String(localized: "保存")
        ) {
            if let ch = editingPersona?.character {
                try? core.castEditCharacter(bookId: bookID, op: .setPersona(charId: ch.id, persona: personaDraft))
                editingPersona = nil
                notifyChanged()
            }
        }
        .yyFilePicker(
            isPresented: $importingScript,
            contentTypes: [.json, .plainText],
            onPick: { url in
                importScript(from: url)
            },
            onFailure: { error in
                noticeText = error.localizedDescription
            }
        )
        .fileExporter(
            isPresented: Binding(get: { exportingDoc != nil }, set: { if !$0 { exportingDoc = nil } }),
            document: exportingDoc,
            contentType: .json,
            defaultFilename: "yuyue-script.yyscript"
        ) { _ in
            exportingDoc = nil
        }
    }

    // MARK: - Header (Matches NotesPanel)

    private var panelHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(String(localized: "分角色朗读"))
                .font(.yy(size: 15, weight: .bold))
                .foregroundStyle(YYColor.t1)
                .lineLimit(1)

            Spacer(minLength: 4)

            YYSwitch(
                isOn: Binding(
                    get: { isCastEnabled },
                    set: { toggleCastEnabled($0) }
                ),
                label: String(localized: "开启分角色朗读")
            )

            if !embeddedInFloatCard, let onTogglePlay {
                Button(action: onTogglePlay) {
                    ShelfMenuPill(
                        title: isReadingAloud ? "暂停" : "朗读",
                        systemImage: isReadingAloud ? "pause.fill" : "play.fill",
                        horizontalPadding: 10,
                        minWidth: 62,
                        active: isReadingAloud
                    )
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
            }

            Menu {
                Button {
                    importingScript = true
                } label: {
                    Label(String(localized: "导入角色剧本"), systemImage: "square.and.arrow.down")
                }
                Button {
                    if let json = try? core.castExportScript(bookId: bookID) {
                        exportingDoc = YyScriptDocument(text: json)
                    }
                } label: {
                    Label(String(localized: "导出角色剧本"), systemImage: "square.and.arrow.up")
                }
                if let onOpenTheatre {
                    Divider()
                    Button(action: onOpenTheatre) {
                        Label(String(localized: "打开本章有声剧"), systemImage: "waveform.and.mic")
                    }
                }
                if !characters.isEmpty {
                    Divider()
                    Button(role: .destructive) {
                        try? core.castClearBook(bookId: bookID)
                        notifyChanged()
                    } label: {
                        Label(String(localized: "重置人物识别"), systemImage: "trash")
                    }
                }
            } label: {
                ShelfIconCircle(systemImage: "ellipsis")
            }
            #if os(macOS)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "剧本与更多操作"))
            #endif

            if let onClose {
                Button(String(localized: "完成"), action: onClose)
                    .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
            }
        }
    }

    // MARK: - Mode Bodies

    private var offModeBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            YYGroup {
                voiceRow(
                    role: String(localized: "朗读声音"),
                    voiceName: voiceTitle(player?.currentVoice(for: language)?.id, fallback: String(localized: "跟随本书")),
                    auditionKey: "single",
                    target: .bookDefault,
                    onAudition: { auditionVoice(player?.currentVoice(for: language)?.id, key: "single") },
                    showPicker: player != nil
                )
            }
            .frame(maxWidth: .infinity)

            if let bubbles {
                YYGroup {
                    bubblesRow(bubbles)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var dualModeBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            YYGroup {
                voiceRow(
                    role: String(localized: "旁白声音"),
                    voiceName: voiceTitle(config.narratorVoice, fallback: String(localized: "跟随本书")),
                    auditionKey: "narrator",
                    target: .narrator,
                    onAudition: { auditionVoice(config.narratorVoice, key: "narrator") }
                )
                voiceRow(
                    role: String(localized: "对白声音"),
                    voiceName: voiceTitle(config.dialogueVoice, fallback: String(localized: "自动匹配")),
                    auditionKey: "dialogue",
                    target: .dialogue,
                    onAudition: { auditionVoice(config.dialogueVoice, key: "dialogue") }
                )
            }
            .frame(maxWidth: .infinity)

            effectsGroup
        }
    }

    private var troupeModeBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            YYGroup {
                voiceRow(
                    role: String(localized: "旁白声音"),
                    voiceName: voiceTitle(config.narratorVoice, fallback: String(localized: "跟随本书")),
                    auditionKey: "narrator",
                    target: .narrator,
                    onAudition: { auditionVoice(config.narratorVoice, key: "narrator") }
                )
                if characters.isEmpty {
                    voiceRow(
                        role: String(localized: "默认对白声音"),
                        voiceName: voiceTitle(config.dialogueVoice, fallback: String(localized: "自动匹配")),
                        auditionKey: "dialogue",
                        target: .dialogue,
                        onAudition: { auditionVoice(config.dialogueVoice, key: "dialogue") }
                    )
                }
            }
            .frame(maxWidth: .infinity)

            charactersSection

            effectsGroup
        }
    }

    // MARK: - Settings Rows (MacSettings Style)

    private func voiceRow(
        role: String,
        voiceName: String,
        auditionKey: String,
        target: VoiceTarget,
        onAudition: @escaping () -> Void,
        showPicker: Bool = true
    ) -> some View {
        let preview = PreviewState.shared
        let isActive = auditioningKey == auditionKey && preview.voiceID != nil
        let isPlaying = isActive && preview.started != nil
        let isLoading = isActive && preview.started == nil

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(role)
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Text(voiceName)
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t2)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                if isActive {
                    Voices.stopPreview()
                    auditioningKey = nil
                } else {
                    onAudition()
                }
            } label: {
                Group {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.68)
                    } else {
                        Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(isPlaying ? tint.accent : YYColor.t2)
                    }
                }
                .frame(width: 24, height: 24)
                .background(YYColor.inset, in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .help(isPlaying ? String(localized: "停止试听") : String(localized: "试听当前声音"))

            if showPicker {
                Button {
                    pickingVoiceFor = target
                } label: {
                    HStack(spacing: 3) {
                        Text(String(localized: "换声音"))
                            .font(.yy(size: 11.5))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(YYColor.t2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var effectsGroup: some View {
        if let bubbles {
            YYGroup {
                bubblesRow(bubbles)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func bubblesRow(_ bubbles: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "对话气泡"))
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Text(String(localized: "书页上把对话排成气泡，点头像可改说话人"))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            YYSwitch(isOn: bubbles, label: String(localized: "对话气泡"))
        }
        .padding(.vertical, 9)
    }

    // MARK: - Characters Roster (NotesPanel Card Style)

    private var charactersSection: some View {
        let workerState = CastScriptWorker.shared.state(for: bookID)
        let here = characters.filter { $0.linesHere > 0 }
        let earlier = characters.filter { $0.linesHere == 0 }

        return VStack(alignment: .leading, spacing: 9) {
            if !characters.isEmpty {
                HStack(alignment: .center, spacing: 6) {
                    Text(String(localized: "本章人物"))
                        .font(.yy(size: 11.5, weight: .semibold))
                        .foregroundStyle(YYColor.t2)
                    Text("\(characters.count)")
                        .font(.yy(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                    Spacer(minLength: 6)

                    if case .running(_, let done, let total) = workerState {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini).tint(tint.fill)
                            Text(String(localized: "识别中 \(done + 1)/\(total)"))
                                .font(.yy(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(YYColor.t2)
                            Button(String(localized: "停止")) {
                                CastScriptWorker.shared.cancel(bookID: bookID)
                            }
                            .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
                        }
                    } else if hasLLM {
                        Button(String(localized: "重新识别")) {
                            CastScriptWorker.shared.attributeSection(core: core, bookID: bookID, section: section)
                        }
                        .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
                    }
                }
                .padding(.horizontal, 2)
                .padding(.top, 2)
            }

            if case .stopped(let msg) = workerState {
                Text(msg)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }

            if characters.isEmpty {
                emptyCharactersCard(workerState: workerState)
            } else {
                ForEach(here, id: \.id) { ch in
                    characterCard(ch)
                }
                if !earlier.isEmpty {
                    Text(String(localized: "前面章节出场"))
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t3)
                        .padding(.horizontal, 2)
                        .padding(.top, 3)
                    ForEach(earlier, id: \.id) { ch in
                        characterCard(ch)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func emptyCharactersCard(workerState: CastScriptWorker.State) -> some View {
        let pillLabel: String = {
            if let q = status?.totalQuotes, q > 0 {
                return String(localized: "本章 \(q) 句对话")
            }
            return String(localized: "本章人物")
        }()

        return CastJournalCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(hasLLM ? tint.accent : YYColor.t3)
                            .frame(width: 7, height: 7)
                        Text(pillLabel)
                            .font(.yy(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(YYColor.inset, in: .capsule)

                    Spacer(minLength: 4)

                    Text(String(localized: "不剧透后续"))
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(hasLLM ? String(localized: "识别本章人物并配音") : String(localized: "需要书伴 AI 识别人物"))
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(emptyCharactersSubtitle)
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 11)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            HStack(spacing: 2) {
                if case .running(_, let done, let total) = workerState {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).tint(tint.fill)
                        Text(String(localized: "识别中 \(done + 1)/\(total)"))
                            .font(.yy(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t2)
                    }
                    .padding(.horizontal, 8)
                    Spacer(minLength: 4)
                    CastCardAction(symbol: "stop.fill", title: String(localized: "停止")) {
                        CastScriptWorker.shared.cancel(bookID: bookID)
                    }
                } else {
                    if hasLLM {
                        CastCardAction(symbol: "sparkles", title: String(localized: "识别本章人物"), tintColor: tint.accent) {
                            CastScriptWorker.shared.attributeSection(core: core, bookID: bookID, section: section)
                        }
                    } else {
                        #if os(macOS)
                        CastCardAction(symbol: "gearshape", title: String(localized: "去配置书伴"), tintColor: tint.accent) {
                            openCompanionSettings()
                        }
                        #endif
                    }
                    CastCardAction(symbol: "square.and.arrow.down", title: String(localized: "导入剧本")) {
                        importingScript = true
                    }
                    Spacer(minLength: 4)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private var emptyCharactersSubtitle: String {
        if hasLLM {
            return String(localized: "自动识别每句对话的说话人，并按人物性格匹配音色与导演语气。")
        }
        return String(localized: "配置书伴大模型后即可按人物独立配音；也可以直接导入他人分享的剧本，或切回「双声」免配置听书。")
    }

    private func characterCard(_ ch: CastCharacter) -> some View {
        let key = "char.\(ch.id)"
        let preview = PreviewState.shared
        let isActive = auditioningKey == key && preview.voiceID != nil
        let isPlaying = isActive && preview.started != nil
        let isLoading = isActive && preview.started == nil

        return CastJournalCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(hexString: ch.color))
                            .frame(width: 8, height: 8)
                        Text(ch.name)
                            .font(.yy(size: 13, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                    }

                    Button {
                        let next: CharacterGender = switch ch.gender {
                        case .m: .f
                        case .f: .unknown
                        case .unknown: .m
                        }
                        try? core.castEditCharacter(bookId: bookID, op: .setGender(charId: ch.id, gender: next))
                        notifyChanged()
                    } label: {
                        Text(genderBadge(ch.gender))
                            .font(.yy(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(YYColor.inset, in: .capsule)
                            .foregroundStyle(YYColor.t2)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "点按切换性别以优化自动配音"))

                    if ch.linesHere > 0 {
                        Text(String(localized: "\(ch.linesHere) 句"))
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                    }

                    Spacer(minLength: 4)

                    Text(voiceTitle(ch.voiceOverride, fallback: String(localized: "自动配音")))
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }

                if !ch.voicePersona.isEmpty {
                    Text(ch.voicePersona)
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t2)
                        .lineSpacing(3)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 10)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            HStack(spacing: 2) {
                CastCardAction(
                    symbol: isPlaying ? "stop.fill" : "play.fill",
                    title: isLoading ? String(localized: "准备中") : (isPlaying ? String(localized: "停止") : String(localized: "试听")),
                    tintColor: isPlaying ? tint.accent : nil,
                    loading: isLoading
                ) {
                    if isActive {
                        Voices.stopPreview()
                        auditioningKey = nil
                    } else {
                        audition(character: ch)
                    }
                }

                CastCardAction(symbol: "waveform", title: String(localized: "换声音")) {
                    pickingVoiceFor = .character(ch)
                }

                CastCardAction(symbol: "slider.horizontal.3", title: String(localized: "画像")) {
                    personaDraft = ch.voicePersona
                    editingPersona = PersonaTarget(character: ch)
                }

                Spacer(minLength: 4)

                Menu {
                    Button(ch.bubbleRight ? String(localized: "气泡放在左侧") : String(localized: "气泡放在右侧（主角）")) {
                        try? core.castEditCharacter(bookId: bookID, op: .setBubbleRight(charId: ch.id, right: !ch.bubbleRight))
                        notifyChanged()
                    }
                    if characters.count > 1 {
                        Button(String(localized: "合并到其他角色…")) {
                            mergingSource = MergeSource(character: ch)
                        }
                    }
                    if ch.voiceOverride != nil {
                        Button(String(localized: "恢复自动配音")) {
                            try? core.castEditCharacter(bookId: bookID, op: .setVoice(charId: ch.id, voiceId: nil))
                            notifyChanged()
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t3)
                        .frame(width: 26, height: 25)
                        .contentShape(.rect)
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                #endif
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
    }

    // MARK: - Actions & Helpers

    private func toggleCastEnabled(_ on: Bool) {
        withAnimation(YYMotion.layout) {
            if on {
                config.enabled = true
                config.skipSpeechTags = false
                switch activeMode {
                case .dual:
                    config.mode = .dualVoice
                    config.troupePreset = "edge_free"
                case .troupe:
                    config.mode = .troupe
                    config.troupePreset = "cloud_director"
                }
            } else {
                config.enabled = false
                config.mode = .off
                config.skipSpeechTags = false
            }
        }
        saveConfig()
    }

    private func selectActiveMode(_ next: ActiveMode) {
        withAnimation(YYMotion.layout) {
            activeMode = next
            config.enabled = true
            config.skipSpeechTags = false
            switch next {
            case .dual:
                config.mode = .dualVoice
                config.troupePreset = "edge_free"
            case .troupe:
                config.mode = .troupe
                config.troupePreset = "cloud_director"
            }
        }
        saveConfig()
    }

    #if os(macOS)
    private func openCompanionSettings() {
        UserDefaults.standard.set(SettingsPage.companion.rawValue, forKey: "settings.page")
        openSettings()
    }
    #endif

    private func reload() {
        if let cfg = try? core.castConfig(bookId: bookID) {
            config = cfg
        }
        status = try? core.castSectionStatus(bookId: bookID, section: section)
        characters = (try? core.castCharacters(bookId: bookID, uptoSection: section)) ?? []

        if !initializedMode {
            initializedMode = true
            if config.enabled && config.mode == .troupe {
                activeMode = .troupe
            } else if config.enabled && config.mode == .dualVoice {
                activeMode = .dual
            } else {
                activeMode = (!characters.isEmpty || hasLLM) ? .troupe : .dual
            }
        } else if config.enabled && config.mode == .troupe {
            activeMode = .troupe
        } else if config.enabled && config.mode == .dualVoice {
            activeMode = .dual
        }
    }

    private func importScript(from url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let readJSON: String? = {
            #if os(iOS)
            return try? DocumentPicker.withCoordinatedRead(url) { coordinated in
                try String(contentsOf: coordinated, encoding: .utf8)
            }
            #else
            return try? String(contentsOf: url, encoding: .utf8)
            #endif
        }()
        if let json = readJSON,
           let count = try? core.castImportScript(bookId: bookID, json: json) {
            noticeText = String(localized: "已导入剧本，匹配 \(count) 句对话")
            notifyChanged()
            #if os(macOS)
            NotificationCenter.default.post(name: TheatreWorker.updated, object: bookID)
            #endif
        } else {
            noticeText = String(localized: "这个文件不是有效的角色剧本，请检查后再试")
        }
    }

    private func auditionVoice(_ voiceID: String?, key: String) {
        let resolvedID = voiceID ?? Player.savedVoiceID(for: language) ?? ""
        guard let v = Voices.find(resolvedID, bookID: bookID) ?? Voices.all(for: language, bookID: bookID).first else { return }
        auditioningKey = key
        Voices.preview(v, text: Voices.sampleText(language), language: language, onFinished: {
            if auditioningKey == key { auditioningKey = nil }
        })
    }

    private func audition(character ch: CastCharacter) {
        let key = "char.\(ch.id)"
        let fallbackVoiceID = config.narratorVoice ?? player?.currentVoice(for: language)?.id ?? ""
        let slots = CastScriptWorker.voiceSlots(
            core: core,
            dataDir: LiveVoiceModel.context?.dataDir ?? ClonedVoices.dir.deletingLastPathComponent(),
            language: language,
            bookID: bookID,
            preset: config.troupePreset
        )
        let plan = (try? core.castSectionPlan(bookId: bookID, section: section, voices: slots, defaultNarratorVoice: fallbackVoiceID)) ?? []
        let sampleSeg = plan.first(where: { $0.roleId == ch.id })
        let voiceID = ch.voiceOverride ?? sampleSeg?.voiceId ?? fallbackVoiceID
        guard let v = Voices.find(voiceID, bookID: bookID) ?? Voices.all(for: language, bookID: bookID).first else { return }
        let line = sampleSeg?.text ?? Voices.sampleText(language)
        let acting = sampleSeg.flatMap { CastScriptWorker.actingFor($0) }
        auditioningKey = key
        Voices.preview(v, text: line, language: language, acting: acting, onFinished: {
            if auditioningKey == key { auditioningKey = nil }
        })
    }

    private func saveConfig() {
        try? core.castSetConfig(bookId: bookID, config: config)
        notifyChanged()
    }

    private func notifyChanged() {
        reload()
        player?.rolesChanged()
        NotificationCenter.default.post(name: CastScriptWorker.updated, object: bookID)
    }

    private func currentVoiceID(for target: VoiceTarget) -> String? {
        switch target {
        case .bookDefault: player?.currentVoice(for: language)?.id
        case .narrator: config.narratorVoice
        case .dialogue: config.dialogueVoice
        case .character(let c): c.voiceOverride
        }
    }

    private func applyVoice(_ voiceID: String?, to target: VoiceTarget) {
        switch target {
        case .bookDefault:
            if let voiceID, let v = Voices.find(voiceID, bookID: bookID) {
                player?.choose(v, for: language)
                notifyChanged()
            }
        case .narrator:
            config.narratorVoice = voiceID
            saveConfig()
        case .dialogue:
            config.dialogueVoice = voiceID
            saveConfig()
        case .character(let c):
            try? core.castEditCharacter(bookId: bookID, op: .setVoice(charId: c.id, voiceId: voiceID))
            notifyChanged()
        }
    }

    private func voiceTitle(_ id: String?, fallback: String) -> String {
        guard let id, !id.isEmpty else { return fallback }
        if let v = Voices.find(id, bookID: bookID) {
            return Voices.title(v)
        }
        return id
    }

    // MARK: - Native Voice Picker

    @ViewBuilder
    private func voicePickerView(for target: VoiceTarget) -> some View {
        let fallback = VoicePickerSheet.sampleText(for: language)
        let bookLine: String? = {
            if case .character(let ch) = target, let line = sampleSegment(for: ch)?.text, !line.isEmpty {
                return line
            }
            if let player {
                let s = CloneVoiceView.nextBookSentence(core: core, bookID: bookID, section: section, player: player, language: language)
                return s.isEmpty ? nil : s
            }
            return nil
        }()
        let sampleSourceLabel: String? = {
            if case .character(let ch) = target {
                return ch.name
            }
            return bookTitle ?? player?.bookTitle
        }()
        #if os(macOS)
        VoicePickerSheet(
            title: target.title,
            language: language,
            bookID: bookID,
            selectedID: currentVoiceID(for: target),
            sampleText: fallback,
            previewSentence: bookLine,
            sampleSource: sampleSourceLabel,
            usedByLabel: usedByLabel(for: target),
            follow: followRow(for: target),
            onPreview: { voice in
                previewVoiceInPicker(voice, for: target, fallbackText: bookLine ?? fallback)
            },
            onSelect: { voice in
                applyVoice(voice.id, to: target)
                pickingVoiceFor = nil
            },
            onClose: { pickingVoiceFor = nil }
        )
        #else
        VoicePickerSheet(
            title: target.title,
            language: language,
            bookID: bookID,
            selectedID: currentVoiceID(for: target),
            sampleText: fallback,
            previewSentence: bookLine,
            sampleSource: sampleSourceLabel,
            usedByLabel: usedByLabel(for: target),
            resetAction: iOSResetAction(for: target),
            onPreview: { voice in
                previewVoiceInPicker(voice, for: target, fallbackText: bookLine ?? fallback)
            },
            onSelect: { voice in
                applyVoice(voice.id, to: target)
                pickingVoiceFor = nil
            },
            onClose: { pickingVoiceFor = nil }
        )
        #endif
    }

    private func previewVoiceInPicker(_ voice: any Voice, for target: VoiceTarget, fallbackText: String) {
        if case .character(let ch) = target, let seg = sampleSegment(for: ch) {
            Voices.preview(voice, text: seg.text, language: language, acting: CastScriptWorker.actingFor(seg))
            return
        }
        Voices.preview(voice, text: fallbackText, language: language)
    }

    private func sampleSegment(for ch: CastCharacter) -> CastPlaySegment? {
        let fallbackVoiceID = config.narratorVoice ?? player?.currentVoice(for: language)?.id ?? ""
        let slots = CastScriptWorker.voiceSlots(
            core: core,
            dataDir: LiveVoiceModel.context?.dataDir ?? ClonedVoices.dir.deletingLastPathComponent(),
            language: language,
            bookID: bookID,
            preset: config.troupePreset
        )
        let plan = (try? core.castSectionPlan(bookId: bookID, section: section, voices: slots, defaultNarratorVoice: fallbackVoiceID)) ?? []
        return plan.first(where: { $0.roleId == ch.id })
    }

    private func usedByLabel(for target: VoiceTarget) -> (String) -> String? {
        return { voiceID in
            if target.id != VoiceTarget.narrator.id, config.narratorVoice == voiceID {
                return String(localized: "旁白在用")
            }
            if target.id != VoiceTarget.dialogue.id, config.dialogueVoice == voiceID {
                return String(localized: "默认对白在用")
            }
            let currentCharID: String? = if case .character(let c) = target { c.id } else { nil }
            if let owner = characters.first(where: { $0.id != currentCharID && $0.voiceOverride == voiceID }) {
                return String(localized: "\(owner.name) 在用")
            }
            return nil
        }
    }

    #if os(macOS)
    private func followRow(for target: VoiceTarget) -> MacVoicePickerPanel.Follow? {
        switch target {
        case .bookDefault:
            return nil
        case .narrator:
            return MacVoicePickerPanel.Follow(
                title: String(localized: "自动选择（跟随本书）"),
                narrator: player?.currentVoice(for: language),
                detail: String(localized: "使用本书默认朗读声音"),
                selected: config.narratorVoice == nil,
                pick: {
                    applyVoice(nil, to: target)
                    pickingVoiceFor = nil
                }
            )
        case .dialogue:
            return MacVoicePickerPanel.Follow(
                title: String(localized: "自动匹配"),
                narrator: nil,
                detail: String(localized: "由系统自动选用合适的对白声音"),
                selected: config.dialogueVoice == nil,
                pick: {
                    applyVoice(nil, to: target)
                    pickingVoiceFor = nil
                }
            )
        case .character(let ch):
            return MacVoicePickerPanel.Follow(
                title: String(localized: "自动配音"),
                narrator: nil,
                detail: String(localized: "按「\(ch.name)」的人物特点与性别自动分配"),
                selected: ch.voiceOverride == nil,
                pick: {
                    applyVoice(nil, to: target)
                    pickingVoiceFor = nil
                }
            )
        }
    }
    #else
    private func iOSResetAction(for target: VoiceTarget) -> (title: String, detail: String, selected: Bool, onPick: () -> Void)? {
        switch target {
        case .bookDefault:
            return nil
        case .narrator:
            return (
                title: String(localized: "自动选择（跟随本书）"),
                detail: String(localized: "使用本书默认朗读声音"),
                selected: config.narratorVoice == nil,
                onPick: {
                    applyVoice(nil, to: target)
                    pickingVoiceFor = nil
                }
            )
        case .dialogue:
            return (
                title: String(localized: "自动匹配"),
                detail: String(localized: "由系统自动选用合适的对白声音"),
                selected: config.dialogueVoice == nil,
                onPick: {
                    applyVoice(nil, to: target)
                    pickingVoiceFor = nil
                }
            )
        case .character(let ch):
            return (
                title: String(localized: "自动配音"),
                detail: String(localized: "按「\(ch.name)」的人物特点与性别自动分配"),
                selected: ch.voiceOverride == nil,
                onPick: {
                    applyVoice(nil, to: target)
                    pickingVoiceFor = nil
                }
            )
        }
    }
    #endif

    private func genderBadge(_ g: CharacterGender) -> String {
        switch g {
        case .m: String(localized: "男")
        case .f: String(localized: "女")
        case .unknown: String(localized: "未定")
        }
    }
}

// MARK: - Shared NotesPanel Card Primitives

private struct CastPanelTabs<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    @Namespace private var chip

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { value, title in
                let on = selection == value
                Button { selection = value } label: {
                    Text(title)
                        .font(.yy(size: 11.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(YYColor.card)
                                    .matchedGeometryEffect(id: "chip", in: chip)
                            }
                        }
                        .shadow(color: .black.opacity(on ? 0.06 : 0), radius: 1.5, y: 0.5)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .animation(YYMotion.layout, value: selection)
        .padding(3)
        .background(YYColor.inset, in: .rect(cornerRadius: 10))
    }
}

struct CastJournalCard<Content: View>: View {
    var highlighted: Bool = false
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let cardBase: Color = scheme == .dark ? YYColor.inset.opacity(0.42) : YYColor.card
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .background(cardBase)
        .clipShape(.rect(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    highlighted ? YYTint.standard.accent.opacity(0.45) : (hovered ? YYColor.line.opacity(1.8) : YYColor.line),
                    lineWidth: highlighted ? 1 : 0.75
                )
        )
        .shadow(
            color: Color.black.opacity(scheme == .dark ? 0.24 : (hovered ? 0.075 : 0.045)),
            radius: hovered ? 9 : 4,
            y: hovered ? 3 : 1.5
        )
        .animation(YYMotion.quick, value: hovered)
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
    }
}

struct CastCardAction: View {
    let symbol: String
    let title: String
    var tintColor: Color? = nil
    var loading: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if loading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.65)
                } else {
                    Image(systemName: symbol)
                        .font(.yy(size: 10.5, weight: .medium))
                }
                Text(title)
                    .font(.yy(size: 11.5, weight: tintColor != nil ? .medium : .regular))
            }
            .foregroundStyle(tintColor ?? (hovered ? YYColor.t1 : YYColor.t2))
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(
                hovered ? (tintColor?.opacity(0.11) ?? YYColor.inset) : .clear,
                in: .rect(cornerRadius: 7)
            )
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
    }
}

// MARK: - Character Merge Sheet

private struct MergeCharacterSheet: View {
    let source: CastCharacter
    let candidates: [CastCharacter]
    let onMerge: (String) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "将「\(source.name)」合并到…")).font(YYUI.font(14.5, .bold)).foregroundStyle(YYColor.t1)
                Spacer()
                Button(String(localized: "取消"), action: onClose)
                    .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
            }
            ScrollView {
                YYGroup {
                    ForEach(candidates, id: \.id) { dst in
                        Button {
                            onMerge(dst.id)
                        } label: {
                            HStack(spacing: 10) {
                                CastAvatarCircle(avatar: dst.avatar, hex: dst.color, size: 26)
                                Text(dst.name).font(YYUI.font(13, .medium)).foregroundStyle(YYColor.t1)
                                Spacer()
                                Text(String(localized: "\(dst.linesSoFar) 句"))
                                    .font(YYUI.font(11.5).monospacedDigit())
                                    .foregroundStyle(YYColor.t3)
                            }
                            .padding(.vertical, 9)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 320, minHeight: 340)
    }
}

private struct CastAvatarCircle: View {
    let avatar: String
    let hex: String
    let size: CGFloat

    var body: some View {
        Text(avatar)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hexString: hex), in: .circle)
    }
}

private struct YyScriptDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private extension Color {
    init(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
