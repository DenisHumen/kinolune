// SPDX-License-Identifier: MPL-2.0
// TV-024: what a person does with a title: favourites, the watched mark,
// «Hide from Continue Watching» and «Delete». The core does it
// (pa-ffi actions.rs); UI tests use ``FixtureChanges``.
import Foundation
import PACore

/// What «Delete» takes, for the question before it.
struct DeletePlan: Equatable, Sendable {
    /// Films and episodes; none: the files are gone already.
    var files: Int
    var bytes: Int64
}

/// Why a title stays.
enum DeleteRefusal: Error, Equatable {
    case readOnly(folder: String?)
    case off
    /// The password of the server's owner is needed.
    case ownerOnly
    case denied
    case signedOut
    case outdated
    case inUse
    case gone
    case failed(String)
}

/// Calls block on the database, the ones about deleting on the network: run
/// them off the main actor.
protocol LibraryActing: Sendable {
    func setFavorite(_ id: String, _ on: Bool) throws
    /// Movies and episodes; a show is all its episodes.
    func setWatched(_ ids: [String], _ watched: Bool) throws
    func hideFromContinue(_ item: TVItem) throws
    /// Throws ``DeleteRefusal``.
    func deletePlan(_ id: String) throws -> DeletePlan
    func delete(_ id: String, permanent: Bool) throws
    /// Signs in as the owner of the server with this title; false: a wrong
    /// name or password.
    func deleteAsOwner(_ id: String, name: String, password: String) throws -> Bool
    /// What the last search weighed for the title (TV-026).
    func fixOptions(_ id: String) throws -> [FixOption]
    /// By title, id or page link; asks the network.
    func searchFix(_ id: String, _ text: String) throws -> [FixOption]
    /// The id of the title after it.
    func fix(_ id: String, _ option: FixOption) throws -> String
    /// The poster and the description of what was fixed.
    func describeFixed()
}

/// «Hide from Continue Watching», the rule of the phone (UI-063): a movie,
/// or a show by any of its episodes, is out of the row until it is played
/// again. Nothing in the library changes. Per profile, on this TV only.
struct ContinueHidden: @unchecked Sendable {
    static let key = "tv.continue.hidden"
    static let limit = 200

    let profile: Int64
    /// Thread-safe, though not marked so.
    var defaults = UserDefaults.standard

    private func slot(_ item: TVItem) -> String { "\(profile)/" + (item.showID ?? item.id) }
    private var marks: [String: Int64] { defaults.dictionary(forKey: Self.key) as? [String: Int64] ?? [:] }

    func hides(_ item: TVItem) -> Bool {
        guard let at = marks[slot(item)] else { return false }
        return (item.playedAtMs ?? 0) <= at
    }

    func hide(_ item: TVItem) {
        var all = marks
        all[slot(item)] = max(all[slot(item)] ?? 0, item.playedAtMs ?? 0)
        if all.count > Self.limit {
            let old = all.sorted { $0.value < $1.value }.prefix(all.count - Self.limit)
            for entry in old { all[entry.key] = nil }
        }
        defaults.set(all, forKey: Self.key)
    }
}

// MARK: - The core

extension CoreLibrary: LibraryActing {
    func setFavorite(_ id: String, _ on: Bool) throws { _ = try browser.setFavorite(itemId: id, on: on) }
    func setWatched(_ ids: [String], _ watched: Bool) throws { _ = try browser.setWatched(itemIds: ids, watched: watched) }
    func hideFromContinue(_ item: TVItem) throws { try ContinueHidden(profile: browser.activeProfile().id).hide(item) }

    func deletePlan(_ id: String) throws -> DeletePlan {
        try DeleteRefusal.told {
            let plan = try browser.deletePlan(itemId: id)
            return DeletePlan(files: Int(plan.files), bytes: Int64(clamping: plan.sizeBytes))
        }
    }

    func delete(_ id: String, permanent: Bool) throws {
        try DeleteRefusal.told { try browser.deleteMedia(itemId: id, permanent: permanent) }
    }

    func deleteAsOwner(_ id: String, name: String, password: String) throws -> Bool {
        try DeleteRefusal.told { try browser.deleteAsOwner(itemId: id, name: name, password: password) }
    }

    func fixOptions(_ id: String) throws -> [FixOption] { try browser.matchOptions(itemId: id).map(FixOption.init) }

    func searchFix(_ id: String, _ text: String) throws -> [FixOption] {
        try browser.findMatch(itemId: id, text: text, language: CoreSetup.language).map(FixOption.init)
    }

    func fix(_ id: String, _ option: FixOption) throws -> String {
        try browser.applyMatch(itemId: id, option: MatchOption(
            provider: option.provider, extKind: option.kind, extId: option.code, title: option.title,
            originalTitle: nil, year: option.year.map { Int32(clamping: $0) }, posterUrl: nil, overview: nil,
            series: option.series, current: option.current
        ))
    }

    func describeFixed() {
        do { _ = try browser.describeMatch(language: CoreSetup.language) } catch { print("Not described: \(error)") }
    }
}

extension FixOption {
    init(_ option: MatchOption) {
        self.init(
            provider: option.provider, kind: option.extKind, code: option.extId, title: option.title,
            year: option.year.map { Int($0) }, poster: option.posterUrl.flatMap { URL(string: $0) },
            series: option.series, current: option.current
        )
    }
}

extension DeleteRefusal {
    static func told<T>(_ work: () throws -> T) throws -> T {
        do { return try work() } catch let error as MediaDeleteError { throw DeleteRefusal(error) }
    }

    init(_ error: MediaDeleteError) {
        self = switch error {
        case let .ReadOnly(folder): .readOnly(folder: folder)
        case .Off: .off
        case .OwnerOnly: .ownerOnly
        case .Denied: .denied
        case .SignedOut: .signedOut
        case .Outdated: .outdated
        case .InUse: .inUse
        case .Gone: .gone
        case let .Failed(details): .failed(details)
        }
    }
}

// MARK: - The made-up library

/// What was done with the titles of a ``FixtureLibrary``.
final class FixtureChanges: LibraryActing, @unchecked Sendable {
    /// Launch argument: the made-up server wants its owner («owner», «right»).
    static let ownerArgument = "-fixture-owner-only"

    private let lock = NSLock()
    private var favorites: [String] = []
    private var marks: [String: Bool] = [:]
    private var hidden: Set<String> = []
    private var deleted: Set<String> = []
    private var ownerNeeded: Bool
    private var fixed: [String: String] = [:]
    /// What was chosen for a title in «Fix Match».
    func chosen(_ id: String) -> String? { lock.withLock { fixed[id] } }
    /// What the next «Delete» answers (tests).
    private var answer: DeleteRefusal?

    init(ownerNeeded: Bool = ProcessInfo.processInfo.arguments.contains(FixtureChanges.ownerArgument)) {
        self.ownerNeeded = ownerNeeded
    }

    func refuse(_ why: DeleteRefusal?) { lock.withLock { answer = why } }
    var favoriteIDs: [String] { lock.withLock { favorites } }

    func isDeleted(_ item: TVItem) -> Bool {
        lock.withLock { deleted.contains(item.id) || item.showID.map(deleted.contains) == true }
    }

    func isHidden(_ item: TVItem) -> Bool { lock.withLock { hidden.contains(item.showID ?? item.id) } }

    /// The item with the mark it has now.
    func marked(_ item: TVItem) -> TVItem {
        guard let watched = lock.withLock({ marks[item.id] ?? item.showID.flatMap { marks[$0] } }) else { return item }
        var out = item
        out.watched = watched
        if !item.upNext { out.progress = nil }
        return out
    }

    func setFavorite(_ id: String, _ on: Bool) throws {
        lock.withLock {
            favorites.removeAll { $0 == id }
            if on { favorites.insert(id, at: 0) }
        }
    }

    func setWatched(_ ids: [String], _ watched: Bool) throws {
        lock.withLock { for id in ids { marks[id] = watched } }
    }

    func hideFromContinue(_ item: TVItem) throws { lock.withLock { _ = hidden.insert(item.showID ?? item.id) } }

    private func allowed() throws {
        if let why = lock.withLock({ answer ?? (ownerNeeded ? .ownerOnly : nil) }) { throw why }
    }

    func deletePlan(_ id: String) throws -> DeletePlan {
        try allowed()
        return DeletePlan(files: id.hasPrefix("s") ? 9 : 1, bytes: 4_200_000_000)
    }

    func delete(_ id: String, permanent _: Bool) throws {
        try allowed()
        lock.withLock { _ = deleted.insert(id) }
    }

    func deleteAsOwner(_: String, name: String, password: String) throws -> Bool {
        guard name == "owner", password == "right" else { return false }
        lock.withLock { ownerNeeded = false }
        return true
    }

    func fixOptions(_ id: String) throws -> [FixOption] {
        [Self.option("1", "Night Teacher Mori", 2003, series: false, current: true),
         Self.option("2", "Night Teacher Mori", 1999, series: true)]
    }

    /// «nothing» finds nothing, «offline» fails.
    func searchFix(_: String, _ text: String) throws -> [FixOption] {
        if text == "offline" { throw URLError(.notConnectedToInternet) }
        return text == "nothing" ? [] : [Self.option("3", text, 2016, series: false)]
    }

    func fix(_ id: String, _ option: FixOption) throws -> String {
        lock.withLock { fixed[id] = option.code }
        return id
    }

    func describeFixed() {}

    private static func option(
        _ code: String, _ title: String, _ year: Int, series: Bool, current: Bool = false
    ) -> FixOption {
        FixOption(
            provider: "tmdb", kind: series ? "tv" : "movie", code: code, title: title, year: year, poster: nil,
            series: series, current: current
        )
    }
}
