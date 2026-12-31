import AVFoundation
import Foundation
import SwiftUI
@preconcurrency import Translation
import YuyueCore
#if os(macOS)
import CoreServices
import Darwin

nonisolated private final class LookupBox: @unchecked Sendable {
    let word: String
    var raw: String?
    init(_ word: String) { self.word = word }
}
#endif

/// 外文原著: click a word and it is said aloud and looked up
/// in the system dictionary; keep it in the 生词本 and it is dotted in every book; 译 puts a
/// translation under each paragraph, and a double click translates one sentence.

/// 设置 · 外文.
enum ForeignPrefs {
    static let speakKey = "foreign.speak"
    static let voiceKey = "foreign.voice"
    static let accentKey = "foreign.accent"
    static let markKey = "foreign.mark"
    static let glossKey = "foreign.gloss"
    static let levelKey = "foreign.glossLevel"
    static let glossVocabKey = "foreign.glossVocab"
    static let glossSizeKey = "foreign.glossSize"
    static let glossColorKey = "foreign.glossColor"
    static let expandDefinitionKey = "foreign.expandDefinition"
    static let definitionTallKey = "foreign.definitionTall"

    /// Explicit sentinel stored under `voiceKey` to force the OS system voice; empty string follows reading voice settings.
    static let systemVoiceSentinel = "system"

    static let glossPercentRange: ClosedRange<Int> = 70...160
    static let glossPercentStep: Int = 5
    static let defaultGlossPercent: Int = 100

    enum GlossSize: String, CaseIterable, Identifiable {
        case sm, md, lg, xl, xxl
        var id: String { rawValue }

        var title: String {
            switch self {
            case .sm: String(localized: "偏小")
            case .md: String(localized: "标准")
            case .lg: String(localized: "偏大")
            case .xl: String(localized: "大号")
            case .xxl: String(localized: "特大")
            }
        }

        /// Relative percentage compared to the standard (`md`, 100%) gloss scale.
        var percent: Int {
            switch self {
            case .sm: 85
            case .md: 100
            case .lg: 115
            case .xl: 130
            case .xxl: 145
            }
        }

        static func preset(forPercent pct: Int) -> GlossSize? {
            allCases.first { $0.percent == pct }
        }

        /// CSS value passed to `yy.applySettings({ glossSize })`; nil uses the default (`md`).
        var cssValue: String? { self == .md ? nil : rawValue }

        /// Preview font size in Settings samples (pt).
        func previewPointSize(base: CGFloat) -> CGFloat {
            let scale = CGFloat(percent) / 100.0
            return (base * scale).rounded(.toNearestOrAwayFromZero)
        }
    }

    static func glossPercent(for raw: String?) -> Int {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let preset = GlossSize(rawValue: trimmed) { return preset.percent }
        let stripped = trimmed.hasSuffix("%") ? String(trimmed.dropLast()) : trimmed
        if let value = Double(stripped), value.isFinite {
            let lo = Double(glossPercentRange.lowerBound)
            let hi = Double(glossPercentRange.upperBound)
            let clamped = min(hi, max(lo, value))
            let step = Double(glossPercentStep)
            let snapped = Int((clamped / step).rounded()) * glossPercentStep
            return min(glossPercentRange.upperBound, max(glossPercentRange.lowerBound, snapped))
        }
        return defaultGlossPercent
    }

    static func glossPreset(for raw: String?) -> GlossSize? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return .md }
        if let preset = GlossSize(rawValue: trimmed) { return preset }
        return GlossSize.preset(forPercent: glossPercent(for: trimmed))
    }

    static func glossStorageValue(forPercent pct: Int) -> String {
        let clamped = min(glossPercentRange.upperBound, max(glossPercentRange.lowerBound, pct))
        let step = Double(glossPercentStep)
        let snapped = Int((Double(clamped) / step).rounded()) * glossPercentStep
        let finalPct = min(glossPercentRange.upperBound, max(glossPercentRange.lowerBound, snapped))
        if let preset = GlossSize.preset(forPercent: finalPct) { return preset.rawValue }
        return "\(finalPct)%"
    }

    static func glossSizeCSS(for raw: String?) -> String? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == GlossSize.md.rawValue || trimmed == "100%" || trimmed == "100" {
            return nil
        }
        if let preset = GlossSize(rawValue: trimmed) { return preset.cssValue }
        let pct = glossPercent(for: trimmed)
        if pct == defaultGlossPercent { return nil }
        if let preset = GlossSize.preset(forPercent: pct) { return preset.cssValue }
        return "\(pct)%"
    }

    static func glossSizeLabel(for raw: String?) -> String {
        let pct = glossPercent(for: raw)
        if let preset = GlossSize.preset(forPercent: pct) {
            return "\(preset.title) · \(pct)%"
        }
        return "\(pct)%"
    }

    static func glossPreviewPointSize(for raw: String?, base: CGFloat) -> CGFloat {
        let scale = CGFloat(glossPercent(for: raw)) / 100.0
        return (base * scale).rounded(.toNearestOrAwayFromZero)
    }

    static func definitionHeight(tall: Bool, in readerHeight: CGFloat, isPhone: Bool) -> CGFloat {
        let hardMax = max(120, readerHeight - 150)
        if isPhone {
            return min(hardMax, max(120, readerHeight * (tall ? 0.68 : 0.42)))
        }
        let ideal = tall
            ? min(max(360, readerHeight * 0.68), 720)
            : min(max(240, readerHeight * 0.42), 460)
        return min(hardMax, ideal)
    }

    /// 难词注释's levels: the easiest exam that lists a word, 四级 marking the most.
    static let levels: [(name: String, level: UInt8)] = [(String(localized: "四级"), 2), (String(localized: "六级"), 3), (String(localized: "考研"), 4), (String(localized: "雅思"), 5), ("GRE", 6)]

    enum Accent: String {
        case british = "en-GB", american = "en-US"
    }

    /// 点词时读出来.
    static var speaks: Bool { UserDefaults.standard.object(forKey: speakKey) as? Bool ?? true }
    /// 查词发音音色：空字符串表示跟随朗读设置，`"system"` 表示强制使用系统语音，其余为指定音色 ID。
    static var voiceID: String { UserDefaults.standard.string(forKey: voiceKey) ?? "" }
    static var accent: Accent { UserDefaults.standard.string(forKey: accentKey).flatMap(Accent.init) ?? .british }
    /// 生词在所有书里标出来.
    static var marks: Bool { UserDefaults.standard.object(forKey: markKey) as? Bool ?? true }
    /// 在难词上方写释义.
    static var glosses: Bool { UserDefaults.standard.object(forKey: glossKey) as? Bool ?? true }
    static var level: UInt8 { UserDefaults.standard.object(forKey: levelKey) == nil ? 3 : UInt8(clamping: UserDefaults.standard.integer(forKey: levelKey)) }
    /// 只标生词本里的词.
    static var glossVocabOnly: Bool { UserDefaults.standard.bool(forKey: glossVocabKey) }
    /// 难词注释大小（保留预设枚举视图；自定义百分比时返回最接近的预设或 `.md`）.
    static var glossSize: GlossSize {
        glossPreset(for: UserDefaults.standard.string(forKey: glossSizeKey)) ?? .md
    }
    /// CSS 值，传给 `yy.applySettings({ glossSize })`：支持预设 (`sm`..`xxl`) 与连续比例 (`70%`..`160%`)，标准 (`100%`) 返回 `nil`.
    static var glossSizeCSS: String? {
        glossSizeCSS(for: UserDefaults.standard.string(forKey: glossSizeKey))
    }
    /// 难词注释颜色规格（空为默认跟随纸色，否则为色板 ID 或 `#RRGGBB`）.
    static var glossColorSpec: String { UserDefaults.standard.string(forKey: glossColorKey) ?? "" }
    /// CSS 变量串，传给 `yy.applySettings({ glossColors })`.
    static var glossColorsCSS: String? {
        let spec = glossColorSpec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spec.isEmpty else { return nil }
        let pair = resolveColorPair(spec: spec, darkOverride: nil)
        return "--yy-gl-l:\(pair.light);--yy-gl-d:\(pair.dark)"
    }
    static func glossPreviewColor(spec: String, dark: Bool, fallback: Color) -> Color {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let pair = resolveColorPair(spec: trimmed, darkOverride: nil)
        return Color(hex: dark ? pair.dark : pair.light)
    }
    /// 点词时展开完整释义.
    static var expandsDefinition: Bool { UserDefaults.standard.object(forKey: expandDefinitionKey) as? Bool ?? true }

    /// The effective BCP-47 language tag for word pronunciation (honoring UK/US accent for English).
    static func effectiveLanguage(for language: String?) -> String {
        let language = (language?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "en"
        if language.lowercased().hasPrefix("en") {
            return accent.rawValue
        }
        return language
    }

    /// The system voice for a book in `language`: English in the accent chosen.
    static func voice(for language: String?) -> AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice(language: effectiveLanguage(for: language))
    }
}

/// Continuous relative scale slider (70%–160%, 5% step) with preset ticks and a "标准" marker at 100%,
/// synchronized with the 5 preset segments (`偏小`..`特大`) in Foreign Settings on both macOS and iOS.
struct GlossScaleSlider: View {
    @Binding var rawValue: String
    var enabled: Bool = true
    @Environment(\.colorScheme) private var scheme

    private var percent: Int { ForeignPrefs.glossPercent(for: rawValue) }

    var body: some View {
        let minP = ForeignPrefs.glossPercentRange.lowerBound
        let maxP = ForeignPrefs.glossPercentRange.upperBound
        let span = CGFloat(maxP - minP)
        let accent = YYTint.standard.fill
        let frac = CGFloat(percent - minP) / span
        let defFrac = CGFloat(ForeignPrefs.defaultGlossPercent - minP) / span

        HStack(spacing: YYUI.s(8)) {
            Text("小")
                .font(YYUI.font(10))
                .foregroundStyle(YYColor.t3)
                .frame(height: 18)

            GeometryReader { geo in
                let inset: CGFloat = 9
                let usable = max(1, geo.size.width - inset * 2)
                let activeX = inset + usable * frac
                let defaultX = inset + usable * defFrac

                ZStack(alignment: .topLeading) {
                    Capsule()
                        .fill(YYColor.line)
                        .frame(width: usable, height: 3)
                        .offset(x: inset, y: 8.5)

                    Capsule()
                        .fill(accent)
                        .frame(width: max(0, activeX - inset), height: 3)
                        .offset(x: inset, y: 8.5)

                    ForEach(ForeignPrefs.GlossSize.allCases) { stop in
                        let f = CGFloat(stop.percent - minP) / span
                        let x = inset + usable * f
                        let isStd = stop == .md
                        Capsule()
                            .fill(stop.percent <= percent ? accent : YYColor.line)
                            .frame(width: isStd ? 2.5 : 2, height: isStd ? 11 : 7)
                            .position(x: x, y: 10)
                    }

                    Circle()
                        .fill(scheme == .dark ? Color(white: 0.92) : Color.white)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(accent, lineWidth: 2))
                        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 2, y: 1)
                        .position(x: activeX, y: 10)

                    Text("标准")
                        .font(.system(size: 9.5, weight: percent == ForeignPrefs.defaultGlossPercent ? .medium : .regular))
                        .foregroundStyle(percent == ForeignPrefs.defaultGlossPercent ? YYColor.t2 : YYColor.t3)
                        .fixedSize()
                        .position(x: defaultX, y: 25)
                }
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard enabled else { return }
                            let rawFrac = min(1, max(0, (value.location.x - inset) / usable))
                            let rawPct = Double(minP) + Double(rawFrac) * Double(maxP - minP)
                            let step = Double(ForeignPrefs.glossPercentStep)
                            let snapped = Int((rawPct / step).rounded()) * ForeignPrefs.glossPercentStep
                            let next = ForeignPrefs.glossStorageValue(forPercent: snapped)
                            if next != rawValue {
                                rawValue = next
                            }
                        }
                )
            }
            .frame(height: 32)
            .animation(YYMotion.quick, value: percent)
            #if os(iOS)
            .sensoryFeedback(.selection, trigger: percent)
            #endif

            Text("大")
                .font(YYUI.font(10))
                .foregroundStyle(YYColor.t3)
                .frame(height: 18)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("注释大小"))
        .accessibilityValue(Text(ForeignPrefs.glossSizeLabel(for: rawValue)))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            let delta = ForeignPrefs.glossPercentStep
            switch direction {
            case .increment:
                rawValue = ForeignPrefs.glossStorageValue(forPercent: percent + delta)
            case .decrement:
                rawValue = ForeignPrefs.glossStorageValue(forPercent: percent - delta)
            @unknown default:
                break
            }
        }
    }
}

/// Speaks a looked-up or saved word using `ForeignPrefs.voiceID`:
/// - `""` (default): follows the reading voice configured for the language (never silently falling back when a saved reading voice is unavailable).
/// - `"system"`: uses the OS system voice in the selected accent.
/// - explicit voice ID: uses that exact voice (never silently falling back).
@MainActor
enum ForeignWordVoice {
    private static let systemSynthesizer = AVSpeechSynthesizer()
    private static let systemDelegate = SystemDelegate()

    private final class SystemDelegate: NSObject, AVSpeechSynthesizerDelegate {
        var currentID: ObjectIdentifier?
        var onFinished: (@MainActor () -> Void)?

        nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            Task { @MainActor in
                guard self.currentID == id else { return }
                self.currentID = nil
                let cb = self.onFinished
                self.onFinished = nil
                cb?()
            }
        }

        nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            Task { @MainActor in
                guard self.currentID == id else { return }
                self.currentID = nil
                let cb = self.onFinished
                self.onFinished = nil
                cb?()
            }
        }
    }

    enum Resolution {
        case system(AVSpeechSynthesisVoice?, language: String)
        case voice(any Voice, language: String)
        case unavailable(String)
    }

    static func defaultReadingVoice(for language: String) -> (any Voice)? {
        if KokoroModel.isInstalled, let def = KokoroModel.defaultNarrator(for: language) {
            return def
        }
        if CloudVoice.Provider.free.isSetUp, CardVoice.supportsLanguage(language) {
            let freeVoices = CloudVoice.all().filter { $0.provider == .free && $0.speaks(language) }
            let lower = language.lowercased()
            let preferredID: String? = lower.hasPrefix("en-gb") ? "en_uk" : (lower.hasPrefix("en") ? "en_us" : nil)
            if let preferredID, let exact = freeVoices.first(where: { $0.voiceID == preferredID }) {
                return exact
            }
            if let first = freeVoices.first { return first }
        }
        return SystemVoice.best(for: language)
    }

    static func resolve(for language: String?, prefOverride: String? = nil) -> Resolution {
        let effLang = ForeignPrefs.effectiveLanguage(for: language)
        let pref = (prefOverride ?? ForeignPrefs.voiceID).trimmingCharacters(in: .whitespacesAndNewlines)

        if pref == ForeignPrefs.systemVoiceSentinel {
            return .system(ForeignPrefs.voice(for: effLang), language: effLang)
        }

        if !pref.isEmpty {
            guard let chosen = Voices.find(pref) else {
                return .unavailable(String(localized: "当前所选查词声音不可用，请在「设置 · 外文」中重新选择"))
            }
            return .voice(chosen, language: effLang)
        }

        // Empty preference: follow reading voice settings for this language.
        if let savedReadingID = Player.savedVoiceID(for: effLang) {
            guard let chosen = Voices.find(savedReadingID), chosen.speaks(effLang) else {
                return .unavailable(String(localized: "当前朗读声音不可用或不支持该语言，请在「设置 · 朗读」或「设置 · 外文」中重新选择"))
            }
            return .voice(chosen, language: effLang)
        }

        if let def = defaultReadingVoice(for: effLang) {
            if def is SystemVoice {
                return .system(ForeignPrefs.voice(for: effLang), language: effLang)
            }
            return .voice(def, language: effLang)
        }
        return .system(ForeignPrefs.voice(for: effLang), language: effLang)
    }

    static func displayTitle(for pref: String) -> String {
        let trimmed = pref.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return String(localized: "跟随朗读设置") }
        if trimmed == ForeignPrefs.systemVoiceSentinel { return String(localized: "系统自带语音") }
        if let v = Voices.find(trimmed) { return Voices.title(v) }
        return trimmed
    }

    static func followReadingDetail(for language: String = "en") -> String {
        let effLang = ForeignPrefs.effectiveLanguage(for: language)
        if let savedID = Player.savedVoiceID(for: effLang) {
            if let v = Voices.find(savedID) {
                return String(localized: "当前跟随：\(Voices.title(v))")
            }
            return String(localized: "当前朗读声音不可用")
        }
        if let def = defaultReadingVoice(for: effLang) {
            if def is SystemVoice {
                return String(localized: "当前跟随：系统自带语音")
            }
            return String(localized: "当前跟随：\(Voices.title(def))")
        }
        return String(localized: "当前跟随：系统自带语音")
    }

    static func stop() {
        systemSynthesizer.stopSpeaking(at: .immediate)
        Voices.stopPreview()
    }

    static func speak(
        _ text: String,
        language: String?,
        prefOverride: String? = nil,
        onFinished: (@MainActor () -> Void)? = nil,
        onError: (@MainActor (String) -> Void)? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            onFinished?()
            return
        }
        switch resolve(for: language, prefOverride: prefOverride) {
        case .unavailable(let message):
            onFinished?()
            onError?(message)
        case .system(let avVoice, _):
            Voices.stopPreview()
            Voices.claimPreviewAudio()
            #if os(iOS)
            Voices.activatePreviewSession()
            systemSynthesizer.usesApplicationAudioSession = true
            #endif
            systemSynthesizer.stopSpeaking(at: .immediate)
            let u = AVSpeechUtterance(string: trimmed)
            u.voice = avVoice
            u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
            u.prefersAssistiveTechnologySettings = false
            systemDelegate.currentID = ObjectIdentifier(u)
            systemDelegate.onFinished = onFinished
            systemSynthesizer.delegate = systemDelegate
            systemSynthesizer.speak(u)
        case .voice(let chosen, let effLang):
            if let sys = chosen as? SystemVoice {
                Voices.stopPreview()
                Voices.claimPreviewAudio()
                #if os(iOS)
                Voices.activatePreviewSession()
                systemSynthesizer.usesApplicationAudioSession = true
                #endif
                systemSynthesizer.stopSpeaking(at: .immediate)
                let u = AVSpeechUtterance(string: trimmed)
                u.voice = AVSpeechSynthesisVoice(identifier: sys.id)
                u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
                u.prefersAssistiveTechnologySettings = false
                systemDelegate.currentID = ObjectIdentifier(u)
                systemDelegate.onFinished = onFinished
                systemSynthesizer.delegate = systemDelegate
                systemSynthesizer.speak(u)
                return
            }
            systemSynthesizer.stopSpeaking(at: .immediate)
            Voices.preview(chosen, text: trimmed, language: effLang, onFinished: onFinished) { msg in
                onFinished?()
                onError?(msg)
            }
        }
    }
}

/// Categorized & searchable model for lookup pronunciation voices, shared by macOS and iOS.
enum ForeignVoiceCatalog {
    enum Category: Hashable, Identifiable, Sendable {
        case mili
        case pokka
        case neutts
        case kokoro
        case cloned
        case cloud(CloudVoice.Provider)
        case system

        var id: String {
            switch self {
            case .mili: "mili"
            case .pokka: "pokka"
            case .neutts: "neutts"
            case .kokoro: "kokoro"
            case .cloned: "cloned"
            case .cloud(let p): "cloud.\(p.rawValue)"
            case .system: "system"
            }
        }

        var title: String {
            switch self {
            case .mili: String(localized: "米粒离线")
            case .pokka: String(localized: "Pokka 离线")
            case .neutts: String(localized: "NeuTTS 离线")
            case .kokoro: String(localized: "Kokoro 离线")
            case .cloned: String(localized: "我的克隆")
            case .cloud(let p): p.title
            case .system: String(localized: "系统自带")
            }
        }

        var shortTitle: String {
            switch self {
            case .mili: String(localized: "米粒离线")
            case .pokka: String(localized: "Pokka 离线")
            case .neutts: String(localized: "NeuTTS 离线")
            case .kokoro: String(localized: "Kokoro 离线")
            case .cloned: String(localized: "我的克隆")
            case .cloud(let p): p.tabTitle
            case .system: String(localized: "系统自带")
            }
        }

        var searchAliases: String {
            switch self {
            case .mili: "mili 米粒 mili-tts 双语 离线 offline"
            case .pokka: "pokka 离线 offline"
            case .neutts: "neutts 离线 offline"
            case .kokoro: "kokoro 离线 offline"
            case .cloned: "clone cloned 克隆 我的克隆"
            case .cloud(let p): "\(p.title) \(p.tabTitle) \(p.aliases) 云端 cloud"
            case .system: "system apple 系统自带 系统语音 本机"
            }
        }

        var serviceTileMark: ServiceTile.Mark? {
            switch self {
            case .mili: .mili
            case .pokka: .pokka
            case .neutts: .neutts
            case .kokoro: .kokoro
            case .cloned: nil
            case .cloud(let p): .cloud(p)
            case .system:
                #if os(macOS)
                .laptop
                #else
                .phone
                #endif
            }
        }
    }

    enum GenderFilter: String, CaseIterable, Identifiable, Sendable {
        case all, female, male

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: String(localized: "全部")
            case .female: String(localized: "女声")
            case .male: String(localized: "男声")
            }
        }

        func matches(_ gender: CharacterGender) -> Bool {
            switch self {
            case .all: true
            case .female: gender == .f
            case .male: gender == .m
            }
        }
    }

    struct Item: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let category: Category
        let detail: String
        let badge: String?
        let gender: CharacterGender
        let searchText: String
    }

    struct Section: Identifiable, Hashable, Sendable {
        let category: Category
        let items: [Item]

        var id: String { category.id }
        var title: String { category.title }
        var shortTitle: String { category.shortTitle }
    }

    static func sections(for accentTag: String) -> [Section] {
        sections(from: Voices.all(for: accentTag))
    }

    static func sections(from voices: [any Voice]) -> [Section] {
        let items = voices.map(makeItem)
        return group(items: items)
    }

    static func group(items: [Item]) -> [Section] {
        var byCategory: [Category: [Item]] = [:]
        for item in items {
            byCategory[item.category, default: []].append(item)
        }
        var ordered: [Category] = [.mili, .pokka, .neutts, .kokoro, .cloned]
        ordered += CloudVoice.Provider.allCases.map { .cloud($0) }
        ordered.append(.system)

        var out: [Section] = []
        for cat in ordered {
            if let list = byCategory[cat], !list.isEmpty {
                out.append(Section(category: cat, items: list))
            }
        }
        return out
    }

    static func filter(
        sections: [Section],
        query: String,
        category: Category?,
        gender: GenderFilter
    ) -> [Section] {
        let tokens = queryTokens(from: query)
        return sections.compactMap { section in
            if let category, section.category != category { return nil }
            let matched = section.items.filter { item in
                guard gender.matches(item.gender) else { return false }
                guard !tokens.isEmpty else { return true }
                return tokens.allSatisfy { item.searchText.contains($0) }
            }
            return matched.isEmpty ? nil : Section(category: section.category, items: matched)
        }
    }

    static func hasGenderMetadata(in sections: [Section]) -> Bool {
        sections.contains { sec in
            sec.items.contains { $0.gender == .f || $0.gender == .m }
        }
    }

    static func matchesQuickOption(
        title: String,
        detail: String,
        keywords: String,
        query: String
    ) -> Bool {
        let tokens = queryTokens(from: query)
        guard !tokens.isEmpty else { return true }
        let hay = "\(title) \(detail) \(keywords)".lowercased()
        return tokens.allSatisfy { hay.contains($0) }
    }

    static func category(of voiceID: String, in sections: [Section]) -> Category? {
        let trimmed = voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ForeignPrefs.systemVoiceSentinel else { return nil }
        return sections.first { sec in sec.items.contains { $0.id == trimmed } }?.category
    }

    static func queryTokens(from query: String) -> [String] {
        query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    static func genderKeywords(for gender: CharacterGender) -> String {
        switch gender {
        case .f: "女声 female woman"
        case .m: "男声 male man"
        case .unknown: ""
        }
    }

    static func accentKeywords(for tag: String) -> String {
        let lower = tag.replacingOccurrences(of: "_", with: "-").lowercased()
        if lower.hasPrefix("en-gb") { return "en-gb uk british 英音 英国" }
        if lower.hasPrefix("en-us") { return "en-us us american 美音 美国" }
        if lower.hasPrefix("en-au") { return "en-au au australian 澳音 澳大利亚" }
        if lower.hasPrefix("en-ie") { return "en-ie ie irish 爱尔兰" }
        if lower.hasPrefix("en-in") { return "en-in in indian 印度" }
        return lower
    }

    static func makeItem(from voice: any Voice) -> Item {
        let category: Category
        let detail: String
        let badge: String?
        let gender: CharacterGender
        var extraTokens: [String] = []

        if let m = voice as? MiliVoice {
            category = .mili
            detail = m.summaryLine
            badge = nil
            gender = m.spec.gender
        } else if let p = voice as? PokkaVoice {
            category = .pokka
            detail = p.summaryLine
            badge = p.spec.variety.isEmpty ? nil : p.spec.variety
            gender = p.spec.gender
            if !p.spec.variety.isEmpty { extraTokens.append(accentKeywords(for: p.spec.variety)) }
        } else if let n = voice as? NeuTtsVoice {
            category = .neutts
            detail = n.summaryLine
            badge = nil
            gender = n.spec.gender
        } else if let k = voice as? KokoroVoice {
            category = .kokoro
            detail = k.summaryLine
            badge = nil
            gender = k.speaker.gender
        } else if let pc = voice as? PokkaClonedVoice {
            category = .cloned
            detail = pc.qualityName ?? String(localized: "Pokka 本地克隆")
            badge = nil
            gender = .unknown
        } else if let nc = voice as? NeuTtsClonedVoice {
            category = .cloned
            detail = nc.qualityName ?? String(localized: "NeuTTS 本地克隆")
            badge = nil
            gender = .unknown
        } else if let cl = voice as? ClonedVoice {
            category = .cloned
            detail = cl.qualityName ?? String(localized: "克隆")
            badge = nil
            gender = .unknown
        } else if let c = voice as? CardVoice {
            category = .cloned
            detail = c.summaryLine
            badge = nil
            gender = c.card.gender
        } else if let cloud = voice as? CloudVoice {
            category = .cloud(cloud.provider)
            let lang = cloud.language ?? ""
            detail = lang.isEmpty ? cloud.provider.title : (Locale.current.localizedString(forIdentifier: lang) ?? lang)
            badge = lang.isEmpty ? nil : lang
            switch cloud.gender?.lowercased() {
            case "female": gender = .f
            case "male": gender = .m
            default: gender = .unknown
            }
            if !lang.isEmpty { extraTokens.append(accentKeywords(for: lang)) }
        } else if let sys = voice as? SystemVoice {
            category = .system
            let localizedLang = Locale.current.localizedString(forIdentifier: sys.language) ?? sys.language
            detail = localizedLang
            badge = sys.qualityName ?? sys.language
            switch sys.gender {
            case .female: gender = .f
            case .male: gender = .m
            default: gender = .unknown
            }
            extraTokens.append(sys.language)
            extraTokens.append(accentKeywords(for: sys.language))
        } else {
            category = .system
            detail = voice.qualityName ?? ""
            badge = nil
            gender = .unknown
        }

        let hayParts = [
            voice.id,
            voice.name,
            detail,
            badge ?? "",
            category.title,
            category.shortTitle,
            category.searchAliases,
            genderKeywords(for: gender),
        ] + extraTokens

        return Item(
            id: voice.id,
            name: voice.name,
            category: category,
            detail: detail,
            badge: badge,
            gender: gender,
            searchText: hayParts.joined(separator: " ").lowercased()
        )
    }
}

#if os(iOS)
@MainActor
enum ReadingGlosses {
    private static let entries: [String: String] = {
        guard let url = Bundle.main.url(forResource: "hardwords-full", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [:] }
        var entries: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", maxSplits: 1)
            if fields.count == 2 {
                entries[String(fields[0])] = fields[1].replacingOccurrences(of: "\\n", with: "\n")
            }
        }
        return entries
    }()

    static func expanded(_ word: String, short: String) -> String {
        entries[word.lowercased()] ?? short
    }
}
#endif

/// Shared host contract so E-book (`ReaderModel`), Audiobook, and Podcast (`MediaReaderController`)
/// all render the exact same `WordCard` / `SentenceCard` / `PhoneWordCard` / `PhoneSentenceCard`.
@MainActor
protocol WordCardHost: AnyObject {
    var fullDefinitionShown: Bool { get set }
    var sentenceTranslation: SentenceTranslation? { get set }
    func say(_ text: String, language: String?)
    func openSelectionShadowing(
        _ rawText: String,
        contextSentence: String?,
        initialWordInfo: ShadowingWordInfo?,
        forceWord: Bool,
        section: UInt32?,
        language: String?
    )
    func keep(_ on: Bool)
    func closeLookup()
}

extension ReaderModel: WordCardHost {}

/// The word clicked, and what its card shows.
struct WordLookup: Equatable {
    let id = UUID()
    let word: String
    let section: UInt32
    let start: ReaderMessage.Point
    let end: ReaderMessage.Point
    /// The sentence it was met in.
    let context: String
    /// Where it is on the page.
    let rect: CGRect
    var definition: WordDefinition?
    /// From the translator, when the dictionary has nothing.
    var gloss: String?
    /// The built-in annotation shown above the word.
    var readingGloss: String?
    /// 本书出现 12 次.
    var count: Int?
    /// In the 生词本 already.
    var kept = false
    /// The imported MDict dictionary it came from, and its whole entry (完整释义).
    var dictionary: String?
    var html: String?
    /// BCP-47 language tag when tapped inside a rendered `<yy-tr lang="...">` translation block.
    var lang: String?

    var isTranslation: Bool { start.tr != nil }

    /// What goes into the 生词本: the dictionary's headword, or the word as clicked, lower-cased
    /// unless it looks like a name.
    var headword: String {
        if let h = definition?.headword, !h.isEmpty { return h }
        let rest = word.dropFirst()
        return rest == rest.lowercased() ? word.lowercased() : word
    }

    enum TapAction: Equatable {
        case lookUp
        case dismiss
    }

    /// Decides whether a tap while a lookup/translation card is open transitions directly to
    /// another word in one click or dismisses the current card.
    /// Words inside an existing highlight still transition directly so sequential lookup is not interrupted.
    static func tapAction(
        current: WordLookup?,
        section: UInt32?,
        tappedWord: ReaderMessage.Word?,
        isForeign: Bool,
        hasLink: Bool,
        hasMark: Bool
    ) -> TapAction {
        guard let word = tappedWord, (isForeign || word.isTranslation), !hasLink else {
            return .dismiss
        }
        _ = hasMark
        if let current, current.section == section, current.start == word.start, current.end == word.end {
            return .dismiss
        }
        return .lookUp
    }

    private static let trimEdgeScalars = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: ".,;:!?()[]{}<>\"'“”‘’«»—–…·、。，；：！？（）【】《》「」『』")
    )

    /// Cleans a selected word or short phrase for dictionary lookup, or returns nil for multi-line/long sentences.
    static func query(fromSelection raw: String) -> String? {
        if raw.contains("\n") || raw.contains("\r") { return nil }
        let collapsed = raw
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: trimEdgeScalars)
            .replacingOccurrences(of: "’", with: "'")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }) else {
            return nil
        }
        let words = collapsed.split(separator: " ")
        if words.count > 1 {
            guard words.count <= 6, collapsed.count <= 80 else { return nil }
            return collapsed
        }
        let hasLatinOrEuropean = collapsed.unicodeScalars.contains { s in
            (0x0041 ... 0x024F).contains(s.value) ||
            (0x0370 ... 0x04FF).contains(s.value) ||
            (0x1E00 ... 0x1EFF).contains(s.value)
        }
        let maxSingleLen = hasLatinOrEuropean ? 48 : 16
        guard collapsed.count <= maxSingleLen else { return nil }
        return collapsed
    }
}

/// The short meaning, as the card shows it: "fortune /ˈfɔːtʃuːn/ n. 财富，大笔的钱；运气".
nonisolated struct WordDefinition: Equatable, Sendable {
    var headword: String
    var phonetic: String?
    /// "n.", "v.", "adj.".
    var partOfSpeech: String?
    var meaning: String

    /// "n. 财富，大笔的钱" for the 生词本.
    var line: String { [partOfSpeech, meaning].compactMap { $0 }.joined(separator: " ") }
}

/// 双击一句只翻这一句.
struct SentenceTranslation: Equatable {
    let section: UInt32
    let sentence: Int
    let text: String
    let at: CGPoint
    var translated: String?
    var engineName: String?
    var failed: String?
}

nonisolated enum SystemDictionary {
    private static let cache = Mutex<[String: WordDefinition?]>([:])

    /// The first entry the system dictionaries have for `word`, cut down to one line; nil when
    /// none has it (on a Mac, Dictionary › Settings decides which are on, and in what order).
    static func define(_ word: String) -> WordDefinition? {
        #if os(macOS)
        let key = word.lowercased()
        if let hit = cache.withLock({ $0[key] }) { return hit }
        // DictionaryServices overwrites a thread-local slot Swift Concurrency reads as its
        // current AsyncTask when called inside a Task; run the lookup on a bare pthread.
        let box = LookupBox(word)
        let ptr = Unmanaged.passRetained(box).toOpaque()
        var thread: pthread_t?
        if pthread_create(&thread, nil, { raw in
            let box = Unmanaged<LookupBox>.fromOpaque(raw).takeRetainedValue()
            let ns = box.word as NSString
            box.raw = DCSCopyTextDefinition(nil, box.word as CFString, CFRange(location: 0, length: ns.length))?.takeRetainedValue() as String?
            return nil
        }, ptr) == 0, let thread {
            pthread_join(thread, nil)
        } else {
            Unmanaged<LookupBox>.fromOpaque(ptr).release()
        }
        let parsed = box.raw.flatMap { raw -> WordDefinition? in
            #if DEBUG
            try? raw.write(to: URL(filePath: NSTemporaryDirectory()).appending(path: "dict-raw.txt"), atomically: true, encoding: .utf8)
            #endif
            return parse(raw, word: word)
        }
        cache.withLock {
            if $0.count >= 512 { $0.removeAll(keepingCapacity: true) }
            $0[key] = parsed
        }
        return parsed
        #else
        return nil
        #endif
    }

    private static let partsOfSpeech: [(String, String)] = [
        ("noun", "n."), ("verb", "v."), ("adjective", "adj."), ("adverb", "adv."), ("preposition", "prep."),
        ("conjunction", "conj."), ("pronoun", "pron."), ("exclamation", "int."), ("determiner", "det."),
        ("n.", "n."), ("vt.", "vt."), ("vi.", "vi."), ("v.", "v."), ("adj.", "adj."), ("adv.", "adv."), ("prep.", "prep."),
    ]

    /// "for·tune | ˈfôrCHən | noun 1 chance or luck as …" or "fortune /ˈfɔːtʃuːn/ n. ① 运气 …".
    static func parse(_ raw: String, word: String) -> WordDefinition? {
        var text = raw.replacingOccurrences(of: "\n", with: " ")
        var phonetic: String?
        var head = word
        if let m = text.firstMatch(of: /^(.+?)\s*\|\s*(.+?)\s*\|/) {
            head = String(m.1)
            // "BrE ˈfɔːtʃuːn, ˈfɔːtʃ(ə)n, AmE ˈfɔrtʃən": the first one.
            let first = m.2.replacingOccurrences(of: #"^(BrE|AmE)\s+"#, with: "", options: .regularExpression)
                .split(separator: ",").first.map(String.init) ?? String(m.2)
            phonetic = "/\(first.trimmingCharacters(in: .whitespaces))/"
            text = String(text[m.range.upperBound...])
        } else if let m = text.firstMatch(of: /^(.+?)\s+(\/[^\/]{1,40}\/)/) {
            head = String(m.1)
            phonetic = String(m.2)
            text = String(text[m.range.upperBound...])
        } else if text.lowercased().hasPrefix(word.lowercased()) {
            text = String(text.dropFirst(word.count))
        }
        head = head.replacingOccurrences(of: "·", with: "").replacingOccurrences(of: "•", with: "").trimmingCharacters(in: .whitespaces)
        if head.contains(" ") || head.count > 40 { head = word }
        text = text.trimmingCharacters(in: .whitespaces)
        var pos: String?
        let lower = text.lowercased()
        if let (name, short) = partsOfSpeech.first(where: { lower.hasPrefix($0.0 + " ") || lower.hasPrefix("a. " + $0.0) }) {
            pos = short
            if let range = text.range(of: name, options: .caseInsensitive) {
                text = String(text[range.upperBound...])
            }
        }
        // Numbering and labels: "1", "①", "A.", "[mass noun]", "(informal)".
        text = text.replacingOccurrences(of: #"^\s*(?:[A-Z]\.|\d+|[①-⑳])\s*"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^\s*(?:\[[^\]]*\]|\([^)]*\))\s*"#, with: "", options: .regularExpression)
        var meaning: String
        // An English–Chinese entry: the Chinese of the first few senses, examples (▸) left out.
        var hans: [String] = []
        for sense in text.split(whereSeparator: { "①②③④⑤⑥⑦⑧⑨⑩".contains($0) }).prefix(5) {
            let head = sense.split(separator: "▸").first.map(String.init) ?? ""
            if let m = head.firstMatch(of: /\p{Han}[\p{Han}，、…]*/) {
                let h = String(m.0).trimmingCharacters(in: CharacterSet(charactersIn: "，、"))
                if !hans.contains(h) { hans.append(h) }
            }
        }
        if !hans.isEmpty {
            meaning = hans.prefix(3).joined(separator: "；")
        } else {
            meaning = String(text.prefix { !":;".contains($0) })
        }
        meaning = meaning.trimmingCharacters(in: .whitespaces)
        if meaning.count > 48 { meaning = String(meaning.prefix(46)) + "…" }
        guard !meaning.isEmpty else { return nil }
        return WordDefinition(headword: head, phonetic: phonetic, partOfSpeech: pos, meaning: meaning)
    }
}

/// The system's translation (Translation framework): on the device, free, no limit. Requests
/// queue here; the reader window runs them through `.translationTask(configuration)`, which
/// is also where the system offers to download a language the first time.
@Observable
final class Translator {
    /// Why the last request failed.
    private(set) var failure: String?
    @ObservationIgnored var source = Locale.Language(identifier: "en")
    @ObservationIgnored fileprivate let system: AnyObject?

    static let target = Locale.Language(identifier: "zh-Hans")

    enum PairStatus: Equatable, Sendable {
        case installed
        case needsDownload
        case unsupported
    }

    init() {
        if #available(macOS 15.0, iOS 18.0, *) {
            system = SystemTranslator()
        } else {
            system = nil
        }
    }

    /// Checks whether a specific language pair is installed on-device without popping any system UI.
    static func pairStatus(from src: Locale.Language, to dst: Locale.Language) async -> PairStatus {
        if #available(macOS 15.0, iOS 18.0, *) {
            switch await LanguageAvailability().status(from: src, to: dst) {
            case .installed: return .installed
            case .supported: return .needsDownload
            case .unsupported: return .unsupported
            @unknown default: return .unsupported
            }
        }
        return .unsupported
    }

    /// The book's language pair is downloaded, so a request won't ask for anything.
    func installed() async -> Bool {
        await Self.pairStatus(from: source, to: Self.target) == .installed
    }

    func noteFailure(_ message: String?) {
        failure = message
    }

    func translate(
        _ texts: [String],
        source srcOverride: Locale.Language? = nil,
        target dstOverride: Locale.Language? = nil
    ) async -> [String?] {
        guard !texts.isEmpty else { return [] }
        let src = srcOverride ?? source
        let dst = dstOverride ?? Self.target
        if #available(macOS 15.0, iOS 18.0, *), let impl = system as? SystemTranslator {
            let (out, err) = await impl.translate(texts, source: src, target: dst)
            failure = err
            return out
        }
        failure = String(localized: "当前系统版本不支持 Apple 系统翻译")
        return [String?](repeating: nil, count: texts.count)
    }

    @available(macOS 15.0, iOS 18.0, *)
    static func message(for error: Error) -> String {
        if let e = error as? TranslationError {
            switch e {
            case TranslationError.unsupportedLanguagePairing, TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage:
                return String(localized: "系统翻译不支持这种语言")
            case TranslationError.unableToIdentifyLanguage:
                return String(localized: "无法识别该文本语言")
            default:
                break
            }
        }
        #if os(macOS)
        return String(localized: "翻译失败：请先在「系统设置」中下载该语言包")
        #else
        return String(localized: "翻译失败：请先在「设置」中下载该语言包")
        #endif
    }
}

@available(macOS 15.0, iOS 18.0, *)
@Observable
fileprivate final class SystemTranslator {
    struct Entry {
        let texts: [String]
        let source: Locale.Language
        let target: Locale.Language
        let done: CheckedContinuation<([String?], String?), Never>
    }

    var configuration: TranslationSession.Configuration?
    @ObservationIgnored private var queue: [Entry] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var activeSource: Locale.Language?
    @ObservationIgnored private var activeTarget: Locale.Language?

    func translate(_ texts: [String], source: Locale.Language, target: Locale.Language) async -> ([String?], String?) {
        // Strictly verify pack is installed BEFORE configuring TranslationSession so macOS never auto-pops a download sheet.
        let avail = await LanguageAvailability().status(from: source, to: target)
        guard avail == .installed else {
            let msg: String
            switch avail {
            case .supported:
                #if os(macOS)
                msg = String(localized: "未安装该语言离线包，可在「系统设置 › 语言与地区 › 翻译语言」下载")
                #else
                msg = String(localized: "未安装该语言离线包，可在「系统翻译」设置中下载")
                #endif
            case .unsupported:
                msg = String(localized: "系统翻译暂不支持该语言组合")
            @unknown default:
                msg = String(localized: "系统离线语言包未就绪")
            }
            return ([String?](repeating: nil, count: texts.count), msg)
        }
        return await withCheckedContinuation { done in
            queue.append(Entry(texts: texts, source: source, target: target, done: done))
            guard !running else { return }
            activeSource = source
            activeTarget = target
            configuration = .init(source: source, target: target)
        }
    }

    func run(_ session: TranslationSession) async {
        guard !running else { return }
        running = true
        let src = activeSource ?? Locale.Language(identifier: "en")
        let dst = activeTarget ?? Translator.target
        defer {
            running = false
            configuration = nil
            if let next = queue.first {
                activeSource = next.source
                activeTarget = next.target
                configuration = .init(source: next.source, target: next.target)
            }
        }
        while let first = queue.first, first.source == src, first.target == dst {
            let item = queue.removeFirst()
            do {
                var out = [String?](repeating: nil, count: item.texts.count)
                for r in try await session.translations(from: Self.makeRequests(item.texts)) {
                    if let i = r.clientIdentifier.flatMap(Int.init), out.indices.contains(i) { out[i] = r.targetText }
                }
                item.done.resume(returning: (out, nil))
            } catch {
                let msg = Translator.message(for: error)
                item.done.resume(returning: ([String?](repeating: nil, count: item.texts.count), msg))
                failMatching(source: src, target: dst, message: msg)
                return
            }
        }
    }

    private func failMatching(source: Locale.Language, target: Locale.Language, message: String) {
        var remaining: [Entry] = []
        for item in queue {
            if item.source == source && item.target == target {
                item.done.resume(returning: ([String?](repeating: nil, count: item.texts.count), message))
            } else {
                remaining.append(item)
            }
        }
        queue = remaining
    }

    nonisolated private static func makeRequests(_ texts: [String]) -> sending [TranslationSession.Request] {
        texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
    }
}

extension View {
    @ViewBuilder func yySystemTranslationRunner(_ translator: Translator) -> some View {
        if #available(macOS 15.0, iOS 18.0, *), let impl = translator.system as? SystemTranslator {
            self.translationTask(impl.configuration) { session in await impl.run(session) }
        } else {
            self
        }
    }
}

/// 书伴逐段译文对照（含外文译中、文言译现代白话）与按章本地缓存.
nonisolated enum ParagraphTranslation {
    enum Target: Equatable, Sendable {
        /// 文言或深奥中文 → 现代简体白话文.
        case zhModern
        /// 外文 → 简体中文.
        case zhHans
        /// 中文或外文 → 英文.
        case en

        private static var uiTraditional: Bool { AppLanguage.running == .zhHant }

        var htmlLang: String {
            switch self {
            case .zhModern: "zh-Hans"
            case .zhHans: Self.uiTraditional ? "zh-Hant" : "zh-Hans"
            case .en: "en"
            }
        }

        var cacheTag: String {
            switch self {
            case .zhModern: "zh-baihua"
            case .zhHans: Self.uiTraditional ? "zh-Hant" : "zh-Hans"
            case .en: "en"
            }
        }

        var systemPrompt: String {
            switch self {
            case .zhModern:
                "把下面按编号排列的原文逐段译为通顺自然的现代简体白话文（若某段已是明白晓畅的现代汉语，则简明释义或保持通顺直译）。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
            case .zhHans:
                Self.uiTraditional
                    ? "把下面按编号排列的原文逐段准确、自然地译为繁體中文。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
                    : "把下面按编号排列的原文逐段准确、自然地译为简体中文。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
            case .en:
                "Translate each numbered paragraph below naturally and accurately into English. Strictly keep the leading [number] marker for each paragraph, one translation per number, without merging, skipping, or adding extra commentary."
            }
        }

        var sentencePrompt: String {
            switch self {
            case .zhModern:
                "把下面这句原文译为通顺自然的现代简体白话文，只输出译文。"
            case .zhHans:
                Self.uiTraditional
                    ? "把下面这句原文准确、自然地译为繁體中文，只输出译文。"
                    : "把下面这句原文准确、自然地译为简体中文，只输出译文。"
            case .en:
                "Translate the following sentence naturally and accurately into English. Output only the translation."
            }
        }
    }

    static func systemPrompt(forLangCode code: String, label: String) -> String {
        switch code {
        case "zh-baihua":
            return Target.zhModern.systemPrompt
        case "zh-Hans":
            return "把下面按编号排列的原文逐段准确、自然地译为简体中文。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
        case "zh-Hant":
            return "把下面按编号排列的原文逐段准确、自然地译为繁體中文。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
        case "en":
            return Target.en.systemPrompt
        default:
            let targetName = label.isEmpty ? code : label
            return "把下面按编号排列的原文逐段准确、自然地译为\(targetName)。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
        }
    }

    static func target(texts: [String], bookLanguage: String?, uiChinese: Bool) -> Target {
        let prefix = bookLanguage?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        let sample = texts.prefix(8).joined()
        var hasKana = false
        var hanCount = 0
        var letterCount = 0
        for s in sample.unicodeScalars {
            if (0x3040 ... 0x30FF).contains(s.value) { hasKana = true }
            if s.properties.isIdeographic { hanCount += 1 }
            if s.properties.isAlphabetic { letterCount += 1 }
        }
        let isChineseSource = !hasKana && prefix != "ja" && prefix != "ko"
            && (prefix == "zh" || (letterCount > 0 && Double(hanCount) / Double(letterCount) >= 0.45))
        if uiChinese {
            return isChineseSource ? .zhModern : .zhHans
        }
        return (!isChineseSource && prefix == "en") ? .zhHans : .en
    }

    static func parseNumbered(_ raw: String, count: Int) -> [String?] {
        guard count > 0 else { return [] }
        let cleaned = BookCompanion.stripThinking(raw).visible.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [String?](repeating: nil, count: count) }
        var out = [String?](repeating: nil, count: count)
        var currentIndex: Int?
        var buffer: [String] = []
        func flush() {
            guard let idx = currentIndex, out.indices.contains(idx) else { return }
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { out[idx] = joined }
        }
        for line in cleaned.components(separatedBy: .newlines) {
            if let (num, rest) = matchBracketTag(line), (1 ... count).contains(num) {
                flush()
                currentIndex = num - 1
                buffer = rest.isEmpty ? [] : [rest]
            } else if currentIndex != nil {
                buffer.append(line)
            }
        }
        flush()
        if out.contains(where: { $0 != nil }) { return out }
        if count == 1 {
            let single = stripSinglePrefix(cleaned)
            return [single.isEmpty ? nil : single]
        }
        return out
    }

    private static func matchBracketTag(_ line: String) -> (Int, String)? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        let open: Character
        let close: Character
        if trimmed.first == "[" {
            open = "["; close = "]"
        } else if trimmed.first == "【" {
            open = "【"; close = "】"
        } else {
            return nil
        }
        guard trimmed.first == open else { return nil }
        let afterOpen = trimmed.dropFirst()
        let digits = afterOpen.prefix(while: \.isWholeNumber)
        guard !digits.isEmpty, let num = Int(digits) else { return nil }
        let afterDigits = afterOpen.dropFirst(digits.count)
        guard afterDigits.first == close else { return nil }
        let rest = afterDigits.dropFirst().drop(while: { $0 == " " || $0 == "\t" || $0 == ":" || $0 == "：" })
        return (num, String(rest))
    }

    private static func stripSinglePrefix(_ text: String) -> String {
        if let (_, rest) = matchBracketTag(text), !rest.isEmpty {
            return rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    static func cacheFile(dataDir: URL?, bookID: String, section: UInt32, target: Target, engineSuffix: String = "", cacheTagOverride: String? = nil) -> URL? {
        let tag = cacheTagOverride ?? target.cacheTag
        return dataDir?
            .appending(path: "translations", directoryHint: .isDirectory)
            .appending(path: bookID, directoryHint: .isDirectory)
            .appending(path: "s\(section)-\(tag)\(engineSuffix).json")
    }

    @concurrent static func loadCache(at url: URL?) async -> [String: String] {
        guard let url, let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return dict
    }

    @concurrent static func saveCache(_ dict: [String: String], to url: URL?) async {
        guard let url, !dict.isEmpty else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(dict) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func batches(of texts: [String], maxItems: Int = 10, maxChars: Int = 2600) -> [[String]] {
        var result: [[String]] = []
        var current: [String] = []
        var chars = 0
        for t in texts where !t.isEmpty {
            if !current.isEmpty && (current.count >= maxItems || chars + t.count > maxChars) {
                result.append(current)
                current = []
                chars = 0
            }
            current.append(t)
            chars += t.count
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// Reading translation display mode: original only, side-by-side bilingual, or translation only.
enum TranslateMode: String, CaseIterable, Sendable {
    case off
    case bilingual
    case only
}

extension ReaderModel {
    /// Read in a language other than Chinese: words can be looked up and translated.
    var isForeign: Bool {
        guard let language = detail?.summary.language.lowercased(), !language.isEmpty else { return false }
        return !["zh", "ja", "ko", "und"].contains { language.hasPrefix($0) }
    }

    func setUpForeign() {
        guard detail?.summary.format != .pdf else { return }
        if let language = detail?.summary.language, isForeign { translator.source = Locale.Language(identifier: language) }
        pager.translator = { [weak self] section, texts, onProgress in
            guard let self else { return ([], "zh-Hans") }
            return await self.translateParagraphs(section: section, texts: texts, onProgress: onProgress)
        }
        pager.onTranslateStart = { [weak self] section in
            guard let self else { return }
            let resolved = self.resolvedBilingualTarget()
            let preferred = TranslatePrefs.bilingualEngine
            let providers = MultiEngineTranslator.enabledProviders(core: self.core)
            let initialEngine: String = if resolved.isBaihua || preferred == "companion_ai" {
                String(localized: "书伴 AI")
            } else if let chosen = providers.first(where: { $0.id == preferred }) {
                chosen.name
            } else if let first = providers.first {
                first.name
            } else {
                String(localized: "书伴 AI")
            }
            self.translateProgress = TranslateProgress(
                section: section,
                targetLabel: resolved.activeLabel,
                engineName: initialEngine,
                completed: 0,
                total: 0,
                fallbackFrom: nil
            )
        }
        pager.onTranslateFinish = { [weak self] section in
            guard let self else { return }
            if self.translateProgress?.section == section {
                self.translateProgress = nil
            }
        }
        pager.onTranslateEmpty = { [weak self] section in
            guard let self else { return }
            if self.translateProgress?.section == section {
                self.translateProgress = nil
            }
            let msg = String(localized: "当前页暂无可翻译的正文")
            self.show(Library.Toast(icon: "exclamationmark.circle", title: msg, detail: ""))
        }
        pager.onTranslateFailed = { [weak self] in
            guard let self else { return }
            self.translateProgress = nil
            self.setTranslateShown(false)
            let fallback: String
            #if os(macOS)
            fallback = self.isForeign
                ? String(localized: "翻译失败，请检查网络连接或在「设置 · 工具」中切换翻译引擎")
                : String(localized: "请先在「设置 · 书伴」中配置模型，或在「译」菜单切换翻译引擎")
            #else
            fallback = self.isForeign
                ? String(localized: "翻译失败，请检查网络连接或在「我的 › 工具」中切换翻译引擎")
                : String(localized: "请先在「我的 › 书伴」中配置模型，或在「译」菜单切换翻译引擎")
            #endif
            let msg = self.translator.failure ?? fallback
            self.show(Library.Toast(icon: "exclamationmark.circle", title: msg, detail: ""))
        }
        // Restore per-book target translation language override (default `"auto"`).
        let savedTarget = (UserDefaults.standard.string(forKey: translateTargetLangKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        translateTargetLang = savedTarget.isEmpty ? "auto" : savedTarget
        // 译 left on last time comes back whenever a free provider or Companion AI is ready.
        let savedMode: TranslateMode? = UserDefaults.standard.string(forKey: translateModeKey)
            .flatMap(TranslateMode.init(rawValue:))
            .flatMap { $0 == .off ? nil : $0 }
        if let savedMode {
            let hasFreeProvider = !MultiEngineTranslator.enabledProviders(core: core).isEmpty
            let aiReady = CompanionConfig.current.isReady
            if hasFreeProvider || aiReady {
                setTranslateMode(savedMode)
            }
        }
        loadVocab()
        guard isForeign else { return }
        pager.lookup = true
        let core = core, bookID = bookID
        // 难词注释 is only for English: the list is English–Chinese.
        if detail?.summary.language.lowercased().hasPrefix("en") == true {
            pager.glosser = { section in
                guard ForeignPrefs.glosses else { return [] }
                let level = ForeignPrefs.level
                let vocabOnly = ForeignPrefs.glossVocabOnly
                return await Self.fetchGlosses(core: core, bookID: bookID, section: section, level: level, vocabOnly: vocabOnly)
            }
        }
        pager.refreshGlosses()
    }

    @concurrent nonisolated private static func fetchGlosses(
        core: YuyueCore,
        bookID: String,
        section: UInt32,
        level: UInt8,
        vocabOnly: Bool
    ) async -> [[String: String]] {
        let list = (try? core.glosses(bookId: bookID, section: section, level: level, vocabOnly: vocabOnly)) ?? []
        return list.map { ["form": $0.form, "gloss": $0.gloss] }
    }

    /// Resolved per-book bilingual translation target, shared by the reader toolbar menu,
    /// iOS More sheet, `translateParagraphs`, and Desktop Book-Lyrics cache warmup.
    struct ResolvedBilingualTarget: Equatable {
        let langCode: String
        let cacheTag: String
        let isBaihua: Bool
        let isExplicitOverride: Bool
        let defaultLabel: String
        let activeLabel: String
        let headerTitle: String
    }

    /// Resolves the secondary MT target language used when translating Chinese books with a machine-translation engine.
    func chineseMtTargetLang() -> String {
        let secondary = TranslateLanguageHelper.loadPrefs(core: core).secondaryTarget
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if secondary.isEmpty || secondary.lowercased().hasPrefix("zh") {
            return "en"
        }
        return secondary
    }

    func resolvedBilingualTarget(sampleTexts: [String] = []) -> ResolvedBilingualTarget {
        let langs = translateSupportedLanguages()
        let uiChinese = (Bundle.main.preferredLocalizations.first ?? "zh").hasPrefix("zh")
        let target = ParagraphTranslation.target(
            texts: sampleTexts,
            bookLanguage: detail?.summary.language,
            uiChinese: uiChinese
        )
        let preferred = TranslatePrefs.bilingualEngine
        let providers = MultiEngineTranslator.enabledProviders(core: core)
        let aiReady = CompanionConfig.current.isReady
        let chosenProvider = providers.first(where: { $0.id == preferred })

        // Smart default when `translateTargetLang == "auto"`
        let defaultUseChineseMt = target == .zhModern
            && preferred != "companion_ai"
            && (chosenProvider != nil || (!aiReady && !providers.isEmpty))
        let defaultIsBaihua = (target == .zhModern) && !defaultUseChineseMt
        let defaultLangCode = defaultUseChineseMt ? chineseMtTargetLang() : target.htmlLang
        let defaultCacheTag = defaultUseChineseMt ? "mt-\(defaultLangCode)" : target.cacheTag
        let defaultLabel: String = defaultIsBaihua
            ? String(localized: "现代白话文")
            : TranslateLanguageHelper.label(for: defaultLangCode, in: langs)

        let rawOverride = translateTargetLang.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookPrefix = isForeign ? String(localized: "外文书籍") : String(localized: "中文书籍")

        if rawOverride == "zh-baihua" {
            let baihuaLabel = String(localized: "现代白话文")
            return ResolvedBilingualTarget(
                langCode: "zh-Hans",
                cacheTag: "zh-baihua",
                isBaihua: true,
                isExplicitOverride: true,
                defaultLabel: defaultLabel,
                activeLabel: baihuaLabel,
                headerTitle: String(localized: "中文书籍 · 书伴 AI 白话译解")
            )
        }

        if !rawOverride.isEmpty && rawOverride != "auto" {
            let label = TranslateLanguageHelper.label(for: rawOverride, in: langs)
            let cacheTag = (!defaultIsBaihua && rawOverride == defaultLangCode)
                ? defaultCacheTag
                : "mt-\(rawOverride)"
            return ResolvedBilingualTarget(
                langCode: rawOverride,
                cacheTag: cacheTag,
                isBaihua: false,
                isExplicitOverride: true,
                defaultLabel: defaultLabel,
                activeLabel: label,
                headerTitle: isForeign
                    ? String(localized: "外文书籍 · 译为 \(label)")
                    : String(localized: "中文书籍 · 译为 \(label)")
            )
        }

        let header: String = if defaultIsBaihua {
            String(localized: "中文书籍 · 书伴 AI 白话译解")
        } else {
            "\(bookPrefix) · \(String(localized: "译为 \(defaultLabel)"))"
        }
        return ResolvedBilingualTarget(
            langCode: defaultLangCode,
            cacheTag: defaultCacheTag,
            isBaihua: defaultIsBaihua,
            isExplicitOverride: false,
            defaultLabel: defaultLabel,
            activeLabel: defaultLabel,
            headerTitle: header
        )
    }

    private func translateParagraphs(
        section: UInt32,
        texts: [String],
        onProgress: (([String?], String) -> Void)? = nil
    ) async -> (texts: [String?], lang: String) {
        guard !texts.isEmpty else { return ([], "zh-Hans") }
        let uiChinese = (Bundle.main.preferredLocalizations.first ?? "zh").hasPrefix("zh")
        let target = ParagraphTranslation.target(texts: texts, bookLanguage: detail?.summary.language, uiChinese: uiChinese)
        let preferred = TranslatePrefs.bilingualEngine
        let providers = MultiEngineTranslator.enabledProviders(core: core)
        let config = CompanionConfig.current
        let chosenProvider = providers.first(where: { $0.id == preferred })

        let resolved = resolvedBilingualTarget(sampleTexts: texts)
        let effectiveLang = resolved.langCode
        let effectiveCacheTag = resolved.cacheTag
        let aiSystemPrompt = ParagraphTranslation.systemPrompt(
            forLangCode: resolved.isBaihua ? "zh-baihua" : effectiveLang,
            label: resolved.activeLabel
        )

        let suffix = MultiEngineTranslator.cacheSuffix(for: preferred)
        let cacheURL = ParagraphTranslation.cacheFile(
            dataDir: library?.dataDir,
            bookID: bookID,
            section: section,
            target: target,
            engineSuffix: suffix,
            cacheTagOverride: effectiveCacheTag
        )
        var cache = await ParagraphTranslation.loadCache(at: cacheURL)
        func emitProgress() {
            let partial = texts.map { cache[$0.trimmingCharacters(in: .whitespacesAndNewlines)] }
            if partial.contains(where: { $0 != nil }) {
                onProgress?(partial, effectiveLang)
            }
        }
        if !cache.isEmpty {
            cachedSectionTranslations[section] = cache
            emitProgress()
        }
        var seenAll = Set<String>()
        let uniqueAll = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenAll.insert($0).inserted }
        let missing = uniqueAll.filter { cache[$0] == nil }

        if missing.isEmpty {
            translator.noteFailure(nil)
            if translateProgress?.section == section { translateProgress = nil }
            return (texts.map { cache[$0.trimmingCharacters(in: .whitespacesAndNewlines)] }, effectiveLang)
        }

        let totalUnique = uniqueAll.count
        var failedEngineName: String?
        func publishProgress(engineName: String, fallbackFrom: String?) {
            guard !Task.isCancelled, translateMode != .off else { return }
            let doneCount = uniqueAll.reduce(0) { $0 + (cache[$1] != nil ? 1 : 0) }
            translateProgress = TranslateProgress(
                section: section,
                targetLabel: resolved.activeLabel,
                engineName: engineName,
                completed: doneCount,
                total: totalUnique,
                fallbackFrom: fallbackFrom
            )
        }

        var lastError: String?
        let aiEngineLabel = String(localized: "书伴 AI")

        func runCompanionAI() async -> Bool {
            guard config.isReady else { return false }
            let fallback = failedEngineName
            publishProgress(engineName: aiEngineLabel, fallbackFrom: fallback)
            var wroteAny = false
            for batch in ParagraphTranslation.batches(of: missing) {
                if Task.isCancelled { break }
                let prompt = batch.enumerated().map { "[\($0.offset + 1)] \($0.element)" }.joined(separator: "\n\n")
                do {
                    let raw = try await Companion.answer(config, system: aiSystemPrompt, prompt: prompt, maxTokens: 2048, fast: true, source: .companion)
                    let parsed = ParagraphTranslation.parseNumbered(raw, count: batch.count)
                    var wrote = false
                    for (src, dst) in zip(batch, parsed) {
                        if let dst, !dst.isEmpty {
                            cache[src] = dst
                            wrote = true
                            wroteAny = true
                        }
                    }
                    if wrote {
                        cachedSectionTranslations[section] = cache
                        publishProgress(engineName: aiEngineLabel, fallbackFrom: nil)
                        emitProgress()
                        await ParagraphTranslation.saveCache(cache, to: cacheURL)
                    }
                } catch {
                    lastError = Companion.message(for: error)
                    break
                }
            }
            return wroteAny
        }

        func runProviders(_ list: [TranslateProviderConfig]) async -> Bool {
            for provider in list {
                if Task.isCancelled { return false }
                let fallback = failedEngineName
                publishProgress(engineName: provider.name, fallbackFrom: fallback)
                let (results, err) = await MultiEngineTranslator.translateBatch(
                    core: core,
                    provider: provider,
                    texts: missing,
                    targetLang: effectiveLang,
                    onBatch: { partial in
                        guard !Task.isCancelled else { return }
                        var batchWrote = false
                        for (src, dst) in zip(missing, partial) {
                            if let dst, !dst.isEmpty, cache[src] != dst {
                                cache[src] = dst
                                batchWrote = true
                            }
                        }
                        if batchWrote {
                            self.cachedSectionTranslations[section] = cache
                            publishProgress(engineName: provider.name, fallbackFrom: nil)
                            emitProgress()
                            let snap = cache
                            Task { await ParagraphTranslation.saveCache(snap, to: cacheURL) }
                        }
                    }
                )
                var wrote = false
                for (src, dst) in zip(missing, results) {
                    if let dst, !dst.isEmpty {
                        cache[src] = dst
                        wrote = true
                    }
                }
                if wrote {
                    cachedSectionTranslations[section] = cache
                    publishProgress(engineName: provider.name, fallbackFrom: nil)
                    await ParagraphTranslation.saveCache(cache, to: cacheURL)
                    return true
                }
                failedEngineName = provider.name
                if let err { lastError = "\(provider.name)：\(err)" }
            }
            return false
        }

        var succeeded = false
        if resolved.isBaihua {
            succeeded = await runCompanionAI()
            if !succeeded && !config.isReady {
                #if os(macOS)
                lastError = String(localized: "请先在「设置 · 书伴」中配置模型")
                #else
                lastError = String(localized: "请先在「我的 › 书伴」中配置模型")
                #endif
            }
        } else if preferred == "companion_ai" {
            succeeded = await runCompanionAI()
            if !succeeded && !config.isReady {
                #if os(macOS)
                lastError = String(localized: "请先在「设置 · 书伴」中配置模型")
                #else
                lastError = String(localized: "请先在「我的 › 书伴」中配置模型")
                #endif
            }
        } else if let chosen = chosenProvider {
            succeeded = await runProviders([chosen])
        } else {
            succeeded = await runProviders(providers)
            if !succeeded && config.isReady {
                succeeded = await runCompanionAI()
            }
            if !succeeded && providers.isEmpty && !config.isReady {
                #if os(macOS)
                lastError = String(localized: "请先在「设置 · 工具」中启用翻译引擎，或配置书伴模型")
                #else
                lastError = String(localized: "请先在「我的 › 工具」中启用翻译引擎，或配置书伴模型")
                #endif
            }
        }

        let mapped = texts.map { cache[$0.trimmingCharacters(in: .whitespacesAndNewlines)] }
        if mapped.contains(where: { $0 != nil }) {
            translator.noteFailure(nil)
            return (mapped, effectiveLang)
        }
        translator.noteFailure(lastError ?? translator.failure)
        return ([String?](repeating: nil, count: texts.count), effectiveLang)
    }

    private var translateModeKey: String { "translateMode.\(bookID)" }
    private var translateTargetLangKey: String { "translateTargetLang.\(bookID)" }

    /// 生词本 words still being learned, for the dotted line.
    func loadVocab() {
        let words = (try? core.words()) ?? []
        let shouldMark = ForeignPrefs.marks && (isForeign || translateMode != .off)
        pager.setVocab(shouldMark ? words.filter { !$0.known }.map(\.word) : [])
        if isForeign { pager.refreshGlosses() }
        let here = words.filter { $0.book == bookID }.sorted { ($0.section, $0.sentence) < ($1.section, $1.sentence) }
        if here != bookWords { bookWords = here }
    }

    /// 译: switches between 原文 (.off), 译文对照 (.bilingual), and 仅译文 (.only).
    func setTranslateMode(_ mode: TranslateMode) {
        if mode != .off, !isForeign, !CompanionConfig.current.isReady, MultiEngineTranslator.enabledProviders(core: core).isEmpty {
            #if os(macOS)
            let msg = String(localized: "请先在「设置 · 工具」中启用翻译引擎，或配置书伴模型")
            #else
            let msg = String(localized: "请先在「我的 › 工具」中启用翻译引擎，或配置书伴模型")
            #endif
            show(Library.Toast(icon: "exclamationmark.circle", title: msg, detail: ""))
            return
        }
        if mode == .off { translateProgress = nil }
        translateMode = mode
        if mode != .off { lastActiveTranslateMode = mode }
        if mode == .off, lookup?.isTranslation == true { closeLookup() }
        UserDefaults.standard.set(mode.rawValue, forKey: translateModeKey)
        pager.setTranslating(mode != .off, only: mode == .only)
        loadVocab()
    }

    /// 切换整页双语翻译引擎后立即刷新当前章节译文；若当前在原文态则自动开启译文。
    func selectBilingualEngine(_ engineID: String) {
        TranslatePrefs.bilingualEngine = engineID
        translateProgress = nil
        cachedSectionTranslations.removeAll()
        warmedTranslationSections.removeAll()
        if lookup?.isTranslation == true { closeLookup() }
        pager.clearTranslations()
        if translateMode == .off {
            setTranslateMode(lastActiveTranslateMode == .off ? .bilingual : lastActiveTranslateMode)
            return
        }
        pager.setTranslating(false, only: false)
        pager.setTranslating(true, only: translateMode == .only)
    }

    /// 切换本书的目标翻译语言（`"auto"` / `"zh-baihua"` / ISO 语言码）并立即刷新当前章节译文；若当前在原文态则自动开启译文。
    func selectTranslateTargetLang(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.isEmpty ? "auto" : trimmed
        translateTargetLang = normalized
        UserDefaults.standard.set(normalized, forKey: translateTargetLangKey)
        translateProgress = nil
        cachedSectionTranslations.removeAll()
        warmedTranslationSections.removeAll()
        if lookup?.isTranslation == true { closeLookup() }
        pager.clearTranslations()
        if translateMode == .off {
            setTranslateMode(lastActiveTranslateMode == .off ? .bilingual : lastActiveTranslateMode)
            return
        }
        pager.setTranslating(false, only: false)
        pager.setTranslating(true, only: translateMode == .only)
    }

    /// 译 in the tools: toggles between 原文 and the last active translation mode.
    func setTranslateShown(_ on: Bool) {
        setTranslateMode(on ? (lastActiveTranslateMode == .off ? .bilingual : lastActiveTranslateMode) : .off)
    }

    // MARK: 点词

    /// Says the word and opens its card.
    func look(up word: ReaderMessage.Word, quiet: Bool = false) {
        guard let section = pager.current?.section else { return }
        dismissCards()
        sentenceTranslation = nil
        // The dictionaries the reader imported first, then the system's.
        let entry = (try? core.lookUp(word: word.text)) ?? nil
        let definition = entry.map { WordDefinition(headword: $0.headword, phonetic: nil, partOfSpeech: nil, meaning: $0.summary) }
            ?? SystemDictionary.define(word.text)
        var l = WordLookup(word: word.text, section: section, start: word.start, end: word.end, context: word.sentence,
                           rect: CGRect(x: word.rect.x, y: word.rect.y, width: word.rect.width, height: word.rect.height),
                           definition: definition)
        l.dictionary = entry?.dictionary
        l.html = entry?.html
        l.lang = word.lang
        #if os(iOS)
        if let short = pager.displayedGloss(for: word.text, section: section) {
            l.readingGloss = ReadingGlosses.expanded(word.text, short: short)
        }
        #endif
        let words = (try? core.words()) ?? []
        l.kept = words.contains { $0.word.lowercased() == l.headword.lowercased() && !$0.known }
        fullDefinitionShown = l.html != nil && ForeignPrefs.expandsDefinition
        lookup = l
        pager.setLooking(section: section, start: word.start, end: word.end)
        if !quiet, ForeignPrefs.speaks { say(word.text, language: word.lang) }
        if definition == nil {
            let lookupID = l.id
            let trimmedLang = word.lang?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceLang = trimmedLang.flatMap { $0.isEmpty ? nil : Locale.Language(identifier: $0) }
            Task {
                let effectiveSource = sourceLang ?? translator.source
                guard await Translator.pairStatus(from: effectiveSource, to: Translator.target) == .installed else { return }
                let gloss = await translator.translate([word.text], source: effectiveSource, target: Translator.target).first ?? nil
                if lookup?.id == lookupID { lookup?.gloss = gloss }
            }
        }
    }

    /// Looks up a selected word or short phrase in the dictionary card.
    func lookUp(selection: TextSelection) {
        guard let query = WordLookup.query(fromSelection: selection.text) else { return }
        let sentences = (try? core.sentences(bookId: bookID, section: selection.section)) ?? []
        let context = (selection.start.s >= 0 && selection.start.s < sentences.count)
            ? sentences[selection.start.s].trimmingCharacters(in: .whitespacesAndNewlines)
            : query
        let word = ReaderMessage.Word(
            text: query,
            start: selection.start,
            end: selection.end,
            sentence: context.isEmpty ? query : context,
            rect: ReaderMessage.Rect(
                x: Double(selection.rect.minX),
                y: Double(selection.rect.minY),
                width: Double(selection.rect.width),
                height: Double(selection.rect.height)
            ),
            lang: nil
        )
        look(up: word)
    }

    /// Looks up a highlight's text (or its tapped word when available) in the dictionary card.
    func lookUp(mark: Mark, anchorRect: CGRect) {
        guard let query = WordLookup.query(fromSelection: mark.text) else { return }
        let s = Int(mark.start.sentence)
        let sentences = (try? core.sentences(bookId: bookID, section: mark.section)) ?? []
        let context = (s >= 0 && s < sentences.count)
            ? sentences[s].trimmingCharacters(in: .whitespacesAndNewlines)
            : query
        let word = ReaderMessage.Word(
            text: query,
            start: ReaderMessage.Point(s: s, o: Int(mark.start.offset)),
            end: ReaderMessage.Point(s: Int(mark.end.sentence), o: Int(mark.end.offset)),
            sentence: context.isEmpty ? query : context,
            rect: ReaderMessage.Rect(
                x: Double(anchorRect.minX),
                y: Double(anchorRect.minY),
                width: Double(anchorRect.width),
                height: Double(anchorRect.height)
            ),
            lang: nil
        )
        look(up: word)
    }

    func loadWordCount(for card: WordLookup) async {
        let count = await Self.wordCount(core, book: bookID, word: card.headword)
        guard !Task.isCancelled, lookup?.id == card.id else { return }
        lookup?.count = count
    }

    @concurrent nonisolated private static func wordCount(_ core: YuyueCore, book: String, word: String) async -> Int? {
        guard !Task.isCancelled else { return nil }
        return (try? core.bookWordCount(book: book, word: word)).map(Int.init)
    }

    func closeLookup() {
        guard lookup != nil else { return }
        lookup = nil
        pager.clearLooking()
    }

    /// The word, read in the word's language (from `<yy-tr lang>` when translated) or the book's foreign language.
    func say(_ text: String, language: String? = nil) {
        let trimmed = language?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetLang: String? = (trimmed?.isEmpty == false) ? trimmed : (isForeign ? detail?.summary.language : "en")
        ForeignWordVoice.speak(text, language: targetLang, onError: { [weak self] msg in
            self?.show(Library.Toast(icon: "exclamationmark.circle", title: msg, detail: ""))
        })
    }

    /// 加入生词本, or out of it again.
    func keep(_ on: Bool) {
        guard var l = lookup else { return }
        do {
            if on {
                let meaning = l.definition?.line ?? l.gloss
                _ = try core.addWord(word: l.headword, phonetic: l.definition?.phonetic, meaning: meaning, book: bookID,
                                     section: l.section, sentence: UInt32(max(0, l.start.s)), context: l.context)
                show(Library.Toast(icon: "character.book.closed", title: String(localized: "已加入生词本"), detail: l.headword))
            } else {
                try core.deleteWord(word: l.headword)
            }
            l.kept = on
            lookup = l
            NotificationCenter.default.post(name: .vocabChanged, object: nil)
        } catch {
            failure = Library.message(for: error)
        }
    }

    // MARK: 双击一句

    func pager(_ pager: ReaderPager, doubleTapped m: ReaderMessage) {
        guard isForeign, let s = m.sentence, let section = pager.current?.section else { return }
        dismissCards()
        closeLookup()
        let sentences = (try? core.sentences(bookId: bookID, section: section)) ?? []
        guard sentences.indices.contains(s) else { return }
        let text = sentences[s].trimmingCharacters(in: .whitespacesAndNewlines)
        sentenceTranslation = SentenceTranslation(section: section, sentence: s, text: text, at: CGPoint(x: m.x ?? 0, y: m.y ?? 0))
        Task {
            var out: String?
            var engineName: String?
            var errMsg: String?
            let uiChinese = (Bundle.main.preferredLocalizations.first ?? "zh").hasPrefix("zh")
            let targetLang = TranslateLanguageHelper.resolveTarget(
                core: core,
                text: text,
                bookLang: detail?.summary.language
            )
            // 1. Enabled providers in exact user-sorted order.
            for provider in MultiEngineTranslator.enabledProviders(core: core) {
                let creds = TranslatePrefs.credentials(for: provider.id)
                let res = await TranslateHttpClient.shared.execute(
                    provider: provider,
                    credentials: creds,
                    texts: [text],
                    sourceLang: "auto",
                    targetLang: targetLang,
                    core: core
                )
                if res.ok, let tr = res.translations.first, !tr.isEmpty {
                    out = tr
                    engineName = "\(provider.name) · \(res.latencyMs) ms"
                    break
                } else if errMsg == nil {
                    errMsg = res.errorMessage
                }
            }
            // 2. Fallback to Companion AI if configured and not turned off.
            let cfg = CompanionConfig.current
            if out == nil, TranslatePrefs.aiMode != .off, cfg.isReady {
                let target = ParagraphTranslation.target(texts: [text], bookLanguage: detail?.summary.language, uiChinese: uiChinese)
                do {
                    let raw = try await Companion.answer(cfg, system: target.sentencePrompt, prompt: text, maxTokens: 512, fast: true, source: .companion)
                    let cleaned = BookCompanion.stripThinking(raw).visible.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        out = cleaned
                        engineName = cfg.provider.title
                    }
                } catch {
                    errMsg = Companion.message(for: error)
                }
            }
            guard sentenceTranslation?.sentence == s, sentenceTranslation?.section == section else { return }
            if let out {
                sentenceTranslation?.translated = out
                sentenceTranslation?.engineName = engineName
            } else {
                sentenceTranslation?.failed = errMsg ?? String(localized: "翻译失败")
            }
        }
    }
}

extension Notification.Name {
    /// A word was put in or taken out of the 生词本.
    static let vocabChanged = Notification.Name("yuyue.vocabChanged")
}
