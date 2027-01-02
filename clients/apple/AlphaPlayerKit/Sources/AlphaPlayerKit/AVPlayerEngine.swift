// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-002: the core `PlayerEngine` contract (ADR-0017) on AVPlayer —
// MP4/MOV and HLS (server remux, Jellyfin) with native HDR10, HLG, Dolby
// Vision 5/8.1 and Match Content on Apple TV.

#if canImport(AVFoundation)
import AVFoundation
import CoreGraphics
import CoreMedia
import Dispatch
import Foundation
import PACore

/// How an `AVPlayerEngine` is set up.
public struct AVPlayerEngineConfiguration {
    /// How often `Position` is sent while playing; the contract asks for at
    /// least every 500 ms.
    public var positionInterval: TimeInterval
    /// No sound at all, whatever the volume (tests on shared simulators).
    public var muted: Bool
    /// AirPlay video: the stream itself goes to the receiver (Apple TV),
    /// not a mirror of the layer.
    public var allowsExternalPlayback: Bool
    /// Receives diagnostic lines (sidecar subtitles that failed to load,
    /// player errors) on the engine queue.
    public var log: ((String) -> Void)?

    public init(
        positionInterval: TimeInterval = 0.25,
        muted: Bool = false,
        allowsExternalPlayback: Bool = true,
        log: ((String) -> Void)? = nil
    ) {
        self.positionInterval = positionInterval
        self.muted = muted
        self.allowsExternalPlayback = allowsExternalPlayback
        self.log = log
    }
}

/// The AVPlayer engine (`EngineKind.avFoundation`): first in the Apple
/// Auto chain AVFoundation → own engine → libmpv (ADR-0003, ADR-0017). Core
/// `select_engine` picks it for MP4/MOV/HLS with Apple codecs.
///
/// How it maps the contract onto AVPlayer (ADR-0211):
///
/// - All state lives on one serial queue, as in `MPVEngine`. KVO, seek
///   completions and notifications hop onto it; stale callbacks of an
///   earlier item or seek are dropped by generation numbers.
/// - Every event goes through `engineStateApply`, so `state()` is the fold
///   of the events. `playing` follows the commands, not `AVPlayer.rate`.
/// - One `AVPlayerItem` at a time; the playlist, repeat and `Ended` are
///   handled here (`actionAtItemEnd = .pause`).
/// - Tracks: the audible and legible media selection groups of the asset
///   (HLS renditions, MP4 alternate groups); without a group, the player
///   item tracks. Ids are `a<n>`, `s<n>`, `x<n>` (sidecar files).
/// - Audio off (`setAudioTrack(nil)`) mutes the player.
/// - Sidecar subtitles (SRT, WebVTT) cannot be added to an AVPlayer item:
///   the engine parses them (`SidecarSubtitles`) and sends the text of the
///   active cue to `setSubtitleTextHandler`; the player UI draws it.
///   Embedded subtitles are drawn by `AVPlayerLayer`.
/// - Volume has no boost: above 100 % it is clamped (the contract allows it).
/// - Video goes to an `AVPlayerLayer` (`AVPlayerVideoView`), which also
///   gives picture in picture and AirPlay video for free.
public final class AVPlayerEngine: PlayerEngine, @unchecked Sendable {
    /// One `open`/`jump`/auto-advance in progress.
    private struct Load {
        var generation: Int
        var index: UInt32
        var play: Bool
        var startMs: UInt64
        /// The item reported `readyToPlay`; the start seek may still run.
        var ready = false
        /// Seek requested while loading.
        var pendingSeekMs: UInt64?
    }

    private enum Source {
        case option(AVMediaSelectionGroup, AVMediaSelectionOption)
        case itemTrack(AVPlayerItemTrack)
        case sidecar(Int)
    }

    private struct Listed {
        var track: Track
        var source: Source
    }

    /// The player, for the video layer, picture in picture and AirPlay only:
    /// commands must go through the engine, or `state()` drifts from what
    /// plays.
    public let player = AVPlayer()

    private let configuration: AVPlayerEngineConfiguration
    private let queue = DispatchQueue(label: "dev.projectalpha.player.avplayer", qos: .userInitiated)
    private let onQueue = DispatchSpecificKey<Bool>()
    private var folded = engineStateDefault()
    private var listener: EngineListener?
    private var items: [MediaSource] = []
    private var load: Load?
    private var loadGeneration = 0
    private var seekGeneration = 0
    private var seeking = false
    private var closed = false
    private var rate = 1.0
    private var audioOff = false
    private var audio: [Listed] = []
    private var subtitles: [Listed] = []
    private var sidecars: [SidecarSubtitles] = []
    private var activeSidecar: Int?
    private var subtitleDelayMs: Int64 = 0
    private var subtitleTextHandler: ((String?) -> Void)?
    private var shownSubtitleText: String?
    private var stalls: UInt32 = 0
    private var droppedFrames: UInt64 = 0
    private var lastPositionAt = Date.distantPast
    private var clockWatch = 0
    private var arrival = ArrivalWatch()
    private var timeObserver: Any?
    private var itemObservations: [NSKeyValueObservation] = []
    private var itemNotifications: [NSObjectProtocol] = []
    private var playerObservation: NSKeyValueObservation?

    public init(configuration: AVPlayerEngineConfiguration = AVPlayerEngineConfiguration()) {
        self.configuration = configuration
        queue.setSpecific(key: onQueue, value: true)
        player.actionAtItemEnd = .pause
        // The core picks the tracks (LIB-007), not the system criteria.
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.allowsExternalPlayback = configuration.allowsExternalPlayback
        player.isMuted = configuration.muted
        // Fine enough for sidecar cues; `Position` keeps its own interval.
        let tick = CMTime(seconds: min(configuration.positionInterval, 0.1), preferredTimescale: 1000)
        timeObserver = player.addPeriodicTimeObserver(forInterval: tick, queue: queue) { [weak self] _ in
            self?.tick()
        }
        playerObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            guard let self else { return }
            self.queue.async { [weak self] in self?.timeControlChanged() }
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        playerObservation?.invalidate()
        itemObservations.forEach { $0.invalidate() }
        itemNotifications.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: - Queue and events

    /// Runs `body` on the engine queue; inline if already there (listener
    /// callbacks may call back into the engine).
    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: onQueue) == true {
            return try body()
        }
        return try queue.sync(execute: body)
    }

    /// Applies `event` to the state and sends it. Engine queue only.
    private func emit(_ event: EngineEvent) {
        guard !closed else { return }
        folded = engineStateApply(state: folded, event: event)
        listener?.onEvent(event: event)
    }

    private var current: EngineState { folded }

    private func checkAlive() throws {
        if closed { throw EngineError.Closed }
    }

    /// The current item is loaded (not loading, not failed).
    private func checkLoaded() throws {
        try checkAlive()
        guard load == nil, current.loaded else {
            throw EngineError.InvalidState(details: load == nil ? "no item is open" : "the item is still loading")
        }
    }

    private func log(_ line: String) {
        configuration.log?(line)
    }

    // MARK: - Loading

    /// `file://` URLs, plain paths and `http(s)://` (server streams, the
    /// loopback `pa-proxy`).
    static func url(_ uri: String) -> URL? {
        if uri.contains("://") { return URL(string: uri) }
        return uri.isEmpty ? nil : URL(fileURLWithPath: uri)
    }

    private func startLoad(index: UInt32, startMs: UInt64, play: Bool) {
        stopObservingItem()
        seeking = false
        seekGeneration += 1
        loadGeneration += 1
        let generation = loadGeneration
        load = Load(generation: generation, index: index, play: play, startMs: startMs)
        audio = []
        subtitles = []
        sidecars = []
        activeSidecar = nil
        stalls = 0
        droppedFrames = 0
        showSubtitle(nil)
        emit(.loading(index: index))
        player.pause()
        let uri = items[Int(index)].uri
        guard let url = Self.url(uri) else {
            load = nil
            player.replaceCurrentItem(with: nil)
            emit(.error(error: .Source(details: "cannot open \(uri): not a URL")))
            return
        }
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(
            asset: asset,
            automaticallyLoadedAssetKeys: ["duration", "tracks", "availableMediaCharacteristicsWithMediaSelectionOptions"]
        )
        item.audioTimePitchAlgorithm = .timeDomain
        observe(item, generation: generation)
        player.replaceCurrentItem(with: item)
    }

    private func observe(_ item: AVPlayerItem, generation: Int) {
        itemObservations.append(item.observe(\.status, options: [.new]) { [weak self] _, _ in
            guard let self else { return }
            self.queue.async { [weak self] in self?.itemStatusChanged(generation) }
        })
        let center = NotificationCenter.default
        itemNotifications.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: nil) {
            [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in self?.playedToEnd(generation) }
        })
        itemNotifications.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: nil) {
            [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            guard let self else { return }
            self.queue.async { [weak self] in self?.failed(generation, error) }
        })
    }

    private func stopObservingItem() {
        itemObservations.forEach { $0.invalidate() }
        itemObservations = []
        itemNotifications.forEach { NotificationCenter.default.removeObserver($0) }
        itemNotifications = []
    }

    private func itemStatusChanged(_ generation: Int) {
        guard !closed, generation == loadGeneration, let item = player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            guard let pending = load, !pending.ready else { return }
            load?.ready = true
            let durationMs = Self.durationMs(item)
            let startMs = durationMs > 0 ? min(pending.startMs, durationMs) : pending.startMs
            guard startMs > 0 else {
                finishLoad(generation)
                return
            }
            player.seek(to: Self.time(startMs), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                guard let self else { return }
                self.queue.async { [weak self] in self?.finishLoad(generation) }
            }
        case .failed:
            failed(generation, item.error)
        default:
            break
        }
    }

    /// The item is ready and at its start position.
    private func finishLoad(_ generation: Int) {
        guard !closed, let pending = load, pending.generation == generation, let item = player.currentItem else { return }
        // HEVC marked `hev1`: AVPlayer is «ready», plays the sound and shows
        // nothing. That is a file it cannot open; Auto goes to the next engine.
        let pictures = item.tracks.compactMap(\.assetTrack).filter { $0.mediaType == .video }
        if !pictures.isEmpty, !pictures.contains(where: \.isPlayable) {
            player.replaceCurrentItem(with: nil)
            failed(generation, EngineError.Unsupported(details: "the system cannot show the picture of this file"))
            return
        }
        load = nil
        let durationMs = Self.durationMs(item)
        let size = Self.videoSize(item)
        readTracks(item)
        emit(.loaded(durationMs: durationMs, videoWidth: size?.width, videoHeight: size?.height))
        emit(.tracksChanged(audio: audio.map(\.track), subtitles: subtitles.map(\.track)))
        emit(.trackSelected(kind: .audio, id: selectedAudioID(item)))
        emit(.trackSelected(kind: .subtitle, id: selectedSubtitleID(item)))
        applyMute()
        sendPosition()
        if let seekMs = pending.pendingSeekMs {
            startSeek(seekMs)
        }
        if pending.play {
            runClock()
            emit(.playingChanged(playing: true))
        }
        arrival = ArrivalWatch()
        watchArrival(generation)
    }

    private func watchArrival(_ generation: Int) {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.closed, generation == self.loadGeneration, self.current.loaded,
                  let item = self.player.currentItem else { return }
            let waiting = self.current.playing && !self.player.isExternalPlaybackActive
                && self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            let end = item.loadedTimeRanges.reduce(0) { $0 + $1.timeRangeValue.duration.seconds }
            if self.arrival.lost(waiting: waiting, end: end, now: Date()) {
                self.failed(generation, URLError(.networkConnectionLost))
            } else {
                self.watchArrival(generation)
            }
        }
    }

    private func failed(_ generation: Int, _ error: Error?) {
        guard !closed, generation == loadGeneration else { return }
        let reason = error.map { ($0 as NSError).localizedDescription } ?? "unknown error"
        if let pending = load {
            load = nil
            let uri = items[Int(pending.index)].uri
            emit(.error(error: .Source(details: "cannot open \(uri): \(reason)")))
        } else if current.loaded {
            player.pause()
            emit(.error(error: Self.lostSource(error) ? .Source(details: reason) : .Decoder(details: reason)))
        }
        log("AVPlayer: \(reason)")
    }

    /// Whether the network or the server took the file away, and not the file
    /// itself is bad: such a film goes on when its source is back (BUG-808).
    static func lostSource(_ error: Error?) -> Bool {
        var next = error as NSError?
        for _ in 0..<5 {
            guard let error = next else { return false }
            if error.domain == NSURLErrorDomain { return true }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    // MARK: - Playback

    private func playedToEnd(_ generation: Int) {
        guard !closed, generation == loadGeneration, load == nil, current.loaded, current.playing else { return }
        itemEnded()
    }

    private func itemEnded() {
        let state = current
        let isLast = Int(state.playlistIndex) + 1 >= items.count
        switch (state.repeat, isLast) {
        case (.one, _):
            startSeek(0)
            runClock()
        case (.off, true):
            player.pause()
            emit(.position(positionMs: state.durationMs, bufferedMs: state.durationMs))
            emit(.ended)
        case (.all, true):
            startLoad(index: 0, startMs: 0, play: true)
        case (_, false):
            startLoad(index: state.playlistIndex + 1, startMs: 0, play: true)
        }
    }

    private func startSeek(_ positionMs: UInt64) {
        let state = current
        let target = state.durationMs > 0 ? min(positionMs, state.durationMs) : positionMs
        seeking = true
        seekGeneration += 1
        let seekID = seekGeneration
        let generation = loadGeneration
        player.seek(to: Self.time(target), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, !self.closed, seekID == self.seekGeneration, generation == self.loadGeneration else { return }
                self.seeking = false
                self.sendPosition()
                self.updateSubtitleText()
            }
        }
        let buffered = state.durationMs > 0 ? min(max(target, state.bufferedMs), state.durationMs) : max(target, state.bufferedMs)
        emit(.position(positionMs: target, bufferedMs: buffered))
    }

    /// Plays at `rate`. After quick changes of the speed AVPlayer now and then
    /// says «playing» with its clock at a stop, and only a pause gets it going
    /// again (BUG-300): that is looked for a little later.
    private func runClock() {
        player.rate = Float(rate)
        clockWatch += 1
        watchClock(clockWatch, after: 2)
    }

    /// The wait doubles: an AirPlay speaker may take seconds to start, and a
    /// pause in the middle of that begins it anew.
    private func watchClock(_ watch: Int, after seconds: Double) {
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, !self.closed, watch == self.clockWatch, self.load == nil, self.current.playing,
                  let timebase = self.player.currentItem?.timebase, CMTimebaseGetRate(timebase) == 0 else { return }
            switch self.player.timeControlStatus {
            case .waitingToPlayAtSpecifiedRate:
                self.watchClock(watch, after: seconds)
            case .playing where seconds < 10:
                if !self.seeking, !self.player.isExternalPlaybackActive {
                    self.player.rate = 0
                    self.player.rate = Float(self.rate)
                }
                self.watchClock(watch, after: seconds * 2)
            default:
                break
            }
        }
    }

    /// Current playback time in ms, clamped to the duration.
    private func positionMs() -> UInt64 {
        let position = AVPlaybackRules.milliseconds(CMTimeGetSeconds(player.currentTime()))
        let duration = current.durationMs
        return duration > 0 ? min(position, duration) : position
    }

    /// Sends the position AVPlayer reports now. Only for a loaded item.
    private func sendPosition() {
        let state = current
        guard state.loaded, let item = player.currentItem else { return }
        let position = positionMs()
        let ranges = item.loadedTimeRanges.map { value -> (startMs: UInt64, endMs: UInt64) in
            let range = value.timeRangeValue
            return (AVPlaybackRules.milliseconds(CMTimeGetSeconds(range.start)),
                    AVPlaybackRules.milliseconds(CMTimeGetSeconds(CMTimeRangeGetEnd(range))))
        }
        let buffered = AVPlaybackRules.bufferedEnd(positionMs: position, ranges: ranges, durationMs: state.durationMs)
        lastPositionAt = Date()
        emit(.position(positionMs: position, bufferedMs: buffered))
    }

    /// Periodic time observer (engine queue).
    private func tick() {
        guard !closed, load == nil, current.loaded else { return }
        updateSubtitleText()
        guard !seeking, current.playing,
              Date().timeIntervalSince(lastPositionAt) >= configuration.positionInterval * 0.9
        else { return }
        sendPosition()
    }

    private func timeControlChanged() {
        guard !closed, load == nil, current.loaded else { return }
        let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            && player.reasonForWaitingToPlay == .toMinimizeStalls
        guard waiting != current.buffering else { return }
        if waiting { stalls += 1 }
        emit(.bufferingChanged(buffering: waiting))
    }

    // MARK: - Tracks

    private func readTracks(_ item: AVPlayerItem) {
        let asset = item.asset
        audio = []
        subtitles = []
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .audible), !group.options.isEmpty {
            for (i, option) in group.options.enumerated() {
                audio.append(Listed(track: Self.track(option, group, id: .audio(i)), source: .option(group, option)))
            }
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
                ?? group.defaultOption ?? group.options[0]
            item.select(selected, in: group)
        } else {
            let tracks = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
            for (i, track) in tracks.enumerated() {
                audio.append(Listed(track: Self.track(track, id: .audio(i)), source: .itemTrack(track)))
            }
            // Without a selection group AVPlayer would mix every enabled
            // track: keep the container default (or the first) only.
            let chosen = tracks.first { $0.assetTrack?.isEnabled == true } ?? tracks.first
            for track in tracks { track.isEnabled = track === chosen }
        }
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .legible), !group.options.isEmpty {
            for (i, option) in group.options.enumerated() {
                subtitles.append(Listed(track: Self.track(option, group, id: .subtitle(i)), source: .option(group, option)))
            }
            // Subtitles start off; the core turns them on (LIB-007).
            if group.allowsEmptySelection {
                item.select(nil, in: group)
            }
        } else {
            let tracks = item.tracks.filter {
                guard let type = $0.assetTrack?.mediaType else { return false }
                return type == .subtitle || type == .closedCaption || type == .text
            }
            for (i, track) in tracks.enumerated() {
                subtitles.append(Listed(track: Self.track(track, id: .subtitle(i)), source: .itemTrack(track)))
                track.isEnabled = false
            }
        }
    }

    private func selectedAudioID(_ item: AVPlayerItem) -> String? {
        if audioOff { return nil }
        return audio.first { isSelected($0.source, item) }?.track.id
    }

    private func selectedSubtitleID(_ item: AVPlayerItem) -> String? {
        if let activeSidecar { return AVTrackID.sidecar(activeSidecar).string }
        return subtitles.first { isSelected($0.source, item) }?.track.id
    }

    private func isSelected(_ source: Source, _ item: AVPlayerItem) -> Bool {
        switch source {
        case let .option(group, option):
            return item.currentMediaSelection.selectedMediaOption(in: group) == option
        case let .itemTrack(track):
            return track.isEnabled
        case let .sidecar(index):
            return activeSidecar == index
        }
    }

    /// Turns `chosen` on and every other track of `list` off; `nil` turns
    /// all of them off (where the asset allows it).
    private func apply(_ chosen: Listed?, among list: [Listed], _ item: AVPlayerItem) {
        if let chosen, case let .option(group, option) = chosen.source {
            item.select(option, in: group)
            return
        }
        for listed in list {
            switch listed.source {
            case let .option(group, _):
                if chosen == nil, group.allowsEmptySelection { item.select(nil, in: group) }
            case let .itemTrack(track):
                if let chosen, case let .itemTrack(on) = chosen.source {
                    track.isEnabled = track === on
                } else {
                    track.isEnabled = false
                }
            case .sidecar:
                break
            }
        }
    }

    private func select(_ kind: TrackKind, _ id: String?) throws {
        try checkLoaded()
        guard let item = player.currentItem else { throw EngineError.InvalidState(details: "no item is open") }
        let list = kind == .audio ? audio : subtitles
        let chosen = try id.map { id -> Listed in
            guard let listed = list.first(where: { $0.track.id == id }) else {
                throw EngineError.InvalidArgument(details: "unknown \(kind) track \(id)")
            }
            return listed
        }
        switch kind {
        case .audio:
            if let chosen { apply(chosen, among: list, item) }
            audioOff = chosen == nil
            applyMute()
        case .subtitle:
            if let chosen, case let .sidecar(index) = chosen.source {
                apply(nil, among: list, item)
                activeSidecar = index
            } else {
                apply(chosen, among: list, item)
                activeSidecar = nil
            }
            updateSubtitleText()
        }
        emit(.trackSelected(kind: kind, id: id))
    }

    private func applyMute() {
        player.isMuted = configuration.muted || audioOff
    }

    private static func track(_ option: AVMediaSelectionOption, _ group: AVMediaSelectionGroup, id: AVTrackID) -> Track {
        let codec = option.mediaSubTypes.lazy.compactMap { AVMediaNames.codec(fourCC: AVMediaNames.fourCC($0.uint32Value)) }.first
        return Track(
            id: id.string,
            title: option.displayName.isEmpty ? nil : option.displayName,
            language: option.extendedLanguageTag ?? option.locale?.identifier,
            codec: codec,
            channels: nil,
            external: false,
            default: group.defaultOption == option,
            forced: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        )
    }

    private static func track(_ itemTrack: AVPlayerItemTrack, id: AVTrackID) -> Track {
        let asset = itemTrack.assetTrack
        let format = asset.flatMap(formatDescription)
        var channels: UInt32?
        if let format, CMFormatDescriptionGetMediaType(format) == kCMMediaType_Audio,
           let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format), basic.pointee.mChannelsPerFrame > 0 {
            channels = basic.pointee.mChannelsPerFrame
        }
        return Track(
            id: id.string,
            title: nil,
            language: asset?.extendedLanguageTag ?? asset?.languageCode,
            codec: format.flatMap { AVMediaNames.codec(fourCC: AVMediaNames.fourCC(CMFormatDescriptionGetMediaSubType($0))) },
            channels: channels,
            external: false,
            default: asset?.isEnabled ?? false,
            forced: false
        )
    }

    // MARK: - Sidecar subtitles

    private func addSidecar(_ parsed: SidecarSubtitles, title: String?, language: String?, select: Bool) {
        let index = sidecars.count
        sidecars.append(parsed)
        let track = Track(
            id: AVTrackID.sidecar(index).string,
            title: title,
            language: language,
            codec: parsed.codecName,
            channels: nil,
            external: true,
            default: false,
            forced: false
        )
        subtitles.append(Listed(track: track, source: .sidecar(index)))
        emit(.tracksChanged(audio: audio.map(\.track), subtitles: subtitles.map(\.track)))
        if select {
            try? self.select(.subtitle, track.id)
        }
    }

    /// Reads a sidecar file: local files at once, remote ones (the loopback
    /// proxy, a media server) in the background; `completion` runs on the
    /// engine queue with the parsed file, or throws.
    private func loadSidecar(_ uri: String, completion: @escaping (Result<SidecarSubtitles, EngineError>) -> Void) throws {
        guard let url = Self.url(uri) else {
            throw EngineError.InvalidArgument(details: "not a URL: \(uri)")
        }
        func parse(_ data: Data) -> Result<SidecarSubtitles, EngineError> {
            do {
                return .success(try SidecarSubtitles.parse(data: data))
            } catch SidecarSubtitleError.unsupportedFormat(let format) {
                return .failure(.Unsupported(details: "\(format) subtitles in AVPlayer: \(uri)"))
            } catch {
                return .failure(.Source(details: "no subtitles in \(uri)"))
            }
        }
        if url.isFileURL {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw EngineError.Source(details: "cannot load \(uri): \((error as NSError).localizedDescription)")
            }
            let result = parse(data)
            if case let .failure(error) = result { throw error }
            completion(result)
            return
        }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            let result: Result<SidecarSubtitles, EngineError> = data.map(parse)
                ?? .failure(.Source(details: "cannot load \(uri): \(error.map { ($0 as NSError).localizedDescription } ?? "no data")"))
            self?.queue.async { completion(result) }
        }.resume()
    }

    private func addExternal(uri: String, title: String?, language: String?, select: Bool) throws {
        try checkLoaded()
        guard !uri.isEmpty else {
            throw EngineError.InvalidArgument(details: "empty subtitle uri")
        }
        let generation = loadGeneration
        try loadSidecar(uri) { [weak self] result in
            guard let self, !self.closed, generation == self.loadGeneration, self.load == nil else { return }
            switch result {
            case let .success(parsed):
                self.addSidecar(parsed, title: title, language: language, select: select)
            case let .failure(error):
                self.log("sidecar subtitles: \(error)")
            }
        }
    }

    /// Sends the text of the active sidecar cue when it changes.
    private func updateSubtitleText() {
        guard let activeSidecar, activeSidecar < sidecars.count, current.loaded else {
            showSubtitle(nil)
            return
        }
        let at = Int64(clamping: positionMs()) - subtitleDelayMs
        showSubtitle(at < 0 ? nil : sidecars[activeSidecar].text(atMs: UInt64(at)))
    }

    private func showSubtitle(_ text: String?) {
        guard text != shownSubtitleText else { return }
        shownSubtitleText = text
        subtitleTextHandler?(text)
    }

    // MARK: - Helpers

    private static func time(_ ms: UInt64) -> CMTime {
        CMTime(value: CMTimeValue(clamping: ms), timescale: 1000)
    }

    /// 0 for live streams (indefinite duration).
    private static func durationMs(_ item: AVPlayerItem) -> UInt64 {
        let duration = item.duration
        guard duration.isNumeric else { return 0 }
        return AVPlaybackRules.milliseconds(CMTimeGetSeconds(duration))
    }

    private static func videoSize(_ item: AVPlayerItem) -> (width: UInt32, height: UInt32)? {
        var size = item.presentationSize
        if size.width < 1 || size.height < 1,
           let track = item.asset.tracks(withMediaType: .video).first {
            let rect = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
            size = CGSize(width: abs(rect.width), height: abs(rect.height))
        }
        guard size.width >= 1, size.height >= 1 else { return nil }
        return (UInt32(size.width.rounded()), UInt32(size.height.rounded()))
    }

    private static func formatDescription(_ track: AVAssetTrack) -> CMFormatDescription? {
        guard let first = track.formatDescriptions.first else { return nil }
        // formatDescriptions holds CMFormatDescription objects.
        return (first as! CMFormatDescription) // swiftlint:disable:this force_cast
    }

    private func enabledTrack(_ item: AVPlayerItem, _ type: AVMediaType) -> AVAssetTrack? {
        item.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == type }?.assetTrack
            ?? item.asset.tracks(withMediaType: type).first
    }

    /// Dynamic range and Dolby Vision profile of a video format description.
    private static func dynamicRange(_ format: CMFormatDescription) -> (DynamicRange, UInt8?) {
        let fourCC = AVMediaNames.fourCC(CMFormatDescriptionGetMediaSubType(format))
        let transferValue = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction)
        var transfer = VideoTransfer.sdr
        if let value = transferValue as? String {
            if value == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) {
                transfer = .pq
            } else if value == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) {
                transfer = .hlg
            }
        }
        var dolbyVision: DolbyVisionConfiguration?
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
        if let atoms = atoms as? [String: Any] {
            for key in ["dvcC", "dvvC", "dvwC"] {
                if let data = atoms[key] as? Data, let config = DolbyVisionConfiguration(record: [UInt8](data)) {
                    dolbyVision = config
                    break
                }
            }
        }
        let range = AVDynamicRange.classify(
            transfer: transfer, dolbyVision: dolbyVision, dolbyVisionSampleEntry: AVMediaNames.isDolbyVision(fourCC: fourCC)
        )
        let isDolbyVision = range == .dolbyVision5 || range == .dolbyVision7 || range == .dolbyVision8
        return (range, isDolbyVision ? dolbyVision?.profile : nil)
    }

    // MARK: - PlayerEngine

    public func kind() -> EngineKind {
        .avFoundation
    }

    public func setListener(listener: EngineListener?) {
        sync { self.listener = listener }
    }

    public func state() -> EngineState {
        sync { folded }
    }

    public func openMedia(request: OpenRequest) throws {
        try sync {
            try checkAlive()
            guard Int(request.index) < request.items.count else {
                throw EngineError.InvalidArgument(details: "index outside the playlist")
            }
            items = request.items
            startLoad(index: request.index, startMs: request.startPositionMs, play: request.play)
        }
    }

    public func play() throws {
        try sync {
            try checkAlive()
            if load != nil {
                load?.play = true
                return
            }
            try checkLoaded()
            let state = current
            // Paused on the last frame without `Ended` (a seek to the end):
            // playing ends the item at once, as AVPlayer would not move.
            let atEnd = !state.completed && state.durationMs > 0 && positionMs() + 50 >= state.durationMs
            if state.completed {
                startSeek(0)
            }
            runClock()
            if !state.playing {
                emit(.playingChanged(playing: true))
            }
            if atEnd {
                itemEnded()
            }
        }
    }

    public func pause() throws {
        try sync {
            try checkAlive()
            if load != nil {
                load?.play = false
                return
            }
            try checkLoaded()
            player.pause()
            if !seeking {
                sendPosition()
            }
            if current.playing {
                emit(.playingChanged(playing: false))
            }
        }
    }

    public func seek(positionMs: UInt64) throws {
        try sync {
            try checkAlive()
            if load != nil {
                load?.pendingSeekMs = positionMs
                return
            }
            try checkLoaded()
            startSeek(positionMs)
        }
    }

    public func setRate(rate: Double) throws {
        try sync {
            try checkAlive()
            try AVPlaybackRules.checkRate(rate)
            // Position at the old rate, so time measured from here is exact.
            if load == nil, current.loaded, !seeking {
                sendPosition()
            }
            self.rate = rate
            if load == nil, current.playing {
                runClock()
            }
            emit(.rateChanged(rate: rate))
        }
    }

    public func setVolume(volume: Double) throws {
        try sync {
            try checkAlive()
            let applied = try AVPlaybackRules.appliedVolume(volume)
            player.volume = Float(applied / 100)
            emit(.volumeChanged(volume: applied))
        }
    }

    public func setRepeat(repeat: RepeatMode) throws {
        try sync {
            try checkAlive()
            emit(.repeatChanged(repeat: `repeat`))
        }
    }

    public func jump(index: UInt32) throws {
        try sync {
            try checkAlive()
            guard !items.isEmpty else {
                throw EngineError.InvalidState(details: "no playlist")
            }
            guard Int(index) < items.count else {
                throw EngineError.InvalidArgument(details: "index outside the playlist")
            }
            let play = load?.play ?? current.playing
            startLoad(index: index, startMs: 0, play: play)
        }
    }

    public func setAudioTrack(id: String?) throws {
        try sync { try select(.audio, id) }
    }

    public func setSubtitleTrack(id: String?) throws {
        try sync { try select(.subtitle, id) }
    }

    /// Loads an SRT or WebVTT file and selects it. ASS/SSA is
    /// `Unsupported` (libmpv draws it). A remote file arrives a moment
    /// later; if it fails then, the engine logs it and sends nothing.
    public func addExternalSubtitle(uri: String, title: String?) throws {
        try sync { try addExternal(uri: uri, title: title, language: nil, select: true) }
    }

    /// Loads a sidecar subtitle (PLAY-007) without selecting it.
    public func addSidecarSubtitle(uri: String, title: String, language: String?) throws {
        try sync { try addExternal(uri: uri, title: title, language: language, select: false) }
    }

    /// Receives the text of the active sidecar cue (`nil`: nothing to show)
    /// on the engine queue, whenever it changes. Embedded subtitles are
    /// drawn by `AVPlayerLayer` and do not come here.
    public func setSubtitleTextHandler(_ handler: ((String?) -> Void)?) {
        sync {
            subtitleTextHandler = handler
            handler?(shownSubtitleText)
        }
    }

    /// Shifts sidecar subtitles (PLAY-007): positive shows them later.
    /// Embedded subtitles keep the timing of the stream.
    public func setSubtitleDelay(milliseconds: Int64) {
        sync {
            subtitleDelayMs = milliseconds
            updateSubtitleText()
        }
    }

    public func stats() throws -> PlaybackStats {
        try sync {
            try checkLoaded()
            guard let item = player.currentItem else { throw EngineError.InvalidState(details: "no item is open") }
            let video = enabledTrack(item, .video)
            let sound = audioOff ? nil : enabledTrack(item, .audio)
            let videoFormat = video.flatMap(Self.formatDescription)
            let audioFormat = sound.flatMap(Self.formatDescription)
            let codecOf = { (format: CMFormatDescription?) -> String? in
                format.flatMap { AVMediaNames.codec(fourCC: AVMediaNames.fourCC(CMFormatDescriptionGetMediaSubType($0))) }
            }
            var audioCodec = codecOf(audioFormat)
            if audioCodec == nil, !audioOff, let id = selectedAudioID(item),
               let listed = audio.first(where: { $0.track.id == id }) {
                audioCodec = listed.track.codec
            }
            var basic: AudioStreamBasicDescription?
            if let audioFormat, let pointer = CMAudioFormatDescriptionGetStreamBasicDescription(audioFormat) {
                basic = pointer.pointee
            }
            let events = item.accessLog()?.events ?? []
            let dropped = events.reduce(0) { $0 + max($1.numberOfDroppedVideoFrames, 0) }
            droppedFrames = max(droppedFrames, UInt64(dropped))
            var bitrate = events.last.map(\.indicatedBitrate).flatMap { $0 > 0 ? UInt64($0) : nil }
            if bitrate == nil {
                let rates = [video, sound].compactMap { $0?.estimatedDataRate }.filter { $0 > 0 }
                bitrate = rates.isEmpty ? nil : UInt64(rates.reduce(0, +))
            }
            let size = Self.videoSize(item)
            let fps = video.map { Double($0.nominalFrameRate) }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let range = videoFormat.map(Self.dynamicRange)
            let uri = items.indices.contains(Int(current.playlistIndex)) ? items[Int(current.playlistIndex)].uri : ""
            let videoCodec = codecOf(videoFormat)
            let facts = videoFormat.map { VideoFormatFacts.read($0, codec: videoCodec) }
            let hdr = range.map { $0.0 != .sdr } ?? false
            let local = Self.url(uri)?.isFileURL == true
            // Reading speed of HTTP and HLS; nothing for bytes from the core.
            let speed: UInt64? = local ? nil : events.last.map(\.observedBitrate).flatMap { $0.isFinite && $0 > 0 ? UInt64($0) : nil }
            let source: SourceKind = local ? .local : (item.duration.isIndefinite ? .live : .network)
            let ahead = item.preferredForwardBufferDuration
            return PlaybackStats(
                videoCodec: videoCodec,
                audioCodec: audioCodec,
                hwDecoding: true,
                audioPassthrough: nil,
                droppedFrames: droppedFrames,
                bitrateBps: bitrate,
                bufferedMs: current.bufferedMs,
                engine: "AVPlayer",
                container: AVMediaNames.container(uri: uri),
                videoProfile: facts?.profile,
                videoWidth: size?.width,
                videoHeight: size?.height,
                videoFps: fps,
                videoBitDepth: facts?.bitDepth,
                dynamicRange: range?.0,
                maxCll: hdr ? facts?.maxCLL : nil,
                maxFall: hdr ? facts?.maxFALL : nil,
                dvProfile: range?.1,
                hwDecoder: "videotoolbox",
                audioChannels: basic.map(\.mChannelsPerFrame).flatMap { $0 > 0 ? $0 : nil },
                audioOutputChannels: sound == nil ? nil : VideoFormatFacts.outputChannels,
                audioSampleRate: basic.map(\.mSampleRate).flatMap { $0 > 0 ? UInt32($0) : nil },
                source: source,
                networkBps: speed,
                bufferTargetMs: ahead > 0 ? UInt64(ahead * 1000) : nil,
                stalls: stalls
            ).withDisplay(systemToneMaps: true)
        }
    }

    public func closeEngine() throws {
        sync {
            guard !closed else { return }
            load = nil
            loadGeneration += 1
            seekGeneration += 1
            stopObservingItem()
            player.pause()
            player.replaceCurrentItem(with: nil)
            showSubtitle(nil)
            emit(.closed)
            closed = true
            listener = nil
            subtitleTextHandler = nil
        }
    }

    // MARK: - Test and integration hooks

    /// Waits until pending opens and seeks have finished (or `timeout`
    /// passed), then sends a fresh `Position` if playing. For contract
    /// harnesses and UI tests; never call it from a listener.
    @discardableResult
    public func settle(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var settled = false
        while true {
            settled = queue.sync { closed || (load == nil && !seeking) }
            if settled || Date() >= deadline { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        queue.sync {
            let state = current
            if !closed, load == nil, !seeking, state.loaded, state.playing {
                sendPosition()
            }
        }
        return settled
    }

    /// The playback clock in ms, read without sending an event; `nil`
    /// while nothing is loaded.
    public var playbackClockMs: Double? {
        sync {
            guard !closed, player.currentItem != nil, current.loaded else { return nil }
            let seconds = CMTimeGetSeconds(player.currentTime())
            return seconds.isFinite ? seconds * 1000 : nil
        }
    }

    /// The asset of the current item, for display criteria (Match Content)
    /// and picture in picture; `nil` before `open`.
    public var currentAsset: AVAsset? {
        player.currentItem?.asset
    }
}
#endif
