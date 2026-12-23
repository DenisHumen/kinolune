// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-014: our own engine for the player screen of the app. The film is
// in a view below the Flutter view, which is transparent where Dart leaves a
// hole (pa_player, apple_engine.dart). The controls, Now Playing, the media
// keys and calls stay with the app: nothing here speaks to them.

#if os(iOS)
import Flutter
import UIKit
#elseif os(macOS)
import AppKit
import FlutterMacOS
#endif
import AVFoundation
import AlphaPlayerKit
import Foundation
import PACore

/// Channel `app.kinolune/apple_engine`. `probe` answers true and closes what
/// a former Dart side left open; `create` answers an id, `close` ends it;
/// `place` puts the film in pixels of the Flutter view; everything else is
/// `EmbeddedPlayer.handle`. Back come `event`s with the id
/// (`EmbeddedPlayer.send`).
///
/// On iOS also `app.kinolune/pip` (pip.dart): picture in picture of the film
/// on top. A Mac has the app's mini window instead.
final class AppEngineHost {
    static let channelName = "app.kinolune/apple_engine"

    private let channel: FlutterMethodChannel
    private let controller: () -> FlutterViewController?
    /// In the order they came: the last one is on top.
    private var players: [(id: Int, player: EmbeddedPlayer)] = []
    private var nextId = 0
    private var observers: [NSObjectProtocol] = []
    private var down = false
    #if os(iOS)
    private let pip: FlutterMethodChannel
    private var pipActive = false
    /// The user went back to the app, or the app closed the window: the film
    /// goes on. Otherwise the cross was pressed.
    private var pipReturns = false
    private var autoEnter = false
    #endif

    init(messenger: FlutterBinaryMessenger, controller: @escaping () -> FlutterViewController?) {
        self.controller = controller
        channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
        #if os(iOS)
        pip = FlutterMethodChannel(name: "app.kinolune/pip", binaryMessenger: messenger)
        pip.setMethodCallHandler { [weak self] call, result in self?.handlePip(call, result) }
        let terminate = UIApplication.willTerminateNotification
        #else
        let terminate = NSApplication.willTerminateNotification
        #endif
        channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
        observe(terminate) { $0.shutDown() }
        #if os(iOS)
        // iOS decodes nothing in the background, but for the PiP window.
        observe(UIApplication.didEnterBackgroundNotification) { host in
            if !host.pipActive { host.players.forEach { $0.player.engine.setVideoSuspended(true) } }
        }
        observe(UIApplication.willEnterForegroundNotification) { host in
            host.players.forEach { $0.player.engine.setVideoSuspended(false) }
        }
        #endif
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func observe(_ name: Notification.Name, _ body: @escaping (AppEngineHost) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let self { body(self) }
        })
    }

    /// The app quits or its Flutter engine goes: the films stop and nothing
    /// is sent any more (BUG-253).
    func shutDown() {
        guard !down else { return }
        down = true
        channel.setMethodCallHandler(nil)
        #if os(iOS)
        pip.setMethodCallHandler(nil)
        #endif
        closeAll()
    }

    // MARK: Commands

    private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "probe":
            closeAll()
            result(true)
            return
        case "create":
            create(result)
            return
        default: break
        }
        guard let id = (args["id"] as? NSNumber)?.intValue, let player = players.first(where: { $0.id == id })?.player else {
            result(call.method == "close" ? nil : FlutterError(code: "closed", message: "the player is closed", details: nil))
            return
        }
        switch call.method {
        case "close":
            close(id)
            #if os(iOS)
            // Not when another engine goes on with the film.
            if players.isEmpty, args["release_audio"] as? Bool ?? true {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            #endif
            result(nil)
        case "place":
            place(player, args)
            result(nil)
        default:
            do {
                #if os(iOS)
                if call.method == "open" || call.method == "play" { activateAudio() }
                #endif
                if let answer = try player.handle(call.method, args) {
                    result(answer)
                } else {
                    result(FlutterMethodNotImplemented)
                }
            } catch let error as EngineError {
                result(FlutterError(code: error.code, message: "\(error)", details: nil))
            } catch {
                result(FlutterError(code: "internal", message: "\(error)", details: nil))
            }
        }
    }

    private func create(_ result: FlutterResult) {
        guard let flutter = controller(), let parent = flutter.view.superview else {
            result(FlutterError(code: "no_view", message: "no Flutter view to put the film under", details: nil))
            return
        }
        nextId += 1
        let id = nextId
        #if os(iOS)
        let pictureInPicture = PictureInPicture.isSupported
        #else
        let pictureInPicture = false
        #endif
        let player = EmbeddedPlayer(pictureInPicture: pictureInPicture, log: { NSLog("apple engine: %@", $0) }) { [weak self] message in
            guard let self, !self.down else { return }
            self.channel.invokeMethod("event", arguments: message.merging(["id": id]) { current, _ in current })
        }
        player.view.frame = flutter.view.frame
        #if os(iOS)
        parent.insertSubview(player.view, belowSubview: flutter.view)
        watchPip(player)
        #else
        parent.addSubview(player.view, positioned: .below, relativeTo: flutter.view)
        #endif
        players.append((id, player))
        showThrough()
        result(id)
    }

    private func place(_ player: EmbeddedPlayer, _ args: [String: Any]) {
        guard let flutter = controller() else { return }
        #if os(iOS)
        let scale = flutter.view.window?.screen.scale ?? flutter.view.contentScaleFactor
        #else
        let scale = flutter.view.window?.backingScaleFactor ?? 1
        #endif
        let n = { (key: String) in CGFloat((args[key] as? NSNumber)?.doubleValue ?? 0) / scale }
        player.place(CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height")), fit: args["fit"] as? String ?? "contain")
        showThrough()
    }

    private func close(_ id: Int) {
        guard let index = players.firstIndex(where: { $0.id == id }) else { return }
        let player = players.remove(at: index).player
        player.close()
        showThrough()
        #if os(iOS)
        if pipActive, player === pipOwner { pipChanged(active: false, dismissed: false) }
        #endif
    }

    private func closeAll() {
        players.map { $0.id }.forEach { close($0) }
    }

    /// The Flutter view is transparent as long as something lies under it. On
    /// a Mac that may also be the HDR layer of the app (`VideoLayer`).
    private func showThrough() {
        guard let flutter = controller(), let parent = flutter.view.superview else { return }
        #if os(iOS)
        flutter.isViewOpaque = players.isEmpty
        flutter.view.backgroundColor = players.isEmpty ? .black : .clear
        _ = parent
        #else
        let below = parent.subviews.prefix(while: { $0 !== flutter.view })
        flutter.backgroundColor = below.isEmpty ? .black : .clear
        #endif
    }

    // MARK: iOS

    #if os(iOS)
    /// Sound with the silent switch on, and in the PiP window. Calls and
    /// unplugged headphones pause through the app (pa_media_session).
    private func activateAudio() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            NSLog("apple engine: audio session: %@", "\(error)")
        }
    }

    private weak var pipOwner: EmbeddedPlayer?

    private func watchPip(_ player: EmbeddedPlayer) {
        guard let window = player.pictureInPicture else { return }
        // Before the app is in the background, where Dart pauses a film
        // without a window.
        window.onWillStart = { [weak self, weak player] in
            self?.pipOwner = player
            self?.pipReturns = false
            // The app may be in the background already.
            player?.engine.setVideoSuspended(false)
            self?.pipChanged(active: true, dismissed: false)
        }
        window.onRestore = { [weak self] done in
            self?.pipReturns = true
            done(true)
        }
        window.onActiveChanged = { [weak self, weak player] active in
            guard let self, !active else { return }
            self.pipChanged(active: false, dismissed: !self.pipReturns)
            if UIApplication.shared.applicationState == .background { player?.engine.setVideoSuspended(true) }
        }
        window.onFailure = { [weak self] reason in
            // No window came: the film goes on where it is.
            self?.pipReturns = true
            NSLog("apple engine: picture in picture: %@", reason)
        }
        window.startsAutomatically = autoEnter
    }

    private func pipChanged(active: Bool, dismissed: Bool) {
        guard !down, active != pipActive else { return }
        pipActive = active
        pip.invokeMethod("changed", arguments: ["inPip": active, "dismissed": dismissed])
    }

    private func handlePip(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        let window = players.last?.player.pictureInPicture
        switch call.method {
        case "isSupported":
            result(PictureInPicture.isSupported)
        case "configure":
            autoEnter = args["autoEnter"] as? Bool ?? false
            window?.startsAutomatically = autoEnter
            result(nil)
        case "enter":
            window?.start()
            result(window != nil)
        case "leave":
            pipReturns = true
            (pipOwner?.pictureInPicture ?? window)?.stop()
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
    #endif
}
