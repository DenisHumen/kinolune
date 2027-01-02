// SPDX-License-Identifier: MPL-2.0
// TV-012: the Twitch section: the account, the channels with who is live
// (asked again every minute while the screen is open), the sign-in with a
// code confirmed on a phone.
import Foundation
import PACore

@MainActor
final class TwitchModel: ObservableObject {
    enum Login: Equatable {
        case idle
        case starting
        /// Shown until it is confirmed or runs out.
        case waiting(TwitchLogin)
        case failed(String)
    }

    static let refreshEvery: Duration = .seconds(60)

    @Published private(set) var channels: [TwitchChannel] = []
    /// Whether Twitch could be asked who is live.
    @Published private(set) var liveKnown = false
    /// When the channels were read: the version of the live pictures.
    @Published private(set) var fetchedAt: Date?
    @Published private(set) var loaded = false
    @Published private(set) var account: String?
    @Published private(set) var allowed = true
    @Published private(set) var errorText: String?
    @Published private(set) var login: Login = .idle
    @Published var playing: TwitchPlayTarget?

    private(set) var service: TwitchBrowsing?
    private let open: @Sendable () throws -> TwitchBrowsing
    private var loginTask: Task<Void, Never>?
    private var shares = false
    private var taking = false
    private var takeAgain = false

    init(open: @escaping @Sendable () throws -> TwitchBrowsing = TwitchModel.defaultService) {
        self.open = open
    }

    nonisolated static func defaultService() throws -> TwitchBrowsing {
        if ProcessInfo.processInfo.arguments.contains(FixtureLibrary.launchArgument) { return FixtureTwitch.shared }
        return try CoreTwitch(layout: StorageLayout.appContainer())
    }

    var live: [TwitchChannel] { channels.filter { $0.stream != nil } }
    var canSignIn: Bool { service?.canSignIn ?? false }
    var canPlay: Bool { service?.canPlay ?? false }

    /// Another profile: what it may see is asked again.
    func profileChanged() {
        channels = []
        loaded = false
        playing = nil
    }

    /// Runs a call of the core off the main actor.
    func call<T: Sendable>(_ body: @escaping @Sendable (TwitchBrowsing) throws -> T) async throws -> T {
        let service = try await ready()
        return try await Task.detached(priority: .userInitiated) { try body(service) }.value
    }

    private func ready() async throws -> TwitchBrowsing {
        if let service { return service }
        let open = open
        let opened = try await Task.detached(priority: .userInitiated) { try open() }.value
        if service == nil { service = opened }
        return service ?? opened
    }

    /// Reads the section and keeps it fresh until the screen goes away.
    func follow() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: Self.refreshEvery)
        }
    }

    func refresh() async {
        struct Read: Sendable {
            var allowed: Bool
            var account: String?
            var home: Result<TwitchHome, Error>
        }
        do {
            let read = try await call { twitch in
                twitch.refreshConfig()
                let allowed = try twitch.allowed()
                return Read(
                    allowed: allowed, account: twitch.account,
                    home: allowed ? Result { try twitch.home() } : .success(TwitchHome(channels: [], liveKnown: false))
                )
            }
            allowed = read.allowed
            account = read.account
            switch read.home {
            case let .success(home):
                fetchedAt = Date()
                channels = home.channels
                liveKnown = home.liveKnown
                errorText = nil
            case let .failure(error):
                errorText = TwitchError.message(error)
            }
        } catch {
            errorText = TwitchError.message(error)
        }
        loaded = true
    }

    func setFavorite(_ channel: TwitchChannel, _ on: Bool) async throws {
        try await call { try $0.setFavorite(channel, on) }
        await refresh()
    }

    // MARK: Sign-in

    func startLogin() {
        loginTask?.cancel()
        login = .starting
        loginTask = Task { await runLogin() }
    }

    private func runLogin() async {
        do {
            let code = try await call { try $0.startLogin() }
            guard !Task.isCancelled else { return }
            login = .waiting(code)
            let ends = Date().addingTimeInterval(Double(code.expiresInSecs))
            while Date() < ends {
                try await Task.sleep(for: .seconds(max(1, code.intervalSecs)))
                do {
                    if try await call({ try $0.pollLogin() }) != nil {
                        login = .idle
                        await refresh()
                        return
                    }
                } catch TwitchError.Network {
                    // One lost answer: the code still holds.
                    continue
                }
            }
            throw TwitchError.LoginEnded
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { login = .failed(TwitchError.message(error)) }
        }
    }

    func cancelLogin() {
        loginTask?.cancel()
        login = .idle
        Task { try? await call { $0.cancelLogin() } }
    }

    // MARK: The other devices of the family (BUG-908)

    /// The library is open and its sync runs: the sign-in of the phone is
    /// good here, and the one made here on the phone.
    func share(with library: LibraryBrowsing) async {
        do {
            try await call { try $0.shareSignIn(with: library) }
            shares = true
        } catch {
            // The words of the core carry no token.
            print("Twitch is not shared: \(error)")
        }
        await takeShared()
    }

    /// After a change of the family's sync, and every now and then: what
    /// failed is tried again.
    func takeShared() async {
        guard shares else { return }
        guard !taking else {
            takeAgain = true
            return
        }
        taking = true
        defer { taking = false }
        repeat {
            takeAgain = false
            do {
                let now = try await call { try $0.takeSharedSignIn() }
                guard now != account else { continue }
                // The code on the screen is not needed any more.
                if now != nil, login != .idle { cancelLogin() }
                await refresh()
            } catch {
                print("Twitch of the family: \(error)")
            }
        } while takeAgain
    }

    func signOut() async {
        try? await call { try $0.signOut() }
        await refresh()
    }
}
