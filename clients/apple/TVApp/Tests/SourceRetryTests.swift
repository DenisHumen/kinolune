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

/// A made-up setup whose scans the test directs (BUG-799).
final class DirectedSetup: LibrarySetup, @unchecked Sendable {
    private let lock = NSLock()
    private let base = FixtureSetup(hasPhone: false)
    private var asked: [Int64?] = []
    private var stopped = false
    private var waiting: [Int64] = []
    private var failing = 0
    private var held = false
    private var describes = 0
    /// What fails is the details: the network, not a folder.
    private var offlineNow = true

    /// A run that the core began by itself left posters out (BUG-909).
    private var owes = false
    var detailsOwed: Bool {
        get { lock.withLock { owes } }
        set { lock.withLock { owes = newValue } }
    }

    func tell(_ change: FamilyChange) { base.change(change) }

    /// How often only the titles and posters were asked for.
    var described: Int { lock.withLock { describes } }
    var offline: Bool {
        get { lock.withLock { offlineNow } }
        set { lock.withLock { offlineNow = newValue } }
    }

    /// What was read, in order; nil: every source.
    var fills: [Int64?] { lock.withLock { asked } }
    /// Sources the core says are to be read; a good scan takes them away.
    var unread: [Int64] {
        get { lock.withLock { waiting } }
        set { lock.withLock { waiting = newValue } }
    }

    /// How many of the next scans end with an error.
    var failures: Int {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    /// A scan goes on until this is false or it is stopped.
    var hold: Bool {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }

    func fill(source: Int64?, listener: FillListener) throws -> FillReport {
        lock.withLock {
            stopped = false
            asked.append(source)
        }
        while hold {
            listener.onProgress(progress: FillProgress(stage: .listing, files: 1, done: 0, total: 0))
            if lock.withLock({ stopped }) { return FillReport(files: 0, errors: [], detailsFailed: false, cancelled: true) }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return lock.withLock {
            guard failing == 0 else {
                failing -= 1
                return FillReport(files: 0, errors: ["off"], detailsFailed: offlineNow, cancelled: false)
            }
            if let source { waiting.removeAll { $0 == source } } else { waiting = [] }
            return FillReport(files: 1, errors: [], detailsFailed: false, cancelled: false)
        }
    }

    func describe(listener _: FillListener) throws -> FillReport {
        lock.withLock {
            describes += 1
            guard failing == 0 else {
                failing -= 1
                return FillReport(files: 0, errors: ["off"], detailsFailed: offlineNow, cancelled: false)
            }
            owes = false
            return FillReport(files: 0, errors: [], detailsFailed: false, cancelled: false)
        }
    }

    func stopFilling() { lock.withLock { stopped = true } }
    func listenToServers(_: ServerNewsListener) {}
    func leaveServers() {}
    func forgetGone(source _: Int64) throws -> Bool { false }
    func refresh(source _: Int64) throws -> SourceChange { SourceChange(found: false, gone: false) }
    func sourcesToFill() -> [Int64] { unread }

    var isPaired: Bool { base.isPaired }
    var devices: [FamilyDevice] { base.devices }
    func start() {}
    func stop() {}
    func listen(_ listener: FamilyListener) { base.listen(listener) }
    func tellPlaying(_: FamilyPlaying?) {}
    func answer(_: FamilyAsk, _: FamilyOpenAnswer) {}
    func beat(_: LivePlayback.Beat) {}
    func setForeground(_: Bool) {}
    func cloudSync() throws -> FamilyCloud { base.cloudSync() }
    func setCloudSync(_ on: Bool) throws -> FamilyCloud { base.setCloudSync(on) }
    func cloudSyncNow(base url: URL, account: String, token: String) throws -> FamilyCloud {
        base.cloudSyncNow(base: url, account: account, token: token)
    }

    func accountStep(
        base url: URL, account: String, token: String, agreed: Bool, moves: Bool
    ) throws -> FamilyAccount {
        base.accountStep(base: url, account: account, token: token, agreed: agreed, moves: moves)
    }

    func accountForgive() {}
    var deviceID: String { base.deviceID }
    func allowAway(_: Bool, until _: Date?) {}
    func awayHere(_: [String]) {}
    func awayFrame(_: String) {}
    func listenAway(_: @escaping @Sendable (String) -> Void) {}
    func allowRelay(_: Bool, until _: Date?) {}
    func relayGrant(base url: URL, account: String, token: String) throws -> RelayGrant {
        try base.relayGrant(base: url, account: account, token: token)
    }

    func relayServers() -> [String] { [] }
    func networkChanged() {}
    func offer() throws -> FamilySetupOffer { try base.offer() }
    func wait() throws -> FamilySetupReceived? { nil }
    func cancelOffer() {}
    func leave() throws {}
    func shares(host _: String, username _: String, password _: String) throws -> [String] { [] }
    func add(_ form: NewSourceForm) throws -> AddedSource { try base.add(form) }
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

    /// BUG-799: the app stays open and its server comes back.
    func testASourceThatFailedIsTriedAgainByItself() async throws {
        let setup = SetupModel(retryPauses: [.milliseconds(10)])
        let service = DirectedSetup()
        service.unread = [9]
        service.failures = 2
        await setup.open(service: service)
        try await until("the third try is good") { service.unread.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(service.fills, [9, 9, 9])
    }

    func testNothingIsTriedAgainInTheBackgroundOrAfterStop() async throws {
        let endings: [(SetupModel) -> Void] = [{ $0.background() }, { $0.stopFilling() }]
        for end in endings {
            let setup = SetupModel(retryPauses: [.milliseconds(600)])
            let service = DirectedSetup()
            service.unread = [9]
            service.failures = 9
            await setup.open(service: service)
            try await until("the scan ends") { setup.report != nil }
            end(setup)
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertEqual(service.fills, [9])
        }
    }

    /// Our relay or another network: no wait for the next try.
    func testAWayToTheServerIsTriedAtOnce() async throws {
        let setup = SetupModel()
        let service = DirectedSetup()
        service.unread = [9]
        service.failures = 1
        await setup.open(service: service)
        try await until("the scan ends") { setup.report != nil }
        await setup.tryAgain()
        try await until("it is read") { service.unread.isEmpty }
        try await until("the scan ends") { setup.report != nil }
        // Nothing waits any more, or it waits for a good while.
        XCTAssertEqual(service.fills, [9, 9])
    }

    /// BUG-806: the files were read, the network went away before the
    /// posters: the core names no source, yet they are asked for again.
    func testMissingPostersAreAskedForAgainByThemselves() async throws {
        let setup = SetupModel(retryPauses: [.milliseconds(10), .milliseconds(10), .milliseconds(10)])
        let service = DirectedSetup()
        await setup.open(service: service)
        service.failures = 3
        setup.fill()
        try await until("the hint goes") { setup.report?.errors.isEmpty == true }
        XCTAssertNil(setup.progress, "without a word")
        try await Task.sleep(for: .milliseconds(300))
        // The files are not read again.
        XCTAssertEqual(service.fills, [nil])
        XCTAssertEqual(service.described, 3)
    }

    /// BUG-909: films came from another device, the core asked for their
    /// posters itself, and AniList did not answer about one of them.
    func testPostersTheCoreMissedAreAskedForAgain() async throws {
        let setup = SetupModel(retryPauses: [.milliseconds(10)])
        let service = DirectedSetup()
        await setup.open(service: service)
        service.detailsOwed = true
        service.tell(.library)
        try await until("the posters came") { service.described == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.described, 1)
        XCTAssertEqual(service.fills, [])
    }

    /// A provider that is blocked here looks like a lost network.
    func testMissingPostersAreNotAskedForWithoutEnd() async throws {
        let setup = SetupModel(retryPauses: [.milliseconds(10), .milliseconds(10)])
        let service = DirectedSetup()
        await setup.open(service: service)
        service.failures = 99
        setup.fill()
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertEqual(service.fills, [nil])
        XCTAssertEqual(service.described, 2)
    }

    /// A folder that may not be read is no reason to ask for posters.
    func testAnErrorOfAFolderIsNotALostNetwork() async throws {
        let setup = SetupModel(retryPauses: [.milliseconds(10)])
        let service = DirectedSetup()
        await setup.open(service: service)
        service.offline = false
        service.failures = 1
        setup.fill()
        try await until("the scan ends") { setup.report != nil }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(service.fills, [nil])
        XCTAssertEqual(service.described, 0)
    }

    func testAnotherNetworkBringsTheMissingPosters() async throws {
        let setup = SetupModel()
        let service = DirectedSetup()
        await setup.open(service: service)
        service.failures = 1
        setup.fill()
        try await until("the scan ends") { setup.report != nil }
        var video = true
        setup.isCovered = { video }
        await setup.tryAgain()
        XCTAssertEqual(service.fills, [nil], "not during a video")
        video = false
        await setup.checkAll()
        try await until("the hint goes") { setup.report?.errors.isEmpty == true }
        // Nothing is missing any more.
        await setup.tryAgain()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.fills.count + service.described, 2)
    }

    /// BUG-806: the next try fell into a video, and a change of the family
    /// came right after it.
    func testATryDuringAVideoIsMadeAfterIt() async throws {
        let setup = SetupModel(retryPauses: [.milliseconds(10)])
        let service = DirectedSetup()
        await setup.open(service: service)
        var video = true
        setup.isCovered = { video }
        service.failures = 1
        setup.fill()
        try await until("the scan ends") { setup.report != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(service.fills, [nil], "not during a video")
        video = false
        await setup.fillArrived()
        try await until("the hint goes") { setup.report?.errors.isEmpty == true }
        XCTAssertEqual(service.fills, [nil])
        XCTAssertEqual(service.described, 1)
    }

    /// What arrives during a video is read after it.
    func testNothingIsReadByItselfDuringAVideo() async throws {
        let setup = SetupModel()
        let service = DirectedSetup()
        await setup.open(service: service)
        var video = true
        setup.isCovered = { video }
        service.unread = [9]
        await setup.fillArrived()
        await setup.checkAll()
        XCTAssertNil(setup.progress)
        XCTAssertEqual(service.fills, [])
        video = false
        await setup.checkAll()
        try await until("it is read") { service.unread.isEmpty }
        XCTAssertEqual(service.fills.first, 9)
    }

    /// The password sheet is still open when its source answers.
    func testAnAnswerUnderTheSheetIsReadAtOnce() async throws {
        let setup = SetupModel()
        let service = DirectedSetup()
        await setup.open(service: service)
        setup.isCovered = { true }
        service.unread = [9]
        await setup.answers(source: 9)
        XCTAssertNotNil(setup.progress)
        try await until("it is read") { setup.report != nil }
        XCTAssertEqual(service.fills, [9])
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
