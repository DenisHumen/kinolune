// SPDX-License-Identifier: MPL-2.0
//
// MUS-011: the sound of the own music engine (`pa-audio`, Rust) on iPhone,
// iPad and Mac. The engine decodes on its own thread; this graph pulls its
// frames:
//
//   AVAudioSourceNode -> equalizer -> limiter -> main mixer -> the device
//
// It knows nothing of Flutter, so `swift test` in `darwin/` runs it offline.
// It never decides to pause or to go on: calls, headphones and the lock
// screen stay with PaMediaSessionPlugin, which tells Dart.

import AVFoundation
import Foundation

/// `kinolune_music_pull`: fills interleaved frames, returns how many are
/// music. Safe on a real-time thread.
typealias PullFunction = @convention(c) (
    UnsafeMutableRawPointer, UnsafeMutablePointer<Float>, UInt32
) -> UInt32

/// `kinolune_music_output_release`.
typealias ReleaseFunction = @convention(c) (UnsafeMutableRawPointer) -> Void

/// The engine's output, held for as long as a graph may pull it.
final class PulledSource {
    private let output: UnsafeMutableRawPointer
    private let pull: PullFunction
    private let release: ReleaseFunction

    init(output: UnsafeMutableRawPointer, pull: PullFunction, release: ReleaseFunction) {
        self.output = output
        self.pull = pull
        self.release = release
    }

    deinit { release(output) }

    /// Fills `buffers` with interleaved frames; whether any of it is music.
    func render(_ frames: UInt32, into buffers: UnsafeMutablePointer<AudioBufferList>) -> Bool {
        let list = UnsafeMutableAudioBufferListPointer(buffers)
        guard let data = list.first?.mData else { return false }
        return pull(output, data.assumingMemoryBound(to: Float.self), frames) > 0
    }
}

/// The ten bands of the app's equalizer (MUS-015), an octave wide each.
struct EqualizerSettings: Equatable {
    var frequencies: [Float] = []
    var gains: [Float] = []
    var preamp: Float = 0
    /// Something is boosted: the limiter keeps it below full scale.
    var limited = false

    static let off = EqualizerSettings()

    var active: Bool { preamp != 0 || gains.contains { $0 != 0 } }
}

final class PulledAudioOutput {
    static let bands = 10

    enum Failure: Error { case format }

    private let source: PulledSource
    private let sampleRate: Double
    private let channels: UInt32
    private(set) var engine = AVAudioEngine()
    private(set) var equalizer = AVAudioUnitEQ(numberOfBands: PulledAudioOutput.bands)
    private(set) var limiter = PulledAudioOutput.newLimiter()
    private var settings = EqualizerSettings.off
    private var observers: [NSObjectProtocol] = []

    /// Dart wants sound: a graph the system stopped is started again.
    private(set) var wanted = false

    /// The graph cannot go on: the app plays with the other engine.
    var onLost: ((Error) -> Void)?

    /// How long a changed route waits for a pause (the headphones are out)
    /// before the sound goes on through the new one.
    static let settle: TimeInterval = 0.3

    init(source: PulledSource, sampleRate: Double, channels: UInt32) throws {
        self.source = source
        self.sampleRate = sampleRate
        self.channels = channels
        try build()
        #if os(iOS)
        observers.append(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in self?.recover(fresh: true) }
        )
        #endif
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        if let changed { NotificationCenter.default.removeObserver(changed) }
        engine.stop()
    }

    /// The rate of the device now: the engine converts to it once, with its
    /// own resampler.
    static func deviceSampleRate() -> Double {
        #if os(iOS)
        let rate = AVAudioSession.sharedInstance().sampleRate
        #else
        // The node does not keep its engine: without this the engine may be
        // gone before the node is asked, and that is a crash.
        let engine = AVAudioEngine()
        let rate = withExtendedLifetime(engine) {
            engine.outputNode.outputFormat(forBus: 0).sampleRate
        }
        #endif
        return (8_000...192_000).contains(rate) ? rate : 48_000
    }

    // MARK: Playing

    /// Takes the audio session (iPhone, iPad) and starts pulling.
    func start() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || !session.categoryOptions.isEmpty {
            try session.setCategory(.playback, mode: .default)
        }
        try session.setActive(true)
        #endif
        if !engine.isRunning { try engine.start() }
        wanted = true
    }

    /// Stops pulling. The session stays active, as with libmpv: a film of
    /// the same app may be starting, and Now Playing keeps its place.
    func stop() {
        wanted = false
        engine.pause()
    }

    func equalize(_ next: EqualizerSettings) {
        settings = next
        apply()
    }

    // MARK: The graph

    private var changed: NSObjectProtocol?

    private func build() throws {
        guard
            let pulled = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: channels,
                interleaved: true
            ),
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)
        else { throw Failure.format }
        if let changed { NotificationCenter.default.removeObserver(changed) }
        engine = AVAudioEngine()
        equalizer = AVAudioUnitEQ(numberOfBands: Self.bands)
        limiter = Self.newLimiter()
        let node = Self.node(source, format: pulled)
        engine.attach(node)
        engine.attach(equalizer)
        engine.attach(limiter)
        engine.connect(node, to: equalizer, format: format)
        engine.connect(equalizer, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
        apply()
        changed = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            // Off the notification's queue: the graph may be rebuilt.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) {
                self?.recover(fresh: false)
            }
        }
    }

    /// The block runs on the real-time thread: it holds the source, not
    /// this object.
    private static func node(_ source: PulledSource, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { silence, _, frames, buffers in
            silence.pointee = ObjCBool(!source.render(frames, into: buffers))
            return noErr
        }
    }

    private static func newLimiter() -> AVAudioUnitEffect {
        AVAudioUnitEffect(
            audioComponentDescription: AudioComponentDescription(
                componentType: kAudioUnitType_Effect,
                componentSubType: kAudioUnitSubType_PeakLimiter,
                componentManufacturer: kAudioUnitManufacturer_Apple,
                componentFlags: 0,
                componentFlagsMask: 0
            )
        )
    }

    private func apply() {
        for (i, band) in equalizer.bands.enumerated() {
            let known = i < settings.gains.count && i < settings.frequencies.count
            band.filterType = .parametric
            band.bandwidth = 1
            band.frequency = known ? settings.frequencies[i] : 1000
            band.gain = known ? settings.gains[i] : 0
            band.bypass = !known || settings.gains[i] == 0
        }
        equalizer.globalGain = settings.preamp
        equalizer.bypass = !settings.active
        limiter.bypass = !settings.active || !settings.limited
    }

    /// The system stopped the graph (another device, another rate) or all
    /// of audio (`fresh`): starts it again if Dart still wants sound.
    func recover(fresh: Bool) {
        do {
            if fresh { try build() }
            guard wanted, !engine.isRunning else { return }
            do {
                try start()
            } catch {
                try build()
                try start()
            }
        } catch {
            let lost = wanted
            wanted = false
            if lost { onLost?(error) }
        }
    }
}
