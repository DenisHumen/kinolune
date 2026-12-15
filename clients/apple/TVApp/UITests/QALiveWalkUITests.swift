// SPDX-License-Identifier: MPL-2.0
// QA-TVOS-LIVE (2026-12-08): a live pass with the Siri Remote on a copy of
// a real library in the simulator's app container. Skipped unless the test
// runner gets QA_DIR (`TEST_RUNNER_QA_DIR=<dir> xcodebuild test …`): a log
// with timings and focus (`qa-log.txt`) and screenshots go there. The
// screenshots show the library: do not commit them.
import XCTest

final class QALiveWalkUITests: XCTestCase {
    private var outDir: URL!
    private var step = 0
    private let remote = XCUIRemote.shared
    private var log: [String] = []

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["QA_DIR"], !dir.isEmpty else {
            throw XCTSkip("QA_DIR not set")
        }
        outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        continueAfterFailure = true
    }

    override func tearDown() {
        if let outDir {
            try? log.joined(separator: "\n").write(to: outDir.appendingPathComponent("qa-log.txt"), atomically: true, encoding: .utf8)
        }
    }

    private func note(_ s: String) { log.append(s); print("QA " + s) }

    private func shot(_ name: String, settle: TimeInterval = 2) {
        Thread.sleep(forTimeInterval: settle)
        step += 1
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: outDir.appendingPathComponent(String(format: "%02d-%@.png", step, name)))
    }

    private func press(_ b: XCUIRemote.Button, _ n: Int = 1, gap: TimeInterval = 0.35) {
        for _ in 0 ..< n { remote.press(b); Thread.sleep(forTimeInterval: gap) }
    }

    private func focused(_ app: XCUIApplication) -> String {
        let f = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return f.exists ? "\(f.identifier) «\(f.label)»" : "none"
    }

    private func wait(_ el: XCUIElement, _ t: TimeInterval) -> (Bool, Double) {
        let s = Date()
        let ok = el.waitForExistence(timeout: t)
        return (ok, Date().timeIntervalSince(s))
    }

    private func cards(_ app: XCUIApplication) -> Int {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'")).count
    }

    private func texts(_ app: XCUIApplication, _ prefix: String) -> [String] {
        app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0.contains(prefix) }
    }

    func testLiveWalk() {
        let app = XCUIApplication()
        let t0 = Date()
        app.launch()
        note(String(format: "launch() returned after %.2fs", Date().timeIntervalSince(t0)))
        // Does Home flash before the picker?
        var sawHomeFirst = false
        var picker = false
        for _ in 0 ..< 300 {
            if app.staticTexts["profile-picker"].exists { picker = true; break }
            if app.staticTexts["screen-home"].exists { sawHomeFirst = true }
            if sawHomeFirst, app.staticTexts["screen-home"].exists, Date().timeIntervalSince(t0) > 20 { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        note(String(format: "first gate: picker=%@ homeSeenBeforePicker=%@ at %.2fs", "\(picker)", "\(sawHomeFirst)", Date().timeIntervalSince(t0)))
        shot("launch", settle: 1)
        if picker {
            let ps = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'profile-'"))
            note("profiles on picker: \(ps.count); focus: \(focused(app))")
            let t1 = Date()
            press(.select)
            let (ok, _) = wait(app.staticTexts["screen-home"], 20)
            note(String(format: "picker -> home %@ %.2fs", "\(ok)", Date().timeIntervalSince(t1)))
        }
        let rowsReady = Date()
        _ = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'")).firstMatch.waitForExistence(timeout: 20)
        note(String(format: "home first card after %.2fs (since launch %.2fs)", Date().timeIntervalSince(rowsReady), Date().timeIntervalSince(t0)))
        note("home texts rows: \(["Continue Watching", "Recently Added Movies", "Recently Added Shows"].map { "\($0)=\(app.staticTexts[$0].exists)" })")
        note("home cards: \(cards(app))")
        shot("home", settle: 6)

        // Continue Watching: first card → detail.
        press(.down)
        note("home focus: \(focused(app))")
        shot("home-focus", settle: 2)
        let td = Date()
        press(.select)
        let (dOK, _) = wait(app.staticTexts["detail-title"], 10)
        note(String(format: "detail from continue: %@ %.2fs; play=%@; pct=%@", "\(dOK)", Date().timeIntervalSince(td), app.buttons["detail-play"].label, "\(texts(app, "% watched"))"))
        note("detail facts: \(app.staticTexts["detail-facts"].exists ? app.staticTexts["detail-facts"].label : "-")")
        shot("detail-continue", settle: 4)
        press(.select)
        shot("play-alert", settle: 1)
        note("alert: \(app.alerts.firstMatch.exists ? app.alerts.firstMatch.label : "none")")
        press(.select)
        press(.menu)

        // Continue row: walk right through every card, open the second.
        press(.right)
        note("continue[1] focus: \(focused(app))")
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        note("detail continue[1]: play=\(app.buttons["detail-play"].label) pct=\(texts(app, "% watched")) goToShow=\(app.buttons["detail-go-to-show"].exists)")
        shot("detail-continue-2", settle: 3)
        if app.buttons["detail-go-to-show"].exists {
            press(.right)
            note("focus before go-to-show: \(focused(app))")
            press(.select)
            Thread.sleep(forTimeInterval: 3)
            note("after go-to-show title=\(app.staticTexts["detail-title"].exists) seasons=\(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'season-tab-'")).count)")
            shot("go-to-show", settle: 2)
            press(.menu)
        }
        press(.menu)

        // Row 2 and 3.
        press(.down)
        note("row2 focus: \(focused(app))")
        shot("home-row2", settle: 3)
        press(.down)
        note("row3 focus: \(focused(app))")
        shot("home-row3", settle: 3)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 2)
        let seasons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'season-tab-'"))
        note("show detail facts=\(app.staticTexts["detail-facts"].exists ? app.staticTexts["detail-facts"].label : "-") seasonTabs=\(seasons.count) cards=\(cards(app))")
        shot("show-detail", settle: 3)
        press(.down)
        note("show focus after down: \(focused(app))")
        press(.right)
        note("show focus after right: \(focused(app))")
        shot("show-season2", settle: 2)
        press(.down)
        note("episode focus: \(focused(app))")
        shot("show-episodes", settle: 2)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        note("episode detail: \(app.staticTexts["detail-facts"].exists ? app.staticTexts["detail-facts"].label : "-") play=\(app.buttons["detail-play"].label)")
        shot("episode-detail", settle: 3)
        press(.menu)
        press(.menu)
        press(.menu)

        // Movies grid.
        press(.up, 6)
        let tg = Date()
        press(.right)
        let (gOK, _) = wait(app.staticTexts["grid-count"], 10)
        note(String(format: "movies grid: %@ count=%@ %.2fs", "\(gOK)", gOK ? app.staticTexts["grid-count"].label : "-", Date().timeIntervalSince(tg)))
        shot("movies", settle: 5)
        press(.down)
        let ts = Date()
        press(.down, 8, gap: 0.15)
        note(String(format: "movies 8 downs %.2fs focus=%@", Date().timeIntervalSince(ts), focused(app)))
        shot("movies-scrolled", settle: 3)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        note("movie detail facts=\(app.staticTexts["detail-facts"].exists ? app.staticTexts["detail-facts"].label : "-") overview=\(app.staticTexts["detail-overview"].exists)")
        shot("movie-detail", settle: 3)
        press(.menu)
        press(.menu)

        // Shows grid.
        press(.up, 12, gap: 0.15)
        press(.right)
        let (sOK, _) = wait(app.staticTexts["screen-tv-shows"], 10)
        note("shows grid: \(sOK) count=\(app.staticTexts["grid-count"].exists ? app.staticTexts["grid-count"].label : "-")")
        shot("shows", settle: 5)
        press(.down)
        press(.down, 4, gap: 0.15)
        note("shows focus: \(focused(app))")
        shot("shows-scrolled", settle: 3)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 2)
        note("show2 facts=\(app.staticTexts["detail-facts"].exists ? app.staticTexts["detail-facts"].label : "-") seasonTabs=\(seasons.count)")
        shot("show2-detail", settle: 2)
        press(.menu)
        press(.menu)

        // Other tabs, Settings, Status.
        press(.up, 12, gap: 0.15)
        for name in ["twitch", "music", "search", "settings"] {
            press(.right)
            shot("tab-" + name, settle: 2)
        }
        press(.down)
        note("settings focus: \(focused(app))")
        shot("settings", settle: 2)
        let status = app.buttons["settings-status"]
        if status.exists {
            for _ in 0 ..< 10 where !status.hasFocus { press(.down) }
            press(.select)
            _ = app.staticTexts["screen-status"].waitForExistence(timeout: 10)
            shot("status", settle: 3)
            note("status texts: \(app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0.contains("source") || $0.contains("Source") || $0.contains("scan") || $0.contains("Scan") || $0.contains("db") })")
            press(.down, 15, gap: 0.2)
            shot("status-bottom", settle: 2)
            press(.menu)
        }
        // Switch profile.
        let sw = app.buttons["settings-switch-profile"]
        if sw.exists {
            for _ in 0 ..< 10 where !sw.hasFocus { press(.up) }
            press(.select)
            let (pOK, _) = wait(app.staticTexts["profile-picker"], 10)
            note("switch → picker \(pOK) focus=\(focused(app))")
            press(.right)
            let t2 = Date()
            press(.select)
            let (hOK, _) = wait(app.staticTexts["screen-home"], 20)
            note(String(format: "second profile home %@ %.2fs cards=%d", "\(hOK)", Date().timeIntervalSince(t2), cards(app)))
            shot("home-profile2", settle: 5)
        }
    }

    /// An item that disappears from the library while Home shows it (a scan
    /// on another device marked its file missing). The runner writes
    /// `home-ready` to QA_DIR and waits for `go` before opening the card.
    func testStaleContinueCard() {
        let app = XCUIApplication()
        app.launch()
        if app.staticTexts["profile-picker"].waitForExistence(timeout: 15) { press(.select) }
        _ = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'")).firstMatch.waitForExistence(timeout: 20)
        press(.down)
        note("stale: focus \(focused(app))")
        try? "ready".write(to: outDir.appendingPathComponent("home-ready"), atomically: true, encoding: .utf8)
        let go = outDir.appendingPathComponent("go")
        for _ in 0 ..< 240 where !FileManager.default.fileExists(atPath: go.path) { Thread.sleep(forTimeInterval: 0.5) }
        press(.select)
        Thread.sleep(forTimeInterval: 4)
        note("stale: detail title=\(app.staticTexts["detail-title"].exists) play=\(app.buttons["detail-play"].exists) texts=\(app.staticTexts.allElementsBoundByIndex.prefix(8).map(\.label))")
        shot("stale-detail", settle: 1)
        press(.menu)
        Thread.sleep(forTimeInterval: 2)
        note("stale: back on home=\(app.staticTexts["screen-home"].exists) cards=\(cards(app))")
    }

    private func focusedID(_ app: XCUIApplication) -> String {
        let f = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return f.exists ? f.identifier : ""
    }

    /// Presses `dir` until the focused element's identifier starts with `prefix`.
    @discardableResult
    private func focus(_ app: XCUIApplication, _ prefix: String, _ dir: XCUIRemote.Button, max: Int = 20) -> Bool {
        func hit() -> Bool {
            let f = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            return f.exists && (f.identifier.hasPrefix(prefix) || f.label.hasPrefix(prefix))
        }
        for _ in 0 ..< max {
            if hit() { return true }
            press(dir, gap: 0.5)
        }
        return hit()
    }

    private func toTabBar(_ app: XCUIApplication) {
        let tabs: Set = ["Home", "Movies", "TV Shows", "Twitch", "Music", "Search", "Settings"]
        for _ in 0 ..< 15 {
            let f = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            if f.exists, tabs.contains(f.label) { return }
            press(.up, gap: 0.4)
        }
    }

    private func enterHome(_ app: XCUIApplication) -> Date {
        let t0 = Date()
        app.launch()
        if app.staticTexts["profile-picker"].waitForExistence(timeout: 20) {
            Thread.sleep(forTimeInterval: 1)
            focus(app, "profile-1", .left, max: 3)
            press(.select)
        }
        _ = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'")).firstMatch.waitForExistence(timeout: 20)
        return t0
    }

    /// Focus after Back, Play alert, seasons, Status, profile switch.
    func testTargeted() {
        let app = XCUIApplication()
        let t0 = enterHome(app)
        note(String(format: "T home ready %.2fs", Date().timeIntervalSince(t0)))
        Thread.sleep(forTimeInterval: 3)
        note("T initial focus: \(focused(app))")
        press(.down)
        press(.right)
        let opened = focusedID(app)
        note("T focus before open: \(focused(app))")
        var t = Date()
        press(.select, gap: 0)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        note(String(format: "T detail open %.2fs", Date().timeIntervalSince(t)))
        Thread.sleep(forTimeInterval: 1.5)
        note("T detail focus: \(focused(app))")
        press(.menu)
        Thread.sleep(forTimeInterval: 1.5)
        note("T after Back focus: \(focused(app)) (opened \(opened)) homeVisible=\(app.staticTexts["screen-home"].exists)")
        shot("T-after-back", settle: 0.5)

        // Play alert, then Back.
        focus(app, "card-", .down, max: 3)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 1)
        focus(app, "detail-play", .left, max: 3)
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        note("T alert shown=\(app.alerts.firstMatch.exists) focus=\(focused(app))")
        shot("T-play-alert", settle: 0.5)
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        note("T after OK alert=\(app.alerts.firstMatch.exists) detail=\(app.staticTexts["detail-title"].exists) focus=\(focused(app))")
        press(.menu)
        Thread.sleep(forTimeInterval: 1.5)
        note("T after OK+Back detail=\(app.staticTexts["detail-title"].exists) home=\(app.staticTexts["screen-home"].exists) focus=\(focused(app))")

        // Shows tab: a show with several seasons.
        toTabBar(app)
        note("T tab focus: \(focused(app))")
        for _ in 0 ..< 3 { if app.staticTexts["screen-tv-shows"].exists { break }; press(.right, gap: 1) }
        note("T shows tab=\(app.staticTexts["screen-tv-shows"].exists) count=\(app.staticTexts["grid-count"].exists ? app.staticTexts["grid-count"].label : "-")")
        press(.down)
        t = Date()
        press(.down, 12, gap: 0.2)
        note(String(format: "T shows 12 downs %.2fs focus=%@", Date().timeIntervalSince(t), focused(app)))
        shot("T-shows-bottom", settle: 1)
    }

    func testShowSeasons() {
        let app = XCUIApplication()
        _ = enterHome(app)
        Thread.sleep(forTimeInterval: 2)
        toTabBar(app)
        for _ in 0 ..< 3 { if app.staticTexts["screen-tv-shows"].exists { break }; press(.right, gap: 1) }
        press(.down)
        Thread.sleep(forTimeInterval: 1)
        note("S grid focus: \(focused(app))")
        var found = false
        for i in 0 ..< 14 {
            guard focusedID(app).hasPrefix("card-") else { note("S lost focus: \(focused(app))"); break }
            press(.select)
            guard app.staticTexts["detail-title"].waitForExistence(timeout: 10) else { note("S no detail"); break }
            Thread.sleep(forTimeInterval: 1.5)
            let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'season-tab-'")).count
            note("T show[\(i)] facts=\(app.staticTexts["detail-facts"].exists ? app.staticTexts["detail-facts"].label : "-") tabs=\(tabs)")
            if tabs >= 2 { found = true; break }
            press(.menu)
            Thread.sleep(forTimeInterval: 1.5)
            press(.right)
        }
        if found {
            shot("T-show-detail", settle: 1)
            let ok = focus(app, "season-tab-", .down, max: 4)
            note("T season tab focus ok=\(ok) \(focused(app))")
            press(.right)
            Thread.sleep(forTimeInterval: 1)
            note("T season after right: \(focused(app))")
            let ep = focus(app, "card-", .down, max: 3)
            note("T episode focus ok=\(ep) \(focused(app))")
            shot("T-show-season2", settle: 1)
            press(.right, 3)
            note("T episode after 3 right: \(focused(app))")
            press(.select)
            _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
            Thread.sleep(forTimeInterval: 1)
            note("T episode detail facts=\(app.staticTexts["detail-facts"].exists ? app.staticTexts["detail-facts"].label : "-") play=\(app.buttons["detail-play"].exists ? app.buttons["detail-play"].label : "-")")
            shot("T-episode", settle: 1)
            press(.menu)
            Thread.sleep(forTimeInterval: 1.5)
            note("T back to show focus: \(focused(app))")
            press(.menu)
        }
    }

    func testSettingsProfiles() {
        let app = XCUIApplication()
        _ = enterHome(app)
        Thread.sleep(forTimeInterval: 2)
        var t = Date()
        toTabBar(app)
        for _ in 0 ..< 6 { if app.otherElements["screen-settings"].exists || app.staticTexts["screen-settings"].exists || app.buttons["settings-status"].exists { break }; press(.right, gap: 0.8) }
        press(.down)
        let st = focus(app, "Status", .down, max: 15)
        note("T status focus ok=\(st) \(focused(app))")
        t = Date()
        press(.select)
        let (sOK, _) = wait(app.descendants(matching: .any)["screen-status"], 10)
        Thread.sleep(forTimeInterval: 2)
        note(String(format: "T status open=%@ %.2fs", "\(sOK)", Date().timeIntervalSince(t)))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'status-'")).allElementsBoundByIndex.map { "\($0.identifier)=\($0.label)" }
        note("T status rows: \(rows)")
        shot("T-status", settle: 0.5)
        press(.down, 14, gap: 0.3)
        shot("T-status-bottom", settle: 0.5)
        press(.menu)
        Thread.sleep(forTimeInterval: 1)
        let sw = focus(app, "Switch Profile", .up, max: 20)
        note("T switch focus ok=\(sw)")
        press(.select)
        let (pOK, _) = wait(app.staticTexts["profile-picker"], 10)
        note("T picker=\(pOK) focus=\(focused(app))")
        shot("T-picker", settle: 0.5)
        press(.right)
        note("T picker focus after right: \(focused(app))")
        t = Date()
        press(.select)
        let (hOK, _) = wait(app.descendants(matching: .any)["screen-home"], 20)
        Thread.sleep(forTimeInterval: 2)
        note(String(format: "T profile2 home=%@ %.2fs cards=%d rows=%@", "\(hOK)", Date().timeIntervalSince(t), cards(app), "\(["Continue Watching", "Recently Added Movies", "Recently Added Shows"].map { "\($0)=\(app.staticTexts[$0].exists)" })"))
        shot("T-profile2-home", settle: 3)
        note("T profile2 tab: \(focused(app))")
    }

    func testGridBackAndSeasons() {
        let app = XCUIApplication()
        _ = enterHome(app)
        Thread.sleep(forTimeInterval: 2)
        // Seasons via Continue Watching → Go to Show (a show with several seasons).
        focus(app, "card-", .down, max: 3)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 1)
        focus(app, "detail-go-to-show", .right, max: 3)
        press(.select)
        Thread.sleep(forTimeInterval: 2)
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'season-tab-'"))
        note("G show tabs=\(tabs.count) ids=\(tabs.allElementsBoundByIndex.map(\.identifier))")
        let ok = focus(app, "season-tab-", .down, max: 4)
        note("G tab focus ok=\(ok) \(focused(app)) episodes=\(cards(app))")
        shot("G-season1", settle: 1)
        press(.right)
        Thread.sleep(forTimeInterval: 1.5)
        note("G after right: \(focused(app)) episodes=\(cards(app)) firstEp=\(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'")).firstMatch.label)")
        shot("G-season2", settle: 1)
        press(.right)
        Thread.sleep(forTimeInterval: 1.5)
        note("G after right2: \(focused(app)) episodes=\(cards(app)) firstEp=\(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card-'")).firstMatch.label)")
        let ep = focus(app, "card-", .down, max: 3)
        note("G episode ok=\(ep) \(focused(app))")
        press(.right, 2)
        let epID = focusedID(app)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 1)
        note("G episode detail facts=\(app.staticTexts["detail-facts"].exists ? app.staticTexts["detail-facts"].label : "-") play=\(app.buttons["detail-play"].exists ? app.buttons["detail-play"].label : "-")")
        shot("G-episode", settle: 1)
        press(.menu)
        Thread.sleep(forTimeInterval: 2)
        note("G back on show: focus=\(focused(app)) (opened \(epID))")
        let sel = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'season-tab-' AND isSelected == true")).allElementsBoundByIndex.map(\.identifier)
        note("G back on show: selected season=\(sel) episodesHeader=\(app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0.contains("episodes") })")
        shot("G-back-on-show", settle: 0.5)
        press(.menu)
        Thread.sleep(forTimeInterval: 1.5)
        press(.menu)
        Thread.sleep(forTimeInterval: 1.5)
        // Movies grid: open, Back, Right.
        toTabBar(app)
        press(.right, gap: 1)
        press(.down)
        Thread.sleep(forTimeInterval: 1)
        press(.right, 2)
        let before = focusedID(app)
        press(.select)
        _ = app.staticTexts["detail-title"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 1.5)
        press(.menu)
        Thread.sleep(forTimeInterval: 0.3)
        note("G grid back focus(0.3s)=\(focused(app)) opened=\(before)")
        Thread.sleep(forTimeInterval: 1.5)
        note("G grid back focus(1.8s)=\(focused(app))")
        press(.right)
        Thread.sleep(forTimeInterval: 0.5)
        note("G grid after right=\(focused(app))")
        shot("G-grid-after-back", settle: 0.5)
        press(.right)
        Thread.sleep(forTimeInterval: 0.5)
        note("G grid after right2=\(focused(app))")
    }
}
