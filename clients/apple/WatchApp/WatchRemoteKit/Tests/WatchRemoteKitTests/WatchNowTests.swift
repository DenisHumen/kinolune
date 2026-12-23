// SPDX-License-Identifier: MPL-2.0
// EXT-003: what a watch face shows, when it goes away, and what the file of
// the widget may hold.
import XCTest
@testable import WatchRemoteKit

@MainActor
final class WatchNowTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("now-\(UUID().uuidString)", isDirectory: true)
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private let minute: TimeInterval = 60
    private let open = WatchPrivacy(scope: "aa", keep: true, locked: false)
    private var redrawn = 0
    private lazy var store = WatchNowStore(directory: folder) { [unowned self] in redrawn += 1 }

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func film(
        _ title: String = "Harbor Lights", playing: Bool = true, position: Int = 600_000, length: Int = 6_000_000,
        rate: Double = 1, after seconds: TimeInterval = 0, privacy: WatchPrivacy? = nil
    ) -> WatchState {
        WatchState(
            player: WatchPlayer(
                device: "ktv", name: "Big TV", title: title, positionMs: position, durationMs: length,
                playing: playing, rate: rate),
            privacy: privacy ?? open, at: t0 + seconds)
    }

    private func bare(_ privacy: WatchPrivacy?, known: Bool = false, after seconds: TimeInterval) -> WatchState {
        WatchState(player: nil, known: known, privacy: privacy, at: t0 + seconds)
    }

    private func faces(_ state: WatchState, seen: TimeInterval = 0, from: TimeInterval = 0) throws
        -> [(date: Date, face: WatchNowFace)]
    {
        try XCTUnwrap(WatchNowRecord(state, seen: t0 + seen, after: nil)).faces(from: t0 + from)
    }

    private func names(_ faces: [(date: Date, face: WatchNowFace)]) -> [String] {
        faces.map {
            switch $0.face {
            case .playing: "playing"
            case .paused: "paused"
            case .title: "title"
            case .remote: "remote"
            }
        }
    }

    private var kept: WatchNowRecord? { WatchNowStore.read(folder) }

    // MARK: Faces

    func testAFilmPlaysThenIsATitleThenGoes() throws {
        let all = try faces(film())
        XCTAssertEqual(names(all), ["playing", "title", "remote"])
        XCTAssertEqual(all.map(\.date), [t0, t0 + 15 * minute, t0 + 90 * minute])
        guard case let .playing(now, range) = all[0].face else { return XCTFail("not playing") }
        XCTAssertEqual(now.device, "Big TV")
        XCTAssertEqual(range, (t0 - 10 * minute)...(t0 + 90 * minute))
        XCTAssertEqual(names(try faces(film(), from: 20 * minute)), ["title", "remote"])
        XCTAssertEqual(names(try faces(film(), from: 90 * minute)), ["remote"])
    }

    func testAnEndBeforeTheSilenceHasNoTitleBetween() throws {
        let all = try faces(film(position: 5_400_000))
        XCTAssertEqual(names(all), ["playing", "remote"])
        XCTAssertEqual(all[1].date, t0 + 10 * minute)
    }

    func testAFasterFilmEndsEarlier() throws {
        XCTAssertEqual(try faces(film(rate: 1.5)).last?.date, t0 + 60 * minute)
    }

    func testAnUnknownLengthHasNoProgress() throws {
        let all = try faces(film(length: 0))
        guard case .playing(_, nil) = all[0].face else { return XCTFail("a range of nothing") }
        XCTAssertEqual(all.last?.date, t0 + 120 * minute)
    }

    func testALongFilmGoesFourHoursAfterTheLastWord() throws {
        XCTAssertEqual(try faces(film(length: 36_000_000)).last?.date, t0 + 240 * minute)
    }

    func testAPauseGoesAfterTwoHours() throws {
        let all = try faces(film(playing: false))
        XCTAssertEqual(names(all), ["paused", "remote"])
        XCTAssertEqual(all[1].date, t0 + 120 * minute)
    }

    func testAClockAheadDoesNotMoveTheFilm() throws {
        let all = try faces(film(after: 30), seen: 0)
        XCTAssertEqual(all.last?.date, t0 + 90 * minute)
    }

    func testNothingPlaysAndHiddenLookTheSame() throws {
        XCTAssertEqual(names(try faces(bare(open, known: true, after: 0))), ["remote"])
        for privacy in [
            WatchPrivacy(scope: "aa", keep: false, locked: false), WatchPrivacy(scope: "aa", keep: true, locked: true),
        ] {
            XCTAssertEqual(names(try faces(film(privacy: privacy))), ["remote"])
        }
    }

    // MARK: The file

    func testAnOldIPhoneAppIsHidden() {
        var state = film()
        state.privacy = nil
        store.take(state, confirmed: true, now: t0)
        XCTAssertNil(kept?.now)
    }

    func testALateStateDoesNotBringAHiddenTitleBack() {
        store.take(film(), confirmed: false, now: t0)
        XCTAssertEqual(kept?.now?.title, "Harbor Lights")
        store.take(bare(WatchPrivacy(scope: "aa", keep: false, locked: true), after: 60), confirmed: false, now: t0 + 60)
        XCTAssertNil(kept?.now)
        store.take(film(after: 30), confirmed: false, now: t0 + 61)
        XCTAssertNil(kept?.now)
        // The same in the next process.
        WatchNowStore(directory: folder).take(film(after: 30), confirmed: false, now: t0 + 62)
        XCTAssertNil(kept?.now)
        XCTAssertEqual(redrawn, 2)
    }

    func testAClockThatWasSetBackDoesNotHoldTheFaceOff() {
        store.take(film(after: 86400), confirmed: false, now: t0 + 86400)
        store.take(film("Salt Wind"), confirmed: false, now: t0)
        XCTAssertEqual(kept?.now?.title, "Salt Wind")
    }

    func testAnUnknownPlayerLeavesTheTitleOfItsProfileOnly() {
        store.take(film(), confirmed: false, now: t0)
        store.take(bare(open, after: 10), confirmed: false, now: t0 + 10)
        store.take(bare(WatchPrivacy(keep: true, locked: false), after: 15), confirmed: false, now: t0 + 15)
        XCTAssertNotNil(kept?.now, "no scope is no other profile")
        store.take(bare(WatchPrivacy(scope: "bb", keep: true, locked: false), after: 20), confirmed: false, now: t0 + 20)
        XCTAssertNil(kept?.now)
    }

    func testAnAnswerKeepsALongFilmFresh() {
        store.take(film(), confirmed: false, now: t0)
        // Asked every some seconds: the same state, the widget is left alone.
        for i in 1...10 { store.take(film(), confirmed: true, now: t0 + Double(i) * 20) }
        XCTAssertEqual(redrawn, 1)
        XCTAssertEqual(kept?.seen, t0)
        store.take(film(), confirmed: true, now: t0 + 6 * minute)
        XCTAssertEqual(redrawn, 2)
        XCTAssertEqual(kept?.seen, t0 + 6 * minute)
        // From a queue it confirms nothing.
        store.take(film(), confirmed: false, now: t0 + 30 * minute)
        XCTAssertEqual(kept?.seen, t0 + 6 * minute)
    }

    func testOnlyWhatIsSeenRedraws() {
        store.take(film(), confirmed: true, now: t0)
        // Later on the same clock, as after a change of the volume.
        store.take(film(position: 660_000, after: 60), confirmed: true, now: t0 + 60)
        XCTAssertEqual(redrawn, 1)
        store.take(film(position: 2_000_000, after: 70), confirmed: true, now: t0 + 70)
        XCTAssertEqual(redrawn, 2, "a jump")
        store.take(film(playing: false, position: 2_000_000, after: 80), confirmed: true, now: t0 + 80)
        XCTAssertEqual(redrawn, 3)
        store.hide(now: t0 + 90)
        XCTAssertEqual(redrawn, 4)
        store.hide(now: t0 + 100)
        XCTAssertEqual(redrawn, 4)
    }

    func testABrokenFileIsNoFile() throws {
        let url = folder.appendingPathComponent(WatchNowStore.file)
        try Data("{".utf8).write(to: url)
        XCTAssertNil(kept)
        try Data(#"{"v":9,"at":0,"seen":0}"#.utf8).write(to: url)
        XCTAssertNil(kept, "of a newer version")
    }
}
