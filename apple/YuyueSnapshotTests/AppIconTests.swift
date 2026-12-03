import XCTest
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
@testable import Yuyue

final class AppIconTests: XCTestCase {
    func testIconOrderAndIdentifiers() {
        XCTAssertEqual(
            AppIconChoice.allCases.map(\.id),
            ["fish", "default", "night", "camel", "sage", "mist", "blush"]
        )
        XCTAssertNil(AppIconChoice.fish.alternateIconName)
        XCTAssertEqual(AppIconChoice.fish.assetName, "AppIconFish")
        XCTAssertEqual(AppIconChoice.default.id, "default")
        XCTAssertEqual(AppIconChoice.default.alternateIconName, "AppIcon")
        XCTAssertEqual(AppIconChoice.default.assetName, "AppIcon")
        XCTAssertEqual(AppIconChoice.night.alternateIconName, "AppIconNight")
        XCTAssertEqual(AppIconChoice.camel.alternateIconName, "AppIconCamelCloth")
        XCTAssertEqual(AppIconChoice.sage.alternateIconName, "AppIconSageCloth")
        XCTAssertEqual(AppIconChoice.mist.alternateIconName, "AppIconMistCloth")
        XCTAssertEqual(AppIconChoice.blush.alternateIconName, "AppIconBlushCloth")
    }

    func testAlternateIconNameRoundTripAndFallback() {
        for choice in AppIconChoice.allCases {
            XCTAssertEqual(AppIconChoice(alternateIconName: choice.alternateIconName), choice)
            XCTAssertEqual(choice.previewAssetName, "IconPreview_\(choice.assetName)")
        }
        XCTAssertEqual(AppIconChoice(alternateIconName: "UnknownIcon"), .fish)
        XCTAssertEqual(AppIconChoice(alternateIconName: ""), .fish)
    }

    @MainActor
    func testAllPreviewAssetsLoadFromAppBundle() {
        for choice in AppIconChoice.allCases {
            #if canImport(UIKit)
            let image = UIImage(named: choice.previewAssetName)
            XCTAssertNotNil(image, "Missing iOS preview asset \(choice.previewAssetName)")
            #elseif canImport(AppKit)
            let image = NSImage(named: choice.previewAssetName)
            XCTAssertNotNil(image, "Missing macOS preview asset \(choice.previewAssetName)")
            #endif
        }
    }

    #if os(macOS)
    @MainActor
    func testMenuBarTemplatesLoadFromAppBundle() {
        XCTAssertEqual(MenuBarIcon.still?.isTemplate, true)
        XCTAssertEqual(MenuBarIcon.loopFrames.count, 30)
        for frame in MenuBarIcon.loopFrames {
            XCTAssertTrue(frame.isTemplate)
            XCTAssertEqual(frame.size, NSSize(width: 18, height: 18))
        }
    }

    @MainActor
    func testMacDockIconOffscreenRendering() {
        for choice in AppIconChoice.allCases {
            for isDark in [false, true] {
                let rendered = AppIconChoice.renderMacDockIcon(for: choice, isDark: isDark)
                XCTAssertNotNil(rendered, "Failed to render Dock icon for \(choice.id) dark=\(isDark)")
                XCTAssertEqual(rendered?.size, NSSize(width: 512, height: 512))
            }
        }
    }

    @MainActor
    func testMacDockSwitchesBetweenRicePaperAndBlueFish() throws {
        // AppKit supplies its own backing scale for the application icon.
        func thumbnailPixels(_ image: NSImage?) throws -> [UInt8] {
            let image = try XCTUnwrap(image)
            var frame = NSRect(origin: .zero, size: image.size)
            let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: &frame, context: nil, hints: nil))
            let side = 16
            let context = try XCTUnwrap(CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: data, count: side * side * 4))
        }

        func difference(_ first: [UInt8], _ second: [UInt8]) -> Int {
            zip(first, second).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        }

        let app = try XCTUnwrap(NSApp)
        defer { AppIconChoice.applyMacDockIcon(force: true) }
        let isDark = PaperAppearance.currentEffectiveDark()
        let fish = try thumbnailPixels(AppIconChoice.renderMacDockIcon(for: .fish, isDark: isDark))
        let ricePaper = try thumbnailPixels(AppIconChoice.renderMacDockIcon(for: .default, isDark: isDark))

        AppIconChoice.applyMacDockIcon(for: .default, force: true)
        let currentRicePaper = try thumbnailPixels(app.applicationIconImage)
        XCTAssertLessThan(difference(currentRicePaper, ricePaper), difference(currentRicePaper, fish))

        AppIconChoice.applyMacDockIcon(for: .fish)
        let currentFish = try thumbnailPixels(app.applicationIconImage)
        XCTAssertLessThan(difference(currentFish, fish), difference(currentFish, ricePaper))
    }
    #endif
}
