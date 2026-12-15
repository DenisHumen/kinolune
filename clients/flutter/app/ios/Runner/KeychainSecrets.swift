import Flutter
import Foundation
import Security

/// UI-038 (CORE-015): the secret store of the Rust core on iOS and iPadOS.
/// The core calls Dart (`pa_platform_secrets`), Dart calls this channel:
/// `load` (the value or nil), `save`, `remove` (whether it existed). Each
/// secret is a generic password of the service `app.kinolune.core`, kept
/// on this device only and readable after the first unlock (background
/// downloads and sync). Errors: `locked` while the device was never
/// unlocked, `failed` otherwise.
final class KeychainSecrets {
  static let shared = KeychainSecrets()
  private static let service = "app.kinolune.core"
  private var channel: FlutterMethodChannel?

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "pa_platform_secrets", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      guard let key = args["key"] as? String else {
        result(FlutterError(code: "failed", message: "missing key", details: nil))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let answer: Any?
        switch call.method {
        case "load": answer = Self.load(key)
        case "save":
          guard let value = args["value"] as? String else {
            answer = FlutterError(code: "failed", message: "missing value", details: nil)
            break
          }
          answer = Self.save(key, value)
        case "remove": answer = Self.remove(key)
        default: answer = FlutterMethodNotImplemented
        }
        DispatchQueue.main.async { result(answer) }
      }
    }
    self.channel = channel
  }

  private static func query(_ key: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: key,
    ]
  }

  private static func error(_ status: OSStatus) -> FlutterError {
    let code = status == errSecInteractionNotAllowed ? "locked" : "failed"
    let text = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
    return FlutterError(code: code, message: text, details: nil)
  }

  private static func load(_ key: String) -> Any? {
    var q = query(key)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    switch status {
    case errSecSuccess:
      guard let data = item as? Data else { return nil }
      return String(data: data, encoding: .utf8)
    case errSecItemNotFound: return nil
    default: return error(status)
    }
  }

  private static func save(_ key: String, _ value: String) -> Any? {
    let data = Data(value.utf8)
    let attrs: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(query(key) as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      var add = query(key)
      add.merge(attrs) { _, new in new }
      status = SecItemAdd(add as CFDictionary, nil)
    }
    return status == errSecSuccess ? nil : error(status)
  }

  private static func remove(_ key: String) -> Any? {
    let status = SecItemDelete(query(key) as CFDictionary)
    switch status {
    case errSecSuccess: return true
    case errSecItemNotFound: return false
    default: return error(status)
    }
  }
}
