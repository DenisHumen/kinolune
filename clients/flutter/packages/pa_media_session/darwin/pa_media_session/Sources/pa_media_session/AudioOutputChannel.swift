// SPDX-License-Identifier: MPL-2.0
//
// MUS-011: Dart's `ApplePcmOutput` (pa_player) over the channel
// `app.kinolune/audio_output`. Dart owns the music engine and passes the
// addresses of its C functions; the frames never go through Dart.

import AVFoundation
import Foundation

#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

final class AudioOutputChannel: NSObject, FlutterPlugin {
    private let channel: FlutterMethodChannel
    private var output: PulledAudioOutput?

    static func register(with registrar: FlutterPluginRegistrar) {
        #if os(iOS)
        let messenger = registrar.messenger()
        #else
        let messenger = registrar.messenger
        #endif
        let channel = FlutterMethodChannel(
            name: "app.kinolune/audio_output",
            binaryMessenger: messenger
        )
        registrar.addMethodCallDelegate(AudioOutputChannel(channel: channel), channel: channel)
    }

    private init(channel: FlutterMethodChannel) {
        self.channel = channel
        super.init()
    }

    func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        do {
            switch call.method {
            case "sampleRate":
                result(Int(PulledAudioOutput.deviceSampleRate()))
            case "attach":
                try attach(call.arguments as? [String: Any] ?? [:])
                result(nil)
            case "start":
                guard let output else { throw PulledAudioOutput.Failure.format }
                try output.start()
                result(nil)
            case "stop":
                output?.stop()
                result(nil)
            case "equalizer":
                output?.equalize(EqualizerSettings(call.arguments as? [String: Any] ?? [:]))
                result(nil)
            case "detach":
                output = nil
                result(nil)
            default:
                result(FlutterMethodNotImplemented)
            }
        } catch {
            result(FlutterError(code: "audio", message: error.localizedDescription, details: nil))
        }
    }

    private func attach(_ arguments: [String: Any]) throws {
        func address(_ key: String) -> UnsafeMutableRawPointer? {
            (arguments[key] as? Int).flatMap(UnsafeMutableRawPointer.init(bitPattern:))
        }
        guard let handle = address("output"), let pull = address("pull"),
              let release = address("release")
        else { throw PulledAudioOutput.Failure.format }
        // From here on the source gives the engine's output back.
        let source = PulledSource(
            output: handle,
            pull: unsafeBitCast(pull, to: PullFunction.self),
            release: unsafeBitCast(release, to: ReleaseFunction.self)
        )
        guard let rate = arguments["sampleRate"] as? Int,
              let channels = arguments["channels"] as? Int, channels == 1 || channels == 2
        else { throw PulledAudioOutput.Failure.format }
        let next = try PulledAudioOutput(
            source: source,
            sampleRate: Double(rate),
            channels: UInt32(channels)
        )
        next.onLost = { [weak self] error in
            self?.channel.invokeMethod("lost", arguments: error.localizedDescription)
        }
        output = next
    }
}

extension EqualizerSettings {
    init(_ map: [String: Any]) {
        func floats(_ key: String) -> [Float] { (map[key] as? [Double] ?? []).map(Float.init) }
        self.init(
            frequencies: floats("frequencies"),
            gains: floats("gains"),
            preamp: Float(map["preamp"] as? Double ?? 0),
            limited: map["limited"] as? Bool ?? false
        )
    }
}
