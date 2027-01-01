// SPDX-License-Identifier: MPL-2.0
// TV-011: the profile picker, PIN pads, locked Settings and App Lock of
// ProfileModel over the made-up household (FixtureProfiles, the core's
// rules); the core's own ProfileService over PACore on a fresh database;
// the Kinolune+ rows through Entitlements.
import XCTest
@testable import TVApp

/// A library whose family comes after the launch (BUG-795).
private final class LateProfiles: ProfileService, @unchecked Sendable {
    private let lock = NSLock()
    private var inner = FixtureProfiles.single()
    private var now: FixtureProfiles { lock.withLock { inner } }

    func arrive(_ family: FixtureProfiles) { lock.withLock { inner = family } }

    func profiles() throws -> [TVProfile] { now.profiles() }
    func activeProfile() throws -> TVProfile { now.activeProfile() }
    func hasParentPin() throws -> Bool { now.hasParentPin() }
    func switchProfile(id: Int64, pin: String?, parentToken: String?) throws -> TVProfile {
        try now.switchProfile(id: id, pin: pin, parentToken: parentToken)
    }

    func verifyParentPin(_ pin: String) throws -> PinOutcome { now.verifyParentPin(pin) }
    func verifyProfilePin(id: Int64, pin: String, orParent: Bool) throws -> PinOutcome {
        now.verifyProfilePin(id: id, pin: pin, orParent: orParent)
    }

    func pinState() throws -> PinOutcome { now.pinState() }
    func parentAuthorized(token: String?) throws -> Bool { now.parentAuthorized(token: token) }
    func endParentSession() { now.endParentSession() }
    func status() throws -> TVLibraryStatus { now.status() }
}

@MainActor
final class ProfileModelTests: XCTestCase {
    private func defaults(appLock: Bool = false) -> UserDefaults {
        let name = "tv-profiles-test-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        addTeardownBlock { store.removePersistentDomain(forName: name) }
        if appLock { store.set(true, forKey: ProfileModel.Key.appLock) }
        return store
    }

    private func model(
        _ service: FixtureProfiles = .household(),
        appLock: Bool = false
    ) async -> ProfileModel {
        let model = ProfileModel(defaults: defaults(appLock: appLock))
        await model.start(service: service)
        return model
    }

    private func pinRequest(_ model: ProfileModel) -> ProfileModel.PinRequest? {
        if case let .pin(request) = model.gate { return request }
        return nil
    }

    private func profile(_ id: Int64, in model: ProfileModel) -> TVProfile {
        model.profiles.first { $0.id == id }!
    }

    func testThePickerCoversTheAppWhenThereAreTwoProfiles() async {
        let household = await model()
        XCTAssertEqual(household.gate, .picker(cancellable: false))
        XCTAssertEqual(household.profiles.count, 3)

        let single = await model(.single())
        XCTAssertNil(single.gate)
        XCTAssertFalse(single.settingsLocked)
    }

    func testThePickerAtLaunchCanBeTurnedOff() async {
        let store = defaults()
        store.set(false, forKey: ProfileModel.Key.pickerAtLaunch)
        let model = ProfileModel(defaults: store)
        await model.start(service: FixtureProfiles.household())
        XCTAssertNil(model.gate)
    }

    // BUG-795: signed in on an empty TV: who watches is asked when the
    // family comes, before its lists are read, and once.
    func testProfilesThatArriveLaterAskWhoIsWatching() async throws {
        let service = LateProfiles()
        let browse = BrowseModel { FixtureLibrary() }
        let model = ProfileModel(defaults: defaults())
        model.follow(browse)
        await browse.onOpened?(service)
        XCTAssertTrue(model.started)
        XCTAssertNil(model.gate)
        await browse.onOpened?(service)
        XCTAssertNil(model.gate)

        service.arrive(.household())
        var video = true
        model.isCovered = { video }
        await browse.onOpened?(service)
        XCTAssertNil(model.gate, "the video is not closed")
        video = false
        await browse.onOpened?(service)
        XCTAssertEqual(model.gate, .picker(cancellable: false))
        // The profile the TV is in asks its PIN, as at launch.
        await model.choose(profile(FixtureProfiles.parentID, in: model))
        let pad = try XCTUnwrap(pinRequest(model))
        XCTAssertEqual(pad.purpose, .confirm(profile(FixtureProfiles.parentID, in: model)))
        await model.submit(FixtureProfiles.parentPin, for: pad)
        XCTAssertNil(model.gate)
        await browse.onOpened?(service)
        XCTAssertNil(model.gate)
    }

    // BUG-795: tvOS purged the library of a TV with App Lock.
    func testAppLockAsksWhenTheFamilyIsBack() async throws {
        let service = LateProfiles()
        let model = ProfileModel(defaults: defaults(appLock: true))
        await model.start(service: service)
        XCTAssertNil(model.gate)
        service.arrive(.household())
        await model.askLate()
        let lock = try XCTUnwrap(pinRequest(model))
        XCTAssertEqual(lock.purpose, .appLock)
        await model.submit(FixtureProfiles.parentPin, for: lock)
        XCTAssertEqual(model.gate, .picker(cancellable: false))
        await model.choose(profile(FixtureProfiles.guestID, in: model))
        XCTAssertNil(model.gate)
        await model.askLate()
        XCTAssertNil(model.gate)
    }

    // The profiles come first, the parent PIN after the choice.
    func testAppLockAsksAlsoWhenThePinComesLast() async throws {
        let service = LateProfiles()
        let model = ProfileModel(defaults: defaults(appLock: true))
        await model.start(service: service)
        service.arrive(FixtureProfiles(
            profiles: [TVProfile(id: 1, name: "Parent"), TVProfile(id: 2, name: "Guest")], pins: [:], active: 1
        ))
        await model.askLate()
        XCTAssertEqual(model.gate, .picker(cancellable: false))
        await model.choose(profile(1, in: model))
        XCTAssertNil(model.gate)

        service.arrive(.household())
        await model.askLate()
        let lock = try XCTUnwrap(pinRequest(model))
        XCTAssertEqual(lock.purpose, .appLock)
        await model.submit(FixtureProfiles.parentPin, for: lock)
        XCTAssertNil(model.gate)
    }

    func testAKidProfileIsEnteredWithoutItsPin() async {
        let model = await model()
        var changed = 0
        model.onProfileChanged = { changed += 1 }
        await model.choose(profile(FixtureProfiles.kidID, in: model))
        XCTAssertNil(model.gate)
        XCTAssertEqual(model.active?.id, FixtureProfiles.kidID)
        XCTAssertEqual(changed, 1)
        XCTAssertTrue(model.settingsLocked)
    }

    // BUG-261: the lists of the profile before are on the screens until the
    // library is read again: the gate stays that long, and nothing pressed
    // meanwhile takes it away.
    func testTheGateStaysUntilTheNewProfileIsRead() async {
        let model = await model()
        await model.choose(profile(FixtureProfiles.guestID, in: model))
        model.showPicker()
        var during: ProfileModel.Gate?
        model.onProfileChanged = {
            model.cancel()
            await model.choose(model.profiles.first { $0.id == FixtureProfiles.guestID }!)
            during = model.gate
        }
        await model.choose(profile(FixtureProfiles.kidID, in: model))
        XCTAssertEqual(during, .picker(cancellable: true))
        XCTAssertNil(model.gate)
        XCTAssertEqual(model.active?.id, FixtureProfiles.kidID)
    }

    // BUG-261: the app left while the new profile is read: App Lock stays.
    func testAppLockThatComesUpDuringASwitchStays() async throws {
        let model = await model(appLock: true)
        await model.submit(FixtureProfiles.parentPin, for: try XCTUnwrap(pinRequest(model)))
        model.onProfileChanged = { model.enteredBackground() }
        await model.choose(profile(FixtureProfiles.guestID, in: model))
        let lock = try XCTUnwrap(pinRequest(model))
        XCTAssertEqual(lock.purpose, .appLock)
        XCTAssertEqual(model.active?.id, FixtureProfiles.guestID)
        // The choice is made: the PIN opens the app, not the picker.
        await model.submit(FixtureProfiles.parentPin, for: lock)
        XCTAssertNil(model.gate)
    }

    // BUG-261: the library did not open at launch: the load that opens it
    // asks App Lock, before any list is on the screens.
    func testALibraryThatOpensLaterIsLockedToo() async {
        final class Tries: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            var isFirst: Bool {
                lock.withLock {
                    count += 1
                    return count == 1
                }
            }
        }
        struct Broken: Error {}
        let tries = Tries()
        let browse = BrowseModel {
            if tries.isFirst { throw Broken() }
            return FixtureLibrary(profiles: .household(kidActive: true))
        }
        let model = ProfileModel(defaults: defaults(appLock: true))
        model.follow(browse)
        await browse.load()
        guard case .failed = browse.phase else { return XCTFail("\(browse.phase)") }
        XCTAssertFalse(model.started)

        let start = browse.onOpened
        var phase: BrowseModel.Phase?
        browse.onOpened = { service in
            await start?(service)
            phase = browse.phase
        }
        await browse.load()
        XCTAssertNotEqual(phase, .ready)
        XCTAssertEqual(browse.phase, .ready)
        XCTAssertTrue(model.started)
        XCTAssertEqual(pinRequest(model)?.purpose, .appLock)
        XCTAssertTrue(model.settingsLocked)

        // Later loads ask nothing again.
        await model.submit(FixtureProfiles.kidPin, for: pinRequest(model)!)
        let gate = model.gate
        await browse.load()
        XCTAssertEqual(model.gate, gate)
    }

    // BUG-261: two loads at once (the launch and the return to the app):
    // neither goes on to the lists before App Lock is up.
    func testOverlappingLoadsBothWaitForTheLock() async {
        let browse = BrowseModel { FixtureLibrary() }
        let model = ProfileModel(defaults: defaults(appLock: true))
        model.follow(browse)
        let service = FixtureProfiles.household()
        let loads = (0 ..< 2).map { _ in
            Task { () -> Bool in
                await browse.onOpened?(service)
                return model.gate != nil
            }
        }
        for load in loads {
            let locked = await load.value
            XCTAssertTrue(locked)
        }
        XCTAssertEqual(pinRequest(model)?.purpose, .appLock)
    }

    func testLeavingAKidProfileAsksTheParentPinFirst() async {
        let model = await model(.household(kidActive: true))
        await model.choose(profile(FixtureProfiles.guestID, in: model))
        let request = try! XCTUnwrap(pinRequest(model))
        XCTAssertEqual(request.purpose, .parent(then: profile(FixtureProfiles.guestID, in: model)))

        // The kid's own PIN is not a parent PIN.
        await model.submit(FixtureProfiles.kidPin, for: request)
        XCTAssertEqual(model.pinError, "Wrong PIN.")
        XCTAssertEqual(model.active?.id, FixtureProfiles.kidID)

        await model.submit(FixtureProfiles.parentPin, for: request)
        XCTAssertNil(model.gate)
        XCTAssertEqual(model.active?.id, FixtureProfiles.guestID)
        XCTAssertFalse(model.settingsLocked)
    }

    func testTheParentProfileAsksOnlyItsOwnPin() async {
        let service = FixtureProfiles.household(kidActive: true)
        let model = await model(service)
        await model.choose(profile(FixtureProfiles.parentID, in: model))
        let request = try! XCTUnwrap(pinRequest(model))
        guard case .profile = request.purpose else { return XCTFail("\(request.purpose)") }
        // Asking was not a wrong try.
        XCTAssertEqual(service.pinState().failures, 0)
        await model.submit(FixtureProfiles.parentPin, for: request)
        XCTAssertEqual(model.active?.id, FixtureProfiles.parentID)
        XCTAssertNil(model.gate)
    }

    func testCancellingAPadGoesBackToThePicker() async {
        let model = await model(.household(kidActive: true))
        await model.choose(profile(FixtureProfiles.guestID, in: model))
        XCTAssertNotNil(pinRequest(model))
        model.cancel()
        XCTAssertEqual(model.gate, .picker(cancellable: false))
    }

    func testFiveWrongPinsLockEveryPad() async {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let service = FixtureProfiles.household(kidActive: true, now: { now })
        let model = await model(service)
        await model.choose(profile(FixtureProfiles.guestID, in: model))
        let request = try! XCTUnwrap(pinRequest(model))
        for _ in 0 ..< 4 {
            await model.submit("9999", for: request)
            XCTAssertNil(model.lockedUntil)
        }
        await model.submit("9999", for: request)
        XCTAssertEqual(model.lockedUntil, now.addingTimeInterval(30))
        // The right PIN is not even checked while the wait runs.
        XCTAssertTrue(service.verifyParentPin(FixtureProfiles.parentPin).locked)
        now = now.addingTimeInterval(31)
        XCTAssertTrue(service.verifyParentPin(FixtureProfiles.parentPin).ok)
    }

    func testSettingsOfAKidProfileNeedTheParentPinUntilLeft() async {
        let model = await model(.household(kidActive: true))
        await model.choose(profile(FixtureProfiles.kidID, in: model))
        XCTAssertTrue(model.settingsLocked)
        let pad = try! XCTUnwrap(model.settingsPad)
        XCTAssertEqual(pad.purpose, .settings)
        await model.submit("9999", for: pad)
        XCTAssertTrue(model.settingsLocked)
        await model.submit(FixtureProfiles.parentPin, for: pad)
        XCTAssertFalse(model.settingsLocked)
        XCTAssertNil(model.settingsPad)
        XCTAssertTrue(try model.service!.parentAuthorized(token: nil) == false)

        model.lockSettings()
        XCTAssertTrue(model.settingsLocked)
    }

    func testAppLockAsksAPinAtLaunchAndOnReturn() async {
        let model = await model(appLock: true)
        let request = try! XCTUnwrap(pinRequest(model))
        XCTAssertEqual(request.purpose, .appLock)
        XCTAssertFalse(request.cancellable)
        await model.submit("9999", for: request)
        XCTAssertEqual(model.pinError, "Wrong PIN.")
        await model.submit(FixtureProfiles.parentPin, for: request)
        // Then the picker, as at every launch with several profiles.
        XCTAssertEqual(model.gate, .picker(cancellable: false))
        await model.choose(profile(FixtureProfiles.parentID, in: model))
        let confirm = try! XCTUnwrap(pinRequest(model))
        await model.submit(FixtureProfiles.parentPin, for: confirm)
        XCTAssertNil(model.gate)

        model.enteredBackground()
        XCTAssertEqual(pinRequest(model)?.purpose, .appLock)
    }

    func testAppLockCoversAnOpenPickerOrPadOnReturn() async {
        let model = await model(appLock: true)
        let lock = try! XCTUnwrap(pinRequest(model))
        await model.submit(FixtureProfiles.parentPin, for: lock)
        await model.choose(profile(FixtureProfiles.parentID, in: model))
        await model.submit(FixtureProfiles.parentPin, for: try! XCTUnwrap(pinRequest(model)))
        XCTAssertNil(model.gate)

        // Settings → Switch Profile, then the app is left.
        model.showPicker()
        model.enteredBackground()
        let again = try! XCTUnwrap(pinRequest(model))
        XCTAssertEqual(again.purpose, .appLock)
        XCTAssertFalse(again.cancellable)
        // Choosing the current profile is not a way past App Lock.
        model.cancel()
        XCTAssertEqual(pinRequest(model)?.purpose, .appLock)
        await model.submit(FixtureProfiles.parentPin, for: again)
        XCTAssertEqual(model.gate, .picker(cancellable: true))

        model.cancel()
        XCTAssertNil(model.gate)
    }

    func testAppLockCoversAnOpenPadOnReturn() async {
        let model = await model(.household(kidActive: true), appLock: true)
        await model.submit(FixtureProfiles.kidPin, for: try! XCTUnwrap(pinRequest(model)))
        await model.choose(profile(FixtureProfiles.kidID, in: model))
        XCTAssertNil(model.gate)

        // Settings → Switch Profile → Guest: the parent-PIN pad, then the app is left.
        model.showPicker()
        await model.choose(profile(FixtureProfiles.guestID, in: model))
        let parent = try! XCTUnwrap(pinRequest(model))
        XCTAssertEqual(parent.purpose, .parent(then: profile(FixtureProfiles.guestID, in: model)))
        model.enteredBackground()
        let lock = try! XCTUnwrap(pinRequest(model))
        XCTAssertEqual(lock.purpose, .appLock)
        XCTAssertFalse(lock.cancellable)
        await model.submit(FixtureProfiles.kidPin, for: lock)
        // Back to the picker: the switch asks the parent PIN again.
        XCTAssertEqual(model.gate, .picker(cancellable: true))
        XCTAssertEqual(model.active?.id, FixtureProfiles.kidID)
    }

    func testAppLockNeedsAParentPinAndOnlyAParentTurnsItOff() async {
        let single = await model(.single())
        single.setAppLock(true)
        XCTAssertFalse(single.appLockEnabled)

        let model = await model()
        await model.choose(profile(FixtureProfiles.guestID, in: model))
        model.setAppLock(true)
        XCTAssertTrue(model.appLockEnabled)
        model.setAppLock(false)
        XCTAssertTrue(model.appLockEnabled)
        let pad = try! XCTUnwrap(model.settingsPad)
        XCTAssertEqual(pad.purpose, .disableAppLock)
        await model.submit(FixtureProfiles.parentPin, for: pad)
        XCTAssertFalse(model.appLockEnabled)
        XCTAssertNil(model.settingsPad)
    }

    func testTheFixtureLibraryFollowsTheKidProfile() throws {
        let profiles = FixtureProfiles.household()
        let library = FixtureLibrary(profiles: profiles)
        XCTAssertEqual(try library.movies(watchedLast: false).count, FixtureLibrary.movieList.count)
        _ = try profiles.switchProfile(id: FixtureProfiles.kidID, pin: nil, parentToken: nil)
        XCTAssertEqual(try library.movies(watchedLast: false).count, FixtureLibrary.kidMovieCount)
        XCTAssertEqual(try library.shows(watchedLast: false).count, FixtureLibrary.kidShowCount)
        XCTAssertNil(try library.item(id: "m14"))
        XCTAssertNotNil(try library.item(id: "m1"))
        XCTAssertEqual(profiles.status().sources, [])
    }

    func testSourceStatusTellsAnOldErrorFromACurrentOne() {
        let scanned = Date(timeIntervalSince1970: 2_000)
        var source = TVSourceStatus(id: 1, name: "S", kind: "smb", uri: "smb://h/s", lastScanFinished: scanned)
        XCTAssertEqual(StatusView.state(of: source), "Scanned " + StatusView.format(scanned))
        source.lastError = "timed out"
        source.lastErrorAt = scanned.addingTimeInterval(-60)
        XCTAssertFalse(source.unreachable)
        source.lastErrorAt = scanned.addingTimeInterval(60)
        XCTAssertTrue(source.unreachable)
        XCTAssertEqual(StatusView.state(of: source), "Not answering")
        XCTAssertEqual(StatusView.state(of: TVSourceStatus(id: 2, name: "N", kind: "local", uri: "file:///")),
                       "Not scanned")
    }

    // The core's profiles over PACore: a fresh library has one profile
    // without a PIN, no parent PIN, nothing locked.
    func testCoreProfilesOfAFreshLibrary() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tv-profiles-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent(CoreLibrary.databaseFileName).path
        let library = try CoreLibrary(path: path)
        let service = try XCTUnwrap(library.profileService)
        let profiles = try service.profiles()
        XCTAssertEqual(profiles.count, 1)
        XCTAssertFalse(profiles[0].hasPin)
        XCTAssertFalse(try service.hasParentPin())
        XCTAssertTrue(try service.parentAuthorized(token: nil))
        XCTAssertEqual(try service.switchProfile(id: profiles[0].id, pin: nil, parentToken: nil).id, profiles[0].id)
        XCTAssertThrowsError(try service.switchProfile(id: 999, pin: nil, parentToken: nil)) { error in
            XCTAssertEqual(error as? ProfileSwitchError, .notFound)
        }
        let status = try service.status()
        XCTAssertEqual(status.databasePath, path)
        XCTAssertEqual(status.movies, 0)
        XCTAssertEqual(status.sources, [])
        XCTAssertFalse(try service.pinState().locked)
    }
}

final class EntitlementsTests: XCTestCase {
    func testLocalFreeAllowsNothing() {
        for feature in PlusFeature.allCases {
            XCTAssertFalse(LocalFree().allows(feature), feature.rawValue)
        }
        // BUG-727: nothing is promised that this app cannot do (the own
        // server away from home: SUB-053).
        XCTAssertEqual(PlusSettings.rows.map(\.feature), [.remoteRelay, .cloudSync])
        XCTAssertEqual(PlusSettings.state(of: .remoteRelay, in: LocalFree()), "Needs Kinolune+")
        XCTAssertEqual(PlusSettings.state(of: .cloudSync, in: GrantedEntitlements(features: [.cloudSync])), "Included")
    }

    /// BUG-734: no row that only says what the account lacks.
    func testSettingsShowOnlyWhatTheAccountHas() {
        XCTAssertTrue(PlusSettings.shown(in: LocalFree()).isEmpty)
        XCTAssertEqual(
            PlusSettings.shown(in: GrantedEntitlements(features: [.cloudSync, .push])).map(\.feature), [.cloudSync]
        )
        XCTAssertEqual(PlusSettings.shown(in: GrantedEntitlements(features: Set(PlusFeature.allCases))), PlusSettings.rows)
    }

    /// SUB-053: the row says why our relay does not work, to a subscriber only.
    func testTheRowSaysWhyOurRelayDoesNotWork() {
        let plus = GrantedEntitlements(features: [.remoteRelay, .cloudSync])
        func text(_ blocked: String?) -> String { PlusSettings.state(of: .remoteRelay, in: plus, blocked: blocked) }
        XCTAssertEqual(text(nil), "Included")
        XCTAssertEqual(text("unreachable"), "Included")
        XCTAssertEqual(text("relay_not_ready"), "Coming soon")
        XCTAssertEqual(text("relay_limit_reached"), "Limit reached")
        XCTAssertEqual(text("relay_full"), "Limit reached")
        XCTAssertEqual(PlusSettings.state(of: .cloudSync, in: plus, blocked: "relay_not_ready"), "Included")
        XCTAssertEqual(
            PlusSettings.state(of: .remoteRelay, in: LocalFree(), blocked: "relay_not_ready"), "Needs Kinolune+"
        )
    }

    /// The stable names of pa-runtime `Feature::ALL` (ADR-0136 §2).
    func testFeatureNamesMatchTheCore() {
        XCTAssertEqual(
            PlusFeature.allCases.map(\.rawValue),
            ["remote_relay", "cloud_sync", "push", "provider_quota", "ai", "beta_channel", "cosmetics", "remote_control"]
        )
    }
}
