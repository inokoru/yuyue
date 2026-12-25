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

    func testAutoCheckRespectsCooldownRetryBackoffAndStaleOffer() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Auto disabled -> never checks.
        XCTAssertFalse(UpdateRules.shouldCheckAutomatically(
            autoOn: false, lastSuccess: nil, lastWasCurrent: true, retryAfter: nil, now: now
        ))

        // Offline startup never advances lastSuccess; retries after 30-min backoff, not locked for 24h.
        let retryFuture = now.addingTimeInterval(15 * 60)
        XCTAssertFalse(UpdateRules.shouldCheckAutomatically(
            autoOn: true, lastSuccess: nil, lastWasCurrent: false, retryAfter: retryFuture, now: now
        ))
        let retryPast = now.addingTimeInterval(-60)
        XCTAssertTrue(UpdateRules.shouldCheckAutomatically(
            autoOn: true, lastSuccess: nil, lastWasCurrent: false, retryAfter: retryPast, now: now
        ))

        // Successful current check throttles for 24h, then allows checking again.
        let tenHoursAgo = now.addingTimeInterval(-10 * 3600)
        XCTAssertFalse(UpdateRules.shouldCheckAutomatically(
            autoOn: true, lastSuccess: tenHoursAgo, lastWasCurrent: true, retryAfter: nil, now: now
        ))
        let twentyFiveHoursAgo = now.addingTimeInterval(-25 * 3600)
        XCTAssertTrue(UpdateRules.shouldCheckAutomatically(
            autoOn: true, lastSuccess: twentyFiveHoursAgo, lastWasCurrent: true, retryAfter: nil, now: now
        ))

        // Restarting within 24h when an un-installed offer was previously seen re-hydrates immediately,
        // while an already-loaded offer in memory does not re-fetch on every window focus.
        XCTAssertTrue(UpdateRules.shouldCheckAutomatically(
            autoOn: true, lastSuccess: tenHoursAgo, lastWasCurrent: false, hasLoadedOffer: false, retryAfter: nil, now: now
        ))
        XCTAssertFalse(UpdateRules.shouldCheckAutomatically(
            autoOn: true, lastSuccess: tenHoursAgo, lastWasCurrent: false, hasLoadedOffer: true, retryAfter: nil, now: now
        ))
    }

    func testFeedbackMailtoURLAndClipboardFallback() {
        let url = Feedback.mailtoURL(subject: "语阅反馈", message: "  翻页动画很顺滑  ", deviceSummary: "0.3.1 · macOS")
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        XCTAssertEqual(comps?.scheme, "mailto")
        XCTAssertEqual(comps?.path, Feedback.supportEmail)
        let subject = comps?.queryItems?.first(where: { $0.name == "subject" })?.value
        let body = comps?.queryItems?.first(where: { $0.name == "body" })?.value
        XCTAssertEqual(subject, "语阅反馈")
        XCTAssertEqual(body, "翻页动画很顺滑\n\n---\n0.3.1 · macOS")

        let longText = String(repeating: "语", count: Feedback.mailBodyMax + 100)
        let clippedBody = URLComponents(
            url: Feedback.mailtoURL(subject: "Feedback", message: longText, deviceSummary: nil),
            resolvingAgainstBaseURL: false
        )?.queryItems?.first(where: { $0.name == "body" })?.value
        XCTAssertEqual(clippedBody?.unicodeScalars.count, Feedback.mailBodyMax)

        XCTAssertEqual(Feedback.clipboardFollowUpText(message: "   "), Feedback.supportEmail)
        let combined = Feedback.clipboardFollowUpText(message: "需要回复")
        XCTAssertTrue(combined.contains(Feedback.supportEmail))
        XCTAssertTrue(combined.hasSuffix("\n\n需要回复"))
    }
}
