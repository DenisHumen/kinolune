// SPDX-License-Identifier: MPL-2.0
// TV-007: the data side of Home, the grids and Detail: season grouping,
// the hero choice, image URLs, the core's library over PACore and the
// browse model.
import XCTest
@testable import TVApp

final class BrowseTests: XCTestCase {
    private func episode(_ id: String, season: Int?, number: Int?) -> TVItem {
        TVItem(id: id, kind: .episode, title: id, showID: "s1", season: season, episode: number)
    }

    func testSeasonsAreInOrderWithSpecialsLast() {
        let groups = SeasonGroup.group([
            episode("e1", season: 2, number: 2),
            episode("e2", season: 0, number: 1),
            episode("e3", season: 1, number: 1),
            episode("e4", season: 2, number: 1),
            episode("e5", season: nil, number: 2),
        ])
        XCTAssertEqual(groups.map(\.number), [1, 2, 0])
        XCTAssertEqual(groups.map(\.title), ["Season 1", "Season 2", "Specials"])
        // No season number counts as season 1; episodes by number.
        XCTAssertEqual(groups[0].episodes.map(\.id), ["e3", "e5"])
        XCTAssertEqual(groups[1].episodes.map(\.id), ["e4", "e1"])
    }

    // BUG-261: a card that keeps the focus shows what the last load read.
    func testTheFocusedItemIsTheOneOfTheRowsNow() {
        let raw = TVItem(id: "m1", kind: .movie, title: "a.file.name")
        var known = raw
        known.title = "A"
        known.overview = "About A."
        known.backdropURL = URL(string: "https://example.com/a.jpg")
        known.progress = 0.6
        let other = TVItem(id: "m2", kind: .movie, title: "B")
        XCTAssertEqual([other, known].current(raw), known)
        XCTAssertNil([other].current(raw))
    }

    func testOnlyWebImagesAreShown() {
        XCTAssertNotNil(TVItem.imageURL("https://example.com/p.jpg"))
        XCTAssertNotNil(TVItem.imageURL("http://192.168.1.2/p.jpg"))
        // Art of a Mac's local folder does not exist on the Apple TV.
        XCTAssertNil(TVItem.imageURL("file:///Volumes/Media/poster.jpg"))
        XCTAssertNil(TVItem.imageURL(nil))
        XCTAssertNil(TVItem.imageURL(""))
    }

    func testEpisodeLabelAndMinutes() {
        var item = episode("e1", season: 3, number: 7)
        item.durationMs = 44 * 60000 + 40000
        XCTAssertEqual(item.episodeLabel, "S3 · E7")
        XCTAssertEqual(item.minutes, 45)
        XCTAssertNil(TVItem(id: "m1", kind: .movie, title: "A").episodeLabel)
        XCTAssertNil(TVItem(id: "m1", kind: .movie, title: "A").minutes)
    }

    // TV-019: badges are text: the service's name and one decimal; a bare
    // age gets its plus.
    func testRatingAndAgeBadges() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(TVRating(provider: "tmdb", value: 7.84).service, "TMDB")
        XCTAssertEqual(TVRating(provider: "imdb", value: 7.84).service, "IMDb")
        XCTAssertEqual(TVRating(provider: "new_one", value: 1).service, "NEW_ONE")
        XCTAssertEqual(TVRating(provider: "tmdb", value: 7.84).valueText(locale: us), "7.8")
        XCTAssertEqual(TVRating(provider: "tmdb", value: 8).valueText(locale: Locale(identifier: "ru_RU")), "8,0")
        XCTAssertEqual(ItemFacts.ageBadge("16"), "16+")
        XCTAssertEqual(ItemFacts.ageBadge("PG-13"), "PG-13")
        XCTAssertEqual(ItemFacts.ageBadge("18+"), "18+")
        XCTAssertNil(ItemFacts.ageBadge(" "))
        XCTAssertEqual(DetailFactsRow.genreCounts(5), [3, 2, 1, 0])
        XCTAssertEqual(DetailFactsRow.genreCounts(0), [0])
    }

    @MainActor
    func testModelReadsTheFactsOfAnItem() async {
        let model = BrowseModel { FixtureLibrary() }
        let closed = await model.facts(id: "s1")
        XCTAssertEqual(closed, ItemFacts())
        await model.load()
        let rated = await model.facts(id: "s1")
        XCTAssertEqual(rated.ratings.map(\.provider), ["anilist", "shikimori", "tmdb"])
        XCTAssertEqual(rated.age, "16+")
        let unrated = await model.facts(id: "m1")
        XCTAssertEqual(unrated, ItemFacts())
    }

    // The core's library database over PACore: a new file is an empty
    // library, ids that do not exist are nil, a bad id is an error.
    func testCoreLibraryOpensAnEmptyDatabase() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tv-browse-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent(CoreLibrary.databaseFileName).path
        let library = try CoreLibrary(path: path)
        XCTAssertTrue(try library.home(rowLimit: 20).isEmpty)
        XCTAssertEqual(try library.movies(watchedLast: true), [])
        XCTAssertEqual(try library.shows(watchedLast: false), [])
        XCTAssertEqual(try library.familySettings().count, 0)
        // No family on this device: the change stays here.
        XCTAssertFalse(try library.recordSetting(ViewSettings.dimWatchedKey, "false"))
        XCTAssertNil(try library.item(id: "m1"))
        XCTAssertThrowsError(try library.item(id: "not-an-id"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    @MainActor
    func testModelLoadsEveryList() async {
        let model = BrowseModel { FixtureLibrary() }
        XCTAssertEqual(model.phase, .loading)
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.movies.count, FixtureLibrary.movieList.count)
        XCTAssertEqual(model.shows.count, FixtureLibrary.showList.count)
        XCTAssertFalse(model.home.continueWatching.isEmpty)
        let seasons = await model.seasons(showID: "s1")
        XCTAssertEqual(seasons.map(\.number), [1, 2, 0])
        let item = await model.item(id: "m3")
        XCTAssertEqual(item?.title, "Sample Movie 3")
        let missing = await model.item(id: "m999")
        XCTAssertNil(missing)
    }

    /// BUG-734: what the UI test of «From the beginning» stands on.
    func testTheStartedFilmOfTheFixtureIsStartedEverywhere() throws {
        var library = FixtureLibrary()
        XCTAssertNil(try library.item(id: "m3")?.progress)
        XCTAssertEqual(try FixturePlayback(askPassword: false, items: library).playTarget(itemID: "m3").startPositionMs, 0)
        library.started = true
        XCTAssertEqual(try library.item(id: "m3")?.isStarted, true)
        XCTAssertNil(try library.item(id: "m1")?.progress)
        let target = try FixturePlayback(askPassword: false, items: library).playTarget(itemID: "m3")
        XCTAssertEqual(target.startPositionMs, target.durationMs / 5 * 2)
    }

    @MainActor
    func testModelReportsALibraryThatCannotOpen() async {
        struct Broken: Error {}
        let model = BrowseModel { throw Broken() }
        await model.load()
        guard case .failed = model.phase else {
            return XCTFail("expected failed, got \(model.phase)")
        }
        XCTAssertTrue(model.home.isEmpty)
    }

    /// BUG-800: an item that did not come is gone only if the library is read.
    @MainActor
    func testALostReadIsNotAGoneItem() async {
        let library = ShrinkingLibrary()
        let model = BrowseModel { library }
        await model.load()
        XCTAssertTrue(ItemDetailView.isUnread("m3", in: model), "its card is still there")
        library.remove("m3")
        _ = await model.item(id: "m3")
        XCTAssertFalse(ItemDetailView.isUnread("m3", in: model))
        library.breakHome()
        _ = await model.item(id: "m3")
        XCTAssertTrue(ItemDetailView.isUnread("m3", in: model))
    }

    // BUG-100: a card that is gone leaves the rows once its Detail found
    // nothing; a reload drops it from the lists.
    @MainActor
    func testAGoneItemLeavesTheRowsAfterItsDetail() async {
        let library = ShrinkingLibrary()
        let model = BrowseModel { library }
        await model.load()
        XCTAssertTrue(model.movies.contains { $0.id == "m3" })
        library.remove("m3")
        // Still listed until something reads again…
        XCTAssertTrue(model.movies.contains { $0.id == "m3" })
        // …the Detail of the gone card does.
        let found = await model.item(id: "m3")
        XCTAssertNil(found)
        XCTAssertFalse(model.movies.contains { $0.id == "m3" })
        XCTAssertFalse(model.home.recentMovies.contains { $0.id == "m3" })
    }

    // BUG-261: another profile whose lists cannot be read sees nothing of
    // the one before.
    @MainActor
    func testAnotherProfileLeavesNothingBehind() async {
        let library = ShrinkingLibrary()
        let model = BrowseModel { library }
        await model.load()
        XCTAssertFalse(model.movies.isEmpty)
        library.breakHome()
        model.clear()
        await model.load()
        guard case .failed = model.phase else { return XCTFail("\(model.phase)") }
        XCTAssertTrue(model.home.isEmpty)
        XCTAssertTrue(model.movies.isEmpty)
        XCTAssertTrue(model.shows.isEmpty)
    }

    // BUG-261: a load that began for the profile before (a scan ended) is
    // dropped when it ends after the switch.
    @MainActor
    func testAReadOfTheProfileBeforeIsDropped() async throws {
        let library = ShrinkingLibrary()
        let model = BrowseModel { library }
        library.holdHome(true)
        let old = Task { await model.load() }
        for _ in 0 ..< 500 where !library.homeAsked { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(library.homeAsked)
        model.clear()
        library.holdHome(false)
        await old.value
        XCTAssertTrue(model.home.isEmpty)
        XCTAssertTrue(model.movies.isEmpty)
        await model.load()
        XCTAssertFalse(model.movies.isEmpty)
    }

    // BUG-261: the profile is switched in the library the lists come from.
    @MainActor
    func testOverlappingLoadsKeepOneLibrary() async {
        let model = BrowseModel { ShrinkingLibrary() }
        let loads = (0 ..< 2).map { _ in
            Task { () -> ObjectIdentifier in
                await model.load()
                return ObjectIdentifier(model.library as AnyObject)
            }
        }
        let first = await loads[0].value
        let second = await loads[1].value
        XCTAssertEqual(first, second)
        XCTAssertEqual(model.phase, .ready)
    }

    @MainActor
    func testLoadReadsTheListsAgain() async {
        let library = ShrinkingLibrary()
        let model = BrowseModel { library }
        await model.load()
        let before = model.movies.count
        library.remove("m1")
        await model.load()
        XCTAssertEqual(model.movies.count, before - 1)
    }
}

/// The fixture library with items that can vanish (a rescan elsewhere).
private final class ShrinkingLibrary: LibraryBrowsing, @unchecked Sendable {
    private let base = FixtureLibrary()
    private let lock = NSLock()
    private var gone: Set<String> = []
    private var broken = false
    private var held = false
    private var asked = false

    /// Home cannot be read any more.
    func breakHome() { lock.withLock { broken = true } }
    /// Home answers only once it is let go.
    func holdHome(_ on: Bool) { lock.withLock { held = on } }
    var homeAsked: Bool { lock.withLock { asked } }

    func remove(_ id: String) { lock.withLock { _ = gone.insert(id) } }

    private func keep(_ items: [TVItem]) -> [TVItem] {
        lock.withLock { items.filter { !gone.contains($0.id) } }
    }

    func home(rowLimit: Int) throws -> HomeContent {
        struct Broken: Error {}
        lock.withLock { asked = true }
        while lock.withLock({ held }) { Thread.sleep(forTimeInterval: 0.01) }
        if lock.withLock({ broken }) { throw Broken() }
        var home = try base.home(rowLimit: rowLimit)
        home.continueWatching = keep(home.continueWatching)
        home.recentMovies = keep(home.recentMovies)
        home.recentShows = keep(home.recentShows)
        return home
    }

    func movies(watchedLast: Bool) throws -> [TVItem] { keep(try base.movies(watchedLast: watchedLast)) }
    func shows(watchedLast: Bool) throws -> [TVItem] { keep(try base.shows(watchedLast: watchedLast)) }
    func search(_: String, limit _: Int) throws -> SearchResults { SearchResults() }
    func familySettings() throws -> [String: String?] { try base.familySettings() }
    func recordSetting(_ key: String, _ text: String?) throws -> Bool { try base.recordSetting(key, text) }
    func episodes(showID: String) throws -> [TVItem] { keep(try base.episodes(showID: showID)) }

    func item(id: String) throws -> TVItem? {
        lock.withLock { gone.contains(id) } ? nil : try base.item(id: id)
    }

    func genres(id: String) throws -> [String] { try base.genres(id: id) }
    func facts(id: String) throws -> ItemFacts { try base.facts(id: id) }
    var profileService: ProfileService? { base.profileService }
}
