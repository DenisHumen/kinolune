import Flutter
import Foundation
import Security
import UIKit

/// The secrets of the app and of the Rust core on iOS and iPadOS, over two
/// channels with the same calls: `load` (the value or nil), `save`, `remove`
/// (whether it existed). Errors: `locked` while the device does not give the
/// item out, `unavailable` in a simulator build without a signature, `failed`
/// otherwise.
///
/// - `pa_platform_secrets` (UI-038, CORE-015): the core calls Dart, Dart calls
///   this channel;
/// - `app.kinolune/secure_store` (BUG-254): `KeychainSecureStore` in
///   lib/services/secure_store.dart. Its items were made by
///   flutter_secure_storage, readable only while the device is unlocked, so a
///   start in the background on a locked iPhone could not read them.
final class KeychainSecrets {
  static let shared = KeychainSecrets()

  private let core = KeychainService("app.kinolune.core")
  /// The service of flutter_secure_storage: the items stay where they are.
  private let app = KeychainService("flutter_secure_storage_service")
  private let queue = DispatchQueue(label: "app.kinolune.keychain", qos: .userInitiated)

  private var channels: [FlutterMethodChannel] = []
  private var observers: [NSObjectProtocol] = []
  private var adopted = false

  /// Main thread.
  func attach(_ messenger: FlutterBinaryMessenger) {
    channels = [
      listen("pa_platform_secrets", messenger, core),
      listen("app.kinolune/secure_store", messenger, app),
    ]
    adoptWhenUnlocked()
  }

  private func listen(
    _ name: String, _ messenger: FlutterBinaryMessenger, _ service: KeychainService
  ) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    channel.setMethodCallHandler { [queue] call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      guard let key = args["key"] as? String else {
        result(FlutterError(code: "failed", message: "missing key", details: nil))
        return
      }
      queue.async {
        let answer: Any?
        switch call.method {
        case "load": answer = service.load(key)
        case "save":
          guard let value = args["value"] as? String else {
            answer = FlutterError(code: "failed", message: "missing value", details: nil)
            break
          }
          answer = service.save(key, value)
        case "remove": answer = service.remove(key)
        default: answer = FlutterMethodNotImplemented
        }
        DispatchQueue.main.async { result(answer) }
      }
    }
    return channel
  }

  // MARK: - Items made before BUG-254

  /// Moves the old items to `KeychainService.accessible`, now or as soon as
  /// the device is unlocked: a locked one does not let them be changed.
  private func adoptWhenUnlocked() {
    guard !adopted, observers.isEmpty else { return }
    for name in [
      UIApplication.protectedDataDidBecomeAvailableNotification,
      UIApplication.didBecomeActiveNotification,
    ] {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in self?.adopt()
        })
    }
    adopt()
  }

  private func adopt() {
    guard !adopted, UIApplication.shared.isProtectedDataAvailable else { return }
    queue.async { [weak self, app] in
      let done = app.adoptItems()
      DispatchQueue.main.async {
        // Locked meanwhile: some items may not have been listed.
        guard done, UIApplication.shared.isProtectedDataAvailable, let self else { return }
        self.adopted = true
        self.observers.forEach { NotificationCenter.default.removeObserver($0) }
        self.observers = []
      }
    }
  }
}

/// Generic passwords of one Keychain service, account = the key. They are
/// readable after the first unlock since the start of the device (background
/// downloads, sync) and stay on this device: not in iCloud, and a backup does
/// not bring them to another one.
struct KeychainService {
  static let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

  let service: String

  init(_ service: String) { self.service = service }

  /// Without `kSecAttrAccessible`: that would find only items made with it.
  private func query(_ key: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: key,
    ]
  }

  static func error(_ status: OSStatus) -> FlutterError {
    let text = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
    return FlutterError(code: code(status), message: text, details: nil)
  }

  private static func code(_ status: OSStatus) -> String {
    switch status {
    case errSecInteractionNotAllowed: return "locked"
    #if targetEnvironment(simulator)
      // No signature, no Keychain, whatever is tried. On a device every app
      // is signed, and this would be a failure like any other.
      case errSecMissingEntitlement: return "unavailable"
    #endif
    default: return "failed"
    }
  }

  func load(_ key: String) -> Any? {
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
    default: return Self.error(status)
    }
  }

  /// An existing item is changed in place, value and accessibility at once.
  /// It is never deleted first: on a locked device adding it again could fail.
  func save(_ key: String, _ value: String) -> Any? {
    let attrs: [String: Any] = [
      kSecValueData as String: Data(value.utf8),
      kSecAttrAccessible as String: Self.accessible,
    ]
    var status = SecItemUpdate(query(key) as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      var add = query(key)
      add.merge(attrs) { _, new in new }
      status = SecItemAdd(add as CFDictionary, nil)
    }
    return status == errSecSuccess ? nil : Self.error(status)
  }

  func remove(_ key: String) -> Any? {
    let status = SecItemDelete(query(key) as CFDictionary)
    switch status {
    case errSecSuccess: return true
    case errSecItemNotFound: return false
    default: return Self.error(status)
    }
  }

  /// Gives every item of the service the accessibility of the new ones. Only
  /// that attribute changes, in place, and an item that refuses stays as it
  /// was. Returns whether none is left; safe to run again.
  func adoptItems() -> Bool {
    let all: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    var found: CFTypeRef?
    let status = SecItemCopyMatching(all as CFDictionary, &found)
    if status == errSecItemNotFound { return true }
    guard status == errSecSuccess, let items = found as? [[String: Any]] else { return false }
    var done = true
    for item in items {
      guard let key = item[kSecAttrAccount as String] as? String,
        item[kSecAttrAccessible as String] as? String != Self.accessible as String
      else { continue }
      let change = [kSecAttrAccessible as String: Self.accessible]
      let status = SecItemUpdate(query(key) as CFDictionary, change as CFDictionary)
      // Removed meanwhile: nothing left to change.
      if status != errSecSuccess && status != errSecItemNotFound {
        NSLog("Keychain: an item keeps its old accessibility: %d", status)
        done = false
      }
    }
    return done
  }
}
