// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import Runner

/// SUB-048: the text of a push while the app is closed.
struct PushTextTests {
  /// The same key and container as in core/crates/pa-sync/src/seal.rs.
  private let familyText = "3.7c30bb934fff89e2c097f3a7b3824ac7777ba4bd29bf98357c53382fc9a69f4d"
  private let sealed =
    "sb1.3.cpYTPWnjs1qsyItf81tHHhR-Gl8lenEjQ65Ni7VRx1FhSnBd4U821EATyrj3ChOZS6UXH09ojtrdDFvUUCh0GZi1EWI11VAdcRCYiUdtB8MkrU5ZnxIitRQt2lO9yHl3fz9zPiUcniHQuoggIrEj_zVabF_wx1HpOT4MXSXKRLHBbJ_wLCiFgjEE9dpXDi6r1utn4-qk4pZv0DuW1e9WBQduuE5Vtbi9NyL7ZJsawzRoeDnA9v7S4cdYUYgV285NiPTTgQ"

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
