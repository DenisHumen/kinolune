// SPDX-License-Identifier: MPL-2.0
// SYNC-023: the cloud account of this Apple TV, after `AccountController` of
// the Flutter app. The session is kept in the Keychain through the core; the
// key of this device signs what is paid. ``entitlements`` is what the rest of
// the app asks (ADR-0136): without an account it is ``LocalFree``.
import Foundation
import PACore

/// Where the session is kept.
struct SessionStore: Sendable {
    var load: @Sendable () -> String?
    var save: @Sendable (String?) -> Void

    static let key = "kinolune_account_session"
    static let core = SessionStore(
        load: { try? CoreSecrets.get(key) },
        save: { value in
            do {
                if let value { try CoreSecrets.set(key, value) } else { try CoreSecrets.delete(key) }
            } catch { print("Account session not kept: \(error)") }
        }
    )
}

/// Kinolune+ as the backend granted it, until it ends.
struct AccountEntitlements: Entitlements {
    var plus: PlusStatus
    var now: @Sendable () -> Date = { Date() }

    func allows(_: PlusFeature) -> Bool {
        plus.plus && (plus.until.map { now() < $0 } ?? true)
    }
}

@MainActor
final class AccountModel: ObservableObject {
    enum Phase: Equatable {
        /// This build has no account backend.
        case unavailable
        case signedOut
        case waiting(SignInPage)
        case signedIn
    }

    private struct Saved: Codable {
        var token: String
        var account: CloudAccount
        var plus: PlusStatus
        /// The key the backend knows this device by.
        var deviceThumbprint: String?
    }

    @Published private(set) var phase: Phase
    @Published private(set) var account: CloudAccount?
    @Published private(set) var plus = PlusStatus()
    @Published private(set) var busy = false
    /// The last failure (``AccountError/code``), until the next action.
    @Published private(set) var error: String?
    /// The backend answered about the subscription since the sign-in or start.
    @Published private(set) var checked = false
    /// The account is gone, its store subscription may still run.
    @Published private(set) var storeSubscriptionMayContinue = false

    /// Signed in or out, Kinolune+ came or went.
    var onChange: (() -> Void)?
    /// SUB-051: a sign-in on this screen ended well, not a session read at start.
    var onSignIn: (() -> Void)?

    let backend: AccountBackend?
    private let keys: DeviceKeys
    private let store: SessionStore
    private let now: @Sendable () -> Date
    private var token: String?
    private var thumbprint: String?
    private var syncToken: ServiceToken?
    private var asking: Task<ServiceToken, Error>?
    private var signingIn: Task<Void, Never>?
    /// nil while the first answer, or the registration of this device, is missing.
    private var refreshed: Date?
    /// The backend could not register this device just now.
    private var deviceLater = false
    /// BUG-727: the pauses before a lost first answer is asked for again; the
    /// last one repeats.
    private let pauses: [Duration]
    private var tries = 0
    private var retrying: Task<Void, Never>?
    private var started = false
    /// BUG-801: the last known end of the paid time, and how often the backend
    /// was asked after it without naming a later one.
    private var ends: Date?
    private var endTries = 0
    private var ending: Task<Void, Never>?
    private let endPause: TimeInterval

    init(
        backend: AccountBackend? = nil, keys: DeviceKeys = CoreDeviceKeys(), store: SessionStore = .core,
        now: @escaping @Sendable () -> Date = { Date() },
        pauses: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(60)], endPause: TimeInterval = 10
    ) {
        self.endPause = endPause
        self.backend = backend
        self.keys = keys
        self.store = store
        self.now = now
        self.pauses = pauses
        phase = backend == nil ? .unavailable : .signedOut
    }

    /// The account of the app; made up with `-fixture-account`.
    static func ofApp() -> AccountModel {
        if ProcessInfo.processInfo.arguments.contains(FixtureAccount.argument) {
            return AccountModel(backend: FixtureAccount(), keys: FixtureKeys(), store: SessionStore(load: { nil }, save: { _ in }))
        }
        return AccountModel(backend: HTTPAccountBackend.ofBuild())
    }

    var entitlements: any Entitlements {
        phase == .signedIn && account?.banReason == nil ? AccountEntitlements(plus: plus, now: now) : LocalFree()
    }

    /// Whether the cloud may be asked at all; without it not one request of
    /// the cloud sync leaves this device.
    var cloudAllowed: Bool {
        guard phase == .signedIn, account?.banReason == nil else { return false }
        return entitlements.allows(.cloudSync) || plus.cloudReadOnly
    }

    // MARK: The session

    /// The saved session, then its state now.
    func start() async {
        guard backend != nil, !started else { return }
        started = true
        let load = store.load
        guard let text = await Task.detached(operation: { load() }).value else { return }
        guard let saved = try? JSONDecoder().decode(Saved.self, from: Data(text.utf8)) else { return keep(nil) }
        guard phase == .signedOut else { return }
        (token, account, plus, thumbprint) = (saved.token, saved.account, saved.plus, saved.deviceThumbprint)
        phase = .signedIn
        onChange?()
        await refresh()
    }

    /// What a lost poll answers: nothing about the sign-in itself.
    private static let passing: Set = ["network", "server", "not_configured", "rate_limited"]

    /// Shows a page for a phone and waits until the user finished there.
    func signIn(_ provider: AccountProvider) {
        guard let backend, phase == .signedOut, signingIn == nil else { return }
        error = nil
        storeSubscriptionMayContinue = false
        busy = true
        signingIn = Task {
            var ended: String?
            do {
                let page = try await backend.startSignIn(provider)
                try Task.checkCancellation()
                phase = .waiting(page)
                busy = false
                let deadline = ContinuousClock.now + page.expiresIn
                var session: AccountSession?
                while session == nil {
                    guard ContinuousClock.now < deadline else { throw AccountError(code: "expired") }
                    try await Task.sleep(for: page.interval)
                    do { session = try await backend.pollSignIn(page) }
                    // The network or the backend may blink while the user types
                    // on the phone (BUG-800): the same page goes on.
                    catch let e as AccountError where Self.passing.contains(e.code) {
                        if e.code == "rate_limited" { try await Task.sleep(for: page.interval * 2) }
                    }
                }
                try Task.checkCancellation()
                if let session { await signedIn(session) }
            } catch let e as AccountError {
                ended = e.code
            } catch {}
            guard !Task.isCancelled else { return }
            signingIn = nil
            busy = false
            if let ended {
                error = ended
                phase = .signedOut
            }
        }
    }

    func cancelSignIn() {
        signingIn?.cancel()
        signingIn = nil
        guard phase != .signedIn, backend != nil else { return }
        busy = false
        phase = .signedOut
    }

    private func signedIn(_ session: AccountSession) async {
        token = session.token
        account = CloudAccount(id: session.accountID)
        // A new session knows no device yet, even with the same key.
        thumbprint = nil
        syncToken = nil
        phase = .signedIn
        save()
        await refresh()
        onSignIn?()
    }

    func refreshIfOlder(than age: TimeInterval) async {
        if busy || refreshed.map({ now().timeIntervalSince($0) < age }) == true { return }
        await refresh()
    }

    /// Asks the backend for the account and its Kinolune+ again.
    func refresh() async {
        guard let backend, let token else { return }
        busy = true
        defer { busy = false }
        do {
            let fresh = try await backend.account(token)
            guard token == self.token else { return }
            account = fresh
            if fresh.banReason != nil {
                plus = PlusStatus()
                syncToken = nil
                deviceLater = false
            } else {
                try await registerDevice(backend, token, fresh.id)
                let status = try await status(backend, token, fresh.id)
                guard token == self.token else { return }
                plus = status
            }
            refreshed = deviceLater ? nil : now()
            checked = true
            error = nil
            save()
        } catch let e as AccountError {
            guard token == self.token else { return }
            error = e.code
            // The session is gone. Anything else: the last known state.
            if e.code == "unauthorized" { forget() }
            // BUG-727: the registration was lost on the way: not fresh any more.
            if thumbprint == nil { refreshed = nil }
        } catch {
            // The Keychain does not answer: nothing paid works now.
            self.error = "device_key"
            if thumbprint == nil { refreshed = nil }
        }
        askAgain()
        followEnd()
        onChange?()
    }

    /// BUG-727: without the first answer a subscriber has nothing, and nobody
    /// else would ask while the app stays open.
    private func askAgain() {
        retrying?.cancel()
        retrying = nil
        guard phase == .signedIn, refreshed == nil, let last = pauses.last else {
            tries = 0
            return
        }
        let pause = tries < pauses.count ? pauses[tries] : last
        tries += 1
        retrying = Task { [weak self] in
            guard (try? await Task.sleep(for: pause)) != nil else { return }
            // Not in the task that waited: the next try cancels this one.
            Task { await self?.refresh() }
        }
    }

    /// BUG-801: a renewed subscription has a later end, and only the backend
    /// knows it. Asked when the known one is over; a renewal may reach the
    /// backend a little late.
    private func followEnd() {
        ending?.cancel()
        ending = nil
        guard phase == .signedIn, account?.banReason == nil else {
            ends = nil
            return
        }
        if plus.plus, let until = plus.until, until > now() { (ends, endTries) = (until, 0) }
        guard let ends, endTries < 6 else { return }
        var pause = ends.timeIntervalSince(now()) + 1
        if pause <= 1 {
            pause = endPause
            endTries += 1
        }
        ending = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(pause))) != nil else { return }
            Task { await self?.refresh() }
        }
    }

    func signOut() async {
        guard let backend, let token else { return }
        forget()
        error = nil
        onChange?()
        // Signed out here anyway; there the session runs out.
        try? await backend.signOut(token)
    }

    /// Only the backend can delete it: without an answer the account stays.
    func deleteAccount() async {
        guard let backend, let token else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            storeSubscriptionMayContinue = try await backend.deleteAccount(token)
            forget()
        } catch let e as AccountError {
            error = e.code
            if e.code == "unauthorized" { forget() }
        } catch {}
        onChange?()
    }

    private func forget() {
        // The key stays: the next sign-in is the same device.
        (token, account, thumbprint, syncToken, refreshed) = (nil, nil, nil, nil, nil)
        plus = PlusStatus()
        checked = false
        deviceLater = false
        tries = 0
        retrying?.cancel()
        retrying = nil
        ending?.cancel()
        (ending, ends) = (nil, nil)
        phase = .signedOut
        keep(nil)
    }

    private func save() {
        guard let token, let account else { return }
        let saved = Saved(token: token, account: account, plus: plus, deviceThumbprint: thumbprint)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        keep(String(decoding: data, as: UTF8.self))
    }

    /// In order: an older session must not overtake a newer one.
    private let writing = DispatchQueue(label: "app.kinolune.tv.account", qos: .utility)
    private func keep(_ text: String?) {
        let save = store.save
        writing.async { save(text) }
    }

    // MARK: This device

    private func proof(for account: String) -> RequestProof {
        let keys = keys
        return { method, path, body, token in try keys.prove(account, method, path, body, token) }
    }

    private func registerDevice(_ backend: AccountBackend, _ token: String, _ account: String) async throws {
        deviceLater = false
        let keys = keys
        var key = try await Task.detached { try keys.key(of: account) }.value
        if !key.created, key.thumbprint == thumbprint { return }
        do {
            try await backend.registerDevice(token, publicKey: key.publicKey, proof: proof(for: account))
        } catch let e as AccountError where e.code == "device_key_taken" {
            // Removed from the account: this key is never taken again.
            key = try await Task.detached { try keys.rotate(account) }.value
            try await backend.registerDevice(token, publicKey: key.publicKey, proof: proof(for: account))
        } catch let e as AccountError where e.code != "unauthorized" && e.code != "network" {
            // The account still works, only the paid services do not.
            thumbprint = nil
            // A full account stays full; a backend that restarts does not.
            deviceLater = ["server", "not_configured", "rate_limited"].contains(e.code)
            print("Device not registered: \(e.code)")
            return
        }
        thumbprint = key.thumbprint
    }

    private func status(_ backend: AccountBackend, _ token: String, _ account: String) async throws -> PlusStatus {
        guard thumbprint != nil else { return try await backend.plus(token, proof: nil) }
        do {
            return try await backend.plus(token, proof: proof(for: account))
        } catch let e as AccountError where e.code == "device_revoked" || e.code == "device_unknown" {
            thumbprint = nil
            if e.code == "device_revoked" {
                let keys = keys
                _ = try await Task.detached { try keys.rotate(account) }.value
            }
            try await registerDevice(backend, token, account)
            return try await backend.plus(token, proof: thumbprint == nil ? nil : proof(for: account))
        } catch let e as AccountError where e.code == "proof_rejected" || e.code == "session_device_bound" {
            return try await backend.plus(token, proof: nil)
        }
    }

    // MARK: The cloud

    /// A token for the cloud sync, kept until shortly before it ends.
    func cloudToken() async throws -> String {
        if let kept = syncToken, kept.expires.timeIntervalSince(now()) > 30 { return kept.token }
        guard let backend, let token, let account, thumbprint != nil else { throw AccountError(code: "not_configured") }
        // Two at once (a round and the news) ask once.
        let task = asking ?? Task { [proof = proof(for: account.id)] in
            try await backend.serviceToken(token, audience: "sync", proof: proof)
        }
        asking = task
        defer { asking = nil }
        let fresh = try await task.value
        guard token == self.token else { throw AccountError(code: "not_configured") }
        syncToken = fresh
        return fresh.token
    }

    /// SUB-053: a token to ask for our relay. Not kept: it is asked for about
    /// twice a day.
    func relayToken() async throws -> String {
        guard let backend, let token, let account, thumbprint != nil else { throw AccountError(code: "not_configured") }
        let fresh = try await backend.serviceToken(token, audience: "relay", proof: proof(for: account.id))
        guard token == self.token else { throw AccountError(code: "not_configured") }
        return fresh.token
    }

    func cloudNews(peer: String?) async throws -> AsyncThrowingStream<CloudEvent, Error> {
        let service = try await cloudToken()
        guard let backend, let account else { throw AccountError(code: "not_configured") }
        return try await backend.syncEvents(service, peer: peer, proof: proof(for: account.id))
    }

    /// SUB-039: a sealed frame of the remote for devices away from home.
    func postRemote(_ body: Data) async throws {
        let service = try await cloudToken()
        guard let backend, let account else { throw AccountError(code: "not_configured") }
        try await backend.postRemote(service, body: body, proof: proof(for: account.id))
    }

    /// The cloud refused the account: ask the backend what happened.
    func cloudRefused() async {
        syncToken = nil
        await refresh()
    }
}
