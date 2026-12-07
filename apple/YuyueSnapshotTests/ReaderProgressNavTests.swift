import Foundation
import Testing
import YuyueCore
@testable import Yuyue

struct ReaderProgressNavTests {
    @Test func `resolvePosition weights counted linear text sections accurately`() throws {
        let sections: [ReaderProgressNav.SectionSpan] = [
            .init(index: 0, units: 500, sentences: 10, isCounted: false), // cover / boilerplate
            .init(index: 1, units: 1000, sentences: 20, isCounted: true),
            .init(index: 2, units: 3000, sentences: 60, isCounted: true),
            .init(index: 3, units: 200, sentences: 5, isCounted: false),  // colophon
        ]

        let start = try #require(ReaderProgressNav.resolvePosition(fraction: 0.0, sections: sections))
        #expect(start.section == 1)
        #expect(start.sentence == 0)

        let clampedLow = try #require(ReaderProgressNav.resolvePosition(fraction: -0.2, sections: sections))
        #expect(clampedLow.section == 1)
        #expect(clampedLow.sentence == 0)

        // 25% of 4000 counted units = 1000 -> boundary at end of section 1
        let quarter = try #require(ReaderProgressNav.resolvePosition(fraction: 0.25, sections: sections))
        #expect(quarter.section == 1)
        #expect(quarter.sentence == 19)

        // 62.5% of 4000 counted units = 2500 -> halfway through section 2 (1500/3000 -> sentence 30)
        let midSecond = try #require(ReaderProgressNav.resolvePosition(fraction: 0.625, sections: sections))
        #expect(midSecond.section == 2)
        #expect(midSecond.sentence == 30)

        let end = try #require(ReaderProgressNav.resolvePosition(fraction: 1.0, sections: sections))
        #expect(end.section == 2)
        #expect(end.sentence == 59)

        let clampedHigh = try #require(ReaderProgressNav.resolvePosition(fraction: 1.5, sections: sections))
        #expect(clampedHigh.section == 2)
        #expect(clampedHigh.sentence == 59)
    }

    @Test func `resolvePosition handles empty and zero-unit fallbacks safely`() throws {
        #expect(ReaderProgressNav.resolvePosition(fraction: 0.5, sections: []) == nil)

        let zeroUnits: [ReaderProgressNav.SectionSpan] = [
            .init(index: 0, units: 0, sentences: 0, isCounted: true),
            .init(index: 1, units: 0, sentences: 0, isCounted: true),
            .init(index: 2, units: 0, sentences: 0, isCounted: true),
            .init(index: 3, units: 0, sentences: 0, isCounted: true),
        ]
        let mid = try #require(ReaderProgressNav.resolvePosition(fraction: 0.5, sections: zeroUnits))
        #expect(mid.section == 2)
        #expect(mid.sentence == 0)

        let uncountedOnly: [ReaderProgressNav.SectionSpan] = [
            .init(index: 4, units: 100, sentences: 3, isCounted: false),
        ]
        let fallback = try #require(ReaderProgressNav.resolvePosition(fraction: 0.5, sections: uncountedOnly))
        #expect(fallback.section == 4)
        #expect(fallback.sentence == 0)
    }

    @Test func `buildSegments preserves short books and coalesces long books to 24 segments`() {
        let empty = ReaderProgressNav.buildSegments(chapters: [])
        #expect(empty.count == 1)
        #expect(empty[0].startFraction == 0)
        #expect(empty[0].endFraction == 1)

        let shortChapters = (0 ..< 12).map { i in
            ReaderProgressNav.ChapterSpan(
                id: i,
                title: "第\(i + 1)章",
                startFraction: Double(i) / 12.0,
                endFraction: Double(i + 1) / 12.0
            )
        }
        let shortSegs = ReaderProgressNav.buildSegments(chapters: shortChapters)
        #expect(shortSegs.count == 12)
        #expect(abs(shortSegs[0].fillRatio(at: 1.0 / 24.0) - 0.5) < 0.001)
        #expect(shortSegs[0].fillRatio(at: 0.5) == 1.0)
        #expect(shortSegs[11].fillRatio(at: 0.5) == 0.0)

        let longChapters = (0 ..< 120).map { i in
            ReaderProgressNav.ChapterSpan(
                id: i,
                title: "第\(i + 1)章",
                startFraction: Double(i) / 120.0,
                endFraction: Double(i + 1) / 120.0
            )
        }
        let longSegs = ReaderProgressNav.buildSegments(chapters: longChapters)
        #expect(longSegs.count == ReaderProgressNav.maxVisualSegments)
        #expect(longSegs.first?.startFraction == 0.0)
        #expect(longSegs.last?.endFraction == 1.0)
        for i in 1 ..< longSegs.count {
            #expect(longSegs[i].startFraction >= longSegs[i - 1].startFraction)
            #expect(longSegs[i].endFraction >= longSegs[i].startFraction)
        }
    }

    @Test func `parseJump handles pages percentages chapters full-width digits and validation errors`() {
        #expect(ReaderProgressNav.parseJump("   ", unit: .page, totalPages: 360, chapterCount: 12) == .empty)

        // Page parsing (half-width & full-width)
        let p1 = ReaderProgressNav.parseJump("1", unit: .page, totalPages: 360, chapterCount: 12)
        #expect(p1 == .page(1, fraction: 0.0))

        let p360 = ReaderProgressNav.parseJump("３６０", unit: .page, totalPages: 360, chapterCount: 12)
        #expect(p360 == .page(360, fraction: 1.0))

        #expect(ReaderProgressNav.parseJump("0", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.pageOutOfRange(maxPages: 360)))
        #expect(ReaderProgressNav.parseJump("361", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.pageOutOfRange(maxPages: 360)))

        // Percent parsing (explicit % in page mode, bare number in percent mode, full-width)
        #expect(ReaderProgressNav.parseJump("45%", unit: .page, totalPages: 360, chapterCount: 12) == .percent(45, fraction: 0.45))
        #expect(ReaderProgressNav.parseJump("４５％", unit: .page, totalPages: 360, chapterCount: 12) == .percent(45, fraction: 0.45))
        #expect(ReaderProgressNav.parseJump("50", unit: .percent, totalPages: 360, chapterCount: 12) == .percent(50, fraction: 0.5))
        #expect(ReaderProgressNav.parseJump("101%", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.percentOutOfRange))
        #expect(ReaderProgressNav.parseJump("-5", unit: .percent, totalPages: 360, chapterCount: 12) == .invalid(.percentOutOfRange))

        // Chapter parsing
        #expect(ReaderProgressNav.parseJump("第8章", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 7))
        #expect(ReaderProgressNav.parseJump("第 12 回", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 11))
        #expect(ReaderProgressNav.parseJump("第８章", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 7))
        #expect(ReaderProgressNav.parseJump("ch 3", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 2))
        #expect(ReaderProgressNav.parseJump("Chapter 12", unit: .page, totalPages: 360, chapterCount: 12) == .chapter(index: 11))
        #expect(ReaderProgressNav.parseJump("第13章", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.chapterOutOfRange(maxChapters: 12)))
        #expect(ReaderProgressNav.parseJump("第0章", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.chapterOutOfRange(maxChapters: 12)))

        // Invalid syntax
        #expect(ReaderProgressNav.parseJump("hello", unit: .page, totalPages: 360, chapterCount: 12) == .invalid(.invalidFormat))
    }

    @Test func `estimated pages and return direction remain consistent at boundaries`() {
        #expect(ReaderProgressNav.totalEstimatedPages(totalUnits: 0, unitsPerPage: nil) == 1)
        #expect(ReaderProgressNav.totalEstimatedPages(totalUnits: 900, unitsPerPage: nil) == 2)
        #expect(ReaderProgressNav.totalEstimatedPages(totalUnits: 1000, unitsPerPage: 250) == 4)

        #expect(ReaderProgressNav.estimatedPage(at: 0.0, totalPages: 360) == 1)
        #expect(ReaderProgressNav.estimatedPage(at: 1.0, totalPages: 360) == 360)
        #expect(ReaderProgressNav.estimatedPage(at: 0.5, totalPages: 1) == 1)

        #expect(ReaderProgressNav.returnDirection(originFraction: 0.2, currentFraction: 0.6) == .up)
        #expect(ReaderProgressNav.returnDirection(originFraction: 0.5, currentFraction: 0.5) == .up)
        #expect(ReaderProgressNav.returnDirection(originFraction: 0.8, currentFraction: 0.3) == .down)
    }

    @Test func `core bookPageEstimate stays steady across covers and short chapters`() {
        let onNormal = bookPageEstimate(
            totalUnits: 146_000,
            bookFraction: 0.35,
            totalReadMinutes: 480,
            fontSize: 18,
            lineHeight: 1.9,
            viewportWidth: 390,
            viewportHeight: 844,
            sideMargin: 24,
            columns: 1,
            samples: [
                SectionPageSample(units: 6_300, pageCount: 15),
                SectionPageSample(units: 8_400, pageCount: 20),
            ]
        )
        let onShort = bookPageEstimate(
            totalUnits: 146_000,
            bookFraction: 0.36,
            totalReadMinutes: 480,
            fontSize: 18,
            lineHeight: 1.9,
            viewportWidth: 390,
            viewportHeight: 844,
            sideMargin: 24,
            columns: 1,
            samples: [
                SectionPageSample(units: 6_300, pageCount: 15),
                SectionPageSample(units: 8_400, pageCount: 20),
                SectionPageSample(units: 95, pageCount: 1),
            ]
        )
        #expect(onNormal.totalPages == onShort.totalPages)
        #expect(onShort.currentPage >= onNormal.currentPage)
        #expect(onNormal.remainingMinutes > 0)

        #expect(ReaderFooterMode.of("invalid") == .bookPage)
        #expect(ReaderFooterMode.bookPage.next == .chapterRemain)
        #expect(ReaderFooterMode.chapterRemain.next == .bookRemain)
        #expect(ReaderFooterMode.bookRemain.next == .bookPage)
    }
}
