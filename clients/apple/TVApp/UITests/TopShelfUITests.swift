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

    private func open(_ link: String, in app: XCUIApplication) throws {
        app.open(try XCTUnwrap(URL(string: link)))
    }

    func testALinkOpensThePageAndAPlayLinkThePlayer() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["card-m3"].waitForExistence(timeout: 20))
        try open("kinolune-tv://item/m5", in: app)
        let title = app.staticTexts["detail-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "Sample Movie 5")

        // A page opened by a link leaves the focus in the tab bar.
        remote.press(.down)
        XCTAssertTrue(app.buttons["detail-play"].hasFocus)

        // From a page, with its player open: the link wins.
        remote.press(.select)
        let surface = app.buttons["player-surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        try open("kinolune-tv://play/m3", in: app)
        let playing = app.staticTexts["player-title"]
        let third = expectation(for: NSPredicate(format: "label == 'Sample Movie 3'"), evaluatedWith: playing)
        wait(for: [third], timeout: 20)

        // Back from the player: Home with Continue Watching.
        for _ in 0 ..< 3 where !app.buttons["card-m3"].exists {
            remote.press(.menu)
            _ = app.buttons["card-m3"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.buttons["card-m3"].exists)
    }

    /// BUG-164: the app is not running: the system starts it with the link.
    func testALinkThatStartsTheAppOpensThePage() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library"]
        app.terminate()
        try open("kinolune-tv://item/m5", in: app)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 20))
    }

    func testALinkWaitsForAppLock() throws {
        let app = launch(["-fixture-profiles", "-fixture-app-lock"])
        XCTAssertTrue(app.otherElements["pin-pad"].waitForExistence(timeout: 20))
        try open("kinolune-tv://play/m3", in: app)
        XCTAssertFalse(app.buttons["player-surface"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.otherElements["pin-pad"].exists)
    }
}
