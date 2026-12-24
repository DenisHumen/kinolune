// SPDX-License-Identifier: MPL-2.0
// TV-010: links of the Top Shelf cards in the running app, over the made-up
// library: the page, the player, and a link that waits behind a PIN.
import XCTest

final class TopShelfUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library"] + extra
        app.launch()
        return app
    }

    /// The system opens a link in the running app, as it does for a card of
    /// the Top Shelf. BUG-164: not `XCUIApplication.open`, which with
    /// Xcode 16 starts the app again without the link. The first time the
    /// system asks whether another program (here the test) may:
    /// «Open in “Kinolune”?», with the focus on Open. Waits for that or for
    /// `arrived`: the player hides its title after a few seconds.
    private func open(_ link: String, until arrived: () -> Bool = { false }) throws {
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: link)))
        let board = XCUIApplication(bundleIdentifier: "com.apple.PineBoard")
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline, !arrived() {
            if board.buttons["Open"].exists {
                remote.press(.select)
                return
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    func testALinkOpensThePageAndAPlayLinkThePlayer() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["card-m3"].waitForExistence(timeout: 20))
        let title = app.staticTexts["detail-title"]
        try open("kinolune-tv://item/m5") { title.exists }
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "Sample Movie 5")

        // A page opened by a link leaves the focus in the tab bar.
        remote.press(.down)
        XCTAssertTrue(app.buttons["detail-play"].takesFocus())

        // From a page, with its player open: the link wins.
        remote.press(.select)
        let surface = app.buttons["player-surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        let playing = app.staticTexts["player-title"]
        try open("kinolune-tv://play/m3") { playing.exists && playing.label == "Sample Movie 3" }
        let third = expectation(for: NSPredicate(format: "label == 'Sample Movie 3'"), evaluatedWith: playing)
        wait(for: [third], timeout: 20)

        // Back from the player: Home with Continue Watching.
        for _ in 0 ..< 3 where !app.buttons["card-m3"].exists {
            remote.press(.menu)
            _ = app.buttons["card-m3"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.buttons["card-m3"].exists)
    }

    /// BUG-261: a card opens its page also while Now Playing is up.
    func testALinkClosesNowPlaying() throws {
        let app = launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        // To the Music tab, down to its pills, the first of them, the first
        // album, Play (as MusicUITests does).
        let way: [XCUIRemote.Button] = [.up, .up, .right, .right, .right, .right, .down, .left, .left, .left, .down, .select]
        for button in way {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.35)
        }
        XCTAssertTrue(app.buttons["music-play"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["music-play"].takesFocus())
        remote.press(.select)
        let music = app.staticTexts["now-playing-title"]
        XCTAssertTrue(music.waitForExistence(timeout: 10))

        let title = app.staticTexts["detail-title"]
        try open("kinolune-tv://item/m5") { title.exists }
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "Sample Movie 5")
        XCTAssertFalse(music.exists)
    }

    /// BUG-164: the app is not running: it starts with the link.
    func testALinkThatStartsTheAppOpensThePage() throws {
        #if compiler(>=6.2)
        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library"]
        app.terminate()
        app.open(try XCTUnwrap(URL(string: "kinolune-tv://item/m5")))
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 20))
        #else
        // Opened by the system the app would start without its arguments.
        throw XCTSkip("XCTest of Xcode 16 does not start the app with a link")
        #endif
    }

    func testALinkWaitsForAppLock() throws {
        let app = launch(["-fixture-profiles", "-fixture-app-lock"])
        XCTAssertTrue(app.otherElements["pin-pad"].waitForExistence(timeout: 20))
        try open("kinolune-tv://play/m3")
        XCTAssertFalse(app.buttons["player-surface"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.otherElements["pin-pad"].exists)
    }
}
