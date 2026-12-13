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

extension PDFView {
    func fitPage(_ fit: PdfFit) {
        guard let page = currentPage ?? document?.page(at: 0) else { return }
        let columns = displayMode == .twoUp || displayMode == .twoUpContinuous ? 2 : 1
        let m = pageBreakMargins
        let room = CGSize(width: bounds.width - (m.left + m.right) * CGFloat(columns),
                          height: bounds.height - m.top - m.bottom)
        guard let scale = fit.scale(page: page.bounds(for: displayBox).size, viewport: room,
                                    rotation: page.rotation, columns: columns) else { return }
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
