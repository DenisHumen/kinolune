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
//
// SUB-039: the same open request carries the remote for devices away from
// home: who else listens and the sealed frames go to the core, what the core
// made ready is posted. That needs no cloud sync, only Kinolune+, a family
// and the app in front.
import Foundation
import PACore
import UIKit

@MainActor
final class CloudSync: ObservableObject {
    struct Pace {
        var every: Duration = .seconds(300)
        var settle: Duration = .seconds(1)
        /// While another device has to be opened first: how often this one
        /// looks whether it was.
        var look: Duration = .seconds(12)
        /// The first wait after a failure; doubles up to `every`, but not
        /// over ``longest``.
        var retry: Duration = .seconds(5)
        /// BUG-806: the system does not tell when only the internet behind
        /// the router went away and came back.
        static let longest: Duration = .seconds(60)
    }

    static let off = FamilyCloud(
        enabled: false, lastSyncMs: nil, lastError: nil, devices: 0, readOnly: false, pending: 0
    )

    @Published private(set) var status = CloudSync.off
    /// Why the last round did not start (``AccountError/code``).
    @Published private(set) var blocked: String?
    @Published private(set) var busy = false
    /// How the account and the devices of the person stand (SUB-051); nil:
    /// not known yet.
    @Published private(set) var step: FamilyAccount?
    /// BUG-798: the step is being asked for, and whether the last try was lost.
    @Published private(set) var joining = false
    @Published private(set) var joinFailed = false
    /// The person read ``step`` and said «Not now».
    @Published private(set) var later = false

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
    private var looking: Task<Void, Never>?
    /// How often the switch was set: who used it during a step keeps it so.
    private var switched = 0
    /// This device's id in its family; nil: it has none.
    private var familyID: String?
    /// Whom the open news take the remote's frames for; nil: nobody.
    private var peer: String?
    private var posting: Task<Void, Never>?
    /// The core is told in order.
    private let telling = DispatchQueue(label: "app.kinolune.tv.away", qos: .userInitiated)

    init(account: AccountModel, pace: Pace = Pace()) {
        self.account = account
        self.pace = pace
        account.onChange = { [weak self] in self?.accountChanged() }
        account.onSignIn = { [weak self] in Task { await self?.signedIn() } }
    }

    var isListening: Bool { news != nil }

    private var can: Bool { service != nil && status.enabled && account.cloudAllowed }

    /// The library is open.
    func open(_ service: LibrarySetup?) async {
        guard self.service == nil, let service else { return }
        self.service = service
        await call { try service.cloudSync() }
        service.listenAway { [weak self] body in
            Task { @MainActor in self?.post(body) }
        }
        allowAway()
        await readFamily()
        tick()
        could = can
        listen()
        await runNow()
        await join()
    }

    /// SUB-051: with Kinolune+ this Apple TV comes to the person's other
    /// devices by itself, also while they are off, and cloud sync goes on.
    /// `agreed` and `moves` answer ``FamilyAccount/ask`` and
    /// ``FamilyAccount/separate``.
    func join(agreed: Bool = false, moves: Bool = false) async {
        guard !joining, let service, account.cloudAllowed, let base = account.backend?.baseURL,
            let id = account.account?.id
        else { return }
        looking?.cancel()
        joining = true
        defer { joining = false }
        var lookAgain = true
        let synced = status.enabled
        let switched = switched
        do {
            let token = try await account.cloudToken()
            let step = try await Task.detached(priority: .userInitiated) {
                try service.accountStep(base: base, account: id, token: token, agreed: agreed, moves: moves)
            }.value
            if step != self.step { later = false }
            self.step = step
            joinFailed = false
            lookAgain = step == .waiting
            // BUG-798: ready and off: linked at home before the sign-in, or the
            // app was closed right after it joined. Who switched it off gets
            // ``FamilyAccount/off`` instead.
            if step == .joined || step == .created || (step == .ready && !status.enabled) {
                await readFamily()
                if status.enabled {
                    await runNow()
                } else if !synced, switched == self.switched {
                    // Else the person switched it off meanwhile.
                    await setEnabled(true)
                }
            }
        } catch {
            print("Account step: \(error)")
            joinFailed = account.cloudAllowed
        }
        guard lookAgain, foreground else { return }
        looking = Task { [weak self, look = pace.look] in
            guard (try? await Task.sleep(for: look)) != nil else { return }
            // Not in the task that waited: the next look cancels this one.
            Task { await self?.join() }
        }
    }

    func notNow() { later = true }

    /// The person signed in here: a removed Apple TV may come back.
    func signedIn() async {
        guard let service else { return }
        await Task.detached { service.accountForgive() }.value
        await join()
    }

    /// The last round was lost, and another one comes by itself.
    var roundFailed: Bool {
        guard status.enabled, account.cloudAllowed else { return false }
        return blocked != nil || (status.lastError != nil && status.lastError != "unpaired")
    }

    private var settled: Bool { step == .ready || step == .joined || step == .created }

    func setEnabled(_ on: Bool) async {
        guard let service else { return }
        switched += 1
        await call { try service.setCloudSync(on) }
        could = can
        failures = 0
        tick()
        await runNow()
        listen()
        // BUG-727: switched off here, this Apple TV did not join either.
        if on, status.enabled, !settled { await join() }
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
        Task {
            await readFamily()
            listen()
            await join()
        }
    }

    func resume() {
        foreground = true
        // A new request: the old one may be long dead.
        closeNews()
        could = can
        listen()
        go()
        Task {
            // BUG-801: bought or renewed a moment ago on the phone.
            await account.refreshIfOlder(than: account.cloudAllowed ? 15 * 60 : 30)
            if !settled { await join() }
        }
    }

    /// BUG-806: the network is back or another one: nothing waits for its
    /// next try, and the open request may be dead.
    func networkChanged() {
        guard foreground else { return }
        failures = 0
        closeNews()
        could = can
        listen()
        go()
    }

    /// tvOS suspends the app: no open request, but what was changed just now
    /// still goes out.
    func hide() {
        foreground = false
        looking?.cancel()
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

    func backoff(_ failures: Int) -> Duration {
        min(pace.retry * (1 << (min(failures, 10) - 1)), pace.every, Pace.longest)
    }

    private func accountChanged() {
        allowAway()
        if !account.cloudAllowed {
            step = nil
            joinFailed = false
            looking?.cancel()
        } else if !settled {
            Task { await join() }
        }
        let can = can
        guard can != could else { return listen() }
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
        // Only what starts a round raises it: else an account that came back
        // would get none.
        if !can { could = false }
        let peer = remotePeer
        guard foreground, peer != nil || (can && !status.readOnly) else { return closeNews() }
        // Paired or bought just now, or no longer: another request.
        if news != nil, peer != self.peer { closeNews() }
        guard news == nil else { return }
        self.peer = peer
        news = Task { [weak self] in
            var lost = 0
            while !Task.isCancelled {
                do {
                    guard let stream = try await self?.account.cloudNews(peer: peer) else { return }
                    for try await event in stream {
                        guard !Task.isCancelled else { return }
                        lost = 0
                        self?.heard(event)
                    }
                } catch let e as AccountError {
                    lost += 1
                    if Self.refusals.contains(e.code) { self?.refused() }
                } catch { lost += 1 }
                guard let self, !Task.isCancelled else { return }
                tellHere([])
                // Closed in good order (the token ran out, a new version of
                // the backend): soon, a little apart from everybody else.
                let wait = lost == 0 ? .seconds(1) : backoff(lost)
                try? await Task.sleep(for: wait * Double.random(in: 0.5 ... 1.5))
            }
        }
    }

    private func heard(_ event: CloudEvent) {
        switch event {
        case let .writes(number):
            guard can, number != seen else { return }
            seen = number
            go()
        case let .here(devices): tellHere(devices)
        case let .remote(json):
            guard peer != nil, let service else { return }
            telling.async { service.awayFrame(json) }
        }
    }

    private func closeNews() {
        news?.cancel()
        news = nil
        // Without the news nobody can be reached away from home.
        tellHere([])
        peer = nil
    }

    // MARK: The remote away from home

    private var remotePeer: String? {
        account.backend != nil && account.entitlements.allows(.remoteControl) ? familyID : nil
    }

    private func readFamily() async {
        guard let service else { return }
        familyID = await Task.detached { service.isPaired ? service.deviceID : nil }.value
    }

    /// The core asks the same question before a frame goes that way.
    private func allowAway() {
        guard let service else { return }
        let allowed = account.entitlements.allows(.remoteControl)
        let until = account.plus.until
        telling.async { service.allowAway(allowed, until: until) }
    }

    private func tellHere(_ devices: [String]) {
        guard peer != nil, let service else { return }
        telling.async { service.awayHere(devices) }
    }

    /// Frames go one after another, as the keys were pressed. One that
    /// waited too long is old: the other device would not take it.
    private func post(_ body: String) {
        let since = ContinuousClock.now
        posting = Task { [weak self, before = posting] in
            await before?.value
            guard let self, since.duration(to: .now) < .seconds(8) else { return }
            do {
                try await account.postRemote(Data(body.utf8))
            } catch let e as AccountError where Self.refusals.contains(e.code) {
                refused()
            } catch {}
        }
    }
}
