// SPDX-License-Identifier: MPL-2.0
// TV-007: a manual-QA walk through the app with the Siri Remote on the
// library that is in the simulator's app container (for example a copy of
// a real library put there by hand). Skipped unless the test runner gets
// TV_WALKTHROUGH_DIR (pass `TEST_RUNNER_TV_WALKTHROUGH_DIR=<dir>` to
// xcodebuild); screenshots of every screen are written to that directory.
// DSN-030: TV_WALKTHROUGH_ARGS (`TEST_RUNNER_TV_WALKTHROUGH_ARGS`) adds launch
// arguments, e.g. `-fixture-library` for the screenshots of Apple CI.
import XCTest

final class TVWalkthroughUITests: XCTestCase {
    private var outDir: URL?
    private var step = 0
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["TV_WALKTHROUGH_DIR"], !dir.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_TV_WALKTHROUGH_DIR to walk the app on its own library")
        }
        outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir!, withIntermediateDirectories: true)
        continueAfterFailure = true
    }

    private func shot(_ name: String, settle: TimeInterval = 2.5) {
        // Posters come over the network: give them a moment.
        Thread.sleep(forTimeInterval: settle)
        step += 1
        let data = XCUIScreen.main.screenshot().pngRepresentation
        let file = outDir!.appendingPathComponent(String(format: "%02d-%@.png", step, name))
        try? data.write(to: file)
    }

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1) {
        for _ in 0 ..< times {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    private func focusedLabel(_ app: XCUIApplication) -> String {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? "\(focused.identifier) «\(focused.label)»" : "none"
    }

    func testWalkThroughEveryScreen() {
        let app = XCUIApplication()
        if let args = ProcessInfo.processInfo.environment["TV_WALKTHROUGH_ARGS"], !args.isEmpty {
            app.launchArguments += args.split(separator: " ").map(String.init)
        }
        app.launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 30))
        shot("home", settle: 5)

        // Home: first row, open the first card.
        press(.down)
        print("WALK home focus: \(focusedLabel(app))")
        shot("home-focus")
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        shot("detail-from-continue", settle: 4)
        press(.menu)

        // Home: the next rows.
        press(.down)
        print("WALK home row 2 focus: \(focusedLabel(app))")
        shot("home-row-2")
        press(.down)
        print("WALK home row 3 focus: \(focusedLabel(app))")
        shot("home-row-3")
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        shot("detail-from-recent-show", settle: 4)
        press(.down)
        print("WALK show detail focus after down: \(focusedLabel(app))")
        press(.right)
        shot("detail-show-next-season")
        press(.menu)

        // Movies grid.
        press(.menu)
        press(.up, 4)
        press(.right)
        _ = app.staticTexts["screen-movies"].waitForExistence(timeout: 10)
        shot("movies", settle: 4)
        press(.down)
        print("WALK movies focus: \(focusedLabel(app))")
        press(.down, 3)
        shot("movies-scrolled", settle: 3)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        shot("detail-movie", settle: 4)
        press(.menu)

        // TV Shows grid.
        press(.up, 6)
        press(.right)
        _ = app.staticTexts["screen-tv-shows"].waitForExistence(timeout: 10)
        shot("tv-shows", settle: 4)
        press(.down)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        shot("detail-show", settle: 4)
        press(.down, 2)
        print("WALK show episodes focus: \(focusedLabel(app))")
        shot("detail-show-episodes")
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        shot("detail-episode", settle: 3)
        press(.select)
        shot("play-note")
        press(.select)
        press(.menu)
        press(.menu)

        // The other tabs.
        press(.up, 6)
        for name in ["twitch", "music", "search", "settings"] {
            press(.right)
            shot("tab-" + name, settle: 2)
        }
    }
}
