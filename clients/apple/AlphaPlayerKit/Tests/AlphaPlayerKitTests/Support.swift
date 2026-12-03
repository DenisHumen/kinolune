// SPDX-License-Identifier: MPL-2.0

import AlphaPlayerKit
import Foundation
import PACore
import XCTest

/// Test media come from the environment, so nothing binary is committed:
/// - `PA_PLAYER_FIXTURES`: directory from `scripts/make-fixtures.sh`
///   (`contract-1.mkv`, `contract-2.mkv`, `external.srt`).
/// - `PA_QA_MEDIA`: directory with MKV files from QA-002
///   (`scripts/make-qa-media.py`).
/// xcodebuild passes `TEST_RUNNER_<NAME>` to simulator tests as `<NAME>`.
enum TestMedia {
    /// Skips when the variable is unset (local runs without media), but
    /// fails instead when `PA_REQUIRE_MEDIA=1` (CI): media tests can never be
    /// skipped silently there.
    static func directory(_ variable: String) throws -> URL {
        let env = ProcessInfo.processInfo.environment
        guard let path = env[variable], !path.isEmpty else {
            if env["PA_REQUIRE_MEDIA"] == "1" {
                XCTFail("\(variable) is not set but PA_REQUIRE_MEDIA=1")
                throw TestMediaMissing()
            }
            throw XCTSkip("\(variable) is not set; see scripts/test.sh")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    struct TestMediaMissing: Error {}

    /// The contract fixture: two items of 12 s and 10 s with two audio
    /// tracks (eng default, rus) and one subtitle track that is off.
    static func contractFixture() throws -> ContractFixture {
        let dir = try directory("PA_PLAYER_FIXTURES")
        let item = { (name: String) in MediaSource(uri: dir.appendingPathComponent(name).absoluteString, title: name) }
        return ContractFixture(
            items: [item("contract-1.mkv"), item("contract-2.mkv")],
            durationsMs: [12_000, 10_000],
            broken: MediaSource(uri: dir.appendingPathComponent("missing.mkv").absoluteString, title: nil),
            externalSubtitle: dir.appendingPathComponent("external.srt").absoluteString
        )
    }
}

extension MPVEngineConfiguration {
    /// No sound device and no picture: decoding and timing as in real
    /// playback, deterministic on CI simulators.
    static var headless: MPVEngineConfiguration {
        MPVEngineConfiguration(
            videoOutput: .none,
            audioOutput: "null",
            hardwareDecoding: false,
            logLevel: "warn",
            log: { level, prefix, text in
                print("[mpv \(level)] \(prefix): \(text)", terminator: text.hasSuffix("\n") ? "" : "\n")
            }
        )
    }
}

/// Polls `condition` every `poll` seconds until it holds or `timeout`
/// passes; returns whether it held. For waits on a real engine, where a
/// slow, shared CI simulator can take many times longer than a desktop.
@discardableResult
func waitUntil(timeout: TimeInterval, poll: TimeInterval = 0.05, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if condition() { return true }
        if Date() >= deadline { return false }
        Thread.sleep(forTimeInterval: poll)
    }
}

extension MPVEngine {
    /// The playback clock of mpv (`time-pos`) in ms, read without sending
    /// an event; `nil` while nothing is loaded.
    var playbackClockMs: Double? {
        mpvProperty("time-pos").flatMap(Double.init).map { $0 * 1000 }
    }

    /// The audio clock of mpv (`audio-pts`) in ms; `nil` without audio.
    var audioClockMs: Double? {
        mpvProperty("audio-pts").flatMap(Double.init).map { $0 * 1000 }
    }
}

/// Contract harness over a real `MPVEngine`.
///
/// `advance(ms)` lets `ms` of *playback* time pass, as the contract asks,
/// not just `ms` of wall time: on a busy CI simulator mpv can fall behind
/// the wall clock (audio underruns, A/V desync; 2 s of sleep once gave
/// 1.2 s of playback). It waits at least `ms` of wall time, then until the
/// mpv clock has moved `ms × rate` from where it was, or playback left that
/// line (paused, ended, next item, restarted by repeat, error), with a
/// generous deadline. Because waiting for the clock alone would make the
/// `rate` case prove nothing, every playing advance also checks the speed
/// of the clock against the wall: never faster than the rate (the whole
/// span, which stalls only slow down), and for rates above 1 at least one
/// 1 s stretch clearly faster than normal speed (stalls do not hide that).
final class MPVHarness: PlayerEngineHarness, @unchecked Sendable {
    let mpv: MPVEngine
    private let fx: ContractFixture
    /// Harness checks that failed; the test fails on any.
    private(set) var problems: [String] = []

    /// How long a load, seek or command may take to settle.
    static let settleTimeout: TimeInterval = 60
    /// Longest wall time for `ms` of playback on a slow simulator.
    static func playbackDeadline(_ ms: UInt64) -> TimeInterval {
        max(30, Double(ms) / 1000 * 15)
    }

    init(fixture: ContractFixture, configuration: MPVEngineConfiguration = .headless) throws {
        mpv = try MPVEngine(configuration: configuration)
        fx = fixture
    }

    func engine() -> PlayerEngine {
        mpv
    }

    func fixture() -> ContractFixture {
        fx
    }

    func advance(ms: UInt64) {
        settle("advance(\(ms)) start")
        guard ms > 0 else { return }
        let start = mpv.state()
        let wallStart = Date()
        let minimumWall = Double(ms) / 1000
        guard start.loaded, start.playing, let from = mpv.playbackClockMs else {
            // Paused or nothing open: wall time only, so "the position does
            // not move" is checked over the full span.
            Thread.sleep(forTimeInterval: minimumWall)
            settle("advance(\(ms)) paused")
            return
        }
        let rate = start.rate
        let target = from + Double(ms) * rate
        // (wall s, clock ms) while playback stays on the same line.
        var samples: [(wall: TimeInterval, clock: Double)] = [(0, from)]
        var onLine = true
        let reached = waitUntil(timeout: Self.playbackDeadline(ms), poll: 0.02) {
            let wall = Date().timeIntervalSince(wallStart)
            if onLine {
                let s = mpv.state()
                let clock = mpv.playbackClockMs
                if !s.loaded || !s.playing || s.completed || s.error != nil
                    || s.playlistIndex != start.playlistIndex || s.rate != rate
                    || clock == nil || clock! + 500 < from {
                    onLine = false
                } else if let clock {
                    samples.append((wall, clock))
                }
            }
            guard wall >= minimumWall else { return false }
            return !onLine || (samples.last?.clock ?? from) >= target
        }
        if !reached {
            print("advance(\(ms)): playback clock at \(Int(samples.last?.clock ?? from)) ms, wanted \(Int(target)) ms, "
                + "after \(Int(Self.playbackDeadline(ms))) s")
        }
        checkSpeed(samples, rate: rate, ms: ms)
        settle("advance(\(ms)) end")
    }

    /// The clock must run at `rate`: never faster over the whole span, and
    /// for a rate above 1 clearly faster than 1× in some 1 s stretch.
    private func checkSpeed(_ samples: [(wall: TimeInterval, clock: Double)], rate: Double, ms: UInt64) {
        guard let first = samples.first, let last = samples.last, last.wall - first.wall >= 1 else { return }
        let overall = (last.clock - first.clock) / 1000 / (last.wall - first.wall)
        if overall > rate * 1.25 {
            problems.append("advance(\(ms)) at rate \(rate): clock ran at \(fmt(overall))× over \(fmt(last.wall - first.wall)) s")
        }
        guard rate > 1, last.wall - first.wall >= 1 else { return }
        var best = 0.0
        var j = 0
        for i in samples.indices {
            while j < samples.count, samples[j].wall - samples[i].wall < 1 { j += 1 }
            guard j < samples.count else { break }
            let speed = (samples[j].clock - samples[i].clock) / 1000 / (samples[j].wall - samples[i].wall)
            best = max(best, speed)
        }
        let wanted = (1 + rate) / 2
        if best < wanted {
            problems.append("advance(\(ms)) at rate \(rate): fastest 1 s stretch ran at \(fmt(best))×, wanted at least \(fmt(wanted))×")
        }
        print("advance(\(ms)) at rate \(rate): overall \(fmt(overall))×, fastest 1 s \(fmt(best))×")
    }

    private func settle(_ what: String) {
        if !mpv.settle(timeout: Self.settleTimeout) {
            print("\(what): engine did not settle in \(Int(Self.settleTimeout)) s")
        }
    }

    private func fmt(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
