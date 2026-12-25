// SPDX-License-Identifier: MPL-2.0
// EXT-005: the lines under a title, and that each language has all of them.
@testable import WatchApp
import WatchRemoteKit
import XCTest

final class CardTextTests: XCTestCase {
    private let minute = 60000

    private func episode(
        _ season: Int?, _ number: Int?, name: String? = nil, left: Int? = nil, seen: Bool = false
    ) -> WatchCard {
        WatchCard(
            id: "e1", kind: .episode, title: "Harbor Lights", name: name, season: season, episode: number,
            percent: left == nil ? nil : 46, leftMs: left, durationMs: 45 * minute, seen: seen)
    }

    func testProgressLineSaysTheEpisodeAndWhatIsLeft() {
        XCTAssertEqual(episode(1, 2, left: 24 * minute).progressLine, "Episode 2, 24 min left")
        XCTAssertEqual(episode(3, 2, left: 24 * minute).progressLine, "Season 3, episode 2, 24 min left")
    }

    func testNextEpisodeSaysItsLength() {
        XCTAssertEqual(episode(1, 3).progressLine, "Episode 3, 45 min")
    }

    func testLessThanAMinuteIsAMinute() {
        XCTAssertEqual(CardText.length(1000), "1 min")
    }

    func testEpisodeRow() {
        XCTAssertEqual(episode(1, 2, name: "Low Tide").episodeName, "2. Low Tide")
        XCTAssertEqual(episode(1, 2).episodeName, "Episode 2")
        XCTAssertEqual(episode(1, 1, seen: true).episodeLine, "Watched")
        XCTAssertEqual(episode(1, 2, left: 24 * minute).episodeLine, "24 min left")
    }

    func testPageOfAShowSpeaksOfTheEpisodeTheButtonStarts() {
        let show = WatchCard(id: "s1", kind: .show, title: "Harbor Lights", year: 2022)
        XCTAssertEqual(show.pageLine(episode(1, 2, left: 24 * minute)), "Episode 2, 24 min left")
        XCTAssertEqual(show.pageLine(nil), "2022")
    }

    func testPageOfAFilm() {
        let film = WatchCard(id: "m1", kind: .movie, title: "Salt Wind", year: 2021, durationMs: 50 * minute)
        XCTAssertEqual(film.pageLine(film), "2021, 50 min")
        XCTAssertEqual(film.spoken, "Salt Wind, 2021")
        XCTAssertEqual(film.kindLine, "Movie, 2021")
    }

    func testClock() {
        XCTAssertEqual(CardText.clock(1_325_000), "22:05")
        XCTAssertEqual(CardText.clock(3_723_000), "1:02:03")
        XCTAssertEqual(CardText.clock(-5), "0:00")
    }

    func testSpecials() {
        XCTAssertEqual(CardText.season(0), "Specials")
        XCTAssertEqual(CardText.season(2), "Season 2")
    }

    /// The five sentences of the contract, §1.7.
    func testRefusals() {
        XCTAssertEqual(WatchRefusal.noFile.text("Den"), "Den does not have this file")
        XCTAssertEqual(WatchRefusal.cannotOpen.text("Den"), "Den cannot open the file")
        XCTAssertEqual(WatchRefusal.openThere.text("Den"), "Open Kinolune on Den and choose your profile")
        XCTAssertEqual(WatchRefusal.disabled.text("Den"), "Control is turned off on Den")
        XCTAssertEqual(WatchRefusal.silent.text("Den"), "Den does not answer")
    }

    func testEachLanguageHasEachLineWithTheSameValues() throws {
        let english = try strings("en")
        XCTAssertFalse(english.isEmpty)
        for language in ["ru", "uk"] {
            let other = try strings(language)
            XCTAssertEqual(Set(other.keys), Set(english.keys), language)
            for (key, text) in other {
                XCTAssertFalse(text.isEmpty, "\(language): \(key)")
                XCTAssertEqual(values(text), values(key), "\(language): \(key)")
            }
        }
    }

    private func strings(_ language: String) throws -> [String: String] {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language))
        let list = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap(list as? [String: String])
    }

    /// `%1$lld` and `%lld` are the same value.
    private func values(_ text: String) -> [String] {
        text.matches(of: #/%(?:\d+\$)?(@|lld)/#).map { String($0.1) }.sorted()
    }
}
