// SPDX-License-Identifier: MPL-2.0
// SUB-053: when this Apple TV asks for our relay (Kinolune+), through which it
// reaches the person's own servers away from home; after
// `PlusRelayController` of the Flutter app. The core sends the grant; here
// only the moment and the account: at start, on coming to the front and every
// half a day, when Kinolune+ or a server at our relay comes, and when a
// film's server does not answer.
//
// Without Kinolune+ the core is told so and not one request goes out.
import Foundation
import Network
import PACore

@MainActor
final class HomeAway: ObservableObject {
    /// The one of the app, for the player.
    static weak var current: HomeAway?

    /// Why the last grant did not come; nil after one.
    @Published private(set) var blocked: String?

    /// BUG-799: a server that did not answer may be reached now.
    var onReachable: (() -> Void)?
    /// BUG-806: another network, or the same one again. Not after a grant.
    var onNetwork: (() -> Void)?

    private let account: AccountModel
    private let every: TimeInterval
    private let now: () -> Date
    private var service: LibrarySetup?
    private var foreground = true
    /// The last grant; nil: the last try brought none.
    private var last: Date?
    /// The servers at our relay when it was last asked.
    private var asked: Set<String> = []
    /// Our relay is used up until then.
    private var quietUntil: Date?
    /// The last try failed on the way: worth another one.
    private var failed = false
    /// Tries after a failure since the last good moment (BUG-806).
    private var tries = 0
    private let retryPauses: [TimeInterval]
    private var could = false
    private var accountID: String?
    private var running: (account: String, task: Task<Bool, Never>)?
    private var ticking: Task<Void, Never>?
    private var waiting: Task<Void, Never>?
    private var network: NetworkChanges?
    /// The core is told in order.
    private let telling = DispatchQueue(label: "app.kinolune.tv.home-away", qos: .userInitiated)

    private static let shortest: TimeInterval = 5 * 60
    /// The last one is repeated.
    nonisolated static let retryPauses: [TimeInterval] = [60, 120, 300, 600]
    private static let refusals: Set = ["plus_required", "account_banned", "device_revoked", "unauthorized"]

    /// Made after ``CloudSync``, which hears of the account first.
    init(
        account: AccountModel, every: TimeInterval = 12 * 3600,
        retryPauses: [TimeInterval] = HomeAway.retryPauses, now: @escaping () -> Date = Date.init
    ) {
        self.account = account
        self.every = every
        self.retryPauses = retryPauses
        self.now = now
        let before = account.onChange
        account.onChange = { [weak self] in
            before?()
            self?.accountChanged()
        }
        Self.current = self
    }

    /// Signed in, not banned, and Kinolune+ has not ended.
    private var allowed: Bool { account.entitlements.allows(.remoteRelay) }

    /// The library is open.
    func open(_ service: LibrarySetup?) async {
        guard self.service == nil, let service else { return }
        self.service = service
        could = allowed
        accountID = account.account?.id
        tell()
        network = NetworkChanges { [weak self] in
            Task { @MainActor in self?.networkChanged() }
        }
        tick()
        await grant(force: false)
    }

    /// The last grant is fresh, or the relay is used up.
    private var resting: Bool {
        if let last, now().timeIntervalSince(last) < every { return true }
        return quietLeft != nil
    }

    /// How long our relay is used up yet.
    private var quietLeft: TimeInterval? {
        guard let left = quietUntil?.timeIntervalSince(now()), left > 0 else { return nil }
        return left
    }

    private func servers() async -> Set<String> {
        guard let service else { return [] }
        return await Task.detached(priority: .utility) { Set(service.relayServers()) }.value
    }

    /// Asks for our relay, unless the last grant is fresh, the relay is used
    /// up or no server is there for it (`force`: always). True: a grant came
    /// through.
    @discardableResult
    func grant(force: Bool) async -> Bool {
        if !force {
            guard allowed, !resting else { return false }
            guard await !servers().isEmpty else { return false }
        }
        while let running {
            let done = await running.task.value
            if running.account == account.account?.id { return done }
        }
        guard let service, allowed, let base = account.backend?.baseURL, let id = account.account?.id else {
            return false
        }
        if !force, resting { return false }
        let task: Task<Bool, Never> = Task {
            let done = await ask(service, base, id)
            running = nil
            return done
        }
        running = (id, task)
        return await task.value
    }

    func resume() {
        foreground = true
        tries = 0
        tick()
        // The wait for the relay ended with ``hide()``.
        if let quietLeft { ask(after: quietLeft) }
        Task {
            await grant(force: false)
            await sourcesChanged()
        }
    }

    /// The library or its sources changed. A server at our relay that was not
    /// asked for yet needs a grant now, while it can hear of it at home.
    func sourcesChanged() async {
        if let running { _ = await running.task.value }
        guard allowed, quietLeft == nil else { return }
        let servers = await self.servers()
        guard !servers.isSubset(of: asked), quietLeft == nil else { return }
        await grant(force: true)
    }

    func hide() {
        foreground = false
        ticking?.cancel()
        stopWaiting()
    }

    // MARK: Inside

    /// The core asks the same question at each connection to our relay.
    private func tell() {
        guard let service else { return }
        let allowed = allowed
        let until = account.plus.until
        telling.async { service.allowRelay(allowed, until: until) }
    }

    private func told() async {
        await withCheckedContinuation { done in telling.async { done.resume() } }
    }

    private func ask(_ service: LibrarySetup, _ base: URL, _ id: String) async -> Bool {
        tell()
        await told()
        // Before the grant: one that comes meanwhile gets its own.
        asked = await servers()
        let code: String
        do {
            let token = try await account.relayToken()
            let answer = try await Task.detached(priority: .userInitiated) {
                try service.relayGrant(base: base, account: id, token: token)
            }.value
            guard same(id) else { return false }
            stopWaiting()
            failed = false
            tries = 0
            if let refused = answer.refused {
                usedUp(refused)
                return false
            }
            // Without a server nothing was sent.
            last = answer.servers > 0 ? now() : nil
            quietUntil = nil
            blocked = nil
            if answer.url != nil { onReachable?() }
            return answer.url != nil
        } catch let e as AccountError {
            code = e.code
        } catch let RelayGrantError.Failed(reason, _) {
            code = reason
        } catch {
            code = "other"
        }
        guard same(id) else { return false }
        blocked = code
        last = nil
        failed = !Self.refusals.contains(code)
        if failed {
            again()
        } else {
            // A refusal is not asked again by itself.
            if quietLeft == nil { stopWaiting() }
            tries = 0
            // Not awaited: what it brings may ask for a grant itself.
            Task { await account.cloudRefused() }
        }
        return false
    }

    /// Another account, or none, since the question: its answer is no news.
    private func same(_ id: String) -> Bool { allowed && account.account?.id == id }

    private func usedUp(_ refused: RelayRefused) {
        let reset = refused.resetsMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        let wait = min(max(reset?.timeIntervalSince(now()) ?? every, Self.shortest), every)
        blocked = refused.reason
        last = nil
        quietUntil = now().addingTimeInterval(wait)
        ask(after: wait)
    }

    private func again() {
        // While the relay is used up, its own wait asks. A try that came
        // from elsewhere (Play) does not put off the one that waits.
        guard waiting == nil, quietLeft == nil, let last = retryPauses.last else { return }
        let pause = tries < retryPauses.count ? retryPauses[tries] : last
        tries += 1
        ask(after: pause)
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
    }

    private func ask(after wait: TimeInterval) {
        stopWaiting()
        guard foreground else { return }
        waiting = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(wait))) != nil, !Task.isCancelled else { return }
            self?.waiting = nil
            // Not in the task that waited: an answer cancels this one.
            Task { await self?.grant(force: true) }
        }
    }

    private func tick() {
        ticking?.cancel()
        ticking = Task { [weak self, every] in
            while (try? await Task.sleep(for: .seconds(every))) != nil { await self?.renew() }
        }
    }

    private func renew() async {
        // While the relay is used up, its own wait asks.
        guard quietLeft == nil else { return }
        await grant(force: true)
    }

    private func accountChanged() {
        tell()
        let id = account.account?.id
        let fresh = allowed && (!could || id != accountID)
        (could, accountID) = (allowed, id)
        guard allowed else {
            stopWaiting()
            return
        }
        if fresh {
            stopWaiting()
            (last, quietUntil, blocked) = (nil, nil, nil)
            tries = 0
        }
        // The cloud's own refusals come back here: they ask for nothing.
        if fresh || failed { Task { await grant(force: false) } }
    }

    func networkChanged() {
        guard let service else { return }
        telling.async { service.networkChanged() }
        Task {
            await told()
            onReachable?()
            onNetwork?()
        }
        guard failed else { return }
        tries = 0
        // Else a failure now would wait for the old, longer pause.
        if quietLeft == nil { stopWaiting() }
        Task { await grant(force: false) }
    }
}

/// Tells when the Apple TV came to another network.
private final class NetworkChanges: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    /// Only on the monitor's queue.
    private var seen: String?

    init(_ changed: @escaping @Sendable () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let satisfied = path.status == .satisfied
            let now = "\(satisfied) " + path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
            let before = seen
            seen = now
            // The first report is the network of the start.
            if satisfied, let before, before != now { changed() }
        }
        monitor.start(queue: DispatchQueue(label: "app.kinolune.tv.network", qos: .utility))
    }

    deinit { monitor.cancel() }
}
