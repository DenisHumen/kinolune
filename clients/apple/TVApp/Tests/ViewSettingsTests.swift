// SPDX-License-Identifier: MPL-2.0
// TV-020: «Dim Watched» and «Watched at the End» — the keys, defaults and
// stored text of the Flutter app, the family's values (SYNC-021) and the
// order of the lists.
import XCTest
@testable import TVApp

@MainActor
final class ViewSettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "tv-view-settings-tests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    func testDefaultsAndStoredText() {
        let settings = ViewSettings(defaults: defaults)
        XCTAssertTrue(settings.dimWatched)
        XCTAssertFalse(settings.watchedLast)
        XCTAssertEqual(ViewSettings.dimWatchedKey, "library_dim_watched")
        XCTAssertEqual(ViewSettings.watchedLastKey, "library_watched_last")

        settings.set(ViewSettings.dimWatchedKey, ViewSettings.text(dimWatched: false))
        settings.set(ViewSettings.watchedLastKey, ViewSettings.text(watchedLast: true))
        XCTAssertEqual(defaults.string(forKey: "library_dim_watched"), "false")
        XCTAssertEqual(defaults.string(forKey: "library_watched_last"), "true")
        let again = ViewSettings(defaults: defaults)
        XCTAssertFalse(again.dimWatched)
        XCTAssertTrue(again.watchedLast)

        // The default is "absent", as in the other apps.
        again.set(ViewSettings.dimWatchedKey, ViewSettings.text(dimWatched: true))
        XCTAssertNil(defaults.string(forKey: "library_dim_watched"))
    }

    func testAFamilyValueIsTakenOnceAndALocalChangeStays() {
        let settings = ViewSettings(defaults: defaults)
        let family: [String: String?] = ["library_dim_watched": "false", "library_watched_last": "true", "ui_locale": "ru"]
        settings.apply(family: family)
        XCTAssertFalse(settings.dimWatched)
        XCTAssertTrue(settings.watchedLast)
        XCTAssertNil(defaults.string(forKey: "ui_locale"))

        // Changed here without a family: the same old value does not undo it.
        settings.set(ViewSettings.dimWatchedKey, nil)
        settings.apply(family: family)
        XCTAssertTrue(settings.dimWatched)
        // A new one does; nil is the default.
        settings.apply(family: ["library_watched_last": String?.none])
        XCTAssertFalse(settings.watchedLast)
    }

    /// BUG-903: a wall stays where it is while titles are still found.
    func testNewTitlesDoNotMoveTheWall() {
        func item(_ id: String, _ title: String) -> TVItem { TVItem(id: id, kind: .movie, title: title) }
        let shown = [item("a", "a.mkv"), item("b", "b.mkv"), item("c", "c.mkv")]
        let found = [item("new", "Aurora"), item("c", "Birch"), item("a", "Zephyr"), item("other", "Zinc")]
        let kept = BrowseModel.inPlace(found, as: shown)
        XCTAssertEqual(kept.map(\.id), ["a", "c", "new", "other"])
        XCTAssertEqual(kept.first?.title, "Zephyr")
        XCTAssertEqual(BrowseModel.inPlace(found, as: []), found)
    }

    func testWatchedTitlesGoLastWhenAsked() async {
        let browse = BrowseModel(settings: ViewSettings(defaults: defaults)) { FixtureLibrary() }
        await browse.load()
        XCTAssertEqual(browse.movies.prefix(3).map(\.id), ["m1", "m2", "m3"])
        XCTAssertTrue(browse.movies[1].watched)

        await browse.setWatchedLast(true)
        XCTAssertEqual(browse.movies.prefix(3).map(\.id), ["m1", "m3", "m4"])
        XCTAssertEqual(browse.movies.suffix(3).map(\.id), ["m2", "m7", "m13"])
        XCTAssertEqual(browse.shows.map(\.id), ["s1", "s2", "s4", "s3"])
        XCTAssertFalse(browse.home.continueWatching.contains(where: \.watched))

        await browse.setWatchedLast(false)
        XCTAssertEqual(browse.movies.prefix(3).map(\.id), ["m1", "m2", "m3"])
    }
}
