// SPDX-License-Identifier: MPL-2.0
// EXT-002: what the watch and the iPhone say to each other over
// WatchConnectivity: dictionaries of property-list types. This file and
// WatchLibraryWire.swift (the pages of the library, EXT-005) are compiled into
// the watch app (WatchRemoteKit) and into the iPhone app (Runner), so the two
// cannot disagree; the fields are those of
// clients/flutter/app/lib/remote/watch_remote.dart. The words are fixed in
// docs/design/watch/contract.md.
import Foundation

public enum WatchWire {
    /// 1: the remote alone. 2: the library too.
    public static let version = 2
    /// The longest the watch waits: the iPhone app starts, finds the family
    /// again and the TV opens a title.
    public static let replyTimeout: TimeInterval = 25
    /// The iPhone has to answer this soon after a message came.
    public static let phoneLimit: TimeInterval = 22

    /// A search as it may be sent: 1 to 80 characters.
    public static func query(_ text: String) -> String? {
        let q = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        return q.isEmpty ? nil : q
    }
}

/// Why there is no page or no film.
public enum WatchNo: String, Sendable {
    /// The privacy lock of the iPhone.
    case locked
    /// The iPhone app is not up yet.
    case starting
    case gone
    /// `start`: the device was asked, its last word is not there yet.
    case opening
    /// `start`: the last word, with the reason in `why`.
    case refused
}

/// What the watch may keep. It never gets old.
public struct WatchPrivacy: Equatable, Sendable {
    /// The library and the profile; nil without an active profile.
    public var scope: String?
    /// May be written to files.
    public var keep: Bool
    public var locked: Bool

    public init(scope: String? = nil, keep: Bool, locked: Bool) {
        self.scope = scope
        self.keep = keep
        self.locked = locked
    }

    init?(_ m: [String: Any]) {
        let keep = m["keep"] as? Bool, locked = m["locked"] as? Bool
        guard keep != nil || locked != nil else { return nil }
        self.init(scope: m["scope"] as? String, keep: keep ?? false, locked: locked ?? false)
    }
}

/// A device the title plays on or could play on.
public struct WatchDevice: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case phone, tablet, tv, desktop }

    public var id: String
    public var name: String
    public var kind: Kind
    public var plays: Bool
    /// Not at home.
    public var away: Bool

    public init(id: String, name: String, kind: Kind, plays: Bool, away: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.plays = plays
        self.away = away
    }

    init?(_ m: [String: Any]) {
        guard let id = m["id"] as? String, let name = m["name"] as? String else { return nil }
        self.init(
            id: id, name: name, kind: Kind(rawValue: m["kind"] as? String ?? "") ?? .tv,
            plays: m["plays"] as? Bool ?? false, away: m["away"] as? Bool ?? false)
    }

    static func list(_ value: Any?) -> [WatchDevice] {
        (value as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(WatchDevice.init) }
    }

    var message: [String: Any] {
        var m: [String: Any] = ["id": id, "name": name, "kind": kind.rawValue, "plays": plays]
        if away { m["away"] = true }
        return m
    }
}

/// The player the watch controls.
public struct WatchPlayer: Equatable, Sendable {
    public var device: String
    public var name: String
    public var title: String
    public var subtitle: String?
    public var positionMs: Int
    /// 0 if unknown.
    public var durationMs: Int
    public var playing: Bool
    public var rate: Double
    /// 0 to 100.
    public var volume: Int
    public var hasNext: Bool

    public init(
        device: String, name: String, title: String, subtitle: String? = nil, positionMs: Int = 0,
        durationMs: Int = 0, playing: Bool = true, rate: Double = 1, volume: Int = 100, hasNext: Bool = false
    ) {
        self.device = device
        self.name = name
        self.title = title
        self.subtitle = subtitle
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.playing = playing
        self.rate = rate
        self.volume = volume
        self.hasNext = hasNext
    }
}

/// What the iPhone knows at `at`.
public struct WatchState: Equatable, Sendable {
    /// Nil: nothing plays, or it is not known yet (`known`).
    public var player: WatchPlayer?
    public var devices: [WatchDevice]
    /// False: the iPhone has not found the players yet.
    public var known: Bool
    /// Nil: an older iPhone app.
    public var privacy: WatchPrivacy?
    public var at: Date

    public init(
        player: WatchPlayer?, devices: [WatchDevice] = [], known: Bool = true, privacy: WatchPrivacy? = nil,
        at: Date
    ) {
        self.player = player
        self.devices = devices
        self.known = known
        self.privacy = privacy
        self.at = at
    }

    /// The arguments of `show` from Dart.
    public init?(dart m: [String: Any], at: Date) {
        let privacy = WatchPrivacy(m)
        if m["unknown"] as? Bool == true {
            self.init(player: nil, known: false, privacy: privacy, at: at)
            return
        }
        let devices = WatchDevice.list(m["devices"])
        if m["idle"] as? Bool == true {
            self.init(player: nil, devices: devices, privacy: privacy, at: at)
            return
        }
        guard let device = m["device"] as? String, let title = m["title"] as? String else { return nil }
        self.init(
            player: WatchPlayer(
                device: device,
                name: m["name"] as? String ?? "",
                title: title,
                subtitle: m["subtitle"] as? String,
                positionMs: m["posMs"] as? Int ?? 0,
                durationMs: m["durMs"] as? Int ?? 0,
                playing: m["playing"] as? Bool ?? false,
                rate: m["rate"] as? Double ?? 1,
                volume: m["volume"] as? Int ?? 100,
                hasNext: m["next"] as? Bool ?? false),
            devices: devices, privacy: privacy, at: at)
    }

    public init?(message m: [String: Any]) {
        guard let at = m["at"] as? Double else { return nil }
        self.init(dart: m, at: Date(timeIntervalSince1970: at))
    }

    public var message: [String: Any] {
        var m: [String: Any] = ["v": WatchWire.version, "at": at.timeIntervalSince1970]
        // No key instead of a null: only property-list types may go.
        if let privacy {
            m["keep"] = privacy.keep
            m["locked"] = privacy.locked
            if let scope = privacy.scope { m["scope"] = scope }
        }
        guard known else {
            m["unknown"] = true
            return m
        }
        m["devices"] = devices.map(\.message)
        guard let p = player else {
            m["idle"] = true
            return m
        }
        m["device"] = p.device
        m["name"] = p.name
        m["title"] = p.title
        if let subtitle = p.subtitle { m["subtitle"] = subtitle }
        m["posMs"] = p.positionMs
        m["durMs"] = p.durationMs
        m["playing"] = p.playing
        m["rate"] = p.rate
        m["volume"] = p.volume
        m["next"] = p.hasNext
        return m
    }
}

extension WatchState {
    /// Titles may not leave the app now. An older iPhone app does not say.
    public var hidden: Bool { privacy.map { $0.locked || !$0.keep } ?? true }

    /// EXT-003: worth a wake-up of the watch app: what its complication shows
    /// has changed. `left`: transfers the system still allows today; the last
    /// `reserve` of them are for hiding a title.
    public func wakes(after old: WatchState?, left: Int, reserve: Int = 5) -> Bool {
        guard left > 0 else { return false }
        // `old` is nil in a new process: the watch may show anything.
        if hidden { return old.map { !$0.hidden && $0.player != nil } ?? (privacy != nil) }
        let shown = old.flatMap { $0.hidden ? nil : $0 }
        // No scope is no news about the profile.
        if let scope = privacy?.scope, let was = shown?.privacy?.scope, shown?.player != nil, scope != was {
            return true
        }
        guard known, left > reserve else { return false }
        return player?.device != shown?.player?.device || player?.title != shown?.player?.title
            || player?.playing != shown?.player?.playing
    }
}

/// The keys of the watch: those of the Dynamic Island (`RemoteIsland.keyOf`).
public enum WatchKey: String, Sendable, CaseIterable {
    case play, pause, next, volumeUp, volumeDown
    case skipBack = "skip-back"
    case skipForward = "skip-forward"
}

/// What the watch asks.
public enum WatchRequest: Equatable, Sendable {
    /// What plays now?
    case refresh
    /// `times`: steps of the crown at once.
    case key(WatchKey, device: String, times: Int)
    /// Control this device; one that plays nothing takes the title.
    case select(device: String)

    case home
    case list(WatchList, offset: Int)
    /// A film, a show or an episode.
    case title(id: String)
    /// Season 0: the specials.
    case episodes(id: String, season: Int, offset: Int)
    case search(String)
    /// `max`: the bytes of the whole answer.
    case art([WatchArtAsk], shape: WatchShape, max: Int)
    case devices
    /// Play this film or episode there. `attempt` (`try` on the wire) is one
    /// tap: asked again with the same one, the title is not opened twice.
    case start(id: String, device: String, attempt: String)

    /// The bounds of `max`.
    public static let artBytes = 8000...45000
    /// Pictures of one request.
    public static let artItems = 4

    /// The method of the Dart channel.
    public var name: String {
        switch self {
        case .refresh: "refresh"
        case .key: "key"
        case .select: "select"
        case .home: "home"
        case .list: "list"
        case .title: "title"
        case .episodes: "episodes"
        case .search: "search"
        case .art: "art"
        case .devices: "devices"
        case .start: "start"
        }
    }

    public var arguments: [String: Any] {
        switch self {
        case .refresh, .home, .devices: [:]
        case let .key(key, device, times): ["key": key.rawValue, "device": device, "times": times]
        case let .select(device): ["device": device]
        case let .list(of, offset): ["of": of.rawValue, "offset": offset]
        case let .title(id): ["id": id]
        case let .episodes(id, season, offset): ["id": id, "season": season, "offset": offset]
        case let .search(text): ["q": text]
        case let .art(items, shape, max):
            ["items": items.map { ["id": $0.id, "key": $0.key] }, "shape": shape.rawValue, "max": max]
        case let .start(id, device, attempt): ["id": id, "device": device, "try": attempt]
        }
    }

    public var message: [String: Any] {
        arguments.merging(["v": WatchWire.version, "do": name]) { a, _ in a }
    }

    public init?(message m: [String: Any]) {
        let device = m["device"] as? String
        let id = (m["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let offset = m["offset"] as? Int ?? 0
        switch m["do"] as? String {
        case "refresh":
            self = .refresh
        case "key":
            guard let device, let key = WatchKey(rawValue: m["key"] as? String ?? "") else { return nil }
            self = .key(key, device: device, times: m["times"] as? Int ?? 1)
        case "select":
            guard let device else { return nil }
            self = .select(device: device)
        case "home":
            self = .home
        case "list":
            guard let of = WatchList(rawValue: m["of"] as? String ?? ""), offset >= 0 else { return nil }
            self = .list(of, offset: offset)
        case "title":
            guard let id else { return nil }
            self = .title(id: id)
        case "episodes":
            guard let id, let season = m["season"] as? Int, season >= 0, offset >= 0 else { return nil }
            self = .episodes(id: id, season: season, offset: offset)
        case "search":
            guard let q = WatchWire.query(m["q"] as? String ?? "") else { return nil }
            self = .search(q)
        case "art":
            let items = (m["items"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(WatchArtAsk.init) }
            guard !items.isEmpty, let shape = WatchShape(rawValue: m["shape"] as? String ?? "") else { return nil }
            let max = m["max"] as? Int ?? Self.artBytes.lowerBound
            self = .art(
                Array(items.prefix(Self.artItems)), shape: shape,
                max: min(Self.artBytes.upperBound, Swift.max(Self.artBytes.lowerBound, max)))
        case "devices":
            self = .devices
        case "start":
            guard let id, let device, let attempt = m["try"] as? String, (1...64).contains(attempt.count)
            else { return nil }
            self = .start(id: id, device: device, attempt: attempt)
        default:
            return nil
        }
    }

    /// Its answer says what plays.
    public var carriesState: Bool {
        switch self {
        case .refresh, .key, .select, .start: true
        default: false
        }
    }

    /// How long the iPhone waits for Dart to come up.
    public var dartStart: TimeInterval {
        switch self {
        case .refresh, .key, .select: 8
        default: 15
        }
    }
}

public struct WatchReply: Equatable, Sendable {
    /// Below 2: an iPhone app that knows no library.
    public var version: Int
    /// The device did it, or the page is there.
    public var ok: Bool
    public var no: WatchNo?
    /// With `refused`: for `WatchRefusal`.
    public var why: String?
    public var page: WatchPage?
    public var state: WatchState?

    public init(
        ok: Bool, no: WatchNo? = nil, why: String? = nil, page: WatchPage? = nil, state: WatchState? = nil
    ) {
        version = WatchWire.version
        self.ok = ok
        self.no = no
        self.why = why
        self.page = page
        self.state = state
    }

    public init(message m: [String: Any], to request: WatchRequest = .refresh) {
        version = m["v"] as? Int ?? 1
        let ok = m["ok"] as? Bool ?? false
        self.ok = ok
        no = ok ? nil : (m["no"] as? String).flatMap(WatchNo.init(rawValue:))
        why = m["why"] as? String
        page = ok ? (m["page"] as? [String: Any]).flatMap { WatchPage($0, for: request) } : nil
        state = (m["state"] as? [String: Any]).flatMap(WatchState.init(message:))
    }

    public var message: [String: Any] {
        var m: [String: Any] = ["v": version, "ok": ok]
        if let no { m["no"] = no.rawValue }
        if let why { m["why"] = why }
        if let page { m["page"] = page.message }
        if let state { m["state"] = state.message }
        return m
    }
}
