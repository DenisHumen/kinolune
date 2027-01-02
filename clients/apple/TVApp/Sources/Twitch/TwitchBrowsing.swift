// SPDX-License-Identifier: MPL-2.0
// TV-012: what the Twitch screens ask the core (`TwitchService`, pa-ffi
// twitch.rs): the code to sign in, who is live, a channel, what to play.
// UI tests use ``FixtureTwitch`` and never the network.
import Foundation
import PACore

/// Calls may block on the network: run them off the main actor.
protocol TwitchBrowsing: Sendable {
    /// false in kid and restricted profiles.
    func allowed() throws -> Bool
    /// This build and the signed config can play here.
    var canPlay: Bool { get }
    /// The build has a Twitch client id.
    var canSignIn: Bool { get }
    var account: String? { get }
    func refreshConfig()
    func startLogin() throws -> TwitchLogin
    func pollLogin() throws -> String?
    func cancelLogin()
    /// Here only, while other devices of the family use the sign-in.
    func signOut() throws
    /// BUG-908: one sign-in for the devices of the family, over the sync of
    /// `library`.
    func shareSignIn(with library: LibraryBrowsing) throws
    /// Takes the sign-in of another device, or a sign-out; the account then.
    func takeSharedSignIn() throws -> String?
    func home() throws -> TwitchHome
    func channel(name: String) throws -> TwitchChannel?
    func search(_ query: String) throws -> [TwitchChannel]
    func setFavorite(_ channel: TwitchChannel, _ on: Bool) throws
    func videos(userID: String) throws -> [TwitchVideo]
    func chapters(videoID: String) throws -> [TwitchChapter]
    func play(_ target: TwitchPlayTarget) throws -> [TwitchQuality]
    func saveProgress(videoID: String, positionMs: UInt64, durationMs: UInt64)
    func liveChat(login: String, listener: TwitchChatListener) throws -> TwitchChat
    /// Lines said in the `windowMs` before `atMs` of a recording.
    func videoChat(videoID: String) throws -> TwitchReplaying
}

/// What the player opens.
enum TwitchPlayTarget: Hashable, Identifiable {
    case live(TwitchChannel)
    case video(TwitchVideo, channel: TwitchChannel)

    var id: String {
        switch self {
        case let .live(channel): "live-" + channel.login
        case let .video(video, _): "video-" + video.id
        }
    }

    var channel: TwitchChannel {
        switch self {
        case let .live(channel), let .video(_, channel): channel
        }
    }

    var title: String {
        switch self {
        case let .live(channel): channel.stream?.title ?? channel.name
        case let .video(video, _): video.title
        }
    }

    var isLive: Bool { if case .live = self { true } else { false } }
}

protocol TwitchReplaying: Sendable {
    func lines(atMs: UInt64, windowMs: UInt64) throws -> [TwitchTimedLine]
}

extension TwitchVideoChat: TwitchReplaying {}

final class CoreTwitch: TwitchBrowsing, @unchecked Sendable {
    private let service: TwitchService

    init(layout: StorageLayout) throws {
        let info = Bundle.main.infoDictionary
        service = try TwitchService.open(
            dbPath: layout.dataDirectory.appendingPathComponent(CoreLibrary.databaseFileName).path,
            dataDir: layout.dataDirectory.path,
            clientId: info?["KinoluneTwitchClientID"] as? String,
            appVersion: info?["KinoluneReleaseVersion"] as? String ?? "0.0.0"
        )
    }

    func allowed() throws -> Bool { try service.allowed() }
    var canPlay: Bool { service.canPlay() }
    var canSignIn: Bool { service.canSignIn() }
    var account: String? { service.account() }
    func refreshConfig() { service.refreshConfig() }
    func startLogin() throws -> TwitchLogin { try service.startLogin() }
    func pollLogin() throws -> String? { try service.pollLogin() }
    func cancelLogin() { service.cancelLogin() }
    func signOut() throws { try service.signOut() }
    func shareSignIn(with library: LibraryBrowsing) throws {
        if let core = library as? CoreLibrary { try service.shareSignIn(library: core.browser) }
    }

    func takeSharedSignIn() throws -> String? { try service.takeSharedSignIn() }
    func home() throws -> TwitchHome { try service.home() }
    func channel(name: String) throws -> TwitchChannel? { try service.channel(name: name) }
    func search(_ query: String) throws -> [TwitchChannel] { try service.search(query: query) }
    func setFavorite(_ channel: TwitchChannel, _ on: Bool) throws {
        try service.setFavorite(channel: channel, favorite: on)
    }

    func videos(userID: String) throws -> [TwitchVideo] { try service.videos(userId: userID) }
    func chapters(videoID: String) throws -> [TwitchChapter] { try service.chapters(videoId: videoID) }
    func play(_ target: TwitchPlayTarget) throws -> [TwitchQuality] {
        switch target {
        case let .live(channel): try service.playLive(login: channel.login)
        case let .video(video, _): try service.playVideo(videoId: video.id)
        }
    }

    func saveProgress(videoID: String, positionMs: UInt64, durationMs: UInt64) {
        try? service.saveVideoProgress(videoId: videoID, positionMs: positionMs, durationMs: durationMs)
    }

    func liveChat(login: String, listener: TwitchChatListener) throws -> TwitchChat {
        try TwitchChat.join(login: login, listener: listener)
    }

    func videoChat(videoID: String) throws -> TwitchReplaying {
        try TwitchVideoChat.open(service: service, videoId: videoID)
    }
}

extension TwitchError {
    /// What the user reads.
    var message: String {
        switch self {
        case .NotConfigured: String(localized: "Signing in to Twitch is not available in this build.")
        case .SignedOut: String(localized: "Sign in with Twitch to see this.")
        case .LoginEnded: String(localized: "The code is no longer valid.")
        case .Network: String(localized: "Twitch does not answer. Check the internet connection.")
        case let .Unavailable(code, _):
            switch code {
            case "store_build", "embed": String(localized: "This version can't play Twitch on Apple TV. Open the channel on your phone.")
            case "usher_403": String(localized: "This broadcast is only for subscribers or not available in your region.")
            default: String(localized: "This broadcast is not available now.")
            }
        case .Failed: String(localized: "That did not work. Try again.")
        }
    }

    /// The words of the core are English: for the log only (BUG-734).
    static func message(_ error: Error) -> String {
        guard let twitch = error as? TwitchError else { return BrowseModel.describe(error) }
        if case let .Failed(details) = twitch { print("Twitch failed: \(details)") }
        return twitch.message
    }
}

extension TwitchChannel: Identifiable {
    public var id: String { login }
    var pageURL: String { "https://www.twitch.tv/" + login }
    /// The chat alone: to write from a phone.
    var chatURL: String { "https://www.twitch.tv/popout/\(login)/chat" }
}

extension TwitchVideo: Identifiable {}
extension TwitchChatLine: Identifiable {}
