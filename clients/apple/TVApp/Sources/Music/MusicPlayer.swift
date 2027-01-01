// SPDX-License-Identifier: MPL-2.0
// TV-013: the music player of the app. It lives above the screens, so music
// goes on while the user browses; Play/Pause works on every screen
// (RootView), a video pauses it. The queue is mirrored into the engine's
// playlist: what plays next is always known to it, so tracks join without
// gaps, also after the queue was edited.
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

    /// Previous goes back to the start of the track after this time.
    static let restartAfterMs: Int64 = 3000
    static let seekStepMs: Int64 = 10000
    /// The setting «Look up lyrics online», as in the other apps.
    static let lyricsOnlineKey = "music_lyrics_online"

    let clock = MusicClock()
    @Published private(set) var queue = MusicQueue()
    @Published private(set) var playing = false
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
    /// Called after a play was counted.
    var onPlayRecorded: (() -> Void)?

    init(
        makeEngine: @escaping () throws -> MusicEngine = MusicEngines.make,
        system: MusicSystemControls? = MusicSystemControls(),
        defaults: UserDefaults = .standard
    ) {
        self.makeEngine = makeEngine
        self.system = system
        self.defaults = defaults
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
    private func open(startMs: Int64 = 0, play: Bool = true) {
        guard let library, let current = queue.current else { return }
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
        set(\.buffering, false)
        let entries = queue.entries
        currentChanged()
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

    private func opened(_ check: PlayCheck, startMs: Int64) {
        switch check {
        case .ready:
            break
        case let .passwordNeeded(sourceId, sourceName, username):
            playing = false
            passwordRequest = PasswordRequest(sourceID: sourceId, sourceName: sourceName, username: username)
            system?.update()
            return
        case .unreachable:
            return fail(String(localized: "The source does not answer. Check that it is on and on this network."))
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

    private func fail(_ text: String) {
        playing = false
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
        open()
    }

    // MARK: Engine reports

    private func apply(_ status: MusicEngineStatus) {
        guard status.queue == engineQueue, !opening else { return }
        if let leaving {
            // The engine has not got to the track the user chose yet.
            if status.currentIndex == leaving { return }
            self.leaving = nil
        }
        if let index = status.currentIndex, mirror.indices.contains(index),
           let at = queue.entries.firstIndex(where: { $0.id == mirror[index] }), at != queue.position
        {
            queue.moveTo(at)
            currentChanged()
            announcements += 1
        }
        set(\.buffering, status.buffering)
        clock.positionMs = status.positionMs
        if status.durationMs > 0 { clock.durationMs = status.durationMs }
        if status.ended, !ended {
            ended = true
            finished(status)
        } else if !status.ended {
            ended = false
            set(\.playing, !status.paused)
        }
        if status.loaded, !status.ended { recordPlay() }
        system?.update()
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
        playing = false
        try? engine?.pause()
        system?.update()
    }

    func resume() {
        guard isActive else { return }
        // Over, failed or never opened: from the start of a track.
        if ended { return go(to: 0) }
        if errorText != nil || engine == nil || mirror.isEmpty { return open() }
        playing = true
        system?.activate()
        try? engine?.resume()
        system?.update()
    }

    func next() {
        if let at = queue.nextPosition { go(to: at) }
    }

    func previous() {
        if clock.positionMs > Self.restartAfterMs || queue.previousPosition == nil { return seek(toMs: 0) }
        if let at = queue.previousPosition { go(to: at) }
    }

    /// Plays an entry of the queue.
    func play(entry id: Int) {
        if let at = queue.entries.firstIndex(where: { $0.id == id }) { go(to: at) }
    }

    private func go(to position: Int) {
        queue.moveTo(position)
        guard let entry = queue.current else { return }
        guard !opening, !ended, errorText == nil, let engine, let index = mirror.firstIndex(of: entry.id) else {
            return open()
        }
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
            open()
        }
    }

    func seek(toMs positionMs: Int64) {
        if ended { return open(startMs: positionMs) }
        let at = min(max(0, positionMs), max(0, clock.durationMs - 500))
        clock.positionMs = at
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
