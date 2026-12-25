// SPDX-License-Identifier: MPL-2.0
import Flutter
import Foundation
import Testing
import UIKit

@testable import Runner

/// UI-040: the snapshot of the home screen widget, in a folder of its own.
struct ContinueWidgetTests {
  private let store = ContinueStore(
    directory: FileManager.default.temporaryDirectory
      .appendingPathComponent("continue-\(UUID().uuidString)"))

  private func item(_ id: String, poster: String? = nil, percent: Int = 40) -> [String: Any] {
    [
      "id": id, "title": "Title \(id)", "season": NSNull(), "episode": NSNull(),
      "percent": percent, "poster": poster ?? NSNull() as Any,
    ]
  }

  private func png(_ color: UIColor) -> FlutterStandardTypedData {
    let size = CGSize(width: 20, height: 30)
    let image = UIGraphicsImageRenderer(size: size).image {
      color.setFill()
      $0.fill(CGRect(origin: .zero, size: size))
    }
    return FlutterStandardTypedData(bytes: image.pngData()!)
  }

  @MainActor
  private func call(
    _ bridge: ContinueWidgetBridge, _ method: String, _ args: Any? = nil
  ) async -> Any? {
    await withCheckedContinuation { done in
      bridge.handle(FlutterMethodCall(methodName: method, arguments: args)) {
        nonisolated(unsafe) let answer = $0
        done.resume(returning: answer)
      }
    }
  }

  @MainActor @Test func theTimelineReadsWhatTheAppWrote() async throws {
    var reloads = 0
    let bridge = ContinueWidgetBridge(store: store, reload: { reloads += 1 })
    #expect(await call(bridge, "supported") as? Bool == true)
    #expect(ContinueContent.load(store) == .empty)

    let args: [String: Any] = ["items": [item("m1", poster: "pa"), item("m2")], "posters": [:]]
    #expect(await call(bridge, "publish", args) as? [String] == ["pa"])
    guard case .items(let items) = ContinueContent.load(store) else {
      Issue.record("no items")
      return
    }
    #expect(items.map(\.id) == ["m1", "m2"])
    #expect(items[0].percent == 40 && items[0].season == nil)
    #expect(reloads == 1)

    // The poster follows; the same again is no news for the widget.
    var full = args
    full["posters"] = ["pa": png(.red)]
    #expect(await call(bridge, "publish", full) as? [String] == [])
    #expect(UIImage(contentsOfFile: store.poster("pa").path) != nil)
    #expect(reloads == 2)
    _ = await call(bridge, "publish", args)
    _ = await call(bridge, "publish", full)
    #expect(reloads == 2)
  }

  @MainActor @Test func clearLeavesNothing() async {
    var reloads = 0
    let bridge = ContinueWidgetBridge(store: store, reload: { reloads += 1 })
    let args: [String: Any] = ["items": [item("m1", poster: "pa")], "posters": ["pa": png(.red)]]
    _ = await call(bridge, "publish", args)
    _ = await call(bridge, "clear")
    #expect(ContinueContent.load(store) == .empty)
    #expect(!FileManager.default.fileExists(atPath: store.directory.path))
    #expect(reloads == 2)
    _ = await call(bridge, "clear")
    #expect(reloads == 2)
    // An empty row is the same as nothing.
    _ = await call(bridge, "publish", args)
    _ = await call(bridge, "publish", ["items": [[String: Any]](), "posters": [:]] as [String: Any])
    #expect(!FileManager.default.fileExists(atPath: store.directory.path))
  }

  @MainActor @Test func postersOfOldTitlesGo() async throws {
    let bridge = ContinueWidgetBridge(store: store, reload: {})
    _ = await call(
      bridge, "publish",
      [
        "items": [item("m1", poster: "pa"), item("m2", poster: "pb")],
        "posters": ["pa": png(.red), "pb": png(.blue), "pc": png(.green)],
      ] as [String: Any])
    let names = { try FileManager.default.contentsOfDirectory(atPath: self.store.posters.path).sorted() }
    #expect(try names() == ["pa.jpg", "pb.jpg"])
    _ = await call(
      bridge, "publish", ["items": [item("m2", poster: "pb")], "posters": [:]] as [String: Any])
    #expect(try names() == ["pb.jpg"])
  }

  /// A build without the App Group entitlement, or iOS before 17.
  @MainActor @Test func withoutTheContainerNothingHappens() async {
    let bridge = ContinueWidgetBridge(store: nil, reload: { Issue.record("reloaded") })
    #expect(await call(bridge, "supported") as? Bool == false)
    #expect(await call(bridge, "publish", ["items": [item("m1")]]) == nil)
    #expect(await call(bridge, "clear") == nil)
    #expect(ContinueContent.load(nil) == .unavailable)
  }

  @Test func onlyWhatTheWidgetShowsIsTaken() {
    let many = (1...12).map { item("m\($0)", poster: $0 == 1 ? "../secret" : nil) }
    let (snapshot, posters) = ContinueWidgetBridge.parse(
      ["items": many + [["title": "no id"]], "posters": ["../secret": png(.red)]] as [String: Any])
    #expect(snapshot.items.count == ContinueStore.limit)
    #expect(snapshot.items[0].poster == nil && posters.isEmpty)
  }

  @Test func aLinkKeepsTheIdWhole() {
    let link = { ContinueSnapshot.Item(id: $0, title: "").link?.absoluteString }
    #expect(link("m42") == "kinolune://play/m42")
    #expect(link("a b/c?d") == "kinolune://play/a%20b%2Fc%3Fd")
  }

  @Test func aSnapshotOfAnotherVersionIsIgnored() throws {
    var snapshot = ContinueSnapshot(items: [.init(id: "m1", title: "One")])
    snapshot.version = ContinueSnapshot.currentVersion + 1
    _ = try store.write(snapshot, posters: [:])
    #expect(ContinueContent.load(store) == .empty)
  }
}
