import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// MARK: - Pure Rest Reminder State Machine

/// Pure value-type timer state machine for reading rest reminders.
/// Shared across macOS and iOS and directly unit-testable without UI or wall-clock dependencies.
nonisolated struct RestReminderClock: Equatable, Sendable {
    static let minMinutes = 5
    static let maxMinutes = 180
    static let defaultMinutes = 45
    static let sliderMinMinutes = 10
    static let sliderMaxMinutes = 120
    static let sliderStep = 5
    static let presets = [20, 30, 45, 60]
    static let idlePauseSeconds = 180
    static let naturalBreakResetSeconds = 300
    static let snoozeSeconds = 600

    var enabled: Bool = false
    var intervalMinutes: Int = defaultMinutes
    var skipDuringSleep: Bool = true
    var pauseAudioOnRemind: Bool = true

    private(set) var elapsedSeconds: Int = 0
    private(set) var pausedSeconds: Int = 0
    private(set) var bannerVisible: Bool = false

    static func clampMinutes(_ raw: Int) -> Int {
        min(maxMinutes, max(minMinutes, raw))
    }

    var intervalSeconds: Int {
        Self.clampMinutes(intervalMinutes) * 60
    }

    var remainingSeconds: Int {
        max(0, intervalSeconds - elapsedSeconds)
    }

    var remainingMinutesCeil: Int {
        max(1, Int((Double(remainingSeconds) / 60.0).rounded(.up)))
    }

    var elapsedMinutes: Int {
        max(0, elapsedSeconds / 60)
    }

    var progress: Double {
        guard enabled, intervalSeconds > 0 else { return 0 }
        return min(1.0, max(0.0, Double(elapsedSeconds) / Double(intervalSeconds)))
    }

    func isPausedBySleep(isSleepArmed: Bool) -> Bool {
        enabled && skipDuringSleep && isSleepArmed
    }

    mutating func setIntervalMinutes(_ raw: Int) {
        let clamped = Self.clampMinutes(raw)
        intervalMinutes = clamped
        let limit = clamped * 60
        if elapsedSeconds >= limit {
            elapsedSeconds = max(0, limit - 60)
        }
    }

    /// Advances by `deltaSeconds` (typically 1). Returns `true` on the tick that newly opens the reminder banner.
    @discardableResult
    mutating func tick(
        deltaSeconds: Int = 1,
        isActiveSession: Bool,
        isForeground: Bool,
        isListening: Bool,
        isSleepArmed: Bool,
        secondsSinceActivity: Int
    ) -> Bool {
        guard deltaSeconds > 0 else { return false }
        guard enabled else {
            bannerVisible = false
            pausedSeconds = 0
            return false
        }
        if bannerVisible { return false }

        let active = isActiveSession
            && isForeground
            && !isPausedBySleep(isSleepArmed: isSleepArmed)
            && (isListening || secondsSinceActivity < Self.idlePauseSeconds)

        if !active {
            if elapsedSeconds > 0 {
                pausedSeconds += deltaSeconds
                if pausedSeconds >= Self.naturalBreakResetSeconds {
                    elapsedSeconds = 0
                    pausedSeconds = 0
                }
            }
            return false
        }

        pausedSeconds = 0
        elapsedSeconds += deltaSeconds
        if elapsedSeconds >= intervalSeconds {
            elapsedSeconds = intervalSeconds
            bannerVisible = true
            return true
        }
        return false
    }

    /// "再读 10 分": dismisses the banner and schedules the next reminder in at most 10 minutes.
    mutating func snooze() {
        bannerVisible = false
        pausedSeconds = 0
        let snooze = min(Self.snoozeSeconds, intervalSeconds)
        elapsedSeconds = max(0, intervalSeconds - snooze)
    }

    /// "知道了" or swipe dismiss: closes the banner and begins a fresh reading interval.
    mutating func acknowledge() {
        bannerVisible = false
        elapsedSeconds = 0
        pausedSeconds = 0
    }

    mutating func reset() {
        bannerVisible = false
        elapsedSeconds = 0
        pausedSeconds = 0
    }
}

// MARK: - Persistent App-Wide Manager

enum RestReminderPrefs {
    static let enabledKey = "reader.rest.enabled"
    static let intervalKey = "reader.rest.intervalMinutes"
    static let skipDuringSleepKey = "reader.rest.skipDuringSleep"
    static let pauseAudioKey = "reader.rest.pauseAudio"
}

@MainActor @Observable final class RestReminderManager {
    static let shared = RestReminderManager()

    private(set) var clock: RestReminderClock
    private var activeSessions: Set<UUID> = []
    private var isForeground: Bool = true
    private var lastActivityAt: Date = Date()
    private var tickTask: Task<Void, Never>?
    private var sessionProviders: [UUID: () -> SessionSnapshot] = [:]

    struct SessionSnapshot {
        let isListening: Bool
        let isSleepArmed: Bool
        let pauseListening: () -> Void
    }

    var enabled: Bool {
        get { clock.enabled }
        set {
            guard clock.enabled != newValue else { return }
            clock.enabled = newValue
            if !newValue { clock.reset() }
            UserDefaults.standard.set(newValue, forKey: RestReminderPrefs.enabledKey)
            lastActivityAt = Date()
            syncTicker()
        }
    }

    var intervalMinutes: Int {
        get { clock.intervalMinutes }
        set {
            let clamped = RestReminderClock.clampMinutes(newValue)
            guard clock.intervalMinutes != clamped else { return }
            clock.setIntervalMinutes(clamped)
            UserDefaults.standard.set(clamped, forKey: RestReminderPrefs.intervalKey)
        }
    }

    var skipDuringSleep: Bool {
        get { clock.skipDuringSleep }
        set {
            guard clock.skipDuringSleep != newValue else { return }
            clock.skipDuringSleep = newValue
            UserDefaults.standard.set(newValue, forKey: RestReminderPrefs.skipDuringSleepKey)
        }
    }

    var pauseAudioOnRemind: Bool {
        get { clock.pauseAudioOnRemind }
        set {
            guard clock.pauseAudioOnRemind != newValue else { return }
            clock.pauseAudioOnRemind = newValue
            UserDefaults.standard.set(newValue, forKey: RestReminderPrefs.pauseAudioKey)
        }
    }

    var bannerVisible: Bool { clock.bannerVisible }

    private init() {
        let d = UserDefaults.standard
        let enabled = d.bool(forKey: RestReminderPrefs.enabledKey)
        let savedInterval = d.object(forKey: RestReminderPrefs.intervalKey) as? Int ?? RestReminderClock.defaultMinutes
        let skipSleep = d.object(forKey: RestReminderPrefs.skipDuringSleepKey) as? Bool ?? true
        let pauseAudio = d.object(forKey: RestReminderPrefs.pauseAudioKey) as? Bool ?? true
        self.clock = RestReminderClock(
            enabled: enabled,
            intervalMinutes: RestReminderClock.clampMinutes(savedInterval),
            skipDuringSleep: skipSleep,
            pauseAudioOnRemind: pauseAudio
        )
        #if os(macOS)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { RestReminderManager.shared.setForeground(true) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { RestReminderManager.shared.setForeground(false) }
        }
        #endif
    }

    func beginSession(id: UUID, provider: @escaping () -> SessionSnapshot) {
        activeSessions.insert(id)
        sessionProviders[id] = provider
        lastActivityAt = Date()
        syncTicker()
    }

    func endSession(id: UUID) {
        activeSessions.remove(id)
        sessionProviders.removeValue(forKey: id)
        syncTicker()
    }

    func recordActivity() {
        lastActivityAt = Date()
    }

    func setForeground(_ foreground: Bool) {
        isForeground = foreground
        if foreground { lastActivityAt = Date() }
    }

    func snooze() {
        clock.snooze()
        lastActivityAt = Date()
    }

    func acknowledge() {
        clock.acknowledge()
        lastActivityAt = Date()
    }

    func resetTimer() {
        clock.reset()
        lastActivityAt = Date()
    }

    private func syncTicker() {
        let shouldRun = clock.enabled && !activeSessions.isEmpty
        if shouldRun, tickTask == nil {
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { break }
                    self.handleTick()
                }
            }
        } else if !shouldRun, let task = tickTask {
            task.cancel()
            tickTask = nil
        }
    }

    private func handleTick() {
        let snapshots = sessionProviders.values.map { $0() }
        let anyListening = snapshots.contains(where: \.isListening)
        let anySleep = snapshots.contains(where: \.isSleepArmed)
        let idle = max(0, Int(Date().timeIntervalSince(lastActivityAt)))
        let triggered = clock.tick(
            deltaSeconds: 1,
            isActiveSession: !activeSessions.isEmpty,
            isForeground: isForeground,
            isListening: anyListening,
            isSleepArmed: anySleep,
            secondsSinceActivity: idle
        )
        if triggered && clock.pauseAudioOnRemind {
            for snap in snapshots where snap.isListening {
                snap.pauseListening()
            }
        }
    }
}

// MARK: - Unified Timer Summary & Formatting

enum ReaderTimerTab: Hashable, Sendable {
    case sleep
    case rest
}

enum ReaderTimerSummary {
    static func sleepBadge(player: Player?, unit: String = String(localized: "章")) -> String? {
        guard let player else { return nil }
        switch player.sleep {
        case .off: return nil
        case .sentence: return String(localized: "本句")
        case .chapter:
            if unit == String(localized: "章") { return String(localized: "本章") }
            if unit == String(localized: "集") { return String(localized: "本集") }
            return String(localized: "本\(unit)")
        case .until(let date, _):
            return String(localized: "\(max(1, Int((date.timeIntervalSinceNow / 60).rounded(.up)))) 分")
        }
    }

    static func restBadge(manager: RestReminderManager = .shared, isSleepArmed: Bool) -> String? {
        guard manager.enabled else { return nil }
        if manager.clock.isPausedBySleep(isSleepArmed: isSleepArmed) { return nil }
        return String(localized: "\(manager.clock.remainingMinutesCeil) 分")
    }

    static func unifiedDetail(player: Player?, unit: String = String(localized: "章"), manager: RestReminderManager = .shared) -> String {
        let sleepOn = (player?.sleep ?? .off) != .off
        var parts: [String] = []
        if let sb = sleepBadge(player: player, unit: unit) {
            parts.append(String(localized: "睡眠 \(sb)"))
        }
        if manager.enabled {
            if manager.clock.isPausedBySleep(isSleepArmed: sleepOn) {
                parts.append(String(localized: "休息已暂缓"))
            } else {
                parts.append(String(localized: "每 \(manager.intervalMinutes) 分休息"))
            }
        }
        return parts.isEmpty ? String(localized: "关") : parts.joined(separator: " · ")
    }

    static func isAnyActive(player: Player?, manager: RestReminderManager = .shared) -> Bool {
        (player?.sleep ?? .off) != .off || manager.enabled
    }

    static func defaultTabForDirectOpen(player: Player?, manager: RestReminderManager = .shared) -> ReaderTimerTab {
        if (player?.sleep ?? .off) != .off { return .sleep }
        if manager.enabled { return .rest }
        return .sleep
    }
}

// MARK: - Unified Timer Panel (Shared across macOS Popover & iOS Sheet)

struct ReaderTimerView: View {
    let player: Player?
    var unit: String = String(localized: "章")
    var chapterMinutesLeft: Int = 0
    var initialTab: ReaderTimerTab = .rest
    var backTitle: String? = nil
    var onBack: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var tab: ReaderTimerTab = .rest
    @State private var sleepCustomOpen = false
    @State private var sleepCustomMinutes: Int = 45
    @State private var sleepInputText: String = "45"
    @State private var restInputText: String = "45"
    @FocusState private var sleepFieldFocused: Bool
    @FocusState private var restFieldFocused: Bool
    @Namespace private var segNS
    @Namespace private var restPresetNS
    @Environment(\.colorScheme) private var scheme

    private let rest = RestReminderManager.shared
    private let tint = YYTint.standard

    private static let sleepPresets = [15, 30, 60]

    private var sleepOn: Bool { (player?.sleep ?? .off) != .off }
    private var isCustomSleepSelected: Bool {
        guard case .until(_, let m) = player?.sleep else { return false }
        return !Self.sleepPresets.contains(m)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            segmentedBar
            if tab == .sleep {
                sleepSection
            } else {
                restSection
            }
        }
        .onAppear {
            tab = initialTab
            if case .until(_, let m) = player?.sleep, !Self.sleepPresets.contains(m) {
                sleepCustomMinutes = RestReminderClock.clampMinutes(m)
            }
            sleepInputText = "\(sleepCustomMinutes)"
            restInputText = "\(rest.intervalMinutes)"
        }
        .onChange(of: rest.intervalMinutes) { _, next in
            if !restFieldFocused { restInputText = "\(next)" }
        }
    }

    // MARK: Header

    private var header: some View {
        ZStack {
            Text("定时")
                .font(.yy(size: 14, weight: .semibold))
                .foregroundStyle(YYColor.t1)
            HStack {
                if let backTitle, let onBack {
                    Button(action: onBack) {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.yy(size: 12, weight: .semibold))
                            Text(backTitle)
                                .font(.yy(size: 13, weight: .medium))
                        }
                        .foregroundStyle(tint.accent)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                }
                Spacer()
                if tab == .sleep, let player, player.sleep != .off {
                    Button {
                        hapticSelection()
                        withAnimation(YYMotion.standard) {
                            player.sleep = .off
                        }
                    } label: {
                        Text("关闭")
                            .font(.yy(size: 13, weight: .medium))
                            .foregroundStyle(tint.accent)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                }
            }
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 2)
    }

    // MARK: Segmented Control

    private var segmentedBar: some View {
        HStack(spacing: 2) {
            segButton(.sleep, title: String(localized: "睡眠定时"), activeDot: sleepOn)
            segButton(.rest, title: String(localized: "休息提醒"), activeDot: rest.enabled)
        }
        .padding(3)
        .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(YYMotion.layout, value: tab)
    }

    private func segButton(_ target: ReaderTimerTab, title: String, activeDot: Bool) -> some View {
        let selected = tab == target
        return Button {
            hapticSelection()
            withAnimation(YYMotion.layout) { tab = target }
        } label: {
            HStack(spacing: 5) {
                if activeDot {
                    Circle()
                        .fill(tint.fill)
                        .frame(width: 5.5, height: 5.5)
                }
                Text(title)
                    .font(.yy(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(YYColor.card)
                        .shadow(color: .black.opacity(0.07), radius: 1.5, y: 1)
                        .matchedGeometryEffect(id: "timerSeg", in: segNS)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Sleep Tab

    private var sleepSection: some View {
        let chapterTitle = unit == String(localized: "章")
            ? String(localized: "本章结束")
            : unit == String(localized: "集")
                ? String(localized: "本集结束")
                : String(localized: "本\(unit)读完")
        return VStack(alignment: .leading, spacing: 10) {
            if let player {
                VStack(spacing: 0) {
                    sleepRow(player, title: String(localized: "本句读完"), detail: nil, value: .sentence)
                    rowDivider
                    sleepRow(
                        player,
                        title: chapterTitle,
                        detail: chapterMinutesLeft > 0 ? String(localized: "约 \(chapterMinutesLeft) 分钟") : nil,
                        value: .chapter
                    )
                    ForEach(Self.sleepPresets, id: \.self) { m in
                        rowDivider
                        sleepRow(
                            player,
                            title: String(localized: "\(m) 分钟"),
                            detail: sleepMinutesLeft(player, of: m).map { String(localized: "还剩 \($0) 分") },
                            value: .until(Date().addingTimeInterval(Double(m) * 60), minutes: m)
                        )
                    }
                    rowDivider
                    sleepCustomRow(player)
                }
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(YYColor.line.opacity(0.6), lineWidth: 0.5))

                HStack {
                    Text("停止时自动添加书签")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                    Spacer()
                    if case .until = player.sleep {
                        Button {
                            hapticSelection()
                            player.extendSleep(byMinutes: 10)
                        } label: {
                            Text("+10 分钟")
                                .font(.yy(size: 11.5, weight: .semibold))
                                .foregroundStyle(tint.accent)
                                .monospacedDigit()
                        }
                        .buttonStyle(YYPressStyle(scale: 0.94))
                    }
                }
                .padding(.horizontal, 4)
            } else {
                Text("打开书页开始听书后可设睡眠定时")
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func sleepRow(_ player: Player, title: String, detail: String?, value: Player.Sleep) -> some View {
        let on: Bool = switch (player.sleep, value) {
        case (.until(_, let a), .until(_, let b)): a == b
        default: player.sleep == value
        }
        return Button {
            hapticSelection()
            withAnimation(YYMotion.standard) {
                sleepCustomOpen = false
                player.sleep = on ? .off : value
            }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.yy(size: 13, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? tint.accent : YYColor.t1)
                if let detail {
                    Text(detail)
                        .font(.yy(size: 11.5))
                        .foregroundStyle(on ? tint.accent.opacity(0.82) : YYColor.t3)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                if on {
                    Image(systemName: "checkmark")
                        .font(.yy(size: 12, weight: .bold))
                        .foregroundStyle(tint.accent)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(on ? tint.accentSoft : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func sleepCustomRow(_ player: Player) -> some View {
        let on = isCustomSleepSelected
        let customDetail: String? = {
            guard case .until(let date, let m) = player.sleep, !Self.sleepPresets.contains(m) else { return nil }
            let left = max(1, Int((date.timeIntervalSinceNow / 60).rounded(.up)))
            return String(localized: "\(m) 分钟 · 还剩 \(left) 分")
        }()
        return VStack(spacing: 0) {
            Button {
                hapticSelection()
                withAnimation(YYMotion.standard) {
                    sleepCustomOpen.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("自定义")
                        .font(.yy(size: 13, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? tint.accent : YYColor.t1)
                    if let customDetail {
                        Text(customDetail)
                            .font(.yy(size: 11.5))
                            .foregroundStyle(tint.accent.opacity(0.82))
                            .monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    if on {
                        Image(systemName: "checkmark")
                            .font(.yy(size: 12, weight: .bold))
                            .foregroundStyle(tint.accent)
                    } else {
                        Image(systemName: sleepCustomOpen ? "chevron.up" : "chevron.down")
                            .font(.yy(size: 10, weight: .semibold))
                            .foregroundStyle(YYColor.t3)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .background(on ? tint.accentSoft : .clear)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if sleepCustomOpen {
                VStack(spacing: 8) {
                    HStack {
                        Text("拖动滑条或直接输入")
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t2)
                        Spacer()
                        HStack(spacing: 5) {
                            minuteInputField(text: $sleepInputText, focused: $sleepFieldFocused) { commitSleepInput(player) }
                            Text("分钟")
                                .font(.yy(size: 11.5))
                                .foregroundStyle(YYColor.t2)
                        }
                    }
                    Slider(
                        value: Binding(
                            get: { Double(min(120, max(5, sleepCustomMinutes))) },
                            set: { raw in
                                let stepped = max(5, min(120, Int((raw / 5.0).rounded()) * 5))
                                if stepped != sleepCustomMinutes || !isCustomSleepSelected {
                                    sleepCustomMinutes = stepped
                                    sleepInputText = "\(stepped)"
                                    applyCustomSleep(player, minutes: stepped)
                                }
                            }
                        ),
                        in: 5 ... 120,
                        step: 5
                    )
                    #if os(macOS)
                    .controlSize(.small)
                    #endif
                    .tint(tint.fill)
                    .accessibilityLabel(Text("自定义睡眠时长"))
                    HStack {
                        Text("5 分")
                        Spacer()
                        Text("45 分")
                        Spacer()
                        Text("90 分")
                        Spacer()
                        Text("120 分")
                    }
                    .font(.yy(size: 10))
                    .foregroundStyle(YYColor.t3)
                    .monospacedDigit()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(YYColor.card)
                .overlay(alignment: .top) {
                    Rectangle().fill(YYColor.line).frame(height: 0.5)
                }
                .transition(.opacity)
            }
        }
    }

    private func applyCustomSleep(_ player: Player, minutes: Int) {
        let clamped = RestReminderClock.clampMinutes(minutes)
        player.sleep = .until(Date().addingTimeInterval(Double(clamped) * 60), minutes: clamped)
    }

    private func commitSleepInput(_ player: Player) {
        let digits = sleepInputText.filter(\.isNumber)
        let parsed = Int(digits) ?? sleepCustomMinutes
        let clamped = RestReminderClock.clampMinutes(parsed)
        sleepCustomMinutes = clamped
        sleepInputText = "\(clamped)"
        applyCustomSleep(player, minutes: clamped)
    }

    // MARK: Rest Tab

    private var restSection: some View {
        let pausedBySleep = rest.clock.isPausedBySleep(isSleepArmed: sleepOn)
        let subtitle: String = if !rest.enabled {
            String(localized: "阅读时按时轻柔提醒休息")
        } else if pausedBySleep {
            String(localized: "睡眠定时中 · 已自动暂缓提醒")
        } else {
            String(localized: "本次已读 \(rest.clock.elapsedMinutes) 分 · 约 \(rest.clock.remainingMinutesCeil) 分后提醒")
        }

        return VStack(alignment: .leading, spacing: 10) {
            // Master Switch Card + 2pt bottom progress hairline
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("定时提醒休息")
                            .font(.yy(size: 13, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                        HStack(spacing: 5) {
                            Text(subtitle)
                                .font(.yy(size: 11))
                                .foregroundStyle(YYColor.t2)
                                .monospacedDigit()
                                .lineLimit(1)
                            if rest.enabled && !pausedBySleep && rest.clock.elapsedMinutes > 0 {
                                Button {
                                    hapticSelection()
                                    withAnimation(YYMotion.quick) {
                                        rest.resetTimer()
                                    }
                                } label: {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.yy(size: 9.5, weight: .semibold))
                                        .foregroundStyle(YYColor.t2)
                                        .frame(width: 18, height: 18)
                                        .background(YYColor.card, in: Circle())
                                        .overlay(Circle().strokeBorder(YYColor.line, lineWidth: 0.5))
                                        .contentShape(Circle().inset(by: -9))
                                }
                                .buttonStyle(YYPressStyle(scale: 0.90))
                                .fixedSize()
                                .help(String(localized: "重新计时"))
                                .accessibilityLabel(Text("重新计时"))
                                .transition(YYMotion.popoverTransition(anchor: .center))
                            }
                        }
                        .frame(minHeight: 18)
                        .animation(YYMotion.quick, value: rest.clock.elapsedMinutes > 0)
                    }
                    Spacer(minLength: 4)
                    YYSwitch(
                        isOn: Binding(get: { rest.enabled }, set: { rest.enabled = $0 }),
                        label: String(localized: "定时提醒休息")
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(YYColor.line)
                        Rectangle()
                            .fill(tint.fill)
                            .frame(width: g.size.width * rest.clock.progress)
                            .opacity(rest.enabled && !pausedBySleep ? 1 : 0.25)
                            .animation(YYMotion.standard, value: rest.clock.progress)
                    }
                }
                .frame(height: 2)
            }
            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(YYColor.line.opacity(0.6), lineWidth: 0.5))

            // Interval Card (Presets + Smooth Slider + Direct Input) & 2 Options
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("每隔多久提醒")
                            .font(.yy(size: 12, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                        Spacer()
                        HStack(spacing: 4) {
                            Text("每")
                                .font(.yy(size: 11.5))
                                .foregroundStyle(YYColor.t2)
                            minuteInputField(text: $restInputText, focused: $restFieldFocused) { commitRestInput() }
                            Text("分钟")
                                .font(.yy(size: 11.5))
                                .foregroundStyle(YYColor.t2)
                        }
                    }

                    let presetTrack = scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.06)
                    let presetPill = scheme == .dark ? Color(red: 56 / 255, green: 57 / 255, blue: 61 / 255) : YYColor.card
                    let presetRing = scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.04)
                    HStack(spacing: 2) {
                        ForEach(RestReminderClock.presets, id: \.self) { m in
                            let selected = rest.intervalMinutes == m
                            Button {
                                hapticSelection()
                                withAnimation(YYMotion.layout) {
                                    rest.intervalMinutes = m
                                    restInputText = "\(m)"
                                }
                            } label: {
                                Text("\(m) 分")
                                    .font(.yy(size: 12, weight: selected ? .semibold : .regular))
                                    .monospacedDigit()
                                    .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 28)
                                    .background {
                                        if selected {
                                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                .fill(presetPill)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                        .strokeBorder(presetRing, lineWidth: 0.5)
                                                )
                                                .shadow(
                                                    color: .black.opacity(scheme == .dark ? 0.30 : 0.08),
                                                    radius: 2,
                                                    y: 1
                                                )
                                                .matchedGeometryEffect(id: "restPresetPill", in: restPresetNS)
                                        }
                                    }
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(3)
                    .background(presetTrack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .animation(YYMotion.layout, value: rest.intervalMinutes)

                    VStack(spacing: 3) {
                        Slider(
                            value: Binding(
                                get: { Double(min(RestReminderClock.sliderMaxMinutes, max(RestReminderClock.sliderMinMinutes, rest.intervalMinutes))) },
                                set: { raw in
                                    let stepped = max(
                                        RestReminderClock.sliderMinMinutes,
                                        min(RestReminderClock.sliderMaxMinutes, Int((raw / Double(RestReminderClock.sliderStep)).rounded()) * RestReminderClock.sliderStep)
                                    )
                                    if stepped != rest.intervalMinutes {
                                        rest.intervalMinutes = stepped
                                        restInputText = "\(stepped)"
                                    }
                                }
                            ),
                            in: Double(RestReminderClock.sliderMinMinutes) ... Double(RestReminderClock.sliderMaxMinutes),
                            step: Double(RestReminderClock.sliderStep)
                        )
                        #if os(macOS)
                        .controlSize(.small)
                        #endif
                        .tint(tint.fill)
                        .accessibilityLabel(Text("休息提醒间隔"))
                        HStack {
                            Text("10 分")
                            Spacer()
                            Text("45 分")
                            Spacer()
                            Text("90 分")
                            Spacer()
                            Text("120 分")
                        }
                        .font(.yy(size: 10))
                        .foregroundStyle(YYColor.t3)
                        .monospacedDigit()
                    }
                }
                .padding(12)
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(YYColor.line.opacity(0.6), lineWidth: 0.5))

                VStack(spacing: 0) {
                    restOptionRow(
                        title: String(localized: "睡眠定时期间暂不提醒"),
                        isOn: Binding(get: { rest.skipDuringSleep }, set: { rest.skipDuringSleep = $0 })
                    )
                    rowDivider
                    restOptionRow(
                        title: String(localized: "提醒时暂停听书"),
                        isOn: Binding(get: { rest.pauseAudioOnRemind }, set: { rest.pauseAudioOnRemind = $0 })
                    )
                }
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(YYColor.line.opacity(0.6), lineWidth: 0.5))

                Text("离开应用或长时间未翻页时自动暂停计时")
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t3)
                    .padding(.horizontal, 4)
            }
            .opacity(rest.enabled ? 1 : 0.45)
            .disabled(!rest.enabled)
            .animation(YYMotion.quick, value: rest.enabled)
        }
    }

    private func restOptionRow(title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.yy(size: 12.5))
                .foregroundStyle(YYColor.t1)
            Spacer(minLength: 8)
            YYSwitch(isOn: isOn, label: title)
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
    }

    private func minuteInputField(text: Binding<String>, focused: FocusState<Bool>.Binding, onCommit: @escaping () -> Void) -> some View {
        TextField("", text: text)
            .focused(focused)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.yy(size: 12, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(tint.accent)
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
            .frame(width: 44, height: 24)
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(focused.wrappedValue ? tint.fill : YYColor.line, lineWidth: focused.wrappedValue ? 1.2 : 0.8)
            )
            .onSubmit { onCommit() }
            .onChange(of: focused.wrappedValue) { _, isFocused in
                if !isFocused { onCommit() }
            }
    }

    private func commitRestInput() {
        let digits = restInputText.filter(\.isNumber)
        let parsed = Int(digits) ?? rest.intervalMinutes
        let clamped = RestReminderClock.clampMinutes(parsed)
        rest.intervalMinutes = clamped
        restInputText = "\(clamped)"
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(YYColor.line)
            .frame(height: 0.5)
            .padding(.horizontal, 14)
    }

    private func sleepMinutesLeft(_ player: Player, of minutes: Int) -> Int? {
        guard case .until(let date, let m) = player.sleep, m == minutes else { return nil }
        return max(1, Int((date.timeIntervalSinceNow / 60).rounded(.up)))
    }

    private func hapticSelection() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

// MARK: - Top Rest Reminder Floating Banner

struct RestReminderBanner: View {
    let paper: YYPaper
    var tint: YYTint = .standard
    let intervalMinutes: Int
    let onSnooze: () -> Void
    let onAcknowledge: () -> Void

    @State private var dragY: CGFloat = 0

    var body: some View {
        let accent = paper.isEink ? paper.ink : (paper.isDark ? tint.paperAccentDark : tint.paperAccentLight)
        let soft = paper.isEink ? paper.bg : accent.opacity(paper.isDark ? 0.18 : 0.12)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "cup.and.saucer")
                    .font(.yy(size: 13.5, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 30, height: 30)
                    .background(soft, in: Circle())
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("已连续阅读 \(intervalMinutes) 分钟，休息一下眼睛吧")
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(paper.ink)
                        .lineLimit(1)
                    Text("远眺片刻，或起身活动一下")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(paper.ink2)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            HStack(spacing: 6) {
                Spacer()
                Button(action: onSnooze) {
                    Text("再读 10 分")
                        .font(.yy(size: 12.5, weight: .medium))
                        .foregroundStyle(paper.ink2)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 32).contentShape(.rect)
                }
                paper.line.frame(width: 1, height: 13)
                Button(action: onAcknowledge) {
                    Text("知道了")
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 32).contentShape(.rect)
                }
            }
            .buttonStyle(YYPressStyle(scale: 0.96))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 396)
        .yyGlass(RoundedRectangle(cornerRadius: 16, style: .continuous), fill: paper.glass, line: paper.line, shadow: paper.isDark ? 0.42 : 0.12, liquid: !paper.isEink)
        .offset(y: YYMotion.reduce ? 0 : dragY)
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    guard !YYMotion.reduce else { return }
                    let dy = value.translation.height
                    dragY = dy > 0 ? (dy * 18) / (18 + dy) : dy
                }
                .onEnded { value in
                    if value.translation.height < -28 || value.predictedEndTranslation.height < -72 {
                        onAcknowledge()
                    } else {
                        withAnimation(YYMotion.tactile ?? YYMotion.quick) { dragY = 0 }
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("休息提醒"))
    }
}

// MARK: - Compact Reader Status Pill (Shown when any timer is active)

struct ReaderTimerStatusPill: View {
    let player: Player?
    var unit: String = String(localized: "章")
    let paper: YYPaper
    var tint: YYTint = .standard
    let action: () -> Void

    private let rest = RestReminderManager.shared

    var body: some View {
        let sleepOn = (player?.sleep ?? .off) != .off
        let sleepText = ReaderTimerSummary.sleepBadge(player: player, unit: unit)
        let restText = ReaderTimerSummary.restBadge(manager: rest, isSleepArmed: sleepOn)
        let accent = paper.isEink ? paper.ink : (paper.isDark ? tint.paperAccentDark : tint.paperAccentLight)
        let bg = paper.isEink ? paper.bg : accent.opacity(paper.isDark ? 0.18 : 0.11)

        if sleepText != nil || restText != nil {
            Button(action: action) {
                HStack(spacing: 5) {
                    if let sleepText {
                        HStack(spacing: 3) {
                            Image(systemName: "moon.zzz.fill")
                                .font(.yy(size: 10.5, weight: .medium))
                            Text(sleepText)
                                .font(.yy(size: 11, weight: .semibold))
                                .monospacedDigit()
                        }
                    }
                    if sleepText != nil, restText != nil {
                        Text(verbatim: "·")
                            .font(.yy(size: 11, weight: .bold))
                            .opacity(0.45)
                    }
                    if let restText {
                        HStack(spacing: 3) {
                            Image(systemName: "cup.and.saucer")
                                .font(.yy(size: 10.5, weight: .medium))
                            Text(restText)
                                .font(.yy(size: 11, weight: .semibold))
                                .monospacedDigit()
                        }
                    }
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(bg, in: Capsule())
                .overlay(Capsule().strokeBorder(paper.isEink ? paper.line : accent.opacity(0.24), lineWidth: 0.5))
                .contentShape(Capsule())
            }
            .buttonStyle(YYPressStyle(scale: 0.94))
            .help(String(localized: "定时：睡眠定时与休息提醒"))
            .accessibilityLabel(Text("定时"))
            .accessibilityValue(Text(ReaderTimerSummary.unifiedDetail(player: player, unit: unit, manager: rest)))
        }
    }
}
