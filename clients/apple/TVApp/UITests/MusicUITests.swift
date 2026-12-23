// SPDX-License-Identifier: MPL-2.0
// TV-013: the Music tab on the Siri Remote over the made-up music of
// FixtureMusic: an album from the first row, Now Playing with lyrics, the
// queue, music while browsing, the screensaver state, silence for a video.
// With TV_WALKTHROUGH_DIR the screens are also written there as PNG; with
// TV_MUSIC_CLIPS (a folder of audio files) the first album really sounds.
import XCTest

final class MusicUITests: XCTestCase {
    private let remote = XCUIRemote.shared
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments += ["-fixture-library"] + extra
        let environment = ProcessInfo.processInfo.environment
        if let args = environment["TV_WALKTHROUGH_ARGS"], !args.isEmpty {
            app.launchArguments += args.split(separator: " ").map(String.init)
        }
        app.launchEnvironment["PA_MUSIC_CLIPS"] = environment["TV_MUSIC_CLIPS"]
        app.launch()
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 20))
        press(.up, 2)
        press(.right, 4)
        XCTAssertTrue(app.staticTexts["screen-music"].waitForExistence(timeout: 10))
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

    private func wait(_ element: XCUIElement, _ format: String, _ value: String, timeout: TimeInterval = 10) {
        let found = expectation(for: NSPredicate(format: format, value), evaluatedWith: element)
        wait(for: [found], timeout: timeout)
    }

    /// Down from the tab bar to the pills, then to the first album.
    private func openFirstAlbum() {
        press(.down)
        press(.left, 3)
        XCTAssertTrue(app.buttons["music-section-home"].takesFocus(), focused())
        press(.down)
        // The album is in two rows: the focused card is asked, not the first.
        XCTAssertTrue(focused().contains("album-card-album-1"), focused())
        press(.select)
        XCTAssertTrue(app.staticTexts["music-title"].firstMatch.waitForExistence(timeout: 10))
        let titles = app.staticTexts.matching(identifier: "music-title")
        XCTAssertEqual(titles.count, 1, app.debugDescription)
        XCTAssertEqual(titles.firstMatch.label, "Quiet Rooms")
    }

    private func focused() -> String {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return element.exists ? "focus: \(element.identifier) «\(element.label)»" : "no focus"
    }

    func testAnAlbumPlaysWithLyricsAndQueue() {
        launch()
        shot("music-home")
        XCTAssertTrue(app.staticTexts["row-music-recent"].exists)
        openFirstAlbum()
        XCTAssertTrue(app.buttons["music-play"].takesFocus(), focused())
        shot("music-album")

        press(.select)
        let title = app.staticTexts["now-playing-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "First Light")
        let play = app.buttons["now-playing-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        wait(play, "label == %@", "Pause")
        XCTAssertTrue(app.staticTexts["lyrics-current"].waitForExistence(timeout: 10))
        shot("now-playing-lyrics", settle: 6)

        // Next, then the queue without the two tracks played.
        press(.right)
        press(.select)
        wait(title, "label == %@", "Long Way Round")
        press(.right, 3)
        press(.select)
        XCTAssertTrue(app.buttons["queue-t103"].waitForExistence(timeout: 5), focused())
        XCTAssertFalse(app.buttons["queue-t102"].exists)
        shot("now-playing-queue")
        press(.right)
        XCTAssertTrue(app.buttons["queue-t103"].hasFocus || app.buttons["queue-t104"].hasFocus
            || app.buttons["queue-t105"].hasFocus || app.buttons["queue-t106"].hasFocus, focused())

        // Menu leaves, the music goes on; Play/Pause works on the page.
        press(.menu)
        XCTAssertTrue(app.staticTexts["music-title"].waitForExistence(timeout: 5))
        shot("music-album-playing")
        remote.press(.playPause)
        XCTAssertTrue(app.descendants(matching: .any)["music-announcement"].waitForExistence(timeout: 5))
        shot("music-announcement", settle: 0.5)
        press(.menu)
        let button = app.buttons["music-now-playing"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(button.label.contains("Long Way Round"), button.label)
    }

    func testListsArtistAndPlaylist() {
        launch()
        press(.down)
        press(.left, 3)
        for (section, card) in [("albums", "album-card-album-5"), ("artists", "artist-card-sample artist"), ("playlists", "playlist-card-1")] {
            press(.right)
            XCTAssertTrue(app.buttons["music-section-\(section)"].takesFocus(), focused())
            press(.select)
            XCTAssertTrue(app.buttons[card].waitForExistence(timeout: 5), card)
            shot("music-\(section)")
        }
        press(.down)
        press(.left)
        XCTAssertTrue(app.buttons["playlist-card-1"].takesFocus(), focused())
        press(.select)
        XCTAssertTrue(app.buttons["track-t201"].waitForExistence(timeout: 5))
        shot("music-playlist")
        press(.menu)
        XCTAssertTrue(app.buttons["playlist-card-1"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        press(.up)
        for _ in 0 ..< 4 where !app.buttons["music-section-artists"].hasFocus {
            press(app.buttons["music-section-playlists"].hasFocus ? .left : .right)
        }
        press(.select)
        press(.down)
        press(.select)
        XCTAssertTrue(app.staticTexts["row-artist-albums"].waitForExistence(timeout: 5), focused())
        shot("music-artist")
    }

    func testTheQuietStateComesAndAnyPressEndsIt() {
        launch()
        openFirstAlbum()
        press(.select)
        XCTAssertTrue(app.buttons["now-playing-play"].waitForExistence(timeout: 10))
        let idle = app.buttons["now-playing-idle"]
        XCTAssertTrue(idle.waitForExistence(timeout: 25))
        XCTAssertFalse(app.buttons["now-playing-play"].exists)
        shot("now-playing-idle", settle: 2)
        press(.down)
        XCTAssertTrue(app.buttons["now-playing-play"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["now-playing-play"].takesFocus(), focused())
        XCTAssertEqual(app.buttons["now-playing-play"].label, "Pause")
    }

    func testAnAlbumGoesOnByItselfAndAVideoSilencesIt() {
        launch(["-fixture-music-short"])
        openFirstAlbum()
        press(.select)
        let title = app.staticTexts["now-playing-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        wait(title, "label == %@", "Long Way Round", timeout: 15)
        // One Menu closes Now Playing; a second one would close the album.
        press(.menu)
        XCTAssertTrue(app.staticTexts["music-title"].firstMatch.waitForExistence(timeout: 10), focused())
        for _ in 0 ..< 8 where !app.tabBars.buttons["Music"].hasFocus { press(.up) }
        XCTAssertTrue(app.tabBars.buttons["Music"].takesFocus(), focused())
        // Home: the first card of Continue Watching, Play.
        press(.left, 4)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 5))
        press(.down)
        press(.select)
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10), focused())
        press(.select)
        XCTAssertTrue(app.buttons["player-surface"].waitForExistence(timeout: 10), focused())
        // Menu closes what the player shows, then the player.
        for _ in 0 ..< 4 where app.buttons["player-surface"].exists { press(.menu) }
        XCTAssertTrue(app.staticTexts["detail-title"].waitForExistence(timeout: 10))
        press(.menu)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))
        // The card keeps the focus; Menu leads to the tabs.
        press(.menu)
        for _ in 0 ..< 6 where !app.tabBars.buttons["Music"].hasFocus { press(.right) }
        // The page of the album is still open: the marked track stays.
        let marked = app.buttons.matching(NSPredicate(format: "value == %@", "Now playing")).firstMatch
        XCTAssertTrue(marked.waitForExistence(timeout: 10), focused())
        shot("music-after-video")
        let track = marked.identifier
        // Longer than a track of the fixture.
        Thread.sleep(forTimeInterval: 11)
        XCTAssertEqual(marked.identifier, track)
    }
}
