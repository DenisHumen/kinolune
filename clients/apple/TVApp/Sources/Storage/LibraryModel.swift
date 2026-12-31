// SPDX-License-Identifier: MPL-2.0
// TV-006: the storage as seen by the UI. Restores the image cache after a
// purge and shows the numbers in Settings → Storage.
// BUG-090: on the core's library, the one BrowseModel opened.
import Foundation
import SwiftUI

@MainActor
final class LibraryModel: ObservableObject {
    enum Status: Equatable {
        case opening
        case restoring
        case ready
        case unavailable(String)
    }

    @Published private(set) var status: Status = .opening
    /// The core's library file with its write-ahead log.
    @Published private(set) var databaseBytes: Int64 = 0
    @Published private(set) var cacheBytes: Int64 = 0
    @Published private(set) var lastRecovery: RecoveryReport?

    private(set) var storage: LibraryStorage?
    private var library: LibraryBrowsing?
    private let layout: () throws -> StorageLayout
    private let imageSource: ImageSource

    init(
        layout: @escaping () throws -> StorageLayout = { try StorageLayout.appContainer() },
        imageSource: ImageSource = URLSessionImageSource()
    ) {
        self.layout = layout
        self.imageSource = imageSource
    }

    /// Opens the storage once and, when the library is open, restores the
    /// cache if the system purged it. Called again when `phase` changes.
    func start(library: LibraryBrowsing?, phase: BrowseModel.Phase) async {
        if storage == nil {
            do {
                storage = try LibraryStorage(layout: layout())
            } catch {
                status = .unavailable(BrowseModel.describe(error))
                return
            }
        }
        switch phase {
        case .loading:
            return
        case let .failed(message):
            status = .unavailable(message)
            await refreshNumbers()
        case .ready:
            self.library = library
            await recover(force: false)
        }
    }

    /// Settings → Clear Image Cache: drop the cache and fetch it again.
    func clearImageCache() async {
        guard let storage else { return }
        do {
            try storage.purgeCache()
            CachedImageLoader.shared.forget()
        } catch {
            status = .unavailable(BrowseModel.describe(error))
            return
        }
        await recover(force: true)
    }

    private func recover(force: Bool) async {
        guard let storage, let library else { return }
        status = .restoring
        do {
            let report = try await storage.recoverIfNeeded(
                images: imageSource, library: library, rowLimit: BrowseModel.rowLimit, force: force
            )
            if report.cacheWasMissing { lastRecovery = report }
            status = .ready
        } catch {
            status = .unavailable(BrowseModel.describe(error))
        }
        await refreshNumbers()
    }

    /// Reads the sizes on disk again (off the main actor).
    func refreshNumbers() async {
        guard let layout = storage?.layout else { return }
        let sizes = await Task.detached {
            (layout.databaseSize, StorageLayout.size(of: layout.cacheDirectory))
        }.value
        (databaseBytes, cacheBytes) = sizes
    }
}
