#if os(iOS)
import SwiftUI

/// 点词 on the phone: a card along the bottom with the word, its sound and short meaning, the
/// phrase it was met in, where the meaning came from, 完整释义 and 加入生词本. A tap on the
/// page puts it away (ReaderModel.closeLookup).
struct PhoneWordCard: View {
    let model: any WordCardHost
    let lookup: WordLookup
    let readerHeight: CGFloat
    @AppStorage(ForeignPrefs.definitionTallKey) private var definitionTall = false

    @State private var dismissY: CGFloat = 0

    var body: some View {
        let head = Text(lookup.definition?.headword ?? lookup.word)
            .font(.custom("Georgia", fixedSize: YYUI.s(20) * TextScale.shared.factor).weight(.bold))
            .foregroundStyle(YYColor.t1)
        let pron = lookup.definition?.phonetic.map {
            Text("  " + $0).font(YYUI.font(11)).foregroundStyle(YYColor.t2)
        } ?? Text("")
        // Pull-down to dismiss stays on the heading and the buttons, not on 完整释义:
        // a parent DragGesture was taking the finger after a few points and leaving
        // the entry almost unmoved.
        let dismissDrag = PhoneCardDismiss.gesture(dragY: $dismissY, dismiss: { model.closeLookup() })
        VStack(alignment: .leading, spacing: YYUI.s(6)) {
            if model.fullDefinitionShown, lookup.html != nil {
                Button {
                    withAnimation(YYMotion.layout) { definitionTall.toggle() }
                } label: {
                    Capsule()
                        .fill(YYColor.t3.opacity(0.32))
                        .frame(width: 36, height: 4)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, YYUI.s(4))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 16).onEnded { value in
                        if value.translation.height < -24, !definitionTall {
                            withAnimation(YYMotion.layout) { definitionTall = true }
                        } else if value.translation.height > 24, definitionTall {
                            withAnimation(YYMotion.layout) { definitionTall = false }
                        }
                    }
                )
                .accessibilityLabel(definitionTall ? Text("恢复适中高度") : Text("展开更高释义"))
            }
            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                HStack(alignment: .top, spacing: YYUI.s(8)) {
                    (head + pron)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, YYUI.s(2))
                    Spacer(minLength: YYUI.s(8))
                    if ShadowingFeature.enabled {
                        Button {
                            let info = ShadowingWordInfo(
                                phonetic: lookup.definition?.phonetic,
                                meaning: lookup.definition?.line ?? lookup.definition?.meaning ?? lookup.gloss
                            )
                            let word = lookup.definition?.headword ?? lookup.word
                            let ctx = lookup.context
                            let sec = lookup.section
                            let lang = lookup.lang
                            model.closeLookup()
                            model.openSelectionShadowing(word, contextSentence: ctx, initialWordInfo: info, forceWord: true, section: sec, language: lang)
                        } label: {
                            Image(systemName: "waveform.and.mic").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                                .frame(width: YYUI.s(32), height: YYUI.s(32))
                                .background(YYColor.inset, in: .circle)
                                .contentShape(Circle().inset(by: -6))
                        }
                        .buttonStyle(YYPressStyle(scale: 0.92))
                        .accessibilityLabel(Text("跟读这个词"))
                    }
                    Button { model.say(lookup.word, language: lookup.lang) } label: {
                        Image(systemName: "headphones").font(YYUI.font(12, .medium)).foregroundStyle(YYColor.t1)
                            .frame(width: YYUI.s(32), height: YYUI.s(32))
                            .background(YYColor.inset, in: .circle)
                            .contentShape(Circle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(Text("再读一遍"))
                    Button { model.closeLookup() } label: {
                        Image(systemName: "xmark").font(YYUI.font(11, .semibold)).foregroundStyle(YYColor.t2)
                            .frame(width: YYUI.s(32), height: YYUI.s(32))
                            .background(YYColor.inset, in: .circle)
                            .contentShape(Circle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(Text("关闭"))
                }
                if !model.fullDefinitionShown {
                    meaning
                    if let gloss = lookup.readingGloss, lookup.definition != nil {
                        Text("难词注释").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                        glossText(gloss)
                    }
                }
            }
            .contentShape(.rect)
            .gesture(dismissDrag)
            if model.fullDefinitionShown, let html = lookup.html {
                DictEntryView(html: html, maxHeight: ForeignPrefs.definitionHeight(tall: definitionTall, in: readerHeight, isPhone: true))
                    .id(lookup.id)
                    .transition(.opacity)
            }
            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.top, YYUI.s(4))
                HStack(spacing: YYUI.s(8)) {
                    Text(source).font(YYUI.font(10).monospacedDigit()).foregroundStyle(YYColor.t3).lineLimit(1)
                    Spacer(minLength: YYUI.s(4))
                    if lookup.html != nil {
                        Button(model.fullDefinitionShown ? String(localized: "收起释义") : String(localized: "完整释义")) {
                            withAnimation(YYMotion.layout) { model.fullDefinitionShown.toggle() }
                        }
                        .buttonStyle(YYButtonStyle(kind: .soft, size: .small))
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                    }
                    Button { model.keep(!lookup.kept) } label: {
                        Label(lookup.kept ? String(localized: "在生词本里") : String(localized: "加入生词本"), systemImage: lookup.kept ? "checkmark" : "plus")
                    }
                    .buttonStyle(YYButtonStyle(kind: lookup.kept ? .soft : .main, size: .small))
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                }
            }
            .contentShape(.rect)
            .gesture(dismissDrag)
        }
        .padding(YYUI.s(16))
        .offset(y: PhoneCardDismiss.offset(dismissY))
        .yyFloatCard(.rect(cornerRadius: YYUI.s(18)),
                     shadow: [YYShadowLayer(x: 0, y: 8, blur: 36, spread: 0, color: YYRGBA(0, 0, 0, 0.16))])
        .onChange(of: lookup.id) { dismissY = 0 }
    }

    @ViewBuilder private var meaning: some View {
        if let d = lookup.definition {
            (Text(d.partOfSpeech.map { $0 + " " } ?? "").font(.custom("Georgia", fixedSize: YYUI.s(13) * TextScale.shared.factor)).italic().foregroundStyle(YYColor.t3)
                + Text(d.meaning).font(YYUI.font(13)).foregroundStyle(YYColor.t1))
                .fixedSize(horizontal: false, vertical: true)
        } else if let gloss = lookup.readingGloss ?? lookup.gloss {
            glossText(gloss)
        } else {
            Text("未查到释义，可在「我的 › 外文」中导入 MDict 词典。")
                .font(YYUI.font(12)).foregroundStyle(YYColor.t2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func glossText(_ gloss: String) -> some View {
        Text(gloss).font(YYUI.font(13)).foregroundStyle(YYColor.t1)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var source: String {
        let from = lookup.dictionary ?? (
            lookup.definition == nil && lookup.readingGloss != nil ? String(localized: "难词注释")
            : lookup.gloss != nil ? String(localized: "系统翻译") : String(localized: "词典")
        )
        guard let n = lookup.count, n > 0 else { return from }
        return n == 1
            ? String(localized: "\(from) · 本书只出现这一次")
            : String(localized: "\(from) · 本书出现 \(n) 次").replacingOccurrences(of: String(n), with: n.formatted())
    }
}

/// 双击一句 on the phone: the sentence and its translation, along the bottom.
struct PhoneSentenceCard: View {
    let model: any WordCardHost
    let item: SentenceTranslation

    var body: some View {
        VStack(alignment: .leading, spacing: YYUI.s(8)) {
            HStack(alignment: .top, spacing: YYUI.s(8)) {
                Text(item.text)
                    .font(.custom("Georgia", fixedSize: YYUI.s(13) * TextScale.shared.factor)).foregroundStyle(YYColor.t2)
                    .lineSpacing(3).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { model.sentenceTranslation = nil } label: {
                    Image(systemName: "xmark").font(YYUI.font(11, .semibold)).foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(30), height: YYUI.s(30))
                        .background(YYColor.inset, in: .circle)
                        .contentShape(Circle().inset(by: -6))
                }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel(Text("关闭"))
            }
            if let t = item.translated {
                Text(t).font(YYUI.font(14)).foregroundStyle(YYColor.t1).lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let failed = item.failed {
                Label(failed, systemImage: "exclamationmark.circle")
                    .font(YYUI.font(12)).foregroundStyle(YYColor.danger)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在翻译…").font(YYUI.font(12)).foregroundStyle(YYColor.t3)
                }
            }
            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.top, 2)
            HStack {
                Text(item.engineName ?? String(localized: "多引擎翻译")).font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
                Spacer()
                if let t = item.translated {
                    Button {
                        UIPasteboard.general.string = t
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 30, height: 28)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "复制译文"))
                }
            }
        }
        .padding(YYUI.s(16))
        .yyFloatCard(.rect(cornerRadius: YYUI.s(18)),
                     shadow: [YYShadowLayer(x: 0, y: 8, blur: 36, spread: 0, color: YYRGBA(0, 0, 0, 0.16))])
    }
}

/// Pull down to put a card away. Used on the sentence card as a whole, and on the
/// word card everywhere except 完整释义.
enum PhoneCardDismiss {
    static func offset(_ dragY: CGFloat) -> CGFloat {
        YYMotion.reduce ? 0 : (dragY >= 0 ? dragY : dragY * 0.18)
    }

    static func gesture(dragY: Binding<CGFloat>, dismiss: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !YYMotion.reduce else { return }
                dragY.wrappedValue = value.translation.height
            }
            .onEnded { value in
                if value.translation.height > 64 || value.predictedEndTranslation.height > 140 {
                    withAnimation(YYMotion.exit) { dismiss() }
                } else if !YYMotion.reduce {
                    withAnimation(YYMotion.standard) { dragY.wrappedValue = 0 }
                }
            }
    }
}

struct SwipeDownDismiss: ViewModifier {
    let resetKey: String
    let dismiss: () -> Void
    @State private var dragY: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(y: PhoneCardDismiss.offset(dragY))
            .onChange(of: resetKey) { dragY = 0 }
            .gesture(PhoneCardDismiss.gesture(dragY: $dragY, dismiss: dismiss))
    }
}
#endif

#if os(iOS)
import UniformTypeIdentifiers
import YuyueCore

/// 我的 › 外文阅读 › MDict 词典: the ones imported, on or off, 导入 from Files.
struct PhoneMDictList: View {
    @State private var confirming: YYConfirm?
    let core: YuyueCore
    @State private var list: [DictionaryInfo] = []
    @State private var picking = false
    @State private var importing: String?
    @State private var failed: String?
    @AppStorage(ForeignPrefs.expandDefinitionKey) private var expandDefinition = true
    private let tint = YYTint.standard

    var body: some View {
        YYGroup {
            ForEach(list, id: \.id) { d in
                YYRow(title: d.title) {
                    Text(String(localized: "\(d.entries) 个词条").replacingOccurrences(of: String(d.entries), with: d.entries.formatted()))
                        .font(YYUI.font(10).monospacedDigit()).foregroundStyle(YYColor.t3)
                    YYSwitch(isOn: Binding(get: { d.enabled }, set: { on in
                        try? core.setDictionary(id: d.id, enabled: on)
                        reload()
                    }), label: d.title)
                    Menu {
                        if list.count > 1 {
                            Button("上移", systemImage: "arrow.up") { move(d, by: -1) }.disabled(list.first?.id == d.id)
                            Button("下移", systemImage: "arrow.down") { move(d, by: 1) }.disabled(list.last?.id == d.id)
                        }
                        Button("移除…", systemImage: "trash", role: .destructive) {
                            confirming = YYConfirm(title: String(localized: "移除“\(d.title)”？"), message: String(localized: "词典文件将从语阅中移除，需要时可重新导入。"), button: String(localized: "移除")) {
                                try? core.removeDictionary(id: d.id)
                                reload()
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(YYUI.font(14))
                            .foregroundStyle(YYColor.t3)
                            .frame(width: 32, height: 38)
                            .contentShape(Rectangle().inset(by: -4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "管理“\(d.title)”"))
                }
                .contextMenu {
                    if list.count > 1 {
                        Button("上移", systemImage: "arrow.up") { move(d, by: -1) }.disabled(list.first?.id == d.id)
                        Button("下移", systemImage: "arrow.down") { move(d, by: 1) }.disabled(list.last?.id == d.id)
                    }
                    Button("移除…", systemImage: "trash", role: .destructive) { confirming = YYConfirm(title: String(localized: "移除“\(d.title)”？"), message: String(localized: "词典文件将从语阅中移除，需要时可重新导入。"), button: String(localized: "移除")) { try? core.removeDictionary(id: d.id); reload() } }
                }
            }
            Button { picking = true } label: {
                HStack(spacing: YYUI.s(6)) {
                    if importing != nil { ProgressView() } else { Image(systemName: "plus").font(YYUI.font(10.5, .semibold)) }
                    Text(importing.map { String(localized: "正在导入 \($0)…") } ?? String(localized: "导入词典（.mdx / .css）"))
                        .font(YYUI.font(11.5, .semibold))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(tint.accent)
                .padding(.vertical, YYUI.s(9))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(importing != nil)
            if let failed {
                Text(failed).font(YYUI.font(10.5)).foregroundStyle(YYColor.danger).padding(.vertical, YYUI.s(6))
            }
            YYRow(title: String(localized: "点词时展开完整释义")) {
                YYSwitch(isOn: $expandDefinition, label: String(localized: "点词时展开完整释义"))
            }
        }
        .onAppear(perform: reload)
        .yyFilePicker(
            isPresented: $picking,
            contentTypes: [UTType(filenameExtension: "mdx") ?? .data, UTType(filenameExtension: "css") ?? .text],
            allowsMultipleSelection: true,
            onPick: { urls in
                Task { await add(urls) }
            },
            onFailure: { error in
                failed = Library.message(for: error)
            }
        )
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
        let core = core
        defer {
            for url in urls { Library.removeInboxCopy(url) }
        }
        let styles = urls.filter { $0.pathExtension.lowercased() == "css" }
        let dictionaries = urls.filter { $0.pathExtension.lowercased() == "mdx" }
        for url in dictionaries {
            guard !Task.isCancelled else { break }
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
