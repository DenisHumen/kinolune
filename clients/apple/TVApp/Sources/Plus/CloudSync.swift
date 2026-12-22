// SPDX-License-Identifier: MPL-2.0
// SYNC-023: when a round of cloud sync runs on this Apple TV, after
// `CloudSyncController` of the Flutter app. The core keeps the journals and
// seals them with the family's key; here only the moment and the account:
//
// - a second after a change made here;
// - when the backend says that another device wrote (one open request while
//   the app is in front, which tells a number and nothing else);
// - when it is turned on, when the app comes to the front and every few
//   minutes, whatever the two above do.
//
// Without Kinolune+ (or its read-only month) not one request goes out.
import Foundation
import PACore
import UIKit

@MainActor
final class CloudSync: ObservableObject {
    struct Pace {
        var every: Duration = .seconds(300)
        var settle: Duration = .seconds(1)
        /// The first wait after a failure; doubles up to `every`.
        var retry: Duration = .seconds(5)
    }

    static let off = FamilyCloud(
        enabled: false, lastSyncMs: nil, lastError: nil, devices: 0, readOnly: false, pending: 0
    )

    @Published private(set) var status = CloudSync.off
    /// Why the last round did not start (``AccountError/code``).
    @Published private(set) var blocked: String?
    @Published private(set) var busy = false

    private let account: AccountModel
    private let pace: Pace
    private var service: LibrarySetup?
    private var foreground = true
    /// Something happened during a round: one more after it.
    private var again = false
    private var failures = 0
    private var could = false
    private var seen: Int64?
    private var settling: Task<Void, Never>?
    private var retrying: Task<Void, Never>?
    private var ticking: Task<Void, Never>?
    private var news: Task<Void, Never>?

    init(account: AccountModel, pace: Pace = Pace()) {
        self.account = account
        self.pace = pace
        account.onChange = { [weak self] in self?.accountChanged() }
    }

    var isListening: Bool { news != nil }

    private var can: Bool { service != nil && status.enabled && account.cloudAllowed }

    /// The library is open.
    func open(_ service: LibrarySetup?) async {
        guard self.service == nil, let service else { return }
        self.service = service
        await call { try service.cloudSync() }
        tick()
        listen()
        await runNow()
    }

    func setEnabled(_ on: Bool) async {
        guard let service else { return }
        await call { try service.setCloudSync(on) }
        failures = 0
        tick()
        await runNow()
        listen()
    }

    /// One round now; during a round, one more right after it.
    func runNow() async {
        guard status.enabled, let service else { return }
        guard can, let base = account.backend?.baseURL, let id = account.account?.id else {
            if account.phase == .signedIn { blocked = "plus_required" }
            return
        }
        guard !busy else {
            again = true
            return
        }
        settling?.cancel()
        settling = nil
        retrying?.cancel()
        busy = true
        var failed = false
        repeat {
            again = false
            do {
                let token = try await account.cloudToken()
                status = try await Task.detached(priority: .utility) {
                    try service.cloudSyncNow(base: base, account: id, token: token)
                }.value
                blocked = nil
                failed = status.lastError != nil && status.lastError != "unpaired"
                if status.lastError == "denied" { refused() }
            } catch let e as AccountError {
                blocked = e.code
                failed = true
                if Self.refusals.contains(e.code) { refused() }
            } catch {
                blocked = "failed"
                failed = true
            }
        } while again && !failed && can
        busy = false
        failures = failed ? failures + 1 : 0
        if failed { retrying = after(backoff(failures)) }
    }

    /// A change made here waits: a round once a second passed, so changes in
    /// a row share it (the core announces once until the next round).
    func changed() {
        guard status.enabled, settling == nil else { return }
        settling = after(pace.settle) { [weak self] in self?.settling = nil }
    }

    /// The family got its key: what waited for it can go.
    func familyChanged() {
        if status.lastError == "unpaired" { changed() }
    }

    func resume() {
        foreground = true
        // A new request: the old one may be long dead.
        news?.cancel()
        news = nil
        listen()
        go()
        Task { await account.refreshIfOlder(than: 15 * 60) }
    }

    /// tvOS suspends the app: no open request, but what was changed just now
    /// still goes out.
    func hide() {
        foreground = false
        listen()
        guard settling != nil || busy, can else { return }
        let app = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        let end = {
            app.endBackgroundTask(id)
            id = .invalid
        }
        id = app.beginBackgroundTask(withName: "cloud-sync", expirationHandler: end)
        Task {
            await runNow()
            while busy { try? await Task.sleep(for: .milliseconds(100)) }
            if id != .invalid { end() }
        }
    }

    // MARK: Inside

    private static let refusals: Set = ["plus_required", "account_banned", "device_revoked", "unauthorized"]

    private func refused() { Task { await account.cloudRefused() } }

    private func call(_ work: @escaping @Sendable () throws -> FamilyCloud) async {
        do { status = try await Task.detached(operation: work).value } catch { print("Cloud sync: \(error)") }
    }

    /// Not in the task that waited: stopping a wait must not stop a round.
    private func go() { Task { await runNow() } }

    private func after(_ wait: Duration, _ first: (() -> Void)? = nil) -> Task<Void, Never> {
        Task { [weak self] in
            guard (try? await Task.sleep(for: wait)) != nil, !Task.isCancelled else { return }
            first?()
            self?.go()
        }
    }

    private func backoff(_ failures: Int) -> Duration {
        min(pace.retry * (1 << (min(failures, 10) - 1)), pace.every)
    }

    private func accountChanged() {
        let can = can
        guard can != could else { return }
        could = can
        if can {
            blocked = nil
            failures = 0
            go()
        } else {
            retrying?.cancel()
        }
        listen()
    }

    private func tick() {
        ticking?.cancel()
        ticking = nil
        guard status.enabled else { return }
        ticking = Task { [weak self, every = pace.every] in
            while (try? await Task.sleep(for: every)) != nil { await self?.runNow() }
        }
    }

    /// Opens the news when there is a reason for them, closes them when
    /// there is none.
    private func listen() {
        could = can
        guard foreground, can, !status.readOnly else {
            news?.cancel()
            news = nil
            return
        }
        guard news == nil else { return }
        news = Task { [weak self] in
            var lost = 0
            while !Task.isCancelled {
                do {
                    guard let stream = try await self?.account.cloudNews() else { return }
                    for try await number in stream {
                        lost = 0
                        self?.heard(number)
                    }
                } catch let e as AccountError {
                    lost += 1
                    if Self.refusals.contains(e.code) { self?.refused() }
                } catch { lost += 1 }
                guard let self, !Task.isCancelled else { return }
                // Closed in good order (the token ran out, a new version of
                // the backend): soon, a little apart from everybody else.
                let wait = lost == 0 ? .seconds(1) : backoff(lost)
                try? await Task.sleep(for: wait * Double.random(in: 0.5 ... 1.5))
            }
        }
    }

    private func heard(_ number: Int64) {
        guard number != seen else { return }
        seen = number
        go()
    }
}
