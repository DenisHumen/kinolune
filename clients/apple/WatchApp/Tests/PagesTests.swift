// SPDX-License-Identifier: MPL-2.0
// EXT-005: a list that comes in pages; the page of a title.
@testable import WatchApp
import Combine
import UIKit
import WatchRemoteKit
import XCTest

/// An iPhone where the title has new pictures since the list was read.
@MainActor
private final class RenewedPhone: PhoneLink {
    let page: WatchTitle
    let reachable = true

    init(_ page: WatchTitle) { self.page = page }

    func ask(_ request: WatchRequest, limit _: TimeInterval) async -> PhoneAnswer {
        let answer: WatchPage
        switch request {
        case .home:
            answer = .home(WatchHome(scope: "aa", keep: false, sections: [.shows], search: false, continuing: []))
        case .title:
            answer = .title(page)
        case let .art(asks, _, _):
            answer = .art(WatchArtPage(art: [:], none: [], stale: asks.map(\.key)))
        default:
            return .reply(WatchReply(ok: false, no: .gone))
        }
        return .reply(WatchReply(ok: true, page: answer))
    }
}

@MainActor
final class PagesTests: XCTestCase {
    private func cards(_ range: Range<Int>) -> [WatchCard] {
        range.map { WatchCard(id: "m\($0)", kind: .movie, title: "Film \($0)") }
    }

    /// Until the task of `start` or `next` is done.
    private func settle(_ pages: Pages) async throws {
        for _ in 0..<100 where pages.tail == .loading { try await Task.sleep(for: .milliseconds(10)) }
    }

    func testTheLastRowBringsTheNextPageOnce() async throws {
        let pages = Pages(), all = cards(0..<45)
        var asked: [Int] = []
        pages.start { offset in
            asked.append(offset)
            return .page(WatchItems(items: Array(all[offset..<min(offset + 20, 45)]), offset: offset, total: 45))
        }
        try await settle(pages)
        pages.shown(all[3])
        XCTAssertEqual(pages.tail, .more)
        pages.shown(all[19])
        for _ in 0..<100 where pages.items.count < 40 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(pages.items.count, 40)
        await pages.more()
        await pages.more()
        XCTAssertEqual(pages.items, all)
        XCTAssertEqual(pages.tail, .end)
        XCTAssertEqual(asked, [0, 20, 40])
    }

    func testAListThatGrewMeanwhileHasNoTitleTwice() async throws {
        let pages = Pages(), first = cards(1..<21), second = cards(20..<25)
        pages.start { offset in
            .page(WatchItems(items: offset == 0 ? first : second, offset: offset, total: 25))
        }
        try await settle(pages)
        await pages.more()
        XCTAssertEqual(pages.items.map(\.id), cards(1..<25).map(\.id))
        XCTAssertEqual(pages.tail, .end)
    }

    func testAnErrorKeepsTheRowsAndTheSamePageIsAskedAgain() async throws {
        let pages = Pages(), all = cards(0..<30)
        var broken = true
        pages.start { offset in
            if offset == 20, broken { return .trouble(.openPhone) }
            return .page(WatchItems(items: Array(all[offset..<min(offset + 20, 30)]), offset: offset, total: 30))
        }
        try await settle(pages)
        await pages.more()
        XCTAssertEqual(pages.tail, .trouble(.openPhone))
        XCTAssertEqual(pages.items.count, 20)
        broken = false
        await pages.more()
        XCTAssertEqual(pages.items, all)
    }

    func testOneAnswerOfASearchIsTheEnd() async throws {
        let pages = Pages(), found = cards(0..<20)
        pages.start(single: true) { _ in .page(WatchItems(items: found, offset: 0, total: 90)) }
        try await settle(pages)
        XCTAssertEqual(pages.tail, .end)
        XCTAssertFalse(pages.isEmpty)
    }

    func testAnAnswerToTheOldQuestionIsDropped() async throws {
        let pages = Pages(), old = cards(0..<1), new = cards(5..<6)
        pages.start { _ in
            try? await Task.sleep(for: .milliseconds(200))
            return .page(WatchItems(items: old, offset: 0, total: 1))
        }
        try await Task.sleep(for: .milliseconds(20))
        pages.start { _ in .page(WatchItems(items: new, offset: 0, total: 1)) }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(pages.items, new)
    }

    /// Rows of a list that is read again, with a mark to tell them apart.
    private func marked(_ range: Range<Int>, _ mark: String) -> [WatchCard] {
        cards(range).map { card in
            var card = card
            card.title += mark
            return card
        }
    }

    private func part(_ all: [WatchCard], _ offset: Int) -> WatchAnswer<WatchItems> {
        .page(WatchItems(items: Array(all[offset..<min(offset + 20, all.count)]), offset: offset, total: all.count))
    }

    func testAListReadAgainKeepsItsLength() async throws {
        let pages = Pages(), old = marked(0..<70, " old"), new = marked(0..<70, " new")
        pages.start { [unowned self] in part(old, $0) }
        try await settle(pages)
        await pages.more()
        XCTAssertEqual(pages.items.count, 40)
        var asked: [Int] = [], seen: [[WatchCard]] = []
        let watching = pages.$items.sink { seen.append($0) }
        pages.start(keep: true) { [unowned self] offset in
            asked.append(offset)
            return part(new, offset)
        }
        try await settle(pages)
        XCTAssertEqual(asked, [0, 20])
        XCTAssertEqual(seen, [Array(old[..<40]), Array(new[..<40])], "never shorter in between")
        XCTAssertEqual(pages.tail, .more)
        watching.cancel()
        await pages.more()
        await pages.more()
        XCTAssertEqual(pages.items, new)
        XCTAssertEqual(pages.tail, .end)
    }

    func testAnErrorWhileAListIsReadAgain() async throws {
        let pages = Pages(), old = marked(0..<40, " old"), new = marked(0..<40, " new")
        pages.start { [unowned self] in part(old, $0) }
        try await settle(pages)
        await pages.more()
        var asked: [Int] = []
        pages.start(keep: true) { [unowned self] offset in
            asked.append(offset)
            return asked.count == 2 ? .trouble(.openPhone) : part(new, offset)
        }
        try await settle(pages)
        XCTAssertEqual(pages.tail, .trouble(.openPhone))
        XCTAssertEqual(pages.items, old)
        await pages.more()
        XCTAssertEqual(pages.items, new)
        XCTAssertEqual(asked, [0, 20, 20])
    }

    /// The last row does not appear a second time: it is remembered.
    func testTheEndSeenWhileAListIsReadAgain() async throws {
        let pages = Pages(), all = cards(0..<60)
        pages.start { [unowned self] in part(all, $0) }
        try await settle(pages)
        pages.start(keep: true) { [unowned self] in part(all, $0) }
        pages.shown(all[19])
        try await settle(pages)
        XCTAssertEqual(pages.items.count, 40)
        XCTAssertEqual(pages.tail, .more)
    }

    func testAnEpisodeWithAnOldPictureTakesItsNewOne() async {
        let episode = WatchCard(id: "e2", kind: .episode, title: "Harbor Lights", wide: "00000000000000a1")
        var fresh = episode, show = episode
        fresh.wide = "00000000000000a2"
        (show.id, show.kind, show.wide) = ("s1", .show, "00000000000000a3")
        let link = RenewedPhone(WatchTitle(card: show, play: fresh))
        let library = WatchLibrary(
            link: link, remote: WatchRemote(link: link),
            cache: WatchCache(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)))
        await library.refreshHome()
        let model = TitleModel(card: episode, library: library)
        XCTAssertEqual(model.pictured, episode)
        await model.load()
        XCTAssertEqual(model.pictured, episode, "the picture that was tapped stays")
        let data = await library.art(episode, .wide)
        XCTAssertNil(data)
        XCTAssertEqual(library.staleArt, ["00000000000000a1"])
        XCTAssertEqual(model.pictured, fresh, "its own card, not that of the show")
        // Without a picture from the start; and a show takes its own card.
        var bare = episode
        bare.wide = nil
        let other = TitleModel(card: bare, library: library)
        XCTAssertEqual(other.pictured, bare)
        await other.load()
        XCTAssertEqual(other.pictured, fresh)
        var old = show
        old.wide = nil
        let whole = TitleModel(card: old, library: library)
        await whole.load()
        XCTAssertEqual(whole.pictured, show)
    }

    func testTheDeviceOfThePhoneUntilOneIsPicked() async {
        let (library, _) = RouterTests.library(.home)
        let model = TitleModel(card: FixtureLibrary.harbor, library: library)
        XCTAssertNil(model.device)
        await model.load()
        await model.loadDevices()
        XCTAssertEqual(model.device?.id, FixtureLibrary.tv.id)
        model.pick(FixtureLibrary.devices[2])
        await model.loadDevices()
        XCTAssertEqual(model.device?.id, "pad", "the choice holds when the list is read again")
        XCTAssertEqual(model.season, 1)
        XCTAssertEqual(model.page?.play?.id, FixtureLibrary.harbor.id)
    }

    /// The fixtures speak the words of the wire: a real iPhone could say them.
    func testEachAnswerOfAFixtureSurvivesTheWire() async throws {
        let card = FixtureLibrary.dunes, key = try XCTUnwrap(card.art)
        let requests: [WatchRequest] = [
            .refresh, .home, .list(.movies, offset: 0), .list(.recent, offset: 0), .title(id: "m1"),
            .title(id: "e2"), .episodes(id: "s1", season: 1, offset: 0), .search("lights"),
            .art([WatchArtAsk(id: card.id, key: key)], shape: .poster, max: 45000), .devices,
        ]
        for fixture in Fixture.allCases where ![.away, .connecting, .old].contains(fixture) {
            let link = FixtureLink(fixture)
            for request in requests {
                guard case let .reply(reply) = await link.ask(request, limit: 1) else {
                    XCTFail("\(fixture) \(request.name)")
                    continue
                }
                let data = try PropertyListSerialization.data(
                    fromPropertyList: reply.message, format: .binary, options: 0)
                let list = try PropertyListSerialization.propertyList(from: data, format: nil)
                let message = try XCTUnwrap(list as? [String: Any])
                XCTAssertEqual(
                    WatchReply(message: message, to: request).page, reply.page, "\(fixture) \(request.name)")
            }
        }
    }

    func testAFixturePictureIsAPictureOfItsSize() async throws {
        let link = FixtureLink(.home), key = try XCTUnwrap(FixtureLibrary.harbor.wide)
        let answer = await link.ask(
            .art([WatchArtAsk(id: "e2", key: key)], shape: .wide, max: 45000), limit: 1)
        guard case let .reply(reply) = answer, case let .art(page)? = reply.page else { return XCTFail("no page") }
        let image = try XCTUnwrap(page.art[key].flatMap { UIImage(data: $0) })
        XCTAssertEqual(image.size, CGSize(width: 400, height: 225))
    }
}
