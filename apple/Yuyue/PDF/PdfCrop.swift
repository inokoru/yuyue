import CoreGraphics
import Foundation
import PDFKit

/// Normalized top-down content region `[0, 1] × [0, 1]` inside a PDF page's original crop box.
nonisolated struct PdfCropRect: Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    static let full = PdfCropRect(x: 0, y: 0, width: 1, height: 1)

    var maxX: Double { min(1, x + width) }
    var maxY: Double { min(1, y + height) }

    var isFull: Bool {
        x <= 0.002 && y <= 0.002 && width >= 0.996 && height >= 0.996
    }

    func union(_ other: PdfCropRect) -> PdfCropRect {
        let x0 = min(x, other.x)
        let y0 = min(y, other.y)
        let x1 = max(maxX, other.maxX)
        let y1 = max(maxY, other.maxY)
        return PdfCropRect(x: x0, y: y0, width: max(0.01, x1 - x0), height: max(0.01, y1 - y0))
    }

    /// Ensures cropping never zooms in too aggressively on sparse pages.
    func clampedMinimum(minWidth: Double = 0.42, minHeight: Double = 0.35) -> PdfCropRect {
        if width >= minWidth && height >= minHeight {
            return width >= 0.97 && height >= 0.97 ? .full : self
        }
        var x0 = x
        var x1 = maxX
        var y0 = y
        var y1 = maxY
        if x1 - x0 < minWidth {
            let cx = (x0 + x1) * 0.5
            x0 = max(0, cx - minWidth * 0.5)
            x1 = min(1, x0 + minWidth)
            x0 = max(0, x1 - minWidth)
        }
        if y1 - y0 < minHeight {
            let cy = (y0 + y1) * 0.5
            y0 = max(0, cy - minHeight * 0.5)
            y1 = min(1, y0 + minHeight)
            y0 = max(0, y1 - minHeight)
        }
        let w = x1 - x0
        let h = y1 - y0
        if w >= 0.97 && h >= 0.97 { return .full }
        return PdfCropRect(x: x0, y: y0, width: w, height: h)
    }

    /// Maps top-down normalized coordinates onto PDF page space (origin bottom-left).
    func pdfCropBox(in originalBox: CGRect) -> CGRect {
        guard !isFull, originalBox.width > 1, originalBox.height > 1 else { return originalBox }
        let rx = originalBox.minX + x * originalBox.width
        let rw = max(1, width * originalBox.width)
        let ry = originalBox.minY + (1.0 - y - height) * originalBox.height
        let rh = max(1, height * originalBox.height)
        return CGRect(x: rx, y: ry, width: rw, height: rh).intersection(originalBox)
    }
}

/// Sampled odd/even margin crop plan for a PDF document, plus exact overrides for verified pages.
nonisolated struct PdfCropPlan: Equatable, Sendable {
    let even: PdfCropRect
    let odd: PdfCropRect
    let perPage: [Int: PdfCropRect]

    static let identity = PdfCropPlan(even: .full, odd: .full, perPage: [:])

    func rect(for pageIndex: Int) -> PdfCropRect {
        if let exact = perPage[pageIndex] { return exact }
        return pageIndex.isMultiple(of: 2) ? even : odd
    }
}

/// Automatic white-margin detection for both text-based and scanned PDFs.
nonisolated enum PdfCrop {
    /// Detects the tight padded content rectangle in an RGBA8 bitmap rendered over paper background.
    /// Returns `nil` when the page is blank or too sparse to crop safely on its own; returns `.full`
    /// when the page is dark, full-bleed, or already fills the page.
    static func detectBounds(rgba: [UInt8], width: Int, height: Int) -> PdfCropRect? {
        rgba.withUnsafeBufferPointer { buf in
            detectBounds(rgba: buf, width: width, height: height)
        }
    }

    static func detectBounds(rgba: UnsafeBufferPointer<UInt8>, width: Int, height: Int) -> PdfCropRect? {
        guard width >= 16, height >= 16, rgba.count >= width * height * 4 else { return .full }

        // 1. Estimate background RGB from a slightly inset border ring so thin scanner edge lines
        //    don't skew the background reading.
        let inset = max(1, min(width, height) / 40)
        var ringR: [UInt8] = []
        var ringG: [UInt8] = []
        var ringB: [UInt8] = []
        ringR.reserveCapacity((width + height) * 2)
        ringG.reserveCapacity((width + height) * 2)
        ringB.reserveCapacity((width + height) * 2)

        func samplePixel(_ x: Int, _ y: Int) {
            let off = (y * width + x) * 4
            ringR.append(rgba[off])
            ringG.append(rgba[off + 1])
            ringB.append(rgba[off + 2])
        }

        let topRow = inset
        let botRow = height - 1 - inset
        for x in stride(from: inset, through: width - 1 - inset, by: 2) {
            samplePixel(x, topRow)
            samplePixel(x, botRow)
        }
        let leftCol = inset
        let rightCol = width - 1 - inset
        for y in stride(from: inset, through: height - 1 - inset, by: 2) {
            samplePixel(leftCol, y)
            samplePixel(rightCol, y)
        }
        guard !ringR.isEmpty else { return .full }

        ringR.sort()
        ringG.sort()
        ringB.sort()
        let p75 = min(ringR.count - 1, (ringR.count * 3) / 4)
        let bgR = Int(ringR[p75])
        let bgG = Int(ringG[p75])
        let bgB = Int(ringB[p75])

        let bgLuma = (bgR * 299 + bgG * 587 + bgB * 114) / 1000
        if bgLuma < 170 { return .full }

        // If less than 45% of the border ring matches the paper background, it's a full-bleed cover/photo.
        var bgMatches = 0
        for i in ringR.indices {
            let dr = abs(Int(ringR[i]) - bgR)
            let dg = abs(Int(ringG[i]) - bgG)
            let db = abs(Int(ringB[i]) - bgB)
            if max(dr, max(dg, db)) <= 28 { bgMatches += 1 }
        }
        if Double(bgMatches) / Double(ringR.count) < 0.45 { return .full }

        // 2. Project ink pixels across rows and columns (skipping a 1-2px outermost scanner border).
        let edgeGuard = max(1, min(width, height) / 80)
        let xStart = edgeGuard
        let xEnd = width - 1 - edgeGuard
        let yStart = edgeGuard
        let yEnd = height - 1 - edgeGuard
        guard xEnd > xStart, yEnd > yStart else { return .full }

        let rowThreshold = max(2, width / 160)
        let colThreshold = max(2, height / 160)
        let inkDelta = 24

        var rowCounts = [Int](repeating: 0, count: height)
        var colCounts = [Int](repeating: 0, count: width)

        for y in yStart...yEnd {
            let rowOff = y * width * 4
            var rCount = 0
            for x in xStart...xEnd {
                let off = rowOff + x * 4
                let dr = abs(Int(rgba[off]) - bgR)
                let dg = abs(Int(rgba[off + 1]) - bgG)
                let db = abs(Int(rgba[off + 2]) - bgB)
                if max(dr, max(dg, db)) > inkDelta {
                    rCount += 1
                    colCounts[x] += 1
                }
            }
            rowCounts[y] = rCount
        }

        var minY = -1
        var maxY = -1
        for y in yStart...yEnd where rowCounts[y] >= rowThreshold {
            if minY < 0 { minY = y }
            maxY = y
        }
        var minX = -1
        var maxX = -1
        for x in xStart...xEnd where colCounts[x] >= colThreshold {
            if minX < 0 { minX = x }
            maxX = x
        }
        guard minX >= 0, maxX >= minX, minY >= 0, maxY >= minY else { return nil }

        // 3. Convert to normalized coordinates with breathing margin.
        let padX = 0.018
        let padY = 0.014
        let rawX0 = Double(minX) / Double(width)
        let rawX1 = Double(maxX + 1) / Double(width)
        let rawY0 = Double(minY) / Double(height)
        let rawY1 = Double(maxY + 1) / Double(height)

        let x0 = max(0.0, rawX0 - padX)
        let x1 = min(1.0, rawX1 + padX)
        let y0 = max(0.0, rawY0 - padY)
        let y1 = min(1.0, rawY1 + padY)
        let cw = x1 - x0
        let ch = y1 - y0

        // Too sparse (e.g. half-title or lone page number): let caller fall back to document reference.
        if cw < 0.25 || ch < 0.18 { return nil }
        if cw >= 0.97 && ch >= 0.97 { return .full }
        return PdfCropRect(x: x0, y: y0, width: cw, height: ch).clampedMinimum()
    }

    static func sampleIndices(pageCount: Int, around focusPage: Int = 0, limit: Int = 12) -> [Int] {
        guard pageCount > 0 else { return [] }
        if pageCount <= limit { return Array(0..<pageCount) }
        var picked: [Int] = []
        var seen = Set<Int>()
        func add(_ idx: Int) {
            let clamped = min(max(0, idx), pageCount - 1)
            if seen.insert(clamped).inserted { picked.append(clamped) }
        }
        add(0)
        add(focusPage)
        if focusPage + 1 < pageCount { add(focusPage + 1) }
        if focusPage > 0 { add(focusPage - 1) }

        let interiorStart = pageCount >= 4 ? 1 : 0
        let interiorSpan = max(1, pageCount - interiorStart)
        let slots = max(1, limit - picked.count)
        for s in 0..<slots {
            let idx = interiorStart + (s * interiorSpan) / slots
            add(idx)
            if picked.count < limit, idx + 1 < pageCount { add(idx + 1) }
        }
        return picked.prefix(limit).sorted()
    }

    static func buildPlan(pageCount: Int, sampled: [Int: PdfCropRect?]) -> PdfCropPlan {
        var evenUnion: PdfCropRect?
        var oddUnion: PdfCropRect?

        for (index, maybeRect) in sampled {
            guard let rect = maybeRect, !rect.isFull else { continue }
            // Skip cover page (index 0) when computing interior parity reference for multi-page books.
            if index == 0 && pageCount >= 4 { continue }
            if index.isMultiple(of: 2) {
                evenUnion = evenUnion?.union(rect) ?? rect
            } else {
                oddUnion = oddUnion?.union(rect) ?? rect
            }
        }

        let fallback = evenUnion ?? oddUnion ?? .full
        let evenRef = (evenUnion ?? fallback).clampedMinimum()
        let oddRef = (oddUnion ?? fallback).clampedMinimum()

        var perPage: [Int: PdfCropRect] = [:]
        for (index, maybeRect) in sampled {
            let ref = index.isMultiple(of: 2) ? evenRef : oddRef
            if let own = maybeRect {
                if own.isFull {
                    perPage[index] = .full
                } else {
                    // Combine with parity reference so pages stay visually uniform without clipping ink.
                    perPage[index] = own.union(ref).clampedMinimum()
                }
            } else {
                perPage[index] = ref
            }
        }
        return PdfCropPlan(even: evenRef, odd: oddRef, perPage: perPage)
    }

    static func detectPage(_ page: PDFPage, originalBox: CGRect, targetWidth: Int = 240) -> PdfCropRect? {
        guard originalBox.width > 1, originalBox.height > 1 else { return .full }
        let w = max(32, min(320, targetWidth))
        let h = max(32, min(640, Int((Double(w) * Double(originalBox.height / originalBox.width)).rounded())))
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(data: ptr, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace, bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: CGFloat(w) / originalBox.width, y: CGFloat(h) / originalBox.height)
            ctx.translateBy(x: -originalBox.minX, y: -originalBox.minY)
            page.draw(with: .cropBox, to: ctx)
            return true
        }
        guard drawn else { return .full }
        return detectBounds(rgba: pixels, width: w, height: h)
    }

    /// Scans a representative sample of pages off the main thread on a private `PDFDocument`.
    @concurrent
    static func analyze(url: URL, focusPage: Int) async -> PdfCropPlan {
        guard let doc = PDFDocument(url: url) else { return .identity }
        if doc.isLocked { doc.unlock(withPassword: "") }
        let count = doc.pageCount
        guard count > 0 else { return .identity }
        let indices = sampleIndices(pageCount: count, around: focusPage, limit: 12)
        var sampled: [Int: PdfCropRect?] = [:]
        for idx in indices {
            if Task.isCancelled { return .identity }
            guard let page = doc.page(at: idx) else { continue }
            let box = page.bounds(for: .cropBox)
            sampled[idx] = detectPage(page, originalBox: box)
        }
        return buildPlan(pageCount: count, sampled: sampled)
    }

    /// Detects the content bounds of a single un-sampled page off the main thread.
    @concurrent
    static func detectSinglePage(url: URL, pageIndex: Int) async -> PdfCropRect? {
        guard let doc = PDFDocument(url: url) else { return nil }
        if doc.isLocked { doc.unlock(withPassword: "") }
        guard let page = doc.page(at: pageIndex) else { return nil }
        return detectPage(page, originalBox: page.bounds(for: .cropBox))
    }
}
