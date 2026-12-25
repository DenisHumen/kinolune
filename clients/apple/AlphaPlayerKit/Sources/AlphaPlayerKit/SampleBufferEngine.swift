// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: our own Apple engine behind the core `PlayerEngine` contract
// (ADR-0017): FFmpeg reads the file, VideoToolbox decodes, the picture goes to
// an AVSampleBufferDisplayLayer and the sound to an
// AVSampleBufferAudioRenderer, both on one AVSampleBufferRenderSynchronizer.

#if canImport(AVFoundation)
import AVFoundation
import CoreMedia
import Dispatch
import Foundation
import PACore
import PAFFmpeg

/// The sound objects of a track (Dolby Atmos, DTS:X) on the way out.
public enum SoundObjects: Equatable, Sendable {
    /// The receiver gets them.
    case kept
    /// Decoding dropped them; the channels are all there.
    case lost(format: String, channels: Int)
}

/// How a `SampleBufferEngine` is set up.
public struct SampleBufferEngineConfiguration {
    /// How often `Position` is sent while playing (the contract: at least
    /// every 500 ms).
    public var positionInterval: TimeInterval
    /// No sound at all, whatever the volume (tests).
    public var muted: Bool
    /// Dolby Atmos (E-AC-3 JOC) goes to the system compressed, so a receiver
    /// or AirPods get the objects; otherwise it is decoded to PCM.
    public var atmosPassthrough: Bool
    /// Files of the core are read without HTTP (ADR-0221).
    public var resolver: ByteSourceResolver
    /// Diagnostic lines, on the engine queue.
    public var log: ((String) -> Void)?

    public init(
        positionInterval: TimeInterval = 0.25,
        muted: Bool = false,
        atmosPassthrough: Bool = true,
        resolver: ByteSourceResolver = .core,
        log: ((String) -> Void)? = nil
    ) {
        self.positionInterval = positionInterval
        self.muted = muted
        self.atmosPassthrough = atmosPassthrough
        self.resolver = resolver
        self.log = log
    }
}

/// The own engine (`EngineKind.videoToolbox`): MKV, TS and everything else
/// AVPlayer does not open, with the decoding, HDR10, HLG and Dolby Vision of
/// the system (ADR-0254). What the chip cannot decode, FFmpeg does.
///
/// - All state lives on one serial queue, as in the other engines; the
///   demuxer has a thread and each renderer a queue. Their callbacks carry
///   the serial of the restart they belong to, and older ones are dropped.
/// - `open`, `seek` and a change of the audio track restart the pipeline at
///   a position; it plays when both renderers have enough to start.
/// - Plain text subtitles, embedded and sidecar, come to
///   `setSubtitleTextHandler`; the player UI draws them. ASS, PGS and VobSub
///   are drawn here, on a layer over the film (`SubtitleOverlay`).
public final class SampleBufferEngine: PlayerEngine, @unchecked Sendable {
    /// One `open`/`jump`/auto-advance in progress.
    private struct Load {
        var index: UInt32
        var play: Bool
        var startMs: UInt64
        var pendingSeekMs: UInt64?
    }

    private enum Source: Equatable {
        case stream(Int32)
        case sidecar(Int)
    }

    enum Sidecar {
        case text(SidecarSubtitles)
        /// An ASS or SSA file in UTF-8.
        case styled(Data)
    }

    private struct Listed {
        var track: Track
        var source: Source
    }

    /// Show it in a view (`SampleBufferVideoView`) or hand it to picture in
    /// picture. Commands go through the engine only.
    public let displayLayer = AVSampleBufferDisplayLayer()

    /// The drawn subtitles, for the view.
    let subtitles = SubtitleOverlay()

    private let configuration: SampleBufferEngineConfiguration
    private let queue = DispatchQueue(label: "dev.projectalpha.player.samplebuffer", qos: .userInitiated)
    private let onQueue = DispatchSpecificKey<Bool>()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let audioRenderer = AVSampleBufferAudioRenderer()

    private var folded = engineStateDefault()
    private var listener: EngineListener?
    private var items: [MediaSource] = []
    private var closed = false
    private var rate = 1.0
    private var load: Load?
    private var loadGeneration = 0
    private var demuxer: SampleBufferDemuxer?
    private var video: VideoFeeder?
    private var audio: AudioFeeder?
    private var videoInfo: PAFFStream?
    private var serial = 0
    private var primedVideo = false
    private var primedAudio = false
    /// A restart is under way: the clock stands at its target.
    private var seeking = false
    private var forceSoftware = false
    private var refusedPassthrough = false
    private var videoSuspended = false
    private var audioOff = false
    private var audioTracks: [Listed] = []
    private var subtitleTracks: [Listed] = []
    private var selectedAudio: Int32?
    private var selectedSubtitle: Source?
    private var sidecars: [Sidecar] = []
    /// The chosen subtitles are drawn on `subtitles`.
    private var drawsSubtitles = false
    private var subtitleDelayMs: Int64 = 0
    private var subtitleTextHandler: ((String?) -> Void)?
    private var shownSubtitleText: String?
    private var videoChanged: (() -> Void)?
    private var stalls: UInt32 = 0
    private let dropped = DroppedFrames()
    private var lastPositionAt = Date.distantPast
    private var timer: DispatchSourceTimer?

    public init(configuration: SampleBufferEngineConfiguration = SampleBufferEngineConfiguration()) {
        self.configuration = configuration
        queue.setSpecific(key: onQueue, value: true)
        displayLayer.videoGravity = .resizeAspect
        // The engine decides itself when there is enough to start.
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.addRenderer(displayLayer)
        synchronizer.addRenderer(audioRenderer)
        audioRenderer.audioTimePitchAlgorithm = .timeDomain
        audioRenderer.isMuted = configuration.muted
        let timer = DispatchSource.makeTimerSource(queue: queue)
        schedule(timer, every: Self.tickInterval)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private static let tickInterval = 0.05

    private func schedule(_ timer: DispatchSourceTimer?, every interval: TimeInterval) {
        timer?.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(interval * 200)))
    }

    deinit {
        timer?.cancel()
        synchronizer.setRate(0, time: .invalid)
        video?.stop()
        audio?.stop()
        demuxer?.close()
    }

    // MARK: - Queue and events

    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: onQueue) == true {
            return try body()
        }
        return try queue.sync(execute: body)
    }

    private func emit(_ event: EngineEvent) {
        guard !closed else { return }
        folded = engineStateApply(state: folded, event: event)
        listener?.onEvent(event: event)
    }

    private func checkAlive() throws {
        if closed { throw EngineError.Closed }
    }

    private func checkLoaded() throws {
        try checkAlive()
        guard load == nil, folded.loaded else {
            throw EngineError.InvalidState(details: load == nil ? "no item is open" : "the item is still loading")
        }
    }

    private func log(_ line: String) {
        configuration.log?(line)
    }

    // MARK: - Loading

    private func tearDown() {
        synchronizer.setRate(0, time: .invalid)
        // Callbacks of the old item die with its generation.
        loadGeneration += 1
        video?.stop()
        audio?.stop()
        video = nil
        audio = nil
        videoInfo = nil
        demuxer?.close()
        demuxer = nil
        seeking = false
    }

    private func startLoad(index: UInt32, startMs: UInt64, play: Bool) {
        tearDown()
        load = Load(index: index, play: play, startMs: startMs)
        audioTracks = []
        subtitleTracks = []
        sidecars = []
        selectedAudio = nil
        selectedSubtitle = nil
        drawSubtitles(with: nil)
        forceSoftware = false
        refusedPassthrough = false
        stalls = 0
        showSubtitle(nil)
        emit(.loading(index: index))
        let generation = loadGeneration
        dropped.begin(item: generation, of: displayLayer)
        let uri = items[Int(index)].uri
        guard !uri.isEmpty else {
            loadFailed("not a URL")
            return
        }
        let demuxer = SampleBufferDemuxer(uri: uri, resolver: configuration.resolver) { [weak self] event in
            self?.queue.async { [weak self] in self?.demuxerEvent(event, generation) }
        }
        self.demuxer = demuxer
        demuxer.start()
    }

    private func demuxerEvent(_ event: SampleBufferDemuxer.Event, _ generation: Int) {
        guard !closed, generation == loadGeneration else { return }
        switch event {
        case .opened: opened()
        case let .failed(reason): loadFailed(reason)
        case .data:
            video?.wake()
            audio?.wake()
        case .cues: updateSubtitleText()
        }
    }

    private func loadFailed(_ reason: String) {
        guard let pending = load else { return }
        load = nil
        tearDown()
        let uri = items[Int(pending.index)].uri
        emit(.error(error: .Source(details: "cannot open \(uri): \(reason)")))
    }

    /// The headers are read: choose the streams and fill the renderers.
    private func opened() {
        guard let demuxer, let pending = load else { return }
        let streams = demuxer.streams
        let videos = streams.filter { $0.kind == PAFF_VIDEO && !$0.attached_picture && !$0.is_enhancement }
        videoInfo = videos.first { $0.is_default } ?? videos.first
        if let info = videoInfo, let reason = SampleBufferFormats.unshown(info) {
            loadFailed(reason)
            return
        }
        for stream in streams where stream.kind == PAFF_AUDIO {
            audioTracks.append(Listed(track: Self.track(stream, id: .audio(audioTracks.count)), source: .stream(stream.index)))
            if stream.is_default, selectedAudio == nil { selectedAudio = stream.index }
        }
        if selectedAudio == nil, case let .stream(index)? = audioTracks.first?.source { selectedAudio = index }
        for stream in streams where stream.kind == PAFF_SUBTITLE {
            subtitleTracks.append(Listed(track: Self.track(stream, id: .subtitle(subtitleTracks.count)), source: .stream(stream.index)))
        }
        guard videoInfo != nil || selectedAudio != nil else {
            loadFailed("no video or audio in the file")
            return
        }
        let duration = demuxer.durationUs
        let start = Int64(clamping: pending.startMs) * 1000
        restart(at: duration > 0 ? min(start, duration) : start)
    }

    // MARK: - Pipeline

    /// Fills both renderers from `targetUs` on and stops the clock there
    /// until they are ready (`primed`).
    private func restart(at targetUs: Int64) {
        guard let demuxer else { return }
        synchronizer.setRate(0, time: SampleBufferFormats.time(targetUs))
        seeking = true
        do {
            try makeFeeders(demuxer)
        } catch {
            fail("\(error)")
            return
        }
        var wanted: Set<Int32> = []
        if let video { wanted.insert(video.stream) }
        if let audio { wanted.insert(audio.stream) }
        primedVideo = video == nil
        primedAudio = audio == nil
        // At the start of an item the subtitles are not chosen yet, but soon.
        var preroll = load != nil && !subtitleTracks.isEmpty
        var subtitle: Int32?
        if case let .stream(index)? = selectedSubtitle {
            preroll = true
            subtitle = index
        }
        serial = demuxer.restart(at: targetUs, streams: wanted, preroll: preroll, subtitle: subtitle)
        // Right at the end there is no later picture: show the last one.
        let duration = demuxer.durationUs
        let shown = duration > 0 && targetUs > duration - 200_000 ? max(0, duration - 200_000) : targetUs
        video?.restart(serial: serial, targetUs: shown)
        audio?.restart(serial: serial, targetUs: targetUs)
        if wanted.isEmpty { primed() }
    }

    /// Feeders for the chosen streams; those that fit already stay.
    private func makeFeeders(_ demuxer: SampleBufferDemuxer) throws {
        let generation = loadGeneration
        if let info = videoInfo {
            let path: VideoPath = forceSoftware ? .software : SampleBufferFormats.path(info)
            if video == nil || (forceSoftware && video?.path == .hardware) {
                video?.stop()
                video = nil
                video = try VideoFeeder(info: info, path: path, layer: displayLayer, demuxer: demuxer) { [weak self] event, serial in
                    self?.queue.async { [weak self] in self?.feederEvent(event, serial, generation, video: true) }
                }
                if videoSuspended { video?.suspend() }
            }
        }
        let wanted = audioOff ? nil : selectedAudio
        let passthrough = configuration.atmosPassthrough && !refusedPassthrough
        if audio?.stream != wanted || (audio?.passthrough == true && !passthrough) {
            audio?.stop()
            audio = nil
            if let wanted, let info = demuxer.streams.first(where: { $0.index == wanted }) {
                do {
                    audio = try AudioFeeder(info: info, allowPassthrough: passthrough, renderer: audioRenderer, demuxer: demuxer) {
                        [weak self] event, serial in
                        self?.queue.async { [weak self] in self?.feederEvent(event, serial, generation, video: false) }
                    }
                } catch {
                    // The film without this sound is better than no film.
                    guard video != nil else { throw error }
                    log("audio: \(error)")
                }
            }
        }
    }

    private func feederEvent(_ event: SampleFeeder.Event, _ serial: Int, _ generation: Int, video isVideo: Bool) {
        guard !closed, generation == loadGeneration else { return }
        // Also from before a seek: the film stays HDR10.
        if case .dolbyVisionLost = event {
            log("video: no usable Dolby Vision metadata, playing HDR10")
            videoChanged?()
            return
        }
        guard serial == self.serial else { return }
        switch event {
        case .primed:
            if isVideo { primedVideo = true } else { primedAudio = true }
            if primedVideo, primedAudio, seeking { primed() }
        case let .refused(reason):
            refused(reason, video: isVideo)
        case let .failed(reason):
            fail(reason)
        case .dolbyVisionLost:
            break
        }
    }

    /// A renderer failed. Compressed streams get a second try decoded by
    /// FFmpeg; after that it is an error.
    private func refused(_ reason: String, video isVideo: Bool) {
        log("\(isVideo ? "video" : "audio") renderer: \(reason)")
        // The system took the decoder of a hidden app, not the chip.
        if isVideo, videoSuspended { return }
        if isVideo, !forceSoftware, video?.path == .hardware {
            forceSoftware = true
        } else if !isVideo, audio?.passthrough == true {
            refusedPassthrough = true
        } else {
            fail(reason)
            return
        }
        restart(at: nowUs())
        // A profile 7 film is HDR10 from here on; during a load `finishLoad`
        // tells it.
        if isVideo, load == nil { videoChanged?() }
    }

    private func fail(_ reason: String) {
        if load != nil {
            loadFailed(reason)
            return
        }
        synchronizer.setRate(0, time: .invalid)
        seeking = false
        emit(.error(error: .Decoder(details: reason)))
    }

    /// Both renderers can start.
    private func primed() {
        seeking = false
        if let pending = load {
            finishLoad(pending)
            return
        }
        if folded.buffering { emit(.bufferingChanged(buffering: false)) }
        if folded.playing { synchronizer.setRate(Float(rate), time: synchronizer.currentTime()) }
        sendPosition()
        updateSubtitleText()
    }

    private func finishLoad(_ pending: Load) {
        guard let demuxer else { return }
        load = nil
        let size = videoInfo.flatMap(Self.displaySize)
        emit(.loaded(durationMs: UInt64(demuxer.durationUs / 1000), videoWidth: size?.width, videoHeight: size?.height))
        emit(.tracksChanged(audio: audioTracks.map(\.track), subtitles: subtitleTracks.map(\.track)))
        emit(.trackSelected(kind: .audio, id: audioOff ? nil : id(of: selectedAudio.map(Source.stream), in: audioTracks)))
        emit(.trackSelected(kind: .subtitle, id: nil))
        let film = size.map { CGSize(width: Int($0.width), height: Int($0.height)) } ?? .zero
        DispatchQueue.main.async { [subtitles] in subtitles.setFilm(film) }
        videoChanged?()
        sendPosition()
        if let failure = demuxer.failure { log("demuxer: \(failure)") }
        if let seekMs = pending.pendingSeekMs { startSeek(seekMs) }
        if pending.play {
            if !seeking { synchronizer.setRate(Float(rate), time: synchronizer.currentTime()) }
            emit(.playingChanged(playing: true))
        }
    }

    // MARK: - Playback

    private func nowUs() -> Int64 {
        let seconds = CMTimeGetSeconds(synchronizer.currentTime())
        return seconds.isFinite ? max(0, Int64(seconds * 1_000_000)) : 0
    }

    private func positionMs() -> UInt64 {
        let position = UInt64(nowUs() / 1000)
        return folded.durationMs > 0 ? min(position, folded.durationMs) : position
    }

    private func sendPosition() {
        guard folded.loaded else { return }
        let position = positionMs()
        var buffered = max(position, demuxer?.bufferedUs.map { UInt64(max(0, $0) / 1000) } ?? position)
        if folded.durationMs > 0 { buffered = min(buffered, folded.durationMs) }
        lastPositionAt = Date()
        emit(.position(positionMs: position, bufferedMs: buffered))
    }

    private func tick() {
        guard !closed, load == nil, folded.loaded, !seeking else { return }
        if !videoSuspended { updateSubtitleText() }
        guard folded.playing else { return }
        let now = nowUs()
        if videoSuspended { video?.discard(untilUs: now) }
        if reachedEnd(now) {
            itemEnded()
            return
        }
        checkStall(now)
        if Date().timeIntervalSince(lastPositionAt) >= configuration.positionInterval * 0.9 { sendPosition() }
    }

    private func reachedEnd(_ now: Int64) -> Bool {
        guard video?.finished ?? true, audio?.finished ?? true else { return false }
        return now >= max(video?.endUs ?? 0, audio?.endUs ?? 0)
    }

    /// The source is slower than the film: the clock waits for a second of
    /// data instead of skipping it.
    private func checkStall(_ now: Int64) {
        let feeders = [video, audio].compactMap { $0 as SampleFeeder? }
        if folded.buffering {
            let ready = feeders.allSatisfy { $0.finished || !$0.starved || $0.endUs >= now + 1_000_000 }
            guard ready else { return }
            emit(.bufferingChanged(buffering: false))
            synchronizer.setRate(Float(rate), time: synchronizer.currentTime())
        } else if feeders.contains(where: { $0.starved && !$0.finished && $0.endUs < now + 50_000 }) {
            synchronizer.setRate(0, time: synchronizer.currentTime())
            stalls += 1
            emit(.bufferingChanged(buffering: true))
        }
    }

    /// The data ran out well before the duration, which some files overstate
    /// a little (BUG-233): the film is not watched.
    private var brokeOff: Bool {
        guard folded.durationMs > 0 else { return false }
        let left = Int64(folded.durationMs) - Int64(positionMs())
        return left > max(5000, Int64(folded.durationMs / 50))
    }

    private func itemEnded() {
        if brokeOff, let failure = demuxer?.failure {
            synchronizer.setRate(0, time: synchronizer.currentTime())
            sendPosition()
            emit(.error(error: .Source(details: "interrupted: \(failure)")))
            return
        }
        let state = folded
        let isLast = Int(state.playlistIndex) + 1 >= items.count
        switch (state.repeat, isLast) {
        case (.one, _):
            startSeek(0)
        case (.off, true):
            synchronizer.setRate(0, time: synchronizer.currentTime())
            let end = brokeOff ? positionMs() : state.durationMs
            emit(.position(positionMs: end, bufferedMs: end))
            emit(.ended)
        case (.all, true):
            startLoad(index: 0, startMs: 0, play: true)
        case (_, false):
            startLoad(index: state.playlistIndex + 1, startMs: 0, play: true)
        }
    }

    private func startSeek(_ positionMs: UInt64) {
        let state = folded
        let target = state.durationMs > 0 ? min(positionMs, state.durationMs) : positionMs
        restart(at: Int64(clamping: target) * 1000)
        let buffered = max(target, state.bufferedMs)
        emit(.position(positionMs: target, bufferedMs: state.durationMs > 0 ? min(buffered, state.durationMs) : buffered))
        updateSubtitleText()
    }

    // MARK: - Tracks

    private func id(of source: Source?, in list: [Listed]) -> String? {
        source.flatMap { source in list.first { $0.source == source }?.track.id }
    }

    private func select(_ kind: TrackKind, _ id: String?) throws {
        try checkLoaded()
        let list = kind == .audio ? audioTracks : subtitleTracks
        let chosen = try id.map { id -> Listed in
            guard let listed = list.first(where: { $0.track.id == id }) else {
                throw EngineError.InvalidArgument(details: "unknown \(kind) track \(id)")
            }
            return listed
        }
        switch kind {
        case .audio:
            var changed = audioOff != (chosen == nil)
            audioOff = chosen == nil
            if case let .stream(index)? = chosen?.source, index != selectedAudio {
                selectedAudio = index
                refusedPassthrough = false
                changed = true
            }
            if changed { restart(at: nowUs()) }
        case .subtitle:
            selectedSubtitle = chosen?.source
            drawSubtitles(with: painter(for: chosen?.source))
            updateSubtitleText()
        }
        emit(.trackSelected(kind: kind, id: id))
    }

    private static func track(_ stream: PAFFStream, id: AVTrackID) -> Track {
        Track(
            id: id.string,
            title: stream.title.map { String(cString: $0) },
            language: stream.language.map { String(cString: $0) },
            codec: String(cString: stream.codec),
            channels: stream.channels > 0 ? UInt32(stream.channels) : nil,
            external: false,
            default: stream.is_default,
            forced: stream.is_forced
        )
    }

    /// The size the picture is shown at, with its pixel shape.
    private static func displaySize(_ stream: PAFFStream) -> (width: UInt32, height: UInt32)? {
        guard stream.width > 0, stream.height > 0 else { return nil }
        let width = Double(stream.width) * Double(stream.sar_num) / Double(max(1, stream.sar_den))
        return (UInt32(max(1, width.rounded())), UInt32(stream.height))
    }

    // MARK: - Subtitles

    /// What draws `source`; `nil` for plain text.
    private func painter(for source: Source?) -> SubtitlePainter? {
        guard let source, let demuxer else { return nil }
        let video = videoInfo.map { CGSize(width: Int($0.width), height: Int($0.height)) } ?? .zero
        // Without a word about it, HD is BT.709.
        let bt709 = videoInfo.map { $0.color_matrix == 1 || ($0.color_matrix == 2 && $0.height >= 720) } ?? false
        switch source {
        case let .stream(index):
            guard let info = demuxer.streams.first(where: { $0.index == index }) else { return nil }
            if info.styled {
                return StyledPainter(script: demuxer.styledHeader(index), video: video, bt709: bt709, demuxer: demuxer, stream: index)
            }
            guard info.bitmap else { return nil }
            do {
                return try PicturePainter(info: info, video: video, demuxer: demuxer)
            } catch {
                log("subtitles: \(error)")
                return nil
            }
        case let .sidecar(index):
            guard case let .styled(script) = sidecars[index] else { return nil }
            return StyledPainter(script: script, video: video, bt709: bt709, demuxer: demuxer, stream: nil)
        }
    }

    private func drawSubtitles(with painter: SubtitlePainter?) {
        guard painter != nil || drawsSubtitles else { return }
        drawsSubtitles = painter != nil
        subtitles.use(painter)
        // Moving and fading signs need the rate of the film.
        let rate = painter is StyledPainter ? min(30, max(24, videoInfo?.fps ?? 24)) : 1 / Self.tickInterval
        schedule(timer, every: 1 / rate)
    }

    private func updateSubtitleText() {
        guard folded.loaded, let selectedSubtitle else {
            showSubtitle(nil)
            return
        }
        let atMs = Int64(clamping: positionMs()) - subtitleDelayMs
        guard atMs >= 0 else {
            showSubtitle(nil)
            return
        }
        if drawsSubtitles {
            showSubtitle(nil)
            subtitles.update(atUs: atMs * 1000)
            return
        }
        switch selectedSubtitle {
        case let .stream(index): showSubtitle(demuxer?.text(index, at: atMs * 1000))
        case let .sidecar(index):
            if case let .text(parsed) = sidecars[index] { showSubtitle(parsed.text(atMs: UInt64(atMs))) }
        }
    }

    private func showSubtitle(_ text: String?) {
        guard text != shownSubtitleText else { return }
        shownSubtitleText = text
        subtitleTextHandler?(text)
    }

    private func addExternal(uri: String, title: String?, language: String?, select: Bool) throws {
        try checkLoaded()
        guard !uri.isEmpty, let url = AVPlayerEngine.url(uri) else {
            throw EngineError.InvalidArgument(details: "not a subtitle URL: \(uri)")
        }
        if url.isFileURL {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw EngineError.Source(details: "cannot load \(uri): \((error as NSError).localizedDescription)")
            }
            addSidecar(try Self.parse(data, uri), title: title, language: language, select: select)
            return
        }
        let generation = loadGeneration
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            self?.queue.async { [weak self] in
                guard let self, !self.closed, generation == self.loadGeneration else { return }
                do {
                    guard let data else { throw EngineError.Source(details: error?.localizedDescription ?? "no data") }
                    self.addSidecar(try Self.parse(data, uri), title: title, language: language, select: select)
                } catch {
                    self.log("sidecar subtitles: \(error)")
                }
            }
        }.resume()
    }

    static func parse(_ data: Data, _ uri: String) throws -> Sidecar {
        do {
            return .text(try SidecarSubtitles.parse(data: data))
        } catch SidecarSubtitleError.unsupportedFormat("ass") {
            return .styled(Data(SubtitleText.decode(data).utf8))
        } catch SidecarSubtitleError.unsupportedFormat(let format) {
            throw EngineError.Unsupported(details: "\(format) sidecar subtitles: \(uri)")
        } catch {
            throw EngineError.Source(details: "no subtitles in \(uri)")
        }
    }

    private func addSidecar(_ parsed: Sidecar, title: String?, language: String?, select: Bool) {
        let index = sidecars.count
        sidecars.append(parsed)
        let codec: String
        switch parsed {
        case let .text(subtitles): codec = subtitles.codecName
        case .styled: codec = "ass"
        }
        let track = Track(id: AVTrackID.sidecar(index).string, title: title, language: language, codec: codec,
                          channels: nil, external: true, default: false, forced: false)
        subtitleTracks.append(Listed(track: track, source: .sidecar(index)))
        emit(.tracksChanged(audio: audioTracks.map(\.track), subtitles: subtitleTracks.map(\.track)))
        if select { try? self.select(.subtitle, track.id) }
    }

    // MARK: - PlayerEngine

    public func kind() -> EngineKind {
        .videoToolbox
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
            let atEnd = !folded.completed && !seeking && reachedEnd(nowUs())
            if folded.completed { startSeek(0) }
            if !seeking, !folded.buffering { synchronizer.setRate(Float(rate), time: synchronizer.currentTime()) }
            if !folded.playing { emit(.playingChanged(playing: true)) }
            if atEnd { itemEnded() }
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
            synchronizer.setRate(0, time: synchronizer.currentTime())
            if !seeking { sendPosition() }
            if folded.playing { emit(.playingChanged(playing: false)) }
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
            if load == nil, folded.loaded, !seeking { sendPosition() }
            self.rate = rate
            if load == nil, folded.playing, !seeking, !folded.buffering {
                synchronizer.setRate(Float(rate), time: synchronizer.currentTime())
            }
            emit(.rateChanged(rate: rate))
        }
    }

    public func setVolume(volume: Double) throws {
        try sync {
            try checkAlive()
            let applied = try AVPlaybackRules.appliedVolume(volume)
            audioRenderer.volume = Float(applied / 100)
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
            guard !items.isEmpty else { throw EngineError.InvalidState(details: "no playlist") }
            guard Int(index) < items.count else {
                throw EngineError.InvalidArgument(details: "index outside the playlist")
            }
            startLoad(index: index, startMs: 0, play: load?.play ?? folded.playing)
        }
    }

    public func setAudioTrack(id: String?) throws {
        try sync { try select(.audio, id) }
    }

    public func setSubtitleTrack(id: String?) throws {
        try sync { try select(.subtitle, id) }
    }

    /// Loads an SRT, WebVTT or ASS file and selects it.
    public func addExternalSubtitle(uri: String, title: String?) throws {
        try sync { try addExternal(uri: uri, title: title, language: nil, select: true) }
    }

    /// Loads a sidecar subtitle (PLAY-007) without selecting it.
    public func addSidecarSubtitle(uri: String, title: String, language: String?) throws {
        try sync { try addExternal(uri: uri, title: title, language: language, select: false) }
    }

    /// Receives the subtitle text to show (`nil`: nothing) on the engine
    /// queue, whenever it changes.
    public func setSubtitleTextHandler(_ handler: ((String?) -> Void)?) {
        sync {
            subtitleTextHandler = handler
            handler?(shownSubtitleText)
        }
    }

    /// Shifts the subtitles (PLAY-007): positive shows them later.
    public func setSubtitleDelay(milliseconds: Int64) {
        sync {
            subtitleDelayMs = milliseconds
            updateSubtitleText()
        }
    }

    /// What becomes of the sound objects (Dolby Atmos, DTS:X) of the track
    /// that plays; `nil` when it has none (PLAY-APL-008).
    public var soundObjects: SoundObjects? {
        sync {
            guard let audio, let stream = demuxer?.streams.first(where: { $0.index == audio.stream }) else { return nil }
            return SampleBufferFormats.objects(stream, passthrough: audio.passthrough, channelsOut: audio.channelsOut)
        }
    }

    /// Chapters of the open file, by start.
    public var chapters: [FileChapter] {
        sync { load == nil && folded.loaded ? demuxer?.chapters ?? [] : [] }
    }

    /// What becomes of a Dolby Vision profile 7 film; `nil` for all others
    /// (PLAY-APL-007).
    public var dolbyVision: DolbyVisionPicture? {
        sync {
            guard let videoInfo, SampleBufferFormats.needsConversion(videoInfo) else { return nil }
            // FFmpeg decodes the base layer only.
            return video?.dolbyVision ?? .baseLayer
        }
    }

    public func stats() throws -> PlaybackStats {
        try sync {
            let uri = items.indices.contains(Int(folded.playlistIndex)) ? items[Int(folded.playlistIndex)].uri : ""
            return try measured().completed(
                with: videoInfo,
                dropped: videoInfo == nil ? 0 : dropped.count(of: displayLayer, item: loadGeneration),
                network: !uri.isEmpty && AVPlayerEngine.url(uri)?.isFileURL != true
            )
        }
    }

    private func measured() throws -> PlaybackStats {
        try sync {
            try checkLoaded()
            guard let demuxer else { throw EngineError.InvalidState(details: "no item is open") }
            let sound = audioOff ? nil : demuxer.streams.first { $0.index == selectedAudio }
            let size = videoInfo.flatMap(Self.displaySize)
            let uri = items.indices.contains(Int(folded.playlistIndex)) ? items[Int(folded.playlistIndex)].uri : ""
            let hardware = video?.path == .hardware
            // Profile 7 is the only one that is shown as something else.
            let output: DynamicRange? = dolbyVision.map { $0 == .baseLayer ? .hdr10 : .dolbyVision8 }
            let layer = video?.enhancement ?? PAFF_EL_NONE
            return PlaybackStats(
                videoCodec: videoInfo.map { String(cString: $0.codec) },
                audioCodec: sound.map { String(cString: $0.codec) },
                hwDecoding: videoInfo == nil ? nil : hardware,
                audioPassthrough: audio?.passthrough,
                droppedFrames: 0,
                bitrateBps: demuxer.bitRate > 0 ? UInt64(demuxer.bitRate) : nil,
                bufferedMs: folded.bufferedMs,
                engine: "Kinolune, \(String(cString: paff_version()))",
                container: Self.container(demuxer.container),
                videoWidth: size?.width,
                videoHeight: size?.height,
                videoFps: videoInfo.flatMap { $0.fps > 0 ? $0.fps : nil },
                dynamicRange: videoInfo.map(SampleBufferFormats.dynamicRange),
                dvProfile: videoInfo.flatMap(SampleBufferFormats.dolbyVisionProfile),
                dvFelLost: layer == PAFF_EL_NONE ? nil : layer == PAFF_EL_FEL,
                hwDecoder: hardware ? "videotoolbox" : nil,
                outputRange: output,
                audioPath: audio.map { $0.passthrough ? .passthrough : .decoded },
                audioChannels: sound.flatMap { $0.channels > 0 ? UInt32($0.channels) : nil },
                audioOutputChannels: audio.flatMap { $0.channelsOut > 0 ? UInt32($0.channelsOut) : nil },
                audioSampleRate: sound.flatMap { $0.sample_rate > 0 ? UInt32($0.sample_rate) : nil },
                source: AVPlayerEngine.url(uri)?.isFileURL == true ? .local : nil,
                stalls: stalls
            )
        }
    }

    /// FFmpeg lists every name of a demuxer ("matroska,webm").
    private static func container(_ name: String) -> String? {
        switch name.split(separator: ",").first.map(String.init) {
        case "matroska": return "mkv"
        case "mov": return "mp4"
        case let other: return other
        }
    }

    /// The app is hidden: the sound goes on without the picture, which the
    /// system would refuse to decode. Shown again, the picture comes back at
    /// the same place.
    public func setVideoSuspended(_ suspended: Bool) {
        sync {
            guard !closed, suspended != videoSuspended else { return }
            videoSuspended = suspended
            guard let video else { return }
            if suspended {
                video.suspend()
            } else {
                video.resume()
                restart(at: nowUs())
            }
        }
    }

    public func closeEngine() throws {
        sync {
            guard !closed else { return }
            load = nil
            tearDown()
            showSubtitle(nil)
            drawSubtitles(with: nil)
            emit(.closed)
            closed = true
            timer?.cancel()
            timer = nil
            listener = nil
            subtitleTextHandler = nil
            videoChanged = nil
        }
    }

    // MARK: - Integration and test hooks

    /// Who decodes the picture; `nil`: there is none.
    var videoPath: VideoPath? { sync { video?.path } }

    /// Called on the engine queue after a new item is loaded, and when a film
    /// loses its Dolby Vision: the view asks the display for its mode (Match Content, PLAY-APL-009).
    func onVideoChanged(_ handler: (() -> Void)?) {
        sync { videoChanged = handler }
    }

    /// Frame rate and format of the film, for the display mode.
    var displayCriteriaSource: (fps: Double, format: CMVideoFormatDescription)? {
        sync {
            guard let info = videoInfo, info.fps > 0 else { return nil }
            // Profile 7 without usable Dolby Vision, or decoded by FFmpeg, is
            // HDR10.
            let baseLayer = dolbyVision == .baseLayer
            if let format = SampleBufferFormats.video(info, baseLayer: baseLayer) { return (info.fps, format) }
            // Decoded by FFmpeg: the colours still tell the dynamic range.
            var format: CMVideoFormatDescription?
            let extensions = SampleBufferFormats.colorExtensions(
                primaries: info.color_primaries, transfer: info.color_transfer, matrix: info.color_matrix, fullRange: info.full_range
            )
            CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_HEVC, width: info.width,
                                           height: info.height, extensions: extensions as CFDictionary, formatDescriptionOut: &format)
            return format.map { (info.fps, $0) }
        }
    }

    /// Waits until pending opens and seeks have finished (or `timeout`
    /// passed), then sends a fresh `Position` if playing. Never call it from
    /// a listener.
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
            if !closed, load == nil, !seeking, folded.loaded, folded.playing { sendPosition() }
        }
        return settled
    }

    /// The playback clock in ms; `nil` while nothing is loaded.
    public var playbackClockMs: Double? {
        sync { closed || !folded.loaded ? nil : Double(nowUs()) / 1000 }
    }
}
#endif
