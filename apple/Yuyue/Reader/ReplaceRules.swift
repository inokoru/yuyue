import Observation
import SwiftUI
import YuyueCore

// MARK: - Draft Model

@Observable
final class ReplaceRuleDraft {
    let token = UUID()
    var rule: ReplaceRule
    var preview: RulePreview?
    var detail: BookDetail?
    let originalBook: String?

    init(rule: ReplaceRule) {
        self.rule = rule
        self.originalBook = rule.book
    }

    var isNew: Bool { rule.id.isEmpty }

    var canSave: Bool {
        !rule.find.isEmpty && preview?.error == nil
    }
}

private extension ReplaceRule {
    var displayTitle: String {
        let f = find.trimmingCharacters(in: .whitespacesAndNewlines)
        return f.isEmpty ? String(localized: "未命名规则") : f
    }

    var targetSummary: String {
        replace.isEmpty ? String(localized: "删除") : replace
    }

    func friendlyTitle(in presets: [CommonRule]) -> String {
        if let match = presets.first(where: { $0.rule.find == find && $0.rule.regex == regex }) {
            return match.title
        }
        let f = displayTitle
        return f.count > 22 ? String(f.prefix(20)) + "…" : f
    }
}

// MARK: - ReplaceRulesView (Two-Column Studio on macOS, Single-Sheet Navigation on iOS)

/// 替换规则: this book's rules and the ones for every book, each saying what
/// becomes what, marked 正则 and 只改朗读, with a switch to turn one off. They run from the top
/// down and can be dragged into another order. A book open in a window follows at once.
struct ReplaceRulesView: View {
    let core: YuyueCore
    let bookID: String
    let bookTitle: String
    /// ‹, when this sheet was opened from 排版. × still just closes.
    var back: (() -> Void)? = nil
    var done: (() -> Void)? = nil

    enum Scope: Hashable { case book, all }

    private enum Route {
        case list
        case edit(ReplaceRuleDraft)
        case common

        var isList: Bool {
            if case .list = self { return true }
            return false
        }

        var id: String {
            switch self {
            case .list: return "list"
            case .edit(let d): return "edit-\(d.token.uuidString)"
            case .common: return "common"
            }
        }
    }

    @Environment(\.colorScheme) private var scheme
    @State private var scope = Scope.book
    @State private var route: Route = .list
    @State private var goingForward = true
    @State private var editFromCommon = false
    @State private var mine: [ReplaceRule] = []
    @State private var shared: [ReplaceRule] = []
    @State private var failure: String?
    @State private var confirming: YYConfirm?
    @State private var toast: Library.Toast?
    #if os(macOS)
    @State private var macDraft: ReplaceRuleDraft?
    @State private var macShowsCommon = false
    @State private var saveFeedback = YYSaveFeedback()
    #else
    @State private var sheetDetent: PresentationDetent = .medium
    #endif

    private var rules: [ReplaceRule] { scope == .book ? mine : shared }

    private var activeBookTarget: String? {
        scope == .book ? bookID : nil
    }

    private var routeTransition: AnyTransition {
        if YYMotion.reduce { return .opacity }
        let dx: CGFloat = 18
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: goingForward ? dx : -dx)),
            removal: .opacity.combined(with: .offset(x: goingForward ? -dx : dx))
        )
    }

    private var activeNavTitle: String {
        switch route {
        case .list:
            return String(localized: "替换规则")
        case .edit(let draft):
            return draft.isNew ? String(localized: "新建替换规则") : String(localized: "编辑替换规则")
        case .common:
            return String(localized: "常用替换规则")
        }
    }

    var body: some View {
        let presets = core.commonReplaceRules()
        #if os(macOS)
        Group {
            if let done {
                macTwoColumnStudio(done: done, presets: presets)
                    .frame(width: YYUI.s(756), height: YYUI.s(600))
                    .background(YYColor.bg)
                    .paperWindow()
                    .background(MacPaperSize(width: YYUI.s(756), height: YYUI.s(600)))
                    .onAppear {
                        load()
                        syncMacSelection(reset: true)
                        applyDebugLaunchFlags()
                    }
                    .onChange(of: scope) {
                        syncMacSelection(reset: true)
                    }
            } else {
                singleColumnBody(presets: presets)
                    .onAppear {
                        load()
                        applyDebugLaunchFlags()
                    }
            }
        }
        .overlay(alignment: .top) { toastOverlay }
        .yyToastMotion(value: toast?.id)
        .yyConfirm($confirming)
        .yyNotice(String(localized: "保存失败"), message: failure ?? "",
                  isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }))
        #else
        singleColumnBody(presets: presets)
            .toolbar(done == nil ? .visible : .hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(activeNavTitle)
            .navigationBarBackButtonHidden(done == nil && !route.isList)
            .presentationDetents([.medium, .large], selection: $sheetDetent)
            .presentationDragIndicator(.visible)
            .toolbar {
                if done == nil {
                    if !route.isList {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                popFromSubpage()
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 14, weight: .semibold))
                                    Text(editFromCommon ? String(localized: "常用规则") : String(localized: "替换规则"))
                                }
                            }
                        }
                    } else {
                        ToolbarItem(placement: .primaryAction) {
                            Button("添加规则", systemImage: "plus") { openEditor(for: blank) }
                        }
                    }
                }
            }
            .overlay(alignment: .top) { toastOverlay }
            .yyToastMotion(value: toast?.id)
            .yyConfirm($confirming)
            .yyNotice(String(localized: "保存失败"), message: failure ?? "",
                      isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }))
            .onAppear {
                load()
                applyDebugLaunchFlags()
            }
        #endif
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast {
            UndoToast(
                toast: toast,
                undo: { undoToast() },
                dismiss: { self.toast = nil }
            )
            .padding(.top, 10)
            .transition(UndoToast.transition)
            .id(toast.id)
        }
    }

    private func applyDebugLaunchFlags() {
        #if DEBUG
        let d = UserDefaults.standard
        if d.bool(forKey: "debugRuleEdit") {
            #if os(macOS)
            if done != nil { startNewMacRule() } else { openEditor(for: blank) }
            #else
            openEditor(for: blank)
            #endif
        }
        if d.bool(forKey: "debugRulesCommon") {
            #if os(macOS)
            if done != nil { macShowsCommon = true } else { openCommon() }
            #else
            openCommon()
            #endif
        }
        #endif
    }

    // MARK: - Single-Column Body (iOS / Pushed Page)

    private func singleColumnBody(presets: [CommonRule]) -> some View {
        VStack(spacing: 0) {
            if let done {
                headerBand(done: done)
            }

            bodyBand(presets: presets)

            if let done {
                footerBand(done: done, presets: presets)
            } else if case .edit(let draft) = route {
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                editorFooter(draft: draft, presets: presets)
                    .background(YYColor.bg)
            }
        }
        .background(YYColor.bg)
    }

    @ViewBuilder
    private func headerBand(done: @escaping () -> Void) -> some View {
        let subtitle: String? = switch route {
        case .list, .edit:
            bookTitle
        case .common:
            scope == .book ? bookTitle : String(localized: "全部书")
        }
        let headerBack: (() -> Void)? = route.isList ? back : { popFromSubpage() }

        YYSheetHeader(
            title: activeNavTitle,
            subtitle: subtitle,
            back: headerBack,
            close: done
        )
        .padding(.leading, YYUI.s(headerBack == nil ? 20 : 14))
        .padding(.trailing, YYUI.s(16))
        .padding(.top, YYUI.sheetTop)
        .padding(.bottom, YYUI.s(8))
    }

    @ViewBuilder
    private func bodyBand(presets: [CommonRule]) -> some View {
        ZStack(alignment: .top) {
            switch route {
            case .list:
                rulesList(presets: presets)
                    .id("list")
                    .transition(routeTransition)
            case .edit(let draft):
                editorScroll(draft: draft)
                    .id(route.id)
                    .transition(routeTransition)
            case .common:
                commonScroll
                    .id("common")
                    .transition(routeTransition)
            }
        }
        .clipped()
    }

    @ViewBuilder
    private func footerBand(done: @escaping () -> Void, presets: [CommonRule]) -> some View {
        switch route {
        case .list:
            YYSheetFooter(
                extraTitle: String(localized: "＋ 常用规则"),
                extra: { openCommon() },
                primaryTitle: String(localized: "完成"),
                onPrimary: done
            )
        case .edit(let draft):
            editorFooter(draft: draft, presets: presets)
        case .common:
            YYSheetFooter(
                meta: String(localized: "点「使用」进入编辑详情，确认后再保存"),
                primaryTitle: String(localized: "返回列表"),
                onPrimary: { popToList() }
            )
        }
    }

    private func editorFooter(draft: ReplaceRuleDraft, presets: [CommonRule]) -> some View {
        HStack(spacing: YYUI.s(8)) {
            if !draft.isNew {
                Button("删除") {
                    confirmDelete(draft.rule, presets: presets) {
                        deleteDraft(draft, presets: presets)
                    }
                }
                .font(YYUI.font(12, .medium))
                .foregroundStyle(YYColor.danger)
                .buttonStyle(.plain)
            }
            Spacer(minLength: YYUI.s(8))
            Button("取消") {
                popFromSubpage()
            }
            .buttonStyle(YYButtonStyle(kind: .ghost))
            Button("保存") {
                saveDraft(draft)
            }
            .buttonStyle(YYButtonStyle(kind: .main, hint: macSaveHint))
            .disabled(!draft.canSave)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, YYUI.s(20))
        .padding(.top, YYUI.s(12))
        .padding(.bottom, YYUI.s(16))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var macSaveHint: String? {
        #if os(macOS)
        "⌘↩"
        #else
        nil
        #endif
    }

    // MARK: - Route Navigation Helpers

    private func openEditor(for rule: ReplaceRule, fromCommon: Bool = false) {
        let draft = ReplaceRuleDraft(rule: rule)
        editFromCommon = fromCommon
        goingForward = true
        #if os(iOS)
        sheetDetent = .large
        #endif
        withAnimation(YYMotion.standard) {
            route = .edit(draft)
        }
    }

    private func openCommon() {
        editFromCommon = false
        goingForward = true
        #if os(iOS)
        sheetDetent = .large
        #endif
        withAnimation(YYMotion.standard) {
            route = .common
        }
    }

    private func popFromSubpage() {
        if case .edit = route, editFromCommon {
            editFromCommon = false
            goingForward = false
            withAnimation(YYMotion.standard) {
                route = .common
            }
        } else {
            popToList()
        }
    }

    private func popToList() {
        editFromCommon = false
        goingForward = false
        withAnimation(YYMotion.standard) {
            route = .list
        }
    }

    // MARK: - Single-Column List & Scrolls

    @ViewBuilder
    private func rulesList(presets: [CommonRule]) -> some View {
        let rows = VStack(alignment: .leading, spacing: 0) {
            YYSegments(
                items: [(Scope.book, String(localized: "这本书")), (Scope.all, String(localized: "全部书"))],
                selection: $scope,
                counts: [.book: mine.count, .all: shared.count]
            )
            .padding(.top, YYUI.s(6))
            .padding(.bottom, YYUI.s(12))

            YYGroup {
                if rules.isEmpty {
                    Text(scope == .book ? String(localized: "这本书还没有自己的规则") : String(localized: "还没有用于全部书的规则"))
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                        .frame(minHeight: YYUI.s(44))
                }
                ForEach(rules, id: \.id) { rule in
                    RuleRow(
                        rule: rule,
                        title: rule.friendlyTitle(in: presets),
                        dark: scheme == .dark,
                        toggle: { on in setEnabled(rule, on) },
                        edit: { openEditor(for: rule) },
                        moveUp: rules.first?.id == rule.id ? nil : { moveRelative(rule, delta: -1) },
                        moveDown: rules.last?.id == rule.id ? nil : { moveRelative(rule, delta: 1) },
                        remove: {
                            confirmDelete(rule, presets: presets) {
                                if let i = rules.firstIndex(where: { $0.id == rule.id }) {
                                    delete(IndexSet(integer: i), presets: presets)
                                }
                            }
                        }
                    )
                    .draggable(rule.id)
                    .dropDestination(for: String.self) { ids, _ in
                        guard let id = ids.first,
                              let from = rules.firstIndex(where: { $0.id == id }),
                              let to = rules.firstIndex(where: { $0.id == rule.id }),
                              from != to else { return false }
                        move(IndexSet(integer: from), to > from ? to + 1 : to)
                        return true
                    }
                }
                if showsInlineAdd {
                    Button { openEditor(for: blank) } label: {
                        HStack(spacing: YYUI.s(6)) {
                            Image(systemName: "plus")
                            Text("添加一条规则")
                        }
                        .font(YYUI.font(11.5, .medium))
                        .foregroundStyle(YYTint.standard.accent)
                        .frame(maxWidth: .infinity, minHeight: YYUI.s(38), alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }

            if done == nil || (scope == .book && !shared.isEmpty) {
                YYGroup {
                    if done == nil {
                        Button { openCommon() } label: {
                            YYRow(String(localized: "从常用规则里挑"), icon: "slider.horizontal.3", value: String(localized: "网址水印、多余空行…"), chevron: true)
                        }
                        .buttonStyle(.plain)
                    }
                    if scope == .book, !shared.isEmpty {
                        Button { scope = .all } label: {
                            YYRow(String(localized: "全部书的 \(shared.count) 条也在生效"), icon: "square.stack.3d.up", value: String(localized: "看看"), chevron: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, YYUI.s(12))
            }

            YYNote(String(localized: "规则从上往下依次执行，按住一条可以拖动顺序。只改朗读的规则不动屏幕上的字，只改读出来的音。"))
        }

        YYPage { rows }
    }

    private func editorScroll(draft: ReplaceRuleDraft) -> some View {
        ScrollView {
            ReplaceRuleEditorForm(core: core, bookID: bookID, draft: draft)
                .padding(.horizontal, YYUI.s(20))
                .padding(.top, YYUI.s(6))
                .padding(.bottom, YYUI.s(12))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var commonScroll: some View {
        ScrollView {
            commonList
                .padding(.horizontal, YYUI.s(20))
                .padding(.top, YYUI.s(6))
                .padding(.bottom, YYUI.s(8))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var showsInlineAdd: Bool {
        #if os(iOS)
        done != nil
        #else
        true
        #endif
    }

    private var blank: ReplaceRule {
        ReplaceRule(
            id: "",
            book: activeBookTarget,
            find: "",
            replace: "",
            regex: false,
            speechOnly: false,
            enabled: true,
            order: 0
        )
    }

    // MARK: - Persistence & Undo

    private func load() {
        mine = (try? core.replaceRules(book: bookID)) ?? []
        shared = (try? core.replaceRules(book: nil)) ?? []
    }

    private func changed(_ book: String?) {
        load()
        NotificationCenter.default.post(name: .replaceRulesChanged, object: book)
    }

    private func run(_ book: String?, _ work: () throws -> Void) {
        do {
            try work()
        } catch {
            failure = Library.message(for: error)
        }
        changed(book)
    }

    private func saveDraft(_ draft: ReplaceRuleDraft) {
        do {
            let saved = try core.saveReplaceRule(rule: draft.rule)
            if !draft.isNew, draft.originalBook != saved.book {
                NotificationCenter.default.post(name: .replaceRulesChanged, object: draft.originalBook)
            }
            let targetScope: Scope = saved.book != nil ? .book : .all
            if scope != targetScope { scope = targetScope }
            changed(saved.book)
            popToList()
        } catch let CoreError.Invalid(message) {
            failure = message
        } catch {
            failure = Library.message(for: error)
        }
    }

    private func confirmDelete(_ rule: ReplaceRule, presets: [CommonRule], perform: @escaping () -> Void) {
        let name = rule.friendlyTitle(in: presets)
        confirming = YYConfirm(
            title: String(localized: "删除「\(name)」？"),
            message: String(localized: "删除后，正文显示与朗读内容将恢复原样。"),
            button: String(localized: "删除"),
            action: perform
        )
    }

    private func deleteDraft(_ draft: ReplaceRuleDraft, presets: [CommonRule]) {
        let gone = draft.rule
        do {
            try core.deleteReplaceRule(id: gone.id)
            changed(gone.book)
            showUndoToast([gone], presets: presets)
            popToList()
        } catch {
            failure = Library.message(for: error)
        }
    }

    private func setEnabled(_ rule: ReplaceRule, _ on: Bool) {
        run(rule.book) { try core.setReplaceRuleEnabled(id: rule.id, enabled: on) }
    }

    private func delete(_ offsets: IndexSet, presets: [CommonRule]) {
        let gone = offsets.map { rules[$0] }
        withAnimation(YYMotion.layout) {
            run(activeBookTarget) {
                for rule in gone { try core.deleteReplaceRule(id: rule.id) }
            }
        }
        showUndoToast(gone, presets: presets)
    }

    private func showUndoToast(_ gone: [ReplaceRule], presets: [CommonRule]) {
        guard !gone.isEmpty else { return }
        let title = gone.count == 1
            ? String(localized: "已删除“\(gone[0].friendlyTitle(in: presets))”")
            : String(localized: "已删除 \(gone.count) 条规则")
        let next = Library.Toast(icon: "trash", danger: true, title: title, detail: "") {
            withAnimation(YYMotion.layout) {
                run(gone.first?.book) {
                    for rule in gone { try core.restoreReplaceRule(id: rule.id) }
                }
                #if os(macOS)
                if let first = gone.first,
                   let restored = (mine + shared).first(where: { $0.id == first.id }) {
                    selectMacRule(restored)
                }
                #endif
            }
        }
        toast = next
        Task {
            await Library.waitToast(next)
            if toast?.id == next.id { toast = nil }
        }
    }

    private func undoToast() {
        guard let current = toast else { return }
        toast = nil
        current.undo?()
    }

    private func moveRelative(_ rule: ReplaceRule, delta: Int) {
        guard let from = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        let to = from + delta
        guard rules.indices.contains(to) else { return }
        move(IndexSet(integer: from), delta > 0 ? to + 1 : to)
    }

    /// Gives the moved rule an order between its new neighbours.
    private func move(_ from: IndexSet, _ to: Int) {
        var list = rules
        list.move(fromOffsets: from, toOffset: to)
        guard let moved = from.first.map({ rules[$0] }), let i = list.firstIndex(where: { $0.id == moved.id }) else { return }
        let before = i > 0 ? list[i - 1].order : nil
        let after = i < list.count - 1 ? list[i + 1].order : nil
        let order = switch (before, after) {
        case let (b?, a?): (b + a) / 2
        case let (b?, nil): b + 1
        case let (nil, a?): a - 1
        case (nil, nil): moved.order
        }
        if scope == .book { mine = list } else { shared = list }
        run(moved.book) { try core.moveReplaceRule(id: moved.id, order: order) }
    }

    // MARK: 常用替换规则 (Shared between iOS & macOS Right Column)

    private var commonList: some View {
        let dark = scheme == .dark
        return YYGroup {
            ForEach(core.commonReplaceRules(), id: \.title) { c in
                let existingRule = rules.first { $0.find == c.rule.find && $0.regex == c.rule.regex }
                let added = existingRule != nil
                HStack(spacing: YYUI.s(10)) {
                    ReplaceRuleBadge(rule: c.rule, dark: dark)
                    VStack(alignment: .leading, spacing: YYUI.s(3)) {
                        HStack(spacing: YYUI.s(5)) {
                            Text(c.title)
                                .font(YYUI.font(12, .semibold))
                                .foregroundStyle(YYColor.t1)
                            if c.rule.regex { YYTag(text: String(localized: "正则")) }
                            if c.rule.speechOnly { YYTag(text: String(localized: "只改朗读"), icon: "ear") }
                        }
                        Text(c.detail)
                            .font(YYUI.font(10.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(2)
                        HStack(spacing: YYUI.s(4)) {
                            Text(c.rule.find)
                                .font(c.rule.regex ? YYUI.font(10, design: .monospaced) : YYUI.font(10.5))
                                .foregroundStyle(YYColor.t2)
                                .lineLimit(1)
                            Image(systemName: "arrow.right")
                                .font(YYUI.font(8.5, .semibold))
                                .foregroundStyle(YYColor.t3)
                            Text(c.rule.targetSummary)
                                .font(YYUI.font(10.5, .medium))
                                .foregroundStyle(YYTint.standard.accent)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    Button(added ? String(localized: "已使用") : String(localized: "使用")) {
                        useCommonRule(c, existing: existingRule)
                    }
                    .buttonStyle(YYButtonStyle(kind: added ? .plain : .card, size: .small, ink: added ? YYColor.t3 : nil))
                }
                .padding(.vertical, YYUI.s(10))
                .contentShape(.rect)
                .onTapGesture {
                    useCommonRule(c, existing: existingRule)
                }
            }
        }
    }

    private func useCommonRule(_ c: CommonRule, existing: ReplaceRule?) {
        let target: ReplaceRule
        if let existing {
            target = existing
        } else {
            var rule = c.rule
            rule.id = ""
            rule.book = activeBookTarget
            target = rule
        }
        #if os(macOS)
        if done != nil {
            withAnimation(YYMotion.quick) {
                saveFeedback.reset()
                macShowsCommon = false
                macDraft = ReplaceRuleDraft(rule: target)
            }
            return
        }
        #endif
        openEditor(for: target, fromCommon: true)
    }

    #if os(macOS)
    // MARK: - macOS Two-Column Desktop Studio (Aligned with ColorRulesView)

    private func macTwoColumnStudio(done: @escaping () -> Void, presets: [CommonRule]) -> some View {
        HStack(spacing: 0) {
            macLeftColumn(presets: presets)
                .frame(width: YYUI.s(268))
                .background(YYColor.bg)

            Rectangle()
                .fill(YYColor.line)
                .frame(width: 0.5)

            macRightColumn(done: done, presets: presets)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(YYColor.bg)
        }
    }

    private func macLeftColumn(presets: [CommonRule]) -> some View {
        let dark = scheme == .dark
        let activeID = macDraft?.rule.id
        let isCreating = !macShowsCommon && macDraft?.isNew == true

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: YYUI.s(6)) {
                if let back {
                    Button(action: back) {
                        Image(systemName: "chevron.left")
                            .font(YYUI.font(12, .semibold))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: YYUI.s(24), height: YYUI.s(24))
                            .contentShape(Rectangle().inset(by: -4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                }
                Text("替换规则")
                    .font(YYUI.font(14.5, .semibold))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 4)
                Button {
                    startNewMacRule()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("新建")
                    }
                }
                .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                .disabled(isCreating)
            }
            .frame(height: YYUI.s(50))
            .padding(.leading, YYUI.s(back == nil ? 14 : 10))
            .padding(.trailing, YYUI.s(14))

            YYSegments(
                items: [(Scope.book, String(localized: "这本书")), (Scope.all, String(localized: "全部书"))],
                selection: $scope,
                counts: [.book: mine.count, .all: shared.count]
            )
            .padding(.horizontal, YYUI.s(12))
            .padding(.bottom, YYUI.s(10))

            ScrollView {
                VStack(alignment: .leading, spacing: YYUI.s(6)) {
                    if isCreating, let draft = macDraft {
                        MacPendingReplaceRuleRow(rule: draft.rule, dark: dark)
                    }

                    if rules.isEmpty && !isCreating {
                        Text("从右侧常用替换规则点「＋ 加上」，或点右上角「新建」自定义。")
                            .font(YYUI.font(11))
                            .foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, YYUI.s(6))
                            .padding(.vertical, YYUI.s(8))
                    } else {
                        ForEach(rules, id: \.id) { rule in
                            MacReplaceRuleListItem(
                                rule: rule,
                                title: rule.friendlyTitle(in: presets),
                                dark: dark,
                                selected: !macShowsCommon && !isCreating && activeID == rule.id,
                                select: { selectMacRule(rule) },
                                toggle: { on in setMacEnabled(rule, on) },
                                moveUp: rules.first?.id == rule.id ? nil : { moveMacRelative(rule, delta: -1) },
                                moveDown: rules.last?.id == rule.id ? nil : { moveMacRelative(rule, delta: 1) },
                                remove: {
                                    confirmDelete(rule, presets: presets) {
                                        removeMacRule(rule, presets: presets)
                                    }
                                }
                            )
                            .draggable(rule.id)
                            .dropDestination(for: String.self) { ids, _ in
                                guard let id = ids.first,
                                      let from = rules.firstIndex(where: { $0.id == id }),
                                      let to = rules.firstIndex(where: { $0.id == rule.id }),
                                      from != to else { return false }
                                moveMac(IndexSet(integer: from), to > from ? to + 1 : to)
                                return true
                            }
                        }
                    }

                    if scope == .book, !shared.isEmpty {
                        Button { scope = .all } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "square.stack.3d.up")
                                    .font(.system(size: 10.5))
                                Text("全部书的 \(shared.count) 条也在生效")
                                    .font(YYUI.font(10.5))
                                Spacer(minLength: 2)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(YYColor.t2)
                            .padding(.horizontal, YYUI.s(9))
                            .padding(.vertical, YYUI.s(7))
                            .background(YYColor.inset.opacity(0.65), in: RoundedRectangle(cornerRadius: YYUI.s(8), style: .continuous))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, YYUI.s(6))
                    }

                    if !rules.isEmpty {
                        Text("规则从上往下依次执行，可拖动调整顺序；只改朗读的规则不动屏幕上的字。")
                            .font(YYUI.font(10))
                            .foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, YYUI.s(4))
                            .padding(.top, YYUI.s(6))
                    }
                }
                .padding(.horizontal, YYUI.s(10))
                .padding(.bottom, YYUI.s(14))
            }
            .scrollIndicators(.hidden)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            Button(String(localized: "＋ 常用规则")) {
                withAnimation(YYMotion.quick) {
                    saveFeedback.reset()
                    macShowsCommon = true
                }
            }
            .buttonStyle(YYButtonStyle(kind: macShowsCommon ? .main : .raised, wide: true))
            .padding(.horizontal, YYUI.s(14))
            .padding(.vertical, YYUI.s(11))
            .background(YYColor.bg)
        }
    }

    @ViewBuilder
    private func macRightColumn(done: @escaping () -> Void, presets: [CommonRule]) -> some View {
        if macShowsCommon {
            macCommonRightColumn(done: done)
        } else if let draft = macDraft {
            macRightColumnContent(draft: draft, done: done, presets: presets)
        } else {
            Color.clear
        }
    }

    private func macCommonRightColumn(done: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: YYUI.s(8)) {
                HStack(alignment: .firstTextBaseline, spacing: YYUI.s(8)) {
                    Text(scope == .book ? String(localized: "加到这本书") : String(localized: "加到全部书"))
                        .font(YYUI.font(14.5, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text("常用替换规则")
                        .font(YYUI.font(12))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                Spacer(minLength: YYUI.s(8))
                Button(action: done) {
                    Image(systemName: "xmark")
                        .font(YYUI.font(10, .bold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(26), height: YYUI.s(26))
                        .background(YYColor.inset, in: .circle)
                        .contentShape(Circle().inset(by: -6))
                }
                .buttonStyle(YYPressStyle(scale: 0.94))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭")
            }
            .frame(height: YYUI.s(50))
            .padding(.horizontal, YYUI.s(18))

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            ScrollView {
                commonList
                    .padding(.horizontal, YYUI.s(18))
                    .padding(.top, YYUI.s(14))
                    .padding(.bottom, YYUI.s(16))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            HStack(spacing: YYUI.s(8)) {
                Text("点「使用」进入编辑详情，确认后再保存")
                    .font(YYUI.font(11))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)

                Spacer(minLength: YYUI.s(8))

                if !rules.isEmpty {
                    Button("返回编辑") {
                        withAnimation(YYMotion.quick) {
                            syncMacSelection()
                            macShowsCommon = false
                        }
                    }
                    .buttonStyle(YYButtonStyle(kind: .ghost))
                }

                Button("完成", action: done)
                    .buttonStyle(YYButtonStyle(kind: .main))
            }
            .padding(.horizontal, YYUI.s(18))
            .padding(.vertical, YYUI.s(11))
            .background(YYColor.bg)
        }
    }

    private func macRightColumnContent(draft: ReplaceRuleDraft, done: @escaping () -> Void, presets: [CommonRule]) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: YYUI.s(8)) {
                HStack(alignment: .firstTextBaseline, spacing: YYUI.s(8)) {
                    Text(draft.isNew ? String(localized: "新建替换规则") : draft.rule.friendlyTitle(in: presets))
                        .font(YYUI.font(14.5, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    if !bookTitle.isEmpty {
                        Text(bookTitle)
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: YYUI.s(8))
                Button(action: done) {
                    Image(systemName: "xmark")
                        .font(YYUI.font(10, .bold))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: YYUI.s(26), height: YYUI.s(26))
                        .background(YYColor.inset, in: .circle)
                        .contentShape(Circle().inset(by: -6))
                }
                .buttonStyle(YYPressStyle(scale: 0.94))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭")
            }
            .frame(height: YYUI.s(50))
            .padding(.horizontal, YYUI.s(18))

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            ScrollView {
                ReplaceRuleEditorForm(core: core, bookID: bookID, draft: draft)
                    .padding(.horizontal, YYUI.s(18))
                    .padding(.top, YYUI.s(12))
                    .padding(.bottom, YYUI.s(14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: draft.rule) {
                        saveFeedback.reset()
                    }
            }
            .id(draft.token)
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            HStack(spacing: YYUI.s(8)) {
                if !draft.isNew {
                    Button("删除此规则") {
                        confirmDelete(draft.rule, presets: presets) {
                            deleteMacDraft(draft, presets: presets)
                        }
                    }
                    .buttonStyle(YYButtonStyle(kind: .danger))
                } else {
                    Text("保存后即刻生效")
                        .font(YYUI.font(11))
                        .foregroundStyle(YYColor.t3)
                }

                Spacer(minLength: YYUI.s(8))

                Button("关闭", action: done)
                    .buttonStyle(YYButtonStyle(kind: .ghost))

                Button("保存") {
                    saveMacDraft(draft)
                }
                .buttonStyle(YYButtonStyle(kind: .main, hint: "⌘↩", savePhase: saveFeedback.phase))
                .disabled(!draft.canSave)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, YYUI.s(18))
            .padding(.vertical, YYUI.s(11))
            .background(YYColor.bg)
        }
    }

    // MARK: - macOS State Helpers

    private func syncMacSelection(reset: Bool = false) {
        if !reset, let current = macDraft {
            if current.isNew { return }
            if let fresh = rules.first(where: { $0.id == current.rule.id }) {
                if current.rule.enabled != fresh.enabled { current.rule.enabled = fresh.enabled }
                if current.rule.order != fresh.order { current.rule.order = fresh.order }
                return
            }
        }
        if let first = rules.first {
            macShowsCommon = false
            macDraft = ReplaceRuleDraft(rule: first)
        } else {
            macShowsCommon = true
            macDraft = ReplaceRuleDraft(rule: blank)
        }
    }

    private func selectMacRule(_ rule: ReplaceRule) {
        macShowsCommon = false
        saveFeedback.reset()
        macDraft = ReplaceRuleDraft(rule: rule)
    }

    private func startNewMacRule() {
        macShowsCommon = false
        saveFeedback.reset()
        macDraft = ReplaceRuleDraft(rule: blank)
    }

    private func setMacEnabled(_ rule: ReplaceRule, _ on: Bool) {
        setEnabled(rule, on)
        if macDraft?.rule.id == rule.id {
            macDraft?.rule.enabled = on
        }
    }

    private func moveMacRelative(_ rule: ReplaceRule, delta: Int) {
        moveRelative(rule, delta: delta)
        syncMacSelection()
    }

    private func moveMac(_ from: IndexSet, _ to: Int) {
        move(from, to)
        syncMacSelection()
    }

    private func saveMacDraft(_ draft: ReplaceRuleDraft) {
        do {
            let saved = try core.saveReplaceRule(rule: draft.rule)
            if !draft.isNew, draft.originalBook != saved.book {
                NotificationCenter.default.post(name: .replaceRulesChanged, object: draft.originalBook)
            }
            let targetScope: Scope = saved.book != nil ? .book : .all
            if scope != targetScope { scope = targetScope }
            changed(saved.book)
            macDraft = ReplaceRuleDraft(rule: saved)
            saveFeedback.trigger()
        } catch let CoreError.Invalid(message) {
            failure = message
        } catch {
            failure = Library.message(for: error)
        }
    }

    private func deleteMacDraft(_ draft: ReplaceRuleDraft, presets: [CommonRule]) {
        let gone = draft.rule
        do {
            try core.deleteReplaceRule(id: gone.id)
            changed(gone.book)
            showUndoToast([gone], presets: presets)
            syncMacSelection(reset: true)
        } catch {
            failure = Library.message(for: error)
        }
    }

    private func removeMacRule(_ rule: ReplaceRule, presets: [CommonRule]) {
        guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        let wasSelected = macDraft?.rule.id == rule.id
        delete(IndexSet(integer: i), presets: presets)
        if wasSelected {
            syncMacSelection(reset: true)
        }
    }
    #endif
}

// MARK: - List Rows & Visual Badges

private struct ReplaceRuleBadge: View {
    let rule: ReplaceRule
    let dark: Bool

    var body: some View {
        let tint = YYTint.standard
        let paperBg = dark ? Color(hex: "#25262B") : Color(hex: "#FAF8F3")
        let isDelete = rule.replace.isEmpty && !rule.speechOnly
        let accent = isDelete ? YYColor.t2 : tint.accent

        ZStack {
            if rule.speechOnly {
                Image(systemName: "ear")
                    .font(.system(size: YYUI.s(11.5), weight: .semibold))
                    .foregroundStyle(accent)
            } else if rule.regex {
                Text(".*")
                    .font(YYUI.font(11.5, .bold, design: .monospaced))
                    .foregroundStyle(accent)
            } else if isDelete {
                Text("删")
                    .font(.system(size: YYUI.s(11), weight: .semibold, design: .serif))
                    .foregroundStyle(accent)
            } else {
                Text("替")
                    .font(.system(size: YYUI.s(11), weight: .semibold, design: .serif))
                    .foregroundStyle(accent)
            }
        }
        .frame(width: YYUI.s(34), height: YYUI.s(26))
        .background(
            rule.speechOnly ? tint.accentSoft : paperBg,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(rule.speechOnly ? tint.edge : YYColor.line, lineWidth: 0.5)
        )
        .opacity(rule.enabled ? 1 : 0.45)
    }
}

/// iOS / single-column row: badge, what is found, arrow + replacement, tags and switch.
private struct RuleRow: View {
    let rule: ReplaceRule
    let title: String
    let dark: Bool
    let toggle: @MainActor (Bool) -> Void
    let edit: () -> Void
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    let remove: () -> Void

    var body: some View {
        HStack(spacing: YYUI.s(10)) {
            Button(action: edit) {
                HStack(spacing: YYUI.s(10)) {
                    ReplaceRuleBadge(rule: rule, dark: dark)
                    VStack(alignment: .leading, spacing: YYUI.s(3.5)) {
                        Text(title)
                            .font(title == rule.displayTitle && rule.regex ? YYUI.font(11.5, .medium, design: .monospaced) : YYUI.font(12, .semibold))
                            .foregroundStyle(rule.enabled ? YYColor.t1 : YYColor.t3)
                            .lineLimit(1)
                        HStack(spacing: YYUI.s(5)) {
                            Image(systemName: "arrow.right").font(YYUI.font(9, .semibold)).foregroundStyle(YYColor.t3)
                            if rule.replace.isEmpty {
                                Text("删除").foregroundStyle(rule.enabled ? YYColor.t2 : YYColor.t3)
                            } else {
                                Text(rule.replace).foregroundStyle(rule.enabled ? YYColor.t1 : YYColor.t3).lineLimit(1)
                            }
                            if rule.regex { YYTag(text: String(localized: "正则")) }
                            if rule.speechOnly { YYTag(text: String(localized: "只改朗读"), icon: "ear") }
                        }
                        .font(YYUI.font(10.5))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            YYSwitch(isOn: Binding(get: { rule.enabled }, set: { val in toggle(val) }), label: rule.enabled ? String(localized: "关掉这条规则") : String(localized: "打开这条规则"))
        }
        .padding(.vertical, YYUI.s(10))
        .contextMenu {
            if let moveUp {
                Button("上移（提高优先级）", systemImage: "arrow.up", action: moveUp)
            }
            if let moveDown {
                Button("下移（降低优先级）", systemImage: "arrow.down", action: moveDown)
            }
            Button("编辑", systemImage: "pencil", action: edit)
            Divider()
            Button("删除", systemImage: "trash", role: .destructive, action: remove)
        }
    }
}

#if os(macOS)
private struct MacReplaceRuleListItem: View {
    let rule: ReplaceRule
    let title: String
    let dark: Bool
    let selected: Bool
    let select: () -> Void
    let toggle: @MainActor (Bool) -> Void
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    let remove: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: YYUI.s(9)) {
            Button(action: select) {
                HStack(spacing: YYUI.s(9)) {
                    ReplaceRuleBadge(rule: rule, dark: dark)
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text(title)
                            .font(title == rule.displayTitle && rule.regex ? YYUI.font(11.5, .medium, design: .monospaced) : YYUI.font(12, .semibold))
                            .foregroundStyle(rule.enabled ? YYColor.t1 : YYColor.t3)
                            .lineLimit(1)
                        HStack(spacing: YYUI.s(4)) {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(YYColor.t3)
                            Text(rule.targetSummary)
                                .font(YYUI.font(10))
                                .foregroundStyle(YYColor.t3)
                                .lineLimit(1)
                            if rule.regex {
                                YYTag(text: String(localized: "正则"))
                            }
                            if rule.speechOnly {
                                YYTag(text: String(localized: "只改朗读"), icon: "ear")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            YYSwitch(
                isOn: Binding(get: { rule.enabled }, set: { toggle($0) }),
                label: rule.enabled ? String(localized: "关掉这条规则") : String(localized: "打开这条规则")
            )
        }
        .padding(.horizontal, YYUI.s(9))
        .padding(.vertical, YYUI.s(8))
        .background {
            if selected {
                RoundedRectangle(cornerRadius: YYUI.s(11), style: .continuous)
                    .fill(YYColor.card)
                    .shadow(color: .black.opacity(dark ? 0.28 : 0.055), radius: 4, y: 1)
            } else if hovered {
                RoundedRectangle(cornerRadius: YYUI.s(11), style: .continuous)
                    .fill(YYColor.inset.opacity(0.65))
            }
        }
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: YYUI.s(11), style: .continuous)
                    .strokeBorder(YYColor.line, lineWidth: 0.5)
            }
        }
        .onHover { hovered = $0 }
        .contextMenu {
            if let moveUp {
                Button("上移（提高优先级）", systemImage: "arrow.up", action: moveUp)
            }
            if let moveDown {
                Button("下移（降低优先级）", systemImage: "arrow.down", action: moveDown)
            }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive, action: remove)
        }
    }
}

private struct MacPendingReplaceRuleRow: View {
    let rule: ReplaceRule
    let dark: Bool

    var body: some View {
        HStack(spacing: YYUI.s(9)) {
            ReplaceRuleBadge(rule: rule, dark: dark)
            VStack(alignment: .leading, spacing: YYUI.s(2)) {
                Text("新建替换规则")
                    .font(YYUI.font(12, .semibold))
                    .foregroundStyle(YYTint.standard.accent)
                    .lineLimit(1)
                Text("正在右侧编辑…")
                    .font(YYUI.font(10))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, YYUI.s(9))
        .padding(.vertical, YYUI.s(8))
        .background(
            RoundedRectangle(cornerRadius: YYUI.s(11), style: .continuous)
                .fill(YYColor.card)
                .shadow(color: .black.opacity(dark ? 0.28 : 0.055), radius: 4, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: YYUI.s(11), style: .continuous)
                .strokeBorder(YYTint.standard.edge, lineWidth: 0.75)
        )
    }
}
#endif

// MARK: - ReplaceRuleEditorForm (Shared Live Editor for macOS Right Pane & iOS Sheet)

private struct ReplaceRuleEditorForm: View {
    let core: YuyueCore
    let bookID: String
    @Bindable var draft: ReplaceRuleDraft

    @Environment(\.colorScheme) private var scheme
    @FocusState private var focusedField: FocusField?

    private enum FocusField { case find, replace }

    var body: some View {
        VStack(alignment: .leading, spacing: YYUI.s(12)) {
            // 1. Live paper specimen preview card at top (matching ColorRules)
            previewCard

            // 2. Find & Replace inputs
            YYGroup {
                #if os(macOS)
                VStack(alignment: .leading, spacing: YYUI.s(8)) {
                    macLabeledInput(label: String(localized: "查找"), focused: focusedField == .find) {
                        TextField(
                            String(localized: "查找"),
                            text: $draft.rule.find,
                            prompt: Text("查找内容或匹配式").foregroundStyle(YYColor.t3)
                        )
                        .textFieldStyle(.plain)
                        .font(draft.rule.regex ? YYUI.font(12, design: .monospaced) : YYUI.font(12))
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .find)
                    }

                    macLabeledInput(label: String(localized: "替换为"), focused: focusedField == .replace) {
                        TextField(
                            String(localized: "替换为"),
                            text: $draft.rule.replace,
                            prompt: Text("留空表示删除匹配内容").foregroundStyle(YYColor.t3)
                        )
                        .textFieldStyle(.plain)
                        .font(draft.rule.regex ? YYUI.font(12, design: .monospaced) : YYUI.font(12))
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .replace)
                    }
                }
                .padding(.vertical, YYUI.s(9))
                #else
                field(String(localized: "查找"), prompt: String(localized: "查找内容"), text: $draft.rule.find, mono: draft.rule.regex)
                    .focused($focusedField, equals: .find)
                field(String(localized: "替换为"), prompt: String(localized: "留空表示删除匹配内容"), text: $draft.rule.replace, mono: draft.rule.regex)
                    .focused($focusedField, equals: .replace)
                #endif
            }

            // 3. Rule options & scope
            YYGroup {
                YYRow(title: String(localized: "正则表达式")) {
                    YYSwitch(isOn: $draft.rule.regex, label: String(localized: "正则表达式"))
                }
                segmentRow(String(localized: "生效范围")) {
                    YYSegments(
                        items: [(false, String(localized: "显示和朗读")), (true, String(localized: "只改朗读"))],
                        selection: $draft.rule.speechOnly,
                        small: true
                    )
                }
                segmentRow(String(localized: "适用书籍")) {
                    YYSegments(
                        items: [(true, String(localized: "这本书")), (false, String(localized: "全部书"))],
                        selection: Binding(get: { draft.rule.book != nil }, set: { draft.rule.book = $0 ? bookID : nil }),
                        small: true
                    )
                }
            }
        }
        .task(id: PreviewKey(rule: draft.rule)) { await refresh() }
        .task(id: draft.token) { draft.detail = try? core.book(id: bookID) }
        .onAppear {
            if draft.isNew { focusedField = .find }
        }
    }

    #if os(macOS)
    private func macLabeledInput<Field: View>(label: String, focused: Bool, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: YYUI.s(10)) {
            Text(label)
                .font(YYUI.font(11.5, .medium))
                .foregroundStyle(YYColor.t1)
                .frame(width: YYUI.s(42), alignment: .leading)
            field()
                .padding(.horizontal, YYUI.s(10))
                .frame(maxWidth: .infinity, minHeight: YYUI.s(32), alignment: .leading)
                .background(
                    focused ? YYColor.card : YYColor.inset,
                    in: RoundedRectangle(cornerRadius: YYUI.s(8), style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: YYUI.s(8), style: .continuous)
                        .strokeBorder(
                            focused ? YYTint.standard.accent.opacity(0.75) : Color.primary.opacity(0.11),
                            lineWidth: focused ? 1.5 : 0.75
                        )
                )
                .animation(YYMotion.quick, value: focused)
        }
    }
    #else
    private func field(_ label: String, prompt: String, text: Binding<String>, mono: Bool) -> some View {
        YYField(label: label) {
            TextField(label, text: text, prompt: Text(prompt).foregroundStyle(YYColor.t3))
                .textFieldStyle(.plain)
                .font(mono ? YYUI.font(11.5, design: .monospaced) : YYUI.font(11.5))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }
    #endif

    private func segmentRow<Segments: View>(_ title: String, @ViewBuilder segments: () -> Segments) -> some View {
        let segs = segments()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: YYUI.s(10)) {
                Text(title).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: YYUI.s(8))
                segs.fixedSize(horizontal: true, vertical: false)
            }
            .frame(minHeight: YYUI.s(38))
            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                Text(title).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                segs
            }
            .padding(.vertical, YYUI.s(8))
            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                Text(title).font(YYUI.font(11.5)).foregroundStyle(YYColor.t1)
                ScrollView(.horizontal, showsIndicators: false) {
                    segs.fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.vertical, YYUI.s(8))
        }
    }

    // MARK: Live Specimen Preview Card

    private var previewCard: some View {
        let dark = scheme == .dark
        let specimenBg = dark ? Paper.kamiNight.tokens.bg : Color(hex: "#F3EFE5")
        let specimenBorder = dark ? Color.white.opacity(0.14) : Color(hex: "#D7CFC2")

        return VStack(alignment: .leading, spacing: YYUI.s(8)) {
            HStack(spacing: 6) {
                if let error = draft.preview?.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(YYUI.font(10.5, .medium))
                        .foregroundStyle(YYColor.danger)
                } else if let p = draft.preview, !draft.rule.find.isEmpty {
                    Text(p.count == 0
                         ? String(localized: "这本书里没有找到")
                         : String(localized: "本书匹配 \(p.count)\(p.more ? "+" : "") 处"))
                        .font(YYUI.font(11, .semibold))
                        .foregroundStyle(YYColor.t2)
                } else {
                    Text("实时预览")
                        .font(YYUI.font(11, .medium))
                        .foregroundStyle(YYColor.t2)
                }
                Spacer()
                if let first = draft.preview?.first {
                    Text([String(localized: "第 1 处"), draft.detail?.chapterTitle(for: first.section)].compactMap { $0 }.joined(separator: " · "))
                        .font(YYUI.font(10))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                if let first = draft.preview?.first {
                    line(String(localized: "替换前"), before(first))
                    line(String(localized: "替换后"), after(first))
                    if draft.rule.speechOnly {
                        Text("屏幕上还是改前的样子，只有朗读按改后的读")
                            .font(YYUI.font(10))
                            .foregroundStyle(YYColor.t3)
                            .padding(.top, YYUI.s(1))
                    }
                } else {
                    Text(draft.rule.find.isEmpty
                         ? String(localized: "写好要查找的字，这里马上显示改前改后")
                         : String(localized: "这本书里暂未找到匹配内容"))
                        .font(YYUI.font(11))
                        .foregroundStyle(YYColor.t3)
                        .padding(.vertical, YYUI.s(2))
                }
            }
            .padding(.horizontal, YYUI.s(12))
            .padding(.vertical, YYUI.s(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(specimenBg, in: RoundedRectangle(cornerRadius: YYUI.s(9), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: YYUI.s(9), style: .continuous)
                    .strokeBorder(specimenBorder, lineWidth: 0.75)
            )
        }
        .padding(.horizontal, YYUI.s(14))
        .padding(.vertical, YYUI.s(11))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YYColor.card, in: RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: YYUI.s(14), style: .continuous)
                .strokeBorder(YYColor.line, lineWidth: 0.5)
        )
    }

    private func line(_ label: String, _ text: AttributedString) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: YYUI.s(8)) {
            Text(label)
                .font(YYUI.font(10, .medium))
                .foregroundStyle(YYColor.t3)
                .fixedSize()
            Text(text)
                .font(YYUI.font(12, design: .serif))
                .foregroundStyle(YYColor.t1)
                .lineSpacing(YYUI.s(12) * 0.55)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func before(_ s: RuleSample) -> AttributedString {
        var matched = AttributedString(s.matched)
        matched.strikethroughStyle = Text.LineStyle(pattern: .solid, color: YYColor.danger)
        matched.foregroundColor = YYColor.danger
        matched.backgroundColor = YYColor.danger.opacity(0.11)
        return AttributedString(s.lead) + matched + AttributedString(s.tail)
    }

    private func after(_ s: RuleSample) -> AttributedString {
        var replaced = AttributedString(s.replaced)
        replaced.backgroundColor = YYTint.standard.accentSoft
        replaced.foregroundColor = YYTint.standard.accent
        return AttributedString(s.lead) + replaced + AttributedString(s.tail)
    }

    private struct PreviewKey: Equatable {
        let find: String, replace: String, regex: Bool

        init(rule: ReplaceRule) {
            find = rule.find
            replace = rule.replace
            regex = rule.regex
        }
    }

    private func refresh() async {
        try? await Task.sleep(for: .milliseconds(220))
        guard !Task.isCancelled else { return }
        let core = core, book = bookID, rule = draft.rule
        let found = await Self.previewRule(core, book: book, rule: rule)
        guard !Task.isCancelled else { return }
        draft.preview = found
    }

    @concurrent nonisolated private static func previewRule(_ core: YuyueCore, book: String, rule: ReplaceRule) async -> RulePreview? {
        try? core.previewReplaceRule(book: book, rule: rule)
    }
}

// MARK: - 灵动听书胶囊 · 反馈条（Mac & iPhone 共用）

/// Choreographed content transition for the bottom listening capsule feedback strip.
struct CapsuleMorphTransition: Transition {
    let reduced: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .scaleEffect(phase.isIdentity || reduced ? 1 : (phase == .willAppear ? 0.98 : 0.985), anchor: .bottom)
            .offset(y: phase.isIdentity || reduced ? 0 : (phase == .willAppear ? 5 : 2))
            .blur(radius: phase.isIdentity || reduced ? 0 : 2.5)
    }
}

enum CapsuleMorph {
    static func animation(expanding: Bool) -> Animation {
        if YYMotion.reduce { return .easeOut(duration: 0.16) }
        return expanding
            ? .spring(duration: 0.36, bounce: 0.08)
            : .spring(duration: 0.30, bounce: 0.04)
    }
}

/// Compact 1-line morphing feedback inside the bottom listening capsule (e.g. smart rewind).
struct CapsuleFeedbackStrip: View {
    let mode: ReaderModel.ListenCapsuleMode
    let paper: YYPaper
    var compact: Bool = false

    private var accent: Color {
        paper.isEink ? paper.ink : (paper.isDark ? YYTint.standard.paperAccentDark : YYTint.standard.paperAccentLight)
    }

    var body: some View {
        HStack(spacing: 10) {
            switch mode {
            case .rewound(let sentenceNumber):
                Image(systemName: "gobackward")
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(accent)
                HStack(spacing: 5) {
                    Text("已为你回退一句")
                        .font(.yy(size: 12, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    Text("接上暂停前的语境")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(paper.ink2)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("第 \(sentenceNumber) 句")
                    .font(.yy(size: 10.5).monospacedDigit())
                    .foregroundStyle(paper.ink2)

            case .idle:
                EmptyView()
            }
        }
        .padding(.horizontal, compact ? 14 : 16)
        .frame(height: compact ? 46 : 48)
    }
}
