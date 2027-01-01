import SwiftUI
import Foundation
#if os(macOS)
import AppKit
#endif

/// 每日一言 for voice auditioning:
/// - Chinese books pull once per calendar day from Hitokoto (文学 / 诗词 / 哲学), cached in UserDefaults,
///   with curated literary lines ready immediately offline.
/// - English books rotate curated literary classics by date, with manual refresh cycling cleanly.
@MainActor @Observable
final class DailyQuote {
    struct Entry: Equatable, Sendable {
        let text: String
        let source: String
    }

    static let shared = DailyQuote()

    nonisolated private static let hitokotoURL = URL(string: "https://v1.hitokoto.cn/?c=d&c=i&c=k&max_length=46")!
    nonisolated private static let genericSources: Set<String> = ["原创", "网络", "一言", "未知", "佚名", "网友", "其他", "自创"]

    private static let builtinZh: [Entry] = [
        Entry(text: "江上之清风，与山间之明月，耳得之而为声，目遇之而成色。", source: "苏轼《赤壁赋》"),
        Entry(text: "庭下如积水空明，水中藻、荇交横，盖竹柏影也。", source: "苏轼《记承天寺夜游》"),
        Entry(text: "行到水穷处，坐看云起时。偶然值林叟，谈笑无还期。", source: "王维《终南别业》"),
        Entry(text: "醉后不知天在水，满船清梦压星河。", source: "唐温如《题龙阳县青草湖》"),
        Entry(text: "落霞与孤鹜齐飞，秋水共长天一色。", source: "王勃《滕王阁序》"),
        Entry(text: "赌书消得泼茶香，当时只道是寻常。", source: "纳兰性德《浣溪沙》"),
        Entry(text: "我见青山多妩媚，料青山见我应如是。", source: "辛弃疾《贺新郎》"),
        Entry(text: "一个人只拥有此生此世是不够的，他还应该拥有诗意的世界。", source: "王小波《万寿寺》"),
        Entry(text: "太阳，它每时每刻都是夕阳也都是旭日。", source: "史铁生《我与地坛》"),
        Entry(text: "溪流如弓背，山路如弓弦，故远近有了小小差异。", source: "沈从文《边城》"),
        Entry(text: "花开了，就像睡醒了似的。鸟飞了，就像在天上逛似的。", source: "萧红《呼兰河传》"),
        Entry(text: "月光如流水一般，静静地泻在这一片叶子和花上。", source: "朱自清《荷塘月色》"),
        Entry(text: "最妙的是下点小雪呀。看吧，山上的矮松越发的青黑，树尖上顶着一髻儿白花。", source: "老舍《济南的冬天》"),
        Entry(text: "雾凇沆砀，天与云与山与水，上下一白。", source: "张岱《湖心亭看雪》"),
    ]

    private static let builtinEn: [Entry] = [
        Entry(text: "I declare after all there is no enjoyment like reading!", source: "Jane Austen · Pride and Prejudice"),
        Entry(text: "Whatever our souls are made of, his and mine are the same.", source: "Emily Brontë · Wuthering Heights"),
        Entry(text: "I am no bird; and no net ensnares me: I am a free human being with an independent will.", source: "Charlotte Brontë · Jane Eyre"),
        Entry(text: "The world is full of obvious things which nobody by any chance ever observes.", source: "Arthur Conan Doyle"),
        Entry(text: "We are all in the gutter, but some of us are looking at the stars.", source: "Oscar Wilde"),
        Entry(text: "To live is the rarest thing in the world. Most people exist, that is all.", source: "Oscar Wilde"),
        Entry(text: "Only that day dawns to which we are awake. There is more day to dawn.", source: "Henry David Thoreau · Walden"),
        Entry(text: "I went to the woods because I wished to live deliberately.", source: "Henry David Thoreau · Walden"),
        Entry(text: "So we beat on, boats against the current, borne back ceaselessly into the past.", source: "F. Scott Fitzgerald · The Great Gatsby"),
        Entry(text: "Mrs. Dalloway said she would buy the flowers herself.", source: "Virginia Woolf · Mrs Dalloway"),
        Entry(text: "A room without books is like a body without a soul.", source: "Cicero"),
        Entry(text: "Hope is the thing with feathers that perches in the soul, and sings the tune without the words.", source: "Emily Dickinson"),
        Entry(text: "You have power over your mind — not outside events. Realize this, and you will find strength.", source: "Marcus Aurelius · Meditations"),
        Entry(text: "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.", source: "Jane Austen · Pride and Prejudice"),
    ]

    private var entries: [String: Entry] = [:]
    private var entryDates: [String: String] = [:]
    private var offsets: [String: Int] = [:]
    private(set) var refreshing = false

    init() {
        let today = Self.todayKey()
        for lang in VoiceBook.allCases.map(\.rawValue) {
            if let saved = Self.savedEntry(lang: lang, today: today) {
                entries[lang] = saved
                entryDates[lang] = today
            }
        }
    }

    private static func norm(_ tag: String) -> String {
        let base = Player.canonicalLanguage(tag)
        return VoiceBook(rawValue: base)?.rawValue ?? "zh"
    }

    private static func pool(_ lang: String) -> [Entry] {
        switch lang {
        case "zh": builtinZh
        case "en": builtinEn
        case "ja": [Entry(text: "朝の光が窓から差し込みます。", source: ""), Entry(text: "静かな図書館で本を読みます。", source: "")]
        case "fr": [Entry(text: "La lumière du matin entre par la fenêtre.", source: ""), Entry(text: "Je lis un livre au calme dans la bibliothèque.", source: "")]
        default: [Entry(text: Voices.sampleText(lang), source: "")]
        }
    }

    private static func todayKey() -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    private static func savedEntry(lang: String, today: String) -> Entry? {
        let ud = UserDefaults.standard
        guard ud.string(forKey: "voice.daily.\(lang).date") == today,
              let savedText = ud.string(forKey: "voice.daily.\(lang).text")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !savedText.isEmpty else { return nil }
        return Entry(text: savedText, source: ud.string(forKey: "voice.daily.\(lang).source") ?? "")
    }

    private static func builtinForToday(_ lang: String, offset: Int = 0) -> Entry {
        let list = pool(lang)
        let days = Int(Date().timeIntervalSince1970 / 86_400)
        let mod = ((days + offset) % list.count + list.count) % list.count
        return list[mod]
    }

    /// Pure read-only lookup safe to call from SwiftUI `View.body` without mutating `@Observable` state.
    func current(_ tag: String) -> Entry {
        let lang = Self.norm(tag)
        let today = Self.todayKey()
        if let cached = entries[lang], entryDates[lang] == today || offsets[lang] != nil {
            return cached
        }
        if let saved = Self.savedEntry(lang: lang, today: today) {
            return saved
        }
        return Self.builtinForToday(lang, offset: offsets[lang] ?? 0)
    }

    func ensureToday(_ tag: String, canUpdateUI: @escaping @MainActor () -> Bool = { true }) async {
        let lang = Self.norm(tag)
        let today = Self.todayKey()
        if entryDates[lang] != today, let saved = Self.savedEntry(lang: lang, today: today) {
            entryDates[lang] = today
            if entries[lang] != saved {
                entries[lang] = saved
            }
        }
        guard lang == "zh" else { return }
        let ud = UserDefaults.standard
        if ud.string(forKey: "voice.daily.zh.date") == today && ud.bool(forKey: "voice.daily.zh.online") {
            return
        }
        guard let fetched = await Self.fetchHitokoto(timeout: 3.0) else { return }
        save(lang: "zh", today: today, entry: fetched, online: true)
        if canUpdateUI() {
            withAnimation(YYMotion.standard) {
                entryDates["zh"] = today
                entries["zh"] = fetched
            }
        }
    }

    @discardableResult
    func refresh(_ tag: String) async -> Entry {
        let lang = Self.norm(tag)
        let previous = current(lang).text
        refreshing = true
        defer { refreshing = false }
        let today = Self.todayKey()
        var next: Entry?
        var online = false
        if lang == "zh" {
            if let first = await Self.fetchHitokoto(timeout: 1.8, avoid: previous) {
                next = first
            } else {
                next = await Self.fetchHitokoto(timeout: 1.5, avoid: previous)
            }
            online = next != nil
        }
        let chosen = next ?? nextBuiltin(lang: lang, avoid: previous)
        save(lang: lang, today: today, entry: chosen, online: online)
        withAnimation(YYMotion.standard) {
            entryDates[lang] = today
            entries[lang] = chosen
        }
        return chosen
    }

    private func nextBuiltin(lang: String, avoid: String) -> Entry {
        let list = Self.pool(lang)
        var step = (offsets[lang] ?? 0) + 1
        var candidate = Self.builtinForToday(lang, offset: step)
        if candidate.text == avoid && list.count > 1 {
            step += 1
            candidate = Self.builtinForToday(lang, offset: step)
        }
        offsets[lang] = step
        return candidate
    }

    private func save(lang: String, today: String, entry: Entry, online: Bool) {
        let ud = UserDefaults.standard
        ud.set(today, forKey: "voice.daily.\(lang).date")
        ud.set(entry.text, forKey: "voice.daily.\(lang).text")
        ud.set(entry.source, forKey: "voice.daily.\(lang).source")
        ud.set(online, forKey: "voice.daily.\(lang).online")
    }

    nonisolated private struct HitokotoPayload: Decodable {
        let hitokoto: String?
        let from: String?
        let from_who: String?
    }

    nonisolated private static func fetchHitokoto(timeout: TimeInterval, avoid: String? = nil) async -> Entry? {
        var req = URLRequest(url: hitokotoURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Yuyue/0.1", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let payload = try? JSONDecoder().decode(HitokotoPayload.self, from: data) else {
            return nil
        }
        let text = (payload.hitokoto ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 4, text.count <= 80 else { return nil }
        if let avoid, text == avoid { return nil }
        return Entry(text: text, source: formatSource(rawWho: payload.from_who, rawFrom: payload.from))
    }

    nonisolated static func formatSource(rawWho: String?, rawFrom: String?) -> String {
        let cleanWho = (rawWho ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFrom = (rawFrom ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let who = (cleanWho.isEmpty || genericSources.contains(cleanWho)) ? "" : cleanWho
        let from = (cleanFrom.isEmpty || genericSources.contains(cleanFrom)) ? "" : cleanFrom
        let wrappedFrom: String = if from.isEmpty {
            ""
        } else if from.hasPrefix("《") || from.contains("·") || from.unicodeScalars.allSatisfy({ $0.value < 128 }) {
            from
        } else {
            "《\(from)》"
        }
        if !who.isEmpty && !wrappedFrom.isEmpty {
            return who == from ? who : "\(who)\(wrappedFrom)"
        }
        return !who.isEmpty ? who : wrappedFrom
    }
}

/// What the right column of 朗读 shows, and the state the two columns share.
@MainActor @Observable
final class ListeningFocus {
    static let shared = ListeningFocus()

    /// The service explicitly shown in the right column (its key / endpoint); nil uses the active voice's source.
    var page: CloudVoice.Provider?
    /// Adding a new voice source from the catalog sheet.
    var addingSheet = false
    /// Opening the local voice cloning sheet from either the middle or right column.
    var showingCloneSheet = false
    /// Optional provider to jump straight to inside the add sheet (e.g. debug launch arg).
    var addingProvider: CloudVoice.Provider?
    /// The source whose voices the middle shows; nil: the list of sources.
    var source: VoiceSource?
    /// Whether the in-place 朗读高亮 subpage is pushed inside 朗读 settings.
    var highlightOpen = false
    /// Which kind of book the voices are being chosen for.
    var book = VoiceBook.defaultForUI
    /// The voice last clicked to listen to.
    var listening: String?
    /// Which book language row triggered the active preview (disambiguates bilingual voices).
    var listeningBook: VoiceBook?
    /// Active sources (with a key, explicitly enabled, or auto-discovered on localhost).
    private(set) var added: [CloudVoice.Provider] = []
    var tick = 0
    /// This Mac's panel is in the right column (⚙).
    var macPanel = false
    /// Which local voice source (`.neutts`, `.kokoro`, or `.mac`) is shown when `macPanel` is true.
    var macPanelSource: VoiceSource?
    /// What you sent, by book; none yet: the book's own line.
    private var lines: [VoiceBook: String] = [:]
    /// The voices heard since the line last changed; the others keep a red dot.
    private(set) var heard: Set<String> = []
    private var probing = false
    @ObservationIgnored private var userPickedBook = false
    @ObservationIgnored private var syncedDefaultBook = VoiceBook.defaultForUI
    #if DEBUG
    var debugApplied = false
    #endif

    private init() {
        for name in [AppLanguage.changed, NSLocale.currentLocaleDidChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncDefaultBookIfNeeded() }
            }
        }
    }

    func selectBook(_ next: VoiceBook) {
        userPickedBook = true
        book = next
        listening = nil
        listeningBook = nil
        Voices.stopPreview()
    }

    func syncDefaultBookIfNeeded() {
        let target = VoiceBook.defaultForUI
        if syncedDefaultBook != target {
            syncedDefaultBook = target
            userPickedBook = false
        }
        guard !userPickedBook else { return }
        if book != target { book = target }
    }

    func hasCustomLine(_ book: VoiceBook) -> Bool { lines[book] != nil }
    func customLine(_ book: VoiceBook) -> String? { lines[book] }
    func line(_ book: VoiceBook) -> String { lines[book] ?? book.line }

    func listen(_ voice: any Voice, text: String, book targetBook: VoiceBook? = nil) {
        let effectiveBook = targetBook ?? book
        if voice is MiliVoice, !MiliModel.isInstalled {
            Voices.stopPreview()
            listening = voice.id
            listeningBook = targetBook
            MiliDownload.shared.queueSelection(voice.id, for: effectiveBook.key)
            tick &+= 1
            return
        }
        if let pv = voice as? PokkaVoice,
           let ctx = LiveVoiceModel.context,
           !PokkaModel.isVoiceInstalled(pv.spec, in: ctx.dataDir) {
            Voices.stopPreview()
            listening = voice.id
            listeningBook = targetBook
            PokkaDownload.shared.queueSelection(voice.id, for: effectiveBook.key, tier: PokkaModel.requiredTier(for: pv.spec))
            tick &+= 1
            return
        }
        if voice is NeuTtsVoice, !NeuTtsModel.isInstalled {
            Voices.stopPreview()
            listening = voice.id
            listeningBook = targetBook
            NeuTtsDownload.shared.queueSelection(voice.id, for: effectiveBook.key)
            tick &+= 1
            return
        }
        if voice is KokoroVoice, !KokoroModel.isInstalled {
            Voices.stopPreview()
            listening = voice.id
            listeningBook = targetBook
            KokoroDownload.shared.queueSelection(voice.id, for: effectiveBook.key)
            tick &+= 1
            return
        }
        if PreviewState.shared.voiceID == voice.id,
           targetBook == nil || listeningBook == targetBook {
            listeningBook = nil
            Voices.stopPreview()
            return
        }
        listening = voice.id
        listeningBook = targetBook
        heard.insert(voice.id)
        Voices.preview(voice, text: text, language: targetBook?.rawValue)
    }

    func send(_ text: String, book: VoiceBook) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Voices.stopPreview()
        lines[book] = t
        heard = []
        if let v = book.current { listen(v, text: t) }
    }

    func clearCustomLine(_ book: VoiceBook) {
        Voices.stopPreview()
        lines.removeValue(forKey: book)
        heard = []
    }

    func pick(_ voice: any Voice, book: VoiceBook) {
        if voice is MiliVoice, !MiliModel.isInstalled {
            Voices.stopPreview()
            MiliDownload.shared.queueSelection(voice.id, for: book.key)
            withAnimation(YYMotion.layout) {
                listening = voice.id
                tick &+= 1
            }
            return
        }
        if let pv = voice as? PokkaVoice,
           let ctx = LiveVoiceModel.context,
           !PokkaModel.isVoiceInstalled(pv.spec, in: ctx.dataDir) {
            Voices.stopPreview()
            PokkaDownload.shared.queueSelection(voice.id, for: book.key, tier: PokkaModel.requiredTier(for: pv.spec))
            withAnimation(YYMotion.layout) {
                listening = voice.id
                tick &+= 1
            }
            return
        }
        if voice is NeuTtsVoice, !NeuTtsModel.isInstalled {
            Voices.stopPreview()
            NeuTtsDownload.shared.queueSelection(voice.id, for: book.key)
            withAnimation(YYMotion.layout) {
                listening = voice.id
                tick &+= 1
            }
            return
        }
        if voice is KokoroVoice, !KokoroModel.isInstalled {
            Voices.stopPreview()
            KokoroDownload.shared.queueSelection(voice.id, for: book.key)
            withAnimation(YYMotion.layout) {
                listening = voice.id
                tick &+= 1
            }
            return
        }
        if let cv = voice as? CloudVoice,
           CloudVoice.isFishProvider(cv.provider),
           cv.voiceID != "default",
           !CloudVoice.all().contains(where: { $0.id == cv.id })
        {
            CloudVoice.saveCustomFishVoice(for: cv.provider, id: cv.voiceID, name: cv.name)
        }
        Voices.stopPreview()
        heard.insert(voice.id)
        withAnimation(YYMotion.layout) {
            book.choose(voice)
            listening = voice.id
            tick &+= 1
        }
    }

    func open(_ s: VoiceSource) {
        Voices.stopPreview()
        syncDefaultBookIfNeeded()
        highlightOpen = false
        source = s
        listening = nil
        switch s {
        case .cloud(let p):
            macPanel = false
            macPanelSource = nil
            page = p.isSetUp ? p : nil
        case .mili, .pokka, .neutts, .kokoro, .mac:
            page = nil
            macPanel = true
            macPanelSource = s
        }
    }

    func openHighlight() {
        Voices.stopPreview()
        source = nil
        page = nil
        macPanel = false
        macPanelSource = nil
        highlightOpen = true
    }

    func close() {
        Voices.stopPreview()
        source = nil
        page = nil
        highlightOpen = false
        listening = nil
        listeningBook = nil
        macPanel = false
        macPanelSource = nil
    }

    /// Non-nil when a source subpage is open or a source's config was explicitly opened via context menu / debug flag.
    /// When nil (default on 朗读首页), the right column shows the per-language voice overview (`ListeningVoicesOverview`).
    var explicitConfigSource: VoiceSource? {
        if macPanel {
            return macPanelSource ?? source ?? .neutts
        }
        if let p = page, p.isSetUp {
            return .cloud(p)
        }
        if let source {
            return source
        }
        return nil
    }

    func isShowingConfig(for target: VoiceSource) -> Bool {
        explicitConfigSource == target
    }

    func clearExplicitConfig() {
        page = nil
        macPanel = false
        macPanelSource = nil
    }

    func inspectConfig(for target: VoiceSource) {
        switch target {
        case .cloud(let p):
            macPanel = false
            macPanelSource = nil
            page = p
        case .mili, .pokka, .neutts, .kokoro, .mac:
            page = nil
            macPanelSource = target
            macPanel = true
        }
    }

    func reload() {
        syncDefaultBookIfNeeded()
        let nextAdded = CloudVoice.Provider.allCases.filter(\.isSetUp)
        var changed = false
        if added != nextAdded {
            added = nextAdded
            changed = true
        }
        if let p = page, !p.isSetUp {
            page = nil
            changed = true
        }
        if changed { tick &+= 1 }
        probeLocalIfNeeded()
    }

    func probeLocalIfNeeded() {
        guard !probing else { return }
        probing = true
        Task {
            let changed = await LocalVoiceProbe.shared.scanAll()
            self.probing = false
            if changed {
                withAnimation(YYMotion.standard) {
                    self.added = CloudVoice.Provider.allCases.filter(\.isSetUp)
                    self.tick &+= 1
                }
            }
        }
    }
}

extension CloudVoice.Provider {
    var voiceCount: Int { CloudVoice.all().filter { $0.provider == self }.count }

    var inUse: Bool {
        let d = UserDefaults.standard
        return d.dictionaryRepresentation().keys.contains { key in
            key.hasPrefix("player.voice.") && d.string(forKey: key)?.hasPrefix("cloud.\(rawValue).") == true
        }
    }

    var maskedKey: String { Self.mask(key ?? "") }

    static func mask(_ key: String) -> String {
        guard key.count > 8 else { return String(repeating: "•", count: key.count) }
        return String(key.prefix(key.hasPrefix("sk") ? 3 : 0)) + "••••" + String(key.suffix(4))
    }

    var account: String {
        switch self {
        case .edge: String(localized: "免密钥 · 微软 Edge 神经语音")
        case .free: String(localized: "免密钥 · 百度翻译在线语音")
        case .volcengine: String(localized: "火山引擎豆包语音")
        case .fish: "Fish Audio"
        case .xiaomi: String(localized: "小米开放平台")
        case .moss: String(localized: "MOSS 开放平台")
        case .siliconflow: String(localized: "硅基流动")
        case .dashscope: String(localized: "阿里云百炼")
        case .minimax: "MiniMax"
        case .gemini: "Google AI Studio"
        case .openai: "OpenAI"
        case .azure: "Microsoft Azure"
        case .elevenlabs: "ElevenLabs"
        case .deepgram: "Deepgram"
        case .voicestudio, .voicebox, .mlxaudio, .speaches: String(localized: "本机或局域网")
        case .local: String(localized: "OpenAI 兼容接口")
        }
    }

    var blurb: String {
        switch self {
        case .edge: String(localized: "免密钥直连微软 Edge 自然神经语音，含晓晓、云希、Ava 等多语种音色")
        case .free: String(localized: "0 MB 免下载、免注册免密钥，已读句子缓存在本机")
        case .volcengine: String(localized: "豆包大模型语音，中文播客与小说自然度高")
        case .fish: String(localized: "S3 Pro / Drama 3 高表现力中英音色与社区声音库")
        case .xiaomi: String(localized: "中英 8 个精品音色，支持导演语气指令")
        case .moss: String(localized: "MOSS-TTS-2.0-Pro · 48 kHz 高性价比演播语音")
        case .siliconflow: String(localized: "CosyVoice2 音色与克隆，可复用书伴密钥")
        case .dashscope: String(localized: "千问3-TTS，约 0.1 元/千字，支持语气指令")
        case .minimax: String(localized: "Speech-2.8 高拟真情绪与呼吸感")
        case .gemini: String(localized: "Gemini 3.8 Flash TTS，支持自然语言导演控情，可复用书伴密钥")
        case .openai: String(localized: "10 个音色，支持中英双语与语气指令")
        case .azure: String(localized: "中文音色丰富，每月 50 万字免费")
        case .elevenlabs: String(localized: "自然度高，适合外文朗读与克隆")
        case .deepgram: String(localized: "Aura-2 英文自然极速语音，注册含体验金")
        case .voicestudio: String(localized: "自动连接本机 3900 端口与克隆音色")
        case .voicebox: String(localized: "自动连接本机 17493 端口多引擎语音")
        case .mlxaudio: String(localized: "Apple Silicon 原生加速本地语音")
        case .speaches: String(localized: "Docker 开源语音服务，适合本机或 NAS")
        case .local: String(localized: "GPT-SoVITS、Kokoro、Fish /v1/tts 或局域网地址")
        }
    }

    var keyStep: (title: String, detail: String, url: URL) {
        switch self {
        case .edge:
            (String(localized: "了解微软 Edge 朗读语音"),
             String(localized: "免注册免密钥，直连微软 Edge 神经语音（晓晓、云希、云健、Ava 等），已朗读句子缓存在本机"),
             URL(string: "https://www.microsoft.com/edge")!)
        case .free:
            (String(localized: "了解百度在线语音"),
             String(localized: "免注册免密钥，直连百度翻译公共语音接口，已朗读句子缓存在本机"),
             URL(string: "https://fanyi.baidu.com")!)
        case .volcengine:
            (String(localized: "获取火山引擎 AppID 与访问令牌"),
             String(localized: "console.volcengine.com › 豆包语音 › 语音合成大模型，复制 AppID 与 Access Token"),
             URL(string: "https://console.volcengine.com/speech/app")!)
        case .fish:
            (String(localized: "获取 Fish Audio 密钥"),
             String(localized: "fish.audio › API › API Keys › 新建密钥，支持最新 S3 Pro / Drama 3 模型与自建音色"),
             URL(string: "https://fish.audio/app/api-keys/")!)
        case .xiaomi:
            (String(localized: "获取小米 MiMo 密钥"),
             String(localized: "platform.xiaomimimo.com › API Keys › 新建密钥，当前限时免费"),
             URL(string: "https://platform.xiaomimimo.com")!)
        case .moss:
            (String(localized: "获取 MOSS-TTS 密钥"),
             String(localized: "studio.mosi.cn 控制台新建 API Key，支持 MOSS-TTS-2.0-Pro 48 kHz 导演级语音"),
             URL(string: "https://studio.mosi.cn")!)
        case .siliconflow:
            (String(localized: "获取硅基流动密钥"),
             String(localized: "cloud.siliconflow.cn › API 密钥 › 新建密钥"),
             URL(string: "https://cloud.siliconflow.cn/account/ak")!)
        case .dashscope:
            (String(localized: "获取百炼 API 密钥"),
             String(localized: "百炼控制台 › API-KEY 管理 › 创建 API-KEY"),
             URL(string: "https://bailian.console.aliyun.com/?apiKey=1")!)
        case .minimax:
            (String(localized: "获取 MiniMax 密钥"),
             String(localized: "platform.minimaxi.com › 账户管理 › 接口密钥"),
             URL(string: "https://platform.minimaxi.com/user-center/basic-information/interface-key")!)
        case .gemini:
            (String(localized: "获取 Google Gemini 密钥"),
             String(localized: "aistudio.google.com/apikey 新建或直接复用书伴 Gemini 密钥"),
             URL(string: "https://aistudio.google.com/apikey")!)
        case .openai:
            (String(localized: "获取 OpenAI 密钥"),
             String(localized: "前往 platform.openai.com › API keys 新建并复制密钥"),
             URL(string: "https://platform.openai.com/api-keys")!)
        case .azure:
            (String(localized: "创建 Azure 语音资源"),
             String(localized: "前往 Azure 门户 › 创建资源 › 语音服务，在「密钥和终结点」中复制「密钥 1」"),
             URL(string: "https://portal.azure.com/#create/Microsoft.CognitiveServicesSpeechServices")!)
        case .elevenlabs:
            (String(localized: "获取 ElevenLabs 密钥"),
             String(localized: "ElevenLabs › 个人资料 › API Keys › 新建"),
             URL(string: "https://elevenlabs.io/app/settings/api-keys")!)
        case .deepgram:
            (String(localized: "获取 Deepgram 密钥"),
             String(localized: "console.deepgram.com › API Keys › Create a New API Key"),
             URL(string: "https://console.deepgram.com")!)
        case .voicestudio:
            (String(localized: "打开 VoiceStudio 官网"),
             String(localized: "在本机打开 VoiceStudio 后会自动运行在 127.0.0.1:3900，无需填写密钥"),
             URL(string: "https://voicestudio.sh")!)
        case .voicebox:
            (String(localized: "打开 Voicebox 主页"),
             String(localized: "在本机打开 Voicebox 后会自动运行在 127.0.0.1:17493，无需填写密钥"),
             URL(string: "https://github.com/jamiepine/voicebox")!)
        case .mlxaudio:
            (String(localized: "打开 mlx-audio 主页"),
             String(localized: "运行 mlx_audio.server 后默认使用 127.0.0.1:8000，无需填写密钥"),
             URL(string: "https://github.com/Blaizzy/mlx-audio")!)
        case .speaches:
            (String(localized: "打开 Speaches 官网"),
             String(localized: "Docker 启动 Speaches 后默认使用 8000 端口，支持本机或局域网连接"),
             URL(string: "https://speaches.ai")!)
        case .local:
            (String(localized: "了解兼容语音接口"),
             String(localized: "填写兼容 OpenAI /v1/audio/speech 或 Fish Audio /v1/tts 的接口地址即可"),
             URL(string: "https://github.com/moeru-ai/unspeech")!)
        }
    }

    static var pickWhere: String {
        #if os(macOS)
        String(localized: "直接点语音条试听选择")
        #else
        String(localized: "在「声音」列表中选择")
        #endif
    }

    static let regions: [(id: String, name: String)] = [
        ("eastasia", String(localized: "东亚")), ("southeastasia", String(localized: "东南亚")),
        ("japaneast", String(localized: "日本东部")), ("koreacentral", String(localized: "韩国中部")),
        ("eastus", String(localized: "美国东部")), ("westus2", String(localized: "美国西部 2")),
        ("westeurope", String(localized: "西欧")), ("uksouth", String(localized: "英国南部")),
    ]

    static var region: String {
        get { UserDefaults.standard.string(forKey: regionName).flatMap { $0.isEmpty ? nil : $0 } ?? "eastasia" }
        set { UserDefaults.standard.set(newValue, forKey: regionName) }
    }

    var endpointHost: String {
        switch self {
        case .edge:
            (UserDefaults.standard.string(forKey: urlName)?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : (URL(string: $0)?.host() ?? $0) } ?? "speech.platform.bing.com"
        case .free:
            (UserDefaults.standard.string(forKey: urlName)?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : (URL(string: $0)?.host() ?? $0) } ?? "fanyi.baidu.com"
        case .volcengine: "openspeech.bytedance.com"
        case .fish: "api.fish.audio"
        case .xiaomi: "api.xiaomimimo.com"
        case .moss: "studio.mosi.cn"
        case .siliconflow: "api.siliconflow.cn"
        case .dashscope: "dashscope.aliyuncs.com"
        case .minimax: "api.minimaxi.com"
        case .gemini: "generativelanguage.googleapis.com"
        case .openai: "api.openai.com"
        case .azure: "\(Self.region).tts.speech.microsoft.com"
        case .elevenlabs: "api.elevenlabs.io"
        case .deepgram: "api.deepgram.com"
        case .voicestudio, .voicebox, .mlxaudio, .speaches, .local:
            URL(string: savedURL)?.host() ?? savedURL
        }
    }

    func remove() {
        Keychain.delete(keyName)
        let d = UserDefaults.standard
        d.removeObject(forKey: voicesName)
        d.removeObject(forKey: customVoicesName)
        d.removeObject(forKey: fishCatalogMetaName)
        d.removeObject(forKey: availableModelsName)
        d.removeObject(forKey: urlName)
        d.removeObject(forKey: modelName)
        d.removeObject(forKey: responseFormatName)
        d.removeObject(forKey: languageModeName)
        d.removeObject(forKey: customLanguageName)
        d.removeObject(forKey: modelOverrideName)
        d.removeObject(forKey: defaultInstructionsName)
        d.removeObject(forKey: extraBodyName)
        d.removeObject(forKey: customHeadersName)
        d.set(false, forKey: enabledName)
        if isFreeOnline {
            d.set(true, forKey: dismissedName)
        }
        if isLocal {
            d.set(true, forKey: dismissedName)
            LocalVoiceProbe.shared.clear(self)
        }
        if self == .local { d.removeObject(forKey: "tts.local.title") }
        if self == .azure { d.removeObject(forKey: Self.regionName) }
        if self == .volcengine { d.removeObject(forKey: Self.volcAppIDName) }
        for key in d.dictionaryRepresentation().keys where key.hasPrefix("player.voice.") {
            if d.string(forKey: key)?.hasPrefix("cloud.\(rawValue).") == true {
                let tag = String(key.dropFirst("player.voice.".count))
                Player.saveVoicePreference(nil, for: tag)
            }
        }
    }

    @MainActor func tryKey(_ key: String, region: String?, appID: String? = nil, model: String? = nil) async throws -> AutoConnect.Outcome {
        let oldKey = self.key
        let oldRegion = UserDefaults.standard.string(forKey: Self.regionName)
        let oldAppID = UserDefaults.standard.string(forKey: Self.volcAppIDName)
        let oldModel = UserDefaults.standard.string(forKey: modelName)
        Keychain.write(keyName, key)
        if let region { Self.region = region }
        if self == .volcengine, let appID {
            let clean = appID.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty { UserDefaults.standard.removeObject(forKey: Self.volcAppIDName) }
            else { UserDefaults.standard.set(clean, forKey: Self.volcAppIDName) }
        }
        if self == .fish, let model {
            let clean = CloudVoice.normalizeFishTtsModel(model)
            UserDefaults.standard.set(clean, forKey: modelName)
        }
        do {
            let n = try await CloudVoice.refresh(self)
            let voiceDetail = self == .fish
                ? String(localized: "当前模型 \(CloudVoice.resolveFishTtsModel(for: self)) · \(Self.pickWhere)")
                : Self.pickWhere
            return .init(
                ticks: [
                    .init(title: String(localized: "已连接 \(endpointHost)")),
                    .init(title: String(localized: "密钥有效")),
                    .init(title: String(localized: "找到 \(n) 个音色"), detail: voiceDetail),
                ],
                banner: String(localized: "\(title) · 已连接")
            )
        } catch {
            if let oldKey { Keychain.write(keyName, oldKey) } else { Keychain.delete(keyName) }
            if self == .azure { UserDefaults.standard.set(oldRegion, forKey: Self.regionName) }
            if self == .volcengine { UserDefaults.standard.set(oldAppID, forKey: Self.volcAppIDName) }
            if self == .fish {
                if let oldModel { UserDefaults.standard.set(oldModel, forKey: modelName) }
                else { UserDefaults.standard.removeObject(forKey: modelName) }
            }
            throw error
        }
    }

    @MainActor func tryFree(customURL: String? = nil) async throws -> AutoConnect.Outcome {
        let d = UserDefaults.standard
        if let customURL {
            let clean = CloudVoice.normalizedBaseV1(customURL)
            if clean.isEmpty { d.removeObject(forKey: urlName) }
            else { d.set(clean, forKey: urlName) }
        }
        d.set(false, forKey: dismissedName)
        let n = try await CloudVoice.refresh(self)
        return .init(
            ticks: [
                .init(title: String(localized: "已连接 \(endpointHost)")),
                .init(title: String(localized: "免密钥在线合成正常")),
                .init(title: String(localized: "可用 \(n) 个音色"), detail: Self.pickWhere),
            ],
            banner: String(localized: "\(title) · 已就绪")
        )
    }

    @MainActor func tryLocal(url: String, model: String, key: String, customTitle: String? = nil) async throws -> AutoConnect.Outcome {
        let d = UserDefaults.standard
        let oldURL = d.string(forKey: urlName)
        let oldModel = d.string(forKey: modelName)
        let oldEnabled = d.bool(forKey: enabledName)
        let oldDismissed = d.bool(forKey: dismissedName)
        let oldKey = self.key

        let cleanURL = CloudVoice.normalizedBaseV1(url)
        guard !cleanURL.isEmpty else { throw CloudVoice.Failure.noURL(self) }
        d.set(cleanURL, forKey: urlName)
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanModel.isEmpty || (CloudVoice.isFishTtsEndpoint(cleanURL) && cleanModel.lowercased() == "kokoro") {
            d.removeObject(forKey: modelName)
        } else {
            d.set(cleanModel, forKey: modelName)
        }
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanKey.isEmpty { Keychain.delete(keyName) } else { Keychain.write(keyName, cleanKey) }
        if self == .local, let customTitle {
            let t = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { d.removeObject(forKey: "tts.local.title") } else { d.set(t, forKey: "tts.local.title") }
        }
        d.set(true, forKey: enabledName)
        d.set(false, forKey: dismissedName)

        do {
            let n = try await CloudVoice.refresh(self)
            return .init(
                ticks: [
                    .init(title: String(localized: "已连接 \(endpointHost)")),
                    .init(title: String(localized: "语音接口响应正常")),
                    .init(title: String(localized: "可用 \(n) 个音色"), detail: Self.pickWhere),
                ],
                banner: String(localized: "\(title) · 已连接")
            )
        } catch {
            if let oldURL { d.set(oldURL, forKey: urlName) } else { d.removeObject(forKey: urlName) }
            if let oldModel { d.set(oldModel, forKey: modelName) } else { d.removeObject(forKey: modelName) }
            d.set(oldEnabled, forKey: enabledName)
            d.set(oldDismissed, forKey: dismissedName)
            if let oldKey { Keychain.write(keyName, oldKey) } else { Keychain.delete(keyName) }
            throw error
        }
    }

    static func available(matching query: String) -> [CloudVoice.Provider] {
        let q = query.lowercased().replacingOccurrences(of: " ", with: "")
        return allCases.filter { p in
            guard !p.isSetUp || p == .local else { return false }
            guard !q.isEmpty else { return true }
            let hay = (p.rawValue + p.title + p.aliases + p.blurb).lowercased().replacingOccurrences(of: " ", with: "")
            return hay.contains(q)
        }
    }
}

// MARK: - 添加声音来源 Sheet (macOS & iOS)

struct VoiceProviderSheet: View {
    let initial: CloudVoice.Provider?
    let pick: (CloudVoice.Provider) -> Void
    @State private var picked: CloudVoice.Provider?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    #if os(macOS)
    private static let columns = 3
    #else
    private static let columns = 2
    #endif

    init(initial: CloudVoice.Provider? = nil, pick: @escaping (CloudVoice.Provider) -> Void) {
        self.initial = initial
        self.pick = pick
        _picked = State(initialValue: initial)
    }

    var body: some View {
        #if os(macOS)
        Group {
            if let picked {
                MacVoiceProviderForm(
                    provider: picked,
                    back: initial == nil ? { self.picked = nil } : nil,
                    close: { dismiss() },
                    done: {
                        dismiss()
                        pick(picked)
                    }
                )
                .id(picked.id)
                .transition(YYMotion.swap)
            } else {
                picker.transition(YYMotion.swap)
            }
        }
        .animation(YYMotion.standard, value: picked?.id)
        .padding(.horizontal, YYUI.s(16))
        .padding(.bottom, YYUI.s(16))
        .padding(.top, YYUI.sheetGrabberTop)
        .frame(width: 480, height: picked == nil ? 540 : 468)
        .background(YYColor.bg)
        #else
        picker
            .padding(.horizontal, YYUI.s(16))
            .padding(.bottom, YYUI.s(16))
            .padding(.top, YYUI.sheetGrabberTop)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(YYColor.bg)
            .background(YYColor.bg)
        #endif
    }

    private var picker: some View {
        let matches = CloudVoice.Provider.available(matching: query).filter { $0 != .local }
        return VStack(alignment: .leading, spacing: 0) {
            YYSheetHeader(title: String(localized: "添加声音来源"), subtitle: String(localized: "朗读"), close: { dismiss() })
            HStack(spacing: YYUI.s(6)) {
                Image(systemName: "magnifyingglass").font(YYUI.font(10.5, .medium)).foregroundStyle(YYColor.t3)
                TextField("", text: $query, prompt: Text("搜索语音来源，比如 火山豆包、Fish Audio、小米、VoiceStudio"))
                    .textFieldStyle(.plain)
                    .font(YYUI.font(11.5))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit { if let first = matches.first { choose(first) } }
            }
            .padding(.horizontal, YYUI.s(10))
            #if os(macOS)
            .frame(height: YYUI.s(32))
            #else
            .frame(height: YYUI.s(34))
            #endif
            .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(10)))
            .padding(.top, YYUI.s(10))

            ScrollView {
                VStack(alignment: .leading, spacing: YYUI.s(12)) {
                    ForEach(CloudVoice.Group.allCases, id: \.self) { group in
                        let list = matches.filter { $0.group == group }
                        if !list.isEmpty {
                            VStack(alignment: .leading, spacing: YYUI.s(5)) {
                                Text(group.title)
                                    .font(YYUI.font(10, .semibold))
                                    .foregroundStyle(YYColor.t3)
                                    .padding(.leading, YYUI.s(4))
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: YYUI.s(6)), count: Self.columns),
                                    spacing: YYUI.s(6)
                                ) {
                                    ForEach(list) { p in providerTile(p) }
                                }
                            }
                        }
                    }
                    if matches.isEmpty {
                        Text("未找到匹配的内置渠道，可在下方添加自定义 OpenAI 兼容接口")
                            .font(YYUI.font(11)).foregroundStyle(YYColor.t3)
                            .frame(maxWidth: .infinity).padding(.vertical, YYUI.s(36))
                    }
                }
                .padding(.vertical, YYUI.s(12))
            }
            .scrollBounceBehavior(.basedOnSize)

            Button { choose(.local) } label: {
                HStack(spacing: YYUI.s(10)) {
                    ServiceTile(mark: .cloud(.local), size: YYUI.s(26))
                    VStack(alignment: .leading, spacing: YYUI.s(1)) {
                        Text("自定义语音接口").font(YYUI.font(11.5, .medium)).foregroundStyle(YYColor.t1)
                        Text("GPT-SoVITS、Kokoro、Fish /v1/tts 或局域网 /v1/audio/speech").font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(YYUI.font(9.5, .semibold)).foregroundStyle(YYColor.t3)
                }
            }
            .buttonStyle(PickFooterCard())
            .padding(.top, YYUI.s(4))
        }
    }

    private func choose(_ p: CloudVoice.Provider) {
        #if os(macOS)
        if p.isFreeOnline {
            UserDefaults.standard.set(false, forKey: p.dismissedName)
            dismiss()
            pick(p)
        } else {
            picked = p
        }
        #else
        dismiss()
        pick(p)
        #endif
    }

    private func providerTile(_ p: CloudVoice.Provider) -> some View {
        Button { choose(p) } label: {
            HStack(spacing: YYUI.s(8)) {
                ZStack(alignment: .topTrailing) {
                    ServiceTile(mark: .cloud(p), size: YYUI.s(18))
                    if p.companionSharedKey != nil || p.isFreeOnline || p == .xiaomi || p == .moss || p == .gemini || p == .azure || p == .deepgram {
                        Circle()
                            .fill(YYColor.ok)
                            .frame(width: 5, height: 5)
                            .offset(x: 1.5, y: -1.5)
                    }
                }
                Text(p.title).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(PickCard())
        .help(Text("\(p.title) · \(p.blurb)"))
    }
}

/// Shared Fish Audio pagination action row (macOS inspector + iOS provider page).
struct FishLoadMoreRow: View {
    let provider: CloudVoice.Provider
    let onChanged: () -> Void
    @State private var loading = false
    @State private var errorText: String?

    var body: some View {
        let meta = CloudVoice.fishCatalogMeta(for: provider)
        if meta.hasMore {
            PanelButton(systemImage: "arrow.down.circle", tint: YYColor.t1) {
                Text("加载更多社区音色")
                Spacer(minLength: 8)
                if loading {
                    ProgressView().controlSize(.mini)
                } else if let errorText {
                    Text(errorText)
                        .font(.yy(size: PanelScale.k * 10.5))
                        .foregroundStyle(YYColor.danger)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                } else if meta.total > 0 {
                    Text("已加载 \(provider.voiceCount) / \(meta.total)")
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.t3)
                } else {
                    Text("第 \(meta.pageNumber + 1) 页")
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.t3)
                }
            } action: {
                guard !loading else { return }
                loading = true
                errorText = nil
                let p = provider
                Task {
                    do {
                        _ = try await CloudVoice.loadMoreFishVoices(for: p)
                        loading = false
                        onChanged()
                    } catch {
                        loading = false
                        errorText = Library.userMessage(for: error, fallback: String(localized: "加载社区音色失败，请稍后重试"))
                    }
                }
            }
        }
    }
}

/// Shared Fish Audio custom `reference_id` management section (macOS inspector + iOS provider page).
struct FishCustomVoicesSection: View {
    let provider: CloudVoice.Provider
    let onChanged: () -> Void
    @State private var refInput = ""
    @State private var nameInput = ""
    @State private var adding = false
    @State private var statusOK: String?
    @State private var errorText: String?

    var body: some View {
        let saved = CloudVoice.customFishVoices(for: provider)
        let canSubmit = !refInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !adding
        PanelLabel(String(localized: "自定义音色（音色 ID）"))
        PanelCard {
            PanelField(
                label: "ID",
                text: $refInput,
                prompt: String(localized: "粘贴音色 ID 或 fish.audio 音色链接"),
                mono: true,
                bad: errorText != nil,
                submit: submit
            )
            PanelField(
                label: String(localized: "名称"),
                text: $nameInput,
                prompt: String(localized: "可选，留空自动获取"),
                mono: false,
                submit: submit
            )
            PanelButton(systemImage: "plus.circle", tint: YYColor.ok) {
                Text("添加自定义音色").foregroundStyle(YYColor.ok)
                Spacer(minLength: 8)
                if adding {
                    ProgressView().controlSize(.mini)
                } else if let statusOK {
                    SettingsPill(statusOK, tone: .ok)
                }
            } action: { submit() }
            .opacity(canSubmit || adding ? 1 : 0.6)

            ForEach(saved) { v in
                PanelRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(v.name)
                            .font(.yy(size: PanelScale.k * 12))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text(v.id)
                            .font(.yy(size: PanelScale.k * 10, design: .monospaced))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } trailing: {
                    Button {
                        CloudVoice.removeCustomFishVoice(for: provider, id: v.id)
                        statusOK = nil
                        onChanged()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.yy(size: PanelScale.k * 13))
                            .foregroundStyle(YYColor.t3)
                    }
                    .buttonStyle(.plain)
                    .help(Text("移除自定义音色"))
                    .accessibilityLabel(Text("移除自定义音色"))
                }
            }
        }
        if let errorText {
            Text(errorText)
                .font(.yy(size: PanelScale.k * 11))
                .foregroundStyle(YYColor.danger)
                .padding(.horizontal, 4)
        }
        PanelHint(String(localized: "从 fish.audio 复制音色 ID 或详情页链接粘贴即可；刷新列表不会清除已添加的自定义音色。"))
    }

    private func submit() {
        let raw = refInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !adding else { return }
        adding = true
        statusOK = nil
        errorText = nil
        let p = provider
        let customName = nameInput
        Task {
            do {
                let added = try await CloudVoice.addCustomFishVoice(for: p, rawInput: raw, customName: customName)
                adding = false
                refInput = ""
                nameInput = ""
                statusOK = String(localized: "已添加「\(added.name)」")
                onChanged()
            } catch {
                adding = false
                errorText = Library.userMessage(for: error, fallback: String(localized: "添加自定义音色失败，请核对后重试"))
            }
        }
    }
}

/// Shared custom voice management section for local & supported paid cloud TTS endpoints.
/// Quiet by default: saved voices + single expand trigger so empty inputs never clutter the sidebar.
struct LocalCustomVoicesSection: View {
    let provider: CloudVoice.Provider
    let onChanged: () -> Void
    @State private var adding = false
    @State private var voiceID = ""
    @State private var displayName = ""
    @State private var langTag = ""

    var body: some View {
        let saved = CloudVoice.customVoices(for: provider)
        let canAdd = !voiceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        PanelLabel(String(localized: "自定义音色"))
        PanelCard {
            ForEach(saved) { v in
                PanelRow {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(v.name)
                                .font(.yy(size: PanelScale.k * 12))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(1)
                            if !v.lang.isEmpty {
                                SettingsPill(v.lang, tone: .quiet)
                            }
                        }
                        Text(v.id)
                            .font(.yy(size: PanelScale.k * 10, design: .monospaced))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } trailing: {
                    Button {
                        CloudVoice.removeCustomVoice(for: provider, id: v.id)
                        onChanged()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.yy(size: PanelScale.k * 13))
                            .foregroundStyle(YYColor.t3)
                    }
                    .buttonStyle(.plain)
                    .help(Text("移除"))
                    .accessibilityLabel(Text("移除"))
                }
            }

            if adding {
                PanelField(
                    label: String(localized: "音色 ID"),
                    text: $voiceID,
                    prompt: String(localized: "音色 ID"),
                    mono: true,
                    autofocus: true,
                    submit: addVoice,
                    cancel: cancelAdd
                )
                PanelField(
                    label: String(localized: "名称"),
                    text: $displayName,
                    prompt: String(localized: "显示名称（可选）"),
                    mono: false,
                    submit: addVoice,
                    cancel: cancelAdd
                )
                PanelField(
                    label: String(localized: "语种"),
                    text: $langTag,
                    prompt: String(localized: "语种（留空表示多语言，如 ja / fr）"),
                    mono: true,
                    submit: addVoice,
                    cancel: cancelAdd
                )
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("取消", action: cancelAdd)
                        .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
                    Button("保存", action: addVoice)
                        .buttonStyle(YYButtonStyle(kind: .main, size: .small))
                        .disabled(!canAdd)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            } else {
                PanelButton(systemImage: "plus.circle", tint: YYColor.ok) {
                    Text("添加自定义音色").foregroundStyle(YYColor.ok)
                    Spacer(minLength: 8)
                } action: {
                    withAnimation(YYMotion.standard) { adding = true }
                }
            }
        }
    }

    private func addVoice() {
        let id = voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        CloudVoice.saveCustomVoice(for: provider, id: id, name: displayName, lang: langTag)
        voiceID = ""
        displayName = ""
        langTag = ""
        withAnimation(YYMotion.standard) { adding = false }
        onChanged()
    }

    private func cancelAdd() {
        voiceID = ""
        displayName = ""
        langTag = ""
        withAnimation(YYMotion.standard) { adding = false }
    }
}

/// Quiet sound-shaping section in sidebar / iOS source settings (model override + reading tone).
struct VoicePreferencesSection: View {
    let provider: CloudVoice.Provider
    var reloadTick: Int = 0
    let onChanged: () -> Void
    @State private var modelOverride = ""
    @State private var modelDraft = ""
    @State private var editingCustomModel = false
    @State private var defaultInstructions = ""
    @State private var editingCustomTone = false
    @State private var syncing = false
    @FocusState private var toneFieldFocused: Bool

    private static let tonePresets: [(title: String, value: String)] = [
        (String(localized: "平和旁白"), String(localized: "语速平稳，用温和克制的旁白口吻朗读")),
        (String(localized: "深夜轻读"), String(localized: "声音轻柔舒缓，句尾略作停顿")),
        (String(localized: "明快清晰"), String(localized: "吐字清晰，节奏轻快")),
    ]

    private var activeModelDisplay: String {
        let trimmed = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return provider.defaultModel.isEmpty ? String(localized: "默认") : provider.defaultModel
    }

    private var matchedTonePreset: (title: String, value: String)? {
        let trimmed = defaultInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.tonePresets.first { $0.value == trimmed }
    }

    private var activeToneTitle: String {
        let trimmed = defaultInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return editingCustomTone ? String(localized: "自定义") : String(localized: "默认")
        }
        return matchedTonePreset?.title ?? String(localized: "自定义")
    }

    private var showsCustomToneRow: Bool {
        let trimmed = defaultInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        return editingCustomTone || (!trimmed.isEmpty && matchedTonePreset == nil)
    }

    var body: some View {
        let showModel = provider.supportsCloudCustomAndAdvanced
        let showInstructions = provider.isLocal || provider.supportsCloudInstructions
        if showModel || showInstructions {
            PanelLabel(String(localized: "声音偏好"))
            PanelCard {
                if showModel {
                    modelRow
                }
                if showInstructions {
                    toneRow
                    if showsCustomToneRow {
                        VStack(alignment: .leading, spacing: 0) {
                            TextField(
                                "",
                                text: $defaultInstructions,
                                prompt: Text("默认朗读指令（可选）").foregroundStyle(YYColor.t3),
                                axis: .vertical
                            )
                            .textFieldStyle(.plain)
                            .font(.yy(size: PanelScale.k * 12))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(2 ... 4)
                            .focused($toneFieldFocused)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(toneFieldFocused ? YYColor.t1.opacity(0.05) : .clear, in: .rect(cornerRadius: 8))
                        }
                    }
                }
            }
            .onAppear { syncFromDefaults() }
            .onChange(of: provider) {
                editingCustomModel = false
                editingCustomTone = false
                syncFromDefaults()
            }
            .onChange(of: reloadTick) { syncFromDefaults() }
            .onChange(of: modelOverride) { if !syncing { persist() } }
            .onChange(of: defaultInstructions) { if !syncing { persist() } }
        }
    }

    @ViewBuilder
    private var modelRow: some View {
        let presets = provider.modelPresets
        let defaultHint = provider.defaultModel.isEmpty ? String(localized: "留空使用默认模型") : provider.defaultModel
        if presets.count <= 1 {
            PanelField(
                label: String(localized: "模型"),
                text: $modelOverride,
                prompt: defaultHint,
                mono: true,
                submit: persist,
                blur: persist
            )
        } else if editingCustomModel {
            PanelField(
                label: String(localized: "模型"),
                text: $modelDraft,
                prompt: defaultHint,
                mono: true,
                autofocus: true,
                submit: commitCustomModel,
                cancel: { editingCustomModel = false },
                blur: commitCustomModel
            )
        } else {
            PanelRow { Text("模型") } trailing: {
                #if os(macOS)
                let current = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
                let entries: [YYPaperDropdownEntry] = presets.map { preset in
                    let isDefault = preset == provider.defaultModel
                    let isSelected = current == preset || (current.isEmpty && isDefault)
                    return .option(
                        id: "model-\(preset)",
                        title: preset,
                        detail: isDefault ? String(localized: "默认") : nil,
                        selected: isSelected
                    ) {
                        modelOverride = isDefault ? "" : preset
                        persist()
                    }
                } + [
                    .divider(id: "model-custom-div"),
                    .option(id: "model-custom", title: String(localized: "自定义模型 ID…")) {
                        modelDraft = current.isEmpty ? provider.defaultModel : current
                        editingCustomModel = true
                    },
                ]
                YYPaperDropdown(entries: entries, align: .trailing, minWidth: 196) {
                    YYPaperPickerLabel(title: activeModelDisplay, compact: true)
                }
                #else
                let current = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
                Menu {
                    ForEach(presets, id: \.self) { preset in
                        let isDefault = preset == provider.defaultModel
                        let isSelected = current == preset || (current.isEmpty && isDefault)
                        Button {
                            modelOverride = isDefault ? "" : preset
                            persist()
                        } label: {
                            HStack {
                                Text(isDefault ? "\(preset) (\(String(localized: "默认")))" : preset)
                                if isSelected { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    Divider()
                    Button(String(localized: "自定义模型 ID…")) {
                        modelDraft = current.isEmpty ? provider.defaultModel : current
                        editingCustomModel = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(activeModelDisplay)
                            .font(.yy(size: PanelScale.k * 12, design: .monospaced))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.yy(size: PanelScale.k * 9, weight: .semibold))
                            .foregroundStyle(YYColor.t3)
                    }
                }
                #endif
            }
        }
    }

    @ViewBuilder
    private var toneRow: some View {
        let trimmed = defaultInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        PanelRow { Text("朗读语气") } trailing: {
            #if os(macOS)
            let entries: [YYPaperDropdownEntry] = [
                .option(
                    id: "tone-default",
                    title: String(localized: "默认"),
                    selected: trimmed.isEmpty && !editingCustomTone
                ) {
                    editingCustomTone = false
                    defaultInstructions = ""
                    persist()
                },
            ] + Self.tonePresets.map { preset in
                .option(
                    id: "tone-\(preset.title)",
                    title: preset.title,
                    detail: preset.value,
                    selected: trimmed == preset.value && !editingCustomTone
                ) {
                    editingCustomTone = false
                    defaultInstructions = preset.value
                    persist()
                }
            } + [
                .divider(id: "tone-custom-div"),
                .option(
                    id: "tone-custom",
                    title: String(localized: "自定义"),
                    selected: showsCustomToneRow
                ) {
                    withAnimation(YYMotion.standard) { editingCustomTone = true }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(80))
                        toneFieldFocused = true
                    }
                },
            ]
            YYPaperDropdown(entries: entries, align: .trailing, minWidth: 210, maxWidth: 268) {
                YYPaperPickerLabel(title: activeToneTitle, compact: true)
            }
            #else
            Menu {
                Button {
                    editingCustomTone = false
                    defaultInstructions = ""
                    persist()
                } label: {
                    HStack {
                        Text("默认")
                        if trimmed.isEmpty && !editingCustomTone { Image(systemName: "checkmark") }
                    }
                }
                ForEach(Self.tonePresets, id: \.title) { preset in
                    Button {
                        editingCustomTone = false
                        defaultInstructions = preset.value
                        persist()
                    } label: {
                        HStack {
                            Text(preset.title)
                            if trimmed == preset.value && !editingCustomTone { Image(systemName: "checkmark") }
                        }
                    }
                }
                Divider()
                Button(String(localized: "自定义")) {
                    withAnimation(YYMotion.standard) { editingCustomTone = true }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(80))
                        toneFieldFocused = true
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(activeToneTitle)
                        .font(.yy(size: PanelScale.k * 12))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.yy(size: PanelScale.k * 9, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
            }
            #endif
        }
    }

    private func commitCustomModel() {
        let trimmed = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        modelOverride = trimmed == provider.defaultModel ? "" : trimmed
        editingCustomModel = false
        persist()
    }

    private func syncFromDefaults() {
        syncing = true
        let saved = provider.localAdvancedParams
        modelOverride = saved.modelOverride
        defaultInstructions = saved.defaultInstructions
        syncing = false
    }

    private func persist() {
        var current = provider.localAdvancedParams
        let trimmedModel = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInst = defaultInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current.modelOverride != trimmedModel || current.defaultInstructions != trimmedInst else { return }
        current.modelOverride = trimmedModel
        current.defaultInstructions = trimmedInst
        provider.saveLocalAdvancedParams(current)
        onChanged()
    }
}

/// Quiet 1-line sidebar / iOS entry that opens the spacious `AdvancedRequestParamsSheet`.
struct LocalAdvancedParamsSection: View {
    enum Mode {
        case local
        case cloud
    }

    let provider: CloudVoice.Provider
    var mode: Mode = .local
    var draftURL: String? = nil
    var draftKey: String? = nil
    let onChanged: () -> Void
    @State private var sheetOpen = false
    @State private var refreshTick = 0

    static func protocolParamCount(for params: CloudVoice.LocalAdvancedParams, mode: Mode) -> Int {
        var count = 0
        if mode == .local {
            if params.responseFormat != .auto { count += 1 }
            if params.languageMode != .off { count += 1 }
            count += CloudVoice.parseHeaderRows(from: params.customHeadersJSON).count
        }
        if let rows = CloudVoice.parseExtraParamRows(from: params.extraBodyJSON) {
            count += rows.count
        } else if !params.extraBodyJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            count += 1
        }
        return count
    }

    var body: some View {
        let _ = refreshTick
        let count = Self.protocolParamCount(for: provider.localAdvancedParams, mode: mode)
        PanelCard {
            PanelButton {
                Text("高级请求参数")
                    .font(.yy(size: PanelScale.k * 12.5))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 8)
                if count > 0 {
                    SettingsPill(String(localized: "已设 \(count) 项"), tone: .ok)
                } else {
                    Text("默认")
                        .font(.yy(size: PanelScale.k * 11.5))
                        .foregroundStyle(YYColor.t3)
                }
                Image(systemName: "chevron.right")
                    .font(.yy(size: PanelScale.k * 9.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            } action: {
                sheetOpen = true
            }
        }
        .sheet(isPresented: $sheetOpen) {
            AdvancedRequestParamsSheet(
                provider: provider,
                mode: mode,
                draftURL: draftURL,
                draftKey: draftKey
            ) {
                refreshTick &+= 1
                onChanged()
            }
            #if os(macOS)
            .buttonStyle(.automatic)
            #endif
            .paperWindow()
        }
    }
}

/// Spacious native sheet for protocol-level TTS request parameters, cURL/JSON import, and live draft preview.
private struct AdvancedRequestParamsSheet: View {
    private enum ExtraEditMode: String, CaseIterable {
        case keyValue, json
    }

    private enum PreviewPhase: Equatable {
        case idle
        case running
        case ok(String)
        case failed(String)
    }

    let provider: CloudVoice.Provider
    let mode: LocalAdvancedParamsSection.Mode
    let draftURL: String?
    let draftKey: String?
    let onSaved: () -> Void

    @State private var draft = CloudVoice.LocalAdvancedParams()
    @State private var headerRows: [CloudVoice.HeaderRow] = []
    @State private var extraRows: [CloudVoice.ExtraParamRow] = []
    @State private var rawJSON = ""
    @State private var extraMode: ExtraEditMode = .keyValue
    @State private var jsonError = false
    @FocusState private var jsonFocused: Bool
    @State private var curlExpanded = false
    @State private var curlInput = ""
    @State private var curlError = false
    @State private var previewPhase: PreviewPhase = .idle
    @State private var previewTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private var canReset: Bool {
        if mode == .local {
            if draft.responseFormat != .auto || draft.languageMode != .off || !draft.customLanguage.isEmpty {
                return true
            }
            if !headerRows.isEmpty { return true }
        }
        switch extraMode {
        case .keyValue:
            return !extraRows.isEmpty
        case .json:
            return !rawJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: YYUI.s(6)) {
                ServiceTile(mark: .cloud(provider), size: 22)
                YYSheetHeader(
                    title: String(localized: "高级请求参数"),
                    subtitle: provider.title,
                    close: { dismiss() }
                )
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    sheetContent
                }
                .padding(.bottom, YYUI.s(4))
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(alignment: .leading, spacing: 10) {
                Rectangle()
                    .fill(YYColor.line)
                    .frame(height: 0.5)
                HStack(spacing: 8) {
                    Spacer(minLength: 8)

                    Button("取消") { dismiss() }
                        .buttonStyle(YYButtonStyle(kind: .ghost, size: .regular))
                        .keyboardShortcut(.cancelAction)

                    Button("保存", action: saveAndClose)
                        .buttonStyle(YYButtonStyle(kind: .main, size: .regular, hint: "⌘↩"))
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(.horizontal, YYUI.s(18))
        .padding(.top, YYUI.sheetGrabberTop)
        .padding(.bottom, YYUI.s(14))
        .frame(width: 580, height: mode == .local ? 540 : 480)
        .background(YYColor.bg)
        .onAppear(perform: loadDraft)
        .onDisappear(perform: cleanupPreview)
        #else
        NavigationStack {
            YYPage {
                VStack(alignment: .leading, spacing: 10) {
                    sheetContent
                }
                .padding(.top, YYUI.s(10))
            }
            .navigationTitle(String(localized: "高级请求参数"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: saveAndClose)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear(perform: loadDraft)
        .onDisappear(perform: cleanupPreview)
        #endif
    }

    @ViewBuilder
    private var sheetContent: some View {
        curlImportCard

        if mode == .local {
            PanelCard {
                PanelRow { Text("返回音频格式") } trailing: {
                    #if os(macOS)
                    let entries: [YYPaperDropdownEntry] = CloudVoice.LocalAdvancedParams.ResponseFormat.allCases.map { f in
                        .option(id: "fmt-\(f.rawValue)", title: f.title, selected: draft.responseFormat == f) {
                            draft.responseFormat = f
                        }
                    }
                    YYPaperDropdown(entries: entries, align: .trailing, minWidth: 120) {
                        YYPaperPickerLabel(title: draft.responseFormat.title, compact: true)
                    }
                    #else
                    Picker(String(localized: "返回音频格式"), selection: $draft.responseFormat) {
                        ForEach(CloudVoice.LocalAdvancedParams.ResponseFormat.allCases, id: \.self) { f in
                            Text(f.title).tag(f)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    #endif
                }
                PanelRow { Text("请求语言参数") } trailing: {
                    #if os(macOS)
                    let entries: [YYPaperDropdownEntry] = CloudVoice.LocalAdvancedParams.LanguageMode.allCases.map { m in
                        .option(id: "lang-\(m.rawValue)", title: m.title, selected: draft.languageMode == m) {
                            draft.languageMode = m
                        }
                    }
                    YYPaperDropdown(entries: entries, align: .trailing, minWidth: 148) {
                        YYPaperPickerLabel(title: draft.languageMode.title, compact: true)
                    }
                    #else
                    Picker(String(localized: "请求语言参数"), selection: $draft.languageMode) {
                        ForEach(CloudVoice.LocalAdvancedParams.LanguageMode.allCases, id: \.self) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    #endif
                }
                if draft.languageMode == .custom {
                    PanelField(
                        label: String(localized: "自定义"),
                        text: $draft.customLanguage,
                        prompt: "ja / fr / en-US",
                        mono: true
                    )
                }
            }

            headersSection
        }

        extraParamsSection
        previewActionCard
        if canReset {
            PanelCard {
                PanelButton(tint: YYColor.danger, destructive: true) {
                    Text("恢复默认")
                    Spacer(minLength: 8)
                } action: {
                    resetDraft()
                }
            }
        }
        PanelHint(String(localized: "修改参数后将自动跳过旧缓存重新合成。"))
    }

    private var curlImportCard: some View {
        PanelCard {
            PanelButton(systemImage: curlExpanded ? "chevron.down" : "chevron.right", tint: YYColor.t2) {
                Text("从 cURL / JSON 导入")
                    .font(.yy(size: PanelScale.k * 12.5))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 8)
            } action: {
                withAnimation(YYMotion.standard) { curlExpanded.toggle() }
            }

            if curlExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    TextField(
                        "",
                        text: $curlInput,
                        prompt: Text("粘贴 cURL 命令或 JSON 对象").foregroundStyle(YYColor.t3),
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(.yy(size: PanelScale.k * 11.5, design: .monospaced))
                    .foregroundStyle(YYColor.t1)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .lineLimit(3 ... 6)

                    if curlError {
                        Text("未解析出有效的 cURL 或 JSON 对象")
                            .font(.yy(size: PanelScale.k * 11))
                            .foregroundStyle(YYColor.danger)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                PanelButton(systemImage: "arrow.down.doc", tint: YYColor.ok) {
                    Text("解析并填入").foregroundStyle(YYColor.ok)
                    Spacer(minLength: 8)
                } action: {
                    applyCurlImport()
                }
                .opacity(curlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                .disabled(curlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var headersSection: some View {
        PanelLabel(String(localized: "自定义请求头"))
        PanelCard {
            ForEach($headerRows) { $row in
                HStack(spacing: 8) {
                    TextField(
                        "",
                        text: $row.key,
                        prompt: Text("请求头名").foregroundStyle(YYColor.t3)
                    )
                    .textFieldStyle(.plain)
                    .font(.yy(size: PanelScale.k * 12, design: .monospaced))
                    .foregroundStyle(YYColor.t1)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .frame(minWidth: 132, maxWidth: 192)

                    Rectangle()
                        .fill(YYColor.line)
                        .frame(width: 0.5, height: 18)

                    TextField(
                        "",
                        text: $row.value,
                        prompt: Text("参数值").foregroundStyle(YYColor.t3)
                    )
                    .textFieldStyle(.plain)
                    .font(.yy(size: PanelScale.k * 12, design: .monospaced))
                    .foregroundStyle(YYColor.t1)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                    Button {
                        let targetID = row.id
                        headerRows.removeAll { $0.id == targetID }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.yy(size: PanelScale.k * 13))
                            .foregroundStyle(YYColor.t3)
                    }
                    .buttonStyle(.plain)
                    .help(Text("移除"))
                    .accessibilityLabel(Text("移除"))
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 38 * PanelScale.k)
            }

            HStack(spacing: 8) {
                Button {
                    headerRows.append(CloudVoice.HeaderRow(key: "", value: ""))
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle")
                            .font(.yy(size: PanelScale.k * 12.5))
                        Text("添加请求头")
                            .font(.yy(size: PanelScale.k * 12.5))
                    }
                    .foregroundStyle(YYColor.ok)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Button {
                    if !headerRows.contains(where: { $0.key.caseInsensitiveCompare("X-API-Key") == .orderedSame }) {
                        headerRows.append(CloudVoice.HeaderRow(key: "X-API-Key", value: ""))
                    }
                } label: {
                    Text(verbatim: "+ X-API-Key")
                        .font(.yy(size: PanelScale.k * 11, design: .monospaced))
                        .foregroundStyle(YYColor.t3)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 38 * PanelScale.k)
        }
    }

    @ViewBuilder
    private var extraParamsSection: some View {
        let protectedKeys = CloudVoice.protectedExtraKeys(for: provider)
        HStack(spacing: 8) {
            Text("附加请求参数")
                .font(.yy(size: PanelScale.k * 11, weight: .medium))
                .foregroundStyle(YYColor.t3)
            Spacer(minLength: 8)
            Segments(
                items: [
                    (ExtraEditMode.keyValue, String(localized: "键值")),
                    (ExtraEditMode.json, "JSON"),
                ],
                selection: Binding(
                    get: { extraMode },
                    set: { switchExtraMode(to: $0) }
                ),
                small: true
            ) { _, title in
                Text(title)
            }
            .frame(width: 112)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)

        if extraMode == .keyValue {
            PanelCard {
                ForEach($extraRows) { $row in
                    let trimmedKey = row.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let isProtected = !trimmedKey.isEmpty && protectedKeys.contains(trimmedKey)
                    let inferred = CloudVoice.inferExtraParamValue(row.value, type: row.valueType)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            TextField(
                                "",
                                text: $row.key,
                                prompt: Text("参数名").foregroundStyle(YYColor.t3)
                            )
                            .textFieldStyle(.plain)
                            .font(.yy(size: PanelScale.k * 12, design: .monospaced))
                            .foregroundStyle(isProtected ? YYColor.warn : YYColor.t1)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .frame(minWidth: 128, maxWidth: 186)

                            Rectangle()
                                .fill(YYColor.line)
                                .frame(width: 0.5, height: 18)

                            TextField(
                                "",
                                text: $row.value,
                                prompt: Text("参数值").foregroundStyle(YYColor.t3)
                            )
                            .textFieldStyle(.plain)
                            .font(.yy(size: PanelScale.k * 12, design: .monospaced))
                            .foregroundStyle(YYColor.t1)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif

                            extraParamTypePicker(for: $row, autoLabel: CloudVoice.inferExtraParamValue(row.value, type: .auto).label, currentLabel: inferred.label)

                            Button {
                                let targetID = row.id
                                extraRows.removeAll { $0.id == targetID }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.yy(size: PanelScale.k * 13))
                                    .foregroundStyle(YYColor.t3)
                            }
                            .buttonStyle(.plain)
                            .help(Text("移除"))
                            .accessibilityLabel(Text("移除"))
                        }
                        .frame(minHeight: 38 * PanelScale.k)

                        if isProtected {
                            Text("核心字段由语阅自动填写，保存时将忽略")
                                .font(.yy(size: PanelScale.k * 10.5))
                                .foregroundStyle(YYColor.warn)
                                .padding(.bottom, 6)
                        }
                    }
                    .padding(.horizontal, 10)
                }

                PanelButton(systemImage: "plus.circle", tint: YYColor.ok) {
                    Text("添加参数").foregroundStyle(YYColor.ok)
                    Spacer(minLength: 8)
                } action: {
                    extraRows.append(CloudVoice.ExtraParamRow(key: "", value: ""))
                }
            }
        } else {
            PanelCard {
                TextField(
                    "",
                    text: $rawJSON,
                    prompt: Text("附加 JSON 参数（可选）").foregroundStyle(YYColor.t3),
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.yy(size: PanelScale.k * 12, design: .monospaced))
                .foregroundStyle(YYColor.t1)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .lineLimit(4 ... 8)
                .focused($jsonFocused)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .onChange(of: jsonFocused) { _, focused in
                    if !focused {
                        jsonError = CloudVoice.parseJSONObject(rawJSON) == nil
                    }
                }
                .onChange(of: rawJSON) {
                    if jsonError, CloudVoice.parseJSONObject(rawJSON) != nil {
                        jsonError = false
                    }
                }
            }
            if jsonError {
                Text("附加 JSON 参数格式有误，需为 JSON 对象")
                    .font(.yy(size: PanelScale.k * 11))
                    .foregroundStyle(YYColor.danger)
                    .padding(.horizontal, 4)
            }
        }
    }

    @ViewBuilder
    private func extraParamTypePicker(
        for row: Binding<CloudVoice.ExtraParamRow>,
        autoLabel: String,
        currentLabel: String
    ) -> some View {
        let current = row.wrappedValue.valueType
        #if os(macOS)
        let entries: [YYPaperDropdownEntry] = [
            .option(
                id: "type-auto-\(row.wrappedValue.id)",
                title: String(localized: "自动"),
                detail: autoLabel,
                selected: current == .auto
            ) {
                row.wrappedValue.valueType = .auto
            },
            .divider(id: "type-div-\(row.wrappedValue.id)"),
            .option(id: "type-str-\(row.wrappedValue.id)", title: String(localized: "文本"), selected: current == .string) {
                row.wrappedValue.valueType = .string
            },
            .option(id: "type-num-\(row.wrappedValue.id)", title: String(localized: "数字"), selected: current == .number) {
                row.wrappedValue.valueType = .number
            },
            .option(id: "type-bool-\(row.wrappedValue.id)", title: String(localized: "布尔"), selected: current == .boolean) {
                row.wrappedValue.valueType = .boolean
            },
        ]
        YYPaperDropdown(entries: entries, align: .trailing, minWidth: 112) {
            YYPaperPickerLabel(title: currentLabel, compact: true)
        }
        #else
        Menu {
            Button {
                row.wrappedValue.valueType = .auto
            } label: {
                HStack {
                    Text("\(String(localized: "自动")) (\(autoLabel))")
                    if current == .auto { Image(systemName: "checkmark") }
                }
            }
            Divider()
            Button {
                row.wrappedValue.valueType = .string
            } label: {
                HStack {
                    Text("文本")
                    if current == .string { Image(systemName: "checkmark") }
                }
            }
            Button {
                row.wrappedValue.valueType = .number
            } label: {
                HStack {
                    Text("数字")
                    if current == .number { Image(systemName: "checkmark") }
                }
            }
            Button {
                row.wrappedValue.valueType = .boolean
            } label: {
                HStack {
                    Text("布尔")
                    if current == .boolean { Image(systemName: "checkmark") }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(currentLabel)
                    .font(.yy(size: PanelScale.k * 11, weight: current == .auto ? .regular : .medium))
                    .foregroundStyle(current == .auto ? YYColor.t2 : YYTint.standard.accent)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.yy(size: PanelScale.k * 8.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .fixedSize()
        }
        #endif
    }

    private var previewActionCard: some View {
        PanelCard {
            PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                Text("试听测试").foregroundStyle(YYColor.ok)
                Spacer(minLength: 8)
                switch previewPhase {
                case .idle:
                    EmptyView()
                case .running:
                    ProgressView().controlSize(.mini)
                case .ok(let summary):
                    SettingsPill(summary, tone: .ok)
                case .failed(let message):
                    Text(message)
                        .font(.yy(size: PanelScale.k * 11))
                        .foregroundStyle(YYColor.danger)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            } action: {
                runPreview()
            }
            .disabled(previewPhase == .running)
        }
    }

    private func loadDraft() {
        let saved = provider.localAdvancedParams
        draft = saved
        headerRows = CloudVoice.parseHeaderRows(from: saved.customHeadersJSON)
        if let parsed = CloudVoice.parseExtraParamRows(from: saved.extraBodyJSON) {
            extraRows = parsed
            rawJSON = CloudVoice.encodeExtraParamRows(parsed)
            extraMode = .keyValue
            jsonError = false
        } else {
            extraRows = []
            rawJSON = saved.extraBodyJSON
            extraMode = .json
            jsonError = false
        }
    }

    private func switchExtraMode(to next: ExtraEditMode) {
        guard next != extraMode else { return }
        switch next {
        case .json:
            rawJSON = CloudVoice.encodeExtraParamRows(extraRows)
            jsonError = false
            extraMode = .json
        case .keyValue:
            if let parsed = CloudVoice.parseExtraParamRows(from: rawJSON) {
                extraRows = parsed
                jsonError = false
                extraMode = .keyValue
            } else {
                jsonError = true
            }
        }
    }

    private func applyCurlImport() {
        guard let parsed = CloudVoice.parseCurlOrJson(curlInput, provider: provider) else {
            curlError = true
            return
        }
        curlError = false
        if mode == .cloud, let m = parsed.modelOverride {
            draft.modelOverride = m
        }
        if mode == .local {
            if let f = parsed.responseFormat {
                draft.responseFormat = f
            }
            for h in parsed.headers {
                headerRows.removeAll { $0.key.caseInsensitiveCompare(h.key) == .orderedSame }
                headerRows.append(h)
            }
        }
        if provider.isLocal || provider.supportsCloudInstructions, let inst = parsed.instructions {
            draft.defaultInstructions = inst
        }
        var incomingExtra = parsed.extraRows
        if mode == .local, let m = parsed.modelOverride {
            incomingExtra.insert(CloudVoice.ExtraParamRow(key: "model", value: m), at: 0)
        }
        for row in incomingExtra {
            extraRows.removeAll { $0.key == row.key }
            extraRows.append(row)
        }
        rawJSON = CloudVoice.encodeExtraParamRows(extraRows)
        jsonError = false
        curlInput = ""
        withAnimation(YYMotion.standard) { curlExpanded = false }
    }

    private func buildEffectiveDraft() -> CloudVoice.LocalAdvancedParams? {
        var out = draft
        if mode == .local {
            out.customHeadersJSON = CloudVoice.encodeHeaderRows(headerRows)
        }
        switch extraMode {
        case .keyValue:
            let protected = CloudVoice.protectedExtraKeys(for: provider)
            let filtered = extraRows.filter { row in
                let k = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
                return !k.isEmpty && !protected.contains(k.lowercased())
            }
            out.extraBodyJSON = CloudVoice.encodeExtraParamRows(filtered)
            jsonError = false
        case .json:
            let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CloudVoice.parseJSONObject(trimmed) != nil else {
                jsonError = true
                return nil
            }
            jsonError = false
            out.extraBodyJSON = trimmed
        }
        return out
    }

    private func resetDraft() {
        if mode == .local {
            draft.responseFormat = .auto
            draft.languageMode = .off
            draft.customLanguage = ""
            draft.customHeadersJSON = ""
            headerRows = []
        }
        draft.extraBodyJSON = ""
        extraRows = []
        rawJSON = ""
        jsonError = false
        previewPhase = .idle
    }

    private func runPreview() {
        guard let effective = buildEffectiveDraft() else { return }
        previewTask?.cancel()
        Voices.stopPreview()
        Voices.claimPreviewAudio()
        previewPhase = .running
        let p = provider
        let u = draftURL
        let k = draftKey
        previewTask = Task {
            do {
                let result = try await CloudVoice.testDraftPreview(
                    provider: p,
                    params: effective,
                    draftURL: u,
                    draftKey: k
                )
                guard !Task.isCancelled else { return }
                Previewer.shared.play(result.speech, id: "draft-preview-\(p.rawValue)")
                previewPhase = .ok(String(localized: "试听通过 · \(result.format) · \(result.elapsedMs) ms"))
            } catch is CancellationError {
                previewPhase = .idle
            } catch {
                guard !Task.isCancelled else { return }
                previewPhase = .failed(Library.userMessage(for: error, fallback: String(localized: "试听失败，请重试或切换其他声音")))
            }
        }
    }

    private func cleanupPreview() {
        previewTask?.cancel()
        previewTask = nil
        Voices.stopPreview()
    }

    private func saveAndClose() {
        guard let effective = buildEffectiveDraft() else { return }
        provider.saveLocalAdvancedParams(effective)
        onSaved()
        dismiss()
    }
}

#if os(macOS)
// MARK: - The right column (macOS)

struct ListeningInspector: View {
    private var focus: ListeningFocus { .shared }
    private var log: SettingsLog { .shared }

    var body: some View {
        let _ = focus.tick
        let _ = log.entries
        let explicit = focus.explicitConfigSource
        VStack(alignment: .leading, spacing: 10) {
            if let last = log.entries.first, last.undone != true,
               case .defaults(let key, _)? = last.undo,
               VoiceBook.allCases.contains(where: { $0.key == key }),
               Date.now.timeIntervalSince(last.date) < 600 {
                HStack(spacing: 8) {
                    Text("已将 \(last.from) 切换为 \(last.to)")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    VoiceUndoButton {
                        log.undo(last)
                        focus.tick &+= 1
                    }
                    .fixedSize()
                    .layoutPriority(1)
                }
                .padding(.horizontal, 16)
            }
            if let target = explicit {
                if focus.source == nil {
                    Button {
                        withAnimation(YYMotion.quick) { focus.clearExplicitConfig() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.yy(size: 10, weight: .semibold))
                            Text("朗读声音")
                                .font(.yy(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(YYColor.t2)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 18)
                }
                Group {
                    if case .cloud(let p) = target, p.isSetUp {
                        CloudVoicePanel(provider: p)
                    } else if target.isLocalEngine {
                        MacVoicePanel(explicitSource: target)
                    } else {
                        MacVoicePanel(explicitSource: .mac)
                    }
                }
                .id(target)
                .transition(.opacity.combined(with: .offset(y: 3)))
            } else {
                ListeningVoicesOverview()
                    .transition(.opacity.combined(with: .offset(y: 3)))
            }
        }
    }
}

/// 朗读首页右侧栏：列出所有已配置语种的当前声音与声音来源，支持逐一按当前语速试听及点击跳转来源。
private struct ListeningVoicesOverview: View {
    @AppStorage("player.rate") private var rate = 1.0
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let _ = focus.tick
        let books = VoiceBook.displayedReads
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("朗读声音")
                    .font(.yy(size: 13.5, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 4)
                Text(YYPlaybackRate.label(rate == 0 ? 1 : rate))
                    .font(.yy(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.horizontal, 4)

            PanelCard {
                ForEach(books) { book in
                    ListeningOverviewRow(book: book)
                }
            }

            PanelHint(String(localized: "按书籍语言自动匹配对应声音；点击任意一行可进入来源更换声音或调整配置。"))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}

private struct ListeningOverviewRow: View {
    let book: VoiceBook
    @AppStorage("player.rate") private var rate = 1.0
    @State private var hoveringRow = false
    @State private var hoveringPlay = false
    private var focus: ListeningFocus { .shared }
    private var preview: PreviewState { .shared }

    var body: some View {
        let _ = focus.tick
        if let voice = book.current {
            let source = VoiceSource.of(voice)
            let isThisRow = preview.voiceID == voice.id && (focus.listeningBook == nil || focus.listeningBook == book)
            let loading = isThisRow && preview.started == nil
            let playing = isThisRow && preview.started != nil
            let failed = preview.failedID == voice.id && (focus.listeningBook == nil || focus.listeningBook == book)
            let line = focus.line(book)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(YYMotion.standard) {
                            focus.selectBook(book)
                            focus.open(source)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            VoiceAvatar(voice: voice, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(voice.name)
                                        .font(.yy(size: 13, weight: .semibold))
                                        .foregroundStyle(YYColor.t1)
                                        .lineLimit(1)
                                    Text(book.title)
                                        .font(.yy(size: 10, weight: .medium))
                                        .foregroundStyle(YYColor.t2)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(YYColor.t1.opacity(0.065), in: .capsule)
                                        .fixedSize()
                                }
                                HStack(spacing: 4) {
                                    Text(source.title)
                                        .font(.yy(size: 11))
                                        .foregroundStyle(YYColor.t3)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.yy(size: 8.5, weight: .semibold))
                                        .foregroundStyle(YYColor.t3.opacity(hoveringRow ? 0.9 : 0.45))
                                }
                            }
                            Spacer(minLength: 4)
                        }
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    Button {
                        if isThisRow {
                            focus.listeningBook = nil
                            Voices.stopPreview()
                        } else {
                            focus.listen(voice, text: line, book: book)
                        }
                    } label: {
                        Group {
                            if loading {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.7)
                                    .tint(YYColor.t2)
                            } else if playing {
                                Image(systemName: "stop.fill")
                                    .font(.yy(size: 8.5))
                                    .foregroundStyle(YYColor.card)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.yy(size: 9))
                                    .offset(x: 0.8)
                                    .foregroundStyle(YYColor.t1)
                            }
                        }
                        .frame(width: 28, height: 28)
                        .background(
                            playing ? YYColor.t1 : (hoveringPlay ? YYColor.inset : YYColor.bg),
                            in: .circle
                        )
                        .overlay(
                            Circle().strokeBorder(playing ? .clear : YYColor.line, lineWidth: 0.5)
                        )
                        .animation(YYMotion.quick, value: playing)
                        .animation(YYMotion.quick, value: loading)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.93))
                    .onHover { hoveringPlay = $0 }
                    .help(playing ? String(localized: "停止试听") : String(localized: "试听"))
                    .accessibilityLabel(loading ? String(localized: "准备中") : playing ? String(localized: "停止试听") : String(localized: "试听"))
                }
                .padding(.horizontal, 10)
                .background(hoveringRow ? YYColor.t1.opacity(0.03) : .clear, in: .rect(cornerRadius: 8))
                .onHover { hoveringRow = $0 }
                .animation(YYMotion.quick, value: hoveringRow)

                if playing {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !playing)) { t in
                        let p = preview.progress(at: t.date) ?? 0
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(YYColor.line)
                                        Capsule()
                                            .fill(YYTint.standard.accent)
                                            .frame(width: max(2, geo.size.width * p))
                                    }
                                }
                                .frame(height: 2.5)
                                Text("\(VoiceBubble.seconds(line, rate: rate == 0 ? 1 : rate))″")
                                    .font(.yy(size: 10.5))
                                    .monospacedDigit()
                                    .foregroundStyle(YYColor.t3)
                            }
                            Text(litSentence(line, count: Int((p * Double(line.count)).rounded(.up))))
                                .font(.custom("Songti SC", size: 12))
                                .lineSpacing(4)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 2)
                        .padding(.bottom, 9)
                    }
                    .transition(.opacity.combined(with: .offset(y: -2)))
                } else if failed {
                    Text(preview.failedMessage ?? String(localized: "试听暂不可用，请检查网络或稍后再试"))
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.danger)
                        .lineLimit(2)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                }
            }
            .animation(YYMotion.quick, value: playing)
            .animation(YYMotion.quick, value: failed)
        } else {
            Button {
                if let fallback = VoiceSource.active().first {
                    withAnimation(YYMotion.standard) {
                        focus.selectBook(book)
                        focus.open(fallback)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(book.title)
                        .font(.yy(size: 12.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer(minLength: 6)
                    Text("未选择")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 9.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 42)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func litSentence(_ text: String, count: Int) -> AttributedString {
        var a = AttributedString(text)
        a.foregroundColor = YYColor.t3
        let end = a.characters.index(a.startIndex, offsetBy: min(max(0, count), a.characters.count))
        a[a.startIndex ..< end].foregroundColor = YYColor.t1
        return a
    }
}

/// ↶ 撤销切换 ⌘Z capsule surfaced quietly right after a voice switch.
private struct VoiceUndoButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold))
                Text("撤销切换").font(.yy(size: 11.5, weight: .medium))
                Text("⌘Z").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
            }
            .foregroundStyle(YYColor.t1)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(YYColor.card, in: .capsule)
            .ring(hovering ? YYColor.t3 : YYColor.line, radius: 13)
            .spreadShadow(Color(yy: YYRGBA(51, 46, 41, hovering ? 0.26 : 0.2)), y: hovering ? 3 : 2, blur: hovering ? 10 : 8, spread: 3, radius: 13)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct OutLinkGlyph: View {
    var body: some View {
        SVGShape(d: "M3.5 8.5l5-5M4.5 3.5h4v4", box: 12)
            .stroke(YYColor.t2, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: 12, height: 12)
    }
}

struct MacVoicePanel: View {
    var explicitSource: VoiceSource? = nil

    private var source: VoiceSource {
        if let explicitSource, explicitSource.isLocalEngine { return explicitSource }
        if let s = ListeningFocus.shared.macPanelSource, s.isLocalEngine { return s }
        if let s = ListeningFocus.shared.source, s.isLocalEngine { return s }
        return .neutts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch source {
            case .mili:
                MacMiliVoicePanel(source: source)
            case .pokka:
                MacPokkaVoicePanel(source: source)
            case .neutts:
                MacNeuTtsVoicePanel(source: source)
            case .kokoro:
                MacKokoroVoicePanel(source: source)
            case .mac, .cloud:
                MacSystemVoicePanel(source: source)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}

private struct MacMiliVoicePanel: View {
    let source: VoiceSource

    var body: some View {
        let miliDl = MiliDownload.shared
        PanelHeader(title: source.title, detail: String(localized: "中英双语超轻量离线朗读")) {
            ServiceTile(mark: source.mark, size: 34)
        }
        PanelCard {
            PanelRow { Text("米粒 v0.3.1") } trailing: {
                if MiliModel.isInstalled {
                    HStack(spacing: 6) {
                        SettingsPill(String(localized: "已就绪"), tone: .ok)
                        Button("删除") { miliDl.remove() }.controlSize(.small)
                    }
                } else {
                    switch miliDl.phase {
                    case .downloading(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.ok)
                            Button("暂停") { miliDl.pause() }.controlSize(.small)
                        }
                    case .paused(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.t2)
                            Button("继续") { miliDl.start() }.controlSize(.small)
                        }
                    default:
                        Button("下载（约 \(MiliModel.totalMegabytesLabel)）") { miliDl.start() }.controlSize(.small)
                    }
                }
            }
            PanelRow { Text("音色") } trailing: {
                Text("3 个 · 中英双语").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
            }
        }
        PanelHint(String(localized: "约 8.5 MB 包含中英双语共享主干、3 个音色（苏晴、林溪、陆川）与多音字停顿模型，支持中英混排离线朗读。"))
    }
}

private struct MacPokkaVoicePanel: View {
    let source: VoiceSource

    var body: some View {
        let pokkaDl = PokkaDownload.shared
        PanelHeader(title: source.title, detail: String(localized: "多语种本机离线朗读与本地克隆")) {
            ServiceTile(mark: source.mark, size: 34)
        }
        PanelCard {
            PanelRow { Text("Pokka Mini（精简版）") } trailing: {
                if PokkaModel.isInstalled(.mini) {
                    HStack(spacing: 6) {
                        if PokkaModel.activeTier == .mini {
                            SettingsPill(String(localized: "当前使用"), tone: .ok)
                        } else {
                            Button("切换使用") { pokkaDl.selectTier(.mini) }.controlSize(.small)
                        }
                        Button("删除") { pokkaDl.remove(tier: .mini) }.controlSize(.small)
                    }
                } else {
                    switch pokkaDl.miniPhase {
                    case .downloading(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.ok)
                            Button("暂停") { pokkaDl.pause(tier: .mini) }.controlSize(.small)
                        }
                    case .paused(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.t2)
                            Button("继续") { pokkaDl.start(tier: .mini) }.controlSize(.small)
                        }
                    default:
                        Button("下载（约 \(PokkaModel.miniMegabytes) MB）") { pokkaDl.start(tier: .mini) }.controlSize(.small)
                    }
                }
            }
            PanelRow { Text("Pokka 标准版（含粤语）") } trailing: {
                if PokkaModel.isInstalled(.standard) {
                    HStack(spacing: 6) {
                        if PokkaModel.activeTier == .standard {
                            SettingsPill(String(localized: "当前使用"), tone: .ok)
                        } else {
                            Button("切换使用") { pokkaDl.selectTier(.standard) }.controlSize(.small)
                        }
                        Button("删除") { pokkaDl.remove(tier: .standard) }.controlSize(.small)
                    }
                } else {
                    switch pokkaDl.standardPhase {
                    case .downloading(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.ok)
                            Button("暂停") { pokkaDl.pause(tier: .standard) }.controlSize(.small)
                        }
                    case .paused(let frac):
                        HStack(spacing: 6) {
                            Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.t2)
                            Button("继续") { pokkaDl.start(tier: .standard) }.controlSize(.small)
                        }
                    default:
                        Button("下载（约 \(PokkaModel.standardMegabytes) MB）") { pokkaDl.start(tier: .standard) }.controlSize(.small)
                    }
                }
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
            }
        }
        PanelCard {
            PanelButton(systemImage: "plus.circle", tint: YYTint.standard.accent) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("克隆一个声音")
                        .font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Text("无需参考文本，自动裁剪静音并保留最多 10 秒有效语音")
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                }
                Spacer(minLength: 0)
            } action: {
                ListeningFocus.shared.showingCloneSheet = true
            }
        }
        PanelHint(String(localized: "精简版支持 15 语 30 音色（约 162 MB），标准版支持 25 语 40 音色含粤语（约 497 MB），均内置本地离线克隆能力。"))
    }
}

private struct MacNeuTtsVoicePanel: View {
    let source: VoiceSource

    var body: some View {
        let neuDl = NeuTtsDownload.shared
        PanelHeader(title: source.title, detail: String(localized: "9 语超轻量离线朗读与本地克隆")) {
            ServiceTile(mark: source.mark, size: 34)
        }
        if neuDl.runtimeAvailable || NeuTtsModel.isInstalled {
            PanelCard {
                PanelRow { Text("NeuTTS Mini 1") } trailing: {
                    SettingsPill(
                        NeuTtsModel.isInstalled
                            ? String(localized: "已就绪 · 9 语 22 音色")
                            : String(localized: "待下载 · \(NeuTtsModel.totalMegabytes) MB"),
                        tone: NeuTtsModel.isInstalled ? .ok : .warn
                    )
                }
                PanelRow { Text("费用") } trailing: {
                    Text("免费 · 不联网").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                }
                if NeuTtsModel.isInstalled {
                    PanelRow { Text("神经网络引擎加速") } trailing: {
                        switch neuDl.anePhase {
                        case .ready:
                            SettingsPill(String(localized: "已开启"), tone: .ok)
                        case .downloading(let frac):
                            HStack(spacing: 6) {
                                Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.ok)
                                Button("取消") { neuDl.cancelAne() }.controlSize(.small)
                            }
                        default:
                            Button("下载（\(NeuTtsModel.aneMegabytes) MB）") { neuDl.startAne() }.controlSize(.small)
                        }
                    }
                    PanelRow { Text("本地克隆编码器") } trailing: {
                        switch neuDl.encoderPhase {
                        case .ready:
                            SettingsPill(String(localized: "已就绪"), tone: .ok)
                        case .downloading(let frac):
                            HStack(spacing: 6) {
                                Text("\(Int((frac * 100).rounded()))%").font(.yy(size: 11)).monospacedDigit().foregroundStyle(YYColor.ok)
                                Button("取消") { neuDl.cancelEncoder() }.controlSize(.small)
                            }
                        default:
                            Button("下载（\(NeuTtsModel.encoderMegabytes) MB）") { neuDl.startEncoder() }.controlSize(.small)
                        }
                    }
                }
            }
            if !NeuTtsModel.isInstalled {
                PanelCard {
                    let isDownloading = neuDl.phase.kind == .downloading
                    PanelButton(systemImage: isDownloading ? "pause.circle" : "arrow.down.circle", tint: YYColor.ok) {
                        switch neuDl.phase {
                        case .downloading(let frac):
                            Text("正在下载 NeuTTS 离线语音 \(Int((frac * 100).rounded()))%").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 8)
                            ProgressView().controlSize(.mini)
                            Button("暂停") { neuDl.pause() }.controlSize(.small)
                        case .paused(let frac):
                            Text("已暂停 \(Int((frac * 100).rounded()))% · 点击继续下载").foregroundStyle(YYColor.t1)
                            Spacer(minLength: 8)
                            Button("取消") { neuDl.cancel() }.controlSize(.small)
                        default:
                            Text("下载 NeuTTS 离线语音（\(NeuTtsModel.totalMegabytes) MB）").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 0)
                        }
                    } action: {
                        if isDownloading { neuDl.pause() } else { neuDl.start() }
                    }
                }
            }
        } else {
            PanelCard {
                PanelRow { Text("NeuTTS Mini 1") } trailing: {
                    SettingsPill(String(localized: "待内置原生引擎"), tone: .quiet)
                }
                PanelRow { Text("费用") } trailing: {
                    Text("免费 · 不联网").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                }
            }
        }
        PanelCard {
            PanelButton(systemImage: "plus.circle", tint: YYTint.standard.accent) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("克隆一个声音")
                        .font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Text("录制 8 秒人声，全程本地处理")
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                }
                Spacer(minLength: 0)
            } action: {
                ListeningFocus.shared.showingCloneSheet = true
            }
        }
        PanelHint(String(localized: "支持中、英、日、韩、法、德、西、意、葡 9 语超低延迟离线流式朗读，并可在本地 8 秒离线克隆人声。"))
    }
}

private struct MacKokoroVoicePanel: View {
    let source: VoiceSource

    var body: some View {
        let kokoroDl = KokoroDownload.shared
        let _ = kokoroDl.phase
        PanelHeader(title: source.title, detail: String(localized: "跨端轻量离线朗读语音")) {
            ServiceTile(mark: source.mark, size: 34)
        }
        PanelCard {
            PanelRow { Text("Kokoro 引擎") } trailing: {
                SettingsPill(KokoroModel.isInstalled ? String(localized: "已就绪 · \(KokoroModel.fallbackSpeakers.count) 音色") : String(localized: "待下载 · \(KokoroModel.totalMegabytes) MB"),
                             tone: KokoroModel.isInstalled ? .ok : .warn)
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
            }
        }
        if !KokoroModel.isInstalled {
            PanelCard {
                let isDownloading = kokoroDl.phase.kind == .downloading
                PanelButton(systemImage: isDownloading ? "pause.circle" : "arrow.down.circle", tint: YYColor.ok) {
                    switch kokoroDl.phase {
                    case .downloading(let frac):
                        Text("正在下载离线语音 \(Int((frac * 100).rounded()))%").foregroundStyle(YYColor.ok)
                        Spacer(minLength: 8)
                        ProgressView().controlSize(.mini)
                        Button("暂停") { kokoroDl.pause() }.controlSize(.small)
                    case .paused(let frac):
                        Text("已暂停 \(Int((frac * 100).rounded()))% · 点击继续下载").foregroundStyle(YYColor.t1)
                        Spacer(minLength: 8)
                        Button("取消") { kokoroDl.cancel() }.controlSize(.small)
                    default:
                        Text("下载 Kokoro 离线语音（\(KokoroModel.totalMegabytes) MB）").foregroundStyle(YYColor.ok)
                        Spacer(minLength: 0)
                    }
                } action: {
                    if isDownloading { kokoroDl.pause() } else { kokoroDl.start() }
                }
            }
        }
        PanelHint(String(localized: "轻量级离线朗读语音，无需联网即可自然朗读中英文书籍。"))
    }
}

private struct MacSystemVoicePanel: View {
    let source: VoiceSource

    var body: some View {
        PanelHeader(title: source.title, detail: String(localized: "系统自带 · 免下载离线朗读")) {
            ServiceTile(mark: source.mark, size: 34)
        }
        PanelCard {
            PanelRow { Text("声音") } trailing: {
                Text("共 \(source.voiceCount) 个").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
            }
            PanelRow { Text("费用") } trailing: {
                Text("免费 · 不联网").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
            }
        }
        PanelCard {
            PanelButton {
                OutLinkGlyph()
                Text("下载更多系统声音").foregroundStyle(YYColor.t1)
                Spacer(minLength: 0)
            } action: {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!)
            }
        }
        PanelHint(String(localized: "直接调用这台 Mac 的系统语音，无需下载额外模型；可在系统设置「辅助功能 › 朗读内容」中下载更多音色。"))
    }
}

/// Sheet form to configure and connect a new voice source (matches 书伴's `MacProviderForm`).
/// Only enters the main 声音来源 list once connection succeeds; ‹ returns to the catalog, × cancels cleanly.
private struct MacVoiceProviderForm: View {
    let provider: CloudVoice.Provider
    let back: (() -> Void)?
    let close: () -> Void
    let done: () -> Void
    @State private var key = ""
    @State private var appID = UserDefaults.standard.string(forKey: CloudVoice.Provider.volcAppIDName) ?? ""
    @State private var region = CloudVoice.Provider.region
    @State private var url = ""
    @State private var model = ""
    @State private var customName = ""
    @State private var connect = AutoConnect()

    var body: some View {
        let step = provider.keyStep
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: YYUI.s(6)) {
                if let back {
                    Button(action: back) {
                        Image(systemName: "chevron.left").font(YYUI.font(11, .semibold)).foregroundStyle(YYColor.t2)
                            .frame(width: YYUI.s(20), height: YYUI.s(26))
                            .contentShape(Rectangle().inset(by: -8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("返回"))
                }
                ServiceTile(mark: .cloud(provider), size: 22)
                YYSheetHeader(
                    title: provider == .local ? String(localized: "自定义语音接口") : provider.title,
                    subtitle: String(localized: "朗读"),
                    close: close
                )
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(provider.blurb)
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t3)
                        .padding(.horizontal, 2)

                    if provider.isFreeOnline {
                        PanelCard {
                            PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                                Text("开启 \(provider.title)").foregroundStyle(YYColor.ok)
                                Spacer(minLength: 8)
                                if connect.busy { ProgressView().controlSize(.mini) }
                            } action: {
                                let p = provider
                                connect.start(String(localized: "正在检查在线语音线路…"), delay: .zero) {
                                    try await p.tryFree()
                                } done: {
                                    done()
                                }
                            }
                        }
                    } else if provider.isLocal {
                        PanelCard {
                            if provider == .local {
                                PanelField(label: String(localized: "名称"), text: $customName, prompt: String(localized: "比如 本机 Kokoro"), mono: false)
                            }
                            PanelField(label: String(localized: "地址"), text: $url, prompt: provider.urlHint, bad: connect.failed, autofocus: true, submit: { attemptLocal(now: true) })
                            PanelField(label: String(localized: "模型"), text: $model, prompt: CloudVoice.isFishTtsEndpoint(url) ? CloudVoice.defaultFishModel : provider.defaultModel, submit: { attemptLocal(now: true) })
                            PanelField(label: String(localized: "密钥"), text: $key, prompt: provider.keyHint, secure: true, submit: { attemptLocal(now: true) })
                            PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                                Text("连接并获取音色").foregroundStyle(YYColor.ok)
                                Spacer(minLength: 8)
                                if connect.busy {
                                    ProgressView().controlSize(.mini)
                                } else if !localFilled {
                                    Text("未填写完整").font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                                }
                            } action: {
                                guard localFilled, !connect.busy else { return }
                                attemptLocal(now: true)
                            }
                            .opacity(localFilled || connect.busy ? 1 : 0.6)
                        }
                        if !CloudVoice.isFishTtsEndpoint(url) {
                            LocalAdvancedParamsSection(provider: provider, mode: .local, draftURL: url, draftKey: key) {}
                        }
                    } else {
                        if let shared = provider.companionSharedKey {
                            PanelCard {
                                PanelButton(systemImage: "key.fill", tint: YYColor.ok) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("复用「书伴」密钥").font(.yy(size: 12.5, weight: .medium)).foregroundStyle(YYColor.ok).lineLimit(1)
                                        Text(CloudVoice.Provider.mask(shared)).font(.yy(size: 10.5, design: .monospaced)).foregroundStyle(YYColor.t3)
                                    }
                                    Spacer(minLength: 6)
                                    if connect.busy { ProgressView().controlSize(.mini) }
                                } action: {
                                    key = shared
                                    attemptCloud(now: true)
                                }
                            }
                            PanelLabel(String(localized: "或粘贴已有密钥"))
                        }
                        PanelCard {
                            if provider == .azure { RegionRow(region: $region) }
                            if provider == .fish { FishModelRow(provider: provider, model: $model) }
                            if provider == .volcengine {
                                PanelField(label: "AppID", text: $appID, prompt: String(localized: "应用 AppID"),
                                           autofocus: true, submit: { attemptCloud(now: true) })
                            }
                            PanelField(label: provider == .volcengine ? String(localized: "访问令牌") : String(localized: "密钥"),
                                       text: $key,
                                       prompt: provider == .azure ? String(localized: "密钥 1") : (provider == .volcengine ? String(localized: "Access Token") : provider.keyHint),
                                       secure: true, bad: connect.failed,
                                       autofocus: provider.companionSharedKey == nil && provider != .volcengine,
                                       submit: { attemptCloud(now: true) })
                            PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
                                Text("检查并添加").foregroundStyle(YYColor.ok)
                                Spacer(minLength: 8)
                                if connect.busy {
                                    ProgressView().controlSize(.mini)
                                } else if !cloudFilled {
                                    Text(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                         ? String(localized: "请先填写密钥")
                                         : String(localized: "未填写完整"))
                                        .font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                                }
                            } action: {
                                guard cloudFilled, !connect.busy else { return }
                                attemptCloud(now: true)
                            }
                            .opacity(cloudFilled || connect.busy ? 1 : 0.6)
                        }
                    }

                    AutoConnectStatus(connect: connect)
                    PanelCard {
                        PanelButton {
                            OutLinkGlyph()
                            Text(step.title).foregroundStyle(YYColor.t1)
                            Spacer(minLength: 0)
                        } action: { NSWorkspace.shared.open(step.url) }
                    }
                    PanelHint(step.detail + (provider.isLocal || provider.isFreeOnline ? "" : String(localized: "。API 密钥仅保存在本机，调用费用由服务商直接结算。")))
                }
                .padding(.horizontal, 1)
                .padding(.top, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear {
            if provider.isLocal {
                url = provider.savedURL
                model = provider.savedModel
                if provider == .local { customName = UserDefaults.standard.string(forKey: "tts.local.title") ?? "" }
            } else if provider == .fish {
                model = CloudVoice.resolveFishTtsModel(for: provider)
            }
        }
        .onDisappear { connect.reset() }
        .onChange(of: key) { if !provider.isLocal && !provider.isFreeOnline { attemptCloud(now: false) } }
        .onChange(of: region) { if !provider.isLocal && !provider.isFreeOnline && !key.isEmpty { attemptCloud(now: true) } }
    }

    private var cloudFilled: Bool {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return false }
        if provider == .volcengine, !k.contains("|") {
            return !appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    private var localFilled: Bool {
        !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func attemptCloud(now: Bool) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard now ? !k.isEmpty : AutoConnect.looksLikeKey(k) else { connect.reset(); return }
        if provider == .volcengine, !k.contains("|"), appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !now { return }
        }
        let p = provider
        let r: String? = provider == .azure ? region : nil
        let a: String? = provider == .volcengine ? appID : nil
        let m: String? = provider == .fish ? model : nil
        connect.start(String(localized: "正在连接 \(p.title)…"), delay: now ? .zero : .milliseconds(600)) {
            try await p.tryKey(k, region: r, appID: a, model: m)
        } done: {
            done()
        }
    }

    private func attemptLocal(now: Bool) {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard now ? !u.isEmpty : AutoConnect.looksLikeAddress(u) else { connect.reset(); return }
        let p = provider, m = model, k = key, n = customName
        connect.start(String(localized: "正在探测 \(p.title)…"), delay: now ? .zero : .milliseconds(600)) {
            try await p.tryLocal(url: u, model: m, key: k, customTitle: n)
        } done: {
            done()
        }
    }
}

private struct RegionRow: View {
    @Binding var region: String

    var body: some View {
        PanelRow { Text("区域") } trailing: {
            let currentTitle = CloudVoice.Provider.regions.first { $0.id == region }.map { "\($0.name) · \($0.id)" } ?? region
            YYPaperDropdown(
                entries: CloudVoice.Provider.regions.map { r in
                    .option(id: r.id, title: r.name, detail: r.id, selected: r.id == region) {
                        region = r.id
                    }
                },
                align: .trailing,
                minWidth: 210
            ) {
                YYPaperPickerLabel(title: currentTitle, compact: true)
            }
        }
    }
}

private struct FishModelRow: View {
    let provider: CloudVoice.Provider
    @Binding var model: String
    var onCommit: ((String) -> Void)?
    @State private var editingCustom = false
    @State private var draft = ""

    var body: some View {
        let options = CloudVoice.availableFishModels(for: provider)
        let active = CloudVoice.normalizeFishTtsModel(model)
        if editingCustom {
            PanelField(
                label: String(localized: "模型"),
                text: $draft,
                prompt: CloudVoice.defaultFishModel,
                autofocus: true,
                submit: commitCustom,
                cancel: { editingCustom = false }
            )
        } else {
            PanelRow { Text("模型") } trailing: {
                let entries: [YYPaperDropdownEntry] = options.map { id in
                    .option(
                        id: id,
                        title: CloudVoice.fishModelDisplayName(id),
                        detail: id == CloudVoice.defaultFishModel ? String(localized: "推荐") : nil,
                        selected: id.caseInsensitiveCompare(active) == .orderedSame
                    ) {
                        model = id
                        onCommit?(id)
                    }
                } + [
                    .divider(id: "fish-custom-div"),
                    .option(id: "fish-custom", title: String(localized: "自定义模型 ID…")) {
                        draft = active
                        editingCustom = true
                    },
                ]
                YYPaperDropdown(entries: entries, align: .trailing, minWidth: 184) {
                    YYPaperPickerLabel(title: CloudVoice.fishModelDisplayName(active), compact: true)
                }
            }
        }
    }

    private func commitCustom() {
        let normalized = CloudVoice.normalizeFishTtsModel(draft)
        model = normalized
        editingCustom = false
        onCommit?(normalized)
    }
}

/// One connected service: Key or Local endpoint, proactive health status, 检查连接, 断开.
struct CloudVoicePanel: View {
    let provider: CloudVoice.Provider
    @State private var editing = false
    @State private var key = ""
    @State private var appID = UserDefaults.standard.string(forKey: CloudVoice.Provider.volcAppIDName) ?? ""
    @State private var url = ""
    @State private var model = ""
    @State private var customName = ""
    @State private var region = CloudVoice.Provider.region
    @State private var connect = AutoConnect()
    @State private var check = AutoConnect()
    @State private var confirming: YYConfirm?
    private var focus: ListeningFocus { .shared }

    var body: some View {
        let _ = focus.tick
        let localLive = !provider.isLocal || LocalVoiceProbe.shared.isLive(provider)
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: provider.title, detail: provider.inUse ? String(localized: "当前使用") : provider.account) {
                ServiceTile(mark: .cloud(provider), size: 34)
            }
            PanelCard {
                if provider.isFreeOnline {
                    PanelRow { Text("模式") } trailing: {
                        SettingsPill(String(localized: "免密钥 · 零配置"), tone: .ok)
                    }
                    if editing {
                        PanelField(label: String(localized: "线路"), text: $url, prompt: String(localized: "留空用默认直连线路，或填 /v1 兼容地址"), autofocus: true, submit: saveFree, cancel: stopEditing)
                        PanelButton(systemImage: "checkmark", tint: YYColor.ok) {
                            Text("保存线路").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 0)
                        } action: { saveFree() }
                    } else {
                        PanelButton {
                            Text("线路").fixedSize()
                            Spacer(minLength: 8)
                            Text(provider.endpointHost)
                                .font(.yy(size: 11, design: .monospaced)).foregroundStyle(YYColor.t2).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.right").font(.yy(size: 9.5, weight: .semibold)).foregroundStyle(YYColor.t3)
                        } action: {
                            url = UserDefaults.standard.string(forKey: provider.urlName) ?? ""
                            editing = true
                        }
                    }
                } else if provider.isLocal {
                    if editing {
                        if provider == .local {
                            PanelField(label: String(localized: "名称"), text: $customName, prompt: String(localized: "比如 本机 Kokoro"), mono: false, submit: saveLocal, cancel: stopEditing)
                        }
                        PanelField(label: String(localized: "地址"), text: $url, prompt: provider.urlHint, autofocus: true, submit: saveLocal, cancel: stopEditing)
                        PanelField(label: String(localized: "模型"), text: $model, prompt: CloudVoice.isFishTtsEndpoint(url) ? CloudVoice.defaultFishModel : provider.defaultModel, submit: saveLocal, cancel: stopEditing)
                        PanelField(label: String(localized: "密钥"), text: $key, prompt: provider.keyHint, secure: true, submit: saveLocal, cancel: stopEditing)
                        PanelButton(systemImage: "checkmark", tint: YYColor.ok) {
                            Text("保存并重连").foregroundStyle(YYColor.ok)
                            Spacer(minLength: 0)
                        } action: { saveLocal() }
                    } else {
                        PanelButton {
                            Text("地址").fixedSize()
                            Spacer(minLength: 8)
                            Text(provider.savedURL)
                                .font(.yy(size: 11, design: .monospaced)).foregroundStyle(YYColor.t2).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.right").font(.yy(size: 9.5, weight: .semibold)).foregroundStyle(YYColor.t3)
                        } action: {
                            customName = UserDefaults.standard.string(forKey: "tts.local.title") ?? ""
                            url = provider.savedURL
                            model = provider.savedModel
                            key = provider.key ?? ""
                            editing = true
                        }
                        PanelRow { Text("状态").fixedSize() } trailing: {
                            SettingsPill(localLive ? String(localized: "运行中") : String(localized: "服务未启动"), tone: localLive ? .ok : .warn)
                        }
                        PanelRow { Text("模型").fixedSize() } trailing: {
                            Text(provider.savedModel).font(.yy(size: 11.5, design: .monospaced)).foregroundStyle(YYColor.t2).lineLimit(1).truncationMode(.middle)
                        }
                    }
                } else {
                    if editing {
                        if provider == .volcengine {
                            PanelField(label: "AppID", text: $appID, prompt: String(localized: "应用 AppID"), submit: { attempt(now: true) }, cancel: stopEditing)
                        }
                        PanelField(label: provider == .volcengine ? String(localized: "访问令牌") : String(localized: "密钥"),
                                   text: $key, prompt: String(localized: "粘贴新密钥"), secure: true, bad: connect.failed,
                                   autofocus: true, submit: { attempt(now: true) }, cancel: stopEditing,
                                   blur: { if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { stopEditing() } })
                    } else {
                        if provider == .volcengine, let savedApp = UserDefaults.standard.string(forKey: CloudVoice.Provider.volcAppIDName), !savedApp.isEmpty {
                            PanelRow { Text(verbatim: "AppID") } trailing: {
                                Text(savedApp).font(.yy(size: 11.5, design: .monospaced)).foregroundStyle(YYColor.t2)
                            }
                        }
                        PanelButton {
                            Text(provider == .volcengine ? String(localized: "访问令牌") : String(localized: "密钥"))
                            Spacer(minLength: 8)
                            Text(provider.maskedKey)
                                .font(.yy(size: 12, design: .monospaced)).foregroundStyle(YYColor.t2).lineLimit(1)
                            Image(systemName: "chevron.right").font(.yy(size: 9.5, weight: .semibold)).foregroundStyle(YYColor.t3)
                        } action: { editing = true }
                        .help(Text("更换密钥"))
                    }
                    if provider == .azure { RegionRow(region: $region) }
                    if provider == .fish {
                        FishModelRow(provider: provider, model: $model) { chosen in
                            UserDefaults.standard.set(chosen, forKey: provider.modelName)
                            focus.reload()
                        }
                    }
                }
                PanelRow { Text("声音") } trailing: {
                    if CloudVoice.isFishProvider(provider) {
                        let meta = CloudVoice.fishCatalogMeta(for: provider)
                        if meta.total > 0 {
                            Text("已加载 \(provider.voiceCount) / 社区 \(meta.total)").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                        } else {
                            Text("共 \(provider.voiceCount) 个").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                        }
                    } else {
                        Text("共 \(provider.voiceCount) 个").font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                    }
                }
            }
            if editing {
                AutoConnectStatus(connect: connect)
                if case .idle = connect.phase, !provider.isLocal, !provider.isFreeOnline {
                    PanelHint(String(localized: "粘贴后自动验证，有效才会替换；按 Esc 取消"))
                }
            }
            PanelCard {
                checkRow
                if CloudVoice.isFishProvider(provider) {
                    FishLoadMoreRow(provider: provider) { focus.reload() }
                }
            }
            if CloudVoice.isFishProvider(provider) {
                FishCustomVoicesSection(provider: provider) { focus.reload() }
            } else if provider.isLocal {
                VoicePreferencesSection(provider: provider, reloadTick: focus.tick) { focus.reload() }
                LocalCustomVoicesSection(provider: provider) { focus.reload() }
                LocalAdvancedParamsSection(provider: provider, mode: .local) { focus.reload() }
            } else if provider.supportsCloudCustomAndAdvanced {
                VoicePreferencesSection(provider: provider, reloadTick: focus.tick) { focus.reload() }
                LocalCustomVoicesSection(provider: provider) { focus.reload() }
                LocalAdvancedParamsSection(provider: provider, mode: .cloud) { focus.reload() }
            }
            PanelCard {
                PanelButton(tint: YYColor.danger, destructive: true) {
                    Text(provider.isFreeOnline ? String(localized: "隐藏 \(provider.title)") : String(localized: "断开 \(provider.title)"))
                } action: {
                    confirming = YYConfirm(
                        title: provider.isFreeOnline ? String(localized: "隐藏 \(provider.title)？") : String(localized: "断开 \(provider.title)？"),
                        message: provider.isFreeOnline
                            ? String(localized: "隐藏后可在「添加声音来源」随时重新开启；正在使用该来源的书籍将切回本地语音。")
                            : (provider.isLocal
                                ? String(localized: "断开后将不再显示在列表中；使用该服务音色的书籍将切回本地自带音色。")
                                : String(localized: "将同时移除 API 密钥；使用该服务音色的书籍将切回本地音色。")),
                        button: provider.isFreeOnline ? String(localized: "隐藏") : String(localized: "断开")
                    ) {
                        provider.remove()
                        focus.page = nil
                        if focus.source == .cloud(provider) { focus.close() }
                        focus.reload()
                    }
                }
            }
            .yyConfirm($confirming)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .onAppear {
            if provider == .fish {
                model = CloudVoice.resolveFishTtsModel(for: provider)
            }
        }
        .onChange(of: key) { if !provider.isLocal && !provider.isFreeOnline { attempt(now: false) } }
        .onChange(of: region) {
            guard !provider.isLocal, !provider.isFreeOnline, let k = provider.key else { return }
            let p = provider, r = region
            check.start("", delay: .zero) { try await p.tryKey(k, region: r) } done: { focus.reload() }
        }
    }

    private func stopEditing() {
        editing = false
        key = ""
        connect.reset()
    }

    private func saveFree() {
        let p = provider, u = url
        connect.start(String(localized: "正在验证在线线路…"), delay: .zero) {
            try await p.tryFree(customURL: u)
        } done: {
            stopEditing()
            focus.reload()
        }
    }

    private func saveLocal() {
        let p = provider, u = url, m = model, k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if p == .local {
            let cleanName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanName.isEmpty {
                UserDefaults.standard.removeObject(forKey: "tts.local.title")
            } else {
                UserDefaults.standard.set(cleanName, forKey: "tts.local.title")
            }
        }
        connect.start(String(localized: "正在重连 \(p.title)…"), delay: .zero) {
            try await p.tryLocal(url: u, model: m, key: k)
        } done: {
            stopEditing()
            focus.reload()
        }
    }

    private func attempt(now: Bool) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard now ? !k.isEmpty : AutoConnect.looksLikeKey(k) else { connect.reset(); return }
        if provider == .volcengine, !k.contains("|"), appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !now {
            return
        }
        let p = provider
        let r: String? = provider == .azure ? region : nil
        let a: String? = provider == .volcengine ? appID : nil
        let m: String? = provider == .fish ? model : nil
        connect.start(String(localized: "正在验证新密钥…"), delay: now ? .zero : .milliseconds(600)) {
            try await p.tryKey(k, region: r, appID: a, model: m)
        } done: {
            stopEditing()
            focus.reload()
        }
    }

    private var checkRow: some View {
        PanelButton(systemImage: "waveform.path.ecg", tint: YYColor.ok) {
            Text(provider.isLocal ? "刷新音色与状态" : (provider == .fish ? "刷新音色与模型" : "检查连接")).foregroundStyle(YYColor.ok)
            Spacer(minLength: 8)
            switch check.phase {
            case .idle: EmptyView()
            case .checking: ProgressView().controlSize(.mini)
            case .ok: SettingsPill(String(localized: "正常 · \(provider.voiceCount) 个音色"), tone: .ok)
            case .failed(let why):
                Text(why).font(.yy(size: 11)).foregroundStyle(YYColor.danger).lineLimit(2).multilineTextAlignment(.trailing)
            }
        } action: {
            guard !check.busy else { return }
            let p = provider
            if p.isFreeOnline {
                check.start("", delay: .zero) {
                    try await p.tryFree()
                } done: { focus.reload() }
            } else if p.isLocal {
                check.start("", delay: .zero) {
                    try await p.tryLocal(url: p.savedURL, model: p.savedModel, key: p.key ?? "")
                } done: { focus.reload() }
            } else if let k = p.key {
                let r: String? = p == .azure ? region : nil
                let a: String? = p == .volcengine ? UserDefaults.standard.string(forKey: CloudVoice.Provider.volcAppIDName) : nil
                let m: String? = p == .fish ? CloudVoice.resolveFishTtsModel(for: p) : nil
                check.start("", delay: .zero) { try await p.tryKey(k, region: r, appID: a, model: m) } done: { focus.reload() }
            }
        }
    }
}
#endif
