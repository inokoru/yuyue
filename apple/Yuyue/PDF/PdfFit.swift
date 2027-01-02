import PDFKit

nonisolated enum PdfFit: String, CaseIterable {
    case width, height, page

    var name: String {
        switch self {
        case .width: String(localized: "适应宽度")
        case .height: String(localized: "适应高度")
        case .page: String(localized: "适应整页")
        }
    }

    func scale(page: CGSize, viewport: CGSize, rotation: Int, columns: Int) -> CGFloat? {
        let turned = rotation % 180 != 0
        let w = turned ? page.height : page.width
        let h = turned ? page.width : page.height
        guard min(w, h, viewport.width, viewport.height) > 0, columns > 0 else { return nil }
        let byWidth = viewport.width / (w * CGFloat(columns))
        let byHeight = viewport.height / h
        switch self {
        case .width: return byWidth
        case .height: return byHeight
        case .page: return min(byWidth, byHeight)
        }
    }
}

/// Pure horizontal pagination & two-page book-spread math for native PDF reading,
/// mirrored in Android (`PdfPaging` in `PdfLayoutMath.kt`) and Windows (`PdfPaging` in `PdfFit.cs`).
nonisolated enum PdfPaging {
    static func spreadCount(pageCount: Int, twoUp: Bool) -> Int {
        guard pageCount > 0 else { return 0 }
        guard twoUp else { return pageCount }
        return pageCount == 1 ? 1 : 1 + pageCount / 2
    }

    static func spreadIndex(forPage page: Int, pageCount: Int, twoUp: Bool) -> Int {
        guard pageCount > 0 else { return 0 }
        let clamped = min(max(0, page), pageCount - 1)
        guard twoUp else { return clamped }
        return clamped == 0 ? 0 : (clamped + 1) / 2
    }

    static func pagesInSpread(_ spreadIndex: Int, pageCount: Int, twoUp: Bool) -> [Int] {
        guard pageCount > 0 else { return [] }
        let count = spreadCount(pageCount: pageCount, twoUp: twoUp)
        let s = min(max(0, spreadIndex), count - 1)
        guard twoUp else { return [s] }
        if s == 0 { return [0] }
        let first = s * 2 - 1
        let second = first + 1
        return second < pageCount ? [first, second] : [first]
    }

    static func stepPage(from currentPage: Int, forward: Bool, twoUp: Bool, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        let count = spreadCount(pageCount: pageCount, twoUp: twoUp)
        let curSpread = spreadIndex(forPage: currentPage, pageCount: pageCount, twoUp: twoUp)
        let nextSpread = min(max(0, curSpread + (forward ? 1 : -1)), count - 1)
        return pagesInSpread(nextSpread, pageCount: pageCount, twoUp: twoUp).first ?? 0
    }

    static func desktopTapAction(x: CGFloat, width: CGFloat, swapHorizontal: Bool = false) -> TapTurnAction {
        guard width > 0 else { return .menu }
        let leftAction: TapTurnAction = swapHorizontal ? .next : .prev
        let rightAction: TapTurnAction = swapHorizontal ? .prev : .next
        if x < width * 0.18 { return leftAction }
        if x > width * 0.82 { return rightAction }
        return .menu
    }
}

extension PDFView {
    func fittedScale(for fit: PdfFit) -> CGFloat? {
        guard let page = currentPage ?? document?.page(at: 0) else { return nil }
        let columns = displayMode == .twoUp || displayMode == .twoUpContinuous ? 2 : 1
        let m = pageBreakMargins
        #if os(macOS)
        // Use unscaled view coordinates (`scrollView.contentSize`, never `clipView.bounds.size`,
        // which scales inversely with `scaleFactor` and would cause a zoom feedback loop).
        let rawSize = documentView?.enclosingScrollView?.contentSize ?? bounds.size
        let viewport = (rawSize.width > 0 && rawSize.height > 0) ? rawSize : bounds.size
        let room = CGSize(width: viewport.width - (m.left + m.right) * CGFloat(columns) - 2,
                          height: viewport.height - m.top - m.bottom - 2)
        #else
        let room = CGSize(width: bounds.width - (m.left + m.right) * CGFloat(columns),
                          height: bounds.height - m.top - m.bottom)
        #endif
        return fit.scale(page: page.bounds(for: displayBox).size, viewport: room,
                         rotation: page.rotation, columns: columns)
    }

    func fitPage(_ fit: PdfFit) {
        guard let page = currentPage ?? document?.page(at: 0),
              let scale = fittedScale(for: fit) else { return }
        if autoScales { autoScales = false }
        guard abs(scaleFactor - scale) > 0.001 else { return }
        #if os(macOS)
        let place = currentDestination
        #endif
        if minScaleFactor > scale { minScaleFactor = scale }
        if maxScaleFactor < scale { maxScaleFactor = scale }
        scaleFactor = scale
        #if os(macOS)
        if let place { go(to: place) }
        #else
        if displayMode == .singlePageContinuous { go(to: page) }
        #endif
    }
}
