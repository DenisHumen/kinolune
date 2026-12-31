// SPDX-License-Identifier: MPL-2.0
// SUB-048 (ADR-NNNN ios-push-text): opens a sealed push without the core. A
// member of the app and of the extension PushText.
//
// The container is `sb1.<epoch>.<base64url(salt ‖ text ‖ tag)>`,
// ChaCha20-Poly1305 with a key of its own for every box:
// core/crates/pa-sync/src/seal.rs. Only opening is here, with the key of
// pushes alone; the family key never leaves the app. The same container is
// tested on both sides.
import CryptoKit
import Foundation
import Security

/// The key that opens pushes of the family, `<epoch>.<64 hex digits>`.
struct PushKey: Equatable {
  let epoch: UInt32
  let bytes: [UInt8]

  init?(_ text: String) {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 2, let epoch = UInt32(parts[0]), parts[1].utf8.count == 64 else { return nil }
    var bytes: [UInt8] = []
    var rest = parts[1][...]
    while !rest.isEmpty {
      guard let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
      bytes.append(byte)
      rest = rest.dropFirst(2)
    }
    guard bytes.count == 32 else { return nil }
    self.epoch = epoch
    self.bytes = bytes
  }
}

/// What a push says, from the JSON of `pushContent` (lib/notices/push_relay.dart).
struct PushText: Equatable {
  let title: String
  let body: String?

  /// Kinds the app shows from a push (`pushedKinds` there).
  static let kinds: Set<String> = ["download"]

  init?(json: Data) {
    guard let map = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
      map["v"] as? Int == 1,
      let kind = map["kind"] as? String, Self.kinds.contains(kind),
      let title = map["title"] as? String, !title.isEmpty
    else { return nil }
    self.title = title
    body = map["body"] as? String
  }

  /// nil: another family, an old key, damage, or not a push of ours.
  init?(sealed: String, key: PushKey) {
    guard let json = SealedPush.open(sealed, key: key) else { return nil }
    self.init(json: Data(json))
  }
}

/// Where the app leaves [PushKey] for the extension: the Keychain, shared
/// through the App Group, readable after the first unlock since a restart.
/// No key: the push keeps its neutral text (App Lock, a profile with a PIN,
/// signed out, no family).
struct PushKeyStore {
  static let group = "group.app.kinolune"

  let accessGroup: String?
  let service: String

  init(accessGroup: String? = PushKeyStore.group, service: String = "app.kinolune.push-text") {
    self.accessGroup = accessGroup
    self.service = service
  }

  private var query: [String: Any] {
    var q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "key",
    ]
    if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
    return q
  }

  func load() -> PushKey? {
    var q = query
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
      let text = String(data: data, encoding: .utf8)
    else { return nil }
    return PushKey(text)
  }

  /// Puts the key in, or takes it away; whether the store is as asked.
  @discardableResult
  func save(_ text: String?) -> Bool {
    let gone = SecItemDelete(query as CFDictionary)
    guard gone == errSecSuccess || gone == errSecItemNotFound else { return false }
    guard let text, PushKey(text) != nil else { return true }
    var item = query
    item[kSecValueData as String] = Data(text.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
  }
}

enum SealedPush {
  static let prefix = "sb1."
  /// `MAX_SEALED_LEN` of the core; a push itself is at most 4 KiB.
  static let longest = 6 * 1024

  static func open(_ sealed: String, key: PushKey) -> [UInt8]? {
    guard sealed.utf8.count <= longest, sealed.hasPrefix(prefix) else { return nil }
    let parts = sealed.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 2, UInt32(parts[0]) == key.epoch, let raw = base64url(parts[1]), raw.count >= 40
    else { return nil }
    // The key of this one box, so its nonce is zero.
    let once = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: key.bytes), salt: raw[..<24], info: Data("kinolune/sync/seal/box/v2".utf8),
      outputByteCount: 32)
    let zero = Data(repeating: 0, count: 12)
    guard let box = try? ChaChaPoly.SealedBox(combined: zero + raw[24...]) else { return nil }
    return (try? ChaChaPoly.open(box, using: once)).map([UInt8].init)
  }

  private static func base64url(_ text: Substring) -> Data? {
    guard !text.contains(where: { "+/=".contains($0) }) else { return nil }
    var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    s += String(repeating: "=", count: (4 - s.utf8.count % 4) % 4)
    return Data(base64Encoded: s)
  }
}
