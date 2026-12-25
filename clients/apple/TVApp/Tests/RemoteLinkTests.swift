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

    // MARK: EXT-005: a title another device asks for

    /// Frames in the order they leave: `state`, `ended`, `<id>:<answer>`.
    private var frames: [String] = []

    private func asked(limit: Duration = .seconds(45)) -> RemoteLink {
        let link = RemoteLink(defaults: defaults, openLimit: limit) { [unowned self] in clock }
        link.tell = { [unowned self] in frames.append($0 == nil ? "ended" : "state") }
        link.answer = { [unowned self] ask, answer in
            let word = switch answer {
            case .opening: "opening"
            case .playing: "playing"
            case let .no(why): "no/" + why
            }
            frames.append(ask.id + ":" + word)
        }
        link.openTitle = { [unowned self] id, _ in opened.append(id) }
        return link
    }

    private var opened: [String] = []
    private var answers: [String] { frames.filter { $0.contains(":") } }

    private func ask(_ id: String, _ item: String?, profile: Bool = true) -> FamilyRemoteCommand {
        .open(ask: FamilyAsk(device: "phone-" + id, id: id), profileOk: profile, itemId: item)
    }

    private func player(_ id: String, _ link: RemoteLink, _ library: FakePlaybackLibrary = .init()) -> PlayerModel {
        PlayerModel(itemID: id, library: library, makeBackend: { [backend] _ in backend }, remote: link)
    }

    /// A locked TV does not say what it has.
    func testTheReasonsComeInTheirOrder() {
        let link = asked()
        var gate: String? = "locked"
        link.gate = { gate }
        defaults.set(false, forKey: RemoteLink.allowedKey)
        link.run(ask("a", nil, profile: false))
        defaults.set(true, forKey: RemoteLink.allowedKey)
        link.run(ask("b", nil, profile: false))
        gate = nil
        link.run(ask("c", nil, profile: false))
        link.run(ask("d", nil))
        link.run(ask("e", "m1"))
        XCTAssertEqual(frames, ["a:no/disabled", "b:no/locked", "c:no/profile", "d:no/not_found", "e:opening"])
        XCTAssertEqual(opened, ["m1"])
        link.openTitle = nil
        link.run(ask("f", "m1"))
        XCTAssertEqual(frames.last, "f:no/not_ready", "the library is not open yet")
    }

    func testTheStateGoesBeforePlayingAndPlayingIsSaidOnce() async throws {
        let link = asked()
        link.run(ask("a", "m1"))
        let library = FakePlaybackLibrary()
        library.resumeMs = 90000
        let model = player("m1", link, library)
        await model.start()
        await settle()
        let state = try XCTUnwrap(frames.firstIndex(of: "state"))
        let playing = try XCTUnwrap(frames.firstIndex(of: "a:playing"))
        XCTAssertLessThan(state, playing)
        XCTAssertEqual(backend.opened.last?.startPositionMs, 90000, "from the saved place")
        backend.emit(.loaded(durationMs: 3_000_000, videoWidth: 1920, videoHeight: 1080))
        backend.emit(.error(error: .Unsupported(details: "later")))
        await settle()
        XCTAssertEqual(answers, ["a:opening", "a:playing"])
        model.stop()
    }

    /// Some files do not know how long they are.
    func testAFileWithoutADurationPlaysToo() async {
        let link = asked()
        backend.durationMs = 0
        let library = FakePlaybackLibrary()
        library.durationMs = 0
        link.run(ask("a", "m1"))
        let model = player("m1", link, library)
        await model.start()
        await settle()
        XCTAssertEqual(Array(frames.prefix(3)), ["a:opening", "state", "a:playing"])
        link.run(.pause)
        let before = frames.count
        await settle()
        XCTAssertGreaterThan(frames.count, before, "the phone sees the pause")
        model.stop()
    }

    func testAFailureIsSaidOnceWithItsReason() async {
        let refusals: [(PlayCheck, String)] = [
            (.unreachable(details: "x"), "source_off"), (.notFound(details: "x"), "not_found"),
            (.passwordNeeded(sourceId: 7, sourceName: "NAS", username: nil), "password"), (.failed(details: "x"), "failed"),
        ]
        for (check, why) in refusals {
            frames = []
            let link = asked()
            link.run(ask("a", "m1"))
            let library = FakePlaybackLibrary()
            library.check = check
            let model = player("m1", link, library)
            await model.start()
            model.stop()
            XCTAssertEqual(frames, ["a:opening", "a:no/" + why])
        }
    }

    /// The second engine takes the file: the first one's error is not news.
    func testAFallbackEngineIsNotAFailure() async {
        let link = asked()
        let second = FakePlayerBackend()
        backend.refuses = "not this file"
        backend.fallback = { second }
        link.run(ask("a", "m1"))
        let model = player("m1", link)
        await model.start()
        await settle()
        XCTAssertEqual(answers, ["a:opening", "a:playing"])
        model.stop()

        frames = []
        backend.fallback = nil
        link.run(ask("b", "m2"))
        let other = player("m2", link)
        await other.start()
        await settle()
        other.stop()
        XCTAssertEqual(answers, ["b:opening", "b:no/failed"])
    }

    func testTheOpenTitlePlaysOnInsteadOfOpeningAgain() async {
        let link = asked()
        let model = player("m1", link)
        await model.start()
        await settle()
        link.run(.pause)
        await settle()
        link.run(ask("a", "m1"))
        XCTAssertTrue(backend.playing)
        XCTAssertEqual(answers, ["a:opening", "a:playing"])
        XCTAssertTrue(opened.isEmpty)
        XCTAssertEqual(backend.opened.count, 1)
        model.stop()
    }

    func testTwoWhoAskForOneTitleGetOnePlayer() async {
        let link = asked()
        link.run(ask("a", "m1"))
        link.run(ask("b", "m1"))
        XCTAssertEqual(opened, ["m1"])
        let model = player("m1", link)
        await model.start()
        await settle()
        XCTAssertEqual(answers, ["a:opening", "b:opening", "a:playing", "b:playing"])
        model.stop()
    }

    func testTheNewestWins() {
        let link = asked()
        link.open = { _, _ in true }
        link.run(ask("a", "m1"))
        let turn = link.turn
        link.run(ask("b", "m2"))
        XCTAssertEqual(answers, ["a:opening", "b:opening", "a:no/failed"])
        XCTAssertNotEqual(link.turn, turn)
        // «Play it there» is newer than «open this», and the other way round.
        link.run(.take(itemId: "m3", positionMs: 1))
        XCTAssertEqual(frames.last, "b:no/failed")
        link.run(ask("c", "m1"))
        XCTAssertEqual(Array(frames.suffix(2)), ["c:opening", "ended"])
    }

    func testWhoAskedHearsAnEndInAnyCase() async {
        let link = asked(limit: .milliseconds(50))
        link.run(ask("a", "m1"))
        let turn = link.turn
        await settle()
        XCTAssertEqual(answers, ["a:opening", "a:no/failed"])
        XCTAssertNotEqual(link.turn, turn, "nobody waits: nothing opens later")
        // The user closes the player before the file opened.
        let patient = asked()
        frames = []
        patient.run(ask("b", "m1"))
        let model = player("m1", patient)
        patient.preparing(model)
        model.stop()
        XCTAssertEqual(answers, ["b:opening", "b:no/failed"])
        // A PIN pad came up meanwhile.
        frames = []
        patient.run(ask("c", "m1"))
        patient.gate = { "locked" }
        patient.covered()
        XCTAssertEqual(answers, ["c:opening", "c:no/locked"])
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
