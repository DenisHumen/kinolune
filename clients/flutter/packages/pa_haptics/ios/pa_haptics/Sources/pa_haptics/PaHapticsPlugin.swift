// SPDX-License-Identifier: MPL-2.0
//
// UI-062: channel `app.kinolune/haptics` on iOS and iPadOS.
// - `play {event, intensity}` → true when something was played;
// - `capabilities` → `{coreHaptics}`.
// `FilmHapticsChannel` (PLAY-023) serves the vibration with the film.
import CoreHaptics
import Flutter
import UIKit

public final class PaHapticsPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "app.kinolune/haptics", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(PaHapticsPlugin(), channel: channel)
        _ = FilmHapticsChannel(messenger: registrar.messenger())
    }

    private let player = HapticPlayer()

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "play":
            let args = call.arguments as? [String: Any]
            guard let name = args?["event"] as? String else {
                result(false)
                return
            }
            result(player.play(name, intensity: HapticIntensity(name: args?["intensity"] as? String)))
        case "capabilities":
            result(["coreHaptics": player.supportsCoreHaptics])
        default:
            result(FlutterMethodNotImplemented)
        }
    }
}

/// Plays recipes on the main thread (where Flutter calls the channel).
final class HapticPlayer {
    let supportsCoreHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine: CHHapticEngine?
    private var impacts: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]
    private lazy var selection = UISelectionFeedbackGenerator()
    private lazy var notification = UINotificationFeedbackGenerator()

    func play(_ name: String, intensity: HapticIntensity) -> Bool {
        guard let recipe = HapticRecipes.table[name] else { return false }
        if let pieces = recipe.pieces, supportsCoreHaptics, playCore(pieces, intensity) {
            return true
        }
        playUIKit(recipe.uikit, intensity)
        return true
    }

    private func coreEngine() -> CHHapticEngine? {
        if let engine { return engine }
        guard let created = try? CHHapticEngine() else { return nil }
        // Haptics only: no audio session of ours next to the player's.
        created.playsHapticsOnly = true
        // Stops itself when idle (battery); started again before each play.
        created.isAutoShutdownEnabled = true
        created.resetHandler = { [weak created] in try? created?.start() }
        engine = created
        return created
    }

    private func playCore(_ pieces: [HapticPiece], _ intensity: HapticIntensity) -> Bool {
        guard let engine = coreEngine() else { return false }
        do {
            try engine.start()
            let pattern = try HapticRecipes.pattern(pieces, intensity)
            try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            return false
        }
    }

    private func playUIKit(_ feedback: UIKitFeedback, _ intensity: HapticIntensity) {
        switch feedback {
        case let .impact(style, value):
            let generator = impacts[style] ?? UIImpactFeedbackGenerator(style: style)
            impacts[style] = generator
            generator.impactOccurred(intensity: CGFloat(intensity.scale(value)))
            generator.prepare()
        case .selection:
            selection.selectionChanged()
            selection.prepare()
        case let .notification(type):
            notification.notificationOccurred(type)
        }
    }
}
