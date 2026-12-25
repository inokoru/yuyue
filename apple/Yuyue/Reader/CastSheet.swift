import SwiftUI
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

private struct CastAvatarCircle: View {
    let avatar: String
    let hex: String
    let size: CGFloat

    var body: some View {
        let base = Color(hexString: hex)
        Text(avatar)
            .font(.yy(size: size * 0.44, weight: .semibold))
            .foregroundStyle(base)
            .frame(width: size, height: size)
            .background(base.opacity(0.18), in: .circle)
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
