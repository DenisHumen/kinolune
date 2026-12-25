// SPDX-License-Identifier: MPL-2.0
// TV-010: what the app leaves for the Top Shelf extension, what it must
// never leave there (locked profiles, App Lock, another profile), and the
// links of the cards. EXT-005: a title another device asks for.
import PACore
@testable import TVApp
import XCTest

/// A library whose profile and rows the test sets.
private final class ShelfLibrary: LibraryBrowsing, @unchecked Sendable {
    let profiles: FixtureProfiles
    var rows: HomeContent
    /// Runs inside `home`, as if the profile changed during the read.
    var duringRead: (() -> Void)?

    init(profiles: FixtureProfiles = .single(), rows: HomeContent) {
        self.profiles = profiles
        self.rows = rows
    }

    var profileService: ProfileService? { profiles }
    func home(rowLimit _: Int) throws -> HomeContent {
        duringRead?()
        return rows
    }

    func movies(watchedLast _: Bool) throws -> [TVItem] { [] }
    func shows(watchedLast _: Bool) throws -> [TVItem] { [] }
    func episodes(showID _: String) throws -> [TVItem] { [] }
    func item(id: String) throws -> TVItem? {
        (rows.continueWatching + rows.recentMovies + rows.recentShows).first { $0.id == id }
    }

    func genres(id _: String) throws -> [String] { [] }
    func facts(id _: String) throws -> ItemFacts { ItemFacts() }
    func search(_: String, limit _: Int) throws -> SearchResults { SearchResults() }
    func familySettings() throws -> [String: String?] { [:] }
    func recordSetting(_: String, _: String?) throws -> Bool { false }

    /// What the source says about every file, and what happens meanwhile.
    var check = PlayCheck.ready
    var duringCheck: (() -> Void)?
}

extension ShelfLibrary: PlaybackLibrary {
    func playTarget(itemID: String) throws -> PlayTarget {
        try FixturePlayback(askPassword: false).playTarget(itemID: itemID)
    }

    func checkPlay(_: PlayTarget) -> PlayCheck {
        duringCheck?()
        return check
    }

    func saveProgress(itemID _: String, positionMs _: UInt64, durationMs _: UInt64, watched _: Bool) throws {}
    func setSourcePassword(sourceID _: Int64, password _: String) throws {}
    func previews(for _: PlayTarget) -> SeekPreviews? { nil }
    func sources() throws -> [LibrarySource] { [] }
    func checkSource(id _: Int64) -> PlayCheck { .ready }
}

/// Serves one picture for every URL, or fails.
private final class OnePicture: ImageSource, @unchecked Sendable {
    let data: Data?
    /// Runs before an answer: something happens while a poster loads.
    var beforeAnswer: (@Sendable () -> Void)?
    init(_ data: Data?) { self.data = data }
    func fetchImage(_: String) async throws -> Data {
        beforeAnswer?()
        guard let data else { throw ImageSourceError.status(503) }
        return data
    }
}

/// Holds back every request until `open`; until then it looks like a host
/// that never answers.
private final class SilentHost: ImageSource, @unchecked Sendable {
    let data: Data
    let requests = Counter()
    private let lock = NSLock()
    private var isOpen = false
    init(_ data: Data) { self.data = data }
    func open() { lock.withLock { isOpen = true } }
    func fetchImage(_: String) async throws -> Data {
        requests.add()
        while !lock.withLock({ isOpen }) { try await Task.sleep(for: .milliseconds(10)) }
        return data
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func add() { lock.withLock { n += 1 } }
}

final class TopShelfTests: XCTestCase {
    private var root: URL!
    private var store: TopShelfStore!
    private let changes = Counter()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tv010-\(UUID().uuidString)")
        store = TopShelfStore(directory: root.appendingPathComponent("shelf", isDirectory: true))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private static let picture = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 200)).pngData { context in
        UIColor.systemTeal.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
    }

    private func publisher(_ source: ImageSource = OnePicture(TopShelfTests.picture)) -> TopShelfPublisher {
        let changes = changes
        return TopShelfPublisher(
            store: store, cache: ImageCache(directory: root.appendingPathComponent("images")),
            source: source, changed: { changes.add() }
        )
    }

    private func item(_ id: String, _ kind: TVItem.Kind = .movie, added: TimeInterval? = nil) -> TVItem {
        var item = TVItem(id: id, kind: kind, title: "Sample \(id)")
        item.posterURL = URL(string: "https://img.example/\(id).jpg")
        item.addedAt = added.map(Date.init(timeIntervalSince1970:))
        return item
    }

    private var rows: HomeContent {
        var started = item("m1")
        started.progress = 0.4
        var next = item("e11", .episode)
        (next.showID, next.showTitle, next.season, next.episode, next.upNext) = ("s1", "Sample Show", 1, 2, true)
        return HomeContent(
            continueWatching: [started, next],
            recentMovies: [item("m3", added: 30), item("m1", added: 10)],
            recentShows: [item("s1", .show, added: 40), item("s2", .show, added: 20)]
        )
    }

    private var nothingIsShown: Bool {
        store.read() == nil && !FileManager.default.fileExists(atPath: store.file.path)
            && !FileManager.default.fileExists(atPath: store.images.path)
    }

    // MARK: content

    func testContinueWatchingAndNewWithPosters() async throws {
        await publisher().publish(library: ShelfLibrary(rows: rows), appLock: false)
        let shelf = try XCTUnwrap(store.read())
        XCTAssertEqual(shelf.continueWatching.map(\.id), ["m1", "e11"])
        XCTAssertEqual(shelf.continueWatching.map(\.title), ["Sample m1", "Sample Show · S1 · E2"])
        XCTAssertEqual(shelf.continueWatching.map(\.progress), [0.4, nil])
        // The newest first, without what is being watched (m1, the show s1).
        XCTAssertEqual(shelf.new.map(\.id), ["m3", "s2"])
        XCTAssertEqual(shelf.new.map(\.playable), [true, false])
        for card in shelf.items {
            let file = store.images.appendingPathComponent(card.image)
            let image = try XCTUnwrap(UIImage(data: Data(contentsOf: file)))
            XCTAssertEqual(image.size.width / image.size.height, 404.0 / 608, accuracy: 0.01)
        }
        XCTAssertTrue(shelf.items.allSatisfy { $0.image.hasPrefix("p-") }, "no placeholder is left")
        // The rows at once, then the posters.
        XCTAssertEqual(changes.value, 2)
    }

    func testWithoutAPosterTheCardHasPlaceholderArt() async throws {
        var plain = item("m7")
        plain.posterURL = nil
        let library = ShelfLibrary(rows: HomeContent(recentMovies: [plain, item("m8")]))
        await publisher(OnePicture(nil)).publish(library: library, appLock: false)
        let shelf = try XCTUnwrap(store.read())
        XCTAssertEqual(shelf.new.count, 2)
        for card in shelf.new {
            let data = try Data(contentsOf: store.images.appendingPathComponent(card.image))
            XCTAssertEqual(UIImage(data: data)?.size, CGSize(width: 808, height: 1216))
        }
    }

    func testTheSameRowsAreWrittenOnceAndOldPostersGo() async throws {
        let library = ShelfLibrary(rows: rows)
        let publisher = publisher()
        await publisher.publish(library: library, appLock: false)
        let once = changes.value
        await publisher.publish(library: library, appLock: false)
        XCTAssertEqual(changes.value, once)

        library.rows = HomeContent(recentMovies: [item("m9")])
        await publisher.publish(library: library, appLock: false)
        XCTAssertGreaterThan(changes.value, once)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.images.path),
                       [try XCTUnwrap(store.read()).new[0].image])

        library.rows = HomeContent()
        await publisher.publish(library: library, appLock: false)
        XCTAssertTrue(nothingIsShown, "an empty library shows the static image")
    }

    func testDatesOrderMoviesAndShowsTogether() {
        let fresh = TopShelfPublisher.select(HomeContent(
            recentMovies: [item("m1", added: 50), item("m2", added: 40), item("m3", added: 10)],
            recentShows: [item("s1", .show, added: 45), item("s2", .show, added: 20)]
        )).new
        XCTAssertEqual(fresh.map(\.id), ["m1", "s1", "m2", "s2", "m3"])
        // No dates: in turn.
        let turns = TopShelfPublisher.select(HomeContent(
            recentMovies: [item("m1"), item("m2"), item("m3")], recentShows: [item("s1", .show)]
        )).new
        XCTAssertEqual(turns.map(\.id), ["m1", "s1", "m2", "m3"])
    }

    // MARK: what must not be on the home screen

    func testAppLockTakesEverythingOff() async {
        let library = ShelfLibrary(rows: rows)
        let publisher = publisher()
        await publisher.publish(library: library, appLock: false)
        XCTAssertFalse(nothingIsShown)
        let shown = changes.value
        await publisher.publish(library: library, appLock: true)
        XCTAssertTrue(nothingIsShown)
        XCTAssertEqual(changes.value, shown + 1)
    }

    func testAProfileWithAPinShowsNothing() async throws {
        let profiles = FixtureProfiles.household()
        let library = ShelfLibrary(profiles: profiles, rows: rows)
        let publisher = publisher()
        // The parent has a PIN.
        await publisher.publish(library: library, appLock: false)
        XCTAssertTrue(nothingIsShown)
        // The guest has none.
        _ = try profiles.switchProfile(id: FixtureProfiles.guestID, pin: nil, parentToken: nil)
        await publisher.publish(library: library, appLock: false)
        XCTAssertFalse(nothingIsShown)
        // Back to the parent: what the guest watched is off too.
        _ = try profiles.switchProfile(id: FixtureProfiles.parentID, pin: FixtureProfiles.parentPin, parentToken: nil)
        await publisher.publish(library: library, appLock: false)
        XCTAssertTrue(nothingIsShown)
    }

    /// A kid profile is entered without its PIN and shows its own, filtered
    /// library.
    func testAKidProfileShowsOnlyWhatItMaySee() async throws {
        await publisher(OnePicture(nil)).publish(
            library: FixtureLibrary(profiles: .household(kidActive: true)), appLock: false
        )
        let shelf = try XCTUnwrap(store.read())
        let movies = shelf.items.filter { $0.id.hasPrefix("m") }.compactMap { Int($0.id.dropFirst()) }
        let shows = shelf.items.filter { $0.id.hasPrefix("s") }.compactMap { Int($0.id.dropFirst()) }
        XCTAssertFalse(movies.isEmpty)
        XCTAssertLessThanOrEqual(try XCTUnwrap(movies.max()), FixtureLibrary.kidMovieCount)
        XCTAssertLessThanOrEqual(shows.max() ?? 0, FixtureLibrary.kidShowCount)
    }

    func testAProfileChangedDuringTheReadIsNotWritten() async throws {
        let profiles = FixtureProfiles.household()
        _ = try profiles.switchProfile(id: FixtureProfiles.guestID, pin: nil, parentToken: nil)
        let library = ShelfLibrary(profiles: profiles, rows: rows)
        library.duringRead = {
            _ = try? profiles.switchProfile(id: FixtureProfiles.kidID, pin: nil, parentToken: nil)
        }
        await publisher().publish(library: library, appLock: false)
        XCTAssertTrue(nothingIsShown)
    }

    func testAWithdrawalWhilePostersLoadWins() async {
        let source = OnePicture(Self.picture)
        let publisher = publisher(source)
        source.beforeAnswer = { publisher.withdraw() }
        await publisher.publish(library: ShelfLibrary(rows: rows), appLock: false)
        XCTAssertTrue(nothingIsShown)
    }

    /// The guest's publish waits for posters, the kid's one is written, then
    /// the guest's finishes: the kid's rows stay.
    func testAnOlderPublishThatEndsLastLeavesTheNewerRows() async throws {
        let profiles = FixtureProfiles.household()
        _ = try profiles.switchProfile(id: FixtureProfiles.guestID, pin: nil, parentToken: nil)
        let host = SilentHost(Self.picture)
        let publisher = publisher(host)
        let guest = ShelfLibrary(profiles: profiles, rows: rows)
        let older = Task { await publisher.publish(library: guest, appLock: false) }
        try await wait { host.requests.value > 0 }

        _ = try profiles.switchProfile(id: FixtureProfiles.kidID, pin: nil, parentToken: nil)
        let kid = ShelfLibrary(profiles: profiles, rows: HomeContent(recentMovies: [item("m9")]))
        await publisher.publish(library: kid, appLock: false, download: false)
        XCTAssertEqual(store.read()?.items.map(\.id), ["m9"])

        host.open()
        await older.value
        XCTAssertEqual(store.read()?.items.map(\.id), ["m9"])
    }

    /// The older publish fails while reading, after a newer one has written.
    func testAnOlderReadThatFailsLeavesTheNewerRows() async throws {
        let profiles = FixtureProfiles.household()
        _ = try profiles.switchProfile(id: FixtureProfiles.guestID, pin: nil, parentToken: nil)
        let publisher = publisher()
        let reading = DispatchSemaphore(value: 0)
        let goOn = DispatchSemaphore(value: 0)
        let guest = ShelfLibrary(profiles: profiles, rows: rows)
        guest.duringRead = {
            reading.signal()
            goOn.wait()
        }
        let older = Task.detached { await publisher.publish(library: guest, appLock: false) }
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                reading.wait()
                done.resume()
            }
        }
        _ = try profiles.switchProfile(id: FixtureProfiles.kidID, pin: nil, parentToken: nil)
        let kid = ShelfLibrary(profiles: profiles, rows: HomeContent(recentMovies: [item("m9")]))
        await publisher.publish(library: kid, appLock: false, download: false)
        goOn.signal()
        await older.value
        XCTAssertEqual(store.read()?.items.map(\.id), ["m9"])
    }

    // MARK: an image host that does not answer

    private func wait(until done: () -> Bool) async throws {
        for _ in 0 ..< 500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }

    func testRowsAndProgressDoNotWaitForPosters() async throws {
        let library = ShelfLibrary(rows: rows)
        let host = SilentHost(Self.picture)
        let publisher = publisher(host)
        let publish = Task { await publisher.publish(library: library, appLock: false) }
        try await wait { host.requests.value > 0 }
        let shelf = try XCTUnwrap(store.read())
        XCTAssertEqual(shelf.continueWatching.map(\.progress), [0.4, nil])
        for card in shelf.items {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: store.images.appendingPathComponent(card.image).path
            ))
        }

        // The player saved a new place while the posters are still awaited.
        library.rows.continueWatching[0].progress = 0.6
        let before = host.requests.value
        await publisher.publish(library: library, appLock: false, download: false)
        XCTAssertEqual(store.read()?.continueWatching.first?.progress, 0.6)
        XCTAssertEqual(host.requests.value, before, "nothing is fetched on the way to the background")

        // The host is back: the next visit brings the posters.
        host.open()
        await publish.value
        await publisher.publish(library: library, appLock: false)
        let full = try XCTUnwrap(store.read())
        XCTAssertEqual(full.continueWatching.first?.progress, 0.6)
        XCTAssertTrue(full.items.allSatisfy { $0.image.hasPrefix("p-") })
    }

    func testWhoMayBeShown() {
        XCTAssertFalse(TopShelfPublisher.mayShow(nil, appLock: false))
        XCTAssertTrue(TopShelfPublisher.mayShow(TVProfile(id: 1, name: ""), appLock: false))
        XCTAssertFalse(TopShelfPublisher.mayShow(TVProfile(id: 1, name: ""), appLock: true))
        XCTAssertFalse(TopShelfPublisher.mayShow(TVProfile(id: 1, name: "", hasPin: true), appLock: false))
    }

    // MARK: links

    func testLinksRoundTripAndOnlyLibraryIDsPass() throws {
        for link in [TopShelfLink.item("s12"), .play("m3"), .play("e45")] {
            XCTAssertEqual(TopShelfLink(link.url), link)
        }
        for bad in ["kinolune-tv://item/", "kinolune-tv://item/m1/../x", "kinolune-tv://item/t1",
                    "kinolune-tv://play/s1", "kinolune-tv://delete/m1", "https://item/m1",
                    "kinolune-tv://item/m1?x=1", "kinolune-tv://item/m1%20"] {
            XCTAssertNil(TopShelfLink(try XCTUnwrap(URL(string: bad))), bad)
        }
    }

    /// BUG-261: Now Playing belongs to no page: both links close it, and
    /// before the player of the link opens.
    @MainActor
    func testALinkClosesTheScreensAboveTheTabs() async {
        let browse = BrowseModel { FixtureLibrary() }
        await browse.load()
        let router = AppRouter(sound: { _ in })
        let model = TopShelfModel(publisher: publisher())
        var playingWhenClosed: [String?] = []
        router.onReset = { playingWhenClosed.append(model.playing?.itemID) }

        model.received(TopShelfLink.item("m2").url)
        await model.openPending(ready: { true }, browse: browse, router: router)
        XCTAssertEqual(playingWhenClosed, [nil])
        XCTAssertEqual(router.stack(of: .home), [.item(id: "m2")])

        model.received(TopShelfLink.play("m3").url)
        await model.openPending(ready: { true }, browse: browse, router: router)
        XCTAssertEqual(playingWhenClosed, [nil, nil])
        XCTAssertEqual(model.playing?.itemID, "m3")
    }

    @MainActor
    func testALinkWaitsForTheGateAndOpensOnlyWhatIsVisible() async {
        let browse = BrowseModel { FixtureLibrary(profiles: .household(kidActive: true)) }
        await browse.load()
        let router = AppRouter(selection: .movies, sound: { _ in })
        let model = TopShelfModel(publisher: publisher())

        model.received(TopShelfLink.item("m2").url)
        await model.openPending(ready: { false }, browse: browse, router: router)
        XCTAssertEqual(model.pending, .item("m2"), "a PIN pad is up: the link waits")
        XCTAssertEqual(router.selection, .movies)

        await model.openPending(ready: { true }, browse: browse, router: router)
        XCTAssertNil(model.pending)
        XCTAssertEqual(router.selection, .home)
        XCTAssertEqual(router.stack(of: .home), [.item(id: "m2")])

        // Above the kid's limit: Home, not the page.
        model.received(TopShelfLink.item("m14").url)
        await model.openPending(ready: { true }, browse: browse, router: router)
        XCTAssertEqual(router.stack(of: .home), [])

        model.received(TopShelfLink.play("m3").url)
        await model.openPending(ready: { true }, browse: browse, router: router)
        XCTAssertEqual(model.playing?.itemID, "m3")
    }

    // MARK: a title another device asks for (EXT-005)

    /// A TV where m1 plays over the page of m3, and what the asker heard.
    @MainActor
    private final class AskedTV {
        let library: ShelfLibrary
        let browse: BrowseModel
        let router = AppRouter(selection: .movies, sound: { _ in })
        let link: RemoteLink
        let model: TopShelfModel
        var gate: String?
        var heard: [String] = []

        init(_ library: ShelfLibrary, publisher: TopShelfPublisher) async {
            self.library = library
            browse = BrowseModel { library }
            let defaults = UserDefaults(suiteName: "top-shelf-asked-tests")!
            defaults.removePersistentDomain(forName: "top-shelf-asked-tests")
            link = RemoteLink(defaults: defaults)
            model = TopShelfModel(publisher: publisher, remote: link)
            link.gate = { [unowned self] in gate }
            link.openTitle = { [model] id, _ in model.open(itemID: id) }
            link.open = { [model] id, at in
                model.take(itemID: id, positionMs: at)
                return true
            }
            link.tell = { [unowned self] in heard.append($0 == nil ? "ended" : "state") }
            link.answer = { [unowned self] ask, answer in
                let word = switch answer {
                case .opening: "opening"
                case .playing: "playing"
                case let .no(why): "no/" + why
                }
                heard.append(ask.id + ":" + word)
            }
            await browse.load()
            router.open(.item(id: "m3"), in: .movies)
            model.playing = .init(itemID: "m1")
        }

        func ask(_ id: String, _ item: String) {
            link.run(.open(ask: FamilyAsk(device: "phone", id: id), profileOk: true, itemId: item))
        }

        func open() async {
            await model.openPending(ready: { self.gate == nil }, browse: browse, router: router)
        }

        /// m1 plays on and its page is still there.
        var untouched: Bool {
            model.playing?.itemID == "m1" && router.stack(of: .movies) == [.item(id: "m3")] && model.pending == nil
        }
    }

    @MainActor
    func testARefusalClosesNothing() async {
        let tv = await AskedTV(ShelfLibrary(rows: rows), publisher: publisher())
        tv.ask("a", "m99")
        await tv.open()
        XCTAssertEqual(tv.heard, ["a:opening", "a:no/not_found"])
        XCTAssertTrue(tv.untouched)
        let refusals: [(PlayCheck, String)] = [
            (.unreachable(details: "x"), "source_off"), (.notFound(details: "x"), "not_found"),
            (.passwordNeeded(sourceId: 1, sourceName: "NAS", username: nil), "password"), (.failed(details: "x"), "failed"),
        ]
        for (check, why) in refusals {
            tv.heard = []
            tv.library.check = check
            tv.ask("b", "m3")
            await tv.open()
            XCTAssertEqual(tv.heard, ["b:opening", "b:no/" + why])
            XCTAssertTrue(tv.untouched, why)
        }
        // Then it opens, from its saved place.
        tv.heard = []
        tv.library.check = .ready
        tv.ask("c", "m3")
        await tv.open()
        XCTAssertEqual(tv.model.playing?.itemID, "m3")
        XCTAssertNil(tv.model.playing?.startAt)
        XCTAssertEqual(tv.router.stack(of: .movies), [])
        XCTAssertEqual(tv.heard, ["c:opening"], "the player says the rest")
        tv.link.loaded(itemID: "m3")
        XCTAssertEqual(tv.heard, ["c:opening", "c:playing"])
    }

    /// Another device does not wait for a PIN, and the title does not open
    /// after it.
    @MainActor
    func testAGateThatComesUpMeanwhileIsTheAnswer() async {
        let tv = await AskedTV(ShelfLibrary(rows: rows), publisher: publisher())
        tv.ask("a", "m3")
        tv.gate = "picker"
        await tv.open()
        XCTAssertEqual(tv.heard, ["a:opening", "a:no/picker"])
        tv.gate = nil
        await tv.open()
        XCTAssertTrue(tv.untouched)

        tv.heard = []
        tv.library.duringCheck = { DispatchQueue.main.sync { MainActor.assumeIsolated { tv.gate = "locked" } } }
        tv.ask("b", "m3")
        await tv.open()
        XCTAssertEqual(tv.heard, ["b:opening", "b:no/locked"])
        XCTAssertTrue(tv.untouched)
        // As the root view does when the pad shows.
        tv.model.covered()
        XCTAssertNil(tv.model.playing)
        XCTAssertEqual(tv.heard.count, 2, "said once")
    }

    @MainActor
    func testANewerRequestTakesThePlaceOfAnOlderOne() async {
        let tv = await AskedTV(ShelfLibrary(rows: rows), publisher: publisher())
        // While the source of m3 answers, somebody wants m1 from 5 s.
        tv.library.duringCheck = {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated { tv.link.run(.take(itemId: "m1", positionMs: 5000)) }
            }
        }
        tv.ask("a", "m3")
        await tv.open()
        XCTAssertEqual(tv.heard, ["a:opening", "a:no/failed"])
        XCTAssertEqual(tv.model.playing?.itemID, "m1")
        XCTAssertEqual(tv.model.pending, .play("m1"))
        await tv.open()
        XCTAssertEqual(tv.model.playing?.startAt, 5000)

        // A card of the home screen is newer too.
        tv.library.duringCheck = nil
        tv.ask("b", "m3")
        tv.model.received(TopShelfLink.item("m3").url)
        XCTAssertEqual(tv.heard.last, "b:no/failed")
        await tv.open()
        XCTAssertNil(tv.model.playing)
        XCTAssertEqual(tv.router.stack(of: .home), [.item(id: "m3")])
    }

    /// A title that is not here: «no» at once, and what plays goes on.
    @MainActor
    func testATakeOfAMissingTitleClosesNothing() async {
        let tv = await AskedTV(ShelfLibrary(rows: rows), publisher: publisher())
        tv.link.run(.take(itemId: "m99", positionMs: 1))
        await tv.open()
        XCTAssertEqual(tv.heard, ["ended"])
        XCTAssertTrue(tv.untouched)
    }

    @MainActor
    func testWhyNothingMayOpen() {
        let pin = ProfileModel.Gate.pin(.init(purpose: .appLock, title: "", subtitle: nil, cancellable: false))
        let picker = ProfileModel.Gate.picker(cancellable: false)
        XCTAssertEqual(TopShelfModel.closed(ready: false, gate: picker, background: true), "not_ready")
        XCTAssertEqual(TopShelfModel.closed(ready: true, gate: picker, background: true), "picker")
        XCTAssertEqual(TopShelfModel.closed(ready: true, gate: pin, background: true), "background")
        XCTAssertEqual(TopShelfModel.closed(ready: true, gate: pin, background: false), "locked")
        XCTAssertNil(TopShelfModel.closed(ready: true, gate: nil, background: false))
    }
}
