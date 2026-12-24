// SPDX-License-Identifier: MPL-2.0
// EXT-002: WatchConnectivity on the watch. A message wakes the iPhone app;
// ios/Runner/WatchBridge.swift answers it.
import Foundation
import WatchConnectivity
import WatchRemoteKit

@MainActor
final class WatchLink: NSObject, PhoneLink {
    weak var remote: WatchRemote?
    private var activation: [CheckedContinuation<Void, Never>] = []

    var reachable: Bool {
        // Not known before the session is up: `ask` waits for it.
        WCSession.default.activationState != .activated || WCSession.default.isReachable
    }

    func activate() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func ask(_ request: WatchRequest) async -> WatchReply? {
        if WCSession.default.activationState != .activated {
            await withCheckedContinuation { activation.append($0) }
        }
        guard WCSession.default.isReachable else { return nil }
        let once = Once()
        return await withCheckedContinuation { done in
            // Its own limit is some minutes.
            DispatchQueue.main.asyncAfter(deadline: .now() + WatchWire.replyTimeout) {
                once.run { done.resume(returning: nil) }
            }
            WCSession.default.sendMessage(request.message) { message in
                once.run { done.resume(returning: WatchReply(message: message)) }
            } errorHandler: { _ in
                once.run { done.resume(returning: nil) }
            }
        }
    }

    private func activated(_ context: WatchState?) {
        let waiting = activation
        activation = []
        waiting.forEach { $0.resume() }
        if let context { remote?.received(context) }
    }

    /// The reply, the error or the time limit: whichever is first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func run(_ body: () -> Void) {
            lock.lock()
            let first = !done
            done = true
            lock.unlock()
            if first { body() }
        }
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith _: WCSessionActivationState, error _: Error?
    ) {
        let context = WatchState(message: session.receivedApplicationContext)
        Task { @MainActor in self.activated(context) }
    }

    nonisolated func sessionReachabilityDidChange(_: WCSession) {
        Task { @MainActor in await self.remote?.reachabilityChanged() }
    }

    nonisolated func session(_: WCSession, didReceiveMessage message: [String: Any]) {
        receive(message)
    }

    nonisolated func session(_: WCSession, didReceiveApplicationContext context: [String: Any]) {
        receive(context)
    }

    private nonisolated func receive(_ message: [String: Any]) {
        guard let state = WatchState(message: message) else { return }
        Task { @MainActor in self.remote?.received(state) }
    }
}
