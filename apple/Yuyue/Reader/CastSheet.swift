import SwiftUI
import UniformTypeIdentifiers
import YuyueCore
#if os(macOS)
import AppKit
#endif

// MARK: - Shared Voice Capability & Helpers

enum CastActingCapability: Equatable {
    case free
    case enumMood
    case plain
}

enum CastVoiceHelper {
    static let moodChoices: [(CastMood, String)] = [
        (.neutral, String(localized: "自然")),
        (.calm, String(localized: "平静")),
        (.warm, String(localized: "温和")),
        (.happy, String(localized: "开心")),
        (.angry, String(localized: "生气")),
        (.sad, String(localized: "难过")),
        (.tense, String(localized: "紧张")),
        (.soft, String(localized: "轻柔")),
        (.whisper, String(localized: "低声")),
    ]

    static func moodLabel(_ mood: CastMood) -> String {
        moodChoices.first(where: { $0.0 == mood })?.1 ?? String(localized: "自然")
    }

    static func capability(for voice: (any Voice)?) -> CastActingCapability {
        guard let voice else { return .plain }
        #if DEBUG
        if let demo = voice as? DemoPreviewVoice { return demo.actingCapability }
        #endif
        if let cloud = voice as? CloudVoice {
            switch cloud.provider {
            case .xiaomi, .moss, .gemini, .fish, .elevenlabs, .volcengine, .openai, .dashscope, .siliconflow:
                return .free
            case .azure, .minimax:
                return .enumMood
            default:
                return .plain
            }
        }
        return .plain
    }

    static func capabilityBadge(for voice: (any Voice)?) -> String {
        switch capability(for: voice) {
        case .free: String(localized: "带情绪")
        case .enumMood: String(localized: "情绪档位")
        case .plain: String(localized: "平调")
        }
    }

    static func subtitle(for voice: any Voice) -> String {
        var parts: [String] = []
        if let q = voice.qualityName, !q.isEmpty { parts.append(q) }
        parts.append(voice.isOffline ? String(localized: "本地离线") : String(localized: "云端"))
        switch capability(for: voice) {
        case .free: parts.append(String(localized: "支持语气提示"))
        case .enumMood: parts.append(String(localized: "固定情绪档位"))
        case .plain: break
        }
        return parts.joined(separator: " · ")
    }

    static func resolvedVoice(
        for charID: String,
        bookID: String,
        language: String,
        config: CastConfig,
        characters: [CastCharacter],
        player: Player?
    ) -> (any Voice)? {
        if charID == "nar" {
            if let ov = config.narratorVoice, !ov.isEmpty {
                #if DEBUG
                if let demo = DemoPreviewVoice.find(ov, language: language, bookID: bookID) { return demo }
                #endif
                if let v = Voices.find(ov, bookID: bookID) { return v }
            }
            return player?.currentVoice(for: language) ?? Voices.all(for: language, bookID: bookID).first
        }
        if let ch = characters.first(where: { $0.id == charID }),
           let ov = ch.voiceOverride, !ov.isEmpty {
            #if DEBUG
            if let demo = DemoPreviewVoice.find(ov, language: language, bookID: bookID) { return demo }
            #endif
            if let v = Voices.find(ov, bookID: bookID) { return v }
        }
        if let dlg = config.dialogueVoice, let v = Voices.find(dlg, bookID: bookID) { return v }
        return player?.currentVoice(for: language) ?? Voices.all(for: language, bookID: bookID).first
    }

    static func shortVoiceName(_ voice: (any Voice)?) -> String {
        guard let voice else { return String(localized: "默认声音") }
        let raw = voice.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.count > 7, let sep = raw.range(of: " · ") {
            let head = String(raw[..<sep.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty { return head }
        }
        return raw.isEmpty ? String(localized: "默认声音") : raw
    }

    private static func extractQuotedSpeech(sents: [String], bubble b: BubbleLine) -> String {
        let firstIdx = Int(b.first)
        let lastIdx = min(sents.count - 1, max(firstIdx, Int(b.last)))
        guard firstIdx >= 0, firstIdx < sents.count else { return "" }
        let raw: String
        if firstIdx == lastIdx {
            let s = sents[firstIdx]
            let u16 = s.utf16
            let lo = min(Int(b.start), u16.count)
            let hi = min(max(lo, Int(b.end)), u16.count)
            if hi > lo,
               let startIdx = u16.index(u16.startIndex, offsetBy: lo, limitedBy: u16.endIndex),
               let endIdx = u16.index(u16.startIndex, offsetBy: hi, limitedBy: u16.endIndex),
               let sStart = String.Index(startIdx, within: s),
               let sEnd = String.Index(endIdx, within: s) {
                raw = String(s[sStart ..< sEnd])
            } else {
                raw = s
            }
        } else {
            let head = sents[firstIdx]
            let hu16 = head.utf16
            let hStart = hu16.index(hu16.startIndex, offsetBy: min(Int(b.start), hu16.count), limitedBy: hu16.endIndex) ?? hu16.startIndex
            let hStr = String.Index(hStart, within: head).map { String(head[$0...]) } ?? head
            let mid = (firstIdx + 1 < lastIdx) ? sents[(firstIdx + 1) ..< lastIdx].joined() : ""
            let tail = sents[lastIdx]
            let tu16 = tail.utf16
            let tEnd = tu16.index(tu16.startIndex, offsetBy: min(Int(b.end), tu16.count), limitedBy: tu16.endIndex) ?? tu16.endIndex
            let tStr = String.Index(tEnd, within: tail).map { String(tail[..<$0]) } ?? tail
            raw = hStr + mid + tStr
        }
        let quotes = CharacterSet(charactersIn: "“”\"‘’'「」『』").union(.whitespacesAndNewlines)
        let inner = raw.trimmingCharacters(in: quotes)
        guard !inner.isEmpty else { return "" }
        return "「\(inner)」"
    }

    static func sampleQuotes(core: YuyueCore, bookID: String, section: UInt32, charID: String) -> [(text: String, direction: String, mood: CastMood)] {
        let sents = (try? core.sentences(bookId: bookID, section: section)) ?? []
        if charID == "nar" {
            let line = sents.first(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8 })
                ?? String(localized: "细看形容，与众各别。")
            return [(line, String(localized: "旁白示例句"), .neutral)]
        }
        let bubbles = (try? core.sectionBubbles(bookId: bookID, section: section)) ?? []
        let matches = bubbles.filter { $0.roleId == charID }
        var out: [(String, String, CastMood)] = []
        for b in matches {
            let quoted = extractQuotedSpeech(sents: sents, bubble: b)
            if !quoted.isEmpty {
                out.append((quoted, b.direction, b.mood))
            }
        }
        if out.isEmpty {
            let fallback = sents.first(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8 })
                ?? String(localized: "「你好，这一段由我来读。」")
            out.append((fallback, String(localized: "示例句"), .neutral))
        }
        return out
    }
}

// MARK: - 03 Anchored Frosted Popover (Speaker + Delivery / Tone)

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
    @State private var card = CGSize(width: 312, height: 146)
    @State private var shown = false

    func body(content: Content) -> some View {
        let margin: CGFloat = 10
        let rawX = point.x - card.width * 0.25
        let belowY = point.y + 10
        let above = belowY + card.height > size.height - margin
        let rawY = above ? point.y - card.height - 10 : belowY
        let maxX = size.width - card.width - margin
        let maxY = size.height - card.height - margin
        let x = maxX >= margin ? min(max(rawX, margin), maxX) : max(0, (size.width - card.width) / 2)
        let y = maxY >= margin ? min(max(rawY, margin), maxY) : max(0, (size.height - card.height) / 2)
        let origin = UnitPoint(x: 0.25, y: above ? 1 : 0)
        return content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { card = $0 }
            .scaleEffect(shown || YYMotion.reduce ? 1 : 0.95, anchor: origin)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(YYMotion.popover) { shown = true } }
            .offset(x: x, y: y)
    }
}

struct SpeakerCard: View {
    let pick: SpeakerPick
    let voiceCapability: CastActingCapability
    let voiceName: String
    let choose: (CastLinePick) -> Void
    var onDelivery: ((UtteranceKind, CastMood, String) -> Void)? = nil
    var onPreview: (() -> Void)? = nil
    var onOpenCast: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    let others: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var tab: Tab = .who
    @State private var searchOpen = false
    @State private var searchQuery = ""
    @State private var direction: String = ""
    @State private var mood: CastMood = .neutral
    @State private var kind: UtteranceKind = .dialogue

    private enum Tab: String, Hashable {
        case who
        case tone
    }

    private var isNarrator: Bool { pick.line.who == nil }
    private var canEditTone: Bool { !isNarrator && onDelivery != nil }

    private var quickActors: [CastCharacter] {
        var top = Array(pick.characters.sorted { $0.linesHere > $1.linesHere }.prefix(3))
        if let rid = pick.line.roleId,
           !top.contains(where: { $0.id == rid }),
           let cur = pick.characters.first(where: { $0.id == rid }) {
            top = [cur] + top.prefix(2)
        }
        return top
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if searchOpen {
                inlineSearchBody
            } else {
                headerRow
                if tab == .tone && canEditTone {
                    toneEditorBody
                } else {
                    quickActorStrip
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        #if os(macOS)
        .frame(width: 376)
        #else
        .frame(width: YYUI.s(316))
        #endif
        .yyFloatCard(.rect(cornerRadius: 16, style: .continuous), shadow: scheme == .dark ? YYShadow.floatDark : YYShadow.floatLight)
        .onAppear {
            direction = pick.line.direction
            mood = pick.line.mood
            kind = pick.line.utteranceKind
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            if canEditTone {
                YYSegments(
                    items: [
                        (Tab.who, String(localized: "说话人")),
                        (Tab.tone, voiceCapability == .enumMood ? String(localized: "情绪") : String(localized: "语气")),
                    ],
                    selection: $tab,
                    small: true
                )
                .frame(width: 124)
            } else {
                HStack(spacing: 5) {
                    Text(String(localized: "说话人"))
                        .font(YYUI.font(13, .semibold))
                        .foregroundStyle(YYColor.t1)
                    Text(isNarrator ? String(localized: "旁白") : "\(voiceName) · \(String(localized: "平调"))")
                        .font(YYUI.font(11))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if !isNarrator, let onPreview {
                Button(action: onPreview) {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.system(size: 9))
                        Text(String(localized: "试听")).font(YYUI.font(12, .medium))
                    }
                    .foregroundStyle(YYColor.t2)
                    .padding(.horizontal, 6)
                    .frame(height: 26)
                    .contentShape(.rect)
                }
                .buttonStyle(YYPressStyle(scale: 0.95))
            }
            if let onOpenCast {
                Button(action: onOpenCast) {
                    Image(systemName: "person.2")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 26, height: 26)
                        .contentShape(.rect)
                }
                .buttonStyle(YYPressStyle(scale: 0.94))
                .help(String(localized: "演员表"))
                .accessibilityLabel(Text(String(localized: "演员表")))
            }
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 24, height: 24)
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(YYPressStyle(scale: 0.93))
                .accessibilityLabel(Text(String(localized: "关闭")))
            }
        }
    }

    private var quickActorStrip: some View {
        HStack(spacing: 4) {
            ForEach(quickActors, id: \.id) { ch in
                let isSelected = pick.line.roleId == ch.id
                Button {
                    choose(.character(id: ch.id))
                } label: {
                    VStack(spacing: 4) {
                        CastAvatarCircle(avatar: ch.avatar, hex: ch.color, size: 32, active: isSelected)
                        Text(ch.name)
                            .font(YYUI.font(10.5, isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? YYColor.t1 : YYColor.t2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(YYPressStyle(scale: 0.94))
            }

            // 众人
            let isGroup = pick.line.who != nil && pick.line.roleId == nil
            Button {
                choose(.group)
            } label: {
                VStack(spacing: 4) {
                    CastGhostAvatar(glyph: String(localized: "众"), size: 32, active: isGroup)
                    Text(String(localized: "众人"))
                        .font(YYUI.font(10.5, isGroup ? .semibold : .regular))
                        .foregroundStyle(isGroup ? YYColor.t1 : YYColor.t2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(YYPressStyle(scale: 0.94))

            // 旁白
            Button {
                choose(.notSpeech)
            } label: {
                VStack(spacing: 4) {
                    CastGhostAvatar(glyph: String(localized: "旁"), size: 32, active: isNarrator)
                    Text(String(localized: "旁白"))
                        .font(YYUI.font(10.5, isNarrator ? .semibold : .regular))
                        .foregroundStyle(isNarrator ? YYColor.t1 : YYColor.t2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(YYPressStyle(scale: 0.94))

            // 更多 / 搜索新建
            Button {
                withAnimation(YYMotion.quick) { searchOpen = true }
            } label: {
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .strokeBorder(YYColor.line, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            .frame(width: 32, height: 32)
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                    }
                    Text(String(localized: "更多"))
                        .font(YYUI.font(10.5))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(YYPressStyle(scale: 0.94))
        }
        .padding(.top, 2)
    }

    private var toneEditorBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            if voiceCapability == .enumMood {
                FlowChips(items: CastVoiceHelper.moodChoices, selected: mood) { picked in
                    mood = picked
                    commitDelivery()
                }
            } else {
                HStack(spacing: 6) {
                    TextField(String(localized: "描述这句的语气与神态（14 字内）"), text: $direction)
                        .textFieldStyle(.plain)
                        .font(YYUI.serif(13.5, .regular))
                        .foregroundStyle(YYColor.t1)
                        .onChange(of: direction) { _, next in
                            if next.count > 14 { direction = String(next.prefix(14)) }
                        }
                        .onSubmit { commitDelivery() }
                    Text("\(direction.count)/14")
                        .font(YYUI.font(10.5).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.bottom, 6)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(YYColor.line).frame(height: 0.8)
                }
            }

            HStack(spacing: 8) {
                YYSegments(
                    items: [
                        (UtteranceKind.dialogue, String(localized: "开口说")),
                        (UtteranceKind.innerThought, String(localized: "心里想")),
                    ],
                    selection: Binding(
                        get: { kind == .innerThought ? .innerThought : .dialogue },
                        set: { next in
                            kind = next
                            commitDelivery()
                        }
                    ),
                    small: true
                )
                .frame(width: 128)
                Spacer()
                if voiceCapability != .enumMood {
                    if !direction.isEmpty {
                        Button(String(localized: "恢复自然")) {
                            direction = ""
                            commitDelivery()
                        }
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                        .buttonStyle(.plain)
                    }
                    Button(String(localized: "应用")) {
                        commitDelivery()
                    }
                    .font(YYUI.font(11.5, .semibold))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(YYColor.card, in: .capsule)
                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                    .buttonStyle(YYPressStyle(scale: 0.95))
                } else {
                    Text(String(localized: "固定情绪"))
                        .font(YYUI.font(11))
                        .foregroundStyle(YYColor.t3)
                }
            }

            if voiceCapability == .plain {
                HStack(spacing: 6) {
                    Text(String(localized: "当前「\(voiceName)」为平调，语气提示将在声剧或换用带情绪声音后生效"))
                        .font(YYUI.font(10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(2)
                    if let onOpenCast {
                        Spacer(minLength: 4)
                        Button(String(localized: "换声音"), action: onOpenCast)
                            .font(YYUI.font(10.5, .medium))
                            .foregroundStyle(YYColor.t2)
                            .buttonStyle(.plain)
                    }
                }
                .padding(.top, 1)
            }
        }
    }

    private func commitDelivery() {
        onDelivery?(kind, mood, direction)
    }

    private var inlineSearchBody: some View {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = q.isEmpty
            ? pick.characters
            : pick.characters.filter {
                $0.name.localizedCaseInsensitiveContains(q)
                    || $0.aliases.contains(where: { $0.localizedCaseInsensitiveContains(q) })
            }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    withAnimation(YYMotion.quick) { searchOpen = false }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text(String(localized: "返回说话人")).font(YYUI.font(12.5, .semibold))
                    }
                    .foregroundStyle(YYColor.t1)
                }
                .buttonStyle(.plain)
                Spacer()
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 24, height: 24)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(YYColor.t3)
                TextField(String(localized: "搜索角色名，或直接输入新名字"), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(YYUI.font(12.5))
                    .foregroundStyle(YYColor.t1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(filtered, id: \.id) { ch in
                        Button {
                            choose(.character(id: ch.id))
                        } label: {
                            HStack(spacing: 9) {
                                CastAvatarCircle(avatar: ch.avatar, hex: ch.color, size: 24, active: false)
                                Text(ch.name)
                                    .font(YYUI.font(13))
                                    .foregroundStyle(YYColor.t1)
                                if ch.linesHere > 0 {
                                    Text(String(localized: "\(ch.linesHere) 句"))
                                        .font(YYUI.font(11).monospacedDigit())
                                        .foregroundStyle(YYColor.t3)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    if !q.isEmpty && !pick.characters.contains(where: { $0.name == q }) {
                        Button {
                            choose(.newCharacter(name: q, gender: .unknown))
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 15))
                                    .foregroundStyle(YYColor.t2)
                                Text(String(localized: "新建「\(q)」"))
                                    .font(YYUI.font(13, .medium))
                                    .foregroundStyle(YYColor.t1)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 168)
            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }
}

private struct FlowChips: View {
    let items: [(CastMood, String)]
    let selected: CastMood
    let onSelect: (CastMood) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 6)], spacing: 6) {
            ForEach(items, id: \.0) { mood, label in
                let on = mood == selected
                Button { onSelect(mood) } label: {
                    Text(label)
                        .font(YYUI.font(11.5, on ? .semibold : .regular))
                        .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(on ? YYColor.card : YYColor.bg, in: .capsule)
                        .overlay(Capsule().strokeBorder(on ? YYColor.t1.opacity(0.24) : YYColor.line, lineWidth: 0.5))
                }
                .buttonStyle(YYPressStyle(scale: 0.95))
            }
        }
    }
}

// MARK: - Legacy Others Sheet Compatibility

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
                                CastAvatarCircle(avatar: ch.avatar, hex: ch.color, size: 26, active: false)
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

// MARK: - 04 Cast Studio Sheet (演员表 + 角色详情 · macOS Split & iOS Push)

struct CastStudioSheet: View {
    let core: YuyueCore
    let dataDir: URL
    let bookID: String
    let bookTitle: String
    let section: UInt32
    let chapterTitle: String
    let language: String
    let player: Player?
    var returnLabel: String? = nil
    var initialCharID: String? = nil
    var onChanged: (() -> Void)? = nil
    let onClose: () -> Void

    @State private var config = CastConfig(
        enabled: false,
        mode: .off,
        troupePreset: "cloud_director",
        narratorVoice: nil,
        dialogueVoice: nil,
        skipSpeechTags: false
    )
    @State private var characters: [CastCharacter] = []
    @State private var selectedCharID: String = "nar"
    @State private var pushedDetailOnPhone = false
    @State private var sampleIndex = 0
    @State private var moreSettingsOpen = false
    @State private var personaDraft = ""
    @State private var previewingKey: String? = nil
    @State private var importPickerShown = false
    @State private var cloneTargetName: String? = nil
    @State private var mergePickerShown = false
    @State private var statusMessage: String? = nil
    #if os(iOS)
    @State private var exportShareURLs: [URL]? = nil
    #endif

    private var activeCharacters: [CastCharacter] {
        characters.filter { $0.linesHere > 0 }.sorted { $0.linesHere > $1.linesHere }
    }

    private var otherCharacters: [CastCharacter] {
        characters.filter { $0.linesHere == 0 }.sorted { $0.linesSoFar > $1.linesSoFar }
    }

    private var availableVoices: [any Voice] {
        var list = Voices.all(for: language, bookID: bookID)
        #if DEBUG
        if TheatreWorker.isDemoMode {
            let demos = DemoPreviewVoice.all(language: language, bookID: bookID)
            list = demos + list
        }
        #endif
        return list
    }

    private var actingVoices: [any Voice] {
        availableVoices.filter { CastVoiceHelper.capability(for: $0) != .plain }
    }

    private var plainVoices: [any Voice] {
        availableVoices.filter { CastVoiceHelper.capability(for: $0) == .plain }
    }

    private var sheetTitle: String {
        config.mode == .off ? String(localized: "朗读声音") : String(localized: "演员表")
    }

    private var shortChapterLabel: String {
        let t = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = t.split(whereSeparator: { $0 == " " || $0 == "·" || $0 == "　" }).first, !first.isEmpty {
            return String(first)
        }
        return t
    }

    var body: some View {
        Group {
            #if os(macOS)
            macSplitLayout
                .frame(width: 764, height: 524)
                .background(YYColor.card)
            #else
            phoneNavigationLayout
                .background(YYColor.card)
            #endif
        }
        .onAppear {
            reload()
            if config.mode == .troupe {
                CastScriptWorker.shared.ensureAttributed(core: core, bookID: bookID, section: section, prefetchNext: true, userInitiated: true)
            }
        }
        .onDisappear { Voices.stopPreview() }
        .onReceive(NotificationCenter.default.publisher(for: CastScriptWorker.updated)) { _ in reload() }
        .yyFilePicker(
            isPresented: $importPickerShown,
            contentTypes: [.json, .plainText],
            allowsMultipleSelection: false,
            onPick: { urls in
                guard let url = urls.first else { return }
                importScript(from: url)
            }
        )
        .sheet(isPresented: Binding(get: { cloneTargetName != nil }, set: { if !$0 { cloneTargetName = nil } })) {
            if let name = cloneTargetName {
                CloneVoiceView(
                    core: core,
                    dataDir: dataDir,
                    language: language,
                    initialName: name,
                    bookTitle: bookTitle,
                    onSaved: { card in
                        applyVoice(card.id, for: selectedCharID)
                        cloneTargetName = nil
                        showStatus(String(localized: "已克隆并绑定音色"))
                    },
                    onClose: { cloneTargetName = nil }
                )
            }
        }
        .confirmationDialog(
            String(localized: "并入其他角色"),
            isPresented: $mergePickerShown,
            titleVisibility: .visible
        ) {
            ForEach(characters.filter { $0.id != selectedCharID }, id: \.id) { target in
                Button(target.name) {
                    try? core.castEditCharacter(bookId: bookID, op: .merge(sourceId: selectedCharID, targetId: target.id))
                    selectedCharID = target.id
                    reload()
                    notifyChanged()
                    showStatus(String(localized: "已并入「\(target.name)」"))
                }
            }
            Button(String(localized: "取消"), role: .cancel) {}
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { exportShareURLs != nil }, set: { if !$0 { exportShareURLs = nil } })) {
            if let urls = exportShareURLs {
                ActivitySheet(items: urls)
            }
        }
        #endif
    }

    #if os(macOS)
    private var macSplitLayout: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                ScrollView(.vertical, showsIndicators: false) {
                    castListColumn(isMac: true)
                        .padding(.horizontal, 18)
                        .padding(.top, returnLabel != nil ? 42 : 18)
                        .padding(.bottom, 28)
                        .yyHideMacScrollbars()
                }
                .scrollIndicators(.hidden)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.93),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                if let returnLabel {
                    Button(action: onClose) {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                            Text(returnLabel).font(YYUI.font(12, .medium))
                        }
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(YYColor.inset, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 14)
                    .padding(.top, 12)
                }
            }
            .frame(width: 316)

            Rectangle().fill(YYColor.line).frame(width: 0.5)

            ZStack(alignment: .topTrailing) {
                ScrollView(.vertical, showsIndicators: false) {
                    charDetailColumn(charID: selectedCharID)
                        .padding(.horizontal, 20)
                        .padding(.top, 18)
                        .padding(.bottom, 28)
                        .yyHideMacScrollbars()
                }
                .scrollIndicators(.hidden)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.93),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                HStack(spacing: 7) {
                    if let statusMessage {
                        Text(statusMessage)
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t2)
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .background(YYColor.inset, in: .capsule)
                            .transition(.opacity)
                    }
                    castMoreMenu
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 28, height: 28)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(String(localized: "关闭")))
                }
                .padding(.top, 14)
                .padding(.trailing, 16)
            }
            .frame(maxWidth: .infinity)
        }
    }
    #endif

    private var phoneNavigationLayout: some View {
        VStack(spacing: 0) {
            HStack {
                if pushedDetailOnPhone {
                    Button {
                        withAnimation(YYMotion.standard) { pushedDetailOnPhone = false }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                            .frame(width: 34, height: 34)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: onClose) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(YYColor.t1)
                            .frame(width: 34, height: 34)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if pushedDetailOnPhone {
                    Text(displayName(for: selectedCharID))
                        .font(YYUI.font(15, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                } else if let returnLabel {
                    Text(returnLabel)
                        .font(YYUI.font(12))
                        .foregroundStyle(YYColor.t3)
                }

                Spacer()

                if pushedDetailOnPhone {
                    Color.clear.frame(width: 34, height: 34)
                } else {
                    castMoreMenu
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            if let statusMessage {
                Text(statusMessage)
                    .font(YYUI.font(11.5))
                    .foregroundStyle(YYColor.t2)
                    .padding(.bottom, 4)
            }

            if pushedDetailOnPhone {
                ScrollView {
                    charDetailColumn(charID: selectedCharID)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 32)
                }
            } else {
                ScrollView {
                    castListColumn(isMac: false)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 32)
                }
            }
        }
    }

    private var castMoreMenu: some View {
        Menu {
            Button {
                exportScript()
            } label: {
                Label(String(localized: "分享角色配置"), systemImage: "square.and.arrow.up")
            }
            Button {
                importPickerShown = true
            } label: {
                Label(String(localized: "导入角色配置"), systemImage: "square.and.arrow.down")
            }
            Divider()
            Button(role: .destructive) {
                try? core.castClearBook(bookId: bookID)
                reload()
                notifyChanged()
                showStatus(String(localized: "已清空本书角色识别"))
            } label: {
                Label(String(localized: "清空本书角色记录"), systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(YYColor.t2)
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 28, height: 28)
        .background(YYColor.inset, in: .circle)
        .accessibilityLabel(Text(String(localized: "更多")))
    }

    private func castListColumn(isMac: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 3) {
                Text("\(bookTitle)\(shortChapterLabel.isEmpty ? "" : " · \(shortChapterLabel)")")
                    .font(YYUI.font(11.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
                Text(sheetTitle)
                    .font(YYUI.serif(22, .bold))
                    .foregroundStyle(YYColor.t1)
                    .kerning(4)
                Rectangle()
                    .fill(YYColor.t3.opacity(0.45))
                    .frame(width: 26, height: 1)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)

            YYSegments(
                items: [
                    (CastMode.off, String(localized: "单声")),
                    (CastMode.dualVoice, String(localized: "旁白对白")),
                    (CastMode.troupe, String(localized: "全角色")),
                ],
                selection: Binding(
                    get: { config.mode },
                    set: { setMode($0) }
                ),
                small: true
            )

            if config.mode == .troupe {
                let castState = CastScriptWorker.shared.state(for: bookID)
                #if DEBUG
                let suppressLlmWarn = TheatreWorker.isDemoMode
                #else
                let suppressLlmWarn = false
                #endif
                if CastScriptWorker.llmConfig == nil && !suppressLlmWarn {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 12))
                            .foregroundStyle(YYColor.warn)
                        Text(String(localized: "尚未配置书伴服务，暂无法自动识别全角色，可先使用旁白对白模式。"))
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t1)
                    }
                    .padding(10)
                    .background(YYColor.warn.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else if case .running(_, _, _, let applied, let totalQ) = castState {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(String(localized: "正在流式识别本章角色…"))
                                .font(YYUI.font(11.5, .medium))
                                .foregroundStyle(YYColor.t1)
                            Text(totalQ > 0
                                ? String(localized: "已发现 \(activeCharacters.count) 位角色 · 匹配 \(applied) / \(totalQ) 句")
                                : String(localized: "正在分析本章对白，角色将逐一出现"))
                                .font(YYUI.font(10.5).monospacedDigit())
                                .foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(10)
                    .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else if case .stopped(let msg) = castState {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(YYColor.danger)
                        Text(msg)
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button(String(localized: "重试")) {
                            CastScriptWorker.shared.ensureAttributed(core: core, bookID: bookID, section: section, prefetchNext: true, userInitiated: true)
                        }
                        .font(YYUI.font(11.5, .semibold))
                        .foregroundStyle(YYColor.danger)
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(YYColor.danger.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
            }

            if config.mode == .off {
                Text(String(localized: "单声模式，全书使用同一朗读声音。"))
                    .font(YYUI.font(12))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                castRow(charID: "nar", isMac: isMac)
            } else if config.mode == .dualVoice {
                Text(String(localized: "旁白一个声音，所有角色台词共用一个声音。"))
                    .font(YYUI.font(12))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                castRow(charID: "nar", isMac: isMac)
                castRow(charID: "__dual__", isMac: isMac)
            } else {
                HStack {
                    Text(String(localized: "本章出场"))
                        .font(YYUI.font(12, .semibold))
                        .foregroundStyle(YYColor.t2)
                    Spacer()
                    Text(String(localized: "\(activeCharacters.count + 1) 位 · 点右侧图标试听"))
                        .font(YYUI.font(11))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.top, 4)

                VStack(spacing: 0) {
                    castRow(charID: "nar", isMac: isMac)
                    ForEach(activeCharacters, id: \.id) { ch in
                        if selectedCharID != ch.id && selectedCharID != "nar" {
                            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 48)
                        }
                        castRow(charID: ch.id, isMac: isMac)
                    }
                }

                if !otherCharacters.isEmpty {
                    HStack {
                        Text(String(localized: "全书其他角色"))
                            .font(YYUI.font(12, .semibold))
                            .foregroundStyle(YYColor.t2)
                        Spacer()
                        Text(String(localized: "本章未发言"))
                            .font(YYUI.font(11))
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.top, 6)

                    VStack(spacing: 0) {
                        ForEach(Array(otherCharacters.enumerated()), id: \.element.id) { idx, ch in
                            if idx > 0 {
                                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 48)
                            }
                            castRow(charID: ch.id, isMac: isMac)
                        }
                    }
                }

                Text(String(localized: "声剧与分角色朗读共用这份演员表。生僻字读音可在「书的信息 · 替换规则」里设置。"))
                    .font(YYUI.font(11.5))
                    .foregroundStyle(YYColor.t3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
        }
    }

    private func castRow(charID: String, isMac: Bool) -> some View {
        let isNar = charID == "nar"
        let isDual = charID == "__dual__"
        let ch = characters.first(where: { $0.id == charID })
        let name = isNar ? String(localized: "旁白") : isDual ? String(localized: "全部对白") : (ch?.name ?? charID)
        let glyph = isNar ? String(localized: "旁") : isDual ? String(localized: "白") : (ch?.avatar ?? "?")
        let hex = ch?.color ?? "#797B82"
        let voice = isDual
            ? (config.dialogueVoice.flatMap { Voices.find($0, bookID: bookID) } ?? player?.currentVoice(for: language))
            : CastVoiceHelper.resolvedVoice(for: charID, bookID: bookID, language: language, config: config, characters: characters, player: player)
        let isSelected = isMac && selectedCharID == charID
        let pvKey = "cast:\(charID)"
        let playing = previewingKey == pvKey

        return HStack(spacing: 8) {
            Button {
                selectedCharID = charID
                sampleIndex = 0
                moreSettingsOpen = false
                personaDraft = ch?.voicePersona ?? ""
                if !isMac {
                    withAnimation(YYMotion.standard) { pushedDetailOnPhone = true }
                }
            } label: {
                HStack(spacing: 10) {
                    if isNar || isDual {
                        CastGhostAvatar(glyph: glyph, size: isMac ? 34 : 36, active: playing || isSelected)
                    } else {
                        CastAvatarCircle(avatar: glyph, hex: hex, size: isMac ? 34 : 36, active: playing || isSelected)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(name)
                                .font(YYUI.serif(15, .semibold))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(1)
                            if let ch, ch.linesHere > 0 {
                                Text(String(localized: "\(ch.linesHere) 句"))
                                    .font(YYUI.font(11).monospacedDigit())
                                    .foregroundStyle(YYColor.t3)
                            }
                        }
                        if !isMac, let persona = ch?.voicePersona, !persona.isEmpty {
                            Text(persona)
                                .font(YYUI.font(11.5))
                                .foregroundStyle(YYColor.t2)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 1.5) {
                        Text(CastVoiceHelper.shortVoiceName(voice))
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text(CastVoiceHelper.capabilityBadge(for: voice))
                            .font(YYUI.font(10.5))
                            .foregroundStyle(YYColor.t3)
                    }
                }
                .padding(.vertical, 5)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                togglePreview(key: pvKey, voice: voice, charID: isDual ? "nar" : charID)
            } label: {
                Group {
                    if playing {
                        SpeakingBars(color: YYColor.t1, paused: false)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(YYColor.t2)
                    }
                }
                .frame(width: 28, height: 28)
                .background(playing ? YYColor.t1.opacity(0.08) : YYColor.inset, in: .circle)
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel(Text(String(localized: "试听 \(name)")))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(isSelected ? YYColor.inset : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func charDetailColumn(charID: String) -> some View {
        let isNar = charID == "nar"
        let isDual = charID == "__dual__"
        let ch = characters.first(where: { $0.id == charID })
        let name = displayName(for: charID)
        let samples = CastVoiceHelper.sampleQuotes(core: core, bookID: bookID, section: section, charID: isDual ? "nar" : charID)
        let curSample = samples[sampleIndex % max(1, samples.count)]
        let curVoice = isDual
            ? (config.dialogueVoice.flatMap { Voices.find($0, bookID: bookID) } ?? player?.currentVoice(for: language))
            : CastVoiceHelper.resolvedVoice(for: charID, bookID: bookID, language: language, config: config, characters: characters, player: player)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                if isNar || isDual {
                    CastGhostAvatar(glyph: isNar ? String(localized: "旁") : String(localized: "白"), size: 48, active: false)
                } else {
                    CastAvatarCircle(avatar: ch?.avatar ?? "?", hex: ch?.color ?? "#797B82", size: 48, active: false)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .font(YYUI.serif(20, .bold))
                        .foregroundStyle(YYColor.t1)
                    Text(
                        isNar ? String(localized: "朗读所有叙述文字")
                            : isDual ? String(localized: "统一朗读全部角色台词")
                            : (ch?.linesHere ?? 0) > 0
                                ? String(localized: "本章 \(ch?.linesHere ?? 0) 句台词")
                                : String(localized: "本章暂未发言 · 预设声线")
                    )
                    .font(YYUI.font(12))
                    .foregroundStyle(YYColor.t3)
                }
            }

            // 试听当前搭配
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(String(localized: "试听当前搭配"))
                        .font(YYUI.font(12, .semibold))
                        .foregroundStyle(YYColor.t2)
                    Spacer()
                    if samples.count > 1 {
                        Button(String(localized: "换一句")) {
                            sampleIndex += 1
                        }
                        .font(YYUI.font(12, .medium))
                        .foregroundStyle(YYColor.t2)
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(curSample.text)
                            .font(YYUI.serif(14, .regular))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(3)
                        Text(curSample.direction.isEmpty ? (curVoice.map(Voices.title) ?? "") : curSample.direction)
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    let playing = previewingKey == "sample"
                    Button {
                        togglePreview(key: "sample", voice: curVoice, text: curSample.text, direction: curSample.direction, mood: curSample.mood)
                    } label: {
                        HStack(spacing: 4) {
                            if playing {
                                SpeakingBars(color: YYColor.t1, paused: false)
                            } else {
                                Image(systemName: "play.fill").font(.system(size: 10))
                            }
                            Text(playing ? String(localized: "停止") : String(localized: "试听"))
                                .font(YYUI.font(12, .medium))
                        }
                        .foregroundStyle(YYColor.t1)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(YYColor.card, in: .capsule)
                        .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.95))
                }
                .padding(12)
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            // 声音分组（带情绪 / 基础声音）
            if !actingVoices.isEmpty {
                voiceSection(
                    title: String(localized: "声音"),
                    subtitle: String(localized: "点左侧按钮可直接试听候选音色"),
                    voices: actingVoices,
                    currentID: curVoice?.id,
                    charID: charID,
                    sampleText: curSample.text
                )
            }
            if !plainVoices.isEmpty {
                voiceSection(
                    title: String(localized: "基础声音"),
                    subtitle: String(localized: "平调朗读"),
                    voices: plainVoices,
                    currentID: curVoice?.id,
                    charID: charID,
                    sampleText: curSample.text
                )
            }

            // 更多设置折叠（声线描述、克隆音色、并入/移出）
            if !isDual {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        withAnimation(YYMotion.standard) { moreSettingsOpen.toggle() }
                    } label: {
                        HStack {
                            Text(isNar
                                ? String(localized: "更多设置（克隆参考音频）")
                                : String(localized: "更多设置（声线描述、克隆音色与角色整理）"))
                                .font(YYUI.font(12, .medium))
                                .foregroundStyle(YYColor.t2)
                            Spacer()
                            Image(systemName: moreSettingsOpen ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(YYColor.t3)
                        }
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    if moreSettingsOpen {
                        if !isNar {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(String(localized: "声线描述"))
                                    .font(YYUI.font(12, .semibold))
                                    .foregroundStyle(YYColor.t2)
                                HStack(spacing: 8) {
                                    TextField(String(localized: "描述年龄感、音域与语速特征"), text: $personaDraft)
                                        .textFieldStyle(.plain)
                                        .font(YYUI.font(13))
                                        .foregroundStyle(YYColor.t1)
                                        .onSubmit { savePersona() }
                                    Button(String(localized: "保存")) { savePersona() }
                                        .font(YYUI.font(11.5, .medium))
                                        .foregroundStyle(YYColor.t1)
                                        .padding(.horizontal, 10)
                                        .frame(height: 26)
                                        .background(YYColor.card, in: .capsule)
                                        .buttonStyle(.plain)
                                }
                                .padding(10)
                                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            }
                        }

                        // 克隆音色
                        Button {
                            cloneTargetName = name
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "waveform")
                                    .font(.system(size: 14))
                                    .foregroundStyle(YYColor.t2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(String(localized: "上传短音频克隆这个角色的声音"))
                                        .font(YYUI.font(13, .medium))
                                        .foregroundStyle(YYColor.t1)
                                    Text(String(localized: "支持 6–10 秒干净人声，自动识别文字"))
                                        .font(YYUI.font(11.5))
                                        .foregroundStyle(YYColor.t3)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(YYColor.t3)
                            }
                            .padding(12)
                            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)

                        if !isNar {
                            VStack(spacing: 0) {
                                if characters.count > 1 {
                                    Button {
                                        mergePickerShown = true
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(String(localized: "并入其他角色"))
                                                    .font(YYUI.font(13))
                                                    .foregroundStyle(YYColor.t1)
                                                Text(String(localized: "把「\(name)」的台词合并过去"))
                                                    .font(YYUI.font(11.5))
                                                    .foregroundStyle(YYColor.t3)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(YYColor.t3)
                                        }
                                        .padding(12)
                                        .contentShape(.rect)
                                    }
                                    .buttonStyle(.plain)
                                    Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 12)
                                }
                                Button {
                                    try? core.castEditCharacter(bookId: bookID, op: .removeCharacter(charId: charID))
                                    selectedCharID = "nar"
                                    pushedDetailOnPhone = false
                                    reload()
                                    notifyChanged()
                                    showStatus(String(localized: "已移出演员表，台词改由旁白朗读"))
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(String(localized: "移出演员表"))
                                                .font(YYUI.font(13))
                                                .foregroundStyle(YYColor.danger)
                                            Text(String(localized: "不再单独配音，台词改由旁白朗读"))
                                                .font(YYUI.font(11.5))
                                                .foregroundStyle(YYColor.t3)
                                        }
                                        Spacer()
                                    }
                                    .padding(12)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private func voiceSection(
        title: String,
        subtitle: String,
        voices: [any Voice],
        currentID: String?,
        charID: String,
        sampleText: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(YYUI.font(12, .semibold)).foregroundStyle(YYColor.t2)
                Spacer()
                Text(subtitle).font(YYUI.font(11)).foregroundStyle(YYColor.t3)
            }
            VStack(spacing: 0) {
                ForEach(Array(voices.prefix(16).enumerated()), id: \.element.id) { idx, v in
                    if idx > 0 {
                        Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 46)
                    }
                    let sel = v.id == currentID
                    let pvKey = "v:\(v.id)"
                    let playing = previewingKey == pvKey
                    let occ = occupiedBy(voiceID: v.id, except: charID)
                    HStack(spacing: 8) {
                        Button {
                            togglePreview(key: pvKey, voice: v, text: sampleText)
                        } label: {
                            Group {
                                if playing {
                                    SpeakingBars(color: YYColor.t1, paused: false)
                                } else {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(YYColor.t2)
                                }
                            }
                            .frame(width: 28, height: 28)
                            .background(playing ? YYColor.t1.opacity(0.08) : YYColor.card, in: .circle)
                        }
                        .buttonStyle(YYPressStyle(scale: 0.92))

                        Button {
                            applyVoice(v.id, for: charID)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.name)
                                        .font(YYUI.font(13, sel ? .semibold : .regular))
                                        .foregroundStyle(YYColor.t1)
                                        .lineLimit(1)
                                    Text(CastVoiceHelper.subtitle(for: v))
                                        .font(YYUI.font(11))
                                        .foregroundStyle(YYColor.t3)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if let occ {
                                    Text(occ)
                                        .font(YYUI.font(10.5, .medium))
                                        .foregroundStyle(YYColor.t2)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
                                }
                                if sel {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(YYColor.t1)
                                }
                            }
                            .padding(.vertical, 8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                }
            }
            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
    }

    private func displayName(for charID: String) -> String {
        if charID == "nar" { return String(localized: "旁白") }
        if charID == "__dual__" { return String(localized: "全部对白") }
        return characters.first(where: { $0.id == charID })?.name ?? charID
    }

    private func occupiedBy(voiceID: String, except charID: String) -> String? {
        if charID != "nar", config.narratorVoice == voiceID {
            return String(localized: "旁白在用")
        }
        if let other = characters.first(where: { $0.id != charID && $0.voiceOverride == voiceID }) {
            return String(localized: "\(other.name)在用")
        }
        return nil
    }

    private func reload() {
        if let c = try? core.castConfig(bookId: bookID) {
            config = c
        }
        characters = (try? core.castCharacters(bookId: bookID, uptoSection: section)) ?? []
        if let initial = initialCharID, !initial.isEmpty, selectedCharID == "nar" {
            if initial == "nar" || characters.contains(where: { $0.id == initial }) {
                selectedCharID = initial
            }
        } else if selectedCharID == "nar", config.mode == .troupe, let lead = activeCharacters.first {
            selectedCharID = lead.id
        }
        if selectedCharID != "nar", selectedCharID != "__dual__",
           !characters.contains(where: { $0.id == selectedCharID }) {
            selectedCharID = activeCharacters.first?.id ?? "nar"
        }
        personaDraft = characters.first(where: { $0.id == selectedCharID })?.voicePersona ?? ""
    }

    private func setMode(_ mode: CastMode) {
        var next = config
        next.mode = mode
        next.enabled = mode != .off
        config = next
        try? core.castSetConfig(bookId: bookID, config: next)
        if mode == .off { selectedCharID = "nar" }
        if mode == .troupe {
            CastScriptWorker.shared.ensureAttributed(core: core, bookID: bookID, section: section, prefetchNext: true, userInitiated: true)
        }
        notifyChanged()
    }

    private func applyVoice(_ voiceID: String, for charID: String) {
        if charID == "nar" {
            var next = config
            next.narratorVoice = voiceID
            config = next
            try? core.castSetConfig(bookId: bookID, config: next)
        } else if charID == "__dual__" {
            var next = config
            next.dialogueVoice = voiceID
            config = next
            try? core.castSetConfig(bookId: bookID, config: next)
        } else {
            try? core.castEditCharacter(bookId: bookID, op: .setVoice(charId: charID, voiceId: voiceID))
        }
        reload()
        notifyChanged()
        if let v = Voices.find(voiceID, bookID: bookID) {
            showStatus(String(localized: "已改用「\(Voices.title(v))」"))
        }
    }

    private func savePersona() {
        let trimmed = personaDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        try? core.castEditCharacter(bookId: bookID, op: .setPersona(charId: selectedCharID, persona: trimmed))
        reload()
        notifyChanged()
        showStatus(String(localized: "已保存声线描述"))
    }

    private func togglePreview(
        key: String,
        voice: (any Voice)?,
        charID: String? = nil,
        text: String? = nil,
        direction: String = "",
        mood: CastMood = .neutral
    ) {
        if previewingKey == key {
            Voices.stopPreview()
            previewingKey = nil
            return
        }
        guard let voice else { return }
        let spoken: String = if let text, !text.isEmpty {
            text
        } else if let charID {
            CastVoiceHelper.sampleQuotes(core: core, bookID: bookID, section: section, charID: charID).first?.text
                ?? String(localized: "你好，这一段由我来读。")
        } else {
            String(localized: "你好，这一段由我来读。")
        }
        previewingKey = key
        let acting = VoiceActing(direction: direction, mood: mood, utteranceKind: .dialogue)
        Voices.preview(voice, text: spoken, language: language, acting: acting) {
            if previewingKey == key { previewingKey = nil }
        }
    }

    private func exportScript() {
        guard let json = try? core.castExportScript(bookId: bookID),
              let data = json.data(using: .utf8) else { return }
        let safeTitle = ChapterAudioExporter.sanitize(bookTitle).isEmpty ? "cast" : ChapterAudioExporter.sanitize(bookTitle)
        let filename = "\(safeTitle).yyscript.json"
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url, options: .atomic)
            showStatus(String(localized: "已导出角色配置"))
        }
        #else
        let tmp = FileManager.default.temporaryDirectory.appending(path: filename)
        try? data.write(to: tmp, options: .atomic)
        exportShareURLs = [tmp]
        #endif
    }

    private func importScript(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let json = String(data: data, encoding: .utf8) else {
            showStatus(String(localized: "读取角色配置文件失败"))
            return
        }
        if let count = try? core.castImportScript(bookId: bookID, json: json) {
            reload()
            notifyChanged()
            showStatus(String(localized: "已导入 \(count) 条角色配置"))
        } else {
            showStatus(String(localized: "角色配置格式无法识别"))
        }
    }

    private func notifyChanged() {
        player?.speakersChanged()
        NotificationCenter.default.post(name: CastScriptWorker.updated, object: bookID)
        onChanged?()
    }

    private func showStatus(_ text: String) {
        withAnimation(YYMotion.quick) { statusMessage = text }
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if statusMessage == text {
                withAnimation(YYMotion.quick) { statusMessage = nil }
            }
        }
    }
}

// MARK: - Shared Avatar Primitives

struct CastAvatarCircle: View {
    let avatar: String
    let hex: String
    let size: CGFloat
    var active: Bool = false

    var body: some View {
        let base = Color(castHex: hex)
        Text(avatar)
            .font(YYUI.serif(size * 0.44, .semibold))
            .foregroundStyle(base)
            .frame(width: size, height: size)
            .background(base.opacity(0.18), in: .circle)
            .overlay {
                if active {
                    Circle()
                        .strokeBorder(YYColor.card, lineWidth: 1.5)
                        .padding(-1.5)
                        .overlay(
                            Circle()
                                .strokeBorder(base.opacity(0.82), lineWidth: 1.5)
                                .padding(-3)
                        )
                }
            }
    }
}

struct CastGhostAvatar: View {
    let glyph: String
    let size: CGFloat
    var active: Bool = false

    var body: some View {
        Text(glyph)
            .font(YYUI.serif(size * 0.44, .semibold))
            .foregroundStyle(YYColor.t2)
            .frame(width: size, height: size)
            .background(YYColor.inset, in: .circle)
            .overlay {
                if active {
                    Circle().strokeBorder(YYColor.t1.opacity(0.45), lineWidth: 1.4)
                }
            }
    }
}

extension Color {
    init(castHex hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

#if DEBUG
/// Virtual preview voices used only when `-debugCastTheatreDemo 1` is active so users without
/// cloud TTS keys can inspect `.free`, `.enumMood`, and `.plain` Cast/Theatre UI and audition via local voice.
private struct DemoPreviewVoice: Voice {
    let id: String
    let name: String
    let qualityName: String?
    let actingCapability: CastActingCapability
    private let fallbackID: String?

    var isOffline: Bool { false }

    func speaks(_ language: String) -> Bool { true }

    func render(_ text: String, language: String) async throws -> Speech? {
        if let fallbackID, let v = Voices.find(fallbackID) {
            return try await v.render(text, language: language)
        }
        if let local = Voices.all(for: language).first(where: \.isOffline) ?? Voices.all(for: language).first {
            return try await local.render(text, language: language)
        }
        return nil
    }

    static func all(language: String, bookID: String) -> [DemoPreviewVoice] {
        guard TheatreWorker.isDemoMode else { return [] }
        let localID = Voices.all(for: language, bookID: bookID).first(where: \.isOffline)?.id
        return [
            DemoPreviewVoice(id: "demo.free.nar", name: "温润男声", qualityName: "MOSS 2.0", actingCapability: .free, fallbackID: localID),
            DemoPreviewVoice(id: "demo.free.baoyu", name: "少年清亮", qualityName: "Seed Audio 1.5", actingCapability: .free, fallbackID: localID),
            DemoPreviewVoice(id: "demo.mood.daiyu", name: "清丽温婉", qualityName: "MiniMax", actingCapability: .enumMood, fallbackID: localID),
            DemoPreviewVoice(id: "demo.mood.jiamu", name: "慈和沉稳", qualityName: "MiniMax", actingCapability: .enumMood, fallbackID: localID),
            DemoPreviewVoice(id: "demo.free.fengjie", name: "爽利明快", qualityName: "Seed Audio 1.5", actingCapability: .free, fallbackID: localID),
        ]
    }

    static func find(_ id: String, language: String, bookID: String) -> DemoPreviewVoice? {
        all(language: language, bookID: bookID).first(where: { $0.id == id })
    }
}
#endif

extension View {
    /// Suppresses macOS legacy always-visible `NSScrollView` scrollers inside compact sheets/stages.
    @ViewBuilder
    func yyHideMacScrollbars() -> some View {
        #if os(macOS)
        background(MacHideScrollbarsHelper())
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct MacHideScrollbarsHelper: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            var cur = view.superview
            while let v = cur {
                if let sv = v as? NSScrollView {
                    sv.hasVerticalScroller = false
                    sv.hasHorizontalScroller = false
                    sv.scrollerStyle = .overlay
                    sv.verticalScroller?.isHidden = true
                    sv.horizontalScroller?.isHidden = true
                    break
                }
                cur = v.superview
            }
        }
    }
}
#endif
