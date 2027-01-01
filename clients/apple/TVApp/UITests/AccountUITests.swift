// SPDX-License-Identifier: MPL-2.0
// SYNC-023: the Kinolune+ account with the remote, over a made-up backend
// (`-fixture-account`): signing in with a code, the cloud, deleting.
import XCTest

final class AccountUITests: XCTestCase {
    private let remote = XCUIRemote.shared
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    private func press(_ button: XCUIRemote.Button) {
        remote.press(button)
        Thread.sleep(forTimeInterval: 0.35)
    }

    /// Presses `button` until `target` has the focus.
    private func go(_ button: XCUIRemote.Button, to target: XCUIElement, most: Int = 30) {
        for _ in 0 ..< most where !target.takesFocus(timeout: 1.5) { press(button) }
        XCTAssertTrue(target.takesFocus(timeout: 1.5), app.debugDescription)
    }

    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 1)
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["TV_WALKTHROUGH_DIR"], !dir.isEmpty {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    private func openSettings(_ arguments: [String]) {
        app = XCUIApplication()
        app.launchArguments += ["-fixture-library"] + arguments
        if let args = ProcessInfo.processInfo.environment["TV_WALKTHROUGH_ARGS"], !args.isEmpty {
            app.launchArguments += args.split(separator: " ").map(String.init)
        }
        app.launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        press(.up)
        press(.up)
        for _ in 0 ..< 6 { press(.right) }
        XCTAssertTrue(app.buttons["settings-profile"].waitForExistence(timeout: 10))
    }

    // BUG-712: an empty Home starts with the sign-in; the ways without an
    // account are below it.
    func testSigningInFromAnEmptyHome() {
        app = XCUIApplication()
        app.launchArguments += ["-fixture-library-empty", "-fixture-account"]
        app.launch()
        let apple = app.buttons["home-empty-apple"]
        XCTAssertTrue(apple.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["home-empty-google"].exists)
        XCTAssertLessThan(apple.frame.maxY, app.buttons["home-empty-sources"].frame.minY)
        press(.down)
        go(.left, to: apple, most: 2)
        shot("account-home-empty")
        press(.select)
        XCTAssertTrue(app.staticTexts["account-code"].waitForExistence(timeout: 5))
        press(.menu)
        XCTAssertTrue(apple.waitForExistence(timeout: 5))
    }

    func testSigningInTheCloudAndDeleting() {
        openSettings(["-fixture-account"])
        press(.down)
        // In a tvOS list the cell has the focus, not the button in it. While the
        // list scrolls, a reused cell holds the button of another row for a
        // moment, so the row is found by its label.
        XCTAssertTrue(app.buttons["settings-account"].waitForExistence(timeout: 5))
        let row = NSPredicate(format: "label BEGINSWITH 'Account,' AND hasFocus == true")
        go(.down, to: app.cells.matching(row).firstMatch)
        shot("account-0-settings")
        press(.select)
        XCTAssertTrue(app.staticTexts["screen-account"].waitForExistence(timeout: 10))
        shot("account-1-signed-out")
        go(.right, to: app.buttons["account-google"], most: 2)
        go(.left, to: app.buttons["account-apple"], most: 2)
        press(.select)
        XCTAssertTrue(app.staticTexts["account-code"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["account-code"].label, "ABCD-1234")
        shot("account-2-code")
        XCTAssertTrue(app.staticTexts["account-name"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.staticTexts["account-name"].label, "viewer@example.com")

        // The cloud: off until it is turned on.
        XCTAssertFalse(app.staticTexts["account-cloud-status"].exists)
        let cloud = app.descendants(matching: .any).matching(identifier: "account-cloud").firstMatch
        // BUG-723: the focus is here by itself, not on «Sign out».
        XCTAssertTrue(cloud.takesFocus(timeout: 5), app.debugDescription)
        press(.select)
        let status = app.staticTexts["account-cloud-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        shot("account-3-signed-in")

        // Every button is reached with the arrows.
        go(.down, to: app.buttons["account-sign-out"], most: 3)
        go(.right, to: app.buttons["account-delete"], most: 2)
        press(.select)
        let sure = app.alerts.buttons.firstMatch
        XCTAssertTrue(sure.waitForExistence(timeout: 5))
        shot("account-4-delete")
        go(.right, to: app.alerts.buttons["Delete account"].firstMatch, most: 2)
        press(.select)
        XCTAssertTrue(app.buttons["account-apple"].waitForExistence(timeout: 10))
    }

    /// A build without an account backend: Settings are as before.
    func testNoAccountInAnOrdinaryBuild() {
        openSettings([])
        XCTAssertTrue(app.buttons["settings-profile"].exists)
        XCTAssertFalse(app.buttons["settings-account"].exists)
    }
}
