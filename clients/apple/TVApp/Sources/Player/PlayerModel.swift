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
import AlphaPlayerKit
import CoreGraphics
import Foundation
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
    }

    enum Panel: String, CaseIterable, Identifiable {
        case info, subtitles, audio, video
        var id: String { rawValue }
    }

    enum Direction { case left, right, up, down }

    /// Skip Mode step.
    static let skipStepMs: UInt64 = 10000
    /// Up Next shows this long before the end when there are no credits.
    static let upNextLeadMs: UInt64 = 30000
    static let upNextCountdown = 10
    /// Subtitle delay step and limit.
    static let subtitleDelayStepMs: Int64 = 100
    static let subtitleDelayLimitMs: Int64 = 10000
    static let rates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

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
    /// Where the scrub head is while scrubbing (nil otherwise).
    @Published private(set) var scrubMs: UInt64?
    @Published private(set) var upNextVisible = false
    @Published private(set) var upNextSeconds = PlayerModel.upNextCountdown
    @Published private(set) var lastError: String?
    /// The preview frame under the scrub head, fetched off the main actor
    /// (a sheet may come from the NAS).
    @Published private(set) var scrubPreview: CGImage?

    private(set) var itemID: String
    /// EXT-002: where another device of the family is in the first title; its
    /// saved place may still be on the way.
    private var startAt: UInt64?
    let library: PlaybackLibrary
    private let makeBackend: (PlayTarget) throws -> PlayerBackend
    private(set) var backend: PlayerBackend?
    private var hubToken: Int?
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
        remote: RemoteLink? = nil
    ) {
        self.remote = remote ?? .shared
        self.itemID = itemID
        self.startAt = startAt
        self.library = library
        self.makeBackend = makeBackend
        self.now = now
        self.autosaveInterval = autosaveInterval
        self.osdHideDelay = osdHideDelay
    }

    // MARK: Derived

    /// The engine opened the file of [itemID] (EXT-005).
    var isOpen: Bool { phase == .playing && fileOpened }
    /// On the way there: the source is asked or the engine opens the file.
    var isOpening: Bool { phase == .preparing || phase == .playing && !fileOpened }

    /// [playNext] works.
    var hasNext: Bool { target?.next != nil }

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
        guard !cancelled else { return }
        phase = .preparing
        remote.preparing(self)
        resetItemState()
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
            fail(Self.describe(error))
        case let .success((stored, check)):
            var target = stored
            if let startAt, target.durationMs == 0 || startAt < target.durationMs {
                target.startPositionMs = startAt
            }
            startAt = nil
            self.target = target
            durationMs = target.durationMs
            positionMs = target.startPositionMs
            handle(check, target: target)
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
    }

    /// Nothing plays: the card says `message`, the device that asked for the
    /// title hears `why` (EXT-005).
    private func fail(_ message: String, why: String = "failed") {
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
    /// nil: it can. A source that is silent for `limit` counts as off.
    static func refusal(
        of itemID: String, in library: PlaybackLibrary, limit: Duration = .seconds(20)
    ) async -> String? {
        await withCheckedContinuation { continuation in
            let first = FirstAnswer(continuation)
            // The core's call cannot be cancelled: a late answer is dropped.
            Task.detached {
                let why: String?
                do {
                    why = try Self.why(library.checkPlay(library.playTarget(itemID: itemID)))
                } catch {
                    why = "failed"
                }
                await first.give(why)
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
            fail(String(localized: "The source «\(target.sourceName)» does not answer. Check that it is on and on this network. (\(details))"), why: why)
        case let .notFound(details):
            fail(String(localized: "The file is no longer on «\(target.sourceName)». (\(details))"), why: why)
        case let .failed(details):
            fail(details, why: why)
        }
    }

    /// Stores the password typed on the remote and tries again.
    func submitPassword(_ password: String) async {
        guard case let .needsPassword(request) = phase, let target else { return }
        guard !password.isEmpty else { return }
        let library = library
        let result: Result<PlayCheck, Error> = await Task.detached {
            Result {
                try library.setSourcePassword(sourceID: request.sourceID, password: password)
                return library.checkPlay(target)
            }
        }.value
        guard !cancelled, !Task.isCancelled else { return }
        switch result {
        case let .success(check):
            handle(check, target: target, refused: true)
        case let .failure(error):
            fail(Self.describe(error))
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
                self.backend = backend
                hubToken = backend.hub.add { [weak self] event, state in
                    Task { @MainActor in self?.apply(event, state) }
                }
            }
            // A new item starts clean even if reports of the old one came
            // in while it was being prepared.
            countdownTask?.cancel()
            upNextVisible = false
            upNextDismissed = false
            lastTickMs = target.startPositionMs
            waitingForLoad = reused
            try backend.open(OpenRequest(
                items: [MediaSource(uri: Self.mediaURI(target, for: backend), title: target.title)],
                index: 0, startPositionMs: target.startPositionMs, play: !inBackground
            ))
            if inBackground { backend.setVideoSuspended(true) }
            for sub in target.subtitles {
                try? backend.addSidecarSubtitle(uri: sub.uri, title: sub.title, language: sub.language)
            }
            if subtitleDelayMs != 0 { try? backend.setSubtitleDelay(milliseconds: subtitleDelayMs) }
            lastSave = nil
            lastSavedPosition = target.startPositionMs
            phase = .playing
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
            fail(Self.describe(error))
        }
    }

    /// The engine could not open the file: the next one takes it over.
    private func fallBack(to make: () throws -> PlayerBackend, for target: PlayTarget, reason: String) {
        if let backend { drop(backend) }
        do {
            let next = try make()
            backend = next
            hubToken = next.hub.add { [weak self] event, state in
                Task { @MainActor in self?.apply(event, state) }
            }
            open(target)
        } catch {
            fail(reason)
        }
    }

    private func drop(_ old: PlayerBackend) {
        if let hubToken { old.hub.remove(hubToken) }
        hubToken = nil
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
            try? backend.pause()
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
        if case .position = event { positionMs = state.positionMs }
        if state.durationMs > 0 { durationMs = state.durationMs }
        bufferedMs = state.bufferedMs
        buffering = state.buffering
        rate = state.rate
        volume = state.volume
        audioTracks = state.audioTracks
        subtitleTracks = state.subtitleTracks
        audioTrack = state.audioTrack
        subtitleTrack = state.subtitleTrack
        if let w = state.videoWidth, let h = state.videoHeight { videoSize = (w, h) }
        if state.playing != playing {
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
        case .position:
            // The end report is clamped to the duration; the ticks before
            // it say how far the file really played.
            if state.durationMs == 0 || state.positionMs < state.durationMs {
                lastTickMs = state.positionMs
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
                fail(message)
            } else {
                playbackStopped(message)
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
    private func playbackStopped(_ reason: String?) {
        positionMs = lastTickMs
        if lastTickMs > 0 { saveProgress(force: true) }
        countdownTask?.cancel()
        upNextVisible = false
        let source = target?.sourceName ?? ""
        let at = TimeText.clock(lastTickMs)
        let place = durationMs > 0
            ? String(localized: "Playback stopped at \(at) of \(TimeText.clock(durationMs)).")
            : String(localized: "Playback stopped at \(at).")
        let why = reason ?? String(localized: "«\(source)» stopped sending the file: check that it is on and on this network.")
        fail("\(place) \(why) " + String(localized: "Your place is saved."))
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
        } else if upNextVisible {
            playNext()
        } else if let skip = activeSkip, playing {
            skipSegment(skip)
        } else {
            playPause()
        }
    }

    func playPause() {
        guard phase == .playing, let backend else { return }
        if let scrub = scrubMs {
            commitScrub(scrub)
            return
        }
        if playing { try? backend.pause() } else if !inBackground { try? backend.play() }
        showOSD(autoHide: !playing)
    }

    func move(_ direction: Direction) {
        guard phase == .playing else { return }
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
            showOSD(autoHide: playing)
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
        return false
    }

    func skip(forward: Bool) {
        guard let backend else { return }
        let target = forward
            ? min(positionMs + Self.skipStepMs, durationMs > 0 ? durationMs : .max)
            : (positionMs > Self.skipStepMs ? positionMs - Self.skipStepMs : 0)
        try? backend.seek(to: target)
        positionMs = target
        lastTickMs = target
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
        guard phase == .playing, let backend else { return }
        if let scrub = scrubMs { commitScrub(scrub) }
        if on, !inBackground { try? backend.play() } else { try? backend.pause() }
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
        positionMs = position
        lastTickMs = position
        endScrub()
        showOSD(autoHide: playing)
    }

    func skipSegment(_ segment: PlaySkipSegment? = nil) {
        guard let s = segment ?? activeSkip else { return }
        skipped.insert(s.startMs)
        try? backend?.seek(to: s.endMs)
        positionMs = s.endMs
        lastTickMs = s.endMs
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
        Task { await start() }
    }

    // MARK: Errors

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
