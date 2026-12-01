// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: Now Playing, remote commands, the event hub and the sample
// buffer renderer behind picture in picture.

import AlphaPlayerKit
import Foundation
import PACore
import XCTest
#if canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif

final class EngineEventHubTests: XCTestCase {
    func testHubFoldsEventsLikeTheEngine() throws {
        let harness = mockEngineHarness()
        let engine = harness.engine()
        let hub = EngineEventHub()
        var seen: [EngineEvent] = []
        hub.add { event, _ in seen.append(event) }
        engine.setListener(listener: hub)
        try engine.openMedia(request: OpenRequest(items: harness.fixture().items, index: 0, startPositionMs: 0, play: true))
        harness.advance(ms: 1500)
        XCTAssertFalse(seen.isEmpty)
        XCTAssertEqual(engineStateToJson(state: hub.state), engineStateToJson(state: engine.state()))
        try engine.closeEngine()
    }
}

#if canImport(MediaPlayer)
final class NowPlayingTests: XCTestCase {
    private func state(_ change: (inout EngineState) -> Void) -> EngineState {
        var state = engineStateDefault()
        change(&state)
        return state
    }

    func testInfoOfAPlayingItem() {
        let playing = state {
            $0.loaded = true
            $0.playing = true
            $0.rate = 1.5
            $0.positionMs = 30000
            $0.durationMs = 120_000
            $0.playlistIndex = 1
        }
        let info = NowPlayingInfo.make(
            state: playing, item: NowPlayingItem(title: "Episode 2", subtitle: "Show · S1"), queueCount: 3
        )
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Episode 2")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Show · S1")
        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? Double, 120)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 30)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.5)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int, 1)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, 3)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyMediaType] as? UInt, MPNowPlayingInfoMediaType.video.rawValue)
        XCTAssertNil(info[MPNowPlayingInfoPropertyIsLiveStream])
    }

    func testPausedOrBufferingHasRateZeroAndLiveHasNoDuration() {
        let paused = state {
            $0.loaded = true
            $0.positionMs = 1000
        }
        XCTAssertEqual(NowPlayingInfo.make(state: paused, item: nil, queueCount: 1)[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        let buffering = state {
            $0.loaded = true
            $0.playing = true
            $0.buffering = true
            $0.durationMs = 5000
        }
        XCTAssertEqual(NowPlayingInfo.make(state: buffering, item: nil, queueCount: 1)[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        let info = NowPlayingInfo.make(state: paused, item: nil, queueCount: 1)
        XCTAssertNil(info[MPMediaItemPropertyPlaybackDuration])
        XCTAssertEqual(info[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertNil(info[MPMediaItemPropertyTitle])
    }

    /// Lock screen and headphone commands drive the engine (Rust mock
    /// engine with a virtual clock, so the test needs no media).
    func testRemoteCommandsDriveTheEngine() throws {
        let harness = mockEngineHarness()
        let engine = harness.engine()
        let fixture = harness.fixture()
        let session = NowPlayingSession(
            engine: engine, items: fixture.items.map { NowPlayingItem(title: $0.title) }
        )
        defer { session.close() }

        XCTAssertEqual(session.handle(.pause), .noActionableNowPlayingItem, "nothing open yet")
        try engine.openMedia(request: OpenRequest(items: fixture.items, index: 0, startPositionMs: 0, play: false))
        harness.advance(ms: 0)

        XCTAssertEqual(session.handle(.togglePlayPause), .success)
        harness.advance(ms: 2000)
        XCTAssertTrue(engine.state().playing)
        XCTAssertEqual(session.handle(.togglePlayPause), .success)
        harness.advance(ms: 0)
        XCTAssertFalse(engine.state().playing)

        XCTAssertEqual(session.handle(.seek(toMs: 5000)), .success)
        harness.advance(ms: 0)
        XCTAssertEqual(engine.state().positionMs, 5000)

        XCTAssertEqual(session.handle(.skip(seconds: -NowPlayingSession.skipInterval)), .success)
        harness.advance(ms: 0)
        XCTAssertEqual(engine.state().positionMs, 0, "skip back clamps at the start")

        XCTAssertEqual(session.handle(.skip(seconds: 3)), .success)
        harness.advance(ms: 0)
        XCTAssertEqual(engine.state().positionMs, 3000)

        XCTAssertEqual(session.handle(.rate(1.5)), .success)
        harness.advance(ms: 0)
        XCTAssertEqual(engine.state().rate, 1.5)

        XCTAssertEqual(session.handle(.next), .success)
        harness.advance(ms: 0)
        XCTAssertEqual(engine.state().playlistIndex, 1)
        XCTAssertEqual(session.handle(.next), .noSuchContent, "no item after the last one")
        XCTAssertEqual(session.handle(.previous), .success)
        harness.advance(ms: 0)
        XCTAssertEqual(engine.state().playlistIndex, 0)

        try engine.closeEngine()
        XCTAssertEqual(session.handle(.play), .commandFailed)
    }
}
#endif

#if canImport(AVFoundation) && canImport(QuartzCore)
/// mpv draws into an AVSampleBufferDisplayLayer (the PiP layer) and gives
/// the video back afterwards; playback goes on through both switches.
final class SampleBufferRendererTests: XCTestCase {
    func testFramesReachTheDisplayLayerAndVideoComesBack() throws {
        let fixture = try TestMedia.contractFixture()
        let engine = try MPVEngine(configuration: .headless)
        defer { try? engine.closeEngine() }
        try engine.openMedia(request: OpenRequest(items: [fixture.items[0]], index: 0, startPositionMs: 0, play: true))
        XCTAssertTrue(engine.settle(timeout: 15))
        XCTAssertTrue(engine.state().loaded)

        let renderer = MPVSampleBufferRenderer(engine: engine)
        renderer.renderBox = CGSize(width: 320, height: 180)
        try renderer.start()
        XCTAssertTrue(renderer.isRunning)
        XCTAssertEqual(engine.mpvProperty("vo"), "libmpv")
        XCTAssertTrue(wait(timeout: 10) { renderer.framesRendered >= 5 }, "frames: \(renderer.framesRendered)")

        let before = engine.state().positionMs
        renderer.stop()
        XCTAssertFalse(renderer.isRunning)
        XCTAssertEqual(engine.mpvProperty("vo"), "null", "back to the configured output")

        engine.setVideoSuspended(true)
        Thread.sleep(forTimeInterval: 1)
        engine.setVideoSuspended(false)
        XCTAssertTrue(engine.settle(timeout: 5))
        XCTAssertGreaterThan(engine.state().positionMs, before, "playback went on")
        XCTAssertTrue(engine.state().playing)

        // A renderer still running when the engine closes must not hang it.
        let second = MPVSampleBufferRenderer(engine: engine)
        try second.start()
        try engine.closeEngine()
        XCTAssertFalse(second.isRunning)
        XCTAssertThrowsError(try MPVSampleBufferRenderer(engine: engine).start())
    }

    private func wait(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }
}
#endif
