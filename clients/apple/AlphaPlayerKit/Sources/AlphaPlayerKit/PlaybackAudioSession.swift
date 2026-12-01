// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: AVAudioSession for video playback on iOS, iPadOS and tvOS:
// sound with the silent switch on, in the background (with the `audio`
// background mode of the app) and in picture in picture; interruptions and
// unplugged headphones pause, AirPlay is reported.

#if canImport(AVFoundation)
import AVFoundation
import Foundation
import PACore

/// Where the sound goes.
public struct AudioRoute: Equatable {
    /// Name of the output ("AirPods", "Living Room", "Speaker").
    public var name: String
    /// AirPlay (Apple TV, AirPlay speakers).
    public var airPlay: Bool
    /// Not the built-in speaker or receiver.
    public var external: Bool

    public init(name: String, airPlay: Bool, external: Bool) {
        self.name = name
        self.airPlay = airPlay
        self.external = external
    }
}

#if os(iOS) || os(tvOS)
/// The app's audio session while a player is open.
public final class PlaybackAudioSession: @unchecked Sendable {
    private let engine: PlayerEngine
    private let session: AVAudioSession
    private var observers: [NSObjectProtocol] = []
    private var resumeAfterInterruption = false

    /// Called on the main thread when the output changes, and once on `activate()`.
    public var onRouteChange: ((AudioRoute) -> Void)?

    public init(engine: PlayerEngine, session: AVAudioSession = .sharedInstance()) {
        self.engine = engine
        self.session = session
    }

    /// `.playback` with the movie mode: plays with the silent switch on and
    /// in the background, AirPlay and Bluetooth allowed.
    public func activate() throws {
        try session.setCategory(.playback, mode: .moviePlayback, options: [])
        try session.setActive(true)
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in self?.interrupted(note) })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
        ) { [weak self] note in self?.routeChanged(note) })
        let route = currentRoute
        onMain { self.onRouteChange?(route) }
    }

    /// Lets other apps' audio resume.
    public func deactivate() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    public var currentRoute: AudioRoute {
        Self.route(session.currentRoute)
    }

    static func route(_ description: AVAudioSessionRouteDescription) -> AudioRoute {
        let outputs = description.outputs
        let builtIn: Set<AVAudioSession.Port> = [.builtInSpeaker, .builtInReceiver]
        return AudioRoute(
            name: outputs.map(\.portName).joined(separator: ", "),
            airPlay: outputs.contains { $0.portType == .airPlay },
            external: outputs.contains { !builtIn.contains($0.portType) }
        )
    }

    private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            // The system already stopped the sound; keep the engine in step.
            resumeAfterInterruption = engine.state().playing
            try? engine.pause()
        case .ended:
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            if resumeAfterInterruption, options.contains(.shouldResume) {
                try? session.setActive(true)
                try? engine.play()
            }
            resumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func routeChanged(_ note: Notification) {
        if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
           AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable {
            // Headphones unplugged or AirPlay lost: never blast the speaker.
            try? engine.pause()
        }
        onRouteChange?(currentRoute)
    }
}
#endif
#endif
