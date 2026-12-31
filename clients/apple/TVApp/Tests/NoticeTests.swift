// SPDX-License-Identifier: MPL-2.0
// TV-014: the queue of banners and what they are about.
import PACore
import UIKit
import XCTest
@testable import TVApp

@MainActor
final class NoticeTests: XCTestCase {
    private func notice(_ id: String, _ title: String = "t") -> Notice {
        Notice(id: id, icon: .movie, title: title, detail: "")
    }

    private func center(_ seconds: Double = 60) -> NoticeCenter { NoticeCenter(pause: 0.05, seconds: { seconds }) }

    private func movie(_ n: Int, at: Int64) -> NewTitle {
        NewTitle(item: FixtureLibrary.movieList[n], addedAtMs: at)
    }

    func testOneAtATimeAndEachHidesByItself() async throws {
        let queue = center(0.3)
        queue.post(notice("a"))
        queue.post(notice("b"))
        XCTAssertEqual(queue.current?.id, "a")
        for _ in 0 ..< 60 where queue.current?.id != "b" { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(queue.current?.id, "b")
        for _ in 0 ..< 60 where queue.current != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(queue.current)
        // After the queue ran dry the next one shows at once.
        try await Task.sleep(for: .milliseconds(200))
        queue.post(notice("c"))
        XCTAssertEqual(queue.current?.id, "c")
    }

    func testTheSameIdReplacesAndTheOldestWaitingFallsOut() {
        let queue = center()
        queue.post(notice("a", "one"))
        queue.post(notice("a", "two"))
        XCTAssertEqual(queue.current?.title, "two")
        XCTAssertTrue(queue.waiting.isEmpty)
        for n in 0 ..< 7 { queue.post(notice("w\(n)")) }
        XCTAssertEqual(queue.waiting.map(\.id), ["w2", "w3", "w4", "w5", "w6"])
        queue.muted = true
        XCTAssertNil(queue.current)
        queue.post(notice("x"))
        XCTAssertNil(queue.current)
    }

    func testOnlyTitlesAddedWhileTheAppIsOpen() {
        let feeds = NoticeFeeds(center: center())
        feeds.library([movie(0, at: 10), movie(1, at: 20)])
        XCTAssertNil(feeds.center.current)
        // An older title that moved into the window is not news.
        feeds.library([movie(0, at: 10), movie(1, at: 20), movie(2, at: 5)])
        XCTAssertNil(feeds.center.current)
        feeds.library([movie(3, at: 30), movie(1, at: 20)])
        XCTAssertTrue(feeds.center.current?.title.hasPrefix(FixtureLibrary.movieList[3].title) == true)
        // The batch grows in the same card.
        feeds.library([movie(4, at: 31), movie(3, at: 30)])
        XCTAssertTrue(feeds.center.current?.detail.contains(FixtureLibrary.movieList[4].title) == true)
        XCTAssertTrue(feeds.center.waiting.isEmpty)
        // Another profile starts anew.
        feeds.reset()
        feeds.library([movie(5, at: 40)])
        XCTAssertNil(feeds.center.current)
    }

    func testAChannelThatGoesLive() {
        func channel(_ login: String, live: Bool) -> TwitchChannel {
            TwitchChannel(
                userId: "1", login: login, name: "Sample " + login, avatarUrl: nil, about: nil, favorite: true,
                stream: live ? TwitchStream(title: "A test", category: nil, viewers: 1, startedAtMs: nil, previewUrl: nil) : nil
            )
        }
        let feeds = NoticeFeeds(center: center())
        feeds.channels([channel("a", live: true), channel("b", live: false)])
        XCTAssertNil(feeds.center.current)
        feeds.channels(nil)
        feeds.channels([channel("a", live: true), channel("b", live: true)])
        XCTAssertEqual(feeds.center.current?.id, "live-b")
        XCTAssertTrue(feeds.center.waiting.isEmpty)
    }

    // MARK: LIB-030: the library repaired itself

    func testTheThreeWaysARepairIsTold() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let from = now.addingTimeInterval(-2 * 3600)
        let copy = NoticeFeeds.notice(for: LibraryRepairNotice(restoredFrom: from, userDataLost: true), now: now)
        let format = RelativeDateTimeFormatter()
        format.unitsStyle = .full
        format.locale = Locale.current
        let ago = format.localizedString(for: from, relativeTo: now)
        XCTAssertEqual(copy.id, "library-repair")
        XCTAssertEqual(copy.title, String(localized: "Library restored"))
        XCTAssertEqual(copy.detail, String(localized: "Its file was damaged, so a copy made \(ago) is back. Newer marks may be missing."))
        XCTAssertTrue(copy.detail.contains(ago), copy.detail)
        XCTAssertEqual(copy.seconds, 20)

        let withLoss = NoticeFeeds.notice(for: LibraryRepairNotice(restoredFrom: nil, userDataLost: true), now: now)
        XCTAssertEqual(withLoss.id, "library-repair")
        XCTAssertEqual(withLoss.title, String(localized: "Library restored"))
        XCTAssertEqual(withLoss.detail, String(localized: "Its file was damaged. Some marks and progress may be missing."))

        let whole = NoticeFeeds.notice(for: LibraryRepairNotice(restoredFrom: nil, userDataLost: false), now: now)
        XCTAssertEqual(whole.id, "library-repair")
        XCTAssertEqual(whole.title, String(localized: "Library restored"))
        XCTAssertEqual(whole.detail, String(localized: "Its file was damaged. Your marks and progress are safe."))
    }

    func testARepairUnderTheProfileGateIsToldAfterItOnce() {
        let feeds = NoticeFeeds(center: center())
        feeds.setMuted(true)
        feeds.took(LibraryRepairNotice(restoredFrom: nil, userDataLost: false))
        XCTAssertNil(feeds.center.current)
        XCTAssertNotNil(feeds.pendingRepair)
        feeds.setMuted(false)
        XCTAssertEqual(feeds.center.current?.id, "library-repair")
        XCTAssertNil(feeds.pendingRepair)
        feeds.center.clear()
        // Down again: nothing more to tell.
        feeds.setMuted(true)
        feeds.setMuted(false)
        XCTAssertNil(feeds.center.current)

        // On the screen when the gate comes up: told again after it.
        feeds.repaired(LibraryRepairNotice(restoredFrom: nil, userDataLost: true))
        feeds.setMuted(true)
        XCTAssertNil(feeds.center.current)
        feeds.setMuted(false)
        XCTAssertEqual(feeds.center.current?.id, "library-repair")
        XCTAssertTrue(feeds.center.waiting.isEmpty)
    }

    func testTheSameRepairAgainReplacesTheNotice() {
        let feeds = NoticeFeeds(center: center())
        feeds.repaired(LibraryRepairNotice(restoredFrom: nil, userDataLost: false))
        feeds.center.post(notice("other"))
        feeds.repaired(LibraryRepairNotice(restoredFrom: nil, userDataLost: true))
        XCTAssertEqual(feeds.center.current?.id, "library-repair")
        XCTAssertEqual(
            feeds.center.current?.detail,
            String(localized: "Its file was damaged. Some marks and progress may be missing.")
        )
        XCTAssertEqual(feeds.center.waiting.map(\.id), ["other"])
    }

    func testARepairAtLaunchReadsTheFoldersOnce() async throws {
        let setup = SetupModel()
        let feeds = NoticeFeeds(center: center())
        var fills = 0
        feeds.onRepairAtLaunch = {
            fills += 1
            setup.fillAfterRepair()
        }
        var library = FixtureLibrary()
        library.repairs = FixtureLibrary.RepairOnce(FixtureLibrary.sampleRepair)
        // The first read comes before the setup is open.
        await feeds.readRepair(from: library)
        XCTAssertEqual(feeds.center.current?.id, "library-repair")
        XCTAssertEqual(fills, 1)
        XCTAssertNil(setup.progress)
        await setup.open(service: FixtureSetup(hasPhone: false))
        XCTAssertNotNil(setup.progress, "the folders are read once the setup is open")
        // Told once; a repair of the open library has the core scan itself.
        await feeds.readRepair(from: library)
        feeds.took(FixtureLibrary.sampleRepair)
        XCTAssertEqual(fills, 1)
        setup.stopFilling()
        for _ in 0 ..< 200 where setup.report == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNotNil(setup.report)
    }

    // LIB-030 (1): the checkpoint on going to the background runs in
    // background time, off the main thread, and gives the time back after.
    func testTheCheckpointRunsInBackgroundTimeOffTheMainThread() async {
        let time = FakeBackgroundTime()
        let ran = Ran()
        await BackgroundCheckpoint.start(time: time) {
            ran.mark(onMain: Thread.isMainThread, granted: time.grantedNow)
        }.value
        XCTAssertEqual(ran.calls, 1)
        XCTAssertEqual(ran.onMain, false, "off the main thread")
        XCTAssertEqual(ran.granted, true, "inside background time")
        XCTAssertEqual(time.begun, 1)
        XCTAssertEqual(time.ended, 1, "the time is given back")
    }

    func testOutOfTimeGivesTheTimeBackOnce() async {
        let time = FakeBackgroundTime()
        let gate = DispatchSemaphore(value: 0)
        let task = BackgroundCheckpoint.start(time: time) { gate.wait() }
        time.expire()
        XCTAssertEqual(time.ended, 1)
        gate.signal()
        await task.value
        XCTAssertEqual(time.ended, 1, "given back once")
    }

    // MARK: SUB-047

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    func testAGiftIsToldAWeekBeforeOnTheLastDayAndAfter() {
        let end = date(20, 15)
        func at(_ now: Date) -> FreeEnd.Stage? { FreeEnd.stage(until: end, now: now) }
        XCTAssertNil(at(date(13, 14, 59)))
        XCTAssertEqual(at(date(13, 15)), .soon)
        XCTAssertEqual(at(date(19, 23, 59)), .soon)
        XCTAssertEqual(at(date(20, 0)), .today)
        XCTAssertEqual(at(date(20, 14, 59)), .today)
        XCTAssertEqual(at(end), .over)
        XCTAssertEqual(at(date(27, 14, 59)), .over)
        XCTAssertNil(at(date(27, 15)))
    }

    func testAGiftIsToldOnceAndNotUnderTheGate() throws {
        let suite = "app.kinolune.tests.free-end"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let end = date(20, 15)
        func told(_ until: Date?, _ now: Date, muted: Bool = false) -> String? {
            let feeds = NoticeFeeds(center: center())
            feeds.center.muted = muted
            feeds.freeEnds(until, now: now, defaults: defaults)
            return feeds.center.current?.title
        }
        XCTAssertNil(told(nil, date(14, 12)), "a subscriber has no such date")
        XCTAssertNil(told(end, date(14, 12), muted: true))
        XCTAssertNotNil(told(end, date(14, 12)), "what the gate hid is told later")
        XCTAssertNil(told(end, date(15, 12)))
        XCTAssertEqual(told(end, date(20, 12)), "Last day of free Kinolune+")
        XCTAssertNil(told(end, date(21, 12)), "the last day and the end are one occasion")
        // Another gift is another end.
        XCTAssertNotNil(told(date(25, 15), date(21, 12)))
    }
}

@MainActor
private final class FakeBackgroundTime: BackgroundTime {
    private(set) var begun = 0
    private(set) var ended = 0
    private var expired: (@MainActor @Sendable () -> Void)?
    private let open = NSLock()
    private nonisolated(unsafe) var openCount = 0

    /// Whether some background time is held now (read from any thread).
    nonisolated var grantedNow: Bool { open.withLock { openCount > 0 } }

    func begin(_: String, expired: @escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier {
        begun += 1
        self.expired = expired
        open.withLock { openCount += 1 }
        return UIBackgroundTaskIdentifier(rawValue: begun)
    }

    func end(_: UIBackgroundTaskIdentifier) {
        ended += 1
        open.withLock { openCount -= 1 }
    }

    func expire() { expired?() }
}

private final class Ran: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls = 0
    private(set) var onMain: Bool?
    private(set) var granted: Bool?

    func mark(onMain: Bool, granted: Bool) {
        lock.withLock {
            calls += 1
            self.onMain = onMain
            self.granted = granted
        }
    }
}
