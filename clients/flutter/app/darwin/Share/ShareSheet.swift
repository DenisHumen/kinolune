// SPDX-License-Identifier: MPL-2.0
// BUG-458: the system share menu for a link on an iPhone, an iPad and a Mac.
// The channel is the one of Android (ShareBridge.kt), `app.kinolune/share`
// (lib/platform/share_text.dart): `shareText({text, title})` answers true once
// the menu is on the screen, false when there is no window for it.
// `shareFile({path})` does the same with a file (BUG-480).
import Foundation

#if os(macOS)
  import AppKit
  import FlutterMacOS
#else
  import Flutter
  import LinkPresentation
  import UIKit
#endif

final class ShareSheet {
  static let shared = ShareSheet()

  private var channel: FlutterMethodChannel?

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.kinolune/share", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "shareText":
        let args = call.arguments as? [String: Any]
        guard let self, let item = Self.item(args?["text"] as? String) else {
          return result(false)
        }
        result(self.show(item, title: args?["title"] as? String))
      case "shareFile":
        let args = call.arguments as? [String: Any]
        guard let self, let path = args?["path"] as? String,
          FileManager.default.isReadableFile(atPath: path)
        else { return result(false) }
        // Without a title the menu shows the name and the size of the file.
        result(self.show(URL(fileURLWithPath: path), title: nil))
      default:
        // `take` of Android: files another app shares come to an iPhone and
        // a Mac as opened files.
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  /// A web address goes as an address, so Messages and Notes show its page;
  /// any other text, a `kinolune://` link too, goes as it is.
  static func item(_ text: String?) -> Any? {
    guard let text, !text.isEmpty else { return nil }
    if let url = URL(string: text), url.scheme == "https" || url.scheme == "http" {
      return url
    }
    return text
  }

  #if os(macOS)
    private func show(_ item: Any, title: String?) -> Bool {
      guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let view = window.contentView else {
        return false
      }
      // Next to the pointer that chose it; from the keyboard, the middle.
      let pointer = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
      let at =
        view.bounds.contains(pointer)
        ? pointer : NSPoint(x: view.bounds.midX, y: view.bounds.midY)
      // Its menu runs its own loop: Dart gets its answer first.
      DispatchQueue.main.async {
        NSSharingServicePicker(items: [item]).show(
          relativeTo: NSRect(x: at.x, y: at.y, width: 1, height: 1), of: view, preferredEdge: .minY)
      }
      return true
    }
  #else
    private func show(_ item: Any, title: String?) -> Bool {
      let window = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
      var top = window?.rootViewController
      while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
      guard let top, let view = top.view else { return false }
      let sheet = UIActivityViewController(
        activityItems: [SharedLink(item, title: title)], applicationActivities: nil)
      sheet.overrideUserInterfaceStyle = .dark
      // An iPad opens it as a popover, which cannot stand without a place.
      if let popover = sheet.popoverPresentationController {
        popover.sourceView = view
        popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        popover.permittedArrowDirections = []
      }
      top.present(sheet, animated: true)
      return true
    }
  #endif
}

#if !os(macOS)
  /// The link with the name of what it opens: without it the menu shows a bare
  /// `kinolune://` address under an empty icon.
  final class SharedLink: NSObject, UIActivityItemSource {
    private let item: Any
    private let title: String?

    init(_ item: Any, title: String?) {
      self.item = item
      self.title = title
    }

    func activityViewControllerPlaceholderItem(_ sheet: UIActivityViewController) -> Any { item }

    func activityViewController(
      _ sheet: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?
    ) -> Any? { item }

    func activityViewController(
      _ sheet: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?
    ) -> String { title ?? "" }

    func activityViewControllerLinkMetadata(_ sheet: UIActivityViewController) -> LPLinkMetadata? {
      guard let title else { return nil }
      let data = LPLinkMetadata()
      data.title = title
      if let icon = UIImage(named: "AppIcon60x60") ?? UIImage(named: "AppIcon") {
        // An icon would be a small square on a white plate; a picture fills it.
        data.imageProvider = NSItemProvider(object: icon)
      }
      return data
    }
  }
#endif
