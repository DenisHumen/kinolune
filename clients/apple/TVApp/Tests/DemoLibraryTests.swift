// SPDX-License-Identifier: MPL-2.0
// PKG-013: the demo library: only clips that are in the build, played as any
// other film, beside the user's library and never instead of it.
import PACore
import XCTest
@testable import TVApp

final class DemoLibraryTests: XCTestCase {
    private func demo() throws -> DemoLibrary {
        try XCTUnwrap(DemoLibrary(clips: [DemoLibrary.Clip(
            id: "demo-a", title: "Sample Clip", year: 2020, seconds: 50, overview: "About.",
            attribution: "(c) Someone, CC BY 4.0", genres: ["Short"], uri: "file:///clips/a.mp4"
        )]))
    }

    func testOnlyClipsThatAreThere() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = """
        {"clips": [{"id": "demo-a", "file": "a.mp4", "title": "A", "year": 2020, "seconds": 50, "overview": "x",
        "attribution": "y", "genres": [], "poster": "p.jpg", "backdrop": "b.jpg"}]}
        """
        try Data(list.utf8).write(to: folder.appendingPathComponent("clips.json"))
        XCTAssertNil(DemoLibrary(folder: folder, pictures: folder))
        try Data([1]).write(to: folder.appendingPathComponent("a.mp4"))
        let library = try XCTUnwrap(DemoLibrary(folder: folder, pictures: folder))
        let item = try XCTUnwrap(library.movies(watchedLast: false).first)
        XCTAssertNil(item.posterURL)
        let target = try library.playTarget(itemID: item.id)
        XCTAssertEqual(target.media.videoCodec, "h264")
        // Whatever the settings say, an engine is there for it.
        XCTAssertEqual(PlayerBackends.choose(for: target).engines.last, .mpv)
        XCTAssertTrue(target.uris[0].hasSuffix("/a.mp4"))
    }

    /// The list of the app is in the bundle and can be read.
    func testTheListIsInTheApp() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "clips", withExtension: "json", subdirectory: "demo-clips"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for clip in try XCTUnwrap(json["clips"] as? [[String: Any]]) {
            for key in ["poster", "backdrop"] {
                let name = try XCTUnwrap(clip[key] as? String)
                XCTAssertNotNil(Bundle.main.url(forResource: name, withExtension: nil), name)
            }
        }
    }

    func testAttributionAndProgress() throws {
        let library = try demo()
        XCTAssertTrue(try XCTUnwrap(library.item(id: "demo-a")?.overview).contains("CC BY 4.0"))
        try library.saveProgress(itemID: "demo-a", positionMs: 25000, durationMs: 50000, watched: false)
        XCTAssertEqual(try library.item(id: "demo-a")?.progress, 0.5)
        XCTAssertEqual(try library.playTarget(itemID: "demo-a").startPositionMs, 25000)
        try library.saveProgress(itemID: "demo-a", positionMs: 50000, durationMs: 50000, watched: true)
        XCTAssertEqual(try library.playTarget(itemID: "demo-a").startPositionMs, 0)
        XCTAssertThrowsError(try library.playTarget(itemID: "none"))
    }

    @MainActor
    func testIntoTheDemoAndBack() async throws {
        let browse = BrowseModel(demo: try demo()) { FixtureLibrary(empty: true) }
        XCTAssertNil(browse.playback)
        await browse.load()
        XCTAssertTrue(browse.demoOffered)
        await browse.startDemo()
        XCTAssertFalse(browse.demoOffered)
        XCTAssertEqual(browse.home.recentMovies.map(\.id), ["demo-a"])
        XCTAssertTrue(browse.playback is DemoLibrary)
        // Setup, notices and the Top Shelf go on with the user's library.
        XCTAssertTrue(browse.library is FixtureLibrary)
        XCTAssertFalse(browse.ownPlayback is DemoLibrary)
        await browse.leaveDemo()
        XCTAssertTrue(browse.home.isEmpty)
        XCTAssertTrue(browse.demoOffered)
    }

    /// A source filled the library: the demo is over.
    @MainActor
    func testTheDemoEndsWithTheFirstFilms() async throws {
        final class Growing: @unchecked Sendable { var full = false }
        let state = Growing()
        let browse = BrowseModel(demo: try demo()) { GrowingLibrary { state.full } }
        await browse.load()
        await browse.startDemo()
        XCTAssertNotNil(browse.demo)
        state.full = true
        await browse.load()
        XCTAssertNil(browse.demo)
        XCTAssertFalse(browse.home.recentMovies.contains { $0.id == "demo-a" })
    }

    @MainActor
    func testNoClipsNoDemo() async {
        let browse = BrowseModel(demo: nil) { FixtureLibrary(empty: true) }
        await browse.load()
        XCTAssertFalse(browse.demoOffered)
        await browse.startDemo()
        XCTAssertNil(browse.demo)
    }

    func testOnlyPicturesOfTheAppAreReadFromFiles() async throws {
        let own = try XCTUnwrap(Bundle.main.url(forResource: "clips", withExtension: "json", subdirectory: "demo-clips"))
        let data = try await LibraryImageSource.shared.fetchImage(own.absoluteString)
        XCTAssertFalse(data.isEmpty)
        do {
            _ = try await LibraryImageSource.shared.fetchImage("file:///etc/hosts")
            XCTFail("a file outside the app was read")
        } catch {}
    }
}

/// Empty until `full` says otherwise.
private struct GrowingLibrary: LibraryBrowsing {
    let full: @Sendable () -> Bool

    private var base: FixtureLibrary { FixtureLibrary(empty: !full()) }

    func home(rowLimit: Int) throws -> HomeContent { try base.home(rowLimit: rowLimit) }
    func movies(watchedLast: Bool) throws -> [TVItem] { try base.movies(watchedLast: watchedLast) }
    func shows(watchedLast: Bool) throws -> [TVItem] { try base.shows(watchedLast: watchedLast) }
    func episodes(showID: String) throws -> [TVItem] { try base.episodes(showID: showID) }
    func item(id: String) throws -> TVItem? { try base.item(id: id) }
    func genres(id: String) throws -> [String] { try base.genres(id: id) }
    func facts(id: String) throws -> ItemFacts { try base.facts(id: id) }
    func search(_ text: String, limit: Int) throws -> SearchResults { try base.search(text, limit: limit) }
    func familySettings() throws -> [String: String?] { [:] }
    func recordSetting(_: String, _: String?) throws -> Bool { false }
    var profileService: ProfileService? { base.profileService }
}
