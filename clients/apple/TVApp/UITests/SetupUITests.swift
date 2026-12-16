// SPDX-License-Identifier: MPL-2.0
// TV-008: from an empty Home to a filled library, over FixtureSetup: no
// network, the «phone» is made up.
import XCTest

final class SetupUITests: XCTestCase {
    private let remote = XCUIRemote.shared
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments += ["-fixture-library", "-fixture-library-empty"] + extra
        let environment = ProcessInfo.processInfo.environment
        if let args = environment["TV_WALKTHROUGH_ARGS"], !args.isEmpty {
            app.launchArguments += args.split(separator: " ").map(String.init)
        }
        app.launch()
        let button = app.buttons["home-empty-sources"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        for _ in 0 ..< 4 where !button.hasFocus { press(.down) }
        XCTAssertTrue(button.hasFocus, focused())
        press(.select)
        XCTAssertTrue(app.staticTexts["screen-setup"].waitForExistence(timeout: 10))
    }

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

    func testAPhoneSetsUpTheTV() {
        launch(["-fixture-phone"])
        XCTAssertTrue(app.staticTexts["setup-code"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["setup-code"].label.contains("123 456"))
        shot("01-setup-code", settle: 0.5)
        XCTAssertTrue(app.staticTexts["setup-received"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["fill-progress"].exists)
        shot("02-setup-received")
        let done = app.buttons["setup-done"]
        for _ in 0 ..< 4 where !done.hasFocus { press(.up) }
        for _ in 0 ..< 3 where !done.hasFocus { press(.down) }
        XCTAssertTrue(done.hasFocus, focused())
        press(.select)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))
    }

    func testASourceIsAddedOnTheTV() {
        launch()
        let manual = app.buttons["setup-add-source"]
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 where !manual.hasFocus { press(.down) }
        XCTAssertTrue(manual.hasFocus, focused())
        press(.select)
        XCTAssertTrue(app.staticTexts["screen-add-source"].waitForExistence(timeout: 10))
        shot("03-add-source")
        let address = app.textFields["add-address"]
        for _ in 0 ..< 3 where !address.hasFocus { press(.down) }
        XCTAssertTrue(address.hasFocus, focused())
        press(.select)
        app.typeText("nas.local\n")
        Thread.sleep(forTimeInterval: 1)
        // Only a server: its folders are offered.
        let submit = app.buttons["add-submit"]
        for _ in 0 ..< 6 where !submit.hasFocus { press(.down) }
        XCTAssertTrue(submit.hasFocus, focused())
        press(.select)
        let share = app.buttons["add-share-Movies"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        shot("04-add-source-shares")
        press(.right)
        for _ in 0 ..< 4 where !share.hasFocus { press(.up) }
        XCTAssertTrue(share.hasFocus, focused())
        press(.select)
        XCTAssertEqual(address.value as? String, "nas.local/Movies")
        press(.left)
        for _ in 0 ..< 6 where !submit.hasFocus { press(.down) }
        XCTAssertTrue(submit.hasFocus, focused())
        press(.select)
        // Back on the setup, where the files are being read.
        XCTAssertTrue(app.staticTexts["fill-progress"].waitForExistence(timeout: 10))
        shot("05-reading-files", settle: 2.5)
        XCTAssertTrue(app.staticTexts["fill-report"].waitForExistence(timeout: 20))
    }
}
