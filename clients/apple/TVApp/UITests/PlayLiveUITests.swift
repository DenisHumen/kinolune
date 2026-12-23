// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-003: films of a real SMB server in the three engines. Skipped
// unless asked for (docs/checks/tvos/PLAY-APL-003.md): it needs a throwaway
// server (TV_LIVE_SMB, _USER, _PASSWORD) with «Amber Harbour (2021).mkv» and
// «Cobalt Garden (2022).mp4» (HDR10), two minutes each or longer, and
// an app that has that source already (SetupLiveUITests/testASourceOfARealServer).
import XCTest

final class PlayLiveUITests: XCTestCase {
    private let remote = XCUIRemote.shared
    private let environment = ProcessInfo.processInfo.environment

    override func setUpWithError() throws {
        continueAfterFailure = false
        if environment["TV_LIVE_SMB"] == nil { throw XCTSkip("no TV_LIVE_SMB") }
    }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = environment["TV_WALKTHROUGH_DIR"], !directory.isEmpty {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
    }

    /// From Home to the film, then to the player: it plays on, jumps and
    /// goes on after the jump.
    private func plays(_ title: String, _ name: String, ownEngine: Bool = false) {
        let app = XCUIApplication()
        app.launchArguments = ["-player_own_engine", ownEngine ? "YES" : "NO"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'card-' AND label CONTAINS %@", title
        )).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        // Row by row: «Continue Watching» comes first once a film was begun.
        let row = [XCUIRemote.Button.down, .right, .right, .left, .left]
        for direction in row + row + row where !card.hasFocus {
            remote.press(direction)
            Thread.sleep(forTimeInterval: 0.5)
        }
        if !card.hasFocus { shot(name + "-stuck") }
        XCTAssertTrue(card.takesFocus(), title)
        remote.press(.select)
        let play = app.buttons["detail-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        XCTAssertTrue(play.takesFocus())
        remote.press(.select)

        let surface = app.buttons["player-surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 30))
        expectation(for: NSPredicate(format: "value == 'playing'"), evaluatedWith: surface)
        waitForExpectations(timeout: 30)
        Thread.sleep(forTimeInterval: 3)
        remote.press(.select)
        let elapsed = app.staticTexts["player-elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 5))
        let before = elapsed.label
        XCTAssertFalse(["0:00", "00:00"].contains(before), before)
        shot(name + "-1")
        // Forward while paused, there with Select, then on.
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["player-scrub-time"].waitForExistence(timeout: 5))
        remote.press(.select)
        Thread.sleep(forTimeInterval: 1)
        if surface.value as? String != "playing" { remote.press(.playPause) }
        Thread.sleep(forTimeInterval: 3)
        remote.press(.select)
        XCTAssertTrue(elapsed.waitForExistence(timeout: 5))
        XCTAssertNotEqual(elapsed.label, before)
        shot(name + "-2")
        XCTAssertFalse(app.staticTexts["player-error"].exists)
        app.terminate()
    }

    func testLibmpv() { plays("Amber Harbour", "smb-mpv") }

    func testTheSystemPlayer() { plays("Cobalt Garden", "smb-avplayer") }

    func testOurEngine() { plays("Amber Harbour", "smb-own", ownEngine: true) }
}
