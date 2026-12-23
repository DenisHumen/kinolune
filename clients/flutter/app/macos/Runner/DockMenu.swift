// SPDX-License-Identifier: MPL-2.0
// UI-078: the menu of the Dock icon on the channel `app.kinolune/shortcuts`
// (lib/platform/system_shortcuts.dart): `set` brings the started titles and
// Search, each with a `kinolune://` link, and the words of Play and Pause;
// `togglePlay` goes back to Dart. macOS asks for the menu at each click.
import Cocoa
import FlutterMacOS
import MediaPlayer

final class DockMenu: NSObject {
  static let shared = DockMenu()

  struct Item: Equatable {
    /// `title` or `search`: a line between the kinds.
    var kind: String
    var title: String
    var link: String
  }

  private(set) var items: [Item] = []
  private var play = ""
  private var pause = ""

  private let playback: () -> MPNowPlayingPlaybackState
  private let open: (String) -> Void
  private var channel: FlutterMethodChannel?
  private weak var window: NSWindow?

  init(
    playback: @escaping () -> MPNowPlayingPlaybackState = {
      // Set by pa_media_session; stopped when no player is open.
      MPNowPlayingInfoCenter.default().playbackState
    },
    open: @escaping (String) -> Void = { LaunchLinks.shared.open([$0]) }
  ) {
    self.playback = playback
    self.open = open
  }

  func attach(_ messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    let channel = FlutterMethodChannel(
      name: "app.kinolune/shortcuts", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    guard call.method == "set" else { return result(FlutterMethodNotImplemented) }
    let args = call.arguments as? [String: Any] ?? [:]
    items = (args["items"] as? [[String: Any]] ?? []).compactMap { item in
      guard let kind = item["kind"] as? String, let title = item["title"] as? String,
        let link = item["link"] as? String
      else { return nil }
      let words = [title, item["subtitle"] as? String].compactMap { $0 }
      return Item(kind: kind, title: words.joined(separator: " — "), link: link)
    }
    play = args["play"] as? String ?? ""
    pause = args["pause"] as? String ?? ""
    result(nil)
  }

  /// Nil until Dart has sent something: the system's items alone.
  func menu() -> NSMenu? {
    guard !items.isEmpty else { return nil }
    let menu = NSMenu()
    var last: String?
    for item in items {
      if let last, last != item.kind { menu.addItem(.separator()) }
      last = item.kind
      let entry = NSMenuItem(
        title: item.title, action: #selector(openLink(_:)), keyEquivalent: "")
      entry.target = self
      entry.representedObject = item.link
      menu.addItem(entry)
    }
    let word: String
    switch playback() {
    case .playing: word = pause
    case .paused: word = play
    default: word = ""
    }
    if !word.isEmpty {
      let entry = NSMenuItem(title: word, action: #selector(togglePlay(_:)), keyEquivalent: "")
      entry.target = self
      menu.addItem(entry)
    }
    return menu
  }

  @objc private func openLink(_ sender: NSMenuItem) {
    guard let link = sender.representedObject as? String else { return }
    NSApp.activate(ignoringOtherApps: true)
    if let window {
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    }
    open(link)
  }

  /// The window stays where it is.
  @objc private func togglePlay(_ sender: NSMenuItem) {
    channel?.invokeMethod("togglePlay", arguments: nil)
  }
}
