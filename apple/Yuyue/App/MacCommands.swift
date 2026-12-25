#if os(macOS)
import SwiftUI

extension FocusedValues {
    /// The book in the front window, for the menu bar.
    @Entry var reader: ReaderModel?
}

/// 阅读 and 听书 in the menu bar: every shortcut of the book window, written next to what it
/// does. They act on the book in front and are greyed out without one.
struct ReaderCommands: Commands {
    @FocusedValue(\.reader) private var model
    private var shortcuts: ShortcutStore { .shared }

    var body: some Commands {
        // Observe `shortcuts.bindings` so menu-bar shortcut badges refresh immediately after edits.
        let _ = shortcuts.bindings
        CommandMenu("阅读") {
            // In the shelf window too.
            Button("搜索 / 问书伴") {
                if let model { model.quickSearchShown = true } else { NotificationCenter.default.post(name: .quickSearch, object: nil) }
            }
            .yyShortcut("quick_search")
            // 书架窗口: the sidebar on the left; a book's window: the notes on the right.
            Button("显示或收起侧栏") {
                if let model { model.togglePanel(.notes) } else { NotificationCenter.default.post(name: .toggleShelfSidebar, object: nil) }
            }
            .yyShortcut("toggle_sidebar")
            Divider()
            Group { reading }.disabled(model == nil)
        }
        CommandMenu("听书") {
            Group { listening }.disabled(model == nil)
        }
    }

    @ViewBuilder private var reading: some View {
        Button("目录") { model?.togglePanel(.toc) }
            .yyShortcut("toggle_toc")
        Button("书伴") { model?.togglePanel(.companion) }
            .yyShortcut("toggle_companion")
        Button(model?.translateShown == true ? String(localized: "收起译文") : String(localized: "译文对照")) {
            guard let model else { return }
            model.setTranslateShown(!model.translateShown)
        }
        .yyShortcut("toggle_translate")
        .disabled(model?.detail?.summary.format == .pdf)
        Divider()
        Button("书内搜索") { model?.startSearch() }
            .yyShortcut("book_search")
        Button("下一处") { model?.nextHit(forward: true) }
            .yyShortcut("search_next")
            .disabled(model?.hits.isEmpty ?? true)
        Button("上一处") { model?.nextHit(forward: false) }
            .yyShortcut("search_prev")
            .disabled(model?.hits.isEmpty ?? true)
        Divider()
        Button(model?.bookmarkHere != nil ? String(localized: "取消书签") : String(localized: "加书签")) { model?.toggleBookmark() }
            .yyShortcut("toggle_bookmark")
        Button("上一章") { model?.stepNavigableChapter(forward: false) }
            .yyShortcut("prev_chapter")
        Button("下一章") { model?.stepNavigableChapter(forward: true) }
            .yyShortcut("next_chapter")
        Button("跳到进度…") { model?.openProgressJump(editing: true) }
            .yyShortcut("jump_progress")
            .disabled(model?.detail?.summary.format == .podcast)
        Divider()
        Button("字号大一号") { model?.stepFont(1) }
            .yyShortcut("font_increase")
        Button("字号小一号") { model?.stepFont(-1) }
            .yyShortcut("font_decrease")
        Button(model?.immersive == true ? String(localized: "退出沉浸阅读") : String(localized: "沉浸阅读")) { model?.immersive.toggle() }
            .disabled(model == nil)
            .yyShortcut("toggle_immersive")
        Divider()
        Button("替换规则…") {
            model?.rulesFromSettings = false
            model?.rulesShown = true
        }
            .disabled(model?.detail?.summary.format == .pdf)
        Button("编码和目录…") { model?.txtShown = true }
            .disabled(model?.detail?.summary.format != .txt)
    }

    @ViewBuilder private var listening: some View {
        let playHint = shortcuts.displayLabel(for: "toggle_play")
        let playTitle = model?.isPlaying == true
            ? (playHint.isEmpty ? String(localized: "暂停") : String(localized: "暂停（\(playHint)）"))
            : (playHint.isEmpty ? String(localized: "朗读") : String(localized: "朗读（\(playHint)）"))
        // Plain single keys like Space are handled by the page so search fields stay unaffected;
        // modifier combos (when customized) bind directly on the menu item.
        Button(playTitle) { model?.togglePlay() }
            .yyShortcut("toggle_play")
        Button("上一句") { model?.stepSentence(forward: false) }
            .yyShortcut("prev_sentence")
        Button("下一句") { model?.stepSentence(forward: true) }
            .yyShortcut("next_sentence")
        Button("重播当前句") { model?.replayCurrentSentence() }
            .yyShortcut("replay_sentence")
            .disabled(model?.player?.spot == nil)
        Divider()
        if let player = model?.player {
            Picker("睡眠定时", selection: Binding(get: { SleepChoice(player.sleep) }, set: { player.sleep = $0.value })) {
                ForEach(SleepChoice.allCases) { Text($0.title).tag($0) }
            }
            Toggle("逐句模式", isOn: Binding(get: { player.stepMode }, set: { player.stepMode = $0 }))
        }
        if let model {
            Toggle("只听，隐藏原文", isOn: Binding(get: { model.listenOnly }, set: { model.listenOnly = $0 }))
        }
    }
}

/// The sleep timer's choices, for a menu.
enum SleepChoice: Int, CaseIterable, Identifiable {
    case off, sentence, chapter, m15, m30, m60

    var id: Int { rawValue }

    init(_ sleep: Player.Sleep) {
        switch sleep {
        case .off: self = .off
        case .sentence: self = .sentence
        case .chapter: self = .chapter
        case .until(_, let m): self = m <= 15 ? .m15 : m <= 30 ? .m30 : .m60
        }
    }

    var title: String {
        switch self {
        case .off: String(localized: "关")
        case .sentence: String(localized: "本句读完")
        case .chapter: String(localized: "本章结束")
        case .m15: String(localized: "15 分钟")
        case .m30: String(localized: "30 分钟")
        case .m60: String(localized: "60 分钟")
        }
    }

    var value: Player.Sleep {
        switch self {
        case .off: .off
        case .sentence: .sentence
        case .chapter: .chapter
        case .m15: .until(Date().addingTimeInterval(15 * 60), minutes: 15)
        case .m30: .until(Date().addingTimeInterval(30 * 60), minutes: 30)
        case .m60: .until(Date().addingTimeInterval(60 * 60), minutes: 60)
        }
    }
}
#endif
