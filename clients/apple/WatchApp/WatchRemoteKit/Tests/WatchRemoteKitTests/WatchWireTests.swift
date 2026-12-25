// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import WatchRemoteKit

final class WatchWireTests: XCTestCase {
    /// What lib/remote/watch_remote.dart sends (its test checks the same map).
    private let dart: [String: Any] = [
        "device": "ktv", "name": "Big TV", "title": "Harbor Lights", "subtitle": NSNull(),
        "posMs": 600_000, "durMs": 6_000_000, "playing": true, "rate": 1.0, "volume": 80, "next": true,
        "devices": [
            ["id": "ktv", "name": "Big TV", "kind": "tv", "plays": true],
            ["id": "kpc", "name": "Desk", "kind": "desktop", "plays": false],
        ],
    ]
    private let at = Date(timeIntervalSince1970: 1000)

    func testAStateOfDartSurvivesTheWay() throws {
        let state = try XCTUnwrap(WatchState(dart: dart, at: at))
        XCTAssertEqual(state.player?.title, "Harbor Lights")
        XCTAssertNil(state.player?.subtitle)
        XCTAssertEqual(state.player?.volume, 80)
        XCTAssertEqual(state.player?.hasNext, true)
        XCTAssertEqual(state.devices.map(\.kind), [.tv, .desktop])
        XCTAssertEqual(WatchState(message: state.message), state)
        // WatchConnectivity refuses anything else, a null too.
        XCTAssertTrue(PropertyListSerialization.propertyList(state.message, isValidFor: .binary))
    }

    func testNothingPlays() throws {
        let state = try XCTUnwrap(WatchState(dart: ["idle": true], at: at))
        XCTAssertNil(state.player)
        XCTAssertEqual(WatchState(message: state.message), state)
        let devices = try XCTUnwrap(WatchState(dart: ["idle": true, "devices": dart["devices"]!], at: at))
        XCTAssertEqual(devices.devices.map(\.id), ["ktv", "kpc"])
        XCTAssertEqual(WatchState(message: devices.message), devices)
        XCTAssertNil(WatchState(dart: [:], at: at))
        XCTAssertNil(WatchState(message: ["idle": true]), "no time, no state")
    }

    func testNotKnownYetAndThePrivacy() throws {
        let rules: [String: Any] = ["unknown": true, "keep": false, "locked": true, "scope": "00ff"]
        let state = try XCTUnwrap(WatchState(dart: rules, at: at))
        XCTAssertFalse(state.known)
        XCTAssertEqual(state.privacy, WatchPrivacy(scope: "00ff", keep: false, locked: true))
        XCTAssertNil(state.message["idle"])
        XCTAssertEqual(WatchState(message: state.message), state)
        // With a player too; and an older iPhone app says nothing about it.
        let both = try XCTUnwrap(WatchState(dart: dart.merging(["keep": true, "locked": false]) { a, _ in a }, at: at))
        XCTAssertEqual(both.privacy, WatchPrivacy(keep: true, locked: false))
        XCTAssertEqual(WatchState(message: both.message), both)
        XCTAssertNil(WatchState(dart: dart, at: at)?.privacy)
        // Half of it is read as the stricter one.
        XCTAssertEqual(WatchPrivacy(["locked": false]), WatchPrivacy(keep: false, locked: false))
    }

    /// EXT-003: which news are worth a wake-up of the watch.
    func testWhatWakesTheWatchFace() {
        let open = WatchPrivacy(scope: "aa", keep: true, locked: false)
        func state(
            _ title: String? = "Harbor Lights", device: String = "ktv", playing: Bool = true, position: Int = 0,
            volume: Int = 50, known: Bool = true, _ privacy: WatchPrivacy? = nil
        ) -> WatchState {
            WatchState(
                player: title.map {
                    WatchPlayer(
                        device: device, name: "Big TV", title: $0, positionMs: position, playing: playing,
                        volume: volume)
                }, known: known, privacy: privacy ?? open, at: at)
        }
        let shown = state()
        XCTAssertFalse(state(position: 60000, volume: 80).wakes(after: shown, left: 50))
        XCTAssertTrue(state(playing: false).wakes(after: shown, left: 50))
        XCTAssertTrue(state("Salt Wind").wakes(after: shown, left: 50))
        XCTAssertTrue(state(device: "kpc").wakes(after: shown, left: 50))
        XCTAssertTrue(state(nil).wakes(after: shown, left: 50))
        XCTAssertFalse(state(nil, known: false).wakes(after: shown, left: 50), "not known is no news")
        // A new process of the iPhone app.
        XCTAssertTrue(shown.wakes(after: nil, left: 50))
        XCTAssertFalse(state(nil).wakes(after: nil, left: 50))

        // The last ones are for hiding.
        let locked = state(nil, known: false, WatchPrivacy(scope: "aa", keep: false, locked: true))
        let other = state(nil, known: false, WatchPrivacy(scope: "bb", keep: true, locked: false))
        XCTAssertFalse(state(playing: false).wakes(after: shown, left: 5))
        XCTAssertTrue(locked.wakes(after: shown, left: 5))
        XCTAssertTrue(locked.wakes(after: nil, left: 1))
        XCTAssertTrue(other.wakes(after: shown, left: 1))
        XCTAssertFalse(other.wakes(after: other, left: 50), "sent already")
        XCTAssertFalse(locked.wakes(after: shown, left: 0))
        XCTAssertFalse(locked.wakes(after: locked, left: 50), "hidden already")
        XCTAssertTrue(shown.wakes(after: locked, left: 50))
    }

    func testRequestsSurviveTheWay() {
        for request in [
            WatchRequest.refresh, .select(device: "kpc"), .key(.skipBack, device: "ktv", times: 1),
            .key(.volumeUp, device: "ktv", times: 4),
        ] {
            XCTAssertEqual(WatchRequest(message: request.message), request)
            XCTAssertTrue(PropertyListSerialization.propertyList(request.message, isValidFor: .binary))
        }
        XCTAssertNil(WatchRequest(message: ["do": "key", "key": "eject", "device": "ktv"]))
        XCTAssertNil(WatchRequest(message: ["do": "key", "key": "play"]))
        XCTAssertNil(WatchRequest(message: ["do": "select"]))
        XCTAssertNil(WatchRequest(message: [:]))
    }

    func testAReply() {
        let reply = WatchReply(ok: true, state: WatchState(dart: dart, at: at))
        XCTAssertEqual(WatchReply(message: reply.message), reply)
        XCTAssertEqual(reply.version, 2)
        // An iPhone app that knows no library.
        let old = WatchReply(message: ["v": 1, "ok": false], to: .home)
        XCTAssertEqual(old.version, 1)
        XCTAssertEqual(WatchReply(message: [:]).version, 1)
        XCTAssertFalse(old.ok)
        XCTAssertNil(old.no)
    }
}
