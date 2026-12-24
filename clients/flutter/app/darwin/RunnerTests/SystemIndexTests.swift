// SPDX-License-Identifier: MPL-2.0
// UI-077: the catalog behind Siri, Shortcuts and Spotlight, on an iPhone and
// a Mac. Spotlight itself is a stand-in here.
import CoreGraphics
import CoreSpotlight
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

#if os(macOS)
  import FlutterMacOS
  @testable import Kinolune
#else
  import Flutter
  @testable import Runner
#endif

/// Spotlight as the bridge sees it.
private final class FakeIndex: TitleIndex, @unchecked Sendable {
  struct Down: Error {}

  var titles: [String: CatalogTitle] = [:]
  var posters: [String: Data] = [:]
  var clears = 0
  var down = false

  func put(_ new: [CatalogTitle], poster: (String) -> Data?) throws {
    if down { throw Down() }
    for title in new {
      titles[title.id] = title
      posters[title.id] = title.art == nil ? nil : poster(title.id)
    }
  }

  func remove(_ ids: [String]) throws {
    if down { throw Down() }
    for id in ids { titles[id] = nil }
  }

  func clear() throws {
    clears += 1
    if down { throw Down() }
    titles = [:]
  }
}

private final class Counter: @unchecked Sendable { var value = 0 }

struct SystemIndexTests {
  private let store = TitleStore(
    directory: FileManager.default.temporaryDirectory
      .appendingPathComponent("system-index-\(UUID().uuidString)", isDirectory: true))
  private let index = FakeIndex()
  private let told = Counter()

  private var bridge: SystemIndexBridge {
    let told = self.told
    return SystemIndexBridge(
      store: store, index: index, supported: true, suggest: { told.value += 1 })
  }

  private func call(
    _ bridge: SystemIndexBridge, _ method: String, _ arguments: [String: Any]? = nil
  ) async -> Any? {
    await withCheckedContinuation { done in
      DispatchQueue.main.async {
        bridge.handle(FlutterMethodCall(methodName: method, arguments: arguments)) {
          done.resume(returning: $0)
        }
      }
    }
  }

  private func film(_ id: String, _ title: String, art: String? = nil) -> [String: Any] {
    var item: [String: Any] = ["id": id, "title": title, "year": 2031, "show": false]
    item["art"] = art
    return item
  }

  private func picture() throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: 800, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 800, height: 1200))
    let image = try #require(context.makeImage())
    let out = NSMutableData()
    let png = try #require(
      CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(png, image, nil)
    #expect(CGImageDestinationFinalize(png))
    return out as Data
  }

  @Test func titlesComeChangeAndGo() async throws {
    defer { try? store.clear() }
    let bridge = self.bridge
    #expect((await call(bridge, "state") as? [Any])?.isEmpty == true)
    // Nothing of ours is known: Spotlight starts empty as well.
    #expect(index.clears == 1)

    _ = await call(bridge, "update", ["items": [film("a", "First"), film("b", "Second")]])
    _ = await call(bridge, "update", ["suggested": ["b", "a"]])
    #expect(store.read()?.titles.count == 2)
    #expect(told.value == 1)

    _ = await call(bridge, "update", ["remove": ["a"], "items": [film("b", "Renamed")]])
    #expect(index.titles.keys.sorted() == ["b"])
    #expect(index.titles["b"]?.title == "Renamed")
    #expect(told.value == 2)

    let rows = try #require(await call(bridge, "state") as? [[String: Any]])
    #expect(rows.count == 1)
    #expect(rows[0]["title"] as? String == "Renamed")
    #expect(rows[0]["year"] as? Int == 2031)
    #expect(index.clears == 1)
  }

  @Test func aPosterIsMadeSmallAndLeavesWithItsTitle() async throws {
    defer { try? store.clear() }
    let bridge = self.bridge
    var item = film("a/../b", "First", art: "p1")
    _ = await call(bridge, "update", ["items": [item]])
    #expect(store.read()?.titles["a/../b"]?.art == nil)

    item["poster"] = FlutterStandardTypedData(bytes: try picture())
    let taken = await call(bridge, "update", ["items": [item]]) as? [String]
    #expect(taken == ["a/../b"])
    let small = try #require(index.posters["a/../b"])
    let source = try #require(CGImageSourceCreateWithData(small as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.height == TitleStore.posterSide)

    // A new name keeps the poster, a new picture does not.
    var renamed = film("a/../b", "Other", art: "p1")
    _ = await call(bridge, "update", ["items": [renamed]])
    #expect(store.poster("a/../b") == small)
    renamed["art"] = "p2"
    _ = await call(bridge, "update", ["items": [renamed]])
    #expect(store.poster("a/../b") == nil)

    renamed["poster"] = FlutterStandardTypedData(bytes: Data("no picture".utf8))
    #expect(await call(bridge, "update", ["items": [renamed]]) as? [String] == [])
  }

  /// The name is known at once, the poster only later.
  @Test func siriHearsOfALatePoster() async throws {
    defer { try? store.clear() }
    let bridge = self.bridge
    _ = await call(bridge, "update", ["items": [film("a", "First")], "suggested": ["a"]])
    #expect(told.value == 1)

    var item = film("a", "First", art: "p1")
    item["poster"] = FlutterStandardTypedData(bytes: try picture())
    _ = await call(bridge, "update", ["items": [item]])
    #expect(told.value == 2)
    _ = await call(bridge, "update", ["items": [film("a", "First", art: "p1")]])
    #expect(told.value == 2)

    // Nobody asked for this one.
    _ = await call(bridge, "update", ["items": [film("b", "Second")]])
    #expect(told.value == 2)
  }

  @Test func clearLeavesNothingEvenWithoutSpotlight() async throws {
    let bridge = self.bridge
    _ = await call(bridge, "update", ["items": [film("a", "First")], "suggested": ["a"]])
    index.down = true
    #expect(await call(bridge, "clear") is FlutterError)
    #expect(store.read() == nil)
    #expect(!FileManager.default.fileExists(atPath: store.directory.path))
    // Siri forgets the names, too.
    #expect(told.value == 2)
    index.down = false
    #expect(await call(bridge, "clear") == nil)
    #expect(index.titles.isEmpty)
  }

  @Test func aTitleSpotlightDidNotTakeIsNotKept() async {
    let bridge = self.bridge
    index.down = true
    #expect(await call(bridge, "update", ["items": [film("a", "First")]]) is FlutterError)
    #expect(store.read() == nil)
  }

  @Test func aLostSpotlightIsFilledFromTheCatalog() async {
    defer { try? store.clear() }
    let bridge = self.bridge
    _ = await call(bridge, "update", ["items": [film("a", "First"), film("b", "Second")]])
    index.titles = [:]
    await withCheckedContinuation { done in bridge.reindex(["b", "gone"]) { done.resume() } }
    #expect(index.titles.keys.sorted() == ["b"])
    await withCheckedContinuation { done in bridge.reindex(nil) { done.resume() } }
    #expect(index.titles.count == 2)
  }

  @Test func theSearchForgivesCaseAccentsAndOrder() {
    var catalog = TitleCatalog(language: "en")
    for (id, title, original) in [
      ("1", "Harbor Lights", nil), ("2", "Lights", nil), ("3", "Lights of the Harbor", nil),
      ("4", "Тихая орбита", "The Quiet Örbit"),
    ] as [(String, String, String?)] {
      catalog.titles[id] = CatalogTitle(id: id, title: title, original: original, show: false)
    }
    catalog.suggested = ["3"]
    #expect(catalog.search("lights").map(\.id) == ["2", "3", "1"])
    #expect(catalog.search("harbor LIGHTS").map(\.id) == ["1", "3"])
    #expect(catalog.search("quiet orbit").map(\.id) == ["4"])
    #expect(catalog.search("тихая").map(\.id) == ["4"])
    #expect(catalog.search("nothing").isEmpty)
    #expect(catalog.search(" ").isEmpty)
    #expect(catalog.search("lights", limit: 1).count == 1)
  }

  @Test func anotherLanguageStartsOver() throws {
    defer { try? store.clear() }
    var catalog = TitleCatalog(language: "xx")
    catalog.titles["a"] = CatalogTitle(id: "a", title: "First", show: false)
    try store.write(catalog)
    #expect(store.read() == nil)
  }

  @Test func linksKeepEverySign() {
    #expect(SystemLink.item("show:a b/c") == "kinolune://item/show%3Aa%20b%2Fc")
    #expect(SystemLink.play("m1") == "kinolune://play/m1")
    #expect(SystemLink.search("a+b & c") == "kinolune://search?q=a%2Bb%20%26%20c")
  }

  @Test func aResultOfSpotlightOpensItsPage() {
    let found = NSUserActivity(activityType: CSSearchableItemActionType)
    found.userInfo = [CSSearchableItemActivityIdentifier: "m1"]
    #expect(SystemLink.of(found) == "kinolune://item/m1")
    #expect(SystemLink.of(NSUserActivity(activityType: "app.kinolune.other")) == nil)
  }

  @Test func aTapThatComesTwiceOpensOnePage() {
    var echo = LinkEcho()
    let tap1 = echo.isNew("kinolune://item/m1", at: 10)
    #expect(tap1)
    let tap2 = echo.isNew("kinolune://item/m1", at: 11)
    #expect(!tap2)
    let tap3 = echo.isNew("kinolune://item/m2", at: 11.5)
    #expect(tap3)
    let tap4 = echo.isNew("kinolune://item/m1", at: 12)
    #expect(tap4)
    let tap5 = echo.isNew("kinolune://item/m1", at: 12 + LinkEcho.time)
    #expect(tap5)
  }

  @Test func spotlightShowsNameYearAndPoster() {
    let title = CatalogTitle(
      id: "m1", title: "First", original: "Primero", year: 2031, show: false, art: "p")
    let item = TitleSpotlight.item(title, poster: Data([1]))
    #expect(item.uniqueIdentifier == "m1")
    #expect(item.domainIdentifier == TitleSpotlight.domain)
    #expect(item.attributeSet.title == "First")
    #expect(item.attributeSet.alternateNames == ["Primero"])
    #expect(item.attributeSet.contentDescription?.hasPrefix("2031 · ") == true)
    #expect(item.attributeSet.thumbnailData == Data([1]))
  }

  @available(iOS 16.0, macOS 13.0, *)
  @Test func siriFindsNothingWithoutACatalog() throws {
    #expect(TitleQuery.entities(store) { $0.search("first") }.isEmpty)
    defer { try? store.clear() }
    var catalog = TitleCatalog(language: TitleStore.language)
    catalog.titles["a"] = CatalogTitle(id: "a", title: "First", year: 2031, show: true)
    try store.write(catalog)
    let found = TitleQuery.entities(store) { $0.search("first") }
    #expect(found.map(\.id) == ["a"])
    #expect(found.first?.details.hasPrefix("2031 · ") == true)
  }

  @Test func aTestHostDoesNotTouchTheRealSpotlight() {
    #expect(!SystemIndexBridge.ownLibrary(["XCTestConfigurationFilePath": "x"]))
    #expect(SystemIndexBridge.ownLibrary([:]))
    #if os(macOS)
      #expect(!SystemIndexBridge.ownLibrary(["CFFIXED_USER_HOME": "/x"]))
    #endif
  }
}
