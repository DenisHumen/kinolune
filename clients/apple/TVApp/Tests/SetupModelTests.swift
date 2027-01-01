// SPDX-License-Identifier: MPL-2.0
// TV-008: setting up the Apple TV without the network: the code a phone
// takes, a source typed by hand, one scan at a time.
import PACore
import XCTest
@testable import TVApp

/// One source that came without its password; only «right» opens it.
private final class LockedSource: PlaybackLibrary, @unchecked Sendable {
    private let lock = NSLock()
    private var password: String?
    private var isOn = true

    func turn(on: Bool) { lock.withLock { isOn = on } }

    func sources() throws -> [LibrarySource] {
        [LibrarySource(
            id: 9, kind: "smb", name: "Sample NAS", address: "smb://nas.invalid/media", username: "viewer",
            passwordMissing: lock.withLock { password == nil }, enabled: true, online: nil, lastError: nil
        )]
    }

    func setSourcePassword(sourceID _: Int64, password: String) throws { lock.withLock { self.password = password } }

    func checkSource(id: Int64) -> PlayCheck {
        lock.withLock {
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

    func testAPhoneTakesTheCodeAndItsFilesAreRead() async throws {
        let setup = SetupModel()
        var reloads = 0
        setup.onLibraryChanged = { reloads += 1 }
        await setup.open(service: FixtureSetup(hasPhone: true))
        XCTAssertFalse(setup.isPaired)
        setup.waitForPhone()
        try await until("a code is shown") { if case .waiting = setup.phone { true } else { false } }
        try await until("the phone answers") { if case .received = setup.phone { true } else { false } }
        XCTAssertTrue(setup.isPaired)
        XCTAssertNotNil(setup.progress)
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
        await sources.setPassword("wrong", for: 9, setup: setup)
        XCTAssertNil(setup.progress)
        XCTAssertNil(sources.passwordFor)
        // A change of the family tries it with the wrong one.
        await setup.fillArrived()
        XCTAssertNotNil(setup.progress)
        setup.stopFilling()
        try await until("the scan stops") { setup.report != nil }

        await sources.setPassword("right", for: 9, setup: setup)
        XCTAssertEqual(sources.rows.first?.check, .ready)
        XCTAssertNotNil(setup.progress)
        setup.stopFilling()
        try await until("the scan stops again") { setup.report != nil }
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

    func testTheProgressSaysWhatHappens() {
        let reading = FillCard.title(FillProgress(stage: .reading, files: 9, done: 3, total: 9))
        XCTAssertTrue(reading.contains("3") && reading.contains("9"), reading)
        XCTAssertNotEqual(reading, FillCard.title(FillProgress(stage: .details, files: 9, done: 3, total: 9)))
    }
}
