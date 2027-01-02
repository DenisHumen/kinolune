// SPDX-License-Identifier: MPL-2.0
// TV-011 (ADR-0229, ADR-0059): who is watching, the PIN pads and the locks
// of the tvOS app.
//
// - Profile picker at launch when the library has two profiles or more
//   (turned off in Settings).
// - Entering a profile: a kid profile without its PIN (BUG-082); a profile
//   with a PIN asks it; leaving a supervised profile asks the parent PIN
//   first, while one exists. The core decides (`ProfileService`); this
//   model only asks the right PIN in the right order and never sends a
//   missing PIN, so asking is not a wrong try.
// - Settings of a supervised profile show a PIN pad until the parent PIN is
//   entered; the parent token ends when the user leaves Settings or the app.
// - App Lock: the PIN of the active profile or a parent PIN at launch and
//   when the app comes back; turning it on needs a parent PIN to exist,
//   turning it off asks it.
// - One wrong-PIN backoff for every pad (the core's), shown as a countdown.
import Foundation
import SwiftUI

@MainActor
final class ProfileModel: ObservableObject {
    /// A PIN pad and what a right PIN does.
    struct PinRequest: Equatable {
        enum Purpose: Equatable {
            /// App Lock at launch or on return.
            case appLock
            /// Leaving a supervised profile for `then`.
            case parent(then: TVProfile)
            /// The profile's own PIN.
            case profile(TVProfile, parentToken: String?)
            /// The active profile chosen again at launch: its own PIN.
            case confirm(TVProfile)
            /// Settings of a supervised profile.
            case settings
            /// Turning App Lock off.
            case disableAppLock
        }

        var purpose: Purpose
        var title: String
        var subtitle: String?
        /// Menu/Back cancels the pad.
        var cancellable: Bool
    }

    /// What covers the app.
    enum Gate: Equatable {
        case picker(cancellable: Bool)
        case pin(PinRequest)
    }

    /// Preference keys (per device, not synced, as ADR-0059).
    enum Key {
        static let appLock = "tv.profiles.appLock"
        static let pickerAtLaunch = "tv.profiles.pickerAtLaunch"
    }

    /// Launch argument for UI tests: App Lock on.
    static let appLockArgument = "-fixture-app-lock"

    @Published private(set) var profiles: [TVProfile] = []
    @Published private(set) var active: TVProfile?

    /// The active profile in a sentence.
    private var activeName: String { active?.displayName ?? String(localized: "this profile") }
    @Published private(set) var hasParentPin = false
    @Published private(set) var gate: Gate?
    /// The profiles are read and the launch gate, if any, is up (TV-010).
    @Published private(set) var started = false
    /// The pad shown in Settings (locked Settings, turning App Lock off).
    @Published private(set) var settingsRequest: PinRequest?
    @Published private(set) var settingsUnlocked = false
    @Published private(set) var pinError: String?
    @Published private(set) var lockedUntil: Date?
    @Published private(set) var busy = false

    @Published var pickerAtLaunch: Bool {
        didSet { defaults.set(pickerAtLaunch, forKey: Key.pickerAtLaunch) }
    }

    @Published private(set) var appLockEnabled: Bool {
        didSet { defaults.set(appLockEnabled, forKey: Key.appLock) }
    }

    /// Called after the active profile changed: reload what it sees.
    var onProfileChanged: (() async -> Void)?

    private(set) var service: ProfileService?
    private let defaults: UserDefaults
    private var settingsToken: String?
    private var launching = true
    /// BUG-795: at launch the library had no profiles to choose from, or no
    /// PIN for the App Lock that is on: both are asked when they arrive.
    private var pickerOwed = false
    private var lockOwed = false
    /// A video or another page is over the tabs: the gate would close it.
    var isCovered: @MainActor () -> Bool = { false }
    /// The start that ``follow(_:)`` began.
    private var starting: Task<Void, Never>?
    /// The picker App Lock covered when the app went to the background: it
    /// comes back once the App Lock PIN is right.
    private var resumeAfterAppLock: Gate?

    init(defaults: UserDefaults = ProfileModel.defaultStore()) {
        self.defaults = defaults
        pickerAtLaunch = defaults.object(forKey: Key.pickerAtLaunch) as? Bool ?? true
        appLockEnabled = defaults.bool(forKey: Key.appLock)
    }

    /// The app's preferences; UI tests on the fixture get a fresh store each
    /// launch (`-fixture-app-lock` turns App Lock on).
    nonisolated static func defaultStore() -> UserDefaults {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains(FixtureLibrary.launchArgument),
              let store = UserDefaults(suiteName: "app.kinolune.tv.fixture")
        else { return .standard }
        store.removePersistentDomain(forName: "app.kinolune.tv.fixture")
        if args.contains(appLockArgument) { store.set(true, forKey: Key.appLock) }
        return store
    }

    // MARK: - Derived state

    /// Settings show a PIN pad instead of their pages.
    var settingsLocked: Bool {
        (active?.supervised ?? false) && hasParentPin && !settingsUnlocked
    }

    /// App Lock asks a PIN only while a parent PIN exists (ADR-0059).
    var appLockActive: Bool { appLockEnabled && hasParentPin }

    private var wantsPicker: Bool { pickerAtLaunch && profiles.count >= 2 }

    // MARK: - Launch

    /// Reads the profiles of the open library and covers the app with App
    /// Lock or the picker if needed.
    func start(service: ProfileService?) async {
        self.service = service
        await refresh()
        gate = launchGate()
        pickerOwed = profiles.count < 2 && !hasParentPin
        lockOwed = appLockEnabled && !hasParentPin
        started = service != nil
        if gate == nil { launching = false }
    }

    /// Starts once the library is open, before its lists are read. A launch
    /// that could not open it asks who watches at the load that does
    /// (BUG-261).
    func follow(_ browse: BrowseModel) {
        browse.onOpened = { [weak self] service in
            guard let self, let service else { return }
            if self.started { return await self.askLate() }
            // Loads that overlap all wait: none shows its lists before the
            // gate is up.
            if self.starting == nil {
                self.starting = Task { await self.start(service: service) }
            }
            await self.starting?.value
        }
    }

    /// The profiles came after the launch, with the sign-in or after tvOS
    /// purged the library (BUG-795): asks what the launch could not.
    func askLate() async {
        guard started, pickerOwed || lockOwed, !isCovered() else { return }
        await refresh()
        guard !isCovered() else { return }
        if lockOwed, hasParentPin {
            lockOwed = false
            if appLockActive { coverWithAppLock() }
        }
        if pickerOwed, profiles.count >= 2 {
            pickerOwed = false
            guard wantsPicker else { return }
            // As at launch: the active profile asks its PIN, too. Under App
            // Lock the picker follows its PIN.
            launching = true
            if !appLockIsUp { gate = .picker(cancellable: false) }
        }
    }

    private func launchGate() -> Gate? {
        if appLockActive { return .pin(appLockRequest) }
        if wantsPicker { return .picker(cancellable: false) }
        return nil
    }

    private var appLockRequest: PinRequest {
        PinRequest(
            purpose: .appLock, title: String(localized: "Enter your PIN"),
            subtitle: String(localized: "The PIN of \(activeName) or a parent PIN unlocks Kinolune."),
            cancellable: false
        )
    }

    func refresh() async {
        guard let service else { return }
        let read = await Task.detached { () -> ([TVProfile], TVProfile?, Bool, PinOutcome?) in
            ((try? service.profiles()) ?? [], try? service.activeProfile(),
             (try? service.hasParentPin()) ?? false, try? service.pinState())
        }.value
        profiles = read.0
        active = read.1
        hasParentPin = read.2
        lockedUntil = read.3?.lockedUntil
    }

    // MARK: - Picker

    /// Settings → Switch Profile.
    func showPicker() {
        clearPad()
        gate = .picker(cancellable: true)
    }

    /// Menu/Back on a pad or the picker that allows it.
    func cancel() {
        guard !busy else { return }
        clearPad()
        switch gate {
        case let .pin(request) where request.cancellable:
            gate = .picker(cancellable: !launching)
        case .picker(cancellable: true):
            gate = nil
        default:
            break
        }
    }

    /// A profile picked: enter it, asking the PINs it needs.
    func choose(_ profile: TVProfile) async {
        guard !busy else { return }
        clearPad()
        guard let active else { return }
        if profile.id == active.id {
            // At launch a profile with a PIN is not entered without it.
            if launching, profile.asksOwnPin {
                gate = .pin(PinRequest(
                    purpose: .confirm(profile), title: String(localized: "Enter the PIN of \(profile.displayName)"),
                    subtitle: nil, cancellable: true
                ))
            } else {
                pickerOwed = false
                finishGate()
            }
            return
        }
        let leavesGuarded = !profile.parent && active.supervised && hasParentPin
        if leavesGuarded {
            gate = .pin(PinRequest(
                purpose: .parent(then: profile), title: String(localized: "Enter the parent PIN"),
                subtitle: String(localized: "\(active.displayName) is a supervised profile: a parent unlocks the switch."),
                cancellable: true
            ))
        } else if profile.asksOwnPin {
            gate = .pin(profilePinRequest(profile, token: nil))
        } else {
            await enter(profile, pin: nil, token: nil)
        }
    }

    private func profilePinRequest(_ profile: TVProfile, token: String?) -> PinRequest {
        PinRequest(
            purpose: .profile(profile, parentToken: token),
            title: String(localized: "Enter the PIN of \(profile.displayName)"), subtitle: nil, cancellable: true
        )
    }

    private func enter(_ profile: TVProfile, pin: String?, token: String?) async {
        guard let service else { return }
        busy = true
        defer { busy = false }
        let result = await Task.detached { () -> Result<TVProfile, ProfileSwitchError> in
            do {
                return try .success(service.switchProfile(id: profile.id, pin: pin, parentToken: token))
            } catch let error as ProfileSwitchError {
                return .failure(error)
            } catch {
                return .failure(.failed(String(describing: error)))
            }
        }.value
        switch result {
        case .success:
            lockSettings()
            await refresh()
            // Under the gate: the screens still hold the profile before.
            await onProfileChanged?()
            profileEntered()
        case .failure(.parentPinNeeded):
            guard !appLockIsUp else { return }
            // The parent token expired in between: ask it again.
            pinError = String(localized: "Enter the parent PIN again.")
            gate = .pin(PinRequest(
                purpose: .parent(then: profile), title: String(localized: "Enter the parent PIN"), subtitle: nil, cancellable: true
            ))
        case .failure(.wrongPin):
            pinError = String(localized: "Wrong PIN.")
            await refresh()
        case let .failure(.locked(until)):
            lockedUntil = until
            pinError = nil
        case .failure(.notFound):
            pinError = String(localized: "This profile is gone.")
            await refresh()
        case let .failure(.failed(details)):
            // The words of the core are English: for the log only.
            print("Profile not entered: \(details)")
            pinError = String(localized: "The profile could not be opened. Try again.")
        }
    }

    /// App Lock came up while the core worked: it stays over whatever that
    /// work ends in.
    private var appLockIsUp: Bool {
        if case let .pin(request) = gate { return request.purpose == .appLock }
        return false
    }

    private func profileEntered() {
        pickerOwed = false
        guard appLockIsUp else { return finishGate() }
        // Its PIN opens the app: the choice under it is made.
        resumeAfterAppLock = nil
        launching = false
    }

    private func finishGate() {
        clearPad()
        resumeAfterAppLock = nil
        gate = nil
        launching = false
    }

    private func clearPad() {
        pinError = nil
    }

    // MARK: - PIN pads

    /// A PIN entered on the pad of `request`.
    func submit(_ pin: String, for request: PinRequest) async {
        guard let service, !busy else { return }
        if let until = lockedUntil, until > Date() { return }
        pinError = nil
        switch request.purpose {
        case let .profile(profile, token):
            await enter(profile, pin: pin, token: token)
        case .parent, .settings, .disableAppLock:
            let outcome = await check { try service.verifyParentPin(pin) }
            guard let outcome, outcome.ok, let token = outcome.parentToken else { return }
            await parentPinAccepted(token, for: request)
        case .appLock:
            guard let id = active?.id else { return }
            let outcome = await check { try service.verifyProfilePin(id: id, pin: pin, orParent: true) }
            guard outcome?.ok == true else { return }
            // App Lock does not unlock Settings: drop a parent token.
            service.endParentSession()
            let resume = resumeAfterAppLock
            resumeAfterAppLock = nil
            if launching, wantsPicker {
                gate = .picker(cancellable: false)
            } else if let resume {
                clearPad()
                gate = resume
            } else {
                finishGate()
            }
        case let .confirm(profile):
            let outcome = await check { try service.verifyProfilePin(id: profile.id, pin: pin, orParent: false) }
            guard outcome?.ok == true else { return }
            service.endParentSession()
            profileEntered()
        }
    }

    private func parentPinAccepted(_ token: String, for request: PinRequest) async {
        switch request.purpose {
        case let .parent(profile):
            guard !appLockIsUp else { return }
            if profile.asksOwnPin {
                gate = .pin(profilePinRequest(profile, token: token))
            } else {
                await enter(profile, pin: nil, token: token)
            }
        case .settings:
            settingsToken = token
            settingsUnlocked = true
            settingsRequest = nil
        case .disableAppLock:
            appLockEnabled = false
            settingsRequest = nil
            if !(active?.supervised ?? false) { service?.endParentSession() }
        default:
            break
        }
    }

    /// Runs a PIN check off the main actor and shows its outcome.
    private func check(_ body: @escaping @Sendable () throws -> PinOutcome) async -> PinOutcome? {
        busy = true
        defer { busy = false }
        let outcome = await Task.detached { try? body() }.value
        guard let outcome else {
            pinError = String(localized: "The PIN could not be checked.")
            return nil
        }
        lockedUntil = outcome.lockedUntil
        if outcome.locked {
            pinError = nil
        } else if !outcome.ok {
            pinError = String(localized: "Wrong PIN.")
        }
        return outcome
    }

    /// The wait ended: PINs are checked again.
    func lockExpired() {
        if let until = lockedUntil, until <= Date() { lockedUntil = nil }
    }

    // MARK: - Settings

    /// The pad of Settings: the lock of a supervised profile, or the one
    /// turning App Lock off.
    var settingsPad: PinRequest? {
        if settingsLocked {
            return PinRequest(
                purpose: .settings, title: String(localized: "Settings are locked"),
                subtitle: String(localized: "Enter the parent PIN to change the settings of \(activeName)."),
                cancellable: false
            )
        }
        return settingsRequest
    }

    /// App Lock switch: on needs a parent PIN to exist, off asks it.
    func setAppLock(_ on: Bool) {
        clearPad()
        if on {
            guard hasParentPin else { return }
            appLockEnabled = true
        } else if hasParentPin, !(active?.supervised ?? false) || !settingsUnlocked {
            settingsRequest = PinRequest(
                purpose: .disableAppLock, title: String(localized: "Enter the parent PIN"),
                subtitle: String(localized: "A parent turns App Lock off."), cancellable: true
            )
        } else {
            appLockEnabled = false
        }
    }

    func cancelSettingsRequest() {
        clearPad()
        settingsRequest = nil
    }

    /// Settings left or the app left: the parent token ends.
    func lockSettings() {
        settingsUnlocked = false
        settingsRequest = nil
        if settingsToken != nil {
            settingsToken = nil
            service?.endParentSession()
        }
    }

    /// The app went to the background: Settings lock again, App Lock asks
    /// its PIN on return. App Lock covers whatever was open, the picker and
    /// any PIN pad included; once its PIN is right, a picker that was open
    /// comes back (a pad was mid-choice, so the picker comes back instead of
    /// it, PINs asked again).
    func enteredBackground() {
        lockSettings()
        clearPad()
        guard appLockActive else { return }
        coverWithAppLock()
    }

    private func coverWithAppLock() {
        lockOwed = false
        switch gate {
        case .none:
            resumeAfterAppLock = nil
        case let .picker(cancellable):
            resumeAfterAppLock = .picker(cancellable: cancellable)
        case let .pin(request) where request.purpose == .appLock:
            return
        case .pin:
            resumeAfterAppLock = .picker(cancellable: !launching)
        }
        gate = .pin(appLockRequest)
    }

    // MARK: - Status

    func status() async -> TVLibraryStatus? {
        guard let service else { return nil }
        return await Task.detached { try? service.status() }.value
    }
}
