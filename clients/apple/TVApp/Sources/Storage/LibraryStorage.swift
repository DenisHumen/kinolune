// SPDX-License-Identifier: MPL-2.0
// TV-006: the storage of the tvOS app and its recovery after the system
// purged Library/Caches (ADR-0223).
// BUG-090: it works on the core's library (`kinolune-core.db`), the one the
// screens show, not on a database of its own.
//
// What survives a purge: the core's library in Application Support (items
// and watch progress); recovery only reads it. What is rebuilt: the image
// files in Caches. Recovery runs at launch when the cache marker is gone:
// the art of the rows the user sees first (Continue Watching, then Recently
// Added, then the grids). The rest is fetched when it is shown
// (``CachedImage``), into the same cache.
import Foundation

/// Result of one recovery run.
struct RecoveryReport: Equatable, Sendable {
    /// The cache marker was missing (first launch or purged Caches).
    var cacheWasMissing: Bool
    /// Cards of the Continue Watching row, whose art is fetched first.
    var continueWatching: Int
    var imagesRestored: Int
    var imagesFailed: Int
    /// Images left to fetch on demand (beyond ``LibraryStorage/prefetchLimit``).
    var imagesDeferred: Int

    static let nothingToDo = RecoveryReport(
        cacheWasMissing: false, continueWatching: 0, imagesRestored: 0, imagesFailed: 0, imagesDeferred: 0
    )
}

/// The directories of the app and its image cache, opened at launch.
final class LibraryStorage: @unchecked Sendable {
    /// Images fetched eagerly after a purge; the rest load when shown.
    static let prefetchLimit = 120

    let layout: StorageLayout
    let images: ImageCache

    private let lock = NSLock()
    private var state: CacheState

    /// Cache state found when the storage was opened, or left by the last
    /// recovery.
    private(set) var cacheState: CacheState {
        get { lock.withLock { state } }
        set { lock.withLock { state = newValue } }
    }

    init(layout: StorageLayout) throws {
        self.layout = layout
        state = try layout.prepare()
        images = ImageCache(directory: layout.imagesDirectory)
        layout.removeLegacyDatabase()
    }

    /// Fetches the images of the first rows again when the cache was purged;
    /// does nothing when it is intact unless `force` is set. Reads `library`
    /// (as the active profile sees it) and never writes it.
    func recoverIfNeeded(
        images source: ImageSource,
        library: LibraryBrowsing,
        rowLimit: Int,
        force: Bool = false
    ) async throws -> RecoveryReport {
        guard cacheState == .missing || force else { return .nothingToDo }
        // The directories may have gone after `prepare` (a purge while running).
        _ = try layout.prepare()

        let home = try library.home(rowLimit: rowLimit)
        let queue = try Self.prefetchOrder(home: home, movies: library.movies(), shows: library.shows())
            .filter { !images.contains($0) }
        let now = queue.prefix(Self.prefetchLimit)

        var restored = 0
        var failed = 0
        for remote in now {
            do {
                _ = try await images.image(for: remote, from: source)
                restored += 1
            } catch {
                failed += 1
            }
        }

        // Nothing came (no network yet): the next launch tries again.
        if restored > 0 || failed == 0 {
            try layout.markCacheReady()
            cacheState = .intact
        }
        return RecoveryReport(
            cacheWasMissing: true, continueWatching: home.continueWatching.count,
            imagesRestored: restored, imagesFailed: failed, imagesDeferred: queue.count - now.count
        )
    }

    /// Deletes the whole cache directory (Settings → Clear Image Cache; the
    /// same thing the system does when it purges Caches). The next
    /// ``recoverIfNeeded(images:library:rowLimit:force:)`` restores it.
    func purgeCache() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: layout.cacheDirectory.path) {
            try fm.removeItem(at: layout.cacheDirectory)
        }
        cacheState = .missing
    }

    /// Image URLs in the order to fetch after a purge: what the cards of
    /// Home show (Continue Watching cards are wide: the still or backdrop,
    /// and the poster for Detail), then the posters of the grids. No
    /// duplicates.
    static func prefetchOrder(home: HomeContent, movies: [TVItem], shows: [TVItem]) -> [String] {
        var seen = Set<URL>()
        let wide = home.continueWatching.flatMap { [$0.backdropURL ?? $0.posterURL, $0.posterURL] }
        let posters = (home.recentMovies + home.recentShows + movies + shows).map(\.posterURL)
        return (wide + posters).compactMap { $0 }.filter { seen.insert($0).inserted }.map(\.absoluteString)
    }
}
