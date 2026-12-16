// SPDX-License-Identifier: MPL-2.0
// TV-011: profiles and the parent PIN as the TV screens use them. The rules
// are the core's (LIB-012, ADR-0055 amendment, ADR-0059, BUG-082), read
// through `CoreLibraryBrowser` of PACore: the same object that lists the
// library, because the active profile filters every list. UI tests use
// ``FixtureProfiles`` (launch argument `-fixture-profiles`), which follows
// the same rules.
import Foundation
import PACore

/// A profile as the picker shows it.
struct TVProfile: Identifiable, Hashable, Sendable {
    var id: Int64
    /// '' = the default profile's name, shown as ``displayName``.
    var name: String
    /// Palette index or asset name chosen by the app that made the profile.
    var avatar: String?
    var isKid = false
    /// Entering it asks its PIN (never for a kid profile).
    var hasPin = false
    /// Kid or filtered: leaving it needs the parent PIN while one exists.
    var supervised = false
    /// Its PIN is a parent PIN.
    var parent = false
    var maxAge: Int?

    var displayName: String { name.isEmpty ? String(localized: "Main") : name }

    /// Entering this profile asks its own PIN.
    var asksOwnPin: Bool { hasPin && !isKid }
}

/// The answer to a PIN.
struct PinOutcome: Equatable, Sendable {
    var ok: Bool
    /// When the PIN was a parent PIN.
    var parentToken: String?
    /// Too many wrong PINs: nothing is checked until ``lockedUntil``.
    var locked = false
    var failures = 0
    var lockedUntil: Date?
}

/// Why a profile could not be entered.
enum ProfileSwitchError: Error, Equatable {
    case parentPinNeeded
    case wrongPin
    case locked(until: Date)
    case notFound
    case failed(String)
}

/// A source and its last scan, for «Состояние».
struct TVSourceStatus: Identifiable, Equatable, Sendable {
    var id: Int64
    var name: String
    var kind: String
    var uri: String
    var lastScanStarted: Date?
    var lastScanFinished: Date?
    var lastError: String?
    var lastErrorAt: Date?

    /// The last error is newer than the last finished scan: the source
    /// could not be reached the last time.
    var unreachable: Bool {
        guard lastError != nil else { return false }
        guard let finished = lastScanFinished else { return true }
        return (lastErrorAt ?? .distantPast) >= finished
    }
}

/// What «Состояние» shows about the library (counts as the active profile
/// sees them).
struct TVLibraryStatus: Equatable, Sendable {
    var databasePath: String
    var movies: Int
    var shows: Int
    var sources: [TVSourceStatus]

    /// The most recent finished scan of any source.
    var lastScan: Date? { sources.compactMap(\.lastScanFinished).max() }
}

/// Profiles of the library. Calls block on the database (a PIN check
/// hashes): run them off the main actor.
protocol ProfileService: AnyObject, Sendable {
    func profiles() throws -> [TVProfile]
    func activeProfile() throws -> TVProfile
    func hasParentPin() throws -> Bool
    /// Throws ``ProfileSwitchError``.
    func switchProfile(id: Int64, pin: String?, parentToken: String?) throws -> TVProfile
    func verifyParentPin(_ pin: String) throws -> PinOutcome
    func verifyProfilePin(id: Int64, pin: String, orParent: Bool) throws -> PinOutcome
    func pinState() throws -> PinOutcome
    /// `true` while `token` is the current parent token or the active
    /// profile needs none.
    func parentAuthorized(token: String?) throws -> Bool
    func endParentSession()
    func status() throws -> TVLibraryStatus
}

// MARK: - The core

extension CoreLibrary: ProfileService {
    func profiles() throws -> [TVProfile] { try browser.profiles().map(TVProfile.init) }
    func activeProfile() throws -> TVProfile { try TVProfile(browser.activeProfile()) }
    func hasParentPin() throws -> Bool { try browser.hasParentPin() }

    func switchProfile(id: Int64, pin: String?, parentToken: String?) throws -> TVProfile {
        do {
            return try TVProfile(browser.switchProfile(id: id, pin: pin, parentToken: parentToken))
        } catch let error as ProfileError {
            throw ProfileSwitchError(error)
        }
    }

    func verifyParentPin(_ pin: String) throws -> PinOutcome {
        try PinOutcome(browser.verifyParentPin(pin: pin))
    }

    func verifyProfilePin(id: Int64, pin: String, orParent: Bool) throws -> PinOutcome {
        try PinOutcome(browser.verifyProfilePin(id: id, pin: pin, orParent: orParent))
    }

    func pinState() throws -> PinOutcome { try PinOutcome(browser.pinAttempts()) }

    func parentAuthorized(token: String?) throws -> Bool {
        try browser.parentAuthorized(parentToken: token)
    }

    func endParentSession() { browser.endParentSession() }

    func status() throws -> TVLibraryStatus {
        let s = try browser.status()
        return TVLibraryStatus(
            databasePath: s.databasePath,
            movies: Int(s.movies),
            shows: Int(s.shows),
            sources: s.sources.map { src in
                TVSourceStatus(
                    id: src.id, name: src.name, kind: src.kind, uri: src.uri,
                    lastScanStarted: Date(ms: src.lastScanStartedAtMs),
                    lastScanFinished: Date(ms: src.lastScanFinishedAtMs),
                    lastError: src.lastError,
                    lastErrorAt: Date(ms: src.lastErrorAtMs)
                )
            }
        )
    }
}

extension TVProfile {
    init(_ p: LibraryProfile) {
        self.init(
            id: p.id, name: p.name, avatar: p.avatar, isKid: p.isKid, hasPin: p.hasPin,
            supervised: p.supervised, parent: p.parent, maxAge: p.maxAge.map { Int($0) }
        )
    }
}

extension PinOutcome {
    init(_ c: PinCheck) {
        self.init(
            ok: c.ok, parentToken: c.parentToken, locked: c.locked,
            failures: Int(c.failures), lockedUntil: Date(ms: c.lockedUntilMs)
        )
    }
}

extension ProfileSwitchError {
    init(_ e: ProfileError) {
        switch e {
        case .ParentPinNeeded: self = .parentPinNeeded
        case .WrongPin: self = .wrongPin
        case let .Locked(untilMs): self = .locked(until: Date(timeIntervalSince1970: Double(untilMs) / 1000))
        case .NotFound: self = .notFound
        case let .Failed(details): self = .failed(details)
        }
    }
}

extension Date {
    /// A Unix time in milliseconds of the core, nil stays nil.
    init?(ms: Int64?) {
        guard let ms else { return nil }
        self.init(timeIntervalSince1970: Double(ms) / 1000)
    }
}
