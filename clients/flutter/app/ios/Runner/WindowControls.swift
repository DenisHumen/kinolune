// SPDX-License-Identifier: MPL-2.0
import Flutter
import UIKit

/// UI-081: an iPad window. Its close and resize buttons (iPadOS 26) lie over the
/// top corner of the app and are not in the safe area, which is all the engine
/// tells Dart. The height below them goes on the channel
/// `app.kinolune/window_controls` (lib/platform/window_controls.dart): `get`
/// answers it, `changed` sends a new one.
@MainActor
final class WindowControls {
  static let shared = WindowControls()

  /// The narrowest phone layout, and a height that keeps the player usable.
  static let minimumSize = CGSize(width: 375, height: 500)

  private(set) var top: Double = 0
  private var channel: FlutterMethodChannel?

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/window_controls", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "get" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(self?.top ?? 0)
    }
    self.channel = channel
  }

  /// The window does not get smaller than the layout can take. Nil on an iPhone.
  func limit(_ scene: UIScene) {
    (scene as? UIWindowScene)?.sizeRestrictions?.minimumSize = Self.minimumSize
  }

  /// Called whenever the view of the app is laid out. An iPhone has no such
  /// buttons: its safe area is enough.
  func update(_ view: UIView) {
    guard #available(iOS 26.0, *), view.traitCollection.userInterfaceIdiom == .pad
    else { return }
    set(Double(view.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top))
  }

  /// Returns whether [value] is news.
  @discardableResult
  func set(_ value: Double) -> Bool {
    guard abs(value - top) >= 0.5 else { return false }
    top = value
    channel?.invokeMethod("changed", arguments: value)
    return true
  }
}
