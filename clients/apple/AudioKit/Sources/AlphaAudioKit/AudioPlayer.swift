// SPDX-License-Identifier: MPL-2.0
// MUS-016: libmpv in audio mode (our LGPL-2.1 build, MPVLGPL) for music.

import Foundation
import Libmpv

/// Errors of `AudioPlayer`.
public enum AudioPlayerError: Error, Equatable, CustomStringConvertible {
    case create
    case mpv(String, String)

    public var description: String {
        switch self {
        case .create: return "mpv_create failed"
        case let .mpv(what, error): return "\(what): \(error)"
        }
    }
}

/// A music player on one libmpv core in audio mode: no video output, the
/// queue is mpv's own playlist, so `gapless-audio` keeps one audio output
/// session for the whole album and `prefetch-playlist` decodes the next
/// track ahead of time (variant A of research 02 §5.2).
///
/// Unlike `MPVEngine` of AlphaPlayerKit (one file at a time, the playlist
/// kept outside mpv), this needs mpv's playlist: gapless joins only work
/// between mpv playlist entries.
///
/// Thread-safe: libmpv's client API is, and the state here is behind a lock.
/// Events are read on a private thread.
public final class AudioPlayer: @unchecked Sendable {
    /// What the player has done so far with the current queue.
    public struct Status: Equatable, Sendable {
        /// Tracks in the queue given to `open`.
        public var trackCount = 0
        /// Tracks played to their end.
        public var finishedTracks = 0
        /// Index of the track that started last.
        public var currentIndex: Int?
        /// First playback error (a file that could not be opened or decoded).
        public var error: String?
        /// Tracks that could not be played (mpv goes on with the next one).
        public var failedTracks = 0
        /// The last track of the queue is over (or could not be played).
        public var ended = false
        /// Counts the calls of `open`: which queue the rest is about.
        public var queue = 0
        /// The track the position is about is open (TV-013).
        public var loaded = false
        public var paused = false
        /// Waiting for data of the source.
        public var buffering = false
        public var positionMs: Int64 = 0
        /// 0 if unknown.
        public var durationMs: Int64 = 0

        public init() {}

        /// The status of the next queue.
        init(after last: Status) { queue = last.queue + 1 }

        /// The current track is the last of the queue.
        var isLast: Bool { currentIndex == trackCount - 1 }

        public var isFinished: Bool { trackCount > 0 && finishedTracks >= trackCount }
    }

    /// Options for every music core, set before `mpv_initialize`.
    static let baseOptions: [(String, String)] = [
        ("config", "no"),
        ("terminal", "no"),
        ("input-default-bindings", "no"),
        ("vid", "no"),
        ("vo", "null"),
        ("audio-display", "no"),
        ("idle", "yes"),
        ("keep-open", "no"),
    ]

    /// Steps of `positionMs` reported to `onStatus`.
    static let positionStepMs: Int64 = 200

    private let core: Core
    private let profileLock = NSLock()
    private var currentProfile = AudioProfile()

    /// The profile set last with `init` or `apply`.
    public var profile: AudioProfile {
        profileLock.lock()
        defer { profileLock.unlock() }
        return currentProfile
    }

    /// Creates the core. `options` are extra mpv options set before
    /// initialisation (`ao`, `audio-device`; the tests use `ao=pcm`).
    public init(options: [String: String] = [:], profile: AudioProfile = AudioProfile()) throws {
        guard let raw = mpv_create() else { throw AudioPlayerError.create }
        for (name, value) in Self.baseOptions {
            mpv_set_option_string(raw, name, value)
        }
        for (name, value) in options.sorted(by: { $0.key < $1.key }) {
            let code = mpv_set_option_string(raw, name, value)
            if code < 0 {
                mpv_terminate_destroy(raw)
                throw AudioPlayerError.mpv("option \(name)=\(value)", Self.describe(code))
            }
        }
        let code = mpv_initialize(raw)
        if code < 0 {
            mpv_terminate_destroy(raw)
            throw AudioPlayerError.mpv("mpv_initialize", Self.describe(code))
        }
        core = Core(raw)
        do {
            try apply(profile)
        } catch {
            core.close()
            throw error
        }
        core.start()
    }

    deinit {
        core.close()
    }

    static func describe(_ code: Int32) -> String {
        String(cString: mpv_error_string(code))
    }

    /// Sets the profile; takes effect on the playing queue too.
    public func apply(_ profile: AudioProfile) throws {
        for (name, value) in profile.mpvProperties.sorted(by: { $0.key < $1.key }) {
            let code = mpv_set_property_string(core.raw, name, value)
            if code < 0 {
                throw AudioPlayerError.mpv("property \(name)=\(value)", Self.describe(code))
            }
        }
        profileLock.lock()
        currentProfile = profile
        profileLock.unlock()
    }

    /// Called after a change of `status`, on a private thread. The position
    /// is reported in steps of 200 ms.
    public var onStatus: (@Sendable (Status) -> Void)? {
        get { core.listener }
        set { core.listener = newValue }
    }

    /// Replaces the queue with `paths` (files or URLs) and starts playing
    /// from `index` (the first) at `startMs`, unless `play` is false.
    public func open(_ paths: [String], index: Int = 0, startMs: Int64 = 0, play: Bool = true) throws {
        core.update {
            $0 = Status(after: $0)
            $0.trackCount = paths.count
            $0.paused = !play
            $0.positionMs = startMs
        }
        try core.command(["set", "pause", play ? "no" : "yes"])
        // Only the first file opened starts inside: `handle` resets it.
        try core.command(["set", "start", startMs > 0 ? AudioProfile.seconds(startMs) : "none"])
        guard index > 0, index < paths.count else {
            try core.command(["playlist-clear"])
            for (index, path) in paths.enumerated() {
                try core.command(["loadfile", path, index == 0 ? "replace" : "append"])
            }
            return
        }
        try core.command(["stop"])
        for path in paths {
            try core.command(["loadfile", path, "append"])
        }
        try core.command(["playlist-play-index", String(index)])
    }

    /// Keeps the current track playing and replaces the rest of the queue:
    /// the current track becomes the first one, `paths` follow it.
    public func replaceUpcoming(_ paths: [String]) throws {
        // Clears everything but the current file.
        try core.command(["playlist-clear"])
        for path in paths {
            try core.command(["loadfile", path, "append"])
        }
        core.update {
            $0.trackCount = paths.count + 1
            $0.finishedTracks = 0
            if $0.currentIndex != nil { $0.currentIndex = 0 }
        }
    }

    /// Plays the track at `index` of the queue from its start.
    public func jump(to index: Int) throws {
        try core.command(["playlist-play-index", String(index)])
    }

    public func seek(toMs positionMs: Int64) throws {
        try core.command(["seek", AudioProfile.seconds(max(0, positionMs)), "absolute+exact"])
    }

    /// Repeats the current track until it is turned off.
    public func setRepeatOne(_ on: Bool) throws {
        try core.command(["set", "loop-file", on ? "inf" : "no"])
    }

    /// Stops and empties the queue; the audio output is closed.
    public func stop() throws {
        core.update {
            $0 = Status(after: $0)
            $0.paused = true
        }
        try core.command(["stop"])
    }

    public func pause() throws { try core.command(["set", "pause", "yes"]) }

    public func resume() throws { try core.command(["set", "pause", "no"]) }

    public var status: Status { core.status }

    /// Blocks until the queue has played to its end, an error happened or
    /// `timeout` passed; returns the status at that moment.
    @discardableResult
    public func waitUntilFinished(timeout: TimeInterval) -> Status {
        core.waitUntilFinished(timeout: timeout)
    }

    /// Stops playback, closes the audio output (an `ao=pcm` file is complete
    /// after this) and frees the core. Idempotent; later calls do nothing.
    public func close() {
        core.close()
    }
}

/// The mpv core and the state its events build. A separate object so the
/// event thread never refers to a deinitialising `AudioPlayer`.
private final class Core: @unchecked Sendable {
    let raw: OpaquePointer
    private let condition = NSCondition()
    private var current = AudioPlayer.Status()
    private var started = false
    private var closing = false
    private var closed = false
    private var eventThreadDone = false
    private var onStatus: (@Sendable (AudioPlayer.Status) -> Void)?

    /// Properties reported by events; the id is the index.
    private static let observed: [(String, mpv_format)] = [
        ("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE),
        ("pause", MPV_FORMAT_FLAG), ("paused-for-cache", MPV_FORMAT_FLAG),
    ]

    var listener: (@Sendable (AudioPlayer.Status) -> Void)? {
        get {
            condition.lock()
            defer { condition.unlock() }
            return onStatus
        }
        set {
            condition.lock()
            onStatus = newValue
            condition.unlock()
        }
    }

    init(_ raw: OpaquePointer) {
        self.raw = raw
    }

    func start() {
        for (id, property) in Self.observed.enumerated() {
            mpv_observe_property(raw, UInt64(id), property.0, property.1)
        }
        condition.lock()
        started = true
        condition.unlock()
        let thread = Thread { self.eventLoop() }
        thread.name = "dev.projectalpha.audio.mpv-events"
        thread.start()
    }

    var status: AudioPlayer.Status {
        condition.lock()
        defer { condition.unlock() }
        return current
    }

    func update(_ change: (inout AudioPlayer.Status) -> Void) {
        condition.lock()
        let before = current
        change(&current)
        let after = current
        let listener = after == before ? nil : onStatus
        condition.broadcast()
        condition.unlock()
        listener?(after)
    }

    func waitUntilFinished(timeout: TimeInterval) -> AudioPlayer.Status {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while !current.isFinished, current.error == nil, !closed {
            if !condition.wait(until: deadline) { break }
        }
        return current
    }

    func command(_ args: [String]) throws {
        condition.lock()
        let isClosed = closing
        condition.unlock()
        if isClosed { throw AudioPlayerError.mpv(args.joined(separator: " "), "player closed") }
        var cArgs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
        cArgs.append(nil)
        defer {
            for pointer in cArgs {
                free(UnsafeMutablePointer(mutating: pointer))
            }
        }
        let code = cArgs.withUnsafeMutableBufferPointer { mpv_command(raw, $0.baseAddress) }
        if code < 0 {
            throw AudioPlayerError.mpv(args.joined(separator: " "), AudioPlayer.describe(code))
        }
    }

    func close() {
        condition.lock()
        if closing {
            condition.unlock()
            return
        }
        closing = true
        let waitForThread = started
        condition.unlock()
        if waitForThread {
            mpv_wakeup(raw)
            condition.lock()
            while !eventThreadDone {
                condition.wait()
            }
            condition.unlock()
        }
        // No mpv_wait_event runs any more: destroying is allowed now.
        mpv_terminate_destroy(raw)
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }

    private func eventLoop() {
        while true {
            condition.lock()
            let stop = closing
            condition.unlock()
            if stop { break }
            guard let event = mpv_wait_event(raw, 1)?.pointee else { continue }
            handle(event)
        }
        condition.lock()
        eventThreadDone = true
        condition.broadcast()
        condition.unlock()
    }

    private func handle(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_START_FILE:
            var position: Int64 = -1
            let ok = mpv_get_property(raw, "playlist-pos", MPV_FORMAT_INT64, &position) >= 0
            update {
                if ok, position >= 0 { $0.currentIndex = Int(position) }
                if $0.loaded { $0.positionMs = 0 }
                $0.loaded = false
                $0.ended = false
                $0.durationMs = 0
            }
        case MPV_EVENT_FILE_LOADED:
            mpv_set_property_string(raw, "start", "none")
            update { $0.loaded = true }
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let data = event.data else { return }
            changed(data.assumingMemoryBound(to: mpv_event_property.self).pointee)
        case MPV_EVENT_END_FILE:
            guard let data = event.data else { return }
            let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            if end.reason == MPV_END_FILE_REASON_EOF {
                update {
                    $0.finishedTracks += 1
                    $0.ended = $0.isLast
                }
            } else if end.reason == MPV_END_FILE_REASON_ERROR {
                let message = AudioPlayer.describe(end.error)
                update {
                    if $0.error == nil { $0.error = message }
                    $0.failedTracks += 1
                    $0.ended = $0.isLast
                }
            }
        default:
            break
        }
    }

    private func changed(_ property: mpv_event_property) {
        guard let data = property.data else { return }
        func milliseconds() -> Int64 {
            let seconds = data.assumingMemoryBound(to: Double.self).pointee
            return seconds.isFinite ? Int64(max(0, seconds) * 1000) : 0
        }
        func flag() -> Bool { data.assumingMemoryBound(to: Int32.self).pointee != 0 }
        switch String(cString: property.name) {
        case "time-pos":
            let now = milliseconds()
            update {
                // Reports of the file before are dropped.
                guard $0.loaded, abs($0.positionMs - now) >= AudioPlayer.positionStepMs else { return }
                $0.positionMs = now
            }
        case "duration":
            let total = milliseconds()
            update { $0.durationMs = total }
        case "pause":
            let paused = flag()
            update { $0.paused = paused }
        case "paused-for-cache":
            let waiting = flag()
            update { $0.buffering = waiting }
        default:
            break
        }
    }
}
