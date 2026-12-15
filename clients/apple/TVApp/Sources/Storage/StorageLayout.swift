// SPDX-License-Identifier: MPL-2.0
// TV-006: where the tvOS app keeps its data (ADR-0223, research 04 §1.4 p.5).
//
// BUG-090: the library is the core's database; the app's own
// tv-library.sqlite3 of TV-006 is gone and removed at launch.
//
// tvOS has no Documents directory and may purge Library/Caches when the
// device runs low on space. So everything that must survive (the core's
// library with watch progress) lives in Library/Application Support, and
// only what can be rebuilt (poster and backdrop images) lives in
// Library/Caches. The directory names match the core's defaults
// (`PlatformDirs::apple_container` in pa-runtime): `<container>/Library/
// Application Support/Kinolune` and `<container>/Library/Caches/Kinolune`.
import Foundation

/// State of the cache directory found at launch.
enum CacheState: Equatable {
    /// The cache marker is in place: images cached earlier are still there.
    case intact
    /// No marker: first launch, or the system purged Caches. The library
    /// has to rebuild what lived there (``LibraryStorage/recoverIfNeeded(images:library:rowLimit:force:)``).
    case missing
}

/// Directories and files of the tvOS app's storage.
struct StorageLayout: Equatable {
    /// Name of the app directory inside Application Support and Caches
    /// (the same as the core's `app_dir_name`).
    static let appDirectoryName = "Kinolune"
    /// The app's own database of TV-006. Nothing wrote to it once the
    /// screens read the core's library (TV-007): removed at launch.
    static let legacyDatabaseFileName = "tv-library.sqlite3"
    /// Marker written after the cache is complete; its absence means Caches
    /// was purged.
    static let cacheMarkerFileName = "cache-ready"

    /// `Library/Application Support/Kinolune`: persistent data.
    let dataDirectory: URL
    /// `Library/Caches/Kinolune`: disposable data.
    let cacheDirectory: URL

    /// The core's library (items, watch progress, profiles). Persistent.
    var databaseURL: URL { dataDirectory.appendingPathComponent(CoreLibrary.databaseFileName) }
    var legacyDatabaseURL: URL { dataDirectory.appendingPathComponent(Self.legacyDatabaseFileName) }
    var imagesDirectory: URL { cacheDirectory.appendingPathComponent("images", isDirectory: true) }
    var cacheMarkerURL: URL { cacheDirectory.appendingPathComponent(Self.cacheMarkerFileName) }

    /// Layout inside a container whose `Library` directory is `library`.
    init(library: URL) {
        dataDirectory = library
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(Self.appDirectoryName, isDirectory: true)
        cacheDirectory = library
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent(Self.appDirectoryName, isDirectory: true)
    }

    /// Layout of the running app: the system's Application Support and
    /// Caches directories of the app container.
    static func appContainer(fileManager: FileManager = .default) throws -> StorageLayout {
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        // Both live in `<container>/Library`.
        return StorageLayout(library: support.deletingLastPathComponent())
    }

    /// Creates the directories and reports whether the cache survived.
    func prepare(fileManager: FileManager = .default) throws -> CacheState {
        try fileManager.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let state: CacheState = fileManager.fileExists(atPath: cacheMarkerURL.path) ? .intact : .missing
        try fileManager.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        return state
    }

    /// Deletes the app's own database of TV-006 with its SQLite side files.
    func removeLegacyDatabase(fileManager: FileManager = .default) {
        for file in Self.databaseFiles(legacyDatabaseURL) where fileManager.fileExists(atPath: file.path) {
            try? fileManager.removeItem(at: file)
        }
    }

    /// Bytes of the core's library, with its write-ahead log.
    var databaseSize: Int64 {
        Self.databaseFiles(databaseURL).reduce(0) { total, file in
            total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }

    /// A SQLite database and the files SQLite keeps next to it.
    private static func databaseFiles(_ database: URL) -> [URL] {
        ["", "-wal", "-shm", "-journal"].map { suffix in
            database.deletingLastPathComponent().appendingPathComponent(database.lastPathComponent + suffix)
        }
    }

    /// Records that the cache is complete again (after ``LibraryStorage/recoverIfNeeded(images:library:rowLimit:force:)``).
    func markCacheReady(at date: Date = Date()) throws {
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let stamp = String(Int(date.timeIntervalSince1970))
        try Data(stamp.utf8).write(to: cacheMarkerURL, options: .atomic)
    }

    /// Size in bytes of the files under `directory` (0 if it does not exist).
    static func size(of directory: URL, fileManager: FileManager = .default) -> Int64 {
        guard let walker = fileManager.enumerator(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }
}
