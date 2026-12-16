// SPDX-License-Identifier: MPL-2.0
// TV-013: what an app does with the queue while it plays — start in the
// middle, jump, replace what comes next, seek — and what it is told.
import AlphaAudioKit
import Foundation
import XCTest

final class QueueControlTests: XCTestCase {
    private var tmp: URL!
    private var player: AudioPlayer!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pa_queue_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        // Silent, in real time.
        player = try AudioPlayer(options: ["ao": "null"], profile: AudioProfile(replayGain: .off))
    }

    override func tearDownWithError() throws {
        player.close()
        try? FileManager.default.removeItem(at: tmp)
    }

    private func track(_ name: String, seconds: Int) throws -> String {
        let url = tmp.appendingPathComponent(name + ".wav")
        let samples = [Int16](repeating: 0, count: seconds * 44100 * channels)
        try writeWav(url, samples[...], rate: 44100)
        return url.path
    }

    private func wait(_ what: String, until done: (AudioPlayer.Status) -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while !done(player.status), Date() < deadline { usleep(20000) }
        XCTAssertTrue(done(player.status), "\(what): \(player.status)")
    }

    func testStartInTheMiddleThenJumpAndSeek() throws {
        let files = try (1 ... 3).map { try track("t\($0)", seconds: 60) }
        try player.open(files, index: 1, startMs: 20000)
        wait("second track at 20 s") { $0.loaded && $0.currentIndex == 1 && $0.positionMs >= 20000 }
        XCTAssertLessThan(player.status.positionMs, 30000)
        wait("its length") { $0.durationMs == 60000 }
        try player.jump(to: 2)
        wait("third track from its start") { $0.loaded && $0.currentIndex == 2 && $0.positionMs < 5000 }
        try player.seek(toMs: 40000)
        wait("seek") { $0.positionMs >= 40000 }
        try player.pause()
        wait("paused") { $0.paused }
        XCTAssertFalse(player.status.ended)
    }

    func testReplacedUpcomingTracksPlayAfterTheCurrentOne() throws {
        let long = try track("long", seconds: 3)
        let other = try track("other", seconds: 1)
        let missing = tmp.appendingPathComponent("missing.wav").path
        try player.open([missing + "0", long, missing, missing], index: 1)
        wait("plays") { $0.loaded && $0.positionMs > 0 }
        try player.replaceUpcoming([other])
        XCTAssertEqual(player.status.currentIndex, 0)
        XCTAssertEqual(player.status.trackCount, 2)
        wait("the new second track") { $0.loaded && $0.currentIndex == 1 }
        wait("the end") { $0.ended }
        XCTAssertEqual(player.status.failedTracks, 0)
        XCTAssertNil(player.status.error)
    }

    func testReportsAndStop() throws {
        let file = try track("t", seconds: 30)
        let moved = expectation(description: "position")
        moved.assertForOverFulfill = false
        player.onStatus = { if $0.positionMs > 500 { moved.fulfill() } }
        try player.open([file])
        let queue = player.status.queue
        wait(for: [moved], timeout: 15)
        try player.stop()
        XCTAssertEqual(player.status.queue, queue + 1)
        XCTAssertEqual(player.status.trackCount, 0)
        XCTAssertTrue(player.status.paused)
    }
}
