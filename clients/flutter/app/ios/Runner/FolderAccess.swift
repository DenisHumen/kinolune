import Flutter
import UIKit
import UniformTypeIdentifiers

/// BUG-216: folders outside the app. The path alone does not let the app in,
/// so the runner shows the picker itself, keeps the bookmark of the chosen
/// folder and opens it on every start and when the app comes back (channel
/// `app.kinolune/folders`, lib/platform/folder_access.dart).
final class FolderAccess: NSObject, UIDocumentPickerDelegate {
  static let shared = FolderAccess()

  /// Path → bookmark.
  private let bookmarks = FolderBookmarks(defaults: .standard)
  private var answer: FlutterResult?

  func attach(_ messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "app.kinolune/folders", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self else { return result(nil) }
        switch call.method {
        case "pick":
          self.pick(result)
        case "restore":
          // Opening a folder of iCloud Drive or of a drive may take a while.
          DispatchQueue.global(qos: .userInitiated).async {
            let moved = self.bookmarks.open()
            DispatchQueue.main.async { result(moved) }
          }
        case "followed":
          self.bookmarks.follow(call.arguments as? [String: String] ?? [:])
          result(nil)
        case "forget":
          if let path = call.arguments as? String { self.bookmarks.forget(path) }
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }

  private func pick(_ result: @escaping FlutterResult) {
    answer?(nil)
    answer = result
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    picker.delegate = self
    picker.overrideUserInterfaceStyle = .dark
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
    var top = window?.rootViewController
    while let next = top?.presentedViewController { top = next }
    guard let top else { return finish(nil) }
    top.present(picker, animated: true)
  }

  func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    if let url = urls.first { bookmarks.keep(url) }
    finish(urls.first?.path)
  }

  func documentPickerWasCancelled(_ picker: UIDocumentPickerViewController) {
    finish(nil)
  }

  private func finish(_ path: String?) {
    answer?(path)
    answer = nil
  }
}

/// The bookmarks of the chosen folders, by the path the app knows them by.
final class FolderBookmarks {
  private static let key = "folder-bookmarks"
  private let defaults: UserDefaults
  private let lock = NSLock()
  /// Open while the app runs: the core reads them at any time.
  private var opened: [String: URL] = [:]

  init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  private var stored: [String: Data] {
    get { defaults.dictionary(forKey: Self.key) as? [String: Data] ?? [:] }
    set { defaults.set(newValue, forKey: Self.key) }
  }

  var paths: [String] { lock.withLock { stored.keys.sorted() } }

  func keep(_ url: URL) {
    lock.withLock {
      let open = url.startAccessingSecurityScopedResource()
      do {
        stored[url.path] = try url.bookmarkData()
        if open { opened.updateValue(url, forKey: url.path)?.stopAccessingSecurityScopedResource() }
      } catch {
        // Readable until the app is closed.
        NSLog("No bookmark for the folder: \(error)")
      }
    }
  }

  /// Opens every folder that is not open or no longer answers (a drive that
  /// was connected again needs a new access); those found at another path, old
  /// to new. They are told again on every call until `follow`: the answer of a
  /// slow one may have come too late. One that is not there now keeps its
  /// bookmark for the next call (BUG-266).
  func open() -> [String: String] {
    // Finding a folder may take a while: not under the lock.
    let (known, open) = lock.withLock { (stored, opened) }
    var moved: [String: String] = [:]
    for (path, bookmark) in known {
      if let url = open[path], (try? url.checkResourceIsReachable()) == true {
        if url.path != path { moved[path] = url.path }
        continue
      }
      var stale = false
      guard let url = try? URL(
        resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil,
        bookmarkDataIsStale: &stale)
      else { continue }
      let access = url.startAccessingSecurityScopedResource()
      let wanted = lock.withLock {
        // Forgotten or followed meanwhile: it must not come back.
        guard stored[path] != nil else { return false }
        if access { opened.updateValue(url, forKey: path)?.stopAccessingSecurityScopedResource() }
        if stale, let fresh = try? url.bookmarkData() { stored[path] = fresh }
        return true
      }
      guard wanted else {
        if access { url.stopAccessingSecurityScopedResource() }
        continue
      }
      if url.path != path { moved[path] = url.path }
    }
    return moved
  }

  /// The app knows these folders by their new paths now.
  func follow(_ moved: [String: String]) {
    lock.withLock {
      for (old, new) in moved {
        guard let bookmark = stored.removeValue(forKey: old) else { continue }
        stored[new] = bookmark
        if let url = opened.removeValue(forKey: old) { opened[new] = url }
      }
    }
  }

  func forget(_ path: String) {
    lock.withLock {
      stored[path] = nil
      opened.removeValue(forKey: path)?.stopAccessingSecurityScopedResource()
    }
  }
}
