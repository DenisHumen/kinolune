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
// Progress goes to the library every 10 s while playing, on pause, at the
// end and on exit (the same write as the other apps, LIB-001/SYNC).
import Foundation
import PACore
import SwiftUI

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

    private(set) var itemID: String
    let library: PlaybackLibrary
    private let makeBackend: ([String]) throws -> PlayerBackend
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
    private(set) var previews: SeekPreviews?
    /// Called when the player should close (Menu at the top level, the end
    /// of the last episode).
    var onClose: (() -> Void)?

    init(
        itemID: String,
        library: PlaybackLibrary,
        makeBackend: @escaping ([String]) throws -> PlayerBackend = PlayerBackends.make(for:),
        now: @escaping () -> Date = Date.init,
        autosaveInterval: TimeInterval = 10,
        osdHideDelay: TimeInterval = PaTokens.osdAutohideDelay
    ) {
        self.itemID = itemID
        self.library = library
        self.makeBackend = makeBackend
        self.now = now
        self.autosaveInterval = autosaveInterval
        self.osdHideDelay = osdHideDelay
    }

    // MARK: Derived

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

    /// When the item ends at the current rate.
    var endsAt: Date? {
        guard durationMs > 0 else { return nil }
        return now().addingTimeInterval(Double(remainingMs) / 1000 / max(rate, 0.1))
    }

    /// Title line: the show for an episode, else the title.
    var heading: String { target?.showTitle ?? target?.title ?? "" }

    /// "S1 · E2 · Title" for an episode.
    var subheading: String? {
        guard let target, target.kind == .episode else { return nil }
        let se = "S\(target.season ?? 1) · E\(target.episode ?? 0)"
        return target.showTitle == nil ? se : "\(se) · \(target.title)"
    }

    // MARK: Start and stop

    /// Loads what to play, checks that the file opens and starts playing.
    func start() async {
        phase = .preparing
        ended = false
        upNextVisible = false
        upNextDismissed = false
        skipped = []
        let library = library
        let id = itemID
        let loaded: Result<(PlayTarget, PlayCheck), Error> = await Task.detached {
            Result {
                let t = try library.playTarget(itemID: id)
                return (t, library.checkPlay(t))
            }
        }.value
        switch loaded {
        case let .failure(error):
            phase = .failed(Self.describe(error))
        case let .success((target, check)):
            self.target = target
            durationMs = target.durationMs
            positionMs = target.startPositionMs
            handle(check, target: target)
        }
    }

    private func handle(_ check: PlayCheck, target: PlayTarget, refused: Bool = false) {
        switch check {
        case .ready:
            open(target)
        case let .passwordNeeded(sourceId, sourceName, username):
            phase = .needsPassword(PasswordRequest(
                sourceID: sourceId, sourceName: sourceName, username: username, refused: refused
            ))
        case let .unreachable(details):
            phase = .failed("The source «\(target.sourceName)» does not answer. Check that it is on and on this network. (\(details))")
        case let .notFound(details):
            phase = .failed("The file is no longer on «\(target.sourceName)». (\(details))")
        case let .failed(details):
            phase = .failed(details)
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
        switch result {
        case let .success(check):
            handle(check, target: target, refused: true)
        case let .failure(error):
            phase = .failed(Self.describe(error))
        }
    }

    private func open(_ target: PlayTarget) {
        do {
            let backend = try backend ?? makeBackend(target.uris)
            if self.backend == nil {
                self.backend = backend
                hubToken = backend.hub.add { [weak self] event, state in
                    Task { @MainActor in self?.apply(event, state) }
                }
            }
            try backend.open(OpenRequest(
                items: [MediaSource(uri: Self.mediaURI(target.uris), title: target.title)],
                index: 0, startPositionMs: target.startPositionMs, play: true
            ))
            for sub in target.subtitles {
                try? backend.addSidecarSubtitle(uri: sub.uri, title: sub.title, language: sub.language)
            }
            if subtitleDelayMs != 0 { try? backend.setSubtitleDelay(milliseconds: subtitleDelayMs) }
            lastSave = nil
            lastSavedPosition = target.startPositionMs
            phase = .playing
            showOSD()
            let library = library
            Task.detached(priority: .utility) { [weak self] in
                let previews = library.previews(for: target)
                await MainActor.run { self?.previews = previews }
            }
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    /// One URI for the engine: the file, or the parts of a split movie as
    /// one `edl://` timeline (LIB-020, ADR-0043).
    static func mediaURI(_ uris: [String]) -> String {
        guard uris.count > 1 else { return uris.first ?? "" }
        return "edl://" + uris.map { "%\($0.utf8.count)%\($0)" }.joined(separator: ";")
    }

    /// Saves the position and closes the engine. Safe to call twice.
    func stop() {
        guard backend != nil else { return }
        hideTask?.cancel()
        countdownTask?.cancel()
        // At the end the position was saved as watched already.
        if !ended { saveProgress(force: true) }
        if let token = hubToken { backend?.hub.remove(token) }
        hubToken = nil
        backend?.close()
        backend = nil
    }

    // MARK: Engine events

    func apply(_ event: EngineEvent, _ state: EngineState) {
        positionMs = state.positionMs
        if state.durationMs > 0 { durationMs = state.durationMs }
        bufferedMs = state.bufferedMs
        buffering = state.buffering
        rate = state.rate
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
        switch event {
        case .position:
            saveProgress(force: false)
            updateUpNext()
        case .ended:
            ended = true
            saveProgress(force: true, watched: true)
            if target?.next != nil, !upNextDismissed {
                playNext()
            } else {
                onClose?()
            }
        case let .error(error):
            lastError = Self.describe(error)
            if positionMs == 0, !playing { phase = .failed(Self.describe(error)) }
        default:
            break
        }
    }

    // MARK: Progress

    private func saveProgress(force: Bool, watched: Bool = false) {
        guard let target, phase == .playing || watched, durationMs > 0 || positionMs > 0 else { return }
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
        Task.detached(priority: .utility) {
            try? library.saveProgress(itemID: id, positionMs: position, durationMs: duration, watched: watched)
        }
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
                guard let self, self.playing, self.panel == nil, self.scrubMs == nil else { return }
                self.hideOSD()
            }
        }
    }

    // MARK: Remote

    func select() {
        guard phase == .playing else { return }
        if upNextVisible {
            playNext()
        } else if let scrub = scrubMs {
            commitScrub(scrub)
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
        if playing { try? backend.pause() } else { try? backend.play() }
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
            scrubMs = nil
            scrubRepeats = 0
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
        showOSD(autoHide: false)
    }

    private func commitScrub(_ position: UInt64) {
        try? backend?.seek(to: position)
        positionMs = position
        scrubMs = nil
        scrubRepeats = 0
        showOSD(autoHide: playing)
    }

    func skipSegment(_ segment: PlaySkipSegment? = nil) {
        guard let s = segment ?? activeSkip else { return }
        skipped.insert(s.startMs)
        try? backend?.seek(to: s.endMs)
        positionMs = s.endMs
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
        guard !upNextDismissed, !upNextVisible, let start = upNextStartMs, positionMs >= start, !ended else { return }
        upNextVisible = true
        upNextSeconds = Self.upNextCountdown
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                let done: Bool = await MainActor.run {
                    guard let self, self.upNextVisible else { return true }
                    if self.playing { self.upNextSeconds -= 1 }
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

    /// Saves this episode as watched and plays the next one.
    func playNext() {
        guard let next = target?.next else { return }
        countdownTask?.cancel()
        upNextVisible = false
        saveProgress(force: true, watched: true)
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
        case .Closed: "The player was closed."
        }
    }
}
