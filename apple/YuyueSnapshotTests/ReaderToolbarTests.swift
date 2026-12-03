import Foundation
import Testing
@testable import Yuyue

@MainActor
struct ReaderToolbarTests {
    @Test func parseTopHandlesNilEmptyDuplicatesUnknownsAndMaxLimit() {
        #expect(ReaderToolbarPrefs.parseTop(nil) == ReaderToolbarPrefs.defaultTop)
        #expect(ReaderToolbarPrefs.parseTop("") == [])
        #expect(ReaderToolbarPrefs.parseTop("   ") == [])
        #expect(ReaderToolbarPrefs.parseTop("bogus,unknown") == ReaderToolbarPrefs.defaultTop)

        #expect(
            ReaderToolbarPrefs.parseTop("companion, notes, companion, invalid")
                == [.companion, .notes]
        )

        #expect(
            ReaderToolbarPrefs.parseTop("search,bookmark,companion,notes,translate")
                == [.search, .bookmark, .companion]
        )
    }

    @Test func configEnforcesMutualExclusionAndSideDefaults() {
        let parsed = ReaderToolbarPrefs.config(topRaw: "search,companion", thumbRaw: "companion", thumbSideRaw: "left")
        #expect(parsed.top == [.search, .companion])
        #expect(parsed.thumb == nil)
        #expect(parsed.thumbSide == .left)

        let sideDefault = ReaderToolbarPrefs.config(topRaw: "search", thumbRaw: "companion", thumbSideRaw: "center")
        #expect(sideDefault.thumb == .companion)
        #expect(sideDefault.thumbSide == .right)
    }

    @Test func mutationsEnforceMutualExclusionBoundsAndOrder() {
        let base = ReaderToolbarPrefs.defaultConfig
        #expect(ReaderToolbarPrefs.isDefault(base))

        let withCompanion = ReaderToolbarPrefs.addToTop(.companion, in: base)
        #expect(withCompanion.top == [.search, .bookmark, .companion])
        #expect(!ReaderToolbarPrefs.isDefault(withCompanion))

        // 4th tool is a no-op
        #expect(ReaderToolbarPrefs.addToTop(.notes, in: withCompanion) == withCompanion)

        // Reorder inside top bar
        let reordered = ReaderToolbarPrefs.moveInTop(from: 2, to: 0, in: withCompanion)
        #expect(reordered.top == [.companion, .search, .bookmark])

        // Moving a top-bar tool to thumb removes it from top automatically
        let toThumb = ReaderToolbarPrefs.setThumb(.companion, in: reordered)
        #expect(toThumb.top == [.search, .bookmark])
        #expect(toThumb.thumb == .companion)

        // Adding the thumb tool back to top clears thumb automatically
        let backToTop = ReaderToolbarPrefs.addToTop(.companion, in: toThumb)
        #expect(backToTop.top == [.search, .bookmark, .companion])
        #expect(backToTop.thumb == nil)

        // Removing all top tools leaves an empty top list (only pinned ··· remains)
        let cleared = ReaderToolbarPrefs.removeFromTop(
            .bookmark,
            in: ReaderToolbarPrefs.removeFromTop(.search, in: base)
        )
        #expect(cleared.top.isEmpty)
        #expect(ReaderToolbarPrefs.serializeTop(cleared.top) == "")
    }

    @Test func foldedDefaultsAndAvailableInMoreStayConsistent() {
        let base = ReaderToolbarPrefs.defaultConfig
        #expect(ReaderToolbarPrefs.foldedDefaults(base).isEmpty)
        #expect(!ReaderToolbarPrefs.availableInMore(base).contains(.search))
        #expect(!ReaderToolbarPrefs.availableInMore(base).contains(.bookmark))
        #expect(ReaderToolbarPrefs.availableInMore(base).contains(.companion))

        let noSearch = ReaderToolbarPrefs.removeFromTop(.search, in: base)
        #expect(ReaderToolbarPrefs.foldedDefaults(noSearch) == [.search])

        let searchOnThumb = ReaderToolbarPrefs.setThumb(.search, in: noSearch)
        #expect(ReaderToolbarPrefs.foldedDefaults(searchOnThumb).isEmpty)
        #expect(!ReaderToolbarPrefs.availableInMore(searchOnThumb).contains(.search))

        let onlyBookmarkFolded = ReaderToolbarPrefs.removeFromTop(.bookmark, in: searchOnThumb)
        #expect(ReaderToolbarPrefs.foldedDefaults(onlyBookmarkFolded) == [.bookmark])

        let partition = onlyBookmarkFolded.top
            + (onlyBookmarkFolded.thumb.map { [$0] } ?? [])
            + ReaderToolbarPrefs.availableInMore(onlyBookmarkFolded)
        #expect(partition.count == ReaderTool.allCases.count)
        #expect(Set(partition) == Set(ReaderTool.allCases))
    }

    @Test func contextFilteringHidesInapplicableToolsForPdfPodcastAndEInk() {
        let cfg = ReaderToolbarConfig(
            top: [.companion, .translate, .daynight],
            thumb: .eyecare,
            thumbSide: .left
        )

        #expect(
            ReaderToolbarPrefs.visibleTop(cfg, isPdf: false, isPodcast: false, eink: false)
                == [.companion, .translate, .daynight]
        )
        #expect(ReaderToolbarPrefs.visibleThumb(cfg, isPdf: false, isPodcast: false, eink: false) == .eyecare)

        #expect(
            ReaderToolbarPrefs.visibleTop(cfg, isPdf: true, isPodcast: false, eink: false)
                == [.daynight]
        )
        #expect(
            ReaderToolbarPrefs.visibleTop(cfg, isPdf: false, isPodcast: true, eink: false)
                == [.companion, .daynight]
        )
        #expect(
            ReaderToolbarPrefs.visibleTop(cfg, isPdf: false, isPodcast: false, eink: true)
                == [.companion, .translate]
        )
        #expect(ReaderToolbarPrefs.visibleThumb(cfg, isPdf: false, isPodcast: false, eink: true) == nil)
    }
}
