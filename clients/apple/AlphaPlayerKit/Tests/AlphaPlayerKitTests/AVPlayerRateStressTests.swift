// SPDX-License-Identifier: MPL-2.0
// BUG-300: the picture must go on after quick changes of the speed. In CI the
// clock of AVPlayer froze now and then in the `rate` case of the contract.
// Only by hand, it takes a minute: PA_RATE_STRESS=<rounds> (in a simulator
// TEST_RUNNER_PA_RATE_STRESS).

#if canImport(AVFoundation)
import AlphaPlayerKit
import AVFoundation
import Foundation
import PACore
import XCTest

final class AVPlayerRateStressTests: XCTestCase {
    func testQuickSpeedChangesDoNotFreezeTheClock() throws {
        guard let rounds = ProcessInfo.processInfo.environment["PA_RATE_STRESS"].flatMap(Int.init), rounds > 0 else {
            throw XCTSkip("PA_RATE_STRESS is not set")
        }
        let film = try TestMedia.directory("PA_PLAYER_FIXTURES").appendingPathComponent("contract-1.mp4")
        var frozen: [String] = []
        var recovered = 0
        for round in 0 ..< rounds {
            let engine = AVPlayerEngine(configuration: AVPlayerEngineConfiguration(muted: true, allowsExternalPlayback: false))
            defer { try? engine.closeEngine() }
            try engine.openMedia(request: OpenRequest(
                items: [MediaSource(uri: film.absoluteString, title: nil)], index: 0, startPositionMs: 0, play: true
            ))
            XCTAssertTrue(wait(20) { engine.state().loaded }, "round \(round): not loaded")
            // What the contract does: several speeds at once, just after the start.
            for rate in [0.5, 2.0, 1.5] { try engine.setRate(rate: rate) }
            let from = engine.playbackClockMs ?? 0
            let started = Date()
            if wait(8, until: { (engine.playbackClockMs ?? 0) > from + 200 }) {
                // The engine brings a frozen clock back after two seconds.
                if Date().timeIntervalSince(started) > 1.9 { recovered += 1 }
                continue
            }
            let before = describe(engine.player)
            // Does the same speed once more bring it back?
            try engine.setRate(rate: 1.5)
            let again = wait(3) { (engine.playbackClockMs ?? 0) > from + 200 }
            try engine.pause()
            try engine.play()
            let restarted = wait(3) { (engine.playbackClockMs ?? 0) > from + 200 }
            frozen.append("round \(round): \(before); speed again: \(again); pause and play: \(restarted)")
        }
        print("BUG-300: \(recovered) of \(rounds) froze and went on by themselves")
        XCTAssertTrue(frozen.isEmpty, "\(frozen.count) of \(rounds) froze\n" + frozen.joined(separator: "\n"))
    }

    /// The main run loop turns meanwhile, as in an app.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !done() {
            if Date() >= end { return false }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        return true
    }

    private func describe(_ player: AVPlayer) -> String {
        let timebase = player.currentItem?.timebase.map { "\(CMTimebaseGetRate($0))" } ?? "none"
        return "rate \(player.rate), timebase \(timebase), status \(player.timeControlStatus.rawValue), "
            + "waits for \(player.reasonForWaitingToPlay?.rawValue ?? "nothing"), "
            + "ready to keep up \(player.currentItem?.isPlaybackLikelyToKeepUp ?? false), "
            + "at \(CMTimeGetSeconds(player.currentTime())) s, error \(player.currentItem?.error.map { "\($0)" } ?? "none")"
    }
}
#endif
