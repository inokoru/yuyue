#if os(iOS)
import SwiftUI
import YuyueCore

/// 书伴 on the phone: the same talk as the Mac's panel, in a sheet over the
/// page. Half height to keep the page in sight; a 出处 tag turns the page underneath.
struct PhoneCompanion: View {
    let model: any CompanionHost
    var onClose: (() -> Void)? = nil
    @State private var draft = ""
    @State private var contextBookIDs: [String] = []
    @State private var shelfBooks: [BookSummary] = []
    @State private var settings = false
    @State private var modelPickerOpen = false
    @State private var slashManualOpen = false
    @State private var slashDismissedForDraft: String?
    @State private var mentionManualOpen = false
    @State private var mentionDismissedForDraft: String?
    @State private var undoSnapshot: [BookCompanion.Turn]? = nil
    @State private var undoToastMessage: String? = nil
    @State private var undoDismissTask: Task<Void, Never>? = nil
    @State private var promptTick = 0
    @State private var pickingThought = false
    @State private var pickedMessages: Set<BookCompanion.MessagePick> = []
    @State private var previewMerged = false
    @State private var expandedPrompts: Set<UUID> = []
    @State private var expandedContexts: Set<UUID> = []
    @State private var expandedWholeTurns: Set<UUID> = []
    @State private var scopeDetailOpen = false
    /// Measured height of the bottom composer block (including its vertical padding)
    /// so the slash menu floats just above it without competing
    /// with `chat` for VStack height when the keyboard is open.
    @State private var askHeight: CGFloat = 98
    @FocusState private var typing: Bool
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage("companion.provider") private var activeProviderID = ""
    private var tint: YYTint { YYTint.resolve(tintID) }
    private var companion: BookCompanion { model.companion }
    private var focus: CompanionFocus { .shared }

    private var mentionMatch: CompanionMention.Match? {
        guard mentionDismissedForDraft != draft else { return nil }
        return CompanionMention.activeQuery(in: draft)
    }

    private var mentionQuery: String? {
        if let m = mentionMatch { return m.query }
        return mentionManualOpen ? "" : nil
    }

    private var mentionMatches: [BookSummary] {
        guard let q = mentionQuery else { return [] }
        return CompanionMention.matching(q, books: allReadableBooks, currentBookID: model.bookID)
    }

    private var mentionMenuOpen: Bool { mentionQuery != nil }

    private var allReadableBooks: [BookSummary] {
        let base = shelfBooks.isEmpty ? (model.library?.books ?? []) : shelfBooks
        if let current = model.companionSummary, !base.contains(where: { $0.id == current.id }) {
            return [current] + base
        }
        return base
    }

    private var resolvedContextBooks: [BookSummary] {
        let lookup = Dictionary(uniqueKeysWithValues: allReadableBooks.map { ($0.id, $0) })
        return contextBookIDs.compactMap { id -> BookSummary? in
            if let hit = lookup[id] { return hit }
            if id == model.bookID { return model.companionSummary }
            return nil
        }
    }

    private var hasMultiBookContext: Bool {
        resolvedContextBooks.count > 1 || (resolvedContextBooks.count == 1 && resolvedContextBooks[0].id != model.bookID)
    }

    private var slashQuery: String? {
        guard !mentionMenuOpen else { return nil }
        if let q = CompanionCommand.slashQuery(in: draft) {
            return slashDismissedForDraft == draft ? nil : q
        }
        return slashManualOpen ? "" : nil
    }

    private var slashMatches: [CompanionCommand] {
        guard let q = slashQuery else { return [] }
        return CompanionCommand.matching(q)
    }

    private var slashMenuOpen: Bool { !slashMatches.isEmpty }
    @State private var lastCompanionFingerprint = CompanionFocus.defaultsFingerprint()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                mode.padding(.horizontal, 16).padding(.top, 8)
                chat
                if pickingThought {
                    pickBar
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 8)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if let quote = model.companionQuote {
                            quoted(quote).transition(.opacity)
                        }
                        input
                    }
                    .animation(YYMotion.layout, value: model.companionQuote != nil)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { askHeight = $0 }
                }
            }
            .overlay {
                ZStack(alignment: .bottom) {
                    if !pickingThought, mentionMenuOpen || slashMenuOpen {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture { dismissAllPickers() }
                        Group {
                            if mentionMenuOpen {
                                mentionCard
                            } else {
                                slashCard
                            }
                        }
                        .padding(.horizontal, 14)
                        .transition(YYMotion.reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, askHeight)
                .animation(YYMotion.quick, value: mentionMenuOpen || slashMenuOpen)
                .animation(YYMotion.quick, value: slashMatches.map(\.id))
                .animation(YYMotion.quick, value: mentionMatches.map(\.id))
            }
            .overlay(alignment: .bottom) {
                if let message = undoToastMessage, !pickingThought {
                    HStack(spacing: 10) {
                        Text(message)
                            .font(.yy(size: 12))
                            .foregroundStyle(YYColor.card)
                        if undoSnapshot != nil {
                            Button(String(localized: "撤销")) {
                                undoClearChat()
                            }
                            .font(.yy(size: 11.5, weight: .semibold))
                            .foregroundStyle(YYColor.card)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(YYColor.card.opacity(0.18), in: .capsule)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 13)
                    .padding(.trailing, undoSnapshot != nil ? 6 : 13)
                    .frame(height: 34)
                    .background(YYColor.t1, in: .capsule)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.18), radius: 12, y: 4)
                    .padding(.bottom, askHeight + 10)
                    .transition(YYMotion.reduce ? .opacity : .opacity.combined(with: .move(edge: .bottom)).combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(YYMotion.quick, value: undoToastMessage)
            .background(YYColor.bg)
            .navigationTitle(pickingThought ? (pickedMessages.isEmpty ? String(localized: "勾选要存的消息") : String(localized: "已选 \(pickedMessages.count) 条")) : String(localized: "书伴"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if pickingThought {
                        let all = allSelectablePicks
                        let allChosen = !all.isEmpty && pickedMessages == all
                        Button(allChosen ? String(localized: "取消全选") : String(localized: "全选")) {
                            withAnimation(YYMotion.quick) {
                                pickedMessages = allChosen ? [] : all
                                if allChosen { previewMerged = false }
                            }
                        }
                    } else {
                        Menu {
                            Button("多选存为想法", systemImage: "checklist") {
                                enterPicking()
                            }
                            .disabled(companion.turns.isEmpty)
                            Divider()
                            Button("清空对话", systemImage: "trash") { clearChatWithUndo() }.disabled(companion.turns.isEmpty)
                            Button("书伴设置", systemImage: "gearshape") { settings = true }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel(Text("更多"))
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if pickingThought {
                        Button("取消") { exitPicking() }
                    } else {
                        Button("完成") {
                            if let onClose { onClose() }
                            else if let rm = model as? ReaderModel { rm.panel = nil }
                        }
                    }
                }
            }
            .sheet(isPresented: $settings, onDismiss: { focus.reload() }) {
                NavigationStack {
                    PhoneCompanionSettings()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } } }
                }
            }
            .sheet(isPresented: $modelPickerOpen) {
                PhoneCompanionModelPicker(
                    openSettings: {
                        modelPickerOpen = false
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            settings = true
                        }
                    },
                    close: { modelPickerOpen = false }
                )
            }
        }
        .onChange(of: draft) { _, new in
            if slashDismissedForDraft != new { slashDismissedForDraft = nil }
            if mentionDismissedForDraft != new { mentionDismissedForDraft = nil }
            if CompanionMention.activeQuery(in: new) != nil {
                mentionManualOpen = false
                slashManualOpen = false
            } else if CompanionCommand.slashQuery(in: new) != nil {
                slashManualOpen = false
                mentionManualOpen = false
            } else if !new.isEmpty {
                slashManualOpen = false
                mentionManualOpen = false
            }
        }
        .onChange(of: model.bookID) { _, newID in
            contextBookIDs = [newID]
            refreshShelfBooks()
            companion.refreshCoverageSummary()
        }
        .onReceive(NotificationCenter.default.publisher(for: CompanionPrompts.changed)) { _ in
            promptTick &+= 1
            companion.refreshIncludeNotes()
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard).receive(on: RunLoop.main)) { _ in
            let next = CompanionFocus.defaultsFingerprint()
            if next != lastCompanionFingerprint {
                lastCompanionFingerprint = next
                focus.tick &+= 1
            }
        }
        .onAppear {
            if contextBookIDs.isEmpty {
                contextBookIDs = [model.bookID]
            }
            refreshShelfBooks()
            companion.refreshCoverageSummary()
        }
        .onDisappear {
            undoDismissTask?.cancel()
            model.clearCompanionSourceHighlight()
        }
    }

    private var mode: some View {
        let summary = companion.coverageSummary
        let scopeTitle: String = switch companion.scope {
        case .read:
            summary?.scopeLabel ?? String(localized: "仅限已读")
        case .wholeOnce:
            String(localized: "这次查全书 · 可能剧透")
        case .whole:
            String(localized: "全书 · 本书总是查全书")
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    Button {
                        companion.selectScope(.read)
                    } label: {
                        Label(String(localized: "仅限已读"), systemImage: companion.scope == .read ? "checkmark" : "book.closed")
                    }
                    Button {
                        companion.selectScope(.wholeOnce)
                    } label: {
                        Label(String(localized: "这次查全书（可能剧透）"), systemImage: companion.scope == .wholeOnce ? "checkmark" : "sparkles")
                    }
                    Button {
                        companion.selectScope(.whole)
                    } label: {
                        Label(String(localized: "本书总是查全书（可能剧透）"), systemImage: companion.scope == .whole ? "checkmark" : "book")
                    }
                    Divider()
                    Button {
                        companion.setIncludeNotes(!companion.includeNotes)
                    } label: {
                        Label(
                            String(localized: "查阅我的划线与想法"),
                            systemImage: companion.includeNotes ? "checkmark" : "pencil.and.outline"
                        )
                    }
                    if companion.scope == .read, let sum = summary, sum.coveredSections > 0 {
                        Divider()
                        Button(role: .destructive) {
                            companion.clearReadCoverage()
                        } label: {
                            Label(String(localized: "清除已读范围"), systemImage: "arrow.counterclockwise")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: companion.scope.isWhole ? "book" : "shield.lefthalf.filled")
                            .font(.yy(size: 12, weight: .semibold))
                            .foregroundStyle(companion.scope.isWhole ? YYColor.warn : tint.accent)
                        Text(scopeTitle)
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.down")
                            .font(.yy(size: 10, weight: .semibold))
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(companion.scope.isWhole ? YYColor.warn.opacity(0.12) : YYColor.inset, in: .capsule)
                    .overlay(Capsule().strokeBorder(companion.scope.isWhole ? YYColor.warn.opacity(0.35) : YYColor.line, lineWidth: 0.5))
                }

                if companion.strictTextOnly {
                    Text("只据原文")
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(YYColor.inset, in: .capsule)
                }

                Spacer(minLength: 4)

                if let sum = summary, !sum.sections.isEmpty, !companion.scope.isWhole {
                    Button {
                        withAnimation(YYMotion.quick) { scopeDetailOpen.toggle() }
                    } label: {
                        Text(scopeDetailOpen ? String(localized: "收起") : String(localized: "范围详情"))
                            .font(.yy(size: 12))
                            .foregroundStyle(YYColor.t3)
                    }
                    .buttonStyle(.plain)
                }

                if model.companionReturnSpot != nil {
                    Button {
                        model.returnFromCompanionSource()
                    } label: {
                        Label(String(localized: "返回提问处"), systemImage: "arrow.uturn.backward")
                            .font(.yy(size: 12, weight: .medium))
                            .foregroundStyle(tint.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if scopeDetailOpen, let sum = summary, !sum.sections.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "本机已确认可读区间（共 \(sum.coveredSections)/\(max(1, sum.totalSections)) 节）："))
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                    Text(sum.sections.prefix(6).map { $0.full ? $0.label : "\($0.label)（部分）" }.joined(separator: "、"))
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(YYColor.inset, in: .rect(cornerRadius: 10))
            }

            if let sum = summary, sum.hasConflict, !companion.scope.isWhole {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.yy(size: 12.5))
                        .foregroundStyle(YYColor.warn)
                    Text(String(localized: "设备间的阅读范围不同（当前仅开放交集）"))
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button(String(localized: "合并范围")) {
                        companion.mergeCoverageBranches(mode: "union")
                    }
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(tint.accent)
                    .buttonStyle(.plain)
                    .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(YYColor.warn.opacity(0.12), in: .rect(cornerRadius: 10))
            }

            if let sum = summary, sum.needsLegacyConfirm, !companion.scope.isWhole {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.yy(size: 12.5))
                        .foregroundStyle(YYColor.t2)
                    Text(String(localized: "检测到旧版阅读断点，尚未计入已读范围"))
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button(String(localized: "把开头到这里计入已读")) {
                        companion.confirmLegacyReadUpTo()
                    }
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(tint.accent)
                    .buttonStyle(.plain)
                    .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(YYColor.inset, in: .rect(cornerRadius: 10))
            }

            if let preview = companion.previewingSource {
                let isExternalBook = preview.bookID != nil && preview.bookID != model.bookID
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Label(preview.sectionLabel ?? (preview.page.map { String(localized: "第 \($0) 页") } ?? String(localized: "原文出处")),
                              systemImage: "quote.opening")
                            .font(.yy(size: 12, weight: .semibold))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if !isExternalBook {
                            Button(String(localized: "回听这一句")) {
                                companion.replaySourceAudio(preview)
                            }
                            .font(.yy(size: 12, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .buttonStyle(.plain)
                            Button(String(localized: "到原文")) {
                                companion.jumpToSource(preview)
                            }
                            .font(.yy(size: 12, weight: .semibold))
                            .foregroundStyle(YYPillLift.primaryInk(tint: tint, scheme: scheme))
                            .padding(.horizontal, 11)
                            .frame(height: 26)
                            .buttonStyle(YYPillChrome(role: .primary))
                        }
                        Button {
                            companion.previewingSource = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.yy(size: 11, weight: .bold))
                                .foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                    }
                    if let q = preview.quoteText, !q.isEmpty {
                        Text(q)
                            .font(YYUI.serif(13))
                            .foregroundStyle(YYColor.t1)
                            .lineSpacing(4)
                            .lineLimit(5)
                    }
                    if let note = preview.noteText, !note.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "pencil.line")
                                .font(.yy(size: 11, weight: .semibold))
                                .foregroundStyle(tint.accent)
                                .padding(.top, 2)
                            Text(String(localized: "你的想法：\(note)"))
                                .font(.yy(size: 12))
                                .foregroundStyle(YYColor.t2)
                                .lineSpacing(3)
                                .lineLimit(4)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(YYColor.inset, in: .rect(cornerRadius: 8))
                    }
                }
                .padding(10)
                .background(YYColor.card, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.accent.opacity(0.3), lineWidth: 0.7))
            }
        }
    }

    private var allSelectablePicks: Set<BookCompanion.MessagePick> {
        var out = Set<BookCompanion.MessagePick>()
        for turn in companion.turns {
            if !turn.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.insert(.init(turnID: turn.id, role: .question))
            }
            if turn.answer != nil {
                out.insert(.init(turnID: turn.id, role: .answer))
            }
        }
        return out
    }

    private func enterPicking(initial: BookCompanion.MessagePick? = nil) {
        typing = false
        dismissAllPickers()
        pickedMessages = initial.map { [$0] } ?? []
        previewMerged = false
        withAnimation(YYMotion.quick) { pickingThought = true }
    }

    private func exitPicking() {
        withAnimation(YYMotion.quick) {
            pickingThought = false
            previewMerged = false
            pickedMessages.removeAll()
        }
    }

    private func togglePick(_ pick: BookCompanion.MessagePick) {
        withAnimation(YYMotion.quick) {
            if pickedMessages.contains(pick) {
                pickedMessages.remove(pick)
                if pickedMessages.isEmpty { previewMerged = false }
            } else {
                pickedMessages.insert(pick)
            }
        }
    }

    private var pickBar: some View {
        let previewText = previewMerged && !pickedMessages.isEmpty
            ? BookCompanion.composedThought(from: companion.turns, picks: pickedMessages)
            : ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(localized: "可同时勾选你的提问与多条回答，合并存为 1 条想法"))
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !pickedMessages.isEmpty {
                    Button(previewMerged ? String(localized: "收起预览") : String(localized: "预览合并")) {
                        withAnimation(YYMotion.quick) { previewMerged.toggle() }
                    }
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(tint.accent)
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
            if !previewText.isEmpty {
                ScrollView {
                    Text(previewText)
                        .font(.yy(size: 13))
                        .lineSpacing(4)
                        .foregroundStyle(YYColor.t2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 124)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(YYColor.inset, in: .rect(cornerRadius: 12))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            HStack(spacing: 10) {
                Button(String(localized: "取消")) { exitPicking() }
                    .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                Spacer(minLength: 4)
                Button(pickedMessages.count > 1 ? String(localized: "合并存为想法 (\(pickedMessages.count))") : String(localized: "存为想法 (\(pickedMessages.count))")) {
                    if companion.saveThought(picks: pickedMessages) {
                        exitPicking()
                    }
                }
                .buttonStyle(YYButtonStyle(kind: .main, size: .small))
                .disabled(pickedMessages.isEmpty)
            }
        }
        .padding(12)
        .background(YYColor.card, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(YYColor.line, lineWidth: 0.5))
    }

    // MARK: Turns

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if companion.turns.isEmpty { welcome.transition(.opacity) }
                    ForEach(companion.turns) { turn in
                        VStack(alignment: .leading, spacing: 10) {
                            selectableMessage(pick: .init(turnID: turn.id, role: .question), enabled: pickingThought) {
                                bubble(turn)
                            }
                            selectableMessage(
                                pick: .init(turnID: turn.id, role: .answer),
                                enabled: pickingThought && turn.answer != nil
                            ) {
                                reply(turn).transition(.opacity)
                            }
                        }
                        // 正在翻阅原文… gives way to the answer (or the failure) with a fade.
                        .animation(YYMotion.standard, value: turn.answer != nil || turn.failed != nil)
                        .transition(.opacity)
                        .id(turn.id)
                    }
                }
                .animation(YYMotion.standard, value: companion.turns.map(\.id))
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: companion.turns.map(\.id)) {
                if let last = companion.turns.last { withAnimation(YYMotion.standard) { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onChange(of: companion.busy) {
                if let last = companion.turns.last { withAnimation(YYMotion.standard) { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
            .onChange(of: companion.turns.last?.streaming) {
                if let last = companion.turns.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var welcome: some View {
        let _ = focus.tick
        let _ = activeProviderID
        let config = CompanionConfig.current
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("读到哪儿问到哪儿").font(.yy(size: 15, weight: .semibold)).foregroundStyle(YYColor.t1)
                Text("回答标着出处，点一下就翻到那句；输入 @ 对照书架上的其他书，/ 使用快捷指令，也可将回答存进想法。")
                    .font(.yy(size: 14)).foregroundStyle(YYColor.t2).lineSpacing(3)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(YYColor.inset, in: .rect(cornerRadius: 16))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    starterPill(icon: "arrow.counterclockwise", title: String(localized: "回顾前情")) {
                        if let cmd = CompanionCommand.all.first(where: { $0.id == "recap" }) {
                            executeCommand(cmd, argument: "")
                        }
                    }
                    starterPill(icon: "person.2", title: String(localized: "人物关系")) {
                        if let cmd = CompanionCommand.all.first(where: { $0.id == "characters" }) {
                            executeCommand(cmd, argument: "")
                        }
                    }
                }
                HStack(spacing: 8) {
                    starterPill(icon: "books.vertical", title: String(localized: "多书对照")) {
                        insertAtTrigger()
                    }
                    starterPill(icon: "questionmark.bubble", title: String(localized: "考考我")) {
                        if let cmd = CompanionCommand.all.first(where: { $0.id == "quiz" }) {
                            executeCommand(cmd, argument: "")
                        }
                    }
                }
            }

            if !config.isReady {
                phoneSetupCard(config)
            }
        }
    }

    private func starterPill(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.yy(size: 12, weight: .medium))
                Text(title)
                    .font(.yy(size: 12.5, weight: .medium))
            }
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(YYColor.card, in: .capsule)
            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }

    private func phoneSetupCard(_ config: CompanionConfig) -> some View {
        let title: String = if config.isUnconfiguredFallback {
            String(localized: "添加 AI 服务商即可开始")
        } else if config.provider == .apple {
            String(localized: "开启或添加 AI 服务商")
        } else {
            String(localized: "完成 \(config.provider.title) 配置")
        }
        let subtitle: String = if config.isUnconfiguredFallback {
            String(localized: "支持 DeepSeek、通义千问、Claude、OpenAI、Ollama 等")
        } else if config.provider == .apple {
            Companion.appleAvailability ?? String(localized: "开启 Apple 智能，或添加其他服务商")
        } else {
            String(localized: "填入 API 密钥后即可开始问答")
        }
        return Button { settings = true } label: {
            HStack(spacing: 12) {
                if config.provider == .apple {
                    Image(systemName: "sparkles")
                        .font(.yy(size: 15, weight: .semibold))
                        .foregroundStyle(tint.accent)
                        .frame(width: 34, height: 34)
                        .background(tint.accentSoft, in: .rect(cornerRadius: 10))
                } else {
                    ServiceTile(mark: .provider(config.provider), size: 34)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.yy(size: 14.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.yy(size: 12.5))
                        .foregroundStyle(YYColor.t3)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 3) {
                    Text("去配置")
                        .font(.yy(size: 13, weight: .semibold))
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(tint.accent)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(YYColor.card, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(YYPressStyle(scale: 0.985))
    }

    @ViewBuilder
    private func selectableMessage<Content: View>(
        pick: BookCompanion.MessagePick,
        enabled: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if enabled {
            let selected = pickedMessages.contains(pick)
            Button { togglePick(pick) } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.yy(size: 18, weight: .medium))
                        .foregroundStyle(selected ? tint.accent : YYColor.t3)
                        .padding(.top, 6)
                    content()
                        .allowsHitTesting(false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(selected ? tint.accentSoft.opacity(0.45) : .clear, in: .rect(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(selected ? tint.accent.opacity(0.32) : .clear, lineWidth: 1)
                )
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            content()
        }
    }

    private func bubble(_ turn: BookCompanion.Turn) -> some View {
        let hasLong = turn.displayQuestion != nil || turn.question.count > 160
        let expanded = expandedPrompts.contains(turn.id)
        let shownText: String = if expanded {
            turn.question
        } else if let short = turn.displayQuestion {
            short
        } else if turn.question.count > 160 {
            String(turn.question.prefix(140)) + "…"
        } else {
            turn.question
        }
        let showBookRefs = turn.referencedBooks.count > 1
            || (turn.referencedBooks.count == 1 && turn.referencedBooks[0].id != model.bookID)
        return VStack(alignment: .trailing, spacing: 5) {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .leading, spacing: 6) {
                    if let quote = turn.quote, !quote.isEmpty {
                        Text(quote)
                            .font(YYUI.serif(13))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(2)
                            .padding(.leading, 8)
                            .overlay(alignment: .leading) { Rectangle().fill(tint.accent.opacity(0.8)).frame(width: 1.5) }
                    }
                    Text(shownText)
                        .font(.yy(size: 15))
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(YYColor.t1)
                        .textSelection(.enabled)
                    if hasLong {
                        Button {
                            withAnimation(YYMotion.quick) {
                                if expanded { expandedPrompts.remove(turn.id) } else { expandedPrompts.insert(turn.id) }
                            }
                        } label: {
                            Text(expanded ? String(localized: "收起完整提问") : String(localized: "查看完整提问（\(turn.question.count) 字）"))
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(tint.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background {
                    let bubbleShape = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 4, topTrailingRadius: 16)
                    bubbleShape
                        .fill(scheme == .dark ? YYColor.inset : YYColor.card)
                        .overlay(bubbleShape.strokeBorder(scheme == .dark ? Color.white.opacity(0.10) : YYColor.line, lineWidth: 1))
                }
            }
            if showBookRefs {
                let lookup = Dictionary(uniqueKeysWithValues: allReadableBooks.map { ($0.id, $0) })
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(turn.referencedBooks) { ref in
                            HStack(spacing: 5) {
                                if let summary = lookup[ref.id] {
                                    BookCover(book: summary, bleed: true)
                                        .frame(width: 13, height: 17)
                                        .clipShape(.rect(cornerRadius: 2))
                                } else {
                                    Image(systemName: "book.closed")
                                        .font(.yy(size: 10))
                                        .foregroundStyle(YYColor.t3)
                                }
                                Text(ref.title)
                                    .font(.yy(size: 11))
                                    .foregroundStyle(YYColor.t2)
                                    .lineLimit(1)
                                    .frame(maxWidth: 120, alignment: .leading)
                            }
                            .padding(.leading, 4)
                            .padding(.trailing, 7)
                            .frame(height: 22)
                            .background(YYColor.card, in: .rect(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(YYColor.line, lineWidth: 0.5))
                        }
                    }
                }
                .defaultScrollAnchor(.trailing)
            }
        }
    }

    @ViewBuilder private func reply(_ turn: BookCompanion.Turn) -> some View {
        if turn.collapsedWhole && !expandedWholeTurns.contains(turn.id), turn.answer != nil {
            Button {
                withAnimation(YYMotion.quick) { _ = expandedWholeTurns.insert(turn.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                        .font(.yy(size: 12))
                    Text(String(localized: "含全书内容 · 已在仅限已读模式折叠（点按查看）"))
                        .font(.yy(size: 12.5))
                }
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(YYColor.inset, in: .rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        } else if let answer = turn.answer {
            VStack(alignment: .leading, spacing: 8) {
                Text(cited(answer.text, sources: answer.sources))
                    .font(.yy(size: 15))
                    .lineSpacing(8)
                    .foregroundStyle(YYColor.t1)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        if let n = Int(url.host() ?? ""), let source = answer.sources[n] { companion.show(source) }
                        return .handled
                    })
                if let note = answer.coverageNote, !note.isEmpty {
                    Text(note)
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t3)
                }
                if answer.offerWholeOnce == true, !pickingThought {
                    Button {
                        companion.ask(turn.question, quote: turn.quote, scope: .wholeOnce, anchor: turn.anchor, displayQuestion: turn.displayQuestion)
                    } label: {
                        HStack(spacing: 6) {
                            Text(String(localized: "这次查全书 · 可能剧透"))
                                .font(.yy(size: 12.5, weight: .semibold))
                                .foregroundStyle(YYColor.t1)
                            Image(systemName: "exclamationmark.triangle")
                                .font(.yy(size: 11))
                                .foregroundStyle(YYColor.warn)
                        }
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(YYColor.card, in: .capsule)
                        .overlay(Capsule().strokeBorder(YYColor.line))
                    }
                    .buttonStyle(.plain)
                    .disabled(companion.busy)
                }
                if !pickingThought {
                    HStack(spacing: 8) {
                        saveThoughtButton(turn)
                        copyAnswerButton(answer)
                        multiPickButton(turn)
                        Spacer(minLength: 4)
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: turn.scope.isWhole ? "book" : "sparkle").font(.yy(size: 10))
                    Text(turn.scope.isWhole ? answer.label + String(localized: " · 用了全书") : answer.label)
                        .truncationMode(.middle)
                }
                .font(.yy(size: 11)).foregroundStyle(YYColor.t3)
                .lineLimit(1)
                if let ctx = answer.context, !pickingThought {
                    contextDisclosure(turnID: turn.id, context: ctx)
                }
            }
        } else if turn.incomplete {
            VStack(alignment: .leading, spacing: 6) {
                if let partial = turn.streaming, !partial.isEmpty {
                    Text(cited(partial, sources: [:], streaming: true))
                        .font(.yy(size: 15))
                        .lineSpacing(8)
                        .foregroundStyle(YYColor.t2)
                }
                HStack(spacing: 10) {
                    Label(String(localized: "已停止 · 未完成"), systemImage: "stop.circle")
                        .font(.yy(size: 12.5))
                        .foregroundStyle(YYColor.t3)
                    Button(String(localized: "重试")) {
                        companion.retry(turnID: turn.id)
                    }
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(tint.accent)
                    .buttonStyle(.plain)
                    .disabled(companion.busy)
                }
            }
        } else if let failed = turn.failed {
            VStack(alignment: .leading, spacing: 8) {
                Label(failed, systemImage: "exclamationmark.circle")
                    .font(.yy(size: 13)).foregroundStyle(YYColor.danger)
                HStack(spacing: 8) {
                    Button(String(localized: "重试")) {
                        companion.retry(turnID: turn.id)
                    }
                    .font(.yy(size: 13, weight: .medium)).foregroundStyle(tint.accent)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(YYColor.inset, in: .rect(cornerRadius: 9))
                    .buttonStyle(.plain)
                    .disabled(companion.busy)

                    if turn.modelUnavailable {
                        Button { modelPickerOpen = true } label: {
                            HStack(spacing: 6) {
                                Text("切换模型")
                                Image(systemName: "chevron.right").font(.yy(size: 11, weight: .semibold))
                            }
                            .font(.yy(size: 13, weight: .medium)).foregroundStyle(YYColor.t1)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(YYColor.inset, in: .rect(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                    } else if turn.id == companion.turns.last?.id, needsSetup(failed) {
                        Button { settings = true } label: {
                            HStack(spacing: 6) {
                                Text("前往「我的 › 书伴」")
                                Image(systemName: "chevron.right").font(.yy(size: 11, weight: .semibold))
                            }
                            .font(.yy(size: 13, weight: .medium)).foregroundStyle(YYColor.t1)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(YYColor.inset, in: .rect(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } else if let streaming = turn.streaming, !streaming.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(cited(streaming, sources: [:], streaming: true))
                    .font(.yy(size: 15))
                    .lineSpacing(8)
                    .foregroundStyle(YYColor.t1)
                    .textSelection(.enabled)
                if let status = turn.toolStatus, !status.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                        Text(status).font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView()
                Text(turn.toolStatus ?? (turn.thinking ? String(localized: "正在思考…") : String(localized: "正在生成回答…")))
                    .font(.yy(size: 13)).foregroundStyle(YYColor.t3)
            }
        }
    }

    private func saveThoughtButton(_ turn: BookCompanion.Turn) -> some View {
        let saved = turn.savedMarkID != nil
        return Button { companion.saveThought(for: turn.id) } label: {
            HStack(spacing: 4) {
                Image(systemName: saved ? "checkmark" : "square.and.pencil")
                    .font(.yy(size: 10.5, weight: .semibold))
                Text(saved ? String(localized: "已存想法") : String(localized: "存为想法"))
                    .font(.yy(size: 12, weight: saved ? .semibold : .medium))
            }
            .foregroundStyle(saved ? YYColor.ok : YYColor.t1)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(saved ? YYColor.ok.opacity(0.12) : YYColor.card, in: .capsule)
            .overlay(Capsule().strokeBorder(saved ? YYColor.ok.opacity(0.32) : YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
    }

    private func copyAnswerButton(_ answer: BookCompanion.Answer) -> some View {
        Button {
            UIPasteboard.general.string = BookCompanion.noteText(from: answer.text)
            model.show(Library.Toast(icon: "checkmark", title: String(localized: "已复制"), detail: ""))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.on.doc")
                    .font(.yy(size: 10, weight: .medium))
                Text(String(localized: "复制"))
                    .font(.yy(size: 12, weight: .medium))
            }
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(YYColor.card, in: .capsule)
            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
    }

    private func multiPickButton(_ turn: BookCompanion.Turn) -> some View {
        Button {
            enterPicking(initial: .init(turnID: turn.id, role: .answer))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "checklist")
                    .font(.yy(size: 10, weight: .medium))
                Text(String(localized: "多选"))
                    .font(.yy(size: 12, weight: .medium))
            }
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(YYColor.card, in: .capsule)
            .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
    }

    /// A failure only settings can mend: nothing set up, this device's own unavailable, a bad key.
    private func needsSetup(_ failed: String) -> Bool {
        !CompanionConfig.current.isReady || failed == CompanionError.badKey.errorDescription
            || failed == CompanionError.notReady.errorDescription || failed == Companion.appleAvailability
    }

    /// Renders Markdown (bold, lists, headings, inline code) and turns each `[n]` into a clickable `第 N 页` tag.
    private func cited(_ text: String, sources: [Int: BookCompanion.Source], streaming: Bool = false) -> AttributedString {
        var out = AttributedString()
        for segment in BookCompanion.richSegments(from: text, streaming: streaming) {
            switch segment {
            case .text(let s):
                out += AttributedString(s)
            case .bold(let s):
                var part = AttributedString(s)
                part.font = .yy(size: 15, weight: .semibold)
                out += part
            case .italic(let s):
                var part = AttributedString(s)
                part.font = .yy(size: 15).italic()
                out += part
            case .code(let s):
                var part = AttributedString(" \(s) ")
                part.font = .yy(size: 13.5, design: .monospaced)
                part.backgroundColor = YYColor.inset
                out += part
            case .strike(let s):
                var part = AttributedString(s)
                part.strikethroughStyle = .single
                part.foregroundColor = YYColor.t3
                out += part
            case .bullet:
                var dot = AttributedString("•\u{00A0}")
                dot.font = .yy(size: 15, weight: .bold)
                dot.foregroundColor = tint.accent
                out += dot
            case .quoteBar:
                var bar = AttributedString("▎\u{00A0}")
                bar.foregroundColor = YYColor.t3
                out += bar
            case .heading(let s):
                var part = AttributedString(s)
                part.font = .yy(size: 15.5, weight: .semibold)
                out += part
            case .citation(let n):
                if let source = sources[n] {
                    let place: String = if let bookTitle = source.bookTitle, let bid = source.bookID, bid != model.bookID {
                        "《\(bookTitle)》"
                    } else if let page = source.page {
                        String(localized: "第 \(page) 页")
                    } else {
                        String(localized: "出处")
                    }
                    let label = " " + place + (source.later == true ? String(localized: " · 未读") : "") + " "
                    var tag = AttributedString(label.replacingOccurrences(of: " ", with: "\u{00A0}"))
                    tag.font = .yy(size: 11, weight: .semibold)
                    if source.later == true, companion.shown != source {
                        tag.foregroundColor = tint.accent
                        tag.underlineStyle = Text.LineStyle(pattern: .dash, color: tint.accent)
                    } else {
                        tag.foregroundColor = companion.shown == source ? YYColor.card : tint.accent
                        tag.backgroundColor = companion.shown == source ? tint.accent : tint.accentSoft
                    }
                    tag.link = URL(string: "yuyue-cite://\(n)")
                    out += AttributedString(" ") + tag
                }
            case .newline:
                out += AttributedString("\n")
            }
        }
        return out
    }

    // MARK: Asking

    private func quoted(_ quote: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(quote)
                .font(YYUI.serif(13))
                .foregroundStyle(YYColor.t2)
                .lineLimit(2)
                .padding(.leading, 9)
                .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
            Spacer(minLength: 0)
            Button("不带这句", systemImage: "xmark") { model.clearCompanionQuote() }
                .labelStyle(.iconOnly)
                .font(.yy(size: 11, weight: .bold))
                .foregroundStyle(YYColor.t3)
                .buttonStyle(.plain)
        }
    }

    private func contextDisclosure(turnID: UUID, context: BookCompanion.ContextInfo) -> some View {
        let open = expandedContexts.contains(turnID)
        let summaryText = String(localized: "参考 \(context.excerptCount) 段（\(context.excerptChars) 字）· \(CompanionUsage.formatCount(context.totalInputTokens))↑ \(CompanionUsage.formatCount(context.outputTokens))↓\(context.estimated ? " 估" : "")")
        let scopeLabel = context.scope
        var detailParts: [String] = [scopeLabel]
        if let ranges = context.coveredRanges, !ranges.isEmpty { detailParts.append(ranges) }
        if let calls = context.toolCallsUsed, calls > 0 { detailParts.append(String(localized: "翻书 \(calls) 次")) }
        if context.excerptCount > 0 { detailParts.append(String(localized: "原文 \(context.excerptCount) 段 / \(context.excerptChars) 字")) }
        if let notes = context.noteCount, notes > 0 { detailParts.append(String(localized: "含想法 \(notes) 条")) }
        if context.quoteChars > 0 { detailParts.append(String(localized: "选文 \(context.quoteChars) 字")) }
        if context.historyTurns > 0 { detailParts.append(String(localized: "对话历史 \(context.historyTurns) 轮")) }
        if context.hasGlobalPrompt { detailParts.append(String(localized: "已附全局提示词")) }
        if context.cachedTokens > 0 { detailParts.append(String(localized: "提示词缓存命中 \(CompanionUsage.formatCount(context.cachedTokens))")) }
        let detailSummary = detailParts.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(YYMotion.quick) {
                    if open { expandedContexts.remove(turnID) } else { expandedContexts.insert(turnID) }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.yy(size: 10))
                    Text(summaryText)
                        .lineLimit(1)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.yy(size: 9.5, weight: .semibold))
                }
                .font(.yy(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(YYColor.inset, in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)

            if open {
                VStack(alignment: .leading, spacing: 8) {
                    Text(detailSummary)
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t2)
                        .fixedSize(horizontal: false, vertical: true)

                    if !context.excerpts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(context.excerpts) { ex in
                                Button {
                                    companion.show(BookCompanion.Source(
                                        section: ex.section,
                                        sentence: ex.sentence,
                                        page: ex.page,
                                        later: ex.later,
                                        sectionLabel: ex.chapter,
                                        quoteText: ex.text,
                                        markID: ex.markID,
                                        noteText: ex.noteText
                                    ))
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 5) {
                                            Text("[\(ex.index)]")
                                                .font(.yy(size: 11, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(tint.accent)
                                            if let ch = ex.chapter, !ch.isEmpty {
                                                Text(ch)
                                                    .font(.yy(size: 11, weight: .medium))
                                                    .foregroundStyle(YYColor.t2)
                                                    .lineLimit(1)
                                            }
                                            if let pg = ex.page {
                                                Text(String(localized: "第 \(pg) 页"))
                                                    .font(.yy(size: 11))
                                                    .foregroundStyle(YYColor.t3)
                                            }
                                            if ex.later == true {
                                                Text(String(localized: "未读"))
                                                    .font(.yy(size: 10.5, weight: .semibold))
                                                    .foregroundStyle(YYColor.warn)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        Text(ex.text)
                                            .font(YYUI.serif(12))
                                            .foregroundStyle(YYColor.t3)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        if let note = ex.noteText, !note.isEmpty {
                                            Text(String(localized: "想法：\(note)"))
                                                .font(.yy(size: 11))
                                                .foregroundStyle(tint.accent)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(YYColor.card, in: .rect(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(YYColor.inset, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(YYColor.line, lineWidth: 0.5))
            }
        }
    }

    private var mentionCard: some View {
        let currentBooks = mentionMatches.filter { $0.id == model.bookID }
        let otherBooks = mentionMatches.filter { $0.id != model.bookID }
        let query = mentionQuery ?? ""
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("添加对照书籍")
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
                Spacer(minLength: 4)
                Button {
                    if let match = mentionMatch, match.query.isEmpty {
                        draft = CompanionMention.removing(match, from: draft).text
                    }
                    dismissMentionMenu()
                } label: {
                    Image(systemName: "xmark")
                        .font(.yy(size: 11, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("关闭"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            if mentionMatches.isEmpty {
                Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? String(localized: "书架上暂时没有可对照的书籍")
                     : String(localized: "书架上没有找到「\(query.trimmingCharacters(in: .whitespacesAndNewlines))」"))
                    .font(.yy(size: 12.5))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .padding(.horizontal, 12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !currentBooks.isEmpty {
                            mentionSectionHeader(title: String(localized: "本书"), hint: String(localized: "选中后加入对照"))
                            ForEach(currentBooks) { book in
                                mentionBookRow(book, query: query)
                            }
                        }
                        if !otherBooks.isEmpty {
                            mentionSectionHeader(
                                title: String(localized: "书架"),
                                hint: currentBooks.isEmpty ? String(localized: "选中后加入对照") : nil
                            )
                            ForEach(otherBooks) { book in
                                mentionBookRow(book, query: query)
                            }
                        }
                    }
                    .padding(6)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 240)
            }
        }
        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
        .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.1), radius: 14, y: 6)
    }

    private func mentionSectionHeader(title: String, hint: String?) -> some View {
        HStack {
            Text(title)
                .font(.yy(size: 11, weight: .semibold))
                .foregroundStyle(YYColor.t3)
            Spacer(minLength: 4)
            if let hint {
                Text(hint)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func mentionBookRow(_ book: BookSummary, query: String) -> some View {
        let attached = contextBookIDs.contains(book.id)
        let pct = min(100, max(0, Int((book.progress * 100).rounded())))
        let status = (book.status == .finished || pct >= 100) ? String(localized: "已读完") : String(localized: "已读 \(pct)%")
        let author = book.authors.first ?? ""
        let sub = [author, status].filter { !$0.isEmpty }.joined(separator: " · ")

        return Button {
            pickMentionBook(book)
        } label: {
            HStack(spacing: 10) {
                BookCover(book: book, bleed: true)
                    .frame(width: 26, height: 35)
                    .clipShape(.rect(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(highlightedMention(book.title, query: query))
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(highlightedMention(sub, query: query))
                        .font(.yy(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if attached {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(tint.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .background(tint.accentSoft, in: .rect(cornerRadius: 6))
                } else {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(YYColor.line)
                            Capsule()
                                .fill(tint.accent.opacity(0.55))
                                .frame(width: g.size.width * CGFloat(pct) / 100.0)
                        }
                    }
                    .frame(width: 42, height: 3)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func highlightedMention(_ text: String, query: String) -> AttributedString {
        var attr = AttributedString(text)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let range = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return attr
        }
        if let lower = AttributedString.Index(range.lowerBound, within: attr),
           let upper = AttributedString.Index(range.upperBound, within: attr)
        {
            attr[lower ..< upper].foregroundColor = tint.accent
        }
        return attr
    }

    private var slashList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(slashMatches) { cmd in
                let disabled = companion.busy && cmd.category == .ask
                let isCurrentScope: Bool = {
                    if case .scope(let s) = cmd.action { return s == companion.scope }
                    return false
                }()
                Button {
                    if !disabled { executeCommand(cmd, argument: "") }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: cmd.icon)
                            .font(.yy(size: 14, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 28, height: 28)
                            .background(YYColor.inset, in: .rect(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(cmd.slashName)
                                    .font(.system(size: YYUI.s(13.5), weight: .semibold, design: .monospaced))
                                    .foregroundStyle(YYColor.t1)
                                    .fixedSize()
                                Text(cmd.title)
                                    .font(.yy(size: 13.5, weight: .medium))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                            }
                            Text(cmd.subtitle)
                                .font(.yy(size: 12))
                                .foregroundStyle(YYColor.t3)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if isCurrentScope {
                            Text("当前")
                                .font(.yy(size: 11, weight: .medium))
                                .foregroundStyle(tint.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(tint.accentSoft, in: .capsule)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                    .opacity(disabled ? 0.42 : 1)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
    }

    private var slashCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("指令")
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
                Spacer(minLength: 4)
                Button {
                    if draft == "/" || draft == "／" { draft = "" }
                    dismissSlashMenu()
                } label: {
                    Image(systemName: "xmark")
                        .font(.yy(size: 11, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("关闭"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            ViewThatFits(in: .vertical) {
                slashList
                ScrollView {
                    slashList
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxHeight: 220)
        }
        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
        .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.1), radius: 14, y: 6)
    }

    private var canSubmitDraft: Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let parsed = CompanionCommand.parse(draft), parsed.command.category == .control, parsed.argument.isEmpty {
            return true
        }
        return !companion.busy
    }

    private var composerPlaceholder: String {
        if resolvedContextBooks.count > 1 {
            return String(localized: "问问这几本书的异同…")
        }
        if companion.turns.isEmpty {
            return String(localized: "问问这本书… / 指令 · @ 加书对照")
        }
        return String(localized: "继续问… / 指令 · @ 加书")
    }

    private var input: some View {
        let _ = focus.tick
        let _ = activeProviderID
        let config = CompanionConfig.current
        let unconfigured = config.isUnconfiguredFallback
        let isApple = config.provider.kind == .apple
        let modelTitle: String = if unconfigured {
            String(localized: "配置模型")
        } else if isApple {
            String(localized: "Apple 智能")
        } else if config.model.isEmpty {
            String(localized: "选择模型…")
        } else {
            ModelNames.name(config.model)
        }
        let empty = !canSubmitDraft

        return VStack(alignment: .leading, spacing: 8) {
            if hasMultiBookContext {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if resolvedContextBooks.count > 1 {
                            Text(String(localized: "\(resolvedContextBooks.count) 本对照"))
                                .font(.yy(size: 11, weight: .medium))
                                .foregroundStyle(YYColor.t2)
                                .padding(.horizontal, 8)
                                .frame(height: 26)
                                .background(YYColor.inset, in: .rect(cornerRadius: 7))
                        }
                        ForEach(resolvedContextBooks) { book in
                            HStack(spacing: 5) {
                                BookCover(book: book, bleed: true)
                                    .frame(width: 15, height: 21)
                                    .clipShape(.rect(cornerRadius: 2.5))
                                Text(book.title)
                                    .font(.yy(size: 12, weight: .medium))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                                    .frame(maxWidth: 128, alignment: .leading)
                                Button {
                                    withAnimation(YYMotion.quick) {
                                        let remaining = contextBookIDs.filter { $0 != book.id }
                                        contextBookIDs = remaining.isEmpty ? [model.bookID] : remaining
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(YYColor.t3)
                                        .frame(width: 20, height: 20)
                                        .contentShape(.circle)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("移出书籍"))
                            }
                            .padding(.leading, 5)
                            .padding(.trailing, 4)
                            .frame(height: 30)
                            .background(YYColor.inset, in: .rect(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(YYColor.line, lineWidth: 0.5))
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            TextField(
                "",
                text: $draft,
                prompt: Text(composerPlaceholder),
                axis: .vertical
            )
            .font(.yy(size: 15.5))
            .lineLimit(1 ... 5)
            .focused($typing)
            .padding(.horizontal, 2)

            HStack(spacing: 5) {
                Button { toggleMentionMenu() } label: {
                    Text("@")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(mentionMenuOpen ? tint.accent : YYColor.t2)
                        .frame(width: 30, height: 30)
                        .background(mentionMenuOpen ? tint.accentSoft : .clear, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("提及书籍"))

                Button { toggleSlashMenu() } label: {
                    Text("/")
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(slashMenuOpen ? tint.accent : YYColor.t2)
                        .frame(width: 30, height: 30)
                        .background(slashMenuOpen ? tint.accentSoft : .clear, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("快捷指令"))

                Button {
                    typing = false
                    dismissAllPickers()
                    if unconfigured {
                        settings = true
                    } else {
                        modelPickerOpen = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        if unconfigured {
                            Image(systemName: "plus.circle.fill")
                                .font(.yy(size: 13.5, weight: .medium))
                                .foregroundStyle(tint.accent)
                        } else {
                            ServiceTile(mark: isApple ? .thisMac : .provider(config.provider), size: 17)
                        }
                        Text(modelTitle)
                            .font(.yy(size: 12, weight: .semibold))
                            .foregroundStyle(config.isReady ? YYColor.t1 : YYColor.t2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: unconfigured ? "chevron.right" : "chevron.up.chevron.down")
                            .font(.yy(size: 9, weight: .semibold))
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.leading, unconfigured ? 8 : 6)
                    .padding(.trailing, 9)
                    .frame(height: 30)
                    .background(YYColor.bg, in: .capsule)
                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                    .contentShape(.capsule)
                }
                .buttonStyle(YYPressStyle(scale: 0.97))
                .layoutPriority(-1)
                .accessibilityLabel(Text(unconfigured ? "配置模型" : "选择模型"))

                Spacer(minLength: 4)

                if !companion.busy {
                    OfflineVoiceMicButton(compact: true) { spoken in
                        if draft.isEmpty {
                            draft = spoken
                        } else {
                            draft += (draft.hasSuffix(" ") ? "" : " ") + spoken
                        }
                    }
                }

                if companion.busy {
                    Button { companion.stop() } label: {
                        Image(systemName: "stop.fill")
                            .font(.yy(size: 11, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 30, height: 30)
                            .background(YYColor.danger, in: .circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("停止"))
                } else {
                    Button { submitDraft() } label: {
                        Image(systemName: "arrow.up")
                            .font(.yy(size: 13.5, weight: .bold))
                            .foregroundStyle(YYColor.card)
                            .frame(width: 30, height: 30)
                            .background(YYColor.t1, in: .circle)
                            .opacity(empty ? 0.28 : 1)
                            .animation(YYMotion.quick, value: empty)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("发送"))
                    .allowsHitTesting(!empty)
                }
            }
            if companion.needsCloudDisclosure {
                Text(String(localized: "首次使用云端模型说明：发送时会将问题、当前对话记录、本轮引用的原文片段及获准查阅的划线与想法发给所选服务商。"))
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t3)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
        .animation(YYMotion.quick, value: hasMultiBookContext)
    }

    private func refreshShelfBooks() {
        if let libBooks = model.library?.books, !libBooks.isEmpty {
            shelfBooks = libBooks
        } else if let loaded = try? model.core.books() {
            shelfBooks = loaded
        }
    }

    private func dismissAllPickers() {
        dismissSlashMenu()
        dismissMentionMenu()
    }

    private func clearChatWithUndo() {
        guard !companion.turns.isEmpty || companion.busy else { return }
        let count = max(1, companion.turns.count)
        let snap = companion.clearWithUndo()
        if !snap.isEmpty {
            undoDismissTask?.cancel()
            undoSnapshot = snap
            undoToastMessage = String(localized: "已清空 \(count) 轮对话")
            undoDismissTask = Task {
                try? await Task.sleep(for: .seconds(5.0))
                guard !Task.isCancelled else { return }
                undoToastMessage = nil
                undoSnapshot = nil
            }
        }
    }

    private func undoClearChat() {
        guard let snap = undoSnapshot else { return }
        undoSnapshot = nil
        undoDismissTask?.cancel()
        undoToastMessage = nil
        companion.restore(turns: snap)
    }

    private func toggleMentionMenu() {
        slashManualOpen = false
        if mentionMenuOpen {
            if let match = mentionMatch, match.query.isEmpty {
                draft = CompanionMention.removing(match, from: draft).text
            }
            dismissMentionMenu()
            return
        }
        refreshShelfBooks()
        insertAtTrigger()
    }

    private func insertAtTrigger() {
        slashManualOpen = false
        mentionDismissedForDraft = nil
        refreshShelfBooks()
        let needsSpace = !draft.isEmpty && !(draft.last?.isWhitespace ?? false)
        draft += (needsSpace ? " " : "") + "@"
        typing = true
    }

    private func dismissMentionMenu() {
        mentionManualOpen = false
        if CompanionMention.activeQuery(in: draft) != nil {
            mentionDismissedForDraft = draft
        }
    }

    private func pickMentionBook(_ book: BookSummary) {
        if let match = mentionMatch {
            draft = CompanionMention.removing(match, from: draft).text
        }
        withAnimation(YYMotion.quick) {
            if let idx = contextBookIDs.firstIndex(of: book.id) {
                if book.id != model.bookID {
                    contextBookIDs.remove(at: idx)
                }
            } else {
                contextBookIDs.append(book.id)
            }
        }
        mentionManualOpen = false
        mentionDismissedForDraft = nil
        typing = true
    }

    private func toggleSlashMenu() {
        mentionManualOpen = false
        if slashMenuOpen {
            if draft == "/" || draft == "／" { draft = "" }
            dismissSlashMenu()
            return
        }
        slashDismissedForDraft = nil
        if draft.isEmpty {
            draft = "/"
        } else {
            slashManualOpen = true
        }
        typing = true
    }

    private func dismissSlashMenu() {
        slashManualOpen = false
        if CompanionCommand.slashQuery(in: draft) != nil {
            slashDismissedForDraft = draft
        }
    }

    private func submitDraft() {
        if let parsed = CompanionCommand.parse(draft) {
            executeCommand(parsed.command, argument: parsed.argument)
            return
        }
        send(draft)
    }

    private func executeCommand(_ command: CompanionCommand, argument: String) {
        let arg = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        switch command.action {
        case .recap, .chapter, .characters, .explain, .quote, .quiz, .notes, .custom:
            guard !companion.busy else { return }
            if let q = command.question(argument: arg, hasQuote: model.companionQuote != nil, chapterTitle: model.chapterTitle) {
                slashManualOpen = false
                slashDismissedForDraft = nil
                let display: String? = if case .custom = command.action {
                    arg.isEmpty ? command.title : "\(command.title)：\(arg)"
                } else {
                    nil
                }
                send(q, action: command.action, displayQuestion: display)
            }
        case .scope(let target):
            slashManualOpen = false
            slashDismissedForDraft = nil
            companion.selectScope(target)
            draft = ""
            if !arg.isEmpty, !companion.busy {
                let refs = resolvedContextBooks.map(BookCompanion.ReferencedBook.init(summary:))
                companion.ask(arg, quote: model.companionQuote, scope: target, anchor: model.companionAnchor, referencedBooks: refs)
                model.clearCompanionQuote()
            }
        case .model:
            slashManualOpen = false
            slashDismissedForDraft = nil
            draft = ""
            typing = false
            if CompanionConfig.current.isUnconfiguredFallback {
                settings = true
            } else {
                modelPickerOpen = true
            }
        case .settings:
            slashManualOpen = false
            slashDismissedForDraft = nil
            draft = ""
            typing = false
            settings = true
        case .clear:
            slashManualOpen = false
            slashDismissedForDraft = nil
            draft = ""
            clearChatWithUndo()
        }
    }

    private func send(_ text: String, action: CompanionCommand.Action? = nil, displayQuestion: String? = nil) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !companion.busy else { return }
        let refs = resolvedContextBooks.map(BookCompanion.ReferencedBook.init(summary:))
        companion.ask(
            q,
            quote: model.companionQuote,
            anchor: model.companionAnchor,
            action: action,
            displayQuestion: displayQuestion,
            referencedBooks: refs
        )
        draft = ""
        slashManualOpen = false
        slashDismissedForDraft = nil
        mentionManualOpen = false
        mentionDismissedForDraft = nil
        if contextBookIDs.count > 1 || (contextBookIDs.count == 1 && contextBookIDs[0] != model.bookID) {
            contextBookIDs = [model.bookID]
        }
        model.clearCompanionQuote()
    }
}

/// iOS quick model switcher for 书伴: search across all configured providers, filter by
/// ★ 常用收藏 / 🕘 最近用过 / provider / family, star favorites, or submit a custom model ID.
private struct PhoneCompanionModelPicker: View {
    enum Nav: Hashable {
        case starred
        case recent
        case provider(String)
    }

    let openSettings: () -> Void
    let close: () -> Void

    @State private var nav: Nav = .starred
    @State private var query = ""
    @State private var selectedFamily: String?
    @State private var livePools: [String: [String]] = [:]
    @State private var loadingProvider: String?
    @State private var starTick = 0
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    private var focus: CompanionFocus { .shared }

    private var allProviders: [CompanionProvider] {
        var out: [CompanionProvider] = Companion.isAppleSupported ? [.apple] : []
        var seen: Set<String> = Set(out.map(\.id))
        for p in CompanionProvider.added where seen.insert(p.id).inserted {
            out.append(p)
        }
        return out
    }

    private var readyProviders: [CompanionProvider] {
        allProviders.filter { CompanionConfig.saved($0).isConnected }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let _ = focus.tick
        let _ = starTick
        let current = CompanionConfig.current
        let starred = ModelNames.starredEntries(among: readyProviders)
        let recents = ModelNames.globalRecents(among: readyProviders)

        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 10)

                if trimmedQuery.isEmpty {
                    providerStrip(starredCount: starred.count, recentCount: recents.count)
                        .padding(.bottom, 8)
                }

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                modelListPane(current: current, starred: starred, recents: recents)
            }
            .background(YYColor.bg)
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("书伴设置") { openSettings() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { close() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(YYColor.bg)
        .onAppear {
            let initialStarred = ModelNames.starredEntries(among: readyProviders)
            if !initialStarred.isEmpty && current.isReady {
                nav = .starred
            } else if allProviders.contains(where: { $0.id == current.provider.id }) {
                nav = .provider(current.provider.id)
            } else if let first = allProviders.first {
                nav = .provider(first.id)
            } else {
                nav = .starred
            }
            Task { await warmPools() }
        }
        .onChange(of: nav) { _, next in
            selectedFamily = nil
            if case .provider(let pid) = next,
               let p = allProviders.first(where: { $0.id == pid }),
               p.kind != .apple,
               CompanionConfig.saved(p).isConnected {
                Task { await fetchModels(for: p, force: false) }
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.yy(size: 14, weight: .medium))
                .foregroundStyle(YYColor.t3)
            TextField("", text: $query, prompt: Text("搜模型名、ID 或缩写（如 co46 / dsr1）…"))
                .font(.yy(size: 14.5))
                .foregroundStyle(YYColor.t1)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .onSubmit { submitSearch() }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.yy(size: 15))
                        .foregroundStyle(YYColor.t3)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
    }

    private func providerStrip(starredCount: Int, recentCount: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                navChip(target: .starred, title: String(localized: "收藏"), count: starredCount > 0 ? "\(starredCount)" : nil) {
                    Image(systemName: "star.fill")
                        .font(.yy(size: 11))
                        .foregroundStyle(Color(red: 0.85, green: 0.57, blue: 0.15))
                }
                navChip(target: .recent, title: String(localized: "最近"), count: recentCount > 0 ? "\(recentCount)" : nil) {
                    Image(systemName: "clock")
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                }
                ForEach(allProviders) { p in
                    let cfg = CompanionConfig.saved(p)
                    navChip(
                        target: .provider(p.id),
                        title: p.title,
                        count: cfg.isConnected ? (p.kind == .apple ? nil : "\(pool(for: p).count)") : String(localized: "未配"),
                        dimmed: !cfg.isConnected
                    ) {
                        ServiceTile(mark: p.kind == .apple ? .thisMac : .provider(p), size: 17)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func navChip<Icon: View>(
        target: Nav,
        title: String,
        count: String?,
        dimmed: Bool = false,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        let selected = nav == target
        return Button {
            withAnimation(YYMotion.quick) { nav = target }
        } label: {
            HStack(spacing: 5) {
                icon()
                Text(title)
                    .font(.yy(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                if let count {
                    Text(count)
                        .font(.yy(size: 10.5).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                }
            }
            .opacity(dimmed ? 0.55 : 1)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(selected ? YYColor.card : YYColor.inset, in: .capsule)
            .overlay(Capsule().strokeBorder(selected ? tint.accent.opacity(0.45) : YYColor.line, lineWidth: selected ? 1 : 0.5))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func modelListPane(
        current: CompanionConfig,
        starred: [ModelNames.Entry],
        recents: [ModelNames.Entry]
    ) -> some View {
        if allProviders.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.yy(size: 22, weight: .medium))
                    .foregroundStyle(tint.accent)
                    .frame(width: 44, height: 44)
                    .background(tint.accentSoft, in: .rect(cornerRadius: 12))
                Text("尚未添加 AI 服务商")
                    .font(.yy(size: 15, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Text("支持 DeepSeek、通义千问、Claude、OpenAI、Ollama 等")
                    .font(.yy(size: 13))
                    .foregroundStyle(YYColor.t3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button(action: openSettings) {
                    HStack(spacing: 5) {
                        Text("去配置模型")
                        Image(systemName: "chevron.right").font(.yy(size: 10.5, weight: .semibold))
                    }
                    .font(.yy(size: 13.5, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(YYColor.card, in: .capsule)
                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if trimmedQuery.isEmpty, case .provider(let pid) = nav,
           let p = allProviders.first(where: { $0.id == pid }),
           !CompanionConfig.saved(p).isConnected {
            VStack(spacing: 12) {
                ServiceTile(mark: p.kind == .apple ? .thisMac : .provider(p), size: 36)
                Text(p.kind == .apple
                     ? (Companion.appleAvailability ?? String(localized: "Apple 智能暂不可用"))
                     : String(localized: "尚未填写 \(p.title) 的密钥"))
                    .font(.yy(size: 13.5))
                    .foregroundStyle(YYColor.t2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button("前往「我的 › 书伴」") { openSettings() }
                    .buttonStyle(YYButtonStyle(kind: .main, size: .small))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let state = resolvedEntries(starred: starred, recents: recents)
            VStack(spacing: 0) {
                if state.families.count > 1 || state.refreshTarget != nil {
                    HStack(spacing: 8) {
                        if state.families.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    familyChip(label: String(localized: "全部"), value: nil)
                                    ForEach(state.families, id: \.self) { fam in
                                        familyChip(label: fam, value: fam)
                                    }
                                }
                            }
                        } else {
                            Text(state.refreshTarget?.title ?? "")
                                .font(.yy(size: 12, weight: .semibold))
                                .foregroundStyle(YYColor.t2)
                            Spacer(minLength: 0)
                        }
                        if let p = state.refreshTarget, p.kind != .apple {
                            Button { Task { await fetchModels(for: p, force: true) } } label: {
                                Group {
                                    if loadingProvider == p.id {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                            .font(.yy(size: 13, weight: .medium))
                                            .foregroundStyle(YYColor.t2)
                                    }
                                }
                                .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .disabled(loadingProvider == p.id)
                            .accessibilityLabel(Text("刷新模型列表"))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                }

                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(state.entries) { entry in
                            modelRow(
                                entry: entry,
                                showProvider: state.showProvider,
                                isActive: isEntryActive(entry, current: current),
                                isStarred: ModelNames.isStarred(provider: entry.provider.id, model: entry.model)
                            )
                        }

                        if let customTarget = customIDTargetProvider,
                           !trimmedQuery.isEmpty,
                           !state.entries.contains(where: { $0.provider.id == customTarget.id && $0.model == trimmedQuery }) {
                            Button {
                                select(ModelNames.Entry(provider: customTarget, model: trimmedQuery))
                            } label: {
                                HStack(spacing: 8) {
                                    ServiceTile(mark: .provider(customTarget), size: 18)
                                    (Text(String(localized: "在 \(customTarget.title) 使用 ID："))
                                        .foregroundStyle(YYColor.t2)
                                     + Text(trimmedQuery)
                                        .font(.yy(size: 13, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(tint.accent))
                                        .font(.yy(size: 13))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Image(systemName: "return")
                                        .font(.yy(size: 12, weight: .semibold))
                                        .foregroundStyle(tint.accent)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(YYColor.line, style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
                                )
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }

                        if state.entries.isEmpty && trimmedQuery.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: nav == .starred ? "star" : "clock")
                                    .font(.yy(size: 24, weight: .light))
                                    .foregroundStyle(YYColor.t3)
                                Text(nav == .starred
                                     ? String(localized: "点模型右侧的 ★ 把常用模型收进这里")
                                     : String(localized: "切换过的模型会出现在这里"))
                                    .font(.yy(size: 13))
                                    .foregroundStyle(YYColor.t3)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 64)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private func modelRow(
        entry: ModelNames.Entry,
        showProvider: Bool,
        isActive: Bool,
        isStarred: Bool
    ) -> some View {
        let isApple = entry.provider.kind == .apple
        let displayName = isApple ? String(localized: "Apple 智能（本机）") : ModelNames.name(entry.model)
        let route = isApple ? nil : ModelNames.routeBadge(entry.model)
        let blurb = ModelNames.blurb(for: entry.model, providerID: entry.provider.id)
        let subtitle: String = {
            var parts: [String] = []
            if showProvider { parts.append(entry.provider.title) }
            if let blurb {
                parts.append(blurb)
            } else if !isApple, entry.model != displayName {
                parts.append(entry.model)
            }
            return parts.joined(separator: " · ")
        }()

        return HStack(spacing: 6) {
            Button { select(entry) } label: {
                HStack(spacing: 10) {
                    if showProvider {
                        ServiceTile(mark: isApple ? .thisMac : .provider(entry.provider), size: 22)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(displayName)
                                .font(.yy(size: 14, weight: .semibold))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(1)
                            if let route {
                                Text(route)
                                    .font(.yy(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(YYColor.t2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(YYColor.inset, in: .rect(cornerRadius: 4))
                                    .fixedSize()
                            }
                        }
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.yy(size: 11.5))
                                .foregroundStyle(YYColor.t3)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                ModelNames.toggleStar(provider: entry.provider.id, model: entry.model)
                starTick &+= 1
            } label: {
                Image(systemName: isStarred ? "star.fill" : "star")
                    .font(.yy(size: 13.5, weight: .medium))
                    .foregroundStyle(isStarred ? Color(red: 0.85, green: 0.57, blue: 0.15) : YYColor.t3.opacity(0.65))
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(isStarred ? "移出常用收藏" : "加入常用收藏"))

            if isActive {
                Image(systemName: "checkmark")
                    .font(.yy(size: 12.5, weight: .bold))
                    .foregroundStyle(tint.accent)
                    .frame(width: 18)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isActive ? tint.accentSoft.opacity(0.55) : YYColor.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isActive ? tint.accent.opacity(0.35) : YYColor.line, lineWidth: 0.5)
        )
    }

    private func familyChip(label: String, value: String?) -> some View {
        let on = selectedFamily == value
        return Button { selectedFamily = value } label: {
            Text(label)
                .font(.yy(size: 12, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? tint.accent : YYColor.t2)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(on ? tint.accentSoft : YYColor.inset, in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func pool(for provider: CompanionProvider) -> [String] {
        if let live = livePools[provider.id], !live.isEmpty {
            let saved = CompanionConfig.saved(provider).model
            if !saved.isEmpty && !live.contains(saved) {
                return [saved] + live
            }
            return live
        }
        return ModelNames.availablePool(for: provider)
    }

    private var customIDTargetProvider: CompanionProvider? {
        if case .provider(let pid) = nav,
           let p = readyProviders.first(where: { $0.id == pid && $0.kind != .apple }) {
            return p
        }
        let cur = CompanionConfig.current.provider
        if cur.kind != .apple, CompanionConfig.saved(cur).isConnected { return cur }
        return readyProviders.first(where: { $0.kind != .apple })
    }

    private func resolvedEntries(
        starred: [ModelNames.Entry],
        recents: [ModelNames.Entry]
    ) -> (entries: [ModelNames.Entry], families: [String], showProvider: Bool, refreshTarget: CompanionProvider?) {
        if !trimmedQuery.isEmpty {
            var hits: [ModelNames.Entry] = []
            for p in readyProviders {
                for m in pool(for: p) where ModelNames.matches(query: trimmedQuery, id: m, providerTitle: p.title) {
                    hits.append(ModelNames.Entry(provider: p, model: m))
                }
            }
            return (hits, [], true, nil)
        }
        switch nav {
        case .starred:
            return (starred, [], true, nil)
        case .recent:
            return (recents, [], true, nil)
        case .provider(let pid):
            guard let p = readyProviders.first(where: { $0.id == pid }) else {
                return ([], [], false, nil)
            }
            let models = pool(for: p)
            var seenFam = Set<String>()
            var fams: [String] = []
            for m in models {
                let f = ModelNames.family(of: m)
                if seenFam.insert(f).inserted { fams.append(f) }
            }
            let filtered = models.filter { selectedFamily == nil || ModelNames.family(of: $0) == selectedFamily }
            return (filtered.map { ModelNames.Entry(provider: p, model: $0) },
                    fams.count > 1 ? fams : [],
                    false,
                    p.kind == .apple ? nil : p)
        }
    }

    private func isEntryActive(_ entry: ModelNames.Entry, current: CompanionConfig) -> Bool {
        guard current.provider.id == entry.provider.id else { return false }
        if entry.provider.kind == .apple { return true }
        return current.model == entry.model
    }

    private func submitSearch() {
        guard !trimmedQuery.isEmpty else { return }
        let starred = ModelNames.starredEntries(among: readyProviders)
        let recents = ModelNames.globalRecents(among: readyProviders)
        let hits = resolvedEntries(starred: starred, recents: recents).entries
        if let first = hits.first {
            select(first)
        } else if let target = customIDTargetProvider {
            select(ModelNames.Entry(provider: target, model: trimmedQuery))
        }
    }

    private func select(_ entry: ModelNames.Entry) {
        let prev = CompanionConfig.current
        if prev.isReady {
            let prevModel = prev.provider.kind == .apple ? "apple-on-device" : prev.model
            ModelNames.recordGlobalRecent(provider: prev.provider.id, model: prevModel)
        }

        if entry.provider.kind == .apple {
            UserDefaults.standard.set(CompanionProvider.apple.id, forKey: "companion.provider")
            ModelNames.recordGlobalRecent(provider: CompanionProvider.apple.id, model: entry.model)
        } else {
            var next = CompanionConfig.saved(entry.provider)
            if !next.model.isEmpty && next.model != entry.model {
                ModelNames.used(next.model, provider: entry.provider.id)
            }
            next.model = entry.model
            CompanionConfig.current = next
            ModelNames.recordGlobalRecent(provider: entry.provider.id, model: entry.model)
        }
        focus.reload()
        close()
    }

    private func warmPools() async {
        for p in readyProviders where p.kind != .apple && ModelNames.cached(p.id).isEmpty {
            await fetchModels(for: p, force: false)
        }
    }

    private func fetchModels(for provider: CompanionProvider, force: Bool) async {
        guard provider.kind != .apple else { return }
        if !force, livePools[provider.id] != nil { return }
        let cfg = CompanionConfig.saved(provider)
        guard cfg.isConnected else { return }
        loadingProvider = provider.id
        defer { if loadingProvider == provider.id { loadingProvider = nil } }
        if let fetched = try? await Companion.models(cfg), !fetched.isEmpty {
            var ordered: [String] = []
            var seen = Set<String>()
            for r in ModelNames.resolvedRecommendations(for: provider.id, available: fetched) where seen.insert(r.id).inserted {
                ordered.append(r.id)
            }
            for m in fetched.sorted() where seen.insert(m).inserted {
                ordered.append(m)
            }
            livePools[provider.id] = ordered
        }
    }
}
#endif
