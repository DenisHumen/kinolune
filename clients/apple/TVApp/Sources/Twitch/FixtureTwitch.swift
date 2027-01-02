// SPDX-License-Identifier: MPL-2.0
// TV-012: made-up Twitch for UI tests (`-fixture-library`): neutral names,
// no network. Signed out until the code «ABCD-1234» was shown for a few
// seconds; `-fixture-twitch-signed-in` starts signed in. The environment
// variable `PA_TWITCH_CLIP` names a video file or an HLS address to play.
import Foundation
import PACore

final class FixtureTwitch: TwitchBrowsing, @unchecked Sendable {
    static let signedInArgument = "-fixture-twitch-signed-in"
    /// As in a store build: nothing plays, the phone is offered.
    static let storeArgument = "-fixture-twitch-store"
    static let clipEnvironment = "PA_TWITCH_CLIP"
    static let shared = FixtureTwitch()

    private let lock = NSLock()
    private var login: String?
    private var polls = 0
    private var favorites: Set<String> = ["sample_streamer", "quiet_builder"]
    let canPlay: Bool

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        login = arguments.contains(Self.signedInArgument) ? "sample_viewer" : nil
        canPlay = !arguments.contains(Self.storeArgument)
    }

    private static func channel(_ id: Int, _ login: String, _ name: String, live: (String, String, UInt64)? = nil) -> TwitchChannel {
        TwitchChannel(
            userId: String(id), login: login, name: name, avatarUrl: nil,
            about: "A made-up channel for tests.", favorite: false,
            stream: live.map {
                TwitchStream(
                    title: $0.0, category: $0.1, viewers: $0.2,
                    startedAtMs: Int64(Date().timeIntervalSince1970 * 1000) - 5_400_000, previewUrl: nil
                )
            }
        )
    }

    private static let all = [
        channel(1, "sample_streamer", "Sample_Streamer", live: ("Evening run through a made-up game, part 12", "Sample Game", 12840)),
        channel(2, "quiet_builder", "Quiet_Builder"),
        channel(3, "example_cook", "Example_Cook", live: ("Soup", "Food & Drink", 310)),
        channel(4, "test_speedrun", "Test_Speedrun", live: ("Any% attempts", "Another Game", 1502)),
        channel(5, "late_reader", "Late_Reader"),
    ]

    private func marked(_ channel: TwitchChannel) -> TwitchChannel {
        var out = channel
        out.favorite = lock.withLock { favorites.contains(channel.login) }
        if account == nil { out.stream = nil }
        return out
    }

    func allowed() throws -> Bool { true }
    var canSignIn: Bool { true }
    var account: String? { lock.withLock { login } }
    func refreshConfig() {}
    func startLogin() throws -> TwitchLogin {
        lock.withLock { polls = 0 }
        return TwitchLogin(userCode: "ABCD-1234", verificationUri: "https://example.com/activate", expiresInSecs: 1800, intervalSecs: 1)
    }

    func pollLogin() throws -> String? {
        lock.withLock {
            polls += 1
            if polls > 4 { login = "sample_viewer" }
            return login
        }
    }

    func cancelLogin() {}
    func signOut() throws { lock.withLock { login = nil } }
    /// The account of another device, for ``takeSharedSignIn()`` (tests).
    var elsewhere: String?
    private var shares = false
    func shareSignIn(with _: LibraryBrowsing) throws { lock.withLock { shares = true } }
    func takeSharedSignIn() throws -> String? {
        lock.withLock {
            if shares, let elsewhere { login = elsewhere }
            return login
        }
    }

    func home() throws -> TwitchHome {
        let signedIn = account != nil
        let list = Self.all.map(marked).filter { signedIn || $0.favorite }
        func viewers(_ channel: TwitchChannel) -> UInt64 { channel.stream?.viewers ?? 0 }
        return TwitchHome(channels: list.sorted { viewers($0) > viewers($1) }, liveKnown: signedIn)
    }

    func channel(name: String) throws -> TwitchChannel? {
        Self.all.first { $0.login == name.lowercased() }.map(marked)
    }

    func search(_ query: String) throws -> [TwitchChannel] {
        Self.all.filter { $0.login.contains(query.lowercased()) }.map(marked)
    }

    func setFavorite(_ channel: TwitchChannel, _ on: Bool) throws {
        lock.withLock {
            if on { favorites.insert(channel.login) } else { favorites.remove(channel.login) }
        }
    }

    func videos(userID: String) throws -> [TwitchVideo] {
        let day: Int64 = 86_400_000, hour: UInt64 = 3_600_000
        return (1 ... 5).map { (n: Int) -> TwitchVideo in
            let published: Int64 = 1_765_000_000_000 - Int64(n) * day
            let position: UInt64 = n == 2 ? hour / 2 : 0
            return TwitchVideo(
                id: "\(userID)0\(n)", title: "Made-up broadcast \(n)", publishedAtMs: published,
                durationMs: UInt64(n) * hour, views: UInt64(1000 * n), thumbnailUrl: nil,
                positionMs: position, watched: n == 4
            )
        }
    }

    func chapters(videoID _: String) throws -> [TwitchChapter] {
        [
            TwitchChapter(title: "Just Chatting", startMs: 0),
            TwitchChapter(title: "Sample Game", startMs: 600_000),
            TwitchChapter(title: "Another Game", startMs: 2_400_000),
        ]
    }

    func play(_: TwitchPlayTarget) throws -> [TwitchQuality] {
        guard canPlay else { throw TwitchError.Unavailable(code: "store_build", details: "") }
        let clip = ProcessInfo.processInfo.environment[Self.clipEnvironment] ?? ""
        let url = clip.hasPrefix("/") ? URL(fileURLWithPath: clip).absoluteString : clip
        return [
            TwitchQuality(name: "1080p60", isSource: true, audioOnly: false, url: url),
            TwitchQuality(name: "720p60", isSource: false, audioOnly: false, url: url),
            TwitchQuality(name: "audio_only", isSource: false, audioOnly: true, url: url),
        ]
    }

    func saveProgress(videoID _: String, positionMs _: UInt64, durationMs _: UInt64) {}
    func liveChat(login _: String, listener: TwitchChatListener) throws -> TwitchChat {
        try TwitchChat.demo(ratePerSecond: 3, listener: listener)
    }

    func videoChat(videoID _: String) throws -> TwitchReplaying { Replay() }

    private struct Replay: TwitchReplaying {
        /// A line every two seconds.
        func lines(atMs: UInt64, windowMs: UInt64) throws -> [TwitchTimedLine] {
            let last = atMs / 2000
            let first = atMs > windowMs ? (atMs - windowMs) / 2000 + 1 : 0
            guard first <= last else { return [] }
            return (first ... last).map { n in
                TwitchTimedLine(atMs: n * 2000, line: TwitchChatLine(
                    id: "line-\(n)", userId: String(n % 7), name: "viewer_\(n % 7)",
                    color: ["#E0A030", "#50B0F0", "#70D070"][Int(n % 3)],
                    parts: [TwitchChatPart(text: "Made-up line \(n) of the recording", emoteUrl: nil)], notice: nil
                ))
            }
        }
    }
}
