// SPDX-License-Identifier: MPL-2.0
// TV-011: PIN scenarios on the Siri Remote over the made-up household
// (`-fixture-library -fixture-profiles`, FixtureProfiles): the picker at
// launch, a kid profile entered without its PIN, leaving it only with the
// parent PIN, the parent's own PIN, locked Settings of a kid profile, the
// wrong-PIN backoff, App Lock, and Status closed when Settings lock again. Every key is reached with the arrows and
// pressed with Select: no touch keyboard.
import XCTest

final class ProfileUITests: XCTestCase {
    /// Made-up PINs of FixtureProfiles.
    private let parentPin = "1234"
    private let kidPin = "0000"
    private let parentID = 1
    private let guestID = 2
    private let kidID = 3

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(kidActive: Bool = false, appLock: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-fixture-library", "-fixture-profiles"]
        if kidActive { app.launchArguments.append("-fixture-kid-active") }
        if appLock { app.launchArguments.append("-fixture-app-lock") }
        app.launch()
        return app
    }

    // MARK: - Scenarios

    func testKidProfileIsEnteredWithoutItsPin() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 20))
        attachScreenshot("profile-picker")
        choose(profile: kidID, in: app)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.otherElements["pin-pad"].exists)
        // The kid sees only part of the library.
        XCTAssertEqual(movieCount(in: app), "6")
    }

    func testLeavingTheKidProfileNeedsTheParentPin() {
        let app = launch(kidActive: true)
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 20))
        choose(profile: guestID, in: app)
        XCTAssertTrue(app.otherElements["pin-pad"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["pin-title"].label, "Enter the parent PIN")

        // The kid's own PIN does not let them out.
        enterPin(kidPin, in: app)
        XCTAssertTrue(app.staticTexts["pin-error"].waitForExistence(timeout: 10))
        attachScreenshot("pin-wrong")

        enterPin(parentPin, in: app)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.otherElements["pin-pad"].exists)
        XCTAssertEqual(movieCount(in: app), "14")
    }

    func testMenuOnTheParentPadReturnsToThePicker() {
        let app = launch(kidActive: true)
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 20))
        choose(profile: guestID, in: app)
        XCTAssertTrue(app.otherElements["pin-pad"].waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.otherElements["pin-pad"].exists)
    }

    func testTheParentProfileAsksItsOwnPin() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 20))
        choose(profile: parentID, in: app)
        XCTAssertTrue(app.otherElements["pin-pad"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["pin-title"].label, "Enter the PIN of Parent")
        attachScreenshot("pin-pad")
        enterPin(parentPin, in: app)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))
    }

    func testSettingsOfTheKidProfileAreLockedByTheParentPin() {
        let app = launch(kidActive: true)
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 20))
        choose(profile: kidID, in: app)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))

        openSettings(in: app)
        XCTAssertTrue(app.otherElements["settings-locked"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["settings-app-lock"].exists)
        attachScreenshot("settings-locked")
        XCUIRemote.shared.press(.down)
        enterPin(parentPin, in: app)
        XCTAssertTrue(app.buttons["settings-profile"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.otherElements["settings-locked"].exists)
        attachScreenshot("settings-unlocked")

        // Leaving Settings locks them again.
        let settingsTab = app.tabBars.buttons["Settings"]
        for _ in 0 ..< 3 where !settingsTab.hasFocus {
            XCUIRemote.shared.press(.menu)
        }
        // The focus moves after the press has been handled: wait for it
        // (an immediate check failed now and then, also on main).
        waitForFocus(settingsTab)
        XCUIRemote.shared.press(.left)
        // BUG-164: the section shown is the proof that Settings were left. The
        // focus itself is not: after a moment on the tab the system's search
        // field takes it to its keyboard. Up brings it back to the tab bar;
        // Menu is not used here, as Menu on the tab bar sends the app to the
        // background.
        XCTAssertTrue(app.staticTexts["search-start"].waitForExistence(timeout: 10))
        focusSettingsTab(in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.otherElements["settings-locked"].waitForExistence(timeout: 10))
    }

    /// Moves the focus to the Settings tab, the last one: up until the tab
    /// bar has the focus, then right. Each press is given time to land.
    private func focusSettingsTab(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let settingsTab = app.tabBars.buttons["Settings"]
        let focusedTab = app.tabBars.buttons.matching(NSPredicate(format: "hasFocus == true"))
        for _ in 0 ..< 12 {
            Thread.sleep(forTimeInterval: 0.8)
            if settingsTab.hasFocus { return }
            XCUIRemote.shared.press(focusedTab.count > 0 ? .right : .up)
        }
        waitForFocus(settingsTab, file: file, line: line)
    }

    /// Waits up to 5 s for [element] to take the focus.
    private func waitForFocus(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: element)
        if XCTWaiter().wait(for: [focused], timeout: 5) != .completed {
            XCTFail("\(element) has no focus", file: file, line: line)
        }
    }

    func testStatusOpenedFromUnlockedSettingsLocksOnReturn() {
        let app = launch(kidActive: true)
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 20))
        choose(profile: kidID, in: app)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))
        openSettings(in: app)
        XCTAssertTrue(app.otherElements["settings-locked"].waitForExistence(timeout: 10))
        XCUIRemote.shared.press(.down)
        enterPin(parentPin, in: app)
        XCTAssertTrue(app.buttons["settings-profile"].waitForExistence(timeout: 10))
        XCTAssertTrue(moveDown(to: app.cells.containing(.button, identifier: "settings-status")))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["status-db-path"].waitForExistence(timeout: 10))

        // The app goes to the background and comes back: the parent PIN
        // pad, not the Status page a parent had opened.
        XCUIRemote.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
            || app.wait(for: .runningBackgroundSuspended, timeout: 10))
        app.activate()
        XCTAssertTrue(app.otherElements["settings-locked"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["status-db-path"].exists)
    }

    func testFiveWrongPinsLockThePad() {
        let app = launch(kidActive: true)
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 20))
        choose(profile: guestID, in: app)
        XCTAssertTrue(app.otherElements["pin-pad"].waitForExistence(timeout: 10))
        for _ in 0 ..< 5 { enterPin("9999", in: app) }
        XCTAssertTrue(app.staticTexts["pin-locked"].waitForExistence(timeout: 10))
        attachScreenshot("pin-locked")
        // Even the right PIN is not checked now.
        enterPin(parentPin, in: app, waitForOK: false)
        XCTAssertTrue(app.otherElements["pin-pad"].exists)
        XCTAssertFalse(app.staticTexts["screen-home"].exists)
    }

    func testAppLockAsksAPinAtLaunch() {
        let app = launch(appLock: true)
        XCTAssertTrue(app.otherElements["pin-pad"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.staticTexts["pin-title"].label, "Enter your PIN")
        // Menu does not skip App Lock (it leaves the app, which stays locked).
        enterPin("4321", in: app)
        XCTAssertTrue(app.staticTexts["pin-error"].waitForExistence(timeout: 10))
        enterPin(parentPin, in: app)
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 10))
    }

    func testStatusScreenShowsTheLibrary() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["profile-picker"].waitForExistence(timeout: 20))
        choose(profile: guestID, in: app)
        XCTAssertTrue(app.staticTexts["screen-home"].waitForExistence(timeout: 10))
        openSettings(in: app)
        XCTAssertTrue(app.buttons["settings-profile"].waitForExistence(timeout: 10))
        // A list row takes the focus as its cell.
        XCTAssertTrue(moveDown(to: app.cells.containing(.button, identifier: "settings-status")))
        XCUIRemote.shared.press(.select)
        attachScreenshot("status-opened")
        XCTAssertTrue(app.buttons["status-db-path"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["status-movies"].label.contains("14"), app.buttons["status-movies"].label)
        XCTAssertTrue(app.buttons["status-core-version"].exists)
        attachScreenshot("status")
    }

    // MARK: - Remote helpers

    /// The picker: moves to the avatar of `profile` and selects it.
    private func choose(profile id: Int, in app: XCUIApplication) {
        let target = app.buttons["profile-\(id)"]
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        let ids = [parentID, guestID, kidID]
        for _ in 0 ..< 6 {
            if target.hasFocus { break }
            let focused = ids.firstIndex { app.buttons["profile-\($0)"].hasFocus } ?? 0
            let wanted = ids.firstIndex(of: id)!
            XCUIRemote.shared.press(wanted > focused ? .right : .left)
        }
        XCTAssertTrue(target.takesFocus(), "profile-\(id) has no focus")
        XCUIRemote.shared.press(.select)
    }

    /// Position of a key on the 3×4 pad.
    private func position(of key: String) -> (row: Int, column: Int) {
        let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["delete", "0", "ok"]]
        for (r, row) in rows.enumerated() {
            if let c = row.firstIndex(of: key) { return (r, c) }
        }
        fatalError("no key \(key)")
    }

    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "delete", "0", "ok"]

    private func focusedKey(in app: XCUIApplication) -> String? {
        keys.first { app.buttons["pin-key-\($0)"].hasFocus }
    }

    /// Where the pad's focus is, found once per PIN (each `hasFocus` query
    /// is slow); afterwards the moves are counted.
    private var padFocus: (row: Int, column: Int)?

    /// Moves the focus to `key` with the arrows.
    private func move(to key: String, in app: XCUIApplication) {
        if padFocus == nil {
            for _ in 0 ..< 3 {
                if let current = focusedKey(in: app) {
                    padFocus = position(of: current)
                    break
                }
                // Nothing focused yet: a press wakes the focus engine.
                XCUIRemote.shared.press(.down)
            }
        }
        guard let from = padFocus else {
            XCTFail("no pad key has the focus")
            return
        }
        let to = position(of: key)
        for _ in 0 ..< abs(to.row - from.row) { XCUIRemote.shared.press(to.row > from.row ? .down : .up) }
        for _ in 0 ..< abs(to.column - from.column) {
            XCUIRemote.shared.press(to.column > from.column ? .right : .left)
        }
        padFocus = to
    }

    /// Types `pin` key by key and presses OK.
    private func enterPin(_ pin: String, in app: XCUIApplication, waitForOK: Bool = true) {
        XCTAssertTrue(app.buttons["pin-key-1"].waitForExistence(timeout: 10))
        padFocus = nil
        for digit in pin {
            move(to: String(digit), in: app)
            XCUIRemote.shared.press(.select)
        }
        let ok = app.buttons["pin-key-ok"]
        if waitForOK {
            let enabled = NSPredicate(format: "isEnabled == true")
            expectation(for: enabled, evaluatedWith: ok)
            waitForExpectations(timeout: 5)
        }
        move(to: "ok", in: app)
        XCTAssertTrue(ok.takesFocus(), "OK has no focus")
        XCUIRemote.shared.press(.select)
    }

    private func openSettings(in app: XCUIApplication) {
        let remote = XCUIRemote.shared
        remote.press(.up)
        remote.press(.up)
        for _ in 0 ..< 6 { remote.press(.right) }
        XCTAssertTrue(app.tabBars.buttons["Settings"].takesFocus())
    }

    private func movieCount(in app: XCUIApplication) -> String {
        let remote = XCUIRemote.shared
        remote.press(.up)
        remote.press(.up)
        remote.press(.right)
        let count = app.staticTexts["grid-count"]
        XCTAssertTrue(app.staticTexts["screen-movies"].waitForExistence(timeout: 10))
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        return count.label
    }

    /// Presses down until the only match of `row` has the focus (a Settings
    /// list). While the list scrolls, a reused cell can match for a moment
    /// too: asking a single element for its focus would fail the test then,
    /// counting does not.
    private func moveDown(to row: XCUIElementQuery) -> Bool {
        let focused = row.matching(NSPredicate(format: "hasFocus == true"))
        for _ in 0 ..< 24 {
            // The list scrolls while the focus moves: let it rest first.
            Thread.sleep(forTimeInterval: 0.6)
            if focused.count > 0 {
                if row.count == 1 { return true }
                // Still two: look again, a press would leave the row.
                continue
            }
            XCUIRemote.shared.press(.down)
        }
        return row.count == 1 && focused.count == 1
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
