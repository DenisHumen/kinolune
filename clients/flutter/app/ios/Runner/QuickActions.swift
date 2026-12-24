// SPDX-License-Identifier: MPL-2.0
// UI-078: the menu of the app's icon (touch and hold) on the channel
// `app.kinolune/shortcuts` (lib/platform/system_shortcuts.dart): `set` brings
// its items, each with a `kinolune://` link. iOS keeps them while the app does
// not run, so Dart takes the title away with a lock.
import Flutter
import UIKit

final class QuickActions: NSObject {
  static let shared = QuickActions()

  private static let linkKey = "link"

  private let show: ([UIApplicationShortcutItem]) -> Void
  private let open: (String) -> Void
  private var channel: FlutterMethodChannel?

  init(
    show: @escaping ([UIApplicationShortcutItem]) -> Void = {
      UIApplication.shared.shortcutItems = $0
    },
    open: @escaping (String) -> Void = { LaunchLinks.shared.open([$0]) }
  ) {
    self.show = show
    self.open = open
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/shortcuts", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    guard #available(iOS 18.0, *) else { return }
    // The button of Control Center opens its title the same way.
    Task { @MainActor [open] in ContinueTitleIntent.open = open }
  }

  func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    guard call.method == "set" else { return result(FlutterMethodNotImplemented) }
    show(Self.items(call.arguments))
    result(nil)
  }

  /// Opens the link of an item of ours; false for any other.
  @discardableResult
  func perform(_ item: UIApplicationShortcutItem) -> Bool {
    guard let link = item.userInfo?[Self.linkKey] as? String else { return false }
    open(link)
    return true
  }

  static func items(_ arguments: Any?) -> [UIApplicationShortcutItem] {
    let args = arguments as? [String: Any] ?? [:]
    return (args["items"] as? [[String: Any]] ?? []).compactMap { item in
      guard let kind = item["kind"] as? String, let title = item["title"] as? String,
        let link = item["link"] as? String
      else { return nil }
      return UIApplicationShortcutItem(
        type: "app.kinolune.\(kind)", localizedTitle: String(title.prefix(100)),
        localizedSubtitle: item["subtitle"] as? String, icon: icon(kind),
        userInfo: [linkKey: link as NSString])
    }
  }

  private static func icon(_ kind: String) -> UIApplicationShortcutIcon? {
    switch kind {
    case "title": return UIApplicationShortcutIcon(type: .play)
    case "search": return UIApplicationShortcutIcon(type: .search)
    case "downloads": return UIApplicationShortcutIcon(systemImageName: "arrow.down.circle")
    default: return nil
    }
  }
}
