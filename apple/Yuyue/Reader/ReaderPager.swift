import WebKit
import YuyueCore
#if os(iOS)
import UIKit
typealias PlatformView = UIView
#else
import AppKit
import QuartzCore
typealias PlatformView = NSView
#endif

protocol ReaderPagerDelegate: AnyObject {
    /// A right-click on the text, before its menu opens.
    func pager(_ pager: ReaderPager, contextAt message: ReaderMessage)
    /// The visible page changed, or the section was laid out again.
    func pagerMoved(_ pager: ReaderPager)
    func pager(_ pager: ReaderPager, failedOpening message: String)
    /// The reader started turning pages themselves (a swipe, a key).
    func pagerTurnedByHand(_ pager: ReaderPager)
    func pager(_ pager: ReaderPager, tapped message: ReaderMessage)
    /// The ink line started on, or moved on to, `page` of the current section.
    func pager(_ pager: ReaderPager, inkReachedPage page: Int)
    /// Text was selected on the page, or the selection went away (`text` nil).
    func pager(_ pager: ReaderPager, selected message: ReaderMessage)
    /// Active highlight handle drag started or ended.
    func pager(_ pager: ReaderPager, markDragging dragging: Bool, id: String)
    /// Active highlight range was resized by dragging a handle or snapping to sentence.
    func pager(_ pager: ReaderPager, markRange message: ReaderMessage)
    /// A double click on `sentence`.
    func pager(_ pager: ReaderPager, doubleTapped message: ReaderMessage)
    /// 气泡: a bubble's avatar or name was clicked (`choice` nil), or a name it offers ('' for 别人…).
    func pager(_ pager: ReaderPager, bubble line: BubbleLine, section: UInt32, choice: String?, at point: CGPoint)
    /// Scrolled past the end of the book's last chapter.
    func pagerReachedBookEnd(_ pager: ReaderPager)
    /// Conservative visible text ranges reported by the active reading viewport after settling.
    func pager(_ pager: ReaderPager, visibleSpans spans: [TextSpan], section: UInt32)
    /// Quiet chapter-top headnote summary action tapped inside the WebView.
    func pager(_ pager: ReaderPager, chapterSummaryAction action: String, section: UInt32)
    #if os(iOS)
    /// Scrolling: the reader moved on down the page (controls away), back up it, or reached an end of it.
    func pager(_ pager: ReaderPager, barsAway away: Bool)
    #endif
}

/// Shows the book one section at a time and turns its pages (reader contract: native owns
/// everything that moves). The current section's neighbours are kept loaded on both sides, so
/// turning into the next chapter is as quick as turning a page.
///
/// iPhone and iPad: each section is a WebView whose own scroll view pages through it; those
/// sit side by side in a paging scroll view. A swipe past a section's last page is handed to
/// the outer scroll view without lifting the finger, so chapters join like pages.
/// Mac: CSS scroll snapping inside the WebView; keys, clicks and the toolbar turn pages.
final class ReaderPager: PlatformView {
    weak var delegate: ReaderPagerDelegate?
    let core: YuyueCore
    let bookID: String
    /// Used for the line length, which decides the side margins.
    var fontSize: Double = 18
    /// 0...1 typography 边距: 1.0 窄 (wide text), 0.5 适中, 0.0 宽 (narrow text).
    var readerInsets: ReaderInsets?
    var bodyWidth: Double = 0.5
    var mode: LayoutMode {
        didSet { if mode != oldValue { modeChanged() } }
    }
    /// Vertical writing mode (`vertical-rl`): paginated single-column pages laid out along Y inside
    /// the WebView, with horizontal right-to-left paging (swipe right / tap left / ← = next page).
    var isVertical = false {
        didSet {
            if isVertical != oldValue {
                position = nil
                cancelCurl()
                invalidateCurlSnapshots()
                #if os(iOS)
                cancelCover()
                holding = false
                syncScrollMode()
                #endif
            }
        }
    }
    var background: PlatformColor {
        didSet {
            slots.forEach { $0.setBackground(background) }
            invalidateCurlSnapshots()
            updatePullCueColors()
            #if os(macOS)
            updateRevealCurtainAppearance()
            #endif
        }
    }
    /// Ink & accent colours from the active paper, used for the scrolled chapter-pull cue.
    var ink: PlatformColor = {
        #if os(iOS)
        return .label
        #else
        return .labelColor
        #endif
    }() {
        didSet { updatePullCueColors() }
    }
    var accent: PlatformColor = {
        #if os(iOS)
        return .tintColor
        #else
        return .controlAccentColor
        #endif
    }() {
        didSet { updatePullCueColors() }
    }
    /// Optional chapter title lookup for the pull-to-cross cue.
    var chapterTitle: ((UInt32) -> String?)?
    /// Supplies the quiet chapter-top headnote summary state for each loaded section.
    var chapterSummaryState: ((UInt32) -> ChapterSummaryHeadnoteState)?

    enum PullEdge: Equatable, Sendable { case previous, next }
    nonisolated static let pullThreshold: CGFloat = 64
    nonisolated static let pullHysteresis: CGFloat = 8

    /// Overscroll past a scrolled section's vertical edges (works for short sections where maxY == 0).
    nonisolated static func verticalOverscroll(y: CGFloat, maxY: CGFloat) -> (edge: PullEdge, amount: CGFloat)? {
        let clampedMax = max(0, maxY)
        if y > clampedMax + 0.5 { return (.next, y - clampedMax) }
        if y < -0.5 { return (.previous, -y) }
        return nil
    }

    /// Hysteretic arming so small thumb jitter around the threshold does not double-fire haptics.
    nonisolated static func isPullArmed(amount: CGFloat, wasArmed: Bool, threshold: CGFloat = pullThreshold) -> Bool {
        wasArmed ? amount >= threshold - pullHysteresis : amount >= threshold
    }

    private struct PageResources {
        let schemeHandler = SchemeHandler()
        let messages = MessageProxy()
        let configuration: WKWebViewConfiguration

        init() {
            configuration = .reader(schemeHandler: schemeHandler, messages: messages)
        }
    }

    private let configuration: WKWebViewConfiguration
    #if os(iOS)
    private var warmedPage: SectionPage?
    #endif
    /// Loaded sections in reading order: the current one and its neighbours.
    private var slots: [SectionPage] = []
    private(set) var current: SectionPage? {
        didSet { if translating, let current, current !== oldValue, current.section != nil { translate(current) } }
    }
    private var spare: [SectionPage] = []
    private var pendingOpen: (section: UInt32, target: SectionPage.Target)?
    /// Pending tap turn across a section edge while the neighbour WebView is still settling (+1 / -1 / 0).
    private var pendingTurn = 0
    private var appliedGeometry: PageGeometry?
    private var verticalTransitioning = false
    private var continuousSwitching = false
    private var continuousTarget: SectionPage?
    private var pendingContinuousEdge: (forward: Bool, carry: Double)?

    #if os(iOS)
    private let outer = SectionScrollView()
    private let pullCue = PullCueView()
    /// Bottom clearance above safe area for the scrolled pull-to-cross cue, matching whatever control is visible.
    var bottomClearance: CGFloat = 28
    /// Directions the outer scroll view may move during the current drag.
    private var outerMayMove: (forward: Bool, backward: Bool) = (false, false)
    /// Scrolled vertical pull-to-cross state.
    private var pullEdge: PullEdge?
    private var pullArmed = false
    private let pullHaptic = UIImpactFeedbackGenerator(style: .light)
    /// Scrolling: where the page was last, and how far the hand has moved it one way.
    private var barsLastY: CGFloat = 0
    private var barsTravel: CGFloat = 0
    private var arranging = false
    /// Paginated mode temporarily locks scrolling while a text selection is active.
    private var holding = false
    /// Cover page-turn gesture & overlay state (iOS).
    private lazy var coverPan = UIPanGestureRecognizer(target: self, action: #selector(handleCoverPan(_:)))
    private var coverSnapshot: UIView?
    private let coverShadow: UIView = {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.isHidden = true
        let g = CAGradientLayer()
        g.colors = [
            UIColor.black.withAlphaComponent(0.22).cgColor,
            UIColor.black.withAlphaComponent(0.08).cgColor,
            UIColor.clear.cgColor,
        ]
        g.startPoint = CGPoint(x: 0, y: 0.5)
        g.endPoint = CGPoint(x: 1, y: 0.5)
        v.layer.addSublayer(g)
        return v
    }()
    private var coverActive = false
    private var coverForward = true
    private var coverFromPage = 0
    private var coverFromSlot = 0
    private var coverTargetPage = 0
    private var coverTargetSlot = 0
    private var coverProgress: CGFloat = 0
    private var coverAnimating = false
    private var coverCommitting = false
    private var coverAnimationID = 0
    /// Curl page-turn gesture & overlay state (iOS).
    private lazy var curlPan = UIPanGestureRecognizer(target: self, action: #selector(handleCurlPan(_:)))
    private var curlActive = false
    private var curlForward = true
    private var curlFromPage = 0
    private var curlFromSlot = 0
    private var curlTargetPage = 0
    private var curlTargetSlot = 0
    private var curlCorner: PageCurlCorner = .bottomRight
    private var curlProgress: CGFloat = 0
    private var curlTouchPoint: CGPoint = .zero
    private var curlDragStartX: CGFloat = 0
    private var curlDragStartY: CGFloat = 0
    private var curlAnimating = false
    private var curlCommitting = false
    private var curlIsTap = false
    private var curlAnimStartTime: CFTimeInterval = 0
    private var curlAnimDuration: CFTimeInterval = 0.36
    private var curlAnimStartProgress: CGFloat = 0
    private var curlAnimTargetProgress: CGFloat = 1
    private var curlAnimStartY: CGFloat = 0
    private var curlAnimVelocity: CGFloat = 0
    private var curlSnapshotToken = 0
    private var curlTwoPage = false
    private var lastTapCurlTime: CFTimeInterval = 0
    private var rapidTapCurlStreak = 0
    #else
    /// Native paper curtain shown above macOS WKWebViews during initial section open/jump so the
    /// WebView itself stays at `alphaValue == 1` and `isHidden == false` for reliable compositing.
    private final class CurtainView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private let revealCurtain = CurtainView()
    private let pullCue = MacPullCueView()
    private struct MacPullState {
        var session = 0
        var checked = false
        var mayPrev = false
        var mayNext = false
        var edge: PullEdge?
        var accum: CGFloat = 0
        var armed = false
    }
    private var macPull = MacPullState()
    private var macLastWheelY: CGFloat = -1
    private var macLastWheelMovedAt: TimeInterval = 0
    private var macLastWheelEdgeAt: TimeInterval = 0
    private var macLastCrossAt: TimeInterval = 0
    private var macWheelEdge: PullEdge?
    private var macWheelAccum: CGFloat = 0
    private var macVerticalSwipeAccum: CGFloat = 0
    private var macVerticalSwipeFired = false
    private var macCueHideTask: Task<Void, Never>?
    private var macCurlActive = false
    private var macCurlForward = true
    private var macCurlStartTime: CFTimeInterval = 0
    private var macCurlDuration: CFTimeInterval = 0.36
    private var macCurlStartProgress: CGFloat = 0
    private var macCurlCurrentProgress: CGFloat = 0
    private var macCurlAccelerated = false
    private var macCurlCompletion: ((Bool) -> Void)?
    private var macCurlTaskToken = 0
    private var macCurlLoopOwnerToken = 0
    private var macCurlLoopActive = false
    private var macCurlLoopForward = true
    private var macCurlQueuedSteps = 0
    private var macLastCurlEndTime: CFTimeInterval = 0
    private var macCurlTwoPage = false
    #endif
    private let curlView = PageCurlView()
    private var curlDisplayLink: CADisplayLink?
    private var curlProxy: CurlDisplayLinkProxy?
    private struct CurlSnapshotKey: Hashable {
        let section: UInt32
        let page: Int
        let width: Int
        let height: Int
        let version: Int
    }
    private var curlSnapshotCache: [CurlSnapshotKey: CGImage] = [:]
    private var curlSnapshotOrder: [CurlSnapshotKey] = []
    private var curlSnapshotVersion = 0

    init(core: YuyueCore, bookID: String, mode: LayoutMode, background: PlatformColor) {
        #if os(iOS)
        let resources = Self.prewarmed?.resources ?? PageResources()
        warmedPage = Self.prewarmed?.page
        Self.prewarmed = nil
        Self.didPrepareWebKit = true
        #else
        let resources = PageResources()
        #endif
        configuration = resources.configuration
        self.core = core
        self.bookID = bookID
        self.mode = mode
        self.background = background
        super.init(frame: .zero)
        resources.messages.receiver = self
        resources.schemeHandler.bind(core: core, bookID: bookID) { [weak self] in
            self?.geometry() ?? PageGeometry(paging: .snap, margin: 24, top: 56, bottom: 88, columns: 1, reducedMotion: false)
        }
        #if os(iOS)
        outer.isPagingEnabled = true
        outer.showsHorizontalScrollIndicator = false
        outer.showsVerticalScrollIndicator = false
        outer.contentInsetAdjustmentBehavior = .never
        outer.delaysContentTouches = false
        outer.alwaysBounceHorizontal = true
        outer.alwaysBounceVertical = false
        outer.scrollsToTop = false
        outer.decelerationRate = .fast
        outer.delegate = self
        addSubview(outer)
        coverPan.delegate = self
        addGestureRecognizer(coverPan)
        curlPan.delegate = self
        addGestureRecognizer(curlPan)
        addSubview(coverShadow)
        addSubview(curlView)
        pullCue.isUserInteractionEnabled = false
        pullCue.alpha = 0
        addSubview(pullCue)
        syncScrollMode()
        #else
        wantsLayer = true
        revealCurtain.wantsLayer = true
        revealCurtain.autoresizingMask = [.width, .height]
        revealCurtain.isHidden = true
        addSubview(revealCurtain)
        updateRevealCurtainAppearance()
        curlView.autoresizingMask = [.width, .height]
        addSubview(curlView)
        pullCue.alphaValue = 0
        pullCue.isHidden = true
        addSubview(pullCue)
        #endif
        updatePullCueColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    #if os(iOS)
    private static var didPrepareWebKit = false
    private static var prewarmed: (resources: PageResources, page: SectionPage)?

    /// Prepares the first reader page while the shelf is idle. The same WebView and its
    /// nonpersistent data store are handed to the first book instead of starting another view.
    static func prewarmWebKitIfNeeded() {
        guard !didPrepareWebKit else { return }
        didPrepareWebKit = true
        let resources = PageResources()
        let page = SectionPage(configuration: resources.configuration, background: .clear)
        prewarmed = (resources, page)
        page.webView.loadHTMLString("<!doctype html><meta charset=utf-8>", baseURL: nil)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            prewarmed = nil
        }
    }
    #endif

    // MARK: Opening

    func open(section: UInt32, target: SectionPage.Target) {
        #if os(macOS)
        guard window != nil, bounds.width > 0, bounds.height > 0 else {
            pendingOpen = (section, target)
            return
        }
        #else
        guard bounds.width > 0, bounds.height > 0 else {
            pendingOpen = (section, target)
            return
        }
        #endif
        pendingOpen = nil
        pendingTurn = 0
        #if os(iOS)
        cancelCover()
        #endif
        cancelCurl()
        pin(section: section, target: target)
        if let current, current.section == section, current.isReady {
            #if os(macOS)
            revealCurtain.isHidden = true
            #endif
            Task {
                await current.go(to: target, animated: false)
                moved()
            }
            return
        }
        #if os(iOS)
        holdStill(false)
        #endif
        resetVerticalPull()
        for slot in slots { recycle(slot) }
        let page = makePage()
        slots = [page]
        current = page
        #if os(macOS)
        revealCurtain.frame = bounds
        updateRevealCurtainAppearance()
        revealCurtain.isHidden = false
        #endif
        // Make the active WebView visible & properly framed BEFORE `load()` so WebKit sees
        // `view hidden 0` and non-zero viewport bounds on `loadRequest`.
        show(page)
        arrange()
        page.load(bookID: bookID, section: section, target: target)
    }

    private var prevSectionCache: [UInt32: UInt32?] = [:]
    private var nextSectionCache: [UInt32: UInt32?] = [:]

    private func cachedPreviousSection(of section: UInt32) -> UInt32? {
        if let hit = prevSectionCache[section] { return hit }
        let val = (try? core.previousSection(bookId: bookID, section: section, speech: false)) ?? nil
        prevSectionCache[section] = val
        return val
    }

    private func cachedNextSection(of section: UInt32) -> UInt32? {
        if let hit = nextSectionCache[section] { return hit }
        let val = (try? core.nextSection(bookId: bookID, section: section, speech: false)) ?? nil
        nextSectionCache[section] = val
        return val
    }

    /// The words changed underneath (替换规则): loads the sections again, at the same place.
    func reload() {
        invalidateCurlSnapshots()
        prevSectionCache.removeAll(keepingCapacity: true)
        nextSectionCache.removeAll(keepingCapacity: true)
        guard let here = position ?? current?.section.map({ Position(section: $0, sentence: 0) }) else { return }
        current = nil
        open(section: here.section, target: .sentence(Int(here.sentence)))
    }

    /// Keeps the sections on either side of the current one loaded, and lets the others go.
    private func loadNeighbours() {
        guard let current, let section = current.section else { return }
        var wanted: [SectionPage] = []
        if let previous = cachedPreviousSection(of: section) {
            wanted.append(page(for: previous, target: .end))
        }
        wanted.append(current)
        if let next = cachedNextSection(of: section) {
            wanted.append(page(for: next, target: .start))
        }
        for slot in slots where !wanted.contains(where: { $0 === slot }) { recycle(slot) }
        slots = wanted
        arrange()
        // Only mount continuous preview iframes on the active current WebView (avoids 6-18 offscreen iframes).
        syncContinuousNeighbors(for: current)
        // The section just left keeps the page it was on; turning back into it starts at its edge.
        for slot in slots { join(slot) }
    }

    private func continuousNeighborChain(from section: UInt32, forward: Bool, limit: Int = 3) -> [String] {
        var urls: [String] = []
        var cursor = section
        for _ in 0..<limit {
            let step = forward ? cachedNextSection(of: cursor) : cachedPreviousSection(of: cursor)
            guard let nextSec = step, nextSec != cursor else { break }
            urls.append("\(nextSec).html?yy-preview=1")
            cursor = nextSec
        }
        return urls
    }

    private func continuousNeighborArgs(for section: UInt32) -> (Any, Any) {
        let prevChain = continuousNeighborChain(from: section, forward: false)
        let nextChain = continuousNeighborChain(from: section, forward: true)
        return (prevChain.isEmpty ? NSNull() : prevChain, nextChain.isEmpty ? NSNull() : nextChain)
    }

    private func syncContinuousNeighbors(for page: SectionPage) {
        guard page.isReady, let section = page.section else { return }
        guard mode == .scrolled else {
            page.call("yy.setContinuousNeighbors(null, null)")
            return
        }
        let (pArg, nArg) = continuousNeighborArgs(for: section)
        page.call("yy.setContinuousNeighbors(p, n)", ["p": pArg, "n": nArg])
    }

    var hasAnyContinuousNeighbor: Bool {
        hasContinuousNeighbor(for: .previous) || hasContinuousNeighbor(for: .next)
    }

    private func hasContinuousNeighbor(for edge: PullEdge) -> Bool {
        guard mode == .scrolled, let section = current?.section else { return false }
        switch edge {
        case .previous:
            return cachedPreviousSection(of: section) != nil
        case .next:
            return cachedNextSection(of: section) != nil
        }
    }

    private func handleContinuousEdge(forward: Bool, carry: Double, fromOverflow: Bool = false) {
        guard !continuousSwitching, !verticalTransitioning, mode == .scrolled,
              let cur = current, let i = slots.firstIndex(where: { $0 === cur })
        else { return }
        let j = forward ? i + 1 : i - 1
        guard slots.indices.contains(j) else {
            if forward { delegate?.pagerReachedBookEnd(self) }
            return
        }
        let target = slots[j]
        guard target.isReady, let targetSection = target.section else {
            pendingContinuousEdge = (forward, carry)
            return
        }
        pendingContinuousEdge = nil
        continuousSwitching = true
        continuousTarget = target
        let edge = forward ? "start" : "end"
        let (pArg, nArg) = continuousNeighborArgs(for: targetSection)
        Task { [weak self] in
            guard let self else { return }
            var swapped = false
            defer {
                if !swapped {
                    if self.continuousTarget === target {
                        self.continuousTarget = nil
                        self.continuousSwitching = false
                    }
                    #if os(iOS)
                    if self.slots.contains(where: { $0 === target }) { self.arrange() }
                    #else
                    if target !== self.current { target.webView.isHidden = true }
                    #endif
                }
            }

            // Freeze outgoing momentum immediately and read its exact stopped carry offset
            // so the incoming chapter lands pixel-aligned with the visible preview.
            #if os(iOS)
            let oldScroll = cur.webView.scrollView
            oldScroll.panGestureRecognizer.isEnabled = false
            oldScroll.panGestureRecognizer.isEnabled = true
            oldScroll.setContentOffset(oldScroll.contentOffset, animated: false)
            #endif
            let effectiveCarry: Double
            if !fromOverflow {
                let diffExpr = forward ? "y - fe" : "s - y"
                let liveCarryJS = """
                    (function(){
                        var ch = document.getElementById('yy-continuous-chapter');
                        if (!ch) return -1;
                        var s = ch.offsetTop, e = s + ch.offsetHeight;
                        var se = document.scrollingElement, maxY = (se ? se.scrollHeight : 0) - window.innerHeight;
                        var y = window.scrollY, fe = maxY > s ? Math.min(e, maxY) : e;
                        return Math.max(0, Math.round(\(diffExpr)));
                    })()
                    """
                let live = (await cur.ask(liveCarryJS) as? Int) ?? -1
                effectiveCarry = live >= 0 ? max(carry, Double(live)) : carry
            } else {
                effectiveCarry = carry
            }
            guard self.current === cur, self.continuousTarget === target, self.mode == .scrolled,
                  self.slots.contains(where: { $0 === target })
            else { return }

            // Stage the incoming WebView directly behind the visible outgoing WebView so WebKit
            // lays out and rasterizes its scrolled frame while cur masks the seam.
            #if os(iOS)
            target.webView.frame = cur.webView.frame
            self.outer.insertSubview(target.webView, belowSubview: cur.webView)
            #else
            target.webView.frame = self.bounds
            self.addSubview(target.webView, positioned: .below, relativeTo: cur.webView)
            target.webView.isHidden = false
            #endif

            // Mount continuous neighbors and position target in ONE synchronous JS turn before
            // revealing it, preventing a post-swap 100vh reparent/relayout flash.
            let prepJS = "(function(){ yy.setContinuousNeighbors(p, n); return yy.scrollToSectionEdge(e, c); })()"
            let overflow = (await target.ask(prepJS, ["p": pArg, "n": nArg, "e": edge, "c": effectiveCarry]) as? Int) ?? 0
            guard self.current === cur, self.continuousTarget === target, self.mode == .scrolled,
                  self.slots.contains(where: { $0 === target })
            else { return }

            _ = await target.ask("""
                new Promise(resolve => {
                    const fallback = setTimeout(() => resolve(0), 120);
                    requestAnimationFrame(() => requestAnimationFrame(() => {
                        clearTimeout(fallback);
                        resolve(0);
                    }));
                })
                """)
            guard self.current === cur, self.continuousTarget === target, self.mode == .scrolled,
                  let idx = self.slots.firstIndex(where: { $0 === target })
            else { return }

            swapped = true
            self.continuousTarget = nil
            #if os(iOS)
            self.current = target
            self.arranging = true
            let w = self.bounds.width, h = self.bounds.height
            target.webView.frame = CGRect(x: CGFloat(idx) * w, y: 0, width: w, height: h)
            self.outer.contentOffset = CGPoint(x: CGFloat(idx) * w, y: 0)
            self.arranging = false
            self.barsLastY = target.webView.scrollView.contentOffset.y
            self.barsTravel = 0
            self.loadNeighbours()
            self.moved()
            #else
            self.current = target
            self.show(target)
            self.loadNeighbours()
            self.moved()
            #endif
            self.continuousSwitching = false
            if overflow > 0 {
                self.handleContinuousEdge(forward: forward, carry: Double(overflow), fromOverflow: true)
            }
        }
    }

    /// Puts a neighbour on the page that joins the current section: its last page when it comes
    /// before, its first when it comes after. Turning or swiping into it then arrives there.
    private func join(_ page: SectionPage) {
        guard page !== current, page !== continuousTarget, page.isReady,
              let i = slots.firstIndex(where: { $0 === page }),
              let c = slots.firstIndex(where: { $0 === current })
        else { return }
        Task { await page.go(to: i < c ? .end : .start, animated: false) }
    }

    private func page(for section: UInt32, target: SectionPage.Target) -> SectionPage {
        if let loaded = slots.first(where: { $0.section == section }) { return loaded }
        let page = makePage()
        page.load(bookID: bookID, section: section, target: target, revealAfterReady: false)
        return page
    }

    private func makePage() -> SectionPage {
        if let page = spare.popLast() {
            page.setBackground(background)
            #if os(iOS)
            configure(page.webView.scrollView)
            #endif
            return page
        }
        #if os(iOS)
        let page = warmedPage ?? SectionPage(configuration: configuration, background: background)
        warmedPage = nil
        page.setBackground(background)
        page.webView.scrollView.delegate = self
        configure(page.webView.scrollView)
        outer.addSubview(page.webView)
        #else
        let page = SectionPage(configuration: configuration, background: background)
        page.webView.onKey = { [weak self] event in self?.key(event) ?? false }
        page.webView.onScrollWheel = { [weak self] event in self?.handleScrollWheel(event) }
        page.webView.menuItems = { [weak self] in self?.menuItems?() ?? [] }
        page.webView.isHidden = true
        // Hidden neighbours are laid out at the pager's size too, so their pages are the real ones.
        page.webView.frame = bounds
        page.webView.autoresizingMask = [.width, .height]
        addSubview(page.webView, positioned: .below, relativeTo: revealCurtain)
        #endif
        page.onReady = { [weak self] page in
            guard let self, page === self.current else { return }
            #if os(macOS)
            self.revealCurtain.isHidden = true
            #endif
        }
        page.onLoadFailure = { [weak self] page, message in
            guard let self, page === current else { return }
            #if os(macOS)
            self.revealCurtain.isHidden = true
            #endif
            delegate?.pager(self, failedOpening: message)
        }
        return page
    }

    private func recycle(_ page: SectionPage) {
        page.clear()
        #if os(iOS)
        page.webView.transform = .identity
        page.webView.scrollView.isScrollEnabled = true
        #else
        page.webView.isHidden = true
        #endif
        if !spare.contains(where: { $0 === page }) { spare.append(page) }
    }

    // MARK: The reader's messages

    func received(_ m: ReaderMessage, from webView: WKWebView, frame: WKFrameInfo) {
        guard let page = slots.first(where: { $0.webView === webView }), page.sentByCurrentDocument(frame) else { return }
        switch m.type {
        case .ready, .layout:
            if m.type == .ready {
                // Newly loaded sections (including preloaded neighbours) start with the book's
                // saved mode. Apply the session layout before positioning the section.
                if autoOwner?.autoPage.options != nil {
                    page.call("yy.applySettings(s)", ["s": layoutSettings(for: geometry())])
                    sendAutoPageMode(to: page)
                }
                let uiTag = AppLanguage.running == .en ? "en" : AppLanguage.running == .zhHant ? "zh-Hant" : "zh"
                page.call("yy.setUi(u)", ["u": uiTag])
                sendStepMode(to: page)
                // First: it rebuilds the section's boxes, the rest are drawn on them.
                if bubbles { sendBubbles(to: page) }
                sendColorLayers(to: page)
                sendMarks(to: page)
                sendHits(to: page)
                sendSource(to: page)
                sendForeign(to: page)
                sendChapterSummary(to: page)
            }
            page.take(m)
            Task {
                let arrived = await page.settle()
                if arrived {
                    sendInk(to: page)
                    if mode == .scrolled, page === current { syncContinuousNeighbors(for: page) }
                } else {
                    // Laid out again, a neighbour may have moved off its joining page.
                    join(page)
                }
                // Arriving at the target is not a move: a position the pager was opened at stays,
                // even if the page it lands on reads as an earlier one (a window still taking its
                // size); and only a turn writes over where the book was left.
                if page === current {
                    moved(relaidOut: true)
                    if slots.count == 1 {
                        #if os(iOS)
                        if !outer.isDragging, !outer.isDecelerating { loadNeighbours() }
                        #else
                        loadNeighbours()
                        #endif
                    }
                } else if let pending = pendingContinuousEdge, page.isReady, mode == .scrolled,
                          let cur = current,
                          let i = slots.firstIndex(where: { $0 === cur }),
                          let j = slots.firstIndex(where: { $0 === page }),
                          (pending.forward && j == i + 1) || (!pending.forward && j == i - 1) {
                    pendingContinuousEdge = nil
                    handleContinuousEdge(forward: pending.forward, carry: pending.carry)
                } else if pendingTurn != 0, page.isReady,
                          let cur = current,
                          let i = slots.firstIndex(where: { $0 === cur }),
                          let j = slots.firstIndex(where: { $0 === page }),
                          (pendingTurn > 0 && j == i + 1) || (pendingTurn < 0 && j == i - 1) {
                    let forward = pendingTurn > 0
                    pendingTurn = 0
                    turn(forward: forward)
                }
            }
        case .tap:
            if page === current { delegate?.pager(self, tapped: m) }
        case .doubleTap:
            if page === current { delegate?.pager(self, doubleTapped: m) }
        case .context:
            if page === current { delegate?.pager(self, contextAt: m) }
        case .activePage:
            if page === current, let p = m.page { delegate?.pager(self, inkReachedPage: p) }
        case .page:
            // A swipe on the trackpad; or, while settling, the page a new layout ended on.
            if let p = m.page {
                page.page = p
                if page === current { moved(relaidOut: page.settling) }
            }
        case .scroll:
            // Kept for a neighbour too: it may have been scrolled to its target before it comes in.
            page.scrolledTo = m.sentence
            if page === current, page.isReady { moved() }
        case .continuousEdge:
            if page === current, page.isReady, mode == .scrolled, let dy = m.deltaY {
                handleContinuousEdge(forward: dy > 0, carry: Double(m.offset ?? 0))
            }
        case .visibleTextRanges:
            // Spec §2: Record read coverage ONLY after 1-second foreground dwell confirmation (`confirmed == true`),
            // discarding stale layout generations and rapid page skims.
            if page === current,
               m.confirmed == true,
               let sec = m.section, sec == page.section,
               let lg = m.layoutGeneration, lg >= page.layoutGeneration,
               let rawSpans = m.spans, !rawSpans.isEmpty {
                let converted: [TextSpan] = rawSpans.compactMap { sp in
                    guard sp.start.s >= 0, sp.start.o >= 0, sp.end.s >= 0, sp.end.o >= 0 else { return nil }
                    return TextSpan(
                        section: sec,
                        start: TextPoint(sentence: UInt32(sp.start.s), offset: UInt32(sp.start.o)),
                        end: TextPoint(sentence: UInt32(sp.end.s), offset: UInt32(sp.end.o))
                    )
                }
                if !converted.isEmpty {
                    delegate?.pager(self, visibleSpans: converted, section: sec)
                }
            }
        case .selection:
            if page === current {
                #if os(iOS)
                holdStill(m.start != nil)
                #endif
                delegate?.pager(self, selected: m)
            }
        case .markDrag:
            if page === current, let id = m.id, let dragging = m.dragging {
                #if os(iOS)
                holdStill(dragging)
                #endif
                delegate?.pager(self, markDragging: dragging, id: id)
            }
        case .markRange:
            if page === current {
                delegate?.pager(self, markRange: m)
            }
        case .bubble:
            if page === current, let section = page.section, let i = m.line, let lines = bubbleLines[section], lines.indices.contains(i) {
                delegate?.pager(self, bubble: lines[i], section: section, choice: m.choice, at: CGPoint(x: m.x ?? 0, y: m.y ?? 0))
            }
        case .chapterSummary:
            if let section = m.section ?? page.section, let action = m.action {
                delegate?.pager(self, chapterSummaryAction: action, section: section)
            }
        case .log:
            break
        }
    }

    /// The reading position: where the reader last moved to. Only moves change it. A new layout
    /// (a resize, another type size) keeps the same text in view under new page breaks, and the
    /// page it ends on can start well before this sentence; taking that page's first sentence
    /// instead would move the position back a little with every layout, and a book reopened at
    /// another size a page or more before where it was left.
    private(set) var position: Position?

    private func moved(relaidOut: Bool = false) {
        if !relaidOut || position?.section != current?.section, let here = onScreen { position = here }
        delegate?.pagerMoved(self)
    }

    /// A jump to a sentence makes it the position as long as its page is on screen: it is where
    /// the reader left off, even when the page it lands on now starts earlier. Any other jump
    /// takes the position from where it lands.
    private func pin(section: UInt32, target: SectionPage.Target) {
        if case .sentence(let s, _) = target {
            position = Position(section: section, sentence: UInt32(max(0, s)))
        } else {
            position = nil
        }
    }

    /// Keeps `position` in step with the voice while reading aloud on the current page.
    func setSpokenPosition(_ spoken: Position) {
        position = spoken
    }

    /// The first sentence on the page, or the first in view; in pages, the position while its page is
    /// still the one on screen.
    private var onScreen: Position? {
        guard let current, let section = current.section, let layout = current.layout else { return nil }
        if mode == .scrolled {
            return Position(section: section, sentence: UInt32(max(0, current.scrolledTo ?? layout.firstSentence(on: current.page))))
        }
        if let position, position.section == section, layout.page(of: Int(position.sentence)) == current.page { return position }
        return Position(section: section, sentence: UInt32(max(0, layout.firstSentence(on: current.page))))
    }

    // MARK: Turning pages

    /// 沉浸阅读 can turn whole pages without sliding.
    var calm = false {
        didSet {
            if calm != oldValue {
                if calm { cancelCurl() }
                #if os(iOS)
                if calm { cancelCover() }
                syncScrollMode()
                #endif
            }
        }
    }
    /// Horizontal pagination animation: slide, cover (with edge shadow), curl (realistic page turn), or none (instant).
    var pageTurn: PageTurn = PageTurnPrefs.current {
        didSet {
            if pageTurn != oldValue {
                cancelCurl()
                #if os(iOS)
                cancelCover()
                syncScrollMode()
                #endif
            }
        }
    }
    var isReadingAloud = false

    var reduceMotion: Bool {
        #if os(iOS)
        calm || pageTurn == .none || UIAccessibility.isReduceMotionEnabled
        #else
        calm || pageTurn == .none || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    #if os(iOS)
    private var useCover: Bool {
        !calm && mode == .paginated && pageTurn == .cover && !UIAccessibility.isReduceMotionEnabled
    }

    private var useVerticalPan: Bool {
        isVertical && mode == .paginated
    }

    private var useCustomHorizontalPan: Bool {
        useCover || useVerticalPan
    }

    private var useCurl: Bool {
        !isVertical && !calm && mode == .paginated && pageTurn == .curl && !UIAccessibility.isReduceMotionEnabled
    }

    private var nativeScrollEnabled: Bool {
        mode != .paginated || (!holding && !useCustomHorizontalPan && !useCurl)
    }

    private func pageOffset(for page: Int) -> CGPoint {
        isVertical
            ? CGPoint(x: 0, y: CGFloat(page) * bounds.height)
            : CGPoint(x: CGFloat(page) * bounds.width, y: 0)
    }

    private func syncScrollMode() {
        let customPan = useCustomHorizontalPan || useCurl
        let enableNativeScroll = mode != .paginated || (!holding && !customPan)
        outer.isScrollEnabled = mode == .paginated && !holding && !customPan
        for page in slots + spare {
            page.webView.scrollView.isScrollEnabled = enableNativeScroll
        }
        coverPan.isEnabled = useCustomHorizontalPan && !holding
        curlPan.isEnabled = useCurl && !holding
    }
    #endif

    /// Shows `section` with `target` in view: a turn when it is a neighbour, a jump otherwise.
    func show(section: UInt32, target: SectionPage.Target, animated: Bool) {
        guard let current else { return open(section: section, target: target) }
        if current.section == section {
            // A page turn: the position becomes the page's, as after any other.
            if case .sentence(let s, _) = target, let layout = current.layout {
                turn(to: layout.page(of: s), animated: animated)
            } else {
                Task {
                    await current.go(to: target, animated: false)
                    moved()
                }
            }
            return
        }
        guard let i = slots.firstIndex(where: { $0 === current }),
              let j = slots.firstIndex(where: { $0.section == section }), abs(i - j) == 1, slots[j].isReady
        else { return open(section: section, target: target) }
        let neighbour = slots[j]
        Task {
            await neighbour.go(to: target, animated: false)
            // The slots can have changed meanwhile.
            guard neighbour.section == section, let j = slots.firstIndex(where: { $0 === neighbour }) else {
                return open(section: section, target: target)
            }
            pin(section: section, target: target)
            move(toSlot: j, animated: animated)
        }
    }

    /// Turns one page; at a section's first or last page, into the neighbouring section.
    func turn(forward: Bool, silent: Bool = false) {
        guard let current, let layout = current.layout else { return }
        let animated = !reduceMotion
        #if os(iOS)
        if mode == .scrolled {
            let scroll = current.webView.scrollView
            let step = scroll.bounds.height * 0.85
            let maxY = max(0, scroll.contentSize.height - scroll.bounds.height)
            let y = scroll.contentOffset.y
            if (forward && y < maxY - 1) || (!forward && y > 1) {
                pendingTurn = 0
                scroll.setContentOffset(CGPoint(x: 0, y: min(maxY, max(0, y + (forward ? step : -step)))), animated: animated)
                return
            }
        } else {
            if useCustomHorizontalPan {
                if isVertical && reduceMotion {
                    let target = current.page + (forward ? 1 : -1)
                    if target >= 0 && target < layout.pageCount {
                        pendingTurn = 0
                        turn(to: target, animated: false)
                        if !silent { playManualTurnSound() }
                        return
                    }
                } else {
                    if coverActive && coverAnimating {
                        coverAnimationID &+= 1
                        coverAnimating = false
                        finishCover(commit: coverCommitting)
                    }
                    if beginCover(forward: forward) {
                        pendingTurn = 0
                        settleCover(commit: true, velocity: 0)
                    } else if let cur = self.current, let l = cur.layout,
                              let idx = slots.firstIndex(where: { $0 === cur }) {
                        let nextPage = cur.page + (forward ? 1 : -1)
                        if nextPage < 0 || nextPage >= l.pageCount {
                            let j = forward ? idx + 1 : idx - 1
                            if slots.indices.contains(j), !slots[j].isReady {
                                pendingTurn = forward ? 1 : -1
                            }
                        }
                    }
                    return
                }
            }
            if useCurl {
                if curlActive && curlAnimating {
                    finishCurl(commit: curlCommitting)
                }
                if beginCurl(forward: forward, corner: .bottomRight, isTap: true) {
                    pendingTurn = 0
                    settleCurl(commit: true, velocity: 0)
                } else if let cur = self.current, let l = cur.layout,
                          let idx = slots.firstIndex(where: { $0 === cur }) {
                    let nextPage = cur.page + (forward ? 1 : -1)
                    if nextPage < 0 || nextPage >= l.pageCount {
                        let j = forward ? idx + 1 : idx - 1
                        if slots.indices.contains(j), !slots[j].isReady {
                            pendingTurn = forward ? 1 : -1
                        }
                    }
                }
                return
            }
            let target = current.page + (forward ? 1 : -1)
            if target >= 0 && target < layout.pageCount {
                pendingTurn = 0
                turn(to: target, animated: animated)
                if !silent { playManualTurnSound() }
                return
            }
        }
        guard let i = slots.firstIndex(where: { $0 === current }) else { return }
        let j = forward ? i + 1 : i - 1
        guard slots.indices.contains(j) else {
            pendingTurn = 0
            if forward && mode == .scrolled { delegate?.pagerReachedBookEnd(self) }
            return
        }
        guard slots[j].isReady else {
            pendingTurn = forward ? 1 : -1
            return
        }
        pendingTurn = 0
        move(toSlot: j, animated: animated, snapEdge: true)
        if !silent { playManualTurnSound() }
        #else
        let generation = current.generation
        let wantCover = mode == .paginated && pageTurn == .cover && !reduceMotion
        let wantVerticalSlide = isVertical && mode == .paginated && !wantCover && !reduceMotion
        let wantCurl = !isVertical && mode == .paginated && pageTurn == .curl && !reduceMotion
        if wantCurl {
            turnWithMacCurl(forward: forward, current: current, layout: layout, generation: generation)
            return
        }
        Task {
            let call = forward ? "yy.nextPage(a)" : "yy.prevPage(a)"
            let jsAnimate = animated && !wantCover && !isVertical
            // The page it turned to, or -1 at the section's edge.
            guard let landed = await current.ask("\(call) ? yy.currentPage() : -1", ["a": jsAnimate]) as? Int,
                  current === self.current, current.generation == generation
            else { return }
            if landed >= 0 {
                if wantCover {
                    applyMacCoverTransition(forward: forward)
                } else if wantVerticalSlide {
                    applyMacVerticalSlideTransition(forward: forward)
                }
                current.page = min(landed, layout.pageCount - 1)
                if !silent { playManualTurnSound() }
                moved()
                return
            }
            guard let i = slots.firstIndex(where: { $0 === current }) else { return }
            let j = forward ? i + 1 : i - 1
            guard slots.indices.contains(j) else {
                if forward && mode == .scrolled { delegate?.pagerReachedBookEnd(self) }
                return
            }
            guard slots[j].isReady else { return }
            if wantCover {
                applyMacCoverTransition(forward: forward)
            } else if wantVerticalSlide {
                applyMacVerticalSlideTransition(forward: forward)
            }
            move(toSlot: j, animated: jsAnimate, snapEdge: true)
            if !silent { playManualTurnSound() }
        }
        #endif
    }

    private func playManualTurnSound() {
        #if os(iOS)
        PageTurnHaptics.shared.trigger()
        #endif
        guard !isReadingAloud else { return }
        PageTurnSound.shared.play()
    }

    #if os(macOS)
    private func applyMacCoverTransition(forward: Bool) {
        let tr = CATransition()
        tr.duration = YYDuration.standard
        tr.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        tr.type = forward ? .reveal : .moveIn
        if isVertical {
            tr.subtype = forward ? .fromLeft : .fromRight
        } else {
            tr.subtype = forward ? .fromRight : .fromLeft
        }
        layer?.add(tr, forKey: "yyCoverTurn")
    }

    private func applyMacVerticalSlideTransition(forward: Bool) {
        let tr = CATransition()
        tr.duration = YYDuration.standard
        tr.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        tr.type = .push
        tr.subtype = forward ? .fromLeft : .fromRight
        layer?.add(tr, forKey: "yyVerticalSlideTurn")
    }
    #endif

    /// Turns to a page of the current section.
    func turn(to page: Int, animated: Bool) {
        guard let current, let layout = current.layout else { return }
        let page = min(max(page, 0), layout.pageCount - 1)
        guard page != current.page else { return }
        #if os(iOS)
        if mode == .paginated {
            if isVertical && animated && !reduceMotion && abs(page - current.page) == 1 {
                turn(forward: page > current.page)
                return
            }
            current.page = page
            current.webView.scrollView.setContentOffset(pageOffset(for: page), animated: animated && !isVertical)
            if !animated || isVertical { moved() }
            return
        }
        #endif
        Task {
            await current.go(to: .page(page), animated: animated && !isVertical)
            moved()
        }
    }

    private func move(toSlot j: Int, animated: Bool, snapEdge: Bool = false) {
        #if os(iOS)
        guard let i = slots.firstIndex(where: { $0 === current }) else { return }
        if mode == .scrolled {
            crossVertically(toSlot: j, forward: j > i, pullOffset: 0, animated: animated, snapEdge: snapEdge)
            return
        }
        outerMayMove = (j > i, j < i)
        if animated {
            outer.setContentOffset(CGPoint(x: CGFloat(j) * bounds.width, y: 0), animated: true)
        } else {
            outer.contentOffset = CGPoint(x: CGFloat(j) * bounds.width, y: 0)
            settle()
        }
        #else
        if mode == .scrolled, let i = slots.firstIndex(where: { $0 === current }) {
            crossVerticallyMac(toSlot: j, forward: j > i, animated: animated, snapEdge: snapEdge)
            return
        }
        let page = slots[j]
        current = page
        show(page)
        loadNeighbours()
        moved()
        #endif
    }

    // MARK: The ink line

    private struct Ink {
        var section: UInt32
        var sentence: Int
        var durationMs: Double
        var elapsedMs: Double
        var playing: Bool
        /// 逐词跟读: [character, ms] pairs, laid end to end.
        var words: [Double]?
        var at = Date()
    }

    private var activeInk: Ink?

    /// True while step-by-sentence listening is enabled: mouse clicks on sentences post `tap` at once (0ms).
    var stepMode = false {
        didSet {
            if stepMode != oldValue {
                slots.forEach(sendStepMode)
            }
        }
    }

    private func sendStepMode(to page: SectionPage) {
        page.call("yy.setStepMode(on)", ["on": stepMode])
    }

    /// Draws the ink line under a sentence being read: `elapsedMs` of `durationMs` read so far.
    /// A section loaded later picks it up where it has got to.
    func setInk(section: UInt32, sentence: Int, durationMs: Double, elapsedMs: Double, playing: Bool, words: [Double]? = nil) {
        activeInk = Ink(section: section, sentence: sentence, durationMs: durationMs, elapsedMs: elapsedMs, playing: playing, words: words)
        invalidateCurlSnapshots()
        slots.forEach(sendInk)
    }

    func clearInk() {
        activeInk = nil
        invalidateCurlSnapshots()
        slots.forEach(sendInk)
    }

    private func sendInk(to page: SectionPage) {
        guard let ink = activeInk, page.section == ink.section else { return page.call("yy.setActive(null)") }
        let elapsed = ink.elapsedMs + (ink.playing ? Date().timeIntervalSince(ink.at) * 1000 : 0)
        var options: [String: Any] = ["durationMs": ink.durationMs, "elapsedMs": min(elapsed, ink.durationMs), "playing": ink.playing]
        options["words"] = ink.words ?? NSNull()
        page.call("yy.setActive(s, o)", ["s": ink.sentence, "o": options])
    }

    // MARK: 气泡模式

    /// The book's dialogue as bubbles.
    var bubbles = false {
        didSet {
            if bubbles != oldValue {
                invalidateCurlSnapshots()
                slots.forEach(sendBubbles)
            }
        }
    }

    /// Someone's side or name changed: draw the bubbles again.
    func bubblesChanged() {
        if bubbles {
            invalidateCurlSnapshots()
            slots.forEach(sendBubbles)
        }
    }

    /// The lines last drawn per section: a click on a bubble says which by its place in the list.
    private var bubbleLines: [UInt32: [BubbleLine]] = [:]

    @concurrent nonisolated private static func fetchBubbles(core: YuyueCore, bookID: String, section: UInt32) async -> [BubbleLine] {
        (try? core.sectionBubbles(bookId: bookID, section: section)) ?? []
    }

    private func sendBubbles(to page: SectionPage) {
        guard let section = page.section else { return }
        guard bubbles else { return page.call("yy.setBubbles(null)") }
        let core = self.core
        let bookID = self.bookID
        let gen = page.generation
        Task { [weak self, weak page] in
            let got = await Self.fetchBubbles(core: core, bookID: bookID, section: section)
            guard let self, let page, self.bubbles, page.section == section, page.generation == gen else { return }
            self.bubbleLines[section] = got
            let lines = got.map { l -> [String: Any] in
                var item: [String: Any] = [
                    "first": Int(l.first), "last": Int(l.last), "start": Int(l.start), "end": Int(l.end),
                    "who": l.who ?? NSNull(), "avatar": l.avatar, "color": l.color, "right": l.right,
                ]
                switch l.utteranceKind {
                case .innerThought:
                    item["utteranceKind"] = "inner_thought"
                    item["kindLabel"] = String(localized: "心里想")
                case .systemAnnounce:
                    item["utteranceKind"] = "system_announce"
                case .dialogue:
                    item["utteranceKind"] = "dialogue"
                }
                return item
            }
            page.call("yy.setBubbles(l)", ["l": lines])
        }
    }

    // MARK: 每章摘要

    func refreshChapterSummaries() {
        invalidateCurlSnapshots()
        slots.forEach(sendChapterSummary)
    }

    func refreshChapterSummary(section: UInt32) {
        invalidateCurlSnapshots()
        for page in slots where page.section == section {
            sendChapterSummary(to: page)
        }
    }

    private func sendChapterSummary(to page: SectionPage) {
        guard let section = page.section else { return }
        let state = chapterSummaryState?(section)
            ?? ChapterSummaryHeadnoteState(enabled: false, text: nil, loading: false, collapsed: false, error: nil)
        page.call("yy.setChapterSummary(s)", ["s": state.jsPayload])
    }

    // MARK: Highlights, search hits, selection

    private var marks: [Mark] = []
    /// 沉浸阅读 can leave the page without highlights for a while; they are only hidden.
    var marksHidden = false {
        didSet {
            if marksHidden != oldValue {
                invalidateCurlSnapshots()
                slots.forEach(sendMarks)
            }
        }
    }
    /// Marks made since the book was opened: shown even then, or a colour picked would leave
    /// nothing on the page.
    private var madeHere: Set<String> = []
    func keepShown(_ id: String) { madeHere.insert(id) }
    /// …and without 难词注释.
    var glossesHidden = false {
        didSet {
            if glossesHidden != oldValue {
                invalidateCurlSnapshots()
                slots.forEach(sendGlosses)
            }
        }
    }
    private var hits: (query: String, current: SearchHit?)?

    /// The book's highlights; each section draws its own.
    func setMarks(_ marks: [Mark]) {
        self.marks = marks
        invalidateCurlSnapshots()
        slots.forEach(sendMarks)
    }

    /// Shows or hides draggable start/end handles on the active highlight.
    func setActiveMark(_ id: String?, pulse: Bool = false) {
        if let id {
            current?.call("yy.setActiveMark(id, pulse)", ["id": id, "pulse": pulse])
        } else {
            for page in slots { page.call("yy.setActiveMark(null)") }
        }
    }

    /// Expands a highlight's range to cover its full sentence(s).
    func expandMarkToSentence(_ id: String) {
        current?.call("yy.expandMarkToSentence(id)", ["id": id])
    }

    private var colorLayersRevision = 0

    /// Recomputes and applies 着色规则 layers to all mounted sections without reloading HTML.
    func refreshColorLayers() {
        colorLayersRevision += 1
        invalidateCurlSnapshots()
        slots.forEach(sendColorLayers)
    }

    @concurrent nonisolated private static func fetchColorLayers(core: YuyueCore, bookID: String, section: UInt32) async -> [SectionColorLayer] {
        (try? core.sectionColorLayers(bookId: bookID, section: section)) ?? []
    }

    private func sendColorLayers(to page: SectionPage) {
        guard let section = page.section else { return }
        let core = self.core
        let bookID = self.bookID
        let gen = page.generation
        let rev = colorLayersRevision
        Task { [weak self, weak page] in
            let layers = await Self.fetchColorLayers(core: core, bookID: bookID, section: section)
            guard let self, let page, page.section == section, page.generation == gen, rev == self.colorLayersRevision else { return }
            let payload: [[String: Any]] = layers.map { layer in
                [
                    "id": layer.ruleId,
                    "lightColor": layer.lightColor,
                    "darkColor": layer.darkColor,
                    "lightBg": layer.lightBg,
                    "darkBg": layer.darkBg,
                    "style": layer.style.css,
                    "priority": Int(layer.priority),
                    "spans": layer.spans.map { sp in
                        [
                            "start": ["s": Int(sp.startSentence), "o": Int(sp.startOffset)],
                            "end": ["s": Int(sp.endSentence), "o": Int(sp.endOffset)],
                        ]
                    },
                ]
            }
            page.call("yy.setColorLayers(c)", ["c": payload])
        }
    }

    /// Marks where `query` turns up; `current` in the solid colour. nil clears.
    func setHits(query: String?, current: SearchHit?) {
        hits = query.map { ($0, current) }
        invalidateCurlSnapshots()
        slots.forEach(sendHits)
    }

    /// 书伴's 出处: exact span or fallback sentence washed in the accent until cleared.
    private var source: Position?
    private var sourceSpan: TextSpan?

    func setSource(_ position: Position?) {
        sourceSpan = nil
        source = position
        invalidateCurlSnapshots()
        slots.forEach(sendSource)
    }

    func setSourceSpan(_ span: TextSpan?) {
        sourceSpan = span
        source = span.map { Position(section: $0.section, sentence: $0.start.sentence) }
        invalidateCurlSnapshots()
        slots.forEach(sendSource)
    }

    private func sendSource(to page: SectionPage) {
        if let span = sourceSpan, page.section == span.section {
            page.call(
                "yy.setSourceSpan(a, b)",
                [
                    "a": ["s": Int(span.start.sentence), "o": Int(span.start.offset)],
                    "b": ["s": Int(span.end.sentence), "o": Int(span.end.offset)],
                ]
            )
            return
        }
        guard let source, page.section == source.section else { return page.call("yy.setSource(null)") }
        page.call("yy.setSource(s)", ["s": Int(source.sentence)])
    }

    private func sendMarks(to page: SectionPage) {
        guard let section = page.section else { return }
        let list: [[String: Any]] = marks.filter { $0.section == section && (!marksHidden || madeHere.contains($0.id)) }.map { m in
            ["id": m.id,
             "start": ["s": Int(m.start.sentence), "o": Int(m.start.offset)],
             "end": ["s": Int(m.end.sentence), "o": Int(m.end.offset)],
             "style": m.style.css,
             "note": m.note != nil]
        }
        page.call("yy.setMarks(m)", ["m": list])
    }

    private func sendHits(to page: SectionPage) {
        guard let hits, page.section != nil else { return page.call("yy.setHits(null)") }
        var current: Any = NSNull()
        if let hit = hits.current, hit.section == page.section {
            current = ["s": Int(hit.sentence), "nth": Int(hit.nth)]
        }
        page.call("yy.setHits(q, c)", ["q": hits.query, "c": current])
    }

    func clearSelection() {
        current?.call("yy.clearSelection()")
        #if os(iOS)
        holdStill(false)
        #endif
    }

    #if os(iOS)
    /// While words are chosen in paginated mode the page stays put: dragging a handle near the
    /// edge would otherwise turn it. Releasing the hold always restores scrolling even if the
    /// layout mode changed while text was selected.
    private func holdStill(_ on: Bool) {
        if on {
            guard mode == .paginated else { return }
            holding = true
            syncScrollMode()
        } else {
            holding = false
            syncScrollMode()
        }
    }
    #endif

    // MARK: 外文原著

    /// Clicks on words look them up (点词).
    var lookup = false {
        didSet { if lookup != oldValue { slots.forEach(sendForeign) } }
    }
    /// 生词: dotted wherever they turn up.
    private var vocab: [String] = []
    /// The word being looked up.
    private var looking: (section: UInt32, start: ReaderMessage.Point, end: ReaderMessage.Point)?
    /// 译: translates whole paragraphs; the answers are kept per section.
    var translator: ((UInt32, [String], @escaping ([String?], String) -> Void) async -> (texts: [String?], lang: String))?
    var onTranslateStart: ((UInt32) -> Void)?
    var onTranslateFinish: ((UInt32) -> Void)?
    var onTranslateEmpty: ((UInt32) -> Void)?
    var onTranslateFailed: (() -> Void)?
    private(set) var translating = false
    private(set) var translationOnly = false
    private var translated: [UInt32: [[String: Any]]] = [:]
    private var inFlight: Set<UInt32> = []
    private var translateTasks: [UInt32: Task<Void, Never>] = [:]
    private var translateGeneration: UInt64 = 0

    /// 难词注释: the harder words of a section and their meanings, from the core.
    var glosser: ((UInt32) async -> [[String: String]])?
    private var glossed: [UInt32: [[String: String]]] = [:]
    private var glossing: Set<UInt32> = []
    private var glossRevision = 0

    func displayedGloss(for word: String, section: UInt32) -> String? {
        guard !glossesHidden else { return nil }
        let form = word.lowercased().replacingOccurrences(of: "’", with: "'")
        return glossed[section]?.first { $0["form"] == form }?["gloss"]
    }

    /// The level or the 生词本 changed: work the meanings out again.
    func refreshGlosses() {
        guard glosser != nil else { return }
        glossRevision += 1
        glossed = [:]
        glossing = []
        slots.forEach(sendGlosses)
    }

    private func sendGlosses(to page: SectionPage) {
        guard let section = page.section, let glosser else { return }
        let glossStyle: [String: Any] = [
            "glossSize": (ForeignPrefs.glossSizeCSS as Any?) ?? NSNull(),
            "glossColors": (ForeignPrefs.glossColorsCSS as Any?) ?? NSNull(),
        ]
        page.call("yy.applySettings(s)", ["s": glossStyle])
        if glossesHidden { return page.call("yy.setGlosses(null)") }
        if let cached = glossed[section] {
            return page.call("yy.setGlosses(g)", ["g": cached])
        }
        guard glossing.insert(section).inserted else { return }
        let rev = glossRevision
        Task { [weak self] in
            let list = await glosser(section)
            guard let self, rev == self.glossRevision else { return }
            self.glossing.remove(section)
            self.glossed[section] = list
            guard !self.glossesHidden else { return }
            for slot in self.slots where slot.section == section {
                slot.call("yy.setGlosses(g)", ["g": list])
            }
        }
    }

    func setVocab(_ words: [String]) {
        guard words != vocab else { return }
        vocab = words
        for page in slots where page.section != nil { page.call("yy.setVocab(w)", ["w": words]) }
    }

    func setLooking(section: UInt32, start: ReaderMessage.Point, end: ReaderMessage.Point) {
        looking = (section, start, end)
        slots.forEach(sendLooking)
    }

    func clearLooking() {
        guard looking != nil else { return }
        looking = nil
        slots.forEach(sendLooking)
    }

    /// 有声书: an amber margin bar beside paragraphs of sentences first…last when the recording
    /// isn't aligned sentence-by-sentence (`SyncBy.spread`).
    private var flag: (section: UInt32, first: Int, last: Int)?

    func setFlag(section: UInt32, first: Int, last: Int) {
        if let flag, flag == (section, first, last) { return }
        flag = (section, first, last)
        invalidateCurlSnapshots()
        slots.forEach(sendFlag)
    }

    func clearFlag() {
        guard flag != nil else { return }
        flag = nil
        invalidateCurlSnapshots()
        slots.forEach(sendFlag)
    }

    private func sendFlag(to page: SectionPage) {
        guard page.section != nil else { return }
        guard let flag, page.section == flag.section else { return page.call("yy.setFlag(null)") }
        page.call("yy.setFlag(a, b)", ["a": flag.first, "b": flag.last])
    }

    /// 有声书: by section, the sentences the recording doesn't read, shown a shade lighter.
    private var unread: [UInt32: [Int]] = [:]

    func setUnread(_ all: [UInt32: [Int]]) {
        guard all != unread else { return }
        unread = all
        slots.forEach(sendUnread)
    }

    private func sendUnread(to page: SectionPage) {
        guard let section = page.section else { return }
        guard let list = unread[section], !list.isEmpty else { return page.call("yy.setUnread(null)") }
        page.call("yy.setUnread(l, t)", ["l": list, "t": String(localized: "录音略过")])
    }

    /// 译 on or off, and whether to hide original source paragraphs (仅译文).
    func setTranslating(_ on: Bool, only: Bool = false) {
        if on == translating, only == translationOnly {
            if on, let current, let section = current.section, translated[section] == nil, !inFlight.contains(section) {
                translate(current)
            }
            return
        }
        invalidateCurlSnapshots()
        let wasOn = translating
        translating = on
        translationOnly = on ? only : false
        if on {
            if wasOn {
                // Already translated on screen: flip CSS mode instantly without re-fetching.
                for page in slots where page.section != nil {
                    page.call("yy.setTranslationOnly(o)", ["o": translationOnly])
                }
                if let current, current.section != nil, translated[current.section!] == nil {
                    translate(current)
                }
            } else if let current, current.section != nil {
                translate(current)
            }
        } else {
            translateGeneration &+= 1
            for t in translateTasks.values { t.cancel() }
            translateTasks.removeAll()
            inFlight.removeAll()
            for page in slots where page.section != nil { page.call("yy.setTranslations(null)") }
        }
    }

    /// Drops in-memory rendered translations so switching engines or target language re-fetches.
    func clearTranslations() {
        translateGeneration &+= 1
        for t in translateTasks.values { t.cancel() }
        translateTasks.removeAll()
        translated.removeAll()
        inFlight.removeAll()
    }

    private func sendForeign(to page: SectionPage) {
        guard page.section != nil else { return }
        page.call("yy.setLookup(on, tr, trLookup)", ["on": lookup, "tr": lookup, "trLookup": true])
        if !vocab.isEmpty { page.call("yy.setVocab(w)", ["w": vocab]) }
        sendGlosses(to: page)
        sendLooking(to: page)
        sendFlag(to: page)
        sendUnread(to: page)
        if translating, page === current { translate(page) }
    }

    private func sendLooking(to page: SectionPage) {
        guard let looking, page.section == looking.section else { return page.call("yy.setLooking(null, null)") }
        var a: [String: Any] = ["s": looking.start.s, "o": looking.start.o]
        var b: [String: Any] = ["s": looking.end.s, "o": looking.end.o]
        if let tr = looking.start.tr { a["tr"] = tr }
        if let tr = looking.end.tr { b["tr"] = tr }
        page.call("yy.setLooking(a, b)", ["a": a, "b": b])
    }

    private func translate(_ page: SectionPage) {
        guard let section = page.section else { return }
        if let done = translated[section] {
            page.call("yy.setTranslations(t, o)", ["t": done, "o": translationOnly])
            onTranslateFinish?(section)
            return
        }
        guard !inFlight.contains(section) else { return }
        inFlight.insert(section)
        onTranslateStart?(section)
        let gen = translateGeneration
        let anchorSentence = (position?.section == section) ? Int(position?.sentence ?? 0) : 0
        translateTasks[section]?.cancel()
        translateTasks[section] = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.translateGeneration == gen {
                    self.inFlight.remove(section)
                    self.translateTasks.removeValue(forKey: section)
                    self.onTranslateFinish?(section)
                }
            }
            guard let translator = self.translator,
                  let list = await page.ask("yy.paragraphs()") as? [[String: Any]] else { return }
            guard self.translateGeneration == gen, !Task.isCancelled else { return }
            guard !list.isEmpty else {
                if self.translating, page === self.current { self.onTranslateEmpty?(section) }
                return
            }

            // Prioritize paragraphs at/after the reader's current visible sentence so the active page
            // receives translations in the very first batch instead of waiting for earlier pages.
            let pivot = list.firstIndex { (($0["last"] as? NSNumber)?.intValue ?? 0) >= anchorSentence } ?? 0
            let orderedIndices = Array(pivot ..< list.count) + Array(0 ..< pivot)
            let orderedTexts = orderedIndices.map { list[$0]["text"] as? String ?? "" }

            func buildItems(_ outputs: [String?], lang: String) -> [[String: Any]] {
                var byOrigIdx: [(Int, [String: Any])] = []
                byOrigIdx.reserveCapacity(orderedIndices.count)
                for (ordPos, origIdx) in orderedIndices.enumerated() where ordPos < outputs.count {
                    if let t = outputs[ordPos], !t.isEmpty, let last = list[origIdx]["last"] {
                        byOrigIdx.append((origIdx, ["last": last, "text": t, "lang": lang]))
                    }
                }
                byOrigIdx.sort { $0.0 < $1.0 }
                return byOrigIdx.map(\.1)
            }

            let (out, lang) = await translator(section, orderedTexts) { [weak self] partial, partialLang in
                guard let self, self.translateGeneration == gen, self.translating, page.section == section else { return }
                let partialItems = buildItems(partial, lang: partialLang)
                guard !partialItems.isEmpty else { return }
                page.call("yy.setTranslations(t, o)", ["t": partialItems, "o": self.translationOnly])
            }
            guard self.translateGeneration == gen, !Task.isCancelled else { return }
            let items = buildItems(out, lang: lang)
            guard !items.isEmpty else {
                if self.translating, page === self.current { self.onTranslateFailed?() }
                return
            }
            self.translated[section] = items
            if self.translating, page.section == section {
                page.call("yy.setTranslations(t, o)", ["t": items, "o": self.translationOnly])
            }
        }
    }

    /// Selects a highlight's text on the page, to show which one a card is about.
    func select(_ mark: Mark) {
        let start: [String: Any] = ["s": Int(mark.start.sentence), "o": Int(mark.start.offset)]
        let end: [String: Any] = ["s": Int(mark.end.sentence), "o": Int(mark.end.offset)]
        current?.call("yy.select(a, b)", ["a": start, "b": end])
    }

    /// Where a highlight is drawn on the current page, in the pager's coordinates.
    func rect(of mark: Mark) async -> CGRect? {
        guard let current, current.section == mark.section,
              let r = await current.ask("yy.markRect(id)", ["id": mark.id]) as? [String: Any],
              let x = (r["x"] as? NSNumber)?.doubleValue, let y = (r["y"] as? NSNumber)?.doubleValue,
              let w = (r["width"] as? NSNumber)?.doubleValue, let h = (r["height"] as? NSNumber)?.doubleValue
        else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: Settings and geometry

    /// Sends reader settings (contract §4) to the loaded sections, together with the page
    /// geometry, which may depend on them. Sections loaded later get both from the core.
    func apply(settings: [String: Any]) {
        invalidateCurlSnapshots()
        let g = geometry()
        appliedGeometry = g
        if bounds.width > 0 {
            let cols = Int(g.columns)
            let margin = g.margin
            DispatchQueue.main.async { [weak self] in
                self?.onGeometryChanged?(cols, margin)
            }
        }
        // The pager's effective mode can temporarily differ from ReaderSettings.mode.
        let all = settings.merging(layoutSettings(for: g)) { $1 }
        for page in slots {
            page.call("yy.applySettings(s)", ["s": all])
            if mode == .scrolled, page === current { syncContinuousNeighbors(for: page) }
        }
    }

    private func layoutSettings(for g: PageGeometry) -> [String: Any] {
        ["mode": mode == .scrolled ? "scrolled" : "paginated",
         "margin": g.margin, "marginShift": g.marginShift, "top": g.top, "bottom": g.bottom, "cols": Int(g.columns),
         "paging": g.paging == .native ? "native" : "snap", "motion": g.reducedMotion ? "reduced" : "full",
         "eink": EInk.on, "einkGray": EInk.grayscaleImages]
    }

    /// Notifies SwiftUI chrome whenever effective column count or outer side margin updates.
    var onGeometryChanged: ((Int, Double) -> Void)? {
        didSet {
            guard bounds.width > 0 else { return }
            let g = appliedGeometry ?? geometry()
            let cols = Int(g.columns)
            let margin = g.margin
            DispatchQueue.main.async { [weak self] in
                self?.onGeometryChanged?(cols, margin)
            }
        }
    }

    /// The page geometry each device decides for itself (`PageGeometry`).
    /// 单页 / 双页: two pages side by side when the window is wide enough for them.
    var prefersTwoColumns = true {
        didSet { if prefersTwoColumns != oldValue { geometryChanged() } }
    }
    /// 播客: an episode's script is a chat, one host on the left and one on the right; two
    /// pages side by side would halve each bubble's width and lose that. Always one column.
    var chat = false {
        didSet { if chat != oldValue { geometryChanged() } }
    }

    #if os(iOS)
    /// iPhone Duo's inner display (an iPhone at regular width): pages open as a book, two side by
    /// side with a 64 pt gutter between them, the read-along bar under the right one.
    var spread = false {
        didSet { if spread != oldValue { geometryChanged() } }
    }
    /// Half folded: the fold, in the pager's coordinates. No text runs into it.
    var fold: CGRect? {
        didSet { if fold != oldValue { geometryChanged() } }
    }
    /// The spread's gutter is twice the margin (reader.css: column-gap = 2 × --yy-margin).
    static let spreadMargin = 32.0
    /// Under the spread's pages: the read-along bar 24 pt above the safe area, and the page
    /// numbers below it; the text stops above both.
    static let spreadBottom = 90.0
    #endif

    /// Decides whether the reader lays out one column or two for the given viewport size.
    /// On iOS, two columns require landscape (`width > height`) unless iPhone Duo's `spread` is active,
    /// so portrait iPads (e.g. 13" at 1032 pt wide) stay one centred column.
    nonisolated static func columnCount(
        width: Double,
        height: Double,
        spread: Bool,
        prefersTwoColumns: Bool,
        chat: Bool,
        mode: LayoutMode,
        requireLandscape: Bool,
        vertical: Bool = false
    ) -> UInt8 {
        if vertical { return 1 }
        let book = spread && !chat && mode == .paginated
        let wideEnough = width >= 880 && (!requireLandscape || width > height)
        return book || (prefersTwoColumns && !chat && wideEnough && mode == .paginated) ? 2 : 1
    }

    /// Side margin matching `reader.css` (`column-gap = 2 × --yy-margin`, pitch `W / cols`).
    /// At `bodyWidth = 0.5` (适中), keeps single-column lines around 46 chars (24 pt on phone,
    /// 40 pt minimum on wider screens) and each spread column around 31 chars; `1.0` (窄) widens
    /// text to the minimum margin, and `0.0` (宽) adds wider margins / shorter lines.
    nonisolated static func sideMargin(
        width: Double,
        fontSize: Double,
        columns: UInt8,
        bodyWidth: Double = 0.5
    ) -> Double {
        let cols = max(1, Int(columns))
        let bw = min(1.0, max(0.0, bodyWidth))
        let minMargin: Double = if cols == 2 {
            max(16.0, 40.0 + (0.5 - bw) * 24.0)
        } else {
            width < 500 ? (36.0 - 24.0 * bw) : (56.0 - 32.0 * bw)
        }
        if bw >= 0.99 { return minMargin.rounded() }
        let defaultChars = cols == 2 ? 31.0 : 46.0
        let narrowChars = cols == 2 ? 24.0 : 34.0
        let wideChars = cols == 2 ? 46.0 : 62.0
        let chars = if bw <= 0.5 {
            narrowChars + (bw / 0.5) * (defaultChars - narrowChars)
        } else {
            defaultChars + ((bw - 0.5) / 0.5) * (wideChars - defaultChars)
        }
        let measure = fontSize * chars
        return max(minMargin, (width / Double(cols) - measure) / 2).rounded()
    }

    func geometry() -> PageGeometry {
        let width = Double(bounds.width)
        let height = Double(bounds.height)
        #if os(iOS)
        let book = spread && !chat && !isVertical && mode == .paginated
        let columns = Self.columnCount(
            width: width, height: height, spread: spread,
            prefersTwoColumns: prefersTwoColumns, chat: chat, mode: mode, requireLandscape: true,
            vertical: isVertical
        )
        #else
        let book = false
        let columns = Self.columnCount(
            width: width, height: height, spread: false,
            prefersTwoColumns: prefersTwoColumns, chat: chat, mode: mode, requireLandscape: false,
            vertical: isVertical
        )
        #endif
        let bw = min(1.0, max(0.0, bodyWidth))
        let chars = if bw <= 0.5 {
            24.0 + (bw / 0.5) * (31.0 - 24.0)
        } else {
            31.0 + ((bw - 0.5) / 0.5) * (46.0 - 31.0)
        }
        let measure = fontSize * chars
        #if os(iOS)
        let margin: Double
        if book {
            margin = spreadMargin(width: width, measure: measure)
        } else if spread, mode == .scrolled {
            // Scrolling on the inner display: one column, centred.
            let minMargin = 56.0 - 32.0 * bw
            margin = (bw >= 0.99 ? minMargin : max(minMargin, (width - min(measure, 640)) / 2)).rounded()
        } else {
            margin = Self.sideMargin(width: width, fontSize: fontSize, columns: columns, bodyWidth: bodyWidth)
        }
        let top = Double(safeAreaInsets.top) + 28
        let extraBottom: Double = book ? Self.spreadBottom : (mode == .scrolled ? 68 : 44)
        let bottom = Double(safeAreaInsets.bottom) + extraBottom
        let paging = Paging.native
        #else
        let margin = Self.sideMargin(width: width, fontSize: fontSize, columns: columns, bodyWidth: bodyWidth)
        // The reading capsule floats over the bottom of the page.
        let top = 40.0
        let bottom = 96.0
        let paging = Paging.snap
        #endif
        let page = PageGeometry(paging: paging, margin: margin, top: top.rounded(), bottom: bottom.rounded(), columns: columns, reducedMotion: reduceMotion)
        #if os(iOS)
        let floor = book ? spreadMargin(width: width, measure: width) : 0
        #else
        let floor = 0.0
        #endif
        return resolveReaderGeometry(page: page, insets: readerInsets, width: width, height: height, sideFloor: floor)
    }


    #if os(iOS)
    /// A book's spread: 32 at the outer edges (adjusted by `bodyWidth`), 64 between the pages,
    /// and no line longer than 560 pt at balanced width. Half folded, each page's text stops
    /// 16 pt short of the fold. The margin is the only knob: the columns' gap is always twice it,
    /// so pages stay a whole screen apart.
    private func spreadMargin(width: Double, measure: Double) -> Double {
        let bw = min(1.0, max(0.0, bodyWidth))
        let minMargin = max(16.0, Self.spreadMargin + (0.5 - bw) * 24.0)
        var margin = bw >= 0.99 ? minMargin : max(minMargin, (width / 2 - min(measure, 560)) / 2)
        if let fold, fold.width > 0, fold.height > fold.width {
            // The left page ends at width/2 - margin, the right one starts at width/2 + margin.
            margin = max(margin, width / 2 - Double(fold.minX) + 16, Double(fold.maxX) - width / 2 + 16)
        }
        return margin.rounded(.up)
    }
    #endif

    private func geometryChanged() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let g = geometry()
        guard g != appliedGeometry else { return }
        let first = appliedGeometry == nil
        appliedGeometry = g
        let cols = Int(g.columns)
        let margin = g.margin
        // Defer SwiftUI @Observable updates out of AppKit/UIKit's synchronous layout pass.
        DispatchQueue.main.async { [weak self] in
            self?.onGeometryChanged?(cols, margin)
        }
        if !first { apply(settings: [:]) }
    }

    /// The reader's `mode` itself arrives with the settings; this sets up the scrolling around it.
    private func modeChanged() {
        // The other mode shows the text from another start: the position is taken again from
        // what it shows, as the reader does.
        position = nil
        cancelCurl()
        invalidateCurlSnapshots()
        resetVerticalPull()
        #if os(iOS)
        cancelCover()
        holding = false
        for page in slots + spare { configure(page.webView.scrollView) }
        syncScrollMode()
        delegate?.pager(self, barsAway: false)
        #endif
    }

    private func neighbourSlot(for edge: PullEdge) -> (index: Int, page: SectionPage)? {
        guard let current, let i = slots.firstIndex(where: { $0 === current }) else { return nil }
        let j = edge == .next ? i + 1 : i - 1
        guard slots.indices.contains(j) else { return nil }
        return (j, slots[j])
    }

    private func cueText(edge: PullEdge, armed: Bool, hasTarget: Bool, targetSection: UInt32?) -> String {
        guard hasTarget else { return String(localized: "已是最后一章") }
        let title = targetSection.flatMap { chapterTitle?($0) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = edge == .next ? String(localized: "下一章") : String(localized: "上一章")
        let dest = (title?.isEmpty == false) ? title! : fallback
        let verb: String
        #if os(iOS)
        if edge == .next {
            verb = armed ? String(localized: "松手进入") : String(localized: "继续上拉")
        } else {
            verb = armed ? String(localized: "松手回到") : String(localized: "继续下拉")
        }
        #else
        if edge == .next {
            verb = armed ? String(localized: "松手进入") : String(localized: "继续向下")
        } else {
            verb = armed ? String(localized: "松手回到") : String(localized: "继续向上")
        }
        #endif
        return "\(verb) · \(dest)"
    }

    private func updatePullCueColors() {
        pullCue.applyColors(background: background, ink: ink, accent: accent)
    }

    private func resetVerticalPull() {
        verticalTransitioning = false
        pendingContinuousEdge = nil
        continuousSwitching = false
        continuousTarget = nil
        #if os(iOS)
        pullEdge = nil
        pullArmed = false
        for page in slots + spare {
            page.webView.transform = .identity
            page.webView.scrollView.isScrollEnabled = nativeScrollEnabled
        }
        hidePullCue(animated: false)
        #else
        macPull = MacPullState()
        macWheelEdge = nil
        macWheelAccum = 0
        macLastWheelY = -1
        macCueHideTask?.cancel()
        macCueHideTask = nil
        hidePullCue(animated: false)
        #endif
    }

    // MARK: Layout

    #if os(iOS)
    override func layoutSubviews() {
        super.layoutSubviews()
        if !verticalTransitioning && outer.frame != bounds {
            cancelCover()
            cancelCurl()
            invalidateCurlSnapshots()
            outer.frame = bounds
            curlView.frame = bounds
            arrange()
        } else if curlView.frame != bounds {
            curlView.frame = bounds
        }
        if let edge = pullEdge { layoutPullCue(edge: edge) }
        afterLayout()
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil { cancelCurl() }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        geometryChanged()
        if let edge = pullEdge { layoutPullCue(edge: edge) }
    }
    #else
    override func layout() {
        super.layout()
        for slot in slots where slot.webView.frame != bounds {
            slot.webView.frame = bounds
        }
        if revealCurtain.frame != bounds {
            revealCurtain.frame = bounds
        }
        if curlView.frame != bounds {
            cancelCurl()
            invalidateCurlSnapshots()
            curlView.frame = bounds
        }
        if let edge = macPull.edge ?? macWheelEdge, !pullCue.isHidden {
            layoutMacPullCue(edge: edge)
        }
        afterLayout()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateRevealCurtainAppearance()
    }

    private func updateRevealCurtainAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            revealCurtain.layer?.backgroundColor = background.cgColor
        }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        if newSuperview == nil { cancelCurl() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            updateRevealCurtainAppearance()
            needsLayout = true
            afterLayout()
            // The page keys work as soon as the book opens, without clicking into the page first.
            if let current {
                current.webView.needsLayout = true
                current.webView.needsDisplay = true
                window?.makeFirstResponder(current.webView)
            }
        }
    }
    #endif

    private func afterLayout() {
        #if os(macOS)
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        #else
        guard bounds.width > 0, bounds.height > 0 else { return }
        #endif
        geometryChanged()
        if let pendingOpen { open(section: pendingOpen.section, target: pendingOpen.target) }
    }

    private func arrange() {
        #if os(iOS)
        arranging = true
        defer { arranging = false }
        let w = bounds.width, h = bounds.height
        for (i, page) in slots.enumerated() {
            page.webView.transform = .identity
            page.webView.frame = CGRect(x: CGFloat(i) * w, y: 0, width: w, height: h)
            page.webView.isHidden = false
        }
        for page in spare {
            page.webView.transform = .identity
            page.webView.isHidden = true
        }
        outer.contentSize = CGSize(width: CGFloat(slots.count) * w, height: h)
        if let current, let i = slots.firstIndex(where: { $0 === current }) {
            outer.contentOffset = CGPoint(x: CGFloat(i) * w, y: 0)
        }
        syncScrollMode()
        #endif
    }

    private func show(_ page: SectionPage) {
        #if os(macOS)
        for slot in slots + spare where slot !== page { slot.webView.isHidden = true }
        page.webView.frame = bounds
        page.webView.isHidden = false
        if page.isReady { revealCurtain.isHidden = true }
        window?.makeFirstResponder(page.webView)
        #endif
    }

    #if os(macOS)
    /// Keys the window wants before the page turns, such as 1–4 for a highlight colour.
    var keyHandler: ((NSEvent) -> Bool)?
    /// What right-clicking the page offers.
    var menuItems: (() -> [NSMenuItem])?

    private func key(_ event: NSEvent) -> Bool {
        if keyHandler?(event) == true { return true }
        let store = ShortcutStore.shared
        if store.matches(event, actionID: "next_page") {
            let forward = (isVertical && store.chord(for: "next_page") == "right") ? false : true
            delegate?.pagerTurnedByHand(self)
            turn(forward: forward)
            return true
        }
        if store.matches(event, actionID: "prev_page") {
            let forward = (isVertical && store.chord(for: "prev_page") == "left") ? true : false
            delegate?.pagerTurnedByHand(self)
            turn(forward: forward)
            return true
        }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        let forward: Bool
        switch event.keyCode {
        case 123 where store.chord(for: "prev_page") == "left": forward = isVertical // ← (vertical RTL: next page; horizontal LTR: prev page)
        case 124 where store.chord(for: "next_page") == "right": forward = !isVertical // → (vertical RTL: prev page; horizontal LTR: next page)
        case 116: forward = false // page up
        case 121: forward = true // page down
        // Scrolling, ↑ and ↓ move by lines as anywhere else; the other keys move by a screen
        // and carry on into the next section at the end of this one.
        case 126 where mode == .paginated: forward = false // ↑
        case 125 where mode == .paginated: forward = true // ↓
        case 49 where store.chord(for: "toggle_play") == "space": forward = !event.modifierFlags.contains(.shift) // space
        default: return false
        }
        delegate?.pagerTurnedByHand(self)
        turn(forward: forward)
        return true
    }

    private func scrollMetrics(of page: SectionPage) async -> (y: CGFloat, maxY: CGFloat)? {
        guard let arr = await page.ask("[window.pageYOffset, Math.max(0, (document.scrollingElement || document.documentElement).scrollHeight - window.innerHeight)]") as? [Any],
              arr.count == 2,
              let y = (arr[0] as? NSNumber)?.doubleValue,
              let maxY = (arr[1] as? NSNumber)?.doubleValue
        else { return nil }
        return (CGFloat(y), CGFloat(maxY))
    }

    private func handleScrollWheel(_ event: NSEvent) {
        if isVertical, mode == .paginated, !verticalTransitioning, current != nil {
            guard event.momentumPhase.isEmpty else { return }
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            if event.phase == .began {
                macVerticalSwipeAccum = 0
                macVerticalSwipeFired = false
                return
            }
            if event.phase == .changed {
                guard !macVerticalSwipeFired, abs(dx) > abs(dy) * 1.2 else { return }
                macVerticalSwipeAccum += dx
                if abs(macVerticalSwipeAccum) >= 44 {
                    macVerticalSwipeFired = true
                    delegate?.pagerTurnedByHand(self)
                    // Natural horizontal swipe right (`dx > 0`) turns to the next page in RTL vertical mode.
                    turn(forward: macVerticalSwipeAccum > 0)
                }
                return
            }
            if event.phase == .ended || event.phase == .cancelled {
                macVerticalSwipeAccum = 0
                macVerticalSwipeFired = false
            }
            return
        }
        guard mode == .scrolled, !verticalTransitioning, let current else { return }
        // Ignore inertial momentum so a fast flick stops cleanly at the chapter boundary.
        guard event.momentumPhase.isEmpty else { return }
        let dy = event.scrollingDeltaY
        let dx = event.scrollingDeltaX
        if event.phase.isEmpty {
            // Stepped mouse wheel (no gesture phases).
            guard abs(dy) > 0, abs(dy) >= abs(dx) else { return }
            let forward = dy < 0
            let step = min(max(abs(dy), 16), 24)
            let gen = current.generation
            Task { [weak self] in
                guard let self, let metrics = await self.scrollMetrics(of: current),
                      self.current === current, current.generation == gen,
                      self.mode == .scrolled, !self.verticalTransitioning
                else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if self.macLastWheelY >= 0, abs(metrics.y - self.macLastWheelY) > 1 {
                    self.macLastWheelY = metrics.y
                    self.macLastWheelMovedAt = now
                    self.macWheelAccum = 0
                    self.macWheelEdge = nil
                    self.hidePullCue(animated: true)
                    return
                }
                self.macLastWheelY = metrics.y
                let atEdge = forward ? (metrics.maxY <= 1 || metrics.y >= metrics.maxY - 2) : (metrics.y <= 2)
                guard atEdge else {
                    self.macWheelAccum = 0
                    self.macWheelEdge = nil
                    self.hidePullCue(animated: true)
                    return
                }
                // Wait briefly after arriving at the edge so continuous wheel rolls stop there first.
                guard now - self.macLastWheelMovedAt >= 0.22 else { return }
                let edge: PullEdge = forward ? .next : .previous
                if self.hasContinuousNeighbor(for: edge) {
                    self.macWheelAccum = 0
                    self.macWheelEdge = nil
                    self.hidePullCue(animated: false)
                    return
                }
                let neighbour = self.neighbourSlot(for: edge)
                if edge == .previous && neighbour == nil { return }
                if self.macWheelEdge != edge || now - self.macLastWheelEdgeAt > 0.9 {
                    self.macWheelAccum = 0
                }
                self.macWheelEdge = edge
                self.macLastWheelEdgeAt = now
                self.macWheelAccum += step
                let hasTarget = neighbour != nil
                self.showMacPullCue(edge: edge, text: self.cueText(edge: edge, armed: false, hasTarget: hasTarget, targetSection: neighbour?.page.section), armed: false, showIcon: hasTarget)
                self.scheduleMacCueHide()
                if self.macWheelAccum >= 30, now - self.macLastCrossAt > 0.45 {
                    self.macWheelAccum = 0
                    self.macWheelEdge = nil
                    self.macLastCrossAt = now
                    self.hidePullCue(animated: false)
                    if let neighbour, neighbour.page.isReady {
                        self.delegate?.pagerTurnedByHand(self)
                        self.move(toSlot: neighbour.index, animated: !self.reduceMotion, snapEdge: true)
                    } else if edge == .next && neighbour == nil {
                        self.delegate?.pagerReachedBookEnd(self)
                    }
                }
            }
            return
        }

        // Trackpad / Magic Mouse two-finger scroll with explicit phases.
        if event.phase == .began {
            macCueHideTask?.cancel()
            macWheelEdge = nil
            macWheelAccum = 0
            let nextSession = macPull.session + 1
            macPull = MacPullState(session: nextSession)
            let gen = current.generation
            Task { [weak self] in
                guard let self, let metrics = await self.scrollMetrics(of: current),
                      self.macPull.session == nextSession,
                      self.current === current, current.generation == gen
                else { return }
                self.macPull.checked = true
                self.macPull.mayPrev = metrics.y <= 2
                self.macPull.mayNext = metrics.maxY <= 1 || metrics.y >= metrics.maxY - 2
            }
            return
        }

        if event.phase == .changed {
            guard macPull.checked, abs(dy) >= abs(dx) else { return }
            let threshold: CGFloat = 72
            if macPull.edge == nil {
                if dy < 0, macPull.mayNext {
                    macPull.edge = .next
                } else if dy > 0, macPull.mayPrev {
                    macPull.edge = .previous
                }
            }
            guard let edge = macPull.edge else { return }
            if hasContinuousNeighbor(for: edge) {
                macPull.armed = false
                hidePullCue(animated: false)
                return
            }
            let neighbour = neighbourSlot(for: edge)
            if edge == .previous && neighbour == nil { return }
            let delta = edge == .next ? -dy : dy
            macPull.accum = max(0, macPull.accum + delta)
            if macPull.accum <= 2 {
                macPull.armed = false
                hidePullCue(animated: true)
                return
            }
            let wasArmed = macPull.armed
            let armed = Self.isPullArmed(amount: macPull.accum, wasArmed: wasArmed, threshold: threshold)
            let hasTarget = neighbour != nil
            if armed && !wasArmed {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            macPull.armed = armed
            showMacPullCue(
                edge: edge,
                text: cueText(edge: edge, armed: armed && hasTarget, hasTarget: hasTarget, targetSection: neighbour?.page.section),
                armed: armed && hasTarget,
                showIcon: hasTarget
            )
            return
        }

        if event.phase == .ended {
            let state = macPull
            macPull = MacPullState(session: state.session + 1)
            hidePullCue(animated: true)
            guard state.armed, let edge = state.edge else { return }
            if let neighbour = neighbourSlot(for: edge), neighbour.page.isReady {
                delegate?.pagerTurnedByHand(self)
                move(toSlot: neighbour.index, animated: !reduceMotion, snapEdge: true)
            } else if edge == .next && neighbourSlot(for: .next) == nil {
                delegate?.pagerReachedBookEnd(self)
            }
            return
        }

        if event.phase == .cancelled {
            macPull = MacPullState(session: macPull.session + 1)
            hidePullCue(animated: true)
        }
    }

    private func showMacPullCue(edge: PullEdge, text: String, armed: Bool, showIcon: Bool) {
        pullCue.configure(text: text, edge: edge, armed: armed, showIcon: showIcon, animated: !reduceMotion)
        layoutMacPullCue(edge: edge)
        pullCue.isHidden = false
        if reduceMotion {
            pullCue.alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                pullCue.animator().alphaValue = 1
            }
        }
    }

    private func scheduleMacCueHide() {
        macCueHideTask?.cancel()
        macCueHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1000))
            guard !Task.isCancelled, let self else { return }
            self.macWheelEdge = nil
            self.macWheelAccum = 0
            self.hidePullCue(animated: true)
        }
    }

    private func hidePullCue(animated: Bool) {
        if !animated || reduceMotion {
            pullCue.alphaValue = 0
            pullCue.isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            pullCue.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.pullCue.alphaValue <= 0.01 else { return }
                self.pullCue.isHidden = true
            }
        })
    }

    private func layoutMacPullCue(edge: PullEdge) {
        let maxW = max(120, min(bounds.width - 48, 320))
        let size = pullCue.preferredSize(maxWidth: maxW)
        let x = ((bounds.width - size.width) / 2).rounded()
        // AppKit origin is bottom-left; clear the bottom reading capsule (96pt) or top bar (46pt).
        let y: CGFloat = edge == .next ? 92 : max(16, bounds.height - 46 - size.height)
        pullCue.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func crossVerticallyMac(toSlot j: Int, forward: Bool, animated: Bool, snapEdge: Bool) {
        guard !verticalTransitioning, let old = current, slots.indices.contains(j), slots[j].isReady else { return }
        let target = slots[j]
        hidePullCue(animated: false)
        if snapEdge {
            target.call("yy.scrollToSectionEdge(e)", ["e": forward ? "start" : "end"])
        }
        guard animated, !reduceMotion, bounds.height > 0 else {
            current = target
            show(target)
            loadNeighbours()
            moved()
            return
        }
        verticalTransitioning = true
        let h = bounds.height
        // AppKit bottom-up coordinates: next chapter rises from below (y = -h -> 0).
        target.webView.frame = bounds.offsetBy(dx: 0, dy: forward ? -h : h)
        target.webView.isHidden = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = YYDuration.standard
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            old.webView.animator().frame = self.bounds.offsetBy(dx: 0, dy: forward ? h : -h)
            target.webView.animator().frame = self.bounds
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.verticalTransitioning = false
                old.webView.frame = self.bounds
                guard self.current === old else { return }
                self.current = target
                self.show(target)
                self.loadNeighbours()
                self.moved()
            }
        })
    }
    #endif
}

extension SectionPage {
    func setBackground(_ color: PlatformColor) {
        #if os(iOS)
        webView.backgroundColor = color
        webView.scrollView.backgroundColor = color
        #else
        webView.underPageBackgroundColor = color
        #endif
    }
}

#if os(iOS)
/// Lets the sections' own scroll views track the same touch, so one swipe can turn the last
/// page of a section and carry on into the next.
final class SectionScrollView: UIScrollView, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g === panGestureRecognizer && other.view is UIScrollView && other.view !== self
    }
}

/// Minimal pill shown while pulling past a scrolled chapter's bottom or top edge.
private final class PullCueView: UIView {
    private let icon = UIImageView()
    private let label = UILabel()
    private var inkColor: UIColor = .label
    private var accentColor: UIColor = .tintColor
    private var isArmed = false
    private var currentEdge: ReaderPager.PullEdge = .next

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func applyColors(background: UIColor, ink: UIColor, accent: UIColor) {
        inkColor = ink
        accentColor = accent
        backgroundColor = background.withAlphaComponent(0.94)
        layer.borderColor = ink.withAlphaComponent(0.14).cgColor
        applyStateColors()
    }

    func configure(text: String, edge: ReaderPager.PullEdge, armed: Bool, showIcon: Bool, animated: Bool) {
        let changed = armed != isArmed || edge != currentEdge
        isArmed = armed
        currentEdge = edge
        label.text = text
        icon.isHidden = !showIcon
        if showIcon {
            icon.image = UIImage(systemName: edge == .next ? "arrow.up" : "arrow.down")
        }
        applyStateColors()
        let targetTransform: CGAffineTransform = armed ? CGAffineTransform(rotationAngle: .pi) : .identity
        if changed && animated {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.icon.transform = targetTransform
            }
        } else {
            icon.transform = targetTransform
        }
    }

    private func applyStateColors() {
        let fg = isArmed ? accentColor : inkColor.withAlphaComponent(0.72)
        icon.tintColor = fg
        label.textColor = fg
        layer.borderColor = (isArmed ? accentColor.withAlphaComponent(0.42) : inkColor.withAlphaComponent(0.14)).cgColor
    }

    func preferredSize(maxWidth: CGFloat) -> CGSize {
        let iconW: CGFloat = icon.isHidden ? 0 : 14
        let gap: CGFloat = icon.isHidden ? 0 : 6
        let padX: CGFloat = 14
        let padY: CGFloat = 7
        let textMax = max(40, maxWidth - padX * 2 - iconW - gap)
        let textSize = label.sizeThatFits(CGSize(width: textMax, height: 24))
        let w = min(maxWidth, ceil(textSize.width) + padX * 2 + iconW + gap)
        let h = max(30, ceil(textSize.height) + padY * 2)
        return CGSize(width: w, height: h)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let padX: CGFloat = 14
        let iconW: CGFloat = icon.isHidden ? 0 : 14
        let gap: CGFloat = icon.isHidden ? 0 : 6
        if !icon.isHidden {
            icon.bounds = CGRect(x: 0, y: 0, width: iconW, height: 14)
            icon.center = CGPoint(x: padX + iconW / 2, y: bounds.midY)
        }
        let labelX = padX + iconW + gap
        label.frame = CGRect(x: labelX, y: 0, width: max(0, bounds.width - labelX - padX), height: bounds.height)
    }
}

extension ReaderPager: UIScrollViewDelegate {
    private func configure(_ scroll: UIScrollView) {
        let paged = mode == .paginated
        scroll.isPagingEnabled = paged
        // At a section's edge the outer scroll view takes over, so the inner one must not bounce.
        scroll.bounces = !paged
        scroll.alwaysBounceHorizontal = false
        scroll.alwaysBounceVertical = !paged
        scroll.isScrollEnabled = nativeScrollEnabled
    }

    private func x(of page: SectionPage) -> CGFloat {
        CGFloat(slots.firstIndex(where: { $0 === page }) ?? 0) * bounds.width
    }

    private func atStart(_ s: UIScrollView) -> Bool { s.contentOffset.x <= 1 }
    private func atEnd(_ s: UIScrollView) -> Bool { s.contentOffset.x >= s.contentSize.width - s.bounds.width - 1 }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pendingTurn = 0
        barsLastY = scrollView.contentOffset.y
        barsTravel = 0
        delegate?.pagerTurnedByHand(self)
        if mode == .scrolled, scrollView === current?.webView.scrollView {
            pendingContinuousEdge = nil
            pullEdge = nil
            pullArmed = false
            hidePullCue(animated: false)
            pullHaptic.prepare()
            return
        }
        guard scrollView === outer, let current else { return }
        let inner = current.webView.scrollView
        outerMayMove = (atEnd(inner), atStart(inner))
    }

    /// The controls follow the hand only: the ink line moving the page doesn't send them away.
    /// At either end of a section they come back, for 下一章 is on them.
    private func trackBars(_ scroll: UIScrollView) {
        guard mode == .scrolled, !verticalTransitioning, scroll === current?.webView.scrollView else { return }
        let y = scroll.contentOffset.y
        let moved = y - barsLastY
        barsLastY = y
        let atBookStart = y <= 0 && !hasContinuousNeighbor(for: .previous)
        let atBookEnd = y >= scroll.contentSize.height - scroll.bounds.height - 1 && !hasContinuousNeighbor(for: .next)
        if atBookStart || atBookEnd {
            barsTravel = 0
            delegate?.pager(self, barsAway: false)
            return
        }
        guard scroll.isDragging || scroll.isDecelerating else {
            barsTravel = 0
            return
        }
        barsTravel = moved * barsTravel < 0 ? moved : barsTravel + moved
        if abs(barsTravel) >= 24 {
            delegate?.pager(self, barsAway: barsTravel > 0)
            barsTravel = 0
        }
    }

    private func updateVerticalPull(_ scroll: UIScrollView) {
        guard scroll.isDragging else {
            if pullEdge != nil {
                pullEdge = nil
                pullArmed = false
                hidePullCue(animated: true)
            }
            return
        }
        let maxY = max(0, scroll.contentSize.height - scroll.bounds.height)
        guard let over = Self.verticalOverscroll(y: scroll.contentOffset.y, maxY: maxY) else {
            if pullEdge != nil {
                pullEdge = nil
                pullArmed = false
                hidePullCue(animated: false)
            }
            return
        }
        let neighbour = neighbourSlot(for: over.edge)
        if hasContinuousNeighbor(for: over.edge) || (over.edge == .previous && neighbour == nil) {
            if pullEdge != nil {
                pullEdge = nil
                pullArmed = false
                hidePullCue(animated: false)
            }
            return
        }
        let wasArmed = (pullEdge == over.edge) && pullArmed
        let armed = Self.isPullArmed(amount: over.amount, wasArmed: wasArmed)
        let hasTarget = neighbour != nil
        if armed && !wasArmed {
            pullHaptic.impactOccurred()
        }
        pullEdge = over.edge
        pullArmed = armed
        pullCue.configure(
            text: cueText(edge: over.edge, armed: armed && hasTarget, hasTarget: hasTarget, targetSection: neighbour?.page.section),
            edge: over.edge,
            armed: armed && hasTarget,
            showIcon: hasTarget,
            animated: !reduceMotion
        )
        layoutPullCue(edge: over.edge)
        let progress = min(1, max(0, (over.amount - 8) / (Self.pullThreshold - 8)))
        pullCue.alpha = progress
    }

    private func layoutPullCue(edge: PullEdge) {
        let maxW = max(120, min(bounds.width - 36, 300))
        let size = pullCue.preferredSize(maxWidth: maxW)
        let x = ((bounds.width - size.width) / 2).rounded()
        let y: CGFloat
        if edge == .next {
            y = bounds.height - safeAreaInsets.bottom - bottomClearance - size.height
        } else {
            y = safeAreaInsets.top + 14
        }
        pullCue.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func hidePullCue(animated: Bool) {
        guard pullCue.alpha > 0 else { return }
        if !animated || reduceMotion {
            pullCue.alpha = 0
            return
        }
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.pullCue.alpha = 0
        }
    }

    private func crossVertically(toSlot j: Int, forward: Bool, pullOffset: CGFloat, animated: Bool, snapEdge: Bool, releaseVelocity: CGFloat = 0) {
        guard !verticalTransitioning, let current, let i = slots.firstIndex(where: { $0 === current }),
              slots.indices.contains(j), slots[j].isReady
        else { return }
        let target = slots[j]
        if snapEdge {
            target.call("yy.scrollToSectionEdge(e)", ["e": forward ? "start" : "end"])
        }
        let csv = current.webView.scrollView
        if pullOffset > 0 {
            csv.isScrollEnabled = false
            let cMaxY = max(0, csv.contentSize.height - csv.bounds.height)
            csv.setContentOffset(CGPoint(x: 0, y: forward ? cMaxY : 0), animated: false)
        }
        hidePullCue(animated: false)
        guard animated, !reduceMotion, bounds.height > 0 else {
            csv.isScrollEnabled = nativeScrollEnabled
            self.current = target
            self.barsLastY = target.webView.scrollView.contentOffset.y
            self.barsTravel = 0
            loadNeighbours()
            moved()
            return
        }
        verticalTransitioning = true
        let w = bounds.width, h = bounds.height
        let shift = min(max(0, pullOffset), h * 0.4)
        target.webView.transform = .identity
        target.webView.frame = CGRect(x: CGFloat(i) * w, y: 0, width: w, height: h)
        target.webView.isHidden = false
        outer.bringSubviewToFront(target.webView)
        current.webView.transform = CGAffineTransform(translationX: 0, y: forward ? -shift : shift)
        target.webView.transform = CGAffineTransform(translationX: 0, y: forward ? (h - shift) : -(h - shift))
        UIView.animate(
            withDuration: 0.26, delay: 0,
            usingSpringWithDamping: 1.0,
            initialSpringVelocity: min(10, max(0, releaseVelocity)),
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            current.webView.transform = CGAffineTransform(translationX: 0, y: forward ? -h : h)
            target.webView.transform = .identity
        } completion: { [weak self] _ in
            current.webView.transform = .identity
            target.webView.transform = .identity
            guard let self else { return }
            csv.isScrollEnabled = self.nativeScrollEnabled
            self.verticalTransitioning = false
            guard self.current === current else { return }
            self.current = target
            self.barsLastY = target.webView.scrollView.contentOffset.y
            self.barsTravel = 0
            self.loadNeighbours()
            self.moved()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        trackBars(scrollView)
        if !arranging, !verticalTransitioning, mode == .scrolled, scrollView === current?.webView.scrollView {
            updateVerticalPull(scrollView)
            return
        }
        guard !arranging, mode == .paginated, let current, bounds.width > 0 else { return }
        let inner = current.webView.scrollView
        let base = x(of: current)
        let d = outer.contentOffset.x - base
        if scrollView === outer {
            // Within a section the section's own pages turn; the outer view only moves at its edges.
            if (d > 0 && !outerMayMove.forward) || (d < 0 && !outerMayMove.backward) {
                outer.contentOffset.x = base
            }
        } else if scrollView === inner {
            if d > 0.5 {
                inner.contentOffset.x = max(0, inner.contentSize.width - inner.bounds.width)
            } else if d < -0.5 {
                inner.contentOffset.x = 0
            }
        } else if scrollView.isDragging || scrollView.isDecelerating,
                  let i = slots.firstIndex(where: { $0.webView.scrollView === scrollView }),
                  let c = slots.firstIndex(where: { $0 === current }) {
            // A neighbour seen during a turn keeps showing the page that joins this section.
            scrollView.contentOffset.x = i < c ? max(0, scrollView.contentSize.width - scrollView.bounds.width) : 0
        }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        if mode == .scrolled, !verticalTransitioning, scrollView === current?.webView.scrollView {
            let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            let activeEdge = pullEdge
            let wasArmed = pullArmed
            pullEdge = nil
            pullArmed = false
            if let over = Self.verticalOverscroll(y: scrollView.contentOffset.y, maxY: maxY),
               activeEdge == over.edge,
               Self.isPullArmed(amount: over.amount, wasArmed: wasArmed) {
                hidePullCue(animated: false)
                if let neighbour = neighbourSlot(for: over.edge), neighbour.page.isReady {
                    targetContentOffset.pointee = CGPoint(x: 0, y: over.edge == .next ? maxY : 0)
                    let remaining = max(24, bounds.height - min(max(0, over.amount), bounds.height * 0.4))
                    let signedPointsPerSec = over.edge == .next ? velocity.y * 1000 : -velocity.y * 1000
                    let springVel = max(0, signedPointsPerSec / remaining)
                    crossVertically(toSlot: neighbour.index, forward: over.edge == .next, pullOffset: over.amount, animated: !reduceMotion, snapEdge: true, releaseVelocity: springVel)
                    return
                } else if over.edge == .next && neighbourSlot(for: .next) == nil {
                    delegate?.pagerReachedBookEnd(self)
                    return
                }
            }
            hidePullCue(animated: true)
            return
        }
        guard scrollView === outer, let current else { return }
        let base = x(of: current)
        let target = targetContentOffset.pointee.x
        if (target > base && !outerMayMove.forward) || (target < base && !outerMayMove.backward) {
            targetContentOffset.pointee.x = base
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if mode == .scrolled, !verticalTransitioning, scrollView === current?.webView.scrollView {
            pullEdge = nil
            pullArmed = false
            hidePullCue(animated: true)
        }
        if !decelerate { ended(scrollView) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        ended(scrollView)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        ended(scrollView)
    }

    private func ended(_ scrollView: UIScrollView) {
        if scrollView === outer {
            settle()
        } else if let current, scrollView === current.webView.scrollView, mode == .paginated, bounds.width > 0 {
            let stride = isVertical ? bounds.height : bounds.width
            let offset = isVertical ? scrollView.contentOffset.y : scrollView.contentOffset.x
            let page = stride > 0 ? Int((offset / stride).rounded()) : 0
            let changed = page != current.page
            current.page = page
            if changed { playManualTurnSound() }
            moved()
        }
    }

    /// After the outer view comes to rest: if it rests on a neighbour, that section is current now.
    private func settle() {
        outerMayMove = (false, false)
        guard bounds.width > 0 else { return }
        let i = Int((outer.contentOffset.x / bounds.width).rounded())
        guard slots.indices.contains(i) else { return }
        if slots[i] !== current {
            current = slots[i]
            loadNeighbours()
            playManualTurnSound()
        }
        moved()
    }

    // MARK: Cover & RTL vertical pan transition (iOS: 1:1 drag + tap)

    /// True when the active custom horizontal pan uses full slide (both outgoing and incoming views
    /// track the finger) instead of cover-with-shadow. Used for RTL vertical mode unless `.cover` is chosen.
    private var coverUsesSlide: Bool {
        isVertical && pageTurn != .cover
    }

    @objc private func handleCoverPan(_ pan: UIPanGestureRecognizer) {
        guard useCustomHorizontalPan, !holding, bounds.width > 0 else { return }
        let tx = pan.translation(in: self).x
        let vx = pan.velocity(in: self).x
        let forwardSign: CGFloat = isVertical ? 1 : -1

        if isVertical && reduceMotion {
            guard !coverAnimating else { return }
            switch pan.state {
            case .began:
                pendingTurn = 0
                delegate?.pagerTurnedByHand(self)
            case .ended:
                if abs(vx) > 420 || abs(tx) > 36 {
                    let delta = abs(vx) > 420 ? vx : tx
                    turn(forward: delta * forwardSign > 0)
                }
            default:
                break
            }
            return
        }

        switch pan.state {
        case .began:
            pendingTurn = 0
            delegate?.pagerTurnedByHand(self)
            // Interruptibility: catch an in-flight turn mid-air instead of dropping touches.
            if coverAnimating, coverActive {
                coverAnimationID &+= 1
                coverAnimating = false
                let liveX: CGFloat
                if coverUsesSlide || coverForward {
                    liveX = coverSnapshot?.layer.presentation()?.affineTransform().tx ?? coverSnapshot?.transform.tx ?? 0
                } else {
                    let outerTx = outer.layer.presentation()?.affineTransform().tx ?? outer.transform.tx
                    liveX = isVertical ? (bounds.width - outerTx) : (outerTx + bounds.width)
                }
                let liveProgress: CGFloat
                if coverUsesSlide {
                    liveProgress = max(0, min(1, (coverForward ? liveX : -liveX) / bounds.width))
                } else if coverForward {
                    liveProgress = max(0, min(1, (isVertical ? liveX : -liveX) / bounds.width))
                } else {
                    liveProgress = max(0, min(1, liveX / bounds.width))
                }
                coverSnapshot?.layer.removeAllAnimations()
                outer.layer.removeAllAnimations()
                coverShadow.layer.removeAllAnimations()
                renderCover(progress: liveProgress)
                let offsetTx = liveProgress * bounds.width * (coverForward ? 1 : -1) * forwardSign
                pan.setTranslation(CGPoint(x: offsetTx, y: 0), in: self)
            }
        case .changed:
            if !coverActive, abs(tx) > 4 {
                _ = beginCover(forward: tx * forwardSign > 0)
            }
            if coverActive {
                let raw = (coverForward ? 1 : -1) * forwardSign * tx / bounds.width
                renderCover(progress: raw)
            }
        case .ended, .cancelled, .failed:
            guard coverActive else { return }
            let signedV = (coverForward ? 1 : -1) * forwardSign * vx
            // Momentum projection: predict landing progress ~140ms ahead with release velocity.
            let projected = coverProgress + (signedV * 0.14) / bounds.width
            let commit: Bool
            if pan.state != .ended {
                commit = false
            } else if signedV > 380 {
                commit = true
            } else if signedV < -380 {
                commit = false
            } else {
                commit = projected >= 0.38 || coverProgress >= 0.35
            }
            settleCover(commit: commit, velocity: vx)
        default:
            break
        }
    }

    private func beginCover(forward: Bool) -> Bool {
        cancelCover()
        guard let current, let layout = current.layout, let i = slots.firstIndex(where: { $0 === current }),
              bounds.width > 0, bounds.height > 0 else { return false }
        let nextPage = current.page + (forward ? 1 : -1)
        let targetSlot: Int
        let targetPage: Int
        if nextPage >= 0 && nextPage < layout.pageCount {
            targetSlot = i
            targetPage = nextPage
        } else {
            let j = forward ? i + 1 : i - 1
            guard slots.indices.contains(j), slots[j].isReady else { return false }
            targetSlot = j
            targetPage = forward ? 0 : max(0, (slots[j].layout?.pageCount ?? 1) - 1)
        }
        guard let snap = current.webView.snapshotView(afterScreenUpdates: false) else { return false }
        snap.frame = bounds
        snap.isUserInteractionEnabled = false

        coverActive = true
        coverForward = forward
        coverFromSlot = i
        coverFromPage = current.page
        coverTargetSlot = targetSlot
        coverTargetPage = targetPage
        coverProgress = 0
        coverSnapshot = snap

        // Position the destination page inside `outer` before revealing it.
        arranging = true
        let dest = slots[targetSlot]
        dest.webView.scrollView.setContentOffset(pageOffset(for: targetPage), animated: false)
        outer.contentOffset = CGPoint(x: CGFloat(targetSlot) * bounds.width, y: 0)
        arranging = false

        let slide = coverUsesSlide
        if slide {
            insertSubview(snap, aboveSubview: outer)
            outer.transform = CGAffineTransform(translationX: forward ? -bounds.width : bounds.width, y: 0)
            coverShadow.isHidden = true
        } else {
            if forward {
                // Outgoing page glides over stationary destination.
                insertSubview(snap, aboveSubview: outer)
                outer.transform = .identity
            } else {
                // Outgoing page stays underneath while incoming `outer` glides in.
                insertSubview(snap, belowSubview: outer)
                outer.transform = CGAffineTransform(translationX: isVertical ? bounds.width : -bounds.width, y: 0)
            }
            if let grad = coverShadow.layer.sublayers?.first as? CAGradientLayer {
                if isVertical {
                    grad.startPoint = CGPoint(x: 1, y: 0.5)
                    grad.endPoint = CGPoint(x: 0, y: 0.5)
                } else {
                    grad.startPoint = CGPoint(x: 0, y: 0.5)
                    grad.endPoint = CGPoint(x: 1, y: 0.5)
                }
            }
            coverShadow.frame = CGRect(x: 0, y: 0, width: 22, height: bounds.height)
            coverShadow.layer.sublayers?.first?.frame = coverShadow.bounds
            bringSubviewToFront(coverShadow)
            coverShadow.isHidden = false
        }
        bringSubviewToFront(pullCue)
        renderCover(progress: 0)
        return true
    }

    private func renderCover(progress: CGFloat) {
        let p = min(1, max(0, progress))
        coverProgress = p
        let w = bounds.width
        if coverUsesSlide {
            if coverForward {
                coverSnapshot?.transform = CGAffineTransform(translationX: p * w, y: 0)
                outer.transform = CGAffineTransform(translationX: (-1 + p) * w, y: 0)
            } else {
                coverSnapshot?.transform = CGAffineTransform(translationX: -p * w, y: 0)
                outer.transform = CGAffineTransform(translationX: (1 - p) * w, y: 0)
            }
            return
        }
        let edgeX: CGFloat
        if isVertical {
            if coverForward {
                let x = p * w
                coverSnapshot?.transform = CGAffineTransform(translationX: x, y: 0)
                edgeX = x - 22
            } else {
                let x = (1 - p) * w
                coverSnapshot?.transform = .identity
                outer.transform = CGAffineTransform(translationX: x, y: 0)
                edgeX = x - 22
            }
        } else {
            if coverForward {
                let x = -p * w
                coverSnapshot?.transform = CGAffineTransform(translationX: x, y: 0)
                edgeX = x + w
            } else {
                let x = (-1 + p) * w
                coverSnapshot?.transform = .identity
                outer.transform = CGAffineTransform(translationX: x, y: 0)
                edgeX = x + w
            }
        }
        coverShadow.frame = CGRect(x: edgeX, y: 0, width: 22, height: bounds.height)
        coverShadow.layer.sublayers?.first?.frame = coverShadow.bounds
        let bell = max(0, 1 - abs(p * 2 - 1))
        coverShadow.alpha = (p <= 0.002 || p >= 0.998) ? 0 : (0.35 + 0.65 * bell)
    }

    private func settleCover(commit: Bool, velocity: CGFloat) {
        guard coverActive else { return }
        coverAnimating = true
        coverCommitting = commit
        coverAnimationID &+= 1
        let animID = coverAnimationID
        let targetProgress: CGFloat = commit ? 1 : 0
        let remaining = abs(targetProgress - coverProgress)
        let duration = max(0.14, min(0.28, Double(remaining) * 0.28))
        let forwardSign: CGFloat = isVertical ? 1 : -1
        let signedV = (coverForward ? 1 : -1) * forwardSign * velocity
        let towardTargetV = commit ? signedV : -signedV
        let remainingPx = max(24, remaining * bounds.width)
        let springV = max(-4, min(12, towardTargetV / remainingPx))
        UIView.animate(
            withDuration: duration,
            delay: 0,
            usingSpringWithDamping: 1.0,
            initialSpringVelocity: springV,
            options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
        ) {
            self.renderCover(progress: targetProgress)
        } completion: { [weak self] _ in
            guard let self, self.coverAnimationID == animID else { return }
            self.coverAnimating = false
            self.finishCover(commit: commit)
        }
    }

    private func finishCover(commit: Bool) {
        coverSnapshot?.removeFromSuperview()
        coverSnapshot = nil
        coverShadow.isHidden = true
        outer.transform = .identity
        let wasActive = coverActive
        coverActive = false
        coverCommitting = false
        guard wasActive else { return }
        if commit {
            if slots.indices.contains(coverTargetSlot) {
                let target = slots[coverTargetSlot]
                target.page = coverTargetPage
                if target !== current {
                    current = target
                    loadNeighbours()
                }
            }
            playManualTurnSound()
            moved()
        } else {
            arranging = true
            if slots.indices.contains(coverFromSlot) {
                let orig = slots[coverFromSlot]
                orig.webView.scrollView.setContentOffset(pageOffset(for: coverFromPage), animated: false)
                outer.contentOffset = CGPoint(x: CGFloat(coverFromSlot) * bounds.width, y: 0)
            }
            arranging = false
        }
    }

    private func cancelCover() {
        guard coverActive else { return }
        coverAnimationID &+= 1
        coverAnimating = false
        finishCover(commit: false)
    }

    // MARK: Realistic Page Curl (iOS: 1:1 corner/horizontal drag + 120Hz interruptible spring)

    @objc private func handleCurlPan(_ pan: UIPanGestureRecognizer) {
        guard useCurl, !holding, bounds.width > 0, bounds.height > 0 else { return }
        let loc = pan.location(in: self)
        let vx = pan.velocity(in: self).x

        switch pan.state {
        case .began:
            pendingTurn = 0
            delegate?.pagerTurnedByHand(self)
            if curlActive && curlAnimating {
                // Mid-flight catch: seamlessly hand live presentation state back to the finger.
                stopCurlDisplayLink()
                curlAnimating = false
                curlIsTap = false
                curlDragStartX = curlForward
                    ? (loc.x + curlProgress * bounds.width)
                    : (loc.x - curlProgress * bounds.width)
                curlDragStartY = loc.y
            } else {
                curlDragStartX = loc.x
                curlDragStartY = loc.y
            }
        case .changed:
            if !curlActive {
                let dx = loc.x - curlDragStartX
                guard abs(dx) > 4 else { return }
                let forward = dx < 0
                let corner = PageCurlMath.corner(forStartY: curlDragStartY, height: bounds.height)
                if beginCurl(forward: forward, corner: corner, isTap: false) {
                    curlDragStartX = loc.x
                }
            }
            if curlActive {
                let rawDelta = curlForward ? (curlDragStartX - loc.x) : (loc.x - curlDragStartX)
                curlProgress = min(1, max(0, rawDelta / bounds.width))
                let pt = PageCurlMath.dragTouchPoint(
                    startX: curlDragStartX,
                    currentX: loc.x,
                    currentY: loc.y,
                    width: bounds.width,
                    height: bounds.height,
                    forward: curlForward,
                    corner: curlCorner,
                    twoPage: curlTwoPage
                )
                curlTouchPoint = pt
                renderCurl(touchPoint: pt)
            }
        case .ended, .cancelled, .failed:
            guard curlActive else { return }
            let flingCommit = curlForward ? (vx < -380) : (vx > 380)
            let flingCancel = curlForward ? (vx > 380) : (vx < -380)
            let commit: Bool
            if pan.state != .ended {
                commit = false
            } else if flingCommit {
                commit = true
            } else if flingCancel {
                commit = false
            } else {
                commit = curlProgress >= 0.32
            }
            settleCurl(commit: commit, velocity: vx)
        default:
            break
        }
    }

    private func beginCurl(forward: Bool, corner: PageCurlCorner, isTap: Bool) -> Bool {
        cancelCurl()
        guard let current, let layout = current.layout, let i = slots.firstIndex(where: { $0 === current }),
              let fromSection = current.section,
              bounds.width > 1, bounds.height > 1 else { return false }

        let nextPage = current.page + (forward ? 1 : -1)
        let targetSlot: Int
        let targetPage: Int
        if nextPage >= 0 && nextPage < layout.pageCount {
            targetSlot = i
            targetPage = nextPage
        } else {
            let j = forward ? i + 1 : i - 1
            guard slots.indices.contains(j), slots[j].isReady else { return false }
            targetSlot = j
            targetPage = forward ? 0 : max(0, (slots[j].layout?.pageCount ?? 1) - 1)
        }
        guard let targetSection = slots[targetSlot].section else { return false }
        guard let currentImg = captureIOSSnapshot(of: current.webView) else { return false }
        storeCurlSnapshot(currentImg, section: fromSection, page: current.page)

        let twoPage = geometry().columns >= 2
        curlActive = true
        curlForward = forward
        curlFromSlot = i
        curlFromPage = current.page
        curlTargetSlot = targetSlot
        curlTargetPage = targetPage
        curlCorner = corner
        curlIsTap = isTap
        curlTwoPage = twoPage
        curlProgress = 0

        // Position `outer` on destination page right away so WebKit has the full turn duration to paint it.
        arranging = true
        let dest = slots[targetSlot]
        dest.webView.scrollView.setContentOffset(CGPoint(x: CGFloat(targetPage) * bounds.width, y: 0), animated: false)
        outer.contentOffset = CGPoint(x: CGFloat(targetSlot) * bounds.width, y: 0)
        arranging = false

        curlView.frame = bounds
        bringSubviewToFront(curlView)
        bringSubviewToFront(pullCue)

        if forward {
            let cachedNext = twoPage ? cachedCurlSnapshot(section: targetSection, page: targetPage) : nil
            curlView.configure(
                curlImage: currentImg,
                underImage: nil,
                paperBackground: background,
                backImage: cachedNext,
                twoPage: twoPage
            )
            curlTouchPoint = CGPoint(x: bounds.width, y: corner == .topRight ? 0 : bounds.height)
            curlView.isHidden = false
            renderCurl(touchPoint: curlTouchPoint)

            if twoPage && cachedNext == nil {
                curlSnapshotToken &+= 1
                let token = curlSnapshotToken
                let config = WKSnapshotConfiguration()
                config.rect = dest.webView.bounds
                config.afterScreenUpdates = true
                Task { [weak self] in
                    guard let image = try? await dest.webView.takeSnapshot(configuration: config),
                          let self, self.curlActive, self.curlForward, self.curlTwoPage, self.curlSnapshotToken == token,
                          let cg = image.cgImage else { return }
                    self.storeCurlSnapshot(cg, section: targetSection, page: targetPage)
                    self.curlView.updateBackImage(cg)
                    self.renderCurl(touchPoint: self.curlTouchPoint)
                }
            }
        } else {
            let cachedPrev = cachedCurlSnapshot(section: targetSection, page: targetPage)
            curlView.configure(
                curlImage: cachedPrev,
                underImage: currentImg,
                paperBackground: background,
                backImage: twoPage ? currentImg : nil,
                twoPage: twoPage
            )
            let travel = PageCurlMath.travelFactor(twoPage: twoPage)
            curlTouchPoint = CGPoint(x: bounds.width - bounds.width * travel, y: corner == .topRight ? 0 : bounds.height)
            curlView.isHidden = false
            renderCurl(touchPoint: curlTouchPoint)

            if cachedPrev == nil {
                curlSnapshotToken &+= 1
                let token = curlSnapshotToken
                let config = WKSnapshotConfiguration()
                config.rect = dest.webView.bounds
                config.afterScreenUpdates = true
                Task { [weak self] in
                    guard let image = try? await dest.webView.takeSnapshot(configuration: config),
                          let self, self.curlActive, !self.curlForward, self.curlSnapshotToken == token,
                          let cg = image.cgImage else { return }
                    self.storeCurlSnapshot(cg, section: targetSection, page: targetPage)
                    self.curlView.updateCurlImage(cg)
                }
            }
        }
        return true
    }

    private func renderCurl(touchPoint: CGPoint) {
        let state = PageCurlMath.solve(
            width: bounds.width,
            height: bounds.height,
            touchX: touchPoint.x,
            touchY: touchPoint.y,
            corner: curlCorner,
            twoPage: curlTwoPage
        )
        curlView.render(state: state)
    }

    private func settleCurl(commit: Bool, velocity: CGFloat) {
        guard curlActive else { return }
        stopCurlDisplayLink()
        curlAnimating = true
        curlCommitting = commit

        let target: CGFloat = commit ? 1 : 0
        let remaining = abs(target - curlProgress)
        if remaining < 0.002 {
            finishCurl(commit: commit)
            return
        }

        let normVel = (curlForward ? -velocity : velocity) / max(1, bounds.width)
        let towardVel = (target > curlProgress ? normVel : -normVel)
        let speedBoost = max(0, min(2.4, towardVel * 0.25))
        let now = CACurrentMediaTime()
        if curlIsTap && commit {
            if now - lastTapCurlTime < 0.45 {
                rapidTapCurlStreak = min(4, rapidTapCurlStreak + 1)
            } else {
                rapidTapCurlStreak = 0
            }
            lastTapCurlTime = now
            if rapidTapCurlStreak > 0 && curlProgress < 0.05 {
                curlProgress = 0.05
            }
        }
        let tapBase: CFTimeInterval = rapidTapCurlStreak >= 2 ? 0.16 : (rapidTapCurlStreak == 1 ? 0.21 : (curlTwoPage ? 0.38 : 0.36))
        let baseDuration: CFTimeInterval = curlIsTap ? tapBase : 0.32
        let effRemaining = abs(target - curlProgress)
        curlAnimDuration = max(0.13, min(0.38, Double(effRemaining) * baseDuration / (1 + speedBoost)))
        curlAnimStartTime = now
        curlAnimStartProgress = curlProgress
        curlAnimTargetProgress = target
        curlAnimStartY = curlTouchPoint.y
        curlAnimVelocity = normVel

        startCurlDisplayLink { [weak self] in
            self?.stepIOSCurl()
        }
    }

    private func stepIOSCurl() {
        guard curlActive, curlAnimating else {
            stopCurlDisplayLink()
            return
        }
        let elapsed = CACurrentMediaTime() - curlAnimStartTime
        let rawT = min(1, max(0, elapsed / max(0.01, curlAnimDuration)))

        // Velocity-aware cubic ease-out: responsive launch, soft settle onto spine/flat edge.
        let eased: CGFloat
        if curlIsTap {
            eased = CGFloat(1 - pow(1 - rawT, 2.3))
        } else {
            let t = CGFloat(rawT)
            let oneMinus = 1 - t
            let dist = curlAnimTargetProgress - curlAnimStartProgress
            // Blend release velocity into initial slope without overshooting `[0, 1]`.
            let m0: CGFloat = abs(dist) > 0.01
                ? min(2.8, max(-0.5, (curlAnimVelocity * CGFloat(curlAnimDuration)) / dist))
                : 0
            let h10 = t * oneMinus * oneMinus
            let h01 = t * t * (3 - 2 * t)
            let hermite = min(1, max(0, h01 + h10 * m0))
            let easeOut = 1 - oneMinus * oneMinus * oneMinus
            eased = 0.55 * hermite + 0.45 * easeOut
        }

        let p = curlAnimStartProgress + (curlAnimTargetProgress - curlAnimStartProgress) * eased
        curlProgress = min(1, max(0, p))

        let curlFraction = curlForward ? curlProgress : (1 - curlProgress)
        let pt: CGPoint
        if curlIsTap {
            pt = PageCurlMath.tapTouchPoint(progress: curlFraction, width: bounds.width, height: bounds.height, twoPage: curlTwoPage)
        } else {
            let travel = PageCurlMath.travelFactor(twoPage: curlTwoPage)
            let ax = bounds.width - bounds.width * travel * curlFraction
            let restY: CGFloat = curlCorner == .topRight ? 0 : bounds.height
            let ay = curlCorner == .horizontal ? bounds.height : (curlAnimStartY + (restY - curlAnimStartY) * eased)
            pt = CGPoint(x: ax, y: ay)
        }
        curlTouchPoint = pt
        renderCurl(touchPoint: pt)

        if rawT >= 1 {
            finishCurl(commit: curlCommitting)
        }
    }

    private func finishCurl(commit: Bool) {
        stopCurlDisplayLink()
        curlSnapshotToken &+= 1
        curlView.reset()
        let wasActive = curlActive
        curlActive = false
        curlAnimating = false
        curlCommitting = false
        guard wasActive else { return }

        if commit {
            if slots.indices.contains(curlTargetSlot) {
                let target = slots[curlTargetSlot]
                target.page = curlTargetPage
                if target !== current {
                    current = target
                    loadNeighbours()
                }
            }
            playManualTurnSound()
            moved()
        } else {
            arranging = true
            if slots.indices.contains(curlFromSlot) {
                let orig = slots[curlFromSlot]
                orig.webView.scrollView.setContentOffset(CGPoint(x: CGFloat(curlFromPage) * bounds.width, y: 0), animated: false)
                outer.contentOffset = CGPoint(x: CGFloat(curlFromSlot) * bounds.width, y: 0)
            }
            arranging = false
        }
    }

    private func captureIOSSnapshot(of webView: WKWebView) -> CGImage? {
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = min(max(1, traitCollection.displayScale), 2.0)
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        let img = renderer.image { ctx in
            background.setFill()
            ctx.fill(bounds)
            webView.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        return img.cgImage
    }
}

extension ReaderPager: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === coverPan {
            guard useCustomHorizontalPan, !holding else { return false }
            let v = coverPan.velocity(in: self)
            return abs(v.x) > abs(v.y) * 1.2
        }
        if gestureRecognizer === curlPan {
            guard useCurl, !holding else { return false }
            let v = curlPan.velocity(in: self)
            return abs(v.x) > abs(v.y) * 1.1
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}
#else
extension ReaderPager {
    // MARK: Realistic Page Curl (macOS: Retina WKWebView snapshot + 120Hz displayLink)

    private func turnWithMacCurl(forward: Bool, current: SectionPage, layout: SectionLayout, generation: Int) {
        guard bounds.width > 1, bounds.height > 1 else { return }

        if macCurlLoopActive && macCurlLoopOwnerToken == macCurlTaskToken && forward == macCurlLoopForward {
            let delta = forward ? 1 : -1
            macCurlQueuedSteps = max(-2, min(2, macCurlQueuedSteps + delta))
            accelerateMacCurlToFinish(maxRemaining: abs(macCurlQueuedSteps) >= 2 ? 0.065 : 0.095)
            return
        }

        macCurlQueuedSteps = 0
        macCurlTaskToken &+= 1
        let token = macCurlTaskToken
        finishMacCurl()
        macCurlLoopOwnerToken = token
        macCurlLoopActive = true
        macCurlLoopForward = forward

        var chainIndex = (CACurrentMediaTime() - macLastCurlEndTime) < 0.26 ? 1 : 0
        var stepForward = forward

        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.macCurlLoopOwnerToken == token {
                    self.macCurlLoopActive = false
                    self.macCurlQueuedSteps = 0
                    self.macLastCurlEndTime = CACurrentMediaTime()
                    if self.macCurlTaskToken == token && !self.macCurlActive {
                        self.curlView.reset()
                    }
                }
            }
            while self.macCurlTaskToken == token {
                guard let cur = self.current, let curLayout = cur.layout else { break }
                let ok = await self.executeSingleMacCurlStep(
                    forward: stepForward,
                    current: cur,
                    layout: curLayout,
                    generation: cur.generation,
                    token: token,
                    isChained: chainIndex > 0
                )
                if !ok || self.macCurlTaskToken != token || self.macCurlQueuedSteps == 0 {
                    break
                }
                stepForward = self.macCurlQueuedSteps > 0
                self.macCurlQueuedSteps += stepForward ? -1 : 1
                self.macCurlLoopForward = stepForward
                chainIndex += 1
            }
        }
    }

    private func executeSingleMacCurlStep(
        forward: Bool,
        current: SectionPage,
        layout: SectionLayout,
        generation: Int,
        token: Int,
        isChained: Bool
    ) async -> Bool {
        guard let fromSection = current.section, bounds.width > 1, bounds.height > 1 else { return false }

        let nextPage = current.page + (forward ? 1 : -1)
        let sameSection = nextPage >= 0 && nextPage < layout.pageCount
        var neighbourIdx: Int?
        if !sameSection {
            guard let i = slots.firstIndex(where: { $0 === current }) else { return false }
            let j = forward ? i + 1 : i - 1
            guard slots.indices.contains(j), slots[j].isReady else { return false }
            neighbourIdx = j
        }

        let twoPage = geometry().columns >= 2
        let cachedOut = cachedCurlSnapshot(section: fromSection, page: current.page)
        let outgoing: CGImage
        if let cachedOut {
            outgoing = cachedOut
        } else if let shot = await captureMacSnapshot(of: current.webView) {
            outgoing = shot
        } else {
            return false
        }
        guard macCurlTaskToken == token, self.current === current, current.generation == generation else { return false }
        storeCurlSnapshot(outgoing, section: fromSection, page: current.page)

        let resolveTiming = { [weak self] () -> (CFTimeInterval, CGFloat) in
            let pending = abs(self?.macCurlQueuedSteps ?? 0)
            if pending > 0 {
                return (pending >= 2 ? 0.095 : 0.125, isChained ? 0.06 : 0.03)
            }
            if isChained {
                return (twoPage ? 0.22 : 0.20, 0.05)
            }
            return (twoPage ? 0.38 : 0.36, 0)
        }

        if forward {
            let targetSection: UInt32?
            let targetPage: Int
            if sameSection {
                targetSection = fromSection
                targetPage = nextPage
            } else if let j = neighbourIdx, slots.indices.contains(j) {
                targetSection = slots[j].section
                targetPage = 0
            } else {
                targetSection = nil
                targetPage = 0
            }

            let cachedNext = twoPage ? targetSection.flatMap { cachedCurlSnapshot(section: $0, page: targetPage) } : nil
            if twoPage && cachedNext == nil {
                curlView.frame = bounds
                curlView.configure(curlImage: outgoing, underImage: nil, paperBackground: background, backImage: nil, twoPage: true)
                curlView.isHidden = false
                let flatState = PageCurlMath.solve(
                    width: bounds.width,
                    height: bounds.height,
                    touchX: bounds.width,
                    touchY: bounds.height,
                    corner: .bottomRight,
                    twoPage: true
                )
                curlView.render(state: flatState)
            }

            let movedOK = await advanceMacPageWithoutAnimation(
                forward: true,
                current: current,
                layout: layout,
                generation: generation,
                neighbourIdx: neighbourIdx
            )
            guard movedOK, macCurlTaskToken == token else {
                curlView.reset()
                return false
            }

            var forwardBack: CGImage? = cachedNext
            if twoPage && forwardBack == nil {
                try? await Task.sleep(for: .milliseconds(16))
                guard macCurlTaskToken == token, let dest = self.current else {
                    curlView.reset()
                    return false
                }
                if let shot = await captureMacSnapshot(of: dest.webView) {
                    if let sec = dest.section {
                        storeCurlSnapshot(shot, section: sec, page: dest.page)
                    }
                    forwardBack = shot
                }
            }
            guard macCurlTaskToken == token else {
                curlView.reset()
                return false
            }
            let (dur, initProg) = resolveTiming()
            playManualTurnSound()
            return await playMacCurlAnimationAsync(
                forward: true,
                curlImage: outgoing,
                underImage: forwardBack,
                backImage: forwardBack,
                twoPage: twoPage,
                duration: dur,
                initialProgress: initProg
            )
        } else {
            let targetSection: UInt32?
            let targetPage: Int
            if sameSection {
                targetSection = fromSection
                targetPage = nextPage
            } else if let j = neighbourIdx, slots.indices.contains(j) {
                targetSection = slots[j].section
                targetPage = max(0, (slots[j].layout?.pageCount ?? 1) - 1)
            } else {
                return false
            }
            let cached = targetSection.flatMap { cachedCurlSnapshot(section: $0, page: targetPage) }
            curlView.frame = bounds
            curlView.configure(
                curlImage: cached,
                underImage: outgoing,
                paperBackground: background,
                backImage: twoPage ? outgoing : nil,
                twoPage: twoPage
            )
            curlView.isHidden = false
            let travel = PageCurlMath.travelFactor(twoPage: twoPage)
            let completeState = PageCurlMath.solve(
                width: bounds.width,
                height: bounds.height,
                touchX: bounds.width - bounds.width * travel,
                touchY: bounds.height,
                corner: .bottomRight,
                twoPage: twoPage
            )
            curlView.render(state: completeState)

            let movedOK = await advanceMacPageWithoutAnimation(
                forward: false,
                current: current,
                layout: layout,
                generation: generation,
                neighbourIdx: neighbourIdx
            )
            guard movedOK, macCurlTaskToken == token else {
                curlView.reset()
                return false
            }

            let incoming: CGImage?
            if let cached {
                incoming = cached
            } else {
                try? await Task.sleep(for: .milliseconds(16))
                guard macCurlTaskToken == token, let dest = self.current else {
                    curlView.reset()
                    return false
                }
                let shot = await captureMacSnapshot(of: dest.webView)
                if let shot, let sec = dest.section {
                    storeCurlSnapshot(shot, section: sec, page: dest.page)
                }
                incoming = shot
            }
            guard macCurlTaskToken == token else {
                curlView.reset()
                return false
            }
            let (dur, initProg) = resolveTiming()
            playManualTurnSound()
            return await playMacCurlAnimationAsync(
                forward: false,
                curlImage: incoming,
                underImage: outgoing,
                backImage: twoPage ? outgoing : nil,
                twoPage: twoPage,
                duration: dur,
                initialProgress: initProg
            )
        }
    }

    private func advanceMacPageWithoutAnimation(
        forward: Bool,
        current: SectionPage,
        layout: SectionLayout,
        generation: Int,
        neighbourIdx: Int?
    ) async -> Bool {
        let call = forward ? "yy.nextPage(a)" : "yy.prevPage(a)"
        guard let landed = await current.ask("\(call) ? yy.currentPage() : -1", ["a": false]) as? Int,
              current === self.current, current.generation == generation
        else { return false }
        if landed >= 0 {
            current.page = min(landed, layout.pageCount - 1)
            moved()
            return true
        }
        guard let j = neighbourIdx, slots.indices.contains(j), slots[j].isReady else { return false }
        move(toSlot: j, animated: false, snapEdge: true)
        return true
    }

    private func playMacCurlAnimationAsync(
        forward: Bool,
        curlImage: CGImage?,
        underImage: CGImage?,
        backImage: CGImage?,
        twoPage: Bool,
        duration: CFTimeInterval,
        initialProgress: CGFloat
    ) async -> Bool {
        await withCheckedContinuation { cont in
            startMacCurlAnimation(
                forward: forward,
                curlImage: curlImage,
                underImage: underImage,
                backImage: backImage,
                twoPage: twoPage,
                duration: duration,
                initialProgress: initialProgress,
                completion: { finished in cont.resume(returning: finished) }
            )
        }
    }

    private func startMacCurlAnimation(
        forward: Bool,
        curlImage: CGImage?,
        underImage: CGImage?,
        backImage: CGImage?,
        twoPage: Bool,
        duration: CFTimeInterval,
        initialProgress: CGFloat,
        completion: @escaping (Bool) -> Void
    ) {
        stopCurlDisplayLink()
        if let prev = macCurlCompletion {
            macCurlCompletion = nil
            prev(false)
        }
        curlView.frame = bounds
        curlView.configure(
            curlImage: curlImage,
            underImage: underImage,
            paperBackground: background,
            backImage: backImage,
            twoPage: twoPage
        )
        curlView.isHidden = false
        macCurlActive = true
        macCurlForward = forward
        macCurlTwoPage = twoPage
        macCurlStartTime = CACurrentMediaTime()
        macCurlDuration = duration
        macCurlStartProgress = min(0.85, max(0, initialProgress))
        macCurlCurrentProgress = macCurlStartProgress
        macCurlAccelerated = false
        macCurlCompletion = completion

        let startFrac = forward ? macCurlStartProgress : (1 - macCurlStartProgress)
        let startPt = PageCurlMath.tapTouchPoint(progress: startFrac, width: bounds.width, height: bounds.height, twoPage: twoPage)
        curlView.render(state: PageCurlMath.solve(width: bounds.width, height: bounds.height, touchX: startPt.x, touchY: startPt.y, corner: .bottomRight, twoPage: twoPage))

        startCurlDisplayLink { [weak self] in
            self?.stepMacCurl()
        }
    }

    private func accelerateMacCurlToFinish(maxRemaining: CFTimeInterval) {
        guard macCurlActive, macCurlCurrentProgress < 0.98 else { return }
        macCurlStartProgress = macCurlCurrentProgress
        macCurlDuration = max(0.048, maxRemaining * Double(1 - macCurlCurrentProgress))
        macCurlAccelerated = true
        macCurlStartTime = CACurrentMediaTime()
    }

    private func stepMacCurl() {
        guard macCurlActive else {
            stopCurlDisplayLink()
            return
        }
        let elapsed = CACurrentMediaTime() - macCurlStartTime
        let rawT = min(1, max(0, elapsed / max(0.01, macCurlDuration)))
        let exp: Double = macCurlAccelerated ? 1.6 : 2.3
        let eased = CGFloat(1 - pow(1 - rawT, exp))
        let p = macCurlStartProgress + (1 - macCurlStartProgress) * eased
        macCurlCurrentProgress = p
        let curlFraction = macCurlForward ? p : (1 - p)
        let pt = PageCurlMath.tapTouchPoint(progress: curlFraction, width: bounds.width, height: bounds.height, twoPage: macCurlTwoPage)
        let state = PageCurlMath.solve(width: bounds.width, height: bounds.height, touchX: pt.x, touchY: pt.y, corner: .bottomRight, twoPage: macCurlTwoPage)
        curlView.render(state: state)
        if rawT >= 1 {
            let holdNext = macCurlLoopActive && macCurlQueuedSteps != 0 && (macCurlQueuedSteps > 0) == macCurlLoopForward
            stopCurlDisplayLink()
            macCurlActive = false
            if !holdNext {
                curlView.reset()
            }
            if let cb = macCurlCompletion {
                macCurlCompletion = nil
                cb(true)
            }
        }
    }

    private func finishMacCurl() {
        stopCurlDisplayLink()
        macCurlActive = false
        curlView.reset()
        if let cb = macCurlCompletion {
            macCurlCompletion = nil
            cb(false)
        }
    }

    private func captureMacSnapshot(of webView: WKWebView) async -> CGImage? {
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        config.afterScreenUpdates = false
        guard let image = try? await webView.takeSnapshot(configuration: config) else { return nil }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

/// Minimal pill shown on macOS while scrolling past a chapter's vertical boundary.
private final class MacPullCueView: NSView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var bgColor: NSColor = .windowBackgroundColor
    private var inkColor: NSColor = .labelColor
    private var accentColor: NSColor = .controlAccentColor
    private var isArmed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderWidth = 0.5
        icon.imageScaling = .scaleProportionallyDown
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func applyColors(background: NSColor, ink: NSColor, accent: NSColor) {
        bgColor = background
        inkColor = ink
        accentColor = accent
        updateLayerColors()
    }

    func configure(text: String, edge: ReaderPager.PullEdge, armed: Bool, showIcon: Bool, animated: Bool) {
        isArmed = armed
        label.stringValue = text
        icon.isHidden = !showIcon
        if showIcon {
            let symbol = edge == .next ? (armed ? "arrow.up" : "arrow.down") : (armed ? "arrow.down" : "arrow.up")
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        }
        updateLayerColors()
    }

    private func updateLayerColors() {
        let fg = isArmed ? accentColor : inkColor.withAlphaComponent(0.72)
        icon.contentTintColor = fg
        label.textColor = fg
        layer?.backgroundColor = bgColor.withAlphaComponent(0.94).cgColor
        layer?.borderColor = (isArmed ? accentColor.withAlphaComponent(0.42) : inkColor.withAlphaComponent(0.16)).cgColor
    }

    func preferredSize(maxWidth: CGFloat) -> CGSize {
        let iconW: CGFloat = icon.isHidden ? 0 : 13
        let gap: CGFloat = icon.isHidden ? 0 : 6
        let padX: CGFloat = 13
        let padY: CGFloat = 6
        let textMax = max(40, maxWidth - padX * 2 - iconW - gap)
        let textW = min(textMax, ceil(label.attributedStringValue.size().width) + 2)
        let textH = ceil(label.fittingSize.height)
        return CGSize(width: min(maxWidth, textW + padX * 2 + iconW + gap), height: max(28, textH + padY * 2))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        updateLayerColors()
        let padX: CGFloat = 13
        let iconW: CGFloat = icon.isHidden ? 0 : 13
        let gap: CGFloat = icon.isHidden ? 0 : 6
        if !icon.isHidden {
            icon.frame = CGRect(x: padX, y: (bounds.height - 13) / 2, width: iconW, height: 13)
        }
        let lh = ceil(label.fittingSize.height)
        let lx = padX + iconW + gap
        label.frame = CGRect(x: lx, y: (bounds.height - lh) / 2, width: max(0, bounds.width - lx - padX), height: lh)
    }
}
#endif

// MARK: - Shared Page-Curl DisplayLink & LRU Snapshot Cache (iOS & macOS)

extension ReaderPager {
    fileprivate func cancelCurl() {
        #if os(iOS)
        if curlActive {
            finishCurl(commit: false)
        } else {
            stopCurlDisplayLink()
            curlSnapshotToken &+= 1
            curlView.reset()
        }
        #else
        macCurlTaskToken &+= 1
        finishMacCurl()
        #endif
    }

    fileprivate func startCurlDisplayLink(_ onTick: @escaping () -> Void) {
        stopCurlDisplayLink()
        let proxy = CurlDisplayLinkProxy(onTick)
        curlProxy = proxy
        #if os(iOS)
        let link = CADisplayLink(target: proxy, selector: #selector(CurlDisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        curlDisplayLink = link
        #else
        let link = displayLink(target: proxy, selector: #selector(CurlDisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        curlDisplayLink = link
        #endif
    }

    fileprivate func stopCurlDisplayLink() {
        curlDisplayLink?.invalidate()
        curlDisplayLink = nil
        curlProxy = nil
    }

    fileprivate func invalidateCurlSnapshots() {
        curlSnapshotVersion &+= 1
        curlSnapshotCache.removeAll()
        curlSnapshotOrder.removeAll()
    }

    fileprivate func storeCurlSnapshot(_ image: CGImage, section: UInt32, page: Int) {
        let key = CurlSnapshotKey(
            section: section,
            page: page,
            width: Int(bounds.width.rounded()),
            height: Int(bounds.height.rounded()),
            version: curlSnapshotVersion
        )
        curlSnapshotCache[key] = image
        curlSnapshotOrder.removeAll { $0 == key }
        curlSnapshotOrder.append(key)
        while curlSnapshotOrder.count > 4 {
            let evicted = curlSnapshotOrder.removeFirst()
            curlSnapshotCache.removeValue(forKey: evicted)
        }
    }

    fileprivate func cachedCurlSnapshot(section: UInt32, page: Int) -> CGImage? {
        let key = CurlSnapshotKey(
            section: section,
            page: page,
            width: Int(bounds.width.rounded()),
            height: Int(bounds.height.rounded()),
            version: curlSnapshotVersion
        )
        return curlSnapshotCache[key]
    }
}

// MARK: - 自动翻页 (auto page turn)

extension SectionPage {
    /// The reader rejects taps if the document moved more than 4 CSS pixels during the press.
    /// Hold only our own scroll writes. WebKit still handles selection, links, lookup and swipes.
    func watchAutoScrollInput() -> () -> Void {
        let id = UUID().uuidString
        call("""
            (() => {
                window.__yyAutoScrollInput?.stop();
                const controller = new AbortController();
                const options = { capture: true, passive: true, signal: controller.signal };
                let resumeAt = 0;
                const release = () => { resumeAt = performance.now() + delay; };
                window.addEventListener('pointerdown', () => { resumeAt = Infinity; }, options);
                for (const event of ['pointerup', 'pointercancel', 'dragend', 'blur', 'wheel']) {
                    window.addEventListener(event, release, options);
                }
                window.__yyAutoScrollInput = {
                    id,
                    held: () => performance.now() < resumeAt || window.getSelection()?.isCollapsed === false,
                    stop() { controller.abort(); delete window.__yyAutoScrollInput; }
                };
            })()
            """, ["id": id, "delay": AutoPage.scrollResumeDelayMS])
        // A replacement SwiftUI task may already be driving the same document.
        return { [weak self] in
            self?.call("if (window.__yyAutoScrollInput?.id === id) window.__yyAutoScrollInput.stop()", ["id": id])
        }
    }
}

extension ReaderPager {
    /// The model that owns this pager, when it is the reader's delegate.
    var autoOwner: ReaderModel? { delegate as? ReaderModel }

    /// Include preloaded neighbours so the first click after crossing a chapter uses the same rules.
    func syncAutoPageMode() {
        slots.forEach(sendAutoPageMode)
    }

    private func sendAutoPageMode(to page: SectionPage) {
        page.call("document.documentElement.toggleAttribute('data-yy-auto-page', running)",
                  ["running": autoOwner?.autoPage.mode == .running])
    }

    /// What the current page is showing, measured in the page itself (counts and fractions only).
    func autoScreen(columns: Int) async -> AutoPageSample? {
        guard let cur = current, cur.isReady else { return nil }
        let generation = cur.generation
        guard let raw = await cur.ask("yy.autoScreen(c)", ["c": columns]) as? [String: Any],
              cur === current, cur.generation == generation else { return nil }
        let units = (raw["units"] as? NSNumber)?.intValue ?? 0
        let images = (raw["images"] as? NSNumber)?.intValue ?? 0
        let bottom = (raw["bottom"] as? NSNumber)?.doubleValue ?? 1_000_000
        var lines: [AutoPageLine] = []
        if let rows = raw["lines"] as? [[Any]] {
            for row in rows where row.count >= 3 {
                let l = (row[0] as? NSNumber)?.doubleValue ?? 0
                let r = (row[1] as? NSNumber)?.doubleValue ?? 0
                let y = (row[2] as? NSNumber)?.doubleValue ?? 0
                lines.append(AutoPageLine(left: l, right: r, bottom: min(1, max(0, y))))
            }
        }
        return AutoPageSample(units: units, images: images, chapterBottom: bottom, lines: lines)
    }

    /// True when the continuous scroll view is settled enough to drive.
    var autoScrollReady: Bool {
        mode == .scrolled && !continuousSwitching && !verticalTransitioning && !isReadingAloud && current?.isReady == true
    }

    /// Waits until the current page is laid out (and, for scrolling, ready to be scrolled).
    func autoWaitReady(scroll: Bool, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let cur = current, cur.isReady, !cur.settling, webViewWindowVisible,
               mode == (scroll ? .scrolled : .paginated),
               !scroll || autoScrollReady {
                return true
            }
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(60))
        }
        return false
    }

    private var webViewWindowVisible: Bool {
        guard let webView = current?.webView else { return false }
        #if os(iOS)
        return webView.window != nil && !webView.isHidden && webView.alpha > 0.01
        #else
        return webView.window != nil && !webView.isHidden && webView.alphaValue > 0.01
        #endif
    }

    /// One auto turn: silent, and only when the current page is settled.
    func autoStep(section: UInt32?, page: Int) async -> AutoPageStep {
        #if os(iOS)
        let gestureBusy = holding || coverActive || curlActive
        #else
        let gestureBusy = false
        #endif
        guard let cur = current, let sec = cur.section, sec == section, cur.page == page,
              mode == .paginated, !isVertical, !isReadingAloud, !gestureBusy, pendingTurn == 0
        else { return .blocked }
        guard cur.isReady else { return .waiting }
        guard let layout = cur.layout, layout.pageCount > 0 else { return .waiting }
        if page + 1 < layout.pageCount { return .ready }
        guard let i = slots.firstIndex(where: { $0 === cur }) else { return .blocked }
        let j = i + 1
        guard slots.indices.contains(j) else { return .end }
        return slots[j].isReady ? .ready : .waiting
    }

    /// Turns one page forward without sound or haptics. The landing resets the countdown through
    /// `pagerMoved` → `autoPage.reset()`.
    func autoTurnForward() async {
        guard mode == .paginated, !isVertical, let cur = current else { return }
        let before = (cur.section, cur.page)
        turn(forward: true, silent: true)
        // macOS turns asynchronously; wait for the landing so the caller sees a settled page.
        for _ in 0..<60 {
            let now = (current?.section, current?.page)
            if now != before { return }
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return }
        }
    }

    /// Measure the viewport and input together so a hold at the bottom also defers a chapter turn.
    func autoScrollGeometry() async -> (y: Double, maxY: Double, height: Double, interacting: Bool)? {
        guard let cur = current, cur.isReady, mode == .scrolled else { return nil }
        // A paginated document also reports maxY == 0. Never treat that as a section end.
        guard let raw = await cur.ask(
            """
            document.documentElement.dataset.yyMode === 'scrolled' && document.scrollingElement
                ? [window.scrollY, document.scrollingElement.scrollHeight, window.innerHeight,
                   window.__yyAutoScrollInput?.held() ? 1 : 0] : null
            """
        ) as? [Double], raw.count == 4, raw[2] > 0, cur === current else { return nil }
        var interacting = raw[3] != 0
        #if os(iOS)
        // The scroll view can take over from the DOM with pointercancel and keep coasting.
        let scroll = cur.webView.scrollView
        interacting = interacting || scroll.isTracking || scroll.isDragging || scroll.isDecelerating
        #endif
        return (raw[0], max(0, raw[1] - raw[2]), raw[2], interacting)
    }

    func autoScrollTo(y: Double) {
        guard autoScrollReady else { return }
        // A press can arrive after the geometry read but before this queued write.
        current?.call("if (!window.__yyAutoScrollInput?.held()) window.scrollTo(0, y)", ["y": y])
    }

    /// At the bottom of the current section: hand over to the next one through the built-in
    /// continuous chapter swap.
    func autoScrollEnd() async -> AutoPageStep {
        guard mode == .scrolled, let cur = current, let i = slots.firstIndex(where: { $0 === cur }) else {
            return .blocked
        }
        if continuousSwitching || verticalTransitioning { return .waiting }
        let j = i + 1
        guard slots.indices.contains(j) else { return .end }
        guard slots[j].isReady else { return .waiting }
        handleContinuousEdge(forward: true, carry: 0)
        return .ready
    }
}
