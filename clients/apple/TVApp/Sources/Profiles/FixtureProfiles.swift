// SPDX-License-Identifier: MPL-2.0
// TV-011: made-up profiles for UI tests and previews (launch argument
// `-fixture-profiles`, with `-fixture-library`). The rules copy the core's
// (pa-catalog `switch_profile`, `verify_*_pin`, the shared wrong-PIN
// backoff), which pa-ffi tests check on the real database: a kid profile is
// entered without its PIN, leaving a supervised profile needs the parent
// PIN, 5 free tries then 30 s doubling. Neutral names, made-up PINs.
import Foundation

final class FixtureProfiles: ProfileService, @unchecked Sendable {
    /// Launch argument that gives the fixture library these profiles.
    static let launchArgument = "-fixture-profiles"
    /// Launch argument: the kid profile is active at launch.
    static let kidActiveArgument = "-fixture-kid-active"

    /// PIN of the parent profile (made up, for the tests).
    static let parentPin = "1234"
    /// PIN of the kid profile: never asked to enter it.
    static let kidPin = "0000"

    static let parentID: Int64 = 1
    static let guestID: Int64 = 2
    static let kidID: Int64 = 3

    private let lock = NSLock()
    private var all: [TVProfile]
    private var pins: [Int64: String]
    private var activeID: Int64
    private var token: (value: String, expires: Date)?
    private var failures = 0
    private var lockedUntil: Date?
    private let now: () -> Date
    private let tokenLifetime: TimeInterval = 300

    /// One profile without a PIN: what a fresh library has.
    static func single() -> FixtureProfiles {
        FixtureProfiles(profiles: [TVProfile(id: 1, name: "", avatar: "0")], pins: [:], active: 1)
    }

    /// A parent with a PIN, a guest without one and a kid with a PIN and a
    /// rating limit.
    static func household(kidActive: Bool = false, now: @escaping () -> Date = Date.init) -> FixtureProfiles {
        FixtureProfiles(
            profiles: [
                TVProfile(id: parentID, name: "Parent", avatar: "0", hasPin: true, parent: true),
                TVProfile(id: guestID, name: "Guest", avatar: "3"),
                TVProfile(id: kidID, name: "Kid", avatar: "5", isKid: true, hasPin: true, supervised: true, maxAge: 12),
            ],
            pins: [parentID: parentPin, kidID: kidPin],
            active: kidActive ? kidID : parentID,
            now: now
        )
    }

    init(profiles: [TVProfile], pins: [Int64: String], active: Int64, now: @escaping () -> Date = Date.init) {
        all = profiles
        self.pins = pins
        activeID = active
        self.now = now
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private var active: TVProfile { all.first { $0.id == activeID } ?? all[0] }
    private var anyParentPin: Bool { all.contains(where: \.parent) }

    func profiles() -> [TVProfile] { locked { all } }
    func activeProfile() -> TVProfile { locked { active } }
    func hasParentPin() -> Bool { locked { anyParentPin } }

    /// The kid profile is active (filters the fixture library).
    var kidIsActive: Bool { locked { active.isKid } }

    private func accept(_ candidate: String?) -> Bool {
        guard let current = token else { return false }
        if now() >= current.expires {
            token = nil
            return false
        }
        guard candidate == current.value else { return false }
        token = (current.value, now().addingTimeInterval(tokenLifetime))
        return true
    }

    private var attempts: PinOutcome {
        if let until = lockedUntil, now() < until {
            return PinOutcome(ok: false, locked: true, failures: failures, lockedUntil: until)
        }
        return PinOutcome(ok: false, failures: failures)
    }

    /// One rate-limited check, as the core's `check_pin`.
    private func check(_ right: Bool, parent: Bool) -> PinOutcome {
        if attempts.locked { return attempts }
        guard right else {
            failures += 1
            // 5 free tries, then 30 s doubling up to 1 h.
            if failures >= 5 {
                let wait = min(30 * pow(2, Double(failures - 5)), 3600)
                lockedUntil = now().addingTimeInterval(wait)
            }
            return attempts
        }
        failures = 0
        lockedUntil = nil
        var out = PinOutcome(ok: true)
        if parent {
            let value = UUID().uuidString
            token = (value, now().addingTimeInterval(tokenLifetime))
            out.parentToken = value
        }
        return out
    }

    private func parentPinMatches(_ pin: String) -> Bool {
        all.contains { $0.parent && pins[$0.id] == pin }
    }

    func switchProfile(id: Int64, pin: String?, parentToken: String?) throws -> TVProfile {
        try locked {
            guard let target = all.first(where: { $0.id == id }) else { throw ProfileSwitchError.notFound }
            let current = active
            if target.id != current.id, !target.parent, current.supervised, anyParentPin, !accept(parentToken) {
                throw ProfileSwitchError.parentPinNeeded
            }
            if target.asksOwnPin {
                guard let pin else { throw ProfileSwitchError.wrongPin }
                let v = check(pins[id] == pin, parent: false)
                if v.locked, let until = v.lockedUntil { throw ProfileSwitchError.locked(until: until) }
                if !v.ok { throw ProfileSwitchError.wrongPin }
            }
            activeID = id
            token = nil
            return target
        }
    }

    func verifyParentPin(_ pin: String) -> PinOutcome {
        locked { check(parentPinMatches(pin), parent: true) }
    }

    func verifyProfilePin(id: Int64, pin: String, orParent: Bool) -> PinOutcome {
        locked {
            guard let profile = all.first(where: { $0.id == id }) else { return PinOutcome(ok: false) }
            if !profile.hasPin, !orParent { return PinOutcome(ok: true) }
            if profile.hasPin, pins[id] == pin { return check(true, parent: profile.parent) }
            if orParent, parentPinMatches(pin) { return check(true, parent: true) }
            return check(false, parent: false)
        }
    }

    func pinState() -> PinOutcome { locked { attempts } }

    func parentAuthorized(token candidate: String?) -> Bool {
        locked { !(active.supervised && anyParentPin) || accept(candidate) }
    }

    func endParentSession() { locked { token = nil } }

    func status() -> TVLibraryStatus {
        let kid = kidIsActive
        let finished = Date(timeIntervalSince1970: 1_780_000_000)
        return TVLibraryStatus(
            databasePath: "/fixture/kinolune-core.db",
            movies: kid ? FixtureLibrary.kidMovieCount : FixtureLibrary.movieList.count,
            shows: kid ? FixtureLibrary.kidShowCount : FixtureLibrary.showList.count,
            sources: kid ? [] : [
                TVSourceStatus(
                    id: 1, name: "Sample Share", kind: "smb", uri: "smb://nas.local/media",
                    lastScanStarted: finished.addingTimeInterval(-90), lastScanFinished: finished
                ),
                TVSourceStatus(
                    id: 2, name: "Offline Disk", kind: "smb", uri: "smb://disk.local/media",
                    lastScanStarted: finished, lastError: "host unreachable", lastErrorAt: finished
                ),
            ]
        )
    }
}
