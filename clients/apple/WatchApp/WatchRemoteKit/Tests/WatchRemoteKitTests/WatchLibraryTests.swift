// SPDX-License-Identifier: MPL-2.0
import Combine
import XCTest
@testable import WatchRemoteKit

@MainActor
private final class FakePhone: PhoneLink {
    var reachable = true
    var asked: [WatchRequest] = []
    var limits: [TimeInterval] = []
    var answer: @MainActor (WatchRequest) async -> PhoneAnswer = { _ in .timedOut }
    private var pictures = 0
    private(set) var picturesAtOnce = 0

    func ask(_ request: WatchRequest, limit: TimeInterval) async -> PhoneAnswer {
        guard reachable else { return .unreachable }
        asked.append(request)
        limits.append(limit)
        if case .art = request {
            pictures += 1
            picturesAtOnce = max(picturesAtOnce, pictures)
        }
        await Task.yield()
        let answer = await answer(request)
        if case .art = request { pictures -= 1 }
        guard case let .reply(reply) = answer else { return answer }
        // The same way as over WatchConnectivity.
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: reply.message, format: .binary, options: 0),
            let message = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return .failed(7010) }
        return .reply(WatchReply(message: message, to: request))
    }

    var starts: [String] {
        asked.compactMap { request -> String? in
            guard case let .start(_, _, attempt) = request else { return nil }
            return attempt
        }
    }

    var arts: [(keys: [String], max: Int)] {
        asked.compactMap { request -> (keys: [String], max: Int)? in
            guard case let .art(items, _, max) = request else { return nil }
            return (keys: items.map(\.key), max: max)
        }
    }

    func count(_ request: WatchRequest) -> Int { asked.filter { $0 == request }.count }
}

@MainActor
final class WatchLibraryTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("watch-\(UUID().uuidString)", isDirectory: true)
    private let phone = FakePhone()
    private var clock = Date(timeIntervalSince1970: 1_000_000)
    private let tv = WatchDevice(id: "ktv", name: "Big TV", kind: .tv, plays: false)
    private let film = WatchCard(id: "m1", kind: .movie, title: "Salt Wind", art: "00000000000000a1")
    private lazy var remote = WatchRemote(link: phone) { [unowned self] in clock }
    private lazy var library = make()

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func make() -> WatchLibrary {
        let library = WatchLibrary(link: phone, remote: remote, cache: WatchCache(directory: folder)) {
            [unowned self] in clock
        }
        library.sleep = { [unowned self] seconds in
            clock += seconds
            await Task.yield()
        }
        return library
    }

    private func home(_ scope: String = "aa", keep: Bool = true, _ cards: [WatchCard]? = nil) -> WatchHome {
        WatchHome(scope: scope, keep: keep, sections: [.movies], search: true, continuing: cards ?? [film])
    }

    private func ok(_ page: WatchPage) -> PhoneAnswer { .reply(WatchReply(ok: true, page: page)) }
    private func no(_ no: WatchNo, _ why: String? = nil) -> PhoneAnswer { .reply(WatchReply(ok: false, no: no, why: why)) }

    private func rules(_ scope: String? = "aa", keep: Bool = true, locked: Bool = false) -> WatchState {
        WatchState(
            player: nil, known: false, privacy: WatchPrivacy(scope: scope, keep: keep, locked: locked), at: clock)
    }

    private func playing(_ device: String) -> WatchState {
        WatchState(player: WatchPlayer(device: device, name: device, title: "Salt Wind"), at: clock)
    }

    /// Lets the tasks the library started by itself finish.
    private func settle() async { for _ in 0..<200 { await Task.yield() } }

    private var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private func leaveACopy() {
        let cache = WatchCache(directory: folder)
        cache.store(Data([7]), key: film.art!, at: clock)
        cache.save(home())
    }

    /// Home is there and live.
    private func connected(_ page: WatchHome? = nil) async {
        let page = page ?? home()
        phone.answer = { [unowned self] _ in ok(.home(page)) }
        library.activated(nil)
        await library.refreshHome()
        phone.asked = []
        phone.limits = []
    }

    // MARK: The watch face (EXT-003)

    func testTheFaceHearsEveryWayAndGoesWithTheLock() async throws {
        // Not where the cache is: a wipe removes that.
        let group = FileManager.default.temporaryDirectory
            .appendingPathComponent("group-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: group) }
        let face = WatchNowStore(directory: group)
        let library = WatchLibrary(link: phone, remote: remote, cache: WatchCache(directory: folder), face: face) {
            [unowned self] in clock
        }
        func shown() -> String? { WatchNowStore.read(group)?.now?.title }
        let open = WatchPrivacy(scope: "aa", keep: true, locked: false)
        func plays(_ title: String) -> WatchState {
            WatchState(player: WatchPlayer(device: "ktv", name: "Big TV", title: title), privacy: open, at: clock)
        }
        library.activated(plays("Salt Wind"))
        XCTAssertEqual(shown(), "Salt Wind")
        clock += 60
        library.received(plays("Night Express"))
        XCTAssertEqual(shown(), "Night Express")
        clock += 60
        let answer = plays("Quiet Forest")
        phone.answer = { _ in .reply(WatchReply(ok: true, state: answer)) }
        await remote.refresh()
        XCTAssertEqual(shown(), "Quiet Forest")
        clock += 60
        phone.answer = { _ in .reply(WatchReply(ok: false, no: .locked)) }
        _ = await library.title("m1")
        XCTAssertNil(shown())
        XCTAssertNotNil(WatchNowStore.read(group), "the time stays")
    }

    // MARK: What is kept

    func testTheCopyIsShownAtOnceAndStaysWithoutTheIPhone() async {
        leaveACopy()
        XCTAssertNil(library.home, "not before the context")
        library.activated(nil)
        XCTAssertEqual(library.home, home())
        XCTAssertEqual(library.phase, .ready)
        phone.reachable = false
        await library.refreshHome()
        XCTAssertEqual(library.phase, .ready)
        let title = await library.title("m1")
        XCTAssertEqual(title, .trouble(.phoneAway))
        let picture = await library.art(film, .poster)
        XCTAssertEqual(picture, Data([7]))
    }

    func testAnHourOldContextForbidsTheCopyBeforeTheFirstFrame() {
        for left in [rules(keep: false), rules(nil, keep: false, locked: true), rules("bb")] {
            leaveACopy()
            let library = make()
            var frames: [WatchHome?] = []
            let watching = library.$home.sink { frames.append($0) }
            clock += 3600
            library.activated(left)
            XCTAssertTrue(frames.allSatisfy { $0 == nil })
            XCTAssertEqual(files, [])
            XCTAssertNil(library.home)
            watching.cancel()
        }
    }

    func testAppLockTakesTheFilesAndLeavesTheScreen() async {
        await connected()
        XCTAssertEqual(files, ["home.json"])
        clock += 1
        library.received(rules(keep: false))
        XCTAssertEqual(files, [])
        XCTAssertNotNil(library.home)
        XCTAssertEqual(library.epoch, 0)
        clock += 1
        library.received(rules())
        XCTAssertEqual(files, ["home.json"], "allowed again")
    }

    func testAnotherProfile() async {
        await connected()
        phone.answer = { [unowned self] _ in ok(.home(home("bb", []))) }
        clock += 1
        library.received(rules("bb"))
        XCTAssertNil(library.home)
        XCTAssertEqual(library.epoch, 1)
        XCTAssertEqual(files, [])
        await settle()
        XCTAssertEqual(library.home?.scope, "bb")
        XCTAssertEqual(library.phase, .ready)
        // An older word does not bring the first one back.
        clock -= 100
        library.received(rules("aa"))
        XCTAssertEqual(library.home?.scope, "bb")
        // The page of Home may know it before the state does.
        phone.answer = { [unowned self] _ in ok(.home(home("cc"))) }
        await library.refreshHome()
        XCTAssertEqual(library.epoch, 2)
        XCTAssertEqual(library.home?.scope, "cc")
    }

    func testTheLockOfTheIPhone() async {
        await connected()
        phone.answer = { [unowned self] _ in no(.locked) }
        let answer = await library.title("m1")
        XCTAssertEqual(answer, .trouble(.locked))
        XCTAssertEqual(library.phase, .trouble(.locked))
        XCTAssertNil(library.home)
        XCTAssertEqual(library.epoch, 1)
        XCTAssertEqual(files, [])
        phone.answer = { [unowned self] _ in ok(.home(home())) }
        clock += 1
        library.received(rules())
        await settle()
        XCTAssertEqual(library.phase, .ready)
        XCTAssertNotNil(library.home)
    }

    func testAnAnswerForTheProfileBefore() async {
        await connected()
        phone.answer = { [unowned self] request in
            if request == .home { return ok(.home(home("bb"))) }
            clock += 1
            library.received(rules("bb"))
            return ok(.title(WatchTitle(card: film, play: film)))
        }
        let title = await library.title("m1")
        XCTAssertEqual(title, .gone)
        await settle()
        XCTAssertEqual(library.home?.scope, "bb")
    }

    func testAHomeAskedBeforeAppLockWritesNothing() async {
        phone.answer = { [unowned self] _ in
            // The first answer was made before the lock was turned on.
            guard phone.asked.count == 1 else { return ok(.home(home(keep: false))) }
            library.received(rules(keep: false))
            return ok(.home(home()))
        }
        library.activated(nil)
        await library.refreshHome()
        XCTAssertEqual(phone.asked, [.home, .home])
        XCTAssertEqual(library.phase, .ready)
        XCTAssertEqual(files, [])
    }

    // MARK: Pages

    func testTheIPhoneIsNotUpYet() async {
        phone.answer = { [unowned self] _ in phone.asked.count == 1 ? no(.starting) : ok(.home(home())) }
        library.activated(nil)
        await library.refreshHome()
        XCTAssertEqual(library.phase, .ready)
        XCTAssertEqual(phone.limits, [25, 12], "awake after the first answer")
        clock += 31
        phone.answer = { _ in .timedOut }
        let title = await library.title("m1")
        XCTAssertEqual(title, .trouble(.openPhone))
        XCTAssertEqual(phone.limits.suffix(2), [25, 25])
        XCTAssertEqual(phone.count(.title(id: "m1")), 2)
        XCTAssertEqual(library.phase, .ready)
    }

    func testTroublesWithoutACopy() async {
        library.activated(nil)
        phone.answer = { _ in .reply(WatchReply(message: ["v": 1, "ok": false])) }
        await library.refreshHome()
        XCTAssertEqual(library.phase, .trouble(.updatePhone))
        XCTAssertEqual(phone.asked, [.home])
        phone.answer = { _ in .timedOut }
        await library.refreshHome()
        XCTAssertEqual(library.phase, .trouble(.openPhone))
        phone.reachable = false
        await library.reachabilityChanged()
        XCTAssertEqual(library.phase, .trouble(.phoneAway))
        phone.reachable = true
        phone.answer = { [unowned self] request in
            request == .home ? ok(.home(home())) : .reply(WatchReply(ok: true, state: WatchState(player: nil, at: clock)))
        }
        await library.reachabilityChanged()
        XCTAssertEqual(library.phase, .ready)
        XCTAssertEqual(remote.screen, .idle)
    }

    func testPages() async {
        await connected()
        let items = WatchItems(items: [film], offset: 0, total: 1)
        phone.answer = { [unowned self] request in
            switch request {
            case .list, .episodes, .search: ok(.items(items))
            case .devices: ok(.devices(WatchDevices(devices: [tv], chosen: "ktv")))
            default: no(.gone)
            }
        }
        let list = await library.list(.movies, offset: 0)
        let episodes = await library.episodes("s1", season: 1, offset: 0)
        let found = await library.search("  salt ")
        let nothing = await library.search(" ")
        let devices = await library.devices()
        let title = await library.title("m9")
        XCTAssertEqual(list, .page(items))
        XCTAssertEqual(episodes, .page(items))
        XCTAssertEqual(found, .page(items))
        XCTAssertEqual(nothing, .page(WatchItems(items: [], offset: 0, total: 0)))
        XCTAssertEqual(devices, .page(WatchDevices(devices: [tv], chosen: "ktv")))
        XCTAssertEqual(title, .gone)
        XCTAssertEqual(phone.asked, [
            .list(.movies, offset: 0), .episodes(id: "s1", season: 1, offset: 0), .search("salt"), .devices,
            .title(id: "m9"),
        ])
    }

    // MARK: Turning a film on

    func testALostAnswerIsAskedForWithTheSameTry() async {
        await connected()
        phone.answer = { [unowned self] _ in
            XCTAssertEqual(library.start, .turningOn(tv))
            switch phone.starts.count {
            case 1: return .timedOut
            case 2: return no(.starting)
            case 3: return no(.opening)
            case 4: return .failed(7014)
            default: return .reply(WatchReply(ok: true, state: playing("ktv")))
            }
        }
        await library.play(film, on: tv)
        XCTAssertEqual(phone.asked.count, 5)
        XCTAssertEqual(Set(phone.starts).count, 1)
        XCTAssertEqual(library.start, .started(tv))
        XCTAssertEqual(remote.player?.device, "ktv")
        // The next tap is another one.
        await library.play(film, on: tv)
        XCTAssertEqual(Set(phone.starts).count, 2)
        library.closeStart()
        XCTAssertEqual(library.start, .idle)
    }

    func testRefusals() async {
        await connected()
        let cases: [(PhoneAnswer, WatchStart)] = [
            (no(.refused, "source_off"), .refused(.cannotOpen, tv)),
            (no(.refused, "picker"), .refused(.openThere, tv)),
            (no(.gone), .refused(.noFile, tv)),
            (.reply(WatchReply(message: ["v": 1, "ok": false])), .trouble(.updatePhone)),
        ]
        for (answer, outcome) in cases {
            phone.answer = { _ in answer }
            await library.play(film, on: tv)
            XCTAssertEqual(library.start, outcome)
        }
        XCTAssertEqual(Set(phone.starts).count, 4, "each was the last word")
        await library.play(WatchCard(id: "s1", kind: .show, title: "Harbor Lights"), on: tv)
        XCTAssertEqual(phone.starts.count, 4)
    }

    func testAMinuteWithoutAnOutcome() async {
        await connected()
        phone.answer = { [unowned self] _ in no(.starting) }
        await library.play(film, on: tv)
        XCTAssertEqual(library.start, .refused(.silent, tv))
        phone.answer = { [unowned self] _ in no(.opening) }
        await library.play(film, on: tv)
        XCTAssertEqual(library.start, .refused(.cannotOpen, tv))
        XCTAssertGreaterThan(phone.starts.count, 100)
        XCTAssertEqual(Set(phone.starts).count, 2, "one for each tap")
    }

    func testTheIPhoneIsAwayDuringTheStart() async {
        await connected()
        phone.reachable = false
        let tap = clock
        await library.play(film, on: tv)
        XCTAssertEqual(library.start, .trouble(.phoneAway))
        XCTAssertEqual(clock.timeIntervalSince(tap), 5, accuracy: 1)
    }

    func testPlayingBeforeItsState() async {
        await connected()
        remote.received(playing("kpc"))
        phone.answer = { [unowned self] request in
            guard request == .refresh else { return .reply(WatchReply(ok: true)) }
            // Another device plays: the remote does not open yet.
            XCTAssertEqual(library.start, .turningOn(tv))
            XCTAssertEqual(remote.player?.device, "kpc")
            return .reply(WatchReply(ok: true, state: playing("ktv")))
        }
        await library.play(film, on: tv)
        XCTAssertEqual(library.start, .started(tv))
        XCTAssertEqual(remote.player?.device, "ktv")
    }

    func testAPlayerThatNeverComes() async {
        await connected()
        phone.answer = { [unowned self] request in
            request == .refresh
                ? .reply(WatchReply(ok: true, state: WatchState(player: nil, at: clock))) : .reply(WatchReply(ok: true))
        }
        let tap = clock
        await library.play(film, on: tv)
        XCTAssertEqual(library.start, .started(tv))
        XCTAssertNil(remote.player)
        XCTAssertGreaterThanOrEqual(clock.timeIntervalSince(tap), 10)
    }

    func testAClosedStartIsNotAskedForAgain() async {
        await connected()
        phone.answer = { [unowned self] _ in
            library.closeStart()
            return no(.opening)
        }
        await library.play(film, on: tv)
        XCTAssertEqual(library.start, .idle)
        XCTAssertEqual(phone.starts.count, 1)
        // It opened there and was closed. Tapped again: another start, or the
        // iPhone would repeat its answer about the first one.
        phone.answer = { [unowned self] _ in .reply(WatchReply(ok: true, state: playing("ktv"))) }
        await library.play(film, on: tv)
        XCTAssertEqual(phone.starts.count, 2)
        XCTAssertEqual(Set(phone.starts).count, 2)
        XCTAssertEqual(library.start, .started(tv))
    }

    func testASecondTapOnTheSameButtonIsTheSameStart() async {
        await connected()
        var nested = false
        phone.answer = { [unowned self] _ in
            if !nested {
                nested = true
                await library.play(film, on: tv)
            }
            return .reply(WatchReply(ok: true, state: playing("ktv")))
        }
        await library.play(film, on: tv)
        XCTAssertEqual(phone.starts.count, 1)
        XCTAssertEqual(library.start, .started(tv))
    }

    func testALockDuringTheStart() async {
        await connected()
        phone.answer = { [unowned self] request in
            request == .refresh ? .reply(WatchReply(ok: true, state: playing("ktv"))) : no(.locked)
        }
        await library.play(film, on: tv)
        XCTAssertEqual(library.start, .trouble(.locked))
        XCTAssertEqual(library.phase, .trouble(.locked))
        XCTAssertEqual(files, [])
        XCTAssertEqual(phone.count(.refresh), 1)
        XCTAssertEqual(remote.player?.device, "ktv", "the film did open")
    }

    // MARK: Pictures

    private func cards(_ n: Int) -> [WatchCard] {
        (0..<n).map { WatchCard(id: "m\($0)", kind: .movie, title: "Film \($0)", art: "00000000000000c\($0)") }
    }

    private func pictures(_ cards: [WatchCard]) async -> [Data?] {
        let library = self.library
        let tasks = cards.map { card in Task { await library.art(card, .poster) } }
        var all: [Data?] = []
        for task in tasks { all.append(await task.value) }
        return all
    }

    private func give(_ asks: [WatchArtAsk]) -> PhoneAnswer {
        ok(.art(WatchArtPage(art: Dictionary(uniqueKeysWithValues: asks.map { ($0.key, Data($0.key.utf8)) }))))
    }

    func testPicturesComeTogetherAndOneRequestAtATime() async {
        await connected()
        phone.answer = { [unowned self] request in
            guard case let .art(asks, _, _) = request else { return .timedOut }
            return give(asks)
        }
        let all = await pictures(cards(6))
        XCTAssertEqual(all, cards(6).map { Data($0.art!.utf8) })
        XCTAssertEqual(phone.arts.map { $0.keys.count }, [4, 2])
        XCTAssertEqual(phone.picturesAtOnce, 1)
        _ = await pictures(cards(6))
        XCTAssertEqual(phone.arts.count, 2, "they are here")
        XCTAssertEqual(files.count, 7)
        let none = await library.art(film, .wide)
        XCTAssertNil(none, "the card has no such picture")
    }

    func testPicturesWaitForTheFirstLiveHome() async {
        leaveACopy()
        library.activated(nil)
        let card = cards(1)[0], library = self.library
        let waiting = Task { await library.art(card, .poster) }
        await settle()
        XCTAssertTrue(phone.asked.isEmpty)
        phone.answer = { [unowned self] request in
            if case let .art(asks, _, _) = request { return give(asks) }
            return ok(.home(home()))
        }
        await library.refreshHome()
        let data = await waiting.value
        XCTAssertNotNil(data)
    }

    func testATooLargeAnswerIsAskedForInASmallerSize() async {
        await connected()
        phone.answer = { [unowned self] request in
            guard case let .art(asks, _, max) = request else { return .timedOut }
            return max > 30000 ? .failed(7009) : give(asks)
        }
        let all = await pictures(cards(4))
        XCTAssertFalse(all.contains(nil))
        XCTAssertEqual(phone.arts.map { $0.keys.count }, [4, 1, 3])
        XCTAssertEqual(phone.arts.map { $0.max }, [45000, 22500, 22500])
        // Never small enough: a tile, and no more questions.
        phone.asked = []
        phone.answer = { _ in .failed(7009) }
        let lost = await library.art(film, .poster)
        XCTAssertNil(lost)
        XCTAssertEqual(phone.arts.map { $0.max }, [22500, 11250])
        _ = await library.art(film, .poster)
        XCTAssertEqual(phone.arts.count, 2)
    }

    func testTheSizeOfPicturesRecovers() async {
        await connected()
        let all = cards(4)
        phone.answer = { [unowned self] request in
            guard case let .art(asks, _, _) = request else { return .timedOut }
            return phone.arts.count == 1 ? .failed(7014) : give(asks)
        }
        _ = await library.art(all[0], .poster)
        _ = await library.art(all[1], .poster)
        clock += WatchLibrary.artRecovery
        _ = await library.art(all[2], .poster)
        _ = await library.art(all[3], .poster)
        XCTAssertEqual(phone.arts.map { $0.max }, [45000, 22500, 22500, 45000, 45000])
    }

    func testNoPictureAndAnotherPicture() async {
        let all = cards(3)
        await connected(home("aa", all))
        let renewed = home("aa", [film])
        phone.answer = { [unowned self] request in
            guard case .art = request else { return ok(.home(renewed)) }
            return ok(.art(WatchArtPage(art: [:], none: [all[0].art!, all[1].art!], stale: [all[2].art!])))
        }
        let data = await pictures(all)
        XCTAssertEqual(data, [nil, nil, nil])
        XCTAssertEqual(library.staleArt, [all[2].art!])
        await settle()
        XCTAssertEqual(library.home, renewed)
        _ = await pictures(all)
        XCTAssertEqual(phone.arts.count, 1)
        XCTAssertEqual(phone.count(.home), 1)
    }

    func testAPictureThatNeverFits() async {
        await connected()
        phone.answer = { [unowned self] _ in ok(.art(WatchArtPage(art: [:]))) }
        let data = await library.art(film, .poster)
        XCTAssertNil(data)
        XCTAssertEqual(phone.arts.count, WatchLibrary.artTries)
    }

    func testPicturesAreNotWrittenWhenTheIPhoneForbidsIt() async {
        await connected(home(keep: false))
        phone.answer = { [unowned self] request in
            guard case let .art(asks, _, _) = request else { return .timedOut }
            return give(asks)
        }
        let data = await library.art(film, .poster)
        XCTAssertNotNil(data)
        XCTAssertEqual(files, [])
    }

    func testACellThatIsGoneIsNotAskedFor() async {
        library.activated(nil)
        let library = self.library, film = self.film
        let task = Task { await library.art(film, .poster) }
        await settle()
        task.cancel()
        let data = await task.value
        XCTAssertNil(data)
        await connected()
        await settle()
        XCTAssertTrue(phone.arts.isEmpty)
    }

    func testPicturesWaitWhileTheIPhoneIsAway() async {
        await connected()
        phone.reachable = false
        let library = self.library, film = self.film
        let task = Task { await library.art(film, .poster) }
        await settle()
        phone.reachable = true
        phone.answer = { [unowned self] request in
            if case let .art(asks, _, _) = request { return give(asks) }
            return .reply(WatchReply(ok: true))
        }
        await library.reachabilityChanged()
        let data = await task.value
        XCTAssertNotNil(data)
    }
}
