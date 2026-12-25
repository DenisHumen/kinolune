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
