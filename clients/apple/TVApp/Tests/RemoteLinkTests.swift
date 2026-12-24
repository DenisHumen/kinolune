// SPDX-License-Identifier: MPL-2.0
// UI-050: what the player tells the phones of the family, and what their
// keys do.
import AlphaPlayerKit
import PACore
import XCTest
@testable import TVApp

@MainActor
final class RemoteLinkTests: XCTestCase {
    private var told: [FamilyPlaying?] = []
    private var clock = Date(timeIntervalSince1970: 1000)
    private let backend = FakePlayerBackend()
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "remote-link-tests")
        defaults.removePersistentDomain(forName: "remote-link-tests")
    }

    private func start(_ id: String = "e1") async -> (PlayerModel, RemoteLink) {
        let link = RemoteLink(defaults: defaults) { [unowned self] in clock }
        link.tell = { [unowned self] in told.append($0) }
        let model = PlayerModel(
            itemID: id, library: FakePlaybackLibrary(), makeBackend: { [backend] _ in backend }, remote: link
        )
        await model.start()
        await settle()
        return (model, link)
    }

    /// The engine's events reach the model on the main actor.
    private func settle() async {
        for _ in 0 ..< 20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(200))
    }

    func testTellsWhatPlaysAndThatItEnded() async throws {
        let (model, _) = await start()
        let state = try XCTUnwrap(told.last ?? nil)
        XCTAssertEqual(state.title, "Show")
        XCTAssertEqual(state.subtitle, model.subheading)
        XCTAssertEqual(state.posterUrl, "https://example.invalid/p.jpg")
        XCTAssertEqual(state.durationMs, 3_000_000)
        XCTAssertTrue(state.playing)
        model.stop()
        XCTAssertEqual(told.count { $0 == nil }, 1)
        XCTAssertNil(try XCTUnwrap(told.last))
    }

    /// The phone runs the position on by itself: only a jump is news.
    func testAPositionThatRunsOnIsNotNews() async {
        let (model, _) = await start()
        let before = told.count
        clock += 2
        backend.emit(.position(positionMs: 2000, bufferedMs: 2000))
        await settle()
        XCTAssertEqual(told.count, before)
        backend.emit(.position(positionMs: 60000, bufferedMs: 60000))
        await settle()
        XCTAssertEqual(told.count, before + 1)
        XCTAssertEqual(told.last??.positionMs, 60000)
        model.stop()
    }

    func testTheKeysOfThePhone() async {
        // A movie: an episode would show Next Up at its end.
        let (model, link) = await start("m1")
        var closed = false
        model.onClose = { closed = true }
        link.run(.pause)
        XCTAssertFalse(backend.playing)
        link.run(.pause)
        XCTAssertFalse(backend.playing, "«pause» twice does not play")
        link.run(.play)
        XCTAssertTrue(backend.playing)
        await settle()
        link.run(.seek(positionMs: 90000))
        XCTAssertEqual(backend.seeks.last, 90000)
        await settle()
        link.run(.skip(byMs: -10000))
        XCTAssertEqual(backend.seeks.last, 80000)
        await settle()
        link.run(.skip(byMs: -200_000))
        XCTAssertEqual(backend.seeks.last, 0)
        link.run(.seek(positionMs: 9_000_000))
        XCTAssertEqual(backend.seeks.last, 3_000_000)
        link.run(.volumeDown)
        await settle()
        XCTAssertEqual(model.volume, 95)
        // Steps that come before the engine reported the first one add up.
        for _ in 0 ..< 3 { link.run(.volumeDown) }
        XCTAssertEqual(model.volume, 80)
        await settle()
        XCTAssertEqual(model.volume, 80)
        for _ in 0 ..< 5 { link.run(.volumeUp) }
        await settle()
        XCTAssertEqual(model.volume, 100)
        // Down shows the bar, not the panel: its list needs the Siri Remote.
        link.run(.down)
        XCTAssertNil(model.panel)
        XCTAssertTrue(model.osdVisible)
        // Back hides the bar, then leaves the player.
        link.run(.back)
        XCTAssertFalse(model.osdVisible)
        XCTAssertFalse(closed)
        link.run(.back)
        XCTAssertTrue(closed)
    }

    func testOffMeansNothingIsToldOrDone() async {
        defaults.set(false, forKey: RemoteLink.allowedKey)
        let (_, link) = await start()
        XCTAssertTrue(told.isEmpty)
        link.run(.pause)
        XCTAssertTrue(backend.playing)
    }

    /// EXT-002: the next episode, told only when there is one.
    func testTheNextEpisode() async {
        let (model, link) = await start("e1")
        XCTAssertEqual(told.last??.next, true)
        link.run(.next)
        await settle()
        XCTAssertEqual(model.itemID, "e2")
        XCTAssertEqual(told.last??.next, false)
        link.run(.next)
        await settle()
        XCTAssertEqual(model.itemID, "e2")
        model.stop()
    }

    /// EXT-002: «play it there» needs no player, and a TV that cannot says so.
    func testTakesWhatAnotherDevicePlays() {
        let link = RemoteLink(defaults: defaults) { [unowned self] in clock }
        link.tell = { [unowned self] in told.append($0) }
        var opened: [String] = []
        var free = true
        link.open = { id, at in
            if free { opened.append("\(id)@\(at)") }
            return free
        }
        link.run(.take(itemId: "m1", positionMs: 70000))
        XCTAssertEqual(opened, ["m1@70000"])
        XCTAssertTrue(told.isEmpty, "the player answers when it opens")
        link.run(.take(itemId: nil, positionMs: 0))
        XCTAssertEqual(told.count, 1)
        free = false
        link.run(.take(itemId: "m1", positionMs: 70000))
        XCTAssertEqual(told, [nil, nil])
        defaults.set(false, forKey: RemoteLink.allowedKey)
        free = true
        link.run(.take(itemId: "m1", positionMs: 70000))
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(told.count, 2)
    }

    /// The title opens where the other device is, not where this TV left it.
    func testOpensAtThePlaceOfTheOtherDevice() async {
        let link = RemoteLink(defaults: defaults) { [unowned self] in clock }
        link.tell = { [unowned self] in told.append($0) }
        let model = PlayerModel(
            itemID: "m1", startAt: 70000, library: FakePlaybackLibrary(),
            makeBackend: { [backend] _ in backend }, remote: link
        )
        await model.start()
        await settle()
        XCTAssertEqual(backend.opened.last?.startPositionMs, 70000)
        model.stop()
    }

    /// After the player closed no key does anything.
    func testNoKeysWithoutAPlayer() async {
        let (model, link) = await start("m1")
        model.stop()
        let seeks = backend.seeks.count
        link.run(.skip(byMs: 10000))
        link.run(.ok)
        XCTAssertEqual(backend.seeks.count, seeks)
    }
}
