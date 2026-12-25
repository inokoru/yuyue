#if os(iOS)
import PDFKit
import QuartzCore
import SwiftUI
import YuyueCore

/// A PDF on the phone: the pages edge to edge, scrolled down or turned like a book; a tap brings
/// the bars — 关闭, the title, 目录, 显示, and 听 — and the page under them. Selected words get
/// a bar to mark them up; a tap on a highlight offers what can be done with it.
struct PhonePdfView: View {
    @Bindable var model: PdfModel
    @Environment(\.dismiss) private var dismiss
    @State private var chrome = true
    @AppStorage(ImmersivePrefs.statusKey) private var hidesStatusBar = true
    @State private var lockLandscape = false
    @State private var tocShown = false
    @State private var searchShown = false
    @State private var selection: PDFSelection?
    @State private var tappedMark: Mark?
    @State private var clear = 0

    var body: some View {
        PdfPhonePages(model: model, lockLandscape: $lockLandscape, clear: clear, selected: { selection = $0 }, tappedMark: { tappedMark = $0 }) { chrome.toggle() }
            .ignoresSafeArea(edges: hidesStatusBar ? .vertical : .bottom)
            .background((model.night ? Color(white: 0.12) : PdfDesk.color).ignoresSafeArea())
            .overlay {
                if chrome { bars.transition(.opacity) }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if let selection { selectionBar(selection) }
                }
                .padding(.bottom, chrome ? 64 : 24)
                // Selecting words comes from PDFKit, outside any transaction: the bar rises on its own.
                .animation(YYMotion.standard, value: selection != nil)
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if let toast = model.toast {
                        UndoToast(toast: toast) { model.undoToast() }
                            .transition(UndoToast.transition)
                            .id(toast.id)
                    }
                    if let e = model.elsewhere {
                        ElsewhereCard(elsewhere: e, tint: .standard, stay: { model.elsewhere = nil }, jump: { model.jumpElsewhere() })
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, chrome ? 52 : 6)
                .animation(YYMotion.standard, value: model.elsewhere != nil)
            }
            .yyToastMotion(value: model.toast?.id)
            .confirmationDialog(tappedMark.map { "“\($0.text.prefix(24))”" } ?? "", isPresented: Binding(get: { tappedMark != nil }, set: { if !$0 { tappedMark = nil } }), titleVisibility: .visible) {
                if let mark = tappedMark {
                    Button(mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法")) { model.writing = mark }
                    ForEach(MarkStyle.colours + MarkStyle.lines, id: \.self) { style in
                        if style != mark.style { Button("换成\(style.name)") { model.setStyle(style, of: mark) } }
                    }
                    Button("复制") { model.copy(mark.text) }
                    Button("删除划线", role: .destructive) { model.deleteMark(mark) }
                }
            }
            .sheet(item: $model.writing) { mark in
                PhoneThoughtSheet(mark: mark) { text in
                    model.setNote(text, of: mark)
                    model.writing = nil
                } cancel: {
                    model.writing = nil
                }
            }
            .animation(YYMotion.standard, value: chrome)
            .statusBarHidden(chrome ? false : hidesStatusBar)
            .persistentSystemOverlays(chrome ? .automatic : .hidden)
            .preferredColorScheme(model.night ? .dark : nil)
            .sheet(isPresented: $tocShown) {
                PhonePdfToc(model: model) { tocShown = false }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $searchShown) {
                PhonePdfSearch(model: model) { searchShown = false }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .bookFailure($model.failure, opened: model.opened)
            .yyPlayerFailureNotice(model.player)
    }

    private var bars: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("关闭", systemImage: "xmark") { dismiss() }
                    .frame(width: 44, height: 44)
                Text(model.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                Button("书内搜索", systemImage: "magnifyingglass") { searchShown = true }
                    .frame(width: 44, height: 44)
                Button("目录", systemImage: "list.bullet") { tocShown = true }
                    .frame(width: 44, height: 44)
            }
            .padding(.horizontal, 6)
            .background(.bar)

            Spacer(minLength: 0)

            HStack {
                Text(model.chapter?.title ?? "").lineLimit(1)
                Spacer(minLength: 12)
                Text(pageText).monospacedDigit()
                if model.player != nil {
                    Button(model.isPlaying ? String(localized: "暂停") : String(localized: "朗读"), systemImage: model.isPlaying ? "pause.fill" : "play.fill") { model.togglePlay() }
                        .contentTransition(.symbolEffect(.replace))
                        .animation(YYMotion.quick, value: model.isPlaying)
                        .frame(width: 44, height: 44)
                    Menu {
                        let marks: [Float] = [0.8, 1.0, 1.2, 1.5, 2.0, 2.5, 3.0]
                        let choices = marks.contains(model.rate) ? marks : (marks + [model.rate]).sorted()
                        Picker("速度", selection: $model.rate) {
                            ForEach(choices, id: \.self) { r in
                                Text(r.formatted(.number.precision(.fractionLength(1))) + "×").tag(r)
                            }
                        }
                        if model.player?.spot != nil {
                            Button("下一句", systemImage: "forward.fill") { model.player?.skip(forward: true) }
                            Button("上一句", systemImage: "backward.fill") { model.player?.skip(forward: false) }
                            Button("停止", systemImage: "stop.fill") { model.player?.stop() }
                        }
                    } label: {
                        Image(systemName: "headphones").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(Text("朗读"))
                }
                Menu {
                    Picker("显示", selection: $model.layout) {
                        ForEach(PdfModel.Layout.allCases, id: \.self) { l in
                            Label(l.name, systemImage: l.symbol).tag(l)
                        }
                    }
                    Picker("页面缩放", selection: $model.fit) {
                        ForEach(PdfFit.allCases, id: \.self) { fit in Text(fit.name).tag(fit) }
                    }
                    Toggle("锁定横屏", systemImage: "rectangle.landscape.rotate", isOn: $lockLandscape)
                    Toggle("自动切白边", systemImage: "crop", isOn: $model.cropMargins)
                    Toggle("夜间", systemImage: "moon", isOn: $model.night)
                    Toggle("隐藏状态栏", systemImage: "rectangle.topthird.inset.filled", isOn: $hidesStatusBar)
                } label: {
                    Image(systemName: "textformat.size").frame(width: 44, height: 44)
                }
                .accessibilityLabel(Text("版式和夜间"))
            }
            .font(.caption)
            .padding(.leading, 20)
            .padding(.trailing, 6)
            .background(.bar)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
    }

    private var pageText: String {
        if let r = model.reading { return String(localized: "第 \(model.label(of: r.page)) 页 · \(r.sentence + 1)/\(r.count) 句") }
        return String(localized: "第 \(model.label(of: model.page)) / \(model.pageCount) 页")
    }

    /// What can be done with the selected words.
    private func selectionBar(_ selection: PDFSelection) -> some View {
        HStack(spacing: 0) {
            barButton(String(localized: "划线"), "highlighter") { model.mark(selection) }
            barButton(String(localized: "写想法"), "pencil") { model.writeNote(on: selection) }
            barButton(String(localized: "从此处朗读"), "speaker.wave.2") {
                if let at = model.sentence(at: selection) { model.read(from: at.page, sentence: at.sentence) }
            }
            barButton(String(localized: "复制"), "doc.on.doc") {
                if let span = model.span(of: selection) { model.copy(span.text) }
            }
        }
        .padding(.horizontal, 6)
        .modifier(CapsuleGlass())
        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }

    private func barButton(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            selection = nil
            clear += 1
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.yy(size: 16))
                Text(title).font(.caption2)
            }
            .frame(width: 66, height: 52)
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }
}

/// Only the window displaying a PDF opts into landscape on iPhone.
final class ReaderOrientationDelegate: NSObject, UIApplicationDelegate {
    fileprivate static let readers = NSMapTable<UIWindow, PhonePDFView>.weakToWeakObjects()

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        guard let window, let reader = Self.readers.object(forKey: window) else {
            return phone ? .portrait : .all
        }
        if reader.lockLandscape { return .landscape }
        return phone ? .allButUpsideDown : .all
    }
}

private final class PhonePDFView: PDFView {
    var lockLandscape = false {
        didSet {
            guard oldValue != lockLandscape, let window else { return }
            updateOrientation(in: window)
        }
    }
    var unlock: () -> Void = {}

    override func willMove(toWindow newWindow: UIWindow?) {
        if let window, window !== newWindow, ReaderOrientationDelegate.readers.object(forKey: window) === self {
            ReaderOrientationDelegate.readers.removeObject(forKey: window)
            updateOrientation(in: window)
        }
        super.willMove(toWindow: newWindow)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { return }
        ReaderOrientationDelegate.readers.setObject(self, forKey: window)
        updateOrientation(in: window)
    }

    private func updateOrientation(in window: UIWindow) {
        var controller = window.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
        let active = ReaderOrientationDelegate.readers.object(forKey: window) === self
        let landscape = active && lockLandscape
        guard landscape || (!active && UIDevice.current.userInterfaceIdiom == .phone) else { return }
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscape : .portrait)) { [weak self] _ in
            if landscape { self?.unlock() }
        }
    }

    var fit: PdfFit = .width
    private var fittedSize: CGSize = .zero

    var isZoomedIn: Bool {
        guard let expected = fittedScale(for: fit) else { return false }
        return scaleFactor > expected * 1.08
    }

    func invalidateFit() {
        fittedSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Leave manual pinches alone until a page, viewport or display option changes.
        guard bounds.size != fittedSize, currentPage != nil else { return }
        fittedSize = bounds.size
        fitPage(fit)
    }
}

private struct PdfPhonePages: UIViewRepresentable {
    let model: PdfModel
    @Binding var lockLandscape: Bool
    let clear: Int
    let selected: (PDFSelection?) -> Void
    let tappedMark: (Mark) -> Void
    let tapped: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let painter = MarkPainter()
        var placed = false
        var layout: PdfModel.Layout?
        var night: Bool?
        var cropRevision = 0
        var clear = 0
        var reading: PdfModel.Reading?
        var model: PdfModel?
        var tapped: () -> Void = {}
        var tappedMark: (Mark) -> Void = { _ in }
        var selected: (PDFSelection?) -> Void = { _ in }
        var observers: [NSObjectProtocol] = []
        var swipeLeft: UISwipeGestureRecognizer?
        var swipeRight: UISwipeGestureRecognizer?
        var suppressPageFeedbackUntil: CFTimeInterval = 0
        var readyForPageEvents = false

        func suppressPageFeedback() {
            suppressPageFeedbackUntil = CACurrentMediaTime() + 0.35
        }

        /// The words selected, or nil once nothing is.
        func selectionChanged(_ view: PDFView?) {
            let s = view?.currentSelection
            let words = s?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            selected(words.isEmpty ? nil : s)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer === swipeLeft || gestureRecognizer === swipeRight) && !(otherGestureRecognizer is UITapGestureRecognizer)
        }

        func turn(_ view: PhonePDFView, forward: Bool) {
            guard let model, let doc = view.document, doc.pageCount > 0 else { return }
            if model.layout == .single {
                if forward, view.canGoToNextPage {
                    suppressPageFeedback()
                    view.goToNextPage(nil)
                    PageTurnSound.shared.play()
                    PageTurnHaptics.shared.trigger()
                } else if !forward, view.canGoToPreviousPage {
                    suppressPageFeedback()
                    view.goToPreviousPage(nil)
                    PageTurnSound.shared.play()
                    PageTurnHaptics.shared.trigger()
                }
                return
            }
            guard model.layout == .double else { return }
            let curIdx = view.currentPage.map(doc.index(for:)) ?? model.page
            let nextIdx = PdfPaging.stepPage(from: curIdx, forward: forward, twoUp: true, pageCount: doc.pageCount)
            guard nextIdx != curIdx, let nextPage = doc.page(at: nextIdx) else { return }
            if !YYMotion.reduce {
                let transition = CATransition()
                transition.type = .push
                transition.subtype = forward ? .fromRight : .fromLeft
                transition.duration = 0.22
                transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                view.layer.add(transition, forKey: "pdfPageTurn")
            }
            suppressPageFeedback()
            view.go(to: nextPage)
            PageTurnSound.shared.play()
            PageTurnHaptics.shared.trigger()
        }

        @objc func swipe(_ gesture: UISwipeGestureRecognizer) {
            guard let view = gesture.view as? PhonePDFView,
                  let model, model.layout == .double,
                  !view.isZoomedIn else { return }
            turn(view, forward: gesture.direction == .left)
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            // On a highlight: edit it; on a link: let PDFKit follow it; in paged mode: outer zones turn pages, center toggles bars.
            if let view = gesture.view as? PhonePDFView, let model {
                let point = gesture.location(in: view)
                if let page = view.page(for: point, nearest: false) {
                    let pagePoint = view.convert(point, to: page)
                    if let id = painter.mark(at: pagePoint, on: page),
                       let mark = model.marks.first(where: { $0.id == id }) {
                        return tappedMark(mark)
                    }
                    if let ann = page.annotation(at: pagePoint),
                       ann.action != nil || ann.url != nil || ann.destination != nil {
                        return
                    }
                }
                let hasSelection = !(view.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if !hasSelection, model.layout.isPaged, !view.isZoomedIn {
                    switch PageTurnPrefs.tapZone.action(
                        x: Double(point.x),
                        y: Double(point.y),
                        width: Double(view.bounds.width),
                        height: Double(view.bounds.height),
                        rtl: false,
                        swapHorizontal: PageTurnPrefs.tapSwap
                    ) {
                    case .prev:
                        turn(view, forward: false)
                        return
                    case .next:
                        turn(view, forward: true)
                        return
                    case .menu:
                        break
                    }
                }
            }
            tapped()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ view: PhonePDFView, coordinator: Coordinator) {
        coordinator.observers.forEach(NotificationCenter.default.removeObserver)
        coordinator.observers.removeAll()
        MarkedPage.setNight(false, for: view.document)
    }

    func makeUIView(context: Context) -> PhonePDFView {
        MarkedPage.setNight(model.night, for: model.document)
        let view = PhonePDFView()
        view.document = model.document
        view.pageBreakMargins = .zero
        view.displayDirection = .vertical
        // The pages draw their own rounded edge; a square shadow behind would show at the corners.
        view.pageShadowsEnabled = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        let swipeLeft = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
        swipeLeft.direction = .left
        swipeLeft.isEnabled = false
        swipeLeft.delegate = context.coordinator
        view.addGestureRecognizer(swipeLeft)
        let swipeRight = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
        swipeRight.direction = .right
        swipeRight.isEnabled = false
        swipeRight.delegate = context.coordinator
        view.addGestureRecognizer(swipeRight)
        context.coordinator.swipeLeft = swipeLeft
        context.coordinator.swipeRight = swipeRight
        let model = model
        let coordinator = context.coordinator
        coordinator.observers = [
            NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak coordinator] note in
                let pdfView = note.object as? PDFView
                MainActor.assumeIsolated {
                    guard let view = pdfView, let page = view.currentPage, let doc = view.document else { return }
                    guard let coordinator, coordinator.readyForPageEvents else { return }
                    let idx = doc.index(for: page)
                    let changed = idx != model.page
                    model.shown(idx)
                    if coordinator.placed,
                       changed,
                       model.layout.isPaged,
                       CACurrentMediaTime() > coordinator.suppressPageFeedbackUntil {
                        PageTurnSound.shared.play()
                        PageTurnHaptics.shared.trigger()
                    }
                    (view as? PhonePDFView)?.invalidateFit()
                }
            },
            NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak coordinator] note in
                let pdfView = note.object as? PDFView
                MainActor.assumeIsolated { coordinator?.selectionChanged(pdfView) }
            },
        ]
        return view
    }

    func updateUIView(_ view: PhonePDFView, context: Context) {
        view.unlock = { lockLandscape = false }
        view.lockLandscape = lockLandscape
        if view.fit != model.fit {
            view.fit = model.fit
            view.invalidateFit()
        }
        let c = context.coordinator
        c.tapped = tapped
        c.tappedMark = tappedMark
        c.selected = selected
        c.model = model
        c.painter.paint(model.marks, night: model.night, in: model, view: view)
        if c.clear != clear {
            c.clear = clear
            view.clearSelection()
        }
        if c.reading != model.reading {
            c.reading = model.reading
            if let r = model.reading, r.range.length > 0, let page = model.document?.page(at: r.page), let line = page.selection(for: r.range) {
                line.color = UIColor.tintColor.withAlphaComponent(0.22)
                view.highlightedSelections = [line]
            } else {
                view.highlightedSelections = nil
            }
        }
        if c.layout != model.layout {
            let anchorPage = view.currentPage ?? model.document?.page(at: model.page)
            c.layout = model.layout
            switch model.layout {
            case .scroll:
                view.usePageViewController(false)
                view.displayMode = .singlePageContinuous
                view.displayDirection = .vertical
            case .single:
                view.displayMode = .singlePage
                view.displayDirection = .horizontal
                view.usePageViewController(true)
            case .double:
                view.usePageViewController(false)
                view.displayMode = .twoUp
                view.displayDirection = .horizontal
                view.displaysAsBook = true
            }
            c.swipeLeft?.isEnabled = (model.layout == .double)
            c.swipeRight?.isEnabled = (model.layout == .double)
            view.invalidateFit()
            if c.placed, let anchorPage {
                c.suppressPageFeedback()
                Task { view.go(to: anchorPage) }
            }
        }
        if c.night != model.night {
            let redraw = c.night != nil
            c.night = model.night
            MarkedPage.setNight(model.night, for: model.document)
            view.backgroundColor = model.night ? UIColor(white: 0.08, alpha: 1) : UIColor(PdfDesk.color)
            if redraw, let doc = view.document, let page = view.currentPage {
                // The pages are drawn again only when the document is put back.
                c.suppressPageFeedback()
                view.document = nil
                view.document = doc
                view.invalidateFit()
                view.go(to: page)
            }
        }
        if c.cropRevision != model.cropRevision {
            c.cropRevision = model.cropRevision
            let curPage = view.currentPage ?? model.document?.page(at: model.page)
            c.suppressPageFeedback()
            if model.layout == .single, let doc = view.document {
                view.document = nil
                view.document = doc
            } else {
                view.layoutDocumentView()
            }
            view.invalidateFit()
            if let curPage { view.go(to: curPage) }
        }
        if !c.placed, let page = model.document?.page(at: model.page) {
            c.placed = true
            c.suppressPageFeedback()
            Task { @MainActor in
                view.go(to: page)
                c.readyForPageEvents = true
            }
        }
        if let target = model.target, let page = model.document?.page(at: target.page) {
            let range = target.range
            let turnDir = target.turnDirection
            let model = model
            Task {
                model.target = nil
                if let range, range.length > 0, let selection = page.selection(for: range) {
                    c.suppressPageFeedback()
                    selection.color = UIColor.systemYellow.withAlphaComponent(0.45)
                    view.highlightedSelections = [selection]
                    view.go(to: selection)
                } else {
                    if model.reading == nil { view.highlightedSelections = nil }
                    if turnDir != 0 && model.layout.isPaged {
                        c.turn(view, forward: turnDir > 0)
                    } else {
                        c.suppressPageFeedback()
                        view.go(to: page)
                    }
                }
            }
        }
    }
}
/// 目录 & 笔记 for a PDF on iOS: title and page position on top, segmented switch between outline
/// and reading-order highlights/thoughts.
private struct PhonePdfToc: View {
    let model: PdfModel
    let close: () -> Void
    private let tint = YYTint.standard
    @State private var tab: Tab = .toc

    private enum Tab { case toc, notes }

    var body: some View {
        let current = model.chapter?.id
        VStack(alignment: .leading, spacing: YYUI.s(12)) {
            HStack(spacing: YYUI.s(11)) {
                VStack(alignment: .leading, spacing: YYUI.s(3)) {
                    Text(model.title).font(YYUI.font(14, .bold)).foregroundStyle(YYColor.t1)
                    Text([model.author, String(localized: "第 \(model.label(of: model.page)) 页 · 共 \(model.pageCount) 页")].compactMap { $0 }.joined(separator: " · "))
                        .font(YYUI.font(10)).monospacedDigit().foregroundStyle(YYColor.t3)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(YYUI.font(10, .semibold)).foregroundStyle(YYColor.t1)
                        .frame(width: YYUI.s(26), height: YYUI.s(26))
                        .background(YYColor.inset, in: .circle)
                        .contentShape(Circle().inset(by: -7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, YYUI.s(16))

            Picker("", selection: $tab) {
                Text("目录").tag(Tab.toc)
                Text("笔记").tag(Tab.notes)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, YYUI.s(16))

            if tab == .toc {
                if model.chapters.isEmpty {
                    VStack(spacing: YYUI.s(5)) {
                        Text("这个 PDF 没有目录").font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t2)
                        Text("可以用书内搜索找内容").font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(model.chapters) { c in
                                    if c.id != model.chapters.first?.id { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                                    row(c, now: c.id == current, done: (current ?? -1) > c.id).id(c.id)
                                }
                            }
                            .padding(.horizontal, YYUI.s(12))
                            .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(14)))
                            .overlay(RoundedRectangle(cornerRadius: YYUI.s(14)).strokeBorder(YYColor.line, lineWidth: 0.5))
                            .padding(.horizontal, YYUI.s(16))
                            .padding(.bottom, YYUI.s(20))
                        }
                        .scrollIndicators(.never)
                        .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
                    }
                }
            } else {
                notesBody
            }
        }
        .padding(.top, YYUI.sheetGrabberTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(YYColor.bg)
    }

    @ViewBuilder
    private var notesBody: some View {
        if model.marks.isEmpty {
            VStack(spacing: YYUI.s(5)) {
                Text("暂无划线").font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t2)
                Text("选中文字即可划线或写想法").font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: YYUI.s(10)) {
                    ForEach(model.marks, id: \.id) { mark in
                        noteCard(mark)
                    }
                }
                .padding(.horizontal, YYUI.s(16))
                .padding(.bottom, YYUI.s(20))
            }
            .scrollIndicators(.never)
        }
    }

    private func noteCard(_ mark: Mark) -> some View {
        let p = Int(mark.start.sentence)
        let here = p == model.page
        return Button {
            model.go(to: mark)
            close()
        } label: {
            VStack(alignment: .leading, spacing: YYUI.s(7)) {
                HStack {
                    Text(here ? String(localized: "第 \(model.label(of: p)) 页 · 这一页") : String(localized: "第 \(model.label(of: p)) 页"))
                        .font(YYUI.font(10.5, here ? .semibold : .regular)).monospacedDigit()
                        .foregroundStyle(here ? tint.accent : YYColor.t3)
                    Spacer(minLength: 0)
                }
                MarkText(mark: mark)
                    .font(YYUI.serif(13))
                    .foregroundStyle(YYColor.t1)
                    .lineSpacing(4)
                    .multilineTextAlignment(.leading)
                if let note = mark.note, !note.isEmpty {
                    Text(note)
                        .font(.custom("Kaiti SC", size: 12.5).italic())
                        .foregroundStyle(YYColor.t1.opacity(0.92))
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(YYUI.s(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(12)))
            .overlay(RoundedRectangle(cornerRadius: YYUI.s(12)).strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法")) {
                close()
                model.writing = mark
            }
            Button("删除划线", role: .destructive) { model.deleteMark(mark) }
        }
    }

    private func row(_ c: PdfModel.Chapter, now: Bool, done: Bool) -> some View {
        Button {
            model.go(to: c.page)
            close()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: YYUI.s(6)) {
                Text(c.title)
                    .font(YYUI.font(11.5, now ? .semibold : .regular))
                    .foregroundStyle(now ? tint.accent : done ? YYColor.t3 : YYColor.t1)
                    .lineLimit(now ? nil : 1)
                    .multilineTextAlignment(.leading)
                    .padding(.leading, CGFloat(c.depth) * YYUI.s(12))
                Spacer(minLength: YYUI.s(6))
                Text(model.label(of: c.page))
                    .font(YYUI.font(10, now ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(now ? tint.accent : YYColor.t3)
            }
            .padding(.vertical, YYUI.s(11))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// 书内搜索 for a PDF on iOS: debounced background search across pages with snippet previews
/// and highlighted jump-to-match.
private struct PhonePdfSearch: View {
    @Bindable var model: PdfModel
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: YYUI.s(10)) {
            HStack(spacing: YYUI.s(8)) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(YYUI.font(12)).foregroundStyle(YYColor.t3)
                    TextField("在这个 PDF 里找", text: $model.query)
                        .font(YYUI.font(13.5))
                        .submitLabel(.search)
                        .focused($focused)
                        .onSubmit { model.search() }
                    if !model.query.isEmpty {
                        Button { model.query = ""; model.search() } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("清空"))
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(YYColor.inset, in: .rect(cornerRadius: 11))

                Button(action: close) {
                    Image(systemName: "xmark").font(YYUI.font(10, .semibold)).foregroundStyle(YYColor.t1)
                        .frame(width: YYUI.s(28), height: YYUI.s(28))
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, YYUI.s(16))
            .task(id: model.query) {
                if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    model.search()
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(280))
                    model.search()
                } catch {}
            }

            if model.searching {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 36)
            } else if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(model.hits.isEmpty ? String(localized: "未找到匹配内容") : model.hits.count >= 300 ? String(localized: "300 多处") : String(localized: "\(model.hits.count) 处"))
                    .font(YYUI.font(11)).monospacedDigit().foregroundStyle(YYColor.t3)
                    .padding(.horizontal, YYUI.s(18))
                ScrollView {
                    LazyVStack(spacing: YYUI.s(8)) {
                        ForEach(model.hits) { hit in
                            Button {
                                model.go(to: hit.page, range: hit.range)
                                close()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("第 \(model.label(of: hit.page)) 页")
                                        .font(YYUI.font(10.5)).monospacedDigit().foregroundStyle(YYColor.t3)
                                    (Text(hit.before) + Text(hit.match).foregroundStyle(YYColor.t1).bold() + Text(hit.after))
                                        .font(YYUI.font(13)).foregroundStyle(YYColor.t2).lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, YYUI.s(12)).padding(.vertical, YYUI.s(10))
                                .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(10)))
                                .overlay(RoundedRectangle(cornerRadius: YYUI.s(10)).strokeBorder(YYColor.line, lineWidth: 0.5))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, YYUI.s(16))
                    .padding(.bottom, YYUI.s(20))
                }
                .scrollIndicators(.never)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, YYUI.sheetGrabberTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(YYColor.bg)
        .onAppear { focused = true }
    }
}
#endif
