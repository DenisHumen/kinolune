// SPDX-License-Identifier: MPL-2.0
import Cocoa
import FlutterMacOS
import MediaPlayer
import Testing

@testable import Kinolune

/// UI-078: the menu of the Dock icon.
struct DockMenuTests {
  private let args: [String: Any] = [
    "items": [
      [
        "kind": "title", "title": "Harbor Lights", "subtitle": "S2 · E5",
        "link": "kinolune://play/e5",
      ],
      ["kind": "title", "title": "The Quiet Orbit", "link": "kinolune://play/m1"],
      ["kind": "search", "title": "Search", "link": "kinolune://search"],
      ["kind": "title", "title": "No link"],
    ],
    "play": "Play", "pause": "Pause",
  ]

  /// The words of the menu; a separator is «-».
  @MainActor private func words(_ dock: DockMenu) -> [String] {
    (dock.menu()?.items ?? []).map { $0.isSeparatorItem ? "-" : $0.title }
  }

  @MainActor @Test func titlesThenSearchThenThePlayer() {
    var state = MPNowPlayingPlaybackState.stopped
    let dock = DockMenu(playback: { state }, open: { _ in })
    #expect(dock.menu() == nil)
    dock.handle(FlutterMethodCall(methodName: "set", arguments: args)) { answer in
      #expect(answer == nil)
    }

    let items = ["Harbor Lights — S2 · E5", "The Quiet Orbit", "-", "Search"]
    #expect(words(dock) == items)
    state = .playing
    #expect(words(dock) == items + ["Pause"])
    state = .paused
    #expect(words(dock) == items + ["Play"])
  }

  @MainActor @Test func anItemOpensItsLink() throws {
    var opened: [String] = []
    let dock = DockMenu(playback: { .stopped }, open: { opened.append($0) })
    dock.handle(FlutterMethodCall(methodName: "set", arguments: args)) { _ in }
    let menu = try #require(dock.menu())
    menu.performActionForItem(at: 1)
    menu.performActionForItem(at: 3)
    #expect(opened == ["kinolune://play/m1", "kinolune://search"])
  }
}
