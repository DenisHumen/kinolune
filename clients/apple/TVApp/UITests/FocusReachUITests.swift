// SPDX-License-Identifier: MPL-2.0
// BUG-206 on Apple TV: every button of a show, a movie and an episode page
// is reached with the arrows of the remote. BUG-205 on Apple TV: the focus
// lifts only the still; the cards beside it and the row stay where they are.
// Over the made-up library (`-fixture-library`).
import XCTest

final class FocusReachUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
    }

    func testEveryButtonOfAShowIsReached() {
        let app = openShow()
        walk(app, page: "show")
    }

    func testEveryButtonOfAnEpisodeIsReached() {
        let app = openShow()
        remote.press(.down)
        waitForFocus(app.buttons["season-tab-1"])
        remote.press(.down)
        waitForFocus(app.buttons["card-e111"])
        remote.press(.select)
        XCTAssertTrue(app.buttons["detail-go-to-show"].waitForExistence(timeout: 10))
        waitForFocus(app.buttons["detail-play"])
        walk(app, page: "episode")
    }

    func testEveryButtonOfAMovieIsReached() {
        let app = launch()
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["screen-movies"].waitForExistence(timeout: 10))
        remote.press(.down)
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-' AND hasFocus == true"))
        XCTAssertTrue(card.firstMatch.waitForExistence(timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
        waitForFocus(app.buttons["detail-play"])
        walk(app, page: "movie")
    }

    func testFocusLiftsOnlyTheStillOfAnEpisode() {
        let app = openShow()
        let neighbour = app.buttons["card-e112"]
        XCTAssertTrue(neighbour.waitForExistence(timeout: 5))
        // The tabs first: coming down to them may move the page.
        remote.press(.down)
        waitForFocus(app.buttons["season-tab-1"])
        settle()
        let before = neighbour.frame
        attach("episode-row-idle")

        remote.press(.down)
        waitForFocus(app.buttons["card-e111"])
        settle()
        let after = neighbour.frame
        attach("episode-row-focused")
        XCTAssertEqual(after.width, before.width, accuracy: 1)
        XCTAssertEqual(after.height, before.height, accuracy: 1)
        XCTAssertEqual(after.minX, before.minX, accuracy: 1)
        // 16:9 still: no plate under it that would make the card taller.
        XCTAssertEqual(after.height, after.width * 9 / 16, accuracy: 2)
    }

    // MARK: Walk

    /// Buttons of the page itself (not the tab bar).
    private func pageButtons(_ app: XCUIApplication) -> Set<String> {
        let match = NSPredicate(
            format: "(identifier BEGINSWITH 'detail-' OR identifier BEGINSWITH 'season-tab-' "
                + "OR identifier BEGINSWITH 'card-') AND isEnabled == true"
        )
        return Set(app.buttons.matching(match).allElementsBoundByIndex.map(\.identifier))
    }

    private func focused(_ app: XCUIApplication) -> String {
        let button = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        if button.exists { return button.identifier }
        // A button with a menu has its focus on a part of it (TV-024).
        let more = app.buttons["detail-more-actions"]
        let part = more.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return more.exists && part.exists ? more.identifier : ""
    }

    /// From Play to the top of the page, then row by row to its bottom, each
    /// row from end to end. What the arrows never focus is a dead button.
    private func walk(_ app: XCUIApplication, page: String) {
        let expected = pageButtons(app)
        XCTAssertFalse(expected.isEmpty)
        var reached: Set<String> = [focused(app)]

        /// Presses until the focus stops or leaves the page.
        func sweep(_ direction: XCUIRemote.Button) {
            for _ in 0 ..< expected.count + 2 {
                let from = focused(app)
                remote.press(direction)
                Thread.sleep(forTimeInterval: 0.35)
                let now = focused(app)
                guard now != from, !now.isEmpty else { return }
                reached.insert(now)
            }
        }

        while true {
            let from = focused(app)
            remote.press(.up)
            Thread.sleep(forTimeInterval: 0.35)
            let now = focused(app)
            if now == from || !expected.contains(now) {
                if now != from { remote.press(.down) }
                break
            }
            reached.insert(now)
        }
        for _ in 0 ..< 6 {
            sweep(.left)
            sweep(.right)
            let from = focused(app)
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.35)
            let now = focused(app)
            if now == from { break }
            reached.insert(now)
        }
        attach("walk-\(page)-end")
        // Moving along the season tabs changes the episodes on the page.
        let missed = expected.subtracting(reached).filter { !$0.hasPrefix("card-") || app.buttons[$0].exists }
        XCTAssertTrue(missed.isEmpty, "\(page): not reached with the arrows: \(missed.sorted()), reached: \(reached.sorted())")
    }

    // MARK: Helpers

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library"]
        app.launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 30))
        remote.press(.up)
        remote.press(.up)
        return app
    }

    private func openShow() -> XCUIApplication {
        let app = launch()
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["screen-tv-shows"].waitForExistence(timeout: 10))
        remote.press(.down)
        let card = app.buttons["card-s1"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        for _ in 0 ..< 6 where !card.hasFocus { remote.press(.left) }
        waitForFocus(card)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
        waitForFocus(app.buttons["detail-play"])
        return app
    }

    private func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 10) {
        expectation(for: NSPredicate(format: "hasFocus == true"), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    private func settle() { Thread.sleep(forTimeInterval: 1) }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
