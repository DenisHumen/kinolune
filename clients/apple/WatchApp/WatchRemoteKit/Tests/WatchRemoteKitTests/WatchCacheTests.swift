// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import WatchRemoteKit

@MainActor
final class WatchCacheTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("watch-\(UUID().uuidString)", isDirectory: true)
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let home = WatchHome(
        scope: "00ff", keep: true, sections: [.movies], search: true,
        continuing: [WatchCard(id: "m1", kind: .movie, title: "Salt Wind", percent: 5)])

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private var names: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private func key(_ n: Int) -> String {
        let hex = String(n, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    func testItIsThereAfterALaunch() {
        let cache = WatchCache(directory: folder)
        XCTAssertNil(cache.home)
        cache.store(Data([1]), key: key(1), at: now)
        cache.save(home)
        let next = WatchCache(directory: folder)
        XCTAssertEqual(next.home, home)
        XCTAssertEqual(next.picture(key(1), at: now), Data([1]))
        XCTAssertNil(next.picture(key(2), at: now))
    }

    func testWipedMeansNoFiles() {
        let cache = WatchCache(directory: folder)
        cache.store(Data([1]), key: key(1), at: now)
        cache.save(home)
        cache.wipe()
        XCTAssertEqual(names, [])
        XCTAssertNil(cache.home)
        XCTAssertNil(cache.picture(key(1), at: now))
        cache.flush()
        XCTAssertEqual(names, [], "nothing comes back")
    }

    func testPicturesGetOld() {
        let cache = WatchCache(directory: folder)
        cache.store(Data([1]), key: key(1), at: now)
        cache.store(Data([2]), key: key(2), at: now + 20 * 24 * 3600)
        cache.save(home)
        let later = now + 31 * 24 * 3600
        XCTAssertNil(cache.picture(key(1), at: later))
        let next = WatchCache(directory: folder)
        next.prune(at: later)
        XCTAssertEqual(next.pictures.map(\.key), [key(2)])
        next.flush()
        XCTAssertEqual(names, [key(2), "home.json"])
    }

    func testTheLeastUsedGoesFirst() {
        let cache = WatchCache(directory: folder)
        let big = Data(count: WatchCache.picturesLimit / 4)
        for n in 1...4 { cache.store(big, key: key(n), at: now) }
        XCTAssertNotNil(cache.picture(key(1), at: now))
        cache.store(big, key: key(5), at: now)
        XCTAssertEqual(cache.pictures.map(\.key), [key(3), key(4), key(1), key(5)])
        XCTAssertEqual(names, [key(1), key(3), key(4), key(5)])
    }

    func testLeftoversAndStrangeNames() throws {
        let cache = WatchCache(directory: folder)
        cache.store(Data([1]), key: "../../evil", at: now)
        XCTAssertTrue(cache.pictures.isEmpty)
        cache.store(Data([1]), key: key(1), at: now)
        cache.save(home)
        // A launch that ended before home.json was written.
        try Data([9]).write(to: folder.appendingPathComponent(key(9)))
        XCTAssertEqual(WatchCache(directory: folder).home, home)
        XCTAssertEqual(names, [key(1), "home.json"])
        // Not ours: everything goes.
        try Data("{}".utf8).write(to: folder.appendingPathComponent("home.json"))
        XCTAssertNil(WatchCache(directory: folder).home)
        XCTAssertEqual(names, [])
    }
}
