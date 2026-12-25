// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
import UIKit

@testable import Runner

/// MUS-014: what Dart answers, within the limits of CarPlay.
struct CarPlayModelTests {
  private func item(_ id: String, kind: String = "page") -> [String: Any] {
    ["id": id, "title": "T \(id)", "kind": kind, "subtitle": NSNull(), "art": NSNull()]
  }

  private func page(_ id: String, _ items: Int) -> [String: Any] {
    ["id": id, "title": id, "empty": "Nothing", "items": (0..<items).map { item("\($0)") }]
  }

  @Test func anItemNeedsAnIdATitleAndAKnownKind() throws {
    let track = try #require(
      CarPlayItem([
        "id": "0:t1", "title": "One", "kind": "track", "subtitle": "A", "art": "/c.jpg",
        "track": "t1",
      ]))
    #expect(track.kind == .track)
    #expect(track.track == "t1")
    #expect(track.art == "/c.jpg")
    #expect(CarPlayItem(item("a"))?.subtitle == nil)
    #expect(CarPlayItem(item("a", kind: "video")) == nil)
    #expect(CarPlayItem(["id": "a", "kind": "page"]) == nil)
    #expect(CarPlayItem(nil) == nil)
  }

  @Test func aPageIsCutToWhatTheCarTakes() {
    #expect(CarPlayPage(page("albums", 30), limit: 12)?.items.count == 12)
    #expect(CarPlayPage(page("albums", 3), limit: 12)?.items.count == 3)
    #expect(CarPlayPage(page("albums", 3), limit: 0)?.items.isEmpty == true)
    #expect(CarPlayPage(NSNull(), limit: 12) == nil)
  }

  @Test func theRootHasNoMoreTabsThanAllowed() {
    let answer: [String: Any] = ["tabs": ["a", "b", "c", "d", "e"].map { page($0, 2) }]
    guard case .tabs(let pages) = CarPlayRoot(answer, tabs: 4, items: 12) else {
      Issue.record("no tabs")
      return
    }
    #expect(pages.map(\.id) == ["a", "b", "c", "d"])
  }

  @Test func withoutTabsItIsAMessageOrStillLoading() {
    #expect(CarPlayRoot(["message": "Unlock"], tabs: 4, items: 12) == .message("Unlock"))
    #expect(CarPlayRoot(["message": NSNull()], tabs: 4, items: 12) == .loading)
    #expect(CarPlayRoot(["tabs": [Any]()], tabs: 4, items: 12) == .loading)
    #expect(CarPlayRoot(nil, tabs: 4, items: 12) == .loading)
  }

  @Test func onlyTheTrackThatSoundsIsMarked() {
    let on = CarPlayPlaying(
      ["track": "t1", "playing": true, "shuffle": true, "repeat": "one"] as [String: Any])
    #expect(on.marks("t1"))
    #expect(!on.marks("t2"))
    #expect(!on.marks(nil))
    #expect(on.shuffle)
    #expect(on.repeatMode == "one")
    #expect(!CarPlayPlaying(["track": "t1", "playing": false] as [String: Any]).marks("t1"))
    #expect(!CarPlayPlaying(["track": NSNull(), "playing": true] as [String: Any]).marks(nil))
  }

  @Test func theStackIsFiveDeep() {
    #expect(CarPlayStack.canPush(on: 4))
    #expect(!CarPlayStack.canPush(on: 5))
  }

  @Test func aCoverIsASmallSquare() throws {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let wide = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: format)
      .pngData { $0.fill(CGRect(x: 0, y: 0, width: 400, height: 300)) }
    let image = try #require(CarPlayCover.image(path: nil, data: wide, side: 90, scale: 3))
    #expect(image.cgImage?.width == image.cgImage?.height)
    #expect(abs((image.cgImage?.width ?? 0) - 90) <= 1)
    #expect(image.scale == 3)

    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("cover-\(UUID().uuidString).png")
    try wide.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(CarPlayCover.image(path: file.path, data: nil, side: 90, scale: 3) != nil)
    #expect(CarPlayCover.image(path: nil, data: Data([1, 2, 3]), side: 90, scale: 3) == nil)
    #expect(CarPlayCover.image(path: nil, data: nil, side: 90, scale: 3) == nil)
  }
}
