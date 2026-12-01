// SPDX-License-Identifier: MPL-2.0

#if os(iOS)
import Flutter
#elseif os(macOS)
import FlutterMacOS
#endif
import AlphaPlayerKit
import Foundation
import PACore

/// Connects the Flutter OSD (`PlayerOsdBridge` in Dart) with the player
/// session: `pa_player_apple/osd` carries the contract commands plus picture
/// in picture and AirPlay, `pa_player_apple/events` every engine event with
/// the state after it (JSON of the core, `engineEventToJson` /
/// `engineStateToJson`). Same protocol as `pa_player_android`.
///
/// Native → OSD calls on the command channel: `attached`,
/// `pictureInPicture` (bool), `pictureInPicturePossible` (bool),
/// `route` (`{name, airplay, external}`).
final class OsdBridge: NSObject, FlutterStreamHandler {
    private let commands: FlutterMethodChannel
    private let events: FlutterEventChannel
    private weak var session: PlayerSession?
    private var sink: FlutterEventSink?
    private var hubToken: Int?

    init(messenger: FlutterBinaryMessenger, session: PlayerSession) {
        commands = FlutterMethodChannel(name: "pa_player_apple/osd", binaryMessenger: messenger)
        events = FlutterEventChannel(name: "pa_player_apple/events", binaryMessenger: messenger)
        self.session = session
        super.init()
        commands.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
        events.setStreamHandler(self)
        hubToken = session.hub.add { [weak self] event, state in
            let json = Self.message(engineEventToJson(event: event), engineStateToJson(state: state))
            DispatchQueue.main.async { self?.sink?(json) }
        }
        // A prewarmed OSD subscribed before this side existed: ask it to subscribe again.
        commands.invokeMethod("attached", arguments: nil)
    }

    func dispose() {
        if let hubToken { session?.hub.remove(hubToken) }
        hubToken = nil
        commands.setMethodCallHandler(nil)
        events.setStreamHandler(nil)
        sink = nil
    }

    /// Native → OSD notification (main thread).
    func notify(_ method: String, _ arguments: Any?) {
        commands.invokeMethod(method, arguments: arguments)
    }

    private static func message(_ event: String, _ state: String) -> String {
        "{\"event\":\(event),\"state\":\(state)}"
    }

    // MARK: FlutterStreamHandler

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        sink = events
        // A late OSD starts from the current state.
        if let session {
            events(Self.message("{\"event\":\"snapshot\"}", engineStateToJson(state: session.hub.state)))
            session.sendSystemState(to: self)
        }
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        sink = nil
        return nil
    }

    // MARK: Commands

    private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        guard let session else {
            result(FlutterError(code: "closed", message: "the player is closed", details: nil))
            return
        }
        let engine = session.engine
        do {
            switch call.method {
            case "play": try engine.play()
            case "pause": try engine.pause()
            case "seek": try engine.seek(positionMs: UInt64(try Self.nonNegative(call.arguments)))
            case "setRate": try engine.setRate(rate: try Self.double(call.arguments))
            case "setVolume": try engine.setVolume(volume: try Self.double(call.arguments))
            case "setRepeat":
                switch call.arguments as? String {
                case "off": try engine.setRepeat(repeat: .off)
                case "all": try engine.setRepeat(repeat: .all)
                case "one": try engine.setRepeat(repeat: .one)
                default: throw EngineError.InvalidArgument(details: "repeat \(String(describing: call.arguments))")
                }
            case "jump": try engine.jump(index: UInt32(clamping: try Self.nonNegative(call.arguments)))
            case "setAudioTrack": try engine.setAudioTrack(id: call.arguments as? String)
            case "setSubtitleTrack": try engine.setSubtitleTrack(id: call.arguments as? String)
            case "addExternalSubtitle":
                let map = call.arguments as? [String: Any]
                guard let uri = map?["uri"] as? String else {
                    throw EngineError.InvalidArgument(details: "no uri")
                }
                try engine.addExternalSubtitle(uri: uri, title: map?["title"] as? String)
            case "stats":
                result(try engine.stats().json)
                return
            case "startPictureInPicture":
                session.startPictureInPicture()
            case "stopPictureInPicture":
                session.stopPictureInPicture()
            case "showRoutePicker":
                session.showRoutePicker()
            case "close":
                session.close()
            default:
                result(FlutterMethodNotImplemented)
                return
            }
            result(nil)
        } catch let error as EngineError {
            result(FlutterError(code: error.code, message: "\(error)", details: nil))
        } catch {
            result(FlutterError(code: "invalid_argument", message: "\(error)", details: nil))
        }
    }

    private static func nonNegative(_ value: Any?) throws -> Int64 {
        guard let number = value as? NSNumber, number.int64Value >= 0 else {
            throw EngineError.InvalidArgument(details: "expected a non-negative number, got \(String(describing: value))")
        }
        return number.int64Value
    }

    private static func double(_ value: Any?) throws -> Double {
        guard let number = value as? NSNumber else {
            throw EngineError.InvalidArgument(details: "expected a number, got \(String(describing: value))")
        }
        return number.doubleValue
    }
}
