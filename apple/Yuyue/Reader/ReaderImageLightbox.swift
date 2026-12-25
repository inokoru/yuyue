import CoreGraphics
import Foundation
import SwiftUI
import YuyueCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Pure resource resolution, data-URI decoding, and zoom/pan clamping helpers for `ReaderImageLightbox`.
nonisolated enum ReaderImageLoader {
    static let minScale: CGFloat = 1.0
    static let maxScale: CGFloat = 5.0
    static let doubleTapScale: CGFloat = 2.5
    static let zoomSteps: [CGFloat] = [1.0, 1.5, 2.0, 3.0, 4.0, 5.0]

    /// Extracts `/book/<id>/r/...` (preserving percent-encoding) from reader URLs like `yuyue://local/book/...`.
    static func extractResourcePath(from src: String) -> String? {
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("data:") else { return nil }
        if trimmed.hasPrefix("/book/") {
            let cut = trimmed.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? trimmed.endIndex
            return String(trimmed[..<cut])
        }
        guard let url = URL(string: trimmed) else { return nil }
        let path = url.path(percentEncoded: true)
        return path.hasPrefix("/book/") ? path : nil
    }

    /// Decodes a `data:` URI (base64 or percent-encoded) into raw bytes.
    static func decodeDataURI(_ src: String) -> Data? {
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("data:"),
              let comma = trimmed.firstIndex(of: ",") else { return nil }
        let meta = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<comma]).lowercased()
        let payload = String(trimmed[trimmed.index(after: comma)...])
        if meta.contains(";base64") {
            return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
        }
        return payload.removingPercentEncoding?.data(using: .utf8)
    }

    /// Fitted image dimensions inside `containerSize` at 1× scale.
    static func fittedSize(imageSize: CGSize, containerSize: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return containerSize
        }
        let ratio = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
    }

    /// Clamps pan offset so a zoomed image remains flush against viewport edges.
    static func clampOffset(_ offset: CGSize, scale: CGFloat, imageSize: CGSize, containerSize: CGSize) -> CGSize {
        guard scale > 1.001, containerSize.width > 0, containerSize.height > 0 else { return .zero }
        let fitted = fittedSize(imageSize: imageSize, containerSize: containerSize)
        let maxX = max(0, (fitted.width * scale - containerSize.width) / 2)
        let maxY = max(0, (fitted.height * scale - containerSize.height) / 2)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    /// Steps cleanly to the next higher or lower preset zoom level.
    static func stepZoom(_ current: CGFloat, zoomIn: Bool) -> CGFloat {
        if zoomIn {
            return zoomSteps.first(where: { $0 > current + 0.08 }) ?? maxScale
        }
        return zoomSteps.last(where: { $0 < current - 0.08 }) ?? minScale
    }

    /// Samples a 16×16 grid to detect transparent PNG/SVG diagrams so dark-ink line art gets a light paper mat.
    static func hasTransparency(_ cgImage: CGImage) -> Bool {
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }
        let sampleW = 16
        let sampleH = 16
        var pixels = [UInt8](repeating: 255, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: sampleW,
                height: sampleH,
                bitsPerComponent: 8,
                bytesPerRow: sampleW * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.clear(CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            return true
        }
        guard drawn else { return false }
        for i in stride(from: 3, to: pixels.count, by: 4) where pixels[i] < 245 {
            return true
        }
        return false
    }

    /// Reads resource bytes off the main thread via `YuyueCore.serve`.
    @concurrent
    static func serveResourceBytes(core: YuyueCore, path: String) async -> Data? {
        let geometry = PageGeometry(paging: .snap, margin: 0, top: 0, bottom: 0, columns: 1, reducedMotion: false)
        switch core.serve(path: path, geometry: geometry) {
        case .bytes(let data, _):
            return data
        case .file(let filePath, _):
            return try? Data(contentsOf: URL(filePath: filePath), options: .mappedIfSafe)
        case .html, .notFound:
            return nil
        }
    }
}

private struct DecodedLightboxImage: @unchecked Sendable {
    #if os(iOS)
    let platformImage: UIImage
    #else
    let platformImage: NSImage
    #endif
    let pixelSize: CGSize
    let hasTransparency: Bool
}

@concurrent
private nonisolated func decodeLightboxImage(data: Data) async -> DecodedLightboxImage? {
    #if os(iOS)
    guard let ui = UIImage(data: data) else { return nil }
    let transparent = ui.cgImage.map(ReaderImageLoader.hasTransparency) ?? false
    return DecodedLightboxImage(platformImage: ui, pixelSize: ui.size, hasTransparency: transparent)
    #else
    guard let ns = NSImage(data: data) else { return nil }
    var rect = CGRect(origin: .zero, size: ns.size)
    let cg = ns.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    let transparent = cg.map(ReaderImageLoader.hasTransparency) ?? false
    let size = cg.map { CGSize(width: $0.width, height: $0.height) } ?? ns.size
    return DecodedLightboxImage(platformImage: ns, pixelSize: size, hasTransparency: transparent)
    #endif
}

/// Full-screen/window floating zoomable lightbox for tapped book illustrations and diagrams (#192).
struct ReaderImageLightbox: View {
    let image: ReaderMessage.ImageHit
    let core: YuyueCore
    let bookID: String
    let paper: YYPaper
    let dismiss: () -> Void

    @State private var loaded: DecodedLightboxImage?
    @State private var loading = true
    @State private var showHud = true
    @State private var scale: CGFloat = 1.0
    @State private var requestedZoom: (scale: CGFloat, tick: Int) = (1.0, 0)
    @State private var dismissDragY: CGFloat = 0

    #if os(macOS)
    @State private var baseScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var containerSize: CGSize = .zero
    #endif

    @AppStorage(EInk.key) private var eink = false

    private var dismissProgress: CGFloat {
        min(1, abs(dismissDragY) / 240)
    }

    private var scrimColor: Color {
        if eink { return paper.bg }
        #if os(iOS)
        return Color.black.opacity(max(0.25, 0.92 * (1 - dismissProgress * 0.65)))
        #else
        return Color.black.opacity(0.86)
        #endif
    }

    var body: some View {
        ZStack {
            scrimColor
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            contentLayer

            if showHud {
                hudLayer
                    .transition(.opacity)
            }
        }
        .animation(YYMotion.quick, value: showHud)
        .accessibilityIdentifier("yy.reader.imageLightbox")
        .task(id: image.src) {
            loading = true
            loaded = nil
            scale = 1.0
            dismissDragY = 0
            #if os(macOS)
            baseScale = 1.0
            panOffset = .zero
            dragStartOffset = .zero
            #endif
            let data = await fetchImageBytes()
            if let data {
                loaded = await decodeLightboxImage(data: data)
            }
            loading = false
        }
    }

    private func fetchImageBytes() async -> Data? {
        if let inline = ReaderImageLoader.decodeDataURI(image.src) {
            return inline
        }
        guard let path = ReaderImageLoader.extractResourcePath(from: image.src) else { return nil }
        if let bytes = await ReaderImageLoader.serveResourceBytes(core: core, path: path) {
            return bytes
        }
        #if os(macOS)
        if path.hasPrefix("/book/\(bookID)/r/") {
            LinkedSourceAccess.ensureActive(forBookID: bookID)
            return await ReaderImageLoader.serveResourceBytes(core: core, path: path)
        }
        #endif
        return nil
    }

    @ViewBuilder
    private var contentLayer: some View {
        if loading {
            ProgressView()
                .tint(eink ? paper.ink : .white)
        } else if let loaded {
            #if os(iOS)
            IOSZoomableImageScrollView(
                image: loaded.platformImage,
                hasTransparency: loaded.hasTransparency,
                scale: $scale,
                requestedZoom: requestedZoom,
                onTapBackdrop: dismiss,
                onTapImage: { showHud.toggle() }
            )
            .ignoresSafeArea()
            .scaleEffect(scale <= 1.02 ? 1 - dismissProgress * 0.12 : 1)
            .offset(y: scale <= 1.02 ? dismissDragY : 0)
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        guard scale <= 1.02, abs(value.translation.height) > abs(value.translation.width) * 1.25 else { return }
                        dismissDragY = value.translation.height
                    }
                    .onEnded { value in
                        guard scale <= 1.02 else { dismissDragY = 0; return }
                        if abs(dismissDragY) > 110 || abs(value.predictedEndTranslation.height) > 220 {
                            dismiss()
                        } else {
                            withAnimation(YYMotion.tactile ?? YYMotion.quick) { dismissDragY = 0 }
                        }
                    }
            )
            #else
            macZoomLayer(loaded)
            #endif
        } else {
            Text("无法加载图片")
                .font(.yy(size: 14))
                .foregroundStyle(eink ? paper.ink : Color.white.opacity(0.85))
        }
    }

    #if os(macOS)
    private func macZoomLayer(_ loaded: DecodedLightboxImage) -> some View {
        GeometryReader { geo in
            let fitted = ReaderImageLoader.fittedSize(imageSize: loaded.pixelSize, containerSize: geo.size)
            ZStack {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { dismiss() }

                Image(nsImage: loaded.platformImage)
                    .resizable()
                    .scaledToFit()
                    .padding(loaded.hasTransparency ? 10 : 0)
                    .background {
                        if loaded.hasTransparency {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color(red: 0.98, green: 0.973, blue: 0.953))
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                    .scaleEffect(scale)
                    .offset(panOffset)
                    .onTapGesture(count: 2) {
                        let target: CGFloat = scale > 1.15 ? 1.0 : ReaderImageLoader.doubleTapScale
                        applyMacZoom(target)
                    }
                    .onTapGesture(count: 1) {
                        showHud.toggle()
                    }
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                let next = min(max(baseScale * value.magnification, ReaderImageLoader.minScale), ReaderImageLoader.maxScale)
                                scale = next
                                panOffset = ReaderImageLoader.clampOffset(panOffset, scale: next, imageSize: loaded.pixelSize, containerSize: geo.size)
                            }
                            .onEnded { _ in
                                baseScale = scale
                            }
                    )
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1.02 else { return }
                                let raw = CGSize(
                                    width: dragStartOffset.width + value.translation.width,
                                    height: dragStartOffset.height + value.translation.height
                                )
                                panOffset = ReaderImageLoader.clampOffset(raw, scale: scale, imageSize: loaded.pixelSize, containerSize: geo.size)
                            }
                            .onEnded { _ in
                                dragStartOffset = panOffset
                            }
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { containerSize = geo.size }
            .onChange(of: geo.size) { _, newSize in
                containerSize = newSize
                panOffset = ReaderImageLoader.clampOffset(panOffset, scale: scale, imageSize: loaded.pixelSize, containerSize: newSize)
                dragStartOffset = panOffset
            }
        }
        .padding(32)
    }

    private func applyMacZoom(_ target: CGFloat) {
        let clamped = min(max(target, ReaderImageLoader.minScale), ReaderImageLoader.maxScale)
        let imgSize = loaded?.pixelSize ?? .zero
        let nextOffset = clamped <= 1.02
            ? .zero
            : ReaderImageLoader.clampOffset(panOffset, scale: clamped, imageSize: imgSize, containerSize: containerSize)
        withAnimation(YYMotion.reduce ? nil : YYMotion.quick) {
            scale = clamped
            baseScale = clamped
            panOffset = nextOffset
            dragStartOffset = nextOffset
        }
    }
    #endif

    private func setZoom(_ target: CGFloat) {
        let clamped = min(max(target, ReaderImageLoader.minScale), ReaderImageLoader.maxScale)
        #if os(iOS)
        requestedZoom = (clamped, requestedZoom.tick + 1)
        #else
        applyMacZoom(clamped)
        #endif
    }

    private var hudLayer: some View {
        let pillBg = eink ? paper.bg : Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.84)
        let pillBorder = eink ? paper.line : Color.white.opacity(0.16)
        let pillFg = eink ? paper.ink : Color.white

        return ZStack {
            VStack {
                HStack {
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(pillFg)
                            .frame(width: 40, height: 40)
                            .background(pillBg, in: Circle())
                            .overlay(Circle().strokeBorder(pillBorder, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("关闭"))
                    .accessibilityIdentifier("yy.reader.imageLightbox.close")
                }
                .padding(.top, 14)
                .padding(.trailing, 16)

                Spacer()

                VStack(spacing: 10) {
                    if let caption = image.caption, !caption.isEmpty {
                        ScrollView {
                            Text(caption)
                                .font(.yy(size: 13))
                                .foregroundStyle(pillFg.opacity(0.92))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                        }
                        .frame(maxWidth: 520, maxHeight: 90)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(pillBg, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(pillBorder, lineWidth: 0.5))
                    }

                    if loaded != nil {
                        let percent = Int((scale * 100).rounded())
                        HStack(spacing: 2) {
                            Button {
                                setZoom(ReaderImageLoader.stepZoom(scale, zoomIn: false))
                            } label: {
                                Image(systemName: "minus")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(width: 34, height: 34)
                            }
                            .buttonStyle(.plain)
                            .disabled(scale <= ReaderImageLoader.minScale + 0.05)
                            .opacity(scale <= ReaderImageLoader.minScale + 0.05 ? 0.35 : 1)
                            .accessibilityLabel(Text("缩小"))

                            Button {
                                setZoom(1.0)
                            } label: {
                                Text("\(percent)%")
                                    .font(.yy(size: 12, weight: .medium).monospacedDigit())
                                    .padding(.horizontal, 10)
                                    .frame(height: 34)
                            }
                            .buttonStyle(.plain)
                            .disabled(scale <= 1.02)
                            .accessibilityLabel(Text("重置缩放"))

                            Button {
                                setZoom(ReaderImageLoader.stepZoom(scale, zoomIn: true))
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(width: 34, height: 34)
                            }
                            .buttonStyle(.plain)
                            .disabled(scale >= ReaderImageLoader.maxScale - 0.05)
                            .opacity(scale >= ReaderImageLoader.maxScale - 0.05 ? 0.35 : 1)
                            .accessibilityLabel(Text("放大"))
                        }
                        .foregroundStyle(pillFg)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(pillBg, in: Capsule())
                        .overlay(Capsule().strokeBorder(pillBorder, lineWidth: 0.5))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
    }
}

#if os(iOS)
/// Native `UIScrollView` pinch-to-zoom, momentum panning, and focal double-tap zoom container.
private struct IOSZoomableImageScrollView: UIViewRepresentable {
    let image: UIImage
    let hasTransparency: Bool
    @Binding var scale: CGFloat
    let requestedZoom: (scale: CGFloat, tick: Int)
    let onTapBackdrop: () -> Void
    let onTapImage: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.backgroundColor = .clear
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = ReaderImageLoader.minScale
        scroll.maximumZoomScale = ReaderImageLoader.maxScale
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never

        let container = UIView()
        container.backgroundColor = hasTransparency
            ? UIColor(red: 0.98, green: 0.973, blue: 0.953, alpha: 1)
            : .clear
        container.layer.cornerRadius = hasTransparency ? 8 : 0
        container.clipsToBounds = hasTransparency

        let iv = UIImageView(image: image)
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = true
        container.addSubview(iv)
        scroll.addSubview(container)

        context.coordinator.scrollView = scroll
        context.coordinator.containerView = container
        context.coordinator.imageView = iv

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scroll.addGestureRecognizer(singleTap)

        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            scroll.setZoomScale(1.0, animated: false)
            context.coordinator.layoutIfNeeded(force: true)
        } else {
            context.coordinator.layoutIfNeeded(force: false)
        }
        if context.coordinator.lastZoomTick != requestedZoom.tick {
            context.coordinator.lastZoomTick = requestedZoom.tick
            scroll.setZoomScale(requestedZoom.scale, animated: true)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: IOSZoomableImageScrollView
        weak var scrollView: UIScrollView?
        weak var containerView: UIView?
        weak var imageView: UIImageView?
        var lastBoundsSize: CGSize = .zero
        var lastZoomTick: Int = 0

        init(_ parent: IOSZoomableImageScrollView) {
            self.parent = parent
        }

        func layoutIfNeeded(force: Bool) {
            guard let scroll = scrollView, let container = containerView, let iv = imageView else { return }
            let boundsSize = scroll.bounds.size
            guard boundsSize.width > 0, boundsSize.height > 0 else { return }
            if !force && boundsSize == lastBoundsSize { return }
            lastBoundsSize = boundsSize
            let fitted = ReaderImageLoader.fittedSize(imageSize: parent.image.size, containerSize: boundsSize)
            let pad: CGFloat = parent.hasTransparency ? 8 : 0
            container.frame = CGRect(origin: .zero, size: fitted)
            iv.frame = container.bounds.insetBy(dx: pad, dy: pad)
            scroll.contentSize = fitted
            centerContent()
        }

        func centerContent() {
            guard let scroll = scrollView, let container = containerView else { return }
            let offsetX = max(0, (scroll.bounds.width - container.frame.width) * 0.5)
            let offsetY = max(0, (scroll.bounds.height - container.frame.height) * 0.5)
            scroll.contentInset = UIEdgeInsets(top: offsetY, left: offsetX, bottom: offsetY, right: offsetX)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerContent()
            parent.scale = scrollView.zoomScale
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard let scroll = scrollView, let container = containerView else { return }
            if scroll.zoomScale > 1.15 {
                scroll.setZoomScale(1.0, animated: true)
            } else {
                let target = ReaderImageLoader.doubleTapScale
                let point = gr.location(in: container)
                let w = scroll.bounds.width / target
                let h = scroll.bounds.height / target
                let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scroll.zoom(to: rect, animated: true)
            }
        }

        @objc func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard let scroll = scrollView, let container = containerView else { return }
            let loc = gr.location(in: scroll)
            if scroll.zoomScale <= 1.02 && !container.frame.contains(loc) {
                parent.onTapBackdrop()
            } else {
                parent.onTapImage()
            }
        }
    }
}
#endif
