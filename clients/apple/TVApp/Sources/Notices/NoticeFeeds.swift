// SPDX-License-Identifier: MPL-2.0
// TV-014: what the banners are about. Only what happens while the app is
// open: the state at launch, or of a profile just chosen, is the start.
import Foundation
import PACore

/// A movie or an episode and when it came into the library.
struct NewTitle: Equatable, Sendable {
    var item: TVItem
    var addedAtMs: Int64
}

@MainActor
final class NoticeFeeds: ObservableObject {
    static let fixtureArgument = "-fixture-notices"
    static let libraryID = "library"
    static let limit = 40

    let center: NoticeCenter
    private let window = NoticeWindow()

    private var known: Set<String>?
    private var newestMs: Int64 = 0
    /// New titles of the notice on the screen: a scan adds to them.
    private var batch: [TVItem] = []
    private var live: Set<String>?

    init(center: NoticeCenter? = nil) { self.center = center ?? NoticeCenter() }

    func start() {
        window.show(center)
        guard ProcessInfo.processInfo.arguments.contains(Self.fixtureArgument) else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            library([])
            library([NewTitle(item: FixtureLibrary.movieList[0], addedAtMs: 1)])
            playingElsewhere(device: "Sample Phone", item: FixtureLibrary.movieList[1])
        }
    }

    /// Another profile sees other titles and channels.
    func reset() {
        center.clear()
        known = nil
        live = nil
        newestMs = 0
        batch = []
    }

    /// The newest titles as the library has them now.
    func library(_ titles: [NewTitle]) {
        let newest = titles.map(\.addedAtMs).max() ?? 0
        defer {
            known = (known ?? []).union(titles.map(\.item.id))
            newestMs = max(newestMs, newest)
        }
        guard let known else { return }
        // Older than the newest known one: it only moved into the window
        // when another title went.
        let fresh = titles.filter { !known.contains($0.item.id) && $0.addedAtMs >= newestMs }.map(\.item)
        guard !fresh.isEmpty else { return }
        if center.current?.id != Self.libraryID, !center.waiting.contains(where: { $0.id == Self.libraryID }) { batch = [] }
        batch += fresh
        center.post(Self.notice(for: batch))
    }

    nonisolated static func notice(for items: [TVItem]) -> Notice {
        let episodes = items.filter { $0.kind == .episode }
        let shows = Set(episodes.map { $0.showID ?? $0.id })
        if episodes.isEmpty, items.count == 1, let movie = items.first {
            let title = movie.year.map { "\(movie.title) (\(String($0)))" } ?? movie.title
            return Notice(id: libraryID, icon: .movie, title: title, detail: String(localized: "New movie in the library"))
        }
        if episodes.count == items.count, shows.count == 1, let first = episodes.first {
            return Notice(
                id: libraryID, icon: .tvShow, title: first.showTitle ?? first.title,
                detail: episodes.count == 1
                    ? String(localized: "New episode: \(first.title)")
                    : String(localized: "New episodes: \(episodes.count)")
            )
        }
        var names: [String] = []
        for item in items {
            let name = item.showTitle ?? item.title
            if !names.contains(name) { names.append(name) }
        }
        let shown = names.prefix(3).joined(separator: ", ")
        return Notice(
            id: libraryID, icon: .movie, title: String(localized: "New in the library"),
            detail: names.count > 3 ? String(localized: "\(shown) and \(names.count - 3) more") : shown
        )
    }

    /// The channels live now; nil: not known.
    func channels(_ channels: [TwitchChannel]?) {
        guard let channels else { return }
        let now = channels.filter { $0.stream != nil }
        defer { live = Set(now.map(\.login)) }
        guard let live else { return }
        for channel in now where !live.contains(channel.login) {
            center.post(Notice(
                id: "live-" + channel.login, icon: .live, title: String(localized: "\(channel.name) is live"),
                detail: channel.stream?.title ?? ""
            ))
        }
    }

    /// Another device of the profile started a title of this library.
    func playingElsewhere(device: String, item: TVItem) {
        let title = item.showTitle.map { $0 + " · " + item.title } ?? item.title
        center.post(Notice(
            id: "elsewhere-" + item.id, icon: .phone, title: title,
            detail: String(localized: "Watching on \(device)")
        ))
    }
}
