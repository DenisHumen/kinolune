// SPDX-License-Identifier: MPL-2.0
// SYNC-023: the bars follow what another device plays while it plays.
import PACore
import XCTest

@testable import TVApp

@MainActor
final class LivePlaybackTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_000_000)
    private lazy var live = LivePlayback(now: { [unowned self] in self.clock })

    private func hear(_ id: String, _ position: UInt64, of duration: UInt64? = 1000, playing: Bool = true) {
        live.hear(FamilyPlayback(itemId: id, positionMs: position, durationMs: duration, playing: playing))
    }

    func testTheBarMovesWithTheOtherDevice() {
        XCTAssertEqual(live.progress(of: "m1", stored: 0.1), 0.1)
        hear("m1", 200)
        XCTAssertEqual(live.progress(of: "m1", stored: 0.1), 0.2)
        clock += 1
        hear("m1", 201)
        XCTAssertEqual(live.progress(of: "m1", stored: 0.1), 0.201)
        XCTAssertNil(live.progress(of: "m2", stored: nil), "only this title")
    }

    func testAPositionWithoutADurationShowsTheStoredPart() {
        hear("m1", 200, of: nil)
        XCTAssertEqual(live.progress(of: "m1", stored: 0.3), 0.3)
        hear("m1", 2000)
        XCTAssertEqual(live.progress(of: "m1", stored: 0.3), 1, "never past the end")
    }

    func testAPausedTitleGoesToTheStoredProgressWithTheNextReload() {
        hear("m1", 500, playing: false)
        XCTAssertEqual(live.progress(of: "m1", stored: 0.1), 0.5, "until the sync brings it")
        live.libraryReloaded()
        XCTAssertEqual(live.progress(of: "m1", stored: 0.5), 0.5)
        XCTAssertTrue(live.others.isEmpty)
        hear("m2", 500)
        live.libraryReloaded()
        XCTAssertEqual(live.progress(of: "m2", stored: 0.1), 0.5, "still playing")
    }

    func testASilentDeviceIsForgotten() {
        hear("m1", 500)
        clock += LivePlayback.silence + 1
        hear("m2", 100)
        XCTAssertEqual(live.progress(of: "m1", stored: 0.1), 0.1)
        XCTAssertEqual(live.progress(of: "m2", stored: nil), 0.1)
    }

    func testThePlayerHereTellsTheOthers() {
        var told: [LivePlayback.Beat] = []
        live.tell = { told.append($0) }
        live.beat("m1", positionMs: 5, durationMs: 10, playing: true)
        XCTAssertEqual(told, [.init(itemID: "m1", positionMs: 5, durationMs: 10, playing: true)])
    }
}
