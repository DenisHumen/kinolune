// SPDX-License-Identifier: MPL-2.0
// TV-006: the library storage as seen by the UI. Opens the storage at
// launch, restores the cache after a purge, and shows the numbers in
// Settings → Storage.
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
    @Published private(set) var itemCount = 0
    @Published private(set) var databaseBytes: Int64 = 0
    @Published private(set) var cacheBytes: Int64 = 0
    @Published private(set) var lastRecovery: RecoveryReport?

    private(set) var storage: LibraryStorage?
    private let layout: () throws -> StorageLayout
    private let imageSource: ImageSource

    init(
        layout: @escaping () throws -> StorageLayout = { try StorageLayout.appContainer() },
        imageSource: ImageSource = URLSessionImageSource()
    ) {
        self.layout = layout
        self.imageSource = imageSource
    }

    /// Opens the storage once and restores the cache if the system purged it.
    func start() async {
        guard storage == nil else { return }
        do {
            storage = try LibraryStorage(layout: layout())
        } catch {
            status = .unavailable(String(describing: error))
            return
        }
        await recover(force: false)
    }

    /// Settings → Clear Image Cache: drop the cache and fetch it again.
    func clearImageCache() async {
        guard let storage else { return }
        do {
            try storage.purgeCache()
        } catch {
            status = .unavailable(String(describing: error))
            return
        }
        await recover(force: true)
    }

    private func recover(force: Bool) async {
        guard let storage else { return }
        status = .restoring
        do {
            let report = try await storage.recoverIfNeeded(images: imageSource, force: force)
            if report.cacheWasMissing { lastRecovery = report }
            status = .ready
        } catch {
            status = .unavailable(String(describing: error))
        }
        refreshNumbers()
    }

    private func refreshNumbers() {
        guard let storage else { return }
        itemCount = (try? storage.database.itemCount()) ?? 0
        databaseBytes = StorageLayout.size(of: storage.layout.dataDirectory)
        cacheBytes = StorageLayout.size(of: storage.layout.cacheDirectory)
    }
}
