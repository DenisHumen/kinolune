// SPDX-License-Identifier: MPL-2.0
// BUG-133: the episode Play of a show plays; TV-021: recent searches and
// the picture of a profile.
@testable import TVApp
import XCTest

final class NextEpisodeTests: XCTestCase {
    private func episode(
        _ season: Int, _ n: Int, at: Int64? = nil, watched: Bool = false, progress: Double? = nil
    ) -> TVItem {
        var e = TVItem(id: "e\(season)\(n)", kind: .episode, title: "E\(n)", season: season, episode: n)
        e.watched = watched
        e.progress = progress
        e.playedAtMs = at
        return e
    }

    private func next(_ episodes: [TVItem]) -> String? {
        SeasonGroup.next(in: SeasonGroup.group(episodes))?.id
    }

    func testNothingPlayedStartsWithTheFirstRegularEpisode() {
        XCTAssertEqual(next([episode(0, 1), episode(1, 1), episode(1, 2)]), "e11")
        XCTAssertNil(next([]))
    }

    func testAfterAFinishedEpisodeTheNextOneAlsoInTheNextSeason() {
        XCTAssertEqual(next([episode(1, 1, at: 1, watched: true), episode(1, 2)]), "e12")
        XCTAssertEqual(next([episode(1, 1, at: 1), episode(1, 2, at: 2, watched: true), episode(2, 1)]), "e21")
        XCTAssertEqual(next([episode(1, 1, at: 1, progress: 0.97), episode(1, 2)]), "e12")
    }

    func testAnEpisodeOpenedForAMomentStays() {
        XCTAssertEqual(next([episode(1, 1, at: 1, watched: true), episode(1, 2, at: 2), episode(1, 3)]), "e12")
        XCTAssertEqual(next([episode(1, 1), episode(1, 2, at: 2, progress: 0.4)]), "e12")
    }

    func testAFinishedShowStartsAgain() {
        XCTAssertEqual(next([episode(1, 1, at: 1, watched: true), episode(1, 2, at: 2, watched: true)]), "e11")
    }

    func testEpisodesMarkedTogether() {
        // Watched: after the last of them. Unwatched: from the first (BUG-439).
        XCTAssertEqual(
            next([episode(1, 1, at: 5, watched: true), episode(1, 2, at: 5, watched: true), episode(1, 3)]), "e13"
        )
        XCTAssertEqual(next([episode(1, 1, at: 5), episode(1, 2, at: 5), episode(1, 3, at: 5)]), "e11")
        XCTAssertEqual(
            next([episode(1, 1, at: 1, watched: true), episode(1, 2, at: 5), episode(1, 3, at: 5)]), "e12"
        )
    }

    func testRecentSearchesPerProfile() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "NextEpisodeTests"))
        defaults.removePersistentDomain(forName: "NextEpisodeTests")
        let one = RecentSearches(profile: 1, defaults: defaults)
        for words in ["a", "b", "c", "d", "e", "f", "g", "C"] { one.add(words) }
        XCTAssertEqual(one.all, ["C", "g", "f", "e", "d", "b"])
        XCTAssertEqual(RecentSearches(profile: 2, defaults: defaults).all, [])
        one.clear()
        XCTAssertEqual(one.all, [])
    }

    @MainActor
    func testAvatarReferences() {
        let photo = "twitch:1;color:2;https://example.invalid/a.png"
        XCTAssertEqual(ProfileAvatar.picture(for: photo)?.absoluteString, "https://example.invalid/a.png")
        XCTAssertNil(ProfileAvatar.picture(for: "color:4"))
        XCTAssertNil(ProfileAvatar.picture(for: nil))
        XCTAssertEqual(ProfileAvatar.color(for: "color:1"), ProfileAvatar.palette[1])
        XCTAssertEqual(ProfileAvatar.color(for: photo), ProfileAvatar.palette[2])
        XCTAssertEqual(ProfileAvatar.color(for: "3"), ProfileAvatar.palette[3])
    }
}
