// SPDX-License-Identifier: MPL-2.0
// UI-040 (ADR-NNNN): what the app hands to the home screen widget «Continue
// Watching». A member of both targets.
//
// The app writes a small JSON file and ready-made posters into the App Group
// container, on a Mac into its own folder (UI-078); the widget only reads
// them. No file means an empty widget: App Lock, a profile with a PIN,
// nothing started.
import Foundation

struct ContinueSnapshot: Codable, Equatable {
  /// Files of another version are ignored (the app writes a new one).
  static let currentVersion = 1

  struct Item: Codable, Equatable {
    /// Library id of `kinolune://play/<id>`.
    var id: String
    /// The film, or the show of an episode.
    var title: String
    var season: Int?
    var episode: Int?
    /// Watched part, 1…100.
    var percent: Int?
    /// Name of the poster file, without an extension.
    var poster: String?

    /// Resumes the item (lib/platform/app_links.dart).
    var link: URL? {
      var parts = URLComponents()
      parts.scheme = "kinolune"
      parts.host = "play"
      var allowed = CharacterSet.urlPathAllowed
      allowed.remove(charactersIn: "/;")
      guard let path = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
      parts.percentEncodedPath = "/" + path
      return parts.url
    }
  }

  var version = ContinueSnapshot.currentVersion
  var items: [Item] = []
}

/// The files of the snapshot in the App Group container.
struct ContinueStore: Equatable {
  /// App Group of the app and its widgets (Runner/AppGroup.entitlements).
  static let appGroup = "group.app.kinolune"
  /// Cards of the largest widget.
  static let limit = 8

  let directory: URL

  var file: URL { directory.appendingPathComponent("continue.json") }
  var posters: URL { directory.appendingPathComponent("posters", isDirectory: true) }

  init(directory: URL) { self.directory = directory }

  /// The shared store; nil in a build without the App Group entitlement.
  static func shared(fileManager: FileManager = .default) -> ContinueStore? {
    #if os(macOS)
    // UI-078: a build without a team has no App Group, and the app has no
    // sandbox. The widget may read this one folder (its entitlements).
    let support =
      Bundle.main.bundleURL.pathExtension == "appex"
      ? realHome()?.appendingPathComponent("Library/Application Support", isDirectory: true)
      : fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    return support.map {
      ContinueStore(directory: $0.appendingPathComponent(macFolder, isDirectory: true))
    }
    #else
    return fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroup).map {
      ContinueStore(directory: $0.appendingPathComponent("ContinueWidget", isDirectory: true))
    }
    #endif
  }

  #if os(macOS)
  /// In Application Support; the same path is in the entitlements of the
  /// widget (packaging/app/macos/entitlements).
  static let macFolder = "app.kinolune/ContinueWidget"

  /// The home folder of the person: in a sandbox `NSHomeDirectory` is the
  /// container of the widget.
  private static func realHome() -> URL? {
    guard let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir else { return nil }
    return URL(fileURLWithPath: String(cString: path), isDirectory: true)
  }
  #endif

  func poster(_ name: String) -> URL {
    posters.appendingPathComponent(name).appendingPathExtension("jpg")
  }

  /// The snapshot; nil when there is none, or it is of another version.
  func read() -> ContinueSnapshot? {
    guard let data = try? Data(contentsOf: file),
      let snapshot = try? JSONDecoder().decode(ContinueSnapshot.self, from: data),
      snapshot.version == ContinueSnapshot.currentVersion, !snapshot.items.isEmpty
    else { return nil }
    return snapshot
  }

  /// Writes `snapshot` with the new posters (JPEG by name) and drops the
  /// posters it does not use. False when the widget shows all of it already.
  func write(_ snapshot: ContinueSnapshot, posters new: [String: Data]) throws -> Bool {
    let fm = FileManager.default
    let used = Set(snapshot.items.compactMap(\.poster))
    let fresh = new.filter { name, data in
      used.contains(name) && (try? Data(contentsOf: poster(name))) != data
    }
    let there = (try? fm.contentsOfDirectory(atPath: posters.path)) ?? []
    let unused = there.filter { !used.contains(($0 as NSString).deletingPathExtension) }
    guard read() != snapshot || !fresh.isEmpty || !unused.isEmpty else { return false }

    try fm.createDirectory(at: posters, withIntermediateDirectories: true)
    // What somebody watches does not belong in a backup of the device.
    var place = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try place.setResourceValues(values)

    for (name, data) in fresh { try data.write(to: poster(name), options: .atomic) }
    try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
    for name in unused { try fm.removeItem(at: posters.appendingPathComponent(name)) }
    return true
  }

  /// Posters of the snapshot that are not here.
  func missing() -> [String] {
    var out: [String] = []
    for name in read()?.items.compactMap(\.poster) ?? []
    where !out.contains(name) && !FileManager.default.fileExists(atPath: poster(name).path) {
      out.append(name)
    }
    return out
  }

  /// Takes everything off the home screen. False when nothing was there.
  func clear() throws -> Bool {
    guard FileManager.default.fileExists(atPath: directory.path) else { return false }
    try FileManager.default.removeItem(at: directory)
    return true
  }
}

/// What the timeline of the widget shows.
enum ContinueContent: Equatable {
  case items([ContinueSnapshot.Item])
  /// Nothing started, or it may not be shown: the widget does not tell which.
  case empty
  /// A build without the App Group: the app cannot reach the widget.
  case unavailable

  static func load(_ store: ContinueStore?) -> ContinueContent {
    guard let store else { return .unavailable }
    guard let snapshot = store.read() else { return .empty }
    return .items(Array(snapshot.items.prefix(ContinueStore.limit)))
  }
}
