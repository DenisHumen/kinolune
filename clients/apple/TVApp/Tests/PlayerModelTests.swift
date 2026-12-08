// SPDX-License-Identifier: MPL-2.0
// TV-009: the player model on a fake engine and a fake library: resume,
// progress saves (periodic, on pause, at the end, on exit), track and
// subtitle switching, Skip Mode and scrubbing with the remote, Menu,
// Skip Intro, Next Up and the password of a source.
import AlphaPlayerKit
import PACore
import SwiftUI
import XCTest
@testable import TVApp

/// Records what the model asks the engine; tests send events.
final class FakePlayerBackend: PlayerBackend {
    let hub = EngineEventHub()
    var videoView: UIView? { nil }
    var opened: [OpenRequest] = []
    var seeks: [UInt64] = []
    var audio: String?
    var subtitle: String?
    var delay: Int64 = 0
    var rate = 1.0
    var sidecars: [String] = []
    var closed = false
    var playing = false

    func emit(_ event: EngineEvent) { hub.onEvent(event: event) }

    func open(_ request: OpenRequest) throws {
        opened.append(request)
        emit(.loaded(durationMs: 3_000_000, videoWidth: 1920, videoHeight: 1080))
        emit(.tracksChanged(audio: SimulatedBackend.audio, subtitles: SimulatedBackend.subtitles))
        emit(.position(positionMs: request.startPositionMs, bufferedMs: request.startPositionMs))
        if request.play { try play() }
    }

    func play() throws {
        playing = true
        emit(.playingChanged(playing: true))
    }

    func pause() throws {
        playing = false
        emit(.playingChanged(playing: false))
    }

    func seek(to positionMs: UInt64) throws {
        seeks.append(positionMs)
        emit(.position(positionMs: positionMs, bufferedMs: positionMs))
    }

    func setRate(_ rate: Double) throws { self.rate = rate }
    func setAudioTrack(_ id: String?) throws {
        audio = id
        emit(.trackSelected(kind: .audio, id: id))
    }

    func setSubtitleTrack(_ id: String?) throws {
        subtitle = id
        emit(.trackSelected(kind: .subtitle, id: id))
    }

    func addSidecarSubtitle(uri: String, title _: String, language _: String?) throws { sidecars.append(uri) }
    func setSubtitleDelay(milliseconds: Int64) throws { delay = milliseconds }
    func close() { closed = true }
}

/// A library with one movie and two episodes; records progress writes.
final class FakePlaybackLibrary: PlaybackLibrary, @unchecked Sendable {
    struct Save: Equatable {
        var itemID: String
        var positionMs: UInt64
        var watched: Bool
    }

    private let lock = NSLock()
    private var _saves: [Save] = []
    private var _passwords: [Int64: String] = [:]
    var resumeMs: UInt64 = 0
    var askPassword = false
    var segments: [PlaySkipSegment] = []

    var saves: [Save] { lock.withLock { _saves } }
    var passwords: [Int64: String] { lock.withLock { _passwords } }

    func playTarget(itemID: String) throws -> PlayTarget {
        let episode = itemID.hasPrefix("e")
        return PlayTarget(
            itemId: itemID, kind: episode ? .episode : .movie, title: "Title \(itemID)",
            showTitle: episode ? "Show" : nil, season: episode ? 1 : nil, episode: episode ? 1 : nil,
            uris: ["http://127.0.0.1:1/token/1/\(itemID).mkv"], startPositionMs: resumeMs, durationMs: 3_000_000,
            sourceId: 7, relPath: "\(itemID).mkv", sourceName: "NAS",
            passwordMissing: false,
            subtitles: [PlaySubtitle(uri: "http://127.0.0.1:1/token/1/\(itemID).en.srt", title: "\(itemID).en.srt",
                                     language: "eng", forced: false, hearingImpaired: false, default: false)],
            skipSegments: segments,
            next: itemID == "e1" ? PlayNext(itemId: "e2", title: "Two", season: 1, episode: 2, imageUrl: nil) : nil
        )
    }

    func checkPlay(_ target: PlayTarget) -> PlayCheck {
        if askPassword, lock.withLock({ _passwords[target.sourceId] }) == nil {
            return .passwordNeeded(sourceId: target.sourceId, sourceName: "NAS", username: "viewer")
        }
        return .ready
    }

    func saveProgress(itemID: String, positionMs: UInt64, durationMs _: UInt64, watched: Bool) throws {
        lock.withLock { _saves.append(Save(itemID: itemID, positionMs: positionMs, watched: watched)) }
    }

    func setSourcePassword(sourceID: Int64, password: String) throws {
        lock.withLock { _passwords[sourceID] = password }
    }

    func previews(for _: PlayTarget) -> SeekPreviews? { nil }
    func sources() throws -> [LibrarySource] { [] }
    func checkSource(id _: Int64) -> PlayCheck { .ready }
}

@MainActor
final class PlayerModelTests: XCTestCase {
    private var backend: FakePlayerBackend!
    private var library: FakePlaybackLibrary!
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() async throws {
        backend = FakePlayerBackend()
        library = FakePlaybackLibrary()
    }

    private func model(_ id: String = "m1") -> PlayerModel {
        let backend = backend!
        return PlayerModel(
            itemID: id, library: library,
            makeBackend: { _ in backend },
            now: { [unowned self] in self.clock },
            autosaveInterval: 10, osdHideDelay: 60
        )
    }

    /// Lets the hub's main-actor hops and detached saves run.
    private func settle() async {
        for _ in 0 ..< 20 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    private func started(_ id: String = "m1") async -> PlayerModel {
        let m = model(id)
        await m.start()
        await settle()
        return m
    }

    func testResumesFromTheSavedPosition() async {
        library.resumeMs = 600_000
        let m = await started()
        XCTAssertEqual(m.phase, .playing)
        XCTAssertEqual(backend.opened.first?.startPositionMs, 600_000)
        XCTAssertEqual(backend.opened.first?.items.first?.uri, "http://127.0.0.1:1/token/1/m1.mkv")
        XCTAssertEqual(m.positionMs, 600_000)
        XCTAssertTrue(m.playing)
        // Sidecar subtitles of the core go to the engine.
        XCTAssertEqual(backend.sidecars, ["http://127.0.0.1:1/token/1/m1.en.srt"])
    }

    func testProgressIsSavedEveryTenSecondsOnPauseAndOnExit() async {
        let m = await started()
        backend.emit(.position(positionMs: 5000, bufferedMs: 5000))
        await settle()
        XCTAssertEqual(library.saves.map(\.positionMs), [5000], "the first report is saved")
        clock += 3
        backend.emit(.position(positionMs: 8000, bufferedMs: 8000))
        await settle()
        XCTAssertEqual(library.saves.count, 1, "not again within 10 s")
        clock += 10
        backend.emit(.position(positionMs: 18000, bufferedMs: 18000))
        await settle()
        XCTAssertEqual(library.saves.last?.positionMs, 18000)

        m.playPause()
        await settle()
        XCTAssertFalse(m.playing)
        XCTAssertEqual(library.saves.count, 3, "pause saves at once")

        backend.emit(.position(positionMs: 20000, bufferedMs: 20000))
        await settle()
        m.stop()
        await settle()
        XCTAssertEqual(library.saves.last, .init(itemID: "m1", positionMs: 20000, watched: false))
        XCTAssertTrue(backend.closed)
    }

    func testTheEndIsSavedAsWatched() async {
        let m = await started()
        var closed = false
        m.onClose = { closed = true }
        backend.emit(.position(positionMs: 3_000_000, bufferedMs: 3_000_000))
        backend.emit(.ended)
        await settle()
        XCTAssertEqual(library.saves.last, .init(itemID: "m1", positionMs: 3_000_000, watched: true))
        XCTAssertTrue(closed, "a movie closes the player at its end")
    }

    func testAudioAndSubtitleTracksSwitch() async {
        let m = await started()
        XCTAssertEqual(m.audioTracks.map(\.id), ["a1", "a2"])
        XCTAssertEqual(m.subtitleTracks.map(\.id), ["s1", "s2"])
        m.selectAudio("a2")
        m.selectSubtitle("s2")
        await settle()
        XCTAssertEqual(backend.audio, "a2")
        XCTAssertEqual(backend.subtitle, "s2")
        XCTAssertEqual(m.audioTrack, "a2")
        XCTAssertEqual(m.subtitleTrack, "s2")
        m.selectSubtitle(nil)
        await settle()
        XCTAssertNil(m.subtitleTrack)

        m.nudgeSubtitleDelay(by: 100)
        m.nudgeSubtitleDelay(by: 100)
        XCTAssertEqual(backend.delay, 200)
        for _ in 0 ..< 200 { m.nudgeSubtitleDelay(by: -100) }
        XCTAssertEqual(m.subtitleDelayMs, -PlayerModel.subtitleDelayLimitMs)

        m.setRate(1.5)
        XCTAssertEqual(backend.rate, 1.5)
    }

    func testEdgeClicksSkipAndPausedArrowsScrub() async {
        library.resumeMs = 600_000
        let m = await started()
        // Playing: left/right are Skip Mode (±10 s).
        m.move(.right)
        XCTAssertEqual(backend.seeks.last, 610_000)
        m.move(.left)
        m.move(.left)
        XCTAssertEqual(backend.seeks.last, 590_000)

        // Paused with the OSD: the scrub head moves, Select jumps there.
        m.playPause()
        await settle()
        let seeks = backend.seeks.count
        m.move(.right)
        m.move(.right)
        XCTAssertEqual(m.scrubMs, 610_000)
        XCTAssertEqual(backend.seeks.count, seeks, "scrubbing does not seek yet")
        m.select()
        XCTAssertEqual(backend.seeks.last, 610_000)
        XCTAssertNil(m.scrubMs)

        // Menu cancels a scrub without seeking.
        m.move(.left)
        XCTAssertNotNil(m.scrubMs)
        XCTAssertTrue(m.menu())
        XCTAssertNil(m.scrubMs)
        XCTAssertEqual(backend.seeks.last, 610_000)
    }

    func testDownOpensThePanelAndMenuClosesLayersThenLeaves() async {
        let m = await started()
        m.move(.down)
        XCTAssertEqual(m.panel, .info)
        XCTAssertTrue(m.menu())
        XCTAssertNil(m.panel)
        XCTAssertTrue(m.osdVisible)
        XCTAssertTrue(m.menu(), "Menu hides the OSD first")
        XCTAssertFalse(m.osdVisible)
        XCTAssertFalse(m.menu(), "then leaves the player")
    }

    func testSkipIntroJumpsToTheEndOfTheSegment() async {
        library.segments = [PlaySkipSegment(kind: .intro, startMs: 30000, endMs: 90000)]
        let m = await started()
        XCTAssertNil(m.activeSkip)
        backend.emit(.position(positionMs: 40000, bufferedMs: 40000))
        await settle()
        XCTAssertEqual(m.activeSkip?.kind, .intro)
        m.select()
        XCTAssertEqual(backend.seeks.last, 90000)
        await settle()
        XCTAssertNil(m.activeSkip)
        XCTAssertTrue(m.playing, "Select skipped instead of pausing")
    }

    func testNextUpPlaysTheNextEpisodeAndMarksThisOneWatched() async {
        library.segments = [PlaySkipSegment(kind: .credits, startMs: 2_900_000, endMs: 3_000_000)]
        let m = await started("e1")
        XCTAssertNil(m.activeSkip, "credits with a next episode are Next Up, not a skip button")
        backend.emit(.position(positionMs: 2_910_000, bufferedMs: 2_910_000))
        await settle()
        XCTAssertTrue(m.upNextVisible)
        m.select()
        await settle()
        XCTAssertTrue(library.saves.contains(.init(itemID: "e1", positionMs: 2_910_000, watched: true)))
        XCTAssertEqual(m.itemID, "e2")
        XCTAssertEqual(backend.opened.last?.items.first?.uri, "http://127.0.0.1:1/token/1/e2.mkv")
        XCTAssertFalse(m.upNextVisible)
    }

    func testMenuDismissesNextUp() async {
        let m = await started("e1")
        backend.emit(.position(positionMs: 2_975_000, bufferedMs: 2_975_000))
        await settle()
        XCTAssertTrue(m.upNextVisible)
        XCTAssertTrue(m.menu())
        XCTAssertFalse(m.upNextVisible)
        backend.emit(.position(positionMs: 2_980_000, bufferedMs: 2_980_000))
        await settle()
        XCTAssertFalse(m.upNextVisible, "it does not come back")
    }

    func testAMissingPasswordIsAskedAndStored() async {
        library.askPassword = true
        let m = model()
        await m.start()
        XCTAssertEqual(m.phase, .needsPassword(.init(sourceID: 7, sourceName: "NAS", username: "viewer")))
        XCTAssertTrue(backend.opened.isEmpty, "nothing plays before the password")
        await m.submitPassword("typed")
        await settle()
        XCTAssertEqual(library.passwords[7], "typed")
        XCTAssertEqual(m.phase, .playing)
        XCTAssertEqual(backend.opened.count, 1)
    }

    func testSplitMoviesPlayAsOneEDLTimeline() {
        XCTAssertEqual(PlayerModel.mediaURI(["file:///a.mkv"]), "file:///a.mkv")
        XCTAssertEqual(
            PlayerModel.mediaURI(["file:///cd1.avi", "file:///cd2.avi"]),
            "edl://%15%file:///cd1.avi;%15%file:///cd2.avi"
        )
    }

    func testTimesAndEndsAt() async {
        let m = await started()
        backend.emit(.position(positionMs: 1_000_000, bufferedMs: 1_000_000))
        await settle()
        XCTAssertEqual(m.remainingMs, 2_000_000)
        XCTAssertEqual(m.endsAt, clock.addingTimeInterval(2000))
        XCTAssertEqual(TimeText.clock(3_723_000), "1:02:03")
        XCTAssertEqual(TimeText.clock(65000), "1:05")
    }

    func testThePaletteFileGivesTheRoles() throws {
        let json = """
        {"bg":{"base":{"$value":{"colorSpace":"srgb","components":[0.1,0.1,0.1]}},
               "elevated":{"$value":{"colorSpace":"srgb","components":[0.2,0.2,0.2]}}},
         "text":{"primary":{"$value":{"colorSpace":"srgb","components":[1,1,1]}}},
         "accent":{"default":{"$value":{"colorSpace":"srgb","components":[0.76,0.46,0.5]}}},
         "border":{"subtle":{"$value":{"colorSpace":"srgb","components":[1,1,1],"alpha":0.12}}}}
        """
        let p = try XCTUnwrap(RedesignPalette.parse(Data(json.utf8)))
        XCTAssertEqual(p.accent, Color(.sRGB, red: 0.76, green: 0.46, blue: 0.5, opacity: 1))
        XCTAssertEqual(p.edge, Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.12))
        XCTAssertNil(RedesignPalette.parse(Data("{}".utf8)))
        // The bundled palette is the owner's «Бордо и графит».
        XCTAssertNotNil(RedesignPalette.load(named: RedesignPalette.defaultName))
    }
}
