import Foundation
import XCTest
import YuyueCore
@testable import Yuyue

final class UpdateOfferTests: XCTestCase {
    private func makeInfo(
        version: String,
        date: String = "2026-12-13",
        notesZh: [String] = [],
        notesEn: [String] = []
    ) -> UpdateInfo {
        UpdateInfo(
            version: version,
            code: 19,
            date: date,
            page: "https://github.com/inokoru/yuyue/releases/tag/v\(version)",
            apk: "",
            size: 0,
            sha256: "",
            apks: [],
            changelog: "",
            notes: Notes(zh: notesZh, en: notesEn)
        )
    }

    @MainActor
    func testOfferReleaseUsesOnlyTargetVersionInlineNotes() {
        let info = makeInfo(
            version: "0.3.0",
            notesZh: ["桌面书词上线"],
            notesEn: ["Desktop Book-Lyrics"]
        )
        let changelog = [
            Release(version: "0.3.0", date: "2026-12-13", notesZh: ["桌面书词上线"], notesEn: ["Desktop Book-Lyrics"]),
            Release(version: "0.2.5", date: "2026-12-08", notesZh: ["旧版本更新"], notesEn: ["Old release"]),
            Release(version: "0.2.4", date: "2026-12-07", notesZh: ["更早版本更新"], notesEn: ["Older release"]),
        ]

        let selected = UpdateRules.offerRelease(for: info, in: changelog)
        XCTAssertEqual(selected.version, "0.3.0")
        XCTAssertEqual(selected.notesZh, ["桌面书词上线"])
        XCTAssertEqual(selected.notesEn, ["Desktop Book-Lyrics"])

        let offer = UpdateOffer(info: info, releases: [selected], edition: UpdateRules.edition(of: info.version, in: changelog))
        let sections = offer.notes.sections
        let allItems = sections.flatMap(\.items)
        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].title, "")
        XCTAssertFalse(allItems.contains("旧版本更新"))
        XCTAssertFalse(allItems.contains("Old release"))
    }

    @MainActor
    func testOfferReleaseFallsBackToMatchingVersionOnlyWhenInlineNotesEmpty() {
        let betaInfo = makeInfo(version: "0.3.0-beta.2", date: "")
        let changelog = [
            Release(version: "0.3.0", date: "2026-12-13", notesZh: ["新版说明"], notesEn: ["New notes"]),
            Release(version: "0.2.5", date: "2026-12-08", notesZh: ["旧版说明"], notesEn: ["Old notes"]),
        ]

        let selected = UpdateRules.offerRelease(for: betaInfo, in: changelog)
        XCTAssertEqual(selected.version, "0.3.0-beta.2")
        XCTAssertEqual(selected.date, "2026-12-13")
        XCTAssertEqual(selected.notesZh, ["新版说明"])
        XCTAssertEqual(selected.notesEn, ["New notes"])
    }
}
