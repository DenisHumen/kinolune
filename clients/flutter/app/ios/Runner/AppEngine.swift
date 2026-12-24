// SPDX-License-Identifier: MPL-2.0
import Flutter
import UIKit

/// The one Dart engine of the app (NET-022, ADR-0261; MUS-014, ADR-NNNN).
///
/// Usually the window of the phone brings it (Main.storyboard). iOS also
/// starts the app without a window: for downloads, from the car, or for a
/// message of the watch (EXT-002). Then the engine is started here, and a
/// window that opens later shows it: a second one would open the library, the
/// queue and the player twice.
/// Main thread only.
final class AppEngine: NSObject {
  static let shared = AppEngine()

  /// Registers the plugins and channels of the app on an engine.
  var registerPlugins: ((FlutterPluginRegistry) -> Void)?

  /// The running engine, whoever holds it.
  private weak var live: FlutterEngine?
  /// The engine that must outlive its window.
  private var held: FlutterEngine?
  private var startedHere = false
  private var car = false

  /// An engine without a screen, for a window that opens now.
  var withoutScreen: FlutterEngine? {
    guard let held, held.viewController == nil else { return nil }
    return held
  }

  /// The window of the phone shows `engine`.
  func shown(_ engine: FlutterEngine?) {
    live = engine
    if car { held = engine }
  }

  /// A launch by the system has no window, so nothing started Dart. The
  /// scene of the car is not a window: it shows lists, not Flutter.
  func startIfNeeded() {
    let window = UIApplication.shared.connectedScenes.contains { $0 is UIWindowScene }
    guard live == nil, !window else { return }
    let engine = FlutterEngine(
      name: "app.kinolune.background", project: nil, allowHeadlessExecution: true)
    guard engine.run() else { return }
    live = engine
    held = engine
    startedHere = true
    registerPlugins?(engine)
  }

  /// The car needs the engine for as long as it is connected, also when iOS
  /// takes the window of the phone away meanwhile.
  func carConnected() {
    car = true
    startIfNeeded()
    if held == nil { held = live }
  }

  func carDisconnected() {
    car = false
    // Without a window it stays, as after a background launch: the next
    // window takes it.
    if !startedHere, held?.viewController != nil { held = nil }
  }
}
