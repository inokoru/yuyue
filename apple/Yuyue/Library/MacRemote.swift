#if os(macOS)
import AppKit
import SwiftUI
import YuyueCore

// MARK: - Split Import Pill & Inline Floating Menu (Shelf Header)

/// Shelf header's split import pill: clicking the left half opens Finder immediately (`⌘O`);
/// clicking the chevron toggles the arrowless inline floating menu for local files and remote libraries.
struct MacImportSplitPill: View {
    let library: Library
    let isMenuOpen: Bool
    let triggerBox: YYViewBox
    let onImportLocal: () -> Void
    let onToggleMenu: () -> Void

    @State private var hoverLeft = false
    @State private var hoverRight = false
    @Environment(\.colorScheme) private var scheme

    private var anyHover: Bool { hoverLeft || hoverRight || isMenuOpen }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onImportLocal) {
                HStack(spacing: 5) {
                    if library.importing > 0 {
                        ProgressView().controlSize(.mini)
                        Text("正在导入")
                    } else {
                        Image(systemName: "plus")
                            .font(.yy(size: 11, weight: .semibold))
                        Text("导入")
                    }
                }
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.t1)
                .padding(.leading, 12)
                .padding(.trailing, 9)
                .frame(height: 28)
                .background(hoverLeft ? YYColor.t1.opacity(scheme == .dark ? 0.06 : 0.035) : .clear)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hoverLeft = $0 }
            .help("从本地文件导入（⌘O）；也可以直接拖进窗口")

            Rectangle()
                .fill(YYColor.pillLine)
                .frame(width: 0.5, height: 14)

            Button(action: onToggleMenu) {
                Image(systemName: "chevron.down")
                    .font(.yy(size: 8.5, weight: .semibold))
                    .foregroundStyle(hoverRight || isMenuOpen ? YYColor.t1 : YYColor.t2)
                    .frame(width: 26, height: 28)
                    .background(hoverRight || isMenuOpen ? YYColor.t1.opacity(scheme == .dark ? 0.06 : 0.035) : .clear)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hoverRight = $0 }
            .help("远程书库与更多导入方式")
            .accessibilityLabel("更多导入方式")
        }
        .clipShape(.capsule)
        .background { YYCapsuleLift(lift: .secondary(scheme: scheme, onPaper: false, hover: anyHover)) }
        .background(YYViewAnchor(box: triggerBox))
        .animation(YYMotion.quick, value: hoverLeft)
        .animation(YYMotion.quick, value: hoverRight)
        .animation(YYMotion.quick, value: isMenuOpen)
    }
}

/// Inline floating menu anchored under the shelf's split import pill: local import, quick jump to
/// saved remote libraries, and adding a new OPDS / WebDAV source — matching 书伴's inline card style.
struct MacImportPopover: View {
    let library: Library
    let tint: YYTint
    var width: CGFloat = 304
    let onImportLocal: () -> Void
    var onLinkLocal: () -> Void = {}
    let onOpenSource: (RemoteSource) -> Void
    let onAddSource: () -> Void

    @State private var hoveredID: String?
    @Environment(\.colorScheme) private var scheme
    @AppStorage(EInk.key) private var eink = false

    private var rowHover: Color {
        eink ? YYColor.inset : YYColor.t1.opacity(scheme == .dark ? 0.075 : 0.05)
    }

    var body: some View {
        YYInlineMenuCard(width: width) {
            row(
                id: "local",
                symbol: "folder",
                accent: false,
                title: String(localized: "从文件导入…"),
                detail: String(localized: "EPUB、PDF、TXT、MD、MOBI、AZW3、ZIP"),
                trailing: "⌘O",
                chevron: false,
                action: onImportLocal
            )
            row(
                id: "link-local",
                symbol: "link",
                accent: false,
                title: String(localized: "关联原文件…"),
                detail: String(localized: "不复制到书库，支持单本、文件夹与 ZIP"),
                trailing: "⌥⌘O",
                chevron: false,
                action: onLinkLocal
            )

            Rectangle()
                .fill(YYColor.line)
                .frame(height: 0.5)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)

            Text("远程书库")
                .font(.yy(size: 10.5, weight: .medium))
                .foregroundStyle(YYColor.t3)
                .padding(.horizontal, 9)
                .padding(.top, 4)
                .padding(.bottom, 3)

            ForEach(library.sources.all) { source in
                row(
                    id: source.id,
                    symbol: source.kind == .opds ? "server.rack" : "externaldrive",
                    accent: true,
                    title: source.name,
                    detail: source.line,
                    trailing: nil,
                    chevron: true
                ) {
                    onOpenSource(source)
                }
            }

            row(
                id: "add-remote",
                symbol: "plus",
                accent: false,
                title: String(localized: "添加远程书库…"),
                detail: library.sources.all.isEmpty ? String(localized: "OPDS、WebDAV：Calibre、坚果云、NAS") : nil,
                trailing: library.sources.all.isEmpty ? "⇧⌘O" : nil,
                chevron: false,
                action: onAddSource
            )
        }
    }

    private func row(
        id: String,
        symbol: String,
        accent: Bool,
        title: String,
        detail: String?,
        trailing: String?,
        chevron: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let hovered = hoveredID == id
        let hasDetail = detail != nil
        return Button(action: action) {
            HStack(alignment: hasDetail ? .top : .center, spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(accent ? (eink ? YYColor.t1 : tint.accent) : (hovered ? YYColor.t1 : YYColor.t2))
                    .frame(width: 16, height: 16, alignment: .center)
                    .padding(.top, hasDetail ? 1.5 : 0)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.yy(size: 12.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let trailing {
                    Text(verbatim: trailing)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3.opacity(0.85))
                        .fixedSize()
                        .padding(.top, hasDetail ? 1.5 : 0)
                }
                if chevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                        .padding(.top, hasDetail ? 3 : 0)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(hovered ? rowHover : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredID = inside ? id : (hoveredID == id ? nil : hoveredID)
        }
        .animation(YYMotion.quick, value: hovered)
    }
}

// MARK: - Main-Canvas Remote Library Browser (Plan A)

/// Full-canvas macOS remote library browser mounted on the shelf's lifted paper sheet.
/// Matches `MacShelfView`'s header geometry, `MacReadingTile`'s warm paper cards, and adds
/// desktop-grade OPDS chips, search, WebDAV breadcrumbs, grid/list toggle, and direct open-on-shelf.
struct MacRemoteCanvasView: View {
    @Environment(\.shelfHeaderInset) private var headerInset
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage("remote.viewMode") private var viewModeRaw = ViewMode.grid.rawValue
    @AppStorage(EInk.key) private var eink = false

    let library: Library
    let source: RemoteSource
    let openBook: (BookSummary) -> Void
    let onEditSource: () -> Void
    let onAddSource: () -> Void
    let onDeleteSource: () -> Void

    enum ViewMode: String, CaseIterable {
        case grid, list
    }

    private struct Level: Identifiable, Hashable {
        let id = UUID()
        let url: URL
        let title: String
    }

    @State private var stack: [Level] = []
    @State private var feed: RemoteFeed?
    @State private var chips: [RemoteEntry] = []
    @State private var chip: RemoteEntry?
    @State private var searchTemplate: String?
    @State private var query = ""
    @State private var searching = false
    @State private var hoveredChipID: String?
    @State private var problem: String?
    @State private var downloadError: String?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var loadGeneration = 0
    @State private var recordings: [String: [ShareFile]] = [:]
    @FocusState private var searchFocused: Bool
    @Namespace private var chipSelection
    @Namespace private var viewModeSelection

    private var tint: YYTint { YYTint.all.first { $0.id == tintID } ?? .byDefault }
    private var viewMode: ViewMode { ViewMode(rawValue: viewModeRaw) ?? .grid }

    init(
        library: Library,
        source: RemoteSource,
        openBook: @escaping (BookSummary) -> Void = { _ in },
        onEditSource: @escaping () -> Void = {},
        onAddSource: @escaping () -> Void = {},
        onDeleteSource: @escaping () -> Void = {},
        initialFeed: RemoteFeed? = nil,
        initialChips: [RemoteEntry] = []
    ) {
        self.library = library
        self.source = source
        self.openBook = openBook
        self.onEditSource = onEditSource
        self.onAddSource = onAddSource
        self.onDeleteSource = onDeleteSource
        _feed = State(initialValue: initialFeed)
        _chips = State(initialValue: initialChips)
        _chip = State(initialValue: initialChips.first)
        _searchTemplate = State(initialValue: initialFeed?.search)
    }

    private var currentTitle: String {
        if searching { return String(localized: "搜索结果") }
        return stack.last?.title ?? source.name
    }

    private var canGoBack: Bool { !stack.isEmpty || searching }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if let downloadError {
                errorBanner(downloadError)
                    .padding(.leading, 22)
                    .padding(.trailing, 28)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if stack.isEmpty, !searching, chips.count > 1 {
                chipBar
            } else if source.kind == .webdav, !stack.isEmpty {
                breadcrumbBar
            }

            mainBody
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(YYColor.bg)
        .yyHideWindowToolbarChrome(removeSidebarToggle: true)
        .animation(YYMotion.standard, value: downloadError != nil)
        .task {
            if feed == nil { await loadRoot() }
        }
    }

    // MARK: - Header (matches MacShelfView.mainHeader height & rhythm)

    private var header: some View {
        HStack(spacing: 10) {
            if canGoBack {
                Button { goBack() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.yy(size: 11, weight: .semibold))
                        Text(searching ? String(localized: "返回") : (stack.dropLast().last?.title ?? source.name))
                            .font(.yy(size: 12.5))
                            .lineLimit(1)
                    }
                    .foregroundStyle(YYColor.t2)
                    .padding(.vertical, 4)
                    .padding(.trailing, 4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("[", modifiers: .command)
                .padding(.leading, headerInset)

                Text(currentTitle)
                    .font(.yy(size: 22, weight: .bold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
            } else {
                Text(source.name)
                    .font(.yy(size: 22, weight: .bold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                    .padding(.leading, headerInset)

                let badgeText = (source.url.host() == source.name) ? (source.kind == .opds ? "OPDS" : "WebDAV") : source.line
                Text(badgeText)
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(YYColor.inset, in: .capsule)
            }

            Spacer(minLength: 12)

            if searchTemplate != nil {
                searchBar
            }

            if let feed, feed.entries.contains(where: \.isBook) {
                viewModePicker
            }

            circleButton(symbol: "arrow.clockwise", label: String(localized: "刷新"), spinning: loading) {
                Task { await reloadCurrent() }
            }
            .disabled(loading)

            sourceMenu
        }
        .frame(height: 60)
        .padding(.top, 4)
        .padding(.bottom, 5)
        .padding(.leading, 22)
        .padding(.trailing, 28)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.yy(size: 11, weight: .medium))
                .foregroundStyle(YYColor.t3)
            ZStack(alignment: .leading) {
                if query.isEmpty {
                    Text("搜书名、作者")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                        .allowsHitTesting(false)
                }
                TextField("", text: $query)
                    .textFieldStyle(.plain)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t1)
                    .focused($searchFocused)
                    .onSubmit { Task { await runSearch() } }
            }
            if !query.isEmpty {
                Button {
                    query = ""
                    if searching {
                        searching = false
                        Task { await reloadCurrent() }
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 204, height: 28)
        .background(
            Capsule().fill(scheme == .dark ? Color.white.opacity(0.06) : YYColor.inset.opacity(0.85))
        )
        .overlay(
            Capsule().strokeBorder(searchFocused ? tint.accent.opacity(0.5) : YYColor.line.opacity(0.7), lineWidth: searchFocused ? 1 : 0.5)
        )
        .animation(YYMotion.quick, value: searchFocused)
    }

    private var viewModePicker: some View {
        HStack(spacing: 2) {
            modeButton(.grid, symbol: "square.grid.2x2", help: String(localized: "卡片视图"))
            modeButton(.list, symbol: "list.bullet", help: String(localized: "列表视图"))
        }
        .padding(2)
        .frame(height: 28)
        .background(YYColor.inset, in: .capsule)
        .animation(YYMotion.layout, value: viewMode)
    }

    private func modeButton(_ mode: ViewMode, symbol: String, help: String) -> some View {
        let on = viewMode == mode
        return Button {
            withAnimation(YYMotion.layout) { viewModeRaw = mode.rawValue }
        } label: {
            Image(systemName: symbol)
                .font(.yy(size: 10.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? YYColor.t1 : YYColor.t3)
                .frame(width: 26, height: 24)
                .background {
                    if on {
                        Capsule()
                            .fill(YYColor.card)
                            .shadow(color: .black.opacity(scheme == .dark || eink ? 0 : 0.06), radius: 1.5, y: 1)
                            .matchedGeometryEffect(id: "viewMode", in: viewModeSelection)
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func circleButton(symbol: String, label: String, spinning: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.yy(size: 11, weight: .semibold))
                .foregroundStyle(YYColor.t1)
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(spinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: spinning)
                .frame(width: 28, height: 28)
                .background {
                    Circle().fill(YYColor.pill)
                        .overlay { Circle().strokeBorder(YYColor.pillLine, lineWidth: 0.5) }
                        .shadow(color: .black.opacity(scheme == .dark || eink ? 0 : 0.04), radius: 2, y: 1)
                }
                .contentShape(.circle)
        }
        .buttonStyle(YYPressStyle(scale: 0.94))
        .help(label)
        .accessibilityLabel(label)
    }

    private var sourceMenu: some View {
        Menu {
            Button("刷新书目", systemImage: "arrow.clockwise") { Task { await reloadCurrent() } }
            Button("修改书库…", systemImage: "pencil", action: onEditSource)
            Button("添加新书库…", systemImage: "plus", action: onAddSource)
            Divider()
            Button("删除书库…", systemImage: "trash", role: .destructive, action: onDeleteSource)
        } label: {
            Image(systemName: "ellipsis")
                .font(.yy(size: 11.5, weight: .semibold))
                .foregroundStyle(YYColor.t1)
                .frame(width: 28, height: 28)
                .background {
                    Circle().fill(YYColor.pill)
                        .overlay { Circle().strokeBorder(YYColor.pillLine, lineWidth: 0.5) }
                        .shadow(color: .black.opacity(scheme == .dark || eink ? 0 : 0.04), radius: 2, y: 1)
                }
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "管理书库“\(source.name)”"))
        .accessibilityLabel(String(localized: "管理书库“\(source.name)”"))
    }

    // MARK: - OPDS Category Chips & WebDAV Breadcrumbs

    private var chipBar: some View {
        HStack(spacing: 12) {
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(chips) { c in
                        let on = chip?.id == c.id
                        let hovered = hoveredChipID == c.id
                        Button {
                            withAnimation(YYMotion.layout) { chip = c }
                            Task { await openChip(c) }
                        } label: {
                            Text(c.title)
                                .font(.yy(size: 11.5, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? YYColor.t1 : (hovered ? YYColor.t1 : YYColor.t2))
                                .padding(.horizontal, 12)
                                .frame(height: 24)
                                .background {
                                    if on {
                                        Capsule()
                                            .fill(YYColor.card)
                                            .shadow(color: .black.opacity(scheme == .dark || eink ? 0 : 0.06), radius: 1.5, y: 1)
                                            .matchedGeometryEffect(id: "opdsChip", in: chipSelection)
                                    }
                                }
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            hoveredChipID = inside ? c.id : (hoveredChipID == c.id ? nil : hoveredChipID)
                        }
                        .animation(YYMotion.quick, value: hovered)
                    }
                }
                .padding(2)
                .frame(height: 28)
                .background(YYColor.inset, in: .capsule)
                .animation(YYMotion.layout, value: chip?.id)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)

            if let count = feed?.entries.count, count > 0 {
                Text(String(localized: "\(count) 项"))
                    .font(.yy(size: 11).monospacedDigit())
                    .foregroundStyle(YYColor.t3)
                    .fixedSize()
            }
        }
        .padding(.leading, 22)
        .padding(.trailing, 28)
        .padding(.top, 2)
        .padding(.bottom, 12)
    }

    private var breadcrumbBar: some View {
        HStack(spacing: 5) {
            Button {
                stack.removeAll()
                Task { await loadRoot() }
            } label: {
                Text(source.name)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t2)
            }
            .buttonStyle(.plain)

            ForEach(Array(stack.enumerated()), id: \.element.id) { idx, level in
                Image(systemName: "chevron.right")
                    .font(.yy(size: 8.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
                if idx == stack.count - 1 {
                    Text(level.title)
                        .font(.yy(size: 11.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                } else {
                    Button {
                        stack = Array(stack.prefix(idx + 1))
                        Task { await load(url: level.url) }
                    } label: {
                        Text(level.title)
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 22)
        .padding(.trailing, 28)
        .padding(.bottom, 10)
    }

    // MARK: - Content Area

    @ViewBuilder private var mainBody: some View {
        if let problem {
            errorState(problem)
        } else if let feed {
            if feed.entries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if searching {
                            HStack(spacing: 8) {
                                Text(String(localized: "“\(query)”找到 \(feed.entries.count) 本"))
                                    .font(.yy(size: 12, weight: .medium))
                                    .foregroundStyle(YYColor.t2)
                                Spacer()
                                Button("返回书库") {
                                    query = ""
                                    searching = false
                                    Task { await reloadCurrent() }
                                }
                                .buttonStyle(.plain)
                                .font(.yy(size: 11.5, weight: .medium))
                                .foregroundStyle(tint.accent)
                            }
                            .padding(.horizontal, 2)
                        }

                        if viewMode == .grid {
                            gridLayout(feed)
                        } else {
                            listLayout(feed)
                        }

                        if loadingMore {
                            HStack {
                                Spacer()
                                ProgressView().controlSize(.small)
                                Spacer()
                            }
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.leading, 22)
                    .padding(.trailing, 28)
                    .padding(.top, 4)
                    .padding(.bottom, 48)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        } else {
            loadingSkeleton
        }
    }

    // MARK: - Grid Layout (Warm Paper Desktop Cards)

    @ViewBuilder private func gridLayout(_ feed: RemoteFeed) -> some View {
        let folders = feed.entries.filter { !$0.isBook && recordings[$0.id] == nil && $0.audiobook == nil }
        let audiobooks = feed.entries.filter { $0.audiobook != nil || recordings[$0.id] != nil }
        let books = feed.entries.filter { $0.isBook && $0.audiobook == nil }

        if !folders.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionCaption(String(localized: "目录"), count: folders.count)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 340), spacing: 12)], spacing: 12) {
                    ForEach(folders) { entry in
                        folderCard(entry)
                            .task(id: entry.id) { await probeIfWebDAVFolder(entry) }
                            .onAppear { triggerPaginationIfNeeded(entry, in: feed) }
                    }
                }
            }
        }

        if !audiobooks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionCaption(String(localized: "有声书"), count: audiobooks.count)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 290, maximum: 440), spacing: 12)], spacing: 12) {
                    ForEach(audiobooks) { entry in
                        if let files = entry.audiobook ?? recordings[entry.id] {
                            audiobookCard(entry, files)
                                .onAppear { triggerPaginationIfNeeded(entry, in: feed) }
                        }
                    }
                }
            }
        }

        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !folders.isEmpty || !audiobooks.isEmpty {
                    sectionCaption(String(localized: "书籍"), count: books.count)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 288, maximum: 440), spacing: 14)], spacing: 14) {
                    ForEach(books) { entry in
                        MacRemoteBookCard(
                            library: library,
                            source: source,
                            entry: entry,
                            tint: tint,
                            eink: eink,
                            onDownload: { startDownload(entry) },
                            onOpenLocal: { if let book = localBook(for: entry) { openBook(book) } }
                        )
                        .onAppear { triggerPaginationIfNeeded(entry, in: feed) }
                    }
                }
            }
        }
    }

    private func sectionCaption(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.yy(size: 12, weight: .semibold))
                .foregroundStyle(YYColor.t2)
            Text("\(count)")
                .font(.yy(size: 11).monospacedDigit())
                .foregroundStyle(YYColor.t3)
        }
        .padding(.horizontal, 2)
    }

    private func folderCard(_ entry: RemoteEntry) -> some View {
        MacHoverCard(eink: eink) {
            Button {
                if case .folder(let url) = entry.kind {
                    enterFolder(url: url, title: entry.title)
                }
            } label: {
                HStack(spacing: 11) {
                    Image(systemName: "folder")
                        .font(.yy(size: 13.5, weight: .medium))
                        .foregroundStyle(tint.accent)
                        .frame(width: 34, height: 34)
                        .background(tint.soft, in: .rect(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                        Text(source.kind == .webdav ? String(localized: "文件夹") : String(localized: "分类目录"))
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 10, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func audiobookCard(_ entry: RemoteEntry, _ files: [ShareFile]) -> some View {
        let stream = ShareStream.shared
        let id = stream.recording(for: files)
        let p = id.map { stream.progress($0, core: library.core) }
        let done = p.map { $0.total > 0 && $0.have == $0.total } ?? false
        let detail: String = if done { String(localized: "已在书架") }
            else if let p { String(localized: "已下 \(p.have) / \(p.total) 集") }
            else { String(localized: "有声书 · \(files.count) 集 · \(Snapshots.size(UInt64(max(0, files.reduce(0) { $0 + $1.size }))))") }

        return MacHoverCard(eink: eink) {
            HStack(spacing: 12) {
                Image(systemName: "headphones")
                    .font(.yy(size: 15, weight: .medium))
                    .foregroundStyle(tint.accent)
                    .frame(width: 40, height: 40)
                    .background(tint.soft, in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(entry.title)
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text(detail)
                        .font(.yy(size: 11).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if done {
                    Label("已在书架", systemImage: "checkmark")
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.ok)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(YYColor.ok.opacity(0.11), in: .capsule)
                } else {
                    let state: ShareRing.State = if let id, let p { stream.paused.contains(id) ? .paused(p.fraction) : .coming(p.fraction) } else { .get }
                    ShareRing(state: state) {
                        handleAudiobookTap(entry: entry, files: files, existingID: id)
                    }
                    .accessibilityLabel(id == nil ? String(localized: "边下边听") : String(localized: "暂停或接着下"))
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
        }
    }

    // MARK: - List Layout

    private func listLayout(_ feed: RemoteFeed) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(feed.entries.enumerated()), id: \.element.id) { idx, entry in
                if idx > 0 {
                    Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 16)
                }
                listRow(entry)
                    .padding(.horizontal, 16)
                    .task(id: entry.id) { await probeIfWebDAVFolder(entry) }
                    .onAppear { triggerPaginationIfNeeded(entry, in: feed) }
            }
        }
        .background(YYColor.card, in: .rect(cornerRadius: YYRadius.block))
        .overlay(
            RoundedRectangle(cornerRadius: YYRadius.block)
                .strokeBorder(scheme == .dark ? Color.white.opacity(0.06) : YYColor.line, lineWidth: 0.5)
        )
        .shadow(
            color: scheme == .dark || eink ? .clear : Color(yy: YYRGBA(42, 43, 46, 0.05)),
            radius: 5,
            y: 2
        )
    }

    @ViewBuilder private func listRow(_ entry: RemoteEntry) -> some View {
        if let files = entry.audiobook ?? recordings[entry.id] {
            let stream = ShareStream.shared
            let id = stream.recording(for: files)
            let p = id.map { stream.progress($0, core: library.core) }
            let done = p.map { $0.total > 0 && $0.have == $0.total } ?? false
            let detail: String = if done { String(localized: "已在书架") }
                else if let p { String(localized: "已下 \(p.have) / \(p.total) 集") }
                else { String(localized: "有声书 · \(files.count) 集 · \(Snapshots.size(UInt64(max(0, files.reduce(0) { $0 + $1.size }))))") }
            HStack(spacing: 12) {
                Image(systemName: "headphones")
                    .font(.yy(size: 13, weight: .medium))
                    .foregroundStyle(tint.accent)
                    .frame(width: 30, height: 30)
                    .background(tint.soft, in: .rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.yy(size: 12.5, weight: .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                    Text(detail).font(.yy(size: 10.5).monospacedDigit()).foregroundStyle(YYColor.t3).lineLimit(1)
                }
                Spacer(minLength: 10)
                if !done {
                    let state: ShareRing.State = if let id, let p { stream.paused.contains(id) ? .paused(p.fraction) : .coming(p.fraction) } else { .get }
                    ShareRing(state: state) {
                        handleAudiobookTap(entry: entry, files: files, existingID: id)
                    }
                }
            }
            .padding(.vertical, 10)
        } else if case .folder(let url) = entry.kind {
            Button { enterFolder(url: url, title: entry.title) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder")
                        .font(.yy(size: 13, weight: .medium))
                        .foregroundStyle(tint.accent)
                        .frame(width: 30, height: 30)
                        .background(tint.soft, in: .rect(cornerRadius: 8))
                    Text(entry.title)
                        .font(.yy(size: 12.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Spacer(minLength: 10)
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 9.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
                .padding(.vertical, 10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 12) {
                MacRemoteCover(source: source, entry: entry)
                    .frame(width: 30, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    if let author = entry.author, !author.isEmpty {
                        Text(author)
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                if let format = entry.format {
                    Text(format)
                        .font(.yy(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(YYColor.inset, in: .capsule)
                }
                if let size = entry.size, size > 0 {
                    Text(Snapshots.size(UInt64(size)))
                        .font(.yy(size: 11).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                        .frame(minWidth: 54, alignment: .trailing)
                }
                MacRemoteBookAction(
                    library: library,
                    source: source,
                    entry: entry,
                    tint: tint,
                    onDownload: { startDownload(entry) },
                    onOpenLocal: { if let book = localBook(for: entry) { openBook(book) } }
                )
            }
            .padding(.vertical, 10)
        }
    }

    // MARK: - Skeleton, Empty & Error States

    private var loadingSkeleton: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 288, maximum: 440), spacing: 14)], spacing: 14) {
                ForEach(0..<6, id: \.self) { _ in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(YYColor.inset)
                            .frame(width: 46, height: 66)
                        VStack(alignment: .leading, spacing: 7) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(YYColor.inset)
                                .frame(width: 128, height: 13)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(YYColor.inset.opacity(0.75))
                                .frame(width: 82, height: 10)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(YYColor.inset.opacity(0.55))
                                .frame(width: 58, height: 10)
                        }
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(YYColor.inset.opacity(0.7))
                            .frame(width: 58, height: 26)
                    }
                    .padding(13)
                    .background(YYColor.card, in: .rect(cornerRadius: YYRadius.block))
                    .overlay(RoundedRectangle(cornerRadius: YYRadius.block).strokeBorder(YYColor.line, lineWidth: 0.5))
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 28)
            .padding(.top, 8)
            .redacted(reason: .placeholder)
        }
        .scrollDisabled(true)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(YYColor.warn.opacity(scheme == .dark ? 0.16 : 0.11))
                    .frame(width: 48, height: 48)
                Image(systemName: "exclamationmark.triangle")
                    .font(.yy(size: 20, weight: .medium))
                    .foregroundStyle(YYColor.warn)
            }
            VStack(spacing: 5) {
                Text("无法连接远程书库")
                    .font(.yy(size: 14, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Text(message)
                    .font(.yy(size: 12.5))
                    .foregroundStyle(YYColor.t2)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 420)
            }
            HStack(spacing: 10) {
                Button {
                    Task { await reloadCurrent() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.yy(size: 11.5, weight: .semibold))
                        Text("再试一次")
                    }
                }
                .buttonStyle(YYButtonStyle(kind: .main, size: .regular))
                Button(action: onEditSource) {
                    HStack(spacing: 5) {
                        Image(systemName: "pencil")
                            .font(.yy(size: 11.5, weight: .medium))
                        Text("修改书库")
                    }
                }
                .buttonStyle(YYButtonStyle(kind: .raised, size: .regular))
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: searching ? "magnifyingglass" : "books.vertical")
                .font(.yy(size: 28, weight: .light))
                .foregroundStyle(YYColor.t3)
            Text(searching ? String(localized: "没有找到") : String(localized: "这里没有书"))
                .font(.yy(size: 12.5))
                .foregroundStyle(YYColor.t2)
            if searching {
                Button("清除搜索") {
                    query = ""
                    searching = false
                    Task { await reloadCurrent() }
                }
                .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.yy(size: 12))
                .foregroundStyle(YYColor.danger)
            Text(text)
                .font(.yy(size: 11.5))
                .foregroundStyle(YYColor.t1)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button {
                withAnimation(YYMotion.quick) { downloadError = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.yy(size: 9.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(YYColor.danger.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(YYColor.danger.opacity(0.22), lineWidth: 0.5))
    }

    // MARK: - Actions & Networking

    private func localBook(for entry: RemoteEntry) -> BookSummary? {
        let key = RemoteSources.key(source, entry)
        let present = library.books.filter { $0.available && !$0.record }
        if let id = library.sources.got[key], let exact = present.first(where: { $0.id == id }) {
            return exact
        }
        let target = RemoteSources.plain(entry.title)
        guard !target.isEmpty else { return nil }
        return present.first { RemoteSources.plain($0.title) == target }
    }

    private func startDownload(_ entry: RemoteEntry) {
        downloadError = nil
        Task {
            do {
                try await library.sources.take(entry, from: source, into: library)
            } catch is CancellationError {
            } catch {
                downloadError = String(localized: "《\(entry.title)》没有下载下来：\(macRemoteErrorMessage(error))")
            }
        }
    }

    private func handleAudiobookTap(entry: RemoteEntry, files: [ShareFile], existingID: String?) {
        let stream = ShareStream.shared
        if let existingID {
            if stream.paused.contains(existingID) { stream.carryOn(existingID, core: library.core) } else { stream.pause(existingID) }
            return
        }
        Task {
            do {
                let book = try await stream.take(files, title: entry.title, from: source, core: library.core, library: library)
                openBook(book)
            } catch is CancellationError {
            } catch {
                downloadError = String(localized: "《\(entry.title)》下载失败：\(macRemoteErrorMessage(error))")
            }
        }
    }

    private func probeIfWebDAVFolder(_ entry: RemoteEntry) async {
        guard source.kind == .webdav, case .folder(let url) = entry.kind, recordings[entry.id] == nil,
              let found = await RemoteClient(source).probe(url) else { return }
        recordings[entry.id] = found
    }

    private func triggerPaginationIfNeeded(_ entry: RemoteEntry, in feed: RemoteFeed) {
        if entry.id == feed.entries.last?.id, feed.next != nil {
            Task { await loadMore() }
        }
    }

    private func folderURL(_ entry: RemoteEntry) -> URL? {
        if case .folder(let url) = entry.kind { url } else { nil }
    }

    private func enterFolder(url: URL, title: String) {
        searching = false
        query = ""
        stack.append(Level(url: url, title: title))
        Task { await load(url: url) }
    }

    private func goBack() {
        if searching {
            searching = false
            query = ""
            Task { await reloadCurrent() }
            return
        }
        guard !stack.isEmpty else { return }
        stack.removeLast()
        if let top = stack.last {
            Task { await load(url: top.url) }
        } else if let c = chip {
            Task { await openChip(c) }
        } else {
            Task { await loadRoot() }
        }
    }

    private func reloadCurrent() async {
        if searching, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            await runSearch()
        } else if let top = stack.last {
            await load(url: top.url)
        } else if let c = chip {
            await openChip(c)
        } else {
            await loadRoot()
        }
    }

    private func loadRoot() async {
        loadGeneration += 1
        let gen = loadGeneration
        loading = true
        problem = nil
        feed = nil
        defer { if loadGeneration == gen { loading = false } }
        do {
            let page = try await RemoteClient(source).feed(nil)
            guard loadGeneration == gen else { return }
            if let s = page.search { searchTemplate = s }
            if !page.entries.isEmpty, page.entries.allSatisfy({ !$0.isBook }), source.kind == .opds {
                chips = page.entries
                let first = chip.flatMap { c in chips.first { $0.id == c.id } } ?? chips[0]
                chip = first
                var opened = try await RemoteClient(source).feed(folderURL(first))
                guard loadGeneration == gen else { return }
                opened.search = opened.search ?? page.search
                if let s = opened.search { searchTemplate = s }
                feed = opened
            } else {
                chips = []
                chip = nil
                feed = page
            }
        } catch {
            guard loadGeneration == gen else { return }
            problem = macRemoteErrorMessage(error)
        }
    }

    private func load(url: URL) async {
        loadGeneration += 1
        let gen = loadGeneration
        loading = true
        problem = nil
        feed = nil
        defer { if loadGeneration == gen { loading = false } }
        do {
            let page = try await RemoteClient(source).feed(url)
            guard loadGeneration == gen else { return }
            if let s = page.search { searchTemplate = s }
            feed = page
        } catch {
            guard loadGeneration == gen else { return }
            problem = macRemoteErrorMessage(error)
        }
    }

    private func openChip(_ c: RemoteEntry) async {
        loadGeneration += 1
        let gen = loadGeneration
        loading = true
        problem = nil
        feed = nil
        defer { if loadGeneration == gen { loading = false } }
        do {
            var opened = try await RemoteClient(source).feed(folderURL(c))
            guard loadGeneration == gen else { return }
            opened.search = opened.search ?? searchTemplate
            if let s = opened.search { searchTemplate = s }
            feed = opened
        } catch {
            guard loadGeneration == gen else { return }
            problem = macRemoteErrorMessage(error)
        }
    }

    private func loadMore() async {
        guard !loadingMore, let next = feed?.next else { return }
        let gen = loadGeneration
        loadingMore = true
        defer { loadingMore = false }
        guard let page = try? await RemoteClient(source).feed(next), loadGeneration == gen else { return }
        feed?.entries += page.entries.filter { e in !(feed?.entries.contains { $0.id == e.id } ?? false) }
        feed?.next = page.next
    }

    private func runSearch() async {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, let template = searchTemplate, let target = RemoteClient(source).search(template, words) else { return }
        loadGeneration += 1
        let gen = loadGeneration
        searching = true
        loading = true
        problem = nil
        feed = nil
        defer { if loadGeneration == gen { loading = false } }
        do {
            var found = try await RemoteClient(source).feed(target)
            guard loadGeneration == gen else { return }
            found.search = found.search ?? template
            feed = found
        } catch {
            guard loadGeneration == gen else { return }
            problem = macRemoteErrorMessage(error)
        }
    }
}

// MARK: - Book Card & Morphing Action Pill

private struct MacHoverCard<Content: View>: View {
    let eink: Bool
    @ViewBuilder let content: Content
    @State private var hover = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .background(YYColor.card, in: .rect(cornerRadius: YYRadius.block))
            .overlay {
                RoundedRectangle(cornerRadius: YYRadius.block)
                    .strokeBorder(
                        scheme == .dark ? Color.white.opacity(hover ? 0.11 : 0.06) : Color(yy: YYRGBA(42, 43, 46, hover ? 0.11 : 0.06)),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: eink ? .clear : (scheme == .dark ? .black.opacity(hover ? 0.42 : 0.28) : Color(yy: YYRGBA(42, 43, 46, hover ? 0.095 : 0.055))),
                radius: eink ? 0 : (hover ? 9 : 4.5),
                y: eink ? 0 : (hover ? 4 : 2)
            )
            .offset(y: hover && !YYMotion.reduce && !eink ? -1 : 0)
            .animation(YYMotion.quick, value: hover)
            .onHover { hover = $0 }
    }
}

private struct MacRemoteBookCard: View {
    let library: Library
    let source: RemoteSource
    let entry: RemoteEntry
    let tint: YYTint
    let eink: Bool
    let onDownload: () -> Void
    let onOpenLocal: () -> Void

    var body: some View {
        MacHoverCard(eink: eink) {
            HStack(spacing: 12) {
                MacRemoteCover(source: source, entry: entry)
                    .frame(width: 46, height: 66)
                    .shadow(color: .black.opacity(eink ? 0 : 0.12), radius: 3, y: 1.5)

                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title)
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let author = entry.author, !author.isEmpty {
                        Text(author)
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        if let format = entry.format {
                            Text(format)
                                .font(.yy(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(YYColor.t2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(YYColor.inset, in: .capsule)
                        }
                        if let fraction = library.sources.downloading[RemoteSources.key(source, entry)] {
                            Text(String(localized: "正在下载 \(Int(fraction * 100))%"))
                                .font(.yy(size: 10.5).monospacedDigit())
                                .foregroundStyle(tint.accent)
                                .lineLimit(1)
                        } else if let size = entry.size, size > 0 {
                            Text(Snapshots.size(UInt64(size)))
                                .font(.yy(size: 10.5).monospacedDigit())
                                .foregroundStyle(YYColor.t3)
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                MacRemoteBookAction(
                    library: library,
                    source: source,
                    entry: entry,
                    tint: tint,
                    onDownload: onDownload,
                    onOpenLocal: onOpenLocal
                )
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
            .frame(minHeight: 90, alignment: .leading)
        }
    }
}

private struct MacRemoteBookAction: View {
    let library: Library
    let source: RemoteSource
    let entry: RemoteEntry
    let tint: YYTint
    let onDownload: () -> Void
    let onOpenLocal: () -> Void

    @State private var hover = false

    var body: some View {
        let key = RemoteSources.key(source, entry)
        Group {
            if let fraction = library.sources.downloading[key] {
                HStack(spacing: 5) {
                    ZStack {
                        Circle().stroke(YYColor.inset, lineWidth: 2.2)
                        Circle()
                            .trim(from: 0, to: max(0.04, fraction))
                            .stroke(tint.accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 18, height: 18)
                    .animation(.linear(duration: 0.2), value: fraction)
                    Text("\(Int(fraction * 100))%")
                        .font(.yy(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(tint.accent)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(tint.soft, in: .capsule)
                .accessibilityLabel("正在下载 \(Int(fraction * 100))%")
            } else if library.sources.has(entry, from: source, in: library) {
                Button(action: onOpenLocal) {
                    HStack(spacing: 4) {
                        Image(systemName: hover ? "book.pages" : "checkmark")
                            .font(.yy(size: 9.5, weight: .semibold))
                        Text(hover ? String(localized: "打开") : String(localized: "在书架"))
                            .font(.yy(size: 11, weight: .medium))
                    }
                    .foregroundStyle(hover ? tint.accent : YYColor.ok)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(hover ? tint.soft : YYColor.ok.opacity(0.11), in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
                .onHover { hover = $0 }
                .animation(YYMotion.quick, value: hover)
                .help("在阅读器中打开")
            } else {
                Button(action: onDownload) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down")
                            .font(.yy(size: 10.5, weight: .semibold))
                        Text("下载")
                            .font(.yy(size: 11, weight: .medium))
                    }
                    .foregroundStyle(hover ? tint.accent : YYColor.t1)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(hover ? tint.soft : YYColor.inset, in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
                .onHover { hover = $0 }
                .animation(YYMotion.quick, value: hover)
                .accessibilityLabel("下载《\(entry.title)》")
            }
        }
        .fixedSize()
    }
}

// MARK: - Add / Edit Source Sheet (Desktop macOS Paper Dialog)

/// Adding or editing an OPDS / WebDAV remote library on macOS.
/// Uses desktop-native protocol cards, framed inputs with live focus rings, on-demand format
/// examples popover (zero inline clutter), and a right-aligned macOS footer bar.
struct MacRemoteSourceSheet: View {
    private enum Field: Hashable {
        case address, name, user, password
    }

    private struct ExamplePreset: Identifiable {
        let id: String
        let title: String
        let example: String
        let prefillURL: String?
        let prefillName: String?
        let note: String?
    }

    let library: Library
    let source: RemoteSource?
    var onSaved: (RemoteSource) -> Void = { _ in }

    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    @State private var kind = RemoteSource.Kind.opds
    @State private var name = ""
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var passwordSecretFocused = false
    @State private var trustedCertSha256 = ""
    @State private var trustedCertHost = ""
    @State private var checking = false
    @State private var problem: String?
    @State private var untrustedCert: CertInfo?
    @State private var examplesShown = false
    @State private var hoveredKind: RemoteSource.Kind?
    @State private var hoverExamples = false
    @State private var hoverClose = false
    @FocusState private var focusedField: Field?

    private static let sheetWidth: CGFloat = 496
    private static let sheetHeight: CGFloat = 428

    private var tint: YYTint { YYTint.all.first { $0.id == tintID } ?? .byDefault }

    init(
        library: Library,
        source: RemoteSource?,
        initialKind: RemoteSource.Kind = .opds,
        initialChecking: Bool = false,
        initialProblem: String? = nil,
        onSaved: @escaping (RemoteSource) -> Void = { _ in }
    ) {
        self.library = library
        self.source = source
        self.onSaved = onSaved
        _checking = State(initialValue: initialChecking)
        _problem = State(initialValue: initialProblem)
        if let source {
            _kind = State(initialValue: source.kind)
            _name = State(initialValue: source.name)
            _address = State(initialValue: source.url.absoluteString)
            _user = State(initialValue: source.user)
            _password = State(initialValue: source.password)
            _trustedCertSha256 = State(initialValue: source.trustedCertSha256 ?? "")
            _trustedCertHost = State(initialValue: source.trustedCertHost ?? "")
        } else {
            _kind = State(initialValue: initialKind)
        }
    }

    private var activePin: PinnedCert? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        guard let u = URL(string: text),
              u.scheme?.lowercased() == "https",
              let hostPort = PinnedTLS.canonicalHostPort(u),
              let pin = PinnedTLS.pinnedCert(hostPort: trustedCertHost, sha256: trustedCertSha256),
              pin.hostPort.lowercased() == hostPort.lowercased() else { return nil }
        return pin
    }

    private var effectiveSheetHeight: CGFloat {
        if untrustedCert != nil { return Self.sheetHeight + 190 }
        if activePin != nil { return Self.sheetHeight + 36 }
        return Self.sheetHeight
    }

    private var canSubmit: Bool {
        !checking && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var presets: [ExamplePreset] {
        switch kind {
        case .opds:
            [
                ExamplePreset(
                    id: "calibre",
                    title: "Calibre",
                    example: "http://192.168.1.8:8080/opds",
                    prefillURL: "http://192.168.1.8:8080/opds",
                    prefillName: "Calibre",
                    note: String(localized: "在 Calibre 内容服务器设置中开启后，把局域网 IP 填进去")
                ),
                ExamplePreset(
                    id: "komga",
                    title: "Komga",
                    example: "http://192.168.1.8:25600/opds/v1.2/catalog",
                    prefillURL: "http://192.168.1.8:25600/opds/v1.2/catalog",
                    prefillName: "Komga",
                    note: nil
                ),
                ExamplePreset(
                    id: "kavita",
                    title: "Kavita",
                    example: String(localized: "复制账号设置里的 OPDS 地址（已带 API 密钥）"),
                    prefillURL: nil,
                    prefillName: "Kavita",
                    note: nil
                ),
            ]
        case .webdav:
            [
                ExamplePreset(
                    id: "jianguoyun",
                    title: String(localized: "坚果云"),
                    example: "https://dav.jianguoyun.com/dav/",
                    prefillURL: "https://dav.jianguoyun.com/dav/",
                    prefillName: String(localized: "坚果云"),
                    note: String(localized: "密码需在网页版「账户信息 › 安全选项」里生成应用密码")
                ),
                ExamplePreset(
                    id: "nextcloud",
                    title: "Nextcloud",
                    example: "https://你的域名/remote.php/dav/files/用户名/",
                    prefillURL: nil,
                    prefillName: "Nextcloud",
                    note: String(localized: "填到存放电子书的文件夹路径")
                ),
                ExamplePreset(
                    id: "openlist",
                    title: "OpenList / AList",
                    example: "http://192.168.1.8:5244/dav/百度网盘/",
                    prefillURL: "http://192.168.1.8:5244/dav/",
                    prefillName: "OpenList",
                    note: String(localized: "需带上 /dav/ 并指向具体挂载的网盘目录，账号开启「WebDAV 读取」")
                ),
                ExamplePreset(
                    id: "nas",
                    title: String(localized: "群晖 / NAS"),
                    example: "http://192.168.1.8:5005/books/",
                    prefillURL: "http://192.168.1.8:5005/",
                    prefillName: String(localized: "家里的 NAS"),
                    note: nil
                ),
            ]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Desktop title header
            HStack(alignment: .center, spacing: 10) {
                Text(source == nil ? String(localized: "添加远程书库") : String(localized: "修改远程书库"))
                    .font(.yy(size: 15, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                Spacer(minLength: 8)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.yy(size: 10, weight: .bold))
                        .foregroundStyle(hoverClose ? YYColor.t1 : YYColor.t2)
                        .frame(width: 26, height: 26)
                        .background(
                            hoverClose ? YYColor.t1.opacity(scheme == .dark ? 0.12 : 0.08) : YYColor.inset,
                            in: .circle
                        )
                        .contentShape(Circle().inset(by: -4))
                }
                .buttonStyle(YYPressStyle(scale: 0.94))
                .focusable(false)
                .onHover { hoverClose = $0 }
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 14)

            // Protocol selection cards
            HStack(spacing: 10) {
                protocolCard(
                    value: .opds,
                    symbol: "server.rack",
                    title: "OPDS",
                    subtitle: "Calibre · Kavita · Komga"
                )
                protocolCard(
                    value: .webdav,
                    symbol: "externaldrive",
                    title: "WebDAV",
                    subtitle: String(localized: "坚果云 · Nextcloud · NAS")
                )
            }
            .padding(.horizontal, 20)

            // Desktop stacked + 2-column form inputs
            VStack(alignment: .leading, spacing: 13) {
                // Server URL (full-width, monospaced)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("服务器地址")
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                        Spacer(minLength: 8)
                        Button { examplesShown.toggle() } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "questionmark.circle")
                                    .font(.yy(size: 10.5))
                                Text("格式示例")
                                    .font(.yy(size: 11))
                            }
                            .foregroundStyle(hoverExamples || examplesShown ? tint.accent : YYColor.t3)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .onHover { hoverExamples = $0 }
                        .popover(isPresented: $examplesShown, arrowEdge: .bottom) {
                            examplesPopover
                                .presentationBackground(YYColor.card)
                        }
                    }

                    MacDesktopField(focused: focusedField == .address, tint: tint) {
                        ZStack(alignment: .leading) {
                            if address.isEmpty {
                                Text(verbatim: kind == .opds ? "http://192.168.1.8:8080/opds" : "https://dav.jianguoyun.com/dav/")
                                    .font(.yy(size: 12.5, design: .monospaced))
                                    .foregroundStyle(YYColor.t3)
                                    .allowsHitTesting(false)
                            }
                            TextField("", text: $address)
                                .textFieldStyle(.plain)
                                .font(.yy(size: 12.5, design: .monospaced))
                                .foregroundStyle(YYColor.t1)
                                .autocorrectionDisabled()
                                .focused($focusedField, equals: .address)
                                .onSubmit { submitIfReady() }
                        }
                    }
                }

                // Display Name (full-width, optional)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("名称")
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                        Text("选填，留空自动使用域名")
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                    }

                    MacDesktopField(focused: focusedField == .name, tint: tint) {
                        ZStack(alignment: .leading) {
                            if name.isEmpty {
                                Text(kind == .opds ? String(localized: "家里的 Calibre") : String(localized: "坚果云"))
                                    .font(.yy(size: 12.5))
                                    .foregroundStyle(YYColor.t3)
                                    .allowsHitTesting(false)
                            }
                            TextField("", text: $name)
                                .textFieldStyle(.plain)
                                .font(.yy(size: 12.5))
                                .foregroundStyle(YYColor.t1)
                                .focused($focusedField, equals: .name)
                                .onSubmit { submitIfReady() }
                        }
                    }
                }

                // Credentials (2-column side-by-side desktop row)
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("用户名")
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                        MacDesktopField(focused: focusedField == .user, tint: tint) {
                            ZStack(alignment: .leading) {
                                if user.isEmpty {
                                    Text("无验证可留空")
                                        .font(.yy(size: 12.5))
                                        .foregroundStyle(YYColor.t3)
                                        .allowsHitTesting(false)
                                }
                                TextField("", text: $user)
                                    .textFieldStyle(.plain)
                                    .font(.yy(size: 12.5))
                                    .foregroundStyle(YYColor.t1)
                                    .autocorrectionDisabled()
                                    .focused($focusedField, equals: .user)
                                    .onSubmit { submitIfReady() }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("密码")
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                        MacDesktopField(focused: focusedField == .password || passwordSecretFocused, tint: tint) {
                            HStack(spacing: 6) {
                                ZStack(alignment: .leading) {
                                    if password.isEmpty {
                                        Text(kind == .webdav ? String(localized: "坚果云填应用密码") : String(localized: "无验证可留空"))
                                            .font(.yy(size: 12.5))
                                            .foregroundStyle(YYColor.t3)
                                            .allowsHitTesting(false)
                                    }
                                    if showPassword {
                                        TextField("", text: $password)
                                            .textFieldStyle(.plain)
                                            .font(.yy(size: 12.5))
                                            .foregroundStyle(YYColor.t1)
                                            .autocorrectionDisabled()
                                            .focused($focusedField, equals: .password)
                                            .onSubmit { submitIfReady() }
                                    } else {
                                        MacSecretField(
                                            text: $password,
                                            focused: $passwordSecretFocused,
                                            mono: false,
                                            alignment: .left,
                                            fontSize: 12.5,
                                            accentColor: tint.accent,
                                            scheme: scheme,
                                            onSubmit: { submitIfReady() },
                                            onCancel: { dismiss() }
                                        )
                                        .frame(height: 20)
                                    }
                                }

                                if !password.isEmpty {
                                    Button {
                                        let wasFocused = focusedField == .password || passwordSecretFocused
                                        showPassword.toggle()
                                        if wasFocused {
                                            if showPassword {
                                                passwordSecretFocused = false
                                                focusedField = .password
                                            } else {
                                                focusedField = nil
                                                passwordSecretFocused = true
                                            }
                                        }
                                    } label: {
                                        Image(systemName: showPassword ? "eye.slash" : "eye")
                                            .font(.yy(size: 11))
                                            .foregroundStyle(YYColor.t3)
                                            .frame(width: 20, height: 20)
                                            .contentShape(.rect)
                                    }
                                    .buttonStyle(.plain)
                                    .focusable(false)
                                    .help(showPassword ? String(localized: "隐藏密码") : String(localized: "显示密码"))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Fixed-height in-place connection status slot (mirrors AutoConnectStatus; never resizes sheet)
                ZStack(alignment: .leading) {
                    if checking {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini).frame(width: 14)
                            Text("正在测试…")
                                .font(.yy(size: 12))
                                .foregroundStyle(YYColor.t3)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(YYColor.line, lineWidth: 0.5)
                        )
                        .transition(.opacity)
                    } else if let problem {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.circle")
                                .font(.yy(size: 11.5))
                                .padding(.top, 1.5)
                            Text(problem)
                                .font(.yy(size: 11.5))
                                .lineSpacing(2)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(YYColor.danger)
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                    } else {
                        Text(source == nil
                             ? String(localized: "连接成功后会添加到左侧「远程书库」")
                             : String(localized: "修改后会重新验证书库连接"))
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t3)
                            .padding(.horizontal, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(.opacity)
                    }
                }
                .frame(height: 40, alignment: .center)
                .padding(.top, 2)

                if let pin = activePin {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield")
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.ok)
                        Text("已信任自定义证书 · \(pin.shortFingerprint)")
                            .font(.yy(size: 10.5, design: .monospaced))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Button("移除") {
                            trustedCertSha256 = ""
                            trustedCertHost = ""
                            untrustedCert = nil
                        }
                        .buttonStyle(.plain)
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(tint.accent)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(YYColor.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
                }

                if let cert = untrustedCert {
                    UntrustedCertBox(cert: cert) { trusted in
                        trustedCertSha256 = trusted.sha256
                        trustedCertHost = trusted.hostPort
                        Task { await connect() }
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Spacer(minLength: 0)

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            // Pinned bottom bar matching ColorRules macOS sheet footer
            HStack(spacing: YYUI.s(8)) {
                Spacer(minLength: YYUI.s(8))

                Button("取消") { dismiss() }
                    .buttonStyle(YYButtonStyle(kind: .ghost))
                    .keyboardShortcut(.cancelAction)
                    .disabled(checking)

                Button(checking ? String(localized: "连接中…") : String(localized: "连接")) {
                    Task { await connect() }
                }
                .buttonStyle(YYButtonStyle(kind: .main, hint: checking ? nil : "↩"))
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, YYUI.s(18))
            .padding(.vertical, YYUI.s(11))
            .background(YYColor.bg)
        }
        .frame(width: Self.sheetWidth, height: effectiveSheetHeight)
        .background(YYColor.bg)
        .background(MacPaperSize(width: Self.sheetWidth, height: effectiveSheetHeight))
        .animation(YYMotion.quick, value: kind)
        .animation(YYMotion.quick, value: checking)
        .animation(YYMotion.quick, value: problem)
        .animation(YYMotion.quick, value: untrustedCert)
        .onChange(of: kind) { _, _ in
            problem = nil
            untrustedCert = nil
            examplesShown = false
        }
        .onChange(of: address) { _, next in
            problem = nil
            untrustedCert = nil
            var text = next.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.contains("://") { text = "http://" + text }
            let nextHostPort = URL(string: text).flatMap(PinnedTLS.canonicalHostPort)
            if !trustedCertHost.isEmpty, nextHostPort?.lowercased() != trustedCertHost.lowercased() {
                trustedCertSha256 = ""
                trustedCertHost = ""
            }
        }
        .onChange(of: user) { _, _ in problem = nil }
        .onChange(of: password) { _, _ in problem = nil }
        .onChange(of: focusedField) { _, next in
            if next != nil { passwordSecretFocused = false }
        }
        .onChange(of: passwordSecretFocused) { _, active in
            if active { focusedField = nil }
        }
        .onAppear {
            if source == nil {
                focusedField = .address
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if focusedField == nil && !passwordSecretFocused { focusedField = .address }
                }
            }
        }
    }

    private func protocolCard(
        value: RemoteSource.Kind,
        symbol: String,
        title: String,
        subtitle: String
    ) -> some View {
        let selected = kind == value
        let hovered = hoveredKind == value
        let border: Color = selected
            ? tint.accent.opacity(scheme == .dark ? 0.85 : 0.72)
            : (hovered ? YYColor.t3.opacity(0.35) : YYColor.line)

        return Button {
            withAnimation(YYMotion.quick) { kind = value }
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: symbol)
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(selected ? tint.accent : YYColor.t2)
                    .frame(width: 28, height: 28)
                    .background(selected ? tint.soft : YYColor.inset, in: .rect(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(title)
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                        Spacer(minLength: 4)
                        ZStack {
                            if selected {
                                Circle()
                                    .fill(tint.accent)
                                    .frame(width: 15, height: 15)
                                Image(systemName: "checkmark")
                                    .font(.yy(size: 8.5, weight: .bold))
                                    .foregroundStyle(.white)
                            } else {
                                Circle()
                                    .strokeBorder(YYColor.line, lineWidth: 1)
                                    .frame(width: 15, height: 15)
                            }
                        }
                    }
                    Text(subtitle)
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected && scheme == .dark ? tint.soft.opacity(0.45) : YYColor.card,
                in: .rect(cornerRadius: 10)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(border, lineWidth: selected ? 1.25 : 0.6)
            )
            .shadow(
                color: selected && scheme != .dark ? .black.opacity(0.04) : .clear,
                radius: 3,
                y: 1
            )
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.985))
        .onHover { inside in
            hoveredKind = inside ? value : (hoveredKind == value ? nil : hoveredKind)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var examplesPopover: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(kind == .opds ? String(localized: "常见 OPDS 地址示例") : String(localized: "常见 WebDAV 地址示例"))
                .font(.yy(size: 11, weight: .semibold))
                .foregroundStyle(YYColor.t2)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 2)

            ForEach(presets) { preset in
                Button {
                    if let prefillURL = preset.prefillURL {
                        address = prefillURL
                    }
                    if name.trimmingCharacters(in: .whitespaces).isEmpty, let prefillName = preset.prefillName {
                        name = prefillName
                    }
                    examplesShown = false
                    focusedField = .address
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(preset.title)
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(YYColor.t1)
                            Spacer(minLength: 8)
                            if preset.prefillURL != nil {
                                Text("填入模板")
                                    .font(.yy(size: 10))
                                    .foregroundStyle(tint.accent)
                            }
                        }
                        Text(verbatim: preset.example)
                            .font(.yy(size: 11, design: preset.prefillURL != nil ? .monospaced : .default))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(2)
                        if let note = preset.note {
                            Text(note)
                                .font(.yy(size: 10.5))
                                .foregroundStyle(YYColor.t3)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 1)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(YYColor.inset.opacity(0.6), in: .rect(cornerRadius: 7))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .frame(width: 316)
    }

    private func submitIfReady() {
        guard canSubmit else { return }
        Task { await connect() }
    }

    private func connect() async {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        if kind == .webdav, !text.hasSuffix("/") { text += "/" }
        guard let url = URL(string: text), url.host() != nil else {
            problem = String(localized: "地址不对，像这样：http://192.168.1.8:8080/opds")
            return
        }
        let pin = activePin
        var made = source ?? RemoteSource(name: "", kind: kind, url: url)
        made.kind = kind
        made.url = url
        made.user = user.trimmingCharacters(in: .whitespaces)
        let cleanName = name.trimmingCharacters(in: .whitespaces)
        made.name = cleanName.isEmpty ? (url.host() ?? String(localized: "书库")) : cleanName
        made.trustedCertSha256 = pin?.sha256
        made.trustedCertHost = pin?.hostPort
        checking = true
        problem = nil
        untrustedCert = nil
        defer { checking = false }
        do {
            _ = try await RemoteClient(made, password: password).feed()
            library.sources.save(made, password: password)
            onSaved(made)
            dismiss()
        } catch RemoteError.certificate(let cert) {
            problem = RemoteError.certificate(cert).localizedDescription
            untrustedCert = cert
        } catch {
            problem = macRemoteErrorMessage(error)
        }
    }
}

/// Framed desktop text input with subtle border and live tint focus ring.
private struct MacDesktopField<Content: View>: View {
    let focused: Bool
    let tint: YYTint
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content()
            .padding(.horizontal, 10)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                YYColor.card,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        focused ? tint.accent.opacity(scheme == .dark ? 0.85 : 0.72) : YYColor.line,
                        lineWidth: focused ? 1.25 : 0.75
                    )
            )
            .shadow(
                color: focused ? tint.accent.opacity(scheme == .dark ? 0.16 : 0.12) : .clear,
                radius: 2.5
            )
            .animation(YYMotion.quick, value: focused)
    }
}

// MARK: - Cover Thumbnail

private struct MacRemoteCover: View {
    let source: RemoteSource
    let entry: RemoteEntry
    @State private var image: NSImage?

    private static let cache = NSCache<NSString, NSImage>()
    private static let colors: [Color] = [
        Color(red: 0.48, green: 0.23, blue: 0.18),
        Color(red: 0.24, green: 0.30, blue: 0.37),
        Color(red: 0.36, green: 0.43, blue: 0.31),
        Color(red: 0.21, green: 0.19, blue: 0.20),
        Color(red: 0.55, green: 0.42, blue: 0.25),
    ]

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                let color = Self.colors[abs(entry.title.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }) % Self.colors.count]
                color.overlay {
                    Text(entry.title)
                        .font(YYUI.serif(YYUI.s(7), .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(4)
                }
            }
        }
        .clipShape(.rect(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
        .task(id: entry.cover) {
            guard let url = entry.cover else { return }
            let key = url.absoluteString as NSString
            if let hit = Self.cache.object(forKey: key) {
                image = hit
                return
            }
            guard let data = try? await RemoteClient(source).data(url), let made = NSImage(data: data) else { return }
            Self.cache.setObject(made, forKey: key)
            withAnimation(YYMotion.standard) { image = made }
        }
    }
}

private func macRemoteErrorMessage(_ error: Error) -> String {
    if let remote = error as? RemoteError { return remote.localizedDescription }
    return Library.message(for: error)
}
#endif
