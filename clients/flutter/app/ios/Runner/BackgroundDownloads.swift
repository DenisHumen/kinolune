// SPDX-License-Identifier: MPL-2.0
import BackgroundTasks
import Flutter
import UIKit

/// NET-022 (ADR-0261): downloads go on while the app is not on the screen.
///
/// The offline copies run in the Rust job queue of the process; Dart reports
/// the queue (`update` on `app.kinolune/downloads`, as on Android) and this
/// object only keeps the process going, or has the system start it later:
/// - iOS 26: a continued processing task, asked for while the app is in front
///   and something downloads. The system shows its progress and lets the user
///   stop it;
/// - before iOS 26, or when the system refused: the short time iOS gives an
///   app that leaves the screen;
/// - whatever is left: a processing task the system runs when the device is
///   idle. It may start the app without a screen, with an engine of its own
///   that a scene opened later takes over (one engine, one queue).
/// Main thread only.
final class BackgroundDownloads: NSObject {
  static let shared = BackgroundDownloads()

  private static let prefix = "\(Bundle.main.bundleIdentifier ?? "app.kinolune").downloads"
  private static let kickIdentifier = "\(prefix).kick"
  /// How long a background launch waits for Dart to report the queue.
  private static let dartTimeout: TimeInterval = 60

  /// Registers the plugins and channels of the app on an engine.
  var registerPlugins: ((FlutterPluginRegistry) -> Void)?

  private var channel: FlutterMethodChannel?
  private var engine: FlutterEngine?
  /// The last report, nil until Dart reported since its engine started.
  private var snapshot: DownloadSnapshot?
  private var progress = DownloadProgress()

  /// The continued task asked for and not over yet.
  private var continuedIdentifier: String?
  private var continued: BGTask?
  /// Refused, or ended by the user or the system: not asked for again until
  /// the app comes back to the front.
  private var continuedRefused = false
  private var short = UIBackgroundTaskIdentifier.invalid
  private var kick: BGTask?
  private var kickTimeout: DispatchWorkItem?

  /// Before the app finished launching: iOS takes launch handlers only then.
  func start() {
    BGTaskScheduler.shared.register(
      forTaskWithIdentifier: Self.kickIdentifier, using: .main
    ) { [weak self] in self?.runKick($0) }
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(left), name: UIApplication.didEnterBackgroundNotification,
      object: nil)
    center.addObserver(
      self, selector: #selector(came), name: UIApplication.didBecomeActiveNotification,
      object: nil)
    center.addObserver(
      self, selector: #selector(powerChanged),
      name: .NSProcessInfoPowerStateDidChange, object: nil)
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    snapshot = nil
    let channel = FlutterMethodChannel(name: "app.kinolune/downloads", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "ready":
        result(["powerSave": ProcessInfo.processInfo.isLowPowerModeEnabled])
      case "update":
        self?.update(DownloadSnapshot(call.arguments as? [String: Any] ?? [:]))
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  /// The engine of a background launch, for a scene that opens now.
  var headlessEngine: FlutterEngine? { engine }

  private func update(_ s: DownloadSnapshot) {
    snapshot = s
    progress.update(s)
    apply()
  }

  private func apply() {
    guard let s = snapshot else { return }
    if DownloadPolicy.keepsProcess(s) {
      kickTimeout?.cancel()
      kickTimeout = nil
      askContinued(s)
      showProgress(s)
      return
    }
    // Nothing runs: finished, paused, or waiting for a network.
    endContinued(success: true)
    endShort()
    if kick != nil {
      if s.blockedByNetwork > 0 {
        if kickTimeout == nil { endKick(after: DownloadPolicy.networkGrace) }
      } else {
        endKick(success: true)
      }
    }
    scheduleKick()
  }

  // MARK: - The app leaves the screen and comes back

  @objc private func left() {
    guard let s = snapshot else { return }
    scheduleKick()
    guard DownloadPolicy.keepsProcess(s), continued == nil, short == .invalid else { return }
    short = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in
      self?.endShort()
    }
  }

  @objc private func came() {
    endShort()
    continuedRefused = false
    apply()
  }

  private func endShort() {
    guard short != .invalid else { return }
    UIApplication.shared.endBackgroundTask(short)
    short = .invalid
  }

  @objc private func powerChanged() {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod(
        "powerSave", arguments: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
  }

  // MARK: - iOS 26: a task with progress shown by the system

  private func askContinued(_ s: DownloadSnapshot) {
    guard #available(iOS 26.0, *), continuedIdentifier == nil, !continuedRefused,
      UIApplication.shared.applicationState == .active
    else { return }
    let identifier = "\(Self.prefix).run.\(UUID().uuidString)"
    let registered = BGTaskScheduler.shared.register(
      forTaskWithIdentifier: identifier, using: .main
    ) { [weak self] in self?.runContinued($0, identifier) }
    guard registered else {
      continuedRefused = true
      return
    }
    progress = DownloadProgress()
    progress.update(s)
    let request = BGContinuedProcessingTaskRequest(
      identifier: identifier, title: s.title ?? "Kinolune",
      subtitle: DownloadPolicy.subtitle(s))
    do {
      try BGTaskScheduler.shared.submit(request)
      continuedIdentifier = identifier
    } catch {
      continuedRefused = true
      NSLog("Downloads: no continued task: %@", "\(error)")
    }
  }

  private func runContinued(_ task: BGTask, _ identifier: String) {
    guard continuedIdentifier == identifier else {
      // The downloads were over before the system started it.
      task.setTaskCompleted(success: true)
      return
    }
    continued = task
    task.expirationHandler = { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.continuedIdentifier == identifier else { return }
        self.continuedRefused = true
        self.endContinued(success: false)
        self.scheduleKick()
      }
    }
    endShort()
    if let snapshot { showProgress(snapshot) }
  }

  private func showProgress(_ s: DownloadSnapshot) {
    guard #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask else {
      return
    }
    task.progress.totalUnitCount = progress.total
    task.progress.completedUnitCount = progress.completed
    task.updateTitle(s.title ?? task.title, subtitle: DownloadPolicy.subtitle(s))
  }

  private func endContinued(success: Bool) {
    guard let identifier = continuedIdentifier else { return }
    continuedIdentifier = nil
    if let task = continued {
      continued = nil
      task.setTaskCompleted(success: success)
    } else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
  }

  // MARK: - Later, when the device is idle

  private func scheduleKick() {
    guard let s = snapshot else { return }
    guard DownloadPolicy.needsKick(s) else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.kickIdentifier)
      return
    }
    // Asked for on the way out only: in front the queue runs anyway.
    guard UIApplication.shared.applicationState == .background else { return }
    let request = BGProcessingTaskRequest(identifier: Self.kickIdentifier)
    request.requiresNetworkConnectivity = true
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      NSLog("Downloads: no background launch: %@", "\(error)")
    }
  }

  private func runKick(_ task: BGTask) {
    kick = task
    task.expirationHandler = { [weak self] in
      DispatchQueue.main.async { self?.endKick(success: false) }
    }
    endKick(after: Self.dartTimeout)
    startEngineIfNeeded()
    apply()
  }

  private func endKick(after delay: TimeInterval) {
    kickTimeout?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.endKick(success: false) }
    kickTimeout = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func endKick(success: Bool) {
    kickTimeout?.cancel()
    kickTimeout = nil
    guard let task = kick else { return }
    kick = nil
    scheduleKick()
    task.setTaskCompleted(success: success)
  }

  /// A launch by the system (or by the watch, WatchBridge.swift) has no
  /// scene, so nothing started Dart.
  func startEngineIfNeeded() {
    guard channel == nil, engine == nil, UIApplication.shared.connectedScenes.isEmpty else {
      return
    }
    let engine = FlutterEngine(name: "app.kinolune.background", project: nil, allowHeadlessExecution: true)
    guard engine.run() else { return }
    self.engine = engine
    registerPlugins?(engine)
  }
}
