// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: plays the vibration with the film on the Taptic Engine.
//
// One long continuous event (the "bed") lies under the film and its intensity
// and sharpness follow the curve that comes from Dart in batches, up to
// 100 ms ahead. Blows are separate transients. Everything is started at a
// time of the engine's clock, so the moment does not depend on when the call
// arrives.
import CoreHaptics
import QuartzCore

final class FilmHapticsPlayer {
    static var isSupported: Bool { CHHapticEngine.capabilitiesForHardware().supportsHaptics }

    /// The clock of the batches: seconds, the same for the whole device.
    static func now() -> TimeInterval { CACurrentMediaTime() }

    /// Core Haptics plays a continuous event for 30 s at most.
    private static let bedLength: TimeInterval = 30
    /// Without news from Dart the bed falls silent this long after its curve.
    private static let patience: TimeInterval = 0.08
    /// The engine rests after a preview.
    private static let idle: TimeInterval = 3
    private static let retryAfter: TimeInterval = 1

    /// Starting the engine takes a while and must not hold up the UI.
    private let queue = DispatchQueue(label: "app.kinolune.haptics.film", qos: .userInteractive)

    private var engine: CHHapticEngine?
    private var running = false
    /// A film is on: the engine stays ready between scenes.
    private var held = false
    private var retryAt: TimeInterval = 0

    private var bed: CHHapticPatternPlayer?
    private var bedEnds: TimeInterval = 0
    private var hits: [(time: TimeInterval, player: CHHapticPatternPlayer)] = []
    private var watchdog: DispatchWorkItem?
    private var rest: DispatchWorkItem?

    func start() {
        queue.async {
            self.held = true
            self.rest?.cancel()
            _ = self.readyEngine()
        }
    }

    func stop() {
        queue.async {
            self.held = false
            self.shutDown()
        }
    }

    /// Nothing more is felt, also of what is planned already.
    func flush() {
        queue.async { self.silence() }
    }

    /// Times of `points` and `hits` are those of `now()`.
    func play(points: [FilmHapticsPoint], hits: [FilmHapticsPoint], ends: Bool) {
        queue.async { self.playNow(points: points, hits: hits, ends: ends) }
    }

    // MARK: - On the queue

    private func playNow(points: [FilmHapticsPoint], hits: [FilmHapticsPoint], ends: Bool) {
        guard let engine = readyEngine() else { return }
        let shift = engine.currentTime - Self.now()
        let soonest = engine.currentTime + 0.002
        do {
            let curve = FilmHapticsCurve.clip(Self.move(points, by: shift), from: soonest)
            if let first = curve.first, let last = curve.last {
                try follow(curve, from: first, on: engine)
                if ends {
                    try bed?.stop(atTime: last.time)
                    bed = nil
                    watchdog?.cancel()
                } else {
                    watch(until: last.time, on: engine)
                }
            } else if ends {
                stopBed()
            }
            try strike(Self.move(hits, by: shift), soonest: soonest, on: engine)
        } catch {
            // The engine is not usable: the next batch starts a new one.
            shutDown()
            retryAt = Self.now() + Self.retryAfter
        }
        restWhenIdle()
    }

    private func follow(_ curve: [FilmHapticsPoint], from first: FilmHapticsPoint, on engine: CHHapticEngine) throws {
        if bed == nil || (curve.last?.time ?? 0) > bedEnds - 1 {
            let next = try engine.makePlayer(with: Self.bedPattern(first))
            try next.start(atTime: first.time)
            try bed?.stop(atTime: first.time)
            bed = next
            bedEnds = first.time + Self.bedLength
        }
        guard let bed else { return }
        for piece in FilmHapticsCurve.pieces(curve) {
            guard let start = piece.first?.time else { continue }
            let controls: [(CHHapticDynamicParameter.ID, KeyPath<FilmHapticsPoint, Float>)] = [
                (.hapticIntensityControl, \.intensity),
                (.hapticSharpnessControl, \.sharpness),
            ]
            for (id, value) in controls {
                try bed.scheduleParameterCurve(
                    CHHapticParameterCurve(
                        parameterID: id,
                        controlPoints: piece.map {
                            CHHapticParameterCurve.ControlPoint(
                                relativeTime: $0.time - start,
                                value: $0[keyPath: value]
                            )
                        },
                        relativeTime: 0
                    ),
                    atTime: start
                )
            }
        }
    }

    private func strike(_ blows: [FilmHapticsPoint], soonest: TimeInterval, on engine: CHHapticEngine) throws {
        hits.removeAll { $0.time < soonest - 0.2 }
        for blow in blows {
            let event = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: blow.intensity),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: blow.sharpness),
                ],
                relativeTime: 0
            )
            let player = try engine.makePlayer(with: CHHapticPattern(events: [event], parameters: []))
            let time = max(blow.time, soonest)
            try player.start(atTime: time)
            hits.append((time, player))
        }
    }

    /// Full strength in the event; the curve turns it down from there.
    private static func bedPattern(_ first: FilmHapticsPoint) throws -> CHHapticPattern {
        try CHHapticPattern(
            events: [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0),
                    ],
                    relativeTime: 0,
                    duration: bedLength
                ),
            ],
            parameters: [
                CHHapticDynamicParameter(
                    parameterID: .hapticIntensityControl, value: first.intensity, relativeTime: 0),
                CHHapticDynamicParameter(
                    parameterID: .hapticSharpnessControl, value: first.sharpness, relativeTime: 0),
            ]
        )
    }

    private static func move(_ points: [FilmHapticsPoint], by shift: TimeInterval) -> [FilmHapticsPoint] {
        points.map { FilmHapticsPoint(time: $0.time + shift, intensity: $0.intensity, sharpness: $0.sharpness) }
    }

    /// If Dart falls silent (a stall, a crash), the motor does not hum on.
    private func watch(until time: TimeInterval, on engine: CHHapticEngine) {
        watchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.stopBed() }
        watchdog = item
        queue.asyncAfter(deadline: .now() + max(0, time - engine.currentTime) + Self.patience, execute: item)
    }

    private func stopBed() {
        watchdog?.cancel()
        watchdog = nil
        // Also one that is only planned to start.
        try? bed?.cancel()
        bed = nil
    }

    private func silence() {
        stopBed()
        for hit in hits { try? hit.player.cancel() }
        hits.removeAll()
    }

    // MARK: - The engine

    private func readyEngine() -> CHHapticEngine? {
        if running, let engine { return engine }
        guard Self.isSupported, Self.now() >= retryAt else { return nil }
        do {
            let ready = try engine ?? makeEngine()
            engine = ready
            try ready.start()
            running = true
            return ready
        } catch {
            engine = nil
            retryAt = Self.now() + Self.retryAfter
            return nil
        }
    }

    private func makeEngine() throws -> CHHapticEngine {
        let created = try CHHapticEngine()
        // No sound of ours next to the film's.
        created.playsHapticsOnly = true
        // Times of the engine's clock must hold between scenes; `stop` and
        // `restWhenIdle` save the battery instead.
        created.isAutoShutdownEnabled = false
        // Both come on another thread. The players of a stopped or reset
        // engine are gone; the next batch starts it again.
        created.stoppedHandler = { [weak self, weak created] _ in
            self?.queue.async { self?.forget(created) }
        }
        created.resetHandler = { [weak self, weak created] in
            self?.queue.async { self?.forget(created) }
        }
        return created
    }

    private func forget(_ stopped: CHHapticEngine?) {
        guard stopped === engine else { return }
        running = false
        watchdog?.cancel()
        watchdog = nil
        bed = nil
        hits.removeAll()
    }

    private func shutDown() {
        rest?.cancel()
        rest = nil
        silence()
        running = false
        let old = engine
        engine = nil
        // Kept until it has stopped.
        old?.stop { _ in _ = old }
    }

    private func restWhenIdle() {
        rest?.cancel()
        guard !held else { return }
        let item = DispatchWorkItem { [weak self] in self?.shutDown() }
        rest = item
        queue.asyncAfter(deadline: .now() + Self.idle, execute: item)
    }
}
