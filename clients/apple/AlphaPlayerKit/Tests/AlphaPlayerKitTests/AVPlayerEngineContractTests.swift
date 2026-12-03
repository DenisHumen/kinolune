// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-002: AVPlayerEngine against the PlayerEngine contract of the core
// (pa_playback::contract::CASES, run from Rust over UniFFI), on the MP4
// fixtures of scripts/make-fixtures.sh.
//
// Opt-in until the first run on a Mac: PA_AVPLAYER_CONTRACT=1 (simulators:
// TEST_RUNNER_PA_AVPLAYER_CONTRACT=1) together with PA_PLAYER_FIXTURES.

#if canImport(AVFoundation)
import AlphaPlayerKit
import Foundation
import PACore
import XCTest

extension TestMedia {
    /// The contract fixture as MP4 (H.264, AAC eng default + AAC rus,
    /// mov_text eng off): what AVPlayer plays.
    static func avPlayerContractFixture() throws -> ContractFixture {
        let env = ProcessInfo.processInfo.environment
        guard env["PA_AVPLAYER_CONTRACT"] == "1" else {
            throw XCTSkip("PA_AVPLAYER_CONTRACT is not 1; the AVPlayer contract run is opt-in (PLAY-APL-002)")
        }
        let dir = try directory("PA_PLAYER_FIXTURES")
        let item = { (name: String) in MediaSource(uri: dir.appendingPathComponent(name).absoluteString, title: name) }
        return ContractFixture(
            items: [item("contract-1.mp4"), item("contract-2.mp4")],
            durationsMs: [12_000, 10_000],
            broken: MediaSource(uri: dir.appendingPathComponent("missing.mp4").absoluteString, title: nil),
            externalSubtitle: dir.appendingPathComponent("external.srt").absoluteString
        )
    }
}

/// Contract harness over a real `AVPlayerEngine`: `advance(ms)` waits `ms`
/// of wall time, then until the playback clock has moved `ms × rate` or
/// playback left that line (paused, ended, next item, error), with a
/// generous deadline for slow CI simulators.
final class AVPlayerHarness: PlayerEngineHarness, @unchecked Sendable {
    let player: AVPlayerEngine
    private let fx: ContractFixture

    static let settleTimeout: TimeInterval = 60

    init(fixture: ContractFixture) {
        player = AVPlayerEngine(configuration: AVPlayerEngineConfiguration(muted: true, allowsExternalPlayback: false))
        fx = fixture
    }

    func engine() -> PlayerEngine {
        player
    }

    func fixture() -> ContractFixture {
        fx
    }

    func advance(ms: UInt64) {
        settle()
        guard ms > 0 else { return }
        let start = player.state()
        let wallStart = Date()
        guard start.loaded, start.playing, let from = player.playbackClockMs else {
            Thread.sleep(forTimeInterval: Double(ms) / 1000)
            settle()
            return
        }
        let target = from + Double(ms) * start.rate
        waitUntil(timeout: max(30, Double(ms) / 1000 * 15), poll: 0.02) {
            let s = player.state()
            let left = !s.loaded || !s.playing || s.completed || s.error != nil
                || s.playlistIndex != start.playlistIndex
            let clock = player.playbackClockMs ?? from
            return Date().timeIntervalSince(wallStart) >= Double(ms) / 1000 && (left || clock >= target || clock + 500 < from)
        }
        settle()
    }

    private func settle() {
        if !player.settle(timeout: Self.settleTimeout) {
            print("AVPlayerEngine did not settle in \(Int(Self.settleTimeout)) s")
        }
    }
}

final class AVPlayerEngineContractTests: XCTestCase {
    private func run(_ name: String) throws {
        let harness = try AVPlayerHarness(fixture: TestMedia.avPlayerContractFixture())
        defer { try? harness.player.closeEngine() }
        if let failure = playerEngineContractRun(name: name, harness: harness) {
            XCTFail("\(name): \(failure)")
        }
    }

    func testKind() {
        XCTAssertEqual(AVPlayerEngine().kind(), .avFoundation)
    }

    func testCommandsBeforeOpen() throws {
        let engine = AVPlayerEngine(configuration: AVPlayerEngineConfiguration(muted: true))
        defer { try? engine.closeEngine() }
        XCTAssertThrowsError(try engine.play())
        XCTAssertThrowsError(try engine.stats())
        XCTAssertThrowsError(try engine.setRate(rate: 4)) {
            guard case .Unsupported? = $0 as? EngineError else { return XCTFail("\($0)") }
        }
        try engine.setVolume(volume: 250)
        XCTAssertEqual(engine.state().volume, 100, "no boost: clamped to unity")
        try engine.closeEngine()
        XCTAssertEqual(engine.state().closed, true)
        XCTAssertThrowsError(try engine.setRate(rate: 1)) {
            XCTAssertEqual($0 as? EngineError, .Closed)
        }
    }

    func testOpenLoadsItem() throws { try run("open_loads_item") }
    func testOpenAtStartPosition() throws { try run("open_at_start_position") }
    func testOpenPaused() throws { try run("open_paused") }
    func testOpenBrokenSource() throws { try run("open_broken_source") }
    func testCommandsNeedOpenItem() throws { try run("commands_need_open_item") }
    func testPlayPause() throws { try run("play_pause") }
    func testSeekClamps() throws { try run("seek_clamps") }
    func testRate() throws { try run("rate") }
    func testVolume() throws { try run("volume") }
    func testSelectTracks() throws { try run("select_tracks") }
    func testExternalSubtitle() throws { try run("external_subtitle") }
    func testEndOfPlaylist() throws { try run("end_of_playlist") }
    func testPlaylistAdvanceAndJump() throws { try run("playlist_advance_and_jump") }
    func testRepeatOne() throws { try run("repeat_one") }
    func testStats() throws { try run("stats") }
    func testClose() throws { try run("close") }
}
#endif
