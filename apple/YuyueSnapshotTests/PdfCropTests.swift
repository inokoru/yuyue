import CoreGraphics
import Foundation
import PDFKit
import Testing
import YuyueCore
@testable import Yuyue

struct PdfCropTests {
    @Test func fitCroppedRotatedAndFacingPages() {
        let page = CGSize(width: 300, height: 400)
        let room = CGSize(width: 900, height: 400)
        #expect(PdfFit.width.scale(page: page, viewport: room, rotation: 0, columns: 1) == 3)
        #expect(PdfFit.height.scale(page: page, viewport: room, rotation: 0, columns: 1) == 1)
        #expect(PdfFit.page.scale(page: page, viewport: room, rotation: 0, columns: 1) == 1)
        #expect(PdfFit.width.scale(page: page, viewport: room, rotation: 90, columns: 2) == 1.125)
        #expect(PdfFit.page.scale(page: page, viewport: room, rotation: 270, columns: 2) == 1.125)
        #expect(PdfFit.width.scale(page: page, viewport: .zero, rotation: 0, columns: 1) == nil)
    }

    @Test func horizontalPagingAndBookSpreadsAlignAcrossSingleAndTwoUp() {
        // Single page horizontal turns
        #expect(PdfPaging.spreadCount(pageCount: 0, twoUp: false) == 0)
        #expect(PdfPaging.spreadCount(pageCount: 5, twoUp: false) == 5)
        #expect(PdfPaging.stepPage(from: 0, forward: false, twoUp: false, pageCount: 5) == 0)
        #expect(PdfPaging.stepPage(from: 0, forward: true, twoUp: false, pageCount: 5) == 1)
        #expect(PdfPaging.stepPage(from: 4, forward: true, twoUp: false, pageCount: 5) == 4)

        // Two-page book spreads: [0], [1, 2], [3, 4] for 5 pages; [0], [1, 2], [3] for 4 pages
        #expect(PdfPaging.spreadCount(pageCount: 1, twoUp: true) == 1)
        #expect(PdfPaging.spreadCount(pageCount: 4, twoUp: true) == 3)
        #expect(PdfPaging.spreadCount(pageCount: 5, twoUp: true) == 3)
        #expect(PdfPaging.pagesInSpread(0, pageCount: 5, twoUp: true) == [0])
        #expect(PdfPaging.pagesInSpread(1, pageCount: 5, twoUp: true) == [1, 2])
        #expect(PdfPaging.pagesInSpread(2, pageCount: 5, twoUp: true) == [3, 4])
        #expect(PdfPaging.pagesInSpread(2, pageCount: 4, twoUp: true) == [3])
        #expect(PdfPaging.spreadIndex(forPage: 0, pageCount: 5, twoUp: true) == 0)
        #expect(PdfPaging.spreadIndex(forPage: 1, pageCount: 5, twoUp: true) == 1)
        #expect(PdfPaging.spreadIndex(forPage: 2, pageCount: 5, twoUp: true) == 1)
        #expect(PdfPaging.spreadIndex(forPage: 4, pageCount: 5, twoUp: true) == 2)

        // Stepping forward/backward from either half of a spread lands on the adjacent spread
        #expect(PdfPaging.stepPage(from: 0, forward: true, twoUp: true, pageCount: 5) == 1)
        #expect(PdfPaging.stepPage(from: 1, forward: true, twoUp: true, pageCount: 5) == 3)
        #expect(PdfPaging.stepPage(from: 2, forward: true, twoUp: true, pageCount: 5) == 3)
        #expect(PdfPaging.stepPage(from: 3, forward: true, twoUp: true, pageCount: 5) == 3)
        #expect(PdfPaging.stepPage(from: 4, forward: false, twoUp: true, pageCount: 5) == 1)
        #expect(PdfPaging.stepPage(from: 2, forward: false, twoUp: true, pageCount: 5) == 0)

        // Desktop edge click zones
        #expect(PdfPaging.desktopTapAction(x: 100, width: 1000) == .prev)
        #expect(PdfPaging.desktopTapAction(x: 500, width: 1000) == .menu)
        #expect(PdfPaging.desktopTapAction(x: 900, width: 1000) == .next)
        #expect(PdfPaging.desktopTapAction(x: 10, width: 0) == .menu)
    }

    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func makeCanvas(
        width: Int,
        height: Int,
        bg: (UInt8, UInt8, UInt8) = (255, 255, 255),
        fillRect: (x0: Int, y0: Int, x1: Int, y1: Int, color: (UInt8, UInt8, UInt8))? = nil
    ) -> [UInt8] {
        var buf = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 4
                buf[off] = bg.0
                buf[off + 1] = bg.1
                buf[off + 2] = bg.2
                buf[off + 3] = 255
            }
        }
        if let r = fillRect {
            for y in max(0, r.y0)..<min(height, r.y1) {
                for x in max(0, r.x0)..<min(width, r.x1) {
                    let off = (y * width + x) * 4
                    buf[off] = r.color.0
                    buf[off + 1] = r.color.1
                    buf[off + 2] = r.color.2
                }
            }
        }
        return buf
    }

    @Test func detectsMarginsOnWhiteAndYellowedPaperWhileIgnoringSpeckles() throws {
        var canvas = Self.makeCanvas(
            width: 200,
            height: 300,
            bg: (246, 240, 224),
            fillRect: (x0: 40, y0: 45, x1: 160, y1: 255, color: (30, 30, 30))
        )
        // Single isolated scanner dust pixel inside margin should be ignored.
        let dust = (12 * 200 + 10) * 4
        canvas[dust] = 10
        canvas[dust + 1] = 10
        canvas[dust + 2] = 10

        let detected = try #require(PdfCrop.detectBounds(rgba: canvas, width: 200, height: 300))
        #expect(abs(detected.x - (0.20 - 0.018)) < 0.015)
        #expect(abs(detected.y - (0.15 - 0.014)) < 0.015)
        #expect(abs(detected.width - (0.60 + 0.036)) < 0.02)
        #expect(abs(detected.height - (0.70 + 0.028)) < 0.02)
    }

    @Test func skipsDarkCoverAndReturnsNilForBlankOrTinyPages() {
        let darkCover = Self.makeCanvas(width: 200, height: 300, bg: (28, 32, 40))
        #expect(PdfCrop.detectBounds(rgba: darkCover, width: 200, height: 300) == .full)

        let blank = Self.makeCanvas(width: 200, height: 300, bg: (255, 255, 255))
        #expect(PdfCrop.detectBounds(rgba: blank, width: 200, height: 300) == nil)

        let tiny = Self.makeCanvas(
            width: 200,
            height: 300,
            bg: (255, 255, 255),
            fillRect: (x0: 90, y0: 270, x1: 110, y1: 280, color: (20, 20, 20))
        )
        #expect(PdfCrop.detectBounds(rgba: tiny, width: 200, height: 300) == nil)
    }

    @Test func buildPlanPreservesOddEvenGutterAndFullBleedCover() {
        let evenPage = PdfCropRect(x: 0.16, y: 0.10, width: 0.70, height: 0.80)
        let oddPage = PdfCropRect(x: 0.10, y: 0.10, width: 0.70, height: 0.80)
        let plan = PdfCrop.buildPlan(
            pageCount: 10,
            sampled: [
                0: .full,
                1: oddPage,
                2: evenPage,
                3: oddPage,
                4: nil,
            ]
        )

        #expect(plan.rect(for: 0) == .full)
        #expect(abs(plan.rect(for: 2).x - 0.16) < 0.001)
        #expect(abs(plan.rect(for: 3).x - 0.10) < 0.001)
        // Sparse page 4 falls back to even reference instead of blowing up.
        #expect(plan.rect(for: 4) == plan.even)
        // Un-sampled page 7 inherits odd reference.
        #expect(plan.rect(for: 7) == plan.odd)
    }

    @Test func mapsTopDownCropRectToBottomLeftPdfCoordinates() {
        let original = CGRect(x: 0, y: 0, width: 600, height: 800)
        let crop = PdfCropRect(x: 0.1, y: 0.2, width: 0.8, height: 0.5)
        let mapped = crop.pdfCropBox(in: original)
        #expect(abs(mapped.minX - 60) < 0.01)
        #expect(abs(mapped.width - 480) < 0.01)
        // Top 20% + height 50% => bottom margin is 30% => y = 240
        #expect(abs(mapped.minY - 240) < 0.01)
        #expect(abs(mapped.height - 400) < 0.01)
    }

    @Test func analyzesSampleFixturePdfAndTrimsMarginsWithoutClippingText() async throws {
        let pdfURL = Self.repoRoot().appending(path: "fixtures/books/sample.pdf")
        try #require(FileManager.default.fileExists(atPath: pdfURL.path))

        let plan = await PdfCrop.analyze(url: pdfURL, focusPage: 0)
        let rect0 = plan.rect(for: 0)
        #expect(!rect0.isFull)
        // sample.pdf draws into x=[56..539], y=[56..786] inside 595x842 => ~9.4% horizontal margin
        #expect(rect0.x > 0.04 && rect0.x < 0.12)
        #expect(rect0.width > 0.78 && rect0.width < 0.92)

        let doc = try #require(PDFDocument(url: pdfURL))
        let page0 = try #require(doc.page(at: 0))
        let origBox = page0.bounds(for: .cropBox)
        let croppedBox = rect0.pdfCropBox(in: origBox)
        #expect(croppedBox.width < origBox.width)
        #expect(croppedBox.height < origBox.height)

        // Verify the first line of text sits safely inside the cropped box.
        let sel = try #require(page0.selection(for: NSRange(location: 0, length: 4)))
        let textBounds = sel.bounds(for: page0)
        #expect(croppedBox.insetBy(dx: -2, dy: -2).contains(textBounds))
    }

    @Test func pdfReflowRoundTripAndUnifiedNotes() throws {
        let pdfURL = Self.repoRoot().appending(path: "fixtures/books/sample.pdf")
        try #require(FileManager.default.fileExists(atPath: pdfURL.path))

        let tmp = FileManager.default.temporaryDirectory
            .appending(path: "yuyue-pdf-reflow-swift-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let core = try YuyueCore.open(dataDir: tmp.path, deviceName: "Mac", platform: "macos")
        let pdf = try core.importBook(path: pdfURL.path)
        let res = try core.preparePdfReflow(pdfBookId: pdf.id, sourcePath: nil)
        #expect(res.state == .ready)
        #expect(!res.reflowBookId.isEmpty)
        #expect(res.totalPages == 5)
        #expect(res.textPages == 5)

        // Shelf shows only the parent PDF, never the hidden reflow derivative.
        let books = try core.books()
        #expect(books.count == 1)
        #expect(books[0].id == pdf.id)

        // Page <-> reflow position mapping round-trips monotonically and mirrors progress.
        let pos3 = try core.pdfReflowPositionForPage(pdfBookId: pdf.id, page: 3)
        let pageBack = try core.pdfPageForReflowPosition(pdfBookId: pdf.id, section: pos3.section, sentence: pos3.sentence)
        #expect(pageBack >= 2 && pageBack <= 4)
        try core.saveProgress(bookId: res.reflowBookId, position: pos3)
        let parentProg = try #require(try core.progress(bookId: pdf.id))
        #expect(parentProg.position.sentence == pageBack)

        // Reflow marks stay isolated in per-view `marks()` yet unify under parent PDF in `mark_index`.
        _ = try core.rebuildMarkIndex()
        let reflowMark = try core.addMark(
            book: res.reflowBookId,
            section: pos3.section,
            start: TextPoint(sentence: pos3.sentence, offset: 0),
            end: TextPoint(sentence: pos3.sentence, offset: 4),
            text: "情郁于中",
            style: .yellow,
            note: "重排笔记"
        )
        #expect(try core.marks(book: pdf.id).isEmpty)
        #expect(try core.marks(book: res.reflowBookId).count == 1)
        let indexed = try core.queryMarkIndex(filter: MarkIndexFilter(bookId: pdf.id, sort: .readingOrder))
        #expect(indexed.items.count == 1)
        #expect(indexed.items[0].mark.id == reflowMark.id)
    }

    #if os(macOS)
    @MainActor @Test func macOSMarkingPDFViewFitPageConvergesWithoutZoomFeedback() throws {
        let pdfURL = Self.repoRoot().appending(path: "fixtures/books/sample.pdf")
        try #require(FileManager.default.fileExists(atPath: pdfURL.path))
        let doc = try #require(PDFDocument(url: pdfURL))

        let view = MarkingPDFView(frame: NSRect(x: 0, y: 0, width: 1040, height: 660))
        view.document = doc
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 12, left: 24, bottom: 16, right: 24)
        view.layoutSubtreeIfNeeded()

        view.configureScrollChrome()
        view.fitPage(.page)
        let wideScale = view.scaleFactor
        #expect(wideScale > 0.3 && wideScale < 1.5)

        // Repeated layout / fitPage passes must stay idempotent (no zoom blow-up loop).
        for _ in 0..<5 {
            view.layout()
            view.fitPage(.page)
        }
        #expect(abs(view.scaleFactor - wideScale) < 0.002)

        // Narrowing viewport (opening right side panel) shrinks scale cleanly with no scrollers.
        view.frame = NSRect(x: 0, y: 0, width: 480, height: 660)
        view.layoutSubtreeIfNeeded()
        view.fitPage(.page)
        let narrowScale = view.scaleFactor
        #expect(narrowScale > 0.3 && narrowScale < wideScale)
        for _ in 0..<5 {
            view.layout()
            view.fitPage(.page)
        }
        #expect(abs(view.scaleFactor - narrowScale) < 0.002)

        if let scrollView = view.documentView?.enclosingScrollView {
            #expect(!scrollView.hasVerticalScroller)
            #expect(!scrollView.hasHorizontalScroller)
        }
    }
    #endif
}
