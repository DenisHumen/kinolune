// SPDX-License-Identifier: MPL-2.0
// TV-008: the setup with the real core over a real network. Skipped unless
// asked for (docs/checks/tvos/TV-008.md): it needs a throwaway SMB server
// (TV_LIVE_SMB, _USER, _PASSWORD) or a made-up phone (TV_LIVE_PHONE, the Rust
// test `live_phone`). Start with an app that has no library.
import XCTest

final class SetupLiveUITests: XCTestCase {
    private let remote = XCUIRemote.shared
    private let environment = ProcessInfo.processInfo.environment
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    private func press(_ button: XCUIRemote.Button) {
        remote.press(button)
        Thread.sleep(forTimeInterval: 0.4)
    }

    private func go(_ button: XCUIRemote.Button, to element: XCUIElement) {
        for _ in 0 ..< 6 where !element.hasFocus {
            press(button)
            Thread.sleep(forTimeInterval: 0.5)
        }
        if !element.hasFocus { shot("live-stuck") }
        XCTAssertTrue(element.takesFocus(), element.identifier)
    }

    private func directory() -> URL? {
        environment["TV_WALKTHROUGH_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 1)
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = directory() {
            try? image.pngRepresentation.write(to: directory.appendingPathComponent(name + ".png"))
        }
    }

    private func openSetup() {
        app = XCUIApplication()
        app.launch()
        let button = app.buttons["home-empty-sources"]
        XCTAssertTrue(button.waitForExistence(timeout: 30))
        press(.down)
        if !button.hasFocus { press(.left) }
        XCTAssertTrue(button.takesFocus())
        press(.select)
        XCTAssertTrue(app.staticTexts["screen-setup"].waitForExistence(timeout: 10))
    }

    private func type(_ text: String, into field: XCUIElement) {
        go(.down, to: field)
        press(.select)
        app.typeText(text)
        press(.menu)
        Thread.sleep(forTimeInterval: 1)
    }

    func testASourceOfARealServer() throws {
        guard let address = environment["TV_LIVE_SMB"], let user = environment["TV_LIVE_SMB_USER"],
              let password = environment["TV_LIVE_SMB_PASSWORD"] else { throw XCTSkip("no TV_LIVE_SMB") }
        openSetup()
        go(.down, to: app.buttons["setup-add-source"])
        press(.select)
        type(address, into: app.textFields["add-address"])
        type(user, into: app.textFields["add-username"])
        type("wrong", into: app.secureTextFields["add-password"])
        let submit = app.buttons["add-submit"]
        go(.down, to: submit)
        press(.select)
        XCTAssertTrue(app.staticTexts["add-error"].waitForExistence(timeout: 40))
        shot("live-01-wrong-password")
        // The form afresh: on tvOS 27.2 XCUITest no longer sees the focus of
        // the button once an error was shown above it.
        press(.menu)
        go(.down, to: app.buttons["setup-add-source"])
        press(.select)
        type(address, into: app.textFields["add-address"])
        type(user, into: app.textFields["add-username"])
        type(password, into: app.secureTextFields["add-password"])
        go(.down, to: submit)
        press(.select)
        XCTAssertTrue(app.staticTexts["fill-report"].waitForExistence(timeout: 90))
        shot("live-02-scanned")
        showHome("live-03-home")
    }

    func testAPhoneOnTheNetwork() throws {
        guard environment["TV_LIVE_PHONE"] != nil, let directory = directory() else { throw XCTSkip("no TV_LIVE_PHONE") }
        openSetup()
        let code = app.staticTexts["setup-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 15))
        let digits = code.label.filter(\.isNumber)
        try digits.write(to: directory.appendingPathComponent("code.txt"), atomically: true, encoding: .utf8)
        let received = app.staticTexts["setup-received"].waitForExistence(timeout: 75)
        if !received { shot("live-no-phone") }
        XCTAssertTrue(received, "code was \(digits), now \(code.exists ? code.label : "gone")")
        shot("live-04-phone-received")
        XCTAssertTrue(app.staticTexts["fill-report"].waitForExistence(timeout: 90))
        shot("live-05-phone-scanned")
        showHome("live-06-phone-home")
    }

    private func showHome(_ name: String) {
        for _ in 0 ..< 3 where !app.staticTexts["screen-home"].exists { press(.menu) }
        app.terminate()
        app.launch()
        Thread.sleep(forTimeInterval: 4)
        shot(name)
        XCTAssertFalse(app.staticTexts["home-empty"].exists)
    }
}
