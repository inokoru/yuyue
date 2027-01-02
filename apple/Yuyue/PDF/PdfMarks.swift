import PDFKit
import SwiftUI
import YuyueCore
import os

/// A PDF page as 语阅 draws it: the colours of highlights laid under the ink, as a marker on
/// paper would be, and on the phone 夜间 (views there take no filters). Nothing is written
/// into the file.
nonisolated final class MarkedPage: PDFPage {
    /// 夜间 by document: the colours laid on lighter, and on the phone the page turned round here.
    private static let nightDocuments = OSAllocatedUnfairLock(initialState: Set<ObjectIdentifier>())
    /// The colour behind each marked line, in page space, by page. Kept outside the page: the
    /// document makes its pages without running their Swift initialisers, and draws them on
    /// threads of its own.
    private static let allFills = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: [(CGRect, CGColor)]]())

    static func setNight(_ night: Bool, for document: PDFDocument?) {
        guard let document else { return }
        let key = ObjectIdentifier(document)
        nightDocuments.withLock {
            if night { _ = $0.insert(key) } else { _ = $0.remove(key) }
        }
    }

    static func clearNight(for key: ObjectIdentifier) {
        nightDocuments.withLock { _ = $0.remove(key) }
    }

    private var isNight: Bool {
        guard let document else { return false }
        let key = ObjectIdentifier(document)
        return Self.nightDocuments.withLock { $0.contains(key) }
    }

    deinit {
        let key = ObjectIdentifier(self)
        Self.allFills.withLock { _ = $0.removeValue(forKey: key) }
    }

    var fills: [(CGRect, CGColor)] {
        get {
            let key = ObjectIdentifier(self)
            return Self.allFills.withLock { $0[key] ?? [] }
        }
        set {
            let key = ObjectIdentifier(self)
            Self.allFills.withLock { $0[key] = newValue.isEmpty ? nil : newValue }
        }
    }

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
        let night = isNight
        #if os(macOS)
        // Subtle hairline page frame so printed pages rest cleanly on any paper desk color.
        if !night {
            let r = bounds(for: box)
            context.saveGState()
            context.setStrokeColor(CGColor(gray: 0, alpha: 0.085))
            context.setLineWidth(max(0.5, min(r.width, r.height) * 0.0009))
            context.stroke(r.insetBy(dx: 0.25, dy: 0.25))
            context.restoreGState()
        }
        #else
        // Pages run edge to edge on white: a hairline at the foot of each is where one ends.
        if !night, let doc = document, doc.index(for: self) < doc.pageCount - 1 {
            let r = bounds(for: box)
            context.saveGState()
            context.setFillColor(CGColor(gray: 0, alpha: 0.08))
            context.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: max(0.5, r.height * 0.0008)))
            context.restoreGState()
        }
        #endif
        let fills = self.fills
        if !fills.isEmpty {
            context.saveGState()
            // Multiplied, so the ink stays as dark as it was; at night half as strong, as the
            // page turned round makes a pale colour deep.
            context.setBlendMode(.multiply)
            context.setAlpha(night ? 0.5 : 1)
            for (rect, colour) in fills {
                context.setFillColor(colour)
                context.fill(rect)
            }
            context.restoreGState()
        }
        #if os(iOS)
        guard night else { return }
        // Turned round, then softened: the paper a deep grey, the ink a warm light grey.
        let rect = bounds(for: box)
        context.saveGState()
        context.setBlendMode(.difference)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.setBlendMode(.multiply)
        context.setFillColor(CGColor(srgbRed: 0.86, green: 0.84, blue: 0.8, alpha: 1))
        context.fill(rect)
        context.setBlendMode(.lighten)
        context.setFillColor(CGColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1))
        context.fill(rect)
        context.restoreGState()
        #endif
    }
}

/// Behind the pages: the paper's own white, so a page filling the window has no edge to show.
enum PdfDesk {
    static let color = Color.white
}

nonisolated final class MarkedPages: NSObject, PDFDocumentDelegate, Sendable {
    static let shared = MarkedPages()
    func classForPage() -> AnyClass { MarkedPage.self }
}

/// The line under a highlight that is a line: 波浪线, 下划线, 点线.
nonisolated final class MarkAnnotation: PDFAnnotation {
    var markID = ""
    var style = MarkStyle.yellow
    var isNight = false

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let r = bounds
        context.saveGState()
        defer { context.restoreGState() }
        switch style {
        case .yellow, .blue, .pink:
            break
        case .underline:
            // Editorial double-rule underline in warm camel ink with subtle echo hairline.
            let primary = max(0.85, r.height * 0.065)
            let echo = max(0.5, primary * 0.58)
            let gap = max(1.4, primary * 1.65)
            let y1 = r.minY + gap + echo * 0.5
            let y2 = r.minY + echo * 0.5
            context.setLineCap(.round)
            context.setStrokeColor(Self.lineInk(night: isNight, alpha: 0.88))
            context.setLineWidth(primary)
            context.move(to: CGPoint(x: r.minX, y: y1))
            context.addLine(to: CGPoint(x: r.maxX, y: y1))
            context.strokePath()
            context.setStrokeColor(Self.lineInk(night: isNight, alpha: 0.42))
            context.setLineWidth(echo)
            context.move(to: CGPoint(x: r.minX, y: y2))
            context.addLine(to: CGPoint(x: r.maxX, y: y2))
            context.strokePath()
        case .dotted:
            // Spacious crisp circular pearls in warm camel ink.
            let d = max(1.3, r.height * 0.095)
            let rad = d / 2
            let pitch = max(4.2, d * 3.5)
            let y = r.minY + rad + 0.5
            context.setFillColor(Self.lineInk(night: isNight, alpha: 0.82))
            var x = r.minX + pitch / 2
            while x <= r.maxX - rad {
                context.fillEllipse(in: CGRect(x: x - rad, y: y - rad, width: d, height: d))
                x += pitch
            }
        case .wave:
            // Silky low-amplitude warm vermilion sine wave.
            let a = max(0.85, r.height * 0.065)
            let step = max(3.6, a * 3.4)
            context.setStrokeColor(Self.wave)
            context.setLineWidth(max(0.75, r.height * 0.055))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            var x = r.minX
            let y = r.minY + a + 0.4
            context.move(to: CGPoint(x: x, y: y))
            var up = true
            while x < r.maxX {
                let next = min(r.maxX, x + step)
                let frac = (next - x) / step
                context.addQuadCurve(to: CGPoint(x: next, y: y), control: CGPoint(x: (x + next) / 2, y: y + (up ? a : -a) * frac))
                x = next
                up.toggle()
            }
            context.strokePath()
        }
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
        CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }

    static func fill(_ style: MarkStyle) -> CGColor {
        switch style {
        case .blue: rgb(207, 230, 244)
        case .pink: rgb(246, 199, 192)
        default: rgb(251, 231, 160)
        }
    }

    private static func lineInk(night: Bool, alpha: Double) -> CGColor {
        night ? rgb(194, 150, 109, alpha) : rgb(142, 104, 66, alpha)
    }
    private static let wave = rgb(222, 114, 98)
}

/// Keeps the highlights on the pages in step with the book's marks.
final class MarkPainter {
    private var drawn: [MarkAnnotation] = []
    /// Where each mark lies, line by line, to find the one under the pointer.
    private var lines: [(page: PDFPage, rect: CGRect, id: String)] = []
    private var filled: Set<PDFPage> = []
    private struct VisualKey: Equatable {
        let id: String
        let style: MarkStyle
        let section: UInt32
        let startSentence: UInt32
        let startOffset: UInt32
        let endSentence: UInt32
        let endOffset: UInt32

        init(_ m: Mark) {
            id = m.id
            style = m.style
            section = m.section
            startSentence = m.start.sentence
            startOffset = m.start.offset
            endSentence = m.end.sentence
            endOffset = m.end.offset
        }
    }

    private var shown: [VisualKey]?

    func paint(_ marks: [Mark], night: Bool, in model: PdfModel, view: PDFView) {
        MarkedPage.setNight(night, for: model.document)
        let keys = marks.map(VisualKey.init)
        guard keys != shown else { return }
        shown = keys
        var touched = filled
        for a in drawn {
            if let page = a.page { touched.insert(page) }
            a.page?.removeAnnotation(a)
        }
        for page in filled { (page as? MarkedPage)?.fills = [] }
        drawn = []
        lines = []
        filled = []
        for mark in marks {
            for piece in model.selections(of: mark) {
                for line in piece.selectionsByLine() {
                    guard let page = line.pages.first else { continue }
                    let r = line.bounds(for: page)
                    guard r.width > 0.5, r.height > 0.5 else { continue }
                    lines.append((page, r, mark.id))
                    touched.insert(page)
                    if mark.style.fills {
                        (page as? MarkedPage)?.fills.append((r, MarkAnnotation.fill(mark.style)))
                        filled.insert(page)
                    } else {
                        let a = MarkAnnotation(bounds: r, forType: .stamp, withProperties: nil)
                        a.markID = mark.id
                        a.style = mark.style
                        a.isNight = night
                        page.addAnnotation(a)
                        drawn.append(a)
                    }
                }
            }
        }
        for page in touched { view.annotationsChanged(on: page) }
    }

    /// Draws the coloured pages again, after 夜间 changed.
    func refresh(_ view: PDFView, night: Bool) {
        MarkedPage.setNight(night, for: view.document)
        for a in drawn { a.isNight = night }
        for page in filled { view.annotationsChanged(on: page) }
    }

    /// The highlight under a point on a page, if any.
    func mark(at point: CGPoint, on page: PDFPage) -> String? {
        lines.last { $0.page == page && $0.rect.insetBy(dx: -1, dy: -2).contains(point) }?.id
    }
}
