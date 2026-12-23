// SPDX-License-Identifier: MPL-2.0
// EXT-002 (ADR-NNNN «watch remote»): the Apple Watch app on the channel
// `app.kinolune/watch_remote` (lib/remote/watch_remote.dart). It only
// carries: what plays goes to the watch, a request of the watch goes to
// Dart, and the process stays awake until Dart answered. EXT-005: the pages
// of the library too; pictures are read and made small here (WatchArt.swift).
// The words of both sides are in clients/apple/WatchApp/WatchRemoteKit
// (WatchWire.swift, WatchLibraryWire.swift). EXT-003: the buttons of
// notifications go to Dart the same way (NoticeActions.swift).
import Flutter
import UIKit
import WatchConnectivity

/// Main thread only, but for the calls of WCSessionDelegate.
final class WatchBridge: NSObject {
  static let shared = WatchBridge()

  /// Dart has until WatchWire.phoneLimit; then the watch is told without it.
  /// It waits a little longer (WatchWire.replyTimeout).
  private static let lastCall: TimeInterval = 23
  /// Reading and encoding of the pictures of one request.
  private static let artTime: TimeInterval = 5
  /// A button of a notification may have started the app.
  private static let dartStart: TimeInterval = 15

  /// A request of the watch: one answer, whoever is first with it.
  private final class Question {
    let request: WatchRequest
    let came: Date
    /// Dart has it: what becomes of a `start` is not known here any more.
    var asked = false
    var reply: (([String: Any]) -> Void)?
    var task = UIBackgroundTaskIdentifier.invalid

    init(_ request: WatchRequest, came: Date, reply: @escaping ([String: Any]) -> Void) {
      self.request = request
      self.came = came
      self.reply = reply
    }

    /// Of the time the iPhone has.
    var left: TimeInterval { max(0, WatchWire.phoneLimit - Date().timeIntervalSince(came)) }
  }

  /// A question of this app itself: one answer too.
  private final class Errand {
    private(set) var done: (([String: Any]?) -> Void)?

    init(_ done: @escaping ([String: Any]?) -> Void) { self.done = done }

    func finish(_ answer: [String: Any]?) {
      let tell = done
      done = nil
      tell?(answer)
    }
  }

  private let artQueue = DispatchQueue(label: "app.kinolune.watch-art", qos: .userInitiated)
  private var channel: FlutterMethodChannel?
  /// Dart listens; it calls `ready` once the library is loaded.
  private var dartListens = false
  private var waiting: [UUID: () -> Void] = [:]
  private var last: WatchState?
  /// The state the watch face was last compared with.
  private var face: WatchState?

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
        if let line = (call.arguments as? [String: Any])?["fallback"] as? String {
          NoticeActions.shared.fallback = line
        }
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
    // Also without a watch: the notices are on the iPhone.
    if let privacy = state.privacy { NoticeActions.shared.apply(privacy) }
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
    wakeFace(state)
  }

  /// EXT-003: Kinolune is on the watch face and shows something else now.
  /// The system allows a few of these a day; over that they would wait in
  /// the common queue, so none is sent.
  private func wakeFace(_ state: WatchState) {
    let session = WCSession.default
    guard session.isComplicationEnabled else { return }
    let wakes = state.wakes(after: face, left: session.remainingComplicationUserInfoTransfers)
    if wakes { session.transferCurrentComplicationUserInfo(state.message) }
    // An unknown player changes nothing on the face, unless it hides or is of
    // another profile: that is sent once.
    if wakes || state.known || state.hidden { face = state }
  }

  /// Asks Dart for something the watch did not send; nil: no answer in time.
  /// The caller keeps the process awake. `done` is called once.
  func ask(
    _ method: String, _ arguments: [String: Any], limit: TimeInterval,
    _ done: @escaping ([String: Any]?) -> Void
  ) {
    let end = Date().addingTimeInterval(limit)
    let errand = Errand(done)
    DispatchQueue.main.asyncAfter(deadline: .now() + limit) { errand.finish(nil) }
    whenDartListens(within: min(Self.dartStart, limit)) { [weak self] listens in
      guard errand.done != nil else { return }
      guard listens, let channel = self?.channel else { return errand.finish(nil) }
      var all = arguments
      all["leftMs"] = Int(max(0, end.timeIntervalSinceNow) * 1000)
      channel.invokeMethod(method, arguments: all) { errand.finish($0 as? [String: Any]) }
    }
  }

  private func ask(_ request: WatchRequest, came: Date, _ reply: @escaping ([String: Any]) -> Void) {
    let question = Question(request, came: came, reply: reply)
    // The message woke the app for a moment; the device may answer later.
    question.task = UIApplication.shared.beginBackgroundTask(withName: "watch") { [weak self] in
      self?.giveUp(question)
    }
    DispatchQueue.main.asyncAfter(
      deadline: .now() + max(0, Self.lastCall - Date().timeIntervalSince(came))
    ) { [weak self] in self?.giveUp(question) }
    whenDartListens(within: min(request.dartStart, question.left)) { [weak self] listens in
      guard let self, question.reply != nil else { return }
      guard listens, let channel = self.channel else { return self.giveUp(question) }
      question.asked = true
      var arguments = request.arguments
      arguments["leftMs"] = Int(question.left * 1000)
      channel.invokeMethod(request.name, arguments: arguments) { [weak self] in
        self?.answered(question, $0)
      }
    }
  }

  /// What Dart said, or a FlutterError, or nothing it knows.
  private func answered(_ question: Question, _ result: Any?) {
    let request = question.request
    switch request {
    case .refresh, .key, .select:
      return tell(question, WatchReply(ok: result as? Bool ?? false, state: last))
    default:
      break
    }
    guard let m = result as? [String: Any], let ok = m["ok"] as? Bool else {
      return tell(question, WatchReply(ok: false, no: .starting))
    }
    guard ok else {
      let no = WatchNo(rawValue: m["no"] as? String ?? "") ?? .starting
      return tell(
        question, WatchReply(ok: false, no: no, why: no == .refused ? m["why"] as? String : nil))
    }
    if case let .start(_, device, _) = request {
      // Only the player that was asked for: another one is not this film.
      return tell(question, WatchReply(ok: true, state: last?.player?.device == device ? last : nil))
    }
    let page = m["page"] as? [String: Any] ?? [:]
    if case let .art(asked, shape, max) = request {
      return pictures(question, page, asked, shape, max)
    }
    // Through the types: a null or an unknown field ends here.
    guard let known = WatchPage(page, for: request) else {
      return tell(question, WatchReply(ok: false, no: .starting))
    }
    tell(question, WatchReply(ok: true, page: known))
  }

  /// Where the pictures are stays on the iPhone.
  private func pictures(
    _ question: Question, _ page: [String: Any], _ asked: [WatchArtAsk], _ shape: WatchShape,
    _ max: Int
  ) {
    let files = (page["files"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
    let lists = WatchArtPage(
      art: [:], none: (page["none"] as? [Any] ?? []).compactMap { $0 as? String },
      stale: (page["stale"] as? [Any] ?? []).compactMap { $0 as? String })
    let latest = question.came.addingTimeInterval(WatchWire.phoneLimit)
    let deadline = min(Date().addingTimeInterval(Self.artTime), latest)
    artQueue.async {
      let art = WatchArt.page(
        files: files, none: lists.none, stale: lists.stale, for: asked, shape: shape, max: max,
        deadline: deadline)
      DispatchQueue.main.async { self.tell(question, WatchReply(ok: true, page: .art(art))) }
    }
  }

  /// Dart did not answer in time, or the system takes the time away.
  private func giveUp(_ question: Question) {
    switch question.request {
    case .refresh, .key, .select:
      tell(question, WatchReply(ok: false, state: last))
    case .start where question.asked:
      tell(question, WatchReply(ok: false, no: .opening))
    default:
      tell(question, WatchReply(ok: false, no: .starting))
    }
  }

  /// The first answer goes, then the app may sleep again.
  private func tell(_ question: Question, _ answer: WatchReply) {
    guard let reply = question.reply else { return }
    question.reply = nil
    reply(answer.message)
    guard question.task != .invalid else { return }
    UIApplication.shared.endBackgroundTask(question.task)
    question.task = .invalid
  }

  private func whenDartListens(within limit: TimeInterval, _ run: @escaping (Bool) -> Void) {
    if dartListens { return run(true) }
    let id = UUID()
    waiting[id] = { run(true) }
    BackgroundDownloads.shared.startEngineIfNeeded()
    DispatchQueue.main.asyncAfter(deadline: .now() + limit) { [weak self] in
      if self?.waiting.removeValue(forKey: id) != nil { run(false) }
    }
  }
}

extension WatchBridge: WCSessionDelegate {
  func session(
    _ session: WCSession, didReceiveMessage message: [String: Any],
    replyHandler: @escaping ([String: Any]) -> Void
  ) {
    let came = Date()
    DispatchQueue.main.async {
      guard let request = WatchRequest(message: message) else {
        return replyHandler(WatchReply(ok: false).message)
      }
      self.ask(request, came: came, replyHandler)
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
      self.wakeFace(last)
    }
  }

  func sessionDidBecomeInactive(_ session: WCSession) {}

  /// Another watch was paired.
  func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
