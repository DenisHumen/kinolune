// SPDX-License-Identifier: MPL-2.0
// TV-012: the Twitch tab over the made-up channels of FixtureTwitch, never
// on the network: the code for the phone, who is live, a channel, a stream
// and a recording with chat, the card «Reply on your phone». The picture is
// a local file (TV_TWITCH_CLIP), else the player has nothing to show.
import XCTest

final class TwitchUITests: XCTestCase {
    private let remote = XCUIRemote.shared
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments += ["-fixture-library"] + extra
        let environment = ProcessInfo.processInfo.environment
        if let args = environment["TV_WALKTHROUGH_ARGS"], !args.isEmpty {
            app.launchArguments += args.split(separator: " ").map(String.init)
        }
        app.launchEnvironment["PA_TWITCH_CLIP"] = environment["TV_TWITCH_CLIP"]
        app.launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        press(.up, 2)
        press(.right, 3)
        XCTAssertTrue(app.staticTexts["screen-twitch"].waitForExistence(timeout: 10))
    }

    private var hasClip: Bool { !(ProcessInfo.processInfo.environment["TV_TWITCH_CLIP"] ?? "").isEmpty }

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1) {
        for _ in 0 ..< times {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.35)
        }
    }

    private func shot(_ name: String, settle: TimeInterval = 1) {
        Thread.sleep(forTimeInterval: settle)
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["TV_WALKTHROUGH_DIR"], !dir.isEmpty {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    private func focused() -> String {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return element.exists ? "focus: \(element.identifier) «\(element.label)»" : "no focus"
    }

    /// The first live card, from the tab bar.
    private func openFirstLive() {
        let card = app.buttons["live-card-sample_streamer"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        for _ in 0 ..< 4 where !focused().contains("live-card-") { press(.down) }
        for _ in 0 ..< 3 where !card.hasFocus { press(.left) }
        press(.select)
        XCTAssertTrue(app.staticTexts["twitch-channel-title"].waitForExistence(timeout: 10), focused())
    }

    func testSignInWithThePhoneShowsWhoIsLive() {
        launch()
        XCTAssertTrue(app.staticTexts["twitch-signed-out"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["channel-card-quiet_builder"].exists)
        shot("twitch-signed-out")
        press(.down)
        for _ in 0 ..< 3 where !app.buttons["twitch-sign-in"].hasFocus {
            press(app.buttons["twitch-search"].hasFocus ? .right : .left)
        }
        XCTAssertTrue(app.buttons["twitch-sign-in"].takesFocus(), focused())
        press(.select)
        let code = app.staticTexts["twitch-login-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertEqual(code.label, "ABCD-1234")
        shot("twitch-login", settle: 0.5)
        // Confirmed on the phone: the screen goes on by itself.
        XCTAssertTrue(app.buttons["live-card-sample_streamer"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["twitch-sign-in"].exists)
        shot("twitch-live")
    }

    func testAStreamWithChatAndTheCardForThePhone() throws {
        try XCTSkipUnless(hasClip, "TEST_RUNNER_TV_TWITCH_CLIP names no file")
        launch(["-fixture-twitch-signed-in"])
        openFirstLive()
        shot("twitch-channel")
        XCTAssertTrue(app.buttons["twitch-watch"].takesFocus(), focused())
        press(.select)
        let play = app.buttons["twitch-control-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 15), app.debugDescription)
        shot("twitch-player", settle: 3)
        press(.right, 3)
        XCTAssertTrue(app.buttons["twitch-control-phone"].takesFocus(), focused())
        press(.select)
        XCTAssertTrue(app.buttons["twitch-phone-done"].waitForExistence(timeout: 5))
        shot("twitch-phone")
        press(.menu)
        XCTAssertFalse(app.buttons["twitch-phone-done"].waitForExistence(timeout: 1))
        // The controls leave by themselves, any press brings them back.
        XCTAssertTrue(app.buttons["twitch-surface"].waitForExistence(timeout: 12))
        shot("twitch-player-clean", settle: 2)
        press(.up)
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        press(.menu, 2)
        XCTAssertTrue(app.staticTexts["twitch-channel-title"].waitForExistence(timeout: 10), focused())
    }

    func testARecordingWithChaptersAndItsChat() throws {
        try XCTSkipUnless(hasClip, "TEST_RUNNER_TV_TWITCH_CLIP names no file")
        launch(["-fixture-twitch-signed-in"])
        openFirstLive()
        XCTAssertTrue(app.buttons["twitch-video-101"].waitForExistence(timeout: 10))
        press(.down)
        for _ in 0 ..< 4 where !app.buttons["twitch-video-101"].hasFocus { press(.left) }
        press(.select)
        XCTAssertTrue(app.buttons["twitch-control-forward"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["twitch-player-category"].label, "Just Chatting")
        shot("twitch-recording", settle: 2)
    }

    func testAStoreBuildOffersThePhone() {
        launch(["-fixture-twitch-signed-in", "-fixture-twitch-store"])
        openFirstLive()
        press(.select)
        XCTAssertTrue(app.staticTexts["twitch-player-error"].waitForExistence(timeout: 10))
        shot("twitch-store")
        XCTAssertTrue(app.buttons["twitch-player-back"].takesFocus(), focused())
        press(.select)
        XCTAssertTrue(app.staticTexts["twitch-channel-title"].waitForExistence(timeout: 10))
    }
}
