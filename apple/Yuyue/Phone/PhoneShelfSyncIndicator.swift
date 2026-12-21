import Foundation
import SwiftUI

/// Pure display state for the mobile shelf sync status pill (#193, unit-tested in `YuyueSnapshotTests`).
enum PhoneShelfSyncStatus {
    enum Tone: Equatable, Sendable {
        case syncing, ok, failed
    }

    struct Presentation: Equatable, Sendable {
        let tone: Tone
        let label: String
        let canSyncNow: Bool
    }

    static func resolve(
        isOn: Bool,
        state: Sync.State,
        lastSynced: Date?,
        syncedText: String = String(localized: "已同步"),
        connectedText: String = String(localized: "已连接"),
        syncingText: String = String(localized: "正在同步…"),
        failedText: String = String(localized: "同步未成功"),
        formatAgo: ((Date) -> String)? = nil
    ) -> Presentation? {
        if !isOn, state == .idle { return nil }
        switch state {
        case .syncing:
            return Presentation(tone: .syncing, label: syncingText, canSyncNow: false)
        case .failed:
            return Presentation(tone: .failed, label: failedText, canSyncNow: isOn)
        case .idle:
            let label = lastSynced.map { "\(syncedText) · \(formatAgo?($0) ?? Sync.ago($0))" } ?? connectedText
            return Presentation(tone: .ok, label: label, canSyncNow: true)
        }
    }
}

#if os(iOS)
/// Quiet capsule indicator under the iOS shelf title showing live sync state (#193):
/// tapping the status opens `PhoneSync`; tapping the sync icon triggers an immediate sync.
struct PhoneShelfSyncIndicator: View {
    let sync: Sync
    let tint: YYTint
    let onOpenSync: () -> Void

    var body: some View {
        if sync.isOn || sync.state != .idle {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                if let model = PhoneShelfSyncStatus.resolve(
                    isOn: sync.isOn,
                    state: sync.state,
                    lastSynced: sync.lastSynced
                ) {
                    pill(model)
                }
            }
        }
    }

    private func pill(_ model: PhoneShelfSyncStatus.Presentation) -> some View {
        let dotColor: Color = switch model.tone {
        case .syncing: tint.accent
        case .failed: YYColor.danger
        case .ok: YYColor.ok
        }
        let textColor: Color = model.tone == .failed ? YYColor.danger : YYColor.t2

        return HStack(spacing: 0) {
            Button(action: onOpenSync) {
                HStack(spacing: 7) {
                    Group {
                        if model.tone == .syncing {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(dotColor)
                                .yySymbolRotate(isActive: true)
                        } else {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 7, height: 7)
                        }
                    }
                    .frame(width: 12, height: 12)

                    Text(model.label)
                        .font(.yy(size: 11.5).monospacedDigit())
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                }
                .padding(.leading, 10)
                .padding(.trailing, sync.isOn ? 8 : 10)
                .frame(minHeight: 30)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(model.label))
            .accessibilityIdentifier("yy.shelf.syncStatus")

            if sync.isOn {
                Rectangle()
                    .fill(YYColor.line)
                    .frame(width: 0.5, height: 14)

                Button {
                    sync.now(force: true)
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 32, height: 30)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!model.canSyncNow)
                .opacity(model.canSyncNow ? 1 : 0.35)
                .accessibilityLabel(Text("立即同步"))
                .accessibilityIdentifier("yy.shelf.syncNow")
            }
        }
        .background(YYColor.card, in: Capsule())
        .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
        .animation(YYMotion.standard, value: model.tone)
    }
}
#endif
