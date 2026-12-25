// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import WatchRemoteKit

final class WatchLibraryWireTests: XCTestCase {
    /// As WatchConnectivity carries it: only property-list types.
    private func carried(_ message: [String: Any]) throws -> [String: Any] {
        let data = try PropertyListSerialization.data(fromPropertyList: message, format: .binary, options: 0)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private let film = WatchCard(
        id: "m1", kind: .movie, title: "Salt Wind", year: 2020, percent: 38, leftMs: 4_320_000,
        durationMs: 7_000_000, art: "0123456789abcdef", wide: "fedcba9876543210")
    private let part = WatchCard(
        id: "e2", kind: .episode, title: "Harbor Lights", name: "Low Tide", season: 1, episode: 2, seen: true)

    func testRequestsSurviveTheWay() throws {
        let requests: [WatchRequest] = [
            .home, .list(.recent, offset: 20), .title(id: "s1"), .episodes(id: "s1", season: 0, offset: 30),
            .search("salt"), .art([WatchArtAsk(id: "m1", key: "00ff")], shape: .wide, max: 45000), .devices,
            .start(id: "m1", device: "ktv", attempt: "T-1"),
        ]
        for request in requests {
            XCTAssertEqual(WatchRequest(message: try carried(request.message)), request)
            XCTAssertEqual(request.message["do"] as? String, request.name)
            XCTAssertEqual(request.dartStart, 15)
        }
        XCTAssertEqual(requests.filter(\.carriesState), [requests[7]])
        XCTAssertEqual(WatchRequest.start(id: "m1", device: "ktv", attempt: "T-1").arguments["try"] as? String, "T-1")
        XCTAssertEqual(WatchRequest.refresh.dartStart, 8)
        XCTAssertTrue(WatchRequest.refresh.carriesState)
    }

    func testBounds() {
        for bad: [String: Any] in [
            ["do": "list", "of": "music", "offset": 0], ["do": "list", "of": "movies", "offset": -1],
            ["do": "title"], ["do": "title", "id": ""], ["do": "episodes", "id": "s1"],
            ["do": "episodes", "id": "s1", "season": -1], ["do": "search", "q": "  \n"], ["do": "search"],
            ["do": "art", "items": [[String: Any]](), "shape": "poster", "max": 9000],
            ["do": "art", "items": [["id": "m1", "key": "a"]], "shape": "round", "max": 9000],
            ["do": "start", "id": "m1", "device": "ktv"],
            ["do": "start", "id": "m1", "device": "ktv", "try": String(repeating: "x", count: 65)],
        ] {
            XCTAssertNil(WatchRequest(message: bad), "\(bad)")
        }
        XCTAssertEqual(WatchWire.query(" " + String(repeating: "я", count: 90)), String(repeating: "я", count: 80))
        XCTAssertNil(WatchWire.query("   "))
        let items = (0..<6).map { ["id": "m\($0)", "key": "k\($0)"] }
        guard case let .art(asks, _, max)? = WatchRequest(
            message: ["do": "art", "items": items, "shape": "poster", "max": 1_000_000])
        else { return XCTFail("art") }
        XCTAssertEqual(asks.count, 4)
        XCTAssertEqual(max, 45000)
    }

    func testPagesSurviveTheWay() throws {
        let pages: [(WatchRequest, WatchPage)] = [
            (.home, .home(WatchHome(
                scope: "00ff", keep: true, sections: [.movies, .favorites], search: true, continuing: [film, part]))),
            (.list(.movies, offset: 20), .items(WatchItems(items: [film], offset: 20, total: 21))),
            (.title(id: "s1"), .title(WatchTitle(
                card: WatchCard(id: "s1", kind: .show, title: "Harbor Lights"), play: part,
                seasons: [WatchSeason(number: 0, count: 2), WatchSeason(number: 1, count: 8)]))),
            (.title(id: "s2"), .title(WatchTitle(card: WatchCard(id: "s2", kind: .show, title: "Empty")))),
            (.art([], shape: .poster, max: 9000), .art(WatchArtPage(art: ["a": Data([1, 2])], none: ["b"], stale: ["c"]))),
            (.devices, .devices(WatchDevices(
                devices: [WatchDevice(id: "ktv", name: "Big TV", kind: .tv, plays: false, away: true)], chosen: "ktv"))),
            (.devices, .devices(WatchDevices(devices: []))),
        ]
        for (request, page) in pages {
            let reply = WatchReply(ok: true, page: page)
            XCTAssertEqual(WatchReply(message: try carried(reply.message), to: request), reply)
        }
        // The page of another request is not one.
        XCTAssertNil(WatchReply(message: WatchReply(ok: true, page: pages[1].1).message, to: .home).page)
    }

    /// What lib/remote/watch_library.dart may send through a Flutter channel.
    func testNullsAndUnknownWordsAreDropped() throws {
        let dart: [String: Any] = [
            "scope": "00ff", "keep": true, "sections": ["movies", "music", NSNull()] as [Any], "search": true, "new": 1,
            "continue": [
                ["id": "m1", "kind": "movie", "title": "Salt Wind", "year": NSNull(), "pct": 0, "path": "x"] as [String: Any],
                ["id": "t1", "kind": "track", "title": "Song"], NSNull(),
            ] as [Any],
        ]
        let page = try XCTUnwrap(WatchPage(dart, for: .home))
        XCTAssertEqual(page, .home(WatchHome(
            scope: "00ff", keep: true, sections: [.movies], search: true,
            continuing: [WatchCard(id: "m1", kind: .movie, title: "Salt Wind")])))
        XCTAssertEqual(WatchPage(try carried(page.message), for: .home), page)
        XCTAssertNil(WatchPage([:], for: .home))
        XCTAssertNil(WatchPage([:], for: .title(id: "m1")))
        XCTAssertNil(WatchPage([:], for: .start(id: "m1", device: "ktv", attempt: "1")))
    }

    func testRefusals() throws {
        let reply = WatchReply(ok: false, no: .refused, why: "source_off")
        XCTAssertEqual(
            WatchReply(message: try carried(reply.message), to: .start(id: "m1", device: "ktv", attempt: "1")), reply)
        XCTAssertNil(WatchReply(message: ["v": 2, "ok": false, "no": "tired"], to: .home).no)
        let texts: [WatchRefusal: [String?]] = [
            .noFile: ["not_found", "no_key"],
            .cannotOpen: ["source_off", "password", "unplayable", "failed", "news", nil],
            .openThere: ["background", "locked", "picker", "profile", "not_ready"],
            .disabled: ["disabled"], .silent: ["offline", "silent"],
        ]
        for (refusal, words) in texts {
            for why in words { XCTAssertEqual(WatchRefusal(why: why), refusal, why ?? "nil") }
        }
    }
}
