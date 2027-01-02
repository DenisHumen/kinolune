// SPDX-License-Identifier: MPL-2.0
// TV-009: the player and its OSD with the remote only (XCUIRemote: arrows,
// Select, Play/Pause, Menu — what a Siri Remote and a remote without a
// touchpad both send), over the made-up library. With
// TEST_RUNNER_PA_PLAYER_CLIP=<file> (scripts/make-player-clip.sh: a 20 s
// testsrc clip with 2 audio and 2 subtitle tracks) the clip plays through
// libmpv; without it the simulated engine plays the same timeline.
import XCTest

final class PlayerUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library"] + extra
        if let clip = ProcessInfo.processInfo.environment["PA_PLAYER_CLIP"], !clip.isEmpty {
            app.launchEnvironment["PA_PLAYER_CLIP"] = clip
        }
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func wait(_ element: XCUIElement, _ predicate: String, timeout: TimeInterval = 15) {
        expectation(for: NSPredicate(format: predicate), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    /// Home → the first card of Continue Watching (`card`) → Detail → Play.
    private func play(_ app: XCUIApplication, card: String, rightPresses: Int = 0) {
        XCTAssertTrue(app.buttons[card].waitForExistence(timeout: 20))
        remote.press(.down)
        for _ in 0 ..< rightPresses { remote.press(.right) }
        XCTAssertTrue(app.buttons[card].takesFocus())
        remote.press(.select)
        let play = app.buttons["detail-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        XCTAssertTrue(play.takesFocus())
        remote.press(.select)
    }

    func testOSDPanelsAndScrubbingWithTheRemote() {
        let app = launch()
        play(app, card: "card-m3")

        let surface = app.buttons["player-surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        wait(surface, "value == 'playing'")
        XCTAssertTrue(app.descendants(matching: .any)["player-osd"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["player-title"].label, "Sample Movie 3")
        XCTAssertTrue(app.staticTexts["player-ends-at"].exists)
        shot("osd-playing")

        // Select pauses; the OSD stays with «Paused».
        remote.press(.select)
        wait(surface, "value == 'paused'")
        XCTAssertTrue(app.descendants(matching: .any)["player-paused"].waitForExistence(timeout: 5))
        let elapsed = app.staticTexts["player-elapsed"].label

        // Paused: right moves the scrub head; Menu cancels the scrub.
        remote.press(.right)
        remote.press(.right)
        let scrub = app.staticTexts["player-scrub-time"]
        XCTAssertTrue(scrub.waitForExistence(timeout: 5))
        shot("osd-scrubbing")
        remote.press(.menu)
        XCTAssertFalse(scrub.waitForExistence(timeout: 1))
        XCTAssertEqual(app.staticTexts["player-elapsed"].label, elapsed)

        // Scrub again and jump there with Select.
        remote.press(.right)
        XCTAssertTrue(scrub.waitForExistence(timeout: 5))
        remote.press(.select)
        XCTAssertNotEqual(app.staticTexts["player-elapsed"].label, elapsed)

        // DSN-082: up walks to the buttons, down comes back to the line.
        remote.press(.up)
        let subtitles = app.buttons["player-bar-subtitles"]
        XCTAssertTrue(subtitles.waitForExistence(timeout: 5))
        shot("bar-play")
        remote.press(.right)
        remote.press(.right)
        for _ in 0 ..< 2 where !subtitles.isSelected { remote.press(.right) }
        XCTAssertTrue(subtitles.isSelected)
        shot("bar-subtitles")
        remote.press(.down)

        // Down opens the panel on Info; right moves to Subtitles.
        remote.press(.down)
        XCTAssertTrue(app.descendants(matching: .any)["player-panel"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player-tab-info"].takesFocus())
        shot("panel-info")
        remote.press(.right)
        XCTAssertTrue(app.buttons["player-tab-subtitles"].takesFocus())
        remote.press(.down)
        let off = app.buttons["player-option-sub-off"]
        XCTAssertTrue(off.waitForExistence(timeout: 5))
        // Down lands on the option under the tab; left reaches the first.
        for _ in 0 ..< 4 where !off.hasFocus { remote.press(.left) }
        XCTAssertTrue(off.takesFocus())
        XCTAssertTrue(off.isSelected, "no subtitles at the start")
        let subtitleTracks = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'player-option-sub-' AND NOT identifier BEGINSWITH 'player-option-sub-delay' AND identifier != 'player-option-sub-off'"
        ))
        XCTAssertEqual(subtitleTracks.count, 2, "two subtitle tracks")
        remote.press(.right)
        remote.press(.select)
        wait(subtitleTracks.element(boundBy: 0), "selected == true", timeout: 5)
        XCTAssertFalse(off.isSelected)
        shot("panel-subtitles")

        // Up to the tabs, right to Audio, pick the second track.
        remote.press(.up)
        remote.press(.right)
        XCTAssertTrue(app.buttons["player-tab-audio"].takesFocus())
        remote.press(.down)
        let audioTracks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player-option-audio-'"))
        XCTAssertEqual(audioTracks.count, 2, "two audio tracks")
        XCTAssertTrue(audioTracks.element(boundBy: 0).isSelected)
        for _ in 0 ..< 3 where !audioTracks.element(boundBy: 0).hasFocus { remote.press(.left) }
        XCTAssertTrue(audioTracks.element(boundBy: 0).takesFocus())
        // BUG-734: up from the first track is its own tab, not «Info» above it.
        remote.press(.up)
        XCTAssertTrue(app.buttons["player-tab-audio"].takesFocus())
        XCTAssertEqual(audioTracks.count, 2)
        remote.press(.down)
        for _ in 0 ..< 3 where !audioTracks.element(boundBy: 0).hasFocus { remote.press(.left) }
        XCTAssertTrue(audioTracks.element(boundBy: 0).takesFocus())
        remote.press(.right)
        remote.press(.select)
        wait(audioTracks.element(boundBy: 1), "selected == true", timeout: 5)
        shot("panel-audio")

        // Menu closes the panel; Play/Pause plays again; Menu hides the
        // OSD, then leaves the player.
        remote.press(.menu)
        XCTAssertFalse(app.descendants(matching: .any)["player-panel"].waitForExistence(timeout: 1))
        remote.press(.playPause)
        wait(surface, "value == 'playing'")
        remote.press(.menu)
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
        XCTAssertFalse(surface.exists)
    }

    // BUG-734: a started film can be started over.
    func testAStartedFilmStartsOver() {
        let app = launch(["-fixture-started"])
        XCTAssertTrue(app.buttons["card-m3"].waitForExistence(timeout: 20))
        remote.press(.down)
        XCTAssertTrue(app.buttons["card-m3"].takesFocus())
        remote.press(.select)
        let play = app.buttons["detail-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        XCTAssertTrue(play.takesFocus())
        remote.press(.right)
        XCTAssertTrue(app.buttons["detail-from-beginning"].takesFocus())
        shot("detail-from-beginning")
        remote.press(.select)
        let surface = app.buttons["player-surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        wait(surface, "value == 'playing'")
        remote.press(.playPause)
        wait(surface, "value == 'paused'")
        // It was left at 40 %: 4:00 of the made-up film, 0:08 of the clip.
        let clip = ProcessInfo.processInfo.environment["PA_PLAYER_CLIP"] ?? ""
        XCTAssertLessThan(seconds(app.staticTexts["player-elapsed"].label), clip.isEmpty ? 60 : 8)
    }

    func testEdgeClicksSkipTenSeconds() {
        let app = launch()
        play(app, card: "card-m3")
        let surface = app.buttons["player-surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        wait(surface, "value == 'playing'")
        // Pause to read a stable time, then play and click the right edge.
        remote.press(.playPause)
        wait(surface, "value == 'paused'")
        let before = seconds(app.staticTexts["player-elapsed"].label)
        remote.press(.playPause)
        wait(surface, "value == 'playing'")
        remote.press(.right)
        let after = seconds(app.staticTexts["player-elapsed"].label)
        XCTAssertGreaterThanOrEqual(after - before, 9, "Skip Mode jumps 10 s forward")
        remote.press(.left)
        let back = seconds(app.staticTexts["player-elapsed"].label)
        XCTAssertLessThan(back, after)
    }

    func testSkipIntroAndNextUp() {
        let app = launch()
        // Continue Watching: the movie, then the next episode of Show 1.
        play(app, card: "card-e112", rightPresses: 1)
        let surface = app.buttons["player-surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["player-subheading"].label.contains("E2"))

        // The intro (2–8 s of the clip): Select skips it.
        let skip = app.descendants(matching: .any)["player-skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 15))
        shot("skip-intro")
        remote.press(.select)
        XCTAssertFalse(skip.waitForExistence(timeout: 2))
        XCTAssertEqual(surface.value as? String, "playing")

        // Credits (16 s) with a next episode: Next Up; Select plays it.
        let upNext = app.descendants(matching: .any)["player-up-next"]
        XCTAssertTrue(upNext.waitForExistence(timeout: 20))
        shot("up-next")
        remote.press(.select)
        let sub = app.staticTexts["player-subheading"]
        wait(sub, "label CONTAINS 'E3'", timeout: 20)
    }

    func testAMissingSourcePasswordIsAskedFirst() {
        let app = launch([ "-fixture-source-password"])
        play(app, card: "card-m3")
        let sheet = app.descendants(matching: .any)["source-password"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["source-password-title"].label.contains("Fixture NAS"))
        shot("source-password")
        let field = app.secureTextFields["source-password-field"]
        XCTAssertTrue(field.takesFocus())
        // Select opens the tvOS keyboard; type and confirm.
        remote.press(.select)
        app.typeText("fixture-only")
        app.typeText("\n")
        if app.buttons["source-password-save"].waitForExistence(timeout: 3) {
            for _ in 0 ..< 4 where !app.buttons["source-password-save"].hasFocus {
                remote.press(.down)
            }
            remote.press(.select)
        }
        let surface = app.buttons["player-surface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        wait(surface, "value == 'playing'")
    }

    /// "1:05" → 65.
    private func seconds(_ clock: String) -> Int {
        clock.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }
}
