import ImageIO
import SwiftUI

struct BookOpeningIndicator: View {
    let eink: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var started: Date?

    var body: some View {
        Color.clear.overlay {
            if let started {
                if reduceMotion || eink || scenePhase != .active {
                    book(elapsed: 0)
                } else {
                    TimelineView(.animation(minimumInterval: Self.frameDuration)) { timeline in
                        book(elapsed: timeline.date.timeIntervalSince(started))
                    }
                }
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled { started = .now }
        }
    }

    private func book(elapsed: TimeInterval) -> some View {
        Group {
            if Self.frames.isEmpty {
                Image(systemName: "book")
                    .font(.system(size: 32))
            } else {
                let cycle = Self.frameDuration * Double(Self.frames.count)
                let time = max(0, elapsed).truncatingRemainder(dividingBy: cycle)
                let frame = min(Int(time / Self.frameDuration), Self.frames.count - 1)
                Image(decorative: Self.frames[frame], scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 80)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("正在准备…"))
        .accessibilityIdentifier("readerOpening")
    }

    // The approved loop, shared with Android, is an 8 × 4 sheet of 40 ms frames.
    private static let frameDuration = 0.04
    private static let frames: [CGImage] = {
        let columns = 8, rows = 4
        guard let url = Bundle.main.url(forResource: "book-opening", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil),
              sheet.width.isMultiple(of: columns), sheet.height.isMultiple(of: rows) else { return [] }
        let width = sheet.width / columns, height = sheet.height / rows
        return (0..<(columns * rows)).compactMap { frame in
            sheet.cropping(to: CGRect(x: (frame % columns) * width, y: (frame / columns) * height, width: width, height: height))
        }
    }()
}
