// SPDX-License-Identifier: MPL-2.0
// TV-013: the music player of the app. It lives above the screens, so music
// goes on while the user browses; Play/Pause works on every screen
// (RootView), a video pauses it. The queue is mirrored into the engine's
// playlist: what plays next is always known to it, so tracks join without
// gaps, also after the queue was edited.
// BUG-805: a track whose source went away waits for it and goes on from its
// place; the engine alone would run through the rest of the queue.
import Foundation
import OSLog
import PACore

/// Where the current track is; apart from ``MusicPlayer``, so only the
/// screens that show the time are drawn again with it.
@MainActor
final class MusicClock: ObservableObject {
    @Published fileprivate(set) var positionMs: Int64 = 0
    @Published fileprivate(set) var durationMs: Int64 = 0

    var progress: Double { durationMs > 0 ? min(1, Double(positionMs) / Double(durationMs)) : 0 }
}

@MainActor
final class MusicPlayer: ObservableObject {
    enum LyricsState: Equatable {
        case loading
        case none
        case ready(MusicLyrics)
    }

    struct PasswordRequest: Equatable, Identifiable {
        var id: Int64 { sourceID }
        var sourceID: Int64
        var sourceName: String
        var username: String?
        var refused = false
        /// A typed password is being tried.
        var checking = false
    }

    /// BUG-805: how a source that went away is waited for.
    struct Patience {
        var ask: Duration = .seconds(5)
        var limit: Duration = .seconds(600)
    }

    /// Where a track of the queue is.
    private struct Place {
        /// Less than this before the end counts as played to the end:
        /// lengths of files are not exact.
        static let tailMs: Int64 = 10000

        /// Id of the queue entry.
        var entry: Int
        var ms: Int64 = 0
        var durationMs: Int64 = 0
        /// The engine played it, it was not only asked to.
        var played = false

        /// A track left here did not get to its end.
        var isCut: Bool { played && durationMs > 0 && durationMs - ms > Self.tailMs }

        func isNear(_ other: Place) -> Bool { entry == other.entry && abs(ms - other.ms) < Self.tailMs }
    }

    /// Previous goes back to the start of the track after this time.
    static let restartAfterMs: Int64 = 3000
    static let seekStepMs: Int64 = 10000
    /// The setting «Look up lyrics online», as in the other apps.
    static let lyricsOnlineKey = "music_lyrics_online"

    let clock = MusicClock()
    @Published private(set) var queue = MusicQueue()
    @Published private(set) var playing = false
    /// Data of the source is awaited, also while a track opens.
    @Published private(set) var buffering = false
    @Published private(set) var lyrics: LyricsState = .none
    @Published private(set) var errorText: String?
    @Published var passwordRequest: PasswordRequest?
    /// The full-screen player is open.
    @Published var showsNowPlaying = false
    /// Grows when the user should see what plays (another track, Play/Pause
    /// on another screen).
    @Published private(set) var announcements = 0

    private var library: MusicBrowsing?
    /// Tracks of the queue by id.
    private var tracks: [String: MusicTrackInfo] = [:]
    private var uris: [String: String] = [:]
    /// Queue entries in the engine's playlist, by its index.
    private var mirror: [Int] = []
    private var engine: MusicEngine?
    private let makeEngine: () throws -> MusicEngine
    private let system: MusicSystemControls?
    private let defaults: UserDefaults
    /// The engine queue this player opened last: reports of others are old.
    private var engineQueue = 0
    /// The last opening; one that ends after a newer one is dropped.
    private var openings = 0
    /// The last password that was sent.
    private var passwordTry = 0
    private var opening = false
    private var ended = false
    /// Index the engine is told to leave by a jump.
    private var leaving: Int?
    private var reported: Int?
    private var lyricsTrack: String?
    private let patience: Patience
    /// The last place that played, or the one that was asked for.
    private var place: Place?
    /// Failures of the engine's queue that were looked into.
    private var failures = 0
    /// The track that stopped too early, while its source is asked why.
    private var asking: Place?
    /// The source is away: it is asked until it answers.
    private(set) var waiting = false
    /// Asks the source, for ``asking`` or ``waiting``.
    private var sourceTask: Task<Void, Never>?
    /// The source went away at ``place``: opening it waits for the source.
    private var lostSource = false
    /// Where the queue ended by a failure: Play goes on from there.
    private var stopped: Place?
    /// The place that was opened again last, so a broken file is not for ever.
    private var wentBack: Place?
    /// The same for Play after a failure: the next Play is the album's.
    private var resumed: Place?
    /// The queue was edited while the source was asked.
    private var unsynced = false
    /// Called after a play was counted.
    var onPlayRecorded: (() -> Void)?

    init(
        makeEngine: @escaping () throws -> MusicEngine = MusicEngines.make,
        system: MusicSystemControls? = MusicSystemControls(),
        defaults: UserDefaults = .standard,
        patience: Patience = Patience()
    ) {
        self.makeEngine = makeEngine
        self.system = system
        self.defaults = defaults
        self.patience = patience
        system?.player = self
    }

    var current: MusicTrackInfo? { queue.current.flatMap { tracks[$0.trackID] } }
    var isActive: Bool { !queue.isEmpty }
    func track(_ entry: MusicQueue.Entry) -> MusicTrackInfo? { tracks[entry.trackID] }

    // MARK: Library

    /// Another library or profile: what played may not be visible there.
    func use(_ library: MusicBrowsing?) {
        stop()
        self.library = library
    }

    // MARK: Starting

    func play(_ list: [MusicTrackInfo], index: Int = 0, shuffle: Bool = false, source: String? = nil) {
        guard !list.isEmpty else { return }
        register(list)
        let start = shuffle ? Int.random(in: list.indices) : index
        queue.replace(list.map(\.id), index: start, shuffle: shuffle, source: source)
        open()
    }

    private func register(_ list: [MusicTrackInfo]) {
        for track in list { tracks[track.id] = track }
    }

    /// Opens the whole queue in the engine at the current position.
    /// `waits`: for a source that went away.
    private func open(startMs: Int64 = 0, play: Bool = true, waits: Bool = false) {
        guard let library, let current = queue.current else { return }
        stopAsking()
        lostSource = waits
        stopped = nil
        unsynced = false
        place = Place(entry: current.id, ms: startMs)
        openings += 1
        let opening = openings
        self.opening = true
        leaving = nil
        errorText = nil
        ended = false
        playing = play
        clock.positionMs = startMs
        // What played stops here: its reports would pass for this track's
        // when the source does not answer or asks a password (BUG-261).
        mirror = []
        try? engine?.stop()
        set(\.buffering, play)
        let entries = queue.entries
        currentChanged()
        // Going on inside a track is not another play of it.
        if startMs > 0 { reported = current.id }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try (library.streams(trackIDs: entries.map(\.trackID)), library.checkTrack(id: current.trackID))
                }
            }.value
            guard opening == openings else { return }
            self.opening = false
            switch result {
            case let .failure(error):
                fail(details: PlayerModel.describe(error))
            case let .success((streams, check)):
                for stream in streams { uris[stream.trackId] = stream.uri }
                opened(check, startMs: startMs)
            }
        }
    }

    /// Opens the current track where it stood.
    private func reopen() {
        let startMs = place.flatMap { $0.entry == queue.current?.id ? $0.ms : nil } ?? 0
        open(startMs: startMs, waits: lostSource)
    }

    private func opened(_ check: PlayCheck, startMs: Int64) {
        switch check {
        case .ready:
            break
        case let .passwordNeeded(sourceId, sourceName, username):
            playing = false
            set(\.buffering, false)
            passwordRequest = PasswordRequest(sourceID: sourceId, sourceName: sourceName, username: username)
            system?.update()
            return
        case .unreachable:
            if lostSource, playing, let place { return wait(at: place) }
            return fail(Self.noAnswer)
        case .notFound:
            return fail(String(localized: "The file of this track is gone."))
        case let .failed(details):
            return fail(details: details)
        }
        // The queue may have been edited meanwhile: what it is now.
        guard let current = queue.current else { return }
        let entries = queue.entries.filter { uris[$0.trackID] != nil }
        guard let index = entries.firstIndex(of: current) else {
            return fail(String(localized: "The file of this track is gone."))
        }
        do {
            let engine = try readyEngine()
            mirror = entries.map(\.id)
            try? engine.setAlbumOrder(inAlbumOrder)
            try? engine.setRepeatOne(queue.repeatMode == .one)
            system?.activate()
            try engine.open(entries.compactMap { uris[$0.trackID] }, index: index, startMs: startMs, play: playing)
            engineQueue = engine.status.queue
            failures = 0
            lostSource = false
            apply(engine.status)
        } catch {
            fail(details: String(describing: error))
        }
    }

    private func readyEngine() throws -> MusicEngine {
        if let engine { return engine }
        let made = try makeEngine()
        made.onStatus = { [weak self] _ in
            // The state when it is read, not a report that waited: its
            // indices may be those of the queue before an edit.
            Task { @MainActor in
                if let self, let status = self.engine?.status { self.apply(status) }
            }
        }
        engine = made
        return made
    }

    private var inAlbumOrder: Bool {
        let keys = Set(queue.entries.map { tracks[$0.trackID]?.albumKey })
        return !queue.shuffled && keys.count == 1
    }

    private static var noAnswer: String {
        String(localized: "The source does not answer. Check that it is on and on this network.")
    }

    private func fail(_ text: String) {
        playing = false
        set(\.buffering, false)
        errorText = text
        announcements += 1
        system?.update()
    }

    /// The words of the core and the engine are English: they go to the log
    /// only (BUG-734).
    private func fail(details: String) {
        Self.logger.error("track not played: \(details, privacy: .private)")
        fail(String(localized: "This track can't be played"))
    }

    private static let logger = Logger(subsystem: "app.kinolune.tv", category: "music")

    /// Stores the password of the source and plays on.
    func submitPassword(_ password: String) async {
        guard var request = passwordRequest, !request.checking, let library, !password.isEmpty,
              let id = queue.current?.trackID else { return }
        request.checking = true
        passwordRequest = request
        passwordTry += 1
        let number = passwordTry
        let sourceID = request.sourceID
        let check = await Task.detached { () -> PlayCheck in
            do {
                try library.setSourcePassword(sourceID: sourceID, password: password)
                return library.checkTrack(id: id)
            } catch {
                return .failed(details: String(describing: error))
            }
        }.value
        guard number == passwordTry, passwordRequest == request else { return }
        if case .passwordNeeded = check {
            request.refused = true
            request.checking = false
            passwordRequest = request
            return
        }
        passwordRequest = nil
        reopen()
    }

    // MARK: Engine reports

    private func apply(_ status: MusicEngineStatus) {
        guard status.queue == engineQueue, !opening else { return }
        if let leaving {
            // The engine has not got to the track the user chose yet; one
            // that failed at once may have brought it back here.
            if status.currentIndex == leaving, status.failedTracks == failures { return }
            self.leaving = nil
        }
        // BUG-805: the tracks the engine runs through meanwhile are not shown.
        if asking != nil, !status.loaded || status.ended { return set(\.buffering, playing) }
        let entry = status.currentIndex.flatMap { mirror.indices.contains($0) ? mirror[$0] : nil }
        let at = entry.flatMap { id in queue.entries.firstIndex { $0.id == id } }
        let moved = at != nil && at != queue.position
        if asking == nil, !ended, let track = stoppedEarly(status, moved: moved) {
            ask(about: track.place, id: track.id, cut: track.cut)
            if !status.loaded || status.ended { return set(\.buffering, playing) }
        }
        if let at, let entry, moved {
            queue.moveTo(at)
            place = Place(entry: entry)
            currentChanged()
            announcements += 1
        }
        set(\.buffering, status.buffering || (!status.loaded && !status.ended && !status.paused))
        clock.positionMs = status.positionMs
        if status.durationMs > 0 { clock.durationMs = status.durationMs }
        if status.ended, !ended {
            ended = true
            finished(status)
        } else if !status.ended {
            ended = false
            set(\.playing, !status.paused)
        }
        if status.loaded, !status.ended {
            recordPlay()
            if status.positionMs > 0, let current = queue.current {
                place = Place(entry: current.id, ms: status.positionMs, durationMs: clock.durationMs, played: true)
            }
        }
        system?.update()
    }

    // MARK: A source that went away (BUG-805)

    /// The track that failed, or was left long before its end. An engine
    /// that loses the source in the middle reports a normal end of the file.
    private func stoppedEarly(
        _ status: MusicEngineStatus, moved: Bool
    ) -> (place: Place, id: String, cut: Bool)? {
        guard var place else { return nil }
        let failed = status.failedTracks > failures
        let cut = (moved || status.ended) && place.isCut
        guard failed || cut else { return nil }
        // It played to its end: the one after it failed.
        if failed, moved, place.played, !place.isCut,
           let index = mirror.firstIndex(of: place.entry), mirror.indices.contains(index + 1)
        {
            place = Place(entry: mirror[index + 1])
        }
        guard let track = queue.entries.first(where: { $0.id == place.entry }) else { return nil }
        return (place, track.trackID, cut)
    }

    /// Is it the file or the network? The engine goes on meanwhile.
    private func ask(about lost: Place, id: String, cut: Bool) {
        guard let library else { return }
        asking = lost
        sourceTask = Task { [weak self] in
            let check = await Task.detached(priority: .userInitiated) { library.checkTrack(id: id) }.value
            guard !Task.isCancelled else { return }
            self?.answered(check, about: lost, cut: cut)
        }
    }

    private func answered(_ check: PlayCheck, about lost: Place, cut: Bool) {
        guard let engine else { return stopAsking() }
        let skipped = engine.status.failedTracks - failures + (cut ? 1 : 0)
        stopAsking()
        // Taken out of the queue meanwhile: there is no place to go back to.
        let queued = queue.entries.contains { $0.id == lost.entry }
        if queued, case .unreachable = check {
            if playing { return wait(at: lost) }
            stand(at: lost)
            return fail(Self.noAnswer)
        }
        // A file that is gone stays gone, and one that broke here twice is
        // broken.
        let there = switch check {
        case .ready, .passwordNeeded: queued
        default: false
        }
        let worthIt = there && !(wentBack?.isNear(lost) ?? false)
        // Cut in the middle, or several tracks in a row: the network was away
        // and is back.
        if cut || skipped > 1, worthIt {
            wentBack = lost
            stand(at: lost)
            return open(startMs: lost.ms, play: playing, waits: true)
        }
        // Only this file is broken: the engine is right to go on.
        if place?.entry == lost.entry { place?.played = false }
        if engine.status.ended, there, !(resumed?.isNear(lost) ?? false) { stopped = lost }
        apply(engine.status)
        syncEdits()
    }

    /// Asks the source until it answers, then goes on from `lost`.
    private func wait(at lost: Place) {
        guard let library, let id = queue.entries.first(where: { $0.id == lost.entry })?.trackID else {
            return fail(Self.noAnswer)
        }
        stand(at: lost)
        waiting = true
        playing = true
        set(\.buffering, true)
        errorText = Self.noAnswer
        announcements += 1
        system?.update()
        sourceTask = Task { [weak self, patience] in
            let clock = ContinuousClock()
            let limit = clock.now + patience.limit
            while clock.now < limit {
                guard (try? await Task.sleep(for: patience.ask)) != nil else { return }
                let check = await Task.detached(priority: .utility) { library.checkTrack(id: id) }.value
                guard !Task.isCancelled, let self else { return }
                if case .unreachable = check { continue }
                return self.reopen()
            }
            self?.pause()
        }
    }

    /// Stops the engine and puts the queue back to `lost`.
    private func stand(at lost: Place) {
        stopAsking()
        mirror = []
        leaving = nil
        ended = false
        stopped = nil
        unsynced = false
        lostSource = true
        try? engine?.stop()
        if let at = queue.entries.firstIndex(where: { $0.id == lost.entry }), at != queue.position {
            queue.moveTo(at)
            currentChanged()
        }
        place = lost
        clock.positionMs = lost.ms
    }

    private func stopAsking() {
        sourceTask?.cancel()
        sourceTask = nil
        waiting = false
        if asking != nil { failures = engine?.status.failedTracks ?? 0 }
        asking = nil
    }

    private func syncEdits() {
        guard unsynced else { return }
        unsynced = false
        syncUpcoming()
    }

    private func set(_ path: ReferenceWritableKeyPath<MusicPlayer, Bool>, _ value: Bool) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func finished(_ status: MusicEngineStatus) {
        // Nothing of the queue could be played: do not start over for ever.
        if status.finishedTracks == 0, status.failedTracks > 0 {
            return fail(String(localized: "This track can't be played"))
        }
        if queue.repeatMode == .all {
            go(to: 0)
        } else {
            playing = false
        }
    }

    private func currentChanged() {
        clock.durationMs = current?.durationMs ?? 0
        reported = nil
        loadLyrics()
        system?.trackChanged()
    }

    private func recordPlay() {
        guard let entry = queue.current, reported != entry.id, let library else { return }
        reported = entry.id
        Task {
            await Task.detached(priority: .utility) { try? library.recordPlay(trackID: entry.trackID) }.value
            onPlayRecorded?()
        }
    }

    // MARK: Transport

    func togglePlayPause() {
        playing ? pause() : resume()
        announcements += 1
    }

    func pause() {
        guard isActive else { return }
        if let lost = asking, let status = engine?.status, !status.loaded || status.ended {
            stand(at: lost)
        } else {
            stopAsking()
            syncEdits()
        }
        playing = false
        set(\.buffering, false)
        try? engine?.pause()
        system?.update()
    }

    func resume() {
        guard isActive else { return }
        if ended {
            // Over: from the start. After a failure: where it happened.
            guard let stopped else { return go(to: 0) }
            wentBack = stopped
            resumed = stopped
            stand(at: stopped)
            return reopen()
        }
        // Waiting, failed or never opened.
        if errorText != nil || engine == nil || mirror.isEmpty { return reopen() }
        playing = true
        system?.activate()
        try? engine?.resume()
        system?.update()
    }

    func next() {
        if let at = queue.nextPosition { go(to: at) }
    }

    func previous() {
        if clock.positionMs > Self.restartAfterMs || queue.previousPosition == nil {
            return waiting ? open(waits: true) : seek(toMs: 0)
        }
        if let at = queue.previousPosition { go(to: at) }
    }

    /// Plays an entry of the queue.
    func play(entry id: Int) {
        if let at = queue.entries.firstIndex(where: { $0.id == id }) { go(to: at) }
    }

    private func go(to position: Int) {
        queue.moveTo(position)
        guard let entry = queue.current else { return }
        guard !opening, !ended, !unsynced, errorText == nil, let engine, !engine.status.ended,
              let index = mirror.firstIndex(of: entry.id)
        else { return open(waits: lostSource) }
        stopAsking()
        failures = engine.status.failedTracks
        place = Place(entry: entry.id)
        playing = true
        clock.positionMs = 0
        currentChanged()
        system?.activate()
        let from = engine.status.currentIndex
        leaving = from == index ? nil : from
        do {
            try engine.jump(to: index)
            try engine.resume()
        } catch {
            open(waits: lostSource)
        }
    }

    func seek(toMs positionMs: Int64) {
        if ended { return open(startMs: positionMs) }
        let at = min(max(0, positionMs), max(0, clock.durationMs - 500))
        clock.positionMs = at
        if place?.entry == queue.current?.id { place?.ms = at }
        try? engine?.seek(toMs: at)
        system?.update()
    }

    func skip(_ stepMs: Int64) { seek(toMs: clock.positionMs + stepMs) }

    func cycleRepeat() {
        queue.repeatMode = queue.repeatMode.next
        try? engine?.setRepeatOne(queue.repeatMode == .one)
    }

    /// A video starts: the sound and the remote are its own. The music
    /// waits where it is.
    func videoStarted() {
        showsNowPlaying = false
        // Also when it is only opening: it must not start over the video.
        if opening { openings += 1; opening = false; mirror = [] }
        pause()
        system?.deactivate()
    }

    func stop() {
        stopAsking()
        place = nil
        stopped = nil
        wentBack = nil
        resumed = nil
        lostSource = false
        unsynced = false
        openings += 1
        opening = false
        queue.clear()
        tracks = [:]
        uris = [:]
        mirror = []
        try? engine?.stop()
        engineQueue = engine?.status.queue ?? 0
        ended = false
        playing = false
        buffering = false
        errorText = nil
        passwordRequest = nil
        showsNowPlaying = false
        lyricsTrack = nil
        lyrics = .none
        system?.deactivate()
    }

    // MARK: Queue

    func toggleShuffle() {
        queue.setShuffled(!queue.shuffled)
        try? engine?.setAlbumOrder(inAlbumOrder)
        syncUpcoming()
    }

    /// Play Next (`next`) or Add to Queue.
    func enqueue(_ list: [MusicTrackInfo], next: Bool) {
        guard !list.isEmpty else { return }
        guard isActive else { return play(list) }
        register(list)
        queue.add(list.map(\.id), next: next)
        syncUpcoming()
    }

    func removeUpNext(id: Int) {
        queue.removeUpNext(id: id)
        syncUpcoming()
    }

    /// Gives the engine the tracks after the current one again.
    private func syncUpcoming() {
        guard let library, !opening, !mirror.isEmpty else { return }
        // The engine may be on a track that is not shown: after the answer.
        guard asking == nil else { return unsynced = true }
        let missing = queue.upNext.map(\.trackID).filter { uris[$0] == nil }
        guard !missing.isEmpty else { return mirrorUpcoming() }
        let opening = openings
        Task {
            let streams = await Task.detached { (try? library.streams(trackIDs: missing)) ?? [] }.value
            guard opening == openings else { return }
            for stream in streams { uris[stream.trackId] = stream.uri }
            mirrorUpcoming()
        }
    }

    private func mirrorUpcoming() {
        guard let engine, let current = queue.current, !ended else {
            // Over: the next Play opens the queue as it is then.
            mirror = []
            return
        }
        let upcoming = queue.upNext.filter { uris[$0.trackID] != nil }
        do {
            try engine.replaceUpcoming(upcoming.compactMap { uris[$0.trackID] })
            mirror = [current.id] + upcoming.map(\.id)
        } catch {
            mirror = []
        }
    }

    // MARK: Lyrics

    private var lyricsOnline: Bool { defaults.object(forKey: Self.lyricsOnlineKey) as? Bool ?? true }

    private func loadLyrics() {
        guard let library, let id = queue.current?.trackID, id != lyricsTrack else { return }
        lyricsTrack = id
        lyrics = .loading
        let online = lyricsOnline
        Task {
            let found = await Task.detached(priority: .utility) { try? library.lyrics(trackID: id, online: online) }.value
            guard lyricsTrack == id else { return }
            lyrics = (found ?? nil).map(LyricsState.ready) ?? .none
        }
    }
}

extension MusicLyrics {
    /// The line sung at `positionMs`: the last that has started.
    func line(at positionMs: Int64) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if Int64(lines[middle].timeMs) <= positionMs { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }
}
