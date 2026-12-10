#if os(macOS)
import AppKit
import SwiftUI
import Translation
import UniformTypeIdentifiers
import YuyueCore

/// Which search engine or translation provider the right inspector column of 设置 · 外文 shows.
@MainActor @Observable
final class ForeignFocus {
    enum Target: Equatable, Hashable {
        case search(String)
        case translate(String)
    }

    static let shared = ForeignFocus()
    var selected: Target?
    var tick = 0
    var pingStates: [String: TranslatePingState] = [:]

    func ping(_ provider: TranslateProviderConfig) {
        let id = provider.id
        pingStates[id] = .busy
        let creds = TranslatePrefs.credentials(for: id)
        Task {
            let res = await TranslateHttpClient.shared.execute(
                provider: provider,
                credentials: creds,
                texts: ["Hello world"],
                sourceLang: "en",
                targetLang: "zh-Hans"
            )
            if res.ok, !res.translations.isEmpty {
                pingStates[id] = .ok(res.latencyMs)
            } else {
                pingStates[id] = .failed(res.errorMessage ?? String(localized: "连接失败"))
            }
        }
    }

    func pingAll(_ providers: [TranslateProviderConfig]) {
        for provider in providers {
            ping(provider)
        }
    }

    func flash(_ title: String, _ to: String = "") {
        SettingsLog.shared.flash = .init(date: .now, title: title, to: to, from: "")
    }
}

/// Right inspector column for 设置 · 外文: shows the clicked engine's `PanelCard` editor (with
/// `‹ 样张` to jump back), or the default difficult-word sample + selection-bar preview.
struct ForeignInspector: View {
    let core: YuyueCore
    let paper: YYPaper
    private var focus: ForeignFocus { .shared }

    var body: some View {
        let _ = focus.tick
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
                defaultSample
            }
        }
        .transition(.opacity.combined(with: .offset(y: 3)))
    }

    private var defaultSample: some View {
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

            ForeignSelectionPreviewSection(core: core)
        }
    }
}

/// 设置 · 外文: looking a word up, difficult-word glosses, custom search engines, and multi-engine translation.
struct ForeignSettings: View {
    let library: Library
    @AppStorage(ForeignPrefs.speakKey) private var speak = true
    @AppStorage(ForeignPrefs.accentKey) private var accent = ForeignPrefs.Accent.british
    @AppStorage(ForeignPrefs.markKey) private var mark = true
    @AppStorage(ForeignPrefs.glossKey) private var gloss = true
    @AppStorage(ForeignPrefs.levelKey) private var level = 3
    @AppStorage(ForeignPrefs.glossVocabKey) private var glossVocab = false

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
                SettingsRow(String(localized: "英文发音"), stackWhenNarrow: true) {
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
            }
            .onChange(of: "\(gloss)\(level)\(glossVocab)") { NotificationCenter.default.post(name: .vocabChanged, object: nil) }
            SettingsHeading(String(localized: "生词"))
            SettingsCard {
                SettingsRow(String(localized: "在书中标记生词"), detail: String(localized: "「在学」生词在所有书中以虚线标出，标为「已掌握」后不再标记")) {
                    SettingsSwitch(isOn: $mark)
                }
                .settingsAnchor(.foreignMarkVocab)
            }
            .onChange(of: mark) { NotificationCenter.default.post(name: .vocabChanged, object: nil) }
            SettingsHeading(String(localized: "搜索引擎查词"), note: String(localized: "悬停可拖拽排序"))
            WebSearchSettingsSection(core: library.core, isPhone: false)
                .settingsAnchor(.foreignWebSearch, card: true)
            SettingsNote(String(localized: "搜索引擎列表与顺序会跨设备同步；点击行可在右侧编辑。"))
            HStack(alignment: .firstTextBaseline) {
                Text("多引擎翻译")
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(YYColor.t2)
                Spacer(minLength: 8)
                Button("全部检查") {
                    let list = (try? library.core.translateProviders()) ?? []
                    ForeignFocus.shared.pingAll(list)
                }
                .font(.yy(size: 11.5, weight: .medium))
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.top, 6)
            .padding(.bottom, -6)
            TranslateSettingsSection(core: library.core, isPhone: false)
                .settingsAnchor(.foreignAITranslate, card: true)
            SettingsNote(String(localized: "API 密钥仅保存在这台 Mac 上，不同步、不上传。"))
            Spacer(minLength: 0)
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
                    Button("选择文件…") { picking = true }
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
