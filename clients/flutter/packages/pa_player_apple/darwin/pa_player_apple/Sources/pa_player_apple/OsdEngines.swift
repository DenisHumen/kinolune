// SPDX-License-Identifier: MPL-2.0

#if os(iOS)
import Flutter
#elseif os(macOS)
import FlutterMacOS
#endif
import Foundation

/// The OSD Flutter engine: a second engine running the OSD entrypoint
/// (`osdMain` by default) of the app's Dart code above the video, as on
/// Android (ADR-0008). One engine per player; `prewarm` starts the next one
/// ahead of time so opening the player does not wait for Dart to start.
enum OsdEngines {
    private static var warm: (entrypoint: String, engine: FlutterEngine)?
    private static var counter = 0

    /// Registers the app's plugins on an OSD engine. Set from the app
    /// (`PaPlayerApplePlugin.osdPluginRegistrant`); without it the OSD has
    /// only the player channels.
    static var registrant: ((FlutterPluginRegistry) -> Void)?

    static func prewarm(entrypoint: String) {
        if let warm, warm.entrypoint == entrypoint { return }
        drop()
        if let engine = start(entrypoint: entrypoint) {
            warm = (entrypoint, engine)
        }
    }

    /// The prewarmed engine for `entrypoint`, or a new one.
    static func take(entrypoint: String) -> FlutterEngine? {
        if let warm, warm.entrypoint == entrypoint {
            self.warm = nil
            return warm.engine
        }
        drop()
        return start(entrypoint: entrypoint)
    }

    static func dispose(_ engine: FlutterEngine) {
        #if os(iOS)
        engine.viewController = nil
        engine.destroyContext()
        #elseif os(macOS)
        engine.shutDownEngine()
        #endif
    }

    private static func drop() {
        if let warm { dispose(warm.engine) }
        warm = nil
    }

    private static func start(entrypoint: String) -> FlutterEngine? {
        counter += 1
        #if os(iOS)
        let engine = FlutterEngine(name: "pa_player_apple.osd.\(counter)", project: nil, allowHeadlessExecution: true)
        guard engine.run(withEntrypoint: entrypoint) else { return nil }
        #elseif os(macOS)
        let engine = FlutterEngine(name: "pa_player_apple.osd.\(counter)", project: nil, allowHeadlessExecution: true)
        guard engine.run(withEntrypoint: entrypoint) else { return nil }
        #endif
        registrant?(engine)
        return engine
    }
}
