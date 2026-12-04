// SPDX-License-Identifier: MPL-2.0
// TV-006: the library database lives in Application Support, images in
// Caches, and after the system purges Caches the library comes back
// without losing watch progress.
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

/// A rescan that renames one item and finds a new one.
private struct FakeRescan: LibraryRefresher {
    let result: [LibraryItem]
    func refreshedItems(current _: [LibraryItem]) async throws -> [LibraryItem] { result }
}

private struct FailingRescan: LibraryRefresher {
    struct Offline: Error {}
    func refreshedItems(current _: [LibraryItem]) async throws -> [LibraryItem] { throw Offline() }
}

final class LibraryStorageTests: XCTestCase {
    private var root: URL!
    private var layout: StorageLayout!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tv006-\(UUID().uuidString)", isDirectory: true)
        layout = StorageLayout(library: root.appendingPathComponent("Library", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private static let items: [LibraryItem] = [
        LibraryItem(id: "m1", kind: .movie, title: "Сталкер", year: 1979,
                    posterURL: "https://img.example/m1.jpg", sourceID: "smb-1", addedAt: t0),
        LibraryItem(id: "m2", kind: .movie, title: "Solaris", year: 1972,
                    posterURL: "https://img.example/m2.jpg", sourceID: "smb-1", addedAt: t0.addingTimeInterval(60)),
        LibraryItem(id: "s1", kind: .show, title: "Show", year: nil,
                    posterURL: "https://img.example/s1.jpg", sourceID: "srv-1", addedAt: t0.addingTimeInterval(120)),
        LibraryItem(id: "e1", kind: .episode, title: "Pilot", year: nil,
                    posterURL: nil, sourceID: "srv-1", addedAt: t0.addingTimeInterval(180)),
    ]

    private static let progress: [PlaybackProgress] = [
        PlaybackProgress(itemID: "m1", position: 1234.5, duration: 9000, watched: false,
                         updatedAt: t0.addingTimeInterval(500)),
        PlaybackProgress(itemID: "e1", position: 2700, duration: 2700, watched: true,
                         updatedAt: t0.addingTimeInterval(400)),
    ]

    /// First launch: library with progress and cached posters.
    private func populate() async throws {
        let storage = try LibraryStorage(layout: layout)
        defer { storage.close() }
        XCTAssertEqual(storage.cacheState, .missing, "first launch has no cache")
        try storage.database.upsert(Self.items)
        for row in Self.progress { try storage.database.setProgress(row) }
        let report = try await storage.recoverIfNeeded(images: FakeImageSource())
        XCTAssertEqual(report.imagesRestored, 3)
        XCTAssertEqual(storage.cacheState, .intact)
    }

    private func purgeCaches() throws {
        // What tvOS does when space is low: the whole Library/Caches goes.
        let caches = root.appendingPathComponent("Library/Caches", isDirectory: true)
        try FileManager.default.removeItem(at: caches)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.imagesDirectory.path))
    }

    // MARK: done when (TV-006)

    func testLibraryIsRestoredAfterCachesPurgeWithoutLosingProgress() async throws {
        try await populate()
        try purgeCaches()

        // Next launch.
        let storage = try LibraryStorage(layout: layout)
        defer { storage.close() }
        XCTAssertEqual(storage.cacheState, .missing)
        XCTAssertEqual(try storage.database.items(), Self.items.sorted { $0.addedAt > $1.addedAt })
        XCTAssertEqual(try storage.database.allProgress(), Self.progress)

        let source = FakeImageSource()
        let report = try await storage.recoverIfNeeded(images: source)
        XCTAssertEqual(report, RecoveryReport(
            cacheWasMissing: true, items: 4, progressRows: 2, refreshedItems: 0,
            imagesRestored: 3, imagesFailed: 0, imagesDeferred: 0
        ))
        // Continue Watching (m1, in progress) first, then Recently Added.
        XCTAssertEqual(source.requests, [
            "https://img.example/m1.jpg", "https://img.example/s1.jpg", "https://img.example/m2.jpg",
        ])
        for item in Self.items {
            guard let remote = item.posterURL else { continue }
            XCTAssertEqual(storage.images.data(for: remote), Data("poster:\(remote)".utf8))
        }
        XCTAssertEqual(try storage.database.progress(for: "m1")?.position, 1234.5)
        XCTAssertEqual(try storage.database.progress(for: "e1")?.watched, true)
        XCTAssertEqual(storage.cacheState, .intact)

        // The launch after that finds an intact cache and fetches nothing.
        storage.close()
        let again = try LibraryStorage(layout: layout)
        defer { again.close() }
        XCTAssertEqual(again.cacheState, .intact)
        let quiet = FakeImageSource()
        let none = try await again.recoverIfNeeded(images: quiet)
        XCTAssertEqual(none, .nothingToDo)
        XCTAssertTrue(quiet.requests.isEmpty)
    }

    func testRescanAfterPurgeRefreshesItemsAndKeepsProgress() async throws {
        try await populate()
        try purgeCaches()

        var renamed = Self.items
        renamed[0].title = "Stalker"
        renamed[0].addedAt = Self.t0.addingTimeInterval(9999) // a rescan must not reorder by this
        let new = LibraryItem(id: "m3", kind: .movie, title: "Mirror", year: 1975,
                              posterURL: "https://img.example/m3.jpg", sourceID: "smb-1",
                              addedAt: Self.t0.addingTimeInterval(240))

        let storage = try LibraryStorage(layout: layout)
        defer { storage.close() }
        let report = try await storage.recoverIfNeeded(
            images: FakeImageSource(), refresher: FakeRescan(result: renamed + [new])
        )
        XCTAssertEqual(report.refreshedItems, 5)
        XCTAssertEqual(report.items, 5)
        XCTAssertEqual(report.imagesRestored, 4)
        XCTAssertEqual(try storage.database.items().first { $0.id == "m1" }?.title, "Stalker")
        XCTAssertEqual(try storage.database.allProgress(), Self.progress)
    }

    func testFailedRescanAndFailedImagesDoNotBreakRecovery() async throws {
        try await populate()
        try purgeCaches()

        let storage = try LibraryStorage(layout: layout)
        defer { storage.close() }
        let source = FakeImageSource(failing: ["https://img.example/s1.jpg"])
        let report = try await storage.recoverIfNeeded(images: source, refresher: FailingRescan())
        XCTAssertEqual(report.items, 4)
        XCTAssertEqual(report.refreshedItems, 0)
        XCTAssertEqual(report.imagesRestored, 2)
        XCTAssertEqual(report.imagesFailed, 1)
        XCTAssertEqual(try storage.database.allProgress(), Self.progress)

        // The missing poster is fetched when it is shown.
        let show = try XCTUnwrap(Self.items.first { $0.id == "s1" })
        let retry = FakeImageSource()
        let poster = try await storage.image(for: show, from: retry)
        XCTAssertEqual(poster, Data("poster:https://img.example/s1.jpg".utf8))
        XCTAssertTrue(storage.images.contains("https://img.example/s1.jpg"))
        // Cached now: no second request.
        _ = try await storage.image(for: show, from: retry)
        XCTAssertEqual(retry.requests.count, 1)
    }

    func testClearImageCacheDropsOnlyCachesAndRestores() async throws {
        try await populate()
        let storage = try LibraryStorage(layout: layout)
        defer { storage.close() }
        XCTAssertGreaterThan(storage.images.size, 0)

        try storage.purgeCache()
        XCTAssertEqual(storage.cacheState, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.cacheDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: layout.databaseURL.path))

        let report = try await storage.recoverIfNeeded(images: FakeImageSource(), force: true)
        XCTAssertEqual(report.imagesRestored, 3)
        XCTAssertEqual(try storage.database.allProgress(), Self.progress)
    }

    func testPrefetchIsLimitedAndTheRestIsDeferred() async throws {
        let storage = try LibraryStorage(layout: layout)
        defer { storage.close() }
        let many = (0 ..< LibraryStorage.prefetchLimit + 5).map { n in
            LibraryItem(id: "i\(n)", kind: .movie, title: "T\(n)", year: nil,
                        posterURL: "https://img.example/\(n).jpg", sourceID: "s",
                        addedAt: Self.t0.addingTimeInterval(Double(n)))
        }
        try storage.database.upsert(many)
        let report = try await storage.recoverIfNeeded(images: FakeImageSource())
        XCTAssertEqual(report.imagesRestored, LibraryStorage.prefetchLimit)
        XCTAssertEqual(report.imagesDeferred, 5)
    }

    // MARK: layout

    func testDatabaseIsInApplicationSupportAndImagesInCaches() throws {
        let app = try StorageLayout.appContainer()
        XCTAssertTrue(app.databaseURL.path.hasSuffix("Library/Application Support/Kinolune/tv-library.sqlite3"),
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

    func testProgressUpdatesOverwriteTheRow() throws {
        let storage = try LibraryStorage(layout: layout)
        defer { storage.close() }
        var row = Self.progress[0]
        try storage.database.setProgress(row)
        row.position = 2000
        row.updatedAt = Self.t0.addingTimeInterval(900)
        try storage.database.setProgress(row)
        XCTAssertEqual(try storage.database.allProgress(), [row])
        XCTAssertNil(try storage.database.progress(for: "unknown"))
    }
}
