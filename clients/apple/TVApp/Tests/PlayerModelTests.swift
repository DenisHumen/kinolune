// SPDX-License-Identifier: MPL-2.0
// TV-009: the player model on a fake engine and a fake library: resume,
// progress saves (periodic, on pause, at the end, on exit), track and
// subtitle switching, Skip Mode and scrubbing with the remote, Menu,
// Skip Intro, Next Up and the password of a source.
import AlphaPlayerKit
import CoreGraphics
import PACore
import SwiftUI
import XCTest
@testable import TVApp

/// Records what the model asks the engine; tests send events.
final class FakePlayerBackend: PlayerBackend {
    let hub = EngineEventHub()
    var videoView: UIView?
    var opened: [OpenRequest] = []
    var seeks: [UInt64] = []
    var audio: String?
    var subtitle: String?
    var delay: Int64 = 0
    var rate = 1.0
    var sidecars: [String] = []
    /// The file opens without a word: the test reports for it.
    var silent = false
    var closed = false
    var playing = false
    var videoSuspended = false
    /// What the engine says about the file; 0: it does not know.
    var durationMs: UInt64 = 3_000_000
    /// The file does not open, with this message.
    var refuses: String?
    var fallback: (() throws -> PlayerBackend)?
    var engines: [EngineKind] = [.mpv]

    func emit(_ event: EngineEvent) { hub.onEvent(event: event) }

    func open(_ request: OpenRequest) throws {
        opened.append(request)
        if silent { return }
        if let refuses {
            emit(.error(error: .Unsupported(details: refuses)))
            return
        }
        emit(.loaded(durationMs: durationMs, videoWidth: 1920, videoHeight: 1080))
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

    func setRate(_ rate: Double) throws {
        self.rate = rate
        emit(.rateChanged(rate: rate))
    }

    func setVolume(_ volume: Double) throws { emit(.volumeChanged(volume: volume)) }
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
    func setVideoSuspended(_ suspended: Bool) { videoSuspended = suspended }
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
    /// Only this password opens the source; nil: any.
    var rightPassword: String?
    var resumeMs: UInt64 = 0
    /// Items in HDR and MP4, which the core gives to the system player.
    var systemPlayer: Set<String> = []
    /// Items in HDR and MKV, which the own server repacks into HLS.
    var serverHLS: Set<String> = []
    var askPassword = false
    /// What the source says about every file.
    var check = PlayCheck.ready
    var durationMs: UInt64 = 3_000_000
    var segments: [PlaySkipSegment] = []
    var seekPreviews: SeekPreviews?
    /// Runs inside `checkPlay` (off the main actor), as a slow NAS would.
    var duringCheck: ((String) -> Void)?

    /// SUB-053: the way to the own server, the size of its films and what it
    /// answers for a lower quality.
    var link = AwayLink(away: false, relayed: false, capKbps: nil, linkKbps: nil)
    var fileSize: UInt64?
    var live: String?
    /// Runs while the server is asked (off the main actor).
    var duringLive: (() -> Void)?
    private var _liveAsked: [String] = []
    /// «kbps audio subtitle», in order.
    var liveAsked: [String] { lock.withLock { _liveAsked } }

    func awayLink(sourceID _: Int64) -> AwayLink { link }
    func serverFileSize(_: PlayTarget) -> UInt64? { fileSize }
    func liveURI(_: PlayTarget, kbps: UInt32, audio: UInt32?, subtitle: UInt32?) -> String? {
        let number = { (n: UInt32?) in n.map { String($0) } ?? "-" }
        lock.withLock { _liveAsked.append("\(kbps) \(number(audio)) \(number(subtitle))") }
        duringLive?()
        return live
    }

    var saves: [Save] { lock.withLock { _saves } }
    var passwords: [Int64: String] { lock.withLock { _passwords } }

    func playTarget(itemID: String) throws -> PlayTarget {
        let episode = itemID.hasPrefix("e")
        return PlayTarget(
            itemId: itemID, kind: episode ? .episode : .movie, title: "Title \(itemID)",
            showTitle: episode ? "Show" : nil, posterUrl: "https://example.invalid/p.jpg", season: episode ? 1 : nil, episode: episode ? 1 : nil,
            uris: ["http://127.0.0.1:1/token/1/\(itemID).mkv"],
            systemUri: serverHLS.contains(itemID) ? "http://127.0.0.1:1/token/1/\(itemID)/index.m3u8" : nil,
            media: facts(itemID),
            startPositionMs: resumeMs, durationMs: durationMs,
            sourceId: 7, relPath: "\(itemID).mkv", sourceName: "NAS",
            passwordMissing: false,
            subtitles: [PlaySubtitle(uri: "http://127.0.0.1:1/token/1/\(itemID).en.srt", title: "\(itemID).en.srt",
                                     language: "eng", forced: false, hearingImpaired: false, default: false)],
            skipSegments: segments,
            next: itemID == "e1" ? PlayNext(itemId: "e2", title: "Two", season: 1, episode: 2, imageUrl: nil) : nil
        )
    }

    private func facts(_ itemID: String) -> AppleMediaFacts {
        if serverHLS.contains(itemID) {
            return AppleMediaFacts(container: "matroska,webm", videoCodec: "hevc", hdr: ["dolby_vision"], serverHls: true)
        }
        if systemPlayer.contains(itemID) {
            return AppleMediaFacts(container: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "hevc", hdr: ["hdr10"])
        }
        return AppleMediaFacts(container: "matroska,webm", videoCodec: "h264")
    }

    func checkPlay(_ target: PlayTarget) -> PlayCheck {
        duringCheck?(target.itemId)
        let typed = lock.withLock { _passwords[target.sourceId] }
        if askPassword, typed == nil || rightPassword != nil && typed != rightPassword {
            return .passwordNeeded(sourceId: target.sourceId, sourceName: "NAS", username: "viewer")
        }
        return check
    }

    func saveProgress(itemID: String, positionMs: UInt64, durationMs _: UInt64, watched: Bool) throws {
        lock.withLock { _saves.append(Save(itemID: itemID, positionMs: positionMs, watched: watched)) }
    }

    func setSourcePassword(sourceID: Int64, password: String) throws {
        lock.withLock { _passwords[sourceID] = password }
    }

    func previews(for _: PlayTarget) -> SeekPreviews? { seekPreviews }
    func sources() throws -> [LibrarySource] { [] }
    func checkSource(id _: Int64) -> PlayCheck { .ready }
}

/// Previews that record whether they were asked on the main thread.
final class FakeSeekPreviews: SeekPreviews, @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [(ms: UInt64, main: Bool)] = []
    var asked: [(ms: UInt64, main: Bool)] { lock.withLock { _asked } }
    let image: CGImage = {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }()

    func image(at positionMs: UInt64) -> CGImage? {
        lock.withLock { _asked.append((positionMs, Thread.isMainThread)) }
        return image
    }
}

@MainActor
final class PlayerModelTests: XCTestCase {
    private var backend: FakePlayerBackend!
    private var library: FakePlaybackLibrary!
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() async throws {
        backend = FakePlayerBackend()
        library = FakePlaybackLibrary()
        // The beta engine may be on in the simulator the tests run in.
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: PlayerBackends.ownEngineKey) as? Bool
        defaults.set(false, forKey: PlayerBackends.ownEngineKey)
        addTeardownBlock { UserDefaults.standard.set(before, forKey: PlayerBackends.ownEngineKey) }
    }

    private func model(
        _ id: String = "m1", pace: PlayerModel.QualityPace = .init(),
        reconnect: @escaping @MainActor () async -> Bool = { false }
    ) -> PlayerModel {
        let backend = backend!
        return PlayerModel(
            itemID: id, library: library,
            makeBackend: { _ in backend },
            now: { [unowned self] in self.clock },
            autosaveInterval: 10, osdHideDelay: 60,
            makeMPV: { backend }, reconnect: reconnect, pace: pace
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

    func testTheSoundNoteSaysWhatBecameOfAtmos() {
        XCTAssertNil(model().soundNote)
        XCTAssertEqual(PlayerModel.soundNote(.kept), "Dolby Atmos")
        XCTAssertEqual(PlayerModel.soundNote(.lost(format: "Dolby Atmos", channels: 8)), "7.1 without Dolby Atmos")
    }

    func testThePictureNoteSaysWhatBecameOfProfile7() {
        XCTAssertNil(model().pictureNote)
        XCTAssertEqual(PlayerModel.pictureNote(.converted(enhancementLost: false)), "Dolby Vision")
        XCTAssertEqual(PlayerModel.pictureNote(.converted(enhancementLost: true)), "Dolby Vision without FEL")
        XCTAssertEqual(PlayerModel.pictureNote(.baseLayer), "HDR10 without Dolby Vision")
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

    /// Leaving while a slow NAS opens the film: the engine reports 0 until
    /// then, and the stored place stays.
    func testLeavingBeforeTheFilmOpensKeepsThePlace() async {
        library.resumeMs = 600_000
        backend.silent = true
        let m = await started()
        backend.emit(.loading(index: 0))
        await settle()
        m.enterBackground()
        m.stop()
        await settle()
        XCTAssertEqual(library.saves, [])
    }

    /// The same between the opening and the first report of a position.
    func testLeavingBeforeTheFirstPositionKeepsThePlace() async {
        library.resumeMs = 600_000
        backend.silent = true
        let m = await started()
        backend.emit(.loading(index: 0))
        backend.emit(.loaded(durationMs: 3_000_000, videoWidth: 1920, videoHeight: 1080))
        await settle()
        XCTAssertEqual(m.positionMs, 600_000, "the bar does not jump to 0:00")
        m.stop()
        await settle()
        XCTAssertEqual(library.saves, [.init(itemID: "m1", positionMs: 600_000, watched: false)])
    }

    func testTheEndIsSavedAsWatched() async {
        let m = await started()
        var closed = false
        m.onClose = { closed = true }
        // As libmpv does: the last tick, then the end report clamped to
        // the duration.
        backend.emit(.position(positionMs: 2_999_400, bufferedMs: 3_000_000))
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

    /// DSN-082: up goes to the buttons, where the arrows walk and OK presses;
    /// down is the line of time again, where they seek.
    func testTheRemoteWalksAlongTheButtons() async {
        let model = await started("e1")
        model.move(.up)
        XCTAssertEqual(model.bar, .play)
        let seeks = backend.seeks.count
        model.move(.right)
        XCTAssertEqual(model.bar, .forward)
        XCTAssertEqual(backend.seeks.count, seeks, "walking does not seek")
        model.select()
        XCTAssertEqual(backend.seeks.count, seeks + 1)
        model.move(.right)
        XCTAssertEqual(model.bar, .next)
        model.move(.right)
        model.select()
        XCTAssertEqual(model.panel, .subtitles)
        XCTAssertTrue(model.menu())
        XCTAssertEqual(model.bar, .subtitles, "back where the panel was opened")
        for _ in 0 ..< 12 { model.move(.left) }
        XCTAssertEqual(model.bar, .start)
        model.move(.down)
        XCTAssertNil(model.bar)
        model.move(.right)
        XCTAssertEqual(backend.seeks.count, seeks + 2, "the line seeks")
        // Back with a button in focus hides the controls at once.
        model.move(.up)
        XCTAssertTrue(model.menu())
        XCTAssertFalse(model.osdVisible)
        XCTAssertNil(model.bar)
        // Hidden: the first «up» only shows them.
        model.move(.up)
        XCTAssertTrue(model.osdVisible)
        XCTAssertNil(model.bar)
    }

    func testAFilmWithoutANextOneHasNoButtonForIt() async {
        let model = await started()
        XCTAssertFalse(model.transport.contains(.next))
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

    /// The last line was missed: moving back takes the card away, and it
    /// comes again at the credits with the whole countdown.
    func testMovingBackHidesNextUpUntilTheCredits() async {
        let m = await started("e1")
        backend.emit(.position(positionMs: 2_975_000, bufferedMs: 2_975_000))
        await settle()
        XCTAssertTrue(m.upNextVisible)
        m.jump(to: 600_000)
        await settle()
        XCTAssertFalse(m.upNextVisible)
        XCTAssertEqual(m.itemID, "e1")
        XCTAssertFalse(library.saves.contains { $0.watched })
        backend.emit(.position(positionMs: 2_971_000, bufferedMs: 2_971_000))
        await settle()
        XCTAssertTrue(m.upNextVisible)
        XCTAssertEqual(m.upNextSeconds, PlayerModel.upNextCountdown)
    }

    /// DSN-055: with VoiceOver the next episode waits for the user.
    func testNextUpDoesNotCountDownWithVoiceOver() async throws {
        for goesOn in [true, false] {
            let m = await started("e1")
            m.autoAdvance = { goesOn }
            backend.emit(.position(positionMs: 2_975_000, bufferedMs: 2_975_000))
            await settle()
            XCTAssertTrue(m.upNextVisible)
            try await Task.sleep(for: .milliseconds(1500))
            if goesOn {
                XCTAssertLessThan(m.upNextSeconds, PlayerModel.upNextCountdown)
            } else {
                XCTAssertEqual(m.upNextSeconds, PlayerModel.upNextCountdown)
            }
            m.stop()
        }
    }

    func testTheSheetHasRoomForItsContent() {
        XCTAssertGreaterThanOrEqual(PlayerPanel.contentHeight, 112)
    }

    func testSelectJumpsWhileScrubbingUnderNextUp() async {
        let m = await started("e1")
        backend.emit(.position(positionMs: 2_975_000, bufferedMs: 2_975_000))
        await settle()
        m.playPause()
        await settle()
        XCTAssertTrue(m.upNextVisible)
        m.move(.left)
        m.select()
        await settle()
        XCTAssertEqual(backend.seeks.last, 2_965_000)
        XCTAssertEqual(m.itemID, "e1")
        XCTAssertFalse(m.upNextVisible)
        XCTAssertEqual(backend.opened.count, 1)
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

    /// BUG-734: every wrong password is answered, not only the first one.
    func testEachWrongPasswordIsRefusedAnew() async {
        library.askPassword = true
        library.rightPassword = "right"
        let m = model()
        await m.start()
        var seen: [PlayerModel.Phase] = []
        let phases = m.$phase.dropFirst().sink { seen.append($0) }
        defer { phases.cancel() }
        let asked = PlayerModel.PasswordRequest(sourceID: 7, sourceName: "NAS", username: "viewer")
        var checking = asked, refused = asked, again = asked
        checking.checking = true
        refused.refused = true
        again.refused = true
        again.checking = true
        await m.submitPassword("wrong")
        await m.submitPassword("wrong too")
        XCTAssertEqual(seen, [checking, refused, again, refused].map(PlayerModel.Phase.needsPassword))
        await m.submitPassword("right")
        XCTAssertEqual(m.phase, .playing)
    }

    /// BUG-734: another password waits for the answer about this one.
    func testOnePasswordIsTriedAtATime() async {
        library.askPassword = true
        library.rightPassword = "right"
        let m = model()
        await m.start()
        library.duringCheck = { _ in Thread.sleep(forTimeInterval: 0.1) }
        let first = Task { await m.submitPassword("wrong") }
        while m.phase == .needsPassword(.init(sourceID: 7, sourceName: "NAS", username: "viewer")) { await Task.yield() }
        await m.submitPassword("right")
        await first.value
        XCTAssertEqual(library.passwords[7], "wrong")
    }

    // MARK: Try again, from the beginning (BUG-734)

    func testASourceThatWakesUpIsTriedAgain() async {
        library.check = .unreachable(details: "timed out")
        library.resumeMs = 600_000
        let m = await started()
        XCTAssertEqual(m.phase, .failed("«NAS» does not answer. Check that it is on."))
        XCTAssertEqual(m.lastError, "timed out")
        library.check = .ready
        await m.retry()
        await settle()
        XCTAssertEqual(m.phase, .playing)
        XCTAssertEqual(backend.opened.map(\.startPositionMs), [600_000])
        // Nothing to try again while it plays.
        await m.retry()
        XCTAssertEqual(backend.opened.count, 1)
        XCTAssertFalse(backend.closed)
    }

    func testAFilmThatStoppedGoesOnInANewEngine() async {
        let second = FakePlayerBackend()
        var made = [backend!, second]
        let m = PlayerModel(itemID: "m1", startAt: 0, library: library, makeBackend: { _ in made.removeFirst() })
        await m.start()
        await settle()
        backend.emit(.position(positionMs: 900_000, bufferedMs: 900_000))
        await settle()
        m.openPanel(.audio)
        backend.emit(.error(error: .Source(details: "read error")))
        await settle()
        XCTAssertEqual(m.phase, .failed("«NAS» stopped sending the file. Your place is saved."))
        // The place it stopped at, not the beginning it was started from.
        await m.retry()
        await settle()
        XCTAssertTrue(backend.closed)
        XCTAssertTrue(m.backend === second)
        XCTAssertEqual(second.opened.map(\.startPositionMs), [900_000])
        XCTAssertEqual(m.phase, .playing)
        XCTAssertNil(m.panel)
    }

    func testAFilmGoesOnByItselfWhenItsSourceIsBack() async {
        let m = model(pace: .init(ask: .milliseconds(20)))
        await m.start()
        await settle()
        backend.emit(.position(positionMs: 900_000, bufferedMs: 900_000))
        await settle()
        library.check = .unreachable(details: "no route")
        backend.emit(.error(error: .Source(details: "read error")))
        await settle()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(m.phase, .failed("«NAS» stopped sending the file. Your place is saved."))
        XCTAssertEqual(backend.opened.count, 1)
        library.check = .ready
        await until("it goes on") { self.backend.opened.count == 2 }
        await settle()
        XCTAssertEqual(m.phase, .playing)
        XCTAssertEqual(backend.opened.last?.startPositionMs, 900_000)
        // BUG-804: the source may have seemed to be there too early, so it is
        // tried again.
        await stopsAgain(upTo: 1 + PlayerModel.comebackLimit)
        XCTAssertEqual(m.phase, .playing)
        // Past that place the count starts anew.
        backend.emit(.position(positionMs: 920_000, bufferedMs: 920_000))
        await settle()
        await stopsAgain(upTo: 1 + 2 * PlayerModel.comebackLimit)
        // It always stops there although the source is there: a broken file.
        backend.emit(.error(error: .Source(details: "read error")))
        await settle()
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(m.phase, .failed("«NAS» stopped sending the file. Your place is saved."))
        XCTAssertEqual(backend.opened.count, 1 + 2 * PlayerModel.comebackLimit)
        XCTAssertEqual(backend.opened.last?.startPositionMs, 920_000)
        // «Try again» gives it all the tries once more.
        await m.retry()
        await settle()
        await stopsAgain(upTo: 3 + 2 * PlayerModel.comebackLimit)
        m.stop()
    }

    /// BUG-804: paused before the source went away: back, but still paused.
    func testAPausedFilmComesBackPaused() async {
        let m = model(pace: .init(ask: .milliseconds(20)))
        await m.start()
        await settle()
        backend.emit(.position(positionMs: 900_000, bufferedMs: 900_000))
        await settle()
        m.playPause()
        await settle()
        XCTAssertFalse(m.playing)
        library.check = .unreachable(details: "no route")
        backend.emit(.error(error: .Source(details: "read error")))
        await settle()
        library.check = .ready
        await until("it is opened") { self.backend.opened.count == 2 }
        await settle()
        XCTAssertEqual(backend.opened.last?.play, false)
        XCTAssertEqual(backend.opened.last?.startPositionMs, 900_000)
        // «Try again» is a wish to watch.
        library.check = .unreachable(details: "no route")
        backend.emit(.error(error: .Source(details: "read error")))
        await settle()
        library.check = .ready
        await m.retry()
        await settle()
        XCTAssertEqual(backend.opened.last?.play, true)
        m.stop()
    }

    /// The source stops the film and it goes on, until it was opened `count`
    /// times.
    private func stopsAgain(upTo count: Int) async {
        while backend.opened.count < count {
            let next = backend.opened.count + 1
            backend.emit(.error(error: .Source(details: "read error")))
            await until("opened \(next) times") { self.backend.opened.count == next }
            guard backend.opened.count == next else { return }
            await settle()
        }
    }

    /// BUG-804: also a film that was opened while the source was away.
    func testAFilmOpensByItselfWhenItsSourceIsBack() async {
        library.check = .unreachable(details: "no route")
        library.resumeMs = 600_000
        let m = model(pace: .init(ask: .milliseconds(10)))
        await m.start()
        await settle()
        XCTAssertEqual(m.phase, .failed("«NAS» does not answer. Check that it is on."))
        library.check = .ready
        await until("it opens") { self.backend.opened.count == 1 }
        await settle()
        XCTAssertEqual(m.phase, .playing)
        XCTAssertEqual(backend.opened.map(\.startPositionMs), [600_000])
        m.stop()
    }

    func testAClosedPlayerDoesNotWaitForItsSource() async {
        library.check = .unreachable(details: "no route")
        let m = model(pace: .init(ask: .milliseconds(10)))
        await m.start()
        m.stop()
        library.check = .ready
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(backend.opened.isEmpty)
    }

    /// BUG-804: the source goes away while the film opens from the beginning;
    /// a file that never opens still ends on the card.
    func testAFilmThatDoesNotOpenIsTriedAFewTimes() async {
        backend.silent = true
        let m = model(pace: .init(ask: .milliseconds(10)))
        await m.start()
        await settle()
        await stopsAgain(upTo: 1 + PlayerModel.comebackLimit)
        backend.emit(.error(error: .Source(details: "cannot open")))
        await settle()
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(m.phase, .failed("This file could not be opened."))
        XCTAssertEqual(backend.opened.count, 1 + PlayerModel.comebackLimit)
        m.stop()
    }

    /// BUG-804: also when the film stops once more before it is open.
    func testTheChosenTracksStayWhenAFilmGoesOn() async {
        let second = FakePlayerBackend(), third = FakePlayerBackend()
        second.silent = true
        var made = [backend!, second, third]
        let m = PlayerModel(
            itemID: "m1", library: library, makeBackend: { _ in made.removeFirst() },
            pace: .init(ask: .milliseconds(10))
        )
        await m.start()
        await settle()
        m.selectAudio("a2")
        m.selectSubtitle("s2")
        backend.emit(.position(positionMs: 900_000, bufferedMs: 900_000))
        await settle()
        backend.emit(.error(error: .Source(details: "read error")))
        await until("it opens again") { second.opened.count == 1 }
        await settle()
        second.emit(.error(error: .Source(details: "read error")))
        await until("and again") { third.opened.count == 1 }
        await settle()
        XCTAssertEqual(third.audio, "a2")
        XCTAssertEqual(third.subtitle, "s2")
        XCTAssertEqual(m.audioTrack, "a2")
        XCTAssertEqual(m.subtitleTrack, "s2")
        XCTAssertEqual(third.opened.map(\.startPositionMs), [900_000])
        m.stop()
    }

    /// The tracks of one episode are not those of the next one.
    func testTheNextEpisodeDoesNotGetTheTracksOfTheLastOne() async {
        let second = FakePlayerBackend()
        var made = [backend!, second]
        let m = PlayerModel(
            itemID: "e1", library: library, makeBackend: { _ in made.removeFirst() },
            reconnect: { false }, pace: .init(ask: .milliseconds(10))
        )
        await m.start()
        await settle()
        m.selectAudio("a2")
        await settle()
        library.check = .unreachable(details: "no route")
        m.playNext()
        await settle()
        XCTAssertEqual(m.phase, .failed("«NAS» does not answer. Check that it is on."))
        library.check = .ready
        await until("the next episode") { second.opened.count == 1 }
        await settle()
        XCTAssertEqual(m.itemID, "e2")
        XCTAssertNil(second.audio)
        m.stop()
    }

    /// The library gives no place for the first 2 % and the last 5 %.
    func testTryAgainKeepsAPlaceTheLibraryDoesNotGive() async {
        for place: UInt64 in [30000, 2_900_000] {
            let first = FakePlayerBackend(), second = FakePlayerBackend()
            var made = [first, second]
            let m = PlayerModel(itemID: "m1", library: library, makeBackend: { _ in made.removeFirst() })
            await m.start()
            await settle()
            first.emit(.position(positionMs: place, bufferedMs: place))
            await settle()
            first.emit(.error(error: .Source(details: "read error")))
            await settle()
            XCTAssertEqual(m.phase, .failed("«NAS» stopped sending the file. Your place is saved."))
            await m.retry()
            await settle()
            XCTAssertEqual(second.opened.map(\.startPositionMs), [place])
            XCTAssertEqual(m.phase, .playing)
            m.stop()
        }
    }

    /// Also when the first engine refuses the file and the next one plays it.
    func testTryAgainKeepsTheSpeedAndTheVolume() async {
        let first = FakePlayerBackend(), refusing = FakePlayerBackend(), next = FakePlayerBackend()
        refusing.refuses = "no decoder"
        refusing.fallback = { next }
        var made = [first, refusing]
        let m = PlayerModel(itemID: "m1", library: library, makeBackend: { _ in made.removeFirst() })
        await m.start()
        await settle()
        m.setRate(1.5)
        m.setVolume(40)
        first.emit(.position(positionMs: 900_000, bufferedMs: 900_000))
        await settle()
        first.emit(.error(error: .Source(details: "read error")))
        await settle()
        await m.retry()
        await settle()
        XCTAssertTrue(m.backend === next)
        XCTAssertEqual(next.opened.map(\.startPositionMs), [900_000])
        XCTAssertEqual(next.rate, 1.5)
        XCTAssertEqual(next.hub.state.volume, 40)
        XCTAssertEqual(m.rate, 1.5)
        XCTAssertEqual(m.volume, 40)
        m.stop()
    }

    func testFromTheBeginningLeavesTheStoredPlace() async {
        library.resumeMs = 600_000
        library.check = .unreachable(details: "x")
        let m = PlayerModel(itemID: "m1", startAt: 0, library: library, makeBackend: { [backend] _ in backend! })
        await m.start()
        XCTAssertTrue(backend.opened.isEmpty)
        // Also when the source had to be woken up first.
        library.check = .ready
        await m.retry()
        await settle()
        XCTAssertEqual(backend.opened.map(\.startPositionMs), [0])
        XCTAssertEqual(m.positionMs, 0)
    }

    func testAClosedPlayerDoesNotTryAgain() async {
        library.check = .unreachable(details: "x")
        let m = await started()
        m.stop()
        library.check = .ready
        await m.retry()
        XCTAssertTrue(backend.opened.isEmpty)
    }

    /// BUG-734: English words of the core are not for the screen.
    func testTheWordsOfTheCoreStayOffTheScreen() async {
        for check in [PlayCheck.unreachable(details: "raw words"), .notFound(details: "raw words"), .failed(details: "raw words")] {
            library.check = check
            let m = await started()
            guard case let .failed(message) = m.phase else { return XCTFail("\(m.phase)") }
            XCTAssertFalse(message.contains("raw words"), message)
            XCTAssertEqual(m.lastError, "raw words")
        }
    }

    /// BUG-734: a film keeps the system screen saver away, a pause does not.
    func testOnlyARunningFilmKeepsTheScreenAwake() async {
        let m = model()
        XCTAssertFalse(m.keepsAwake)
        await m.start()
        await settle()
        XCTAssertTrue(m.keepsAwake)
        m.playPause()
        await settle()
        XCTAssertFalse(m.keepsAwake)
        m.playPause()
        await settle()
        backend.emit(.error(error: .Decoder(details: "x")))
        await settle()
        XCTAssertFalse(m.keepsAwake)
    }

    /// EXT-005: asked before anything is closed; a source that says nothing
    /// does not hold the answer.
    func testWhyATitleCannotOpen() async {
        let all: [(PlayCheck, String?)] = [
            (.ready, nil),
            (.passwordNeeded(sourceId: 7, sourceName: "NAS", username: nil), "password"),
            (.unreachable(details: "x"), "source_off"),
            (.notFound(details: "x"), "not_found"),
            (.failed(details: "x"), "failed"),
        ]
        for (check, why) in all {
            library.check = check
            let said = await PlayerModel.refusal(of: "m1", in: library, reconnect: { false })
            XCTAssertEqual(said, why)
        }
        library.check = .ready
        library.duringCheck = { _ in Thread.sleep(forTimeInterval: 1) }
        let silent = await PlayerModel.refusal(of: "m1", in: library, limit: .milliseconds(50))
        XCTAssertEqual(silent, "source_off")
    }

    /// SUB-053: a title sent from a phone gets our relay as one started here.
    func testATitleOfAnotherDeviceIsTriedThroughOurRelay() async {
        library.check = .unreachable(details: "x")
        let said = await PlayerModel.refusal(of: "m1", in: library, reconnect: { [library] in
            library?.check = .ready
            return true
        })
        XCTAssertNil(said)
        library.check = .unreachable(details: "x")
        let late = await PlayerModel.refusal(of: "m1", in: library, limit: .milliseconds(50), reconnect: {
            try? await Task.sleep(for: .seconds(1))
            return false
        })
        XCTAssertEqual(late, "source_off")
    }

    func testSplitMoviesPlayAsOneEDLTimeline() {
        XCTAssertEqual(PlayerModel.mediaURI(["file:///a.mkv"]), "file:///a.mkv")
        let edl = PlayerModel.mediaURI(["file:///cd1.avi", "file:///cd2.avi"])
        XCTAssertEqual(edl, "edl://%15%file:///cd1.avi;%15%file:///cd2.avi")
        // The engine reads each part from the core: it rewrites the parts.
        XCTAssertEqual(MPVEDL.parts(of: edl), ["file:///cd1.avi", "file:///cd2.avi"])
        XCTAssertEqual(
            MPVEDL.mapParts(of: edl) { "pa-core://" + $0 },
            "edl://%25%pa-core://file:///cd1.avi;%25%pa-core://file:///cd2.avi"
        )
        let utf8 = ["http://127.0.0.1:1/t/1/Фильм;1.mkv", "http://127.0.0.1:1/t/1/Фильм;2.mkv"]
        XCTAssertEqual(MPVEDL.parts(of: PlayerModel.mediaURI(utf8)), utf8)
        XCTAssertNil(MPVEDL.parts(of: "edl://a.mkv,0,10;b.mkv"))
    }

    // MARK: Review fixes

    /// The credits of the old episode keep playing while the next one is
    /// checked on a slow NAS: Next Up must not come back and count down
    /// into the episode after.
    func testNextUpDoesNotComeBackWhileTheNextEpisodeOpens() async {
        library.segments = [PlaySkipSegment(kind: .credits, startMs: 2_900_000, endMs: 3_000_000)]
        let m = await started("e1")
        backend.emit(.position(positionMs: 2_910_000, bufferedMs: 2_910_000))
        await settle()
        XCTAssertTrue(m.upNextVisible)
        let backend = backend!
        library.duringCheck = { id in
            guard id == "e2" else { return }
            // Reports of the old file while the network answers.
            for p in stride(from: UInt64(2_920_000), through: 2_960_000, by: 10000) {
                backend.emit(.position(positionMs: p, bufferedMs: p))
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        m.select()
        XCTAssertFalse(backend.playing, "the old file pauses at once")
        await settle()
        await settle()
        XCTAssertEqual(m.itemID, "e2")
        XCTAssertEqual(m.phase, .playing)
        XCTAssertFalse(m.upNextVisible, "Next Up does not show over the new episode")
        XCTAssertEqual(m.upNextSeconds, PlayerModel.upNextCountdown)
        XCTAssertFalse(library.saves.contains { $0.itemID == "e2" && $0.watched })
        XCTAssertEqual(backend.opened.count, 2)
    }

    func testScrubPreviewsAreFetchedOffTheMainActor() async {
        let previews = FakeSeekPreviews()
        library.seekPreviews = previews
        library.resumeMs = 600_000
        let m = await started()
        await settle()
        m.playPause()
        await settle()
        m.move(.right)
        await settle()
        XCTAssertEqual(m.scrubMs, 610_000)
        XCTAssertNotNil(m.scrubPreview)
        XCTAssertFalse(previews.asked.isEmpty)
        XCTAssertTrue(previews.asked.allSatisfy { !$0.main }, "never on the main thread")
        XCTAssertTrue(previews.asked.contains { $0.ms == 620_000 }, "the next step is fetched ahead")
        XCTAssertTrue(m.menu())
        XCTAssertNil(m.scrubPreview)
    }

    func testLeavingTheForegroundPausesSavesAndSuspendsVideo() async {
        let m = await started()
        backend.emit(.position(positionMs: 5000, bufferedMs: 5000))
        await settle()
        clock += 3
        backend.emit(.position(positionMs: 7000, bufferedMs: 7000))
        await settle()
        let before = library.saves.count
        m.enterBackground()
        await settle()
        XCTAssertFalse(backend.playing)
        XCTAssertTrue(backend.videoSuspended)
        XCTAssertGreaterThan(library.saves.count, before)
        XCTAssertEqual(library.saves.last?.positionMs, 7000)
        m.enterForeground()
        XCTAssertFalse(backend.videoSuspended)
        XCTAssertTrue(m.osdVisible)
        XCTAssertFalse(m.playing, "back paused, with the OSD")
    }

    /// The TV button while the NAS wakes up: the film opens paused, without
    /// a picture, and nothing plays under the Home Screen.
    func testAFilmPreparedInTheBackgroundOpensPaused() async {
        let m = model()
        library.duringCheck = { _ in Thread.sleep(forTimeInterval: 0.05) }
        let start = Task { await m.start() }
        await Task.yield()
        m.enterBackground()
        await start.value
        await settle()
        XCTAssertEqual(backend.opened.map(\.play), [false])
        XCTAssertTrue(backend.videoSuspended)
        // A phone does not start it there either.
        m.setPlaying(true)
        XCTAssertFalse(backend.playing)
        m.enterForeground()
        XCTAssertFalse(backend.videoSuspended)
        XCTAssertTrue(m.osdVisible)
        m.playPause()
        XCTAssertTrue(backend.playing)
    }

    func testTheNextEpisodePreparedInTheBackgroundOpensPaused() async {
        let m = await started("e1")
        library.duringCheck = { _ in Thread.sleep(forTimeInterval: 0.05) }
        m.playNext()
        m.enterBackground()
        XCTAssertTrue(backend.videoSuspended, "the old picture stops too")
        for _ in 0 ..< 50 where backend.opened.count < 2 { await settle() }
        XCTAssertEqual(m.itemID, "e2")
        XCTAssertEqual(backend.opened.last?.play, false)
        XCTAssertFalse(backend.playing)
    }

    /// Menu while the source answers: the player is gone, nothing opens.
    func testStopWhilePreparingOpensNothing() async {
        let m = model()
        library.duringCheck = { _ in Thread.sleep(forTimeInterval: 0.05) }
        var closed = false
        m.onClose = { closed = true }
        let start = Task { await m.start() }
        await Task.yield()
        m.stop()
        await start.value
        await settle()
        XCTAssertTrue(backend.opened.isEmpty)
        XCTAssertNil(m.backend)
        XCTAssertNil(m.onClose, "the view's close action is let go")
        XCTAssertFalse(closed)
    }

    func testAnEarlyEndIsNotWatchedAndSaysWhy() async {
        let m = await started()
        var closed = false
        m.onClose = { closed = true }
        backend.emit(.position(positionMs: 1_200_000, bufferedMs: 1_200_000))
        await settle()
        // The NAS dropped: libmpv reports the end at 40 %.
        clock += 20
        backend.emit(.position(positionMs: 3_000_000, bufferedMs: 3_000_000))
        backend.emit(.ended)
        await settle()
        XCTAssertFalse(library.saves.contains { $0.watched })
        XCTAssertFalse(
            library.saves.contains { $0.positionMs > 1_200_000 },
            "a place at the end is «watched» for the library"
        )
        XCTAssertEqual(library.saves.last, .init(itemID: "m1", positionMs: 1_200_000, watched: false))
        XCTAssertFalse(closed)
        guard case let .failed(message) = m.phase else { return XCTFail("\(m.phase)") }
        XCTAssertEqual(message, "«NAS» stopped sending the file. Your place is saved.")
    }

    func testAnErrorMidFileStopsAndSaves() async {
        let m = await started()
        backend.emit(.position(positionMs: 900_000, bufferedMs: 900_000))
        await settle()
        backend.emit(.error(error: .Decoder(details: "read error")))
        await settle()
        XCTAssertEqual(m.lastError, "read error")
        guard case let .failed(message) = m.phase else { return XCTFail("\(m.phase)") }
        XCTAssertEqual(message, "Playback stopped. Your place is saved.")
        XCTAssertEqual(library.saves.last, .init(itemID: "m1", positionMs: 900_000, watched: false))
    }

    /// PLAY-APL-005: what the own engine cannot open goes on in the next one.
    func testAFileTheEngineCannotOpenGoesToTheNextOne() async {
        let next = FakePlayerBackend()
        backend.refuses = "no decoder"
        backend.fallback = { next }
        let m = await started()
        await settle()
        XCTAssertTrue(backend.closed)
        XCTAssertEqual(next.opened.count, 1)
        XCTAssertEqual(m.phase, .playing)
        XCTAssertTrue(m.playing)
        // The old engine is not listened to any more.
        backend.emit(.ended)
        await settle()
        XCTAssertEqual(m.phase, .playing)
    }

    /// PLAY-APL-002: also when the film goes on from the middle; the next
    /// engine starts at the same place.
    func testTheNextEngineTakesOverFromTheMiddle() async {
        let next = FakePlayerBackend()
        library.resumeMs = 900_000
        backend.refuses = "no picture in this file"
        backend.fallback = { next }
        let m = await started()
        await settle()
        XCTAssertTrue(backend.closed)
        XCTAssertEqual(next.opened.first?.startPositionMs, 900_000)
        XCTAssertEqual(m.phase, .playing)
    }

    /// PLAY-APL-002: an episode the system player does not take is not given
    /// to it, and one it shows better does not stay with libmpv.
    func testTheEngineFollowsTheNextEpisode() async {
        let second = FakePlayerBackend()
        backend.engines = [.avFoundation, .mpv]
        library.systemPlayer = ["e1"]
        var made = [backend!, second]
        let m = PlayerModel(itemID: "e1", library: library, makeBackend: { _ in made.removeFirst() })
        await m.start()
        await settle()
        XCTAssertEqual(backend.opened.count, 1)
        m.playNext()
        await settle()
        XCTAssertTrue(backend.closed)
        XCTAssertEqual(second.opened.count, 1)
        XCTAssertTrue(m.backend === second)
    }

    /// PLAY-APL-002: the system player gets the HLS of the own server, and
    /// the engine that takes over gets the file, from the same place.
    func testHLSOfTheServerIsOnlyForTheSystemPlayer() async throws {
        library.serverHLS = ["m1"]
        library.resumeMs = 900_000
        let target = try library.playTarget(itemID: "m1")
        XCTAssertEqual(PlayerBackends.choose(for: target).engines.first, .avFoundation)
        let next = FakePlayerBackend()
        next.engines = [.mpv]
        backend.engines = [.avFoundation, .mpv]
        backend.refuses = "not found"
        backend.fallback = { next }
        let m = await started()
        await settle()
        XCTAssertEqual(backend.opened.first?.items.first?.uri, "http://127.0.0.1:1/token/1/m1/index.m3u8")
        XCTAssertEqual(next.opened.first?.items.first?.uri, "http://127.0.0.1:1/token/1/m1.mkv")
        XCTAssertEqual(next.opened.first?.startPositionMs, 900_000)
        XCTAssertEqual(m.phase, .playing)
    }

    /// PLAY-APL-011: the same order plays the next episode with the engine
    /// that is there.
    func testTheEngineStaysForTheSameKindOfFile() async {
        let m = await started("e1")
        m.playNext()
        await settle()
        XCTAssertFalse(backend.closed)
        XCTAssertEqual(backend.opened.count, 2)
    }

    /// PLAY-APL-011: the beta comes into the order only when it is on, and
    /// every engine hands a film to the next one of the order.
    func testTheEnginesFollowTheOrderOfTheCore() throws {
        let defaults = UserDefaults.standard
        library.systemPlayer = ["m2"]
        let plain = try library.playTarget(itemID: "m1"), hdr = try library.playTarget(itemID: "m2")

        defaults.set(false, forKey: PlayerBackends.ownEngineKey)
        XCTAssertEqual(PlayerBackends.choose(for: plain).engines, [.mpv])
        XCTAssertEqual(PlayerBackends.choose(for: hdr).engines, [.avFoundation, .mpv])
        defaults.set(true, forKey: PlayerBackends.ownEngineKey)
        XCTAssertEqual(PlayerBackends.choose(for: plain).engines, [.videoToolbox, .mpv])
        XCTAssertEqual(PlayerBackends.choose(for: hdr).engines, [.avFoundation, .videoToolbox, .mpv])

        let first = try PlayerBackends.make(for: hdr)
        defer { first.close() }
        XCTAssertTrue(first is SystemPlayerBackend)
        let second = try XCTUnwrap(first.fallback)()
        defer { second.close() }
        XCTAssertTrue(second is SampleBufferBackend)
        XCTAssertEqual(second.engines, [.videoToolbox, .mpv])
        let third = try XCTUnwrap(second.fallback)()
        defer { third.close() }
        XCTAssertTrue(third is MPVBackend)
        XCTAssertNil(third.fallback)
    }

    // MARK: Away from home (SUB-053)

    private static let file = "http://127.0.0.1:1/token/1/m1.mkv"
    private static let live = "http://127.0.0.1:1/token/1/live/m1.mkv/index.m3u8"

    /// A film of 20 Mbit/s over a relay that lets 4 Mbit/s through.
    private func throughARelay() {
        library.link = AwayLink(away: true, relayed: true, capKbps: 4000, linkKbps: nil)
        library.fileSize = 7_500_000_000
        library.live = Self.live
    }

    private func until(_ what: String, _ ok: () -> Bool) async {
        for _ in 0 ..< 500 where !ok() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ok(), what)
    }

    private func uris(_ backend: FakePlayerBackend) -> [String?] { backend.opened.map { $0.items.first?.uri } }

    func testAFilmTooBigForTheRelayGoesOnInALowerQuality() async {
        throughARelay()
        library.resumeMs = 600_000
        let gate = DispatchSemaphore(value: 0)
        library.duringLive = { gate.wait() }
        let m = await started()
        await until("asked") { self.library.liveAsked == ["4000 - -"] }
        XCTAssertEqual(uris(backend), [Self.file], "the film plays meanwhile")
        // Picked while the server was asked: it is asked again with them.
        m.selectAudio("a2")
        m.selectSubtitle("s2")
        backend.emit(.position(positionMs: 605_000, bufferedMs: 605_000))
        await settle()
        gate.signal()
        gate.signal()
        await until("the lower quality") { self.backend.opened.count == 2 }
        await settle()
        XCTAssertEqual(library.liveAsked, ["4000 - -", "4000 1 1"])
        XCTAssertEqual(uris(backend), [Self.file, Self.live])
        XCTAssertEqual(backend.opened.last?.startPositionMs, 605_000)
        XCTAssertEqual(backend.opened.last?.play, true)
        XCTAssertTrue(m.playing)
        // The panel shows the tracks of the file; the server sent one of them.
        XCTAssertEqual(m.audioTracks.map(\.id), ["a1", "a2"])
        XCTAssertEqual(m.audioTrack, "a2")
        XCTAssertEqual(m.subtitleTrack, "s2")
        XCTAssertEqual(backend.subtitle, "s1")

        // Another track: the same quality with it.
        gate.signal()
        m.selectAudio("a1")
        await until("the other track") { self.backend.opened.count == 3 }
        XCTAssertEqual(library.liveAsked.last, "4000 0 1")
        m.selectAudio("a2")
        gate.signal()
        await until("and back") { self.backend.opened.count == 4 }
        await settle()

        // The server gave up: the file goes on with the chosen tracks.
        backend.emit(.position(positionMs: 700_000, bufferedMs: 700_000))
        await settle()
        library.live = nil
        gate.signal()
        backend.emit(.error(error: .Source(details: "gone")))
        await until("the file") { self.backend.opened.count == 5 }
        await settle()
        XCTAssertEqual(uris(backend).last, Self.file)
        XCTAssertEqual(backend.opened.last?.startPositionMs, 700_000)
        XCTAssertEqual(m.phase, .playing)
        XCTAssertTrue(m.playing)
        XCTAssertEqual(m.audioTrack, "a2")
        XCTAssertEqual(m.subtitleTrack, "s2")
        XCTAssertEqual(backend.opened.count, 5)
        XCTAssertEqual(library.liveAsked.count, 5, "asked once more, then left alone")
        XCTAssertEqual(library.liveAsked.last, "4000 1 1")
        XCTAssertFalse(library.saves.contains { $0.positionMs < 600_000 })
        m.stop()
    }

    func testAServerWithoutAFreePlaceLeavesTheFilmAsItIs() async {
        throughARelay()
        library.live = nil
        let m = await started()
        await until("asked") { self.library.liveAsked.count == 1 }
        await settle()
        XCTAssertEqual(uris(backend), [Self.file])
        XCTAssertEqual(m.phase, .playing)
        XCTAssertTrue(m.playing)
        m.stop()
    }

    func testAPausedFilmStaysPausedInTheLowerQuality() async {
        throughARelay()
        library.resumeMs = 600_000
        let gate = DispatchSemaphore(value: 0)
        library.duringLive = { gate.wait() }
        let m = await started()
        await until("asked") { self.library.liveAsked.count == 1 }
        m.playPause()
        await settle()
        gate.signal()
        await until("the lower quality") { self.backend.opened.count == 2 }
        await settle()
        XCTAssertEqual(backend.opened.last?.play, false)
        XCTAssertFalse(m.playing)
        XCTAssertEqual(m.positionMs, 600_000)
        m.stop()
    }

    /// The engine opens the lower quality and says «0» before it is there.
    func testNoPlaceIsLostWhileTheQualityChanges() async {
        throughARelay()
        library.resumeMs = 600_000
        let gate = DispatchSemaphore(value: 0)
        library.duringLive = { gate.wait() }
        let m = await started()
        await until("asked") { self.library.liveAsked.count == 1 }
        backend.silent = true
        gate.signal()
        await until("the lower quality") { self.backend.opened.count == 2 }
        XCTAssertTrue(m.playing, "it loads, nobody paused it")
        backend.emit(.loading(index: 0))
        backend.emit(.loaded(durationMs: 2_999_000, videoWidth: 1280, videoHeight: 720))
        backend.emit(.position(positionMs: 0, bufferedMs: 0))
        await settle()
        XCTAssertEqual(m.positionMs, 600_000)
        XCTAssertEqual(m.durationMs, 3_000_000, "the length of the file")
        m.stop()
        await settle()
        XCTAssertFalse(library.saves.isEmpty)
        XCTAssertTrue(library.saves.allSatisfy { $0.positionMs == 600_000 && !$0.watched })
    }

    /// The stream broke off: its end is not the end of the film.
    func testALowerQualityThatBreaksOffGoesBackToTheFile() async {
        throughARelay()
        library.resumeMs = 600_000
        let m = await started()
        await until("the lower quality") { self.backend.opened.count == 2 }
        await settle()
        library.live = nil
        backend.emit(.position(positionMs: 660_000, bufferedMs: 660_000))
        backend.emit(.position(positionMs: 3_000_000, bufferedMs: 3_000_000))
        backend.emit(.ended)
        await until("the file") { self.backend.opened.count == 3 }
        await settle()
        XCTAssertEqual(uris(backend).last, Self.file)
        XCTAssertEqual(backend.opened.last?.startPositionMs, 660_000)
        XCTAssertEqual(m.phase, .playing)
        XCTAssertFalse(library.saves.contains { $0.watched || $0.positionMs > 660_000 })
        m.stop()
    }

    /// A lost connection: the same quality again, the file only when that
    /// breaks at once too.
    func testALowerQualityThatBreaksOffIsAskedForOnceMore() async {
        throughARelay()
        library.resumeMs = 600_000
        let m = await started()
        await until("the lower quality") { self.backend.opened.count == 2 }
        await settle()
        backend.emit(.position(positionMs: 660_000, bufferedMs: 660_000))
        backend.emit(.error(error: .Source(details: "asleep")))
        backend.emit(.playingChanged(playing: false))
        await until("again") { self.backend.opened.count == 3 }
        await settle()
        XCTAssertEqual(library.liveAsked, ["4000 - -", "4000 - -"])
        XCTAssertEqual(uris(backend).last, Self.live)
        XCTAssertEqual(backend.opened.last?.startPositionMs, 660_000)
        XCTAssertEqual(backend.opened.last?.play, true)
        XCTAssertEqual(m.phase, .playing)
        XCTAssertTrue(m.playing)

        backend.emit(.error(error: .Source(details: "gone")))
        await until("the file") { self.backend.opened.count == 4 }
        await settle()
        XCTAssertEqual(uris(backend).last, Self.file)
        XCTAssertEqual(library.liveAsked.count, 2)
        m.stop()
    }

    /// The file that comes back may not open over the relay either.
    func testAFileThatDoesNotOpenAfterALowerQualityIsNotLeftWaiting() async {
        throughARelay()
        library.resumeMs = 600_000
        let m = model(pace: .init(slowOpen: .milliseconds(200)))
        await m.start()
        await until("the lower quality") { self.backend.opened.count == 2 }
        await settle()
        library.live = nil
        backend.silent = true
        backend.emit(.error(error: .Source(details: "gone")))
        await until("the file") { self.backend.opened.count == 3 }
        XCTAssertEqual(uris(backend).last, Self.file)
        library.live = Self.live
        await until("the lower quality again") { self.backend.opened.count == 4 }
        XCTAssertEqual(uris(backend).last, Self.live)
        XCTAssertEqual(backend.opened.last?.startPositionMs, 600_000)
        XCTAssertEqual(m.phase, .playing)
        m.stop()
    }

    /// Only libmpv plays the lower quality; the file gets its engine back.
    func testTheLowerQualityPlaysInLibmpv() async {
        throughARelay()
        library.systemPlayer = ["m1"]
        let low = FakePlayerBackend(), again = FakePlayerBackend()
        backend.engines = [.avFoundation, .mpv]
        again.engines = [.avFoundation, .mpv]
        var made = [backend!, again]
        let m = PlayerModel(
            itemID: "m1", library: library, makeBackend: { _ in made.removeFirst() }, makeMPV: { low }
        )
        await m.start()
        await until("the lower quality") { low.opened.count == 1 }
        XCTAssertTrue(backend.closed)
        XCTAssertEqual(uris(low), [Self.live])
        XCTAssertTrue(m.backend === low)
        await settle()
        // Late words of the closed engine count for nothing.
        backend.emit(.error(error: .Decoder(details: "late")))
        await settle()
        XCTAssertEqual(m.phase, .playing)
        XCTAssertTrue(m.backend === low)

        library.live = nil
        low.emit(.error(error: .Source(details: "gone")))
        await until("the file") { again.opened.count == 1 }
        XCTAssertTrue(low.closed)
        XCTAssertEqual(uris(again), [Self.file])
        XCTAssertEqual(m.phase, .playing)
        m.stop()
    }

    func testAtHomeTheServerMakesNothing() async {
        library.fileSize = 7_500_000_000
        library.live = Self.live
        let m = await started()
        await settle()
        XCTAssertEqual(library.liveAsked, [])
        XCTAssertEqual(uris(backend), [Self.file])
        m.stop()
    }

    private final class Uptime {
        var seconds: TimeInterval = 0
        func next() -> TimeInterval {
            seconds += 1
            return seconds
        }
    }

    func testAFilmThatKeepsStoppingGetsALowerQuality() async {
        throughARelay()
        library.link = AwayLink(away: true, relayed: false, capKbps: nil, linkKbps: nil)
        let uptime = Uptime()
        let m = model(pace: .init(tick: .milliseconds(5), uptime: { uptime.next() }))
        await m.start()
        await until("a while") { uptime.seconds > 20 }
        XCTAssertEqual(library.liveAsked, [], "nothing is known against the file")
        backend.emit(.bufferingChanged(buffering: true))
        await until("the lower quality") { self.backend.opened.count == 2 }
        XCTAssertEqual(library.liveAsked.first, "8000 - -")
        m.stop()
    }

    func testAFileThatDoesNotOpenOverARelayComesInALowerQuality() async {
        throughARelay()
        library.resumeMs = 600_000
        backend.silent = true
        let m = model(pace: .init(slowOpen: .milliseconds(50)))
        await m.start()
        await until("the lower quality") { self.backend.opened.count == 2 }
        XCTAssertEqual(library.liveAsked, ["4000 - -"])
        XCTAssertEqual(uris(backend), [Self.file, Self.live])
        XCTAssertEqual(backend.opened.last?.startPositionMs, 600_000)
        XCTAssertEqual(backend.opened.last?.play, true)
        m.stop()
    }

    func testAServerOutOfReachIsTriedAgainThroughOurRelay() async {
        library.check = .unreachable(details: "x")
        var asked = 0
        let refused = model(reconnect: {
            asked += 1
            return false
        })
        await refused.start()
        guard case let .failed(message) = refused.phase else { return XCTFail("\(refused.phase)") }
        XCTAssertFalse(message.contains("network"), message)
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(backend.opened.isEmpty)

        let letIn = model(reconnect: { [library] in
            library?.check = .ready
            return true
        })
        await letIn.start()
        await settle()
        XCTAssertEqual(letIn.phase, .playing)
        XCTAssertEqual(backend.opened.count, 1)
        letIn.stop()
    }

    func testTimesAndEndsAt() async {
        let m = await started()
        backend.emit(.position(positionMs: 1_000_000, bufferedMs: 1_000_000))
        await settle()
        XCTAssertEqual(m.remainingMs, 2_000_000)
        XCTAssertEqual(m.endsAt, clock.addingTimeInterval(2000))
        backend.emit(.position(positionMs: 3_000_000, bufferedMs: 3_000_000))
        await settle()
        XCTAssertNil(m.endsAt)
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
        // DSN-055: what the file leaves out comes from its own colours, not
        // from another theme: white is the text, its label the background.
        XCTAssertEqual(p.focusFill, p.text)
        XCTAssertEqual(p.focusLabel, p.bg)
        let grey = UIColor(p.surfaceRaised)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        XCTAssertTrue(grey.getRed(&r, green: &g, blue: &b, alpha: nil))
        XCTAssertEqual(r, 0.24, accuracy: 0.005)
        XCTAssertEqual(r, b, accuracy: 0.001)
        XCTAssertEqual(p.onAccent, .white, "white still reads on a mid accent")
        // DSN-036: a silver accent gets the graphite label, not white.
        let silver = json.replacingOccurrences(of: "[0.76,0.46,0.5]", with: "[0.79,0.81,0.84]")
        let s = try XCTUnwrap(RedesignPalette.parse(Data(silver.utf8)))
        XCTAssertEqual(s.onAccent, Color(.sRGB, red: 0.1, green: 0.1, blue: 0.1, opacity: 1))
        // The bundled palette is the owner's «Оникс».
        XCTAssertNotNil(RedesignPalette.load(named: RedesignPalette.defaultName))
        // DSN-036: every bundled palette loads; the default is «Оникс».
        XCTAssertEqual(RedesignPalette.defaultName, "onyx")
        for name in RedesignPalette.bundledNames {
            XCTAssertNotNil(RedesignPalette.load(named: name), name)
        }
    }
}
