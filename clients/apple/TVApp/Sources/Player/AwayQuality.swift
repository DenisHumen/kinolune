// SPDX-License-Identifier: MPL-2.0
// SUB-053: which quality a film of the own server gets away from home, after
// `QualityGovernor` of the Flutter app. The rule alone: the seconds are passed
// in, ``PlayerModel`` asks once a second and carries the answer out.
//
// It only steps down, after a real stop or when the way is known to be too
// narrow. The next film starts with the file again.
import Foundation
import PACore

struct AwayQuality {
    /// The qualities the server makes, best first, kbit/s.
    static let steps: [UInt32] = [8000, 4000, 2000, 1200, 700]
    /// After opening and seeking the player waits for data in any case.
    static let settle: TimeInterval = 8
    /// Waiting this long for data is a stop, not a hiccup.
    static let stall: TimeInterval = 4
    /// This many short stops within ``window`` are one long one.
    static let shortStops = 3
    static let window: TimeInterval = 60
    /// A server that made no lower quality is not asked again for this long.
    static let refusal: TimeInterval = 300
    /// The part of the connection a film may take.
    static let share = 0.8

    /// Bit rate of the file; nil: unknown.
    let fileKbps: UInt32?
    /// What plays; nil: the file as it is.
    private(set) var kbps: UInt32?

    private var since: TimeInterval?
    private var waiting: TimeInterval?
    private var stops: [TimeInterval] = []
    private var wasBuffering = false
    private var refusedUntil: TimeInterval?

    init(fileKbps: UInt32?) { self.fileKbps = fileKbps }

    /// The quality to begin with; nil: the file as it is.
    func first(_ link: AwayLink) -> UInt32? {
        guard link.away, let limit = Self.limit(link) else { return nil }
        if let fileKbps {
            if Double(fileKbps) <= limit { return nil }
        } else if !link.relayed {
            return nil
        }
        return Self.best(of: smaller, within: limit)
    }

    /// The film plays at `kbps` (nil: the file) since `at`.
    mutating func opened(kbps: UInt32?, at: TimeInterval) {
        self.kbps = kbps
        moved(at: at)
    }

    /// Opened or moved to another place: the player waits for data again.
    mutating func moved(at: TimeInterval) {
        since = at
        waiting = nil
        stops = []
        wasBuffering = false
    }

    /// The server makes no other quality now: what plays goes on.
    mutating func refused(at: TimeInterval) {
        refusedUntil = at + Self.refusal
        moved(at: at)
    }

    /// One look a second. `playing`: the person wants it to play. Returns the
    /// lower quality to change to.
    mutating func sample(at: TimeInterval, playing: Bool, buffering: Bool, link: AwayLink) -> UInt32? {
        let since = since ?? at
        self.since = since
        guard link.away, playing, at - since >= Self.settle else {
            waiting = nil
            wasBuffering = buffering
            return nil
        }
        guard buffering else {
            waiting = nil
            wasBuffering = false
            return nil
        }
        if !wasBuffering { stops.append(at) }
        wasBuffering = true
        let from = waiting ?? at
        waiting = from
        stops.removeAll { at - $0 > Self.window }
        guard at - from >= Self.stall || stops.count >= Self.shortStops else { return nil }
        if let refusedUntil, at < refusedUntil { return nil }
        return lower(link)
    }

    /// Nothing is gained by making a small file bigger.
    private var smaller: [UInt32] {
        Self.steps.filter { step in fileKbps.map { step < $0 } ?? true }
    }

    private func lower(_ link: AwayLink) -> UInt32? {
        guard let kbps else { return first(link) ?? smaller.first }
        let under = smaller.filter { $0 < kbps }
        guard let next = under.first else { return nil }
        guard let limit = Self.limit(link), limit < Double(next) else { return next }
        return Self.best(of: under, within: limit)
    }

    private static func best(of steps: [UInt32], within limit: Double) -> UInt32? {
        steps.first { Double($0) <= limit } ?? steps.last
    }

    /// What the way carries, kbit/s; nil: unknown.
    private static func limit(_ link: AwayLink) -> Double? {
        let cap = link.relayed ? link.capKbps.map(Double.init) : nil
        let speed = link.linkKbps.map { Double($0) * share }
        return [cap, speed].compactMap { $0 }.min()
    }
}
