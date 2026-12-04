import SwiftUI
import YuyueCore

struct Recap: Equatable {
    let days: Int
    let position: Position
}

extension ReaderModel {
    func startRecap(lastRead at: Int64, here: Position) {
        let days = Int(Date().timeIntervalSince1970 - Double(at) / 1000) / 86400
        guard days >= 1, CompanionConfig.current.isReady, let detail,
              here.section > detail.start || here.sentence > 20 else { return }
        recap = Recap(days: days, position: here)
    }

    func openRecap() {
        guard let recap else { return }
        panel = .companion
        guard !companion.busy else { return }
        self.recap = nil
        companion.ask(
            String(localized: "帮我回顾一下目前为止发生了什么？"), scope: .read, action: .recap,
            displayQuestion: String(localized: "前情提要"), readingPosition: recap.position
        )
    }
}

/// Compact pill tucked into the reader's top bar (`↺ 前情提要 · 3天前`), leaving prose 100% uncovered.
struct RecapTopPill: View {
    let recap: Recap
    let tint: YYTint
    let paper: YYPaper
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint.accent)
                Text("前情提要")
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(paper.ink)
                Text("\(recap.days)天前")
                    .font(.yy(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(paper.ink2)
            }
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .yyGlass(
                Capsule(),
                fill: paper.glass,
                line: paper.line,
                shadow: paper.isDark ? 0.3 : 0.06,
                radius: 7,
                interactive: true,
                liquid: !paper.isEink
            )
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.97))
    }
}
