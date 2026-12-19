// SPDX-License-Identifier: MPL-2.0
// LIB-030 (1): when the app goes to the background, the write-ahead log of
// the library goes into the database file. tvOS suspends an app soon after
// it leaves the screen and may end it without a word: the checkpoint runs
// inside background time the system grants (begin/end background task),
// off the main thread, and that time is given back when it is done.
import UIKit

/// The background time the system grants an app (UIApplication; a fake in
/// tests).
@MainActor
protocol BackgroundTime {
    /// `expired`: the time is up before `end` was called.
    func begin(_ name: String, expired: @escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    func end(_ id: UIBackgroundTaskIdentifier)
}

/// The app's own background time.
struct SystemBackgroundTime: BackgroundTime {
    nonisolated init() {}

    func begin(_ name: String, expired: @escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name) { MainActor.assumeIsolated { expired() } }
    }

    func end(_ id: UIBackgroundTaskIdentifier) { UIApplication.shared.endBackgroundTask(id) }
}

@MainActor
enum BackgroundCheckpoint {
    /// Starts `checkpoint` in background time. The returned task ends when
    /// the checkpoint is done and the time is given back (tests wait on it).
    @discardableResult
    static func start(
        time: BackgroundTime = SystemBackgroundTime(),
        _ checkpoint: @escaping @Sendable () -> Void
    ) -> Task<Void, Never> {
        let grant = Grant(time: time)
        grant.id = time.begin("library-checkpoint") {
            // Out of time: SQLite keeps the log, the next start reads it.
            grant.end()
        }
        return Task.detached(priority: .utility) {
            checkpoint()
            await grant.end()
        }
    }

    /// One background task, given back once (done or out of time).
    @MainActor
    private final class Grant: Sendable {
        private let time: BackgroundTime
        fileprivate var id: UIBackgroundTaskIdentifier = .invalid

        init(time: BackgroundTime) { self.time = time }

        func end() {
            guard id != .invalid else { return }
            time.end(id)
            id = .invalid
        }
    }
}
