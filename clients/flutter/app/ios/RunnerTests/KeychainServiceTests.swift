// SPDX-License-Identifier: MPL-2.0
import Flutter
import Foundation
import Security
import Testing

@testable import Runner

/// A missing item reads as nil; without a Keychain it is an error. Outside the
/// suite: its own attribute asks for it.
private enum TestKeychain {
  static var works: Bool { KeychainService("test.probe").load("none") == nil }
}

/// BUG-254: secrets are readable after the first unlock, and the ones made
/// before are moved in place. A simulator cannot be locked: what happens then
/// is in test/secure_store_locked_test.dart and docs/checks/ios/BUG-254.md.
@Suite(.enabled(if: TestKeychain.works, "needs a signed build"))
final class KeychainServiceTests {
  private let name = "test.\(UUID().uuidString)"
  private var service: KeychainService { KeychainService(name) }

  deinit {
    SecItemDelete(
      [kSecClass: kSecClassGenericPassword, kSecAttrService: name] as [CFString: Any]
        as CFDictionary)
  }

  /// As flutter_secure_storage made them before BUG-254.
  private func addOld(_ key: String, _ value: String) -> OSStatus {
    SecItemAdd(
      [
        kSecClass: kSecClassGenericPassword, kSecAttrService: name, kSecAttrAccount: key,
        kSecAttrSynchronizable: false, kSecAttrAccessible: kSecAttrAccessibleWhenUnlocked,
        kSecValueData: Data(value.utf8),
      ] as [CFString: Any] as CFDictionary, nil)
  }

  private func accessible(_ key: String) -> String? {
    var item: CFTypeRef?
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: name, kSecAttrAccount: key,
      kSecReturnAttributes: true,
    ]
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
    return (item as? [String: Any])?[kSecAttrAccessible as String] as? String
  }

  private let expected = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

  @Test func aNewSecretIsReadableAfterTheFirstUnlock() {
    #expect(service.load("a") == nil)
    #expect(service.save("a", "one") == nil)
    #expect(service.load("a") as? String == "one")
    #expect(accessible("a") == expected)
    #expect(service.remove("a") as? Bool == true)
    #expect(service.remove("a") as? Bool == false)
  }

  @Test func oldItemsAreMovedWithTheirValues() {
    #expect(addOld("a", "one") == errSecSuccess)
    #expect(addOld("b", "two") == errSecSuccess)
    #expect(service.load("a") as? String == "one")
    #expect(service.adoptItems())
    #expect(accessible("a") == expected)
    #expect(accessible("b") == expected)
    #expect(service.load("a") as? String == "one")
    #expect(service.load("b") as? String == "two")
    #expect(service.adoptItems())
  }

  @Test func writingAnOldItemMovesItToo() {
    #expect(addOld("a", "one") == errSecSuccess)
    #expect(service.save("a", "two") == nil)
    #expect(service.load("a") as? String == "two")
    #expect(accessible("a") == expected)
  }

  @Test func aLockedDeviceIsToldApart() {
    #expect(KeychainService.error(errSecInteractionNotAllowed).code == "locked")
    #expect(KeychainService.error(errSecDecode).code == "failed")
  }
}
