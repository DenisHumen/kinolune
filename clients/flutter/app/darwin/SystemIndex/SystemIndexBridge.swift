// SPDX-License-Identifier: MPL-2.0
// UI-077 (ADR-NNNN): the library for Siri, Shortcuts and Spotlight on the
// channel `app.kinolune/system_index` (lib/platform/system_index.dart):
// `supported` answers whether it may be written, `state` with the titles that
// are there, `update` puts, removes and suggests titles and answers with
// those whose poster was taken, `clear` takes everything away. What may be
// shown at all is decided in Dart.
import AppIntents
import CoreSpotlight
import Foundation
import ImageIO
import os

#if os(macOS)
  import FlutterMacOS
#else
  import Flutter
  import UIKit
#endif

final class SystemIndexBridge: NSObject {
  static let shared = SystemIndexBridge()

  private static let log = Logger(subsystem: "app.kinolune", category: "system-index")

  private let store: TitleStore
  private let index: TitleIndex
  private let supported: Bool
  private let suggest: () -> Void
  /// In order: a «clear» must not be overtaken by an older «update».
  private let queue = DispatchQueue(label: "app.kinolune.system-index", qos: .utility)
  private var channel: FlutterMethodChannel?

  init(
    store: TitleStore = .shared, index: TitleIndex = TitleSpotlight(),
    supported: Bool = SystemIndexBridge.ownLibrary(ProcessInfo.processInfo.environment),
    suggest: @escaping () -> Void = SystemIndexBridge.tellSiri
  ) {
    self.store = store
    self.index = index
    self.supported = supported
    self.suggest = suggest
  }

  /// Spotlight is one for the user of a Mac: a test host and a run with
  /// another home folder must not write a library of theirs over the real one.
  static func ownLibrary(_ environment: [String: String]) -> Bool {
    #if os(macOS)
      if environment["CFFIXED_USER_HOME"] != nil { return false }
    #endif
    return environment["XCTestConfigurationFilePath"] == nil
  }

  /// Siri asks for the names in «Play …» again.
  static func tellSiri() {
    if #available(iOS 16.0, macOS 13.0, *) { KinoluneShortcuts.updateAppShortcutParameters() }
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/system_index", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    if supported { CSSearchableIndex.default().indexDelegate = self }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let work: () throws -> Any?
    switch call.method {
    case "supported":
      result(supported)
      return
    case "state":
      work = { try self.state() }
    case "update":
      let change = Change(call.arguments)
      work = { try self.update(change) }
    case "clear":
      work = {
        try self.clear()
        return nil
      }
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    // The app may be on its way to sleep.
    let end = Self.keepAwake()
    queue.async {
      let answer: Any?
      do {
        answer = try work()
      } catch {
        Self.log.error("\(call.method, privacy: .public): \(String(describing: error))")
        answer = FlutterError(code: call.method, message: "\(error)", details: nil)
      }
      DispatchQueue.main.async {
        result(answer)
        end()
      }
    }
  }

  /// On the main thread. Spotlight may answer late: iOS stops an app that
  /// does not give the time back when it is over.
  private static func keepAwake() -> () -> Void {
    #if os(iOS)
      var task = UIBackgroundTaskIdentifier.invalid
      let end: () -> Void = {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
      }
      task = UIApplication.shared.beginBackgroundTask(withName: "system-index") { end() }
      return end
    #else
      return {}
    #endif
  }

  // MARK: - On the queue

  private func state() throws -> [[String: Any]] {
    guard let catalog = store.read() else {
      // None, or of another version or language: Spotlight starts over, too.
      try clear()
      return []
    }
    return catalog.titles.values.map { title in
      var row: [String: Any] = ["id": title.id, "title": title.title, "show": title.show]
      row["original"] = title.original
      row["year"] = title.year
      row["art"] = title.art
      return row
    }
  }

  private func update(_ change: Change) throws -> [String] {
    var catalog = store.read() ?? TitleCatalog(language: TitleStore.language)
    let before = catalog

    try index.remove(change.remove)
    for id in change.remove {
      catalog.titles[id] = nil
      store.removePoster(id)
    }

    var taken: [String] = []
    for var title in change.titles {
      let old = catalog.titles[title.id]?.art
      if let picture = change.posters[title.id], let source = picture.source,
        try store.keepPoster(source, for: title.id)
      {
        taken.append(title.id)
      } else if old == nil || old != title.art {
        // The picture of this name is not here.
        if old != nil { store.removePoster(title.id) }
        title.art = nil
      }
      catalog.titles[title.id] = title
    }
    try index.put(change.titles.compactMap { catalog.titles[$0.id] }, poster: store.poster)

    if let suggested = change.suggested { catalog.suggested = suggested }
    // Last: what is in Spotlight and not here is sent again.
    if catalog != before { try store.write(catalog) }
    if catalog.suggested != before.suggested || shown(catalog) != shown(before) { suggest() }
    return taken
  }

  /// What Siri and Spotlight show of the suggested titles. The poster often
  /// comes after the name.
  private func shown(_ catalog: TitleCatalog) -> [[String]] {
    catalog.suggested.compactMap { catalog.titles[$0] }.map {
      [$0.title, $0.details, $0.art ?? ""]
    }
  }

  private func clear() throws {
    let known = store.read() != nil
    // Siri first: the file is ours, and Spotlight may not answer.
    try store.clear()
    if known { suggest() }
    try index.clear()
    if known { Self.log.info("cleared") }
  }

  /// An `update` as it came.
  private struct Change {
    enum Picture {
      case file(String)
      case data(Data)

      var source: CGImageSource? {
        switch self {
        case .file(let path):
          return CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
        case .data(let data):
          return CGImageSourceCreateWithData(data as CFData, nil)
        }
      }
    }

    var titles: [CatalogTitle] = []
    var posters: [String: Picture] = [:]
    var remove: [String] = []
    var suggested: [String]?

    init(_ arguments: Any?) {
      let args = arguments as? [String: Any] ?? [:]
      remove = args["remove"] as? [String] ?? []
      suggested = args["suggested"] as? [String]
      for item in args["items"] as? [[String: Any]] ?? [] {
        guard let id = item["id"] as? String, !id.isEmpty, let title = item["title"] as? String
        else { continue }
        titles.append(
          CatalogTitle(
            id: id, title: title, original: item["original"] as? String,
            year: item["year"] as? Int, show: item["show"] as? Bool ?? false,
            art: item["art"] as? String))
        if let path = item["poster"] as? String {
          posters[id] = .file(path)
        } else if let bytes = item["poster"] as? FlutterStandardTypedData {
          posters[id] = .data(bytes.data)
        }
      }
    }
  }
}

/// Spotlight has lost its index, or some of it.
extension SystemIndexBridge: CSSearchableIndexDelegate {
  func searchableIndex(
    _ searchableIndex: CSSearchableIndex,
    reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void
  ) {
    reindex(nil, acknowledgementHandler)
  }

  func searchableIndex(
    _ searchableIndex: CSSearchableIndex,
    reindexSearchableItemsWithIdentifiers identifiers: [String],
    acknowledgementHandler: @escaping () -> Void
  ) {
    reindex(identifiers, acknowledgementHandler)
  }

  func reindex(_ ids: [String]?, _ done: @escaping () -> Void) {
    queue.async { [store, index] in
      let titles = store.read()?.titles ?? [:]
      var rest = ArraySlice((ids ?? Array(titles.keys)).compactMap { titles[$0] })
      do {
        while !rest.isEmpty {
          try index.put(Array(rest.prefix(100)), poster: store.poster)
          rest = rest.dropFirst(100)
        }
        done()
      } catch {
        // Not acknowledged: Spotlight asks again.
        Self.log.error("reindex: \(String(describing: error))")
      }
    }
  }
}
