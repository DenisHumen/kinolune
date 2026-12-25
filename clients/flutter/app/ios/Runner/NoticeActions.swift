// SPDX-License-Identifier: MPL-2.0
// EXT-003 (ADR-NNNN «watch notices»): the buttons of our notifications, also
// when they are pressed on an Apple Watch: iOS starts this app in the
// background and hands them over. They are answered here and not by the
// notification plugin, which would run a second engine over the same library
// (ADR-0261: one engine). «In an hour» needs no Dart at all.
import UIKit
import UserNotifications

/// What a button means, without the system. The ids are those of
/// lib/twitch/live_notifications_platform.dart.
enum NoticePlan: Equatable {
  case tv(id: String, scope: String)
  case later
  case mute(login: String)

  /// Nil: not ours, the plugin takes it.
  init?(action: String, payload: String?) {
    guard let payload, let link = URLComponents(string: payload), link.scheme == "kinolune"
    else { return nil }
    let path = link.path.split(separator: "/").map(String.init)
    switch (action, link.host ?? "") {
    case ("tv", "item"):
      guard path.count == 1,
        let scope = link.queryItems?.first(where: { $0.name == "s" })?.value, !scope.isEmpty
      else { return nil }
      self = .tv(id: path[0], scope: scope)
    case ("later", "item"):
      self = .later
    case ("mute", "twitch"):
      guard path.count == 2, path[0] == "live" else { return nil }
      self = .mute(login: path[1])
    default:
      return nil
    }
  }
}

/// Main thread only.
final class NoticeActions {
  static let shared = NoticeActions()

  /// The system gives a pressed button some seconds and does not say how many.
  static let limit: TimeInterval = 24
  /// Of these, the time Dart has: the rest is for the notice of a failure.
  static let dartLimit: TimeInterval = 22
  static let laterAfter: TimeInterval = 3600

  /// What may be shown now; nil: Dart has not said it in this process.
  private var rules: WatchPrivacy?

  // MARK: The line for the time without Dart

  /// «Open Kinolune on iPhone» in the language of the app, from Dart. Kept
  /// in a file: the button may start an app whose Dart does not come up.
  var fallback: String {
    get {
      if let known { return known }
      let kept = Self.file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
      known = kept
      return kept
    }
    set {
      guard !newValue.isEmpty, newValue != fallback else { return }
      known = newValue
      guard let file = Self.file else { return }
      do {
        try FileManager.default.createDirectory(
          at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(newValue.utf8).write(
          to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      } catch {
        NSLog("Notices: line not kept: %@", "\(error)")
      }
    }
  }

  private var known: String?

  private static var file: URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("notice-fallback.txt")
  }

  // MARK: Buttons

  /// True: it calls `done` itself.
  func take(_ response: UNNotificationResponse, done: @escaping () -> Void) -> Bool {
    let request = response.notification.request
    let payload = request.content.userInfo["payload"] as? String
    guard let plan = NoticePlan(action: response.actionIdentifier, payload: payload) else {
      return false
    }
    let press = Press(done)
    press.task = UIApplication.shared.beginBackgroundTask(withName: "notice") { press.end() }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.limit) { press.end() }
    switch plan {
    case .later:
      later(request, press)
    case let .mute(login):
      ask(["do": "mute", "login": login], about: request, press)
    case let .tv(id, scope):
      // One press is one try: asked again, the TV does not open it twice.
      ask(["do": "tv", "id": id, "scope": scope, "try": UUID().uuidString], about: request, press)
    }
    return true
  }

  private func ask(_ arguments: [String: Any], about request: UNNotificationRequest, _ press: Press) {
    WatchBridge.shared.ask("notice", arguments, limit: Self.dartLimit) { [self] answer in
      if answer?["ok"] as? Bool == true { return press.end() }
      let payload = request.content.userInfo["payload"] as? String
      let bare = answer?["bare"] as? Bool ?? false
      let content = Self.failure(
        of: request.content, say: answer?["say"] as? String ?? fallback,
        bare: bare || rules.map { Self.stale(payload, $0) } ?? false)
      add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil), press)
    }
  }

  /// The same notice in an hour.
  private func later(_ request: UNNotificationRequest, _ press: Press) {
    if let rules, Self.stale(request.content.userInfo["payload"] as? String, rules) {
      return press.end()
    }
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Self.laterAfter, repeats: false)
    add(
      UNNotificationRequest(
        identifier: request.identifier, content: Self.copy(request.content), trigger: trigger),
      press)
  }

  private func add(_ request: UNNotificationRequest, _ press: Press) {
    UNUserNotificationCenter.current().add(request) { error in
      if let error { NSLog("Notices: not shown: %@", "\(error)") }
      DispatchQueue.main.async {
        // A lock may have closed while it was added.
        if let rules = self.rules { self.apply(rules, again: true) }
        press.end()
      }
    }
  }

  // MARK: Texts

  /// A picture that was shown belongs to the system: it cannot go twice.
  private static func copy(_ content: UNNotificationContent) -> UNMutableNotificationContent {
    let copy = content.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
    copy.attachments = []
    return copy
  }

  /// The same notice with the reason; its buttons are one more try. `bare`:
  /// without the title, the buttons and the way to the title.
  static func failure(of content: UNNotificationContent, say: String, bare: Bool)
    -> UNMutableNotificationContent
  {
    let failure = copy(content)
    failure.subtitle = ""
    failure.body = say
    // The person has just pressed and waits, also in the quiet hours.
    failure.interruptionLevel = .active
    if bare {
      failure.title = "Kinolune"
      failure.categoryIdentifier = ""
      // The plugin knows its notices by this key: it stays, empty.
      failure.userInfo["payload"] = ""
    }
    return failure
  }

  // MARK: Privacy

  /// Takes back the notices of titles these rules do not allow: shown ones
  /// and those that come in an hour.
  func apply(_ rules: WatchPrivacy) { apply(rules, again: false) }

  private func apply(_ rules: WatchPrivacy, again: Bool) {
    guard again || rules != self.rules else { return }
    self.rules = rules
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { notes in
      let ids = Self.stale(notes.map(\.request), rules)
      if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
    center.getPendingNotificationRequests { requests in
      let ids = Self.stale(requests, rules)
      if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
    }
  }

  private static func stale(_ requests: [UNNotificationRequest], _ rules: WatchPrivacy) -> [String] {
    requests.filter { stale($0.content.userInfo["payload"] as? String, rules) }.map(\.identifier)
  }

  /// A notice that names a title of another profile, or while names may not
  /// leave the app. Live channels stay as they are.
  static func stale(_ payload: String?, _ rules: WatchPrivacy) -> Bool {
    guard let payload, let link = URLComponents(string: payload), link.scheme == "kinolune",
      link.host == "item"
    else { return false }
    if rules.locked || !rules.keep { return true }
    // No scope is no news about the profile.
    guard let scope = rules.scope else { return false }
    return link.queryItems?.first(where: { $0.name == "s" })?.value != scope
  }

  /// One pressed button: the system is told once that it is done.
  private final class Press {
    var task = UIBackgroundTaskIdentifier.invalid
    private var done: (() -> Void)?

    init(_ done: @escaping () -> Void) { self.done = done }

    func end() {
      guard let done else { return }
      self.done = nil
      done()
      guard task != .invalid else { return }
      UIApplication.shared.endBackgroundTask(task)
      task = .invalid
    }
  }
}
