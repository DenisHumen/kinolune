// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: Flutter plugin of the Apple player (iOS, iPadOS, macOS).

#if os(iOS)
import Flutter
import UIKit
#elseif os(macOS)
import AppKit
import FlutterMacOS
#endif
import AlphaPlayerKit
import Foundation

/// `pa_player_apple` channel of the app engine: `open` shows the player and
/// answers with the final engine state (JSON) when it closes; `prewarmOsd`
/// starts the OSD engine in advance; `isPictureInPictureSupported`.
public final class PaPlayerApplePlugin: NSObject, FlutterPlugin {
    /// Registers the app's plugins on each OSD engine, e.g. in AppDelegate:
    /// `PaPlayerApplePlugin.osdPluginRegistrant = { GeneratedPluginRegistrant.register(with: $0) }`
    /// (macOS: `{ RegisterGeneratedPlugins(registry: $0) }`).
    public static var osdPluginRegistrant: ((FlutterPluginRegistry) -> Void)? {
        get { OsdEngines.registrant }
        set { OsdEngines.registrant = newValue }
    }

    private static let defaultEntrypoint = "osdMain"
    #if os(macOS)
    private weak var hostView: NSView?
    #endif
    private var session: PlayerSession?
    /// PLAY-APL-014: the engine under the app's own player screen.
    private var appEngine: AppEngineHost?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let plugin = PaPlayerApplePlugin()
        #if os(iOS)
        let messenger = registrar.messenger()
        #elseif os(macOS)
        let messenger = registrar.messenger
        plugin.hostView = registrar.view
        #endif
        let channel = FlutterMethodChannel(name: "pa_player_apple", binaryMessenger: messenger)
        registrar.addMethodCallDelegate(plugin, channel: channel)
        plugin.appEngine = AppEngineHost(messenger: messenger) { registrar.viewController as? FlutterViewController }
        #if os(iOS)
        // Tells the plugin when the Flutter engine goes.
        registrar.publish(plugin)
        #endif
    }

    #if os(iOS)
    public func detachFromEngine(for _: FlutterPluginRegistrar) {
        appEngine?.shutDown()
        appEngine = nil
    }
    #endif

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "open":
            open(args, result)
        case "prewarmOsd":
            OsdEngines.prewarm(entrypoint: args["osd_entrypoint"] as? String ?? Self.defaultEntrypoint)
            result(nil)
        case "isPictureInPictureSupported":
            result(PictureInPicture.isSupported)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func open(_ args: [String: Any], _ result: @escaping FlutterResult) {
        guard session == nil else {
            result(FlutterError(code: "busy", message: "the player is already open", details: nil))
            return
        }
        guard let json = args["request"] as? String, let request = PlayerRequest(json: json) else {
            result(FlutterError(code: "invalid_argument", message: "bad request", details: nil))
            return
        }
        let entrypoint = (args["native_osd"] as? Bool) == true
            ? nil
            : args["osd_entrypoint"] as? String ?? Self.defaultEntrypoint
        #if os(iOS)
        guard let host = Self.topViewController() else {
            result(FlutterError(code: "no_view", message: "no view controller to present the player", details: nil))
            return
        }
        #elseif os(macOS)
        guard let window = hostView?.window ?? NSApp.keyWindow ?? NSApp.mainWindow else {
            result(FlutterError(code: "no_view", message: "no window to show the player", details: nil))
            return
        }
        #endif
        let session: PlayerSession
        do {
            session = try PlayerSession(request: request, osdEntrypoint: entrypoint) { [weak self] state in
                self?.session = nil
                result(state)
            }
        } catch {
            result(FlutterError(code: "internal", message: "\(error)", details: nil))
            return
        }
        self.session = session
        #if os(iOS)
        session.controller.present(from: host)
        #elseif os(macOS)
        session.controller.present(in: window)
        #endif
        do {
            try session.start()
        } catch {
            // The engine reports load failures as events; this is a refused open.
            NSLog("pa_player_apple: open: %@", "\(error)")
            session.close()
        }
    }

    #if os(iOS)
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
    #endif
}
