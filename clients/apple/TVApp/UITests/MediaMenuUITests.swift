// SPDX-License-Identifier: MPL-2.0
// TV-024: the menu of a title with the remote: a long press on a card, «…» on
// the title's page. Over the made-up library (`-fixture-library`).
import XCTest

final class MediaMenuUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    override func setUp() { continueAfterFailure = false }

    func testALongPressMarksAFavoriteAndPlays() {
        let app = openMovies()
        let card = focusedCard(app)
        let id = card.identifier
        openMenu(app)
        attach("menu-card")
        choose("Add to Favorites", in: app)
        Thread.sleep(forTimeInterval: 1)
        attach("notice-favorite")
        waitForFocus(app.buttons[id])
        openMenu(app)
        XCTAssertTrue(entry("Remove from Favorites", in: app).waitForExistence(timeout: 5))
        remote.press(.menu)
        waitForFocus(app.buttons[id])

        openMenu(app)
        choose("Play", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["player-surface"].waitForExistence(timeout: 15))
        attach("menu-player")
    }

    func testDeletingAsksAndTheCardGoes() {
        let app = openMovies()
        let id = focusedCard(app).identifier
        openMenu(app)
        choose("Delete", in: app)
        let trash = app.buttons["Move to Trash"]
        XCTAssertTrue(trash.waitForExistence(timeout: 10))
        attach("delete-question")
        answer("Cancel", in: app)
        XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 5))
        waitForFocus(app.buttons[id])

        openMenu(app)
        choose("Delete", in: app)
        XCTAssertTrue(trash.waitForExistence(timeout: 10))
        answer("Move to Trash", in: app)
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons[id])
        waitForExpectations(timeout: 10)
        attach("deleted")
    }

    func testThePageHasTheSameMenuAndClosesAfterDeleting() {
        let app = openMovies()
        let id = focusedCard(app).identifier
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
        waitForFocus(app.buttons["detail-play"])
        let more = app.buttons["detail-more-actions"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        remote.press(.right)
        Thread.sleep(forTimeInterval: 1)
        remote.press(.select)
        XCTAssertTrue(entry("Delete", in: app).waitForExistence(timeout: 5), "the menu is open")
        Thread.sleep(forTimeInterval: 0.6)
        attach("menu-page")
        choose("Delete", in: app)
        XCTAssertTrue(app.buttons["Move to Trash"].waitForExistence(timeout: 10))
        answer("Move to Trash", in: app)
        XCTAssertTrue(app.staticTexts["screen-movies"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons[id].exists)
    }

    func testAWrongMatchIsFixedWithTheRemote() {
        let app = openMovies()
        let id = focusedCard(app).identifier
        openMenu(app)
        choose("Fix Match", in: app)
        XCTAssertTrue(app.staticTexts["fix-title"].waitForExistence(timeout: 10))
        waitForFocus(app.buttons["fix-tmdb:movie:1"])
        attach("fix-options")
        remote.press(.right)
        waitForFocus(app.buttons["fix-tmdb:tv:2"])
        remote.press(.select)
        waitForFocus(app.buttons[id])
        attach("fix-done")
        openMenu(app)
        choose("Fix Match", in: app)
        waitForFocus(app.buttons["fix-tmdb:movie:1"])
        remote.press(.menu)
        waitForFocus(app.buttons[id])
    }

    func testAServerOfSomebodyElseAsksForItsOwner() {
        let app = openMovies(["-fixture-owner-only"])
        openMenu(app)
        choose("Delete", in: app)
        XCTAssertTrue(app.staticTexts["owner-title"].waitForExistence(timeout: 10))
        attach("owner")
        remote.press(.menu)
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["owner-title"])
        waitForExpectations(timeout: 10)
    }

    // MARK: Helpers

    private func openMovies(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library"] + arguments
        app.launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 30))
        remote.press(.up)
        remote.press(.up)
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["screen-movies"].waitForExistence(timeout: 10))
        remote.press(.down)
        return app
    }

    private func focusedCard(_ app: XCUIApplication) -> XCUIElement {
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-' AND hasFocus == true")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        return card
    }

    private func openMenu(_ app: XCUIApplication) {
        remote.press(.select, forDuration: 1.2)
        XCTAssertTrue(entry("Delete", in: app).waitForExistence(timeout: 5), "the menu is open")
        Thread.sleep(forTimeInterval: 0.6)
    }

    /// The system draws a menu as cells, not buttons.
    private func entry(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.cells.containing(NSPredicate(format: "label == %@", title)).firstMatch
    }

    /// A menu opens on its first entry.
    private func choose(_ title: String, in app: XCUIApplication) { press(entry(title, in: app), title, [.down, .up]) }

    private func answer(_ title: String, in app: XCUIApplication) {
        press(app.buttons[title].firstMatch, title, [.down, .up, .right, .left])
    }

    private func press(_ element: XCUIElement, _ title: String, _ directions: [XCUIRemote.Button]) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), title)
        for direction in directions {
            for _ in 0 ..< 9 where !element.hasFocus {
                remote.press(direction)
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        XCTAssertTrue(element.hasFocus, "\(title) is reached")
        remote.press(.select)
    }

    private func waitForFocus(_ element: XCUIElement) {
        expectation(for: NSPredicate(format: "hasFocus == true"), evaluatedWith: element)
        waitForExpectations(timeout: 10)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
