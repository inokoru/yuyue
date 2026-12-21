import SwiftUI
import YuyueCore

// MARK: - Helpers

extension ColorRuleKind {
    var title: String {
        switch self {
        case .pair: String(localized: "符号包裹")
        case .keyword: String(localized: "指定词句")
        case .regex: String(localized: "正则表达式")
        }
    }
}

extension ColorRuleStyle {
    var title: String {
        switch self {
        case .text: String(localized: "纯变色")
        case .tint: String(localized: "淡底色")
        case .underline: String(localized: "细下划线")
        case .wave: String(localized: "波浪线")
        }
    }

    var css: String {
        switch self {
        case .text: "text"
        case .tint: "tint"
        case .underline: "underline"
        case .wave: "wave"
        }
    }
}

private struct ColorRuleFineWave: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            guard size.width > 1 else { return }
            let period: CGFloat = 10
            let amp: CGFloat = 1.25
            let midY = size.height * 0.55
            var path = Path()
            path.move(to: CGPoint(x: 0, y: midY))
            var x: CGFloat = 0
            var up = true
            while x < size.width {
                let half = period * 0.5
                let nextX = min(x + half, size.width)
                let ctrlX = x + half * 0.5
                let ctrlY = up ? (midY - amp) : (midY + amp)
                path.addQuadCurve(to: CGPoint(x: nextX, y: midY), control: CGPoint(x: ctrlX, y: ctrlY))
                x += half
                up.toggle()
            }
            ctx.stroke(
                path,
                with: .color(color.opacity(0.68)),
                style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(height: 4)
        .allowsHitTesting(false)
    }
}

extension ColorRule {
    /// Splits a `.keyword` pattern (`\n`-separated) into unique non-empty trimmed terms in insertion order.
    nonisolated static func parseKeywordTerms(_ raw: String) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            let term = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !term.isEmpty, seen.insert(term).inserted {
                out.append(term)
            }
        }
        return out
    }

    /// Splits pasted multi-term text (`\n`, `|`, `、`, `，`) into unique non-empty trimmed terms.
    nonisolated static func splitPastedKeywordTerms(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: "\n|、，")
        var seen: Set<String> = []
        var out: [String] = []
        for piece in raw.components(separatedBy: separators) {
            let term = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if !term.isEmpty, seen.insert(term).inserted {
                out.append(term)
            }
        }
        return out
    }

    nonisolated var keywordTerms: [String] {
        Self.parseKeywordTerms(pattern)
    }

    nonisolated var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch kind {
        case .pair:
            return "\(pattern)…\(close)"
        case .keyword:
            let terms = keywordTerms
            if terms.isEmpty { return String(localized: "指定词句") }
            if terms.count <= 2 { return terms.joined(separator: "、") }
            return String(localized: "\(terms[0])、\(terms[1]) 等 \(terms.count) 词")
        case .regex:
            return pattern
        }
    }

    nonisolated var badgeGlyph: String {
        switch kind {
        case .pair:
            let o = pattern.prefix(1)
            let c = close.prefix(1)
            return includeDelimiters ? "\(o)文\(c)" : "文字"
        case .keyword:
            let first = keywordTerms.first ?? ""
            return first.isEmpty ? "词" : String(first.prefix(2))
        case .regex:
            return ".*"
        }
    }

    nonisolated var patternSummary: String {
        switch kind {
        case .pair:
            return "\(pattern)…\(close)"
        case .keyword:
            let terms = keywordTerms
            if terms.count <= 3 { return terms.joined(separator: "、") }
            return "\(terms.prefix(3).joined(separator: "、")) +\(terms.count - 3)"
        case .regex:
            return pattern
        }
    }
}

private struct QuickPairPreset: Identifiable {
    let open: String
    let close: String
    let label: String
    let defaultName: String
    var id: String { "\(open)\(close)" }
}

private let QUICK_PAIRS: [QuickPairPreset] = [
    .init(open: "“", close: "”", label: "“ ”", defaultName: String(localized: "双引号对话")),
    .init(open: "「", close: "」", label: "「 」", defaultName: String(localized: "直角引号对话")),
    .init(open: "『", close: "』", label: "『 』", defaultName: String(localized: "双直角引号")),
    .init(open: "《", close: "》", label: "《 》", defaultName: String(localized: "书名号")),
    .init(open: "（", close: "）", label: "（ ）", defaultName: String(localized: "括号注释")),
    .init(open: "【", close: "】", label: "【 】", defaultName: String(localized: "方括号提示")),
    .init(open: "\"", close: "\"", label: "\" \"", defaultName: String(localized: "英文双引号")),
]

struct QuickRegexSymbol: Identifiable, Sendable {
    let insert: String
    let label: String
    /// Negative offset from end of inserted text so `()` / `[]` place cursor inside the brackets.
    let cursorOffset: Int
    var id: String { insert }

    nonisolated static func apply(
        _ symbol: QuickRegexSymbol,
        into text: inout String,
        replacing range: Range<String.Index>?
    ) -> String.Index {
        let startOffset: Int
        if let range, range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex {
            startOffset = text.distance(from: text.startIndex, to: range.lowerBound)
            text.replaceSubrange(range, with: symbol.insert)
        } else {
            startOffset = text.count
            text.append(symbol.insert)
        }
        let targetOffset = max(0, min(text.count, startOffset + symbol.insert.count + symbol.cursorOffset))
        return text.index(text.startIndex, offsetBy: targetOffset)
    }
}

private let QUICK_REGEX_SYMBOLS: [QuickRegexSymbol] = [
    .init(insert: "|", label: String(localized: "或"), cursorOffset: 0),
    .init(insert: "()", label: String(localized: "分组"), cursorOffset: -1),
    .init(insert: "[]", label: String(localized: "候选字符"), cursorOffset: -1),
    .init(insert: ".*?", label: String(localized: "任意字"), cursorOffset: 0),
    .init(insert: "\\d+", label: String(localized: "数字"), cursorOffset: 0),
    .init(insert: "^", label: String(localized: "段首"), cursorOffset: 0),
    .init(insert: "$", label: String(localized: "段尾"), cursorOffset: 0),
]

// MARK: - Cached Color Pair Resolution

/// Main-actor memoization for the pure Rust `resolveColorPair` FFI function so SwiftUI
/// badge and preset list renders never repeat synchronous FFI round-trips during transitions.
@MainActor
private enum ColorPairCache {
    private struct Key: Hashable {
        let spec: String
        let darkOverride: String?
    }

    private static var storage: [Key: ColorPair] = [:]

    static func resolve(spec: String, darkOverride: String?) -> ColorPair {
        let key = Key(spec: spec, darkOverride: darkOverride)
        if let hit = storage[key] { return hit }
        let pair = resolveColorPair(spec: spec, darkOverride: darkOverride)
        if storage.count >= 256 { storage.removeAll(keepingCapacity: true) }
        storage[key] = pair
        return pair
    }
}

// MARK: - Reactive Draft State for In-Sheet Rule Editor

@MainActor @Observable
private final class ColorRuleDraft: Hashable {
    let token = UUID()
    var rule: ColorRule
    var pendingTermInput: String = ""
    var preview: ColorRulePreview?
    var detail: BookDetail?
    var previewDark: Bool
    let originalBook: String?

    init(rule: ColorRule, dark: Bool) {
        self.rule = rule
        self.previewDark = dark
        self.originalBook = rule.book
    }

    nonisolated static func == (lhs: ColorRuleDraft, rhs: ColorRuleDraft) -> Bool {
        lhs.token == rhs.token
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(token)
    }

    var isNew: Bool { rule.id.isEmpty }

    /// Rule snapshot including any uncommitted text typed in the keyword chip input, for instant live preview.
    var effectiveRuleForPreview: ColorRule {
        guard rule.kind == .keyword else { return rule }
        let extra = pendingTermInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !extra.isEmpty else { return rule }
        var terms = rule.keywordTerms
        if !terms.contains(extra) { terms.append(extra) }
        var copy = rule
        copy.pattern = terms.joined(separator: "\n")
        return copy
    }

    var canSave: Bool {
        guard preview?.error == nil else { return false }
        switch rule.kind {
        case .pair: return !rule.pattern.isEmpty && !rule.close.isEmpty
        case .keyword: return !effectiveRuleForPreview.keywordTerms.isEmpty
        case .regex: return !rule.pattern.isEmpty
        }
    }

    @discardableResult
    func commitPendingTermInput(_ overrideRaw: String? = nil) -> Bool {
        let source = overrideRaw ?? pendingTermInput
        let hasDelims = source.contains { "\n|、，".contains($0) }
        let incoming = hasDelims
            ? ColorRule.splitPastedKeywordTerms(source)
            : ColorRule.parseKeywordTerms(source)
        pendingTermInput = ""
        guard !incoming.isEmpty else { return false }
        var terms = rule.keywordTerms
        var added = false
        for t in incoming where !terms.contains(t) {
            terms.append(t)
            added = true
        }
        if added {
            rule.pattern = terms.joined(separator: "\n")
        }
        return added
    }

    func removeKeywordTerm(_ term: String) {
        var terms = rule.keywordTerms
        terms.removeAll { $0 == term }
        rule.pattern = terms.joined(separator: "\n")
    }
}

// MARK: - ColorRulesView (Single-Sheet In-Place Navigation — Zero Nested Sheets)

/// 着色规则: lets readers define ordered rules that color text matching delimiter pairs (e.g. “…”),
/// keywords, or regular expressions, for one book or all books, with instant zero-reload updates.
/// Uses a single modal sheet with pinned header/footer and directional in-place transitions across
/// list / editor / common presets — never stacking a second sheet on top.
struct ColorRulesView: View {
    let core: YuyueCore
    /// Nil when opened from global Settings → 阅读 (manages all-book rules directly).
    let bookID: String?
    let bookTitle: String?
    /// Optional pre-filled rule draft to open directly in the editor (e.g. from selection quick-color "更多设置").
    var initialDraft: ColorRule? = nil
    var back: (() -> Void)? = nil
    var done: (() -> Void)? = nil

    enum Scope: Hashable { case book, all }

    private enum Route {
        case list
        case edit(ColorRuleDraft)
        case common

        var id: String {
            switch self {
            case .list: "list"
            case .edit(let draft): "edit-\(draft.token.uuidString)"
            case .common: "common"
            }
        }

        var isList: Bool {
            if case .list = self { return true }
            return false
        }
    }

    @Environment(\.colorScheme) private var scheme
    @State private var scope: Scope
    @State private var route: Route = .list
    @State private var goingForward = true
    @State private var editFromCommon = false
    @State private var mine: [ColorRule] = []
    @State private var shared: [ColorRule] = []
    @State private var commonPresets: [CommonColorRule] = []
    @State private var failure: String?
    @State private var confirming: YYConfirm?
    @State private var toast: Library.Toast?
    @State private var listContentHeight: CGFloat = 0
    @State private var appliedInitialDraft = false
    @State private var hasLoaded = false
    #if os(macOS)
    @State private var macDraft: ColorRuleDraft?
    @State private var macShowsCommon = false
    @State private var saveFeedback = YYSaveFeedback()
    #else
    @State private var sheetDetent: PresentationDetent = .medium
    @State private var pushedCommon = false
    @State private var pushedDraft: ColorRuleDraft?
    @State private var pushedCommonDraft: ColorRuleDraft?
    #endif

    init(core: YuyueCore, bookID: String? = nil, bookTitle: String? = nil, initialDraft: ColorRule? = nil, back: (() -> Void)? = nil, done: (() -> Void)? = nil) {
        self.core = core
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.initialDraft = initialDraft
        self.back = back
        self.done = done
        let startScope: Scope = if let initialDraft, bookID != nil {
            initialDraft.book != nil ? .book : .all
        } else {
            bookID != nil ? .book : .all
        }
        _scope = State(initialValue: startScope)
        #if os(iOS)
        if initialDraft != nil {
            _sheetDetent = State(initialValue: .large)
        }
        #endif
    }

    private var rules: [ColorRule] {
        (bookID != nil && scope == .book) ? mine : shared
    }

    private var activeBookTarget: String? {
        (bookID != nil && scope == .book) ? bookID : nil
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
            return String(localized: "着色规则")
        case .edit(let draft):
            return draft.isNew ? String(localized: "新建着色规则") : String(localized: "编辑着色规则")
        case .common:
            return String(localized: "常用着色规则")
        }
    }

    var body: some View {
        #if os(macOS)
        Group {
            if let done {
                macTwoColumnStudio(done: done)
                    .frame(width: YYUI.s(756), height: YYUI.s(648))
                    .background(YYColor.bg)
                    .paperWindow()
                    .background(MacPaperSize(width: YYUI.s(756), height: YYUI.s(648)))
                    .onAppear {
                        load()
                        if !appliedInitialDraft, let initialDraft {
                            appliedInitialDraft = true
                            macShowsCommon = false
                            saveFeedback.reset()
                            macDraft = ColorRuleDraft(rule: initialDraft, dark: scheme == .dark)
                        } else {
                            syncMacSelection(reset: true)
                        }
                    }
                    .onChange(of: scope) {
                        syncMacSelection(reset: true)
                    }
            } else {
                singleColumnBody
                    .onAppear {
                        load()
                        if !appliedInitialDraft, let initialDraft {
                            appliedInitialDraft = true
                            route = .edit(ColorRuleDraft(rule: initialDraft, dark: scheme == .dark))
                        }
                    }
            }
        }
        .overlay(alignment: .top) { toastOverlay }
        .yyToastMotion(value: toast?.id)
        .yyConfirm($confirming)
        .yyNotice(String(localized: "保存失败"), message: failure ?? "",
                  isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }))
        #else
        if done != nil {
            singleColumnBody
                .toolbar(.hidden, for: .navigationBar)
                .presentationDetents([.medium, .large], selection: $sheetDetent)
                .presentationDragIndicator(.visible)
                .overlay(alignment: .top) { toastOverlay }
                .yyToastMotion(value: toast?.id)
                .yyConfirm($confirming)
                .yyNotice(String(localized: "保存失败"), message: failure ?? "",
                          isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }))
                .onAppear {
                    loadIfNeeded()
                    if !appliedInitialDraft, let initialDraft {
                        appliedInitialDraft = true
                        sheetDetent = .large
                        route = .edit(ColorRuleDraft(rule: initialDraft, dark: scheme == .dark))
                    }
                }
        } else {
            // Pushed inside Settings `NavigationStack` (`我的 → 阅读 → 着色规则`):
            // Use native `NavigationStack` destinations so popping back from `常用着色规则`
            // or the editor runs UIKit's hardware-accelerated transition without tearing down
            // `rulesList`, mutating toolbar items, or stacking dual `ScrollView`s under Liquid Glass.
            rulesList
                .background(YYColor.bg)
                .navigationTitle(String(localized: "着色规则"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("添加规则", systemImage: "plus") { openEditor(for: blank) }
                    }
                }
                .navigationDestination(isPresented: $pushedCommon) {
                    pushedCommonDestination
                }
                .navigationDestination(item: $pushedDraft) { draft in
                    PushedColorRuleEditorView(
                        core: core,
                        bookID: bookID,
                        draft: draft,
                        onCancel: { pushedDraft = nil },
                        onSave: { saveDraftReturningError($0) },
                        onDelete: { deleteDraftReturningError($0) }
                    )
                }
                .overlay(alignment: .top) { toastOverlay }
                .yyToastMotion(value: toast?.id)
                .yyConfirm($confirming)
                .yyNotice(String(localized: "保存失败"), message: failure ?? "",
                          isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }))
                .onAppear {
                    loadIfNeeded()
                    if !appliedInitialDraft, let initialDraft {
                        appliedInitialDraft = true
                        pushedDraft = ColorRuleDraft(rule: initialDraft, dark: scheme == .dark)
                    }
                }
        }
        #endif
    }

    #if os(iOS)
    private var pushedCommonDestination: some View {
        YYPage {
            commonList
                .padding(.top, YYUI.s(6))
        }
        .navigationTitle(String(localized: "常用着色规则"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pushedCommonDraft) { draft in
            PushedColorRuleEditorView(
                core: core,
                bookID: bookID,
                draft: draft,
                onCancel: { pushedCommonDraft = nil },
                onSave: { saveDraftReturningError($0) },
                onDelete: { deleteDraftReturningError($0) }
            )
        }
    }
    #endif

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

    private var singleColumnBody: some View {
        VStack(spacing: 0) {
            if let done {
                headerBand(done: done)
            }

            bodyBand

            if let done {
                footerBand(done: done)
            } else if case .edit(let draft) = route {
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                editorFooter(draft: draft)
                    .background(YYColor.bg)
            }
        }
        .background(YYColor.bg)
    }

    // MARK: - Pinned Header Band

    @ViewBuilder
    private func headerBand(done: @escaping () -> Void) -> some View {
        let subtitle: String? = switch route {
        case .list:
            bookTitle ?? String(localized: "作用于全部书")
        case .edit:
            bookTitle
        case .common:
            activeBookTarget != nil ? (bookTitle ?? String(localized: "这本书")) : String(localized: "全部书")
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

    // MARK: - Active Body Band (Directional In-Place Transition)

    @ViewBuilder
    private var bodyBand: some View {
        ZStack(alignment: .top) {
            switch route {
            case .list:
                rulesList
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

    // MARK: - Pinned Footer Band

    @ViewBuilder
    private func footerBand(done: @escaping () -> Void) -> some View {
        switch route {
        case .list:
            YYSheetFooter(
                extraTitle: String(localized: "＋ 常用规则"),
                extra: { openCommon() },
                primaryTitle: String(localized: "完成"),
                onPrimary: done
            )
        case .edit(let draft):
            editorFooter(draft: draft)
        case .common:
            YYSheetFooter(
                meta: String(localized: "点「使用」进入编辑详情，确认后再保存"),
                primaryTitle: String(localized: "返回列表"),
                onPrimary: { popToList() }
            )
        }
    }

    private func editorFooter(draft: ColorRuleDraft) -> some View {
        HStack(spacing: YYUI.s(8)) {
            if !draft.isNew {
                Button("删除") {
                    confirmDelete(draft.rule) {
                        deleteDraft(draft)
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

    private func openEditor(for rule: ColorRule, fromCommon: Bool = false) {
        let draft = ColorRuleDraft(rule: rule, dark: scheme == .dark)
        #if os(iOS)
        if done == nil {
            if fromCommon {
                pushedCommonDraft = draft
            } else {
                pushedDraft = draft
            }
            return
        }
        sheetDetent = .large
        #endif
        editFromCommon = fromCommon
        goingForward = true
        withAnimation(YYMotion.standard) {
            route = .edit(draft)
        }
    }

    private func openCommon() {
        #if os(iOS)
        if done == nil {
            pushedCommon = true
            return
        }
        sheetDetent = .large
        #endif
        editFromCommon = false
        goingForward = true
        withAnimation(YYMotion.standard) {
            route = .common
        }
    }

    private func popFromSubpage() {
        #if os(iOS)
        if done == nil {
            if pushedCommonDraft != nil {
                pushedCommonDraft = nil
            } else if pushedDraft != nil {
                pushedDraft = nil
            } else {
                pushedCommon = false
            }
            return
        }
        #endif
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
        #if os(iOS)
        if done == nil {
            pushedCommonDraft = nil
            pushedDraft = nil
            pushedCommon = false
            return
        }
        #endif
        editFromCommon = false
        goingForward = false
        withAnimation(YYMotion.standard) {
            route = .list
        }
    }

    // MARK: - List View

    @ViewBuilder
    private var rulesList: some View {
        let rows = VStack(alignment: .leading, spacing: 0) {
            if bookID != nil {
                YYSegments(
                    items: [(Scope.book, String(localized: "这本书")), (Scope.all, String(localized: "全部书"))],
                    selection: $scope,
                    counts: [.book: mine.count, .all: shared.count]
                )
                .padding(.top, YYUI.s(6))
                .padding(.bottom, YYUI.s(12))
            } else {
                Spacer().frame(height: YYUI.s(6))
            }

            YYGroup {
                if rules.isEmpty {
                    Text(bookID != nil && scope == .book ? String(localized: "本书暂无专属规则") : String(localized: "暂无用于全部书的规则"))
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                        .frame(minHeight: YYUI.s(44))
                }
                ForEach(rules, id: \.id) { rule in
                    ColorRuleRow(
                        rule: rule,
                        dark: scheme == .dark,
                        toggle: { on in setEnabled(rule, on) },
                        edit: { openEditor(for: rule) },
                        moveUp: rules.first?.id == rule.id ? nil : { moveRelative(rule, delta: -1) },
                        moveDown: rules.last?.id == rule.id ? nil : { moveRelative(rule, delta: 1) },
                        remove: {
                            confirmDelete(rule) {
                                if let i = rules.firstIndex(where: { $0.id == rule.id }) {
                                    delete(IndexSet(integer: i))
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
                    inlineAddButton
                }
            }

            if done == nil || (bookID != nil && scope == .book && !shared.isEmpty) {
                YYGroup {
                    if done == nil {
                        Button { openCommon() } label: {
                            YYRow(String(localized: "从常用规则里挑"), icon: "sparkles", value: String(localized: "对话引号、书名号…"), chevron: true)
                        }
                        .buttonStyle(.plain)
                    }
                    if bookID != nil, scope == .book, !shared.isEmpty {
                        Button { scope = .all } label: {
                            YYRow(String(localized: "全部书的 \(shared.count) 条也在生效"), icon: "square.stack.3d.up", value: String(localized: "查看"), chevron: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, YYUI.s(12))
            }

            YYNote(String(localized: "规则从上往下按优先级生效（排在越上面越优先），可拖动调整顺序；仅作用于显示，不改动原书文字，且自动适配日夜纸色。"))
        }

        #if os(macOS)
        if done != nil {
            let maxBody = YYUI.s(430)
            let padded = rows
                .padding(.horizontal, YYUI.s(20))
                .padding(.bottom, YYUI.s(4))
                .frame(maxWidth: .infinity, alignment: .leading)
            let fits = listContentHeight == 0 || listContentHeight <= maxBody
            Group {
                if fits {
                    padded
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                            if h > 0, abs(h - listContentHeight) > 0.5 { listContentHeight = h }
                        }
                } else {
                    ScrollView {
                        padded
                            .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                                if h > 0, abs(h - listContentHeight) > 0.5 { listContentHeight = h }
                            }
                    }
                    .frame(height: maxBody)
                }
            }
        } else {
            YYPage { rows }
        }
        #else
        YYPage { rows }
        #endif
    }

    // MARK: - Editor Scroll Band

    private func editorScroll(draft: ColorRuleDraft) -> some View {
        let form = ColorRuleEditorForm(core: core, bookID: bookID, draft: draft)
            .padding(.horizontal, YYUI.s(20))
            .padding(.top, YYUI.s(6))
            .padding(.bottom, YYUI.s(12))
            .frame(maxWidth: .infinity, alignment: .leading)

        return ScrollView { form }
            .scrollBounceBehavior(.basedOnSize)
            #if os(macOS)
            .frame(height: done != nil ? YYUI.s(435) : nil)
            #endif
    }

    // MARK: - Common Presets Scroll Band

    private var commonScroll: some View {
        let list = commonList
            .padding(.horizontal, YYUI.s(20))
            .padding(.top, YYUI.s(6))
            .padding(.bottom, YYUI.s(8))
            .frame(maxWidth: .infinity, alignment: .leading)

        return ScrollView { list }
            .scrollBounceBehavior(.basedOnSize)
            #if os(macOS)
            .frame(height: done != nil ? YYUI.s(385) : nil)
            #endif
    }

    private var inlineAddButton: some View {
        Button { openEditor(for: blank) } label: {
            HStack(spacing: YYUI.s(6)) {
                Image(systemName: "plus")
                Text("新建自定义规则")
            }
            .font(YYUI.font(11.5, .medium))
            .foregroundStyle(YYTint.standard.accent)
            .frame(maxWidth: .infinity, minHeight: YYUI.s(38), alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var showsInlineAdd: Bool {
        #if os(iOS)
        done != nil
        #else
        true
        #endif
    }

    private var blank: ColorRule {
        ColorRule(
            id: "",
            book: activeBookTarget,
            name: "",
            kind: .pair,
            pattern: "“",
            close: "”",
            includeDelimiters: true,
            color: "indigo",
            darkColor: nil,
            style: .text,
            enabled: true,
            order: 0
        )
    }

    // MARK: - Persistence & Undo

    private func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        load()
    }

    private func load() {
        if commonPresets.isEmpty {
            commonPresets = core.commonColorRules()
        }
        if let bookID {
            mine = (try? core.colorRules(book: bookID)) ?? []
        } else {
            mine = []
        }
        shared = (try? core.colorRules(book: nil)) ?? []
    }

    private func changed(_ book: String?) {
        load()
        NotificationCenter.default.post(name: .colorRulesChanged, object: book)
    }

    private func run(_ book: String?, _ work: () throws -> Void) {
        do {
            try work()
        } catch {
            failure = Library.message(for: error)
        }
        changed(book)
    }

    private func saveDraftReturningError(_ draft: ColorRuleDraft) -> String? {
        do {
            if draft.rule.kind == .keyword {
                draft.commitPendingTermInput()
            }
            let saved = try core.saveColorRule(rule: draft.rule)
            if !draft.isNew, draft.originalBook != saved.book {
                NotificationCenter.default.post(name: .colorRulesChanged, object: draft.originalBook)
            }
            if bookID != nil {
                scope = saved.book != nil ? .book : .all
            }
            changed(saved.book)
            popToList()
            return nil
        } catch {
            return Library.message(for: error)
        }
    }

    private func saveDraft(_ draft: ColorRuleDraft) {
        if let err = saveDraftReturningError(draft) {
            failure = err
        }
    }

    private func confirmDelete(_ rule: ColorRule, perform: @escaping () -> Void) {
        let name = rule.displayTitle
        confirming = YYConfirm(
            title: String(localized: "删除「\(name)」？"),
            message: String(localized: "删除后，对应文字将恢复默认纸面墨色。"),
            button: String(localized: "删除"),
            action: perform
        )
    }

    private func deleteDraftReturningError(_ draft: ColorRuleDraft) -> String? {
        let gone = draft.rule
        do {
            try core.deleteColorRule(id: gone.id)
            changed(gone.book)
            showUndoToast([gone])
            popToList()
            return nil
        } catch {
            return Library.message(for: error)
        }
    }

    private func deleteDraft(_ draft: ColorRuleDraft) {
        if let err = deleteDraftReturningError(draft) {
            failure = err
        }
    }

    private func setEnabled(_ rule: ColorRule, _ on: Bool) {
        run(rule.book) { try core.setColorRuleEnabled(id: rule.id, enabled: on) }
    }

    private func delete(_ offsets: IndexSet) {
        let gone = offsets.map { rules[$0] }
        withAnimation(YYMotion.layout) {
            run(activeBookTarget) {
                for rule in gone { try core.deleteColorRule(id: rule.id) }
            }
        }
        showUndoToast(gone)
    }

    private func showUndoToast(_ gone: [ColorRule]) {
        guard !gone.isEmpty else { return }
        let title = gone.count == 1
            ? String(localized: "已删除“\(gone[0].displayTitle)”")
            : String(localized: "已删除 \(gone.count) 条规则")
        let next = Library.Toast(icon: "trash", danger: true, title: title, detail: "") {
            withAnimation(YYMotion.layout) {
                run(gone.first?.book) {
                    for rule in gone { try core.restoreColorRule(id: rule.id) }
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

    private func moveRelative(_ rule: ColorRule, delta: Int) {
        guard let from = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        let to = from + delta
        guard rules.indices.contains(to) else { return }
        move(IndexSet(integer: from), delta > 0 ? to + 1 : to)
    }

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
        if bookID != nil, scope == .book { mine = list } else { shared = list }
        run(moved.book) { try core.moveColorRule(id: moved.id, order: order) }
    }

    // MARK: 常用着色规则

    private var commonList: some View {
        let dark = scheme == .dark
        return YYGroup {
            ForEach(commonPresets, id: \.title) { c in
                let existingRule = rules.first { $0.kind == c.rule.kind && $0.pattern == c.rule.pattern && $0.close == c.rule.close }
                let added = existingRule != nil
                let pair = ColorPairCache.resolve(spec: c.rule.color, darkOverride: c.rule.darkColor)
                let fg = Color(hex: dark ? pair.dark : pair.light)
                HStack(spacing: YYUI.s(10)) {
                    ColorRuleBadge(rule: c.rule, dark: dark)
                    VStack(alignment: .leading, spacing: YYUI.s(3)) {
                        Text(c.title).font(YYUI.font(12, .semibold)).foregroundStyle(YYColor.t1)
                        Text(c.detail).font(YYUI.font(10.5)).foregroundStyle(YYColor.t3).lineLimit(2)
                        Text(c.sample)
                            .font(.system(size: YYUI.s(10.5), design: .serif))
                            .foregroundStyle(fg)
                            .lineLimit(1)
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

    private func useCommonRule(_ c: CommonColorRule, existing: ColorRule?) {
        let target: ColorRule
        if let existing {
            target = existing
        } else {
            var r = c.rule
            r.id = ""
            r.book = activeBookTarget
            if r.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                r.name = c.title
            }
            target = r
        }
        #if os(macOS)
        if done != nil {
            let dark = macDraft?.previewDark ?? (scheme == .dark)
            withAnimation(YYMotion.quick) {
                saveFeedback.reset()
                macShowsCommon = false
                macDraft = ColorRuleDraft(rule: target, dark: dark)
            }
            return
        }
        #endif
        openEditor(for: target, fromCommon: true)
    }

    #if os(macOS)
    // MARK: - macOS Two-Column Desktop Studio (Fixed Size, Zero Nested Sheets)

    private func macTwoColumnStudio(done: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            macLeftColumn
                .frame(width: YYUI.s(268))
                .background(YYColor.bg)

            Rectangle()
                .fill(YYColor.line)
                .frame(width: 0.5)

            macRightColumn(done: done)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(YYColor.bg)
        }
    }

    private var macLeftColumn: some View {
        let dark = scheme == .dark
        let activeID = macDraft?.rule.id
        let isCreating = !macShowsCommon && macDraft?.isNew == true

        return VStack(alignment: .leading, spacing: 0) {
            // Left header: Title + 「＋ 新建」 (matches right header height cleanly)
            HStack(alignment: .center, spacing: YYUI.s(8)) {
                Text("着色规则")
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
            .padding(.horizontal, YYUI.s(14))

            if bookID != nil {
                YYSegments(
                    items: [(Scope.book, String(localized: "这本书")), (Scope.all, String(localized: "全部书"))],
                    selection: $scope,
                    counts: [.book: mine.count, .all: shared.count]
                )
                .padding(.horizontal, YYUI.s(14))
                .padding(.bottom, YYUI.s(10))
            } else {
                Text("作用于全部书")
                    .font(YYUI.font(11))
                    .foregroundStyle(YYColor.t3)
                    .padding(.horizontal, YYUI.s(14))
                    .padding(.bottom, YYUI.s(10))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: YYUI.s(6)) {
                    if isCreating, let draft = macDraft {
                        MacPendingRuleRow(rule: draft.rule, dark: dark)
                    }

                    if rules.isEmpty && !isCreating {
                        Text("从右侧常用着色规则点「使用」，或点右上角「新建」自定义。")
                            .font(YYUI.font(11))
                            .foregroundStyle(YYColor.t3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, YYUI.s(6))
                            .padding(.vertical, YYUI.s(8))
                    } else {
                        ForEach(rules, id: \.id) { rule in
                            MacColorRuleListItem(
                                rule: rule,
                                dark: dark,
                                selected: !macShowsCommon && !isCreating && activeID == rule.id,
                                select: { selectMacRule(rule) },
                                toggle: { on in setMacEnabled(rule, on) },
                                moveUp: rules.first?.id == rule.id ? nil : { moveMacRelative(rule, delta: -1) },
                                moveDown: rules.last?.id == rule.id ? nil : { moveMacRelative(rule, delta: 1) },
                                remove: {
                                    confirmDelete(rule) {
                                        removeMacRule(rule)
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

                    if bookID != nil, scope == .book, !shared.isEmpty {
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
                        Text("可拖动调整优先级，仅作用于显示并自动适配日夜纸色。")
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

            if !macShowsCommon {
                Rectangle().fill(YYColor.line).frame(height: 0.5)

                // Pinned left bottom bar: aligned seamlessly with right bottom bar, opens iPhone-identical 常用着色规则
                Button(String(localized: "＋ 常用规则")) {
                    withAnimation(YYMotion.quick) {
                        saveFeedback.reset()
                        macShowsCommon = true
                    }
                }
                .buttonStyle(YYButtonStyle(kind: .raised, wide: true))
                .padding(.horizontal, YYUI.s(14))
                .padding(.vertical, YYUI.s(11))
                .background(YYColor.bg)
            }
        }
    }

    @ViewBuilder
    private func macRightColumn(done: @escaping () -> Void) -> some View {
        if macShowsCommon {
            macCommonRightColumn(done: done)
        } else if let draft = macDraft {
            macRightColumnContent(draft: draft, done: done)
        } else {
            Color.clear
        }
    }

    private func macCommonRightColumn(done: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            // Header matching iPhone's 「加到这本书  常用着色规则」
            HStack(alignment: .center, spacing: YYUI.s(8)) {
                HStack(alignment: .firstTextBaseline, spacing: YYUI.s(8)) {
                    Text(activeBookTarget != nil ? String(localized: "加到这本书") : String(localized: "加到全部书"))
                        .font(YYUI.font(14.5, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text("常用着色规则")
                        .font(YYUI.font(12))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                Spacer(minLength: YYUI.s(8))
                YYSheetCloseButton(action: done)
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

    private func macRightColumnContent(draft: ColorRuleDraft, done: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            // Right header: current rule title + × close button (aligned to left header)
            HStack(alignment: .center, spacing: YYUI.s(8)) {
                Text(draft.isNew ? String(localized: "新建着色规则") : draft.rule.displayTitle)
                    .font(YYUI.font(14.5, .semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: YYUI.s(8))
                YYSheetCloseButton(action: done)
            }
            .frame(height: YYUI.s(50))
            .padding(.horizontal, YYUI.s(18))

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            ScrollView {
                ColorRuleEditorForm(core: core, bookID: bookID, draft: draft)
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

            // Pinned bottom bar: warm paper capsule buttons with in-place saved dissolve
            HStack(spacing: YYUI.s(8)) {
                if !draft.isNew {
                    Button("删除此规则") {
                        confirmDelete(draft.rule) {
                            deleteMacDraft(draft)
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

    // MARK: - macOS Two-Column State Helpers

    private var smartBlank: ColorRule {
        let unused = QUICK_PAIRS.first { p in
            !rules.contains { $0.kind == .pair && $0.pattern == p.open && $0.close == p.close }
        }
        return ColorRule(
            id: "",
            book: activeBookTarget,
            name: "",
            kind: .pair,
            pattern: unused?.open ?? "“",
            close: unused?.close ?? "”",
            includeDelimiters: true,
            color: rules.isEmpty ? "indigo" : "pine",
            darkColor: nil,
            style: .text,
            enabled: true,
            order: 0
        )
    }

    private func syncMacSelection(reset: Bool = false) {
        let dark = macDraft?.previewDark ?? (scheme == .dark)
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
            macDraft = ColorRuleDraft(rule: first, dark: dark)
        } else {
            macShowsCommon = true
            macDraft = ColorRuleDraft(rule: smartBlank, dark: dark)
        }
    }

    private func selectMacRule(_ rule: ColorRule) {
        let dark = macDraft?.previewDark ?? (scheme == .dark)
        macShowsCommon = false
        saveFeedback.reset()
        macDraft = ColorRuleDraft(rule: rule, dark: dark)
    }

    private func startNewMacRule() {
        let dark = macDraft?.previewDark ?? (scheme == .dark)
        macShowsCommon = false
        saveFeedback.reset()
        macDraft = ColorRuleDraft(rule: smartBlank, dark: dark)
    }

    private func setMacEnabled(_ rule: ColorRule, _ on: Bool) {
        setEnabled(rule, on)
        if macDraft?.rule.id == rule.id {
            macDraft?.rule.enabled = on
        }
    }

    private func moveMacRelative(_ rule: ColorRule, delta: Int) {
        moveRelative(rule, delta: delta)
        syncMacSelection()
    }

    private func moveMac(_ from: IndexSet, _ to: Int) {
        move(from, to)
        syncMacSelection()
    }

    private func saveMacDraft(_ draft: ColorRuleDraft) {
        do {
            if draft.rule.kind == .keyword {
                draft.commitPendingTermInput()
            }
            let saved = try core.saveColorRule(rule: draft.rule)
            if !draft.isNew, draft.originalBook != saved.book {
                NotificationCenter.default.post(name: .colorRulesChanged, object: draft.originalBook)
            }
            if bookID != nil {
                let targetScope: Scope = saved.book != nil ? .book : .all
                if scope != targetScope { scope = targetScope }
            }
            changed(saved.book)
            macDraft = ColorRuleDraft(rule: saved, dark: draft.previewDark)
            saveFeedback.trigger()
        } catch {
            failure = Library.message(for: error)
        }
    }

    private func deleteMacDraft(_ draft: ColorRuleDraft) {
        let gone = draft.rule
        do {
            try core.deleteColorRule(id: gone.id)
            changed(gone.book)
            showUndoToast([gone])
            syncMacSelection(reset: true)
        } catch {
            failure = Library.message(for: error)
        }
    }

    private func removeMacRule(_ rule: ColorRule) {
        guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        let wasSelected = macDraft?.rule.id == rule.id
        delete(IndexSet(integer: i))
        if wasSelected {
            syncMacSelection(reset: true)
        }
    }
    #endif
}

#if os(iOS)
/// Native `NavigationStack` editor destination for Settings (`我的 → 阅读 → 着色规则`),
/// owning its own confirmation dialog and error notice so alerts never conflict with the root list.
private struct PushedColorRuleEditorView: View {
    let core: YuyueCore
    let bookID: String?
    let draft: ColorRuleDraft
    let onCancel: () -> Void
    let onSave: (ColorRuleDraft) -> String?
    let onDelete: (ColorRuleDraft) -> String?

    @State private var confirming: YYConfirm?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                ColorRuleEditorForm(core: core, bookID: bookID, draft: draft)
                    .padding(.horizontal, YYUI.s(20))
                    .padding(.top, YYUI.s(6))
                    .padding(.bottom, YYUI.s(12))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            HStack(spacing: YYUI.s(8)) {
                if !draft.isNew {
                    Button("删除") {
                        let name = draft.rule.displayTitle
                        confirming = YYConfirm(
                            title: String(localized: "删除「\(name)」？"),
                            message: String(localized: "删除后，对应文字将恢复默认纸面墨色。"),
                            button: String(localized: "删除")
                        ) {
                            if let err = onDelete(draft) { failure = err }
                        }
                    }
                    .font(YYUI.font(12, .medium))
                    .foregroundStyle(YYColor.danger)
                    .buttonStyle(.plain)
                }
                Spacer(minLength: YYUI.s(8))
                Button("取消", action: onCancel)
                    .buttonStyle(YYButtonStyle(kind: .ghost))
                Button("保存") {
                    if let err = onSave(draft) { failure = err }
                }
                .buttonStyle(YYButtonStyle(kind: .main))
                .disabled(!draft.canSave)
            }
            .padding(.horizontal, YYUI.s(20))
            .padding(.top, YYUI.s(12))
            .padding(.bottom, YYUI.s(16))
            .fixedSize(horizontal: false, vertical: true)
            .background(YYColor.bg)
        }
        .background(YYColor.bg)
        .navigationTitle(draft.isNew ? String(localized: "新建着色规则") : String(localized: "编辑着色规则"))
        .navigationBarTitleDisplayMode(.inline)
        .yyConfirm($confirming)
        .yyNotice(String(localized: "保存失败"), message: failure ?? "",
                  isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }))
    }
}
#endif

#if os(macOS)
private struct MacColorRuleListItem: View {
    let rule: ColorRule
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
                    ColorRuleBadge(rule: rule, dark: dark)
                    VStack(alignment: .leading, spacing: YYUI.s(2)) {
                        Text(rule.displayTitle)
                            .font(YYUI.font(12, .semibold))
                            .foregroundStyle(rule.enabled ? YYColor.t1 : YYColor.t3)
                            .lineLimit(1)
                        HStack(spacing: YYUI.s(4)) {
                            Text(rule.patternSummary)
                                .font(rule.kind == .regex ? YYUI.font(10, design: .monospaced) : YYUI.font(10))
                                .foregroundStyle(YYColor.t3)
                                .lineLimit(1)
                            if rule.style != .text {
                                YYTag(text: rule.style.title)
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

private struct MacPendingRuleRow: View {
    let rule: ColorRule
    let dark: Bool

    var body: some View {
        HStack(spacing: YYUI.s(9)) {
            ColorRuleBadge(rule: rule, dark: dark)
            VStack(alignment: .leading, spacing: YYUI.s(2)) {
                Text("新建着色规则")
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

// MARK: - Compact live visual badges & preset chips

private struct ColorRuleBadge: View {
    let rule: ColorRule
    let dark: Bool

    var body: some View {
        let pair = ColorPairCache.resolve(spec: rule.color, darkOverride: rule.darkColor)
        let fg = Color(hex: dark ? pair.dark : pair.light)
        let paperBg = dark ? Color(hex: "#25262B") : Color(hex: "#FAF8F3")
        let tintBg = fg.opacity(dark ? 0.22 : 0.14)

        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rule.style == .tint ? tintBg : paperBg)
            Text(rule.badgeGlyph)
                .font(rule.kind == .regex ? .system(size: 11, weight: .semibold, design: .monospaced) : .system(size: 11.5, weight: .semibold, design: .serif))
                .foregroundStyle(fg)
                .underline(rule.style == .underline, color: fg)
                .overlay(alignment: .bottom) {
                    if rule.style == .wave {
                        ColorRuleFineWave(color: fg).offset(y: 2)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 4)
        }
        .frame(width: 40, height: 30)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(fg.opacity(dark ? 0.35 : 0.22), lineWidth: 0.75)
        )
        .opacity(rule.enabled ? 1 : 0.45)
    }
}

private struct ColorRuleRow: View {
    let rule: ColorRule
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
                    ColorRuleBadge(rule: rule, dark: dark)
                    VStack(alignment: .leading, spacing: YYUI.s(2.5)) {
                        Text(rule.displayTitle)
                            .font(YYUI.font(12, .semibold))
                            .foregroundStyle(rule.enabled ? YYColor.t1 : YYColor.t3)
                            .lineLimit(1)
                        HStack(spacing: YYUI.s(5)) {
                            Text(rule.patternSummary)
                                .font(rule.kind == .regex ? YYUI.font(10.5, design: .monospaced) : YYUI.font(10.5))
                                .foregroundStyle(rule.enabled ? YYColor.t2 : YYColor.t3)
                                .lineLimit(1)
                            if rule.kind == .pair, !rule.includeDelimiters {
                                YYTag(text: String(localized: "仅内部"))
                            }
                            if rule.kind == .regex {
                                YYTag(text: String(localized: "正则"))
                            }
                            if rule.style != .text {
                                YYTag(text: rule.style.title)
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
        .padding(.vertical, YYUI.s(9))
        .contextMenu {
            Button("编辑", systemImage: "pencil", action: edit)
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

// MARK: - Wrapping Flow Layout for Multi-Keyword Capsules

private struct KeywordChipsLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        var usedW: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > maxW {
                x = 0
                y += rowH + verticalSpacing
                rowH = 0
            }
            usedW = max(usedW, x + sz.width)
            x += sz.width + horizontalSpacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: proposal.width ?? usedW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX {
                x = bounds.minX
                y += rowH + verticalSpacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(sz))
            x += sz.width + horizontalSpacing
            rowH = max(rowH, sz.height)
        }
    }
}

// MARK: - Cursor-Aware Regex Field + Quick Symbol Capsule Strip

private struct RegexPatternControls: View {
    @Binding var pattern: String
    #if os(macOS)
    let makeFieldContainer: (AnyView) -> AnyView
    #endif

    var body: some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            #if os(macOS)
            RegexPatternControlsModern(pattern: $pattern, makeFieldContainer: makeFieldContainer)
            #else
            RegexPatternControlsModern(pattern: $pattern)
            #endif
        } else {
            #if os(macOS)
            RegexPatternControlsFallback(pattern: $pattern, makeFieldContainer: makeFieldContainer)
            #else
            RegexPatternControlsFallback(pattern: $pattern)
            #endif
        }
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct RegexPatternControlsModern: View {
    @Binding var pattern: String
    #if os(macOS)
    let makeFieldContainer: (AnyView) -> AnyView
    #endif
    @State private var textSelection: SwiftUI.TextSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: YYUI.s(8)) {
            #if os(macOS)
            makeFieldContainer(AnyView(
                TextField(
                    String(localized: "正则"),
                    text: $pattern,
                    selection: $textSelection,
                    prompt: Text("例如：第[一二三四五六七八九十百]+回 或 “([^”]*)”").foregroundStyle(YYColor.t3)
                )
                .textFieldStyle(.plain)
                .font(YYUI.font(11.5, design: .monospaced))
                .autocorrectionDisabled()
            ))
            #else
            YYField(label: String(localized: "正则")) {
                TextField(
                    String(localized: "正则"),
                    text: $pattern,
                    selection: $textSelection,
                    prompt: Text("例如：第[一二三四五六七八九十百]+回 或 “([^”]*)”").foregroundStyle(YYColor.t3)
                )
                .textFieldStyle(.plain)
                .font(YYUI.font(11.5, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            }
            #endif
            RegexQuickSymbolStrip { sym in
                var next = pattern
                let activeRange: Range<String.Index>? = switch textSelection?.indices {
                case .selection(let r): r
                default: nil
                }
                let caret = QuickRegexSymbol.apply(sym, into: &next, replacing: activeRange)
                pattern = next
                textSelection = SwiftUI.TextSelection(insertionPoint: caret)
            }
        }
    }
}

private struct RegexPatternControlsFallback: View {
    @Binding var pattern: String
    #if os(macOS)
    let makeFieldContainer: (AnyView) -> AnyView
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: YYUI.s(8)) {
            #if os(macOS)
            makeFieldContainer(AnyView(
                TextField(
                    String(localized: "正则"),
                    text: $pattern,
                    prompt: Text("例如：第[一二三四五六七八九十百]+回 或 “([^”]*)”").foregroundStyle(YYColor.t3)
                )
                .textFieldStyle(.plain)
                .font(YYUI.font(11.5, design: .monospaced))
                .autocorrectionDisabled()
            ))
            #else
            YYField(label: String(localized: "正则")) {
                TextField(
                    String(localized: "正则"),
                    text: $pattern,
                    prompt: Text("例如：第[一二三四五六七八九十百]+回 或 “([^”]*)”").foregroundStyle(YYColor.t3)
                )
                .textFieldStyle(.plain)
                .font(YYUI.font(11.5, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            }
            #endif
            RegexQuickSymbolStrip { sym in
                var next = pattern
                _ = QuickRegexSymbol.apply(sym, into: &next, replacing: nil)
                pattern = next
            }
        }
    }
}

/// Horizontal capsule strip matching `QUICK_PAIRS` 1:1 so mobile & desktop users never hunt for `|`, `()`, `[]` on an IME.
private struct RegexQuickSymbolStrip: View {
    let onInsert: (QuickRegexSymbol) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: YYUI.s(6)) {
                ForEach(QUICK_REGEX_SYMBOLS) { sym in
                    Button {
                        onInsert(sym)
                    } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: sym.insert)
                                .font(.system(size: YYUI.s(11.5), weight: .semibold, design: .monospaced))
                                .foregroundStyle(YYColor.t1)
                            Text(sym.label)
                                .font(YYUI.font(10))
                                .foregroundStyle(YYColor.t3)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(YYColor.inset, in: Capsule())
                    }
                    .buttonStyle(YYPressStyle(scale: 0.95))
                    .accessibilityLabel(Text("\(sym.insert) \(sym.label)"))
                }
            }
            .padding(.vertical, 1)
        }
    }
}

// MARK: - Shared Live Paper Preview Card (Reused by Full Editor & Selection Quick-Color Sheet)

private struct ColorRuleLivePreviewCard: View {
    let rule: ColorRule
    let bookID: String?
    let preview: ColorRulePreview?
    let detail: BookDetail?
    let canSave: Bool
    @Binding var previewDark: Bool

    var body: some View {
        let paper = previewDark ? Paper.kamiNight.tokens : Paper.kami.tokens
        let pair = ColorPairCache.resolve(spec: rule.color, darkOverride: rule.darkColor)
        let fg = Color(hex: previewDark ? pair.dark : pair.light)
        let bg = fg.opacity(previewDark ? 0.22 : 0.14)

        #if os(macOS)
        let specimenBg = previewDark ? paper.bg : Color(hex: "#F3EFE5")
        let specimenBorder = previewDark ? Color.white.opacity(0.16) : Color(hex: "#D7CFC2")

        VStack(alignment: .leading, spacing: YYUI.s(8)) {
            HStack(spacing: 6) {
                if let error = preview?.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(YYUI.font(10.5, .medium))
                        .foregroundStyle(YYColor.danger)
                } else if let p = preview, canSave {
                    let countLabel: String = if bookID != nil {
                        p.count == 0
                            ? String(localized: "这本书暂未匹配到")
                            : String(localized: "本书匹配 \(p.count)\(p.more ? "+" : "") 处")
                    } else {
                        p.count == 0
                            ? String(localized: "示例预览")
                            : String(localized: "示例匹配 \(p.count) 处")
                    }
                    Text(countLabel)
                        .font(YYUI.font(11, .semibold))
                        .foregroundStyle(YYColor.t2)
                } else {
                    Text("实时预览")
                        .font(YYUI.font(11, .medium))
                        .foregroundStyle(YYColor.t2)
                }
                Spacer()
                Button {
                    withAnimation(YYMotion.quick) { previewDark.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: previewDark ? "moon.fill" : "sun.max.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(previewDark ? String(localized: "夜间纸") : String(localized: "日间纸"))
                            .font(YYUI.font(10, .medium))
                    }
                    .foregroundStyle(YYColor.t2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(YYColor.inset, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: YYUI.s(5)) {
                if let first = preview?.first {
                    Text(styledSample(lead: first.lead, matched: first.matched, tail: first.tail, fg: fg, bg: bg, baseInk: paper.ink))
                        .font(.system(size: YYUI.s(13.5), design: .serif))
                        .lineSpacing(YYUI.s(13.5) * 0.5)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(fallbackStyledSample(fg: fg, bg: bg, baseInk: paper.ink))
                        .font(.system(size: YYUI.s(13.5), design: .serif))
                        .lineSpacing(YYUI.s(13.5) * 0.5)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let first = preview?.first, let title = detail?.chapterTitle(for: first.section) {
                    Text(String(localized: "来自：\(title)"))
                        .font(YYUI.font(9.5))
                        .foregroundStyle(paper.ink.opacity(0.48))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, YYUI.s(12))
            .padding(.vertical, YYUI.s(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(specimenBg, in: RoundedRectangle(cornerRadius: YYUI.s(9), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: YYUI.s(9), style: .continuous)
                    .strokeBorder(specimenBorder, lineWidth: 1)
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
        .animation(YYMotion.quick, value: rule.color)
        .animation(YYMotion.quick, value: rule.style)
        .animation(YYMotion.quick, value: rule.includeDelimiters)
        .animation(YYMotion.quick, value: previewDark)
        #else
        VStack(alignment: .leading, spacing: YYUI.s(8)) {
            HStack(spacing: 6) {
                if let error = preview?.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(YYUI.font(10.5, .medium))
                        .foregroundStyle(YYColor.danger)
                } else if let p = preview, canSave {
                    let countLabel: String = if bookID != nil {
                        p.count == 0
                            ? String(localized: "这本书暂未匹配到")
                            : String(localized: "本书匹配 \(p.count)\(p.more ? "+" : "") 处")
                    } else {
                        p.count == 0
                            ? String(localized: "示例预览")
                            : String(localized: "示例匹配 \(p.count) 处")
                    }
                    Text(countLabel)
                        .font(YYUI.font(10.5, .semibold))
                        .foregroundStyle(paper.ink.opacity(0.75))
                } else {
                    Text("实时预览")
                        .font(YYUI.font(10.5, .medium))
                        .foregroundStyle(paper.ink.opacity(0.55))
                }
                Spacer()
                Button {
                    withAnimation(YYMotion.quick) { previewDark.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: previewDark ? "moon.fill" : "sun.max.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(previewDark ? String(localized: "夜间纸") : String(localized: "日间纸"))
                            .font(YYUI.font(9.5, .medium))
                    }
                    .foregroundStyle(paper.ink.opacity(0.75))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(paper.ink.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if let first = preview?.first {
                Text(styledSample(lead: first.lead, matched: first.matched, tail: first.tail, fg: fg, bg: bg, baseInk: paper.ink))
                    .font(.system(size: YYUI.s(13.5), design: .serif))
                    .lineSpacing(YYUI.s(13.5) * 0.55)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(fallbackStyledSample(fg: fg, bg: bg, baseInk: paper.ink))
                    .font(.system(size: YYUI.s(13.5), design: .serif))
                    .lineSpacing(YYUI.s(13.5) * 0.55)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let first = preview?.first, let title = detail?.chapterTitle(for: first.section) {
                Text(String(localized: "来自：\(title)"))
                    .font(YYUI.font(9.5))
                    .foregroundStyle(paper.ink.opacity(0.45))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, YYUI.s(14))
        .padding(.vertical, YYUI.s(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.bg, in: RoundedRectangle(cornerRadius: YYUI.s(13), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: YYUI.s(13), style: .continuous)
                .strokeBorder(previewDark ? Color.white.opacity(0.12) : YYColor.line, lineWidth: 0.5)
        )
        .animation(YYMotion.quick, value: rule.color)
        .animation(YYMotion.quick, value: rule.style)
        .animation(YYMotion.quick, value: rule.includeDelimiters)
        #endif
    }

    private func styledSample(lead: String, matched: String, tail: String, fg: Color, bg: Color, baseInk: Color) -> AttributedString {
        var head = AttributedString(lead)
        head.foregroundColor = baseInk
        var hit = AttributedString(matched)
        hit.foregroundColor = fg
        if rule.style == .tint { hit.backgroundColor = bg }
        if rule.style == .underline { hit.underlineStyle = Text.LineStyle(pattern: .solid, color: fg) }
        if rule.style == .wave { hit.underlineStyle = Text.LineStyle(pattern: .dot, color: fg.opacity(0.65)) }
        var end = AttributedString(tail)
        end.foregroundColor = baseInk
        return head + hit + end
    }

    private func fallbackStyledSample(fg: Color, bg: Color, baseInk: Color) -> AttributedString {
        switch rule.kind {
        case .pair where !rule.pattern.isEmpty && !rule.close.isEmpty:
            let sampleWord = String(localized: "我买几个橘子去。")
            if rule.includeDelimiters {
                return styledSample(
                    lead: String(localized: "他说："),
                    matched: "\(rule.pattern)\(sampleWord)\(rule.close)",
                    tail: String(localized: "我看那边月台。"),
                    fg: fg, bg: bg, baseInk: baseInk
                )
            } else {
                return styledSample(
                    lead: "\(String(localized: "他说："))\(rule.pattern)",
                    matched: sampleWord,
                    tail: "\(rule.close)\(String(localized: "我看那边月台。"))",
                    fg: fg, bg: bg, baseInk: baseInk
                )
            }
        case .keyword:
            if let first = rule.keywordTerms.first {
                return styledSample(
                    lead: String(localized: "文中出现的"),
                    matched: first,
                    tail: String(localized: "都会按此颜色显示。"),
                    fg: fg, bg: bg, baseInk: baseInk
                )
            }
            return styledSample(
                lead: String(localized: "他说："),
                matched: String(localized: "“我买几个橘子去。”"),
                tail: String(localized: "（实时效果预览）"),
                fg: fg, bg: bg, baseInk: baseInk
            )
        default:
            return styledSample(
                lead: String(localized: "他说："),
                matched: String(localized: "“我买几个橘子去。”"),
                tail: String(localized: "（实时效果预览）"),
                fg: fg, bg: bg, baseInk: baseInk
            )
        }
    }
}

// MARK: - In-Sheet Color Rule Editor Form (Live Paper Preview + Multi-Keyword Chips + Regex Symbol Bar + Palette + Style)

private struct ColorRuleEditorForm: View {
    let core: YuyueCore
    let bookID: String?
    @Bindable var draft: ColorRuleDraft

    private let palette = colorPalette()
    @Environment(\.colorScheme) private var scheme
    #if os(macOS)
    private enum FocusField: Hashable { case pattern, close, name }
    @FocusState private var focusedField: FocusField?
    #endif

    var body: some View {
        let effective = draft.effectiveRuleForPreview
        VStack(alignment: .leading, spacing: YYUI.s(10)) {
            ColorRuleLivePreviewCard(
                rule: effective,
                bookID: bookID,
                preview: draft.preview,
                detail: draft.detail,
                canSave: draft.canSave,
                previewDark: $draft.previewDark
            )

            // 1. Match mode + inputs
            YYGroup {
                VStack(alignment: .leading, spacing: YYUI.s(10)) {
                    YYSegments(
                        items: [
                            (ColorRuleKind.pair, String(localized: "符号包裹")),
                            (.keyword, String(localized: "指定词句")),
                            (.regex, String(localized: "正则表达式")),
                        ],
                        selection: $draft.rule.kind,
                        small: true
                    )

                    switch draft.rule.kind {
                    case .pair:
                        pairControls
                    case .keyword:
                        keywordControls
                    case .regex:
                        #if os(macOS)
                        RegexPatternControls(
                            pattern: $draft.rule.pattern,
                            makeFieldContainer: { field in
                                AnyView(
                                    macLabeledInput(label: String(localized: "正则"), focused: focusedField == .pattern) {
                                        field.focused($focusedField, equals: .pattern)
                                    }
                                )
                            }
                        )
                        #else
                        RegexPatternControls(pattern: $draft.rule.pattern)
                        #endif
                        if draft.rule.pattern.contains("(") {
                            YYRow(title: String(localized: "仅着色第一对括号内的文字")) {
                                YYSwitch(
                                    isOn: Binding(get: { !draft.rule.includeDelimiters }, set: { draft.rule.includeDelimiters = !$0 }),
                                    label: String(localized: "仅着色第一对括号内的文字")
                                )
                            }
                        }
                    }
                }
                .padding(.vertical, YYUI.s(10))
            }

            // 2. Color & style picker
            YYGroup {
                VStack(alignment: .leading, spacing: YYUI.s(9)) {
                    HStack {
                        Text("文字颜色")
                            .font(YYUI.font(11.5, .medium))
                            .foregroundStyle(YYColor.t1)
                        Spacer()
                        Text(YYHexColor.swatchLabel(for: draft.rule.color, palette: palette))
                            .font(YYUI.font(10.5, .medium))
                            .foregroundStyle(YYColor.t2)
                    }
                    ColorSwatchStrip(
                        selectedSpec: draft.rule.color,
                        allowAuto: false,
                        dark: draft.previewDark
                    ) { picked in
                        if let picked {
                            draft.rule.color = picked
                            draft.rule.darkColor = nil
                        }
                    }
                }
                .padding(.vertical, YYUI.s(9))

                HStack(spacing: YYUI.s(10)) {
                    Text("强调样式")
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t1)
                        .fixedSize()
                    Spacer(minLength: YYUI.s(8))
                    YYSegments(
                        items: [
                            (ColorRuleStyle.text, String(localized: "纯变色")),
                            (.tint, String(localized: "淡底色")),
                            (.underline, String(localized: "细下划线")),
                            (.wave, String(localized: "波浪线")),
                        ],
                        selection: $draft.rule.style,
                        small: true
                    )
                    .fixedSize()
                }
                .frame(minHeight: YYUI.s(38))
            }

            // 3. Name & Scope
            YYGroup {
                #if os(macOS)
                macLabeledInput(label: String(localized: "名称"), focused: focusedField == .name) {
                    TextField(
                        String(localized: "名称"),
                        text: $draft.rule.name,
                        prompt: Text("选填，如：对话引号、主角名").foregroundStyle(YYColor.t3)
                    )
                    .textFieldStyle(.plain)
                    .font(YYUI.font(12))
                    .focused($focusedField, equals: .name)
                }
                .padding(.vertical, YYUI.s(7))
                #else
                YYField(label: String(localized: "名称")) {
                    TextField(
                        String(localized: "名称"),
                        text: $draft.rule.name,
                        prompt: Text("选填，如：对话引号、主角名").foregroundStyle(YYColor.t3)
                    )
                    .textFieldStyle(.plain)
                    .font(YYUI.font(11.5))
                }
                #endif
                if let bookID {
                    HStack(spacing: YYUI.s(10)) {
                        Text("适用书籍")
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.t1)
                        Spacer()
                        YYSegments(
                            items: [(true, String(localized: "这本书")), (false, String(localized: "全部书"))],
                            selection: Binding(get: { draft.rule.book != nil }, set: { draft.rule.book = $0 ? bookID : nil }),
                            small: true
                        )
                        .fixedSize()
                    }
                    .frame(minHeight: YYUI.s(38))
                }
            }
        }
        .onChange(of: draft.rule.kind) { oldKind, newKind in
            guard draft.isNew else { return }
            if oldKind == .pair && (newKind == .keyword || newKind == .regex) {
                if QUICK_PAIRS.contains(where: { $0.open == draft.rule.pattern && $0.close == draft.rule.close }) {
                    draft.rule.pattern = ""
                    draft.rule.close = ""
                }
                #if os(macOS)
                Task { @MainActor in focusedField = .pattern }
                #endif
            } else if newKind == .pair && draft.rule.pattern.isEmpty && draft.rule.close.isEmpty {
                draft.rule.pattern = "“"
                draft.rule.close = "”"
            }
        }
        .task(id: PreviewKey(draft: draft)) { await refreshPreview() }
        .task(id: draft.token) {
            if let bookID { draft.detail = try? core.book(id: bookID) }
        }
    }

    // MARK: Multi-Keyword Controls (Flat YYField + ColorRuleBadge-Styled Capsules)

    @ViewBuilder
    private var keywordControls: some View {
        let terms = draft.rule.keywordTerms
        let hasPending = !draft.pendingTermInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let dark = scheme == .dark
        let pair = ColorPairCache.resolve(spec: draft.rule.color, darkOverride: draft.rule.darkColor)
        let fg = Color(hex: dark ? pair.dark : pair.light)
        let paperBg = dark ? Color(hex: "#25262B") : Color(hex: "#FAF8F3")
        let chipBg = draft.rule.style == .tint ? fg.opacity(dark ? 0.22 : 0.14) : paperBg

        #if os(macOS)
        macLabeledInput(label: String(localized: "词句"), focused: focusedField == .pattern) {
            HStack(spacing: 6) {
                TextField(
                    String(localized: "词句"),
                    text: $draft.pendingTermInput,
                    prompt: Text(terms.isEmpty ? String(localized: "输入人名或词句后回车，支持添加多个") : String(localized: "继续添加同色词句，回车确认")).foregroundStyle(YYColor.t3)
                )
                .textFieldStyle(.plain)
                .font(YYUI.font(12))
                .autocorrectionDisabled()
                .focused($focusedField, equals: .pattern)
                .onSubmit {
                    withAnimation(YYMotion.quick) { _ = draft.commitPendingTermInput() }
                }
                if hasPending {
                    Button {
                        withAnimation(YYMotion.quick) { _ = draft.commitPendingTermInput() }
                    } label: {
                        Text("＋ 添加")
                            .font(YYUI.font(10.5, .semibold))
                            .foregroundStyle(YYTint.standard.onSoft)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(YYTint.standard.soft, in: Capsule())
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                }
            }
        }
        .onChange(of: draft.pendingTermInput) { _, newValue in
            if newValue.contains(where: { "\n|、，".contains($0) }) {
                withAnimation(YYMotion.quick) { _ = draft.commitPendingTermInput(newValue) }
            }
        }
        #else
        HStack(spacing: YYUI.s(8)) {
            YYField(label: String(localized: "词句")) {
                TextField(
                    String(localized: "词句"),
                    text: $draft.pendingTermInput,
                    prompt: Text(terms.isEmpty ? String(localized: "输入词句后点「添加」，支持添加多个") : String(localized: "继续添加同色词句")).foregroundStyle(YYColor.t3)
                )
                .textFieldStyle(.plain)
                .font(YYUI.font(11.5))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .onSubmit {
                    withAnimation(YYMotion.quick) { _ = draft.commitPendingTermInput() }
                }
            }
            if hasPending {
                Button("＋ 添加") {
                    withAnimation(YYMotion.quick) { _ = draft.commitPendingTermInput() }
                }
                .buttonStyle(YYButtonStyle(kind: .card, size: .small))
            }
        }
        .onChange(of: draft.pendingTermInput) { _, newValue in
            if newValue.contains(where: { "\n|、，".contains($0) }) {
                withAnimation(YYMotion.quick) { _ = draft.commitPendingTermInput(newValue) }
            }
        }
        #endif

        if !terms.isEmpty {
            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                KeywordChipsLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(terms, id: \.self) { term in
                        HStack(spacing: 4) {
                            Text(verbatim: term)
                                .font(.system(size: YYUI.s(11.5), weight: .semibold, design: .serif))
                                .foregroundStyle(fg)
                                .underline(draft.rule.style == .underline, color: fg)
                                .overlay(alignment: .bottom) {
                                    if draft.rule.style == .wave {
                                        ColorRuleFineWave(color: fg).offset(y: 1.5)
                                    }
                                }
                                .lineLimit(1)
                            Button {
                                withAnimation(YYMotion.quick) { draft.removeKeywordTerm(term) }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(fg.opacity(0.65))
                                    .frame(width: 15, height: 15)
                                    .contentShape(.circle)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("移出 \(term)"))
                        }
                        .padding(.leading, 9)
                        .padding(.trailing, 5)
                        .padding(.vertical, 4)
                        .background(chipBg, in: Capsule())
                        .overlay(Capsule().strokeBorder(fg.opacity(dark ? 0.35 : 0.24), lineWidth: 0.75))
                    }
                }
                Text(String(localized: "已添 \(terms.count) 个词 · 共享同一配色，空格可直接用于英文短语"))
                    .font(YYUI.font(10))
                    .foregroundStyle(YYColor.t3)
            }
            .animation(YYMotion.quick, value: draft.rule.color)
            .animation(YYMotion.quick, value: draft.rule.style)
        }
    }

    #if os(macOS)
    private func macLabeledInput<Field: View>(label: String, focused: Bool, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: YYUI.s(10)) {
            Text(label)
                .font(YYUI.font(11.5, .medium))
                .foregroundStyle(YYColor.t1)
                .frame(width: YYUI.s(32), alignment: .leading)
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
    #endif

    // MARK: Pair controls (quick symbol chips + custom inputs + delimiter range toggle)

    @ViewBuilder
    private var pairControls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: YYUI.s(6)) {
                ForEach(QUICK_PAIRS) { preset in
                    let on = draft.rule.pattern == preset.open && draft.rule.close == preset.close
                    Button {
                        withAnimation(YYMotion.quick) {
                            draft.rule.pattern = preset.open
                            draft.rule.close = preset.close
                        }
                    } label: {
                        Text(preset.label)
                            .font(.system(size: YYUI.s(12), weight: on ? .semibold : .regular, design: .serif))
                            .foregroundStyle(on ? YYTint.standard.onSoft : YYColor.t2)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(on ? YYTint.standard.soft : YYColor.inset, in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? YYTint.standard.edge : .clear, lineWidth: 0.75))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.95))
                }
            }
            .padding(.vertical, 1)
        }

        HStack(spacing: YYUI.s(8)) {
            delimiterBox(label: String(localized: "起始"), text: $draft.rule.pattern, prompt: "“", isClose: false)
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(YYColor.t3)
            delimiterBox(label: String(localized: "结束"), text: $draft.rule.close, prompt: "”", isClose: true)
        }

        HStack(spacing: YYUI.s(10)) {
            Text("着色范围")
                .font(YYUI.font(11.5))
                .foregroundStyle(YYColor.t1)
            Spacer()
            YYSegments(
                items: [(true, String(localized: "含符号")), (false, String(localized: "仅内部文字"))],
                selection: $draft.rule.includeDelimiters,
                small: true
            )
            .fixedSize()
        }
        .padding(.top, YYUI.s(2))
    }

    private func delimiterBox(label: String, text: Binding<String>, prompt: String, isClose: Bool) -> some View {
        #if os(macOS)
        let field: FocusField = isClose ? .close : .pattern
        let focused = focusedField == field
        return HStack(spacing: 6) {
            Text(label)
                .font(YYUI.font(10.5))
                .foregroundStyle(YYColor.t3)
            TextField(label, text: text, prompt: Text(prompt).foregroundStyle(YYColor.t3))
                .textFieldStyle(.plain)
                .font(.system(size: YYUI.s(13), weight: .semibold, design: .serif))
                .multilineTextAlignment(.center)
                .autocorrectionDisabled()
                .focused($focusedField, equals: field)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: YYUI.s(32))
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
        #else
        HStack(spacing: 6) {
            Text(label)
                .font(YYUI.font(10.5))
                .foregroundStyle(YYColor.t3)
            TextField(label, text: text, prompt: Text(prompt).foregroundStyle(YYColor.t3))
                .textFieldStyle(.plain)
                .font(.system(size: YYUI.s(13), weight: .semibold, design: .serif))
                .multilineTextAlignment(.center)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        #endif
    }

    private struct PreviewKey: Equatable {
        let token: UUID
        let kind: ColorRuleKind
        let pattern: String
        let pendingTerm: String
        let close: String
        let includeDelimiters: Bool

        init(draft: ColorRuleDraft) {
            token = draft.token
            kind = draft.rule.kind
            pattern = draft.rule.pattern
            pendingTerm = draft.pendingTermInput
            close = draft.rule.close
            includeDelimiters = draft.rule.includeDelimiters
        }
    }

    private func refreshPreview() async {
        try? await Task.sleep(for: .milliseconds(160))
        guard !Task.isCancelled else { return }
        let core = core, book = bookID, rule = draft.effectiveRuleForPreview
        let found = await Self.previewRule(core, book: book, rule: rule)
        guard !Task.isCancelled else { return }
        draft.preview = found
    }

    @concurrent nonisolated private static func previewRule(_ core: YuyueCore, book: String?, rule: ColorRule) async -> ColorRulePreview? {
        try? core.previewColorRule(book: book, rule: rule)
    }
}

// MARK: - Selection Quick-Color Sheet (Native ColorRules Styling: Live Preview + Append + Inline Swatches)

/// Triggered from `SelectionCard`'s 「着色」 action: lets readers append the selected word to an
/// existing keyword rule in one tap, or create a new keyword rule with live preview, 5-column
/// `ColorSwatchStrip`, emphasis style, and scope — or jump to the full rule editor via 「更多设置」.
struct SelectionColorRuleSheet: View {
    let core: YuyueCore
    let bookID: String
    let bookTitle: String
    let rawText: String
    let onApplied: (Library.Toast) -> Void
    let onOpenFullEditor: (ColorRule) -> Void
    let done: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var colorSpec = "indigo"
    @State private var style: ColorRuleStyle = .text
    @State private var forBook = true
    @State private var previewDark = false
    @State private var preview: ColorRulePreview?
    @State private var detail: BookDetail?
    @State private var appendable: [ColorRule] = []
    @State private var failure: String?

    private let palette = colorPalette()

    private var trimmed: String {
        rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isMultiParagraph: Bool {
        trimmed.contains("\n") || trimmed.contains("\r")
    }

    private var displayWord: String {
        trimmed.count > 14 ? "\(trimmed.prefix(14))…" : trimmed
    }

    private var draftRule: ColorRule {
        ColorRule(
            id: "",
            book: forBook ? bookID : nil,
            name: "",
            kind: .keyword,
            pattern: trimmed,
            close: "",
            includeDelimiters: true,
            color: colorSpec,
            darkColor: nil,
            style: style,
            enabled: true,
            order: 0
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            YYSheetHeader(
                title: String(localized: "着色规则"),
                subtitle: "“\(displayWord)”",
                close: done
            )
            .padding(.leading, YYUI.s(20))
            .padding(.trailing, YYUI.s(16))
            .padding(.top, YYUI.sheetTop)
            .padding(.bottom, YYUI.s(8))

            ScrollView {
                VStack(alignment: .leading, spacing: YYUI.s(12)) {
                    if isMultiParagraph {
                        YYGroup {
                            Label(
                                String(localized: "着色规则按段落匹配正文，当前选中的内容跨了多个段落，请重新选中同一段内的词句。"),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(YYUI.font(11.5))
                            .foregroundStyle(YYColor.warn)
                            .padding(.vertical, YYUI.s(10))
                        }
                    } else {
                        ColorRuleLivePreviewCard(
                            rule: draftRule,
                            bookID: bookID,
                            preview: preview,
                            detail: detail,
                            canSave: !trimmed.isEmpty,
                            previewDark: $previewDark
                        )

                        if trimmed.count > 30 {
                            Label(
                                String(localized: "选中内容较长（\(trimmed.count) 字），着色规则更适合人名与短词；标记单句建议直接划线。"),
                                systemImage: "info.circle"
                            )
                            .font(YYUI.font(10.5))
                            .foregroundStyle(YYColor.t2)
                            .padding(.horizontal, YYUI.s(4))
                        }

                        if !appendable.isEmpty {
                            VStack(alignment: .leading, spacing: YYUI.s(6)) {
                                Text("补充到已有规则")
                                    .font(YYUI.font(11, .medium))
                                    .foregroundStyle(YYColor.t3)
                                    .padding(.leading, YYUI.s(4))
                                YYGroup {
                                    ForEach(appendable, id: \.id) { rule in
                                        let already = rule.keywordTerms.contains(trimmed)
                                        HStack(spacing: YYUI.s(10)) {
                                            Button { toggleMembership(in: rule) } label: {
                                                HStack(spacing: YYUI.s(10)) {
                                                    ColorRuleBadge(rule: rule, dark: scheme == .dark)
                                                    VStack(alignment: .leading, spacing: YYUI.s(2.5)) {
                                                        Text(rule.displayTitle)
                                                            .font(YYUI.font(12, .semibold))
                                                            .foregroundStyle(YYColor.t1)
                                                            .lineLimit(1)
                                                        HStack(spacing: YYUI.s(5)) {
                                                            Text(rule.patternSummary)
                                                                .font(YYUI.font(10.5))
                                                                .foregroundStyle(YYColor.t2)
                                                                .lineLimit(1)
                                                            if rule.style != .text {
                                                                YYTag(text: rule.style.title)
                                                            }
                                                            if rule.book == nil {
                                                                YYTag(text: String(localized: "全部书"))
                                                            }
                                                        }
                                                    }
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                }
                                                .contentShape(.rect)
                                            }
                                            .buttonStyle(.plain)

                                            Button(already ? String(localized: "已加入") : String(localized: "＋ 加入")) {
                                                toggleMembership(in: rule)
                                            }
                                            .buttonStyle(YYButtonStyle(kind: already ? .plain : .card, size: .small, ink: already ? YYColor.t3 : nil))
                                        }
                                        .padding(.vertical, YYUI.s(9))
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: YYUI.s(6)) {
                            Text("新建着色规则")
                                .font(YYUI.font(11, .medium))
                                .foregroundStyle(YYColor.t3)
                                .padding(.leading, YYUI.s(4))
                            YYGroup {
                                VStack(alignment: .leading, spacing: YYUI.s(9)) {
                                    HStack {
                                        Text("文字颜色")
                                            .font(YYUI.font(11.5, .medium))
                                            .foregroundStyle(YYColor.t1)
                                        Spacer()
                                        Text(YYHexColor.swatchLabel(for: colorSpec, palette: palette))
                                            .font(YYUI.font(10.5, .medium))
                                            .foregroundStyle(YYColor.t2)
                                    }
                                    ColorSwatchStrip(
                                        selectedSpec: colorSpec,
                                        allowAuto: false,
                                        dark: previewDark
                                    ) { picked in
                                        if let picked { colorSpec = picked }
                                    }
                                }
                                .padding(.vertical, YYUI.s(9))

                                HStack(spacing: YYUI.s(10)) {
                                    Text("强调样式")
                                        .font(YYUI.font(11.5))
                                        .foregroundStyle(YYColor.t1)
                                        .fixedSize()
                                    Spacer(minLength: YYUI.s(8))
                                    YYSegments(
                                        items: [
                                            (ColorRuleStyle.text, String(localized: "纯变色")),
                                            (.tint, String(localized: "淡底色")),
                                            (.underline, String(localized: "细下划线")),
                                            (.wave, String(localized: "波浪线")),
                                        ],
                                        selection: $style,
                                        small: true
                                    )
                                    .fixedSize()
                                }
                                .frame(minHeight: YYUI.s(38))

                                HStack(spacing: YYUI.s(10)) {
                                    Text("用于")
                                        .font(YYUI.font(11.5))
                                        .foregroundStyle(YYColor.t1)
                                    Spacer()
                                    YYSegments(
                                        items: [(true, String(localized: "这本书")), (false, String(localized: "全部书"))],
                                        selection: $forBook,
                                        small: true
                                    )
                                    .fixedSize()
                                }
                                .frame(minHeight: YYUI.s(38))
                            }
                        }
                    }
                }
                .padding(.horizontal, YYUI.s(20))
                .padding(.top, YYUI.s(4))
                .padding(.bottom, YYUI.s(12))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            if isMultiParagraph {
                YYSheetFooter(primaryTitle: String(localized: "完成"), onPrimary: done)
            } else {
                YYSheetFooter(
                    extraTitle: String(localized: "更多设置"),
                    extra: { onOpenFullEditor(draftRule) },
                    primaryTitle: String(localized: "新建并着色"),
                    onPrimary: createRule,
                    primaryDisabled: trimmed.isEmpty
                )
            }
        }
        .background(YYColor.bg)
        #if os(macOS)
        .frame(width: YYUI.s(460), height: YYUI.s(540))
        .paperWindow()
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .yyNotice(String(localized: "保存失败"), message: failure ?? "",
                  isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }))
        .onAppear {
            previewDark = scheme == .dark
            loadExisting()
        }
        .task(id: trimmed) {
            guard !isMultiParagraph, !trimmed.isEmpty else { return }
            detail = try? core.book(id: bookID)
            let rule = draftRule
            let core = core, bookID = bookID
            preview = await Self.previewRule(core, book: bookID, rule: rule)
        }
    }

    private func loadExisting() {
        let mine = (try? core.colorRules(book: bookID)) ?? []
        let shared = (try? core.colorRules(book: nil)) ?? []
        appendable = (mine + shared).filter { $0.kind == .keyword }
        let usedColors = Set(mine.map(\.color))
        if let fresh = palette.first(where: { !usedColors.contains($0.id) }) {
            colorSpec = fresh.id
        } else if let fallback = palette.dropFirst(3).first {
            colorSpec = fallback.id
        }
    }

    private func toggleMembership(in rule: ColorRule) {
        let prev = rule
        var terms = rule.keywordTerms
        if terms.contains(trimmed) {
            if terms.count <= 1 {
                failure = String(localized: "规则中仅剩这一个词，请在着色规则列表中删除整条规则。")
                return
            }
            terms.removeAll { $0 == trimmed }
            var updated = rule
            updated.pattern = terms.joined(separator: "\n")
            do {
                let saved = try core.saveColorRule(rule: updated)
                NotificationCenter.default.post(name: .colorRulesChanged, object: saved.book)
                done()
                onApplied(Library.Toast(
                    icon: "drop.halffull",
                    title: String(localized: "已从“\(saved.displayTitle)”移出"),
                    detail: String(localized: "“\(displayWord)”已恢复默认墨色")
                ) {
                    _ = try? core.saveColorRule(rule: prev)
                    NotificationCenter.default.post(name: .colorRulesChanged, object: prev.book)
                })
            } catch {
                failure = Library.message(for: error)
            }
        } else {
            terms.append(trimmed)
            var updated = rule
            updated.pattern = terms.joined(separator: "\n")
            updated.enabled = true
            do {
                let saved = try core.saveColorRule(rule: updated)
                NotificationCenter.default.post(name: .colorRulesChanged, object: saved.book)
                done()
                onApplied(Library.Toast(
                    icon: "drop.halffull",
                    title: String(localized: "已加入“\(saved.displayTitle)”"),
                    detail: String(localized: "“\(displayWord)”全书已实时着色")
                ) {
                    _ = try? core.saveColorRule(rule: prev)
                    NotificationCenter.default.post(name: .colorRulesChanged, object: prev.book)
                })
            } catch {
                failure = Library.message(for: error)
            }
        }
    }

    private func createRule() {
        guard !isMultiParagraph, !trimmed.isEmpty else { return }
        do {
            let saved = try core.saveColorRule(rule: draftRule)
            NotificationCenter.default.post(name: .colorRulesChanged, object: saved.book)
            done()
            let scopeLabel = forBook ? String(localized: "仅用于这本书") : String(localized: "用于全部书")
            onApplied(Library.Toast(
                icon: "drop.halffull",
                title: String(localized: "已给“\(displayWord)”全书着色"),
                detail: "\(YYHexColor.swatchLabel(for: saved.color, palette: palette)) · \(scopeLabel)"
            ) {
                try? core.deleteColorRule(id: saved.id)
                NotificationCenter.default.post(name: .colorRulesChanged, object: saved.book)
            })
        } catch {
            failure = Library.message(for: error)
        }
    }

    @concurrent nonisolated private static func previewRule(_ core: YuyueCore, book: String?, rule: ColorRule) async -> ColorRulePreview? {
        try? core.previewColorRule(book: book, rule: rule)
    }
}
