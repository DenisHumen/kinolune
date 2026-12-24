// SPDX-License-Identifier: MPL-2.0
// EXT-002 (ADR-NNNN «watch remote»): the Apple Watch app on the channel
// `app.kinolune/watch_remote` (lib/remote/watch_remote.dart). It only
// carries: what plays goes to the watch, a request of the watch goes to
// Dart, and the process stays awake until Dart answered. The words of both
// sides are in clients/apple/WatchApp/WatchRemoteKit (WatchWire.swift).
import Flutter
import UIKit
import WatchConnectivity

/// Main thread only, but for the calls of WCSessionDelegate.
final class WatchBridge: NSObject {
  static let shared = WatchBridge()

  /// The watch waits longer (WatchWire.replyTimeout).
  private static let dartStart: TimeInterval = 8

  private var channel: FlutterMethodChannel?
  /// Dart listens; it calls `ready` once the family is known.
  private var dartListens = false
  private var waiting: [UUID: () -> Void] = [:]
  private var last: WatchState?

  /// Before the app finished launching: a message waits for the delegate.
  func start() {
    guard WCSession.isSupported() else { return }
    WCSession.default.delegate = self
    WCSession.default.activate()
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    // A new engine runs a new isolate: it is not ready yet.
    dartListens = false
    let channel = FlutterMethodChannel(
      name: "app.kinolune/watch_remote", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "ready":
        self?.ready()
        result(nil)
      case "show":
        self?.show(call.arguments as? [String: Any] ?? [:])
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  private func ready() {
    dartListens = true
    let calls = waiting.values
    waiting.removeAll()
    calls.forEach { $0() }
  }

  private func show(_ args: [String: Any]) {
    guard let state = WatchState(dart: args, at: Date()) else { return }
    last = state
    let session = WCSession.default
    guard WCSession.isSupported(), session.activationState == .activated,
      session.isPaired, session.isWatchAppInstalled
    else { return }
    // The watch app in front hears it at once; the context is what it finds
    // when it opens later.
    if session.isReachable {
      session.sendMessage(state.message, replyHandler: nil, errorHandler: nil)
    }
    do {
      try session.updateApplicationContext(state.message)
    } catch {
      NSLog("Watch: state not sent: %@", "\(error)")
    }
  }

  private func ask(_ request: WatchRequest, _ reply: @escaping ([String: Any]) -> Void) {
    // The message woke the app for a moment; the device may answer later.
    var task = UIBackgroundTaskIdentifier.invalid
    let end = {
      guard task != .invalid else { return }
      UIApplication.shared.endBackgroundTask(task)
      task = .invalid
    }
    task = UIApplication.shared.beginBackgroundTask(withName: "watch", expirationHandler: end)
    let answer = { [weak self] (ok: Bool) in
      reply(WatchReply(ok: ok, state: self?.last).message)
      end()
    }
    whenDartListens { [weak self] listens in
      guard listens, let channel = self?.channel else { return answer(false) }
      channel.invokeMethod(request.name, arguments: request.arguments) {
        answer($0 as? Bool ?? false)
      }
    }
  }

  private func whenDartListens(_ run: @escaping (Bool) -> Void) {
    if dartListens { return run(true) }
    let id = UUID()
    waiting[id] = { run(true) }
    BackgroundDownloads.shared.startEngineIfNeeded()
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.dartStart) { [weak self] in
      if self?.waiting.removeValue(forKey: id) != nil { run(false) }
    }
  }
}

extension WatchBridge: WCSessionDelegate {
  func session(
    _ session: WCSession, didReceiveMessage message: [String: Any],
    replyHandler: @escaping ([String: Any]) -> Void
  ) {
    DispatchQueue.main.async {
      guard let request = WatchRequest(message: message) else {
        return replyHandler(WatchReply(ok: false, state: self.last).message)
      }
      self.ask(request, replyHandler)
    }
  }

  func session(
    _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    // What was told before the session was up.
    DispatchQueue.main.async {
      guard activationState == .activated, let last = self.last,
        session.isPaired, session.isWatchAppInstalled
      else { return }
      try? session.updateApplicationContext(last.message)
    }
  }

  func sessionDidBecomeInactive(_ session: WCSession) {}

  /// Another watch was paired.
  func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
