// SPDX-License-Identifier: MPL-2.0
import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// UI-079 on the channel `app.kinolune/open-files`
/// (lib/platform/open_recent.dart): «File → Open…» and «Open Recent».
///
/// - `panel`: the open panel; answers the chosen files as `file://` URIs;
/// - `note`, `recents`, `openRecent`, `forget`: the files opened last, for
///   each profile (``RecentFiles``);
/// - `places`: the file as the library may know it: `path` with composed
///   letters and `share`, its place on the server of a mounted share.
///
/// macOS has a list of its own (`NSDocumentController`), but shows it in the
/// Dock and in the Apple menu, past App Lock and the profiles: not used.
final class OpenFiles: NSObject {
  static let shared = OpenFiles()

  private weak var window: NSWindow?
  private var channel: FlutterMethodChannel?
  private let recents = RecentFiles()

  /// A bookmark of a disk that sleeps takes its time.
  private let queue = DispatchQueue(label: "app.kinolune.open-files")

  func attach(_ messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    let channel = FlutterMethodChannel(
      name: "app.kinolune/open-files", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      let args = call.arguments as? [String: Any] ?? [:]
      let profile = args["profile"] as? String ?? ""
      let path = args["path"] as? String ?? ""
      switch call.method {
      case "panel":
        self.panel(result)
      case "note":
        let paths = args["paths"] as? [String] ?? []
        self.answer(result) {
          // The first file ends up on top.
          for path in paths.prefix(RecentFiles.limit).reversed() {
            self.recents.note(path, profile: profile)
          }
          return self.recents.list(profile: profile)
        }
      case "recents":
        self.answer(result) { self.recents.list(profile: profile) }
      case "openRecent":
        self.answer(result) { self.recents.open(path, profile: profile)?.absoluteString }
      case "forget":
        self.answer(result) {
          self.recents.forget(profile: profile)
          return nil
        }
      case "places":
        self.answer(result) {
          var places = ["path": path.precomposedStringWithCanonicalMapping]
          places["share"] = MountedShare.place(of: path)
          return places
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  private func answer(_ result: @escaping FlutterResult, _ work: @escaping () -> Any?) {
    queue.async {
      let value = work()
      DispatchQueue.main.async { result(value) }
    }
  }

  private func panel(_ result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    panel.allowedContentTypes = Self.types
    let done = { (answer: NSApplication.ModalResponse) in
      result(answer == .OK ? panel.urls.map(\.absoluteString) : [String]())
    }
    if let window, window.isVisible, window.attachedSheet == nil {
      panel.beginSheetModal(for: window, completionHandler: done)
    } else {
      panel.begin(completionHandler: done)
    }
  }

  /// Video, music and subtitles; the extensions are those the system may
  /// have no type for.
  static let types: [UTType] =
    [.movie, .audio, .audiovisualContent]
    + [
      "mkv", "mk3d", "webm", "ogv", "wmv", "flv", "avi", "divx", "rmvb", "asf", "ts", "mts", "m2ts",
      "vob", "mka", "ogg", "oga", "opus", "flac", "wma", "ape", "wv", "dsf", "dff", "alac",
      "srt", "ass", "ssa", "vtt", "sub", "sup",
    ].compactMap { UTType(filenameExtension: $0) }
}

/// The files opened last, newest first, for each profile. A bookmark keeps the
/// right to read a file in the sandboxed build and finds a file that moved.
final class RecentFiles {
  static let limit = 10
  private static let key = "openRecentFiles"

  private let defaults: UserDefaults
  /// Open files stay readable while the app runs.
  private var scoped: Set<URL> = []

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// `path` and `name` of every file; the disks are not touched.
  func list(profile: String) -> [[String: String]] {
    entries(profile).compactMap { entry in
      guard let path = entry["path"] as? String else { return nil }
      return ["path": path, "name": (path as NSString).lastPathComponent]
    }
  }

  func note(_ path: String, profile: String) {
    let url = URL(fileURLWithPath: path)
    guard let bookmark = Self.bookmark(url) else { return }
    var all: [[String: Any]] = [["path": path, "bookmark": bookmark]]
    all += entries(profile).filter { $0["path"] as? String != path }
    save(Array(all.prefix(Self.limit)), profile)
  }

  /// The file where it is now; nil when it is not there. It stays in the list:
  /// its disk may come back.
  func open(_ path: String, profile: String) -> URL? {
    guard let entry = entries(profile).first(where: { $0["path"] as? String == path })
    else { return nil }
    let url =
      (entry["bookmark"] as? Data).flatMap(Self.resolve) ?? URL(fileURLWithPath: path)
    if !scoped.contains(url), url.startAccessingSecurityScopedResource() { scoped.insert(url) }
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  func forget(profile: String) {
    save([], profile)
  }

  private func entries(_ profile: String) -> [[String: Any]] {
    defaults.dictionary(forKey: Self.key)?[profile] as? [[String: Any]] ?? []
  }

  private func save(_ entries: [[String: Any]], _ profile: String) {
    var all = defaults.dictionary(forKey: Self.key) ?? [:]
    all[profile] = entries.isEmpty ? nil : entries
    defaults.set(all, forKey: Self.key)
  }

  /// With a security scope where the system gives one, plain otherwise.
  private static func bookmark(_ url: URL) -> Data? {
    (try? url.bookmarkData(
      options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
      includingResourceValuesForKeys: nil, relativeTo: nil))
      ?? (try? url.bookmarkData())
  }

  private static func resolve(_ data: Data) -> URL? {
    var stale = false
    return
      (try? URL(
        resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
        relativeTo: nil, bookmarkDataIsStale: &stale))
      ?? (try? URL(
        resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
        relativeTo: nil, bookmarkDataIsStale: &stale))
  }
}

/// A share the Finder mounted: the library knows its files by the address of
/// the server, not by `/Volumes/…`.
enum MountedShare {
  /// `/share/folder/film.mkv` on an SMB server; nil for any other file. The
  /// server is left out: the Finder and the library may name it differently.
  static func place(of path: String) -> String? {
    let url = URL(fileURLWithPath: path)
    guard
      let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeURLForRemountingKey]),
      let volume = values.volume, let remote = values.volumeURLForRemounting,
      remote.scheme?.lowercased() == "smb"
    else { return nil }
    return place(of: path, volume: volume.path, share: remote.path)
  }

  /// Names composed, as servers keep them: the Finder may take «й» apart.
  static func place(of path: String, volume: String, share: String) -> String? {
    guard path.hasPrefix(volume + "/") else { return nil }
    let share = share.hasSuffix("/") ? String(share.dropLast()) : share
    return (share + path.dropFirst(volume.count)).precomposedStringWithCanonicalMapping
  }
}
