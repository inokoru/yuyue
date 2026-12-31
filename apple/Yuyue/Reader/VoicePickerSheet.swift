import SwiftUI
import YuyueCore

/// 置顶预设选项（例如「设置 · 外文 · 查词发音音色」里的「跟随朗读设置」/「系统自带语音」）。
struct VoicePickerQuickOption: Identifiable {
    let id: String
    let avatarText: String
    let title: String
    let detail: String
    var badge: String? = nil
    var keywords: String = ""
    let selected: Bool
    var onPreview: (() -> Void)? = nil
    let onPick: () -> Void
}

/// 细分来源的声音列表（Pokka / NeuTTS / Kokoro · 我的 · 各云端服务商 · 系统自带），
/// 供朗读浮卡、手机选声音抽屉、声剧人物选声与查词发音音色共用。
struct VoiceCatalogSections: View {
    let language: String
    let bookID: String?
    let selectedID: String?
    let sampleText: String
    var usedByLabel: ((String) -> String?)? = nil
    /// 《书名》: a role made for this book reads 为《…》生成.
    var bookTitle: String? = nil
    /// Newly downloaded offline voice to highlight with a `刚下好` badge.
    var readyVoiceID: String? = nil
    var allLanguages: Bool = false
    var query: String = ""
    var categoryFilter: ForeignVoiceCatalog.Category? = nil
    var genderFilter: ForeignVoiceCatalog.GenderFilter = .all
    var showCloneAction: Bool = true
    let onPreview: (any Voice) -> Void
    let onSelect: (any Voice) -> Void
    let onOpenClone: (_ existingID: String?, _ initialName: String) -> Void
    let onOpenCloneDetail: (String) -> Void

    @State private var refreshTick = 0
    @State private var cachedCatalog: Voices.Catalog?
    private let tint = YYTint.standard

    private var catalogKey: String {
        "\(language)|\(bookID ?? "")|\(allLanguages)|\(refreshTick)|\(String(describing: KokoroDownload.shared.phase))"
    }

    private func matchesSearch(_ hayParts: [String], gender: CharacterGender) -> Bool {
        guard genderFilter.matches(gender) else { return false }
        let tokens = ForeignVoiceCatalog.queryTokens(from: query)
        guard !tokens.isEmpty else { return true }
        let hay = (hayParts + [ForeignVoiceCatalog.genderKeywords(for: gender)])
            .joined(separator: " ")
            .lowercased()
        return tokens.allSatisfy { hay.contains($0) }
    }

    var body: some View {
        let catalog = cachedCatalog ?? Voices.Catalog(recommended: nil, clones: [], bookCards: [], cloud: [], system: [])
        let defaultID = KokoroModel.defaultNarrator(for: language)?.id
        let isFiltering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || genderFilter != .all

        let readyVoices: [any Voice] = if case .ready(let list) = catalog.recommended { list } else { [] }
        let miliVoices = readyVoices.compactMap { $0 as? MiliVoice }.filter { v in
            matchesSearch([v.id, v.name, v.summaryLine, "mili 米粒 mili-tts 双语 离线 offline"], gender: v.spec.gender)
        }
        let pokkaVoices = readyVoices.compactMap { $0 as? PokkaVoice }.filter { v in
            matchesSearch([v.id, v.name, v.summaryLine, v.spec.variety, "pokka 离线 offline", ForeignVoiceCatalog.accentKeywords(for: v.spec.variety)], gender: v.spec.gender)
        }
        let neuttsVoices = readyVoices.compactMap { $0 as? NeuTtsVoice }.filter { v in
            matchesSearch([v.id, v.name, v.summaryLine, "neutts 离线 offline"], gender: v.spec.gender)
        }
        let kokoroVoices: [any Voice] = readyVoices.filter { $0 is KokoroVoice || $0 is CardVoice }.filter { v in
            if let k = v as? KokoroVoice {
                return matchesSearch([k.id, k.name, k.summaryLine, "kokoro 离线 offline"], gender: k.speaker.gender)
            }
            if let c = v as? CardVoice {
                return matchesSearch([c.id, c.name, c.summaryLine, "离线 offline"], gender: c.card.gender)
            }
            return true
        }

        let filteredClones = catalog.clones.filter { e in
            matchesSearch([e.id, e.name, e.subtitle, "克隆 clone 我的"], gender: e.card.gender)
        }
        let filteredBookCards = (allLanguages ? catalog.bookCards : catalog.bookCards.filter { $0.speaks(language) }).filter { c in
            matchesSearch([c.id, c.name, Self.roleLine(c, bookTitle: bookTitle), "本书角色 我的"], gender: c.card.gender)
        }

        let cloudByProvider: [(provider: CloudVoice.Provider, voices: [CloudVoice])] = CloudVoice.Provider.allCases.compactMap { prov in
            let list = catalog.cloud.filter { v in
                guard v.provider == prov else { return false }
                let g: CharacterGender = v.gender?.lowercased() == "female" ? .f : (v.gender?.lowercased() == "male" ? .m : .unknown)
                let lang = v.language ?? ""
                return matchesSearch([v.id, v.name, lang, prov.title, prov.tabTitle, prov.aliases, "云端 cloud", ForeignVoiceCatalog.accentKeywords(for: lang)], gender: g)
            }
            return list.isEmpty ? nil : (prov, list)
        }

        let filteredSystem = catalog.system.filter { v in
            let g: CharacterGender = v.gender == .female ? .f : (v.gender == .male ? .m : .unknown)
            return matchesSearch([v.id, v.name, v.language, v.listLine, v.qualityName ?? "", "system apple 系统自带 系统语音 本机", ForeignVoiceCatalog.accentKeywords(for: v.language)], gender: g)
        }

        Group {
            // 1. 本机离线（按 Pokka / NeuTTS / Kokoro 拆分；均未安装时展示下载入口）
            if readyVoices.isEmpty, let recommended = catalog.recommended, categoryFilter == nil, !isFiltering {
                YYLabel(String(localized: "本机离线"))
                switch recommended {
                case .unsupported:
                    YYGroup {
                        Text("当前设备内存不足，暂不支持离线语音，可使用云端「百度在线语音（免密钥）」")
                            .font(YYUI.font(10.5))
                            .foregroundStyle(YYColor.t3)
                            .padding(.vertical, YYUI.s(10))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .needsDownload:
                    YYGroup { downloadRow }
                case .ready:
                    EmptyView()
                }
            }

            if (categoryFilter == nil || categoryFilter == .mili), !miliVoices.isEmpty {
                YYLabel("\(String(localized: "米粒离线")) (\(miliVoices.count))")
                YYGroup {
                    ForEach(miliVoices, id: \.id) { mv in
                        let isReady = mv.id == readyVoiceID
                        row(
                            voice: mv,
                            badge: isReady ? String(localized: "已就绪") : (mv.spec.narrator ? String(localized: "旁白") : nil),
                            green: isReady,
                            detail: usedByLabel?(mv.id) ?? mv.summaryLine
                        )
                    }
                }
            }

            if (categoryFilter == nil || categoryFilter == .pokka), !pokkaVoices.isEmpty {
                YYLabel("\(String(localized: "Pokka 离线")) (\(pokkaVoices.count))")
                YYGroup {
                    ForEach(pokkaVoices, id: \.id) { pv in
                        let isReady = pv.id == readyVoiceID
                        row(
                            voice: pv,
                            badge: isReady ? String(localized: "已就绪") : (pv.spec.variety.isEmpty ? nil : pv.spec.variety),
                            green: isReady,
                            detail: usedByLabel?(pv.id) ?? pv.summaryLine
                        )
                    }
                }
            }

            if (categoryFilter == nil || categoryFilter == .neutts), !neuttsVoices.isEmpty {
                YYLabel("\(String(localized: "NeuTTS 离线")) (\(neuttsVoices.count))")
                YYGroup {
                    ForEach(neuttsVoices, id: \.id) { nv in
                        let isReady = nv.id == readyVoiceID
                        row(
                            voice: nv,
                            badge: isReady ? String(localized: "已就绪") : (nv.spec.narrator ? String(localized: "旁白") : nil),
                            green: isReady,
                            detail: usedByLabel?(nv.id) ?? nv.summaryLine
                        )
                    }
                }
            }

            if (categoryFilter == nil || categoryFilter == .kokoro), !kokoroVoices.isEmpty {
                YYLabel("\(String(localized: "Kokoro 离线")) (\(kokoroVoices.count))")
                YYGroup {
                    ForEach(Array(kokoroVoices.enumerated()), id: \.element.id) { _, cardVoice in
                        let isReady = cardVoice.id == readyVoiceID
                        let isDefault = cardVoice.id == defaultID
                        let isNarrator = (cardVoice as? CardVoice)?.card.narrator == true
                            || (cardVoice as? KokoroVoice)?.speaker.narrator == true
                        let summary = (cardVoice as? CardVoice)?.summaryLine
                            ?? (cardVoice as? KokoroVoice)?.summaryLine
                            ?? cardVoice.qualityName
                            ?? ""
                        row(
                            voice: cardVoice,
                            badge: isReady ? String(localized: "已就绪") : (isDefault ? String(localized: "默认旁白") : (isNarrator ? String(localized: "旁白") : nil)),
                            green: isReady || isDefault,
                            detail: usedByLabel?(cardVoice.id) ?? summary
                        )
                    }
                }
            }

            // 2. 我的（本机克隆卡 + 当前书生成的角色卡 + 克隆一个声音入口）
            let showMineSection = (categoryFilter == nil || categoryFilter == .cloned)
                && (!filteredClones.isEmpty || !filteredBookCards.isEmpty || (showCloneAction && !isFiltering))
            if showMineSection {
                YYLabel(String(localized: "我的"))
                YYGroup {
                    ForEach(filteredClones) { entry in
                        clonedRow(entry)
                    }
                    ForEach(filteredBookCards, id: \.id) { cardVoice in
                        row(
                            voice: cardVoice,
                            badge: String(localized: "本书角色"),
                            detail: usedByLabel?(cardVoice.id) ?? Self.roleLine(cardVoice, bookTitle: bookTitle)
                        )
                    }
                    if showCloneAction && !isFiltering {
                        Button {
                            onOpenClone(nil, "")
                        } label: {
                            HStack(spacing: YYUI.s(10)) {
                                Image(systemName: "plus")
                                    .font(YYUI.font(12, .semibold))
                                    .foregroundStyle(tint.accent)
                                    .frame(width: YYUI.s(28), height: YYUI.s(28))
                                    .background(tint.accentSoft, in: .circle)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("克隆一个声音")
                                        .font(YYUI.font(12.5, .semibold))
                                        .foregroundStyle(tint.accent)
                                    Text("录 10 秒参考音频 · 供云端克隆朗读")
                                        .font(YYUI.font(10.5))
                                        .foregroundStyle(YYColor.t3)
                                }
                                Spacer()
                            }
                            .padding(.vertical, YYUI.s(8))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 3. 云端（按服务商各自独立分组）
            ForEach(cloudByProvider, id: \.provider.id) { entry in
                if categoryFilter == nil || categoryFilter == .cloud(entry.provider) {
                    YYLabel("\(entry.provider.title) (\(entry.voices.count))")
                    YYGroup {
                        ForEach(entry.voices, id: \.id) { cloudVoice in
                            let lang = cloudVoice.language ?? ""
                            let detailText = lang.isEmpty
                                ? String(localized: "云端（已读内容本地缓存）")
                                : (Locale.current.localizedString(forIdentifier: lang) ?? lang)
                            row(
                                voice: cloudVoice,
                                badge: lang.isEmpty ? nil : lang,
                                detail: usedByLabel?(cloudVoice.id) ?? detailText
                            )
                        }
                    }
                }
            }

            // 4. 系统自带
            if (categoryFilter == nil || categoryFilter == .system), !filteredSystem.isEmpty {
                YYLabel("\(String(localized: "系统自带")) (\(filteredSystem.count))")
                YYGroup {
                    ForEach(filteredSystem, id: \.id) { sysVoice in
                        let localizedLang = Locale.current.localizedString(forIdentifier: sysVoice.language) ?? sysVoice.language
                        row(
                            voice: sysVoice,
                            badge: sysVoice.qualityName ?? sysVoice.language,
                            detail: usedByLabel?(sysVoice.id) ?? localizedLang
                        )
                    }
                }
            }
        }
        .onAppear {
            if cachedCatalog == nil {
                cachedCatalog = Voices.catalog(for: language, bookID: bookID, allLanguages: allLanguages)
            }
        }
        .onChange(of: catalogKey) {
            cachedCatalog = Voices.catalog(for: language, bookID: bookID, allLanguages: allLanguages)
        }
        .onReceive(NotificationCenter.default.publisher(for: ClonedVoices.changed)) { _ in
            refreshTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: PokkaModel.ready)) { _ in
            refreshTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: MiliModel.ready)) { _ in
            refreshTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NeuTtsModel.ready)) { _ in
            refreshTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: KokoroModel.ready)) { _ in
            refreshTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveVoiceModel.ready)) { _ in
            refreshTick &+= 1
        }
    }

    /// 为《红楼梦》生成 · 少年男声.
    static func roleLine(_ v: CardVoice, bookTitle: String?) -> String {
        let voice = [CardVoice.ageLabel(v.card.age), v.card.gender == .m ? String(localized: "男声") : v.card.gender == .f ? String(localized: "女声") : nil]
            .compactMap { $0 }.joined()
        let made = bookTitle.map { String(localized: "为《\($0)》生成") }
        let parts = [made, voice.isEmpty ? nil : voice].compactMap { $0 }
        return parts.isEmpty ? v.summaryLine : parts.joined(separator: " · ")
    }

    /// Kokoro 离线语音 · 125 MB / 跨端自然朗读 · 断网可用 · 下载; while it comes, its percent.
    @ViewBuilder private var downloadRow: some View {
        let phase = KokoroDownload.shared.phase
        Button {
            if case .downloading = phase { return }
            KokoroDownload.shared.start()
        } label: {
            HStack(spacing: YYUI.s(10)) {
                VStack(alignment: .leading, spacing: 1) {
                    switch phase {
                    case .downloading(let frac):
                        Text("正在准备离线语音 \(Int((frac * 100).rounded()))%")
                            .monospacedDigit()
                            .font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t1)
                    case .failed:
                        Text("离线语音下载失败").font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t1)
                    default:
                        Text("Kokoro 离线语音 · \(KokoroModel.totalMegabytes) MB").font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t1)
                    }
                    Text(phase == .idle
                        ? String(localized: "点此下载 · 跨端自然朗读，断网可用")
                        : String(localized: "下载期间可先选下方「百度在线语音」立刻听"))
                        .font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
                }
                Spacer()
                switch phase {
                case .downloading: ProgressView().controlSize(.small)
                case .failed:
                    Text("再试")
                        .font(YYUI.font(11.5, .semibold))
                        .foregroundStyle(YYColor.danger)
                        .padding(.horizontal, 10)
                        .frame(height: 25)
                        .background(YYColor.danger.opacity(0.12), in: .capsule)
                default:
                    Text("下载")
                        .font(YYUI.font(11.5, .semibold))
                        .foregroundStyle(tint.accent)
                        .padding(.horizontal, 10)
                        .frame(height: 25)
                        .background(tint.accentSoft, in: .capsule)
                }
            }
            .padding(.vertical, YYUI.s(9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func avatar(_ name: String, voiceID: String, selected: Bool) -> some View {
        let preview = PreviewState.shared
        let loading = preview.voiceID == voiceID && preview.started == nil
        let playing = preview.voiceID == voiceID && preview.started != nil
        let active = loading || playing
        return ZStack {
            if loading {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tint.accent)
            } else if playing {
                SpeakingBars(color: tint.accent, paused: false)
                    .scaleEffect(0.8)
            } else {
                Text(String(name.prefix(1)))
                    .font(YYUI.font(11.5, .semibold))
                    .foregroundStyle(selected ? tint.accent : YYColor.t2)
            }
        }
        .frame(width: YYUI.s(28), height: YYUI.s(28))
        .background((selected || active) ? tint.accent.opacity(0.16) : YYColor.inset, in: .circle)
        .animation(YYMotion.quick, value: active)
    }

    private func badgeView(_ text: String, green: Bool) -> some View {
        Text(text)
            .font(YYUI.font(9.5, .medium))
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(YYColor.inset, in: .rect(cornerRadius: 4))
    }

    /// The selected row's wash runs to the card's edges.
    private func selectedWash(_ on: Bool) -> some View {
        Rectangle()
            .fill(on ? tint.soft : .clear)
            .padding(.horizontal, -YYUI.s(12))
    }

    private func clonedRow(_ entry: ClonedEntry) -> some View {
        let resolved = ClonedVoices.resolveVoice(entry.id, bookID: bookID)
        let selected = (selectedID == entry.id)
        let preview = PreviewState.shared
        let previewingHere = preview.voiceID == entry.id
        let failedHere = preview.failedID == entry.id
        return HStack(spacing: YYUI.s(10)) {
            Button {
                if previewingHere {
                    Voices.stopPreview()
                } else if let resolved, entry.isPlayable {
                    onPreview(resolved)
                }
            } label: {
                avatar(entry.name, voiceID: entry.id, selected: selected)
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel(previewingHere ? Text("停止试听") : Text("试听"))

            Button {
                if let resolved, entry.isPlayable {
                    onSelect(resolved)
                } else {
                    onOpenCloneDetail(entry.id)
                }
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(entry.name)
                                .font(YYUI.font(12.5, .semibold))
                                .foregroundStyle(YYColor.t1)
                            badgeView(String(localized: "克隆"), green: false)
                        }
                        Text(usedByLabel?(entry.id) ?? entry.subtitle)
                            .font(YYUI.font(10.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                        if failedHere {
                            Text(PreviewState.shared.failedMessage ?? String(localized: "试听暂不可用，请检查网络或稍后再试"))
                                .font(YYUI.font(10))
                                .foregroundStyle(YYColor.danger)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark")
                            .font(YYUI.font(12, .bold))
                            .foregroundStyle(tint.accent)
                            .transition(.opacity)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                onOpenCloneDetail(entry.id)
            } label: {
                Image(systemName: "ellipsis")
                    .font(YYUI.font(12))
                    .foregroundStyle(YYColor.t3)
                    .frame(width: YYUI.s(26), height: YYUI.s(26))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(entry.name)的详情"))
        }
        .padding(.vertical, YYUI.s(8))
        .background(selectedWash(selected))
        .animation(YYMotion.quick, value: selected)
    }

    /// 首字 · 名字 [标] / 一行说明 · ✓. The initial plays a line; the rest picks it.
    private func row(voice: any Voice, badge: String?, green: Bool = false, detail: String) -> some View {
        let selected = (selectedID == voice.id)
        let preview = PreviewState.shared
        let previewingHere = preview.voiceID == voice.id
        let failedHere = preview.failedID == voice.id
        return HStack(spacing: YYUI.s(10)) {
            Button {
                if previewingHere {
                    Voices.stopPreview()
                } else {
                    onPreview(voice)
                }
            } label: {
                avatar(voice.name, voiceID: voice.id, selected: selected)
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel(previewingHere ? Text("停止试听") : Text("试听"))

            Button {
                onSelect(voice)
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(voice.name)
                                .font(YYUI.font(12.5, .semibold))
                                .foregroundStyle(YYColor.t1)
                            if let badge { badgeView(badge, green: green) }
                        }
                        if !detail.isEmpty {
                            Text(detail)
                                .font(YYUI.font(10.5))
                                .foregroundStyle(YYColor.t3)
                                .lineLimit(1)
                        }
                        if failedHere {
                            Text(PreviewState.shared.failedMessage ?? String(localized: "试听暂不可用，请检查网络或稍后再试"))
                                .font(YYUI.font(10))
                                .foregroundStyle(YYColor.danger)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark")
                            .font(YYUI.font(12, .bold))
                            .foregroundStyle(tint.accent)
                            .transition(.opacity)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, YYUI.s(8))
        .background(selectedWash(selected))
        .animation(YYMotion.quick, value: selected)
    }
}

/// 朗读面板点「换声音」或外文设置选「查词发音音色」弹出的统一选声音面板（带搜索、按来源分类、男女声筛选与内部克隆入口）。
struct VoicePickerSheet: View {
    let title: String
    let language: String
    let bookID: String?
    let selectedID: String?
    let sampleText: String
    let previewSentence: String?
    /// 《书名》 for the Mac panel's 试听 line.
    var sampleSource: String? = nil
    /// Newly downloaded offline voice to highlight with `刚下好`.
    var readyVoiceID: String? = nil
    /// Optional footer action when opened from the in-reading ready voice prompt (e.g. 暂不更换，继续用「…」).
    var keepCurrentLabel: String? = nil
    /// Role occupancy annotation (e.g. "林先生在用") when picking voices for cast roles.
    var usedByLabel: ((String) -> String?)? = nil
    /// Optional pinned preset rows at the top (e.g. 「跟随朗读设置」/「系统自带语音」).
    var quickOptions: [VoicePickerQuickOption] = []
    /// Whether to show the「克隆一个声音」action inside「我的」.
    var showCloneAction: Bool = true
    /// Optional explicit sample description in the Mac footer.
    var footerSampleLabel: String? = nil
    /// Optional inline preview error banner.
    var previewError: String? = nil
    #if os(macOS)
    /// Optional top "自动选择 / 跟随旁白" row inside `MacVoicePickerPanel`.
    var follow: MacVoicePickerPanel.Follow? = nil
    #else
    /// Optional top "自动选择" reset row on iOS.
    var resetAction: (title: String, detail: String, selected: Bool, onPick: () -> Void)? = nil
    #endif
    let onPreview: (any Voice) -> Void
    let onSelect: (any Voice) -> Void
    let onClose: () -> Void

    static func sampleText(for tag: String) -> String {
        Voices.sampleText(tag)
    }

    static func foreignWordPicker(
        voiceID: Binding<String>,
        accent: ForeignPrefs.Accent,
        errorMessage: Binding<String?>,
        onClose: @escaping () -> Void
    ) -> VoicePickerSheet {
        let trimmed = voiceID.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let systemBadge = accent == .american ? "en-US" : "en-GB"
        let followDetail = ForeignWordVoice.followReadingDetail(for: accent.rawValue)
        let systemDetail = String(localized: "始终使用本机系统语音朗读单词")
        let quickOptions: [VoicePickerQuickOption] = [
            VoicePickerQuickOption(
                id: "__follow__",
                avatarText: String(localized: "跟"),
                title: String(localized: "跟随朗读设置"),
                detail: followDetail,
                badge: String(localized: "推荐"),
                keywords: "follow reading 推荐 默认",
                selected: trimmed.isEmpty,
                onPreview: {
                    errorMessage.wrappedValue = nil
                    ForeignWordVoice.speak("acknowledged", language: accent.rawValue, prefOverride: "", onError: { msg in
                        errorMessage.wrappedValue = msg
                    })
                },
                onPick: {
                    ForeignWordVoice.stop()
                    voiceID.wrappedValue = ""
                    errorMessage.wrappedValue = nil
                    onClose()
                }
            ),
            VoicePickerQuickOption(
                id: ForeignPrefs.systemVoiceSentinel,
                avatarText: String(localized: "系"),
                title: String(localized: "系统自带语音"),
                detail: systemDetail,
                badge: systemBadge,
                keywords: "system apple \(systemBadge) \(ForeignVoiceCatalog.accentKeywords(for: systemBadge))",
                selected: trimmed == ForeignPrefs.systemVoiceSentinel,
                onPreview: {
                    errorMessage.wrappedValue = nil
                    ForeignWordVoice.speak("acknowledged", language: accent.rawValue, prefOverride: ForeignPrefs.systemVoiceSentinel, onError: { msg in
                        errorMessage.wrappedValue = msg
                    })
                },
                onPick: {
                    ForeignWordVoice.stop()
                    voiceID.wrappedValue = ForeignPrefs.systemVoiceSentinel
                    errorMessage.wrappedValue = nil
                    onClose()
                }
            ),
        ]
        let explicitSelected: String? = (trimmed.isEmpty || trimmed == ForeignPrefs.systemVoiceSentinel) ? nil : trimmed
        return VoicePickerSheet(
            title: String(localized: "查词发音音色"),
            language: accent.rawValue,
            bookID: nil,
            selectedID: explicitSelected,
            sampleText: "acknowledged",
            previewSentence: "acknowledged",
            quickOptions: quickOptions,
            showCloneAction: false,
            footerSampleLabel: String(localized: "试听：acknowledged"),
            previewError: errorMessage.wrappedValue,
            onPreview: { v in
                errorMessage.wrappedValue = nil
                ForeignWordVoice.speak("acknowledged", language: accent.rawValue, prefOverride: v.id, onError: { msg in
                    errorMessage.wrappedValue = msg
                })
            },
            onSelect: { v in
                ForeignWordVoice.stop()
                voiceID.wrappedValue = v.id
                errorMessage.wrappedValue = nil
                onClose()
            },
            onClose: {
                ForeignWordVoice.stop()
                onClose()
            }
        )
    }

    private enum Route: Hashable {
        case clone(existingID: String?, initialName: String)
        case detail(String)
    }

    @State private var path: [Route] = []
    @State private var currentID: String?
    @State private var showAllLanguages = false
    @State private var phoneQuery = ""
    @State private var phoneCategory: ForeignVoiceCatalog.Category? = nil
    @State private var phoneGender: ForeignVoiceCatalog.GenderFilter = .all
    @State private var phoneRefreshTick = 0

    var body: some View {
        NavigationStack(path: $path) {
            root
            .navigationDestination(for: Route.self) { route in destination(route) }
        }
        #if DEBUG
        // `-debugVoiceRoute clone`: straight into 克隆一个声音.
        .task {
            switch UserDefaults.standard.string(forKey: "debugVoiceRoute") {
            case "clone":
                try? await Task.sleep(for: .seconds(0.5))
                path.append(.clone(existingID: nil, initialName: ""))
            case "detail":
                // A made-up 我的声音 with two tones, from a built-in card.
                try? await Task.sleep(for: .seconds(0.5))
                path.append(.detail("debug"))
            default: break
            }
        }
        #endif
        .onDisappear {
            Voices.stopPreview()
        }
        #if os(macOS)
        // Compact, native macOS density voice picker matching Settings and Companion sheets.
        .frame(width: path.isEmpty ? 500 : CloneCardPage<EmptyView>.macWidth, height: path.isEmpty ? 410 : nil)
        .fixedSize(horizontal: false, vertical: !path.isEmpty)
        #endif
    }

    @ViewBuilder private var root: some View {
        #if os(macOS)
        MacVoicePickerPanel(
            language: language,
            bookID: bookID,
            selectedID: currentID ?? selectedID,
            sampleSource: sampleSource,
            onPreview: onPreview,
            onSelect: { v in
                currentID = v.id
                onSelect(v)
            },
            onOpenClone: { existing, initName in path.append(.clone(existingID: existing, initialName: initName)) },
            onOpenCloneDetail: { id in path.append(.detail(id)) },
            onClose: onClose,
            title: title,
            usedByLabel: usedByLabel,
            follow: follow,
            quickOptions: quickOptions,
            showCloneAction: showCloneAction,
            footerSampleLabel: footerSampleLabel,
            previewError: previewError,
            readyVoiceID: readyVoiceID,
            keepCurrentLabel: keepCurrentLabel
        )
        .toolbar(.hidden)
        #else
        phoneList
        #endif
    }

    private var phoneList: some View {
        let _ = phoneRefreshTick
        let catalog = Voices.catalog(for: language, bookID: bookID, allLanguages: showAllLanguages)
        let catalogVoices: [any Voice] = {
            var list: [any Voice] = []
            if case .ready(let rec) = catalog.recommended { list += rec }
            for e in catalog.clones where e.isPlayable {
                if let v = ClonedVoices.resolveVoice(e.id, bookID: bookID) { list.append(v) }
            }
            list += catalog.cloud
            list += catalog.system
            return Voices.unique(list)
        }()
        let allSections = ForeignVoiceCatalog.sections(from: catalogVoices)
        let totalCount = allSections.reduce(0) { $0 + $1.items.count }
        let filteredSections = ForeignVoiceCatalog.filter(
            sections: allSections,
            query: phoneQuery,
            category: phoneCategory,
            gender: phoneGender
        )
        let trimmedQ = phoneQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchingQuick = (phoneCategory == nil && phoneGender == .all)
            ? quickOptions.filter {
                ForeignVoiceCatalog.matchesQuickOption(title: $0.title, detail: $0.detail, keywords: $0.keywords, query: phoneQuery)
            }
            : []
        let hasDownloadPrompt = {
            if case .ready = catalog.recommended { return false }
            return catalog.recommended != nil && phoneCategory == nil && trimmedQ.isEmpty && phoneGender == .all
        }()
        let isEmpty = filteredSections.isEmpty && matchingQuick.isEmpty && !hasDownloadPrompt && !(showCloneAction && trimmedQ.isEmpty && phoneGender == .all && (phoneCategory == nil || phoneCategory == .cloned))

        return VStack(spacing: 0) {
            YYSheetHeader(title: title, close: onClose)
                .padding(.horizontal, YYUI.s(16))
                .padding(.top, YYUI.sheetTop)
                .padding(.bottom, YYUI.s(6))

            // Search bar
            HStack(spacing: YYUI.s(7)) {
                Image(systemName: "magnifyingglass")
                    .font(YYUI.font(12, .medium))
                    .foregroundStyle(YYColor.t3)
                TextField("", text: $phoneQuery, prompt: Text("搜索音色、来源或特征…"))
                    .font(YYUI.font(12.5))
                    .foregroundStyle(YYColor.t1)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .submitLabel(.done)
                if !phoneQuery.isEmpty {
                    Button { phoneQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(YYUI.font(13))
                            .foregroundStyle(YYColor.t3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("清除搜索"))
                }
            }
            .padding(.horizontal, YYUI.s(10))
            .frame(height: YYUI.s(34))
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
            .padding(.horizontal, YYUI.s(16))
            .padding(.bottom, YYUI.s(6))

            // Source category chips
            if allSections.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: YYUI.s(6)) {
                        phoneCategoryChip(selected: phoneCategory == nil, title: String(localized: "全部"), count: "\(totalCount)") {
                            Image(systemName: "square.grid.2x2")
                                .font(YYUI.font(10, .medium))
                                .foregroundStyle(phoneCategory == nil ? YYTint.standard.accent : YYColor.t2)
                        } action: {
                            withAnimation(YYMotion.quick) { phoneCategory = nil }
                        }
                        ForEach(allSections) { sec in
                            let on = phoneCategory == sec.category
                            phoneCategoryChip(selected: on, title: sec.shortTitle, count: "\(sec.items.count)") {
                                if let mark = sec.category.serviceTileMark {
                                    ServiceTile(mark: mark, size: 15)
                                } else {
                                    Image(systemName: "face.smiling")
                                        .font(YYUI.font(10, .medium))
                                        .foregroundStyle(on ? YYTint.standard.accent : YYColor.t2)
                                }
                            } action: {
                                withAnimation(YYMotion.quick) { phoneCategory = sec.category }
                            }
                        }
                    }
                    .padding(.horizontal, YYUI.s(16))
                }
                .padding(.bottom, YYUI.s(6))
            }

            // Gender + all languages bar
            HStack(spacing: YYUI.s(8)) {
                YYSegments(
                    items: ForeignVoiceCatalog.GenderFilter.allCases.map { ($0, $0.title) },
                    selection: $phoneGender,
                    small: true
                )
                Button {
                    withAnimation(YYMotion.quick) { showAllLanguages.toggle() }
                } label: {
                    HStack(spacing: YYUI.s(4)) {
                        Image(systemName: showAllLanguages ? "globe" : "textformat")
                            .font(YYUI.font(10, .medium))
                        Text("全部语言")
                            .font(YYUI.font(11, showAllLanguages ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(showAllLanguages ? YYTint.standard.accent : YYColor.t2)
                    .padding(.horizontal, YYUI.s(9))
                    .padding(.vertical, YYUI.s(4.5))
                    .background(showAllLanguages ? YYTint.standard.accentSoft : YYColor.inset, in: Capsule())
                    .overlay(Capsule().strokeBorder(showAllLanguages ? YYTint.standard.accent.opacity(0.35) : .clear, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, YYUI.s(16))
            .padding(.bottom, YYUI.s(5))

            if let previewError, !previewError.isEmpty {
                Text(previewError)
                    .font(YYUI.font(11))
                    .foregroundStyle(YYColor.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, YYUI.s(16))
                    .padding(.bottom, YYUI.s(6))
            }

            if isEmpty {
                VStack(spacing: YYUI.s(8)) {
                    Image(systemName: "magnifyingglass")
                        .font(YYUI.font(18, .medium))
                        .foregroundStyle(YYColor.t3)
                    Text("未找到匹配的音色")
                        .font(YYUI.font(12, .medium))
                        .foregroundStyle(YYColor.t2)
                    Button {
                        withAnimation(YYMotion.quick) {
                            phoneQuery = ""
                            phoneCategory = nil
                            phoneGender = .all
                        }
                    } label: {
                        Text("清空筛选")
                            .font(YYUI.font(11.5, .medium))
                            .foregroundStyle(YYTint.standard.accent)
                            .padding(.horizontal, YYUI.s(12))
                            .padding(.vertical, YYUI.s(6))
                            .background(YYTint.standard.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                YYPage {
                    #if os(iOS)
                    if let reset = resetAction, phoneCategory == nil, trimmedQ.isEmpty, phoneGender == .all {
                        YYGroup {
                            Button(action: reset.onPick) {
                                HStack(spacing: YYUI.s(10)) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(reset.title)
                                            .font(YYUI.font(13, .medium))
                                            .foregroundStyle(YYColor.t1)
                                        Text(reset.detail)
                                            .font(YYUI.font(11))
                                            .foregroundStyle(YYColor.t3)
                                    }
                                    Spacer()
                                    if reset.selected {
                                        Image(systemName: "checkmark")
                                            .font(YYUI.font(12, .bold))
                                            .foregroundStyle(YYTint.standard.accent)
                                    }
                                }
                                .padding(.vertical, YYUI.s(8))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    #endif
                    if !matchingQuick.isEmpty {
                        YYLabel(String(localized: "发音方式"))
                        YYGroup {
                            ForEach(matchingQuick) { opt in
                                HStack(spacing: YYUI.s(10)) {
                                    if let previewAction = opt.onPreview {
                                        Button(action: previewAction) {
                                            Image(systemName: "play.fill")
                                                .font(YYUI.font(10.5, .semibold))
                                                .foregroundStyle(opt.selected ? YYTint.standard.accent : YYColor.t2)
                                                .frame(width: YYUI.s(28), height: YYUI.s(28))
                                                .background(opt.selected ? YYTint.standard.accentSoft : YYColor.inset, in: .circle)
                                        }
                                        .buttonStyle(YYPressStyle(scale: 0.92))
                                        .accessibilityLabel(Text("试听"))
                                    }
                                    Button(action: opt.onPick) {
                                        HStack(spacing: 6) {
                                            VStack(alignment: .leading, spacing: 1) {
                                                HStack(spacing: 5) {
                                                    Text(opt.title)
                                                        .font(YYUI.font(12.5, opt.selected ? .semibold : .medium))
                                                        .foregroundStyle(YYColor.t1)
                                                    if let badge = opt.badge, !badge.isEmpty {
                                                        Text(badge)
                                                            .font(YYUI.font(9.5, .medium))
                                                            .foregroundStyle(YYColor.t2)
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 1)
                                                            .background(YYColor.inset, in: .rect(cornerRadius: 4))
                                                    }
                                                }
                                                if !opt.detail.isEmpty {
                                                    Text(opt.detail)
                                                        .font(YYUI.font(10.5))
                                                        .foregroundStyle(YYColor.t3)
                                                        .lineLimit(1)
                                                }
                                            }
                                            Spacer()
                                            if opt.selected {
                                                Image(systemName: "checkmark")
                                                    .font(YYUI.font(12, .bold))
                                                    .foregroundStyle(YYTint.standard.accent)
                                            }
                                        }
                                        .contentShape(.rect)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.vertical, YYUI.s(8))
                            }
                        }
                    }
                    VoiceCatalogSections(
                        language: language,
                        bookID: bookID,
                        selectedID: currentID ?? selectedID,
                        sampleText: sampleText,
                        usedByLabel: usedByLabel,
                        bookTitle: sampleSource,
                        readyVoiceID: readyVoiceID,
                        allLanguages: showAllLanguages,
                        query: phoneQuery,
                        categoryFilter: phoneCategory,
                        genderFilter: phoneGender,
                        showCloneAction: showCloneAction,
                        onPreview: onPreview,
                        onSelect: { v in
                            currentID = v.id
                            onSelect(v)
                        },
                        onOpenClone: { existing, initName in
                            path.append(.clone(existingID: existing, initialName: initName))
                        },
                        onOpenCloneDetail: { id in
                            path.append(.detail(id))
                        }
                    )
                }
            }
            if let keepCurrentLabel {
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                Button(action: onClose) {
                    Text(keepCurrentLabel)
                        .font(YYUI.font(12.5, .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .background(YYColor.bg)
            }
        }
        .background(YYColor.bg)
        .toolbar(.hidden)
        .onReceive(NotificationCenter.default.publisher(for: ClonedVoices.changed)) { _ in phoneRefreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: PokkaModel.ready)) { _ in phoneRefreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: MiliModel.ready)) { _ in phoneRefreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: NeuTtsModel.ready)) { _ in phoneRefreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: KokoroModel.ready)) { _ in phoneRefreshTick &+= 1 }
    }

    private func phoneCategoryChip<Icon: View>(
        selected: Bool,
        title: String,
        count: String,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: YYUI.s(5)) {
                icon()
                Text(title)
                    .font(YYUI.font(11.5, selected ? .semibold : .medium))
                    .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                Text(count)
                    .font(YYUI.font(10))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.horizontal, YYUI.s(9))
            .frame(height: YYUI.s(27))
            .background(selected ? YYColor.card : YYColor.inset, in: Capsule())
            .overlay(
                Capsule().strokeBorder(selected ? YYTint.standard.accent.opacity(0.45) : YYColor.line, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func destination(_ route: Route) -> some View {
                if let ctx = LiveVoiceModel.context {
                    switch route {
                    case let .clone(existingID, initialName):
                        CloneVoiceView(
                            core: ctx.core,
                            dataDir: ctx.dataDir,
                            language: language,
                            existingID: existingID,
                            initialName: initialName,
                            previewSentence: previewSentence ?? sampleText,
                            bookTitle: sampleSource,
                            onSaved: { saved in
                                let voice = ClonedVoices.resolveVoice(saved.id, bookID: bookID) ?? CardVoice(card: saved, bookID: bookID)
                                currentID = voice.id
                                onSelect(voice)
                                if !path.isEmpty { path.removeLast() }
                            },
                            onClose: {
                                if !path.isEmpty { path.removeLast() }
                            }
                        )
                    case let .detail(entryID):
                        ClonedCardDetailView(
                            entryID: entryID,
                            core: ctx.core,
                            dataDir: ctx.dataDir,
                            language: language
                        )
                    }
                }
    }
}

/// 阅读中离线旁白下好后的毛玻璃轻提示：
/// 刚下好时展开 3.2 秒提示并支持一键点 × 关闭；未操作则收起为带绿点的圆形声波图标，
/// iPhone 支持点击左上角 × 或向右轻滑关闭，Mac 静止纯净、悬停浮现 ×，点击打开「选择声音」面板。
struct ReadyOfflineVoiceOrb: View {
    let voiceID: String
    let voiceName: String
    let paper: YYPaper
    let openPicker: () -> Void
    let dismiss: () -> Void

    @State private var expanded = true
    @State private var hovered = false
    @State private var dragX: CGFloat = 0

    private var orbHeight: CGFloat {
        #if os(macOS)
        46
        #else
        42
        #endif
    }

    private var badgeSize: CGFloat {
        #if os(macOS)
        32
        #else
        28
        #endif
    }

    private var morphAnimation: Animation {
        YYMotion.layout ?? YYMotion.quick
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            pillBody
            if !expanded {
                cornerCloseButton
            }
        }
        .offset(x: dragX)
        .opacity(max(0.2, 1.0 - Double(dragX) / 96.0))
        #if os(iOS)
        .gesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    guard !expanded else { return }
                    let dx = value.translation.width
                    guard dx > 0, abs(dx) > abs(value.translation.height) else { return }
                    dragX = dx
                }
                .onEnded { value in
                    guard !expanded else { return }
                    if value.translation.width >= 34 || value.predictedEndTranslation.width >= 72 {
                        withAnimation(YYMotion.quick) { dragX = 64 }
                        dismiss()
                    } else {
                        withAnimation(morphAnimation) { dragX = 0 }
                    }
                }
        )
        #endif
        #if os(macOS)
        .onHover { hovered = $0 }
        .help(expanded
              ? String(localized: "离线声音「\(voiceName)」已就绪，点击选择声音")
              : String(localized: "离线声音「\(voiceName)」已就绪 · 点击选择声音"))
        #endif
        .task(id: voiceID) {
            expanded = true
            dragX = 0
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            withAnimation(morphAnimation) {
                expanded = false
            }
        }
        .animation(morphAnimation, value: expanded)
        .animation(YYMotion.quick, value: hovered)
    }

    private var pillBody: some View {
        HStack(spacing: 0) {
            Button(action: openPicker) {
                HStack(spacing: expanded ? 8 : 0) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "waveform")
                            .font(.yy(size: 13.5, weight: .semibold))
                            .foregroundStyle(expanded ? YYColor.ok : paper.ink)
                            .frame(width: badgeSize, height: badgeSize)
                            .background(expanded ? YYColor.ok.opacity(0.14) : .clear, in: .circle)
                        Circle()
                            .fill(YYColor.ok)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(paper.glass, lineWidth: 1.5))
                            .offset(x: -1, y: 1)
                    }
                    if expanded {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("离线声音「\(voiceName)」已就绪")
                                .font(.yy(size: 12, weight: .semibold))
                                .foregroundStyle(paper.ink)
                            Text("点此选择声音")
                                .font(.yy(size: 10.5))
                                .foregroundStyle(paper.ink2)
                        }
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity)
                    }
                }
                .padding(.leading, expanded ? 7 : 0)
                .padding(.trailing, expanded ? 6 : 0)
                .frame(minWidth: orbHeight, minHeight: orbHeight)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "离线声音「\(voiceName)」已就绪，点此选择声音"))
            .accessibilityAction(named: Text("暂不换声音，关闭提示"), dismiss)

            if expanded {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.yy(size: 9, weight: .bold))
                        .foregroundStyle(paper.ink2)
                        .frame(width: 24, height: 24)
                        .background(paper.ink.opacity(0.08), in: .circle)
                        .frame(width: 32, height: orbHeight)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
                .accessibilityLabel(String(localized: "关闭声音提示"))
                .transition(.opacity)
            }
        }
        .frame(height: orbHeight)
        .yyGlass(Capsule(), fill: paper.glass, line: paper.line, shadow: paper.isDark ? 0.35 : 0.08, radius: 10, y: 3,
                 liquid: !paper.isEink)
    }

    @ViewBuilder private var cornerCloseButton: some View {
        #if os(macOS)
        let visible = hovered
        #else
        let visible = true
        #endif
        Button(action: dismiss) {
            Image(systemName: "xmark")
                .font(.yy(size: 8.5, weight: .bold))
                .foregroundStyle(paper.ink2)
                .frame(width: 19, height: 19)
                .background(paper.glass, in: .circle)
                .overlay(Circle().strokeBorder(paper.line, lineWidth: 0.75))
                .shadow(color: .black.opacity(paper.isDark ? 0.35 : 0.12), radius: 3, y: 1)
                .frame(width: 28, height: 28)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .offset(x: -8, y: -8)
        .opacity(visible ? 1 : 0)
        .scaleEffect(visible || YYMotion.reduce ? 1 : 0.92)
        .allowsHitTesting(visible)
        .accessibilityLabel(String(localized: "暂不换声音，关闭提示"))
    }
}
