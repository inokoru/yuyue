#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import YuyueCore

extension Notification.Name {
    static let openToolsSettings = Notification.Name("yuyue.openToolsSettings")
}

/// Active tool module & selected engine inside 设置 · 工具 (extensible Hub -> subpages).
@MainActor @Observable
final class ToolsFocus {
    enum Module: Equatable, Hashable {
        case translate
        case search
        case caption
    }

    enum Target: Equatable, Hashable {
        case search(String)
        case translate(String)
    }

    static let shared = ToolsFocus()
    var module: Module?
    var selected: Target?
    var tick = 0
    var pingStates: [String: TranslatePingState] = [:]
    @ObservationIgnored private var pendingOpenModule: Module?

    func open(_ m: Module) {
        if module != m { selected = nil }
        module = m
    }

    func close() {
        module = nil
        selected = nil
    }

    func openTools(module m: Module, openSettings: (() -> Void)? = nil) {
        pendingOpenModule = m
        UserDefaults.standard.set(SettingsPage.tools.rawValue, forKey: "settings.page")
        if let openSettings {
            openSettings()
        } else if let open = MacMenuBar.openSettings {
            open()
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
        NotificationCenter.default.post(name: .openToolsSettings, object: nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func consumePendingOpenModule() -> Module? {
        guard let m = pendingOpenModule else { return nil }
        pendingOpenModule = nil
        return m
    }

    func ping(_ provider: TranslateProviderConfig, core: YuyueCore) {
        let id = provider.id
        pingStates[id] = .busy
        let creds = TranslatePrefs.credentials(for: id)
        Task {
            let res = await TranslateHttpClient.shared.execute(
                provider: provider,
                credentials: creds,
                texts: ["Hello world"],
                sourceLang: "en",
                targetLang: "zh-Hans",
                core: core
            )
            if res.ok, !res.translations.isEmpty {
                pingStates[id] = .ok(res.latencyMs)
            } else {
                pingStates[id] = .failed(res.errorMessage ?? String(localized: "连接失败"))
            }
        }
    }

    func pingAll(_ providers: [TranslateProviderConfig], core: YuyueCore) {
        for provider in providers {
            ping(provider, core: core)
        }
    }

    func flash(_ title: String, _ to: String = "") {
        SettingsLog.shared.flash = .init(date: .now, title: title, to: to, from: "")
    }
}

/// Right inspector column for 设置 · 工具: clicked engine editor, or contextual overview/preview.
struct ToolsInspector: View {
    let core: YuyueCore
    @State private var rev = 0
    @State private var providers: [TranslateProviderConfig] = []
    @State private var prefs = TranslateLanguagePrefs(primaryTarget: "zh-Hans", secondaryTarget: "en")
    private var focus: ToolsFocus { .shared }

    var body: some View {
        let _ = focus.tick
        let _ = rev
        Group {
            switch focus.selected {
            case .search(let id):
                WebSearchInspectorPanel(core: core, engineID: id) {
                    focus.selected = nil
                }
                .id("search-\(id)")
            case .translate(let id):
                TranslateProviderInspectorPanel(core: core, providerID: id) {
                    focus.selected = nil
                }
                .id("translate-\(id)")
            case nil:
                switch focus.module {
                case .translate:
                    translateGuide
                case .search:
                    ForeignSelectionPreviewSection(core: core)
                case .caption:
                    MacCaptionSettingsInspector()
                case nil:
                    VStack(alignment: .leading, spacing: 0) {
                        translateGuide
                        ForeignSelectionPreviewSection(core: core)
                    }
                }
            }
        }
        .transition(.opacity.combined(with: .offset(y: 3)))
        .task(id: rev) {
            let core = self.core
            let uiChinese = TranslateLanguageHelper.uiChinese
            let uiTraditional = TranslateLanguageHelper.uiTraditional
            let fetched = await Self.loadOverview(core: core, uiChinese: uiChinese, uiTraditional: uiTraditional)
            guard !Task.isCancelled else { return }
            providers = fetched.providers
            prefs = fetched.prefs
        }
        .onReceive(NotificationCenter.default.publisher(for: .translateSettingsChanged)) { _ in rev &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: .webSearchChanged)) { _ in rev &+= 1 }
    }

    @concurrent nonisolated private static func loadOverview(
        core: YuyueCore,
        uiChinese: Bool,
        uiTraditional: Bool
    ) async -> (providers: [TranslateProviderConfig], prefs: TranslateLanguagePrefs) {
        let providers = (try? core.translateProviders()) ?? []
        let fallbackPrimary = uiChinese ? (uiTraditional ? "zh-Hant" : "zh-Hans") : "en"
        let fallbackSecondary = uiChinese ? "en" : (uiTraditional ? "zh-Hant" : "zh-Hans")
        let prefs = (try? core.translateLanguagePrefs(uiChinese: uiChinese, uiTraditional: uiTraditional))
            ?? TranslateLanguagePrefs(primaryTarget: fallbackPrimary, secondaryTarget: fallbackSecondary)
        return (providers, prefs)
    }

    private var translateGuide: some View {
        let enabled = providers.filter(\.enabled)
        let langs = translateSupportedLanguages()
        let primaryLabel = TranslateLanguageHelper.label(for: prefs.primaryTarget, in: langs)
        let secondaryLabel = TranslateLanguageHelper.label(for: prefs.secondaryTarget, in: langs)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("多引擎翻译").font(.yy(size: 12.5, weight: .semibold)).foregroundStyle(YYColor.t1)
                    Spacer(minLength: 8)
                    Text(String(localized: "已开启 \(enabled.count) 个"))
                        .font(.yy(size: 11).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                }
                PanelCard {
                    PanelRow {
                        Text("自动互译方向")
                    } trailing: {
                        Text("\(primaryLabel) ⇄ \(secondaryLabel)")
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                    }
                    PanelRow {
                        Text("划词并发引擎")
                    } trailing: {
                        HStack(spacing: 4) {
                            ForEach(enabled.prefix(5), id: \.id) { p in
                                TranslateBrandOrb(source: .provider(p.kind), size: 18)
                            }
                            if enabled.isEmpty {
                                Text("未开启")
                                    .font(.yy(size: 11.5))
                                    .foregroundStyle(YYColor.t3)
                            }
                        }
                    }
                }
                PanelHint(String(localized: "点击左侧任意引擎可在右侧编辑模型、接口地址或本机 API 密钥，也可拖拽行调整展示优先级。"))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)

            Rectangle().fill(YYColor.line).frame(height: 0.5)
        }
    }
}

/// 设置 · 工具: extensible Hub for cross-book reading tools (multi-engine translation, web search, and future modules).
struct ToolsSettings: View {
    let library: Library
    @State private var rev = 0
    @State private var enabledTranslateCount = 0
    @State private var enabledSearchCount = 0
    @State private var langPairText = ""
    @AppStorage(WebSearchPrefs.placementKey) private var searchPlacementRaw = WebSearchPrefs.Placement.off.rawValue
    private var focus: ToolsFocus { .shared }

    var body: some View {
        let _ = focus.tick
        let _ = rev
        Group {
            switch focus.module {
            case .translate:
                translateSubpage
            case .search:
                searchSubpage
            case .caption:
                captionSubpage
            case nil:
                hubList
            }
        }
        .task(id: rev) {
            let core = library.core
            let uiChinese = TranslateLanguageHelper.uiChinese
            let uiTraditional = TranslateLanguageHelper.uiTraditional
            let fetched = await Self.loadSummary(core: core, uiChinese: uiChinese, uiTraditional: uiTraditional)
            guard !Task.isCancelled else { return }
            enabledTranslateCount = fetched.enabledTranslate
            enabledSearchCount = fetched.enabledSearch
            let langs = translateSupportedLanguages()
            langPairText = "\(TranslateLanguageHelper.label(for: fetched.prefs.primaryTarget, in: langs)) ⇄ \(TranslateLanguageHelper.label(for: fetched.prefs.secondaryTarget, in: langs))"
        }
        .onReceive(NotificationCenter.default.publisher(for: .translateSettingsChanged)) { _ in rev &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: .webSearchChanged)) { _ in rev &+= 1 }
    }

    @concurrent nonisolated private static func loadSummary(
        core: YuyueCore,
        uiChinese: Bool,
        uiTraditional: Bool
    ) async -> (enabledTranslate: Int, enabledSearch: Int, prefs: TranslateLanguagePrefs) {
        let providers = (try? core.translateProviders()) ?? []
        let enabledTranslate = providers.filter(\.enabled).count
        let fallbackPrimary = uiChinese ? (uiTraditional ? "zh-Hant" : "zh-Hans") : "en"
        let fallbackSecondary = uiChinese ? "en" : (uiTraditional ? "zh-Hant" : "zh-Hans")
        let prefs = (try? core.translateLanguagePrefs(uiChinese: uiChinese, uiTraditional: uiTraditional))
            ?? TranslateLanguagePrefs(primaryTarget: fallbackPrimary, secondaryTarget: fallbackSecondary)
        let searchEngines = (try? core.webSearchEngines()) ?? []
        let enabledSearch = searchEngines.filter(\.enabled).count
        return (enabledTranslate, enabledSearch, prefs)
    }

    private var hubList: some View {
        let enabledTranslate = enabledTranslateCount
        let langPair = langPairText
        let enabledSearch = enabledSearchCount
        let searchOn = (WebSearchPrefs.Placement(rawValue: searchPlacementRaw) ?? .off) != .off

        return VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(String(localized: "查译与检索"))
            SettingsCard {
                toolHubRow(
                    symbol: "translate",
                    tint: Color(hex: "#FB7299"),
                    title: String(localized: "多引擎翻译"),
                    detail: String(localized: "微软、Google、bilibili 翻译与免费大模型并发互译"),
                    status: String(localized: "已开启 \(enabledTranslate) 个 · \(langPair)")
                ) {
                    withAnimation(YYMotion.standard) { focus.open(.translate) }
                }
                .settingsAnchor(.toolsTranslate)

                toolHubRow(
                    symbol: "magnifyingglass",
                    tint: Color(hex: "#4285F4"),
                    title: String(localized: "搜索引擎"),
                    detail: String(localized: "选词栏品牌圆点快捷搜索，中英文书通用"),
                    status: searchOn ? String(localized: "已开启 \(enabledSearch) 个") : nil,
                    toggle: Binding(
                        get: { searchOn },
                        set: { WebSearchPrefs.setEnabled($0) }
                    )
                ) {
                    withAnimation(YYMotion.standard) { focus.open(.search) }
                }
                .settingsAnchor(.toolsSearch)
            }
            SettingsHeading(String(localized: "桌面与悬浮"))
            SettingsCard {
                CaptionSettingsNavRow(macCardStyle: true) {
                    withAnimation(YYMotion.standard) { focus.open(.caption) }
                }
            }
            .settingsAnchor(.toolsCaption, card: true)
            SettingsNote(String(localized: "工具引擎列表与排序会跨设备同步；API 密钥仅保存在这台 Mac 上，不同步、不上传。"))
            Spacer(minLength: 0)
        }
    }

    private func toolHubRow(
        symbol: String,
        tint: Color,
        title: String,
        detail: String,
        status: String?,
        toggle: Binding<Bool>? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let leadContent = HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: symbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.yy(size: 13, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Text(detail)
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let status, !status.isEmpty {
                Text(status)
                    .font(.yy(size: 11).monospacedDigit())
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
        }
        .contentShape(.rect)

        return HStack(spacing: 12) {
            Button(action: action) {
                leadContent
            }
            .buttonStyle(.plain)

            if let toggle {
                YYMacSwitchControl(isOn: toggle, label: title, tint: YYTint.standard.fill)
            }

            Button(action: action) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
                    .frame(width: 12, height: 24, alignment: .trailing)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var translateSubpage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SquareBackButton(help: String(localized: "回到工具")) {
                    withAnimation(YYMotion.standard) { focus.close() }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("多引擎翻译")
                        .font(.yy(size: 15.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text("多引擎并发翻译、目标语言偏好与免费引擎")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("全部检查") {
                    let list = (try? library.core.translateProviders()) ?? []
                    focus.pingAll(list, core: library.core)
                }
                .font(.yy(size: 11.5, weight: .medium))
            }
            .padding(.trailing, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TranslateSettingsSection(core: library.core)
                        .settingsAnchor(.toolsTranslate, card: true)
                    SettingsNote(String(localized: "API 密钥仅保存在这台 Mac 上，不同步、不上传。"))
                }
                .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.trailing, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var searchSubpage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SquareBackButton(help: String(localized: "回到工具")) {
                    withAnimation(YYMotion.standard) { focus.close() }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("搜索引擎")
                        .font(.yy(size: 15.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text("选词栏品牌圆点快捷搜索，悬停可拖拽排序")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }
            .padding(.trailing, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    WebSearchSettingsSection(core: library.core)
                        .settingsAnchor(.toolsSearch, card: true)
                    SettingsNote(String(localized: "搜索引擎列表与顺序会跨设备同步；点击行可在右侧编辑。"))
                }
                .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.trailing, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var captionSubpage: some View {
        let engine = CaptionEngine.shared
        let _ = engine.stateRevision
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SquareBackButton(help: String(localized: "回到工具")) {
                    withAnimation(YYMotion.standard) { focus.close() }
                }
                CaptionPresentationTabs()
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Text(engine.settings.enabled ? String(localized: "已开启") : String(localized: "已关闭"))
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t2)
                    SettingsSwitch(isOn: Binding(
                        get: { engine.settings.enabled },
                        set: { on in engine.setEnabledFromUI(on) }
                    ))
                }
            }
            .padding(.trailing, 6)

            CaptionSettingsSections(isMac: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Right inspector column for 设置 · 外文: difficult-word gloss sample.
struct ForeignInspector: View {
    let paper: YYPaper

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("样张").font(.yy(size: 12.5, weight: .semibold)).foregroundStyle(YYColor.t1)
                    Spacer(minLength: 8)
                    Text(ForeignSample.summary).font(.yy(size: 11)).foregroundStyle(YYColor.t3).lineLimit(1)
                }
                ForeignSample(paper: paper)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)

            Rectangle().fill(YYColor.line).frame(height: 0.5)
        }
    }
}

/// 设置 · 外文: looking a word up, MDict dictionaries, difficult-word glosses, and vocabulary marks.
struct ForeignSettings: View {
    let library: Library
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ForeignPrefs.speakKey) private var speak = true
    @AppStorage(ForeignPrefs.voiceKey) private var voiceID = ""
    @AppStorage(ForeignPrefs.accentKey) private var accent = ForeignPrefs.Accent.british
    @AppStorage(ForeignPrefs.markKey) private var mark = true
    @AppStorage(ForeignPrefs.glossKey) private var gloss = true
    @AppStorage(ForeignPrefs.levelKey) private var level = 3
    @AppStorage(ForeignPrefs.glossVocabKey) private var glossVocab = false
    @AppStorage(ForeignPrefs.glossSizeKey) private var glossSizeRaw = ForeignPrefs.GlossSize.md.rawValue
    @AppStorage(ForeignPrefs.glossColorKey) private var glossColor = ""
    @State private var voicePreviewing = false
    @State private var voiceError: String?
    @State private var voiceTick = 0
    @State private var voicePickerOpen = false
    @State private var voicePickerHover = false

    private var glossSizeBinding: Binding<ForeignPrefs.GlossSize?> {
        Binding(
            get: { ForeignPrefs.glossPreset(for: glossSizeRaw) },
            set: { if let preset = $0 { glossSizeRaw = preset.rawValue } }
        )
    }

    private var voiceDetailText: String {
        let _ = voiceTick
        if let voiceError, !voiceError.isEmpty { return voiceError }
        let trimmed = voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ForeignWordVoice.followReadingDetail(for: accent.rawValue)
        }
        if trimmed == ForeignPrefs.systemVoiceSentinel {
            return String(localized: "始终使用本机系统语音朗读单词")
        }
        return String(localized: "查词与生词本发声使用此音色")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(String(localized: "查词"))
            SettingsCard {
                SettingsRow(String(localized: "系统词典"), detail: String(localized: "导入词典未命中时使用；启用项与顺序可在系统「词典」中设置")) {
                    Button("打开词典") { openDictionary() }
                        .lineLimit(1).fixedSize()
                }
                .settingsAnchor(.foreignSystemDict)
                SettingsRow(String(localized: "查词时自动发音")) { SettingsSwitch(isOn: $speak) }
                    .settingsAnchor(.foreignAutoSpeak)
                SettingsRow(String(localized: "查词发音音色"), detail: voiceDetailText, stackWhenNarrow: true) {
                    HStack(spacing: 6) {
                        Button {
                            if voicePreviewing {
                                ForeignWordVoice.stop()
                                voicePreviewing = false
                            } else {
                                voiceError = nil
                                voicePreviewing = true
                                ForeignWordVoice.speak("acknowledged", language: accent.rawValue, onFinished: {
                                    voicePreviewing = false
                                }, onError: { msg in
                                    voicePreviewing = false
                                    voiceError = msg
                                })
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: voicePreviewing ? "stop.fill" : "play.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(voicePreviewing ? String(localized: "停止") : String(localized: "试听"))
                                    .font(.yy(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(YYColor.t1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(YYColor.inset, in: .capsule)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.96))
                        .fixedSize()

                        Button {
                            if voicePreviewing {
                                ForeignWordVoice.stop()
                                voicePreviewing = false
                            }
                            voiceError = nil
                            voicePickerOpen = true
                        } label: {
                            HStack(spacing: 5) {
                                Text(ForeignWordVoice.displayTitle(for: voiceID))
                                    .font(.yy(size: 12, weight: .medium))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(YYColor.t3)
                            }
                            .frame(maxWidth: 190, alignment: .trailing)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(voicePickerHover ? YYColor.line.opacity(0.6) : YYColor.inset, in: .capsule)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.97))
                        .onHover { voicePickerHover = $0 }
                        .animation(YYMotion.quick, value: voicePickerHover)
                        .fixedSize()
                        .accessibilityIdentifier("yy.settings.foreignVoice")
                        .sheet(isPresented: $voicePickerOpen) {
                            VoicePickerSheet.foreignWordPicker(
                                voiceID: $voiceID,
                                accent: accent,
                                errorMessage: $voiceError,
                                onClose: { voicePickerOpen = false }
                            )
                            .presentationBackground(YYColor.bg)
                        }
                    }
                }
                .settingsAnchor(.foreignVoice)
                SettingsRow(String(localized: "英文发音"), detail: String(localized: "用于系统语音与免密钥在线语音的口音偏好"), stackWhenNarrow: true) {
                    YYSegments(items: [(ForeignPrefs.Accent.british, String(localized: "英音")), (.american, String(localized: "美音"))], selection: $accent, small: true)
                        .frame(width: 120)
                }
                .settingsAnchor(.foreignAccent)
            }
            SettingsHeading(String(localized: "MDict 词典"))
            MDictList(core: library.core)
                .settingsAnchor(.foreignMDict, card: true)
            SettingsHeading(String(localized: "难词注释"))
            SettingsCard {
                SettingsRow(String(localized: "难词行间释义"), detail: String(localized: "阅读英文书时，在较难词汇上方标注简短中文词义")) {
                    SettingsSwitch(isOn: $gloss)
                }
                .settingsAnchor(.foreignGloss)
                SettingsRow(String(localized: "词汇难度"), detail: String(localized: "等级越高，仅标注更生僻的词"), stackWhenNarrow: true) {
                    YYSegments(items: ForeignPrefs.levels.map { (Int($0.level), $0.name) }, selection: $level, small: true)
                        .frame(minWidth: 230, idealWidth: 250, maxWidth: 260)
                }
                .disabled(!gloss || glossVocab)
                .settingsAnchor(.foreignLevel)
                SettingsRow(String(localized: "仅标注生词本中的词")) { SettingsSwitch(isOn: $glossVocab) }
                    .disabled(!gloss)
                    .settingsAnchor(.foreignGlossVocabOnly)
                VStack(alignment: .leading, spacing: 8) {
                    let glossPct = ForeignPrefs.glossPercent(for: glossSizeRaw)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("注释大小").font(.yy(size: 13)).foregroundStyle(YYColor.t1)
                            Text("调整单词上方释义文字的大小，跟随正文比例缩放")
                                .font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: 8)
                        if glossPct != ForeignPrefs.defaultGlossPercent {
                            Button("恢复标准") {
                                glossSizeRaw = ForeignPrefs.GlossSize.md.rawValue
                            }
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(YYTint.standard.accent)
                            .buttonStyle(.plain)
                        }
                        Text(ForeignPrefs.glossSizeLabel(for: glossSizeRaw))
                            .font(.yy(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t2)
                    }
                    YYSegments(items: ForeignPrefs.GlossSize.allCases.map { (Optional($0), $0.title) }, selection: glossSizeBinding, small: true)
                    GlossScaleSlider(rawValue: $glossSizeRaw, enabled: gloss)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .disabled(!gloss)
                .opacity(gloss ? 1 : 0.45)
                .settingsAnchor(.foreignGlossSize)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("注释颜色").font(.yy(size: 13)).foregroundStyle(YYColor.t1)
                            Text("自定义单词上方注释文字颜色，深色纸张自动适配亮度")
                                .font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: 8)
                        Text(YYHexColor.swatchLabel(for: glossColor.isEmpty ? nil : glossColor, palette: colorPalette()))
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                    }
                    ColorSwatchStrip(
                        selectedSpec: glossColor.isEmpty ? nil : glossColor,
                        allowAuto: true,
                        dark: scheme == .dark
                    ) { picked in
                        glossColor = picked ?? ""
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .disabled(!gloss)
                .opacity(gloss ? 1 : 0.45)
                .settingsAnchor(.foreignGlossColor)
            }
            .onChange(of: "\(gloss)\(level)\(glossVocab)\(glossSizeRaw)\(glossColor)") { NotificationCenter.default.post(name: .vocabChanged, object: nil) }
            SettingsHeading(String(localized: "生词"))
            SettingsCard {
                SettingsRow(String(localized: "在书中标记生词"), detail: String(localized: "「在学」生词在所有书中以虚线标出，标为「已掌握」后不再标记")) {
                    SettingsSwitch(isOn: $mark)
                }
                .settingsAnchor(.foreignMarkVocab)
            }
            .onChange(of: mark) { NotificationCenter.default.post(name: .vocabChanged, object: nil) }
            Spacer(minLength: 0)
        }
        .onReceive(NotificationCenter.default.publisher(for: Player.voicePreferenceChanged)) { _ in voiceTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: MiliModel.ready)) { _ in voiceTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: PokkaModel.ready)) { _ in voiceTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: NeuTtsModel.ready)) { _ in voiceTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: KokoroModel.ready)) { _ in voiceTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: LiveVoiceModel.ready)) { _ in voiceTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: ClonedVoices.changed)) { _ in voiceTick &+= 1 }
        .onDisappear {
            if voicePreviewing {
                ForeignWordVoice.stop()
                voicePreviewing = false
            }
        }
    }

    private func openDictionary() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Dictionary") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}

/// 导入 MDict 词典: the ones imported, looked up first and in this order; 导入 reads a `.mdx`
/// once into the library (a big one takes a minute).
private struct MDictList: View {
    @State private var confirming: YYConfirm?
    let core: YuyueCore
    @State private var list: [DictionaryInfo] = []
    @State private var picking = false
    @State private var importing: String?
    @State private var failed: String?
    @AppStorage(ForeignPrefs.expandDefinitionKey) private var expandDefinition = true

    var body: some View {
        SettingsCard {
            ForEach(list, id: \.id) { d in
                SettingsRow(d.title, detail: String(localized: "\(d.entries) 个词条").replacingOccurrences(of: String(d.entries), with: d.entries.formatted())) {
                    SettingsSwitch(isOn: Binding(get: { d.enabled }, set: { on in
                        try? core.setDictionary(id: d.id, enabled: on)
                        reload()
                    }))
                }
                .monospacedDigit()
                .contextMenu {
                    if list.count > 1 {
                        Button("上移") { move(d, by: -1) }.disabled(list.first?.id == d.id)
                        Button("下移") { move(d, by: 1) }.disabled(list.last?.id == d.id)
                        Divider()
                    }
                    Button("移除…", role: .destructive) {
                        confirming = YYConfirm(title: String(localized: "移除“\(d.title)”？"), message: String(localized: "词典文件将从语阅中移除，需要时可重新导入。"), button: String(localized: "移除")) { try? core.removeDictionary(id: d.id); reload() }
                    }
                }
            }
            SettingsRow(importing.map { String(localized: "正在导入 \($0)…") } ?? String(localized: "导入词典（.mdx / .css）"),
                        detail: failed ?? String(localized: "按列表顺序优先查词，右键可调整先后或移除")) {
                if importing != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Button { picking = true } label: { YYOpenLabel(String(localized: "选择文件")) }
                        .lineLimit(1).fixedSize()
                }
            }
            SettingsRow(String(localized: "点词时展开完整释义"), detail: String(localized: "查词命中导入词典时直接显示完整词条")) {
                SettingsSwitch(isOn: $expandDefinition)
            }
        }
        .onAppear(perform: reload)
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "mdx") ?? .data, UTType(filenameExtension: "css") ?? .text], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await add(urls) }
        }
        .yyConfirm($confirming)
    }

    private func reload() { list = (try? core.dictionaries()) ?? [] }

    /// 往上挪 / 往下挪 — a word is looked up in this order.
    private func move(_ d: DictionaryInfo, by step: Int) {
        var ids = list.map(\.id)
        guard let i = ids.firstIndex(of: d.id), ids.indices.contains(i + step) else { return }
        ids.swapAt(i, i + step)
        try? core.orderDictionaries(ids: ids)
        withAnimation(YYMotion.layout) { reload() }
    }


    private func add(_ urls: [URL]) async {
        failed = nil
        let styles = urls.filter { $0.pathExtension.lowercased() == "css" }
        let dictionaries = urls.filter { $0.pathExtension.lowercased() == "mdx" }
        for url in dictionaries {
            importing = url.deletingPathExtension().lastPathComponent
            let scoped = url.startAccessingSecurityScopedResource()
            let name = url.deletingPathExtension().lastPathComponent
            let css = styles.first { $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
                ?? (dictionaries.count == 1 && styles.count == 1 ? styles.first : nil)
            let cssScoped = css?.startAccessingSecurityScopedResource() == true
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                if cssScoped { css?.stopAccessingSecurityScopedResource() }
            }
            do {
                try await Self.importDictionary(core, path: url.path(percentEncoded: false), cssPath: css?.path(percentEncoded: false))
            } catch {
                failed = Library.message(for: error)
            }
            reload()
        }
        importing = nil
    }

    @concurrent nonisolated private static func importDictionary(_ core: YuyueCore, path: String, cssPath: String?) async throws {
        _ = try core.importDictionaryWithCss(path: path, cssPath: cssPath)
    }
}
#endif
