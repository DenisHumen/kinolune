// SPDX-License-Identifier: MPL-2.0
// SUB-048: a push while the app is closed comes with a neutral line, because
// our backend cannot read it. The system gives it to this extension first,
// and the real text takes the place of the line. Without a key, or with
// another family's push, the neutral line stays.
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
  /// In `userInfo` of a push whose text was put in: the app does not show it
  /// a second time (PushBridge).
  static let shownKey = "shown"

  private var deliver: ((UNNotificationContent) -> Void)?
  private var original: UNNotificationContent?

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    deliver = contentHandler
    original = request.content
    finish(Self.content(of: request.content, key: PushKeyStore().load()))
  }

  override func serviceExtensionTimeWillExpire() {
    if let original { finish(original) }
  }

  private func finish(_ content: UNNotificationContent) {
    deliver?(content)
    deliver = nil
  }

  static func content(of push: UNNotificationContent, key: PushKey?) -> UNNotificationContent {
    guard let key, let sealed = push.userInfo["k"] as? String,
      let text = PushText(sealed: sealed, key: key),
      let content = push.mutableCopy() as? UNMutableNotificationContent
    else { return push }
    content.title = text.title
    content.body = text.body ?? ""
    content.userInfo[shownKey] = true
    return content
  }
}
