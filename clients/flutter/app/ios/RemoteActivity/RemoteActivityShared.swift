// SPDX-License-Identifier: MPL-2.0
// UI-050: what the app and its Live Activity share: the state of the player
// on another device and the keys. A member of both targets.
import ActivityKit
import AppIntents
import Foundation

@available(iOS 17.0, *)
struct RemoteActivityAttributes: ActivityAttributes {
  /// All of it, with ``deviceID``, has to fit 4 KB.
  struct ContentState: Codable, Hashable {
    var name: String
    var title: String
    var subtitle: String?
    var positionMs: Int
    /// 0 if unknown.
    var durationMs: Int
    var playing: Bool
    var rate: Double
    /// Arrows, OK and Home work there.
    var pad: Bool
    /// When ``positionMs`` was true.
    var at: Date
    /// A tiny JPEG.
    var art: Data?

    /// When the title began and will end at this rate: the system runs the
    /// clock between them while the app sleeps.
    var span: ClosedRange<Date>? {
      guard durationMs > 0, rate > 0 else { return nil }
      let begin = at.addingTimeInterval(-Double(positionMs) / 1000 / rate)
      return begin...begin.addingTimeInterval(Double(durationMs) / 1000 / rate)
    }
  }

  var deviceID: String
}

/// A key of the island. The system runs it in the app's process, and starts
/// that when it has to.
@available(iOS 17.0, *)
struct RemoteKeyIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Remote key"
  static let isDiscoverable = false

  @Parameter(title: "Device") var device: String
  /// A name of `RemoteIsland.keyOf` (lib/remote/remote_island.dart).
  @Parameter(title: "Key") var key: String

  init() {}

  init(device: String, key: String) {
    self.device = device
    self.key = key
  }

  /// Set by the app; nil in the extension.
  @MainActor static var press: ((_ device: String, _ key: String) async -> Void)?

  /// How often ``press`` is looked for, 200 ms apart.
  @MainActor static var tries = 30

  /// Nobody takes the key: iOS ended the app and started it again without a
  /// window, so nothing of it runs (BUG-262). No dead remote stays.
  @MainActor static var unheard: () async -> Void = {
    for activity in Activity<RemoteActivityAttributes>.activities {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }

  func perform() async throws -> some IntentResult {
    // The system may have just started the app.
    let tries = await Self.tries
    for _ in 0..<tries where await Self.press == nil {
      try? await Task.sleep(for: .milliseconds(200))
    }
    if let press = await Self.press {
      await press(device, key)
    } else {
      await Self.unheard()
    }
    return .result()
  }
}
