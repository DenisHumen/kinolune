// SPDX-License-Identifier: MPL-2.0
// TV-024: the menu of a title over the made-up library and a real small one.
import XCTest
@testable import TVApp

@MainActor
final class MediaActionsTests: XCTestCase {
    private func until(_ what: String, _ ok: () -> Bool) async throws {
        for _ in 0 ..< 100 where !ok() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(ok(), what)
    }

    private struct Scene {
        let media: MediaActions
        let browse: BrowseModel
        let notices: NoticeCenter
        let changes: FixtureChanges
    }

    private var played: [String] = []
    private var profile = TVProfile(id: 1, name: "Main")

    private func scene() async -> Scene {
        let library = FixtureLibrary(changes: FixtureChanges(ownerNeeded: false))
        let browse = BrowseModel(demo: nil) { library }
        await browse.load()
        let notices = NoticeCenter()
        let media = MediaActions(patience: .seconds(60))
        media.use(browse: browse, notices: notices, profile: { self.profile }) { id, _ in self.played.append(id) }
        return Scene(media: media, browse: browse, notices: notices, changes: library.changes)
    }

    func testAFavoriteGetsItsShelf() async throws {
        let s = await scene()
        let film = try XCTUnwrap(s.browse.known("m5"))
        XCTAssertFalse(s.media.isFavorite(film))
        s.media.toggleFavorite(film)
        try await until("it is on Home") { s.browse.home.favorites.map(\.id) == ["m5"] }
        XCTAssertEqual(s.browse.home.rows.last, .favorites)
        XCTAssertTrue(s.media.isFavorite(film))
        // An episode stands for its show.
        let episode = try XCTUnwrap(s.browse.home.continueWatching.last)
        s.media.toggleFavorite(episode)
        try await until("the show is on Home") { s.browse.home.favorites.map(\.id) == ["s1", "m5"] }
        s.media.toggleFavorite(film)
        try await until("it is gone") { s.browse.home.favorites.map(\.id) == ["s1"] }
    }

    func testAMarkStaysAndTheWallDoesNotMove() async throws {
        let s = await scene()
        await s.browse.setWatchedLast(true)
        let order = s.browse.movies.map(\.id)
        let film = try XCTUnwrap(s.browse.known("m1"))
        let before = s.media.changes
        s.media.setWatched(film, true)
        try await until("marked") { s.browse.known("m1")?.watched == true }
        XCTAssertEqual(s.browse.movies.map(\.id), order, "the card stays under the remote")
        try await until("the open pages hear of it") { s.media.changes > before }
        XCTAssertEqual(s.notices.current?.detail, film.title)
        await s.browse.setWatchedLast(false)
    }

    func testTheEpisodesBeforeAndTheSeason() async throws {
        let s = await scene()
        let seasons = await s.browse.seasons(showID: "s2")
        let second = try XCTUnwrap(seasons.first { $0.number == 2 }?.episodes[1])
        XCTAssertEqual(MediaActions.together(.previous, of: second, in: seasons), ["e211", "e212", "e213", "e214", "e221"])
        XCTAssertEqual(MediaActions.together(.season, of: second, in: seasons), ["e221", "e222", "e223", "e224"])
        let special = try XCTUnwrap(seasons.last?.episodes.first)
        XCTAssertTrue(MediaActions.together(.previous, of: special, in: seasons).isEmpty)
    }

    /// TV-026: a wrong film, its other readings and a search by hand.
    func testAWrongMatchIsFixed() async throws {
        let s = await scene()
        let film = try XCTUnwrap(s.browse.known("m5"))
        s.media.fix(film)
        try await until("what the search weighed") { s.media.fixing?.options.count == 2 }
        s.media.searchFix("nothing")
        try await until("nothing found") { s.media.fixing?.state == .done }
        XCTAssertEqual(s.media.fixing?.options, [])
        s.media.searchFix("offline")
        try await until("no network") { s.media.fixing?.state == .failed }
        s.media.searchFix("  ")
        XCTAssertEqual(s.media.fixing?.state, .failed, "no words, no search")
        s.media.searchFix("Quiet Harbor")
        try await until("found") { s.media.fixing?.options.first?.title == "Quiet Harbor" }
        let before = s.media.changes
        try s.media.choose(XCTUnwrap(s.media.fixing?.options.first))
        XCTAssertNil(s.media.fixing)
        try await until("taken") { s.changes.chosen("m5") == "3" }
        try await until("read again, and once more with its poster") { s.media.changes >= before + 2 }
        XCTAssertEqual(s.notices.current?.detail, "Quiet Harbor")

        profile = TVProfile(id: 2, name: "Kid", isKid: true)
        s.media.fix(film)
        XCTAssertNil(s.media.fixing)
    }

    func testAHiddenTitleLeavesTheRow() async throws {
        let s = await scene()
        let film = try XCTUnwrap(s.browse.home.continueWatching.first)
        XCTAssertNotNil(s.media.continued(film))
        s.media.hide(film)
        try await until("out of the row") { !s.browse.home.continueWatching.contains { $0.id == film.id } }
        XCTAssertNotNil(s.browse.known(film.id), "and still in the library")
    }

    func testDeletingAsksFirst() async throws {
        let s = await scene()
        let film = try XCTUnwrap(s.browse.known("m5"))
        s.media.delete(film)
        try await until("the question") { s.media.question?.kind == .delete }
        XCTAssertNotNil(s.browse.known("m5"))
        s.media.dismiss()
        XCTAssertNotNil(s.browse.known("m5"))
        s.media.delete(film)
        try await until("the question again") { s.media.question != nil }
        s.media.confirm(permanent: false)
        XCTAssertNil(s.media.question)
        try await until("gone from every list") { s.browse.known("m5") == nil }
        XCTAssertTrue(s.media.takeRemoved("m5"))
        XCTAssertFalse(s.media.takeRemoved("m5"), "told once")
    }

    func testARefusalSaysWhy() async throws {
        let s = await scene()
        let film = try XCTUnwrap(s.browse.known("m5"))
        s.changes.refuse(.readOnly(folder: "/media/films"))
        s.media.delete(film)
        try await until("the reason") { s.media.question?.kind == .refused }
        XCTAssertTrue(s.media.question?.text.contains("/media/films") == true)
        XCTAssertNotNil(s.browse.known("m5"))
    }

    func testTheOwnerSignsInAndGoesOn() async throws {
        let library = FixtureLibrary(changes: FixtureChanges(ownerNeeded: true))
        let browse = BrowseModel(demo: nil) { library }
        await browse.load()
        let media = MediaActions()
        media.use(browse: browse, notices: NoticeCenter(), profile: { self.profile }) { _, _ in }
        try media.delete(XCTUnwrap(browse.known("m5")))
        try await until("the owner is asked") { media.owner != nil }
        media.signIn(name: "owner", password: "wrong")
        try await until("refused") { media.owner?.refused == true }
        media.signIn(name: "owner", password: "right")
        try await until("the question follows") { media.question?.kind == .delete }
        XCTAssertNil(media.owner)
    }

    func testAChildDeletesNothing() async throws {
        let s = await scene()
        XCTAssertTrue(s.media.canDelete)
        profile = TVProfile(id: 2, name: "Kid", isKid: true, supervised: true)
        XCTAssertFalse(s.media.canDelete)
        XCTAssertTrue(s.media.canChange)
        try s.media.delete(XCTUnwrap(s.browse.known("m5")))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(s.media.question)
    }

    func testAShowPlaysItsNextEpisode() async throws {
        let s = await scene()
        try s.media.play(XCTUnwrap(s.browse.known("s1")))
        try await until("an episode") { self.played == ["e112"] }
    }

    func testAHiddenEntryComesBackWhenPlayedAgain() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "media-actions-tests"))
        defaults.removePersistentDomain(forName: "media-actions-tests")
        var episode = TVItem(id: "e1", kind: .episode, title: "One", showID: "s1")
        episode.playedAtMs = 100
        let hidden = ContinueHidden(profile: 1, defaults: defaults)
        XCTAssertFalse(hidden.hides(episode))
        hidden.hide(episode)
        XCTAssertTrue(hidden.hides(episode))
        XCTAssertFalse(ContinueHidden(profile: 2, defaults: defaults).hides(episode))
        // The next episode of the same show stays hidden, a newer play not.
        var next = episode
        next.id = "e2"
        XCTAssertTrue(hidden.hides(next))
        next.playedAtMs = 101
        XCTAssertFalse(hidden.hides(next))
    }

    /// The same over the core: a small real library.
    func testTheCoreKeepsTheMarks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(CoreLibrary.databaseFileName)
        try CoreLibrarySeed.create(at: url)
        let library = try CoreLibrary(path: url.path)
        let show = try XCTUnwrap(library.shows().first)
        try library.setFavorite(show.id, true)
        XCTAssertEqual(try library.home(rowLimit: 5).favorites.map(\.id), [show.id])
        try library.setWatched([show.id], true)
        XCTAssertEqual(try library.episodes(showID: show.id).map(\.watched), [true, true])
        XCTAssertTrue(try library.home(rowLimit: 5).favorites[0].watched)
        try library.setFavorite(show.id, false)
        XCTAssertTrue(try library.home(rowLimit: 5).favorites.isEmpty)
    }
}
