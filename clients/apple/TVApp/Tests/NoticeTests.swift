// SPDX-License-Identifier: MPL-2.0
// TV-014: the queue of banners and what they are about.
import PACore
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
}
