// SPDX-License-Identifier: MPL-2.0
// EXT-005: when the remote opens and closes by itself, and what a wipe, a
// lost title and a start do to the pages.
@testable import WatchApp
import WatchRemoteKit
import XCTest

@MainActor
final class RouterTests: XCTestCase {
    private let playing = WatchRemote.Screen.playing(FixtureLibrary.player(on: FixtureLibrary.tv))

    func testTheRemoteOpensOnceWhenTheAppAppears() {
        let router = Router()
        router.look(at: .connecting)
        XCTAssertEqual(router.path, [])
        router.look(at: playing)
        XCTAssertEqual(router.path, [.remote])
        router.back()
        router.look(at: playing)
        XCTAssertEqual(router.path, [], "the person has left it")
        router.appeared()
        router.look(at: playing)
        XCTAssertEqual(router.path, [.remote])
    }

    func testAFilmThatBeginsLaterDoesNotPushTheLibraryAway() {
        let router = Router()
        router.look(at: .idle, sure: true)
        router.look(at: playing)
        XCTAssertEqual(router.path, [])
    }

    func testAnOldStateDoesNotHoldTheRemoteBack() {
        let router = Router()
        // Left by the iPhone before the film began.
        router.look(at: .idle)
        XCTAssertEqual(router.path, [])
        router.look(at: playing, sure: true)
        XCTAssertEqual(router.path, [.remote])
    }

    func testTheRemoteDoesNotInterruptAChoice() {
        let router = Router()
        router.path = [.list(.movies)]
        router.look(at: playing)
        router.path = []
        router.look(at: playing)
        XCTAssertEqual(router.path, [])
    }

    func testTheEndOfTheFilmClosesTheRemoteAndItsDevices() {
        let router = Router()
        router.path = [.title(FixtureLibrary.dunes), .remote, .remoteDevices]
        router.closeRemote()
        XCTAssertEqual(router.path, [.title(FixtureLibrary.dunes)])
        router.closeRemote()
        XCTAssertEqual(router.path, [.title(FixtureLibrary.dunes)])
    }

    func testAWipeClosesTheLibraryAndLeavesTheRemote() {
        let router = Router()
        router.path = [.list(.movies), .title(FixtureLibrary.dunes)]
        router.wiped()
        XCTAssertEqual(router.path, [])
        router.path = [.title(FixtureLibrary.dunes), .remote]
        router.wiped()
        XCTAssertEqual(router.path, [.remote])
    }

    func testALostTitleClosesItsPagesAndTheListReadsAgain() {
        let (library, _) = Self.library(.home)
        let router = Router(), model = TitleModel(card: FixtureLibrary.show, library: library)
        router.path = [.list(.shows), .title(FixtureLibrary.show), .episodes(model)]
        router.gone(.title(FixtureLibrary.show))
        XCTAssertEqual(router.path, [.list(.shows)])
        XCTAssertEqual(router.rereads, 1)
        router.gone(.title(FixtureLibrary.show))
        XCTAssertEqual(router.rereads, 1, "closed already")
    }

    func testWithoutADeviceTheListOpens() async throws {
        let (library, _) = Self.library(.alone)
        let router = Router(), model = TitleModel(card: FixtureLibrary.dunes, library: library)
        router.path = [.title(FixtureLibrary.dunes)]
        router.play(FixtureLibrary.dunes, from: model)
        try await wait { router.path.count == 2 }
        XCTAssertEqual(router.path.last, .devices(model))
        XCTAssertEqual(library.start, .idle)
    }

    func testAPersonWhoWentBackStartsNothing() async throws {
        let (library, _) = Self.library(.home)
        let router = Router(), model = TitleModel(card: FixtureLibrary.dunes, library: library)
        router.path = [.title(FixtureLibrary.dunes)]
        router.play(FixtureLibrary.dunes, from: model)
        router.back()
        try await wait { model.device != nil && !model.waiting }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(library.start, .idle)
    }

    func testARefusalNamesTheDevice() async throws {
        let (library, _) = Self.library(.failOff)
        let router = Router(), model = TitleModel(card: FixtureLibrary.dunes, library: library)
        router.path = [.title(FixtureLibrary.dunes)]
        router.play(FixtureLibrary.dunes, from: model)
        try await wait { library.start != .idle && library.start != .turningOn(FixtureLibrary.tv) }
        XCTAssertEqual(library.start, .refused(.disabled, FixtureLibrary.tv))
        XCTAssertEqual(router.starting, model)
        router.otherDevice()
        XCTAssertEqual(router.path.last, .devices(model))
    }

    static func library(_ fixture: Fixture) -> (WatchLibrary, WatchRemote) {
        let link = FixtureLink(fixture), remote = WatchRemote(link: link)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return (WatchLibrary(link: link, remote: remote, cache: WatchCache(directory: directory)), remote)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done())
    }
}
