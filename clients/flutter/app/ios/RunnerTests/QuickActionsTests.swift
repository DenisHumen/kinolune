// SPDX-License-Identifier: MPL-2.0
import Flutter
import Foundation
import Testing
import UIKit

@testable import Runner

/// UI-078: the quick actions of the icon and the button of Control Center.
struct QuickActionsTests {
  private let args: [String: Any] = [
    "items": [
      [
        "kind": "title", "title": "Harbor Lights", "subtitle": "S2 · E5",
        "link": "kinolune://play/e5",
      ],
      ["kind": "search", "title": "Search", "link": "kinolune://search"],
      ["kind": "downloads", "title": "Downloads", "link": "kinolune://downloads"],
      ["kind": "title", "title": "No link"],
    ]
  ]

  @MainActor @Test func theItemsOpenTheirLinks() {
    var shown: [UIApplicationShortcutItem] = []
    var opened: [String] = []
    let actions = QuickActions(show: { shown = $0 }, open: { opened.append($0) })
    actions.handle(FlutterMethodCall(methodName: "set", arguments: args)) { answer in
      #expect(answer == nil)
    }

    #expect(shown.map(\.localizedTitle) == ["Harbor Lights", "Search", "Downloads"])
    #expect(shown[0].localizedSubtitle == "S2 · E5" && shown[1].localizedSubtitle == nil)
    for item in shown { #expect(actions.perform(item)) }
    #expect(opened == ["kinolune://play/e5", "kinolune://search", "kinolune://downloads"])

    // An item that is not ours goes on to Flutter.
    let other = UIApplicationShortcutItem(type: "other", localizedTitle: "Other")
    #expect(!actions.perform(other))
    #expect(opened.count == 3)

    // Without items the menu is empty.
    actions.handle(FlutterMethodCall(methodName: "set", arguments: nil)) { _ in }
    #expect(shown.isEmpty)
  }

  @available(iOS 18.0, *)
  @Test func theButtonOpensTheTitleOfTheSnapshot() throws {
    let store = ContinueStore(
      directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("control-\(UUID().uuidString)"))
    #expect(ContinueTitleIntent.link(in: nil) == nil)
    #expect(ContinueTitleIntent.link(in: store) == nil)
    let snapshot = ContinueSnapshot(items: [
      .init(id: "m1", title: "One"), .init(id: "m2", title: "Two"),
    ])
    #expect(try store.write(snapshot, posters: [:]))
    #expect(ContinueTitleIntent.link(in: store) == "kinolune://play/m1")
    // A lock takes the snapshot away: the app is just open.
    #expect(try store.clear())
    #expect(ContinueTitleIntent.link(in: store) == nil)
  }
}
