// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: channel `app.kinolune/haptics_film` (see
// `MethodChannelFilmHapticsBackend` in Dart).
import Flutter
import UIKit

final class FilmHapticsChannel: NSObject {
    private let channel: FlutterMethodChannel
    private let player = FilmHapticsPlayer()
    private let surroundings = FilmHapticsSurroundings()

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "app.kinolune/haptics_film", binaryMessenger: messenger)
        super.init()
        surroundings.onChange = { [weak self] in self?.channel.invokeMethod("surroundings", arguments: $0) }
        surroundings.onHold = { [weak self] in self?.channel.invokeMethod("hold", arguments: $0) }
        // Lives as long as the engine that keeps this handler.
        channel.setMethodCallHandler { [self] call, result in handle(call, result) }
    }

    private func handle(_ call: FlutterMethodCall, _ result: FlutterResult) {
        let args = call.arguments as? [String: Any]
        switch call.method {
        case "supported":
            result(FilmHapticsPlayer.isSupported)
        case "now":
            result(FilmHapticsPlayer.now())
        case "start":
            player.start()
            result(nil)
        case "play":
            player.play(
                points: Self.points(args?["points"]),
                hits: Self.points(args?["hits"]),
                ends: args?["ends"] as? Bool ?? false
            )
            result(nil)
        case "flush":
            player.flush()
            result(nil)
        case "stop":
            player.stop()
            result(nil)
        case "watch":
            if args?["on"] as? Bool == true {
                surroundings.start()
            } else {
                surroundings.stop()
            }
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private static func points(_ value: Any?) -> [FilmHapticsPoint] {
        guard let typed = value as? FlutterStandardTypedData, typed.type == .float64 else { return [] }
        let values = typed.data.withUnsafeBytes { bytes in
            (0..<bytes.count / 8).map { bytes.loadUnaligned(fromByteOffset: $0 * 8, as: Double.self) }
        }
        return FilmHapticsCurve.unpack(values)
    }
}
