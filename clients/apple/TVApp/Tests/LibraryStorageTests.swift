// SPDX-License-Identifier: MPL-2.0
// TV-006: the library lives in Application Support, images in Caches, and
// after the system purges Caches the images come back without losing watch
// progress. BUG-090: all of it on the core's library (kinolune-core.db).
import Foundation
@testable import TVApp
import XCTest

/// Serves fake poster bytes and counts requests; URLs in `failing` throw.
private final class FakeImageSource: ImageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [String] = []
    let failing: Set<String>

    init(failing: Set<String> = []) { self.failing = failing }

    var requests: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    private func record(_ remoteURL: String) {
        lock.lock()
        defer { lock.unlock() }
        _requests.append(remoteURL)
    }

    func fetchImage(_ remoteURL: String) async throws -> Data {
        record(remoteURL)
        if failing.contains(remoteURL) { throw ImageSourceError.status(503) }
        return Data("poster:\(remoteURL)".utf8)
    }
}

final class LibraryStorageTests: XCTestCase {
    private var root: URL!
    private var layout: StorageLayout!
    private let rows = 20

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tv006-\(UUID().uuidString)", isDirectory: true)
        layout = StorageLayout(library: root.appendingPathComponent("Library", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A library with the second movie and the first episode started.
    private func startedLibrary(movies: Int = 3) throws -> CoreLibrary {
        try CoreLibrarySeed.create(at: layout.databaseURL, movies: movies)
        let library = try CoreLibrary(path: layout.databaseURL.path)
        let movie = try XCTUnwrap(library.movies().first { $0.title == "Sample Movie 2" })
        let show = try XCTUnwrap(library.shows().first)
        let episode = try XCTUnwrap(library.episodes(showID: show.id).first)
        try library.saveProgress(itemID: movie.id, positionMs: 1_200_000, durationMs: 6_000_000, watched: false)
        try library.saveProgress(itemID: episode.id, positionMs: 900_000, durationMs: 2_700_000, watched: false)
        return library
    }

    private func purgeCaches() throws {
        // What tvOS does when space is low: the whole Library/Caches goes.
        let caches = root.appendingPathComponent("Library/Caches", isDirectory: true)
        try FileManager.default.removeItem(at: caches)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.imagesDirectory.path))
    }

    // MARK: done when (BUG-090)

    func testContinueWatchingArtOfTheCoreLibraryComesBackAfterAPurge() async throws {
        // First launch: everything is cached.
        var library = try startedLibrary()
        let first = try LibraryStorage(layout: layout)
        XCTAssertEqual(first.cacheState, .missing, "first launch has no cache")
        _ = try await first.recoverIfNeeded(images: FakeImageSource(), library: library, rowLimit: rows)
        XCTAssertEqual(first.cacheState, .intact)
        let before = try library.home(rowLimit: rows)
        XCTAssertEqual(before.continueWatching.count, 2)

        try purgeCaches()

        // Next launch, from the files.
        library = try CoreLibrary(path: layout.databaseURL.path)
        let storage = try LibraryStorage(layout: layout)
        XCTAssertEqual(storage.cacheState, .missing)
        let source = FakeImageSource()
        let report = try await storage.recoverIfNeeded(images: source, library: library, rowLimit: rows)
        XCTAssertEqual(report, RecoveryReport(
            cacheWasMissing: true, continueWatching: 2, imagesRestored: 5, imagesFailed: 0, imagesDeferred: 0
        ))
        // The Continue Watching row first: the episode's still and poster
        // and the movie's poster; then the rest.
        XCTAssertEqual(Set(source.requests.prefix(3)), [
            CoreLibrarySeed.still("e1"), CoreLibrarySeed.poster("s900"), CoreLibrarySeed.poster("m2"),
        ])
        XCTAssertEqual(Array(source.requests.dropFirst(3)), [
            CoreLibrarySeed.poster("m3"), CoreLibrarySeed.poster("m1"),
        ])
        for card in before.continueWatching {
            let art = try XCTUnwrap(card.backdropURL ?? card.posterURL).absoluteString
            XCTAssertEqual(storage.images.data(for: art), Data("poster:\(art)".utf8))
        }
        // The progress is what it was.
        XCTAssertEqual(try library.home(rowLimit: rows), before)
        XCTAssertEqual(before.continueWatching.compactMap(\.progress).sorted(), [0.2, 1.0 / 3])

        // The launch after that finds an intact cache and fetches nothing.
        let again = try LibraryStorage(layout: layout)
        XCTAssertEqual(again.cacheState, .intact)
        let quiet = FakeImageSource()
        let none = try await again.recoverIfNeeded(images: quiet, library: library, rowLimit: rows)
        XCTAssertEqual(none, .nothingToDo)
        XCTAssertTrue(quiet.requests.isEmpty)
    }

    func testTheOldDatabaseIsDeletedAtLaunchAndNotCreatedAgain() throws {
        _ = try startedLibrary()
        let old = ["", "-wal", "-shm"].map { layout.legacyDatabaseURL.path + $0 }
        for path in old { XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data([1]))) }

        for _ in 0 ..< 2 {
            _ = try LibraryStorage(layout: layout)
            for path in old { XCTAssertFalse(FileManager.default.fileExists(atPath: path), path) }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: layout.databaseURL.path), "the core's library stays")
    }

    @MainActor
    func testStorageNumbersAreTheCoreLibraryAndTheCache() async throws {
        let library = try startedLibrary()
        let layout = try XCTUnwrap(layout)
        let model = LibraryModel(layout: { layout }, imageSource: FakeImageSource())
        await model.start(library: nil, phase: .loading)
        XCTAssertEqual(model.status, .opening)

        await model.start(library: library, phase: .ready)
        XCTAssertEqual(model.status, .ready)
        XCTAssertEqual(model.lastRecovery?.imagesRestored, 5)
        XCTAssertEqual(model.databaseBytes, layout.databaseSize)
        let file = try XCTUnwrap(layout.databaseURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertGreaterThanOrEqual(model.databaseBytes, Int64(file))
        XCTAssertGreaterThan(file, 0)
        XCTAssertEqual(model.cacheBytes, StorageLayout.size(of: layout.cacheDirectory))

        // An image cached later is counted when Settings open.
        let was = model.cacheBytes
        _ = try await model.storage?.images.image(for: "https://img.example/new.jpg", from: FakeImageSource())
        await model.refreshNumbers()
        XCTAssertGreaterThan(model.cacheBytes, was)
    }

    @MainActor
    func testALibraryThatCannotOpenIsUnavailable() async throws {
        let layout = try XCTUnwrap(layout)
        let model = LibraryModel(layout: { layout }, imageSource: FakeImageSource())
        await model.start(library: nil, phase: .failed("broken"))
        XCTAssertEqual(model.status, .unavailable("broken"))
        XCTAssertEqual(model.databaseBytes, 0)
    }

    // MARK: recovery

    func testFailedImagesAreFetchedWhenShown() async throws {
        let library = try startedLibrary()
        let storage = try LibraryStorage(layout: layout)
        let missing = CoreLibrarySeed.poster("m3")
        let report = try await storage.recoverIfNeeded(
            images: FakeImageSource(failing: [missing]), library: library, rowLimit: rows
        )
        XCTAssertEqual(report.imagesRestored, 4)
        XCTAssertEqual(report.imagesFailed, 1)
        XCTAssertEqual(storage.cacheState, .intact)

        let retry = FakeImageSource()
        let poster = try await storage.images.image(for: missing, from: retry)
        XCTAssertEqual(poster, Data("poster:\(missing)".utf8))
        // Cached now: no second request.
        _ = try await storage.images.image(for: missing, from: retry)
        XCTAssertEqual(retry.requests.count, 1)
    }

    func testWithoutANetworkTheNextLaunchTriesAgain() async throws {
        let library = try startedLibrary(movies: 2)
        let storage = try LibraryStorage(layout: layout)
        let all: Set = [
            CoreLibrarySeed.still("e1"), CoreLibrarySeed.poster("s900"),
            CoreLibrarySeed.poster("m1"), CoreLibrarySeed.poster("m2"),
        ]
        let report = try await storage.recoverIfNeeded(
            images: FakeImageSource(failing: all), library: library, rowLimit: rows
        )
        XCTAssertEqual(report.imagesFailed, 4)
        XCTAssertEqual(storage.cacheState, .missing)
        XCTAssertEqual(try LibraryStorage(layout: layout).cacheState, .missing)
    }

    func testClearImageCacheDropsOnlyCachesAndRestores() async throws {
        let library = try startedLibrary()
        let storage = try LibraryStorage(layout: layout)
        _ = try await storage.recoverIfNeeded(images: FakeImageSource(), library: library, rowLimit: rows)
        let before = try library.home(rowLimit: rows)
        XCTAssertGreaterThan(storage.images.size, 0)

        try storage.purgeCache()
        XCTAssertEqual(storage.cacheState, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.cacheDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: layout.databaseURL.path))

        let report = try await storage.recoverIfNeeded(
            images: FakeImageSource(), library: library, rowLimit: rows, force: true
        )
        XCTAssertEqual(report.imagesRestored, 5)
        XCTAssertEqual(try library.home(rowLimit: rows), before)
    }

    func testPrefetchIsLimitedAndTheRestIsDeferred() async throws {
        let library = try startedLibrary(movies: LibraryStorage.prefetchLimit + 3)
        let storage = try LibraryStorage(layout: layout)
        let report = try await storage.recoverIfNeeded(images: FakeImageSource(), library: library, rowLimit: rows)
        XCTAssertEqual(report.imagesRestored, LibraryStorage.prefetchLimit)
        // 123 movie posters, the show's and the still, less the 120 fetched.
        XCTAssertEqual(report.imagesDeferred, 5)
    }

    // MARK: images on screen

    func testACardShowsTheCachedImageWithoutTheNetwork() async throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 6)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 6))
        }
        let url = try XCTUnwrap(URL(string: CoreLibrarySeed.poster("m1")))
        let cache = ImageCache(directory: layout.imagesDirectory)
        try cache.store(png, for: url.absoluteString)
        let network = FakeImageSource()
        let loader = CachedImageLoader(cache: cache, source: network)
        XCTAssertNil(loader.ready(url))
        let image = await loader.image(url)
        XCTAssertNotNil(image)
        XCTAssertNotNil(loader.ready(url))
        XCTAssertTrue(network.requests.isEmpty)
        loader.forget()
        XCTAssertNil(loader.ready(url))
    }

    // MARK: layout

    func testDatabaseIsInApplicationSupportAndImagesInCaches() throws {
        let app = try StorageLayout.appContainer()
        XCTAssertTrue(app.databaseURL.path.hasSuffix("Library/Application Support/Kinolune/kinolune-core.db"),
                      app.databaseURL.path)
        XCTAssertTrue(app.imagesDirectory.path.hasSuffix("Library/Caches/Kinolune/images"),
                      app.imagesDirectory.path)
        XCTAssertTrue(app.cacheMarkerURL.path.contains("/Library/Caches/"))
        XCTAssertEqual(app.dataDirectory.deletingLastPathComponent().deletingLastPathComponent(),
                       app.cacheDirectory.deletingLastPathComponent().deletingLastPathComponent())
    }

    func testImageKeysAreStableAndDistinct() {
        let a = ImageCache.key(for: "https://img.example/a.jpg")
        XCTAssertEqual(a, ImageCache.key(for: "https://img.example/a.jpg"))
        XCTAssertNotEqual(a, ImageCache.key(for: "https://img.example/b.jpg"))
        XCTAssertFalse(a.contains("/"))
    }
}
