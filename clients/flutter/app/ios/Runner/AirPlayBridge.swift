// SPDX-License-Identifier: MPL-2.0
import AVFoundation
import AVKit
import Flutter
import UIKit

/// BUG-730 (ADR-0153): AirPlay of iPhone and iPad on the channel
/// `app.kinolune/cast` (lib/cast/cast_platform.dart), with the methods of the
/// Mac (macos/Runner/MainFlutterWindow.swift). libmpv cannot send a picture
/// over AirPlay, so an AVPlayer plays the stream on the TV.
///
/// What differs from the Mac: the system's picker routes the audio session,
/// not one player. While the film is on the TV the session has the
/// «long-form video» policy; without it the sound of the app is local again.
/// Main thread only.
final class AirPlayBridge: NSObject, AVRoutePickerViewDelegate {
  static let shared = AirPlayBridge()

  /// The audio session as it was before the cast.
  private struct Audio {
    let category: AVAudioSession.Category
    let mode: AVAudioSession.Mode
    let options: AVAudioSession.CategoryOptions
    /// Another app was playing: it may go on afterwards.
    let others: Bool
  }

  private var channel: FlutterMethodChannel?
  private let detector = AVRouteDetector()
  private var routesObserver: NSObjectProtocol?

  private var player: AVPlayer?
  private var observers: [NSObjectProtocol] = []
  private var watches: [NSKeyValueObservation] = []
  private var audio: Audio?
  private var start = CMTime.zero
  private var startedAt: Date?
  /// The film is to play: a pause nobody asked for is undone.
  private var wanted = false
  private var finished = false

  /// Dart waits for the TV.
  private var pending: FlutterResult?
  /// The route leads to AirPlay; the picture has still to follow.
  private var trying = false
  private var anchor = CGRect.zero
  private var picker: AVRoutePickerView?
  private var pickerOpen = false
  private var pickerSeen = false

  func attach(_ messenger: FlutterBinaryMessenger) {
    // A new engine knows nothing of the old one's film.
    end(notify: false)
    let channel = FlutterMethodChannel(name: "app.kinolune/cast", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      self.handle(call, result)
    }
    self.channel = channel
  }

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "available":
      result(true)
    case "startDiscovery":
      startDiscovery()
      result(nil)
    case "stopDiscovery":
      detector.isRouteDetectionEnabled = false
      result(nil)
    case "airPlay":
      airPlay(args, result)
    case "status":
      result(status())
    case "play":
      play()
      result(nil)
    case "pause":
      wanted = false
      player?.pause()
      result(nil)
    case "seek":
      player?.seek(to: Self.time(args))
      result(nil)
    case "stop":
      end(notify: true)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func time(_ args: [String: Any]) -> CMTime {
    CMTime(value: (args["positionMs"] as? NSNumber)?.int64Value ?? 0, timescale: 1000)
  }

  /// The cast button: an iPad opens the picker at it.
  static func anchor(_ args: [String: Any]) -> CGRect {
    let n = { (key: String) in (args[key] as? NSNumber)?.doubleValue ?? 0 }
    return CGRect(x: n("x"), y: n("y"), width: max(n("width"), 1), height: max(n("height"), 1))
  }

  // MARK: Discovery

  private func startDiscovery() {
    if routesObserver == nil {
      routesObserver = NotificationCenter.default.addObserver(
        forName: .AVRouteDetectorMultipleRoutesDetectedDidChange, object: detector, queue: .main
      ) { [weak self] _ in self?.publish() }
    }
    detector.isRouteDetectionEnabled = true
    publish()
  }

  private func publish() {
    // The name is left to Dart («AirPlay» in its language).
    let devices: [[String: Any]] =
      detector.multipleRoutesDetected ? [["id": "airplay", "name": "", "tech": "airPlay"]] : []
    channel?.invokeMethod("devices", arguments: devices)
  }

  // MARK: To the TV

  private func airPlay(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let address = args["url"] as? String, let url = URL(string: address),
      url.scheme?.hasPrefix("http") == true
    else { return result(false) }
    end(notify: false)
    let player = AVPlayer(url: url)
    player.allowsExternalPlayback = true
    player.usesExternalPlaybackWhileExternalScreenIsActive = true
    // The phone may lock and the app may go to the background.
    player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
    player.preventsDisplaySleepDuringVideoPlayback = false
    // Silent until the TV has it.
    player.isMuted = true
    start = Self.time(args)
    if start > .zero { player.seek(to: start) }
    self.player = player
    anchor = Self.anchor(args)
    pending = result
    takeAudio()
    watch(player)
    // The TV may be chosen already, in Control Center or by another film.
    if onAirPlay { follow() } else { showPicker() }
  }

  private func watch(_ player: AVPlayer) {
    watches = [
      player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) {
        [weak self] player, _ in
        DispatchQueue.main.async { self?.externalChanged(player) }
      }
    ]
    if let item = player.currentItem {
      watches.append(
        item.observe(\.status, options: [.new]) { [weak self, weak player] item, _ in
          DispatchQueue.main.async {
            // Later failures are in `status`.
            guard let self, self.pending != nil, self.player === player, item.status == .failed
            else { return }
            self.fail()
          }
        })
    }
    listen(.AVPlayerItemDidPlayToEndTime, player.currentItem) { bridge, _ in
      bridge.finished = true
    }
    listen(AVPlayer.rateDidChangeNotification, player) { bridge, note in
      bridge.rateChanged(note)
    }
    listen(AVAudioSession.routeChangeNotification, nil) { bridge, _ in
      if bridge.onAirPlay { bridge.follow() }
    }
  }

  private func listen(
    _ name: Notification.Name, _ object: Any?,
    _ work: @escaping (AirPlayBridge, Notification) -> Void
  ) {
    observers.append(
      NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) {
        [weak self] note in
        if let self { work(self, note) }
      })
  }

  /// Runs `work` later, unless this film is over by then.
  private func later(_ seconds: Double, _ work: @escaping (AirPlayBridge, AVPlayer) -> Void) {
    let player = self.player
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      guard let self, let player, self.player === player else { return }
      work(self, player)
    }
  }

  /// The route leads to AirPlay: the picture goes there once the player
  /// plays. A speaker takes only sound, so the wait has an end.
  private func follow() {
    guard pending != nil, !trying, let player else { return }
    trying = true
    try? AVAudioSession.sharedInstance().setActive(true)
    player.play()
    later(10) { bridge, player in
      guard bridge.pending != nil, !player.isExternalPlaybackActive else { return }
      bridge.trying = false
      player.pause()
      if bridge.picker == nil {
        bridge.showPicker()
      } else if !bridge.pickerOpen {
        bridge.fail()
      }
    }
  }

  private func externalChanged(_ player: AVPlayer) {
    guard player === self.player else { return }
    if player.isExternalPlaybackActive {
      if pending != nil {
        startedAt = Date()
        player.isMuted = false
        // It may have moved on while the TV was getting ready.
        if abs((player.currentTime() - start).seconds) > 1 { player.seek(to: start) }
        play()
        answer(true)
      } else if wanted {
        play()
      }
    } else if pending == nil {
      // Back on this device, where nobody sees it. `wanted` stays: the TV may
      // return in a moment, also when only the audio session was switched off.
      player.pause()
      if wanted { try? AVAudioSession.sharedInstance().setActive(true) }
      later(2) { bridge, player in
        if !player.isExternalPlaybackActive { bridge.end(notify: true) }
      }
    }
  }

  // MARK: The picker

  private func showPicker() {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
    guard let view = window?.rootViewController?.view else { return fail() }
    let picker = AVRoutePickerView(frame: anchor)
    picker.prioritizesVideoDevices = true
    picker.delegate = self
    // The app's own button is seen through it.
    picker.tintColor = .clear
    picker.activeTintColor = .clear
    view.addSubview(picker)
    picker.layoutIfNeeded()
    self.picker = picker
    pickerOpen = false
    pickerSeen = false
    Self.button(in: picker)?.sendActions(for: .touchUpInside)
    // If that did not open it, the next tap on the button does. Nobody taps:
    // it must not lie there for good.
    later(30) { bridge, _ in
      if bridge.pending != nil, !bridge.pickerSeen, !bridge.trying { bridge.fail() }
    }
  }

  private static func button(in view: UIView) -> UIButton? {
    for sub in view.subviews {
      if let found = (sub as? UIButton) ?? button(in: sub) { return found }
    }
    return nil
  }

  func routePickerViewWillBeginPresentingRoutes(_ view: AVRoutePickerView) {
    guard view === picker else { return }
    pickerOpen = true
    pickerSeen = true
  }

  func routePickerViewDidEndPresentingRoutes(_ view: AVRoutePickerView) {
    guard view === picker else { return view.removeFromSuperview() }
    pickerOpen = false
    guard pending != nil else { return removePicker() }
    // A route takes a moment to become active after the picker closes.
    later(3) { bridge, _ in
      guard bridge.pending != nil, !bridge.pickerOpen, !bridge.trying else { return }
      if bridge.onAirPlay { bridge.follow() } else { bridge.end(notify: false) }
    }
  }

  private func removePicker() {
    // An open one goes when it closes: its list stands on it.
    if pickerOpen {
      picker?.isUserInteractionEnabled = false
    } else {
      picker?.removeFromSuperview()
    }
    picker = nil
    pickerOpen = false
  }

  private func answer(_ value: Any) {
    let pending = self.pending
    self.pending = nil
    trying = false
    pending?(value)
    removePicker()
  }

  /// Not the user's «no»: Dart says that it did not work.
  private func fail() {
    if pending != nil {
      answer(FlutterError(code: "airplay", message: "no picture on the TV", details: nil))
    }
    end(notify: false)
  }

  // MARK: While it plays

  private func play() {
    guard let player else { return }
    wanted = true
    // Fails during a call: the film waits then.
    guard (try? AVAudioSession.sharedInstance().setActive(true)) != nil else { return }
    player.play()
  }

  private func rateChanged(_ note: Notification) {
    guard let player, pending == nil else { return }
    if player.rate > 0 {
      wanted = true
      return
    }
    guard wanted else { return }
    let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
    // Dart's own pause (a call) and the end of the film come by then.
    later(0.5) { bridge, player in
      guard bridge.wanted, !bridge.finished, player.rate == 0, player.isExternalPlaybackActive
      else { return }
      if Self.goesOn(
        interrupted: reason == .audioSessionInterrupted,
        sinceStart: bridge.startedAt.map { Date().timeIntervalSince($0) } ?? 0)
      {
        bridge.play()
      } else {
        // The remote of the TV.
        bridge.wanted = false
      }
    }
  }

  /// The app's own player closes just after the TV took over, and libmpv
  /// switches the audio session off: that pause is not the user's.
  static func goesOn(interrupted: Bool, sinceStart: TimeInterval) -> Bool {
    interrupted || sinceStart < 5
  }

  private func status() -> [String: Any]? {
    guard let player, pending == nil else { return nil }
    func ms(_ t: CMTime) -> Int64 {
      t.isNumeric && t.seconds.isFinite ? Int64(t.seconds * 1000) : 0
    }
    var state = "idle"
    var idle = "none"
    if finished {
      idle = "finished"
    } else if player.currentItem?.status == .failed {
      idle = "error"
    } else {
      switch player.timeControlStatus {
      case .playing: state = "playing"
      case .paused: state = "paused"
      case .waitingToPlayAtSpecifiedRate: state = "buffering"
      @unknown default: state = "buffering"
      }
    }
    // Dart hears how it ended; then the TV and the sound are let go.
    if state == "idle" { later(0) { bridge, _ in bridge.end(notify: true) } }
    return [
      "state": state,
      "positionMs": ms(player.currentTime()),
      "durationMs": ms(player.currentItem?.duration ?? .invalid),
      "idleReason": idle,
    ]
  }

  private func end(notify: Bool) {
    if pending != nil { answer(false) }
    watches.forEach { $0.invalidate() }
    watches = []
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers = []
    let had = player != nil
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    wanted = false
    finished = false
    trying = false
    startedAt = nil
    removePicker()
    releaseAudio()
    if notify && had { channel?.invokeMethod("sessionEnded", arguments: nil) }
  }

  // MARK: The sound

  private var onAirPlay: Bool {
    AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
  }

  private func takeAudio() {
    let session = AVAudioSession.sharedInstance()
    audio = Audio(
      category: session.category, mode: session.mode, options: session.categoryOptions,
      others: session.isOtherAudioPlaying)
    do {
      try session.setCategory(
        .playback, mode: .moviePlayback, policy: .longFormVideo, options: [])
      try session.setActive(true)
    } catch {
      NSLog("airplay: audio session: %@", "\(error)")
    }
  }

  /// The route of the TV goes with the policy: what plays here next is heard
  /// here.
  private func releaseAudio() {
    guard let audio else { return }
    self.audio = nil
    let session = AVAudioSession.sharedInstance()
    // A player of the app may have set its own meanwhile: it plays on.
    guard session.routeSharingPolicy != .default else { return }
    if audio.others { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
    try? session.setCategory(
      audio.category, mode: audio.mode, policy: .default, options: audio.options)
  }
}
