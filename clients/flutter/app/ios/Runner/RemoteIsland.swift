// SPDX-License-Identifier: MPL-2.0
// UI-050: the Live Activity of the remote on the channel
// `app.kinolune/remote_island` (lib/remote/remote_island.dart): `show` starts
// or updates it, `end` takes it away; a key of the island goes to Dart as
// `key`, and the intent lasts until the device answered.
import ActivityKit
import Flutter
import UIKit

final class RemoteIsland: NSObject {
  static let shared = RemoteIsland()

  private var channel: FlutterMethodChannel?

  func attach(_ messenger: FlutterBinaryMessenger) {
    guard #available(iOS 17.0, *) else { return }
    let channel = FlutterMethodChannel(
      name: "app.kinolune/remote_island", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      // In order: «end» must not overtake a «show».
      let last = self?.work
      self?.work = Task { @MainActor in
        await last?.value
        switch call.method {
        case "show":
          if let args = call.arguments as? [String: Any] { await Self.show(args) }
          result(nil)
        case "end":
          await Self.end()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    self.channel = channel
    Task { @MainActor [weak self] in
      RemoteKeyIntent.press = { device, key in
        await self?.press(device: device, key: key)
      }
    }
  }

  private var work: Task<Void, Never>?

  @MainActor
  private func press(device: String, key: String) async {
    guard let channel else { return }
    let answered = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
      channel.invokeMethod("key", arguments: ["device": device, "key": key]) {
        done.resume(returning: $0 as? Bool ?? false)
      }
    }
    // The state that came back is on its way to the island.
    await work?.value
    guard !answered, #available(iOS 17.0, *) else { return }
    // Nothing plays there, or it is not in this network: no dead remote.
    await Self.end()
  }

  @available(iOS 17.0, *)
  @MainActor
  private static func show(_ args: [String: Any]) async {
    guard let device = args["device"] as? String, let title = args["title"] as? String else { return }
    var state = RemoteActivityAttributes.ContentState(
      name: String((args["name"] as? String ?? "").prefix(40)),
      title: String(title.prefix(100)),
      subtitle: (args["subtitle"] as? String).map { String($0.prefix(100)) },
      positionMs: args["posMs"] as? Int ?? 0,
      durationMs: args["durMs"] as? Int ?? 0,
      playing: args["playing"] as? Bool ?? false,
      rate: args["rate"] as? Double ?? 1,
      pad: args["pad"] as? Bool ?? true,
      at: Date()
    )
    if let png = (args["art"] as? FlutterStandardTypedData)?.data { state.art = thumbnail(png) }
    // Past its end the clock has nothing to show.
    let stale = state.playing ? state.span?.upperBound : nil
    let content = ActivityContent(state: state, staleDate: stale)
    for other in Activity<RemoteActivityAttributes>.activities where other.attributes.deviceID != device {
      await other.end(nil, dismissalPolicy: .immediate)
    }
    if let running = Activity<RemoteActivityAttributes>.activities.first(where: {
      $0.activityState == .active || $0.activityState == .stale
    }) {
      await running.update(content)
      return
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
    do {
      _ = try Activity.request(
        attributes: RemoteActivityAttributes(deviceID: device), content: content)
    } catch {
      // Only an app in front may start one.
      NSLog("Remote island: not started: %@", "\(error)")
    }
  }

  @available(iOS 17.0, *)
  @MainActor
  private static func end() async {
    for activity in Activity<RemoteActivityAttributes>.activities {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }

  /// The poster in under 1.9 KB: with base64 the state stays below 4 KB.
  static func thumbnail(_ png: Data, limit: Int = 1900) -> Data? {
    guard let image = UIImage(data: png), image.size.width > 0 else { return nil }
    for width in [64.0, 52, 40, 28] {
      let size = CGSize(width: width, height: (width * image.size.height / image.size.width).rounded())
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = true
      let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
        image.draw(in: CGRect(origin: .zero, size: size))
      }
      for quality in [0.6, 0.4, 0.25] {
        if let data = small.jpegData(compressionQuality: quality), data.count <= limit { return data }
      }
    }
    return nil
  }
}
