import Flutter
import UIKit
import UserNotifications

/// SUB-013: APNs on the channel `app.kinolune/push`
/// (lib/notices/platform_push.dart), as on Android:
/// - `register`: asks for the notification permission and registers for
///   remote notifications; the device token comes back as an `address` call
///   (`{platform: "apns", token: <hex>}`);
/// - `addresses`: the token known now;
/// - `takePending`: the sealed contents (`k`) of pushes that arrived or were
///   tapped meanwhile, also those still in Notification Center.
/// While the app is closed the system shows the push's neutral text; the app
/// opens the sealed content with the family key and shows the real one.
final class PushBridge: NSObject {
  static let shared = PushBridge()

  private var channel: FlutterMethodChannel?
  private var pending: [String] = []
  private let tokenKey = "kinolune.push.apns"

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.kinolune/push", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "register":
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
          DispatchQueue.main.async {
            UIApplication.shared.registerForRemoteNotifications()
          }
        }
        result(false)
      case "addresses":
        if let token = UserDefaults.standard.string(forKey: self.tokenKey) {
          result(["apns": token])
        } else {
          result([String: String]())
        }
      case "textKey":
        // SUB-048: for the extension PushText; nil takes it away.
        let key = (call.arguments as? [String: Any])?["key"] as? String
        result(
          PushKeyStore().save(key)
            ? nil : FlutterError(code: "failed", message: "Keychain", details: nil))
      case "takePending":
        self.collectDelivered {
          result(self.pending)
          self.pending.removeAll()
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  func setToken(_ deviceToken: Data) {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    UserDefaults.standard.set(hex, forKey: tokenKey)
    channel?.invokeMethod("address", arguments: ["platform": "apns", "token": hex])
  }

  /// The sealed content of a push of ours, if `userInfo` is one.
  static func sealed(_ userInfo: [AnyHashable: Any]) -> String? {
    guard let k = userInfo["k"] as? String, k.hasPrefix("sb1."), k.count <= 4096 else {
      return nil
    }
    return k
  }

  /// SUB-048: the extension has shown the real text already.
  static func shown(_ userInfo: [AnyHashable: Any]) -> Bool {
    userInfo["shown"] as? Bool == true
  }

  func received(_ k: String) {
    if !pending.contains(k) {
      pending.append(k)
    }
    channel?.invokeMethod("pending", arguments: nil)
  }

  private func collectDelivered(_ done: @escaping () -> Void) {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { notes in
      var ours: [String] = []
      for n in notes {
        let info = n.request.content.userInfo
        // One with its real text stays where it is.
        if let k = PushBridge.sealed(info), !PushBridge.shown(info) {
          if !self.pending.contains(k) {
            self.pending.append(k)
          }
          ours.append(n.request.identifier)
        }
      }
      if !ours.isEmpty {
        center.removeDeliveredNotifications(withIdentifiers: ours)
      }
      DispatchQueue.main.async(execute: done)
    }
  }
}
