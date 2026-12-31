// SPDX-License-Identifier: MPL-2.0
// DSN-055: the words under the card in focus and the order of the rows.
@testable import TVApp
import XCTest

final class HomeCardsTests: XCTestCase {
    func testAShortNameIsLargeAndALongOneIsSmall() {
        let short = LampName.fit("Sintel", size: 57)
        XCTAssertEqual(short.size, 57)
        XCTAssertLessThan(short.width, 300)
        let long = LampName.fit(String(repeating: "Long name ", count: 4), size: 57)
        XCTAssertEqual(long.size, 38)
        XCTAssertLessThanOrEqual(long.width, LampName.mostWidth)
        let endless = LampName.fit(String(repeating: "Long name ", count: 12), size: 57)
        XCTAssertEqual(endless.width, LampName.mostWidth)
        XCTAssertEqual(LampName.fit("Sintel", size: 38).size, 38)
    }

    func testWhatIsLeft() {
        XCTAssertEqual(TVItem.minutesLeft(progress: 0.5, durationMs: 6_240_000), 52)
        XCTAssertEqual(TVItem.minutesLeft(progress: 0.999, durationMs: 6_000_000), 1)
        XCTAssertNil(TVItem.minutesLeft(progress: 0, durationMs: 6_000_000))
        XCTAssertNil(TVItem.minutesLeft(progress: 0.5, durationMs: nil))
        XCTAssertEqual(TVItem.left(progress: 0.5, durationMs: 6_240_000), "52 min left")
        XCTAssertEqual(TVItem.left(progress: 0.46, durationMs: nil), "46% watched")
        XCTAssertNil(TVItem.left(progress: nil, durationMs: 6_000_000))
    }

    func testTheFactUnderTheName() {
        var film = TVItem(id: "m", kind: .movie, title: "Film")
        XCTAssertNil(film.homeFact)
        film.year = 2012
        film.durationMs = 720_000
        XCTAssertEqual(film.homeFact, "2012 · 12 min")
        film.progress = 0.25
        XCTAssertEqual(film.homeFact, "9 min left")

        var episode = TVItem(id: "e", kind: .episode, title: "Part")
        episode.season = 2
        episode.episode = 6
        episode.durationMs = 2_640_000
        episode.upNext = true
        XCTAssertEqual(episode.homeFact, "Up Next · S2 · E6 · 44 min")
        episode.upNext = false
        episode.progress = 0.5
        XCTAssertEqual(episode.homeFact, "S2 · E6 · 22 min left")
    }

    func testTheFirstRowIsTheFirstThatHasSomething() {
        let film = TVItem(id: "m", kind: .movie, title: "Film")
        let show = TVItem(id: "s", kind: .show, title: "Show")
        XCTAssertEqual(HomeContent(continueWatching: [film], recentShows: [show]).rows, [.continueWatching, .shows])
        XCTAssertEqual(HomeContent(recentMovies: [film], recentShows: [show]).lead.map(\.id), ["m"])
        XCTAssertTrue(HomeContent().lead.isEmpty)
    }
}

final class LightRingTests: XCTestCase {
    func testTheArcIsTheShareWatched() {
        XCTAssertNil(LightRing.share(nil))
        XCTAssertNil(LightRing.share(0))
        XCTAssertEqual(LightRing.share(0.46), 0.46)
        XCTAssertEqual(LightRing.share(0.001), 0.02, "a film just started shows something")
        XCTAssertEqual(LightRing.share(1.2), 1)
    }

    func testTheRingFitsItsButton() {
        for compact in [true, false] {
            XCTAssertLessThan(RingButtonStyle.ring(compact: compact), RingButtonStyle.height(compact: compact))
        }
    }
}
