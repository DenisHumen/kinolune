// SPDX-License-Identifier: MPL-2.0
// TV-013: the music queue and the player on a fake engine: what the engine
// is told to play stays in step with the queue through jumps, shuffle and
// edits, plays are counted once, a video silences the music, and a source
// that asks for a password gets one.
import Combine
import PACore
import XCTest
@testable import TVApp

final class MusicQueueTests: XCTestCase {
    private func ids(_ queue: MusicQueue) -> [String] { queue.entries.map(\.trackID) }

    func testQueuedTracksFollowTheCurrentOne() {
        var queue = MusicQueue()
        queue.replace(["a", "b", "c"], index: 1, source: "Album")
        queue.add(["x"], next: false)
        queue.add(["y"], next: false)
        queue.add(["z"], next: true)
        XCTAssertEqual(ids(queue), ["a", "b", "z", "x", "y", "c"])
        XCTAssertEqual(queue.current?.trackID, "b")
        queue.removeUpNext(id: queue.upNext[1].id)
        XCTAssertEqual(ids(queue), ["a", "b", "z", "y", "c"])
        // The current track and those before it stay.
        queue.removeUpNext(id: queue.entries[1].id)
        XCTAssertEqual(queue.entries.count, 5)
    }

    func testShuffleKeepsTheCurrentTrackAndComesBack() {
        var queue = MusicQueue()
        let all = (1 ... 30).map(String.init)
        queue.replace(all, index: 4)
        queue.add(["queued"], next: true)
        queue.setShuffled(true)
        XCTAssertEqual(queue.position, 0)
        XCTAssertEqual(Array(ids(queue).prefix(2)), ["5", "queued"])
        XCTAssertEqual(Set(ids(queue)), Set(all + ["queued"]))
        XCTAssertNotEqual(Array(ids(queue).dropFirst(2)), all.filter { $0 != "5" })
        queue.setShuffled(false)
        XCTAssertEqual(ids(queue), Array(all[..<5]) + ["queued"] + Array(all[5...]))
        XCTAssertEqual(queue.current?.trackID, "5")
    }

    func testTheEndsDependOnRepeat() {
        var queue = MusicQueue()
        XCTAssertNil(queue.nextPosition)
        queue.replace(["a", "b"], index: 1)
        XCTAssertNil(queue.nextPosition)
        XCTAssertEqual(queue.previousPosition, 0)
        queue.repeatMode = .all
        XCTAssertEqual(queue.nextPosition, 0)
        XCTAssertEqual(MusicQueue.RepeatMode.off.next.next.next, .off)
    }

    func testTheSungLine() {
        let lines = [1000, 2000, 2000, 5000].map { MusicLyricLine(timeMs: $0, text: "") }
        let lyrics = MusicLyrics(lines: lines, plain: nil)
        XCTAssertNil(lyrics.line(at: 999))
        XCTAssertEqual(lyrics.line(at: 1000), 0)
        XCTAssertEqual(lyrics.line(at: 4999), 2)
        XCTAssertEqual(lyrics.line(at: 90000), 3)
    }
}

/// Plays nothing; the tests move it.
private final class FakeMusicEngine: MusicEngine {
    var onStatus: (@Sendable (MusicEngineStatus) -> Void)?
    var status = MusicEngineStatus()
    var uris: [String] = []
    var opens = 0
    var seeks: [Int64] = []
    var albumOrder: Bool?
    /// Jumps are reported only by ``report(_:)``, as with a slow source.
    var slowJumps = false

    func report(_ change: (inout MusicEngineStatus) -> Void) {
        change(&status)
        onStatus?(status)
    }

    func open(_ uris: [String], index: Int, startMs: Int64, play: Bool) throws {
        opens += 1
        self.uris = uris
        var next = MusicEngineStatus()
        next.queue = status.queue + 1
        next.trackCount = uris.count
        next.currentIndex = index
        next.positionMs = startMs
        next.durationMs = 100_000
        next.loaded = true
        next.paused = !play
        status = next
    }

    func replaceUpcoming(_ uris: [String]) throws {
        self.uris = [self.uris[status.currentIndex ?? 0]] + uris
        status.currentIndex = 0
        status.trackCount = self.uris.count
    }

    func jump(to index: Int) throws {
        if !slowJumps { report { $0.currentIndex = index; $0.positionMs = 0; $0.ended = false } }
    }

    func seek(toMs positionMs: Int64) throws { seeks.append(positionMs) }
    func pause() throws { report { $0.paused = true } }
    func resume() throws { report { $0.paused = false } }
    func setRepeatOne(_: Bool) throws {}
    func setAlbumOrder(_ album: Bool) throws { albumOrder = album }
    func stop() throws {
        let queue = status.queue + 1
        status = MusicEngineStatus()
        status.queue = queue
    }
}

private final class FakeMusicLibrary: MusicBrowsing, @unchecked Sendable {
    private let lock = NSLock()
    private var played: [String] = []
    private var password: String?
    private var answers: [String: PlayCheck] = [:]
    let asksPassword: Bool
    var plays: [String] { lock.withLock { played } }

    init(asksPassword: Bool = false) { self.asksPassword = asksPassword }

    func musicLibrary() throws -> MusicLibrary {
        MusicLibrary(tracks: [], albums: [], artists: [], mixes: [], recentlyPlayed: [], recentlyAdded: [], frequentlyPlayed: [])
    }

    func musicPlaylists() throws -> [MusicPlaylistInfo] { [] }
    func playlistTracks(id _: Int64) throws -> [String] { [] }
    /// «gone» has no file.
    func streams(trackIDs: [String]) throws -> [MusicStream] {
        trackIDs.filter { $0 != "gone" }.map { MusicStream(trackId: $0, uri: "file:///" + $0) }
    }

    /// What the source of one track says, whatever the others do.
    func answer(_ id: String, _ check: PlayCheck) { lock.withLock { answers[id] = check } }

    func checkTrack(id: String) -> PlayCheck {
        if let answer = lock.withLock({ answers[id] }) { return answer }
        return lock.withLock { password == "right" || !asksPassword }
            ? .ready : .passwordNeeded(sourceId: 3, sourceName: "Sample NAS", username: nil)
    }

    func recordPlay(trackID: String) throws { lock.withLock { played.append(trackID) } }
    func lyrics(trackID: String, online _: Bool) throws -> MusicLyrics? {
        trackID == "a" ? MusicLyrics(lines: [], plain: "Words") : nil
    }

    func setSourcePassword(sourceID _: Int64, password: String) throws { lock.withLock { self.password = password } }
    func artwork(_: String) throws -> Data { Data() }
}

@MainActor
final class MusicPlayerTests: XCTestCase {
    private var engine: FakeMusicEngine!
    private var library: FakeMusicLibrary!
    private var player: MusicPlayer!

    override func setUp() async throws { make() }

    private func make(asksPassword: Bool = false, limit: Duration = .seconds(60)) {
        let engine = FakeMusicEngine()
        self.engine = engine
        library = FakeMusicLibrary(asksPassword: asksPassword)
        player = MusicPlayer(makeEngine: { engine }, system: nil,
                             patience: .init(ask: .milliseconds(20), limit: limit))
        player.use(library)
    }

    private func tracks(_ ids: String...) -> [MusicTrackInfo] {
        ids.map {
            MusicTrackInfo(id: $0, title: $0.uppercased(), artist: "Sample Artist", album: "Album", albumKey: "1",
                           disc: 1, number: nil, durationMs: 100_000, format: nil, artwork: nil)
        }
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0 ..< 200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), what)
    }

    private func start(_ ids: String..., at index: Int = 0) async throws {
        let opens = engine.opens
        player.play(ids.flatMap { tracks($0) }, index: index, source: "Album")
        try await wait("opened") { engine.opens == opens + 1 }
    }

    func testAnAlbumIsOneQueueOfTheEngine() async throws {
        try await start("a", "b", "gone", "c", at: 1)
        XCTAssertEqual(engine.uris, ["file:///a", "file:///b", "file:///c"])
        XCTAssertEqual(engine.status.currentIndex, 1)
        XCTAssertEqual(engine.albumOrder, true)
        XCTAssertEqual(player.current?.id, "b")
        // The engine goes on by itself; «gone» is passed over.
        engine.report { $0.currentIndex = 2 }
        try await wait("next") { player.current?.id == "c" }
        try await wait("counted") { library.plays == ["b", "c"] }
        // More reports of the same track are not more plays.
        engine.report { $0.positionMs = 5000 }
        try await wait("time") { player.clock.positionMs == 5000 }
        XCTAssertEqual(library.plays, ["b", "c"])
    }

    func testEditsKeepTheEngineInStep() async throws {
        try await start("a", "b", "c", at: 1)
        player.enqueue(tracks("x"), next: true)
        try await wait("queued") { engine.uris == ["file:///b", "file:///x", "file:///c"] }
        engine.report { $0.currentIndex = 1 }
        try await wait("queued track") { player.current?.id == "x" }
        player.toggleShuffle()
        XCTAssertEqual(engine.uris.first, "file:///x")
        XCTAssertEqual(Set(engine.uris), ["file:///x", "file:///a", "file:///b", "file:///c"])
        XCTAssertEqual(engine.albumOrder, false)
        XCTAssertEqual(player.current?.id, "x")
        XCTAssertEqual(engine.opens, 1)
        // A track before the current one is not in the engine: it opens.
        player.toggleShuffle()
        player.play(entry: player.queue.entries[0].id)
        try await wait("opened again") { engine.opens == 2 }
        XCTAssertEqual(player.current?.id, "a")
    }

    func testReportsOfTheTrackLeftDoNotPullBack() async throws {
        try await start("a", "b")
        engine.slowJumps = true
        player.next()
        engine.report { $0.positionMs = 40000 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(player.clock.positionMs, 0)
        engine.report { $0.currentIndex = 1; $0.positionMs = 1000 }
        try await wait("there") { player.clock.positionMs == 1000 }
        XCTAssertEqual(player.current?.id, "b")
    }

    func testPreviousGoesToTheStartFirst() async throws {
        try await start("a", "b", at: 1)
        engine.report { $0.positionMs = 9000 }
        try await wait("time") { player.clock.positionMs == 9000 }
        player.previous()
        XCTAssertEqual(engine.seeks, [0])
        XCTAssertEqual(player.current?.id, "b")
        player.previous()
        XCTAssertEqual(player.current?.id, "a")
    }

    func testTheEndStopsOrStartsOver() async throws {
        try await start("a", "b", at: 1)
        engine.report { $0.ended = true; $0.finishedTracks = 1 }
        try await wait("stopped") { !player.playing }
        XCTAssertEqual(player.current?.id, "b")
        player.resume()
        try await wait("from the start") { engine.opens == 2 }
        XCTAssertEqual(player.current?.id, "a")
        player.cycleRepeat()
        engine.report { $0.currentIndex = 1; $0.ended = true; $0.finishedTracks = 2 }
        try await wait("again") { engine.opens == 3 }
        XCTAssertTrue(player.playing)
    }

    func testNothingPlayableIsAnErrorNotALoop() async throws {
        try await start("a")
        player.cycleRepeat()
        engine.report { $0.ended = true; $0.failedTracks = 1 }
        try await wait("error") { player.errorText != nil }
        XCTAssertFalse(player.playing)
        XCTAssertEqual(engine.opens, 1)
    }

    func testAVideoSilencesTheMusic() async throws {
        try await start("a", "b")
        player.showsNowPlaying = true
        player.videoStarted()
        XCTAssertTrue(engine.status.paused)
        XCTAssertFalse(player.playing)
        XCTAssertFalse(player.showsNowPlaying)
        XCTAssertEqual(player.current?.id, "a")
        // Also while the source was still answering.
        player.play(tracks("c"))
        player.videoStarted()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(engine.opens, 1)
        player.resume()
        try await wait("the music again") { engine.opens == 2 }
        XCTAssertEqual(player.current?.id, "c")
    }

    func testAnotherProfileStopsTheMusic() async throws {
        try await start("a")
        player.use(library)
        XCTAssertFalse(player.isActive)
        XCTAssertNil(player.current)
        XCTAssertFalse(player.playing)
    }

    func testThePasswordOfTheSource() async throws {
        make(asksPassword: true)
        player.play(tracks("a"))
        try await wait("asked") { player.passwordRequest != nil }
        // BUG-734: the second refusal is shown anew too.
        for _ in 0 ..< 2 {
            var checked = false
            let requests = player.$passwordRequest.sink { if $0?.checking == true { checked = true } }
            await player.submitPassword("wrong")
            requests.cancel()
            XCTAssertTrue(checked)
            XCTAssertEqual(player.passwordRequest?.refused, true)
            XCTAssertEqual(player.passwordRequest?.checking, false)
        }
        await player.submitPassword("right")
        XCTAssertNil(player.passwordRequest)
        try await wait("plays") { engine.opens == 1 }
    }

    // BUG-261: what played stops when a track of a source that does not open
    // is chosen: nothing of it passes for that track.
    func testATrackThatDoesNotOpenStopsTheOneBefore() async throws {
        let needsPassword = PlayCheck.passwordNeeded(sourceId: 3, sourceName: "Sample NAS", username: nil)
        for answer in [needsPassword, .unreachable(details: "timed out")] {
            make()
            library.answer("b", answer)
            try await start("a", "c")
            engine.report { $0.positionMs = 40000; $0.buffering = true }
            try await wait("a plays") { library.plays == ["a"] && player.buffering }

            player.play(tracks("b"))
            // BUG-805: opening is a wait too.
            XCTAssertTrue(player.buffering)
            try await wait("told") { player.passwordRequest != nil || player.errorText != nil }
            XCTAssertFalse(player.buffering)
            // The engine reports on.
            engine.report { $0.positionMs += 200 }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(player.playing)
            XCTAssertEqual(player.current?.id, "b")
            XCTAssertEqual(player.clock.positionMs, 0)
            XCTAssertEqual(library.plays, ["a"])

            // Play asks the source again, it does not go on with «a».
            player.passwordRequest = nil
            library.answer("b", .ready)
            player.resume()
            try await wait("b opens") { engine.opens == 2 }
            XCTAssertEqual(engine.uris, ["file:///b"])
        }
    }

    // MARK: BUG-805, a source that went away

    private let away = PlayCheck.unreachable(details: "timed out")

    /// «b» of three tracks plays at 40 s, then its source goes away.
    private func loseTheSource() async throws {
        try await start("a", "b", "c", at: 1)
        engine.report { $0.positionMs = 40000 }
        try await wait("b plays") { library.plays == ["b"] && player.clock.positionMs == 40000 }
        for id in ["a", "b", "c"] { library.answer(id, away) }
        // The cut track is a normal end for the engine, the next one fails.
        engine.report {
            $0.currentIndex = 2
            $0.finishedTracks = 1
            $0.failedTracks = 1
            $0.loaded = false
            $0.positionMs = 0
            $0.ended = true
        }
        try await wait("waits") { player.waiting }
    }

    func testATrackGoesOnFromItsPlaceWhenTheSourceIsBack() async throws {
        try await loseTheSource()
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(player.clock.positionMs, 40000)
        XCTAssertTrue(player.playing)
        XCTAssertTrue(player.buffering)
        XCTAssertNotNil(player.errorText)
        XCTAssertEqual(engine.opens, 1)
        library.answer("b", .ready)
        try await wait("goes on") { engine.opens == 2 }
        XCTAssertEqual(engine.status.currentIndex, 1)
        XCTAssertEqual(engine.status.positionMs, 40000)
        XCTAssertFalse(player.waiting)
        XCTAssertFalse(player.buffering)
        XCTAssertNil(player.errorText)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(library.plays, ["b"])
    }

    func testACutTrackIsNotLeftForTheNextOne() async throws {
        try await start("a", "b")
        engine.report { $0.positionMs = 40000 }
        try await wait("a plays") { player.clock.positionMs == 40000 }
        library.answer("a", away)
        // «b» was read ahead and plays.
        engine.report { $0.currentIndex = 1; $0.finishedTracks = 1; $0.positionMs = 200 }
        try await wait("waits") { player.waiting }
        XCTAssertEqual(player.current?.id, "a")
        XCTAssertEqual(player.clock.positionMs, 40000)
    }

    func testTheTrackAfterAFinishedOneIsWaitedFor() async throws {
        try await start("a", "b", "c")
        engine.report { $0.positionMs = 99000 }
        try await wait("near the end") { player.clock.positionMs == 99000 }
        library.answer("b", away)
        engine.report { $0.currentIndex = 2; $0.finishedTracks = 1; $0.failedTracks = 1; $0.loaded = false }
        try await wait("waits") { player.waiting }
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(player.clock.positionMs, 0)
    }

    func testPauseEndsTheWaitAndPlayKeepsThePlace() async throws {
        try await loseTheSource()
        player.pause()
        XCTAssertFalse(player.waiting)
        XCTAssertFalse(player.playing)
        library.answer("b", .ready)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(engine.opens, 1)
        // Play with the source still away waits again.
        library.answer("b", away)
        player.resume()
        try await wait("waits again") { player.waiting }
        library.answer("b", .ready)
        try await wait("goes on") { engine.opens == 2 }
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(engine.status.positionMs, 40000)
    }

    func testAnotherTrackOrLibraryEndsTheWait() async throws {
        try await loseTheSource()
        library.answer("c", .ready)
        player.next()
        XCTAssertFalse(player.waiting)
        try await wait("c opens") { engine.opens == 2 }
        XCTAssertEqual(player.current?.id, "c")
        XCTAssertEqual(engine.status.positionMs, 0)

        make()
        try await loseTheSource()
        player.use(library)
        library.answer("b", .ready)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(player.waiting)
        XCTAssertFalse(player.isActive)
        XCTAssertEqual(engine.opens, 1)
    }

    func testTheWaitHasALimit() async throws {
        make(limit: .milliseconds(500))
        try await loseTheSource()
        try await wait("stands") { !player.waiting }
        XCTAssertFalse(player.playing)
        XCTAssertFalse(player.buffering)
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(player.clock.positionMs, 40000)
        XCTAssertNotNil(player.errorText)
    }

    func testOneBrokenFileIsPassedOver() async throws {
        try await start("a", "b", "c")
        engine.report { $0.currentIndex = 1; $0.loaded = false }
        try await wait("b is opened") { player.current?.id == "b" && player.buffering }
        engine.report { $0.currentIndex = 2; $0.failedTracks = 1; $0.loaded = true }
        try await wait("c plays") { player.current?.id == "c" && library.plays.last == "c" }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(player.waiting)
        XCTAssertEqual(engine.opens, 1)
    }

    /// The network was back before the source was asked.
    func testSeveralSkippedTracksAreGoneBackToOnce() async throws {
        try await start("a", "b", "c")
        for _ in 0 ..< 2 {
            engine.report {
                $0.currentIndex = 2
                $0.failedTracks = 3
                $0.loaded = false
                $0.ended = true
            }
            try await wait("back to the first") { engine.opens == 2 }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(engine.opens, 2)
        XCTAssertFalse(player.playing)
        XCTAssertNotNil(player.errorText)
    }

    /// The cut and the failure after it may come in one report.
    func testACutTrackAndAFailedOneAreGoneBackTo() async throws {
        try await start("a", "b", "c", at: 1)
        engine.report { $0.positionMs = 40000 }
        try await wait("b plays") { player.clock.positionMs == 40000 }
        engine.report {
            $0.currentIndex = 2
            $0.finishedTracks = 1
            $0.failedTracks = 1
            $0.loaded = false
            $0.ended = true
        }
        try await wait("back to b") { engine.opens == 2 }
        XCTAssertEqual(player.current?.id, "b")
        XCTAssertEqual(engine.status.positionMs, 40000)
    }

    func testMissingFilesInARowArePassedOver() async throws {
        try await start("a", "b", "c", "d")
        engine.report { $0.positionMs = 99000 }
        try await wait("near the end") { player.clock.positionMs == 99000 }
        for id in ["b", "c"] { library.answer(id, .notFound(details: "gone")) }
        engine.report { $0.currentIndex = 3; $0.finishedTracks = 1; $0.failedTracks = 2; $0.positionMs = 200 }
        try await wait("d plays") { player.current?.id == "d" }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(player.current?.id, "d")
        XCTAssertTrue(player.playing)
        XCTAssertNil(player.errorText)
        XCTAssertEqual(engine.opens, 1)
    }

    func testPlayAfterAFailureDoesNotStartTheAlbumOver() async throws {
        try await start("a", "b", at: 1)
        engine.report { $0.positionMs = 40000 }
        try await wait("b plays") { player.clock.positionMs == 40000 }
        // Cut, though its source answers: once more from there by itself,
        // then it stays until Play.
        for opens in 2 ... 3 {
            engine.report { $0.ended = true; $0.finishedTracks = 1 }
            if opens == 3 {
                try await wait("stopped") { !player.playing }
                player.resume()
            }
            try await wait("goes on") { engine.opens == opens }
            XCTAssertEqual(player.current?.id, "b")
            XCTAssertEqual(engine.status.positionMs, 40000)
        }
    }

    /// BUG-805: the source was back before it was asked.
    func testACutTrackGoesOnWhenItsSourceAnswersAtOnce() async throws {
        try await start("a", "b")
        engine.report { $0.positionMs = 40000 }
        try await wait("a plays") { player.clock.positionMs == 40000 }
        engine.report { $0.currentIndex = 1; $0.finishedTracks = 1; $0.positionMs = 200 }
        try await wait("back to a") { engine.opens == 2 }
        XCTAssertEqual(player.current?.id, "a")
        XCTAssertEqual(engine.status.positionMs, 40000)
    }

    /// BUG-805: Next during the wait waits for that track.
    func testNextDuringTheWaitKeepsWaiting() async throws {
        try await loseTheSource()
        player.next()
        try await wait("waits for c") { player.waiting && player.current?.id == "c" }
        XCTAssertTrue(player.playing)
        library.answer("c", .ready)
        try await wait("c opens") { engine.opens == 2 }
        XCTAssertEqual(player.current?.id, "c")
    }

    /// BUG-734: English words of the core are not for the screen.
    func testTheWordsOfTheCoreStayOffTheScreen() async throws {
        library.answer("a", .failed(details: "raw words"))
        player.play(tracks("a"))
        try await wait("told") { player.errorText != nil }
        XCTAssertEqual(player.errorText, "This track can't be played")
    }

    // BUG-261: another profile whose music cannot be read sees none.
    func testAnotherProfileLeavesNoMusicBehind() async {
        let music = MusicModel()
        await music.load(FixtureMusic.shared)
        XCTAssertFalse(music.isEmpty)
        music.clear()
        XCTAssertTrue(music.isEmpty)
        XCTAssertTrue(music.albums.isEmpty)
        XCTAssertTrue(music.playlists.isEmpty)
        XCTAssertNil(music.album("album-1"))
        XCTAssertEqual(music.phase, .loading)
    }

    func testLyricsFollowTheTrack() async throws {
        try await start("a", "b")
        try await wait("words") { player.lyrics == .ready(MusicLyrics(lines: [], plain: "Words")) }
        player.next()
        try await wait("none") { player.lyrics == .none }
    }

    /// Any file name comes back from the URL a picture is cached by.
    func testCoverReferencesSurviveTheURL() throws {
        let reference = "pa-art://7/Музыка/Ann #1 100%/cover?.jpg"
        let url = try XCTUnwrap(MusicArtwork.url(reference))
        XCTAssertEqual(MusicArtwork.reference(url.absoluteString), reference)
        XCTAssertEqual(MusicArtwork.url("https://img.example/a.jpg")?.host(), "img.example")
        XCTAssertNil(MusicArtwork.url("file:///etc/hosts"))
        XCTAssertNil(MusicArtwork.reference("https://img.example/a.jpg"))
    }
}
