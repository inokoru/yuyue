#if os(macOS)
import AVFoundation
import SwiftUI
import YuyueCore

/// Mac：全局统一的「选择声音」面板（朗读换声音、人物声音、查词发音音色共用）——
/// 顶部搜索、全部语言与男女声筛选，左侧按来源细分分类，右侧分组列表，支持悬停与点击试听。
struct MacVoicePickerPanel: View {
    let language: String
    let bookID: String?
    let selectedID: String?
    /// 《书名》, for the line at the bottom; nil when there is no book (a show's host).
    let sampleSource: String?
    let onPreview: (any Voice) -> Void
    let onSelect: (any Voice) -> Void
    let onOpenClone: (_ existingID: String?, _ initialName: String) -> Void
    let onOpenCloneDetail: (String) -> Void
    let onClose: () -> Void
    /// Pushed inside 人物声音: ‹ and whose voice it is (宝玉的声音), above the search.
    var title: String? = nil
    var onBack: (() -> Void)? = nil
    /// 宝玉在用: replaces a row's line when someone else already reads with it.
    var usedByLabel: ((String) -> String?)? = nil
    /// A character's first row: 跟旁白, reading with whatever the narrator reads.
    var follow: Follow? = nil
    /// Optional pinned preset rows at the top of the list (e.g. 「跟随朗读设置」/「系统自带语音」).
    var quickOptions: [VoicePickerQuickOption] = []
    /// Whether the「我的」section includes the「克隆一个声音」action.
    var showCloneAction: Bool = true
    /// Optional explicit sample description in the footer (e.g. "试听：acknowledged").
    var footerSampleLabel: String? = nil
    /// Optional inline preview error message (e.g. from lookup word preview).
    var previewError: String? = nil
    /// Newly downloaded offline voice to highlight with `刚下好`.
    var readyVoiceID: String? = nil
    /// Optional footer action when opened from the in-reading ready prompt (e.g. 暂不更换，继续用「…」).
    var keepCurrentLabel: String? = nil

    struct Follow {
        var title: String = String(localized: "跟随旁白")
        let narrator: (any Voice)?
        let detail: String
        let selected: Bool
        let pick: () -> Void
    }

    enum Section: Hashable, Identifiable {
        case mili
        case pokka
        case neutts
        case kokoro
        case offlinePrompt
        case mine
        case cloud(CloudVoice.Provider)
        case system

        var id: String {
            switch self {
            case .mili: "mili"
            case .pokka: "pokka"
            case .neutts: "neutts"
            case .kokoro: "kokoro"
            case .offlinePrompt: "offline"
            case .mine: "mine"
            case .cloud(let p): "cloud.\(p.rawValue)"
            case .system: "system"
            }
        }

        var isCloud: Bool {
            if case .cloud = self { return true }
            return false
        }
    }

    private enum Sex: CaseIterable { case all, female, male }

    @State private var query = ""
    @State private var sex: Sex = .all
    @State private var showAllLanguages = false
    /// `nil` means 全部 (show every category with headers); non-nil filters the list to that category.
    @State private var selectedSection: Section? = nil
    @State private var hovered: String?
    @State private var hoverBack = false
    @State private var hoverClose = false
    @State private var hoverPreview: Task<Void, Never>?
    @State private var refreshTick = 0
    @State private var cachedCatalog: Voices.Catalog?
    @State private var revealed = false
    @FocusState private var searchFocused: Bool
    private let tint = YYTint.standard

    /// One row of the list, whatever kind of voice it is.
    fileprivate struct Row: Identifiable {
        let id: String
        let name: String
        let badge: String?
        let narrator: Bool
        let detail: String
        let female: Bool?
        let searchText: String
        let voice: (any Voice)?
        let clone: ClonedEntry?
    }

    private var catalogKey: String { "\(language)|\(bookID ?? "")|\(showAllLanguages)|\(refreshTick)" }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let catalog = cachedCatalog ?? Voices.Catalog(recommended: nil, clones: [], bookCards: [], cloud: [], system: [])
        let allGroups = unfilteredRows(catalog)
        let allSections = availableSections(catalog, allGroups)
        let filteredGroups = filterRows(allGroups)
        let totalCount = allSections.reduce(0) { $0 + (filteredGroups[$1]?.count ?? 0) }
        // While typing a search query, search across all categories automatically.
        let activeSection: Section? = trimmedQuery.isEmpty ? selectedSection : nil
        let visibleSections: [Section] = allSections.filter { sec in
            if let activeSection, sec != activeSection { return false }
            if sec == .offlinePrompt {
                return trimmedQuery.isEmpty && sex == .all
            }
            if sec == .mine && showCloneAction && trimmedQuery.isEmpty && sex == .all {
                return true
            }
            return !(filteredGroups[sec] ?? []).isEmpty
        }
        let matchingQuick = filteredQuickOptions(activeSection: activeSection)

        VStack(spacing: 0) {
            if title != nil || onBack != nil { titleBar(title ?? String(localized: "声音")) }
            topBar
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            HStack(spacing: 0) {
                rail(catalog: catalog, allSections: allSections, groups: filteredGroups, totalCount: totalCount)
                Rectangle().fill(YYColor.line).frame(width: 0.5)
                list(
                    catalog: catalog,
                    visibleSections: visibleSections,
                    groups: filteredGroups,
                    quickItems: matchingQuick,
                    activeSection: activeSection
                )
            }
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YYColor.card)
        .background {
            Button("", action: onBack ?? onClose).keyboardShortcut(.cancelAction).opacity(0)
        }
        .onAppear {
            if cachedCatalog == nil {
                cachedCatalog = Voices.catalog(for: language, bookID: bookID, allLanguages: showAllLanguages)
            }
            searchFocused = true
        }
        .onChange(of: catalogKey) {
            cachedCatalog = Voices.catalog(for: language, bookID: bookID, allLanguages: showAllLanguages)
            if let sel = selectedSection,
               let cat = cachedCatalog,
               !availableSections(cat, unfilteredRows(cat)).contains(sel) {
                selectedSection = nil
            }
        }
        .onDisappear { hoverPreview?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: ClonedVoices.changed)) { _ in refreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: PokkaModel.ready)) { _ in refreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: MiliModel.ready)) { _ in refreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: NeuTtsModel.ready)) { _ in refreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: KokoroModel.ready)) { _ in refreshTick &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: LiveVoiceModel.ready)) { _ in refreshTick &+= 1 }
    }

    // MARK: 上：标题栏 + 搜索 · 全部语言 · 男女声

    private func titleBar(_ title: String) -> some View {
        HStack(spacing: 6) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.yy(size: 11.5, weight: .semibold))
                        .foregroundStyle(hoverBack ? YYColor.t1 : YYColor.t2)
                        .frame(width: 24, height: 24)
                        .background(hoverBack ? YYColor.inset : .clear, in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hoverBack = $0 }
                .animation(YYMotion.quick, value: hoverBack)
                .help(Text("返回"))
                .accessibilityLabel(Text("返回"))
            }
            Text(title)
                .font(.yy(size: 13, weight: .semibold))
                .foregroundStyle(YYColor.t1)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.yy(size: 9.5, weight: .bold))
                    .foregroundStyle(hoverClose ? YYColor.t1 : YYColor.t2)
                    .frame(width: 22, height: 22)
                    .background(hoverClose ? YYColor.line : YYColor.inset, in: .circle)
                    .contentShape(Circle().inset(by: -4))
            }
            .buttonStyle(.plain)
            .onHover { hoverClose = $0 }
            .animation(YYMotion.quick, value: hoverClose)
            .help(Text("关闭"))
            .accessibilityLabel(Text("关闭"))
        }
        .padding(.leading, onBack == nil ? 14 : 10)
        .padding(.trailing, 12)
        .frame(height: 38)
        .overlay(alignment: .bottom) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
    }

    private var topBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.yy(size: 11.5))
                .foregroundStyle(YYColor.t3)
            TextField(String(localized: "搜索音色、来源或特征…"), text: $query)
                .textFieldStyle(.plain)
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.t1)
                .focused($searchFocused)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                }
                .buttonStyle(.plain)
                .help(Text("清除搜索"))
            }
            Button {
                withAnimation(YYMotion.quick) { showAllLanguages.toggle() }
            } label: {
                Text("全部语言")
                    .font(.yy(size: 11, weight: showAllLanguages ? .semibold : .regular))
                    .foregroundStyle(showAllLanguages ? tint.accent : YYColor.t2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(showAllLanguages ? tint.accentSoft : YYColor.inset, in: Capsule())
                    .overlay(Capsule().strokeBorder(showAllLanguages ? tint.accent.opacity(0.35) : .clear, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            HStack(spacing: 2) {
                ForEach(Sex.allCases, id: \.self) { s in
                    let on = sex == s
                    Button {
                        withAnimation(YYMotion.quick) { sex = s }
                    } label: {
                        Text(sexLabel(s))
                            .font(.yy(size: 11, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background {
                                if on {
                                    RoundedRectangle(cornerRadius: 4.5)
                                        .fill(YYColor.card)
                                        .overlay(RoundedRectangle(cornerRadius: 4.5).strokeBorder(YYColor.line, lineWidth: 0.5))
                                }
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(YYColor.inset, in: .rect(cornerRadius: 6.5))
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(height: 38)
    }

    private func sexLabel(_ s: Sex) -> String {
        switch s {
        case .all: String(localized: "全部")
        case .female: String(localized: "女声")
        case .male: String(localized: "男声")
        }
    }

    // MARK: 左：细分声音来源导航栏

    private func rail(
        catalog: Voices.Catalog,
        allSections: [Section],
        groups: [Section: [Row]],
        totalCount: Int
    ) -> some View {
        let localSections = allSections.filter { !$0.isCloud }
        let cloudSections = allSections.filter { $0.isCloud }
        return ScrollView {
            VStack(alignment: .leading, spacing: 1.5) {
                railButton(
                    selected: trimmedQuery.isEmpty && selectedSection == nil,
                    label: String(localized: "全部"),
                    countText: "\(totalCount)"
                ) {
                    Image(systemName: "square.grid.2x2")
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .frame(width: 15, height: 15)
                } action: {
                    query = ""
                    selectedSection = nil
                }

                if !localSections.isEmpty {
                    railGroupHeader(String(localized: "本机离线"))
                    ForEach(localSections) { section in
                        railButton(
                            selected: trimmedQuery.isEmpty && selectedSection == section,
                            label: railTitle(section),
                            countText: railCount(section, catalog, groups)
                        ) {
                            railIcon(section)
                        } action: {
                            query = ""
                            selectedSection = section
                        }
                    }
                }

                if !cloudSections.isEmpty {
                    railGroupHeader(String(localized: "云端"))
                    ForEach(cloudSections) { section in
                        railButton(
                            selected: trimmedQuery.isEmpty && selectedSection == section,
                            label: railTitle(section),
                            countText: railCount(section, catalog, groups)
                        ) {
                            railIcon(section)
                        } action: {
                            query = ""
                            selectedSection = section
                        }
                    }
                }
            }
            .padding(6)
        }
        .scrollIndicators(.never)
        .frame(width: 144)
        .background(YYColor.inset.opacity(0.35))
    }

    private func railGroupHeader(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(YYColor.line).frame(height: 0.5)
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
            Text(title)
                .font(.yy(size: 9.5, weight: .semibold))
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 7)
                .padding(.bottom, 2)
        }
    }

    private func railButton<Icon: View>(
        selected: Bool,
        label: String,
        countText: String,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                icon()
                Text(label)
                    .font(.yy(size: 11.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 3)
                Text(countText)
                    .font(.yy(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
            }
            .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
            .padding(.horizontal, 7)
            .frame(height: 27)
            .background(selected ? tint.soft : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func railIcon(_ s: Section) -> some View {
        switch s {
        case .mili:
            ServiceTile(mark: .mili, size: 15)
        case .pokka:
            ServiceTile(mark: .pokka, size: 15)
        case .neutts:
            ServiceTile(mark: .neutts, size: 15)
        case .kokoro:
            ServiceTile(mark: .kokoro, size: 15)
        case .offlinePrompt:
            Image(systemName: "star.fill")
                .font(.yy(size: 10))
                .frame(width: 15, height: 15)
        case .mine:
            Image(systemName: "face.smiling")
                .font(.yy(size: 10.5))
                .frame(width: 15, height: 15)
        case .cloud(let p):
            ServiceTile(mark: .cloud(p), size: 15)
        case .system:
            ServiceTile(mark: .laptop, size: 15)
        }
    }

    private func railCount(_ s: Section, _ catalog: Voices.Catalog, _ groups: [Section: [Row]]) -> String {
        if s == .offlinePrompt, case .needsDownload = catalog.recommended { return String(localized: "下载") }
        if s == .offlinePrompt, case .unsupported = catalog.recommended { return "–" }
        return "\(groups[s]?.count ?? 0)"
    }

    // MARK: 右：分组列表

    private func list(
        catalog: Voices.Catalog,
        visibleSections: [Section],
        groups: [Section: [Row]],
        quickItems: [VoicePickerQuickOption],
        activeSection: Section?
    ) -> some View {
        let showFollow = follow != nil && activeSection == nil && trimmedQuery.isEmpty && sex == .all
        let isEmpty = visibleSections.isEmpty && quickItems.isEmpty && !showFollow
        return VStack(spacing: 0) {
            if let previewError, !previewError.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.yy(size: 11))
                    Text(previewError)
                        .font(.yy(size: 11))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(YYColor.danger)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(YYColor.danger.opacity(0.08))
                Rectangle().fill(YYColor.line).frame(height: 0.5)
            }

            if isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.yy(size: 17, weight: .medium))
                        .foregroundStyle(YYColor.t3)
                    Text("未找到匹配的音色")
                        .font(.yy(size: 12, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                    Button {
                        query = ""
                        selectedSection = nil
                        sex = .all
                    } label: {
                        Text("清空筛选")
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(tint.accent)
                            .padding(.horizontal, 12)
                            .frame(height: 24)
                            .background(tint.accentSoft, in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            if showFollow, let follow {
                                followRow(follow)
                            }
                            if !quickItems.isEmpty {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(String(localized: "发音方式")).font(.yy(size: 10.5, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(YYColor.t3)
                                .padding(.horizontal, 8)
                                .padding(.top, 6)
                                .padding(.bottom, 3)
                                ForEach(quickItems) { opt in
                                    quickOptionRow(opt).id("quick-\(opt.id)")
                                }
                            }
                            ForEach(visibleSections) { section in
                                header(section, catalog: catalog, count: groups[section]?.count ?? 0).id(section)
                                sectionBody(section, catalog, groups[section] ?? [])
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                        .padding(.bottom, 12)
                    }
                    .scrollIndicators(.automatic)
                    // Scroll the currently active voice into view once on open.
                    .task(id: selectedID) {
                        guard !revealed, let id = selectedID,
                              visibleSections.contains(where: { groups[$0]?.contains { $0.id == id } == true }) else { return }
                        revealed = true
                        if let firstSec = visibleSections.first,
                           groups[firstSec]?.prefix(4).contains(where: { $0.id == id }) == true { return }
                        try? await Task.sleep(for: .milliseconds(30))
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ s: Section, catalog: Voices.Catalog, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(sectionTitle(s)).font(.yy(size: 10.5, weight: .semibold))
            if s != .offlinePrompt {
                Text("\(count)")
                    .font(.yy(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3.opacity(0.8))
            }
            Spacer()
            if let note = headerNote(s, catalog: catalog) {
                Text(note).font(.yy(size: 10))
            }
        }
        .foregroundStyle(YYColor.t3)
        .padding(.horizontal, 8)
        .padding(.top, 9)
        .padding(.bottom, 3)
    }

    private func headerNote(_ s: Section, catalog: Voices.Catalog) -> String? {
        switch s {
        case .mili: String(localized: "中英双语超轻量离线")
        case .pokka: String(localized: "跨端多语种离线")
        case .neutts: String(localized: "轻量离线旁白")
        case .kokoro: String(localized: "跨端离线好声音")
        case .offlinePrompt:
            if case .needsDownload = catalog.recommended {
                String(localized: "Kokoro 轻量离线 · \(KokoroModel.totalMegabytes) MB")
            } else {
                String(localized: "跨端离线好声音")
            }
        case .mine: String(localized: "克隆与本书角色")
        case .cloud(let p): p.badge ?? String(localized: "云端（已读内容本地缓存）")
        case .system: String(localized: "本机离线 · 免下载")
        }
    }

    @ViewBuilder
    private func sectionBody(_ s: Section, _ catalog: Voices.Catalog, _ rows: [Row]) -> some View {
        switch (s, catalog.recommended) {
        case (.offlinePrompt, .needsDownload?):
            KokoroPrepBanner(language: language, alwaysShowIdle: true, pill: true)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
        case (.offlinePrompt, .unsupported?):
            Text("当前设备内存不足，暂不支持离线语音，可使用百度在线语音（免密钥）")
                .font(.yy(size: 11))
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
        default:
            ForEach(rows) { row in
                voiceRow(row).id(row.id)
            }
            if s == .mine && showCloneAction { cloneAction }
        }
    }

    private func voiceRow(_ row: Row) -> some View {
        let selected = selectedID == row.id
        let isHovered = hovered == row.id
        let preview = PreviewState.shared
        let loading = preview.voiceID == row.id && preview.started == nil
        let playing = preview.voiceID == row.id && preview.started != nil
        let active = loading || playing
        return HStack(spacing: 9) {
            Button {
                hoverPreview?.cancel()
                if active {
                    Voices.stopPreview()
                } else if let voice = row.voice {
                    onPreview(voice)
                }
            } label: {
                ZStack {
                    if loading {
                        ProgressView().controlSize(.mini).tint(tint.accent)
                    } else if playing {
                        SpeakingBars(color: tint.accent, paused: false).scaleEffect(0.65)
                    } else if isHovered && row.voice != nil {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(selected ? tint.accent : YYColor.t1)
                    } else {
                        Text(String(row.name.prefix(1)))
                            .font(.yy(size: 11.5, weight: .semibold))
                            .foregroundStyle(selected ? tint.accent : YYColor.t2)
                    }
                }
                .frame(width: 26, height: 26)
                .background((selected || active) ? tint.accent.opacity(0.16) : YYColor.inset, in: .circle)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help(Text(active ? "停止" : "试听"))
            .accessibilityLabel(Text(active ? "停止" : "试听"))

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(row.name)
                        .font(.yy(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    if let badge = row.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.yy(size: 9.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .padding(.horizontal, 4.5)
                            .frame(height: 15)
                            .background(YYColor.inset, in: .rect(cornerRadius: 4))
                    }
                }
                if !row.detail.isEmpty {
                    Text(row.detail)
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t2.opacity(0.85))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if selected {
                Image(systemName: "checkmark")
                    .font(.yy(size: 11.5, weight: .bold))
                    .foregroundStyle(tint.accent)
            }
            if let clone = row.clone {
                Button {
                    onOpenCloneDetail(clone.id)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                        .frame(width: 22, height: 22)
                        .background(isHovered ? YYColor.inset : .clear, in: .rect(cornerRadius: 5))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(Text("打开卡详情"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(
            selected ? tint.soft : (isHovered ? YYColor.t1.opacity(0.04) : .clear),
            in: .rect(cornerRadius: 7)
        )
        .contentShape(.rect)
        .onTapGesture { choose(row) }
        .onHover { inside in hover(row, inside) }
        .animation(YYMotion.quick, value: isHovered)
        .animation(YYMotion.quick, value: selected)
    }

    private func quickOptionRow(_ opt: VoicePickerQuickOption) -> some View {
        let hoverID = "+quick-\(opt.id)"
        let isHovered = hovered == hoverID
        return HStack(spacing: 9) {
            Button {
                hoverPreview?.cancel()
                opt.onPreview?()
            } label: {
                ZStack {
                    if isHovered && opt.onPreview != nil {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(opt.selected ? tint.accent : YYColor.t1)
                    } else {
                        Text(opt.avatarText)
                            .font(.yy(size: 11.5, weight: .semibold))
                            .foregroundStyle(opt.selected ? tint.accent : YYColor.t2)
                    }
                }
                .frame(width: 26, height: 26)
                .background(opt.selected ? tint.accent.opacity(0.16) : YYColor.inset, in: .circle)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help(Text("试听"))

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(opt.title)
                        .font(.yy(size: 12.5, weight: opt.selected ? .semibold : .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    if let badge = opt.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.yy(size: 9.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .padding(.horizontal, 4.5)
                            .frame(height: 15)
                            .background(YYColor.inset, in: .rect(cornerRadius: 4))
                    }
                }
                if !opt.detail.isEmpty {
                    Text(opt.detail)
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t2.opacity(0.85))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if opt.selected {
                Image(systemName: "checkmark")
                    .font(.yy(size: 11.5, weight: .bold))
                    .foregroundStyle(tint.accent)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(
            opt.selected ? tint.soft : (isHovered ? YYColor.t1.opacity(0.04) : .clear),
            in: .rect(cornerRadius: 7)
        )
        .contentShape(.rect)
        .onTapGesture {
            hoverPreview?.cancel()
            opt.onPick()
        }
        .onHover { inside in
            if inside {
                hovered = hoverID
                hoverPreview?.cancel()
                guard let previewAction = opt.onPreview else { return }
                hoverPreview = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled, hovered == hoverID else { return }
                    previewAction()
                }
            } else if hovered == hoverID {
                hovered = nil
                hoverPreview?.cancel()
                Voices.stopPreview()
            }
        }
        .animation(YYMotion.quick, value: isHovered)
        .animation(YYMotion.quick, value: opt.selected)
    }

    /// 跟旁白 · 现在旁白是沉舟，旁白换了宝玉也跟着换.
    private func followRow(_ f: Follow) -> some View {
        let isHovered = hovered == "+follow"
        return HStack(spacing: 9) {
            Text(String((f.narrator?.name ?? String(localized: "旁")).prefix(1)))
                .font(.yy(size: 11.5, weight: .semibold))
                .foregroundStyle(f.selected ? tint.accent : YYColor.t2)
                .frame(width: 26, height: 26)
                .background(f.selected ? tint.accent.opacity(0.16) : YYColor.inset, in: .circle)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(f.title)
                    .font(.yy(size: 12.5, weight: f.selected ? .semibold : .medium))
                    .foregroundStyle(YYColor.t1)
                Text(f.detail)
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t2.opacity(0.85))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if f.selected {
                Image(systemName: "checkmark")
                    .font(.yy(size: 11.5, weight: .bold))
                    .foregroundStyle(tint.accent)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(f.selected ? tint.soft : (isHovered ? YYColor.t1.opacity(0.04) : .clear), in: .rect(cornerRadius: 7))
        .contentShape(.rect)
        .onTapGesture { hoverPreview?.cancel(); f.pick() }
        .onHover { inside in
            if inside {
                hovered = "+follow"
                hoverPreview?.cancel()
                guard let v = f.narrator else { return }
                hoverPreview = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled, hovered == "+follow" else { return }
                    onPreview(v)
                }
            } else if hovered == "+follow" {
                hovered = nil
                hoverPreview?.cancel()
                Voices.stopPreview()
            }
        }
        .padding(.bottom, 4)
    }

    private var cloneAction: some View {
        HStack(spacing: 9) {
            Image(systemName: "plus")
                .font(.yy(size: 11.5, weight: .semibold))
                .foregroundStyle(tint.accent)
                .frame(width: 26, height: 26)
                .background(tint.accentSoft, in: .circle)
            VStack(alignment: .leading, spacing: 1.5) {
                Text("克隆一个声音")
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(tint.accent)
                Text("录 10 秒参考音频 · 供云端克隆朗读")
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t2.opacity(0.85))
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(hovered == "+clone" ? YYColor.t1.opacity(0.04) : .clear, in: .rect(cornerRadius: 7))
        .contentShape(.rect)
        .onTapGesture { onOpenClone(nil, "") }
        .onHover { hovered = $0 ? "+clone" : (hovered == "+clone" ? nil : hovered) }
    }

    // MARK: 下：怎么试听

    private var footer: some View {
        let failed = PreviewState.shared.failedID.flatMap { id in rowName(id) }
        return HStack {
            if let failed {
                Text("\(failed) 试听失败，请切换其他声音重试")
                    .foregroundStyle(YYColor.danger)
                    .lineLimit(1)
            } else if let footerSampleLabel {
                Text(footerSampleLabel).lineLimit(1)
            } else {
                Text(sampleSource.map { String(localized: "试听：《\($0)》停着的那一句") } ?? String(localized: "试听：一句样张"))
                    .lineLimit(1)
            }
            Spacer()
            if let keepCurrentLabel {
                Button(action: onClose) {
                    Text(keepCurrentLabel)
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(YYColor.inset, in: .capsule)
                }
                .buttonStyle(.plain)
            } else {
                Text("悬停试听 · 点击切换")
            }
        }
        .font(.yy(size: 11))
        .foregroundStyle(YYColor.t2)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(YYColor.inset.opacity(0.35))
    }

    private func rowName(_ id: String) -> String? {
        Voices.find(id, bookID: bookID)?.name ?? ClonedVoices.entries().first { $0.id == id }?.name
    }

    // MARK: 指着试听 · 点一下换

    private func hover(_ row: Row, _ inside: Bool) {
        if inside {
            hovered = row.id
            hoverPreview?.cancel()
            guard let voice = row.voice else { return }
            hoverPreview = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, hovered == row.id else { return }
                onPreview(voice)
            }
        } else if hovered == row.id {
            hovered = nil
            hoverPreview?.cancel()
            Voices.stopPreview()
        }
    }

    private func choose(_ row: Row) {
        hoverPreview?.cancel()
        if let clone = row.clone {
            guard let voice = row.voice else { return onOpenCloneDetail(clone.id) }
            return onSelect(voice)
        }
        if let voice = row.voice { onSelect(voice) }
    }

    // MARK: 数据与细分分类

    private func availableSections(_ catalog: Voices.Catalog, _ groups: [Section: [Row]]) -> [Section] {
        var out: [Section] = []
        if !(groups[.mili] ?? []).isEmpty { out.append(.mili) }
        if !(groups[.pokka] ?? []).isEmpty { out.append(.pokka) }
        if !(groups[.neutts] ?? []).isEmpty { out.append(.neutts) }
        if !(groups[.kokoro] ?? []).isEmpty { out.append(.kokoro) }
        if out.isEmpty, let rec = catalog.recommended {
            switch rec {
            case .needsDownload, .unsupported: out.append(.offlinePrompt)
            case .ready: break
            }
        }
        if showCloneAction || !(groups[.mine] ?? []).isEmpty {
            out.append(.mine)
        }
        if !(groups[.system] ?? []).isEmpty {
            out.append(.system)
        }
        for provider in CloudVoice.Provider.allCases {
            let sec = Section.cloud(provider)
            if !(groups[sec] ?? []).isEmpty {
                out.append(sec)
            }
        }
        return out
    }

    private func railTitle(_ s: Section) -> String {
        switch s {
        case .mili: String(localized: "米粒离线")
        case .pokka: String(localized: "Pokka 离线")
        case .neutts: String(localized: "NeuTTS 离线")
        case .kokoro: String(localized: "Kokoro 离线")
        case .offlinePrompt: String(localized: "本机离线")
        case .mine: String(localized: "我的")
        case .cloud(let p): p.tabTitle
        case .system: String(localized: "系统自带")
        }
    }

    private func sectionTitle(_ s: Section) -> String {
        switch s {
        case .mili: String(localized: "米粒离线")
        case .pokka: String(localized: "Pokka 离线")
        case .neutts: String(localized: "NeuTTS 离线")
        case .kokoro: String(localized: "Kokoro 离线")
        case .offlinePrompt: String(localized: "本机离线")
        case .mine: String(localized: "我的")
        case .cloud(let p): p.title
        case .system: String(localized: "系统自带")
        }
    }

    private func filteredQuickOptions(activeSection: Section?) -> [VoicePickerQuickOption] {
        guard !quickOptions.isEmpty, activeSection == nil, sex == .all else { return [] }
        return quickOptions.filter { opt in
            ForeignVoiceCatalog.matchesQuickOption(
                title: opt.title,
                detail: opt.detail,
                keywords: opt.keywords,
                query: query
            )
        }
    }

    private func unfilteredRows(_ catalog: Voices.Catalog) -> [Section: [Row]] {
        var out: [Section: [Row]] = [:]
        if case let .ready(voices) = catalog.recommended {
            let defaultID = KokoroModel.defaultNarrator(for: language)?.id
            var miliRows: [Row] = []
            var pokkaRows: [Row] = []
            var neuttsRows: [Row] = []
            var kokoroRows: [Row] = []
            for v in voices {
                let isReady = v.id == readyVoiceID
                let isDefault = v.id == defaultID
                if let m = v as? MiliVoice {
                    let badge = isReady ? String(localized: "已就绪") : (m.spec.narrator ? String(localized: "旁白") : nil)
                    let hay = [m.id, m.name, m.summaryLine, badge ?? "", "mili 米粒 mili-tts 双语 离线 offline", ForeignVoiceCatalog.genderKeywords(for: m.spec.gender)]
                        .joined(separator: " ").lowercased()
                    miliRows.append(Row(
                        id: m.id,
                        name: m.name,
                        badge: badge,
                        narrator: isReady || m.spec.narrator,
                        detail: m.summaryLine,
                        female: Self.female(m.spec.gender),
                        searchText: hay,
                        voice: m,
                        clone: nil
                    ))
                } else if let p = v as? PokkaVoice {
                    let badge = isReady ? String(localized: "已就绪") : (p.spec.variety.isEmpty ? nil : p.spec.variety)
                    let gender = Self.female(p.spec.gender)
                    let extra = p.spec.variety.isEmpty ? "" : ForeignVoiceCatalog.accentKeywords(for: p.spec.variety)
                    let hay = [p.id, p.name, p.summaryLine, badge ?? "", "pokka 离线 offline", ForeignVoiceCatalog.genderKeywords(for: p.spec.gender), extra]
                        .joined(separator: " ").lowercased()
                    pokkaRows.append(Row(
                        id: p.id,
                        name: p.name,
                        badge: badge,
                        narrator: isReady || p.spec.narrator,
                        detail: p.summaryLine,
                        female: gender,
                        searchText: hay,
                        voice: p,
                        clone: nil
                    ))
                } else if let n = v as? NeuTtsVoice {
                    let badge = isReady ? String(localized: "已就绪") : (n.spec.narrator ? String(localized: "旁白") : nil)
                    let hay = [n.id, n.name, n.summaryLine, badge ?? "", "neutts 离线 offline", ForeignVoiceCatalog.genderKeywords(for: n.spec.gender)]
                        .joined(separator: " ").lowercased()
                    neuttsRows.append(Row(
                        id: n.id,
                        name: n.name,
                        badge: badge,
                        narrator: isReady || n.spec.narrator,
                        detail: n.summaryLine,
                        female: Self.female(n.spec.gender),
                        searchText: hay,
                        voice: n,
                        clone: nil
                    ))
                } else if let k = v as? KokoroVoice {
                    let badge = isReady ? String(localized: "已就绪") : (isDefault ? String(localized: "默认旁白") : (k.speaker.narrator ? String(localized: "旁白") : nil))
                    let hay = [k.id, k.name, k.summaryLine, badge ?? "", "kokoro 离线 offline", ForeignVoiceCatalog.genderKeywords(for: k.speaker.gender)]
                        .joined(separator: " ").lowercased()
                    kokoroRows.append(Row(
                        id: k.id,
                        name: k.name,
                        badge: badge,
                        narrator: isReady || isDefault,
                        detail: k.summaryLine,
                        female: Self.female(k.speaker.gender),
                        searchText: hay,
                        voice: k,
                        clone: nil
                    ))
                } else if let c = v as? CardVoice {
                    let badge = isReady ? String(localized: "已就绪") : (isDefault ? String(localized: "默认旁白") : (c.card.narrator ? String(localized: "角色旁白") : nil))
                    let hay = [c.id, c.name, c.summaryLine, badge ?? "", ForeignVoiceCatalog.genderKeywords(for: c.card.gender)]
                        .joined(separator: " ").lowercased()
                    kokoroRows.append(Row(
                        id: c.id,
                        name: c.name,
                        badge: badge,
                        narrator: isReady || isDefault,
                        detail: c.summaryLine,
                        female: Self.female(c.card.gender),
                        searchText: hay,
                        voice: c,
                        clone: nil
                    ))
                }
            }
            if !miliRows.isEmpty { out[.mili] = miliRows }
            if !pokkaRows.isEmpty { out[.pokka] = pokkaRows }
            if !neuttsRows.isEmpty { out[.neutts] = neuttsRows }
            if !kokoroRows.isEmpty { out[.kokoro] = kokoroRows }
        }

        var mine: [Row] = catalog.clones.map { e in
            let resolved = e.isPlayable ? ClonedVoices.resolveVoice(e.id, bookID: bookID) : nil
            let hay = [e.id, e.name, e.subtitle, "克隆 clone 我的", ForeignVoiceCatalog.genderKeywords(for: e.card.gender)]
                .joined(separator: " ").lowercased()
            return Row(id: e.id, name: e.name, badge: String(localized: "克隆"), narrator: false,
                       detail: e.subtitle, female: Self.female(e.card.gender), searchText: hay, voice: resolved, clone: e)
        }
        mine += catalog.bookCards.filter { showAllLanguages || $0.speaks(language) }.map { v in
            let detail = VoiceCatalogSections.roleLine(v, bookTitle: sampleSource)
            let hay = [v.id, v.name, detail, "本书角色 我的", ForeignVoiceCatalog.genderKeywords(for: v.card.gender)]
                .joined(separator: " ").lowercased()
            return Row(id: v.id, name: v.name, badge: String(localized: "本书角色"), narrator: false,
                       detail: detail, female: Self.female(v.card.gender), searchText: hay, voice: v, clone: nil)
        }
        out[.mine] = mine

        for v in catalog.cloud {
            let isFemale: Bool? = switch v.gender?.lowercased() {
            case "female": true
            case "male": false
            default: nil
            }
            let genderEnum: CharacterGender = isFemale == true ? .f : (isFemale == false ? .m : .unknown)
            let lang = v.language ?? ""
            let badge: String? = lang.isEmpty ? nil : lang
            let detail = lang.isEmpty
                ? String(localized: "云端（已读内容本地缓存）")
                : (Locale.current.localizedString(forIdentifier: lang) ?? lang)
            let hay = [
                v.id, v.name, detail, badge ?? "",
                v.provider.title, v.provider.tabTitle, v.provider.aliases,
                "云端 cloud",
                ForeignVoiceCatalog.genderKeywords(for: genderEnum),
                lang.isEmpty ? "" : ForeignVoiceCatalog.accentKeywords(for: lang),
            ].joined(separator: " ").lowercased()
            let sec = Section.cloud(v.provider)
            out[sec, default: []].append(Row(
                id: v.id,
                name: v.name,
                badge: badge,
                narrator: false,
                detail: detail,
                female: isFemale,
                searchText: hay,
                voice: v,
                clone: nil
            ))
        }

        out[.system] = catalog.system.map { v in
            let isFemale: Bool? = v.gender == .female ? true : (v.gender == .male ? false : nil)
            let genderEnum: CharacterGender = isFemale == true ? .f : (isFemale == false ? .m : .unknown)
            let localizedLang = Locale.current.localizedString(forIdentifier: v.language) ?? v.language
            let badge = v.qualityName ?? v.language
            let hay = [
                v.id, v.name, localizedLang, v.language, badge,
                "system apple 系统自带 系统语音 本机",
                ForeignVoiceCatalog.genderKeywords(for: genderEnum),
                ForeignVoiceCatalog.accentKeywords(for: v.language),
            ].joined(separator: " ").lowercased()
            return Row(
                id: v.id,
                name: v.name,
                badge: badge,
                narrator: false,
                detail: localizedLang,
                female: isFemale,
                searchText: hay,
                voice: v,
                clone: nil
            )
        }

        if let usedByLabel {
            out = out.mapValues { rows in
                rows.map { r in
                    guard let used = usedByLabel(r.id) else { return r }
                    return Row(
                        id: r.id,
                        name: r.name,
                        badge: r.badge,
                        narrator: r.narrator,
                        detail: used + " · " + r.detail,
                        female: r.female,
                        searchText: r.searchText + " " + used.lowercased(),
                        voice: r.voice,
                        clone: r.clone
                    )
                }
            }
        }
        return out
    }

    private func filterRows(_ groups: [Section: [Row]]) -> [Section: [Row]] {
        let tokens = ForeignVoiceCatalog.queryTokens(from: query)
        return groups.mapValues { rows in
            rows.filter { row in
                let sexOK: Bool = switch sex {
                case .all: true
                case .female: row.female == true
                case .male: row.female == false
                }
                guard sexOK else { return false }
                guard !tokens.isEmpty else { return true }
                return tokens.allSatisfy { row.searchText.contains($0) }
            }
        }
    }

    private static func female(_ g: CharacterGender) -> Bool? {
        switch g {
        case .f: true
        case .m: false
        case .unknown: nil
        }
    }
}
#endif
