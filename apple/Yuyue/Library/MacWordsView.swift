#if os(macOS)
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import YuyueCore

/// 生词本 in the shelf window: the words kept while reading books in other
/// languages, by the day they were kept or by book. Each has its sound, the short meaning, the
/// sentence it was met in and where, and how often it turns up across the library. 掌握了 stops
/// it being marked in books; 导出 makes Anki cards or a CSV.
struct MacWordsView: View {
    @Environment(\.shelfHeaderInset) private var headerInset
    let library: Library
    @Environment(\.openWindow) private var openWindow
    @AppStorage("words.byBook") private var byBook = false
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var words: [VocabWord] = []
    @State private var counts: [String: WordCount] = [:]
    @State private var chapters: [String: BookDetail] = [:]
    @State private var showKnown = false
    @State private var export: ExportFile?
    @State private var voice = WordVoice()
    @Namespace private var filterChosen
    private var tint: YYTint { YYTint.resolve(tintID) }

    private var learning: [VocabWord] { words.filter { !$0.known } }
    private var known: [VocabWord] { words.filter(\.known) }
    private var shown: [VocabWord] { showKnown ? known : learning }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 64 high, 4 of it above, the title in the middle; the list 22 in, 28 on the right.
            header
                .frame(height: 60)
                .padding(.top, 4)
                .padding(.leading, 22)
                .padding(.trailing, 28)
            if words.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        chips.padding(.bottom, 4)
                        if shown.isEmpty {
                            Text(showKnown ? String(localized: "暂无已掌握的词。将在学的词标为「已掌握」后移至此处") : String(localized: "已全部掌握。新查的词加入生词本后会显示在这里"))
                                .font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                                .frame(maxWidth: .infinity).padding(.top, 60)
                        }
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(groups, id: \.id) { group in
                                HStack(alignment: .top, spacing: ShelfNotesLayout.columnSpacing) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(group.title).font(.yy(size: 13, weight: .bold)).foregroundStyle(YYColor.t1)
                                            .lineLimit(3)
                                        if let sub = group.subtitle {
                                            Text(sub).font(.yy(size: 10.5)).monospacedDigit().foregroundStyle(YYColor.t3)
                                        }
                                        Text("\(group.words.count) 个").font(.yy(size: 10.5)).monospacedDigit().foregroundStyle(YYColor.t3)
                                    }
                                    .frame(width: ShelfNotesLayout.sideWidth, alignment: .leading)
                                    .padding(.top, ShelfNotesLayout.sideTopPadding)
                                    NoteCard {
                                        ForEach(group.words, id: \.word) { row($0) }
                                    }
                                    // A word taken out closes up.
                                    .animation(YYMotion.layout, value: group.words.map(\.word))
                                }
                            }
                        }
                        .animation(YYMotion.layout, value: groups.map(\.id))
                    }
                    .padding(.leading, 22)
                    .padding(.trailing, 28)
                    .padding(.top, 2)
                    .padding(.bottom, 28)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(.container, edges: .top)
        .background(YYColor.bg)
        .yyHideWindowToolbarChrome()
        .task(id: library.books.map(\.id)) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .vocabChanged)) { _ in Task { await load() } }
        .fileExporter(isPresented: Binding { export != nil } set: { if !$0 { export = nil } },
                      document: export, contentType: export?.type ?? .plainText, defaultFilename: export?.name) { result in
            if case .success = result { library.note(icon: "square.and.arrow.up", String(localized: "导出成功"), export?.done ?? "") }
            export = nil
        }
    }

    private func load() async {
        let core = library.core
        let knownBooks = Set(chapters.keys)
        let fetched = await Self.fetchWordsAndChapters(core, existingBooks: knownBooks)
        guard !Task.isCancelled else { return }
        words = fetched.words
        for (id, detail) in fetched.newChapters {
            chapters[id] = detail
        }
        // Counting reads every book's sentences: off the main thread.
        let list = words.map(\.word)
        let found = await Self.wordCounts(core, words: list)
        guard !Task.isCancelled else { return }
        counts = Dictionary(found.map { ($0.word.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugExportWords") {
            let dir = FileManager.default.temporaryDirectory
            try? Vocab.anki(words, title: source).write(to: dir.appending(path: "words-anki.txt"), atomically: true, encoding: .utf8)
            try? Vocab.csv(words, title: source).write(to: dir.appending(path: "words.csv"), atomically: true, encoding: .utf8)
        }
        #endif
    }

    @concurrent nonisolated private static func fetchWordsAndChapters(
        _ core: YuyueCore,
        existingBooks: Set<String>
    ) async -> (words: [VocabWord], newChapters: [String: BookDetail]) {
        let words = (try? core.words()) ?? []
        var newChapters: [String: BookDetail] = [:]
        for book in Set(words.map(\.book)) where !existingBooks.contains(book) {
            if Task.isCancelled { break }
            if let detail = try? core.book(id: book) {
                newChapters[book] = detail
            }
        }
        return (words, newChapters)
    }

    @concurrent nonisolated private static func wordCounts(_ core: YuyueCore, words: [String]) async -> [WordCount] {
        (try? core.wordCounts(words: words)) ?? []
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("生词本").font(.yy(size: 22, weight: .bold)).foregroundStyle(YYColor.t1)
                    .padding(.leading, headerInset)
                if !words.isEmpty {
                    Text("在学 \(learning.count) · 已掌握 \(known.count)")
                        .font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t2)
                }
            }
            Spacer()
            Segments(items: [(false, String(localized: "按时间")), (true, String(localized: "按书"))], selection: $byBook, small: true) { Text($1) }
                .frame(minWidth: 156)
                .fixedSize()
            YYPaperDropdown(
                entries: [
                    .option(id: "anki", title: String(localized: "Anki 卡片…"), detail: ".apkg") {
                        export = .anki(shown, title: source)
                    },
                    .option(id: "csv", title: String(localized: "CSV 表格…"), detail: String(localized: "电子表格")) {
                        export = .csv(shown, title: source)
                    },
                ],
                align: .trailing,
                minWidth: 168
            ) {
                ShelfMenuPill(title: "导出", systemImage: "square.and.arrow.up")
            }
            .fixedSize()
            .disabled(shown.isEmpty)
            .help(showKnown ? String(localized: "导出已掌握的词") : String(localized: "导出在学的词"))
        }
    }

    private var chips: some View {
        HStack(spacing: 6) {
            ShelfFilterChip(
                title: String(localized: "在学"),
                count: learning.count,
                selected: !showKnown,
                namespace: filterChosen,
                namespaceID: "wordsFilterChosen"
            ) {
                withAnimation(EInk.on || YYMotion.reduce ? nil : YYMotion.standard) {
                    showKnown = false
                }
            }
            ShelfFilterChip(
                title: String(localized: "已掌握"),
                count: known.count,
                selected: showKnown,
                namespace: filterChosen,
                namespaceID: "wordsFilterChosen"
            ) {
                withAnimation(EInk.on || YYMotion.reduce ? nil : YYMotion.standard) {
                    showKnown = true
                }
            }
        }
    }

    // MARK: Groups

    private struct WordGroup {
        let id: String
        let title: String
        let subtitle: String?
        var words: [VocabWord]
    }

    /// By the day they were kept, newest first; or by book, the book with the newest word first.
    private var groups: [WordGroup] {
        var out: [WordGroup] = []
        if byBook {
            for w in shown {
                if let i = out.firstIndex(where: { $0.id == w.book }) {
                    out[i].words.append(w)
                } else {
                    out.append(WordGroup(id: w.book, title: title(of: w.book), subtitle: nil, words: [w]))
                }
            }
        } else {
            let cal = Calendar.current
            for w in shown {
                let day = cal.startOfDay(for: Notes.date(w.at))
                let id = day.ISO8601Format()
                if out.last?.id == id {
                    out[out.count - 1].words.append(w)
                } else {
                    out.append(WordGroup(id: id, title: Notes.dayName(day), subtitle: Notes.monthDay(day), words: [w]))
                }
            }
        }
        return out
    }

    private func title(of book: String) -> String {
        library.books.first { $0.id == book }?.title ?? chapters[book]?.summary.title ?? String(localized: "已删除的书")
    }

    /// Pride and Prejudice · Chapter I.
    private func source(_ w: VocabWord) -> String {
        let title = title(of: w.book)
        guard let chapter = chapters[w.book]?.chapterTitle(for: w.section), chapter != title else { return title }
        return "\(title) · \(chapter)"
    }

    // MARK: One word

    private func row(_ w: VocabWord) -> some View {
        let meaning = Vocab.split(meaning: w.meaning)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(w.word).font(.custom("Georgia", size: 19).weight(.bold)).foregroundStyle(YYColor.t1)
                    if let p = w.phonetic {
                        Text(p).font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                    }
                }
                Spacer(minLength: 8)
                let speaking = voice.word == w.word
                Button { say(w) } label: {
                    let activeBg = Color.yyDynamic(
                        light: YYRGBA(42, 43, 46, 0.12),
                        dark: YYRGBA(255, 255, 255, 0.14)
                    )
                    Image(systemName: "speaker.wave.2").font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: speaking)
                        .frame(width: 28, height: 28)
                        .background(speaking ? activeBg : YYColor.inset, in: .circle)
                        .animation(YYMotion.quick, value: speaking)
                }
                .buttonStyle(.plain)
                .help("读一遍")
            }
            if let meaning {
                (Text(meaning.pos.map { $0 + " " } ?? "").font(.custom("Georgia", size: 13)).italic().foregroundStyle(YYColor.t3)
                    + Text(meaning.text).font(.yy(size: 13)).foregroundStyle(YYColor.t1))
                    .padding(.top, 4)
            }
            if !w.context.isEmpty {
                Text(Vocab.attributed(w.context, word: w.word, accent: tint.accent, limit: 220))
                    .font(.custom("Georgia", size: 13.5)).foregroundStyle(YYColor.t2)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 9)
            }
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    // 按书 has the title beside the group already.
                    Text(byBook ? chapters[w.book]?.chapterTitle(for: w.section) ?? "" : source(w))
                        .font(.yy(size: 11, weight: .semibold)).foregroundStyle(YYColor.t2).lineLimit(1)
                    if let spread = Vocab.spread(counts[w.word.lowercased()]) {
                        Text(spread).font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.t3)
                    }
                }
                Spacer()
                Button { press(w) } label: {
                    Label(w.known ? String(localized: "再学一遍") : String(localized: "已掌握"), systemImage: w.known ? "arrow.uturn.backward" : "checkmark")
                }
                .buttonStyle(CardButton(filled: false))
                .help(w.known ? String(localized: "放回在学，书里重新标出来") : String(localized: "书里不再标它"))
            }
            .padding(.top, 11)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        .contentShape(.rect)
        .onTapGesture(count: 2) { open(w) }
        .contextMenu {
            Button("跳转至原书句子") { open(w) }
                .disabled(!library.books.contains { $0.id == w.book && $0.available })
            Button("读一遍") { say(w) }
            Button("复制") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString([w.word, w.phonetic, w.meaning].compactMap { $0 }.joined(separator: " "), forType: .string)
            }
            Divider()
            Button("删除", role: .destructive) { library.deleteWord(w.word) }
        }
    }

    private func press(_ w: VocabWord) {
        let on = !w.known
        try? library.core.setWordKnown(word: w.word, known: on)
        withAnimation(YYMotion.reduce ? nil : .spring(duration: 0.24, bounce: 0)) {
            words = (try? library.core.words()) ?? []
        }
        NotificationCenter.default.post(name: .vocabChanged, object: nil)
    }

    private func open(_ w: VocabWord) {
        guard library.books.contains(where: { $0.id == w.book && $0.available }) else { return }
        guard library.open(w.book, at: Position(section: w.section, sentence: w.sentence)) else { return }
        openWindow(id: "reader", value: w.book)
    }

    private func say(_ w: VocabWord) {
        voice.say(w.word, voice: ForeignPrefs.voice(for: chapters[w.book]?.summary.language))
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image("vocab")
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(width: 28, height: 28)
                .foregroundStyle(YYColor.t3)
            Text("暂无生词").font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t1)
            Text("读外文书时点一个词，在释义卡片里点“加入生词本”，就记在这里，带着原句")
                .font(.yy(size: 12)).foregroundStyle(YYColor.t2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What 导出 writes: Anki's text import, or a CSV table.
private struct ExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [] }
    static var writableContentTypes: [UTType] { [.plainText, .commaSeparatedText] }
    let text: String
    let type: UTType
    let name: String
    let done: String

    @MainActor static func anki(_ words: [VocabWord], title: (VocabWord) -> String) -> ExportFile {
        ExportFile(text: Vocab.anki(words, title: title), type: .plainText, name: String(localized: "语阅生词 Anki.txt"),
                   done: String(localized: "\(words.count) 个词。在 Anki 里选“文件 › 导入”打开它"))
    }

    @MainActor static func csv(_ words: [VocabWord], title: (VocabWord) -> String) -> ExportFile {
        ExportFile(text: Vocab.csv(words, title: title), type: .commaSeparatedText, name: String(localized: "语阅生词.csv"), done: String(localized: "\(words.count) 个词"))
    }

    init(text: String, type: UTType, name: String, done: String) {
        self.text = text
        self.type = type
        self.name = name
        self.done = done
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// Reads one word aloud and remembers which, so its speaker button can show it's playing
/// until the voice finishes or is cut off.
@MainActor @Observable
private final class WordVoice: NSObject, AVSpeechSynthesizerDelegate {
    private(set) var word: String?
    @ObservationIgnored private var currentID: ObjectIdentifier?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String, voice: AVSpeechSynthesisVoice?) {
        synthesizer.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        currentID = ObjectIdentifier(u)
        word = text
        synthesizer.speak(u)
    }

    /// Only the reading still current clears the button; an older one cut off by a new press doesn't.
    private func ended(_ id: ObjectIdentifier) {
        guard id == currentID else { return }
        currentID = nil
        word = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(id) }
    }
}
#endif
