// SPDX-License-Identifier: MPL-2.0
// SUB-048 (ADR-NNNN ios-push-text): opens a sealed push without the core. A
// member of the app and of the extension PushText.
//
// The container is `sb1.<epoch>.<base64url(nonce ‖ tag ‖ text)>`, NaCl's
// crypto_secretbox (XSalsa20-Poly1305): core/crates/pa-sync/src/seal.rs. Only
// opening is here, with the key of pushes alone; the family key never leaves
// the app. The same container is tested on both sides.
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
    return secretboxOpen(box: Array(raw[24...]), nonce: Array(raw[..<24]), key: key.bytes)
  }

  private static func base64url(_ text: Substring) -> [UInt8]? {
    guard !text.contains(where: { "+/=".contains($0) }) else { return nil }
    var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    s += String(repeating: "=", count: (4 - s.utf8.count % 4) % 4)
    return Data(base64Encoded: s).map([UInt8].init)
  }

  /// crypto_secretbox_open_easy: 16 bytes of tag, then the text.
  static func secretboxOpen(box: [UInt8], nonce: [UInt8], key: [UInt8]) -> [UInt8]? {
    guard key.count == 32, nonce.count == 24, box.count >= 16 else { return nil }
    let tag = box[..<16]
    let text = Array(box[16...])
    let subkey = hsalsa20(key: key, input: Array(nonce[..<16]))
    // The first 32 bytes of the stream are the key of Poly1305.
    let stream = salsa20(key: subkey, nonce: Array(nonce[16...]), count: 32 + text.count)
    let real = poly1305(text, key: Array(stream[..<32]))
    var differs: UInt8 = 0
    for (a, b) in zip(tag, real) { differs |= a ^ b }
    guard differs == 0 else { return nil }
    return zip(text, stream[32...]).map { $0 ^ $1 }
  }

  // MARK: - Salsa20

  private static let sigma: [UInt32] = [0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574]

  private static func word(_ b: [UInt8], _ i: Int) -> UInt32 {
    UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
  }

  private static func bytes(_ w: UInt32) -> [UInt8] {
    [UInt8(truncatingIfNeeded: w), UInt8(truncatingIfNeeded: w >> 8), UInt8(truncatingIfNeeded: w >> 16), UInt8(truncatingIfNeeded: w >> 24)]
  }

  private static func state(key: [UInt8], input: [UInt32]) -> [UInt32] {
    let k = (0..<8).map { word(key, $0 * 4) }
    return [
      sigma[0], k[0], k[1], k[2],
      k[3], sigma[1], input[0], input[1],
      input[2], input[3], sigma[2], k[4],
      k[5], k[6], k[7], sigma[3],
    ]
  }

  private static func rounds(_ x: inout [UInt32]) {
    func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
      func rotl(_ v: UInt32, _ n: UInt32) -> UInt32 { v << n | v >> (32 - n) }
      x[b] ^= rotl(x[a] &+ x[d], 7)
      x[c] ^= rotl(x[b] &+ x[a], 9)
      x[d] ^= rotl(x[c] &+ x[b], 13)
      x[a] ^= rotl(x[d] &+ x[c], 18)
    }
    for _ in 0..<10 {
      quarter(0, 4, 8, 12)
      quarter(5, 9, 13, 1)
      quarter(10, 14, 2, 6)
      quarter(15, 3, 7, 11)
      quarter(0, 1, 2, 3)
      quarter(5, 6, 7, 4)
      quarter(10, 11, 8, 9)
      quarter(15, 12, 13, 14)
    }
  }

  static func hsalsa20(key: [UInt8], input: [UInt8]) -> [UInt8] {
    var x = state(key: key, input: (0..<4).map { word(input, $0 * 4) })
    rounds(&x)
    return [0, 5, 10, 15, 6, 7, 8, 9].flatMap { bytes(x[$0]) }
  }

  static func salsa20(key: [UInt8], nonce: [UInt8], count: Int) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(count + 64)
    var block: UInt64 = 0
    while out.count < count {
      let start = state(
        key: key,
        input: [word(nonce, 0), word(nonce, 4), UInt32(truncatingIfNeeded: block), UInt32(truncatingIfNeeded: block >> 32)])
      var x = start
      rounds(&x)
      for i in 0..<16 { out += bytes(x[i] &+ start[i]) }
      block += 1
    }
    return Array(out[..<count])
  }

  // MARK: - Poly1305, five limbs of 26 bits

  static func poly1305(_ message: [UInt8], key: [UInt8]) -> [UInt8] {
    let mask: UInt64 = 0x3ff_ffff
    func limbs(_ b: [UInt8], _ i: Int, _ top: UInt64) -> [UInt64] {
      let w = (0..<4).map { UInt64(word(b, i + $0 * 4)) }
      return [
        w[0] & mask,
        (w[0] >> 26 | w[1] << 6) & mask,
        (w[1] >> 20 | w[2] << 12) & mask,
        (w[2] >> 14 | w[3] << 18) & mask,
        w[3] >> 8 | top << 24,
      ]
    }
    var clamped = Array(key[..<16])
    for i in [3, 7, 11, 15] { clamped[i] &= 15 }
    for i in [4, 8, 12] { clamped[i] &= 252 }
    let r = limbs(clamped, 0, 0)
    var h: [UInt64] = [0, 0, 0, 0, 0]
    var at = 0
    while at < message.count {
      var block = Array(message[at..<min(at + 16, message.count)])
      let whole = block.count == 16
      if !whole {
        block.append(1)
        block += [UInt8](repeating: 0, count: 16 - block.count)
      }
      let m = limbs(block, 0, whole ? 1 : 0)
      for i in 0..<5 { h[i] += m[i] }
      var d: [UInt64] = [0, 0, 0, 0, 0]
      for i in 0..<5 {
        for j in 0..<5 {
          // 2^130 = 5 modulo the prime.
          d[(i + j) % 5] += h[i] * (i + j < 5 ? r[j] : r[j] * 5)
        }
      }
      var carry: UInt64 = 0
      for i in 0..<5 {
        d[i] += carry
        carry = d[i] >> 26
        h[i] = d[i] & mask
      }
      h[0] += carry * 5
      h[1] += h[0] >> 26
      h[0] &= mask
      at += 16
    }
    for _ in 0..<2 {
      var carry: UInt64 = 0
      for i in 0..<5 {
        h[i] += carry
        carry = h[i] >> 26
        h[i] &= mask
      }
      h[0] += carry * 5
    }
    // h − (2^130 − 5), when h is not below it.
    var g: [UInt64] = [0, 0, 0, 0, 0]
    var carry: UInt64 = 5
    for i in 0..<5 {
      g[i] = h[i] + carry
      carry = g[i] >> 26
      g[i] &= mask
    }
    let pick: UInt64 = 0 &- carry  // all ones: h was not below the prime
    for i in 0..<5 { h[i] = h[i] & ~pick | g[i] & pick }
    let w: [UInt64] = [
      h[0] | h[1] << 26,
      h[1] >> 6 | h[2] << 20,
      h[2] >> 12 | h[3] << 14,
      h[3] >> 18 | h[4] << 8,
    ].map { $0 & 0xffff_ffff }
    var out: [UInt8] = []
    var sum: UInt64 = 0
    for i in 0..<4 {
      sum += w[i] + UInt64(word(key, 16 + i * 4))
      out += bytes(UInt32(truncatingIfNeeded: sum))
      sum >>= 32
    }
    return out
  }
}
