// SPDX-License-Identifier: MPL-2.0
// EXT-003: a tap on a notification of the iPhone opens this app. The buttons
// are not here: the iPhone answers them (ios/Runner/NoticeActions.swift).
import UserNotifications
import WatchRemoteKit

@MainActor
final class NoticeTaps: NSObject, UNUserNotificationCenterDelegate {
    private let router: Router

    init(router: Router) { self.router = router }

    /// The title a notification is about: `kinolune://item/<id>?s=…`. Nil:
    /// it is about something the watch has no page for.
    nonisolated static func card(payload: String?, title: String) -> WatchCard? {
        guard let payload, let link = URLComponents(string: payload), link.scheme == "kinolune",
              link.host == "item"
        else { return nil }
        let id = String(link.path.dropFirst())
        guard !id.contains("/") else { return nil }
        // Enough to open the page: it asks the iPhone for the rest.
        switch id.first {
        case "m": return WatchCard(id: id, kind: .movie, title: title)
        case "e": return WatchCard(id: id, kind: .episode, title: title)
        default: return nil
        }
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler done: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let card = Self.card(payload: content.userInfo["payload"] as? String, title: content.title) {
            Task { @MainActor in self.router.open(card) }
        }
        done()
    }

    /// Also over this app: «the TV does not answer» is waited for.
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter, willPresent _: UNNotification,
        withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        done([.banner, .list, .sound])
    }
}
