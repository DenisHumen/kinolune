// SPDX-License-Identifier: MPL-2.0
// TV-019, TV-020, BUG-120, BUG-133: the pages of a real library (a copy of its
// database in the simulator's app container, no server needed). Skipped unless
// the test runner gets the items to open: `TEST_RUNNER_TV_LIVE_MOVIE=m<id>` with
// an overview of more than three lines, `TEST_RUNNER_TV_LIVE_SHOW=s<id>` with a
// long title and `TEST_RUNNER_TV_WALKTHROUGH_DIR` for the pictures. They show the
// library: do not commit them.
import XCTest

final class LibraryLiveUITests: XCTestCase {
    private let remote = XCUIRemote.shared
    private var dir: URL?

    override func setUp() {
        continueAfterFailure = false
        dir = environment("TV_WALKTHROUGH_DIR").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func environment(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 }
    }

    private func shot(_ name: String, settle: TimeInterval = 2) {
        Thread.sleep(forTimeInterval: settle)
        guard let dir else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("library-\(name).png"))
    }

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1) {
        for _ in 0 ..< times {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.6)
        }
    }

    private func start(_ arguments: [String] = []) throws -> XCUIApplication {
        try XCTSkipIf(environment("TV_LIVE_MOVIE") == nil, "set TEST_RUNNER_TV_LIVE_MOVIE to walk a real library")
        let app = XCUIApplication()
        app.launchArguments += arguments
        // For example `-AppleLanguages (ru)`.
        app.launchArguments += (environment("TV_WALKTHROUGH_ARGS") ?? "").split(separator: " ").map(String.init)
        app.launch()
        let home = app.staticTexts["screen-home"]
        let picker = app.staticTexts["profile-picker"]
        let end = Date(timeIntervalSinceNow: 40)
        while !home.exists, !picker.exists, Date() < end { Thread.sleep(forTimeInterval: 0.2) }
        if picker.exists { press(.select) }
        XCTAssertTrue(home.waitForExistence(timeout: 20))
        return app
    }

    private func open(_ id: String, in app: XCUIApplication) throws {
        app.open(try XCTUnwrap(URL(string: "kinolune-tv://item/\(id)")))
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 20))
    }

    private func facts(in app: XCUIApplication) -> String {
        app.descendants(matching: .any)["detail-facts"].firstMatch.label
    }

    func testTheWholeOverviewOfAMovie() throws {
        let app = try start()
        try open(try XCTUnwrap(environment("TV_LIVE_MOVIE")), in: app)
        XCTAssertTrue(app.buttons["detail-play"].takesFocus())
        print("LIVE movie facts: \(facts(in: app))")
        shot("movie", settle: 4)
        press(.up)
        XCTAssertTrue(app.buttons["detail-overview"].takesFocus())
        press(.select)
        shot("overview")
        press(.menu)
        XCTAssertTrue(app.buttons["detail-overview"].takesFocus())
        XCTAssertTrue(app.staticTexts["detail-title"].exists)
    }

    func testAShowFitsTheFirstScreen() throws {
        let app = try start()
        try open(try XCTUnwrap(environment("TV_LIVE_SHOW")), in: app)
        XCTAssertTrue(app.buttons["detail-play"].takesFocus())
        print("LIVE show facts: \(facts(in: app)); play: \(app.buttons["detail-play"].label)")
        shot("show", settle: 4)
        let screen = app.frame
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-e'"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(cards.firstMatch.frame.maxY, screen.maxY)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'season-tab-'")).firstMatch.isHittable)
        // The row stands on the episode the main button plays.
        press(.down, 2)
        shot("show-episodes")
    }

    /// A show with watched episodes: `TEST_RUNNER_TV_LIVE_STARTED_SHOW=s<id>`.
    func testAStartedShowStandsOnTheNextEpisode() throws {
        guard let id = environment("TV_LIVE_STARTED_SHOW") else { throw XCTSkip("no show with watched episodes given") }
        let app = try start()
        try open(id, in: app)
        XCTAssertTrue(app.buttons["detail-play"].takesFocus())
        print("LIVE started show: \(app.buttons["detail-play"].label)")
        shot("started-show", settle: 4)
    }

    func testTheProfileIsInSettings() throws {
        let app = try start()
        for _ in 0 ..< 8 where !app.tabBars.buttons["Settings"].hasFocus { press(.right) }
        XCTAssertTrue(app.tabBars.buttons["Settings"].takesFocus())
        shot("settings")
        press(.down, 4)
        shot("settings-explained")
        press(.down, 12)
        shot("settings-bottom")
    }

    func testUpFromTheFirstRowReachesTheTabs() throws {
        let app = try start()
        for (index, name) in ["Home", "Movies", "TV Shows"].enumerated() {
            if index > 0 { press(.right) }
            shot("tab-\(index)", settle: 4)
            press(.down, 4)
            shot("tab-\(index)-down")
            press(.up, 5)
            XCTAssertTrue(app.tabBars.buttons[name].takesFocus(), "\(name): the tabs have no focus")
            shot("tab-\(index)-back")
        }
    }

    /// The switches themselves are tested on the made-up library.
    func testWatchedPosters() throws {
        for (name, arguments) in [
            ("dimmed", []),
            ("plain-last", ["-library_dim_watched", "false", "-library_watched_last", "true"]),
        ] {
            let app = try start(arguments)
            for tab in ["movies", "tv-shows"] {
                press(.right)
                XCTAssertTrue(app.staticTexts["screen-\(tab)"].waitForExistence(timeout: 10))
                shot("\(tab)-\(name)", settle: 5)
                press(.down, 2)
                shot("\(tab)-\(name)-down")
                press(.up, 3)
            }
            app.terminate()
        }
    }

    /// The other tabs and the pages behind Settings, in the order of the bar.
    /// By position: the titles depend on the language.
    func testTheOtherTabs() throws {
        let app = try start()
        press(.right, 3)
        for name in ["twitch", "music", "search"] {
            shot("tab-\(name)", settle: 4)
            press(.right)
        }
        shot("tab-settings")
        press(.down, 3)
        press(.select)
        shot("sources", settle: 4)
        press(.down, 3)
        shot("sources-down")
    }

    /// TV-021: `TEST_RUNNER_TV_LIVE_QUERY` finds something, in Latin or Cyrillic.
    func testSearchFinds() throws {
        guard let query = environment("TV_LIVE_QUERY") else { throw XCTSkip("no words to search given") }
        let app = try start()
        press(.right, 5)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        press(.down)
        for (index, words) in query.split(separator: "|").enumerated() {
            field.typeText(String(words))
            shot("search-\(index)", settle: 4)
            let found = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'"))
            print("LIVE search \(index): \(found.count) cards, first \(found.firstMatch.exists)")
            XCTAssertTrue(found.firstMatch.exists, "\(words)")
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: words.count))
        }
    }
}
