import CoreGraphics
import Foundation
import QuartzCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Pure Page-Curl Geometry (shared across iOS, iPadOS, macOS & unit tests)

/// Which corner / edge drives the curl trajectory.
nonisolated enum PageCurlCorner: Equatable, Sendable {
    /// Bottom-right corner `(W, H)` lifts up-left.
    case bottomRight
    /// Top-right corner `(W, 0)` lifts down-left.
    case topRight
    /// Pure vertical-cylinder horizontal roll across `[0, W]`.
    case horizontal
}

/// Pure, allocation-free geometric solution for a single frame of a Bezier/cylindrical page curl
/// in top-left origin coordinates `(0, 0) ... (width, height)`.
nonisolated struct PageCurlState: Equatable, Sendable {
    let width: CGFloat
    let height: CGFloat
    let corner: PageCurlCorner
    /// True when the page is flat (0% curled; overlay has nothing to reveal).
    let isFlat: Bool
    /// True when the curled sheet has cleared the left spine (100% turned).
    let isComplete: Bool
    /// True when rendered as the analytical vertical-cylinder limit (`v` near 0).
    let isHorizontal: Bool
    /// Normalized turn progress in `[0, 1]` (`0` = flat current page, `1` = fully turned).
    let progress: CGFloat

    // Classic Bezier fold points in top-left coordinates (meaningful when `!isFlat && !isComplete && !isHorizontal`).
    let a: CGPoint
    let b: CGPoint
    let c: CGPoint
    let d: CGPoint
    let e: CGPoint
    let f: CGPoint
    let g: CGPoint
    let h: CGPoint
    let i: CGPoint
    let j: CGPoint
    let k: CGPoint

    // Horizontal cylinder coordinates (`isHorizontal == true`).
    /// Right edge of the curled underside / fold ridge (`W -> 0`).
    let foldX: CGFloat
    /// Left edge of the curled underside (`W -> -0.6W`).
    let backLeftX: CGFloat

    /// Unit normal pointing from lifted tip `a` toward original corner `f` (into the revealed destination page).
    let normal: CGVector
    /// Point on the fold ridge line `(d, i)` closest to the viewport center (anchor for gradient layers).
    let ridgeAnchor: CGPoint
    /// Depth of the curled-back flap perpendicular to the ridge (from ridge `(d, i)` to tip `a`).
    let flapDepth: CGFloat
    /// Width of the cast shadow thrown onto the revealed destination page.
    let castShadowWidth: CGFloat
    /// Width of the soft drop shadow thrown by the lifted lip onto the flat front page.
    let frontEdgeShadowWidth: CGFloat
    /// Rigid reflection across the fold axis `(e, h)` mapping corner `f -> a` (determinant `-1`).
    let reflection: CGAffineTransform
}

nonisolated enum PageCurlMath {
    /// Horizontal travel `u = W - ax` at which `foldX = W - 0.625 * u` reaches `0` (exact 1:1 with `1.6 * delta`).
    static let fullTravelFactor: CGFloat = 1.6
    /// Fold-ridge multiplier matching the quadratic Bezier peak `d.x = W - 0.625 * u` as `v -> 0+`.
    static let foldRidgeFactor: CGFloat = 0.625
    /// Below this vertical lift (in pt), switch seamlessly to the analytical vertical-cylinder limit
    /// so `h.y`/`j.y` stay bounded and floating-point precision remains exact.
    static let horizontalThreshold: CGFloat = 6.0

    /// Chooses the curl corner from the gesture's vertical start fraction (`startY / height`).
    static func corner(forStartY startY: CGFloat, height: CGFloat) -> PageCurlCorner {
        guard height > 0 else { return .horizontal }
        let ratio = startY / height
        if ratio < 0.36 { return .topRight }
        if ratio > 0.64 { return .bottomRight }
        return .horizontal
    }

    /// Graceful natural corner-curl trajectory for tap / keyboard page turns (`progress` in `0...1`).
    /// Starts flat at `(W, H)`, lifts the lower-right corner in a smooth arc, then straightens cleanly
    /// past the left spine with zero jump at completion.
    static func tapTouchPoint(progress: CGFloat, width: CGFloat, height: CGFloat) -> CGPoint {
        let p = min(1, max(0, progress))
        let u = width * fullTravelFactor * p
        let ax = width - u
        let liftPhase = min(1, p / 0.78)
        let maxLift = min(height * 0.22, width * 0.34)
        let v = sin(liftPhase * .pi) * maxLift
        return CGPoint(x: ax, y: height - v)
    }

    /// Converts an active finger drag into `(touchX, touchY)` in top-left page coordinates.
    ///
    /// - Forward drag (`forward == true`): finger moves right-to-left (`delta = startX - currentX >= 0`).
    ///   At `delta = 0`, `ax = W` (flat); at `delta = W`, `ax = -0.6W` (fully turned, fold ridge tracks 1:1).
    /// - Backward drag (`forward == false`): finger moves left-to-right (`delta = currentX - startX >= 0`),
    ///   uncurling the previous page from the left spine (`delta = 0 -> ax = -0.6W`, `delta = W -> ax = W`).
    static func dragTouchPoint(
        startX: CGFloat,
        currentX: CGFloat,
        currentY: CGFloat,
        width: CGFloat,
        height: CGFloat,
        forward: Bool,
        corner: PageCurlCorner
    ) -> CGPoint {
        guard width > 0, height > 0 else { return CGPoint(x: width, y: height) }
        let rawDelta = forward ? (startX - currentX) : (currentX - startX)
        let progress = min(1, max(0, rawDelta / width))
        let curlFraction = forward ? progress : (1 - progress)
        let ax = width - width * fullTravelFactor * curlFraction
        let ay: CGFloat
        switch corner {
        case .horizontal:
            ay = height
        case .bottomRight:
            // Keep finger vertically natural while tapering smoothly near `0` and `1`.
            ay = min(height, max(height * 0.12, currentY))
        case .topRight:
            ay = max(0, min(height * 0.88, currentY))
        }
        return CGPoint(x: ax, y: ay)
    }

    /// Solves the complete curl geometry for touch point `(touchX, touchY)` and `corner`.
    static func solve(
        width: CGFloat,
        height: CGFloat,
        touchX: CGFloat,
        touchY: CGFloat,
        corner: PageCurlCorner
    ) -> PageCurlState {
        guard width > 1, height > 1 else {
            return emptyState(width: max(0, width), height: max(0, height), corner: corner, complete: false)
        }

        let u = min(width * fullTravelFactor, max(0, width - touchX))
        let progress = min(1, max(0, u / (width * fullTravelFactor)))

        if u <= 0.5 {
            return emptyState(width: width, height: height, corner: corner, complete: false)
        }
        if u >= width * fullTravelFactor - 0.5 {
            return emptyState(width: width, height: height, corner: corner, complete: true)
        }

        if corner == .horizontal {
            return solveHorizontal(width: width, height: height, u: u, progress: progress, corner: corner)
        }

        // Mirror `topRight` vertically into `bottomRight` space, solve once, and mirror back.
        let flipY = (corner == .topRight)
        let localY = flipY ? (height - touchY) : touchY
        let rawV = min(height * 0.90, max(0, height - localY))

        // Spine-bound circle constraint: keeps bottom Bezier base `c.x >= 0` while `u < 4/3 * W`,
        // and smoothly straightens `v -> 0` as the sheet turns past the spine (`u -> 4/3 * W`).
        let spineLimit = (4.0 / 3.0) * width
        let maxV: CGFloat = u < spineLimit ? sqrt(max(0, u * (spineLimit - u))) * 0.96 : 0
        let v = min(rawV, maxV)

        if v < horizontalThreshold {
            return solveHorizontal(width: width, height: height, u: u, progress: progress, corner: corner)
        }

        let f = CGPoint(x: width, y: height)
        let a = CGPoint(x: width - u, y: height - v)
        let g = CGPoint(x: (a.x + f.x) * 0.5, y: (a.y + f.y) * 0.5)

        let dxFG = max(0.5, f.x - g.x)
        let dyFG = max(0.5, f.y - g.y)
        let e = CGPoint(x: g.x - (dyFG * dyFG) / dxFG, y: f.y)
        let h = CGPoint(x: f.x, y: g.y - (dxFG * dxFG) / dyFG)
        let c = CGPoint(x: e.x - (f.x - e.x) * 0.5, y: f.y)
        let j = CGPoint(x: f.x, y: h.y - (f.y - h.y) * 0.5)

        let b = intersect(a, e, c, j) ?? CGPoint(x: (a.x + e.x) * 0.5, y: (a.y + e.y) * 0.5)
        let k = intersect(a, h, c, j) ?? CGPoint(x: (a.x + h.x) * 0.5, y: (a.y + h.y) * 0.5)

        let d = CGPoint(x: (c.x + 2 * e.x + b.x) * 0.25, y: (c.y + 2 * e.y + b.y) * 0.25)
        let i = CGPoint(x: (j.x + 2 * h.x + k.x) * 0.25, y: (j.y + 2 * h.y + k.y) * 0.25)

        let mapPt: (CGPoint) -> CGPoint = { pt in
            flipY ? CGPoint(x: pt.x, y: height - pt.y) : pt
        }

        let ma = mapPt(a), mb = mapPt(b), mc = mapPt(c), md = mapPt(d)
        let me = mapPt(e), mf = mapPt(f), mg = mapPt(g), mh = mapPt(h)
        let mi = mapPt(i), mj = mapPt(j), mk = mapPt(k)

        let distFA = hypot(mf.x - ma.x, mf.y - ma.y)
        let nx = distFA > 0.001 ? (mf.x - ma.x) / distFA : 1
        let ny = distFA > 0.001 ? (mf.y - ma.y) / distFA : 0
        let normal = CGVector(dx: nx, dy: ny)

        let reflection = makeReflection(through: mg, normal: normal)
        let ridgeAnchor = projectCenterOntoLine(point: md, normal: normal, width: width, height: height)
        let flapDepth = max(4, (md.x - ma.x) * nx + (md.y - ma.y) * ny)

        let bell = sin(progress * .pi)
        let castShadowWidth = min(56, max(14, flapDepth * 0.42)) * (0.45 + 0.55 * bell)
        let frontEdgeShadowWidth = min(18, max(6, flapDepth * 0.16)) * (0.4 + 0.6 * bell)

        return PageCurlState(
            width: width,
            height: height,
            corner: corner,
            isFlat: false,
            isComplete: false,
            isHorizontal: false,
            progress: progress,
            a: ma, b: mb, c: mc, d: md, e: me, f: mf, g: mg, h: mh, i: mi, j: mj, k: mk,
            foldX: md.x,
            backLeftX: ma.x,
            normal: normal,
            ridgeAnchor: ridgeAnchor,
            flapDepth: flapDepth,
            castShadowWidth: castShadowWidth,
            frontEdgeShadowWidth: frontEdgeShadowWidth,
            reflection: reflection
        )
    }

    private static func solveHorizontal(
        width: CGFloat,
        height: CGFloat,
        u: CGFloat,
        progress: CGFloat,
        corner: PageCurlCorner
    ) -> PageCurlState {
        let foldX = max(0, min(width, width - foldRidgeFactor * u))
        let backLeftX = width - u
        let axisX = width - 0.5 * u
        let normal = CGVector(dx: 1, dy: 0)
        let reflection = makeReflection(through: CGPoint(x: axisX, y: height * 0.5), normal: normal)
        let flapDepth = max(4, foldX - backLeftX)
        let bell = sin(progress * .pi)
        let castShadowWidth = min(52, max(14, flapDepth * 0.42)) * (0.45 + 0.55 * bell)
        let frontEdgeShadowWidth = min(16, max(6, flapDepth * 0.16)) * (0.4 + 0.6 * bell)
        let anchor = CGPoint(x: foldX, y: height * 0.5)
        let zero = CGPoint.zero

        return PageCurlState(
            width: width,
            height: height,
            corner: corner,
            isFlat: false,
            isComplete: false,
            isHorizontal: true,
            progress: progress,
            a: CGPoint(x: backLeftX, y: height),
            b: zero, c: zero,
            d: CGPoint(x: foldX, y: height),
            e: CGPoint(x: axisX, y: height),
            f: CGPoint(x: width, y: height),
            g: CGPoint(x: axisX, y: height * 0.5),
            h: CGPoint(x: axisX, y: 0),
            i: CGPoint(x: foldX, y: 0),
            j: zero, k: zero,
            foldX: foldX,
            backLeftX: backLeftX,
            normal: normal,
            ridgeAnchor: anchor,
            flapDepth: flapDepth,
            castShadowWidth: castShadowWidth,
            frontEdgeShadowWidth: frontEdgeShadowWidth,
            reflection: reflection
        )
    }

    private static func emptyState(
        width: CGFloat,
        height: CGFloat,
        corner: PageCurlCorner,
        complete: Bool
    ) -> PageCurlState {
        let edgeX: CGFloat = complete ? 0 : width
        let z = CGPoint.zero
        return PageCurlState(
            width: width,
            height: height,
            corner: corner,
            isFlat: !complete,
            isComplete: complete,
            isHorizontal: true,
            progress: complete ? 1 : 0,
            a: CGPoint(x: edgeX, y: height),
            b: z, c: z, d: CGPoint(x: edgeX, y: height), e: z,
            f: CGPoint(x: width, y: height),
            g: z, h: z, i: CGPoint(x: edgeX, y: 0), j: z, k: z,
            foldX: edgeX,
            backLeftX: edgeX,
            normal: CGVector(dx: 1, dy: 0),
            ridgeAnchor: CGPoint(x: edgeX, y: height * 0.5),
            flapDepth: 0,
            castShadowWidth: 0,
            frontEdgeShadowWidth: 0,
            reflection: .identity
        )
    }

    /// Rigid reflection matrix across the line passing through `point` with unit normal `n`.
    static func makeReflection(through point: CGPoint, normal n: CGVector) -> CGAffineTransform {
        let dot = point.x * n.dx + point.y * n.dy
        let a = 1 - 2 * n.dx * n.dx
        let b = -2 * n.dx * n.dy
        let d = 1 - 2 * n.dy * n.dy
        return CGAffineTransform(
            a: a,
            b: b,
            c: b,
            d: d,
            tx: 2 * dot * n.dx,
            ty: 2 * dot * n.dy
        )
    }

    /// Line-line intersection of `(p1, p2)` and `(p3, p4)`.
    static func intersect(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ p4: CGPoint) -> CGPoint? {
        let a1 = p2.y - p1.y
        let b1 = p1.x - p2.x
        let c1 = a1 * p1.x + b1 * p1.y

        let a2 = p4.y - p3.y
        let b2 = p3.x - p4.x
        let c2 = a2 * p3.x + b2 * p3.y

        let det = a1 * b2 - a2 * b1
        guard abs(det) > 1e-5 else { return nil }
        return CGPoint(x: (b2 * c1 - b1 * c2) / det, y: (a1 * c2 - a2 * c1) / det)
    }

    /// Projects the viewport center onto the line passing through `point` with unit normal `normal`.
    private static func projectCenterOntoLine(
        point: CGPoint,
        normal: CGVector,
        width: CGFloat,
        height: CGFloat
    ) -> CGPoint {
        let cx = width * 0.5
        let cy = height * 0.5
        let tx = -normal.dy
        let ty = normal.dx
        let proj = (cx - point.x) * tx + (cy - point.y) * ty
        return CGPoint(x: point.x + proj * tx, y: point.y + proj * ty)
    }

    /// Builds `pathA` (curled-away corner / revealed region + underside) and `pathBack` (curled underside)
    /// using De Casteljau midpoint subdivision so the front/back boundary is mathematically seamless.
    static func paths(for s: PageCurlState) -> (pathA: CGPath, pathBack: CGPath) {
        let pathA = CGMutablePath()
        let pathBack = CGMutablePath()
        guard !s.isFlat, !s.isComplete else { return (pathA, pathBack) }

        if s.isHorizontal {
            // Revealed region + back overlap: `[foldX, W]`.
            pathA.addRect(CGRect(x: s.foldX, y: 0, width: max(0, s.width - s.foldX), height: s.height))
            let left = max(0, s.backLeftX)
            let w = max(0, s.foldX - left)
            if w > 0.25 {
                pathBack.addRect(CGRect(x: left, y: 0, width: w, height: s.height))
            }
            return (pathA, pathBack)
        }

        // Path A: c -> quad(e, b) -> a -> k -> quad(h, j) -> f -> close.
        pathA.move(to: s.c)
        pathA.addQuadCurve(to: s.b, control: s.e)
        pathA.addLine(to: s.a)
        pathA.addLine(to: s.k)
        pathA.addQuadCurve(to: s.j, control: s.h)
        pathA.addLine(to: s.f)
        pathA.closeSubpath()

        // Path B (curled underside): d -> quad((e+b)/2, b) -> a -> k -> quad((h+k)/2, i) -> close.
        let ebMid = CGPoint(x: (s.e.x + s.b.x) * 0.5, y: (s.e.y + s.b.y) * 0.5)
        let hkMid = CGPoint(x: (s.h.x + s.k.x) * 0.5, y: (s.h.y + s.k.y) * 0.5)
        pathBack.move(to: s.d)
        pathBack.addQuadCurve(to: s.b, control: ebMid)
        pathBack.addLine(to: s.a)
        pathBack.addLine(to: s.k)
        pathBack.addQuadCurve(to: s.i, control: hkMid)
        pathBack.closeSubpath()

        return (pathA, pathBack)
    }
}

// MARK: - GPU-Composited Page-Curl Overlay View (iOS, iPadOS & macOS)

/// Renders a 120Hz-capable realistic paper curl using pure QuartzCore GPU layers
/// (`CALayer` + `CAShapeLayer` + `CAGradientLayer`) — zero per-frame CPU rasterization
/// and zero private APIs.
final class PageCurlView: PlatformView {
    private let underImageLayer = CALayer()

    private let underShadowClipLayer = CALayer()
    private let underShadowMask = CAShapeLayer()
    private let underShadowLayer = CAGradientLayer()

    private let frontContainerLayer = CALayer()
    private let frontMask = CAShapeLayer()
    private let frontImageLayer = CALayer()
    private let frontEdgeShadow1 = CAGradientLayer()
    private let frontEdgeShadow2 = CAGradientLayer()

    private let backContainerLayer = CALayer()
    private let backMask = CAShapeLayer()
    private let backPaperBaseLayer = CALayer()
    private let backContentLayer = CALayer()
    private let backLightingLayer = CAGradientLayer()

    private var currentIsDark = false
    private var lastPaperKey: UInt64 = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif

    private func setupLayers() {
        #if os(iOS)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        let rootLayer = layer
        #else
        wantsLayer = true
        let rootLayer: CALayer
        if let existing = layer {
            rootLayer = existing
        } else {
            let created = CALayer()
            layer = created
            rootLayer = created
        }
        rootLayer.isGeometryFlipped = true
        rootLayer.masksToBounds = true
        #endif

        // 1. Optional frozen destination/underneath image (used for backward turns when live WebView is already on target).
        underImageLayer.contentsGravity = .resize
        underImageLayer.isHidden = true
        rootLayer.addSublayer(underImageLayer)

        // 2. Cast shadow thrown by the curling page onto the revealed destination page underneath.
        underShadowLayer.startPoint = CGPoint(x: 0, y: 0.5)
        underShadowLayer.endPoint = CGPoint(x: 1, y: 0.5)
        underShadowLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        underShadowClipLayer.mask = underShadowMask
        underShadowClipLayer.addSublayer(underShadowLayer)
        rootLayer.addSublayer(underShadowClipLayer)

        // 3. Flat front of the curling page (clipped outside `pathA`), plus soft shadows cast by the lifted lip.
        frontMask.fillRule = .evenOdd
        frontContainerLayer.mask = frontMask
        frontImageLayer.contentsGravity = .resize
        frontContainerLayer.addSublayer(frontImageLayer)

        for edge in [frontEdgeShadow1, frontEdgeShadow2] {
            edge.startPoint = CGPoint(x: 0, y: 0.5)
            edge.endPoint = CGPoint(x: 1, y: 0.5)
            edge.anchorPoint = CGPoint(x: 0, y: 0.5)
            edge.isHidden = true
            frontContainerLayer.addSublayer(edge)
        }
        rootLayer.addSublayer(frontContainerLayer)

        // 4. Curled-back underside (opaque paper base + reflected page bleed-through + cylindrical specular lighting).
        backContainerLayer.mask = backMask
        backContainerLayer.addSublayer(backPaperBaseLayer)

        // Top-left anchor so `CATransform3DMakeAffineTransform(reflection)` operates directly in viewport space.
        backContentLayer.anchorPoint = CGPoint(x: 0, y: 0)
        backContentLayer.position = .zero
        backContentLayer.contentsGravity = .resize
        backContainerLayer.addSublayer(backContentLayer)

        backLightingLayer.startPoint = CGPoint(x: 0, y: 0.5)
        backLightingLayer.endPoint = CGPoint(x: 1, y: 0.5)
        backLightingLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        backContainerLayer.addSublayer(backLightingLayer)

        rootLayer.addSublayer(backContainerLayer)
        isHidden = true
    }

    /// Configures the curling page image, optional underneath image, and active paper color.
    func configure(curlImage: CGImage?, underImage: CGImage?, paperBackground: PlatformColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let scale = displayScale
        frontImageLayer.contentsScale = scale
        backContentLayer.contentsScale = scale
        underImageLayer.contentsScale = scale

        frontImageLayer.contents = curlImage
        backContentLayer.contents = curlImage

        if let underImage {
            underImageLayer.contents = underImage
            underImageLayer.isHidden = false
        } else {
            underImageLayer.contents = nil
            underImageLayer.isHidden = true
        }

        applyPaperPalette(paperBackground)
        syncSublayerFrames(to: bounds)
        CATransaction.commit()
    }

    /// Updates only the curling page's image (used when an async backward snapshot arrives mid-drag).
    func updateCurlImage(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frontImageLayer.contents = image
        backContentLayer.contents = image
        CATransaction.commit()
    }

    /// Applies one frame of `PageCurlState` with implicit animations disabled for crisp 120Hz tracking.
    func render(state: PageCurlState) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let rect = CGRect(x: 0, y: 0, width: state.width, height: state.height)
        if frontContainerLayer.bounds.size != rect.size {
            syncSublayerFrames(to: rect)
        }

        if state.isFlat {
            underShadowClipLayer.isHidden = true
            backContainerLayer.isHidden = true
            frontEdgeShadow1.isHidden = true
            frontEdgeShadow2.isHidden = true
            frontContainerLayer.isHidden = false
            frontMask.path = CGPath(rect: rect, transform: nil)
            CATransaction.commit()
            return
        }

        if state.isComplete {
            underShadowClipLayer.isHidden = true
            backContainerLayer.isHidden = true
            frontContainerLayer.isHidden = true
            CATransaction.commit()
            return
        }

        let (pathA, pathBack) = PageCurlMath.paths(for: state)
        let span = hypot(state.width, state.height) * 2.4

        // 1. Front page = `bounds - pathA` via even-odd mask.
        frontContainerLayer.isHidden = false
        let frontCut = CGMutablePath()
        frontCut.addRect(rect)
        frontCut.addPath(pathA)
        frontMask.path = frontCut

        // 2. Cast shadow on revealed destination page (clipped to `pathA`, occluded by opaque `backContainerLayer`).
        let showCast = state.castShadowWidth > 0.5
        underShadowClipLayer.isHidden = !showCast
        if showCast {
            underShadowMask.path = pathA
            let angle = atan2(state.normal.dy, state.normal.dx)
            underShadowLayer.transform = CATransform3DIdentity
            underShadowLayer.bounds = CGRect(x: 0, y: 0, width: state.castShadowWidth, height: span)
            underShadowLayer.position = state.ridgeAnchor
            underShadowLayer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
        }

        // 3. Soft shadow thrown by the lifted lip onto the flat front page.
        if state.isHorizontal {
            if state.backLeftX > 0.5 && state.frontEdgeShadowWidth > 0.5 {
                frontEdgeShadow1.isHidden = false
                frontEdgeShadow1.transform = CATransform3DIdentity
                frontEdgeShadow1.bounds = CGRect(x: 0, y: 0, width: state.frontEdgeShadowWidth, height: state.height)
                frontEdgeShadow1.position = CGPoint(x: state.backLeftX, y: state.height * 0.5)
                frontEdgeShadow1.transform = CATransform3DMakeRotation(.pi, 0, 0, 1)
            } else {
                frontEdgeShadow1.isHidden = true
            }
            frontEdgeShadow2.isHidden = true
        } else {
            positionEdgeShadow(
                frontEdgeShadow1,
                from: state.a,
                to: state.b,
                awayFrom: state.f,
                width: state.frontEdgeShadowWidth,
                span: span
            )
            positionEdgeShadow(
                frontEdgeShadow2,
                from: state.a,
                to: state.k,
                awayFrom: state.f,
                width: state.frontEdgeShadowWidth,
                span: span
            )
        }

        // 4. Curled-back underside: opaque paper base + reflected page content + cylindrical lighting.
        backContainerLayer.isHidden = false
        backMask.path = pathBack
        backContentLayer.transform = CATransform3DMakeAffineTransform(state.reflection)

        let backAngle = atan2(-state.normal.dy, -state.normal.dx)
        backLightingLayer.transform = CATransform3DIdentity
        backLightingLayer.bounds = CGRect(x: 0, y: 0, width: max(4, state.flapDepth), height: span)
        backLightingLayer.position = state.ridgeAnchor
        backLightingLayer.transform = CATransform3DMakeRotation(backAngle, 0, 0, 1)

        CATransaction.commit()
    }

    func reset() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = true
        frontImageLayer.contents = nil
        backContentLayer.contents = nil
        underImageLayer.contents = nil
        underImageLayer.isHidden = true
        CATransaction.commit()
    }

    private func positionEdgeShadow(
        _ shadow: CAGradientLayer,
        from p0: CGPoint,
        to p1: CGPoint,
        awayFrom corner: CGPoint,
        width shadowWidth: CGFloat,
        span: CGFloat
    ) {
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y
        let len = hypot(dx, dy)
        guard len > 1, shadowWidth > 0.5 else {
            shadow.isHidden = true
            return
        }
        var nx = -dy / len
        var ny = dx / len
        // Flip normal so it always points outward away from the original corner (onto the flat front page).
        if nx * (corner.x - p0.x) + ny * (corner.y - p0.y) > 0 {
            nx = -nx
            ny = -ny
        }
        let mid = CGPoint(x: (p0.x + p1.x) * 0.5, y: (p0.y + p1.y) * 0.5)
        let angle = atan2(ny, nx)
        shadow.isHidden = false
        shadow.transform = CATransform3DIdentity
        shadow.bounds = CGRect(x: 0, y: 0, width: shadowWidth, height: min(span, len + 24))
        shadow.position = mid
        shadow.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
    }

    private func syncSublayerFrames(to rect: CGRect) {
        underImageLayer.frame = rect
        underShadowClipLayer.frame = rect
        frontContainerLayer.frame = rect
        frontImageLayer.frame = rect
        backContainerLayer.frame = rect
        backPaperBaseLayer.frame = rect
        backContentLayer.bounds = rect
        backContentLayer.position = .zero
    }

    private func applyPaperPalette(_ bg: PlatformColor) {
        let (r, g, b) = extractSRGB(bg)
        let key = (UInt64((r * 255).rounded()) << 16) | (UInt64((g * 255).rounded()) << 8) | UInt64((b * 255).rounded())
        guard key != lastPaperKey else { return }
        lastPaperKey = key

        frontImageLayer.backgroundColor = CGColor(srgbRed: r, green: g, blue: b, alpha: 1)

        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let isDark = luminance < 0.45
        currentIsDark = isDark

        // Back of paper is subtly warmer/shaded compared to the front so the curled sheet reads clearly.
        let backR: CGFloat
        let backG: CGFloat
        let backB: CGFloat
        if isDark {
            backR = min(1, r + 0.045)
            backG = min(1, g + 0.043)
            backB = min(1, b + 0.040)
        } else {
            backR = max(0, r * 0.962)
            backG = max(0, g * 0.958)
            backB = max(0, b * 0.946)
        }
        backPaperBaseLayer.backgroundColor = CGColor(srgbRed: backR, green: backG, blue: backB, alpha: 1)
        // Subtle reverse ink bleed-through on the backside of the paper.
        backContentLayer.opacity = isDark ? 0.16 : 0.20

        let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

        // Cast shadow on revealed destination page.
        underShadowLayer.colors = [
            black.copy(alpha: isDark ? 0.56 : 0.30)!,
            black.copy(alpha: isDark ? 0.30 : 0.14)!,
            black.copy(alpha: isDark ? 0.10 : 0.04)!,
            clear,
        ]
        underShadowLayer.locations = [0.0, 0.28, 0.65, 1.0]

        // Edge drop shadow cast by the lifted lip onto the flat front page.
        let edgeColors: [Any] = [
            black.copy(alpha: isDark ? 0.34 : 0.15)!,
            black.copy(alpha: isDark ? 0.12 : 0.05)!,
            clear,
        ]
        for edge in [frontEdgeShadow1, frontEdgeShadow2] {
            edge.colors = edgeColors
            edge.locations = [0.0, 0.45, 1.0]
        }

        // Cylindrical lighting gradient across the curled-back underside (from fold ridge -> lifted tip).
        if isDark {
            backLightingLayer.colors = [
                black.copy(alpha: 0.44)!,
                black.copy(alpha: 0.14)!,
                white.copy(alpha: 0.08)!,
                black.copy(alpha: 0.04)!,
                black.copy(alpha: 0.16)!,
                black.copy(alpha: 0.28)!,
            ]
        } else {
            backLightingLayer.colors = [
                black.copy(alpha: 0.22)!,
                black.copy(alpha: 0.05)!,
                white.copy(alpha: 0.32)!,
                clear,
                black.copy(alpha: 0.05)!,
                black.copy(alpha: 0.13)!,
            ]
        }
        backLightingLayer.locations = [0.0, 0.14, 0.33, 0.62, 0.90, 1.0]
    }

    private var displayScale: CGFloat {
        #if os(iOS)
        return max(1, traitCollection.displayScale)
        #else
        return max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        #endif
    }

    private func extractSRGB(_ color: PlatformColor) -> (CGFloat, CGFloat, CGFloat) {
        #if os(iOS)
        var r: CGFloat = 0.98, g: CGFloat = 0.97, b: CGFloat = 0.95, a: CGFloat = 1
        let resolved = color.resolvedColor(with: traitCollection)
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return (r, g, b)
        }
        return (0.98, 0.97, 0.95)
        #else
        if let srgb = color.usingColorSpace(.sRGB) {
            return (srgb.redComponent, srgb.greenComponent, srgb.blueComponent)
        }
        return (0.98, 0.97, 0.95)
        #endif
    }
}

// MARK: - Weak DisplayLink Proxy (avoids retain cycles on CADisplayLink)

#if os(iOS) || os(macOS)
final class CurlDisplayLinkProxy: NSObject {
    private let onTick: () -> Void
    init(_ onTick: @escaping () -> Void) {
        self.onTick = onTick
    }
    @objc func tick(_ link: CADisplayLink) {
        onTick()
    }
}
#endif
