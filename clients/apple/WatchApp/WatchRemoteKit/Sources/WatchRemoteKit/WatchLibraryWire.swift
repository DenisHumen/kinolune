// SPDX-License-Identifier: MPL-2.0
// EXT-005: the pages of the library between the iPhone and the watch
// (docs/design/watch/contract.md §1.3 and §1.4). Compiled into Runner too, see
// WatchWire.swift. No paths, no addresses and no keys of titles are in here.
import Foundation

/// The sections of the home screen.
public enum WatchList: String, CaseIterable, Sendable { case movies, shows, recent, favorites }

public enum WatchShape: String, Sendable {
    case poster, wide

    /// Pixels.
    public var width: Int { self == .poster ? 180 : 400 }
    /// Bytes of one picture.
    public var limit: Int { self == .poster ? 14000 : 30000 }
}

/// A picture is asked for by the title and by the key its card had: the
/// iPhone refuses a key that is not this title's any more.
public struct WatchArtAsk: Hashable, Sendable {
    public var id: String
    public var key: String

    public init(id: String, key: String) {
        self.id = id
        self.key = key
    }

    init?(_ m: [String: Any]) {
        guard let id = m["id"] as? String, !id.isEmpty, let key = m["key"] as? String, !key.isEmpty else { return nil }
        self.init(id: id, key: key)
    }
}

public struct WatchCard: Equatable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case movie, show, episode }

    public var id: String
    public var kind: Kind
    /// Of an episode: the name of its show.
    public var title: String
    public var year: Int?
    /// Of an episode.
    public var name: String?
    public var season: Int?
    public var episode: Int?
    /// 1 to 99, only of a title that was begun and not finished.
    public var percent: Int?
    public var leftMs: Int?
    public var durationMs: Int?
    public var seen: Bool
    /// The key of the poster.
    public var art: String?
    /// The key of the wide picture.
    public var wide: String?

    public init(
        id: String, kind: Kind, title: String, year: Int? = nil, name: String? = nil, season: Int? = nil,
        episode: Int? = nil, percent: Int? = nil, leftMs: Int? = nil, durationMs: Int? = nil, seen: Bool = false,
        art: String? = nil, wide: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.year = year
        self.name = name
        self.season = season
        self.episode = episode
        self.percent = percent
        self.leftMs = leftMs
        self.durationMs = durationMs
        self.seen = seen
        self.art = art
        self.wide = wide
    }

    /// The key of the picture of this shape.
    public func picture(_ shape: WatchShape) -> String? { shape == .poster ? art : wide }

    init?(_ m: [String: Any]) {
        guard let id = m["id"] as? String, let title = m["title"] as? String,
              let kind = Kind(rawValue: m["kind"] as? String ?? "")
        else { return nil }
        self.init(
            id: id, kind: kind, title: title, year: m["year"] as? Int, name: m["name"] as? String,
            season: m["season"] as? Int, episode: m["episode"] as? Int,
            percent: (m["pct"] as? Int).flatMap { (1...99).contains($0) ? $0 : nil },
            leftMs: m["leftMs"] as? Int, durationMs: m["durMs"] as? Int, seen: m["seen"] as? Bool ?? false,
            art: m["art"] as? String, wide: m["wide"] as? String)
    }

    /// A card of a kind this version does not know is left out.
    static func list(_ value: Any?) -> [WatchCard] {
        (value as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(WatchCard.init) }
    }

    var message: [String: Any] {
        var m: [String: Any] = ["id": id, "kind": kind.rawValue, "title": title]
        if let year { m["year"] = year }
        if let name { m["name"] = name }
        if let season { m["season"] = season }
        if let episode { m["episode"] = episode }
        if let percent { m["pct"] = percent }
        if let leftMs { m["leftMs"] = leftMs }
        if let durationMs { m["durMs"] = durationMs }
        if seen { m["seen"] = true }
        if let art { m["art"] = art }
        if let wide { m["wide"] = wide }
        return m
    }
}

public struct WatchHome: Equatable, Sendable {
    /// `WatchPrivacy.scope`; empty without profiles.
    public var scope: String
    public var keep: Bool
    /// Those that are not empty.
    public var sections: [WatchList]
    public var search: Bool
    public var continuing: [WatchCard]

    public init(scope: String, keep: Bool, sections: [WatchList], search: Bool, continuing: [WatchCard]) {
        self.scope = scope
        self.keep = keep
        self.sections = sections
        self.search = search
        self.continuing = continuing
    }

    init?(_ m: [String: Any]) {
        guard let sections = m["sections"] as? [Any] else { return nil }
        self.init(
            scope: m["scope"] as? String ?? "", keep: m["keep"] as? Bool ?? false,
            sections: sections.compactMap { ($0 as? String).flatMap(WatchList.init(rawValue:)) },
            search: m["search"] as? Bool ?? false, continuing: WatchCard.list(m["continue"]))
    }

    var message: [String: Any] {
        [
            "scope": scope, "keep": keep, "sections": sections.map(\.rawValue), "search": search,
            "continue": continuing.map(\.message),
        ]
    }
}

/// A part of a list, of a season or of what was found.
public struct WatchItems: Equatable, Sendable {
    public var items: [WatchCard]
    public var offset: Int
    public var total: Int

    public init(items: [WatchCard], offset: Int, total: Int) {
        self.items = items
        self.offset = offset
        self.total = total
    }

    init?(_ m: [String: Any]) {
        guard m["items"] is [Any] else { return nil }
        let items = WatchCard.list(m["items"]), offset = m["offset"] as? Int ?? 0
        self.init(items: items, offset: offset, total: m["total"] as? Int ?? offset + items.count)
    }

    var message: [String: Any] { ["items": items.map(\.message), "offset": offset, "total": total] }
}

public struct WatchSeason: Equatable, Identifiable, Sendable {
    /// 0: the specials.
    public var number: Int
    public var count: Int
    public var id: Int { number }

    public init(number: Int, count: Int) {
        self.number = number
        self.count = count
    }
}

public struct WatchTitle: Equatable, Sendable {
    public var card: WatchCard
    /// What the button plays; nil: a show without episodes.
    public var play: WatchCard?
    public var seasons: [WatchSeason]

    public init(card: WatchCard, play: WatchCard? = nil, seasons: [WatchSeason] = []) {
        self.card = card
        self.play = play
        self.seasons = seasons
    }

    init?(_ m: [String: Any]) {
        guard let card = (m["card"] as? [String: Any]).flatMap(WatchCard.init) else { return nil }
        self.init(
            card: card, play: (m["play"] as? [String: Any]).flatMap(WatchCard.init),
            seasons: (m["seasons"] as? [Any] ?? []).compactMap {
                guard let s = $0 as? [String: Any], let n = s["n"] as? Int else { return nil }
                return WatchSeason(number: n, count: s["count"] as? Int ?? 0)
            })
    }

    var message: [String: Any] {
        var m: [String: Any] = ["card": card.message]
        if let play { m["play"] = play.message }
        if !seasons.isEmpty { m["seasons"] = seasons.map { ["n": $0.number, "count": $0.count] } }
        return m
    }
}

/// A key in none of the three did not fit: ask again.
public struct WatchArtPage: Equatable, Sendable {
    /// JPEG by key.
    public var art: [String: Data]
    /// No such picture.
    public var none: [String]
    /// The title has another picture now.
    public var stale: [String]

    public init(art: [String: Data], none: [String] = [], stale: [String] = []) {
        self.art = art
        self.none = none
        self.stale = stale
    }

    init(_ m: [String: Any]) {
        self.init(
            art: (m["art"] as? [String: Any] ?? [:]).compactMapValues { $0 as? Data },
            none: (m["none"] as? [Any] ?? []).compactMap { $0 as? String },
            stale: (m["stale"] as? [Any] ?? []).compactMap { $0 as? String })
    }

    var message: [String: Any] { ["art": art, "none": none, "stale": stale] }
}

public struct WatchDevices: Equatable, Sendable {
    public var devices: [WatchDevice]
    /// Where a film would open; nil: nowhere.
    public var chosen: String?

    public init(devices: [WatchDevice], chosen: String? = nil) {
        self.devices = devices
        self.chosen = chosen
    }

    init?(_ m: [String: Any]) {
        guard m["devices"] is [Any] else { return nil }
        self.init(devices: WatchDevice.list(m["devices"]), chosen: m["chosen"] as? String)
    }

    var message: [String: Any] {
        var m: [String: Any] = ["devices": devices.map(\.message)]
        if let chosen { m["chosen"] = chosen }
        return m
    }
}

public enum WatchPage: Equatable, Sendable {
    case home(WatchHome)
    case items(WatchItems)
    case title(WatchTitle)
    case art(WatchArtPage)
    case devices(WatchDevices)

    /// Nil: not a page of this request. Nulls and unknown fields are dropped.
    public init?(_ m: [String: Any], for request: WatchRequest) {
        switch request {
        case .home:
            guard let page = WatchHome(m) else { return nil }
            self = .home(page)
        case .list, .episodes, .search:
            guard let page = WatchItems(m) else { return nil }
            self = .items(page)
        case .title:
            guard let page = WatchTitle(m) else { return nil }
            self = .title(page)
        case .art:
            self = .art(WatchArtPage(m))
        case .devices:
            guard let page = WatchDevices(m) else { return nil }
            self = .devices(page)
        case .refresh, .key, .select, .start:
            return nil
        }
    }

    public var message: [String: Any] {
        switch self {
        case let .home(page): page.message
        case let .items(page): page.message
        case let .title(page): page.message
        case let .art(page): page.message
        case let .devices(page): page.message
        }
    }
}
