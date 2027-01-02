// SPDX-License-Identifier: MPL-2.0
// TV-008: setting up the Apple TV without the network: the code a phone
// takes, a source typed by hand, one scan at a time.
import Combine
import PACore
import XCTest
@testable import TVApp

/// One source that came without its password; only «right» opens it.
private final class LockedSource: PlaybackLibrary, @unchecked Sendable {
    private let lock = NSLock()
    private var password: String?
    private var isOn = true
    /// Runs while the source is checked (off the main actor).
    var duringCheck: (() -> Void)?

    func turn(on: Bool) { lock.withLock { isOn = on } }

    func sources() throws -> [LibrarySource] {
        [LibrarySource(
            id: 9, kind: "smb", name: "Sample NAS", address: "smb://nas.invalid/media", username: "viewer",
            passwordMissing: lock.withLock { password == nil }, enabled: true, online: nil, lastError: nil
        )]
    }

    func setSourcePassword(sourceID _: Int64, password: String) throws { lock.withLock { self.password = password } }

    func checkSource(id: Int64) -> PlayCheck {
        duringCheck?()
        return lock.withLock {
            guard isOn else { return .unreachable(details: "timed out") }
            return password == "right" ? .ready : .passwordNeeded(sourceId: id, sourceName: "Sample NAS", username: "viewer")
        }
    }

    func playTarget(itemID _: String) throws -> PlayTarget { throw LibraryBrowseError.Invalid(details: "no items") }
    func checkPlay(_: PlayTarget) -> PlayCheck { .ready }
    func saveProgress(itemID _: String, positionMs _: UInt64, durationMs _: UInt64, watched _: Bool) throws {}
    func previews(for _: PlayTarget) -> SeekPreviews? { nil }
}

@MainActor
final class SetupModelTests: XCTestCase {
    private func until(_ what: String, _ ok: () -> Bool) async throws {
        for _ in 0 ..< 200 where !ok() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(ok(), what)
    }

    /// BUG-905: a film deleted on the phone leaves the Apple TV at once.
    func testWhatTheServerSaysIsSeenAtOnce() async throws {
        let setup = SetupModel(newsPause: .milliseconds(10), now: { .distantPast })
        let service = FixtureSetup()
        var reloads = 0, pages = 0
        setup.onLibraryChanged = { reloads += 1 }
        setup.onNews = { pages += 1 }
        await setup.open(service: service)
        try await until("the server is listened to") { service.listens }

        // The line opened and nothing was missed: the screens stay.
        service.news(source: 3, opened: true)
        try await until("it is looked at") { service.refreshed == [3] }
        XCTAssertEqual(reloads, 0)

        service.deleteAtServer()
        service.news(source: 3)
        try await until("the film is gone from the screens") { reloads == 1 && pages == 1 }
        try await until("new files are looked for") { service.refreshed == [3, 3] }
        XCTAssertFalse(setup.filling, "nothing to describe")

        // During a film nothing is read; right after it, it is.
        var covered = true
        setup.isCovered = { covered }
        service.deleteAtServer()
        service.news(source: 3)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.refreshed, [3, 3])
        covered = false
        try await until("after the film") { reloads == 2 && service.refreshed.count == 3 }

        // New films get their titles and posters.
        service.change = SourceChange(found: true, gone: false)
        service.news(source: 3)
        try await until("they are described") { setup.filling }
        XCTAssertNil(setup.progress, "quietly")

        // A scan that runs does not hold a deletion back.
        let before = reloads
        service.deleteAtServer()
        service.news(source: 3)
        try await until("gone during the scan") { reloads > before }

        setup.background()
        try await until("nobody listens in the background") { !service.listens }
        // Away and back at once: still listening in the end.
        for _ in 0 ..< 20 {
            await setup.foreground()
            setup.background()
        }
        await setup.foreground()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(service.listens)
    }

    func testAPhoneTakesTheCodeAndItsFilesAreRead() async throws {
        let setup = SetupModel(detailsPause: .seconds(60))
        var reloads = 0
        setup.onLibraryChanged = { reloads += 1 }
        await setup.open(service: FixtureSetup(hasPhone: true))
        XCTAssertFalse(setup.isPaired)
        setup.waitForPhone()
        try await until("a code is shown") { if case .waiting = setup.phone { true } else { false } }
        try await until("the phone answers") { if case .received = setup.phone { true } else { false } }
        try await until("it is a device of the family") { setup.isPaired }
        try await until("its files are read") { setup.progress != nil || setup.report != nil }
        try await until("the scan ends") { setup.report != nil }
        XCTAssertEqual(setup.report?.files, 40)
        XCTAssertNil(setup.progress)
        // Once for the titles, once for their posters.
        XCTAssertEqual(reloads, 2)
        // A paired device shows no code.
        setup.waitForPhone()
        if case .waiting = setup.phone { XCTFail("a second code") }
    }

    func testLeavingTheScreenTakesTheCodeAway() async throws {
        let setup = SetupModel()
        await setup.open(service: FixtureSetup(hasPhone: false))
        setup.waitForPhone()
        try await until("a code is shown") { if case .waiting = setup.phone { true } else { false } }
        setup.stopWaiting()
        XCTAssertEqual(setup.phone, .idle)
        // Back on the screen at once: a new code, not a dead one.
        setup.waitForPhone()
        try await until("a code again") { if case .waiting = setup.phone { true } else { false } }
        setup.stopWaiting()
    }

    func testAWrongPasswordKeepsTheFormAndARightOneScans() async throws {
        let setup = SetupModel()
        await setup.open(service: FixtureSetup(hasPhone: false))
        var form = NewSourceForm(kind: .smb, address: "nas.local/Movies", username: "viewer", password: "wrong")
        let refused = await setup.add(form)
        XCTAssertNotNil(refused)
        XCTAssertNil(setup.progress)
        form.password = "right"
        let added = await setup.add(form)
        XCTAssertNil(added)
        XCTAssertNotNil(setup.progress)
        setup.stopFilling()
        try await until("the scan stops") { setup.report != nil }
        XCTAssertEqual(setup.report?.cancelled, true)
    }

    // BUG-261: the source of another device is read once its password is
    // typed here, also after a wrong one was tried.
    func testARightPasswordStartsReadingTheSource() async throws {
        let setup = SetupModel()
        let service = FixtureSetup(hasPhone: false)
        await setup.open(service: service)
        let sources = SourcesModel(library: LockedSource())
        await sources.load()

        // The core names a source to read once it has any password.
        service.arrive(9)
        sources.passwordFor = .init(row: try XCTUnwrap(sources.rows.first))
        // BUG-734: the sheet stays and says so, each time.
        for _ in 0 ..< 2 {
            var checked = false
            let forms = sources.$passwordFor.sink { if $0?.checking == true { checked = true } }
            await sources.setPassword("wrong", for: 9, setup: setup)
            forms.cancel()
            XCTAssertTrue(checked)
            XCTAssertEqual(sources.passwordFor?.refused, true)
            XCTAssertEqual(sources.passwordFor?.checking, false)
        }
        XCTAssertNil(setup.progress)
        // A change of the family tries it with the wrong one.
        await setup.fillArrived()
        XCTAssertNotNil(setup.progress)
        setup.stopFilling()
        try await until("the scan stops") { setup.report != nil }

        await sources.setPassword("right", for: 9, setup: setup)
        XCTAssertEqual(sources.rows.first?.check, .ready)
        XCTAssertNil(sources.passwordFor)
        XCTAssertNotNil(setup.progress)
        setup.stopFilling()
        try await until("the scan stops again") { setup.report != nil }
    }

    /// BUG-734: Cancel works while the source is asked; its answer does not
    /// bring the sheet back.
    func testThePasswordSheetStaysClosedAfterCancel() async throws {
        let setup = SetupModel()
        await setup.open(service: FixtureSetup(hasPhone: false))
        let library = LockedSource()
        let sources = SourcesModel(library: library)
        await sources.load()
        sources.passwordFor = .init(row: try XCTUnwrap(sources.rows.first))
        // The check lasts until the sheet is closed.
        let closed = DispatchSemaphore(value: 0)
        library.duringCheck = { _ = closed.wait(timeout: .now() + 30) }
        let check = Task { await sources.setPassword("wrong", for: 9, setup: setup) }
        try await until("it is checked") { sources.passwordFor?.checking == true }
        sources.passwordFor = nil
        closed.signal()
        await check.value
        XCTAssertNil(sources.passwordFor)
    }

    /// BUG-734: English words of the core are not for the screen.
    func testTheStateOfASourceIsPlain() async throws {
        let sources = SourcesModel(library: LockedSource())
        await sources.load()
        var row = try XCTUnwrap(sources.rows.first)
        let states: [(PlayCheck, String)] = [
            (.unreachable(details: "raw words"), "Not answering"), (.notFound(details: "raw words"), "Not found"),
            (.failed(details: "raw words"), "Could not connect"),
        ]
        for (check, text) in states {
            row.check = check
            XCTAssertEqual(SourcesModel.status(of: row), text)
        }
        row.check = nil
        row.source.passwordMissing = false
        row.source.online = false
        row.source.lastError = "raw words"
        XCTAssertEqual(SourcesModel.status(of: row), "Not answering")
    }

    func testErrorsOfTheSetupArePlain() {
        let errors: [Error] = [
            FamilyError.Failed(details: "raw words"), LibraryBrowseError.Unavailable(details: "raw words"),
            LibraryBrowseError.Invalid(details: "raw words"), LibraryBrowseError.Failed(details: "raw words"),
        ]
        for error in errors {
            XCTAssertTrue(SetupModel.describe(error).hasPrefix("Could not connect"))
        }
        XCTAssertEqual(SetupModel.describe(PlayCheck.failed(details: "raw words")), "Could not connect")
    }

    // BUG-261: the server was off when the password was typed.
    func testASourceThatAnswersLaterIsRead() async throws {
        let setup = SetupModel()
        let service = FixtureSetup(hasPhone: false)
        await setup.open(service: service)
        let library = LockedSource()
        library.turn(on: false)
        let sources = SourcesModel(library: library)
        await sources.load()
        service.arrive(9)
        await sources.setPassword("right", for: 9, setup: setup)
        XCTAssertNil(setup.progress)
        library.turn(on: true)
        await sources.check(9, setup: setup)
        XCTAssertNotNil(setup.progress)
        setup.stopFilling()
        try await until("the scan stops") { setup.report != nil }
        // Stopped by hand: looking at the source does not start it again.
        await sources.check(9, setup: setup)
        XCTAssertNil(setup.progress)
    }

    func testASourceOfAnotherDeviceIsReadOnce() async throws {
        let setup = SetupModel()
        let service = FixtureSetup(hasPhone: false)
        await setup.open(service: service)
        XCTAssertNil(setup.progress)
        service.arrive(9)
        await setup.fillArrived()
        XCTAssertNotNil(setup.progress)
        setup.stopFilling()
        try await until("the scan stops") { setup.report != nil }
        // Still unread (its server may be off): the next change of the
        // family does not start it again.
        await setup.fillArrived()
        XCTAssertNil(setup.progress)
    }

    /// BUG-799: a film put on the server later comes without «Scan again».
    func testEverySourceIsLookedThroughFromTimeToTime() async throws {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let setup = SetupModel(now: { clock })
        let service = DirectedSetup()
        var reloads = 0
        setup.onLibraryChanged = { reloads += 1 }
        await setup.checkAll()
        await setup.open(service: service)
        XCTAssertEqual(service.fills, [])
        await setup.checkAll { false }
        XCTAssertNil(setup.progress)

        // The app says nothing about it, nor about a server that is off.
        service.failures = 1
        await setup.checkAll()
        XCTAssertNil(setup.progress)
        try await until("the lists are read again") { reloads == 1 }
        XCTAssertNil(setup.report)
        await setup.checkAll()
        clock += 14 * 60
        await setup.checkAll()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.fills, [nil])

        clock += 2 * 60
        await setup.checkAll()
        try await until("the lists are read again") { reloads == 2 }
        XCTAssertEqual(service.fills, [nil, nil])

        clock += 16 * 60
        setup.background()
        await setup.checkAll()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.fills.count, 2)
    }

    /// The core names a source that is being read: no second scan of it.
    func testAChangeDuringACheckStartsNoOtherScan() async throws {
        let setup = SetupModel()
        let service = DirectedSetup()
        var reloads = 0
        setup.onLibraryChanged = { reloads += 1 }
        await setup.open(service: service)
        service.hold = true
        await setup.checkAll()
        try await until("the check runs") { service.fills.count == 1 }
        service.unread = [9]
        await setup.fillArrived()
        XCTAssertNil(setup.progress)
        service.hold = false
        try await until("the check ends") { reloads == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.fills, [nil])
    }

    func testAVideoStopsTheCheckAndItGoesOnLater() async throws {
        let setup = SetupModel()
        let service = DirectedSetup()
        var reloads = 0
        setup.onLibraryChanged = { reloads += 1 }
        await setup.open(service: service)
        service.hold = true
        await setup.checkAll()
        try await until("the check runs") { service.fills.count == 1 }
        setup.stopChecking()
        try await until("it stops") { reloads == 1 }
        XCTAssertNil(setup.report)
        service.hold = false
        await setup.checkAll()
        try await until("it goes on") { reloads == 2 }
        XCTAssertEqual(service.fills, [nil, nil])
    }

    func testScanAgainShowsTheCheckThatRuns() async throws {
        let setup = SetupModel()
        let service = DirectedSetup()
        await setup.open(service: service)
        service.hold = true
        await setup.checkAll()
        try await until("the check runs") { service.fills.count == 1 }
        XCTAssertNil(setup.progress)
        setup.fill()
        XCTAssertNotNil(setup.progress)
        service.hold = false
        try await until("it ends") { setup.report != nil }
        XCTAssertEqual(service.fills, [nil])
    }

    /// EXT-005: who asked for a title sees its state before «playing».
    func testAnswersKeepTheirPlaceAmongTheStates() async throws {
        let setup = SetupModel()
        let service = FixtureSetup(hasPhone: false)
        await setup.open(service: service)
        let ask = FamilyAsk(device: "phone", id: "a")
        let answer = try XCTUnwrap(RemoteLink.shared.answer)
        let tell = try XCTUnwrap(RemoteLink.shared.tell)
        answer(ask, .opening)
        tell(nil)
        tell(FamilyPlaying(
            title: "Sample", subtitle: nil, posterUrl: nil, positionMs: 0, durationMs: 0,
            playing: true, rate: 1, volume: 100, next: false
        ))
        answer(ask, .playing)
        answer(ask, .no(why: "failed"))
        try await until("all frames left") { service.told.count >= 5 }
        XCTAssertEqual(service.told, ["a:opening", "ended", "state", "a:playing", "a:no/failed"])
    }

    func testAGenericDeviceNameIsShort() {
        XCTAssertEqual(SetupModel.shortName("Apple TV 4K (3rd generation) (at 1080p)"), "Apple TV 4K")
        XCTAssertEqual(SetupModel.shortName("Apple TV"), "Apple TV")
        XCTAssertEqual(SetupModel.shortName("Bedroom (upstairs)"), "Bedroom (upstairs)")
        XCTAssertEqual(SetupModel.shortName(" "), "Apple TV")
    }

    /// BUG-734: the core tells of every operation of the sync; the library is
    /// read a few times, not a hundred.
    func testAStormOfChangesIsReadInAFewRounds() async throws {
        let setup = SetupModel(reloadPause: .milliseconds(200))
        let service = FixtureSetup(hasPhone: false)
        var reloads = 0
        setup.onLibraryChanged = {
            reloads += 1
            try? await Task.sleep(for: .milliseconds(50))
        }
        await setup.open(service: service)
        XCTAssertEqual(reloads, 0)
        for _ in 0 ..< 100 { service.change(.library) }
        try await until("the first is read at once") { reloads >= 1 }
        try await until("the rest is read after it") { reloads >= 2 }
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThanOrEqual(reloads, 4)
        // A single change later is shown again.
        let before = reloads
        service.change(.library)
        try await until("one more") { reloads == before + 1 }
    }

    func testAChangeDuringAReloadIsNotLost() async throws {
        let setup = SetupModel(reloadPause: .milliseconds(10))
        let service = FixtureSetup(hasPhone: false)
        var reloads = 0
        var inside = false
        var hold = true
        setup.onLibraryChanged = {
            reloads += 1
            inside = true
            while hold { try? await Task.sleep(for: .milliseconds(10)) }
        }
        await setup.open(service: service)
        service.change(.library)
        try await until("the reload runs") { inside }
        service.change(.library)
        // The event gets to the model while the reload still runs.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reloads, 1)
        hold = false
        try await until("one more round") { reloads == 2 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reloads, 2)
    }

    /// BUG-902: posters known after a second were shown after the whole run.
    func testThePostersAppearWhileTheDetailsRun() async throws {
        let setup = SetupModel(detailsPause: .milliseconds(300))
        var during = 0
        setup.onLibraryChanged = { if setup.progress?.stage == .details, setup.report == nil { during += 1 } }
        await setup.open(service: FixtureSetup(hasPhone: false))
        setup.fill()
        try await until("the run ends") { setup.report != nil }
        XCTAssertGreaterThanOrEqual(during, 3)
        XCTAssertLessThanOrEqual(during, 7)
    }

    /// A library that is read slowly is not read all the time, and never
    /// twice at once.
    func testASlowReloadIsRepeatedRarely() async throws {
        let setup = SetupModel(detailsPause: .zero)
        var reloads = 0, inside = 0, most = 0
        setup.onLibraryChanged = {
            guard setup.report == nil else { return }
            reloads += 1
            inside += 1
            most = max(most, inside)
            try? await Task.sleep(for: .milliseconds(300))
            inside -= 1
        }
        await setup.open(service: FixtureSetup(hasPhone: false))
        setup.fill()
        try await until("the run ends") { setup.report != nil }
        XCTAssertLessThanOrEqual(reloads, 3)
        XCTAssertEqual(most, 1)
    }

    /// The posters do not wait until the files put off are read.
    func testTheScreensReloadBeforeTheRestIsRead() async throws {
        let setup = SetupModel(detailsPause: .seconds(60))
        let service = FixtureSetup(hasPhone: false)
        service.readsTheRest = true
        var stages: [FillStage] = []
        setup.onLibraryChanged = { if setup.report == nil, let s = setup.progress?.stage { stages.append(s) } }
        await setup.open(service: service)
        setup.fill()
        try await until("the run ends") { setup.report != nil }
        XCTAssertEqual(Array(stages.prefix(2)), [.details, .reading])
    }

    func testTheMetadataLanguageIsThatOfThePhone() {
        for (tag, language) in [
            ("ru-UA", "ru-RU"), ("ru", "ru-RU"), ("uk-UA", "uk-UA"), ("uk-PL", "uk-UA"), ("en-GB", "en-US"), ("de-DE", "en-US"),
        ] { XCTAssertEqual(CoreSetup.metadataLanguage(tag), language, tag) }
    }

    func testTheProgressSaysWhatHappens() {
        let reading = FillCard.title(FillProgress(stage: .reading, files: 9, done: 3, total: 9))
        XCTAssertTrue(reading.contains("3") && reading.contains("9"), reading)
        XCTAssertNotEqual(reading, FillCard.title(FillProgress(stage: .details, files: 9, done: 3, total: 9)))
    }
}
