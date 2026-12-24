// SPDX-License-Identifier: MPL-2.0
// UI-040: the home screen widget «Continue Watching» on the channel
// `app.kinolune/continue_widget` (lib/platform/continue_widget.dart):
// `supported` answers whether there is a widget to write for, `publish`
// writes the snapshot and answers with the posters it lacks, `clear` takes it
// away. The rules of what may be shown are in Dart.
// UI-078: a member of the Mac app, too (its widget is on the desktop).
import WidgetKit
import os

#if os(macOS)
import AppKit
import FlutterMacOS
#else
import Flutter
import UIKit
#endif

final class ContinueWidgetBridge: NSObject {
  static let shared = ContinueWidgetBridge()
  /// The kind of the widget (RemoteActivity/ContinueWidget.swift).
  static let kind = "ContinueWidget"

  private static let log = Logger(subsystem: "app.kinolune", category: "continue-widget")

  private let store: ContinueStore?
  private let reload: () -> Void
  /// In order: a «clear» must not be overtaken by an older «publish».
  private let queue = DispatchQueue(label: "app.kinolune.continue-widget", qos: .utility)
  private var channel: FlutterMethodChannel?

  init(
    store: ContinueStore? = ContinueWidgetBridge.sharedStore(),
    reload: @escaping () -> Void = {
      WidgetCenter.shared.reloadTimelines(ofKind: ContinueWidgetBridge.kind)
      #if os(iOS)
      if #available(iOS 18.0, *) {
        ControlCenter.shared.reloadControls(ofKind: ContinueTitleIntent.controlKind)
      }
      #endif
    }
  ) {
    self.store = store
    self.reload = reload
  }

  /// The widget needs iOS 17 and the App Group, on a Mac macOS 14.
  static func sharedStore() -> ContinueStore? {
    guard #available(iOS 17.0, macOS 14.0, *) else { return nil }
    return ContinueStore.shared()
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/continue_widget", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "supported":
      result(store != nil)
    case "publish", "clear":
      guard let store else {
        result(nil)
        return
      }
      #if os(iOS)
      // The app may be on its way to sleep.
      let task = UIApplication.shared.beginBackgroundTask(withName: "continue-widget")
      #endif
      queue.async { [reload] in
        let answer: Any?
        do {
          var changed = false
          if call.method == "clear" {
            changed = try store.clear()
            answer = nil
            if changed { Self.log.info("cleared") }
          } else {
            let (snapshot, posters) = Self.parse(call.arguments)
            changed = snapshot.items.isEmpty
              ? try store.clear() : try store.write(snapshot, posters: posters)
            answer = store.missing()
            if changed { Self.log.info("written: \(snapshot.items.count) items") }
          }
          if changed { reload() }
        } catch {
          // Better nothing than something old.
          _ = try? store.clear()
          reload()
          answer = FlutterError(code: "write", message: "\(error)", details: nil)
        }
        DispatchQueue.main.async {
          result(answer)
          #if os(iOS)
          UIApplication.shared.endBackgroundTask(task)
          #endif
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// The snapshot and the posters (as JPEG) of a `publish`.
  static func parse(_ arguments: Any?) -> (ContinueSnapshot, [String: Data]) {
    let args = arguments as? [String: Any] ?? [:]
    var snapshot = ContinueSnapshot()
    for item in (args["items"] as? [[String: Any]] ?? []).prefix(ContinueStore.limit) {
      guard let id = item["id"] as? String, !id.isEmpty, let title = item["title"] as? String
      else { continue }
      snapshot.items.append(
        ContinueSnapshot.Item(
          id: id, title: String(title.prefix(100)),
          season: item["season"] as? Int, episode: item["episode"] as? Int,
          percent: item["percent"] as? Int,
          poster: (item["poster"] as? String).flatMap { isName($0) ? $0 : nil }))
    }
    var posters: [String: Data] = [:]
    for (name, data) in args["posters"] as? [String: FlutterStandardTypedData] ?? [:]
    where isName(name) {
      posters[name] = jpeg(data.data)
    }
    return (snapshot, posters)
  }

  private static func jpeg(_ png: Data) -> Data? {
    #if os(macOS)
    return NSBitmapImageRep(data: png)?
      .representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    #else
    return UIImage(data: png)?.jpegData(compressionQuality: 0.8)
    #endif
  }

  /// A plain file name, never a path.
  private static func isName(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 64
      && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
  }
}
