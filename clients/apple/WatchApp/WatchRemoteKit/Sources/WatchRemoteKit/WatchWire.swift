// SPDX-License-Identifier: MPL-2.0
// EXT-002: what the watch and the iPhone say to each other over
// WatchConnectivity: dictionaries of property-list types. This one file is
// compiled into the watch app (WatchRemoteKit) and into the iPhone app
// (Runner), so the two cannot disagree; the fields are those of
// clients/flutter/app/lib/remote/watch_remote.dart.
import Foundation

public enum WatchWire {
    public static let version = 1
    /// The longest an iPhone may take: its app starts, finds the family
    /// again and the TV opens a title.
    public static let replyTimeout: TimeInterval = 25
}

/// A device the title plays on or could play on.
public struct WatchDevice: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case phone, tablet, tv, desktop }

    public var id: String
    public var name: String
    public var kind: Kind
    public var plays: Bool

    public init(id: String, name: String, kind: Kind, plays: Bool) {
        self.id = id
        self.name = name
        self.kind = kind
        self.plays = plays
    }

    init?(_ m: [String: Any]) {
        guard let id = m["id"] as? String, let name = m["name"] as? String else { return nil }
        self.init(
            id: id, name: name, kind: Kind(rawValue: m["kind"] as? String ?? "") ?? .tv,
            plays: m["plays"] as? Bool ?? false)
    }

    var message: [String: Any] { ["id": id, "name": name, "kind": kind.rawValue, "plays": plays] }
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
    /// Nil: nothing plays.
    public var player: WatchPlayer?
    public var devices: [WatchDevice]
    public var at: Date

    public init(player: WatchPlayer?, devices: [WatchDevice] = [], at: Date) {
        self.player = player
        self.devices = devices
        self.at = at
    }

    /// The arguments of `show` from Dart.
    public init?(dart m: [String: Any], at: Date) {
        if m["idle"] as? Bool == true {
            self.init(player: nil, at: at)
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
            devices: (m["devices"] as? [[String: Any]] ?? []).compactMap(WatchDevice.init),
            at: at)
    }

    public init?(message m: [String: Any]) {
        guard let at = m["at"] as? Double else { return nil }
        self.init(dart: m, at: Date(timeIntervalSince1970: at))
    }

    public var message: [String: Any] {
        var m: [String: Any] = ["v": WatchWire.version, "at": at.timeIntervalSince1970]
        guard let p = player else {
            m["idle"] = true
            return m
        }
        m["device"] = p.device
        m["name"] = p.name
        m["title"] = p.title
        // No key instead of a null: only property-list types may go.
        if let subtitle = p.subtitle { m["subtitle"] = subtitle }
        m["posMs"] = p.positionMs
        m["durMs"] = p.durationMs
        m["playing"] = p.playing
        m["rate"] = p.rate
        m["volume"] = p.volume
        m["next"] = p.hasNext
        m["devices"] = devices.map(\.message)
        return m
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

    /// The method of the Dart channel.
    public var name: String {
        switch self {
        case .refresh: "refresh"
        case .key: "key"
        case .select: "select"
        }
    }

    public var arguments: [String: Any] {
        switch self {
        case .refresh: [:]
        case let .key(key, device, times): ["key": key.rawValue, "device": device, "times": times]
        case let .select(device): ["device": device]
        }
    }

    public var message: [String: Any] {
        arguments.merging(["v": WatchWire.version, "do": name]) { a, _ in a }
    }

    public init?(message m: [String: Any]) {
        let device = m["device"] as? String
        switch m["do"] as? String {
        case "refresh":
            self = .refresh
        case "key":
            guard let device, let key = WatchKey(rawValue: m["key"] as? String ?? "") else { return nil }
            self = .key(key, device: device, times: m["times"] as? Int ?? 1)
        case "select":
            guard let device else { return nil }
            self = .select(device: device)
        default:
            return nil
        }
    }
}

public struct WatchReply: Equatable, Sendable {
    /// The device did it.
    public var ok: Bool
    public var state: WatchState?

    public init(ok: Bool, state: WatchState?) {
        self.ok = ok
        self.state = state
    }

    public init(message m: [String: Any]) {
        ok = m["ok"] as? Bool ?? false
        state = (m["state"] as? [String: Any]).flatMap(WatchState.init(message:))
    }

    public var message: [String: Any] {
        var m: [String: Any] = ["v": WatchWire.version, "ok": ok]
        if let state { m["state"] = state.message }
        return m
    }
}
