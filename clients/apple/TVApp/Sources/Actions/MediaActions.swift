// SPDX-License-Identifier: MPL-2.0
// TV-024: the menu of a title (a long press on its card, «…» on its page)
// does its work here, for every screen: the library changes off the main
// actor, the lists are read again, a card at the top says what was done.
import Combine
import SwiftUI

@MainActor
final class MediaActions: ObservableObject {
    /// A question or an answer over the screen.
    struct Question: Equatable {
        enum Kind: Equatable {
            /// The files go: to the trash or for good.
            case delete
            /// The files are gone already, the library forgets the title.
            case forget
            /// It stays, and why.
            case refused
        }

        var item: TVItem
        var kind: Kind
        var title: String
        var text: String
    }

    /// The server deletes for its owner only.
    struct Owner: Equatable {
        var item: TVItem
        var refused = false
        var checking = false
    }

    @Published private(set) var question: Question?
    @Published private(set) var owner: Owner?
    /// «Fix Match» is open (TV-026).
    @Published private(set) var fixing: FixQuestion?
    /// Grows with every change made here: open pages read their title again.
    @Published private(set) var changes = 0
    /// Deleted here: a page about one of them closes.
    private var removed: Set<String> = []
    private var working: Task<Void, Never>?
    private var looking: Task<Void, Never>?

    private weak var browse: BrowseModel?
    private var home: AnyCancellable?
    private var notices: NoticeCenter?
    private var profile: () -> TVProfile? = { nil }
    private var player: (String, UInt64?) -> Void = { _, _ in }
    /// Before «Checking…»: a server at home answers sooner.
    private let patience: Duration

    init(patience: Duration = .milliseconds(700)) { self.patience = patience }

    func use(
        browse: BrowseModel, notices: NoticeCenter, profile: @escaping () -> TVProfile?,
        play: @escaping (String, UInt64?) -> Void
    ) {
        self.browse = browse
        self.notices = notices
        self.profile = profile
        player = play
        // Favourites and Continue Watching, also from another device.
        home = browse.$home.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // MARK: What the menu offers

    /// The demo is not the user's library (PKG-013).
    private var acting: LibraryActing? { browse?.demo == nil ? browse?.library?.actions : nil }
    var canChange: Bool { acting != nil }
    /// A child's or a restricted profile deletes nothing (UI-063).
    var canDelete: Bool { canChange && profile().map { !$0.isKid && !$0.supervised } == true }

    /// An episode stands for its show.
    func favoriteID(_ item: TVItem) -> String { item.showID ?? item.id }
    func isFavorite(_ item: TVItem) -> Bool {
        let id = favoriteID(item)
        return browse?.home.favorites.contains { $0.id == id } == true
    }

    /// The entry of Continue Watching this title stands for.
    func continued(_ item: TVItem) -> TVItem? {
        browse?.home.continueWatching.first { $0.id == item.id || (item.kind == .show && $0.showID == item.id) }
    }

    // MARK: Play

    /// A show goes on with its next episode.
    func play(_ item: TVItem, startAt: UInt64? = nil) {
        guard item.kind == .show else { return player(item.id, startAt) }
        Task { [browse, player] in
            guard let browse, let next = await SeasonGroup.next(in: browse.seasons(showID: item.id)) else { return }
            player(next.id, startAt)
        }
    }

    // MARK: Marks

    func toggleFavorite(_ item: TVItem) {
        let on = !isFavorite(item), id = favoriteID(item)
        change(item, .favorite, on ? String(localized: "Added to favorites") : String(localized: "Removed from favorites")) {
            try $0.setFavorite(id, on)
        }
    }

    func setWatched(_ item: TVItem, _ watched: Bool) {
        change(item, .check, watched ? String(localized: "Marked as watched") : String(localized: "Marked as unwatched")) {
            try $0.setWatched([item.id], watched)
        }
    }

    enum Together { case previous, season }

    /// The episodes before this one, or its season.
    func setWatched(_ which: Together, of item: TVItem) {
        guard let browse, let showID = item.showID else { return }
        Task {
            let ids = await Self.together(which, of: item, in: browse.seasons(showID: showID))
            guard !ids.isEmpty else { return }
            change(item, .check, String(localized: "Marked as watched")) { try $0.setWatched(ids, true) }
        }
    }

    /// Specials come neither before an episode nor after it.
    static func together(_ which: Together, of item: TVItem, in seasons: [SeasonGroup]) -> [String] {
        guard let season = seasons.first(where: { $0.episodes.contains { $0.id == item.id } }) else { return [] }
        switch which {
        case .season: return season.episodes.map(\.id)
        case .previous:
            let all = season.number == 0 ? season.episodes : seasons.filter { $0.number != 0 }.flatMap(\.episodes)
            return all.prefix { $0.id != item.id }.map(\.id)
        }
    }

    func hide(_ item: TVItem) {
        guard let entry = continued(item) else { return }
        change(item, .hidden, String(localized: "Hidden until you play it again")) { try $0.hideFromContinue(entry) }
    }

    private func change(
        _ item: TVItem, _ icon: PaIcon, _ done: String, _ work: @escaping @Sendable (LibraryActing) throws -> Void
    ) {
        guard let acting else { return }
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try work(acting) } }.value
            if case let .failure(error) = result {
                print("Not changed: \(error)")
                return tell(.error, String(localized: "That did not work. Try again."), item)
            }
            await reload()
            tell(icon, done, item)
        }
    }

    /// The walls stay where they are under the remote.
    private func reload() async {
        await browse?.load(keepOrder: true)
        changes += 1
    }

    /// A film started from a menu ended: the page under it has a new place.
    func played() { changes += 1 }

    /// BUG-905: a film came or went on another device.
    func changedElsewhere() { changes += 1 }

    // MARK: Fix the match (TV-026)

    /// What the last search weighed comes at once; the name itself is asked
    /// for when that leaves no choice.
    func fix(_ item: TVItem) {
        guard canDelete else { return }
        fixing = FixQuestion(item: item)
        look(for: nil)
    }

    func searchFix(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fixing != nil, !text.isEmpty else { return }
        look(for: text)
    }

    func closeFix() {
        looking?.cancel()
        fixing = nil
    }

    private func look(for text: String?) {
        guard let acting, let item = fixing?.item else { return }
        looking?.cancel()
        fixing?.options = []
        fixing?.state = .looking
        looking = Task {
            if text == nil {
                let known = await Task.detached(priority: .userInitiated) {
                    (try? acting.fixOptions(item.id)) ?? []
                }.value
                guard !Task.isCancelled else { return }
                if known.contains(where: { !$0.current }) {
                    fixing?.options = known
                    fixing?.state = .done
                    return
                }
            }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try acting.searchFix(item.id, text ?? item.cardTitle) }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case let .success(found):
                fixing?.options = found
                fixing?.state = .done
            case let .failure(error):
                print("Not searched: \(error)")
                fixing?.state = .failed
            }
        }
    }

    func choose(_ option: FixOption) {
        guard canDelete, let acting, let item = fixing?.item else { return }
        closeFix()
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try acting.fix(item.id, option) }
            }.value
            switch result {
            case let .success(id):
                // A film that became a show has another page.
                if id != item.id { removed.insert(item.id) }
                await reload()
                tell(.check, String(localized: "Match fixed"), item, named: option.title)
                // The poster and the description come from the network.
                await Task.detached { acting.describeFixed() }.value
                await reload()
            case let .failure(error):
                print("Not fixed: \(error)")
                tell(.error, String(localized: "That did not work. Try again."), item)
            }
        }
    }

    // MARK: Delete

    /// Asks the source first, then the person.
    func delete(_ item: TVItem) {
        ask(item, waiting: String(localized: "Checking…")) { acting in
            try acting.deletePlan(item.id)
        } then: { [weak self] plan in
            self?.question = Self.question(item, plan)
        }
    }

    func confirm(permanent: Bool) {
        guard let asked = question else { return }
        question = nil
        let item = asked.item
        guard canDelete, let acting else { return }
        let who = profile()?.id
        // Nothing cancels it: the files go whatever is asked meanwhile.
        Task {
            let slow = waiting(String(localized: "Deleting…"), item)
            let result = await Task.detached(priority: .userInitiated) {
                Result { try acting.delete(item.id, permanent: permanent) }
            }.value
            slow.cancel()
            if case .success = result { removed.insert(item.id) }
            // Also after a failure: a part of it may be gone.
            await reload()
            // Another profile is not told about it.
            guard profile()?.id == who else { return }
            switch result {
            case .success:
                tell(.delete, asked.kind == .forget ? String(localized: "Removed from the library")
                    : permanent ? String(localized: "Deleted") : String(localized: "Moved to the trash"), item)
            case let .failure(error): refused(item, error)
            }
        }
    }

    private func waiting(_ text: String, _ item: TVItem) -> Task<Void, Error> {
        Task {
            try await Task.sleep(for: patience)
            tell(.clock, text, item)
        }
    }

    func dismiss() { question = nil }

    /// Whether the title of this page was deleted here; told once.
    func takeRemoved(_ id: String) -> Bool { removed.remove(id) != nil }

    func signIn(name: String, password: String) {
        guard var asked = owner, !asked.checking, let acting else { return }
        asked.checking = true
        asked.refused = false
        owner = asked
        let item = asked.item
        Task {
            let result = await Task.detached {
                Result { try acting.deleteAsOwner(item.id, name: name, password: password) }
            }.value
            // Cancelled meanwhile.
            guard owner?.item.id == item.id else { return }
            switch result {
            case .success(true):
                owner = nil
                delete(item)
            case .success(false): owner = Owner(item: item, refused: true)
            case let .failure(error):
                owner = nil
                refused(item, error)
            }
        }
    }

    func cancelSignIn() { owner = nil }

    /// A PIN or the picker covers the app: no question waits under it.
    func covered() {
        working?.cancel()
        question = nil
        owner = nil
        closeFix()
    }

    private func ask<T: Sendable>(
        _ item: TVItem, waiting: String, _ work: @escaping @Sendable (LibraryActing) throws -> T,
        then: @escaping (T) -> Void
    ) {
        guard canDelete, let acting else { return }
        working?.cancel()
        let who = profile()?.id
        working = Task {
            let slow = self.waiting(waiting, item)
            let result = await Task.detached(priority: .userInitiated) { Result { try work(acting) } }.value
            slow.cancel()
            guard !Task.isCancelled, profile()?.id == who else { return }
            switch result {
            case let .success(value): then(value)
            case let .failure(error): refused(item, error)
            }
        }
    }

    private func refused(_ item: TVItem, _ error: Error) {
        if error as? DeleteRefusal == .ownerOnly {
            owner = Owner(item: item)
            return
        }
        print("Not deleted: \(error)")
        question = Question(
            item: item, kind: .refused, title: String(localized: "«\(Self.name(item))» is not deleted"),
            text: Self.why(error as? DeleteRefusal ?? .failed("\(error)"))
        )
    }

    private static func question(_ item: TVItem, _ plan: DeletePlan) -> Question {
        guard plan.files > 0 else {
            return Question(
                item: item, kind: .forget, title: String(localized: "Delete «\(name(item))»?"),
                text: String(localized: "Its files are already gone from the source.")
            )
        }
        let size = ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)
        return Question(
            item: item, kind: .delete, title: String(localized: "Delete «\(name(item))»?"),
            text: String(localized: "Files: \(plan.files) · \(size)") + "\n"
                + String(localized: "The trash keeps them for 30 days.")
        )
    }

    /// What a person reads, and what to do about it.
    static func why(_ refusal: DeleteRefusal) -> String {
        switch refusal {
        case let .readOnly(folder?): String(localized: "The server may not change the folder \(folder). Allow it to write there.")
        case .readOnly(nil): String(localized: "This source is read-only.")
        case .off: String(localized: "Deleting is switched off on the server.")
        case .ownerOnly: String(localized: "Only the owner of the server can delete from it.")
        case .denied, .signedOut: String(localized: "The source refused access. Check its password in Settings → Sources.")
        case .outdated: String(localized: "This server is too old to delete files. Update it and try again.")
        case .inUse: String(localized: "Another program or device has the file open. Stop it and try again.")
        case .gone: String(localized: "This item is no longer in the library")
        case .failed: String(localized: "Could not delete. Check that the source is on.")
        }
    }

    /// An episode with the name of its show.
    static func name(_ item: TVItem) -> String {
        [item.cardTitle, item.episodeLabel].compactMap { $0 }.joined(separator: " · ")
    }

    private func tell(_ icon: PaIcon, _ title: String, _ item: TVItem, named: String? = nil) {
        notices?.post(Notice(
            id: "media-action", icon: icon, title: title, detail: named ?? Self.name(item), brief: true
        ))
    }
}

private struct MediaActionsKey: EnvironmentKey {
    static let defaultValue: MediaActions? = nil
}

extension EnvironmentValues {
    /// nil: previews and parts shown alone have no menu.
    var mediaActions: MediaActions? {
        get { self[MediaActionsKey.self] }
        set { self[MediaActionsKey.self] = newValue }
    }
}
