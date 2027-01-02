// SPDX-License-Identifier: MPL-2.0
// TV-009: the state and the remote logic of the tvOS player, apart from
// the views so unit tests drive it with a fake engine.
//
// Remote (Siri Remote and remotes without a touchpad send the same
// commands: arrows or clicks on the touchpad edges, Select, Play/Pause,
// Menu/Back):
// - Select or Play/Pause: pause or play, the OSD shows; Select skips the
//   intro while «Skip Intro» shows and starts the next episode while the
//   Next Up card shows.
// - Left/Right while playing: back 10 s / forward 10 s (Skip Mode, 01 §2.2).
//   Paused with the OSD up: moves the scrub head (steps grow while the key
//   repeats), Select jumps there, Menu goes back.
// - Down: the panel Info · Subtitles · Audio · Video (01 §2.2: «свайп
//   вниз»); Up: shows the OSD.
// - Menu/Back: closes what is open (panel, scrub, Next Up, OSD), then
//   leaves the player.
// Progress goes to the library every second while playing (SYNC-014), on
// pause, at the end, on exit and when the app leaves the foreground (the
// same write as the other apps, LIB-001/SYNC); the family hears it at once
// (SYNC-023, LivePlayback).
// SUB-053: a film of the own server away from home opens as it is; when the
// way is too narrow, the server makes a lower quality (``AwayQuality``) and
// libmpv goes on with that from the same place.
import AlphaPlayerKit
import CoreGraphics
import Foundation
import OSLog
import PACore
import SwiftUI

/// The first of two answers; the other one is dropped.
@MainActor
private final class FirstAnswer {
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }

    func give(_ why: String?) {
        continuation?.resume(returning: why)
        continuation = nil
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    enum Phase: Equatable {
        case preparing
        /// The source wants a password this device does not have.
        case needsPassword(PasswordRequest)
        case failed(String)
        case playing
    }

    struct PasswordRequest: Equatable {
        var sourceID: Int64
        var sourceName: String
        var username: String?
        /// The last password was refused.
        var refused = false
        /// A typed password is being tried.
        var checking = false
    }

    enum Panel: String, CaseIterable, Identifiable {
        case info, subtitles, audio, video
        var id: String { rawValue }
    }

    enum Direction { case left, right, up, down }

    /// The buttons over the line of time (DSN-082), from left to right. The
    /// remote walks along them here, not with the system's focus: the keys
    /// of a phone do the same.
    enum BarItem: String {
        case start, back, play, forward, next
        case subtitles, audio, info, video

        static let side: [BarItem] = [.subtitles, .audio, .info, .video]
    }

    /// When the quality away from home is looked at (tests make it quick).
    struct QualityPace {
        /// A file that did not open for this long is too much for a relay.
        var slowOpen: Duration = .seconds(10)
        var tick: Duration = .seconds(1)
        /// A lower quality that breaks again within these seconds is given up.
        var mend: TimeInterval = 60
        /// How often a source that stopped is asked, and how many times.
        var ask: Duration = .seconds(5)
        var asks = 360
        /// Seconds that only go forward.
        var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    }

    /// The chosen tracks, by their place among the tracks inside the file:
    /// the server and another engine know them by that.
    private struct ChosenTracks {
        var audioID: String?
        var subtitleID: String?
        var audio: Int?
        var subtitle: Int?
        /// The title of a subtitle file beside the film.
        var sidecar: String?

        /// The server makes the same film for both.
        func sameStreams(as other: ChosenTracks) -> Bool { audio == other.audio && subtitle == other.subtitle }
    }

    /// Skip Mode step.
    static let skipStepMs: UInt64 = 10000
    /// Up Next shows this long before the end when there are no credits.
    static let upNextLeadMs: UInt64 = 30000
    static let upNextCountdown = 10
    /// Subtitle delay step and limit.
    static let subtitleDelayStepMs: Int64 = 100
    static let subtitleDelayLimitMs: Int64 = 10000
    static let rates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    /// A film that stops at one place this often although its source answers
    /// is broken (BUG-804).
    static let comebackLimit = 5
    /// Stops closer than this are at one place.
    static let samePlaceMs: UInt64 = 10000

    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var target: PlayTarget?
    @Published private(set) var positionMs: UInt64 = 0
    @Published private(set) var durationMs: UInt64 = 0
    @Published private(set) var bufferedMs: UInt64 = 0
    @Published private(set) var playing = false
    @Published private(set) var buffering = false
    @Published private(set) var rate: Double = 1
    /// 0 to 100 (UI-050: the volume keys of a phone).
    private(set) var volume: Double = 100
    @Published private(set) var audioTracks: [Track] = []
    @Published private(set) var subtitleTracks: [Track] = []
    @Published private(set) var audioTrack: String?
    @Published private(set) var subtitleTrack: String?
    @Published private(set) var videoSize: (width: UInt32, height: UInt32)?
    @Published private(set) var subtitleDelayMs: Int64 = 0
    @Published private(set) var osdVisible = true
    @Published var panel: Panel?
    /// The button the remote stands on; nil is the line of time.
    @Published private(set) var bar: BarItem?
    /// Where the scrub head is while scrubbing (nil otherwise).
    @Published private(set) var scrubMs: UInt64?
    @Published private(set) var upNextVisible = false
    @Published private(set) var upNextSeconds = PlayerModel.upNextCountdown
    @Published private(set) var lastError: String?
    /// The preview frame under the scrub head, fetched off the main actor
    /// (a sheet may come from the NAS).
    @Published private(set) var scrubPreview: CGImage?

    private(set) var itemID: String
    /// EXT-002: where another device of the family is in the first title (its
    /// saved place may still be on the way), or 0: from the beginning. Kept
    /// for ``retry()`` until a place of this player is saved.
    private var startAt: UInt64?
    let library: PlaybackLibrary
    private let makeBackend: (PlayTarget) throws -> PlayerBackend
    private(set) var backend: PlayerBackend?
    private var hubToken: Int?
    /// Changes with the engine: reports of a dropped one may still be queued.
    private var engineNumber = 0
    private let now: () -> Date
    private let autosaveInterval: TimeInterval
    private let osdHideDelay: TimeInterval
    private var lastSave: Date?
    private var lastSavedPosition: UInt64?
    private var hideTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var upNextDismissed = false
    private var skipped: Set<UInt64> = []
    private var lastScrubPress: Date?
    private var scrubRepeats = 0
    private var ended = false
    /// The last position the engine reported while playing, not the
    /// clamped end report it sends with `ended`: tells a real end from a
    /// file that stopped early (a NAS that dropped).
    private var lastTickMs: UInt64 = 0
    /// After `open` on an engine that played another file: its reports
    /// until `loaded` are about the old file.
    private var waitingForLoad = false
    /// The engine opened the current file: an error after that is not a
    /// file it cannot open.
    private var fileOpened = false
    /// The item the engine was picked for; a fallback keeps it.
    private var engineItem: String?
    /// `stop` was called: nothing may open after it.
    private var cancelled = false
    /// The app is not in front: nothing starts to play, also not a film
    /// that was being prepared when it left.
    private var inBackground = false
    private var previewTask: Task<Void, Never>?

    // SUB-053: the lower quality away from home.
    private let makeMPV: () throws -> PlayerBackend
    private let reconnect: @MainActor () async -> Bool
    private let pace: QualityPace
    private var rule: AwayQuality?
    /// The film as the server makes it; nil: the file plays. Carries the
    /// proxy's token: never print it.
    private var liveURI: String?
    /// The server is asked for a quality now.
    private var changing = false
    /// Changes with everything that is opened: an answer for what played
    /// before is dropped.
    private var opening = 0
    /// The engines that played the file before a lower quality.
    private var fileEngines: [EngineKind] = []
    /// The track lists are those of the file while a lower quality plays.
    private var fileTracksKnown = false
    /// The tracks the lower quality was asked with.
    private var liveTracks: ChosenTracks?
    /// Tracks to choose again once the engine lists them.
    private var wantedTracks: ChosenTracks?
    /// Where the film was opened again, until the engine reports a place.
    private var reopenedAt: UInt64?
    /// The person wants it to play, also while it opens.
    private var wantsPlay = true
    /// The person paused it: a film that goes on by itself stays paused
    /// (BUG-804). The engine reports a stop for other reasons, too.
    private var held = false
    /// Opens again in the middle: it still counts as playing.
    private var keepsPlaying = false
    /// The lower quality broke off: the server is asked for it once more, and
    /// the engine's reports count for nothing until it is opened again.
    private var mending = false
    /// When it was last opened again after that.
    private var mendedAt: TimeInterval?
    /// The lower quality that was given up for the file, kbit/s.
    private var givenUp: UInt32?
    /// How often the file took too long to open.
    private var slowTries = 0
    private var qualityTask: Task<Void, Never>?
    private var slowTask: Task<Void, Never>?
    /// Waits for the source that stopped sending the file (BUG-802).
    private var returnTask: Task<Void, Never>?
    /// How often a film went on by itself at one place (BUG-804).
    private var comebacks: (itemID: String, place: UInt64, tries: Int)?
    private let saveQueue = DispatchQueue(label: "app.kinolune.tv.player.progress", qos: .utility)
    private(set) var previews: SeekPreviews?
    /// Called when the player should close (Menu at the top level, the end
    /// of the last episode).
    var onClose: (() -> Void)?
    /// DSN-055: nothing leaves or starts by itself while VoiceOver reads the
    /// screen; the end of the file still goes on to the next episode.
    var autoAdvance: @MainActor () -> Bool = { !UIAccessibility.isVoiceOverRunning }
    /// UI-050: the phones of the family that show and control this player.
    private let remote: RemoteLink

    init(
        itemID: String,
        startAt: UInt64? = nil,
        library: PlaybackLibrary,
        makeBackend: @escaping (PlayTarget) throws -> PlayerBackend = PlayerBackends.make(for:),
        now: @escaping () -> Date = Date.init,
        autosaveInterval: TimeInterval = 1,
        osdHideDelay: TimeInterval = PaTokens.osdAutohideDelay,
        remote: RemoteLink? = nil,
        makeMPV: @escaping () throws -> PlayerBackend = { try PlayerBackends.make([.mpv]) },
        reconnect: @escaping @MainActor () async -> Bool = { await HomeAway.current?.grant(force: true) ?? false },
        pace: QualityPace = QualityPace()
    ) {
        self.remote = remote ?? .shared
        self.itemID = itemID
        self.startAt = startAt
        self.library = library
        self.makeBackend = makeBackend
        self.now = now
        self.autosaveInterval = autosaveInterval
        self.osdHideDelay = osdHideDelay
        self.makeMPV = makeMPV
        self.reconnect = reconnect
        self.pace = pace
    }

    // MARK: Derived

    /// The engine opened the file of [itemID] (EXT-005).
    var isOpen: Bool { phase == .playing && fileOpened }
    /// On the way there: the source is asked or the engine opens the file.
    var isOpening: Bool { phase == .preparing || phase == .playing && !fileOpened }

    /// [playNext] works.
    var hasNext: Bool { target?.next != nil }

    /// A film runs: the system screen saver would cover and pause it. libmpv
    /// draws by itself, so tvOS does not know of it (BUG-734).
    var keepsAwake: Bool { phase == .playing && playing }

    /// The skippable segment under the playhead (not credits when Next Up
    /// takes over), unless it was skipped already.
    var activeSkip: PlaySkipSegment? {
        guard let target, phase == .playing else { return nil }
        return target.skipSegments.first { s in
            positionMs >= s.startMs && positionMs + 1000 < s.endMs && !skipped.contains(s.startMs)
                && !(s.kind == .credits && target.next != nil)
        }
    }

    var remainingMs: UInt64 { durationMs > positionMs ? durationMs - positionMs : 0 }

    /// When the item ends at the current rate; nil at its very end.
    var endsAt: Date? {
        guard remainingMs >= 1000 else { return nil }
        return now().addingTimeInterval(Double(remainingMs) / 1000 / max(rate, 0.1))
    }

    /// Title line: the show for an episode, else the title.
    var heading: String { target?.showTitle ?? target?.title ?? "" }

    /// "S1 · E2 · Title" for an episode.
    var subheading: String? {
        guard let target, target.kind == .episode else { return nil }
        let se = String(localized: "S\(Int(target.season ?? 1)) · E\(Int(target.episode ?? 0))")
        return target.showTitle == nil ? se : "\(se) · \(target.title)"
    }

    // MARK: Start and stop

    /// Loads what to play, checks that the file opens and starts playing.
    func start() async {
        held = false
        await start(tracks: nil)
    }

    /// `tracks`: chosen before the same film was opened again.
    private func start(tracks: ChosenTracks?) async {
        guard !cancelled else { return }
        phase = .preparing
        remote.preparing(self)
        resetItemState()
        wantedTracks = tracks
        let library = library
        let id = itemID
        let loaded: Result<(PlayTarget, PlayCheck), Error> = await Task.detached {
            Result {
                let t = try library.playTarget(itemID: id)
                return (t, library.checkPlay(t))
            }
        }.value
        // The player was closed while the network answered.
        guard !cancelled, !Task.isCancelled else { return }
        switch loaded {
        case let .failure(error):
            fail(Self.notOpened, details: Self.describe(error))
        case let .success((stored, first)):
            var check = first
            // SUB-053: away from home our relay may have to let us in first.
            if case .unreachable = first, await reconnect() {
                guard !cancelled, !Task.isCancelled else { return }
                check = await Task.detached { library.checkPlay(stored) }.value
            }
            guard !cancelled, !Task.isCancelled else { return }
            var target = stored
            if let startAt, target.durationMs == 0 || startAt < target.durationMs {
                target.startPositionMs = startAt
            }
            self.target = target
            durationMs = target.durationMs
            positionMs = target.startPositionMs
            handle(check, target: target)
        }
    }

    /// «Try again» on the error page: the same item once more, with a new
    /// engine.
    func retry() async {
        returnTask?.cancel()
        comebacks = nil
        if case .failed = phase { held = false }
        await openAgain()
    }

    private func openAgain() async {
        guard case .failed = phase, !cancelled else { return }
        // The library gives no place for the first 2 % and the last 5 % of a
        // film: the one of this player counts.
        if lastTickMs > 0 { startAt = lastTickMs }
        let tracks = tracksToKeep()
        if let backend { drop(backend) }
        panel = nil
        playing = false
        buffering = false
        await start(tracks: tracks)
    }

    /// The tracks for the same film in a new engine (BUG-804). Before this
    /// one listed its own, those it was to get; none for another episode.
    private func tracksToKeep() -> ChosenTracks? {
        let listed = liveURI == nil
            ? fileOpened && !(audioTracks.isEmpty && subtitleTracks.isEmpty)
            : fileTracksKnown
        guard backend != nil, engineItem == itemID, listed else { return wantedTracks }
        var tracks = chosenTracks()
        // A chosen subtitle file that the engine has not listed yet.
        if liveURI == nil, let sidecar = wantedTracks?.sidecar { tracks.sidecar = sidecar }
        return tracks
    }

    /// The network took the film away: as soon as its source gives it again,
    /// it goes on by itself, as if «Try again» was pressed (BUG-802). The
    /// source may seem to be there too early, so one place gets a few tries
    /// with growing pauses (BUG-804). `wasAway`: it did not answer just now.
    private func waitForSource(wasAway: Bool = false) {
        returnTask?.cancel()
        guard let target else { return }
        let library = library, item = itemID
        var place = lastTickMs > 0 ? lastTickMs : target.startPositionMs
        var before = 0
        if !wasAway, let last = comebacks, last.itemID == item,
           max(last.place, place) - min(last.place, place) < Self.samePlaceMs {
            // The first place counts: a film that gets on a little is not stuck.
            place = last.place
            before = last.tries
        }
        returnTask = Task { [weak self, pace, place, before] in
            var tries = before
            for _ in 0 ..< pace.asks {
                let pause = pace.ask * (1 << min(tries, Self.comebackLimit - 1))
                guard (try? await Task.sleep(for: pause)) != nil else { return }
                let check = await Task.detached(priority: .utility) { library.checkPlay(target) }.value
                guard !Task.isCancelled, let self, !self.cancelled, self.itemID == item,
                      case .failed = self.phase else { return }
                guard check == .ready else {
                    tries = 0
                    continue
                }
                // The source is there and the film stops at the same place
                // again and again: the file is broken, not the network.
                guard tries < Self.comebackLimit else { return }
                self.comebacks = (item, place, tries + 1)
                self.returnTask = nil
                await self.openAgain()
                return
            }
        }
    }

    private func resetItemState() {
        ended = false
        countdownTask?.cancel()
        upNextVisible = false
        upNextDismissed = false
        upNextSeconds = Self.upNextCountdown
        skipped = []
        scrubMs = nil
        scrubRepeats = 0
        previewTask?.cancel()
        scrubPreview = nil
        previews = nil
        lastError = nil
        lastTickMs = 0
        resetQuality()
    }

    /// The next film starts as the file it is.
    private func resetQuality() {
        opening += 1
        qualityTask?.cancel()
        slowTask?.cancel()
        rule = nil
        liveURI = nil
        changing = false
        fileTracksKnown = false
        liveTracks = nil
        wantedTracks = nil
        reopenedAt = nil
        keepsPlaying = false
        mending = false
        mendedAt = nil
        givenUp = nil
        slowTries = 0
    }

    /// Nothing plays: the card says `message`, the device that asked for the
    /// title hears `why` (EXT-005). `details` are English words of the core or
    /// the engine, maybe with a path: only for the log (BUG-734).
    private func fail(_ message: String, why: String = "failed", details: String? = nil) {
        if let details {
            lastError = details
            Self.logger.error("not played: \(details, privacy: .private)")
        }
        phase = .failed(message)
        remote.failed(itemID: itemID, why: why)
    }

    /// The reason another device hears; nil: the file opens.
    nonisolated static func why(_ check: PlayCheck) -> String? {
        switch check {
        case .ready: nil
        case .passwordNeeded: "password"
        case .unreachable: "source_off"
        case .notFound: "not_found"
        case .failed: "failed"
        }
    }

    /// EXT-005: why `itemID` cannot open here, before what plays is closed;
    /// nil: it can. A source that is silent for `limit` counts as off. Away
    /// from home our relay may have to let us in first, as in ``start()``.
    static func refusal(
        of itemID: String, in library: PlaybackLibrary, limit: Duration = .seconds(20),
        reconnect: @escaping @MainActor () async -> Bool = { await HomeAway.current?.grant(force: true) ?? false }
    ) async -> String? {
        await withCheckedContinuation { continuation in
            let first = FirstAnswer(continuation)
            // The core's call cannot be cancelled: a late answer is dropped.
            Task {
                let ask = {
                    await Task.detached { () -> PlayCheck? in
                        try? library.checkPlay(library.playTarget(itemID: itemID))
                    }.value
                }
                var check = await ask()
                if case .unreachable? = check, await reconnect() { check = await ask() }
                if let check { first.give(Self.why(check)) } else { first.give("failed") }
            }
            Task {
                try? await Task.sleep(for: limit)
                first.give("source_off")
            }
        }
    }

    private func handle(_ check: PlayCheck, target: PlayTarget, refused: Bool = false) {
        let why = Self.why(check) ?? "failed"
        switch check {
        case .ready:
            open(target)
        case let .passwordNeeded(sourceId, sourceName, username):
            phase = .needsPassword(PasswordRequest(
                sourceID: sourceId, sourceName: sourceName, username: username, refused: refused
            ))
            remote.failed(itemID: itemID, why: why)
        case let .unreachable(details):
            fail(String(localized: "«\(target.sourceName)» does not answer. Check that it is on."), why: why, details: details)
            waitForSource(wasAway: true)
        case let .notFound(details):
            // BUG-905: the library still shows what is gone there.
            NotificationCenter.default.post(name: .mediaFileGone, object: target.sourceId)
            fail(String(localized: "The file is no longer on «\(target.sourceName)»."), why: why, details: details)
        case let .failed(details):
            fail(Self.notOpened, why: why, details: details)
        }
    }

    /// Stores the password typed on the remote and tries again.
    func submitPassword(_ password: String) async {
        guard case var .needsPassword(request) = phase, !request.checking, let target else { return }
        guard !password.isEmpty else { return }
        request.checking = true
        phase = .needsPassword(request)
        let library = library
        let sourceID = request.sourceID
        let result: Result<PlayCheck, Error> = await Task.detached {
            Result {
                try library.setSourcePassword(sourceID: sourceID, password: password)
                return library.checkPlay(target)
            }
        }.value
        guard !cancelled, !Task.isCancelled else { return }
        switch result {
        case let .success(check):
            handle(check, target: target, refused: true)
        case let .failure(error):
            fail(String(localized: "The password could not be saved."), details: Self.describe(error))
        }
    }

    private func open(_ target: PlayTarget) {
        guard !cancelled else { return }
        do {
            if let old = backend, engineItem != target.itemId, !PlayerBackends.fits(old, target) {
                drop(old)
            }
            engineItem = target.itemId
            fileOpened = false
            let reused = backend != nil
            let backend = try backend ?? makeBackend(target)
            if self.backend == nil {
                listen(to: backend)
            }
            // A new item starts clean even if reports of the old one came
            // in while it was being prepared.
            countdownTask?.cancel()
            upNextVisible = false
            upNextDismissed = false
            // Not the start when the next engine takes over a film that was
            // opened again in the middle.
            let start = reopenedAt ?? target.startPositionMs
            lastTickMs = start
            waitingForLoad = reused
            if reopenedAt == nil { wantsPlay = !held }
            if inBackground { wantsPlay = false }
            try load(target, from: start, play: wantsPlay, on: backend)
            lastSave = nil
            lastSavedPosition = start
            phase = .playing
            watchOpening(target)
            showOSD()
            let library = library
            remote.attach(self, posterURL: target.posterUrl)
            Task.detached(priority: .utility) { [weak self] in
                let previews = library.previews(for: target)
                await MainActor.run {
                    guard let self, self.target?.itemId == target.itemId else { return }
                    self.previews = previews
                }
            }
        } catch {
            fail(Self.notOpened, details: Self.describe(error))
        }
    }

    /// The engine whose reports count from now on; it goes on with the speed
    /// and the volume of the one before.
    private func listen(to next: PlayerBackend) {
        backend = next
        engineNumber += 1
        let number = engineNumber
        hubToken = next.hub.add { [weak self] event, state in
            Task { @MainActor in
                guard let self, self.engineNumber == number else { return }
                self.apply(event, state)
            }
        }
        if rate != 1 { try? next.setRate(rate) }
        if volume != 100 { try? next.setVolume(volume) }
    }

    /// Gives `backend` the film, or its lower quality, and its subtitles.
    private func load(_ target: PlayTarget, from start: UInt64, play: Bool, on backend: PlayerBackend) throws {
        opening += 1
        // An answer for what played before is dropped.
        changing = false
        mending = false
        try backend.open(OpenRequest(
            items: [MediaSource(uri: liveURI ?? Self.mediaURI(target, for: backend), title: target.title)],
            index: 0, startPositionMs: start, play: play
        ))
        if inBackground { backend.setVideoSuspended(true) }
        for sub in target.subtitles {
            try? backend.addSidecarSubtitle(uri: sub.uri, title: sub.title, language: sub.language)
        }
        if subtitleDelayMs != 0 { try? backend.setSubtitleDelay(milliseconds: subtitleDelayMs) }
    }

    /// The engine could not open the file: the next one takes it over.
    private func fallBack(to make: () throws -> PlayerBackend, for target: PlayTarget, reason: String) {
        if let backend { drop(backend) }
        do {
            listen(to: try make())
            open(target)
        } catch {
            fail(Self.notOpened, details: reason)
        }
    }

    private func drop(_ old: PlayerBackend) {
        if let hubToken { old.hub.remove(hubToken) }
        hubToken = nil
        engineNumber += 1
        old.close()
        backend = nil
    }

    /// One URI for the engine: the file, or the parts of a split movie as
    /// one `edl://` timeline (LIB-020, ADR-0043). The engine reads each part
    /// of the core in-process (`pa-core://`, `MPVEngine.path`).
    static func mediaURI(_ uris: [String]) -> String {
        MPVEDL.uri(parts: uris)
    }

    /// The system player opens HLS of the own server where there is one; the
    /// engine that takes over plays the file itself (PLAY-APL-002).
    private static func mediaURI(_ target: PlayTarget, for backend: PlayerBackend) -> String {
        if backend.engines.first == .avFoundation, let hls = target.systemUri { return hls }
        return mediaURI(target.uris)
    }

    /// Saves the position and closes the engine. Safe to call twice, and
    /// before the engine exists: a start still waiting on the network then
    /// opens nothing.
    func stop() {
        cancelled = true
        // The view's close action holds the view, which holds this model.
        onClose = nil
        hideTask?.cancel()
        countdownTask?.cancel()
        previewTask?.cancel()
        opening += 1
        qualityTask?.cancel()
        slowTask?.cancel()
        returnTask?.cancel()
        remote.detach(self)
        guard backend != nil else { return }
        // At the end the position was saved as watched already.
        if !ended { saveProgress(force: true) }
        if let token = hubToken { backend?.hub.remove(token) }
        hubToken = nil
        backend?.close()
        backend = nil
    }

    // MARK: Foreground and background

    /// The app left the foreground (the TV button, the screensaver,
    /// another app): pause, save the place now and stop drawing video
    /// (no GPU work in the background, PLAY-APL-004).
    func enterBackground() {
        inBackground = true
        guard let backend else { return }
        if phase == .playing {
            pauseEngine()
            saveProgress(force: true)
        }
        backend.setVideoSuspended(true)
    }

    /// Back in the foreground: the picture again, paused with the OSD.
    func enterForeground() {
        inBackground = false
        guard let backend else { return }
        backend.setVideoSuspended(false)
        if phase == .playing { showOSD(autoHide: false) }
    }

    // MARK: Engine events

    func apply(_ event: EngineEvent, _ state: EngineState) {
        // Between items (Next Up preparing the next one) and after close
        // the engine still reports the old file.
        guard phase == .playing, !cancelled else { return }
        if mending { return }
        if liveBroke(event) { return mendLive() }
        if waitingForLoad {
            switch event {
            case .loaded: waitingForLoad = false
            case .error: break
            default: return
            }
        }
        if case .loaded = event { fileOpened = true }
        // A file that opens is at 0 for the engine until its first report of
        // a position: the place to start from stays on screen and in saves.
        if case .position = event {
            if let reopenedAt, reopenedAt > 0, state.positionMs == 0 { return }
            // The end report of a lower quality that broke off is no place.
            if liveURI != nil, state.durationMs > 0, state.positionMs >= state.durationMs, !reachedTheEnd { return }
            reopenedAt = nil
            positionMs = state.positionMs
        }
        // The length is the file's, not that of a lower quality.
        if state.durationMs > 0, liveURI == nil || durationMs == 0 { durationMs = state.durationMs }
        bufferedMs = state.bufferedMs
        buffering = state.buffering
        rate = state.rate
        volume = state.volume
        if showsFileTracks {
            addLateSidecars(state.subtitleTracks)
        } else {
            audioTracks = state.audioTracks
            subtitleTracks = state.subtitleTracks
            audioTrack = state.audioTrack
            subtitleTrack = state.subtitleTrack
        }
        if let w = state.videoWidth, let h = state.videoHeight { videoSize = (w, h) }
        switch event {
        case .playingChanged:
            keepsPlaying = false
            wantsPlay = state.playing
        case .ended, .error:
            keepsPlaying = false
        default:
            break
        }
        if !keepsPlaying, state.playing != playing {
            playing = state.playing
            if !playing {
                saveProgress(force: true)
                showOSD(autoHide: false)
            } else {
                scheduleHide()
            }
        }
        remote.changed(self)
        switch event {
        case .loaded:
            remote.loaded(itemID: itemID)
            loadedForQuality()
        case .tracksChanged:
            chooseWantedTracks(state)
        case .position:
            // The end report is clamped to the duration; the ticks before
            // it say how far the file really played.
            if state.durationMs == 0 || state.positionMs < state.durationMs {
                lastTickMs = state.positionMs
                // It got past the place where it stopped.
                if let last = comebacks, lastTickMs > last.place + Self.samePlaceMs { comebacks = nil }
            }
            saveProgress(force: false)
            updateUpNext()
        case .ended:
            guard reachedTheEnd else {
                // The file stopped short (the NAS dropped, a cut file):
                // not watched, and the user is told.
                playbackStopped(nil)
                return
            }
            ended = true
            saveProgress(force: true, watched: true)
            if target?.next != nil, !upNextDismissed {
                playNext()
            } else {
                onClose?()
            }
        case let .error(error):
            // The engine reports only errors it cannot play on from.
            let message = Self.describe(error)
            lastError = message
            if !fileOpened, let target, let next = backend?.fallback {
                fallBack(to: next, for: target, reason: message)
            } else if lastTickMs == 0, !playing {
                fail(Self.notOpened, details: message)
                // The network may have gone while it opened (BUG-804).
                if case .Source = error { waitForSource() }
            } else {
                playbackStopped(error)
            }
        default:
            break
        }
    }

    /// Whether `ended` is the real end: within 30 s or 5 % of the duration,
    /// or in the credits. Without a duration it is taken as the end.
    var reachedTheEnd: Bool {
        guard durationMs > 0 else { return true }
        if lastTickMs + 30000 >= durationMs || lastTickMs >= durationMs / 100 * 95 { return true }
        if let credits = target?.skipSegments.first(where: { $0.kind == .credits }) {
            return lastTickMs >= credits.startMs
        }
        return false
    }

    /// Playback cannot go on: the place is saved and the player says why.
    /// nil: the file ended too early.
    private func playbackStopped(_ error: Error?) {
        positionMs = lastTickMs
        if lastTickMs > 0 { saveProgress(force: true) }
        countdownTask?.cancel()
        upNextVisible = false
        let source = target?.sourceName ?? ""
        var bySource = error == nil
        if case .Source? = error as? EngineError { bySource = true }
        let what = bySource && !source.isEmpty
            ? String(localized: "«\(source)» stopped sending the file.")
            : String(localized: "Playback stopped.")
        let saved = lastTickMs > 0 ? " " + String(localized: "Your place is saved.") : ""
        fail(what + saved, details: error.map { Self.describe($0) })
        if bySource { waitForSource() }
    }

    // MARK: Progress

    private func saveProgress(force: Bool, watched: Bool = false) {
        guard let target, phase == .playing || watched, durationMs > 0 || positionMs > 0 else { return }
        // While the file opens the engine reports 0: the stored place stays.
        guard fileOpened || watched else { return }
        // The engine says «at the end» also of a file that stopped short; the
        // library would mark it watched for good. `ended` saves the real place.
        if !watched, durationMs > 0, positionMs >= durationMs, !reachedTheEnd { return }
        let t = now()
        if !force, let last = lastSave, t.timeIntervalSince(last) < autosaveInterval { return }
        // Nothing watched yet: the start position is already stored.
        if !force, positionMs == 0 || lastSavedPosition == positionMs { return }
        lastSave = t
        lastSavedPosition = positionMs
        startAt = nil
        let library = library
        let id = target.itemId
        let position = positionMs
        let duration = durationMs
        // One serial queue: writes land in order, so a late periodic save
        // never overwrites the «watched» write of the end.
        saveQueue.async {
            try? library.saveProgress(itemID: id, positionMs: position, durationMs: duration, watched: watched)
        }
        // PKG-013: the other devices have no such item.
        if library is DemoLibrary { return }
        LivePlayback.shared.beat(id, positionMs: position, durationMs: duration, playing: playing && !cancelled && !watched)
    }

    // MARK: OSD

    func showOSD(autoHide: Bool = true) {
        withAnimation(.easeOut(duration: 0.25)) { osdVisible = true }
        if autoHide { scheduleHide() } else { hideTask?.cancel() }
    }

    func hideOSD() {
        hideTask?.cancel()
        bar = nil
        withAnimation(.easeIn(duration: 0.25)) { osdVisible = false }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard playing, panel == nil, scrubMs == nil else { return }
        let delay = osdHideDelay
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.playing, self.panel == nil, self.scrubMs == nil, self.autoAdvance() else { return }
                self.hideOSD()
            }
        }
    }

    // MARK: Remote

    func select() {
        guard phase == .playing else { return }
        if let scrub = scrubMs {
            commitScrub(scrub)
        } else if let bar {
            press(bar)
        } else if upNextVisible {
            playNext()
        } else if let skip = activeSkip, playing {
            skipSegment(skip)
        } else {
            playPause()
        }
    }

    func playPause() {
        guard phase == .playing, backend != nil else { return }
        if let scrub = scrubMs {
            commitScrub(scrub)
            return
        }
        let pausing = playing
        if pausing { pauseEngine() } else if !inBackground { playEngine() }
        showOSD(autoHide: !pausing)
    }

    var transport: [BarItem] { [.start, .back, .play, .forward] + (hasNext ? [.next] : []) }

    private func press(_ item: BarItem) {
        switch item {
        case .start: jump(to: 0)
        case .back: skip(forward: false)
        case .play: playPause()
        case .forward: skip(forward: true)
        case .next: playNext()
        case .subtitles: openPanel(.subtitles)
        case .audio: openPanel(.audio)
        case .info: openPanel(.info)
        case .video: openPanel(.video)
        }
    }

    /// Along the buttons; down is the line of time again.
    private func walk(_ direction: Direction, from item: BarItem) {
        let all = transport + BarItem.side
        let at = all.firstIndex(of: item) ?? 2
        switch direction {
        case .left: bar = all[max(at - 1, 0)]
        case .right: bar = all[min(at + 1, all.count - 1)]
        case .down: bar = nil
        case .up: break
        }
        showOSD(autoHide: playing)
    }

    func move(_ direction: Direction) {
        guard phase == .playing else { return }
        if let bar, scrubMs == nil { return walk(direction, from: bar) }
        switch direction {
        case .left, .right:
            let forward = direction == .right
            if !playing, osdVisible {
                scrub(forward: forward)
            } else {
                skip(forward: forward)
            }
        case .down:
            openPanel(.info)
        case .up:
            if osdVisible, scrubMs == nil { bar = .play }
            showOSD(autoHide: playing)
        }
    }

    private func playEngine() {
        held = false
        wantsPlay = true
        try? backend?.play()
    }

    private func pauseEngine() {
        held = true
        wantsPlay = false
        try? backend?.pause()
        // The engine says nothing about a film that is still opening.
        if keepsPlaying {
            keepsPlaying = false
            playing = false
        }
    }

    /// Menu/Back. Returns false when nothing was open: leave the player.
    func menu() -> Bool {
        if panel != nil {
            closePanel()
            return true
        }
        if scrubMs != nil {
            endScrub()
            return true
        }
        if upNextVisible {
            dismissUpNext()
            return true
        }
        if osdVisible, playing {
            hideOSD()
            return true
        }
        if bar != nil {
            bar = nil
            return true
        }
        return false
    }

    func skip(forward: Bool) {
        guard let backend else { return }
        let target = forward
            ? min(positionMs + Self.skipStepMs, durationMs > 0 ? durationMs : .max)
            : (positionMs > Self.skipStepMs ? positionMs - Self.skipStepMs : 0)
        try? backend.seek(to: target)
        moved(to: target)
        showOSD(autoHide: playing)
    }

    private func scrub(forward: Bool) {
        let t = now()
        if let last = lastScrubPress, t.timeIntervalSince(last) < 0.5 {
            scrubRepeats += 1
        } else {
            scrubRepeats = 0
        }
        lastScrubPress = t
        // 10 s, then 30 s, then 60 s steps while the key repeats.
        let step: UInt64 = scrubRepeats >= 6 ? 60000 : scrubRepeats >= 3 ? 30000 : Self.skipStepMs
        let from = scrubMs ?? positionMs
        let to = forward
            ? min(from + step, durationMs > 0 ? durationMs : from + step)
            : (from > step ? from - step : 0)
        scrubMs = to
        loadPreview(at: to, ahead: forward ? to + step : (to > step ? to - step : nil))
        showOSD(autoHide: false)
    }

    /// Fetches the preview under the scrub head off the main actor, then
    /// the next one in the scrub direction so its sheet is ready. Only the
    /// answer for the current head position is shown.
    private func loadPreview(at ms: UInt64, ahead: UInt64?) {
        previewTask?.cancel()
        guard let previews else {
            scrubPreview = nil
            return
        }
        previewTask = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { previews.image(at: ms) }.value
            guard !Task.isCancelled, let self, self.scrubMs == ms else { return }
            self.scrubPreview = image
            if let ahead {
                Task.detached(priority: .utility) { _ = previews.image(at: ahead) }
            }
        }
    }

    private func endScrub() {
        scrubMs = nil
        scrubRepeats = 0
        previewTask?.cancel()
        scrubPreview = nil
    }

    /// The timeline of a phone (UI-050).
    func jump(to position: UInt64) {
        guard phase == .playing else { return }
        commitScrub(durationMs > 0 ? min(position, durationMs) : position)
    }

    /// «Play» or «pause» of a phone: the same key twice does not toggle.
    func setPlaying(_ on: Bool) {
        guard phase == .playing, backend != nil else { return }
        if let scrub = scrubMs { commitScrub(scrub) }
        if on, !inBackground { playEngine() } else { pauseEngine() }
        showOSD(autoHide: on)
    }

    func setVolume(_ volume: Double) {
        guard phase == .playing, let backend else { return }
        let to = min(max(volume, 0), 100)
        // The engine reports it a moment later; steps of a watch's crown come
        // faster and must add up (EXT-002).
        if (try? backend.setVolume(to)) != nil { self.volume = to }
    }

    private func commitScrub(_ position: UInt64) {
        try? backend?.seek(to: position)
        moved(to: position)
        endScrub()
        showOSD(autoHide: playing)
    }

    func skipSegment(_ segment: PlaySkipSegment? = nil) {
        guard let s = segment ?? activeSkip else { return }
        skipped.insert(s.startMs)
        try? backend?.seek(to: s.endMs)
        moved(to: s.endMs)
    }

    private func moved(to position: UInt64) {
        positionMs = position
        lastTickMs = position
        // The player waits for data there in any case.
        rule?.moved(at: pace.uptime())
    }

    // MARK: Panel

    func openPanel(_ panel: Panel) {
        hideTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.panel = panel }
    }

    func closePanel() {
        withAnimation(.easeInOut(duration: 0.25)) { panel = nil }
        scheduleHide()
    }

    func selectAudio(_ id: String?) {
        if showsFileTracks, id != nil {
            audioTrack = id
            return tracksPicked()
        }
        try? backend?.setAudioTrack(id)
        audioTrack = id
    }

    /// One line under the audio tracks: does the receiver get the sound
    /// objects (PLAY-APL-008); nil: the track has none.
    var soundNote: String? { backend?.soundObjects.map(Self.soundNote) }

    static func soundNote(_ objects: SoundObjects) -> String {
        switch objects {
        case .kept: return "Dolby Atmos"
        case let .lost(format, channels):
            let layout = channels == 6 ? "5.1" : channels == 8 ? "7.1" : String(channels)
            return String(localized: "\(layout) without \(format)")
        }
    }

    /// One line in the video panel: how a Dolby Vision film of a Blu-ray disc
    /// (profile 7) is shown (PLAY-APL-007); nil: it is not one.
    var pictureNote: String? { backend?.dolbyVision.map(Self.pictureNote) }

    static func pictureNote(_ picture: DolbyVisionPicture) -> String {
        let vision = "Dolby Vision", layer = "FEL", hdr = "HDR10"
        switch picture {
        case .converted(enhancementLost: false): return vision
        case .converted(enhancementLost: true): return String(localized: "\(vision) without \(layer)")
        case .baseLayer: return String(localized: "\(hdr) without \(vision)")
        }
    }

    func selectSubtitle(_ id: String?) {
        if showsFileTracks {
            subtitleTrack = id
            return tracksPicked()
        }
        wantedTracks = nil
        try? backend?.setSubtitleTrack(id)
        subtitleTrack = id
    }

    func nudgeSubtitleDelay(by delta: Int64) {
        let value = max(-Self.subtitleDelayLimitMs, min(Self.subtitleDelayLimitMs, subtitleDelayMs + delta))
        subtitleDelayMs = value
        try? backend?.setSubtitleDelay(milliseconds: value)
    }

    func setRate(_ rate: Double) {
        try? backend?.setRate(rate)
        self.rate = rate
    }

    // MARK: Quality away from home (SUB-053)

    private var showsFileTracks: Bool { liveURI != nil && fileTracksKnown }

    /// The file opened: how the server is reached decides whether its quality
    /// is looked after. Nothing to do at home, for other sources and for a
    /// split movie.
    private func loadedForQuality() {
        slowTask?.cancel()
        if liveURI == nil { slowTries = 0 }
        guard let target, target.uris.count == 1 else { return }
        guard rule == nil else {
            rule?.moved(at: pace.uptime())
            return
        }
        let library = library
        let number = opening
        Task { [weak self] in
            let (link, size) = await Task.detached(priority: .utility) { () -> (AwayLink, UInt64?) in
                let link = library.awayLink(sourceID: target.sourceId)
                return (link, link.away ? library.serverFileSize(target) : nil)
            }.value
            guard let self, link.away, self.isCurrent(number), self.rule == nil else { return }
            self.beginQuality(link, fileKbps: Self.kbps(bytes: size, durationMs: self.durationMs))
        }
    }

    /// Bytes times 8 over milliseconds are kbit/s.
    private static func kbps(bytes: UInt64?, durationMs: UInt64) -> UInt32? {
        guard let bytes, durationMs > 0 else { return nil }
        return UInt32(clamping: UInt64(Double(bytes) * 8 / Double(durationMs)))
    }

    /// A file that does not open over a relay is too much for it, also one
    /// that a lower quality was given up for; each try waits longer.
    private func watchOpening(_ target: PlayTarget) {
        slowTask?.cancel()
        guard target.uris.count == 1, liveURI == nil else { return }
        let library = library
        let number = opening
        let wait = pace.slowOpen * (1 << min(slowTries, 5))
        slowTask = Task { [weak self] in
            guard (try? await Task.sleep(for: wait)) != nil else { return }
            let link = await Task.detached(priority: .utility) { library.awayLink(sourceID: target.sourceId) }.value
            guard !Task.isCancelled, let self, self.isCurrent(number), !self.fileOpened else { return }
            self.slowTries += 1
            guard let rule = self.rule else {
                if link.relayed { self.beginQuality(link, fileKbps: nil) }
                return
            }
            guard link.relayed else { return self.watchOpening(target) }
            // nil: the file is small enough for the relay.
            guard let step = rule.first(link) else { return }
            self.changeQuality(to: min(step, self.givenUp ?? step))
        }
    }

    private func beginQuality(_ link: AwayLink, fileKbps: UInt32?) {
        var rule = AwayQuality(fileKbps: fileKbps)
        rule.opened(kbps: nil, at: pace.uptime())
        self.rule = rule
        if let step = rule.first(link) { changeQuality(to: step) }
        qualityTask?.cancel()
        qualityTask = Task { [weak self, tick = pace.tick] in
            while (try? await Task.sleep(for: tick)) != nil {
                guard let self else { return }
                await self.lookAtQuality()
            }
        }
    }

    /// What `opening` was is still what plays.
    private func isCurrent(_ number: Int) -> Bool { opening == number && !cancelled && phase == .playing }

    private func lookAtQuality() async {
        guard phase == .playing, fileOpened, !changing, rule != nil, let target else { return }
        let library = library
        let number = opening
        let link = await Task.detached(priority: .utility) { library.awayLink(sourceID: target.sourceId) }.value
        guard isCurrent(number), fileOpened, !changing else { return }
        let at = pace.uptime()
        guard let step = rule?.sample(at: at, playing: playing, buffering: buffering, link: link) else { return }
        changeQuality(to: step)
    }

    /// Asks the server for the film at `kbps` with the chosen tracks and goes
    /// on with that from the same place. Without an answer nothing changes.
    private func changeQuality(to kbps: UInt32) {
        guard !changing, let target, isCurrent(opening) else { return }
        changing = true
        let library = library
        let number = opening
        Task {
            var tracks = chosenTracks()
            while true {
                let audio = tracks.audio.map { UInt32($0) }, subtitle = tracks.subtitle.map { UInt32($0) }
                let uri = await Task.detached(priority: .userInitiated) {
                    library.liveURI(target, kbps: kbps, audio: audio, subtitle: subtitle)
                }.value
                // Something else was opened meanwhile: that took care of `changing`.
                guard opening == number, !cancelled else { return }
                guard phase == .playing else {
                    changing = false
                    mending = false
                    return
                }
                let chosen = chosenTracks()
                if uri != nil, !chosen.sameStreams(as: tracks) {
                    tracks = chosen
                    continue
                }
                changing = false
                let at = pace.uptime()
                guard let uri else {
                    if mending { return backToFile() }
                    rule?.refused(at: at)
                    if !fileOpened { watchOpening(target) }
                    if showsFileTracks, let liveTracks {
                        audioTrack = liveTracks.audioID
                        subtitleTrack = liveTracks.subtitleID
                    }
                    return
                }
                if liveURI == nil {
                    fileEngines = backend?.engines ?? []
                    fileTracksKnown = fileOpened && !(audioTracks.isEmpty && subtitleTracks.isEmpty)
                }
                rule?.opened(kbps: kbps, at: at)
                if mending { mendedAt = at }
                liveURI = uri
                liveTracks = chosen
                reopen(target, tracks: chosen)
                return
            }
        }
    }

    /// The lower quality does not play on: an error, or an end before the end.
    private func liveBroke(_ event: EngineEvent) -> Bool {
        guard liveURI != nil else { return false }
        switch event {
        case .error: return true
        case .ended: return !waitingForLoad && !reachedTheEnd
        default: return false
        }
    }

    /// A lower quality that played well may have lost only the connection: the
    /// server is asked for it once more. The file, which is known not to fit,
    /// comes when that fails or breaks again at once.
    private func mendLive() {
        let again = mendedAt.map { pace.uptime() - $0 < pace.mend } ?? false
        guard fileOpened, !again, let kbps = rule?.kbps else { return backToFile() }
        mending = true
        // The screen and the phones see a film that loads.
        keepsPlaying = playing && wantsPlay
        buffering = true
        // An answer that is on the way already does as well.
        changeQuality(to: kbps)
    }

    /// The file again, from the same place.
    private func backToFile() {
        guard let target else { return }
        givenUp = rule?.kbps ?? givenUp
        let tracks = fileTracksKnown ? chosenTracks() : nil
        let at = pace.uptime()
        rule?.opened(kbps: nil, at: at)
        rule?.refused(at: at)
        liveURI = nil
        liveTracks = nil
        fileTracksKnown = false
        reopen(target, tracks: tracks)
    }

    /// Opens ``liveURI``, or the file without it, where the film is now.
    private func reopen(_ target: PlayTarget, tracks: ChosenTracks?) {
        changing = false
        let place = lastTickMs
        positionMs = place
        // The screen and the phones see one film that loads, not a pause.
        if place > 0 { saveProgress(force: true) }
        let play = wantsPlay && !inBackground
        do {
            let backend = try engine(for: target)
            wantedTracks = tracks
            reopenedAt = place
            fileOpened = false
            waitingForLoad = true
            keepsPlaying = playing && play
            buffering = true
            try load(target, from: place, play: play, on: backend)
            watchOpening(target)
        } catch {
            if liveURI != nil { backToFile() } else { playbackStopped(error) }
        }
    }

    /// libmpv for a lower quality; for the file the engine that had it.
    private func engine(for target: PlayTarget) throws -> PlayerBackend {
        if let backend, liveURI != nil ? backend.engines.first == .mpv : backend.engines == fileEngines {
            return backend
        }
        let made = try liveURI != nil ? makeMPV() : makeBackend(target)
        if let backend { drop(backend) }
        listen(to: made)
        return made
    }

    private func chosenTracks() -> ChosenTracks {
        var tracks = ChosenTracks(audioID: audioTrack, subtitleID: subtitleTrack)
        // Before the file opened the lists are those of another one.
        guard liveURI == nil ? fileOpened : fileTracksKnown else { return tracks }
        tracks.audio = audioTracks.filter { !$0.external }.firstIndex { $0.id == audioTrack }
        tracks.subtitle = subtitleTracks.filter { !$0.external }.firstIndex { $0.id == subtitleTrack }
        tracks.sidecar = subtitleTracks.first { $0.external && $0.id == subtitleTrack }?.title
        return tracks
    }

    /// Another track of the file was picked while a lower quality plays: the
    /// server makes the film with it. A subtitle file is the engine's own.
    private func tracksPicked() {
        guard let playing = liveTracks, let kbps = rule?.kbps else { return }
        let tracks = chosenTracks()
        guard tracks.sameStreams(as: playing) else { return changeQuality(to: kbps) }
        liveTracks = tracks
        wantedTracks = tracks
        if fileOpened, let state = backend?.hub.state { chooseWantedTracks(state) }
    }

    /// The tracks that were chosen before the film was opened again.
    private func chooseWantedTracks(_ state: EngineState) {
        guard var tracks = wantedTracks, let backend else { return }
        let live = liveURI != nil
        if !live, let at = tracks.audio {
            let inner = state.audioTracks.filter { !$0.external }
            if inner.indices.contains(at) { try? backend.setAudioTrack(inner[at].id) }
            tracks.audio = nil
        }
        if let title = tracks.sidecar {
            guard let found = state.subtitleTracks.first(where: { $0.external && $0.title == title }) else {
                // Subtitle files come a moment after the film.
                wantedTracks = tracks
                return
            }
            try? backend.setSubtitleTrack(found.id)
        } else if let at = tracks.subtitle {
            let inner = state.subtitleTracks.filter { !$0.external }
            // The server sends only the one it was asked for; subtitles that
            // are pictures are in the video.
            let place = live ? 0 : at
            if inner.indices.contains(place) { try? backend.setSubtitleTrack(inner[place].id) }
        } else {
            try? backend.setSubtitleTrack(nil)
        }
        wantedTracks = nil
    }

    /// Subtitle files that came after the change belong into the list too.
    private func addLateSidecars(_ tracks: [Track]) {
        for t in tracks where t.external {
            guard !subtitleTracks.contains(where: { $0.external && $0.title == t.title }) else { continue }
            // The ids of two engines may be the same.
            subtitleTracks.append(Track(
                id: "late-" + t.id, title: t.title, language: t.language, codec: t.codec, channels: t.channels,
                external: true, default: t.default, forced: t.forced
            ))
        }
    }

    // MARK: Next Up

    private var upNextStartMs: UInt64? {
        guard let target, target.next != nil, durationMs > 0 else { return nil }
        if let credits = target.skipSegments.first(where: { $0.kind == .credits }) {
            return credits.startMs
        }
        return durationMs > Self.upNextLeadMs ? durationMs - Self.upNextLeadMs : 0
    }

    private func updateUpNext() {
        // Moved back before the credits: the card goes and may come again.
        if upNextVisible, let start = upNextStartMs, positionMs < start {
            countdownTask?.cancel()
            upNextVisible = false
            return
        }
        guard phase == .playing, target?.itemId == itemID, !upNextDismissed, !upNextVisible,
              let start = upNextStartMs, positionMs >= start, !ended else { return }
        upNextVisible = true
        upNextSeconds = Self.upNextCountdown
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                let done: Bool = await MainActor.run {
                    guard let self, self.upNextVisible else { return true }
                    if self.playing, self.autoAdvance() { self.upNextSeconds -= 1 }
                    if self.upNextSeconds <= 0 {
                        self.playNext()
                        return true
                    }
                    return false
                }
                if done { return }
            }
        }
    }

    func dismissUpNext() {
        countdownTask?.cancel()
        upNextVisible = false
        upNextDismissed = true
    }

    /// Saves this episode as watched and plays the next one. The old file
    /// pauses at once: its credits must not raise Next Up again (and count
    /// down into the episode after) while the next one is prepared.
    func playNext() {
        guard phase == .playing, let next = target?.next else { return }
        countdownTask?.cancel()
        upNextVisible = false
        saveProgress(force: true, watched: true)
        try? backend?.pause()
        phase = .preparing
        itemID = next.itemId
        startAt = nil
        Task { await start() }
    }

    // MARK: Errors

    private static let logger = Logger(subsystem: "app.kinolune.tv", category: "player")
    private static var notOpened: String { String(localized: "This file could not be opened.") }

    /// The raw words of an error: for the log, never for the screen.
    static func describe(_ error: Error) -> String {
        switch error {
        case let e as LibraryBrowseError:
            switch e {
            case let .Unavailable(details), let .Invalid(details), let .Failed(details): return details
            }
        case let e as EngineError:
            return describe(e)
        default:
            return String(describing: error)
        }
    }

    static func describe(_ error: EngineError) -> String {
        switch error {
        case let .InvalidState(d), let .InvalidArgument(d), let .Unsupported(d), let .Source(d),
             let .Decoder(d), let .Internal(d): d
        case .Closed: String(localized: "The player was closed.")
        }
    }
}
