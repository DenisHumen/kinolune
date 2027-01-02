// SPDX-License-Identifier: MPL-2.0
// TV-012: the Twitch section without the network: the sign-in with a code,
// chat moderation, readable colours of the chat.
import AVFoundation
import PACore
import SwiftUI
import XCTest
@testable import TVApp

@MainActor
final class TwitchModelTests: XCTestCase {
    private func line(_ id: String, user: String = "1") -> TwitchChatEvent {
        .line(line: TwitchChatLine(
            id: id, userId: user, name: "viewer", color: nil,
            parts: [TwitchChatPart(text: "hi", emoteUrl: nil)], notice: nil
        ))
    }

    func testTheCodeSignsInAndShowsWhoIsLive() async throws {
        let twitch = TwitchModel { FixtureTwitch(arguments: []) }
        await twitch.refresh()
        XCTAssertNil(twitch.account)
        XCTAssertFalse(twitch.liveKnown)
        XCTAssertTrue(twitch.live.isEmpty)
        XCTAssertEqual(twitch.channels.count, 2)
        twitch.startLogin()
        for _ in 0 ..< 150 where twitch.account == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(twitch.account, "sample_viewer")
        XCTAssertEqual(twitch.login, .idle)
        XCTAssertEqual(twitch.live.map(\.login), ["sample_streamer", "test_speedrun", "example_cook"])
        await twitch.signOut()
        XCTAssertNil(twitch.account)
    }

    func testACancelledSignInAsksNoMore() async throws {
        let twitch = TwitchModel { FixtureTwitch(arguments: []) }
        twitch.startLogin()
        for _ in 0 ..< 50 {
            if case .waiting = twitch.login { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        twitch.cancelLogin()
        try await Task.sleep(for: .seconds(6))
        XCTAssertEqual(twitch.login, .idle)
        XCTAssertNil(twitch.account)
    }

    /// BUG-908: the sign-in made on the phone is there without a code.
    func testTheSignInOfAnotherDeviceIsTaken() async throws {
        let fixture = FixtureTwitch(arguments: [])
        let twitch = TwitchModel { fixture }
        fixture.elsewhere = "sample_viewer"
        await twitch.takeShared()
        XCTAssertNil(twitch.account, "the library is not open yet")
        await twitch.share(with: FixtureLibrary(empty: true))
        XCTAssertEqual(twitch.account, "sample_viewer")
        XCTAssertEqual(twitch.live.count, 3)
        fixture.elsewhere = nil
        await twitch.signOut()
        await twitch.takeShared()
        XCTAssertNil(twitch.account)
    }

    func testModeratorsCleanTheChat() {
        let chat = TwitchChatModel()
        chat.apply([.connected(connected: true), line("a"), line("b", user: "2"), line("c", user: "2"), line("d")])
        XCTAssertTrue(chat.connected)
        chat.apply([.removed(id: "a")])
        XCTAssertEqual(chat.lines.map(\.id), ["b", "c", "d"])
        chat.apply([.userRemoved(userId: "2")])
        XCTAssertEqual(chat.lines.map(\.id), ["d"])
        chat.apply((0 ..< 200).map { line("n\($0)") })
        XCTAssertEqual(chat.lines.count, TwitchChatModel.limit)
        XCTAssertEqual(chat.lines.last?.id, "n199")
        chat.apply([.cleared])
        XCTAssertTrue(chat.lines.isEmpty)
    }

    /// The TV button before Twitch answered: nothing plays under the Home
    /// Screen.
    func testABroadcastOpenedInTheBackgroundIsPaused() async throws {
        let twitch = FixtureTwitch(arguments: [])
        let channel = try XCTUnwrap(twitch.channel(name: "sample_streamer"))
        let model = TwitchPlayerModel(target: .live(channel), twitch: twitch)
        XCTAssertEqual(model.phase, .opening)
        model.enterBackground()
        await model.start()
        XCTAssertEqual(model.phase, .playing)
        XCTAssertTrue(model.paused)
        // Other apps stop once it plays (BUG-264).
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        model.togglePause()
        XCTAssertFalse(model.paused)
        XCTAssertEqual(session.category, .playback)
        XCTAssertFalse(session.categoryOptions.contains(.mixWithOthers))
        model.stop()
    }

    func testTheWordsOfTheCoreAreNotShown() {
        XCTAssertEqual(TwitchError.message(TwitchError.Failed(details: "raw words")), "That did not work. Try again.")
    }

    func testDarkNamesAreLightened() throws {
        XCTAssertNil(Color(chatHex: nil))
        XCTAssertNil(Color(chatHex: "#12"))
        let dark = try XCTUnwrap(Color(chatHex: "#000080"))
        var white: CGFloat = 0
        UIColor(dark).getWhite(&white, alpha: nil)
        XCTAssertGreaterThan(white, 0.35)
    }
}
