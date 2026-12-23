// SPDX-License-Identifier: MPL-2.0
// BUG-266: a source whose server was off during the first scan is read when
// the server is back, without a restart of the app.
import Combine
import PACore
import XCTest
@testable import TVApp

/// One share of a NAS that is off until ``isOn``.
private final class SleepingNAS: PlaybackLibrary, @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isOn: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }

    func sources() throws -> [LibrarySource] {
        [LibrarySource(
            id: 9, kind: "smb", name: "Sample NAS", address: "smb://nas.invalid/media",
            username: nil, passwordMissing: false, enabled: true, online: nil, lastError: nil
        )]
    }

    func checkSource(id _: Int64) -> PlayCheck { isOn ? .ready : .unreachable(details: "off") }
    func checkPlay(_: PlayTarget) -> PlayCheck { .ready }
    func playTarget(itemID: String) throws -> PlayTarget {
        throw LibraryBrowseError.Invalid(details: "no item \(itemID)")
    }

    func saveProgress(itemID _: String, positionMs _: UInt64, durationMs _: UInt64, watched _: Bool) throws {}
    func setSourcePassword(sourceID _: Int64, password _: String) throws {}
    func previews(for _: PlayTarget) -> SeekPreviews? { nil }
}

@MainActor
final class SourceRetryTests: XCTestCase {
    private func until(_ what: String, _ ok: () -> Bool) async throws {
        for _ in 0 ..< 200 where !ok() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(ok(), what)
    }

    /// A scan of source 9 has ended, and the core still names it.
    private func afterAScan() async throws -> SetupModel {
        let setup = SetupModel()
        let service = FixtureSetup(hasPhone: false)
        await setup.open(service: service)
        service.arrive(9)
        await setup.fillArrived()
        XCTAssertNotNil(setup.progress)
        try await until("the scan ends") { setup.report != nil }
        XCTAssertEqual(setup.report?.cancelled, false)
        await setup.fillArrived()
        XCTAssertNil(setup.progress, "not again on its own")
        return setup
    }

    private func finish(_ setup: SetupModel) async throws {
        setup.stopFilling()
        try await until("the scan stops") { setup.progress == nil }
    }

    func testComingBackToTheAppReadsItAgain() async throws {
        let setup = try await afterAScan()
        await setup.foreground()
        XCTAssertNotNil(setup.progress)
        try await finish(setup)
    }

    func testTheSourceIsReadOnceItAnswers() async throws {
        let setup = try await afterAScan()
        let nas = SleepingNAS()
        let model = SourcesModel(library: nas)
        await model.load()
        await model.check(9, setup: setup)
        XCTAssertNil(setup.progress)

        nas.isOn = true
        await model.check(9, setup: setup)
        XCTAssertNotNil(setup.progress)
        try await until("the scan ends") { setup.report != nil }
        // It answered before: nothing new.
        await model.check(9, setup: setup)
        XCTAssertNil(setup.progress)
    }

    /// Stopped by hand: a look at a source that was never read (BUG-261)
    /// does not go on with the scan.
    func testACheckAfterStopStartsNothing() async throws {
        let setup = SetupModel()
        let service = FixtureSetup(hasPhone: false)
        await setup.open(service: service)
        service.arrive(9)
        setup.fill()
        try await finish(setup)
        let nas = SleepingNAS()
        nas.isOn = true
        let model = SourcesModel(library: nas)
        await model.load()
        await model.check(9, setup: setup)
        XCTAssertEqual(model.rows.first?.check, .ready)
        XCTAssertNil(setup.progress)
    }

    /// The scan of every source had tried it before it answered.
    func testASourceThatAnswersDuringAScanIsReadAfterIt() async throws {
        let setup = SetupModel()
        let service = FixtureSetup(hasPhone: false)
        await setup.open(service: service)
        var ended = 0
        let reports = setup.$report.sink { if $0 != nil { ended += 1 } }
        defer { reports.cancel() }
        setup.fill()
        service.arrive(9)
        await setup.answers(source: 9)
        try await until("the first scan ends") { ended == 1 }
        try await until("the source is read") { setup.progress != nil }
        try await finish(setup)
    }

    func testAScanStoppedByHandStaysStopped() async throws {
        let setup = SetupModel()
        let service = FixtureSetup(hasPhone: false)
        await setup.open(service: service)
        service.arrive(9)
        await setup.fillArrived()
        // Its scan goes on: no second one after it.
        await setup.answers(source: 9)
        try await finish(setup)
        await setup.answers(source: 9)
        XCTAssertNil(setup.progress)
    }
}
