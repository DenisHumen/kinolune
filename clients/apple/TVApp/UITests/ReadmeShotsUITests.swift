// SPDX-License-Identifier: MPL-2.0
// DOC-014: the Apple TV screenshots of the README, taken with the remote on
// the open films of ``DemoFilms``. Skipped unless the test runner gets
// TV_README_DIR (where to write) and TV_DEMO_FILMS (the pictures);
// scripts/readme-shots.sh passes both.
import XCTest

final class ReadmeShotsUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1) {
        for _ in 0 ..< times {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.6)
        }
    }

    func testReadmeScreens() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["TV_README_DIR"], let films = environment["TV_DEMO_FILMS"] else {
            throw XCTSkip("set TEST_RUNNER_TV_README_DIR and TEST_RUNNER_TV_DEMO_FILMS")
        }
        let dir = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func shot(_ name: String, settle: TimeInterval = 3) throws {
            Thread.sleep(forTimeInterval: settle)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("tv-\(name).png"))
        }
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library", "-demo-films", films, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["PA_PLAYER_CLIP"] = environment["PA_PLAYER_CLIP"]
        app.launch()

        // Home with the first card of Continue Watching.
        XCTAssertTrue(app.buttons["card-m1"].firstMatch.waitForExistence(timeout: 30))
        press(.down)
        try shot("home", settle: 5)

        // The page of the film, then its player with the panel.
        press(.select)
        let play = app.buttons["detail-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        try shot("movie-detail", settle: 4)
        press(.select)
        XCTAssertTrue(app.buttons["player-surface"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.descendants(matching: .any)["player-osd"].waitForExistence(timeout: 10))
        press(.select)
        try shot("player", settle: 2)
        // The first Menu may only close the panel.
        press(.menu)
        if !play.waitForExistence(timeout: 3) { press(.menu) }

        // The show, second in Continue Watching.
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        press(.menu)
        press(.right)
        press(.select)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
        try shot("episode", settle: 4)
    }
}
