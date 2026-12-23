// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: our own engine first, libmpv for what it cannot open, behind
// one `PlayerEngine` for the player screen, Now Playing and the OSD.

import Foundation
import PACore

/// Plays with `first`; when it cannot open a file, the same request goes on
/// in another engine, from the same item and place and with the same speed,
/// volume and pause. The listener sees one file opening, not the failure.
///
/// The second engine stays until this one is closed.
public final class FallbackEngine: PlayerEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var engine: PlayerEngine
    private var makeFallback: (() throws -> PlayerEngine)?
    private var listener: EngineListener?
    private var request: OpenRequest?
    /// What the user asked for so far, for the second engine.
    private var playing = false
    private var startMs: UInt64 = 0
    private var rate: Double?
    private var volume: Double?
    private var repeatMode: RepeatMode?
    private var sidecars: [(uri: String, title: String?)] = []
    /// The current item opened: an error after that is not a file the
    /// engine cannot open.
    private var opened = false
    private var index: UInt32 = 0
    private var closed = false
    private let queue = DispatchQueue(label: "app.kinolune.player.fallback", qos: .userInitiated)

    /// `fallback` makes the second engine; it runs off the main thread, at
    /// most once.
    public init(first: PlayerEngine, fallback: @escaping () throws -> PlayerEngine) {
        engine = first
        makeFallback = fallback
    }

    /// The engine that plays now.
    public var current: PlayerEngine { lock.withLock { engine } }

    // MARK: Events

    /// Listens to one of the two engines.
    private final class Relay: EngineListener, @unchecked Sendable {
        weak var owner: FallbackEngine?
        let isFirst: Bool

        init(_ owner: FallbackEngine, isFirst: Bool) {
            self.owner = owner
            self.isFirst = isFirst
        }

        func onEvent(event: EngineEvent) { owner?.receive(event, fromFirst: isFirst) }
    }

    private func receive(_ event: EngineEvent, fromFirst: Bool) {
        lock.lock()
        // The first engine closes after the second one took over.
        if fromFirst, makeFallback == nil {
            lock.unlock()
            return
        }
        switch event {
        case let .loading(index):
            if index != self.index {
                startMs = 0
                sidecars = []
            }
            self.index = index
            opened = false
        case .loaded:
            opened = true
        case .error where fromFirst && !opened && !closed && request != nil:
            let make = makeFallback
            makeFallback = nil
            lock.unlock()
            // Not inside the engine's own report.
            queue.async { self.switchOver(make, after: event) }
            return
        default:
            break
        }
        let target = listener
        lock.unlock()
        target?.onEvent(event: event)
    }

    private func switchOver(_ make: (() throws -> PlayerEngine)?, after failure: EngineEvent) {
        let next: PlayerEngine
        do {
            guard let made = try make?() else { return }
            next = made
        } catch {
            // No second engine: the first failure is the answer.
            lock.withLock { listener }?.onEvent(event: failure)
            return
        }
        lock.lock()
        guard !closed, var request else {
            lock.unlock()
            try? next.closeEngine()
            return
        }
        let first = engine
        engine = next
        request.index = index
        request.startPositionMs = startMs
        request.play = playing
        let (rate, volume, repeatMode, sidecars) = (self.rate, self.volume, self.repeatMode, self.sidecars)
        lock.unlock()

        try? first.closeEngine()
        next.setListener(listener: Relay(self, isFirst: false))
        do {
            try next.openMedia(request: request)
        } catch {
            let reason = (error as? EngineError) ?? .Internal(details: "\(error)")
            lock.withLock { closed ? nil : listener }?.onEvent(event: .error(error: reason))
            return
        }
        if let rate { try? next.setRate(rate: rate) }
        if let volume { try? next.setVolume(volume: volume) }
        if let repeatMode { try? next.setRepeat(repeat: repeatMode) }
        for sidecar in sidecars { try? next.addExternalSubtitle(uri: sidecar.uri, title: sidecar.title) }
    }

    // MARK: PlayerEngine

    public func kind() -> EngineKind { current.kind() }
    public func state() -> EngineState { current.state() }
    public func stats() throws -> PlaybackStats { try current.stats() }

    public func setListener(listener: EngineListener?) {
        let (engine, isFirst) = lock.withLock {
            self.listener = listener
            return (self.engine, makeFallback != nil)
        }
        engine.setListener(listener: listener == nil ? nil : Relay(self, isFirst: isFirst))
    }

    public func openMedia(request: OpenRequest) throws {
        let engine = lock.withLock {
            self.request = request
            index = request.index
            startMs = request.startPositionMs
            playing = request.play
            opened = false
            sidecars = []
            return self.engine
        }
        try engine.openMedia(request: request)
    }

    public func play() throws { try remember { playing = true }.play() }
    public func pause() throws { try remember { playing = false }.pause() }
    public func seek(positionMs: UInt64) throws { try remember { startMs = positionMs }.seek(positionMs: positionMs) }
    public func setRate(rate: Double) throws { try remember { self.rate = rate }.setRate(rate: rate) }
    public func setVolume(volume: Double) throws { try remember { self.volume = volume }.setVolume(volume: volume) }

    public func setRepeat(repeat mode: RepeatMode) throws {
        try remember { repeatMode = mode }.setRepeat(repeat: mode)
    }

    public func jump(index: UInt32) throws { try current.jump(index: index) }
    public func setAudioTrack(id: String?) throws { try current.setAudioTrack(id: id) }
    public func setSubtitleTrack(id: String?) throws { try current.setSubtitleTrack(id: id) }

    public func addExternalSubtitle(uri: String, title: String?) throws {
        try remember { sidecars.append((uri, title)) }.addExternalSubtitle(uri: uri, title: title)
    }

    public func closeEngine() throws {
        let engine = lock.withLock {
            closed = true
            return self.engine
        }
        try engine.closeEngine()
    }

    /// Notes what the user asked for and gives the engine to pass it to.
    private func remember(_ note: () -> Void) -> PlayerEngine {
        lock.withLock {
            note()
            return engine
        }
    }
}
