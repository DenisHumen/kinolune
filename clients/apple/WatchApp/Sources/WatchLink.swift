// SPDX-License-Identifier: MPL-2.0
// EXT-002: WatchConnectivity on the watch. A message wakes the iPhone app;
// ios/Runner/WatchBridge.swift answers it. What the iPhone sends by itself
// goes to WatchLibrary (EXT-005), which reads the privacy first and hands the
// player to WatchRemote.
import Foundation
import WatchConnectivity
import WatchRemoteKit

@MainActor
final class WatchLink: NSObject, PhoneLink {
    weak var library: WatchLibrary?
    private var activation: [CheckedContinuation<Void, Never>] = []

    var reachable: Bool {
        // Not known before the session is up: `ask` waits for it.
        WCSession.default.activationState != .activated || WCSession.default.isReachable
    }

    func activate() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func ask(_ request: WatchRequest, limit: TimeInterval) async -> PhoneAnswer {
        if WCSession.default.activationState != .activated {
            await withCheckedContinuation { activation.append($0) }
        }
        guard WCSession.default.isReachable else { return .unreachable }
        let once = Once()
        return await withCheckedContinuation { done in
            // Its own limit is some minutes.
            DispatchQueue.main.asyncAfter(deadline: .now() + limit) {
                once.run { done.resume(returning: .timedOut) }
            }
            WCSession.default.sendMessage(request.message) { message in
                once.run { done.resume(returning: .reply(WatchReply(message: message, to: request))) }
            } errorHandler: { error in
                let answer = Self.answer(to: error)
                once.run { done.resume(returning: answer) }
            }
        }
    }

    /// The system woke the app for what the iPhone sent (EXT-003): until it is
    /// handed on, or the time is over.
    func drained(within limit: TimeInterval = 5) async {
        let end = Date().addingTimeInterval(limit)
        while Date() < end, WCSession.default.activationState != .activated || WCSession.default.hasContentPending {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // The last one is on its way to the main actor.
        try? await Task.sleep(for: .milliseconds(200))
    }

    private nonisolated static func answer(to error: Error) -> PhoneAnswer {
        let code = (error as NSError).code
        switch WCError.Code(rawValue: code) {
        case .notReachable, .deviceNotPaired, .companionAppNotInstalled: return .unreachable
        case .messageReplyTimedOut: return .timedOut
        // The iPhone went away while it was asked.
        default: return WCSession.default.isReachable ? .failed(code) : .unreachable
        }
    }

    private func activated(_ context: WatchState?) {
        // Before the requests that wait: the context may forbid what is kept.
        library?.activated(context)
        let waiting = activation
        activation = []
        waiting.forEach { $0.resume() }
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
        Task { @MainActor in await self.library?.reachabilityChanged() }
    }

    nonisolated func session(_: WCSession, didReceiveMessage message: [String: Any]) {
        receive(message)
    }

    nonisolated func session(_: WCSession, didReceiveApplicationContext context: [String: Any]) {
        receive(context)
    }

    /// For the watch face (EXT-003): it wakes this app.
    nonisolated func session(_: WCSession, didReceiveUserInfo info: [String: Any]) {
        receive(info)
    }

    private nonisolated func receive(_ message: [String: Any]) {
        guard let state = WatchState(message: message) else { return }
        Task { @MainActor in self.library?.received(state) }
    }
}
