import AVFoundation
import CryptoKit
import Foundation
import os
import YuyueCore

/// 外部语音来源：支持国内主流语音云（小米 MiMo、硅基流动、阿里云百炼、MiniMax）、国际语音云（微软 Azure、
/// OpenAI、ElevenLabs），以及本机/局域网开源语音服务（VoiceStudio、Voicebox、mlx-audio / Speaches /
/// Kokoro / unspeech 等任意 OpenAI `/v1/audio/speech` 兼容接口）。
///
/// 已合成的句子按「音色 + 文本 + 语气」持久缓存在本机，复听或离线重放零延迟、不重复计费。
nonisolated final class CloudVoice: Voice, @unchecked Sendable {
    enum Group: CaseIterable, Sendable {
        case domestic, global, local

        var title: String {
            switch self {
            case .domestic: String(localized: "国内服务")
            case .global: String(localized: "国际服务")
            case .local: String(localized: "本机与局域网")
            }
        }
    }

    enum Provider: String, CaseIterable, Identifiable, Sendable {
        case edge
        case free
        case volcengine
        case xiaomi
        case moss
        case siliconflow
        case dashscope
        case minimax
        case fish
        case gemini
        case azure
        case openai
        case elevenlabs
        case deepgram
        case voicestudio
        case voicebox
        case mlxaudio
        case speaches
        case local

        var id: String { rawValue }

        var group: Group {
            switch self {
            case .free, .volcengine, .xiaomi, .moss, .siliconflow, .dashscope, .minimax: .domestic
            case .edge, .fish, .gemini, .azure, .openai, .elevenlabs, .deepgram: .global
            case .voicestudio, .voicebox, .mlxaudio, .speaches, .local: .local
            }
        }

        var isLocal: Bool { group == .local }
        var isFreeOnline: Bool { self == .edge || self == .free }
        var isPaidCloud: Bool { !isLocal && !isFreeOnline }
        var needsKey: Bool { !isLocal && !isFreeOnline }

        /// Paid cloud providers supporting manual custom voices and cloud advanced request parameters.
        /// Fish Audio keeps its dedicated `FishCustomVoicesSection` & model picker;
        /// Tier 3 (`edge`, `free`, `azure`, `deepgram`) stays untouched.
        var supportsCloudCustomAndAdvanced: Bool {
            switch self {
            case .openai, .minimax, .dashscope, .volcengine, .siliconflow, .elevenlabs, .gemini, .moss, .xiaomi:
                true
            default:
                false
            }
        }

        /// Paid cloud providers whose API accepts natural-language reading instructions.
        var supportsCloudInstructions: Bool {
            switch self {
            case .openai, .moss, .dashscope, .gemini, .xiaomi, .volcengine:
                true
            default:
                false
            }
        }

        var title: String {
            switch self {
            case .edge: String(localized: "微软 Edge")
            case .free: String(localized: "百度在线语音")
            case .volcengine: String(localized: "火山引擎（豆包）")
            case .xiaomi: String(localized: "小米 MiMo")
            case .moss: "MOSS-TTS"
            case .siliconflow: String(localized: "硅基流动")
            case .dashscope: String(localized: "阿里云百炼")
            case .minimax: "MiniMax"
            case .fish: "Fish Audio"
            case .gemini: "Google Gemini"
            case .azure: String(localized: "微软 Azure")
            case .openai: "OpenAI"
            case .elevenlabs: "ElevenLabs"
            case .deepgram: "Deepgram"
            case .voicestudio: "VoiceStudio"
            case .voicebox: "Voicebox"
            case .mlxaudio: "mlx-audio"
            case .speaches: "Speaches"
            case .local: {
                let custom = UserDefaults.standard.string(forKey: "tts.local.title") ?? ""
                return custom.isEmpty ? String(localized: "自定义语音接口") : custom
            }()
            }
        }

        /// 顶部紧凑切换栏使用的短标题（避免在窄栏里被截断）。
        var tabTitle: String {
            switch self {
            case .edge: "Edge"
            case .free: String(localized: "百度语音")
            case .volcengine: String(localized: "火山豆包")
            case .xiaomi: String(localized: "小米 MiMo")
            case .moss: "MOSS"
            case .siliconflow: String(localized: "硅基流动")
            case .dashscope: String(localized: "阿里百炼")
            case .minimax: "MiniMax"
            case .fish: "Fish"
            case .gemini: "Gemini"
            case .azure: "Azure"
            case .openai: "OpenAI"
            case .elevenlabs: "ElevenLabs"
            case .deepgram: "Deepgram"
            case .voicestudio: "VoiceStudio"
            case .voicebox: "Voicebox"
            case .mlxaudio: "mlx-audio"
            case .speaches: "Speaches"
            case .local: {
                let custom = (UserDefaults.standard.string(forKey: "tts.local.title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if custom.isEmpty { return String(localized: "自定义") }
                return custom.count > 6 ? String(custom.prefix(6)) + "…" : custom
            }()
            }
        }

        /// 搜索别名（中文名、开源项目名、模型名）。
        var aliases: String {
            switch self {
            case .edge: "edge microsoft bing 微软 晓晓 云希 云健 免key 免费 在线 朗读"
            case .free: "baidu 百度 fanyi 翻译 free keyless 免key 免费 在线"
            case .volcengine: "volcengine doubao bytedance 火山 豆包 字节 灿灿"
            case .xiaomi: "xiaomi mimo 小米 小爱 冰糖 茉莉"
            case .moss: "moss mosi openmoss 2.0 复旦 48khz 导演"
            case .siliconflow: "siliconflow 硅基 cosyvoice indextts fish"
            case .dashscope: "dashscope aliyun qwen 阿里 百炼 通义 千问"
            case .minimax: "minimax 海螺 稀宇 speech 2.8"
            case .fish: "fish audio fishspeech openaudio s1 s2 s3 drama 鱼 社区克隆"
            case .gemini: "google gemini flash tts 谷歌 多角色 导演"
            case .azure: "microsoft azure 微软 晓晓 云希"
            case .openai: "openai gpt chatgpt alloy nova"
            case .elevenlabs: "elevenlabs 11labs"
            case .deepgram: "deepgram aura 英文"
            case .voicestudio: "voicestudio omnivoice 本地 克隆 3900"
            case .voicebox: "voicebox qwen3 kokoro chatterbox 17493"
            case .mlxaudio: "mlx-audio mlx apple silicon qwen3 kokoro 8000"
            case .speaches: "speaches docker kokoro piper whisper 8000"
            case .local: "local openai unspeech gptsovits localai kokoro 局域网 本机 8880"
            }
        }

        /// 推荐角标（如免费额度提示），保持克制。
        var badge: String? {
            switch self {
            case .edge, .free: String(localized: "免密钥")
            case .xiaomi: String(localized: "限时免费")
            case .moss: String(localized: "高性价比")
            case .volcengine, .fish, .gemini, .azure, .deepgram: String(localized: "含免费额度")
            case .voicestudio, .voicebox, .mlxaudio, .speaches: String(localized: "本机开源")
            default: nil
            }
        }

        var keyName: String { "tts.\(rawValue).key" }
        static let regionName = "tts.azure.region"
        static let volcAppIDName = "tts.volcengine.appid"
        var voicesName: String { "tts.\(rawValue).voices" }
        var customVoicesName: String { "tts.\(rawValue).customVoices" }
        var fishCatalogMetaName: String { "tts.\(rawValue).fishMeta" }
        var availableModelsName: String { "tts.\(rawValue).models" }
        var urlName: String { "tts.\(rawValue).url" }
        var modelName: String { "tts.\(rawValue).model" }
        var enabledName: String { "tts.\(rawValue).enabled" }
        var dismissedName: String { "tts.\(rawValue).dismissed" }
        var responseFormatName: String { "tts.\(rawValue).responseFormat" }
        var languageModeName: String { "tts.\(rawValue).languageMode" }
        var customLanguageName: String { "tts.\(rawValue).customLanguage" }
        var modelOverrideName: String { "tts.\(rawValue).modelOverride" }
        var defaultInstructionsName: String { "tts.\(rawValue).instructions" }
        var extraBodyName: String { "tts.\(rawValue).extraBody" }
        var customHeadersName: String { "tts.\(rawValue).customHeaders" }

        var localAdvancedParams: CloudVoice.LocalAdvancedParams {
            let d = UserDefaults.standard
            return CloudVoice.LocalAdvancedParams(
                responseFormat: CloudVoice.LocalAdvancedParams.ResponseFormat(rawValue: d.string(forKey: responseFormatName) ?? "") ?? .auto,
                languageMode: CloudVoice.LocalAdvancedParams.LanguageMode(rawValue: d.string(forKey: languageModeName) ?? "") ?? .off,
                customLanguage: d.string(forKey: customLanguageName) ?? "",
                modelOverride: d.string(forKey: modelOverrideName) ?? "",
                defaultInstructions: d.string(forKey: defaultInstructionsName) ?? "",
                extraBodyJSON: d.string(forKey: extraBodyName) ?? "",
                customHeadersJSON: d.string(forKey: customHeadersName) ?? ""
            )
        }

        func saveLocalAdvancedParams(_ params: CloudVoice.LocalAdvancedParams) {
            let d = UserDefaults.standard
            func writeOrRemove(_ value: String, key: String) {
                let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { d.removeObject(forKey: key) } else { d.set(t, forKey: key) }
            }
            if params.responseFormat == .auto {
                d.removeObject(forKey: responseFormatName)
            } else {
                d.set(params.responseFormat.rawValue, forKey: responseFormatName)
            }
            if params.languageMode == .off {
                d.removeObject(forKey: languageModeName)
            } else {
                d.set(params.languageMode.rawValue, forKey: languageModeName)
            }
            writeOrRemove(params.customLanguage, key: customLanguageName)
            writeOrRemove(params.modelOverride, key: modelOverrideName)
            writeOrRemove(params.defaultInstructions, key: defaultInstructionsName)
            writeOrRemove(params.extraBodyJSON, key: extraBodyName)
            writeOrRemove(params.customHeadersJSON, key: customHeadersName)
        }

        var defaultURL: String {
            #if os(macOS)
            switch self {
            case .voicestudio: return "http://127.0.0.1:3900/v1"
            case .voicebox: return "http://127.0.0.1:17493/v1"
            case .mlxaudio, .speaches, .local: return "http://127.0.0.1:8000/v1"
            default: return ""
            }
            #else
            return ""
            #endif
        }

        var urlHint: String {
            if !defaultURL.isEmpty { return defaultURL }
            switch self {
            case .voicestudio: return "http://192.168.1.5:3900/v1"
            case .voicebox: return "http://192.168.1.5:17493/v1"
            default: return "http://192.168.1.5:8000/v1"
            }
        }

        var defaultModel: String {
            switch self {
            case .fish: CloudVoice.defaultFishModel
            case .openai: "gpt-4o-mini-tts"
            case .minimax: "speech-2.8-hd"
            case .dashscope: "qwen3-tts-flash"
            case .volcengine: "seed-tts-2.0"
            case .siliconflow: "FunAudioLLM/CosyVoice2-0.5B"
            case .elevenlabs: "eleven_flash_v2_5"
            case .moss: "moss-tts-2.0-pro"
            case .gemini: "gemini-3.8-flash-tts"
            case .xiaomi: "mimo-v2.5-tts"
            case .voicestudio: "omnivoice"
            case .voicebox: "tts-1"
            case .mlxaudio: "mlx-community/Kokoro-82M-bf16"
            case .speaches: "speaches-ai/Kokoro-82M-v1.0-ONNX"
            case .local: "kokoro"
            default: ""
            }
        }

        /// Well-known selectable model presets for Tier 2 paid cloud providers (`defaultModel` first).
        /// Empty for local providers and providers without curated multi-model choices.
        var modelPresets: [String] {
            switch self {
            case .openai:
                ["gpt-4o-mini-tts", "tts-1-hd", "tts-1"]
            case .minimax:
                ["speech-2.8-hd", "speech-2.8-turbo", "speech-2.6-hd"]
            case .dashscope:
                ["qwen3-tts-flash", "qwen-tts", "cosyvoice-v2"]
            case .volcengine:
                ["seed-tts-2.0", "seed-tts-3.0", "seed-tts-1.0"]
            case .siliconflow:
                ["FunAudioLLM/CosyVoice2-0.5B", "fnlp/MOSS-TTSD-v0.5", "IndexTeam/IndexTTS-2"]
            case .elevenlabs:
                ["eleven_flash_v2_5", "eleven_v3", "eleven_multilingual_v2"]
            case .gemini:
                ["gemini-3.8-flash-tts", "gemini-2.5-flash-preview-tts", "gemini-2.5-pro-preview-tts"]
            default:
                []
            }
        }

        var savedURL: String {
            let u = (UserDefaults.standard.string(forKey: urlName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !u.isEmpty { return u }
            if let probed = LocalVoiceProbe.shared.discoveredURL(for: self) { return probed }
            return defaultURL
        }

        var savedModel: String {
            let m = (UserDefaults.standard.string(forKey: modelName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !m.isEmpty { return m }
            if let probed = LocalVoiceProbe.shared.discoveredModel(for: self), !probed.isEmpty { return probed }
            return defaultModel
        }

        var key: String? { Keychain.read(keyName).flatMap { $0.isEmpty ? nil : $0 } }

        /// 若用户在「书伴」里已配置同一家服务商，可一键复用其 API Key。
        var companionSharedKey: String? {
            let id: String? = switch self {
            case .siliconflow: "siliconflow"
            case .dashscope: "dashscope"
            case .minimax: "minimax"
            case .gemini: "gemini"
            case .openai: "openai"
            default: nil
            }
            guard let id, let k = Keychain.read("companion.key.\(id)"), !k.isEmpty else { return nil }
            return k
        }

        var isAutoDiscovered: Bool {
            guard isLocal, !UserDefaults.standard.bool(forKey: dismissedName) else { return false }
            return LocalVoiceProbe.shared.isLive(self)
        }

        var isSetUp: Bool {
            if isFreeOnline {
                return !UserDefaults.standard.bool(forKey: dismissedName)
            }
            if isLocal {
                let explicit = UserDefaults.standard.bool(forKey: enabledName) && !savedURL.isEmpty
                return explicit || isAutoDiscovered
            }
            if self == .volcengine {
                guard let k = key, !k.isEmpty else { return false }
                let appID = (UserDefaults.standard.string(forKey: Self.volcAppIDName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return !appID.isEmpty || k.contains("|")
            }
            return key != nil && (self != .azure || !(UserDefaults.standard.string(forKey: Self.regionName) ?? "").isEmpty)
        }

        var keyHint: String {
            switch self {
            case .edge, .free: String(localized: "无需填写密钥")
            case .volcengine: String(localized: "AppID|AccessToken（如 12345678|token…）")
            case .xiaomi, .moss, .siliconflow, .dashscope, .openai: "sk-…"
            case .gemini: "AIza…"
            case .fish: "fish_… / Bearer Key"
            case .minimax: "eyJ…"
            case .azure: String(localized: "资源的密钥 1")
            case .elevenlabs: "sk_…"
            case .deepgram: "Token…"
            case .voicestudio, .voicebox, .mlxaudio, .speaches, .local: String(localized: "本机无需填写")
            }
        }

        var help: String {
            switch self {
            case .edge: String(localized: "免注册免密钥，直连微软 Edge 自然神经语音（晓晓、云希、Ava 等），已朗读句子自动缓存在本机。")
            case .free: String(localized: "0 MB 免下载、免注册免密钥，直连百度翻译公共语音接口，已朗读句子自动缓存在本机。")
            case .volcengine: String(localized: "火山引擎语音技术控制台创建应用后，按「AppID|AccessToken」填入（竖线分隔），支持豆包 Seed TTS 2.0/3.0 与情绪演播。")
            case .xiaomi: String(localized: "在 platform.xiaomimimo.com 控制台新建 API 密钥，当前限时免费，支持自然语言导演语气控制。")
            case .moss: String(localized: "在 studio.mosi.cn 控制台获取 API 密钥，MOSS-TTS-2.0-Pro 支持原生 48 kHz 高保真音质与自然语言演播指令。")
            case .siliconflow: String(localized: "cloud.siliconflow.cn › API 密钥新建。内置 CosyVoice2 音色并支持你在控制台克隆的声音。")
            case .dashscope: String(localized: "在阿里云百炼控制台获取 API 密钥，千问3-TTS 按字计费（约 0.1 元/千字），支持语气指令，新开通含免费体验包。")
            case .minimax: String(localized: "platform.minimaxi.com › 接口密钥新建。默认使用 Speech-2.8-HD，支持高拟真呼吸感、情绪与角色朗读。")
            case .fish: String(localized: "fish.audio › API Keys 新建密钥，默认使用最新 S3 Pro 引擎（可切 Drama 3 / S2.1 Pro 等），支持演播提示词与社区声音库。")
            case .gemini: String(localized: "在 aistudio.google.com 获取 Gemini API 密钥（可一键复用书伴密钥），支持自然语言导演控情与精准中英多音字。")
            case .openai: String(localized: "在 platform.openai.com › API keys 新建密钥，按字数由你的账号直接结算。")
            case .azure: String(localized: "在 Azure 门户创建「语音」资源，复制密钥和区域（如 eastasia），含免费额度。")
            case .elevenlabs: String(localized: "elevenlabs.io › 个人资料 › API Keys。额度按字数算。")
            case .deepgram: String(localized: "在 console.deepgram.com 新建 API 密钥，Aura-2 英文低延迟，注册含免费体验金。")
            case .voicestudio: String(localized: "在电脑上启动 VoiceStudio（默认端口 3900），语阅会自动连接其中保存的克隆音色。")
            case .voicebox: String(localized: "在电脑上启动 Voicebox（默认端口 17493），直接复用其本地多引擎音色，完全离线。")
            case .mlxaudio:
                #if os(macOS)
                String(localized: "在 Mac 上运行 mlx-audio.server（默认端口 8000），利用 Apple Silicon 原生加速本地语音。")
                #else
                String(localized: "在局域网内的 Mac 上运行 mlx-audio.server（默认端口 8000），填入局域网地址即可连接。")
                #endif
            case .speaches: String(localized: "通过 Docker 部署 Speaches（默认端口 8000），适合本机或家里 NAS 局域网共享。")
            case .local: String(localized: "支持 GPT-SoVITS、Kokoro-FastAPI、LocalAI、unspeech 等兼容 OpenAI /v1/audio/speech 的服务，也支持 Fish Audio /v1/tts 接口。")
            }
        }
    }

    let id: String
    let name: String
    let provider: Provider
    /// The voice's own language (Azure / Xiaomi), or nil for one that reads every language.
    let language: String?
    /// The provider's id for it.
    let voiceID: String

    /// "male" / "female" and "young" / "middle_aged" / "old", where the provider says (声剧's
    /// casting goes by them).
    let gender: String?
    let age: String?

    init(provider: Provider, voiceID: String, name: String, language: String?, gender: String? = nil, age: String? = nil) {
        self.provider = provider
        self.voiceID = voiceID
        self.name = name
        self.language = language
        self.gender = gender ?? (provider == .openai ? Self.openAIGender[voiceID] : nil)
        self.age = age
        id = "cloud.\(provider.rawValue).\(voiceID)"
    }

    /// 带语气: how a line of a play is said, in each provider's own terms — OpenAI / Xiaomi MiMo /
    /// Local OmniVoice & Qwen3-TTS by natural-language instruction, ElevenLabs by tags, Azure by
    /// speaking style, MiniMax by emotion.
    struct Acting: Sendable, Hashable {
        var instruction: String
        var head: String
        var tail: String
        var style: String?
        var degree: Double
        var emotion: String? = nil
        var direction: String = ""
        var prevContext: String? = nil

        var isFlat: Bool {
            instruction.isEmpty && head.isEmpty && tail.isEmpty
                && style == nil && emotion == nil && direction.isEmpty
        }

        var key: String {
            "\(instruction)|\(head)|\(tail)|\(style ?? "")|\(degree)|\(emotion ?? "")|\(direction)"
        }

        /// Converts structured + natural-language `VoiceActing` into provider-ready cues
        /// strictly from structured fields (no keyword guessing on prose).
        static func from(_ va: VoiceActing?) -> Acting? {
            guard let va, !va.isFlat else { return nil }
            let dir = va.direction.trimmingCharacters(in: .whitespacesAndNewlines)
            let persona = va.voicePersona.trimmingCharacters(in: .whitespacesAndNewlines)

            var instParts: [String] = []
            if !persona.isEmpty { instParts.append("声线特征：\(persona)") }
            switch va.utteranceKind {
            case .innerThought: instParts.append("内心独白，轻声贴耳")
            case .systemAnnounce: instParts.append("平稳清晰的播报口吻")
            case .dialogue: break
            }
            if !dir.isEmpty {
                instParts.append("演播要求：\(dir)")
            } else if va.mood != .neutral {
                instParts.append("情绪：\(Self.moodLabel(va.mood))")
            }

            let emotion: String? = switch va.mood {
            case .happy: "happy"
            case .angry, .shout: "angry"
            case .sad: "sad"
            case .tense: "fearful"
            case .calm, .warm, .soft, .whisper, .tender: "calm"
            case .mocking: "disgusted"
            case .neutral: nil
            }

            let azureStyle: String? = switch va.mood {
            case .happy: "cheerful"
            case .angry: "angry"
            case .sad: "sad"
            case .tense: "fearful"
            case .soft, .tender: "gentle"
            case .whisper: "whispering"
            case .shout: "shouting"
            case .calm: "calm"
            case .warm: "affectionate"
            case .mocking: "disgruntled"
            case .neutral: va.utteranceKind == .innerThought ? "whispering" : nil
            }

            let head: String = switch va.mood {
            case .whisper: "[whispering] "
            case .soft, .tender: "[softly] "
            case .happy: "[cheerfully] "
            case .sad: "[sadly] "
            case .angry: "[angrily] "
            case .shout: "[shouting] "
            case .tense: "[nervously] "
            case .mocking: "[sarcastically] "
            case .calm, .warm, .neutral: va.utteranceKind == .innerThought ? "[softly] " : ""
            }

            let acting = Acting(
                instruction: instParts.joined(separator: "；"),
                head: head,
                tail: "",
                style: azureStyle,
                degree: va.mood == .shout || va.mood == .angry ? 1.3 : 1.0,
                emotion: emotion,
                direction: dir,
                prevContext: va.prevContext
            )
            return acting.isFlat ? nil : acting
        }

        private static func moodLabel(_ mood: CastMood) -> String {
            switch mood {
            case .neutral: "自然平静"
            case .calm: "沉着平静"
            case .warm: "温和亲切"
            case .happy: "愉悦带笑"
            case .angry: "克制怒意"
            case .sad: "低落哀伤"
            case .tense: "紧张急促"
            case .soft: "轻声柔和"
            case .whisper: "压低耳语"
            case .shout: "高声急呼"
            case .mocking: "讥讽冷笑"
            case .tender: "温柔深情"
            }
        }
    }

    /// Coalesces concurrent fetches for the same `(voiceID, cacheKey)` across `CloudVoice`
    /// instances so `render()` and `prefetch()` share a single network call and disk write.
    /// Cancelling one waiter immediately cancels only that waiter while keeping the underlying
    /// fetch alive until the last waiter cancels.
    nonisolated final class InFlightDeduplicator<Value: Sendable>: @unchecked Sendable {
        private struct Entry {
            let id = UUID()
            var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
            var task: Task<Void, Never>?
        }

        private struct State {
            var entries: [String: Entry] = [:]
            var preCancelled: Set<UUID> = []
        }

        private enum StartAction {
            case cancelledImmediately
            case joined
            case startNew(UUID)
        }

        private let state = Mutex(State())

        func run(
            key: String,
            operation: @escaping @Sendable () async throws -> Value
        ) async throws -> Value {
            try Task.checkCancellation()
            let waiterID = UUID()
            defer { state.withLock { _ = $0.preCancelled.remove(waiterID) } }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let action: StartAction = state.withLock { st in
                        if st.preCancelled.remove(waiterID) != nil || Task.isCancelled {
                            return .cancelledImmediately
                        }
                        if var entry = st.entries[key] {
                            entry.waiters[waiterID] = continuation
                            st.entries[key] = entry
                            return .joined
                        } else {
                            var entry = Entry()
                            let entryID = entry.id
                            entry.waiters[waiterID] = continuation
                            st.entries[key] = entry
                            return .startNew(entryID)
                        }
                    }
                    switch action {
                    case .cancelledImmediately:
                        continuation.resume(throwing: CancellationError())
                        return
                    case .joined:
                        return
                    case .startNew(let entryID):
                        let task = Task<Void, Never> {
                            let result: Result<Value, Error>
                            do {
                                result = .success(try await operation())
                            } catch {
                                result = .failure(error)
                            }
                            let waiters = self.state.withLock { st -> [CheckedContinuation<Value, Error>] in
                                guard st.entries[key]?.id == entryID,
                                      let entry = st.entries.removeValue(forKey: key) else {
                                    return []
                                }
                                return Array(entry.waiters.values)
                            }
                            for waiter in waiters {
                                waiter.resume(with: result)
                            }
                        }
                        let shouldCancel = state.withLock { st -> Bool in
                            guard var entry = st.entries[key], entry.id == entryID else {
                                return true
                            }
                            if entry.waiters.isEmpty {
                                st.entries.removeValue(forKey: key)
                                return true
                            }
                            entry.task = task
                            st.entries[key] = entry
                            return false
                        }
                        if shouldCancel {
                            task.cancel()
                        }
                    }
                }
            } onCancel: {
                let (removed, taskToCancel) = state.withLock { st -> (CheckedContinuation<Value, Error>?, Task<Void, Never>?) in
                    if var entry = st.entries[key], let cont = entry.waiters.removeValue(forKey: waiterID) {
                        if entry.waiters.isEmpty {
                            st.entries.removeValue(forKey: key)
                            return (cont, entry.task)
                        } else {
                            st.entries[key] = entry
                            return (cont, nil)
                        }
                    }
                    st.preCancelled.insert(waiterID)
                    return (nil, nil)
                }
                removed?.resume(throwing: CancellationError())
                taskToCancel?.cancel()
            }
        }

        #if DEBUG
        func waiterCount(for key: String) -> Int {
            state.withLock { $0.entries[key]?.waiters.count ?? 0 }
        }
        #endif
    }

    private static let inFlight = InFlightDeduplicator<Speech?>()
    @TaskLocal static var testFetchOverride: (@Sendable (CloudVoice, String, String) async throws -> (Data, String))?

    #if DEBUG
    static func inFlightWaiterCount(voiceID: String, cacheKey: String) -> Int {
        inFlight.waiterCount(for: "\(voiceID)\u{1}\(cacheKey)")
    }
    #endif

    func render(parts: [SpokenPart], language: String, acting: Acting?) async throws -> Speech? {
        let text = parts.map(\.text).joined()
        guard text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        let readings = provider == .azure ? parts.compactMap { p in p.reading.map { "\(p.text)=\($0)" } }.joined(separator: ",") : ""
        let acted = acting.flatMap { $0.isFlat ? nil : $0 }
        let cacheKey = acted == nil && readings.isEmpty ? text : text + "\u{2}" + (acted?.key ?? "") + "\u{2}" + readings
        return try await renderCoalesced(text: text, cacheKey: cacheKey, language: language, parts: parts, acting: acted)
    }

    var qualityName: String? { provider.title }
    var isOffline: Bool { provider.isLocal }

    func speaks(_ tag: String) -> Bool {
        language.map { SpokenLanguage.matches($0, tag) } ?? true
    }

    @concurrent func render(_ text: String, language: String) async throws -> Speech? {
        try await render(text, language: language, acting: nil)
    }

    @concurrent func render(_ text: String, language: String, acting: VoiceActing?) async throws -> Speech? {
        guard text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        let acted = Acting.from(acting)
        let langSuffix = (provider.isLocal && provider.localAdvancedParams.languageMode == .auto) ? "\u{2}lang=\(language)" : ""
        let cacheKey = (acted == nil ? text : text + "\u{2}" + (acted?.key ?? "")) + langSuffix
        return try await renderCoalesced(text: text, cacheKey: cacheKey, language: language, parts: nil, acting: acted)
    }

    /// Returns cached or freshly fetched raw encoded audio bytes `(data, ext)` without PCM decoding,
    /// used by chapter audio export to concatenate MP3 frames losslessly.
    @concurrent func renderRawAudio(_ text: String, language: String) async throws -> (data: Data, ext: String)? {
        guard text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        let langSuffix = (provider.isLocal && provider.localAdvancedParams.languageMode == .auto) ? "\u{2}lang=\(language)" : ""
        let cacheKey = text + langSuffix
        if let hit = readCachedRaw(cacheKey) {
            return hit
        }
        if provider.isPaidCloud { try CompanionUsage.checkTtsBudget(chars: text.count) }
        let (data, ext) = try await fetch(text, language: language, parts: nil, acting: nil)
        if provider.isPaidCloud { CompanionUsage.recordTts(chars: text.count, cached: false) }
        writeCached(data, key: cacheKey, ext: ext)
        return (data, ext)
    }

    private func readCachedRaw(_ key: String) -> (Data, String)? {
        let name = hashKey(key)
        let fm = FileManager.default
        let dirs = [Self.persistentCacheDir, Self.cacheDir]
        for dir in dirs {
            for ext in ["mp3", "wav", "m4a", "aac", "opus", "ogg"] {
                let url = dir.appending(path: "\(name).\(ext)")
                if fm.fileExists(atPath: url.path(percentEncoded: false)),
                   let data = try? Data(contentsOf: url), !data.isEmpty {
                    return (data, ext)
                }
            }
        }
        return nil
    }

    @concurrent private func renderCoalesced(
        text: String,
        cacheKey: String,
        language: String,
        parts: [SpokenPart]?,
        acting: Acting?
    ) async throws -> Speech? {
        if let cached = readCached(cacheKey) {
            if provider.isPaidCloud { CompanionUsage.recordTts(chars: text.count, cached: true) }
            return cached
        }
        let modelTag = activeModelCacheTag
        let flightKey = modelTag.isEmpty ? "\(id)\u{1}\(cacheKey)" : "\(id)\u{1}model=\(modelTag)\u{1}\(cacheKey)"
        return try await Self.inFlight.run(key: flightKey) { [self] in
            if let cached = self.readCached(cacheKey) {
                if self.provider.isPaidCloud { CompanionUsage.recordTts(chars: text.count, cached: true) }
                return cached
            }
            if self.provider.isPaidCloud { try CompanionUsage.checkTtsBudget(chars: text.count) }
            let (data, ext) = try await self.fetch(text, language: language, parts: parts, acting: acting)
            if self.provider.isPaidCloud { CompanionUsage.recordTts(chars: text.count, cached: false) }
            self.writeCached(data, key: cacheKey, ext: ext)
            return try Self.decode(data, ext: ext)
        }
    }

    /// Renders the sentences not kept yet, two at a time, so the chapter plays on without the
    /// network. Stops at the first failure; the player reports its own.
    @concurrent func prefetch(_ texts: [String], language: String) async {
        let missing = texts.filter { t in
            t.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) && !hasCached(t)
        }
        var i = 0
        while i < missing.count, !Task.isCancelled {
            let pair = missing[i ..< min(i + 2, missing.count)]
            let ok = await withTaskGroup(of: Bool.self) { group in
                for t in pair { group.addTask { (try? await self.render(t, language: language)) != nil } }
                return await group.reduce(true) { $0 && $1 }
            }
            if !ok { return }
            i += 2
        }
    }

    // MARK: Cache

    static var cacheDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "yuyue-voices", directoryHint: .isDirectory)
    }

    static var persistentCacheDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "Yuyue/cloud-voices", directoryHint: .isDirectory)
    }

    /// 300 MB persistent cap (~14 hours of 48 kbps mono MP3).
    static let maxPersistentCacheBytes: Int64 = 300_000_000

    static func modelCacheTag(for provider: Provider, params: LocalAdvancedParams) -> String {
        if provider == .fish {
            return resolveFishTtsModel(for: provider)
        }
        if provider.isLocal {
            let base = isFishTtsEndpoint(provider.savedURL)
                ? resolveFishTtsModel(for: provider)
                : provider.savedModel
            let sig = params.cacheSignature
            return sig.isEmpty ? base : "\(base)|\(sig)"
        }
        if provider.supportsCloudCustomAndAdvanced {
            return params.cacheSignature
        }
        return ""
    }

    private var activeModelCacheTag: String {
        Self.modelCacheTag(for: provider, params: provider.localAdvancedParams)
    }

    private func hashKey(_ text: String) -> String {
        let modelTag = activeModelCacheTag
        let raw = modelTag.isEmpty ? "\(id)\u{1}\(text)" : "\(id)\u{1}model=\(modelTag)\u{1}\(text)"
        return SHA256.hash(data: Data(raw.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func cacheFile(_ text: String, ext: String = "mp3") -> URL {
        Self.persistentCacheDir.appending(path: provider.rawValue).appending(path: "\(hashKey(text)).\(ext)")
    }

    private static let cacheExtensions = ["mp3", "wav", "flac", "ogg"]

    private func hasCached(_ text: String) -> Bool {
        let fm = FileManager.default
        return Self.cacheExtensions.contains { fm.fileExists(atPath: cacheFile(text, ext: $0).path) }
    }

    private func readCached(_ text: String) -> Speech? {
        let fm = FileManager.default
        for ext in Self.cacheExtensions {
            let url = cacheFile(text, ext: ext)
            guard fm.fileExists(atPath: url.path) else { continue }
            if let speech = try? Self.decode(url: url) {
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                return speech
            }
            // Fallback when stored file extension differs from actual container bytes.
            if let data = try? Data(contentsOf: url), let speech = try? Self.decode(data, ext: ext) {
                try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                return speech
            }
        }
        return nil
    }

    private func writeCached(_ data: Data, key: String, ext: String) {
        let file = cacheFile(key, ext: ext)
        let dir = file.deletingLastPathComponent()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var root = Self.persistentCacheDir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        try? data.write(to: file, options: .atomic)
        Self.trimPersistentCacheIfNeeded()
    }

    private static let trimCounter = OSAllocatedUnfairLock(initialState: 0)

    private static func trimPersistentCacheIfNeeded() {
        let shouldRun = trimCounter.withLock { n -> Bool in
            n += 1
            if n >= 32 { n = 0; return true }
            return false
        }
        guard shouldRun else { return }
        let root = persistentCacheDir
        let cap = maxPersistentCacheBytes
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else { return }
            var entries: [(URL, Int64, Date)] = []
            var total: Int64 = 0
            for case let url as URL in enumerator {
                guard let rv = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      rv.isRegularFile == true else { continue }
                let size = Int64(rv.fileSize ?? 0)
                total += size
                entries.append((url, size, rv.contentModificationDate ?? .distantPast))
            }
            guard total > cap else { return }
            let target = Int64(Double(cap) * 0.8)
            for (url, size, _) in entries.sorted(by: { $0.2 < $1.2 }) {
                if total <= target { break }
                try? fm.removeItem(at: url)
                total -= size
            }
        }
    }

    // MARK: Fetching

    enum Failure: LocalizedError {
        case noKey(Provider)
        case noURL(Provider)
        case badKey(Provider)
        case noCredit(Provider)
        case budgetExceeded(String)
        case busy(Provider)
        case unreachable(Provider)
        case offline
        case networkTimeout(Provider)
        case invalidReferenceID
        case voiceNotFound(Provider, String)
        case nonTTSModel(Provider)
        case noPreviewVoice
        case server(Provider, Int, String?)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .noKey(let p): String(localized: "尚未填写 \(p.title) 的密钥")
            case .noURL(let p): String(localized: "尚未填写 \(p.title) 的服务地址")
            case .badKey(let p): String(localized: "\(p.title) 密钥无效，请核对后重试")
            case .noCredit(let p): String(localized: "\(p.title) 账户额度不足，请检查余额后重试")
            case .budgetExceeded(let detail):
                #if os(macOS)
                String(localized: "已达到今日云端朗读上限（\(detail)），已自动暂停。可在「设置 · 书伴」中调整。")
                #else
                String(localized: "已达到今日云端朗读上限（\(detail)），已自动暂停。可在「我的 › 书伴」中调整。")
                #endif
            case .busy(let p): String(localized: "\(p.title) 当前服务繁忙，请稍后重试")
            case .unreachable(let p): String(localized: "无法连接 \(p.title)，请确认本地语音服务已启动")
            case .offline: String(localized: "当前未连接网络，请联网后重试")
            case .networkTimeout(let p): String(localized: "连接 \(p.title) 超时，请检查网络后重试")
            case .invalidReferenceID: String(localized: "请输入有效的音色 ID 或 Fish Audio 音色链接")
            case .voiceNotFound(let p, _): String(localized: "未在 \(p.title) 音色库找到该音色 ID，请核对 ID；若为私有音色可填写名称后直接添加")
            case .nonTTSModel(let p): String(localized: "该 ID 不是有效的 \(p.title) 朗读音色")
            case .noPreviewVoice: String(localized: "暂无可用音色，请先连接服务或添加自定义音色")
            case .server(let p, _, let message):
                if let message, !message.isEmpty {
                    String(localized: "\(p.title) 服务异常：\(message)")
                } else if p == .edge {
                    String(localized: "微软 Edge 语音服务暂时不可用，请稍后重试")
                } else {
                    String(localized: "\(p.title) 服务暂时不可用，请稍后重试")
                }
            case .unreadable: String(localized: "无法解析音频数据")
            }
        }
    }

    /// Tests draft request parameters directly without mutating UserDefaults or persistent cache.
    @concurrent static func testDraftPreview(
        provider: Provider,
        params: LocalAdvancedParams,
        draftURL: String? = nil,
        draftKey: String? = nil
    ) async throws -> (speech: Speech, format: String, elapsedMs: Int) {
        let trimmedURL = draftURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveURL = (trimmedURL?.isEmpty == false ? trimmedURL! : provider.savedURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = draftKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = (trimmedKey?.isEmpty == false ? trimmedKey : provider.key)

        if provider.isLocal, effectiveURL.isEmpty {
            throw Failure.noPreviewVoice
        }
        if provider.needsKey, (effectiveKey?.isEmpty ?? true) {
            throw Failure.noPreviewVoice
        }

        let voice: CloudVoice = try {
            if let firstCustom = customVoices(for: provider).first {
                return CloudVoice(
                    provider: provider,
                    voiceID: firstCustom.id,
                    name: firstCustom.name,
                    language: firstCustom.lang.isEmpty ? nil : firstCustom.lang
                )
            }
            if let existing = all().first(where: { $0.provider == provider }) {
                return existing
            }
            if provider.isLocal, !effectiveURL.isEmpty {
                return CloudVoice(provider: provider, voiceID: "alloy", name: "alloy", language: "zh")
            }
            throw Failure.noPreviewVoice
        }()

        let lang = voice.language ?? "zh"
        let sample = Voices.sampleText(lang)
        let clock = ContinuousClock()
        let start = clock.now
        let (data, ext) = try await voice.fetch(
            sample,
            language: lang,
            paramsOverride: params,
            urlOverride: trimmedURL?.isEmpty == false ? trimmedURL : nil,
            keyOverride: trimmedKey?.isEmpty == false ? trimmedKey : nil
        )
        let elapsed = start.duration(to: clock.now)
        let ms = max(1, Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
        guard let speech = try Self.decode(data, ext: ext) else {
            throw Failure.unreadable
        }
        return (speech, ext.uppercased(), ms)
    }

    private func fetch(
        _ text: String,
        language: String,
        parts: [SpokenPart]? = nil,
        acting: Acting? = nil,
        paramsOverride: LocalAdvancedParams? = nil,
        urlOverride: String? = nil,
        keyOverride: String? = nil
    ) async throws -> (Data, String) {
        if let override = Self.testFetchOverride {
            return try await override(self, text, language)
        }
        let resolvedKey: String? = {
            if let k = keyOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty { return k }
            return provider.key
        }()
        let resolvedParams = paramsOverride ?? provider.localAdvancedParams
        switch provider {
        case .edge:
            return try await Self.fetchEdge(text: text, voiceID: voiceID, language: language)

        case .free:
            return try await Self.fetchFreeOnline(text: text, voiceID: voiceID, language: language)

        case .volcengine:
            let rawKey = resolvedKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawKey.isEmpty else { throw Failure.noKey(provider) }
            let pair = Self.volcengineCredentials()
            let params = resolvedParams
            let resourceOverride = Self.resolveModelOverride(params.modelOverride, fallback: provider.savedModel)
            let mergedInst = Self.mergeInstructions(default: params.defaultInstructions, acting: acting?.instruction)
            let effectiveActing: Acting? = {
                if let mergedInst {
                    var a = acting ?? Acting(instruction: "", head: "", tail: "", style: nil, degree: 1)
                    a.instruction = mergedInst
                    return a
                }
                return acting
            }()
            // Prefer Seed TTS v3 unidirectional HTTP endpoint (`seed-tts-2.0` / `seed-tts-3.0`)
            // supporting both new single API key (`X-Api-Key`) and `AppID|AccessToken`.
            if let v3Result = try await Self.tryFetchVolcengineV3(
                rawKey: rawKey,
                credentials: pair,
                voiceID: voiceID,
                text: text,
                acting: effectiveActing,
                resourceOverride: resourceOverride,
                extraBodyJSON: params.extraBodyJSON
            ) {
                return v3Result
            }
            // Fallback to legacy v1 endpoint for classic non-Seed voices / accounts.
            guard let (appID, token) = pair else { throw Failure.badKey(provider) }
            var request = URLRequest(url: URL(string: "https://openspeech.bytedance.com/api/v1/tts")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 35
            request.setValue("Bearer;\(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var audioObj: [String: Any] = ["voice_type": voiceID, "encoding": "mp3", "speed_ratio": 1.0]
            if let emo = effectiveActing?.emotion, !emo.isEmpty {
                audioObj["emotion"] = emo
                audioObj["enable_emotion"] = true
            }
            var reqObj: [String: Any] = ["reqid": UUID().uuidString, "text": text, "operation": "query"]
            if let inst = effectiveActing?.instruction, !inst.isEmpty {
                var additions: [String: Any] = ["instruction": inst]
                if let prev = effectiveActing?.prevContext, !prev.isEmpty {
                    additions["context_texts"] = [prev]
                }
                if let addData = try? JSONSerialization.data(withJSONObject: additions),
                   let addStr = String(data: addData, encoding: .utf8) {
                    reqObj["extra_param"] = addStr
                }
            }
            Self.mergeExtraJSON(params.extraBodyJSON, into: &reqObj, protectedKeys: Self.protectedExtraKeys(for: .volcengine))
            let body: [String: Any] = [
                "app": ["appid": appID, "token": token, "cluster": "volcano_tts"],
                "user": ["uid": "yuyue"],
                "audio": audioObj,
                "request": reqObj,
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure.unreadable
            }
            let apiCode = (json["code"] as? Int) ?? 0
            if apiCode != 3000 {
                let msg = json["message"] as? String
                if apiCode == 3001 || apiCode == 3003 || code == 401 || code == 403 {
                    throw Failure.badKey(provider)
                }
                throw Failure.server(provider, apiCode, msg)
            }
            guard let b64 = json["data"] as? String,
                  let audioData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  !audioData.isEmpty else {
                throw Failure.unreadable
            }
            return (audioData, Self.sniffExt(audioData, fallback: "mp3"))

        case .fish:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let model = Self.resolveFishTtsModel(for: provider)
            return try await fetchFishTTS(
                endpoint: URL(string: "https://api.fish.audio/v1/tts")!,
                key: key,
                model: model,
                text: text,
                acting: acting
            )

        case .xiaomi:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let params = resolvedParams
            var request = URLRequest(url: URL(string: "https://api.xiaomimimo.com/v1/chat/completions")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 35
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var messages: [[String: String]] = []
            if let inst = Self.mergeInstructions(default: params.defaultInstructions, acting: acting?.instruction) {
                let prompt = if let prev = acting?.prevContext, !prev.isEmpty {
                    "\(inst)（上文：\(prev)）"
                } else {
                    inst
                }
                messages.append(["role": "user", "content": prompt])
            }
            messages.append(["role": "assistant", "content": text])
            var body: [String: Any] = [
                "messages": messages,
                "audio": ["format": "mp3", "voice": voiceID],
            ]
            Self.applyCloudAdvancedParams(
                for: .xiaomi,
                body: &body,
                params: params,
                fallbackModel: "mimo-v2.5-tts"
            )
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let msg = choices.first?["message"] as? [String: Any],
                  let audioObj = msg["audio"] as? [String: Any],
                  let b64 = audioObj["data"] as? String,
                  let audioData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  !audioData.isEmpty else {
                throw Failure.unreadable
            }
            return (audioData, Self.sniffExt(audioData, fallback: "mp3"))

        case .moss:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let params = resolvedParams
            let existingModel = provider.savedModel.isEmpty ? provider.defaultModel : provider.savedModel
            var request = URLRequest(url: URL(string: "https://studio.mosi.cn/api/v1/audio/speech")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 35
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: Any] = [
                "voice": voiceID,
                "input": text,
                "response_format": "mp3",
            ]
            Self.applyCloudAdvancedParams(
                for: .moss,
                body: &body,
                params: params,
                acting: acting,
                fallbackModel: existingModel,
                applyInstructionsKey: "instructions"
            )
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            return (data, Self.sniffExt(data, fallback: "mp3"))

        case .gemini:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let params = resolvedParams
            let existingModel = provider.savedModel.isEmpty ? provider.defaultModel : provider.savedModel
            let modelName = Self.resolveModelOverride(params.modelOverride, fallback: existingModel)
            guard let encodedModel = modelName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
                throw URLError(.badURL)
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 40
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let promptText: String = if let inst = Self.mergeInstructions(default: params.defaultInstructions, acting: acting?.instruction) {
                "Read aloud verbatim with this performance direction (\(inst)):\n\(text)"
            } else {
                text
            }
            var body: [String: Any] = [
                "contents": [["parts": [["text": promptText]]]],
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": [
                        "voiceConfig": [
                            "prebuiltVoiceConfig": ["voiceName": voiceID],
                        ],
                    ],
                ],
            ]
            Self.applyCloudAdvancedParams(for: .gemini, body: &body, params: params)
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            return try Self.decodeGeminiAudioResponse(data)

        case .siliconflow:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let params = resolvedParams
            var request = URLRequest(url: URL(string: "https://api.siliconflow.cn/v1/audio/speech")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 35
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (splitModel, actualVoice) = Self.splitSiliconFlowVoice(voiceID)
            var body: [String: Any] = [
                "voice": actualVoice,
                "input": text,
                "response_format": "mp3",
            ]
            Self.applyCloudAdvancedParams(
                for: .siliconflow,
                body: &body,
                params: params,
                fallbackModel: splitModel
            )
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            return (data, Self.sniffExt(data, fallback: "mp3"))

        case .dashscope:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let params = resolvedParams
            var request = URLRequest(url: URL(string: "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 35
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var inputObj: [String: Any] = ["text": text, "voice": voiceID]
            if let inst = Self.mergeInstructions(default: params.defaultInstructions, acting: acting?.instruction) {
                inputObj["instructions"] = inst
            }
            var body: [String: Any] = [
                "input": inputObj,
            ]
            Self.applyCloudAdvancedParams(
                for: .dashscope,
                body: &body,
                params: params,
                fallbackModel: "qwen3-tts-flash"
            )
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let output = json["output"] as? [String: Any],
                  let audioObj = output["audio"] as? [String: Any] else {
                throw Failure.unreadable
            }
            if let b64 = audioObj["data"] as? String, !b64.isEmpty,
               let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !decoded.isEmpty {
                return (decoded, Self.sniffExt(decoded, fallback: "wav"))
            }
            if let urlStr = audioObj["url"] as? String, let audioURL = URL(string: urlStr.replacingOccurrences(of: "http://", with: "https://")) {
                let (audioData, audioResp) = try await URLSession.shared.data(from: audioURL)
                let aCode = (audioResp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200 ..< 300).contains(aCode), !audioData.isEmpty else { throw Failure.unreadable }
                let fmt = (audioObj["format"] as? String)?.lowercased() ?? "wav"
                return (audioData, Self.sniffExt(audioData, fallback: fmt == "mp3" ? "mp3" : "wav"))
            }
            throw Failure.unreadable

        case .minimax:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let params = resolvedParams
            var request = URLRequest(url: URL(string: "https://api.minimaxi.com/v1/t2a_v2")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 35
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var voiceSetting: [String: Any] = ["voice_id": voiceID, "speed": 1.0, "vol": 1.0, "pitch": 0]
            if let emo = acting?.emotion, !emo.isEmpty { voiceSetting["emotion"] = emo }
            var body: [String: Any] = [
                "text": text,
                "stream": false,
                "voice_setting": voiceSetting,
                "audio_setting": ["sample_rate": 24000, "bitrate": 64000, "format": "mp3", "channel": 1],
                "output_format": "hex",
            ]
            Self.applyCloudAdvancedParams(
                for: .minimax,
                body: &body,
                params: params,
                fallbackModel: "speech-2.8-hd"
            )
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if let baseResp = json?["base_resp"] as? [String: Any],
               let status = baseResp["status_code"] as? Int, status != 0 {
                let msg = baseResp["status_msg"] as? String
                if status == 1004 || status == 2049 { throw Failure.badKey(provider) }
                if status == 1008 || status == 1026 { throw Failure.noCredit(provider) }
                throw Failure.server(provider, status, msg)
            }
            guard let dataObj = json?["data"] as? [String: Any],
                  let audioStr = dataObj["audio"] as? String, !audioStr.isEmpty else {
                throw Failure.unreadable
            }
            if audioStr.hasPrefix("http"), let audioURL = URL(string: audioStr) {
                var audioReq = URLRequest(url: audioURL)
                audioReq.timeoutInterval = 35
                let (audioData, audioResp) = try await URLSession.shared.data(for: audioReq)
                let aCode = (audioResp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200 ..< 300).contains(aCode) else { throw Self.failure(provider, aCode, audioData) }
                guard !audioData.isEmpty else { throw Failure.unreadable }
                return (audioData, Self.sniffExt(audioData, fallback: "mp3"))
            }
            guard let audioData = Self.decodeHex(audioStr), !audioData.isEmpty else {
                throw Failure.unreadable
            }
            return (audioData, Self.sniffExt(audioData, fallback: "mp3"))

        case .openai:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let params = resolvedParams
            var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/speech")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: Any] = ["voice": voiceID, "input": text, "response_format": "mp3"]
            Self.applyCloudAdvancedParams(
                for: .openai,
                body: &body,
                params: params,
                acting: acting,
                fallbackModel: "gpt-4o-mini-tts",
                applyInstructionsKey: "instructions"
            )
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            return (data, Self.sniffExt(data, fallback: "mp3"))

        case .azure:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let region = (UserDefaults.standard.string(forKey: Provider.regionName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !region.isEmpty, let url = URL(string: "https://\(region).tts.speech.microsoft.com/cognitiveservices/v1") else {
                throw URLError(.badURL)
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
            request.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
            request.setValue("audio-24khz-48kbitrate-mono-mp3", forHTTPHeaderField: "X-Microsoft-OutputFormat")
            request.setValue("Yuyue", forHTTPHeaderField: "User-Agent")
            let lang = self.language ?? SpokenLanguage.voiceLanguages(for: language).first ?? "en-US"
            var inner = (parts ?? [SpokenPart(text: text, reading: nil)]).map { p in
                guard let r = p.reading, lang.hasPrefix("zh") else { return Self.escapeXML(p.text) }
                return "<phoneme alphabet='sapi' ph='\(Self.escapeXML(Self.sapi(r)))'>\(Self.escapeXML(p.text))</phoneme>"
            }.joined()
            if let style = acting?.style {
                inner = "<mstts:express-as style='\(Self.escapeXML(style))' styledegree='\(String(format: "%.1f", acting?.degree ?? 1))'>\(inner)</mstts:express-as>"
            }
            request.httpBody = Data("<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xmlns:mstts='https://www.w3.org/2001/mstts' xml:lang='\(Self.escapeXML(lang))'><voice name='\(Self.escapeXML(voiceID))'>\(inner)</voice></speak>".utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            return (data, "mp3")

        case .elevenlabs:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            let params = resolvedParams
            guard let encodedID = voiceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(encodedID)?output_format=mp3_24000_48") else {
                throw URLError(.badURL)
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let hasTags = acting.map { !($0.head.isEmpty && $0.tail.isEmpty) } ?? false
            let defaultModelID = hasTags ? "eleven_v3" : "eleven_flash_v2_5"
            let spokenText = hasTags ? ((acting?.head ?? "") + text + (acting?.tail ?? "")) : text
            var body: [String: Any] = ["text": spokenText]
            Self.applyCloudAdvancedParams(
                for: .elevenlabs,
                body: &body,
                params: params,
                fallbackModel: defaultModelID,
                modelKey: "model_id"
            )
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            return (data, "mp3")

        case .deepgram:
            guard let key = resolvedKey else { throw Failure.noKey(provider) }
            var comps = URLComponents(string: "https://api.deepgram.com/v1/speak")!
            comps.queryItems = [URLQueryItem(name: "model", value: voiceID), URLQueryItem(name: "encoding", value: "mp3")]
            var request = URLRequest(url: comps.url!)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.setValue("Token \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["text": text])
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            return (data, "mp3")

        case .voicestudio, .voicebox, .mlxaudio, .speaches, .local:
            let effectiveBaseURL: String = {
                if let u = urlOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty { return u }
                return provider.savedURL
            }()
            guard let endpoint = Self.speechEndpoint(from: effectiveBaseURL) else {
                throw Failure.noURL(provider)
            }
            if Self.isFishTtsEndpoint(effectiveBaseURL) {
                return try await fetchFishTTS(
                    endpoint: endpoint,
                    key: resolvedKey,
                    model: Self.resolveFishTtsModel(for: provider),
                    text: text,
                    acting: acting
                )
            }
            let params = resolvedParams
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = 90
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let key = resolvedKey, !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            for (hk, hv) in Self.parseCustomHeaders(params.customHeadersJSON) {
                request.setValue(hv, forHTTPHeaderField: hk)
            }
            let format = params.responseFormat == .auto ? "wav" : params.responseFormat.rawValue
            var body: [String: Any] = [
                "model": provider.savedModel,
                "voice": voiceID,
                "input": text,
                "response_format": format,
            ]
            switch params.languageMode {
            case .off:
                break
            case .auto:
                let tag = language.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tag.isEmpty { body["language"] = tag }
            case .custom:
                let tag = params.customLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tag.isEmpty { body["language"] = tag }
            }
            if let mergedInstructions = Self.mergeInstructions(default: params.defaultInstructions, acting: acting?.instruction) {
                body["instructions"] = mergedInstructions
            }
            Self.mergeExtraJSON(params.extraBodyJSON, into: &body, protectedKeys: Self.protectedExtraKeys(for: provider))
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                throw Failure.unreachable(provider)
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
            return (data, Self.sniffExt(data, fallback: format))
        }
    }

    private func fetchFishTTS(
        endpoint: URL,
        key: String?,
        model: String,
        text: String,
        acting: Acting? = nil
    ) async throws -> (Data, String) {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = provider.isLocal ? 90 : 35
        if let key, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let normalizedModel = Self.normalizeFishTtsModel(model)
        request.setValue(normalizedModel, forHTTPHeaderField: "model")
        let directedText: String = {
            if let dir = acting?.direction, !dir.isEmpty {
                return "[\(dir)] \(text)"
            }
            if let head = acting?.head, !head.isEmpty {
                return head + text
            }
            return text
        }()
        var body: [String: Any] = [
            "text": directedText,
            "format": "mp3",
            "mp3_bitrate": 128,
            "latency": "normal",
        ]
        if !voiceID.isEmpty && voiceID != "default" {
            body["reference_id"] = voiceID
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            if provider.isLocal { throw Failure.unreachable(provider) }
            throw error
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else { throw Self.failure(provider, code, data) }
        return (data, Self.sniffExt(data, fallback: "mp3"))
    }

    /// Volcengine Seed TTS v3 unidirectional HTTP endpoint (`/api/v3/tts/unidirectional`).
    /// Returns `nil` when the account/voice needs legacy v1 fallback (e.g. non-bigtts voice or 404/resource mismatch).
    private static func tryFetchVolcengineV3(
        rawKey: String,
        credentials: (appID: String, token: String)?,
        voiceID: String,
        text: String,
        acting: Acting?,
        resourceOverride: String,
        extraBodyJSON: String = ""
    ) async throws -> (Data, String)? {
        let resourceId = resourceOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "seed-tts-2.0"
            : resourceOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: URL(string: "https://openspeech.bytedance.com/api/v3/tts/unidirectional")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 35
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(resourceId, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        if let pair = credentials {
            request.setValue(pair.appID, forHTTPHeaderField: "X-Api-App-Id")
            request.setValue(pair.token, forHTTPHeaderField: "X-Api-Access-Key")
        } else {
            request.setValue(rawKey, forHTTPHeaderField: "X-Api-Key")
        }

        var audioParams: [String: Any] = ["format": "mp3", "sample_rate": 24000]
        if let emo = acting?.emotion, !emo.isEmpty {
            audioParams["emotion"] = emo
        }
        var reqParams: [String: Any] = [
            "text": text,
            "speaker": voiceID,
            "audio_params": audioParams,
        ]
        var additions: [String: Any] = ["disable_markdown_filter": true]
        if let prev = acting?.prevContext, !prev.isEmpty {
            additions["context_texts"] = [prev]
        }
        if let inst = acting?.instruction, !inst.isEmpty {
            additions["instruction"] = inst
        }
        if let addData = try? JSONSerialization.data(withJSONObject: additions),
           let addStr = String(data: addData, encoding: .utf8) {
            reqParams["additions"] = addStr
        }
        Self.mergeExtraJSON(extraBodyJSON, into: &reqParams, protectedKeys: Self.protectedExtraBodyKeys(for: .volcengine))
        let body: [String: Any] = [
            "user": ["uid": "yuyue"],
            "req_params": reqParams,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if httpCode == 401 || httpCode == 403 {
            if credentials == nil { throw Failure.badKey(.volcengine) }
            return nil
        }
        guard (200 ..< 300).contains(httpCode),
              let textBody = String(data: data, encoding: .utf8) else {
            return nil
        }

        var audio = Data()
        for rawLine in textBody.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                continue
            }
            let code = (obj["code"] as? Int) ?? 0
            if code == 20_000_000 { break }
            if code != 0 {
                // Non-zero v3 code (e.g. voice not enabled on v3 resource): allow legacy v1 fallback if AppID|Token present.
                if credentials != nil { return nil }
                throw Failure.server(.volcengine, code, obj["message"] as? String)
            }
            if let b64 = obj["data"] as? String, !b64.isEmpty,
               let chunk = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                audio.append(chunk)
            }
        }
        guard !audio.isEmpty else { return nil }
        return (audio, Self.sniffExt(audio, fallback: "mp3"))
    }

    /// Zero-shot Fish Audio synthesis powered by a local `VoiceCard` (6–10s WAV + transcript).
    static func fetchFishZeroShot(
        text: String,
        referenceWav: Data,
        referenceText: String,
        acting: Acting?
    ) async throws -> (Data, String) {
        guard let key = Provider.fish.key, !key.isEmpty else { throw Failure.noKey(.fish) }
        var request = URLRequest(url: URL(string: "https://api.fish.audio/v1/tts")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 40
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.resolveFishTtsModel(for: .fish), forHTTPHeaderField: "model")
        let directedText: String = {
            if let dir = acting?.direction, !dir.isEmpty { return "[\(dir)] \(text)" }
            if let head = acting?.head, !head.isEmpty { return head + text }
            return text
        }()
        let body: [String: Any] = [
            "text": directedText,
            "format": "mp3",
            "mp3_bitrate": 128,
            "latency": "normal",
            "references": [
                [
                    "audio": referenceWav.base64EncodedString(),
                    "text": referenceText,
                ]
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else { throw Self.failure(.fish, code, data) }
        return (data, Self.sniffExt(data, fallback: "mp3"))
    }

    static let defaultFishModel = "s3-pro"

    static let fishBuiltInModels: [(id: String, name: String)] = [
        ("s3-pro", "S3 Pro · 推荐"),
        ("s3-pro-free", "S3 Pro Free · 免费额度"),
        ("drama-3", "Drama 3 · 表现力演绎"),
        ("s2.1-pro", "S2.1 Pro"),
        ("s2.1-pro-free", "S2.1 Pro Free"),
        ("s2-pro", "S2 Pro"),
        ("s1", "S1 · 旧版"),
    ]

    static func fishModelDisplayName(_ id: String) -> String {
        let norm = normalizeFishTtsModel(id)
        return fishBuiltInModels.first { $0.id.caseInsensitiveCompare(norm) == .orderedSame }?.name ?? norm
    }

    static func normalizeFishTtsModel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return defaultFishModel }
        let lower = s.lowercased()
        if lower.hasPrefix("fish-audio/") {
            s = String(s.dropFirst("fish-audio/".count))
        }
        if s.lowercased().hasSuffix(":free") {
            s = String(s.dropLast(":free".count)) + "-free"
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? defaultFishModel : s
    }

    static func resolveFishTtsModel(for provider: Provider) -> String {
        let saved = provider.savedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider.isLocal && saved.lowercased() == "kokoro" {
            return defaultFishModel
        }
        return normalizeFishTtsModel(saved)
    }

    static func availableFishModels(for provider: Provider = .fish) -> [String] {
        let cached = UserDefaults.standard.stringArray(forKey: provider.availableModelsName) ?? []
        var merged = mergedFishModels(discovered: cached)
        let current = resolveFishTtsModel(for: provider)
        if !merged.contains(where: { $0.caseInsensitiveCompare(current) == .orderedSame }) {
            merged.insert(current, at: 0)
        }
        return merged
    }

    static func isFishTtsEndpoint(_ rawURL: String) -> Bool {
        var s = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }
        if let q = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<q]) }
        while s.hasSuffix("/") { s.removeLast() }
        let lower = s.lowercased()
        if lower.contains("/compat/v1") || lower.contains("/openai/v1") || lower.hasSuffix("/audio/speech") {
            return false
        }
        if lower.hasSuffix("/v1/tts") { return true }
        if let host = URL(string: s)?.host?.lowercased(), host == "api.fish.audio" {
            return true
        }
        return false
    }

    static func fishOrigin(from rawURL: String) -> String {
        var s = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let q = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<q]) }
        while s.hasSuffix("/") { s.removeLast() }
        let lower = s.lowercased()
        if lower.hasSuffix("/v1/tts") {
            s = String(s.dropLast("/v1/tts".count))
        } else if lower.hasSuffix("/v1") {
            s = String(s.dropLast("/v1".count))
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func parseFishCatalogModels(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var rawItems: [Any] = []
        if let arr = json as? [Any] {
            rawItems = arr
        } else if let dict = json as? [String: Any] {
            if let d = dict["data"] as? [Any] { rawItems = d }
            else if let m = dict["models"] as? [Any] { rawItems = m }
        }
        let nonTtsTokens: Set<String> = ["transcribe", "asr", "whisper", "live3", "stt", "embedding", "rerank"]
        var seen = Set<String>()
        var out: [String] = []
        for item in rawItems {
            let rawID: String?
            if let s = item as? String {
                rawID = s
            } else if let d = item as? [String: Any] {
                rawID = (d["id"] as? String) ?? (d["name"] as? String)
            } else {
                rawID = nil
            }
            guard let raw = rawID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { continue }
            let norm = normalizeFishTtsModel(raw)
            let low = norm.lowercased()
            let tokens = low.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
            if tokens.contains(where: { nonTtsTokens.contains($0) })
                || (tokens.contains("voice") && tokens.contains("design"))
            {
                continue
            }
            if seen.insert(low).inserted {
                out.append(norm)
            }
        }
        return out
    }

    static func mergedFishModels(discovered: [String]) -> [String] {
        let builtInIDs = fishBuiltInModels.map(\.id)
        let builtInLower = Set(builtInIDs.map { $0.lowercased() })
        var seen = Set<String>()
        var out: [String] = []
        for raw in discovered {
            let norm = normalizeFishTtsModel(raw)
            let low = norm.lowercased()
            if !builtInLower.contains(low), seen.insert(low).inserted {
                out.append(norm)
            }
        }
        for id in builtInIDs {
            if seen.insert(id.lowercased()).inserted {
                out.append(id)
            }
        }
        return out
    }

    struct FishCatalogMeta: Sendable, Equatable {
        let pageNumber: Int
        let hasMore: Bool
        let total: Int
        let sortBy: String
    }

    struct FishVoicePage: Sendable, Equatable {
        let items: [[String]]
        let total: Int
        let pageNumber: Int
        let pageSize: Int
        let hasMore: Bool
    }

    struct CustomFishVoice: Identifiable, Sendable, Equatable {
        let id: String
        let name: String
    }

    static let fishCommunityPageSize = 50

    static func isFishProvider(_ provider: Provider) -> Bool {
        provider == .fish || (provider.isLocal && isFishTtsEndpoint(provider.savedURL))
    }

    static func fishOrigin(for provider: Provider) -> String {
        provider == .fish ? "https://api.fish.audio" : fishOrigin(from: provider.savedURL)
    }

    /// Extracts a Fish Audio `reference_id` from a raw ID, `reference_id=...` snippet, or web URL
    /// such as `https://fish.audio/m/<id>` / `https://fish.audio/zh-CN/model/<id>`.
    static func extractFishReferenceID(_ raw: String) -> String {
        let trimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`"))
        var s = raw.trimmingCharacters(in: trimChars)
        guard !s.isEmpty else { return "" }

        if s.contains("://"), let comps = URLComponents(string: s) {
            if let ref = comps.queryItems?.first(where: { $0.name.lowercased() == "reference_id" })?.value?
                .trimmingCharacters(in: trimChars),
               !ref.isEmpty,
               ref.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
               !ref.contains("/")
            {
                return ref
            }
            let segments = comps.path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            for i in 0 ..< segments.count {
                let seg = segments[i].lowercased()
                if (seg == "m" || seg == "model" || seg == "models"), i + 1 < segments.count {
                    let candidate = segments[i + 1].trimmingCharacters(in: trimChars)
                    if !candidate.isEmpty, candidate.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
                        return candidate
                    }
                }
            }
            let host = comps.host?.lowercased() ?? ""
            if (host == "fish.audio" || host.hasSuffix(".fish.audio")), let last = segments.last {
                let reserved: Set<String> = ["m", "model", "models", "discovery", "app", "tts", "v1", "zh-cn", "zh-tw", "en"]
                let candidate = last.trimmingCharacters(in: trimChars)
                if !candidate.isEmpty, !reserved.contains(candidate.lowercased()) {
                    return candidate
                }
            }
            return ""
        }

        let low = s.lowercased()
        if low.hasPrefix("reference_id=") {
            s = String(s.dropFirst("reference_id=".count)).trimmingCharacters(in: trimChars)
        } else if low.hasPrefix("reference_id:") {
            s = String(s.dropFirst("reference_id:".count)).trimmingCharacters(in: trimChars)
        }
        guard !s.isEmpty,
              s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !s.contains("/"),
              !s.contains("?"),
              !s.contains("#")
        else {
            return ""
        }
        return s
    }

    static func parseFishVoicePage(from data: Data, owned: Bool, pageNumber: Int, pageSize: Int) -> FishVoicePage {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return FishVoicePage(items: [], total: 0, pageNumber: pageNumber, pageSize: pageSize, hasMore: false)
        }
        let items: [[String: Any]]
        var total = 0
        var explicitHasMore: Bool?
        if let dict = json as? [String: Any], let arr = dict["items"] as? [[String: Any]] {
            items = arr
            if let t = dict["total"] as? Int {
                total = max(0, t)
            } else if let t = dict["total"] as? NSNumber {
                total = max(0, t.intValue)
            }
            if let hm = dict["has_more"] as? Bool {
                explicitHasMore = hm
            }
        } else if let arr = json as? [[String: Any]] {
            items = arr
        } else {
            return FishVoicePage(items: [], total: 0, pageNumber: pageNumber, pageSize: pageSize, hasMore: false)
        }
        var out: [[String]] = []
        out.reserveCapacity(items.count)
        for item in items {
            guard let id = (item["_id"] as? String) ?? (item["id"] as? String), !id.isEmpty,
                  let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty else {
                continue
            }
            if let type = (item["type"] as? String)?.lowercased(), !type.isEmpty, type != "tts" {
                continue
            }
            if let state = (item["state"] as? String)?.lowercased(), state == "failed" {
                continue
            }
            let title = owned && !rawTitle.contains("我的音色") ? "\(rawTitle) · 我的音色" : rawTitle
            out.append([id, title, "", "", ""])
        }
        let effectiveSize = max(1, pageSize)
        let hasMore: Bool = if let explicitHasMore {
            explicitHasMore
        } else if total > 0 {
            pageNumber * effectiveSize < total
        } else {
            items.count >= effectiveSize
        }
        return FishVoicePage(items: out, total: total, pageNumber: pageNumber, pageSize: effectiveSize, hasMore: hasMore)
    }

    static func parseFishVoiceItems(from data: Data, owned: Bool) -> [[String]] {
        parseFishVoicePage(from: data, owned: owned, pageNumber: 1, pageSize: fishCommunityPageSize).items
    }

    static func parseFishSingleVoiceItem(from data: Data, fallbackID: String) -> (id: String, title: String, rejectedNonTTS: Bool)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let obj = (json["data"] as? [String: Any]) ?? (json["item"] as? [String: Any]) ?? json
        if let type = (obj["type"] as? String)?.lowercased(), !type.isEmpty, type != "tts" {
            return (fallbackID, "", true)
        }
        if let state = (obj["state"] as? String)?.lowercased(), state == "failed" {
            return nil
        }
        let id = ((obj["_id"] as? String) ?? (obj["id"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedID = (id?.isEmpty == false) ? id! : fallbackID
        let rawTitle = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (resolvedID, rawTitle, false)
    }

    static func mergeFishVoiceRows(custom: [[String]], catalog: [[String]], includeDefault: Bool) -> [[String]] {
        var out: [[String]] = []
        var seen = Set<String>()
        if includeDefault {
            out.append(["default", "Fish Audio · 默认自然旁白", "", "female", "young"])
            seen.insert("default")
        }
        for row in custom {
            guard row.count >= 2, !row[0].isEmpty, seen.insert(row[0]).inserted else { continue }
            out.append(row)
        }
        for row in catalog {
            guard row.count >= 2, !row[0].isEmpty, seen.insert(row[0]).inserted else { continue }
            out.append(row)
        }
        return out
    }

    nonisolated struct CustomVoiceEntry: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let lang: String
    }

    nonisolated struct LocalAdvancedParams: Equatable, Sendable {
        enum ResponseFormat: String, CaseIterable, Sendable {
            case auto, mp3, wav, opus, aac

            var title: String {
                switch self {
                case .auto: String(localized: "自动")
                case .mp3: "MP3"
                case .wav: "WAV"
                case .opus: "Opus"
                case .aac: "AAC"
                }
            }
        }

        enum LanguageMode: String, CaseIterable, Sendable {
            case off, auto, custom

            var title: String {
                switch self {
                case .off: String(localized: "不发送")
                case .auto: String(localized: "跟随当前书籍")
                case .custom: String(localized: "自定义")
                }
            }
        }

        var responseFormat: ResponseFormat = .auto
        var languageMode: LanguageMode = .off
        var customLanguage: String = ""
        var modelOverride: String = ""
        var defaultInstructions: String = ""
        var extraBodyJSON: String = ""
        var customHeadersJSON: String = ""

        var isDefault: Bool {
            responseFormat == .auto
                && languageMode == .off
                && customLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && modelOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && defaultInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && extraBodyJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && customHeadersJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        /// Deterministic SHA-256 fingerprint (never process-local Swift `hashValue`) for audio cache invalidation.
        var cacheSignature: String {
            guard !isDefault else { return "" }
            let raw = [
                responseFormat.rawValue,
                languageMode.rawValue,
                customLanguage.trimmingCharacters(in: .whitespacesAndNewlines),
                modelOverride.trimmingCharacters(in: .whitespacesAndNewlines),
                defaultInstructions.trimmingCharacters(in: .whitespacesAndNewlines),
                extraBodyJSON.trimmingCharacters(in: .whitespacesAndNewlines),
                customHeadersJSON.trimmingCharacters(in: .whitespacesAndNewlines),
            ].joined(separator: "\u{1F}")
            return SHA256.hash(data: Data(raw.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    static func parseJSONObject(_ raw: String) -> [String: Any]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    static func parseCustomHeaders(_ raw: String) -> [String: String] {
        guard let obj = parseJSONObject(raw), !obj.isEmpty else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in obj {
            let hk = k.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hk.isEmpty else { continue }
            out[hk] = "\(v)"
        }
        return out
    }

    static func resolveModelOverride(_ override: String, fallback: String) -> String {
        let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    static func mergeInstructions(default defaultInst: String, acting actingInst: String?) -> String? {
        let parts = [
            defaultInst.trimmingCharacters(in: .whitespacesAndNewlines),
            actingInst?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
        ].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    nonisolated enum ExtraParamValueType: String, CaseIterable, Sendable {
        case auto, string, number, boolean

        var next: Self {
            switch self {
            case .auto: .string
            case .string: .number
            case .number: .boolean
            case .boolean: .auto
            }
        }
    }

    nonisolated struct ExtraParamRow: Identifiable, Equatable, Sendable {
        var id = UUID()
        var key: String
        var value: String
        var valueType: ExtraParamValueType = .auto
    }

    nonisolated struct HeaderRow: Identifiable, Equatable, Sendable {
        var id = UUID()
        var key: String
        var value: String
    }

    nonisolated struct ParsedCurlImport: Equatable, Sendable {
        var modelOverride: String?
        var instructions: String?
        var responseFormat: LocalAdvancedParams.ResponseFormat?
        var headers: [HeaderRow]
        var extraRows: [ExtraParamRow]
    }

    private static func parseNumericLiteral(_ trimmed: String) -> Any? {
        guard !trimmed.isEmpty else { return nil }
        var idx = trimmed.startIndex
        if trimmed[idx] == "-" {
            idx = trimmed.index(after: idx)
            guard idx < trimmed.endIndex else { return nil }
        }
        var seenDigitBeforeDot = false
        var seenDot = false
        var seenDigitAfterDot = false
        while idx < trimmed.endIndex {
            let c = trimmed[idx]
            if c >= "0" && c <= "9" {
                if seenDot { seenDigitAfterDot = true } else { seenDigitBeforeDot = true }
            } else if c == "." && !seenDot && seenDigitBeforeDot {
                seenDot = true
            } else {
                return nil
            }
            idx = trimmed.index(after: idx)
        }
        guard seenDigitBeforeDot, !seenDot || seenDigitAfterDot else { return nil }
        if !seenDot, let i = Int(trimmed) {
            return i
        }
        return Double(trimmed)
    }

    static func inferExtraParamValue(_ raw: String, type: ExtraParamValueType = .auto) -> (label: String, jsonValue: Any) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch type {
        case .string:
            return (String(localized: "文本"), raw)
        case .number:
            if let n = parseNumericLiteral(trimmed) {
                return (String(localized: "数字"), n)
            }
            return (String(localized: "数字"), raw)
        case .boolean:
            let low = trimmed.lowercased()
            if low == "true" || low == "1" {
                return (String(localized: "布尔"), true)
            }
            if low == "false" || low == "0" {
                return (String(localized: "布尔"), false)
            }
            return (String(localized: "布尔"), raw)
        case .auto:
            let low = trimmed.lowercased()
            if low == "true" {
                return (String(localized: "布尔"), true)
            }
            if low == "false" {
                return (String(localized: "布尔"), false)
            }
            if let n = parseNumericLiteral(trimmed) {
                return (String(localized: "数字"), n)
            }
            if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
                || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
               let data = trimmed.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data),
               (parsed is [String: Any] || parsed is [Any]) {
                return ("JSON", parsed)
            }
            return (String(localized: "文本"), raw)
        }
    }

    private static func extraParamRow(key: String, jsonValue: Any) -> ExtraParamRow {
        if let str = jsonValue as? String {
            let inferred = inferExtraParamValue(str, type: .auto).jsonValue
            let forcedString = !(inferred is String)
            return ExtraParamRow(key: key, value: str, valueType: forcedString ? .string : .auto)
        }
        if let num = jsonValue as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return ExtraParamRow(key: key, value: num.boolValue ? "true" : "false", valueType: .auto)
            }
            return ExtraParamRow(key: key, value: num.stringValue, valueType: .auto)
        }
        if JSONSerialization.isValidJSONObject(jsonValue),
           let data = try? JSONSerialization.data(withJSONObject: jsonValue, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return ExtraParamRow(key: key, value: str, valueType: .auto)
        }
        return ExtraParamRow(key: key, value: "\(jsonValue)", valueType: .auto)
    }

    static func parseExtraParamRows(from json: String) -> [ExtraParamRow]? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        guard let obj = parseJSONObject(trimmed) else { return nil }
        return obj.keys.sorted().compactMap { key in
            guard let val = obj[key] else { return nil }
            return extraParamRow(key: key, jsonValue: val)
        }
    }

    static func encodeExtraParamRows(_ rows: [ExtraParamRow]) -> String {
        var dict: [String: Any] = [:]
        for row in rows {
            let key = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            dict[key] = inferExtraParamValue(row.value, type: row.valueType).jsonValue
        }
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    static func parseHeaderRows(from json: String) -> [HeaderRow] {
        let headers = parseCustomHeaders(json)
        return headers.keys.sorted().map { k in
            HeaderRow(key: k, value: headers[k] ?? "")
        }
    }

    static func encodeHeaderRows(_ rows: [HeaderRow]) -> String {
        var dict: [String: String] = [:]
        for row in rows {
            let key = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            dict[key] = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    private static func tokenizeShellArgs(_ raw: String) -> [String] {
        let normalized = raw
            .replacingOccurrences(of: "\\\r\n", with: " ")
            .replacingOccurrences(of: "\\\n", with: " ")
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in normalized {
            if escaped {
                current.append(ch)
                escaped = false
                inToken = true
                continue
            }
            if inSingle {
                if ch == "'" {
                    inSingle = false
                } else {
                    current.append(ch)
                }
                continue
            }
            if inDouble {
                if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDouble = false
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\\" {
                escaped = true
                inToken = true
            } else if ch == "'" {
                inSingle = true
                inToken = true
            } else if ch == "\"" {
                inDouble = true
                inToken = true
            } else if ch.isWhitespace {
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
            } else {
                current.append(ch)
                inToken = true
            }
        }
        if inToken {
            tokens.append(current)
        }
        return tokens
    }

    static func parseCurlOrJson(_ raw: String, provider: Provider) -> ParsedCurlImport? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var headers: [HeaderRow] = []
        var jsonPayload: String?
        let isCurl = trimmed.lowercased().hasPrefix("curl ")
            || trimmed.lowercased().hasPrefix("curl\t")
            || trimmed.lowercased().hasPrefix("curl\n")
            || trimmed.lowercased() == "curl"

        if isCurl {
            let tokens = tokenizeShellArgs(trimmed)
            var i = 1
            while i < tokens.count {
                let tok = tokens[i]
                func parseHeaderString(_ value: String) {
                    guard provider.isLocal, let colon = value.firstIndex(of: ":") else { return }
                    let k = String(value[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let v = String(value[value.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let lowerK = k.lowercased()
                    guard !k.isEmpty, lowerK != "content-type", lowerK != "authorization" else { return }
                    headers.removeAll { $0.key.caseInsensitiveCompare(k) == .orderedSame }
                    headers.append(HeaderRow(key: k, value: v))
                }

                if tok == "-H" || tok == "--header" {
                    if i + 1 < tokens.count {
                        parseHeaderString(tokens[i + 1])
                        i += 2
                        continue
                    }
                } else if tok.hasPrefix("--header=") {
                    parseHeaderString(String(tok.dropFirst("--header=".count)))
                } else if tok.hasPrefix("-H"), tok.count > 2 {
                    parseHeaderString(String(tok.dropFirst(2)))
                } else if tok == "-d" || tok == "--data" || tok == "--data-raw" || tok == "--data-binary" || tok == "--data-ascii" {
                    if i + 1 < tokens.count {
                        jsonPayload = tokens[i + 1]
                        i += 2
                        continue
                    }
                } else if tok.hasPrefix("--data=") {
                    jsonPayload = String(tok.dropFirst("--data=".count))
                } else if tok.hasPrefix("--data-raw=") {
                    jsonPayload = String(tok.dropFirst("--data-raw=".count))
                } else if tok.hasPrefix("-d"), tok.count > 2 {
                    jsonPayload = String(tok.dropFirst(2))
                }
                i += 1
            }
            if jsonPayload == nil && headers.isEmpty {
                return nil
            }
        } else {
            jsonPayload = trimmed
        }

        var modelOverride: String?
        var instructions: String?
        var responseFormat: LocalAdvancedParams.ResponseFormat?
        var extraRows: [ExtraParamRow] = []

        if let payload = jsonPayload?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !payload.isEmpty, let obj = parseJSONObject(payload) else {
                return nil
            }
            let protected = protectedExtraKeys(for: provider)
            let supportsInst = provider.isLocal || provider.supportsCloudInstructions
            let modelKey = provider == .elevenlabs ? "model_id" : "model"

            for key in obj.keys.sorted() {
                guard let val = obj[key] else { continue }
                let lowerKey = key.lowercased()
                if lowerKey == modelKey || (provider == .elevenlabs && lowerKey == "model"),
                   let s = val as? String {
                    let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        modelOverride = clean
                        continue
                    }
                }
                if supportsInst, lowerKey == "instructions", let s = val as? String {
                    let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        instructions = clean
                        continue
                    }
                }
                if provider.isLocal, lowerKey == "response_format", let s = val as? String {
                    let clean = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if let fmt = LocalAdvancedParams.ResponseFormat(rawValue: clean), fmt != .auto {
                        responseFormat = fmt
                        continue
                    }
                }
                if protected.contains(lowerKey) {
                    continue
                }
                extraRows.append(extraParamRow(key: key, jsonValue: val))
            }
        }

        return ParsedCurlImport(
            modelOverride: modelOverride,
            instructions: instructions,
            responseFormat: responseFormat,
            headers: headers,
            extraRows: extraRows
        )
    }

    static func protectedExtraKeys(for provider: Provider) -> Set<String> {
        switch provider {
        case .openai, .moss, .siliconflow:
            ["input", "voice"]
        case .dashscope:
            ["input"]
        case .minimax:
            ["text", "stream", "output_format"]
        case .elevenlabs:
            ["text"]
        case .gemini:
            ["contents"]
        case .xiaomi:
            ["messages", "audio"]
        case .volcengine:
            ["text", "app", "user"]
        case .voicestudio, .voicebox, .mlxaudio, .speaches, .local:
            ["input"]
        default:
            []
        }
    }

    static func protectedExtraBodyKeys(for provider: Provider) -> Set<String> {
        protectedExtraKeys(for: provider)
    }

    static func mergeExtraJSON(_ rawJSON: String, into body: inout [String: Any], protectedKeys: Set<String>) {
        guard let extra = parseJSONObject(rawJSON), !extra.isEmpty else { return }
        for (k, v) in extra where !protectedKeys.contains(k) && !protectedKeys.contains(k.lowercased()) {
            body[k] = v
        }
    }

    static func applyCloudAdvancedParams(
        for provider: Provider,
        body: inout [String: Any],
        params: LocalAdvancedParams,
        acting: Acting? = nil,
        fallbackModel: String? = nil,
        modelKey: String = "model",
        applyInstructionsKey: String? = nil
    ) {
        if let fallbackModel {
            body[modelKey] = resolveModelOverride(params.modelOverride, fallback: fallbackModel)
        }
        if let key = applyInstructionsKey,
           let inst = mergeInstructions(default: params.defaultInstructions, acting: acting?.instruction) {
            body[key] = inst
        }
        mergeExtraJSON(params.extraBodyJSON, into: &body, protectedKeys: protectedExtraBodyKeys(for: provider))
    }

    static func mergeCustomVoices(for provider: Provider, base: [CloudVoice]) -> [CloudVoice] {
        let custom = customVoices(for: provider).map {
            CloudVoice(provider: provider, voiceID: $0.id, name: $0.name, language: $0.lang.isEmpty ? nil : $0.lang)
        }
        var seen = Set<String>()
        return (custom + base).filter { seen.insert($0.voiceID.lowercased()).inserted }
    }

    static func customVoices(for provider: Provider) -> [CustomVoiceEntry] {
        let rows = UserDefaults.standard.array(forKey: provider.customVoicesName) as? [[String]] ?? []
        return rows.compactMap { row in
            guard row.count >= 2, !row[0].isEmpty else { return nil }
            let lang = row.count > 2 ? row[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return CustomVoiceEntry(id: row[0], name: row[1], lang: lang)
        }
    }

    static func saveCustomVoice(for provider: Provider, id: String, name: String, lang: String) {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? cleanID : trimmedName
        let cleanLang = lang.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows = UserDefaults.standard.array(forKey: provider.customVoicesName) as? [[String]] ?? []
        rows.removeAll { $0.first?.caseInsensitiveCompare(cleanID) == .orderedSame }
        rows.insert([cleanID, displayName, cleanLang, "", ""], at: 0)
        UserDefaults.standard.set(rows, forKey: provider.customVoicesName)
    }

    static func removeCustomVoice(for provider: Provider, id: String) {
        var rows = UserDefaults.standard.array(forKey: provider.customVoicesName) as? [[String]] ?? []
        rows.removeAll { $0.first == id }
        if rows.isEmpty {
            UserDefaults.standard.removeObject(forKey: provider.customVoicesName)
        } else {
            UserDefaults.standard.set(rows, forKey: provider.customVoicesName)
        }
    }

    static func customFishVoices(for provider: Provider) -> [CustomFishVoice] {
        let rows = UserDefaults.standard.array(forKey: provider.customVoicesName) as? [[String]] ?? []
        return rows.compactMap { row in
            guard row.count >= 2, !row[0].isEmpty else { return nil }
            return CustomFishVoice(id: row[0], name: row[1])
        }
    }

    static func saveCustomFishVoice(for provider: Provider, id: String, name: String) {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID != "default" else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? String(localized: "自定义音色 · \(String(cleanID.prefix(12)))") : trimmedName
        var rows = UserDefaults.standard.array(forKey: provider.customVoicesName) as? [[String]] ?? []
        rows.removeAll { $0.first == cleanID }
        rows.insert([cleanID, displayName, "", "", ""], at: 0)
        UserDefaults.standard.set(rows, forKey: provider.customVoicesName)
    }

    static func removeCustomFishVoice(for provider: Provider, id: String) {
        var rows = UserDefaults.standard.array(forKey: provider.customVoicesName) as? [[String]] ?? []
        rows.removeAll { $0.first == id }
        if rows.isEmpty {
            UserDefaults.standard.removeObject(forKey: provider.customVoicesName)
        } else {
            UserDefaults.standard.set(rows, forKey: provider.customVoicesName)
        }
    }

    static func fishCatalogMeta(for provider: Provider) -> FishCatalogMeta {
        if let dict = UserDefaults.standard.dictionary(forKey: provider.fishCatalogMetaName) {
            let page = (dict["page"] as? Int) ?? 1
            let hasMore = (dict["hasMore"] as? Bool) ?? false
            let total = (dict["total"] as? Int) ?? 0
            let sort = (dict["sort"] as? String) ?? "score"
            return FishCatalogMeta(pageNumber: page, hasMore: hasMore, total: total, sortBy: sort.isEmpty ? "score" : sort)
        }
        // Legacy cache created before pagination metadata existed: allow loading page 1 (size 50) without skipping voices 31..50.
        let cachedCount = (UserDefaults.standard.array(forKey: provider.voicesName) as? [[String]] ?? []).count
        if isFishProvider(provider), cachedCount >= 25 {
            return FishCatalogMeta(pageNumber: 0, hasMore: true, total: 0, sortBy: "score")
        }
        return FishCatalogMeta(pageNumber: 1, hasMore: false, total: 0, sortBy: "score")
    }

    private static func saveFishCatalogMeta(_ meta: FishCatalogMeta, for provider: Provider) {
        UserDefaults.standard.set(
            [
                "page": meta.pageNumber,
                "hasMore": meta.hasMore,
                "total": meta.total,
                "sort": meta.sortBy,
            ],
            forKey: provider.fishCatalogMetaName
        )
    }

    private static func fishModelQueryURL(origin: String, pageNumber: Int, pageSize: Int, sortBy: String, selfOnly: Bool = false, title: String? = nil) -> URL? {
        guard var comps = URLComponents(string: "\(origin)/model") else { return nil }
        var items: [URLQueryItem] = []
        if selfOnly {
            items.append(URLQueryItem(name: "self", value: "true"))
        }
        items.append(URLQueryItem(name: "page_size", value: String(pageSize)))
        items.append(URLQueryItem(name: "page_number", value: String(max(1, pageNumber))))
        items.append(URLQueryItem(name: "sort_by", value: sortBy))
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                items.append(URLQueryItem(name: "title", value: trimmed))
            }
        }
        comps.queryItems = items
        return comps.url
    }

    private static func fishModelDetailURL(origin: String, id: String) -> URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "\(origin)/model/\(encoded)")
    }

    /// Adds a custom Fish `reference_id` (or pasted `fish.audio/m/<id>` link), looking up its title
    /// via `GET /model/{id}` when available.
    static func addCustomFishVoice(
        for provider: Provider,
        rawInput: String,
        customName: String? = nil
    ) async throws -> CustomFishVoice {
        let extracted = extractFishReferenceID(rawInput)
        guard !extracted.isEmpty else { throw Failure.invalidReferenceID }
        let cleanCustomName = (customName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = fishOrigin(for: provider)
        let isOfficialFish = provider == .fish || URL(string: origin)?.host?.lowercased() == "api.fish.audio"

        var resolvedID = extracted
        var resolvedName = cleanCustomName

        if let url = fishModelDetailURL(origin: origin, id: extracted) {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 12
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }

            var req = URLRequest(url: url, timeoutInterval: 12)
            if let key = provider.key, !key.isEmpty {
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            do {
                let (data, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 || code == 403 {
                    throw failure(provider, code, data)
                }
                if (200 ..< 300).contains(code) {
                    if let parsed = parseFishSingleVoiceItem(from: data, fallbackID: extracted) {
                        if parsed.rejectedNonTTS {
                            throw Failure.nonTTSModel(provider)
                        }
                        resolvedID = parsed.id
                        if resolvedName.isEmpty, !parsed.title.isEmpty {
                            resolvedName = parsed.title
                        }
                    }
                } else if code == 404, isOfficialFish, cleanCustomName.isEmpty {
                    throw Failure.voiceNotFound(provider, extracted)
                }
            } catch let f as Failure {
                throw f
            } catch {
                if isOfficialFish, cleanCustomName.isEmpty {
                    throw error
                }
            }
        }

        if resolvedName.isEmpty {
            resolvedName = String(localized: "自定义音色 · \(String(resolvedID.prefix(12)))")
        }
        saveCustomFishVoice(for: provider, id: resolvedID, name: resolvedName)
        return CustomFishVoice(id: resolvedID, name: resolvedName)
    }

    /// Loads the next page of Fish Audio community voice models and appends them to the cached catalog.
    static func loadMoreFishVoices(for provider: Provider) async throws -> (added: Int, totalLoaded: Int, meta: FishCatalogMeta) {
        guard isFishProvider(provider) else {
            return (0, 0, FishCatalogMeta(pageNumber: 1, hasMore: false, total: 0, sortBy: "score"))
        }
        if provider == .fish, provider.key == nil {
            throw Failure.noKey(provider)
        }
        let origin = fishOrigin(for: provider)
        let prev = fishCatalogMeta(for: provider)
        let nextPage = prev.pageNumber + 1
        guard let url = fishModelQueryURL(origin: origin, pageNumber: nextPage, pageSize: fishCommunityPageSize, sortBy: prev.sortBy) else {
            throw URLError(.badURL)
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, timeoutInterval: 15)
        if let key = provider.key, !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else {
            throw failure(provider, code, data)
        }

        let page = parseFishVoicePage(from: data, owned: false, pageNumber: nextPage, pageSize: fishCommunityPageSize)
        var existing = UserDefaults.standard.array(forKey: provider.voicesName) as? [[String]] ?? []
        var seen = Set(existing.compactMap(\.first))
        var added = 0
        for row in page.items {
            guard let id = row.first, !id.isEmpty, seen.insert(id).inserted else { continue }
            existing.append(row)
            added += 1
        }
        UserDefaults.standard.set(existing, forKey: provider.voicesName)

        let newMeta = FishCatalogMeta(
            pageNumber: nextPage,
            hasMore: page.hasMore,
            total: page.total > 0 ? page.total : prev.total,
            sortBy: prev.sortBy
        )
        saveFishCatalogMeta(newMeta, for: provider)

        let mergedCount = fishVoicesForProvider(provider).count
        return (added, mergedCount, newMeta)
    }

    /// Searches Fish Audio's full online voice library with pagination.
    static func searchFishVoices(
        for provider: Provider,
        query: String,
        pageNumber: Int = 1
    ) async throws -> (voices: [CloudVoice], total: Int, pageNumber: Int, hasMore: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isFishProvider(provider), !trimmed.isEmpty else {
            return ([], 0, 1, false)
        }
        if provider == .fish, provider.key == nil {
            throw Failure.noKey(provider)
        }
        let origin = fishOrigin(for: provider)
        let targetPage = max(1, pageNumber)
        guard let url = fishModelQueryURL(origin: origin, pageNumber: targetPage, pageSize: fishCommunityPageSize, sortBy: "score", title: trimmed) else {
            throw URLError(.badURL)
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, timeoutInterval: 15)
        if let key = provider.key, !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(code) else {
            throw failure(provider, code, data)
        }

        let page = parseFishVoicePage(from: data, owned: false, pageNumber: targetPage, pageSize: fishCommunityPageSize)
        let voices = page.items.compactMap { row -> CloudVoice? in
            guard row.count >= 2 else { return nil }
            return CloudVoice(provider: provider, voiceID: row[0], name: row[1], language: nil)
        }
        return (voices, page.total, targetPage, page.hasMore)
    }

    private static func fishVoicesForProvider(_ p: Provider) -> [CloudVoice] {
        let customRows = UserDefaults.standard.array(forKey: p.customVoicesName) as? [[String]] ?? []
        var catalogRows = UserDefaults.standard.array(forKey: p.voicesName) as? [[String]] ?? []
        if p.isLocal {
            let probed = LocalVoiceProbe.shared.discoveredVoices(for: p)
            if catalogRows.isEmpty && !probed.isEmpty {
                catalogRows = probed.map { [$0.id, $0.name, "", $0.gender, ""] }
            }
        }
        let merged = mergeFishVoiceRows(custom: customRows, catalog: catalogRows, includeDefault: true)
        return merged.compactMap { v in
            guard v.count >= 2 else { return nil }
            func at(_ i: Int) -> String? { v.count > i && !v[i].isEmpty ? v[i] : nil }
            return CloudVoice(provider: p, voiceID: v[0], name: v[1], language: at(2), gender: at(3), age: at(4))
        }
    }

    private static func fetchFishCatalog(
        origin: String,
        key: String?,
        provider: Provider,
        timeout: TimeInterval,
        requireAuth: Bool
    ) async throws -> (voices: [[String]], models: [String], meta: FishCatalogMeta) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        func getRaw(_ url: URL) async throws -> (code: Int, data: Data) {
            var req = URLRequest(url: url, timeoutInterval: timeout)
            if let key, !key.isEmpty {
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (code, data)
        }

        func getRawStr(_ urlStr: String) async throws -> (code: Int, data: Data) {
            guard let url = URL(string: urlStr) else { throw URLError(.badURL) }
            return try await getRaw(url)
        }

        var anyReachable = false
        var lastFailure: Error?
        var mergedVoices: [[String]] = []
        var seenVoiceIDs = Set<String>()

        func appendVoices(_ rows: [[String]]) {
            for row in rows {
                guard let id = row.first, !id.isEmpty, seenVoiceIDs.insert(id).inserted else { continue }
                mergedVoices.append(row)
            }
        }

        // 1. User's own created/cloned voice models (up to 4 pages = 200 personal voices, newest first)
        for ownedPage in 1 ... 4 {
            guard let url = fishModelQueryURL(origin: origin, pageNumber: ownedPage, pageSize: fishCommunityPageSize, sortBy: "created_at", selfOnly: true) else {
                break
            }
            do {
                let (code, data) = try await getRaw(url)
                if code == 401 || code == 403 { throw failure(provider, code, data) }
                if (200 ..< 300).contains(code) {
                    anyReachable = true
                    let page = parseFishVoicePage(from: data, owned: true, pageNumber: ownedPage, pageSize: fishCommunityPageSize)
                    appendVoices(page.items)
                    if !page.hasMore || page.items.isEmpty { break }
                } else {
                    if ownedPage == 1 { lastFailure = failure(provider, code, data) }
                    break
                }
            } catch let f as Failure {
                throw f
            } catch {
                if ownedPage == 1 { lastFailure = error }
                break
            }
        }

        // 2. Community voice models page 1 (page_size=50, high score, fallback to task_count)
        var gotCommunity = false
        var communityMeta = FishCatalogMeta(pageNumber: 1, hasMore: false, total: 0, sortBy: "score")
        for sort in ["score", "task_count"] where !gotCommunity {
            guard let url = fishModelQueryURL(origin: origin, pageNumber: 1, pageSize: fishCommunityPageSize, sortBy: sort) else {
                continue
            }
            do {
                let (code, data) = try await getRaw(url)
                if code == 401 || code == 403 { throw failure(provider, code, data) }
                if (200 ..< 300).contains(code) {
                    anyReachable = true
                    let page = parseFishVoicePage(from: data, owned: false, pageNumber: 1, pageSize: fishCommunityPageSize)
                    appendVoices(page.items)
                    if !page.items.isEmpty {
                        gotCommunity = true
                        communityMeta = FishCatalogMeta(pageNumber: 1, hasMore: page.hasMore, total: page.total, sortBy: sort)
                    }
                } else if lastFailure == nil {
                    lastFailure = failure(provider, code, data)
                }
            } catch let f as Failure {
                throw f
            } catch {
                if lastFailure == nil { lastFailure = error }
            }
        }

        // 3. Dynamic TTS engine models catalog (/compat/v1/models, fallback /v1/models)
        var discoveredModels: [String] = []
        for path in ["\(origin)/compat/v1/models", "\(origin)/v1/models"] {
            if let (code, data) = try? await getRawStr(path) {
                if code == 401 || code == 403 {
                    if !anyReachable { throw failure(provider, code, data) }
                    break
                }
                if (200 ..< 300).contains(code) {
                    anyReachable = true
                    let parsed = parseFishCatalogModels(from: data)
                    if !parsed.isEmpty {
                        discoveredModels = parsed
                        break
                    }
                }
            }
        }

        // 4. Self-hosted Fish Speech health fallback for custom/local /v1/tts servers
        if !anyReachable && !requireAuth {
            if let (code, _) = try? await getRawStr("\(origin)/v1/health"), (200 ..< 300).contains(code) {
                anyReachable = true
            }
        }

        guard anyReachable else {
            throw lastFailure ?? URLError(.cannotConnectToHost)
        }
        return (mergedVoices, mergedFishModels(discovered: discoveredModels), communityMeta)
    }

    static func speechEndpoint(from rawBase: String) -> URL? {
        var s = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        if isFishTtsEndpoint(s) {
            return URL(string: fishOrigin(from: s) + "/v1/tts")
        }
        if s.hasSuffix("/audio/speech") { return URL(string: s) }
        if !s.hasSuffix("/v1") && !s.contains("/v1/") {
            s += "/v1"
        }
        return URL(string: s + "/audio/speech")
    }

    static func normalizedBaseV1(_ rawBase: String) -> String {
        var s = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if isFishTtsEndpoint(s) {
            return fishOrigin(from: s) + "/v1/tts"
        }
        if s.hasSuffix("/audio/speech") {
            s = String(s.dropLast("/audio/speech".count))
        }
        if !s.isEmpty && !s.hasSuffix("/v1") {
            s += "/v1"
        }
        return s
    }

    private static func splitSiliconFlowVoice(_ id: String) -> (model: String, voice: String) {
        if let bar = id.firstIndex(of: "|") {
            return (String(id[..<bar]), String(id[id.index(after: bar)...]))
        }
        if let colon = id.firstIndex(of: ":"), id.hasPrefix("FunAudioLLM/") || id.hasPrefix("fishaudio/") || id.hasPrefix("IndexTeam/") {
            return (String(id[..<colon]), id)
        }
        return ("FunAudioLLM/CosyVoice2-0.5B", id)
    }

    private static func decodeHex(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count >= 4, chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        func val(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: b - 48
            case 65...70: b - 55
            case 97...102: b - 87
            default: nil
            }
        }
        var i = 0
        while i < chars.count {
            guard let hi = val(chars[i]), let lo = val(chars[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
            i += 2
        }
        return out
    }

    /// Escapes XML text and attribute values and strips XML 1.0 illegal control characters.
    static func escapeXML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let valid = v == 0x09 || v == 0x0A || v == 0x0D
                || (0x20 ... 0xD7FF).contains(v)
                || (0xE000 ... 0xFFFD).contains(v)
                || (0x10000 ... 0x10FFFF).contains(v)
            guard valid else { continue }
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "'": out += "&apos;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func sniffExt(_ data: Data, fallback: String) -> String {
        if data.count >= 4 {
            let head = Array(data.prefix(4))
            if head == [0x52, 0x49, 0x46, 0x46] { return "wav" }   // RIFF
            if head == [0x66, 0x4C, 0x61, 0x43] { return "flac" }  // fLaC
            if head == [0x4F, 0x67, 0x67, 0x53] { return "ogg" }   // OggS
            if head[0] == 0x49 && head[1] == 0x44 && head[2] == 0x33 { return "mp3" } // ID3
            if head[0] == 0xFF && (head[1] & 0xE0) == 0xE0 { return "mp3" }
        }
        return fallback
    }

    static func failure(_ p: Provider, _ code: Int, _ data: Data) -> Failure {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = json?["detail"] as? [String: Any]
        let message = (json?["error"] as? [String: Any])?["message"] as? String
            ?? detail?["message"] as? String
            ?? json?["message"] as? String
        let errorCode = ((json?["error"] as? [String: Any])?["code"] as? String)?.lowercased()
        switch code {
        case 401, 403: return (detail?["status"] as? String) == "quota_exceeded" ? .noCredit(p) : .badKey(p)
        case 402: return .noCredit(p)
        case 429: return errorCode == "insufficient_quota" ? .noCredit(p) : .busy(p)
        default: return .server(p, code, message)
        }
    }

    // MARK: Audio

    static func decode(url: URL) throws -> Speech? {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw Failure.unreadable
        }
        try file.read(into: buffer)
        return Speech.make(from: [buffer])
    }

    static func decode(_ data: Data, ext: String = "wav") throws -> Speech? {
        let realExt = sniffExt(data, fallback: ext)
        let tmp = FileManager.default.temporaryDirectory.appending(path: "voice-\(UUID().uuidString).\(realExt)")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        return try decode(url: tmp)
    }

    static func decodeGeminiAudioResponse(_ data: Data) throws -> (Data, String) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw Failure.unreadable
        }
        for part in parts {
            guard let inline = part["inlineData"] as? [String: Any],
                  let b64 = inline["data"] as? String,
                  let raw = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  !raw.isEmpty else { continue }
            let mime = (inline["mimeType"] as? String ?? "").lowercased()
            if mime.contains("pcm") || mime.contains("l16") {
                var rate = 24_000
                if let r = mime.range(of: "rate=") {
                    let digits = mime[r.upperBound...].prefix(while: \.isNumber)
                    if let parsed = Int(digits), parsed >= 8_000, parsed <= 96_000 {
                        rate = parsed
                    }
                }
                return (wav(pcm: raw, rate: rate), "wav")
            }
            return (raw, sniffExt(raw, fallback: mime.contains("mpeg") ? "mp3" : "wav"))
        }
        throw Failure.unreadable
    }

    static func wav(pcm: Data, rate: Int) -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + pcm.count))
        d.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); put(UInt32(pcm.count))
        d.append(pcm)
        return d
    }

    // MARK: Built-in preset voice tables

    static let edgeVoices: [(id: String, name: String, lang: String, gender: String, age: String)] = [
        ("zh-CN-XiaoxiaoNeural", "晓晓 · 温暖自然女声", "zh-CN", "female", "young"),
        ("zh-CN-YunxiNeural", "云希 · 阳光清朗男声", "zh-CN", "male", "young"),
        ("zh-CN-YunjianNeural", "云健 · 沉稳播讲男声", "zh-CN", "male", "middle_aged"),
        ("zh-CN-XiaoyiNeural", "晓伊 · 灵动活泼女声", "zh-CN", "female", "young"),
        ("zh-CN-YunyangNeural", "云扬 · 新闻播报男声", "zh-CN", "male", "middle_aged"),
        ("zh-CN-YunxiaNeural", "云夏 · 少年清亮男声", "zh-CN", "male", "young"),
        ("zh-CN-liaoning-XiaobeiNeural", "晓北 · 东北风趣女声", "zh-CN", "female", "young"),
        ("zh-CN-shaanxi-XiaoniNeural", "晓妮 · 陕西温婉女声", "zh-CN", "female", "young"),
        ("zh-TW-HsiaoChenNeural", "曉臻 · 台湾温润女声", "zh-TW", "female", "young"),
        ("zh-TW-YunJheNeural", "雲哲 · 台湾沉稳男声", "zh-TW", "male", "middle_aged"),
        ("zh-HK-HiuMaanNeural", "曉曼 · 粤语自然女声", "zh-HK", "female", "young"),
        ("zh-HK-WanLungNeural", "雲龍 · 粤语沉稳男声", "zh-HK", "male", "middle_aged"),
        ("en-US-AvaMultilingualNeural", "Ava · Natural Multilingual", "en-US", "female", "young"),
        ("en-US-AndrewMultilingualNeural", "Andrew · Warm Multilingual", "en-US", "male", "middle_aged"),
        ("en-US-EmmaMultilingualNeural", "Emma · Clear Multilingual", "en-US", "female", "young"),
        ("en-US-BrianMultilingualNeural", "Brian · Calm Multilingual", "en-US", "male", "middle_aged"),
        ("en-US-AriaNeural", "Aria · Expressive American", "en-US", "female", "young"),
        ("en-US-GuyNeural", "Guy · Deep American", "en-US", "male", "middle_aged"),
        ("en-GB-SoniaNeural", "Sonia · British Female", "en-GB", "female", "young"),
        ("en-GB-RyanNeural", "Ryan · British Male", "en-GB", "male", "middle_aged"),
        ("ja-JP-NanamiNeural", "七海 · 自然日本語女声", "ja-JP", "female", "young"),
        ("ja-JP-KeitaNeural", "圭太 · 自然日本語男声", "ja-JP", "male", "young"),
        ("fr-FR-DeniseNeural", "Denise · Français", "fr-FR", "female", "young"),
        ("fr-FR-HenriNeural", "Henri · Français", "fr-FR", "male", "young"),
        ("fr-CA-SylvieNeural", "Sylvie · Français (Canada)", "fr-CA", "female", "young"),
        ("fr-CA-JeanNeural", "Jean · Français (Canada)", "fr-CA", "male", "middle_aged"),
        ("de-DE-KatjaNeural", "Katja · Deutsch", "de-DE", "female", "young"),
        ("de-DE-ConradNeural", "Conrad · Deutsch", "de-DE", "male", "middle_aged"),
        ("es-ES-ElviraNeural", "Elvira · Español", "es-ES", "female", "young"),
        ("es-ES-AlvaroNeural", "Alvaro · Español", "es-ES", "male", "middle_aged"),
        ("ko-KR-SunHiNeural", "선희 · 한국어", "ko-KR", "female", "young"),
        ("ko-KR-InJoonNeural", "인준 · 한국어", "ko-KR", "male", "middle_aged"),
        ("it-IT-ElsaNeural", "Elsa · Italiano", "it-IT", "female", "young"),
        ("it-IT-DiegoNeural", "Diego · Italiano", "it-IT", "male", "middle_aged"),
        ("pt-BR-FranciscaNeural", "Francisca · Português", "pt-BR", "female", "young"),
        ("pt-BR-AntonioNeural", "Antonio · Português", "pt-BR", "male", "middle_aged"),
        ("ru-RU-SvetlanaNeural", "Светлана · Русский", "ru-RU", "female", "young"),
        ("ru-RU-DmitryNeural", "Дмитрий · Русский", "ru-RU", "male", "middle_aged"),
    ]

    static let freeOnlineVoices: [(id: String, name: String, lang: String, gender: String, age: String)] = [
        ("zh_baidu", "知声 · 清晰播报", "zh-CN", "female", "middle_aged"),
        ("en_us", "Emma · American", "en-US", "female", "young"),
        ("en_uk", "Clara · British", "en-GB", "female", "young"),
    ]

    static let volcengineVoices: [(id: String, name: String, lang: String, gender: String, age: String)] = [
        ("BV700_V2_streaming", "灿灿 2.0 · 自然温暖女声", "zh-CN", "female", "young"),
        ("BV705_streaming", "炀炀 · 阳光自然男声", "zh-CN", "male", "young"),
        ("BV406_V2_streaming", "梓梓 2.0 · 灵动清亮女声", "zh-CN", "female", "young"),
        ("BV001_V2_streaming", "通用女声 2.0 · 沉稳旁白", "zh-CN", "female", "middle_aged"),
        ("BV002_V2_streaming", "通用男声 2.0 · 醇厚旁白", "zh-CN", "male", "middle_aged"),
        ("BV102_streaming", "儒雅青年 · 温和男声", "zh-CN", "male", "young"),
    ]

    static let fishPresets: [(id: String, name: String, gender: String, age: String)] = [
        ("default", "Fish Audio · 默认自然旁白", "female", "young"),
    ]

    static let openAIVoices = ["alloy", "ash", "ballad", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer"]
    static let openAIGender: [String: String] = [
        "alloy": "female", "ash": "male", "ballad": "male", "coral": "female", "echo": "male",
        "fable": "male", "nova": "female", "onyx": "male", "sage": "female", "shimmer": "female",
    ]

    static let xiaomiVoices: [(id: String, name: String, lang: String, gender: String, age: String)] = [
        ("冰糖", "冰糖 · 清甜活泼", "zh-CN", "female", "young"),
        ("茉莉", "茉莉 · 温柔细腻", "zh-CN", "female", "young"),
        ("苏打", "苏打 · 清爽阳光", "zh-CN", "male", "young"),
        ("白桦", "白桦 · 沉稳厚重", "zh-CN", "male", "middle_aged"),
        ("Mia", "Mia · 自然女声", "en-US", "female", "young"),
        ("Chloe", "Chloe · 知性女声", "en-US", "female", "middle_aged"),
        ("Milo", "Milo · 明亮男声", "en-US", "male", "young"),
        ("Dean", "Dean · 浑厚男声", "en-US", "male", "middle_aged"),
    ]

    static let mossVoices: [(id: String, name: String, lang: String, gender: String, age: String)] = [
        ("moss-narrator-f", "墨韵 · 温润旁白女声", "zh-CN", "female", "young"),
        ("moss-narrator-m", "青松 · 沉稳旁白男声", "zh-CN", "male", "middle_aged"),
        ("moss-youth-f", "清荷 · 灵动少女声", "zh-CN", "female", "young"),
        ("moss-youth-m", "朗星 · 清朗少年声", "zh-CN", "male", "young"),
        ("moss-elder-m", "沧澜 · 厚重长者男声", "zh-CN", "male", "old"),
        ("moss-en-f", "Clara · Natural Female", "en-US", "female", "young"),
        ("moss-en-m", "Arthur · Warm Male", "en-US", "male", "middle_aged"),
    ]

    static let geminiVoices: [(id: String, name: String, gender: String, age: String)] = [
        ("Kore", "Kore · 沉稳知性女声", "female", "middle_aged"),
        ("Aoede", "Aoede · 轻快自然女声", "female", "young"),
        ("Leda", "Leda · 清甜少女声", "female", "young"),
        ("Zephyr", "Zephyr · 明朗活力女声", "female", "young"),
        ("Puck", "Puck · 阳光少年男声", "male", "young"),
        ("Charon", "Charon · 深沉叙事男声", "male", "middle_aged"),
        ("Fenrir", "Fenrir · 浑厚磁性男声", "male", "middle_aged"),
        ("Orus", "Orus · 稳重长者男声", "male", "old"),
    ]

    static let siliconFlowPresets: [(id: String, name: String, gender: String, age: String)] = [
        ("FunAudioLLM/CosyVoice2-0.5B:anna", "安娜 · 沉稳女声", "female", "middle_aged"),
        ("FunAudioLLM/CosyVoice2-0.5B:claire", "克莱尔 · 温柔女声", "female", "young"),
        ("FunAudioLLM/CosyVoice2-0.5B:bella", "贝拉 · 热情女声", "female", "young"),
        ("FunAudioLLM/CosyVoice2-0.5B:diana", "黛安娜 · 欢快女声", "female", "young"),
        ("FunAudioLLM/CosyVoice2-0.5B:alex", "亚历克斯 · 沉稳男声", "male", "middle_aged"),
        ("FunAudioLLM/CosyVoice2-0.5B:charles", "查尔斯 · 磁性男声", "male", "middle_aged"),
        ("FunAudioLLM/CosyVoice2-0.5B:david", "大卫 · 明亮男声", "male", "young"),
        ("FunAudioLLM/CosyVoice2-0.5B:benjamin", "本杰明 · 低沉男声", "male", "old"),
    ]

    static let dashScopeVoices: [(id: String, name: String, gender: String, age: String)] = [
        ("Cherry", "芊悦 · 阳光女声", "female", "young"),
        ("Serena", "苏瑶 · 温婉女声", "female", "young"),
        ("Ethan", "晨煦 · 温暖男声", "male", "young"),
        ("Chelsie", "千雪 · 灵动女声", "female", "young"),
    ]

    static let miniMaxPresets: [(id: String, name: String, gender: String, age: String)] = [
        ("female-tianmei", "温柔甜美 · 女声", "female", "young"),
        ("female-yujie", "知性御姐 · 女声", "female", "middle_aged"),
        ("female-shaonv", "元气少女 · 女声", "female", "young"),
        ("male-qn-qingse", "青涩青年 · 男声", "male", "young"),
        ("male-qn-jingying", "精英沉稳 · 男声", "male", "middle_aged"),
    ]

    static let deepgramVoices: [(id: String, name: String, gender: String, age: String)] = [
        ("aura-2-thalia-en", "Thalia · 温暖女声", "female", "young"),
        ("aura-2-andromeda-en", "Andromeda · 知性女声", "female", "middle_aged"),
        ("aura-2-helena-en", "Helena · 柔和女声", "female", "young"),
        ("aura-2-apollo-en", "Apollo · 沉稳男声", "male", "middle_aged"),
        ("aura-2-aries-en", "Aries · 明亮男声", "male", "young"),
    ]

    static let defaultLocalVoices: [(id: String, name: String, gender: String)] = [
        ("default", "默认音色", ""),
        ("alloy", "Alloy", "female"),
        ("nova", "Nova", "female"),
        ("onyx", "Onyx", "male"),
    ]

    static func sapi(_ pinyin: String) -> String {
        let marks: [Character: (Character, Int)] = [
            "ā": ("a", 1), "á": ("a", 2), "ǎ": ("a", 3), "à": ("a", 4), "ē": ("e", 1), "é": ("e", 2), "ě": ("e", 3), "è": ("e", 4),
            "ī": ("i", 1), "í": ("i", 2), "ǐ": ("i", 3), "ì": ("i", 4), "ō": ("o", 1), "ó": ("o", 2), "ǒ": ("o", 3), "ò": ("o", 4),
            "ū": ("u", 1), "ú": ("u", 2), "ǔ": ("u", 3), "ù": ("u", 4), "ǖ": ("v", 1), "ǘ": ("v", 2), "ǚ": ("v", 3), "ǜ": ("v", 4), "ü": ("v", 0),
        ]
        return pinyin.lowercased().split(whereSeparator: { $0 == " " || $0 == "'" || $0 == "-" }).map { syllable -> String in
            var tone = 5
            let plain = String(syllable.map { c -> Character in
                guard let (base, t) = marks[c] else { return c }
                if t > 0 { tone = t }
                return base
            })
            if let last = plain.last, let n = last.wholeNumberValue { return "\(plain.dropLast()) \(n)" }
            return "\(plain) \(tone)"
        }.joined(separator: " ")
    }

    // MARK: Voice Catalog & Refresh

    static func all() -> [CloudVoice] {
        Provider.allCases.filter(\.isSetUp).flatMap { p -> [CloudVoice] in
            switch p {
            case .edge:
                let curated = edgeVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: $0.lang, gender: $0.gender, age: $0.age) }
                let cached = savedTuples(for: p)
                if cached.isEmpty { return curated }
                var seen = Set(curated.map(\.voiceID))
                return curated + cached.filter { seen.insert($0.voiceID).inserted }
            case .free:
                return freeOnlineVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: $0.lang, gender: $0.gender, age: $0.age) }
            case .volcengine:
                return mergeCustomVoices(for: p, base: volcengineVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: $0.lang, gender: $0.gender, age: $0.age) })
            case .fish:
                return fishVoicesForProvider(p)
            case .openai:
                return mergeCustomVoices(for: p, base: openAIVoices.map { CloudVoice(provider: p, voiceID: $0, name: $0.capitalized, language: nil) })
            case .xiaomi:
                return mergeCustomVoices(for: p, base: xiaomiVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: $0.lang, gender: $0.gender, age: $0.age) })
            case .moss:
                return mergeCustomVoices(for: p, base: mossVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: $0.lang, gender: $0.gender, age: $0.age) })
            case .gemini:
                return mergeCustomVoices(for: p, base: geminiVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: nil, gender: $0.gender, age: $0.age) })
            case .dashscope:
                return mergeCustomVoices(for: p, base: dashScopeVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: nil, gender: $0.gender, age: $0.age) })
            case .siliconflow:
                let cloned = savedTuples(for: p)
                let presets = siliconFlowPresets.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: nil, gender: $0.gender, age: $0.age) }
                return mergeCustomVoices(for: p, base: cloned + presets)
            case .minimax:
                let cloned = savedTuples(for: p)
                let presets = miniMaxPresets.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: nil, gender: $0.gender, age: $0.age) }
                return mergeCustomVoices(for: p, base: cloned + presets)
            case .azure:
                return savedTuples(for: p)
            case .elevenlabs:
                return mergeCustomVoices(for: p, base: savedTuples(for: p))
            case .deepgram:
                return deepgramVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: "en-US", gender: $0.gender, age: $0.age) }
            case .voicestudio, .voicebox, .mlxaudio, .speaches, .local:
                if isFishProvider(p) {
                    return fishVoicesForProvider(p)
                }
                let probed = LocalVoiceProbe.shared.discoveredVoices(for: p)
                let base: [CloudVoice] = {
                    if !probed.isEmpty {
                        return probed.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: nil, gender: $0.gender.isEmpty ? nil : $0.gender) }
                    }
                    let saved = savedTuples(for: p)
                    if !saved.isEmpty { return saved }
                    return defaultLocalVoices.map { CloudVoice(provider: p, voiceID: $0.id, name: $0.name, language: nil, gender: $0.gender.isEmpty ? nil : $0.gender) }
                }()
                return mergeCustomVoices(for: p, base: base)
            }
        }
    }

    private static func savedTuples(for p: Provider) -> [CloudVoice] {
        let saved = UserDefaults.standard.array(forKey: p.voicesName) as? [[String]] ?? []
        return saved.compactMap { v in
            guard v.count >= 2 else { return nil }
            func at(_ i: Int) -> String? { v.count > i && !v[i].isEmpty ? v[i] : nil }
            return CloudVoice(provider: p, voiceID: v[0], name: v[1], language: at(2), gender: at(3), age: at(4))
        }
    }

    /// Checks credentials / connectivity, fetches dynamic voices where supported, and caches them.
    static func refresh(_ p: Provider) async throws -> Int {
        switch p {
        case .edge:
            var fetchedCount = 0
            if let listURL = URL(string: "https://speech.platform.bing.com/consumer/speech/synthesize/readaloud/voices/list?trustedclienttoken=6A5AA1D4EAFF4E9FB37E23D68491D6F4") {
                var req = URLRequest(url: listURL)
                req.timeoutInterval = 15
                req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36 Edg/130.0.0.0", forHTTPHeaderField: "User-Agent")
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let code = (resp as? HTTPURLResponse)?.statusCode, (200 ..< 300).contains(code),
                   let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                    let parsed: [[String]] = list.compactMap { v in
                        guard let short = v["ShortName"] as? String, !short.isEmpty,
                              let locale = v["Locale"] as? String, !locale.isEmpty else { return nil }
                        let friendly = (v["FriendlyName"] as? String)
                            .flatMap { s -> String? in
                                let cleaned = s.replacingOccurrences(of: "Microsoft ", with: "")
                                    .replacingOccurrences(of: " Online (Natural)", with: "")
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                return cleaned.isEmpty ? nil : cleaned
                            } ?? (v["LocalName"] as? String ?? short)
                        let gender = (v["Gender"] as? String ?? "").lowercased()
                        return [short, friendly, locale, gender, ""]
                    }
                    if !parsed.isEmpty {
                        UserDefaults.standard.set(parsed, forKey: p.voicesName)
                        fetchedCount = parsed.count
                    }
                }
            }
            _ = try await fetchEdge(text: "你好，我来给你读这本书。", voiceID: "zh-CN-XiaoxiaoNeural", language: "zh-CN")
            return max(edgeVoices.count, fetchedCount)

        case .free:
            _ = try await fetchFreeOnline(text: "你好，我来给你读这本书。", voiceID: "zh_baidu", language: "zh-CN")
            return freeOnlineVoices.count

        case .volcengine:
            guard let (appID, token) = volcengineCredentials() else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://openspeech.bytedance.com/api/v1/tts")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("Bearer;\(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
                "app": ["appid": appID, "token": token, "cluster": "volcano_tts"],
                "user": ["uid": "yuyue"],
                "audio": ["voice_type": "BV700_V2_streaming", "encoding": "mp3", "speed_ratio": 1.0],
                "request": ["reqid": UUID().uuidString, "text": "好", "operation": "query"],
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let apiCode = (json?["code"] as? Int) ?? 0
            guard apiCode == 3000 else {
                if apiCode == 3001 || apiCode == 3003 { throw Failure.badKey(p) }
                throw Failure.server(p, apiCode, json?["message"] as? String)
            }
            return volcengineVoices.count

        case .fish:
            guard let key = p.key else { throw Failure.noKey(p) }
            let catalog = try await fetchFishCatalog(
                origin: "https://api.fish.audio",
                key: key,
                provider: p,
                timeout: 15,
                requireAuth: true
            )
            UserDefaults.standard.set(catalog.voices, forKey: p.voicesName)
            UserDefaults.standard.set(catalog.models, forKey: p.availableModelsName)
            saveFishCatalogMeta(catalog.meta, for: p)
            return fishVoicesForProvider(p).count

        case .openai:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models/gpt-4o-mini-tts")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            return openAIVoices.count

        case .xiaomi:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://api.xiaomimimo.com/v1/models")!)
            request.timeoutInterval = 15
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            return xiaomiVoices.count

        case .moss:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://studio.mosi.cn/api/v1/models")!)
            request.timeoutInterval = 15
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            return mossVoices.count

        case .gemini:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!)
            request.timeoutInterval = 15
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            return geminiVoices.count

        case .siliconflow:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://api.siliconflow.cn/v1/audio/voice/list")!)
            request.timeoutInterval = 15
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            let results = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["results"] as? [[String: Any]] ?? []
            let custom: [[String]] = results.compactMap { item in
                guard let uri = item["uri"] as? String, !uri.isEmpty else { return nil }
                let model = (item["model"] as? String) ?? "FunAudioLLM/CosyVoice2-0.5B"
                let name = (item["customName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? uri
                return ["\(model)|\(uri)", "\(name) · 我的克隆", "", "", ""]
            }
            UserDefaults.standard.set(custom, forKey: p.voicesName)
            return siliconFlowPresets.count + custom.count

        case .dashscope:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1/models")!)
            request.timeoutInterval = 15
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            return dashScopeVoices.count

        case .minimax:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://api.minimaxi.com/v1/t2a_v2")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let probe: [String: Any] = [
                "model": "speech-2.8-turbo",
                "text": "好",
                "stream": false,
                "voice_setting": ["voice_id": "female-tianmei"],
                "audio_setting": ["sample_rate": 24000, "bitrate": 32000, "format": "mp3", "channel": 1],
                "output_format": "hex",
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: probe)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if let baseResp = json?["base_resp"] as? [String: Any],
               let status = baseResp["status_code"] as? Int, status != 0 {
                let msg = baseResp["status_msg"] as? String
                if status == 1004 || status == 2049 { throw Failure.badKey(p) }
                if status == 1008 || status == 1026 { throw Failure.noCredit(p) }
                throw Failure.server(p, status, msg)
            }
            return miniMaxPresets.count

        case .azure:
            guard let key = p.key else { throw Failure.noKey(p) }
            let region = (UserDefaults.standard.string(forKey: Provider.regionName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !region.isEmpty, let url = URL(string: "https://\(region).tts.speech.microsoft.com/cognitiveservices/voices/list") else {
                throw URLError(.badURL)
            }
            var request = URLRequest(url: url)
            request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
            let voices: [[String]] = list.compactMap { v in
                guard let short = v["ShortName"] as? String, !short.isEmpty,
                      let locale = v["Locale"] as? String, !locale.isEmpty else { return nil }
                return [short, (v["LocalName"] as? String ?? short), locale, (v["Gender"] as? String ?? "").lowercased()]
            }
            UserDefaults.standard.set(voices, forKey: p.voicesName)
            return voices.count

        case .elevenlabs:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/voices")!)
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            let list = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["voices"] as? [[String: Any]] ?? []
            let voices: [[String]] = list.compactMap { v in
                guard let id = v["voice_id"] as? String, let name = v["name"] as? String else { return nil }
                let labels = v["labels"] as? [String: Any] ?? [:]
                return [id, name, "", (labels["gender"] as? String ?? "").lowercased(), (labels["age"] as? String ?? "").lowercased()]
            }
            UserDefaults.standard.set(voices, forKey: p.voicesName)
            return voices.count

        case .deepgram:
            guard let key = p.key else { throw Failure.noKey(p) }
            var request = URLRequest(url: URL(string: "https://api.deepgram.com/v1/projects")!)
            request.timeoutInterval = 15
            request.setValue("Token \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code) else { throw failure(p, code, data) }
            return deepgramVoices.count

        case .voicestudio, .voicebox, .mlxaudio, .speaches, .local:
            let base = normalizedBaseV1(p.savedURL)
            guard !base.isEmpty else { throw Failure.noURL(p) }
            if isFishTtsEndpoint(base) {
                let catalog = try await fetchFishCatalog(
                    origin: fishOrigin(from: base),
                    key: p.key,
                    provider: p,
                    timeout: 10,
                    requireAuth: false
                )
                let rows: [[String]] = [["default", "Fish Audio · 默认自然旁白", "", "female", "young"]] + catalog.voices
                UserDefaults.standard.set(rows, forKey: p.voicesName)
                UserDefaults.standard.set(catalog.models, forKey: p.availableModelsName)
                saveFishCatalogMeta(catalog.meta, for: p)
                let curModel = (UserDefaults.standard.string(forKey: p.modelName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let chosenModel = (curModel.isEmpty || curModel.lowercased() == "kokoro")
                    ? (catalog.models.first ?? defaultFishModel)
                    : normalizeFishTtsModel(curModel)
                UserDefaults.standard.set(chosenModel, forKey: p.modelName)
                let allFish = fishVoicesForProvider(p)
                let discovered = allFish.map {
                    LocalVoiceProbe.DiscoveredVoice(id: $0.voiceID, name: $0.name, gender: $0.gender ?? "")
                }
                LocalVoiceProbe.shared.recordManualSuccess(
                    p,
                    baseV1: base,
                    info: LocalVoiceProbe.EndpointInfo(voices: discovered, firstModel: chosenModel)
                )
                return allFish.count
            }
            let customHeaders = parseCustomHeaders(p.localAdvancedParams.customHeadersJSON)
            let info = try await LocalVoiceProbe.inspectEndpoint(baseV1: base, key: p.key, customHeaders: customHeaders, timeout: 4.0)
            let rows: [[String]] = info.voices.map { [$0.id, $0.name, "", $0.gender, ""] }
            UserDefaults.standard.set(rows, forKey: p.voicesName)
            if !info.firstModel.isEmpty, (UserDefaults.standard.string(forKey: p.modelName) ?? "").isEmpty {
                UserDefaults.standard.set(info.firstModel, forKey: p.modelName)
            }
            LocalVoiceProbe.shared.recordManualSuccess(p, baseV1: base, info: info)
            return max(rows.count, defaultLocalVoices.count)
        }
    }

    static func volcengineCredentials() -> (appID: String, token: String)? {
        guard let rawKey = Provider.volcengine.key?.trimmingCharacters(in: .whitespacesAndNewlines), !rawKey.isEmpty else {
            return nil
        }
        if let pipe = rawKey.firstIndex(of: "|") {
            let app = String(rawKey[..<pipe]).trimmingCharacters(in: .whitespaces)
            let tok = String(rawKey[rawKey.index(after: pipe)...]).trimmingCharacters(in: .whitespaces)
            if !app.isEmpty, !tok.isEmpty { return (app, tok) }
        }
        let savedApp = (UserDefaults.standard.string(forKey: Provider.volcAppIDName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !savedApp.isEmpty else { return nil }
        return (savedApp, rawKey)
    }

    /// 免 Key 微软 Edge 自然神经语音：默认直连 Edge Read Aloud WebSocket（v2 Sec-MS-GEC）；
    /// 也支持用户填入自建 OpenAI `/v1/audio/speech` 兼容网关（如 `openai-edge-tts`）。
    static func fetchEdge(text: String, voiceID: String, language: String) async throws -> (Data, String) {
        let customBase = (UserDefaults.standard.string(forKey: Provider.edge.urlName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !customBase.isEmpty, let endpoint = speechEndpoint(from: customBase) {
            var req = URLRequest(url: endpoint, timeoutInterval: 25)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let model = (UserDefaults.standard.string(forKey: Provider.edge.modelName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let payload: [String: Any] = [
                "model": model.isEmpty ? "tts-1" : model,
                "voice": voiceID,
                "input": text,
                "response_format": "mp3",
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code), !data.isEmpty else { throw failure(.edge, code, data) }
            return (data, sniffExt(data, fallback: "mp3"))
        }

        do {
            let audio = try await EdgeTTS.synthesize(text: text, voiceID: voiceID, language: language)
            guard looksLikeAudio(audio) else { throw Failure.unreadable }
            return (audio, sniffExt(audio, fallback: "mp3"))
        } catch is CancellationError {
            throw CancellationError()
        } catch let EdgeTTS.EdgeError.httpStatus(code, _) {
            throw Failure.server(.edge, code, nil)
        } catch EdgeTTS.EdgeError.emptyAudio {
            throw Failure.unreadable
        } catch let urlError as URLError {
            switch urlError.code {
            case .notConnectedToInternet: throw Failure.offline
            case .timedOut, .networkConnectionLost: throw Failure.networkTimeout(.edge)
            default: throw Failure.server(.edge, 0, nil)
            }
        } catch {
            throw Failure.server(.edge, 0, nil)
        }
    }

    /// 百度在线语音：支持自定免密兼容网关，默认直连百度翻译公共 MP3 语音接口，
    /// 不跨线路、不跨模型静默换声，连不上时直接向上报错告知用户。
    static func fetchFreeOnline(text: String, voiceID: String, language: String) async throws -> (Data, String) {
        let customBase = (UserDefaults.standard.string(forKey: Provider.free.urlName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !customBase.isEmpty, let endpoint = speechEndpoint(from: customBase) {
            var req = URLRequest(url: endpoint, timeoutInterval: 25)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let model = (UserDefaults.standard.string(forKey: Provider.free.modelName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let payload: [String: Any] = [
                "model": model.isEmpty ? "kokoro" : model,
                "voice": voiceID,
                "input": text,
                "response_format": "mp3",
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(code), !data.isEmpty else { throw failure(.free, code, data) }
            return (data, sniffExt(data, fallback: "mp3"))
        }

        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Failure.unreadable }

        let chunks = splitFreeChunks(clean, maxChars: 160)
        // 每个免费音色严格绑定单一线路，绝不因句中夹杂汉字或外文而单句切换播音员。
        // dict.youdao.com/dictvoice 仅支持单词词典发音、整句会返回 HTTP 500，统一走百度整句语音线路。
        let v = voiceID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let l = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let route: FreeRoute = switch v {
        case "zh_baidu": .baiduZh
        case "en_uk": .baiduEnUk
        case "en_us": .baiduEnUs
        default:
            if l.hasPrefix("en-gb") { .baiduEnUk }
            else if l.hasPrefix("en") { .baiduEnUs }
            else { .baiduZh }
        }

        var lastError: Error = Failure.unreachable(.free)
        for attempt in 0 ..< 2 {
            try Task.checkCancellation()
            if attempt > 0 {
                try await Task.sleep(for: .milliseconds(250))
            }
            do {
                var parts: [Data] = []
                parts.reserveCapacity(chunks.count)
                for chunk in chunks {
                    try Task.checkCancellation()
                    guard let url = freeRouteURL(route, text: chunk) else { throw Failure.unreadable }
                    var req = URLRequest(url: url, timeoutInterval: 12)
                    req.httpMethod = "GET"
                    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200 ..< 300).contains(code), looksLikeAudio(data) else {
                        throw Failure.server(.free, code, nil)
                    }
                    parts.append(data)
                }
                if !parts.isEmpty {
                    return try combineAudioChunks(parts)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private enum FreeRoute {
        case baiduZh, baiduEnUs, baiduEnUk
    }

    private static func freeRouteURL(_ route: FreeRoute, text: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        switch route {
        case .baiduZh:
            comps.host = "fanyi.baidu.com"
            comps.path = "/gettts"
            comps.queryItems = [
                URLQueryItem(name: "lan", value: "zh"),
                URLQueryItem(name: "spd", value: "5"),
                URLQueryItem(name: "source", value: "web"),
                URLQueryItem(name: "text", value: text),
            ]
        case .baiduEnUs:
            comps.host = "fanyi.baidu.com"
            comps.path = "/gettts"
            comps.queryItems = [
                URLQueryItem(name: "lan", value: "en"),
                URLQueryItem(name: "spd", value: "3"),
                URLQueryItem(name: "source", value: "web"),
                URLQueryItem(name: "text", value: text),
            ]
        case .baiduEnUk:
            comps.host = "fanyi.baidu.com"
            comps.path = "/gettts"
            comps.queryItems = [
                URLQueryItem(name: "lan", value: "uk"),
                URLQueryItem(name: "spd", value: "3"),
                URLQueryItem(name: "source", value: "web"),
                URLQueryItem(name: "text", value: text),
            ]
        }
        return comps.url
    }

    private static func splitFreeChunks(_ text: String, maxChars: Int) -> [String] {
        guard text.count > maxChars else { return [text] }
        let breaks: Set<Character> = ["。", "！", "？", "；", "，", ".", "!", "?", ";", ","]
        var chunks: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if current.count >= maxChars || (current.count >= maxChars * 2 / 3 && breaks.contains(ch)) {
                let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { chunks.append(t) }
                current = ""
            }
        }
        let rem = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rem.isEmpty { chunks.append(rem) }
        return chunks.isEmpty ? [text] : chunks
    }

    /// Combines multiple synthesized audio chunks cleanly.
    /// For MP3 chunks, strips ID3v2 headers, trailing ID3v1 tags, and Xing/Info/VBRI header
    /// frames so the concatenated stream has no mid-stream tags or single-chunk frame counts.
    /// For non-MP3 multi-chunk responses, decodes and joins PCM into a single WAV.
    static func combineAudioChunks(_ parts: [Data]) throws -> (Data, String) {
        guard !parts.isEmpty else { throw Failure.unreadable }
        if parts.count == 1 {
            return (parts[0], sniffExt(parts[0], fallback: "mp3"))
        }
        if parts.allSatisfy({ sniffExt($0, fallback: "mp3") == "mp3" }) {
            var combined = Data()
            combined.reserveCapacity(parts.reduce(0) { $0 + $1.count })
            for part in parts {
                combined.append(stripMP3Metadata(part))
            }
            guard !combined.isEmpty else { throw Failure.unreadable }
            return (combined, "mp3")
        }
        return try combineDecodedPCM(parts)
    }

    /// Strips leading ID3v2 tags, trailing ID3v1 tags, and leading Xing/Info/VBRI VBR info
    /// frames from an MP3 buffer, leaving raw MPEG audio frames safe to concatenate.
    static func stripMP3Metadata(_ data: Data) -> Data {
        var start = data.startIndex
        var end = data.endIndex

        // 1. Strip one or more leading ID3v2 headers ("ID3" + 2B version + 1B flags + 4B synchsafe size).
        while end - start >= 10,
              data[start] == 0x49, data[start + 1] == 0x44, data[start + 2] == 0x33,
              data[start + 3] < 0xFF, data[start + 4] < 0xFF,
              data[start + 6] < 0x80, data[start + 7] < 0x80,
              data[start + 8] < 0x80, data[start + 9] < 0x80 {
            let tagSize = (Int(data[start + 6]) << 21)
                | (Int(data[start + 7]) << 14)
                | (Int(data[start + 8]) << 7)
                | Int(data[start + 9])
            let footerSize = (data[start + 5] & 0x10) != 0 ? 10 : 0
            let skip = 10 + tagSize + footerSize
            guard skip > 0, start + skip <= end else { break }
            start += skip
        }

        // 2. Strip trailing 128-byte ID3v1 tag ("TAG...").
        if end - start >= 128,
           data[end - 128] == 0x54, data[end - 127] == 0x41, data[end - 126] == 0x47 {
            end -= 128
        }

        // 3. Sync to first valid MPEG audio frame and skip an optional Xing/Info/VBRI metadata frame.
        var i = start
        while i + 4 <= end {
            let b0 = data[i], b1 = data[i + 1], b2 = data[i + 2], b3 = data[i + 3]
            let version = (b1 >> 3) & 0x03
            let layer = (b1 >> 1) & 0x03
            let bitrateIdx = Int((b2 >> 4) & 0x0F)
            let srIdx = Int((b2 >> 2) & 0x03)
            if b0 == 0xFF, (b1 & 0xE0) == 0xE0,
               version != 1, layer != 0,
               (1 ... 14).contains(bitrateIdx), srIdx < 3 {
                start = i
                if layer == 1 {
                    let padding = Int((b2 >> 1) & 0x01)
                    let channelMode = (b3 >> 6) & 0x03
                    let frameLen: Int
                    let xingOffset: Int
                    if version == 3 {
                        let bitrates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
                        let sampleRates = [44100, 48000, 32000]
                        frameLen = (144 * bitrates[bitrateIdx] * 1000) / sampleRates[srIdx] + padding
                        xingOffset = i + 4 + (channelMode == 3 ? 17 : 32)
                    } else {
                        let bitrates = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0]
                        let sampleRates = version == 2 ? [22050, 24000, 16000] : [11025, 12000, 8000]
                        frameLen = (72 * bitrates[bitrateIdx] * 1000) / sampleRates[srIdx] + padding
                        xingOffset = i + 4 + (channelMode == 3 ? 9 : 17)
                    }
                    let frameEnd = i + frameLen
                    if frameLen >= 4, frameEnd <= end {
                        let isXingOrInfo = xingOffset + 4 <= frameEnd && (
                            (data[xingOffset] == 0x58 && data[xingOffset + 1] == 0x69 && data[xingOffset + 2] == 0x6E && data[xingOffset + 3] == 0x67)
                            || (data[xingOffset] == 0x49 && data[xingOffset + 1] == 0x6E && data[xingOffset + 2] == 0x66 && data[xingOffset + 3] == 0x6F)
                        )
                        let isVBRI = i + 40 <= frameEnd
                            && data[i + 36] == 0x56 && data[i + 37] == 0x42 && data[i + 38] == 0x52 && data[i + 39] == 0x49
                        if isXingOrInfo || isVBRI {
                            start = frameEnd
                        }
                    }
                }
                break
            }
            i += 1
        }

        return start < end ? Data(data[start ..< end]) : data
    }

    private static func combineDecodedPCM(_ parts: [Data]) throws -> (Data, String) {
        var pcm = Data()
        var targetRate: Double = 0
        for part in parts {
            let ext = sniffExt(part, fallback: "wav")
            let tmp = FileManager.default.temporaryDirectory.appending(path: "voice-chunk-\(UUID().uuidString).\(ext)")
            try part.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let file = try AVAudioFile(forReading: tmp)
            guard file.length > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
                throw Failure.unreadable
            }
            try file.read(into: buffer)
            if targetRate == 0 { targetRate = file.processingFormat.sampleRate }
            guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: targetRate, channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: buffer.format, to: outFormat) else {
                throw Failure.unreadable
            }
            let ratio = targetRate / max(1, buffer.format.sampleRate)
            let cap = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else {
                throw Failure.unreadable
            }
            var consumed = false
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if consumed {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, convError == nil,
                  outBuffer.frameLength > 0,
                  let ch = outBuffer.int16ChannelData?[0] else {
                throw Failure.unreadable
            }
            pcm.append(UnsafeBufferPointer(start: ch, count: Int(outBuffer.frameLength)))
        }
        guard !pcm.isEmpty, targetRate > 0 else { throw Failure.unreadable }
        return (wav(pcm: pcm, rate: Int(targetRate)), "wav")
    }

    private static func looksLikeAudio(_ data: Data) -> Bool {
        guard data.count > 256 else { return false }
        let b0 = data[0], b1 = data[1], b2 = data[2], b3 = data[3]
        // MP3 frame sync (0xFF 0xE0..0xFF) or ID3 tag
        if b0 == 0xFF && (b1 & 0xE0) == 0xE0 { return true }
        if b0 == 0x49 && b1 == 0x44 && b2 == 0x33 { return true }
        // RIFF WAV / OggS / fLaC
        if b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 { return true }
        if b0 == 0x4F && b1 == 0x67 && b2 == 0x67 && b3 == 0x53 { return true }
        if b0 == 0x66 && b1 == 0x4C && b2 == 0x61 && b3 == 0x43 { return true }
        return false
    }
}

// MARK: - Local Zero-Config Auto-Discovery & Health Probe

/// 本机开源语音服务自动发现（VoiceStudio `:3900`、Voicebox `:17493`、mlx-audio / Speaches `:8000` / `:8880`）。
/// 打开「设置 › 朗读」时静默并发探测，450ms 超时，不阻塞任何界面。
nonisolated final class LocalVoiceProbe: Sendable {
    static let shared = LocalVoiceProbe()

    struct DiscoveredVoice: Sendable, Equatable {
        let id: String
        let name: String
        let gender: String
    }

    struct EndpointInfo: Sendable {
        var voices: [DiscoveredVoice]
        var firstModel: String
    }

    private struct State: Sendable {
        var live: Set<CloudVoice.Provider> = []
        var checked: Set<CloudVoice.Provider> = []
        var urls: [CloudVoice.Provider: String] = [:]
        var models: [CloudVoice.Provider: String] = [:]
        var voices: [CloudVoice.Provider: [DiscoveredVoice]] = [:]
    }

    private let state = Mutex(State())

    func isLive(_ p: CloudVoice.Provider) -> Bool {
        state.withLock { $0.live.contains(p) }
    }

    func wasChecked(_ p: CloudVoice.Provider) -> Bool {
        state.withLock { $0.checked.contains(p) }
    }

    func discoveredURL(for p: CloudVoice.Provider) -> String? {
        state.withLock { $0.urls[p] }
    }

    func discoveredModel(for p: CloudVoice.Provider) -> String? {
        state.withLock { $0.models[p] }
    }

    func discoveredVoices(for p: CloudVoice.Provider) -> [DiscoveredVoice] {
        state.withLock { $0.voices[p] ?? [] }
    }

    func recordManualSuccess(_ p: CloudVoice.Provider, baseV1: String, info: EndpointInfo) {
        state.withLock { st in
            st.live.insert(p)
            st.checked.insert(p)
            st.urls[p] = baseV1
            if !info.firstModel.isEmpty { st.models[p] = info.firstModel }
            if !info.voices.isEmpty { st.voices[p] = info.voices }
        }
    }

    func clear(_ p: CloudVoice.Provider) {
        state.withLock { st in
            st.live.remove(p)
            st.voices.removeValue(forKey: p)
        }
    }

    /// 扫描本机常见端口及已添加的局域网服务健康状态；有变化时返回 `true` 以便刷新界面。
    @concurrent func scanAll() async -> Bool {
        let targets: [(CloudVoice.Provider, [String])] = {
            var list: [(CloudVoice.Provider, [String])] = []
            #if os(macOS)
            let vsCustom = UserDefaults.standard.string(forKey: CloudVoice.Provider.voicestudio.urlName) ?? ""
            list.append((.voicestudio, [vsCustom.isEmpty ? "http://127.0.0.1:3900/v1" : CloudVoice.normalizedBaseV1(vsCustom)]))

            let vbCustom = UserDefaults.standard.string(forKey: CloudVoice.Provider.voicebox.urlName) ?? ""
            list.append((.voicebox, [vbCustom.isEmpty ? "http://127.0.0.1:17493/v1" : CloudVoice.normalizedBaseV1(vbCustom)]))

            for p in [CloudVoice.Provider.mlxaudio, .speaches, .local] where UserDefaults.standard.bool(forKey: p.enabledName) {
                let u = UserDefaults.standard.string(forKey: p.urlName) ?? p.defaultURL
                if !u.isEmpty { list.append((p, [CloudVoice.normalizedBaseV1(u)])) }
            }
            if !list.contains(where: { $0.0 == .mlxaudio || $0.0 == .speaches || $0.0 == .local }) {
                list.append((.mlxaudio, ["http://127.0.0.1:8000/v1"]))
            }
            #else
            for p in [CloudVoice.Provider.voicestudio, .voicebox, .mlxaudio, .speaches, .local] {
                let u = UserDefaults.standard.string(forKey: p.urlName) ?? ""
                if !u.isEmpty { list.append((p, [CloudVoice.normalizedBaseV1(u)])) }
            }
            #endif
            return list
        }()

        guard !targets.isEmpty else { return false }
        let before = state.withLock { $0.live }

        await withTaskGroup(of: (CloudVoice.Provider, String?, EndpointInfo?).self) { group in
            for (provider, candidates) in targets {
                let key = provider.key
                let customHeaders = CloudVoice.parseCustomHeaders(provider.localAdvancedParams.customHeadersJSON)
                group.addTask {
                    for base in candidates where !base.isEmpty {
                        if let info = try? await Self.inspectEndpoint(baseV1: base, key: key, customHeaders: customHeaders, timeout: 0.55) {
                            return (provider, base, info)
                        }
                    }
                    return (provider, nil, nil)
                }
            }
            for await (provider, hitBase, info) in group {
                state.withLock { st in
                    st.checked.insert(provider)
                    if let hitBase, let info {
                        st.live.insert(provider)
                        st.urls[provider] = hitBase
                        if !info.firstModel.isEmpty { st.models[provider] = info.firstModel }
                        if !info.voices.isEmpty { st.voices[provider] = info.voices }
                    } else {
                        st.live.remove(provider)
                    }
                }
            }
        }

        let after = state.withLock { $0.live }
        return before != after
    }

    /// 探测单个 OpenAI 兼容或 Fish Audio `/v1/tts` 语音服务端点。
    static func inspectEndpoint(
        baseV1: String,
        key: String?,
        customHeaders: [String: String] = [:],
        timeout: TimeInterval
    ) async throws -> EndpointInfo {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        func getData(_ urlStr: String) async -> Data? {
            guard let url = URL(string: urlStr) else { return nil }
            var req = URLRequest(url: url, timeoutInterval: timeout)
            if let key, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            for (hk, hv) in customHeaders {
                req.setValue(hv, forHTTPHeaderField: hk)
            }
            guard let (data, resp) = try? await session.data(for: req),
                  let code = (resp as? HTTPURLResponse)?.statusCode,
                  (200 ..< 300).contains(code) else { return nil }
            return data
        }

        if CloudVoice.isFishTtsEndpoint(baseV1) {
            let origin = CloudVoice.fishOrigin(from: baseV1)
            var anyReachable = false
            var voices: [DiscoveredVoice] = [DiscoveredVoice(id: "default", name: "Fish Audio · 默认自然旁白", gender: "female")]
            var seen = Set<String>(["default"])
            var firstModel = CloudVoice.defaultFishModel

            for (urlStr, owned) in [
                ("\(origin)/model?self=true&page_size=50&page_number=1&sort_by=created_at", true),
                ("\(origin)/model?page_size=50&page_number=1&sort_by=score", false),
            ] {
                if let data = await getData(urlStr) {
                    anyReachable = true
                    for row in CloudVoice.parseFishVoiceItems(from: data, owned: owned) {
                        if let id = row.first, !id.isEmpty, seen.insert(id).inserted {
                            voices.append(DiscoveredVoice(id: id, name: row[1], gender: row.count > 3 ? row[3] : ""))
                        }
                    }
                }
            }
            for path in ["\(origin)/compat/v1/models", "\(origin)/v1/models"] {
                if let data = await getData(path) {
                    anyReachable = true
                    let models = CloudVoice.mergedFishModels(discovered: CloudVoice.parseFishCatalogModels(from: data))
                    if let first = models.first { firstModel = first }
                    break
                }
            }
            if !anyReachable, await getData("\(origin)/v1/health") != nil {
                anyReachable = true
            }
            guard anyReachable else { throw URLError(.cannotConnectToHost) }
            return EndpointInfo(voices: voices, firstModel: firstModel)
        }

        let root = baseV1.hasSuffix("/v1") ? String(baseV1.dropLast(3)) : baseV1

        func getJSON(_ urlStr: String) async -> Any? {
            guard let data = await getData(urlStr) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }

        var foundVoices: [DiscoveredVoice] = []
        var firstModel = ""
        var anyReachable = false

        // 1. Try /v1/audio/voices (VoiceStudio, Kokoro-FastAPI, Speaches) & /v1/voices
        for path in ["\(baseV1)/audio/voices", "\(baseV1)/voices", "\(root)/profiles"] {
            if let json = await getJSON(path) {
                anyReachable = true
                let parsed = parseVoices(from: json)
                if !parsed.isEmpty {
                    foundVoices = parsed
                    break
                }
            }
        }

        // 2. Try /v1/models (Voicebox, mlx-audio, LocalAI, Speaches, VoiceStudio)
        if let json = await getJSON("\(baseV1)/models") {
            anyReachable = true
            if let dict = json as? [String: Any], let arr = dict["data"] as? [[String: Any]] {
                let ids = arr.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
                if let m = ids.first {
                    firstModel = m
                }
                if foundVoices.isEmpty && timeout < 1.0 {
                    // During passive port scan, require an actual voices endpoint so text-only LLM servers aren't misidentified as TTS.
                    anyReachable = false
                }
            }
        }

        guard anyReachable else { throw URLError(.cannotConnectToHost) }
        if foundVoices.isEmpty {
            foundVoices = CloudVoice.defaultLocalVoices.map { DiscoveredVoice(id: $0.id, name: $0.name, gender: $0.gender) }
        }
        return EndpointInfo(voices: foundVoices, firstModel: firstModel)
    }

    private static func parseVoices(from json: Any) -> [DiscoveredVoice] {
        var rawItems: [Any] = []
        if let arr = json as? [Any] {
            rawItems = arr
        } else if let dict = json as? [String: Any] {
            if let v = dict["voices"] as? [Any] { rawItems = v }
            else if let d = dict["data"] as? [Any] { rawItems = d }
            else if let p = dict["profiles"] as? [Any] { rawItems = p }
        }
        var seen = Set<String>()
        var out: [DiscoveredVoice] = []
        for item in rawItems {
            if let s = item as? String, !s.isEmpty, seen.insert(s).inserted {
                out.append(DiscoveredVoice(id: s, name: s, gender: guessGender(s)))
            } else if let d = item as? [String: Any] {
                let id = (d["voice_id"] as? String) ?? (d["id"] as? String) ?? (d["name"] as? String) ?? ""
                guard !id.isEmpty, seen.insert(id).inserted else { continue }
                let name = (d["name"] as? String) ?? (d["title"] as? String) ?? id
                let gender = ((d["gender"] as? String) ?? guessGender(id + " " + name)).lowercased()
                out.append(DiscoveredVoice(id: id, name: name, gender: gender))
            }
        }
        return out
    }

    private static func guessGender(_ text: String) -> String {
        let l = text.lowercased()
        if l.hasPrefix("af_") || l.hasPrefix("bf_") || l.hasPrefix("zf_") { return "female" }
        if l.hasPrefix("am_") || l.hasPrefix("bm_") || l.hasPrefix("zm_") { return "male" }
        return ""
    }
}
