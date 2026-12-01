// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: one engine listener for several consumers (OSD bridge,
// Now Playing, picture in picture).

import Foundation
import PACore

/// The listener of an engine that passes every event, with the state after
/// it, to all observers. The state is the fold of the events
/// (`engineStateApply`), so it equals the engine's own `state()` when the
/// hub is attached before the first command.
///
/// Observers run on the engine's thread, in the order they were added;
/// they may call the engine.
public final class EngineEventHub: EngineListener, @unchecked Sendable {
    public typealias Observer = (_ event: EngineEvent, _ state: EngineState) -> Void

    private let lock = NSLock()
    private var folded = engineStateDefault()
    private var observers: [(token: Int, observer: Observer)] = []
    private var nextToken = 0

    public init() {}

    /// The state after the last event.
    public var state: EngineState {
        lock.lock()
        defer { lock.unlock() }
        return folded
    }

    /// Adds an observer; keep the token to remove it.
    @discardableResult
    public func add(_ observer: @escaping Observer) -> Int {
        lock.lock()
        defer { lock.unlock() }
        nextToken += 1
        observers.append((nextToken, observer))
        return nextToken
    }

    public func remove(_ token: Int) {
        lock.lock()
        observers.removeAll { $0.token == token }
        lock.unlock()
    }

    public func onEvent(event: EngineEvent) {
        lock.lock()
        folded = engineStateApply(state: folded, event: event)
        let state = folded
        let current = observers
        lock.unlock()
        for entry in current {
            entry.observer(event, state)
        }
    }
}
