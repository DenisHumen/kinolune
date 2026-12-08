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

    func testHeroPrefersAnItemWithABackdrop() {
        let plain = TVItem(id: "m1", kind: .movie, title: "A")
        var art = TVItem(id: "m2", kind: .movie, title: "B")
        art.backdropURL = URL(string: "https://example.com/b.jpg")
        XCTAssertEqual(HomeContent(continueWatching: [plain], recentMovies: [art]).hero?.id, "m2")
        XCTAssertEqual(HomeContent(recentShows: [plain]).hero?.id, "m1")
        XCTAssertNil(HomeContent().hero)
        XCTAssertTrue(HomeContent().isEmpty)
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

    // The core's library database over PACore: a new file is an empty
    // library, ids that do not exist are nil, a bad id is an error.
    func testCoreLibraryOpensAnEmptyDatabase() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tv-browse-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent(CoreLibrary.databaseFileName).path
        let library = try CoreLibrary(path: path)
        XCTAssertTrue(try library.home(rowLimit: 20).isEmpty)
        XCTAssertEqual(try library.movies(), [])
        XCTAssertEqual(try library.shows(), [])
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
}
