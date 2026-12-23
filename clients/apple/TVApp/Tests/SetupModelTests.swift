// SPDX-License-Identifier: MPL-2.0
// TV-008: setting up the Apple TV without the network: the code a phone
// takes, a source typed by hand, one scan at a time.
import PACore
import XCTest
@testable import TVApp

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

    func testTheProgressSaysWhatHappens() {
        let reading = FillCard.title(FillProgress(stage: .reading, files: 9, done: 3, total: 9))
        XCTAssertTrue(reading.contains("3") && reading.contains("9"), reading)
        XCTAssertNotEqual(reading, FillCard.title(FillProgress(stage: .details, files: 9, done: 3, total: 9)))
    }
}
