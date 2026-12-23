// SPDX-License-Identifier: MPL-2.0
// EXT-003: «now playing» on the watch face and in the Smart Stack. The app
// writes one small record into the App Group, the widget only reads it. All
// that a face will show later is known when it is drawn: an old title goes
// away by itself, nobody has to wake the app for that.
import Foundation

/// What plays, as far as a face shows it.
public struct WatchNow: Codable, Equatable, Sendable {
    public var title: String
    public var device: String
    public var playing: Bool
    public var rate: Double
    public var positionMs: Int
    /// 0 if unknown.
    public var durationMs: Int

    public init(
        title: String, device: String, playing: Bool = true, rate: Double = 1, positionMs: Int = 0,
        durationMs: Int = 0
    ) {
        self.title = title
        self.device = device
        self.playing = playing
        self.rate = rate
        self.positionMs = positionMs
        self.durationMs = durationMs
    }

    /// Of the film on a clock; a player that says 0 runs as usual.
    fileprivate var speed: Double { rate > 0 ? rate : 1 }

    fileprivate func began(_ at: Date) -> Date { at.addingTimeInterval(-Double(positionMs) / 1000 / speed) }
}

public struct WatchNowRecord: Codable, Equatable, Sendable {
    public static let version = 1

    public var v = WatchNowRecord.version
    /// When the iPhone learned it. States are ordered by it.
    public var at: Date
    /// When it was last confirmed: the iPhone does not repeat the same state.
    public var seen: Date
    /// Nil: nothing plays, or it is hidden. The file does not tell which.
    public var now: WatchNow?
    /// Whose it is: `WatchPrivacy.scope`.
    public var scope: String?

    init(at: Date, seen: Date, now: WatchNow? = nil, scope: String? = nil) {
        self.at = at
        self.seen = seen
        self.now = now
        self.scope = scope
    }

    /// Nil: the state changes nothing (a player that is not known yet).
    public init?(_ state: WatchState, seen: Date, after old: WatchNowRecord?) {
        // No scope is no news about the profile.
        let scope = state.privacy?.scope ?? old?.scope
        if !state.hidden, !state.known, old == nil || old?.scope == scope { return nil }
        self.init(at: state.at, seen: seen, scope: scope)
        guard !state.hidden, state.known, let player = state.player else { return }
        now = WatchNow(
            title: player.title, device: player.name, playing: player.playing, rate: player.rate,
            positionMs: player.positionMs, durationMs: player.durationMs)
    }

    /// A clock of the iPhone that is ahead does not move the film.
    private var base: Date { min(at, seen) }

    /// A face drawn from `old` is wrong now. The clock of the film runs by
    /// itself, a jump does not.
    func looksOther(than old: WatchNowRecord?) -> Bool {
        guard let mine = now, let last = old, let was = last.now else { return now != nil || old?.now != nil }
        if mine.title != was.title || mine.device != was.device || mine.playing != was.playing
            || mine.durationMs != was.durationMs || mine.rate != was.rate { return true }
        let moved = mine.playing
            ? mine.began(base).timeIntervalSince(was.began(last.base))
            : Double(mine.positionMs - was.positionMs) / 1000
        return abs(moved) > 10
    }
}

public enum WatchNowFace: Equatable, Sendable {
    /// The range is the film on the clock; nil if its length is unknown.
    case playing(WatchNow, ClosedRange<Date>?)
    case paused(WatchNow)
    /// Not heard of for a while: no sign and no progress.
    case title(WatchNow)
    /// Nothing plays, hidden, unknown or too old: all the same on purpose.
    case remote
}

extension WatchNowRecord {
    /// Heard of within this time: what it says is so.
    static let fresh: TimeInterval = 15 * 60
    static let pause: TimeInterval = 2 * 3600
    static let unknownLength: TimeInterval = 2 * 3600
    static let longest: TimeInterval = 4 * 3600

    /// From `date` on; the first one is for `date` itself.
    public func faces(from date: Date) -> [(date: Date, face: WatchNowFace)] {
        guard let now else { return [(date, .remote)] }
        guard now.playing else {
            let end = seen.addingTimeInterval(Self.pause)
            return date < end ? [(date, .paused(now)), (end, .remote)] : [(date, .remote)]
        }
        let began = now.began(base)
        let film = now.durationMs > 0
            ? began...began.addingTimeInterval(Double(now.durationMs) / 1000 / now.speed) : nil
        let end = film.map { min($0.upperBound, seen.addingTimeInterval(Self.longest)) }
            ?? seen.addingTimeInterval(Self.unknownLength)
        guard date < end else { return [(date, .remote)] }
        let silent = seen.addingTimeInterval(Self.fresh)
        var faces: [(date: Date, face: WatchNowFace)] = []
        if date < silent {
            faces.append((date, .playing(now, film)))
            if silent < end { faces.append((silent, .title(now))) }
        } else {
            faces.append((date, .title(now)))
        }
        faces.append((end, .remote))
        return faces
    }
}

/// The file both sides know.
@MainActor
public final class WatchNowStore {
    public nonisolated static let group = "group.app.kinolune.watch"
    public nonisolated static let file = "now.json"
    /// The widget (Widget/NowWidget.swift).
    public nonisolated static let kind = "now"
    /// An unchanged film is confirmed at most this often.
    static let confirmEvery: TimeInterval = 5 * 60
    /// A record further ahead than this was written before the clock was set
    /// back: it does not hold newer states off.
    static let ahead: TimeInterval = 5 * 60

    private let directory: URL
    /// The widget has to be drawn again.
    private let changed: @MainActor () -> Void
    private var record: WatchNowRecord?
    /// `seen` of what the widget has drawn last.
    private var drawn: Date

    /// Nil without the App Group (an unsigned build): the widget stays neutral.
    public nonisolated static var shared: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    public init(directory: URL, changed: @escaping @MainActor () -> Void = {}) {
        self.directory = directory
        self.changed = changed
        record = Self.read(directory)
        drawn = record?.seen ?? .distantPast
    }

    /// A state older than the one that is kept is dropped: the ways to the
    /// watch overtake each other. `confirmed`: an answer the iPhone gave just
    /// now, not something that lay in a queue.
    public func take(_ state: WatchState, confirmed: Bool, now: Date) {
        if let record, state.at < record.at, record.at <= now + Self.ahead { return }
        let seen = confirmed ? now : min(state.at, now)
        guard var new = WatchNowRecord(state, seen: seen, after: record) else { return }
        let other = new.looksOther(than: record)
        if !other, let record { new.seen = min(now, max(new.seen, record.seen)) }
        put(new, redraw: other)
    }

    /// The iPhone said «locked» without a state.
    public func hide(now: Date) {
        let new = WatchNowRecord(at: now, seen: now, scope: record?.scope)
        put(new, redraw: new.looksOther(than: record))
    }

    private func put(_ new: WatchNowRecord, redraw: Bool) {
        guard new != record else { return }
        // What a face shows later depends on `seen`: a film that goes on for
        // long is drawn again now and then.
        let later = new.now != nil && new.seen.timeIntervalSince(drawn) >= Self.confirmEvery
        if !redraw, !later, new.at == record?.at, new.scope == record?.scope { return }
        record = new
        write(new)
        guard redraw || later else { return }
        drawn = new.seen
        changed()
    }

    private func write(_ record: WatchNowRecord) {
        let url = directory.appendingPathComponent(Self.file)
        var options: Data.WritingOptions = .atomic
        #if os(watchOS)
        // A face is drawn on a locked watch too.
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        do {
            try JSONEncoder().encode(record).write(to: url, options: options)
        } catch {
            // Rather nothing than a title that had to go.
            try? FileManager.default.removeItem(at: url)
        }
    }

    public nonisolated static func read(_ directory: URL) -> WatchNowRecord? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)),
              let record = try? JSONDecoder().decode(WatchNowRecord.self, from: data),
              record.v == WatchNowRecord.version
        else { return nil }
        return record
    }
}
