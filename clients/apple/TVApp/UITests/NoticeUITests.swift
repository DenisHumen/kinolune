// SPDX-License-Identifier: MPL-2.0
// TV-014: a banner comes over the screen, leaves the focus where it was and
// goes by itself.
import XCTest

final class NoticeUITests: XCTestCase {
    func testABannerShowsAndHides() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library", "-fixture-notices"]
        let environment = ProcessInfo.processInfo.environment
        if let args = environment["TV_WALKTHROUGH_ARGS"], !args.isEmpty {
            app.launchArguments += args.split(separator: " ").map(String.init)
        }
        app.launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        let hasFocus = NSPredicate(format: "hasFocus == true")
        let focused = { app.descendants(matching: .any).matching(hasFocus).firstMatch.identifier }
        let before = focused()
        let banner = app.descendants(matching: .any)["notice"]
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 1)
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = environment["TV_WALKTHROUGH_DIR"], !dir.isEmpty {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("01-notice.png"))
        }
        let first = banner.label
        XCTAssertEqual(focused(), before)
        // The remote still moves the screen under it.
        XCUIRemote.shared.press(.right)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertNotEqual(focused(), "notice")
        // The second one follows, then nothing is left.
        let second = NSPredicate { _, _ in banner.exists && banner.label != first }
        expectation(for: second, evaluatedWith: nil)
        waitForExpectations(timeout: 20)
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: banner)
        waitForExpectations(timeout: 20)
    }
}
