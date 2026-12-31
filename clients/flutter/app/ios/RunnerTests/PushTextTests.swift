// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import Runner

/// SUB-048: the text of a push while the app is closed.
struct PushTextTests {
  /// The same key and container as in core/crates/pa-sync/src/seal.rs.
  private let familyText = "3.7c30bb934fff89e2c097f3a7b3824ac7777ba4bd29bf98357c53382fc9a69f4d"
  private let sealed =
    "sb1.3._nd0Gmf8P1s4HBmptEfuNUyOeUDC1B_9HoaUZhjHHsTnnp1qom6UY3nDvDK7eWNidSZgR4AxHXCk52ZDQSbwookU309G8kJzVaOSpyMbwK8YDpdkrjt6-20_49Ql9Hf3gxZIp-ekK-gdNTZREQJNwaC_jurIcHMAZjxBmQbCIHTq7HMVhRK9R4WR4v0M1_pEtPqecmAQO1E8c6pLXFO7TBULdEf-ks5mDfDmfXoRI064i0azB2YgrVjlzRDC0gvCs13vTQ"

  @Test func aPushSealedByTheCoreOpens() throws {
    let key = try #require(PushKey(familyText))
    let text = try #require(PushText(sealed: sealed, key: key))
    #expect(text.title == "Завантаження готове")
    #expect(text.body == "Big Buck Bunny: a title long enough for more than one block of the cipher")
  }

  @Test func nothingElseOpens() throws {
    let good = try #require(PushKey(familyText))
    let other = try #require(PushKey("3." + String(repeating: "07", count: 32)))
    let next = try #require(PushKey("4." + familyText.dropFirst(2)))
    #expect(SealedPush.open(sealed, key: other) == nil)
    #expect(SealedPush.open(sealed, key: next) == nil)
    var chars = Array(sealed)
    for at in [8, 45, 60, chars.count - 3] {
      let was = chars[at]
      chars[at] = was == "A" ? "B" : "A"
      #expect(SealedPush.open(String(chars), key: good) == nil, "\(at)")
      chars[at] = was
    }
    for bad in ["", "sb1.", "sb1.3.", "sb1.3.AAAA", "sb1.x.AAAA", "sb1.3.!!", "3." + sealed, sealed + "."] {
      #expect(SealedPush.open(bad, key: good) == nil, "\(bad)")
    }
  }

  /// RFC 8439, 2.5.2 and the A.3 cases where the sum meets the prime.
  @Test func poly1305OfTheStandard() {
    func bytes(_ hex: String) -> [UInt8] {
      stride(from: 0, to: hex.count, by: 2).map {
        let i = hex.index(hex.startIndex, offsetBy: $0)
        return UInt8(hex[i..<hex.index(i, offsetBy: 2)], radix: 16)!
      }
    }
    #expect(
      SealedPush.poly1305(
        Array("Cryptographic Forum Research Group".utf8),
        key: bytes("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b"))
        == bytes("a8061dc1305136c6c22b8baf0c0127a9"))
    let two = bytes("02" + String(repeating: "00", count: 31))
    #expect(
      SealedPush.poly1305([UInt8](repeating: 0xff, count: 16), key: two)
        == bytes("03" + String(repeating: "00", count: 15)))
    let one = bytes("01" + String(repeating: "00", count: 31))
    #expect(
      SealedPush.poly1305(
        bytes(String(repeating: "ff", count: 16) + "fb" + String(repeating: "fe", count: 15) + String(repeating: "01", count: 16)),
        key: one) == [UInt8](repeating: 0, count: 16))
  }

  @Test(arguments: [
    #"{"v":2,"kind":"download","title":"A"}"#, #"{"v":1,"kind":"live","title":"A"}"#,
    #"{"v":1,"kind":"download","title":""}"#, #"{"v":1,"kind":"download"}"#, "[]", "",
  ])
  func onlyNoticesTheAppKnows(json: String) {
    #expect(PushText(json: Data(json.utf8)) == nil)
  }

  @Test(arguments: ["", "3", "3.", "3.zz", "x." + String(repeating: "07", count: 32), "3." + String(repeating: "07", count: 31)])
  func aBrokenKeyIsNoKey(text: String) {
    #expect(PushKey(text) == nil)
  }
}
