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

    /// Replaces the queue with `paths` (files or URLs) and starts playing
    /// from the first, unless `play` is false.
    public func open(_ paths: [String], play: Bool = true) throws {
        core.update { $0 = Status(trackCount: paths.count) }
        try core.command(["set", "pause", play ? "no" : "yes"])
        try core.command(["playlist-clear"])
        for (index, path) in paths.enumerated() {
            try core.command(["loadfile", path, index == 0 ? "replace" : "append"])
        }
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

    init(_ raw: OpaquePointer) {
        self.raw = raw
    }

    func start() {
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
        change(&current)
        condition.broadcast()
        condition.unlock()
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
            update { if ok, position >= 0 { $0.currentIndex = Int(position) } }
        case MPV_EVENT_END_FILE:
            guard let data = event.data else { return }
            let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            if end.reason == MPV_END_FILE_REASON_EOF {
                update { $0.finishedTracks += 1 }
            } else if end.reason == MPV_END_FILE_REASON_ERROR {
                let message = AudioPlayer.describe(end.error)
                update { if $0.error == nil { $0.error = message } }
            }
        default:
            break
        }
    }
}
