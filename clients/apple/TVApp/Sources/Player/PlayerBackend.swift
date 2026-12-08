// SPDX-License-Identifier: MPL-2.0
// TV-009: the engine under the tvOS player. `MPVBackend` is libmpv (our
// LGPL-2.1 build, PLAY-APL-013) through AlphaPlayerKit's `MPVEngine`,
// drawing into a Metal layer (`vo=gpu-next` over MoltenVK); files of
// network sources are read straight from the core (`pa-core://`,
// PLAY-APL-003). `SimulatedBackend` plays a made-up 20 s clip on a timer
// for UI tests without media; unit tests have their own fake.
import AlphaPlayerKit
import Foundation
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
    func setAudioTrack(_ id: String?) throws
    func setSubtitleTrack(_ id: String?) throws
    func addSidecarSubtitle(uri: String, title: String, language: String?) throws
    /// Positive: subtitles later.
    func setSubtitleDelay(milliseconds: Int64) throws
    func close()
}

/// Picks the engine for a request: the simulated clip of the fixture, or
/// libmpv.
enum PlayerBackends {
    static func make(for uris: [String]) throws -> PlayerBackend {
        if uris.first == FixturePlayback.simulatedURI { return SimulatedBackend() }
        return try MPVBackend()
    }
}

final class MPVBackend: PlayerBackend {
    let hub = EngineEventHub()
    private let view = MPVVideoView(frame: .zero)
    private let engine: MPVEngine

    var videoView: UIView? { view }

    init() throws {
        #if targetEnvironment(simulator)
        // VideoToolbox is not in the simulator.
        let hardware = false
        #else
        let hardware = true
        #endif
        engine = try MPVEngine(configuration: MPVEngineConfiguration(
            videoOutput: .metal(view.metalLayer),
            hardwareDecoding: hardware
        ))
        engine.setListener(listener: hub)
        // Subtitles look like the system captions (Settings → Accessibility).
        try? engine.setSubtitleStyle(SystemCaptions.current().style())
    }

    func open(_ request: OpenRequest) throws { try engine.openMedia(request: request) }
    func play() throws { try engine.play() }
    func pause() throws { try engine.pause() }
    func seek(to positionMs: UInt64) throws { try engine.seek(positionMs: positionMs) }
    func setRate(_ rate: Double) throws { try engine.setRate(rate: rate) }
    func setAudioTrack(_ id: String?) throws { try engine.setAudioTrack(id: id) }
    func setSubtitleTrack(_ id: String?) throws { try engine.setSubtitleTrack(id: id) }

    func addSidecarSubtitle(uri: String, title: String, language: String?) throws {
        try engine.addSidecarSubtitle(uri: uri, title: title, language: language)
    }

    func setSubtitleDelay(milliseconds: Int64) throws {
        try engine.setSubtitleDelay(milliseconds: milliseconds)
    }

    func close() {
        engine.setListener(listener: nil)
        try? engine.closeEngine()
    }
}

/// A made-up 20 s clip with two audio and two subtitle tracks, played on a
/// timer (UI tests without media files).
final class SimulatedBackend: PlayerBackend {
    let hub = EngineEventHub()
    var videoView: UIView? { surface }

    private let surface: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor(red: 0.12, green: 0.10, blue: 0.11, alpha: 1)
        return v
    }()

    private var timer: Timer?
    private var position: UInt64 = 0
    private var playing = false
    private let duration: UInt64 = 20000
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

    func setAudioTrack(_ id: String?) throws { emit(.trackSelected(kind: .audio, id: id)) }
    func setSubtitleTrack(_ id: String?) throws { emit(.trackSelected(kind: .subtitle, id: id)) }
    func addSidecarSubtitle(uri _: String, title _: String, language _: String?) throws {}
    func setSubtitleDelay(milliseconds _: Int64) throws {}

    func close() {
        timer?.invalidate()
        timer = nil
        emit(.closed)
    }
}
