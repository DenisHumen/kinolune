// SPDX-License-Identifier: MPL-2.0
// TV-006: the library storage of the tvOS app and its recovery after the
// system purged Library/Caches (ADR-NNNN).
//
// What survives a purge: the database in Application Support (items and
// watch progress). What is rebuilt: the image files in Caches. Recovery
// runs at launch when the cache marker is gone: an optional fast refresh of
// the item list (a rescan of the sources, or later a snapshot from the
// server or another device through the same ``LibraryRefresher`` seam),
// then the posters of the items the user is most likely to look at first.
// The rest is fetched on demand by ``LibraryStorage/image(for:from:)``.
import Foundation

/// Refreshes the item list after a purge: a quick rescan of the sources, or
/// a snapshot from the server or another device (SYNC). It only upserts
/// items, it never writes progress.
protocol LibraryRefresher: Sendable {
    /// Returns the current items; they are upserted into the database.
    func refreshedItems(current: [LibraryItem]) async throws -> [LibraryItem]
}

/// Result of one recovery run.
struct RecoveryReport: Equatable, Sendable {
    /// The cache marker was missing (first launch or purged Caches).
    var cacheWasMissing: Bool
    /// Items in the database after recovery.
    var items: Int
    /// Progress rows in the database (never changed by recovery).
    var progressRows: Int
    /// Items whose list entry the refresher returned (0 without one).
    var refreshedItems: Int
    var imagesRestored: Int
    var imagesFailed: Int
    /// Posters left to fetch on demand (beyond ``LibraryStorage/prefetchLimit``).
    var imagesDeferred: Int

    static let nothingToDo = RecoveryReport(
        cacheWasMissing: false, items: 0, progressRows: 0, refreshedItems: 0,
        imagesRestored: 0, imagesFailed: 0, imagesDeferred: 0
    )
}

/// The library database plus the image cache, opened at launch.
final class LibraryStorage: @unchecked Sendable {
    /// Posters fetched eagerly after a purge; the rest load when shown.
    static let prefetchLimit = 120

    let layout: StorageLayout
    let database: LibraryDatabase
    let images: ImageCache
    /// Cache state found when the storage was opened.
    private(set) var cacheState: CacheState

    init(layout: StorageLayout) throws {
        self.layout = layout
        cacheState = try layout.prepare()
        database = try LibraryDatabase(url: layout.databaseURL)
        images = ImageCache(directory: layout.imagesDirectory)
    }

    func close() { database.close() }

    /// Rebuilds the cache when it was purged; does nothing when it is intact
    /// unless `force` is set.
    func recoverIfNeeded(
        images source: ImageSource,
        refresher: LibraryRefresher? = nil,
        force: Bool = false
    ) async throws -> RecoveryReport {
        guard cacheState == .missing || force else { return .nothingToDo }
        // The directories may have gone after `prepare` (a purge while running).
        _ = try layout.prepare()

        var refreshed = 0
        if let refresher {
            let current = try database.items()
            // A failed rescan is not fatal: the database still has the last list.
            if let fresh = try? await refresher.refreshedItems(current: current) {
                try database.upsert(fresh)
                refreshed = fresh.count
            }
        }

        let items = try database.items()
        let progress = try database.allProgress()
        let queue = Self.prefetchOrder(items: items, progress: progress)
            .filter { !self.images.contains($0) }
        let now = Array(queue.prefix(Self.prefetchLimit))

        var restored = 0
        var failed = 0
        for remote in now {
            do {
                try images.store(try await source.fetchImage(remote), for: remote)
                restored += 1
            } catch {
                failed += 1
            }
        }

        try layout.markCacheReady()
        cacheState = .intact
        return RecoveryReport(
            cacheWasMissing: true, items: items.count, progressRows: progress.count,
            refreshedItems: refreshed, imagesRestored: restored, imagesFailed: failed,
            imagesDeferred: queue.count - now.count
        )
    }

    /// Poster bytes of `item`: from the cache, otherwise fetched and cached.
    func image(for item: LibraryItem, from source: ImageSource) async throws -> Data? {
        guard let remote = item.posterURL else { return nil }
        if let cached = images.data(for: remote) { return cached }
        let data = try await source.fetchImage(remote)
        try images.store(data, for: remote)
        return data
    }

    /// Deletes the whole cache directory (Settings → Clear Image Cache; the
    /// same thing the system does when it purges Caches). The next
    /// ``recoverIfNeeded(images:refresher:force:)`` restores it.
    func purgeCache() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: layout.cacheDirectory.path) {
            try fm.removeItem(at: layout.cacheDirectory)
        }
        cacheState = .missing
    }

    /// Poster URLs in the order to fetch after a purge: items with progress
    /// (the Continue Watching row) by last update, then the rest by date
    /// added (Recently Added). No duplicates.
    static func prefetchOrder(items: [LibraryItem], progress: [PlaybackProgress]) -> [String] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var out: [String] = []
        func add(_ item: LibraryItem?) {
            guard let remote = item?.posterURL, seen.insert(remote).inserted else { return }
            out.append(remote)
        }
        for row in progress where !row.watched { add(byID[row.itemID]) }
        for item in items { add(item) }
        return out
    }
}
