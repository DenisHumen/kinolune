// SPDX-License-Identifier: MPL-2.0
import Flutter
import UIKit

/// UI-080: the fold of a half-open iPhone Duo on the channel
/// `app.kinolune/fold` (lib/platform/device_fold.dart): `get` answers it,
/// `changed` sends a new one while the app runs. Flutter reports the fold only
/// on Android (`MediaQuery.displayFeatures`).
final class DeviceFold: NSObject {
  static let shared = DeviceFold()

  private var channel: FlutterMethodChannel?
  private var value: [Double]?

  /// The size of the window UIKit was last asked for.
  private(set) var asked = CGSize.zero

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/fold", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "get" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(self?.value)
    }
    self.channel = channel
  }

  /// Follows the fold across `view`, the Flutter view of the screen.
  func watch(_ view: UIView) {
    guard !view.subviews.contains(where: { $0 is FoldProbeView }) else { return }
    let probe = FoldProbeView(frame: view.bounds)
    probe.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    probe.onChange = { [weak self] fold, size in
      self?.asked = size
      self?.update(Self.payload(fold: fold?.cgRectValue, in: size))
    }
    view.insertSubview(probe, at: 0)
  }

  private func update(_ new: [Double]?) {
    guard new != value else { return }
    value = new
    channel?.invokeMethod("changed", arguments: new)
  }

  /// Left, top, right and bottom of the fold, then the size of the window they
  /// are measured in: Dart drops a fold of another size while the screen
  /// changes. Nil without a fold.
  static func payload(fold: CGRect?, in size: CGSize) -> [Double]? {
    guard let fold, fold.width > 0 || fold.height > 0 else { return nil }
    return [fold.minX, fold.minY, fold.maxX, fold.maxY, size.width, size.height]
      .map { Double($0) }
  }
}
