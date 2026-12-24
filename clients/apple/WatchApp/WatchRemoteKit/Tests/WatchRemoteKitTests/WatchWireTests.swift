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
        XCTAssertNil(WatchState(dart: [:], at: at))
        XCTAssertNil(WatchState(message: ["idle": true]), "no time, no state")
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
        XCTAssertEqual(WatchReply(message: [:]), WatchReply(ok: false, state: nil))
    }
}
