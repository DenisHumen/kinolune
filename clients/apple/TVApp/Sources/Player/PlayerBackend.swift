// SPDX-License-Identifier: MPL-2.0
// TV-009: the engine under the tvOS player. `MPVBackend` is libmpv (our
// LGPL-2.1 build, PLAY-APL-013) through AlphaPlayerKit's `MPVEngine`,
// drawing into a Metal layer (`vo=gpu-next` over MoltenVK); files of
// network sources are read straight from the core (`pa-core://`,
// PLAY-APL-003). `SimulatedBackend` plays a made-up 20 s clip on a timer
// for UI tests without media; unit tests have their own fake.
// `SampleBufferBackend` is our own engine (PLAY-APL-005), a beta choice in
// Settings. `SystemPlayerBackend` is AVPlayer (PLAY-APL-002) for HDR and Dolby
// Vision in MP4 and MOV, which libmpv only tone-maps here. The core says in
// which order they try a film (PLAY-APL-011); one that cannot open it hands it
// to the next.
import AlphaPlayerKit
import AVFoundation
import Foundation
import os
import PACore
import UIKit

/// What the player model needs from an engine. Events and the state after
/// them come through `hub`, on any thread.
protocol PlayerBackend: AnyObject {
    var hub: EngineEventHub { get }
    /// The video surface; nil when the engine draws nothing.
    var videoView: UIView? { get }
    func open(_ request: OpenRequest) throws
    func play() throws
    func pause() throws
    func seek(to positionMs: UInt64) throws
    func setRate(_ rate: Double) throws
    /// 0 to 100.
    func setVolume(_ volume: Double) throws
    func setAudioTrack(_ id: String?) throws
    func setSubtitleTrack(_ id: String?) throws
    func addSidecarSubtitle(uri: String, title: String, language: String?) throws
    /// Positive: subtitles later.
    func setSubtitleDelay(milliseconds: Int64) throws
    /// Stops drawing video while the app is in the background.
    func setVideoSuspended(_ suspended: Bool)
    func close()
    /// Another engine for a file this one could not open; nil: none.
    var fallback: (() throws -> PlayerBackend)? { get }
    /// This engine and the ones that would take over from it, in order;
    /// empty: made up for tests.
    var engines: [EngineKind] { get }
    /// Dolby Atmos or DTS:X of the track that plays; nil: none, or unknown.
    var soundObjects: SoundObjects? { get }
    /// What becomes of a Dolby Vision profile 7 film; nil: another film, or
    /// unknown.
    var dolbyVision: DolbyVisionPicture? { get }
}

extension PlayerBackend {
    var fallback: (() throws -> PlayerBackend)? { PlayerBackends.next(after: engines) }
    var soundObjects: SoundObjects? { nil }
    var dolbyVision: DolbyVisionPicture? { nil }
}

/// Makes the engine for an item: the simulated clip of the fixture, or the
/// first engine of the core's order (`AppleEngines`, PLAY-APL-011).
enum PlayerBackends {
    static func make(for target: PlayTarget) throws -> PlayerBackend {
        if let uri = target.uris.first, uri.hasPrefix(FixturePlayback.simulatedURI) {
            let ms = URLComponents(string: uri)?.queryItems?.first { $0.name == "ms" }?.value.flatMap(UInt64.init)
            return SimulatedBackend(durationMs: ms ?? 20000)
        }
        let choice = choose(for: target)
        logger.notice("engine: \(String(describing: choice.reason), privacy: .public) (\(choice.details, privacy: .public))")
        return try make(choice.engines)
    }

    /// The first of `engines`; the rest take over if it cannot open the film.
    static func make(_ engines: [EngineKind]) throws -> PlayerBackend {
        switch engines.first {
        case .avFoundation: return SystemPlayerBackend(engines: engines)
        case .videoToolbox: return SampleBufferBackend(engines: engines)
        default: return try MPVBackend()
        }
    }

    /// Makes the engine that follows the first of `engines`; nil: none does.
    static func next(after engines: [EngineKind]) -> (() throws -> PlayerBackend)? {
        let rest = Array(engines.dropFirst())
        guard !rest.isEmpty else { return nil }
        return { try make(rest) }
    }

    /// Whether `backend` also plays the next item, or that one needs its own.
    static func fits(_ backend: PlayerBackend, _ target: PlayTarget) -> Bool {
        if target.uris.first?.hasPrefix(FixturePlayback.simulatedURI) == true { return backend.engines.isEmpty }
        return backend.engines == choose(for: target).engines
    }

    static func choose(for target: PlayTarget) -> AppleEngineChoice {
        AppleEngines.choose(
            target.media,
            hosted: [.avFoundation, .videoToolbox, .mpv],
            ownEngine: UserDefaults.standard.bool(forKey: ownEngineKey)
        )
    }

    private static let logger = Logger(subsystem: "app.kinolune.tv", category: "engine-choice")

    /// `UserDefaults`: «Kinolune engine (beta)».
    static let ownEngineKey = "player_own_engine"
}

/// The sound of a video that a player of the system plays: other apps stop.
/// The interface sounds leave the app's session mixing with them; libmpv sets
/// its own.
enum VideoAudioSession {
    static func activate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }
}

/// Between an engine and the hub of the player.
/// Subtitle files are known before the film is open, and these engines take
/// them only after that: they wait here for `Loaded`.
private final class LoadGate: EngineListener, @unchecked Sendable {
    private let hub: EngineEventHub
    private let lock = NSLock()
    private var loaded = false
    private var waiting: [() -> Void] = []
    /// Runs after `Loaded`, on the main queue.
    var onLoaded: (() -> Void)?

    init(hub: EngineEventHub) { self.hub = hub }

    /// A new file: what waited for the old one is dropped.
    func reset() {
        lock.withLock {
            loaded = false
            waiting = []
        }
    }

    func whenLoaded(_ work: @escaping () -> Void) {
        let now = lock.withLock {
            if !loaded { waiting.append(work) }
            return loaded
        }
        if now { work() }
    }

    func onEvent(event: EngineEvent) {
        hub.onEvent(event: event)
        guard case .loaded = event else { return }
        let work = lock.withLock {
            loaded = true
            defer { waiting = [] }
            return waiting
        }
        // Not inside the engine's own report.
        DispatchQueue.global(qos: .userInitiated).async { work.forEach { $0() } }
        if let onLoaded { DispatchQueue.main.async(execute: onLoaded) }
    }
}

/// AVPlayer (PLAY-APL-002): HDR10, HLG and Dolby Vision as they are, with
/// Match Content. Subtitle files are a label over the picture; embedded
/// subtitles are drawn by the system.
final class SystemPlayerBackend: PlayerBackend {
    let hub = EngineEventHub()
    private let engine: AVPlayerEngine
    private let gate: LoadGate
    private let surface: CaptionedSurface
    var videoView: UIView? { surface }
    let engines: [EngineKind]

    init(engines: [EngineKind]) {
        self.engines = engines
        let logger = Logger(subsystem: "app.kinolune.tv", category: "avplayer")
        engine = AVPlayerEngine(configuration: AVPlayerEngineConfiguration(
            log: { line in logger.notice("\(line, privacy: .private)") }
        ))
        let video = AVPlayerVideoView(engine: engine)
        surface = CaptionedSurface(video: video)
        gate = LoadGate(hub: hub)
        // The mode of the display follows the film.
        gate.onLoaded = { [weak video] in video?.updateDisplayCriteria() }
        engine.setListener(listener: gate)
        engine.setSubtitleTextHandler { [weak surface] text in
            DispatchQueue.main.async { surface?.show(text) }
        }
    }

    func open(_ request: OpenRequest) throws {
        gate.reset()
        if request.play { VideoAudioSession.activate() }
        try engine.openMedia(request: request)
    }
    func play() throws {
        VideoAudioSession.activate()
        try engine.play()
    }
    func pause() throws { try engine.pause() }
    func seek(to positionMs: UInt64) throws { try engine.seek(positionMs: positionMs) }
    func setRate(_ rate: Double) throws { try engine.setRate(rate: rate) }
    func setVolume(_ volume: Double) throws { try engine.setVolume(volume: volume) }
    func setAudioTrack(_ id: String?) throws { try engine.setAudioTrack(id: id) }
    func setSubtitleTrack(_ id: String?) throws { try engine.setSubtitleTrack(id: id) }
    func addSidecarSubtitle(uri: String, title: String, language: String?) throws {
        gate.whenLoaded { [engine] in
            try? engine.addSidecarSubtitle(uri: uri, title: title, language: language)
        }
    }
    func setSubtitleDelay(milliseconds: Int64) throws { engine.setSubtitleDelay(milliseconds: milliseconds) }
    /// The system stops the layer of a hidden app by itself.
    func setVideoSuspended(_: Bool) {}

    func close() {
        engine.setSubtitleTextHandler(nil)
        engine.setListener(listener: nil)
        try? engine.closeEngine()
    }
}

/// The own engine (PLAY-APL-005): FFmpeg reads the file, the system decodes
/// and shows it, with Match Content, HDR and Atmos of the system's players.
/// Text subtitles are a label over the picture.
final class SampleBufferBackend: PlayerBackend {
    let hub = EngineEventHub()
    private let engine: SampleBufferEngine
    private let gate: LoadGate
    private let surface: CaptionedSurface
    var videoView: UIView? { surface }
    let engines: [EngineKind]
    var soundObjects: SoundObjects? { engine.soundObjects }
    var dolbyVision: DolbyVisionPicture? { engine.dolbyVision }

    init(engines: [EngineKind]) {
        self.engines = engines
        let logger = Logger(subsystem: "app.kinolune.tv", category: "engine")
        engine = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(
            log: { line in logger.notice("\(line, privacy: .private)") }
        ))
        surface = CaptionedSurface(video: SampleBufferVideoView(engine: engine))
        gate = LoadGate(hub: hub)
        engine.setListener(listener: gate)
        engine.setSubtitleTextHandler { [weak surface] text in
            DispatchQueue.main.async { surface?.show(text) }
        }
    }

    func open(_ request: OpenRequest) throws {
        gate.reset()
        if request.play { VideoAudioSession.activate() }
        try engine.openMedia(request: request)
    }
    func play() throws {
        VideoAudioSession.activate()
        try engine.play()
    }
    func pause() throws { try engine.pause() }
    func seek(to positionMs: UInt64) throws { try engine.seek(positionMs: positionMs) }
    func setRate(_ rate: Double) throws { try engine.setRate(rate: rate) }
    func setVolume(_ volume: Double) throws { try engine.setVolume(volume: volume) }
    func setAudioTrack(_ id: String?) throws { try engine.setAudioTrack(id: id) }
    func setSubtitleTrack(_ id: String?) throws { try engine.setSubtitleTrack(id: id) }
    func addSidecarSubtitle(uri: String, title: String, language: String?) throws {
        gate.whenLoaded { [engine] in
            try? engine.addSidecarSubtitle(uri: uri, title: title, language: language)
        }
    }
    func setSubtitleDelay(milliseconds: Int64) throws { engine.setSubtitleDelay(milliseconds: milliseconds) }
    func setVideoSuspended(_ suspended: Bool) { engine.setVideoSuspended(suspended) }

    func close() {
        engine.setSubtitleTextHandler(nil)
        engine.setListener(listener: nil)
        try? engine.closeEngine()
    }
}

/// The picture and the subtitles over it.
private final class CaptionedSurface: UIView {
    private let video: UIView
    private let label = UILabel()
    private let plate = UIView()

    init(video: UIView) {
        self.video = video
        super.init(frame: .zero)
        backgroundColor = .black
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 48, weight: .semibold)
        plate.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        plate.layer.cornerRadius = 12
        plate.isHidden = true
        plate.addSubview(label)
        addSubview(video)
        addSubview(plate)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String?) {
        label.text = text
        plate.isHidden = (text ?? "").isEmpty
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        video.frame = bounds
        let fit = label.sizeThatFits(CGSize(width: bounds.width * 0.8, height: bounds.height / 3))
        let size = CGSize(width: ceil(fit.width) + 36, height: ceil(fit.height) + 16)
        plate.frame = CGRect(
            x: (bounds.width - size.width) / 2,
            y: bounds.height * 0.93 - size.height,
            width: size.width, height: size.height
        )
        label.frame = plate.bounds.insetBy(dx: 18, dy: 8)
    }
}

final class MPVBackend: PlayerBackend {
    let hub = EngineEventHub()
    let engines: [EngineKind] = [.mpv]
    private let view = MPVVideoView(frame: .zero)
    private let engine: MPVEngine
    private let gate: LoadGate
    #if targetEnvironment(simulator)
    private let sampleView = SampleBufferView()
    private var renderer: MPVSampleBufferRenderer?
    var videoView: UIView? { sampleView }
    #else
    var videoView: UIView? { view }
    #endif

    init() throws {
        #if targetEnvironment(simulator)
        // The tvOS simulator has neither VideoToolbox nor a Vulkan device
        // for MoltenVK («Could not initialize video chain»): it decodes in
        // software and draws through the libmpv software renderer into an
        // AVSampleBufferDisplayLayer (the PiP path of PLAY-APL-004). A
        // device uses gpu-next over Metal.
        let hardware = false
        let output: MPVEngineConfiguration.VideoOutput = .none
        #else
        let hardware = true
        let output: MPVEngineConfiguration.VideoOutput = .metal(view.metalLayer)
        #endif
        let logger = Logger(subsystem: "app.kinolune.tv", category: "mpv")
        engine = try MPVEngine(configuration: MPVEngineConfiguration(
            videoOutput: output,
            hardwareDecoding: hardware,
            // mpv warnings and errors go to the system log (no URLs with
            // the proxy token: mpv prints file names, not the request).
            log: { level, prefix, text in
                logger.notice("\(level, privacy: .public) [\(prefix, privacy: .public)] \(text, privacy: .private)")
            }
        ))
        gate = LoadGate(hub: hub)
        engine.setListener(listener: gate)
        // Subtitles look like the system captions (Settings → Accessibility).
        try? engine.setSubtitleStyle(SystemCaptions.current().style())
        #if targetEnvironment(simulator)
        let renderer = MPVSampleBufferRenderer(engine: engine, displayLayer: sampleView.displayLayer)
        renderer.renderBox = CGSize(width: 1280, height: 720)
        self.renderer = renderer
        #endif
    }

    func open(_ request: OpenRequest) throws {
        gate.reset()
        try engine.openMedia(request: request)
        #if targetEnvironment(simulator)
        try? renderer?.start()
        #endif
    }
    func play() throws { try engine.play() }
    func pause() throws { try engine.pause() }
    func seek(to positionMs: UInt64) throws { try engine.seek(positionMs: positionMs) }
    func setRate(_ rate: Double) throws { try engine.setRate(rate: rate) }
    func setVolume(_ volume: Double) throws { try engine.setVolume(volume: volume) }
    func setAudioTrack(_ id: String?) throws { try engine.setAudioTrack(id: id) }
    func setSubtitleTrack(_ id: String?) throws { try engine.setSubtitleTrack(id: id) }

    func addSidecarSubtitle(uri: String, title: String, language: String?) throws {
        gate.whenLoaded { [engine] in
            try? engine.addSidecarSubtitle(uri: uri, title: title, language: language)
        }
    }

    func setSubtitleDelay(milliseconds: Int64) throws {
        try engine.setSubtitleDelay(milliseconds: milliseconds)
    }

    func setVideoSuspended(_ suspended: Bool) {
        // `vo=null` in the background; the simulator's software renderer
        // takes no GPU and the engine ignores it there.
        engine.setVideoSuspended(suspended)
    }

    func close() {
        #if targetEnvironment(simulator)
        renderer?.stop()
        #endif
        engine.setListener(listener: nil)
        try? engine.closeEngine()
    }
}

#if targetEnvironment(simulator)
/// A view showing an AVSampleBufferDisplayLayer at its full size.
final class SampleBufferView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
        layer.addSublayer(displayLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        displayLayer.frame = bounds
    }
}
#endif

/// A made-up clip (20 s unless the URI says `?ms=`) with two audio and two subtitle tracks, played on a
/// timer (UI tests without media files).
final class SimulatedBackend: PlayerBackend {
    let hub = EngineEventHub()
    let engines: [EngineKind] = []
    var videoView: UIView? { surface }

    private let surface: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor(red: 0.12, green: 0.10, blue: 0.11, alpha: 1)
        return v
    }()

    private var timer: Timer?
    private var position: UInt64 = 0
    private var playing = false
    private let duration: UInt64

    init(durationMs: UInt64 = 20000) { duration = durationMs }
    private var rate = 1.0

    static let audio = [
        Track(id: "a1", title: "Stereo", language: "eng", codec: "aac", channels: 2,
              external: false, default: true, forced: false),
        Track(id: "a2", title: "Commentary", language: "rus", codec: "aac", channels: 2,
              external: false, default: false, forced: false),
    ]
    static let subtitles = [
        Track(id: "s1", title: "English", language: "eng", codec: "subrip", channels: nil,
              external: false, default: false, forced: false),
        Track(id: "s2", title: "Русские", language: "rus", codec: "subrip", channels: nil,
              external: false, default: false, forced: false),
    ]

    private func emit(_ event: EngineEvent) { hub.onEvent(event: event) }

    func open(_ request: OpenRequest) throws {
        emit(.loading(index: request.index))
        position = min(request.startPositionMs, duration)
        emit(.loaded(durationMs: duration, videoWidth: 1920, videoHeight: 1080))
        emit(.tracksChanged(audio: Self.audio, subtitles: Self.subtitles))
        emit(.trackSelected(kind: .audio, id: "a1"))
        emit(.trackSelected(kind: .subtitle, id: nil))
        emit(.position(positionMs: position, bufferedMs: duration))
        if request.play { try play() }
    }

    func play() throws {
        guard !playing else { return }
        playing = true
        emit(.playingChanged(playing: true))
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        guard playing else { return }
        position = min(duration, position + UInt64(250 * rate))
        emit(.position(positionMs: position, bufferedMs: duration))
        if position >= duration {
            try? pause()
            emit(.ended)
        }
    }

    func pause() throws {
        guard playing else { return }
        playing = false
        timer?.invalidate()
        timer = nil
        emit(.playingChanged(playing: false))
    }

    func seek(to positionMs: UInt64) throws {
        position = min(positionMs, duration)
        emit(.position(positionMs: position, bufferedMs: duration))
    }

    func setRate(_ rate: Double) throws {
        self.rate = rate
        emit(.rateChanged(rate: rate))
    }

    func setVolume(_ volume: Double) throws { emit(.volumeChanged(volume: volume)) }

    func setAudioTrack(_ id: String?) throws { emit(.trackSelected(kind: .audio, id: id)) }
    func setSubtitleTrack(_ id: String?) throws { emit(.trackSelected(kind: .subtitle, id: id)) }
    func addSidecarSubtitle(uri _: String, title _: String, language _: String?) throws {}
    func setSubtitleDelay(milliseconds _: Int64) throws {}
    func setVideoSuspended(_: Bool) {}

    func close() {
        timer?.invalidate()
        timer = nil
        emit(.closed)
    }
}
