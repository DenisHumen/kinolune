// SPDX-License-Identifier: MPL-2.0
// TV-001: the app launches in the tvOS simulator, shows Home with the core
// version, and the Siri Remote moves through the top tab bar.
// TV-007: Home rows, the Movies grid and Detail with season tabs, on the
// Siri Remote, over the made-up library (`-fixture-library`).
import XCTest

final class TVAppUITests: XCTestCase {
    private let tabs = ["Home", "Movies", "TV Shows", "Twitch", "Music", "Search", "Settings"]

    override func setUp() {
        continueAfterFailure = false
    }

    /// The app on the made-up library of FixtureLibrary (TV-007), so the
    /// tests do not depend on what the simulator's library holds.
    private func launch(_ arguments: [String] = ["-fixture-library"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += arguments
        app.launch()
        return app
    }

    // BUG-101: Home shows what is watched, no service line; the core
    // version is in Settings → About.
    func testHomeHasNoServiceLineAndTabBar() {
        let app = launch()

        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["core-version"].exists)
        XCTAssertFalse(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "· store")).firstMatch.exists
        )

        for title in tabs {
            XCTAssertTrue(app.tabBars.buttons[title].exists, "tab \(title) is missing")
        }

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "home"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testRemoteMovesFocusToTheNextTab() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))

        let remote = XCUIRemote.shared
        // Up from the content reaches the tab bar; right moves to Movies,
        // and a tvOS tab bar switches the section on focus.
        remote.press(.up)
        remote.press(.up)
        remote.press(.right)

        XCTAssertTrue(app.staticTexts["screen-movies"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.buttons["Movies"].takesFocus())
    }

    // BUG-101, BUG-241: Settings have rows only; the words about a row are on
    // the left while it has the focus. The versions are on the Status page.
    func testSettingsExplainTheFocusedRow() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        let tab = app.tabBars.buttons["Settings"]
        for _ in 0 ..< tabs.count where !tab.hasFocus {
            XCUIRemote.shared.press(.right)
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(tab.takesFocus())
        XCTAssertTrue(app.buttons["settings-profile"].waitForExistence(timeout: 10))
        attachScreenshot("settings")
        focusRow("settings-lyrics-online", in: app)
        attachScreenshot("settings-explained")

        // The storage opens at launch: the cache has a size and can be cleared.
        focusRow("settings-clear-cache", in: app)
        XCTAssertTrue(app.buttons["settings-clear-cache"].isEnabled)
        focusRow("settings-status", in: app)
        attachScreenshot("settings-bottom")
        XCUIRemote.shared.press(.select)
        let version = app.buttons["status-core-version"]
        XCTAssertTrue(version.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["status-flavor"].label.contains("store"))
    }

    // BUG-734: App Store 5.1.1(i): the policy and the licences are in the app.
    func testAboutHasThePolicyAndTheLicences() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        let tab = app.tabBars.buttons["Settings"]
        for _ in 0 ..< tabs.count where !tab.hasFocus {
            XCUIRemote.shared.press(.right)
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(tab.takesFocus())
        XCTAssertTrue(app.buttons["settings-profile"].waitForExistence(timeout: 10))
        focusRow("settings-privacy", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["screen-privacy"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["privacy-address"].label.hasSuffix("/en/privacy"))
        XCTAssertTrue(app.buttons["privacy-done"].takesFocus())
        attachScreenshot("privacy-policy")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["settings-licences"].waitForExistence(timeout: 10))

        focusRow("settings-licences", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["licences-tmdb"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["licences-tmdb"].label.contains("not endorsed or certified by TMDB"))
        attachScreenshot("licences")
        focusRow("licences-musicbrainz", in: app)
        XCTAssertTrue(app.buttons["licences-musicbrainz"].label.contains("CC BY-NC-SA 3.0"))
        focusRow("licence-mpv", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["licence-title"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["licence-title"].label, "libmpv")
        XCTAssertTrue(app.staticTexts["licence-text-0"].waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.down)
        attachScreenshot("licence-text")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["licence-mpv"].waitForExistence(timeout: 10))
    }

    // TV-007: Home shows Continue Watching and the recently added rows; Select
    // on the focused card opens Detail, Menu returns to Home.
    func testHomeRowsOpenDetail() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["row-continue"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["row-recent-movies"].exists)
        XCTAssertTrue(app.staticTexts["row-recent-shows"].exists)
        // At launch the tab bar has the focus (tvOS); down reaches the first
        // card of Continue Watching.
        XCTAssertTrue(app.buttons["card-m3"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(app.buttons["card-m3"].takesFocus())

        XCUIRemote.shared.press(.select)
        let title = app.staticTexts["detail-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "Sample Movie 3")
        XCTAssertTrue(app.buttons["detail-play"].exists)
        attachScreenshot("detail-movie")

        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.staticTexts["row-continue"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["detail-title"].exists)
    }

    // TV-007: Movies is a poster grid of the whole library; the remote moves
    // through it and Select opens the movie.
    /// BUG-100: a movie gone from the library says so on its page, and its
    /// card is not on Home after «Back» (BUG-800: the button says what it does).
    func testACardOfAGoneMovieLeavesHome() {
        let app = launch(["-fixture-library", "-fixture-movie-vanishes"])
        let card = app.buttons["card-m3"]
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        for _ in 0 ..< 3 where !card.hasFocus { remote.press(.down) }
        XCTAssertTrue(card.takesFocus())
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["detail-missing"].waitForExistence(timeout: 10))

        let back = app.buttons["detail-missing-refresh"]
        XCTAssertTrue(back.takesFocus())
        XCTAssertEqual(back.label, "Back")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["card-m14"].waitForExistence(timeout: 10))
        XCTAssertFalse(card.exists)
    }

    func testMoviesGridOpensDetail() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        remote.press(.up)
        remote.press(.up)
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["screen-movies"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["grid-count"].label, "14")

        remote.press(.down)
        XCTAssertTrue(app.buttons["card-m1"].waitForExistence(timeout: 5))
        // Down from the tab bar lands on the card under the tab; left goes
        // to the start of the first row.
        XCTAssertTrue(moveLeft(to: app.buttons["card-m1"]))
        remote.press(.right)
        XCTAssertTrue(app.buttons["card-m2"].takesFocus())
        // Seven cards a row would not fit: the card below the first is the 7th.
        remote.press(.left)
        XCTAssertTrue(app.buttons["card-m1"].takesFocus())
        remote.press(.down)
        XCTAssertTrue(app.buttons["card-m7"].takesFocus())
        attachScreenshot("movies-grid")

        remote.press(.select)
        let title = app.staticTexts["detail-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "Sample Movie 7")
    }

    // TV-007: a show's Detail has season tabs; moving to another tab shows
    // its episodes, Select on an episode opens the episode.
    func testShowDetailSwitchesSeasons() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        remote.press(.up)
        remote.press(.up)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["screen-tv-shows"].waitForExistence(timeout: 10))
        remote.press(.down)
        XCTAssertTrue(app.buttons["card-s1"].waitForExistence(timeout: 5))
        XCTAssertTrue(moveLeft(to: app.buttons["card-s1"]))
        remote.press(.select)

        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["detail-title"].label, "Sample Show 1")
        XCTAssertTrue(app.buttons["season-tab-1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["season-tab-2"].exists)
        XCTAssertTrue(app.buttons["season-tab-0"].exists)
        let episodes = app.staticTexts["season-episodes"]
        XCTAssertTrue(episodes.label.hasPrefix("Season 1"), episodes.label)

        remote.press(.down)
        XCTAssertTrue(app.buttons["season-tab-1"].takesFocus())
        remote.press(.right)
        XCTAssertTrue(app.buttons["season-tab-2"].takesFocus())
        let season2 = NSPredicate(format: "label BEGINSWITH 'Season 2'")
        expectation(for: season2, evaluatedWith: episodes)
        waitForExpectations(timeout: 5)
        attachScreenshot("detail-show-season-2")

        remote.press(.down)
        remote.press(.select)
        let title = app.staticTexts["detail-title"]
        let episode = NSPredicate(format: "label == 'Episode 1'")
        expectation(for: episode, evaluatedWith: title)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.buttons["detail-go-to-show"].exists)
    }

    // BUG-099: back from an episode of season 2, season 2 is still selected
    // and the focus is on the episode that was opened, not on Play.
    func testBackFromEpisodeKeepsSeasonAndFocus() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        remote.press(.up)
        remote.press(.up)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["screen-tv-shows"].waitForExistence(timeout: 10))
        remote.press(.down)
        XCTAssertTrue(app.buttons["card-s1"].waitForExistence(timeout: 5))
        XCTAssertTrue(moveLeft(to: app.buttons["card-s1"]))
        remote.press(.select)
        XCTAssertTrue(app.buttons["season-tab-2"].waitForExistence(timeout: 10))

        remote.press(.down)
        remote.press(.right)
        XCTAssertTrue(app.buttons["season-tab-2"].takesFocus())
        remote.press(.down)
        remote.press(.right)
        let opened = app.buttons["card-e122"]
        XCTAssertTrue(opened.waitForExistence(timeout: 5))
        XCTAssertTrue(opened.takesFocus())
        remote.press(.select)
        let title = app.staticTexts["detail-title"]
        expectation(for: NSPredicate(format: "label == 'Episode 2'"), evaluatedWith: title)
        waitForExpectations(timeout: 10)

        remote.press(.menu)
        expectation(for: NSPredicate(format: "label == 'Sample Show 1'"), evaluatedWith: title)
        waitForExpectations(timeout: 10)
        let selected = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'season-tab-' AND isSelected == true")
        )
        XCTAssertEqual(selected.firstMatch.identifier, "season-tab-2")
        expectation(for: NSPredicate(format: "hasFocus == true"), evaluatedWith: app.buttons["card-e122"])
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["detail-play"].hasFocus)
        attachScreenshot("detail-show-back-from-episode")

        // BUG-261: the focus is taken once: passing over the tab of that
        // season later leaves it on the tabs.
        remote.press(.up)
        XCTAssertTrue(app.buttons["season-tab-2"].takesFocus())
        remote.press(.left)
        XCTAssertTrue(app.buttons["season-tab-1"].takesFocus())
        XCTAssertTrue(app.buttons["card-e111"].waitForExistence(timeout: 5))
        remote.press(.right)
        XCTAssertTrue(app.buttons["season-tab-2"].takesFocus())
        XCTAssertTrue(app.buttons["card-e122"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(app.buttons["season-tab-2"].hasFocus)
        remote.press(.right)
        XCTAssertTrue(app.buttons["season-tab-0"].takesFocus())
    }

    // TV-019: a movie page has three lines of the overview; «More» above Play
    // opens the whole text, Back closes it. The facts carry the ratings of the
    // services and the age rating.
    func testMovieDetailOverviewAndRatings() {
        let app = launch()
        XCTAssertTrue(app.buttons["card-m3"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        remote.press(.down)
        XCTAssertTrue(app.buttons["card-m3"].takesFocus())
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
        // The page opens on Play, not on the overview above it.
        waitForFocus(app.buttons["detail-play"])

        let facts = app.descendants(matching: .any)["detail-facts"].label
        XCTAssertTrue(facts.contains("TMDB rating 7"), facts)
        XCTAssertTrue(facts.contains("PG-13"), facts)

        let overview = app.buttons["detail-overview"]
        XCTAssertTrue(overview.exists)
        // Three lines of the body font (about 35 pt each) and no more.
        XCTAssertLessThan(overview.frame.height, 4 * 35)
        XCTAssertGreaterThan(overview.frame.height, 2 * 35)
        attachScreenshot("detail-movie-ratings")

        remote.press(.up)
        waitForFocus(overview)
        remote.press(.select)
        let full = app.buttons["overview-full"]
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        XCTAssertTrue(full.label.contains("Sentence 9"), full.label)
        attachScreenshot("detail-overview-full")
        remote.press(.menu)
        XCTAssertTrue(full.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["detail-title"].label, "Sample Movie 3")
        waitForFocus(overview)
    }

    // TV-019: a full text taller than the panel scrolls with Down and Up and
    // stops at its ends; Select closes the panel too.
    func testTallOverviewScrollsAndSelectCloses() {
        let app = launch()
        openShow(4, in: app)
        waitForFocus(app.buttons["detail-play"])
        let remote = XCUIRemote.shared
        remote.press(.up)
        let overview = app.buttons["detail-overview"]
        waitForFocus(overview)
        remote.press(.select)
        let full = app.buttons["overview-full"]
        XCTAssertTrue(full.waitForExistence(timeout: 5))

        func shot(after button: XCUIRemote.Button? = nil, times: Int = 1) -> [UInt8] {
            for _ in 0 ..< times { button.map { remote.press($0) } }
            settle()
            return pixels(of: full)
        }
        let top = shot()
        let moved = difference(top, shot(after: .down))
        attachScreenshot("detail-overview-scrolled")
        XCTAssertGreaterThan(moved, 0.005, "Down scrolls the text")
        let end = shot(after: .down, times: 8)
        XCTAssertGreaterThan(difference(top, end), moved / 2)
        XCTAssertLessThan(difference(end, shot(after: .down)), moved / 4, "the text stops at its end")
        attachScreenshot("detail-overview-end")
        XCTAssertLessThan(difference(top, shot(after: .up, times: 10)), moved / 4, "Up scrolls back to the start")

        remote.press(.select)
        XCTAssertTrue(full.waitForNonExistence(timeout: 5))
        waitForFocus(overview)
    }

    // TV-019: an overview that fits is plain text: nothing to focus above Play.
    func testShortOverviewIsNotAButton() {
        let app = launch()
        openShow(2, in: app)
        XCTAssertTrue(app.staticTexts["detail-overview"].exists)
        XCTAssertFalse(app.buttons["detail-overview"].exists)
    }

    // TV-019: on a show page the season tabs and the first episode cards are
    // whole on the first screen, before anything scrolls; also with a long
    // title, an original title and a long overview (show 4).
    func testShowDetailShowsEpisodesWithoutScrolling() {
        for (show, episode) in [(1, "card-e111"), (4, "card-e411")] {
            let app = launch()
            openShow(show, in: app)
            waitForFocus(app.buttons["detail-play"])
            let screen = app.windows.firstMatch.frame
            for id in ["season-tab-1", episode] {
                let element = app.buttons[id]
                XCTAssertTrue(element.waitForExistence(timeout: 5), id)
                XCTAssertTrue(screen.contains(element.frame), "\(id) \(element.frame) not in \(screen)")
            }
            // Room for the caption under the card too.
            XCTAssertLessThan(app.buttons[episode].frame.maxY, screen.maxY - 90)
            attachScreenshot("detail-show-\(show)-first-screen")

            // The remote: Play → the tabs → the first episode.
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(app.buttons["season-tab-1"].takesFocus())
            XCUIRemote.shared.press(.down)
            waitForFocus(app.buttons[episode])
            app.terminate()
        }
    }

    // TV-020: a watched poster is dimmed, in full colour with the focus and
    // with the setting off; «Watched at the End» moves it behind the rest.
    func testWatchedCardsAreDimmedAndListedLast() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        remote.press(.up)
        remote.press(.up)
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["screen-movies"].waitForExistence(timeout: 10))
        let watched = app.buttons["card-m2"]
        XCTAssertTrue(watched.waitForExistence(timeout: 5))
        XCTAssertEqual(watched.label, "Sample Movie 2, Watched")
        XCTAssertEqual(app.buttons["card-m1"].label, "Sample Movie 1")
        settle()
        let dimmed = brightness(of: watched)
        attachScreenshot("movies-watched-dimmed")

        remote.press(.down)
        XCTAssertTrue(moveLeft(to: app.buttons["card-m1"]))
        remote.press(.right)
        waitForFocus(watched)
        settle()
        let focused = brightness(of: watched)
        XCTAssertGreaterThan(focused, dimmed * 1.15, "full colour with the focus")
        attachScreenshot("movies-watched-focused")

        // Settings → Appearance: no dimming, watched last.
        openTab("Settings", .right, in: app)
        toggle("settings-dim-watched", in: app)
        toggle("settings-watched-last", in: app)
        attachScreenshot("settings-appearance")
        openTab("Movies", .left, in: app)
        XCTAssertTrue(app.staticTexts["screen-movies"].waitForExistence(timeout: 10))

        // m2 is gone from the second place: m1, m3, m4…
        let first = app.buttons["card-m1"].frame
        XCTAssertEqual(app.buttons["card-m3"].frame.minY, first.minY, accuracy: 2)
        XCTAssertLessThan(app.buttons["card-m3"].frame.minX, first.maxX + first.width)
        remote.press(.down)
        settle()
        remote.press(.down)
        settle()
        // The second row ends with the last unwatched movie and then m2.
        XCTAssertTrue(watched.waitForExistence(timeout: 5))
        let lastUnwatched = app.buttons["card-m14"].frame
        XCTAssertEqual(watched.frame.minY, lastUnwatched.minY, accuracy: 2)
        XCTAssertGreaterThan(watched.frame.minX, lastUnwatched.maxX)
        XCTAssertFalse(watched.hasFocus)
        XCTAssertGreaterThan(brightness(of: watched), dimmed * 1.15, "not dimmed with the setting off")
        attachScreenshot("movies-watched-last")
    }

    // TV-020: the watched episode of a season is dimmed too, in full colour
    // with the focus. The unwatched one next to it is the control: the focus
    // alone does not make a card that much brighter.
    func testWatchedEpisodeIsDimmed() {
        let app = launch()
        openShow(1, in: app)
        let watched = app.buttons["card-e111"]
        let other = app.buttons["card-e112"]
        XCTAssertTrue(watched.waitForExistence(timeout: 5))
        XCTAssertTrue(watched.label.hasSuffix(", Watched"), watched.label)
        XCTAssertFalse(other.label.contains("Watched"))
        waitForFocus(app.buttons["detail-play"])
        settle()
        let dimmed = brightness(of: watched)
        let plain = brightness(of: other)
        attachScreenshot("detail-show-watched-episode")

        // Play → the tabs → the first episode → the second.
        let remote = XCUIRemote.shared
        remote.press(.down)
        waitForFocus(app.buttons["season-tab-1"])
        remote.press(.down)
        waitForFocus(watched)
        settle()
        let watchedGain = brightness(of: watched) / dimmed
        attachScreenshot("detail-show-watched-episode-focused")
        remote.press(.right)
        waitForFocus(other)
        settle()
        let plainGain = brightness(of: other) / plain
        XCTAssertGreaterThan(watchedGain, 1.15, "full colour with the focus")
        XCTAssertLessThan(plainGain, 1.1, "an unwatched card is not dimmed")
    }

    // BUG-120: Up from the first row reaches the tabs, from any place of
    // the page.
    func testUpFromTheFirstRowGoesToTheTabs() {
        let app = launch()
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.buttons["card-m3"].waitForExistence(timeout: 20))
        for downs in [1, 2, 3] {
            for _ in 0 ..< downs {
                remote.press(.down)
                Thread.sleep(forTimeInterval: 0.6)
            }
            XCTAssertFalse(app.tabBars.buttons["Home"].hasFocus)
            assertTheFocusedCardIsWhole(in: app, "Home, row \(downs)")
            for _ in 0 ..< downs {
                remote.press(.up)
                Thread.sleep(forTimeInterval: 0.6)
            }
            XCTAssertTrue(app.tabBars.buttons["Home"].takesFocus(), "after \(downs) rows")
        }
    }

    // BUG-240: the first row shows the page from its very top: the tab bar was
    // cut off.
    func testTheFirstRowShowsTheTopOfTheGrid() {
        let app = launch()
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        remote.press(.right)
        let title = app.staticTexts["screen-movies"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        settle()
        let top = title.frame.minY
        for downs in [1, 2] {
            for _ in 0 ..< downs { moveToAnotherCard(.down, in: app) }
            assertTheFocusedCardIsWhole(in: app, "grid, row \(downs)")
            for _ in 1 ..< downs { moveToAnotherCard(.up, in: app) }
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertFalse(app.tabBars.buttons["Movies"].hasFocus)
            XCTAssertEqual(title.frame.minY, top, accuracy: 2, "after \(downs) rows")
            remote.press(.up)
            XCTAssertTrue(app.tabBars.buttons["Movies"].takesFocus(), "after \(downs) rows")
            settle()
        }
    }

    // BUG-133: Play of a show names and plays the episode after the watched
    // one, and the row of episodes shows it.
    func testShowPlaysTheNextEpisode() {
        let app = launch()
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        remote.press(.right)
        remote.press(.right)
        let show = app.buttons["card-s1"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        remote.press(.down)
        for _ in 0 ..< 6 where !show.hasFocus { remote.press(.left) }
        XCTAssertTrue(show.takesFocus())
        remote.press(.select)
        let play = app.buttons["detail-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        XCTAssertEqual(play.label, "Play S1 · E2")
        XCTAssertTrue(app.buttons["card-e112"].exists)
    }

    // TV-021: the tab has a search field and the profile's start screen.
    func testSearchTabHasAField() {
        let app = launch()
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        for _ in 0 ..< 5 { remote.press(.right) }
        XCTAssertTrue(app.tabBars.buttons["Search"].takesFocus())
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
        // Typing needs the on-screen keyboard to hold the focus.
        remote.press(.down)
        app.searchFields.firstMatch.typeText("Movie 3")
        XCTAssertTrue(app.buttons["card-m3"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["card-m2"].exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "search"
        shot.lifetime = .keepAlways
        add(shot)
    }

    // TV-007: an empty library says so on Home instead of showing empty rows.
    func testEmptyLibraryHome() {
        let app = launch(["-fixture-library-empty"])
        XCTAssertTrue(app.staticTexts["home-empty"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["row-continue"].exists)
        // DSN-045: the way to the sources, not only «Refresh».
        XCTAssertTrue(app.buttons["home-empty-sources"].exists)
        XCTAssertLessThan(app.staticTexts["home-empty"].frame.minY, 500)
    }

    // PKG-013: an empty library offers the demo, and one press
    // leads back.
    func testDemoOfAnEmptyLibrary() {
        let app = launch(["-fixture-library-empty", "-fixture-demo-clip"])
        let remote = XCUIRemote.shared
        let demo = app.buttons["home-empty-demo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 20))
        remote.press(.down)
        // The tab bar leads to the button below it, the demo or its neighbour.
        if app.buttons["home-empty-sources"].takesFocus(timeout: 2) { remote.press(.right) }
        XCTAssertTrue(demo.takesFocus())
        remote.press(.select)
        XCTAssertTrue(app.buttons["card-demo-fixture"].waitForExistence(timeout: 10))
        // BUG-723: films came to an empty page, the first one has the focus.
        XCTAssertTrue(app.buttons["card-demo-fixture"].takesFocus(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["demo-line"].exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "demo"
        shot.lifetime = .keepAlways
        add(shot)
        for _ in 0 ..< 4 where !app.buttons["demo-leave"].hasFocus { remote.press(.down) }
        XCTAssertTrue(app.buttons["demo-leave"].takesFocus())
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["home-empty"].waitForExistence(timeout: 10))
    }

    /// TV Shows → the poster of `Sample Show n` → its Detail.
    private func openShow(_ n: Int, in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        remote.press(.up)
        remote.press(.up)
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(app.staticTexts["screen-tv-shows"].waitForExistence(timeout: 10))
        remote.press(.down)
        XCTAssertTrue(app.buttons["card-s1"].waitForExistence(timeout: 5))
        XCTAssertTrue(moveLeft(to: app.buttons["card-s1"]))
        for _ in 1 ..< n { remote.press(.right) }
        waitForFocus(app.buttons["card-s\(n)"])
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
    }

    private func waitForFocus(_ element: XCUIElement, timeout: TimeInterval = 5) {
        expectation(for: NSPredicate(format: "hasFocus == true"), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    /// Presses until another card has the focus: on a slow machine a press
    /// during the move of the focus is lost (BUG-298).
    private func moveToAnotherCard(_ direction: XCUIRemote.Button, in app: XCUIApplication) {
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-' AND hasFocus == true"))
        // A snapshot throws where `identifier` of a card just left would fail the test.
        func focused() -> String? { try? card.firstMatch.snapshot().identifier }
        let before = focused()
        for _ in 0 ..< 3 {
            XCUIRemote.shared.press(direction)
            let end = Date(timeIntervalSinceNow: 3)
            repeat {
                if let now = focused(), now != before { return }
                Thread.sleep(forTimeInterval: 0.1)
            } while Date() < end
        }
        XCTFail("the focus stays on \(before ?? "no card")")
    }

    /// Focus and dim animations are over.
    private func settle() { Thread.sleep(forTimeInterval: 1) }

    /// DSN-055: a card with the focus is never cut by an edge of the screen.
    private func assertTheFocusedCardIsWhole(in app: XCUIApplication, _ place: String) {
        settle()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-' AND hasFocus == true")).firstMatch
        guard card.exists else { return XCTFail("no card has the focus: \(place)") }
        let screen = app.windows.firstMatch.frame, frame = card.frame
        XCTAssertTrue(screen.contains(frame), "\(place): \(frame) in \(screen)")
    }

    /// Back to the tab bar with Menu and along it to a tab. One press at a
    /// time: presses during the move of the focus are lost.
    private func openTab(_ title: String, _ direction: XCUIRemote.Button, in app: XCUIApplication) {
        XCUIRemote.shared.press(.menu)
        settle()
        let tab = app.tabBars.buttons[title]
        for _ in 0 ..< tabs.count where !tab.hasFocus {
            XCUIRemote.shared.press(direction)
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(tab.takesFocus(), title)
    }

    /// Down the Settings list to a switch, and Select on it.
    private func toggle(_ id: String, in app: XCUIApplication) {
        focusRow(id, in: app)
        XCUIRemote.shared.press(.select)
        settle()
    }

    /// Down the Settings list to a row.
    private func focusRow(_ id: String, in app: XCUIApplication) {
        let row = app.descendants(matching: .any)[id]
        // The focus belongs to the list cell, the identifier to the switch
        // in it: the cell whose frame holds the switch.
        let cell = app.cells.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focused() -> Bool {
            guard row.exists else { return false }
            if row.hasFocus { return true }
            return cell.exists && cell.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))
        }
        var found = focused()
        for _ in 0 ..< 24 where !found {
            XCUIRemote.shared.press(.down)
            Thread.sleep(forTimeInterval: 0.3)
            found = focused()
        }
        XCTAssertTrue(found, id)
    }

    /// Mean brightness (0…1) of the middle of an element on the screen.
    private func brightness(of element: XCUIElement) -> Double {
        guard let image = element.screenshot().image.cgImage else { return 0 }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let middle = CGRect(x: w * 0.25, y: h * 0.2, width: w * 0.5, height: h * 0.5)
        guard let crop = image.cropping(to: middle) else { return 0 }
        var px = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.interpolationQuality = .high
        context?.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(Int(px[0]) + Int(px[1]) + Int(px[2])) / (3 * 255)
    }

    /// Presses left until `element` has the focus (at most a row of six).
    private func moveLeft(to element: XCUIElement) -> Bool {
        for _ in 0 ..< 6 {
            if element.hasFocus { return true }
            XCUIRemote.shared.press(.left)
        }
        return element.hasFocus
    }

    /// The picture of an element on the screen as 480 × 270 gray pixels.
    private func pixels(of element: XCUIElement) -> [UInt8] {
        let w = 480, h = 270
        var px = [UInt8](repeating: 0, count: w * h)
        guard let image = element.screenshot().image.cgImage else { return px }
        let context = CGContext(
            data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }

    /// Mean difference (0…1) of two pictures of `pixels(of:)`.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(255 * a.count)
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
