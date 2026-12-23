// SPDX-License-Identifier: MPL-2.0
// UI-078: what the button of Control Center does: it opens the app and
// resumes the title watched last. A member of the app and of the extension.
import AppIntents
import Foundation

/// The system brings the app to the front and runs this in its process.
@available(iOS 18.0, *)
struct ContinueTitleIntent: AppIntent {
  static let title: LocalizedStringResource = "Continue Watching"
  static let openAppWhenRun = true
  static let isDiscoverable = false

  /// The kind of the button (ContinueControl.swift).
  static let controlKind = "ContinueControl"

  /// Opens a `kinolune://` link. Set by the app; nil in the extension.
  @MainActor static var open: ((_ link: String) -> Void)?

  /// The title is read at the tap, not at the last drawing of the button:
  /// after a lock there is none, and the app is just open.
  static func link(in store: ContinueStore?) -> String? {
    store?.read()?.items.first?.link?.absoluteString
  }

  /// On the main actor: ``open`` ends in a Flutter channel.
  @MainActor
  func perform() async throws -> some IntentResult {
    guard let link = Self.link(in: .shared()) else { return .result() }
    // The system may have just started the app.
    for _ in 0..<30 where Self.open == nil {
      try? await Task.sleep(for: .milliseconds(200))
    }
    Self.open?(link)
    return .result()
  }
}
