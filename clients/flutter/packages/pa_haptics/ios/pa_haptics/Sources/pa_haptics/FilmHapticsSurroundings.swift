// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: where the sound goes, the battery, other screens and whether the
// phone is held. The rules themselves are in Dart (`FilmHapticsGate`).
import AVFoundation
import CoreMotion
import UIKit

/// Main thread only, except the motion samples.
final class FilmHapticsSurroundings {
    var onChange: (([String: Any]) -> Void)?
    var onHold: (([String: Any]) -> Void)?

    private var watching = false
    private var batteryWasWatched = false
    private let motion = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "app.kinolune.haptics.hold"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private static let changes: [Notification.Name] = [
        AVAudioSession.routeChangeNotification,
        UIScreen.didConnectNotification,
        UIScreen.didDisconnectNotification,
        UIDevice.batteryLevelDidChangeNotification,
        .NSProcessInfoPowerStateDidChange,
    ]

    func start() {
        if !watching {
            watching = true
            batteryWasWatched = UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled = true
            for name in Self.changes {
                NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: nil)
            }
            startMotion()
        }
        report()
    }

    func stop() {
        guard watching else { return }
        watching = false
        for name in Self.changes {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        UIDevice.current.isBatteryMonitoringEnabled = batteryWasWatched
        motion.stopDeviceMotionUpdates()
    }

    /// Some of these arrive on other threads.
    @objc private func changed() {
        DispatchQueue.main.async { [weak self] in self?.report() }
    }

    private func report() {
        guard watching else { return }
        onChange?([
            "routes": AVAudioSession.sharedInstance().currentRoute.outputs.map { Self.route($0.portType) },
            "externalDisplay": UIScreen.screens.count > 1,
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            // Negative: unknown (the simulator).
            "battery": Double(UIDevice.current.batteryLevel),
        ])
    }

    /// Names of Dart's `SoundRoute`.
    static func route(_ port: AVAudioSession.Port) -> String {
        switch port {
        case .builtInSpeaker, .builtInReceiver: return "speaker"
        // Bluetooth speakers and hearing aids too: the sound is not in the phone.
        case .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: return "headphones"
        case .airPlay: return "airplay"
        case .HDMI: return "display"
        default: return "other"
        }
    }

    // MARK: - Hold

    private static let samplesPerSecond = 10

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1 / Double(Self.samplesPerSecond)
        var second: [CMAcceleration] = []
        // Only `gravity`: the sensors are fused, so shaking (our own vibration
        // too) does not move it, but the smallest turn of a hand does.
        motion.startDeviceMotionUpdates(to: motionQueue) { [weak self] sample, _ in
            guard let sample else { return }
            second.append(sample.gravity)
            guard second.count >= Self.samplesPerSecond else { return }
            let hold = Self.hold(second)
            second.removeAll(keepingCapacity: true)
            DispatchQueue.main.async {
                guard let self, self.watching else { return }
                self.onHold?(hold)
            }
        }
    }

    /// How far gravity turned from its mean direction, degrees.
    static func hold(_ samples: [CMAcceleration]) -> [String: Any] {
        let n = Double(max(1, samples.count))
        let x = samples.reduce(0) { $0 + $1.x } / n
        let y = samples.reduce(0) { $0 + $1.y } / n
        let z = samples.reduce(0) { $0 + $1.z } / n
        let length = (x * x + y * y + z * z).squareRoot()
        var tilt = 0.0
        for s in samples {
            // The cross product keeps small angles exact, acos does not.
            let cx = s.y * z - s.z * y
            let cy = s.z * x - s.x * z
            let cz = s.x * y - s.y * x
            let cross = (cx * cx + cy * cy + cz * cz).squareRoot()
            let dot = s.x * x + s.y * y + s.z * z
            tilt = max(tilt, atan2(cross, dot) * 180 / .pi)
        }
        return [
            "seconds": n / Double(samplesPerSecond),
            "tilt": tilt,
            // Gravity points out of the screen: it looks down.
            "faceDown": length > 0 && z / length > 0.85,
        ]
    }
}
