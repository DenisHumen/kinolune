import AVFoundation
import AVKit
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// Where the window was left, in the user defaults.
  private static let frameName = "main"

  /// The frame of the last time; the first time a large window in the middle
  /// (BUG-733).
  private func place() {
    // Not contentMinSize: it would beat the smaller minSize of ``MiniWindow``.
    minSize = frameRect(forContentRect: NSRect(x: 0, y: 0, width: 375, height: 500)).size
    if !setFrameUsingName(Self.frameName), let screen = screen ?? NSScreen.main {
      setFrame(Self.firstFrame(in: screen.visibleFrame), display: true)
    }
    setFrameAutosaveName(Self.frameName)
  }

  static func firstFrame(in area: NSRect) -> NSRect {
    let size = NSSize(width: min(1280, area.width), height: min(800, area.height))
    return NSRect(
      x: area.midX - size.width / 2, y: area.midY - size.height / 2,
      width: size.width, height: size.height)
  }

  override func awakeFromNib() {
    // One window: no «Show Tab Bar» in the View menu (BUG-251).
    NSWindow.allowsAutomaticWindowTabbing = false

    #if DEBUG
    // BUG-284: RunnerTests load into this app. Dart must not start for them:
    // it opens the library and the keychain of whoever runs the tests.
    if TestRun.active {
      super.awakeFromNib()
      return
    }
    #endif

    let flutterViewController = FlutterViewController()
    // PLAY-DSK-003: a view around Flutter's own, so that the video can lie
    // below it.
    let content = NSViewController()
    content.view = NSView(frame: flutterViewController.view.frame)
    content.addChild(flutterViewController)
    flutterViewController.view.frame = content.view.bounds
    flutterViewController.view.autoresizingMask = [.width, .height]
    content.view.addSubview(flutterViewController.view)
    self.contentViewController = content
    self.initialFirstResponder = flutterViewController.view
    self.place()

    RegisterGeneratedPlugins(registry: flutterViewController)

    // UI-022: kinolune:// links for Dart and the menu bar's "Close Window".
    let messenger = flutterViewController.engine.binaryMessenger
    LaunchLinks.shared.attach(messenger, window: self)
    // UI-077: the library for Siri, Shortcuts and Spotlight.
    SystemIndexBridge.shared.attach(messenger)
    // UI-082: the title on screen for the other devices (Handoff).
    TitleHandoffBridge.shared.attach(messenger)
    // SUB-046: the system window of Sign in with Apple.
    AppleSignInBridge.shared.attach(
      flutterViewController.registrar(forPlugin: "KinoluneAppleSignIn"))
    // BUG-458: «Share» of a card and of a clip.
    ShareSheet.shared.attach(messenger)
    // BUG-263: Restart, Shut Down and Log Out wait for Dart.
    SessionEnd.shared.attach(messenger)
    // PLAY-012: AirPlay for the cast button.
    AirPlayBridge.shared.attach(messenger, view: flutterViewController.view)
    // UI-051: the remote in the notch or the menu bar.
    RemotePanel.shared.attach(messenger, window: self)
    // UI-079: «File → Open…» and «Open Recent».
    OpenFiles.shared.attach(messenger, window: self)
    // PLAY-APL-009: the monitor's refresh rate follows a full-screen film.
    DisplayRate.shared.attach(messenger, window: self)
    // PLAY-DSK-005: the mini window and the other monitors.
    MiniWindow.shared.attach(messenger, window: self)
    // PLAY-DSK-003: HDR video below the interface.
    VideoLayer.shared.attach(messenger, window: self, flutter: flutterViewController)
    // UI-078: «Continue Watching» on the desktop and in the menu of the Dock icon.
    ContinueWidgetBridge.shared.attach(messenger)
    DockMenu.shared.attach(messenger, window: self)
    // DSN-031: the system «Reduce transparency» flag for the glass.
    SystemTransparency.shared.attach(messenger)
    // BUG-211: VoiceOver and «Reduce motion», which Flutter does not report.
    SystemAccessibility.shared.attach(messenger)
    let windowChannel = FlutterMethodChannel(
      name: "app.kinolune/window", binaryMessenger: messenger)
    windowChannel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "close":
        self?.performClose(nil)
        result(nil)
      case "front":
        // EXT-005: a film was started here from another device.
        NSApp.unhide(nil)
        if self?.isMiniaturized == true { self?.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        self?.makeKeyAndOrderFront(nil)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}

#if DEBUG
/// BUG-284: Xcode sets these for an app it loads tests into.
enum TestRun {
  static let active = marks(ProcessInfo.processInfo.environment)

  static func marks(_ environment: [String: String]) -> Bool {
    environment["XCInjectBundleInto"] != nil || environment["XCTestConfigurationFilePath"] != nil
  }
}
#endif

/// PLAY-DSK-005 on the channel `app.kinolune/pip` (pa_player, pip.dart):
/// `enter` makes the window small, without a title bar and above all others,
/// on every desktop; `leave` puts it back as it was; `drag` moves it with the
/// mouse; `dim` darkens the other displays while a film fills one.
///
/// BUG-237: `enter` takes the window out of full screen itself, whoever made
/// it full screen (the player, the green button, the menu), and always
/// answers. `fullscreen` tells Dart when the window went in or out.
///
/// BUG-263: `setFullscreen` is the player's F and the app's TV mode. It can
/// come while the window still moves; what was asked for last is what the
/// window ends in. `closed` tells Dart that the user closed the window: the
/// app may live on without it (UI-051), a film must not. `opened`: the window
/// is back. Flutter's own state does not tell: the remote's capsule counts
/// as a visible window.
final class MiniWindow: NSObject {
  static let shared = MiniWindow()

  private struct Saved {
    let frame: NSRect
    let level: NSWindow.Level
    let style: NSWindow.StyleMask
    let behavior: NSWindow.CollectionBehavior
    let minSize: NSSize
  }

  private weak var window: NSWindow?
  private var channel: FlutterMethodChannel?
  private var saved: Saved?
  /// The window's own autosave name.
  private var frameName = ""
  private(set) var shades: [NSWindow] = []
  private var dimmed = false
  private var closed = false

  /// Where the screens without the window are (tests).
  var otherScreens: (NSWindow) -> [NSRect] = { window in
    guard let own = window.screen else { return [] }
    return NSScreen.screens.filter { $0 != own }.map { $0.frame }
  }

  /// Going in and out of full screen is an animation: a window can neither
  /// change nor turn back under it.
  private enum Stage { case window, entering, full, leaving }
  private var stage = Stage.window { didSet { keepFrame() } }
  private var observers: [NSObjectProtocol] = []

  /// An `enter` that waits for the window: its shape and who is to be told.
  private var wanted: Double?
  private var waiting: [FlutterResult] = []
  private var askedToLeave = false
  private var deadline: DispatchWorkItem?

  /// The full screen Dart asked for last, until the window is there.
  private var goal: Bool?
  private var goalLimit: DispatchWorkItem?

  /// What waits for the end of an animation.
  private var afterMove: [() -> Void] = []

  func attach(_ messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    frameName = window.frameAutosaveName
    let channel = FlutterMethodChannel(
      name: "app.kinolune/pip", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "isSupported":
        result(true)
      case "enter":
        let width = (args["width"] as? NSNumber)?.doubleValue ?? 16
        let height = (args["height"] as? NSNumber)?.doubleValue ?? 9
        self.request(aspect: width > 0 && height > 0 ? width / height : 16.0 / 9.0, result)
      case "leave":
        self.answer(false)
        self.leave()
        self.whenStill { result(nil) }
      case "setFullscreen":
        self.setFullscreen(args["on"] as? Bool ?? false)
        result(nil)
      case "drag":
        if let event = NSApp.currentEvent { self.window?.performDrag(with: event) }
        result(nil)
      case "dim":
        self.dim(args["on"] as? Bool ?? false)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    watch(window, NSWindow.willEnterFullScreenNotification, .entering)
    watch(window, NSWindow.didEnterFullScreenNotification, .full)
    watch(window, NSWindow.willExitFullScreenNotification, .leaving)
    watch(window, NSWindow.didExitFullScreenNotification, .window)
    watch(window, NSWindow.willCloseNotification) {
      $0.dim(false)
      $0.closed = true
      $0.channel?.invokeMethod("closed", arguments: nil)
    }
    watch(window, NSWindow.didBecomeKeyNotification) {
      guard $0.closed else { return }
      $0.closed = false
      $0.channel?.invokeMethod("opened", arguments: nil)
    }
    // A monitor came or went; the window may follow a moment later.
    watch(nil, NSApplication.didChangeScreenParametersNotification) { $0.layShades() }
    watch(window, NSWindow.didChangeScreenNotification) { $0.layShades() }
  }

  private func watch(_ window: NSWindow, _ name: Notification.Name, _ next: Stage) {
    watch(window, name) { $0.moved(to: next) }
  }

  private func watch(
    _ window: NSWindow?, _ name: Notification.Name, _ work: @escaping (MiniWindow) -> Void
  ) {
    observers.append(
      NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
        [weak self] _ in
        if let self { work(self) }
      })
  }

  /// The next start opens the usual window: the frames of the mini window and
  /// of full screen are not saved (BUG-733).
  private func keepFrame() {
    window?.setFrameAutosaveName(stage == .window && saved == nil ? frameName : "")
  }

  private func moved(to next: Stage) {
    stage = next
    // Full screen again (F while `enter` waits): it can be left once more.
    if next == .full { askedToLeave = false }
    if next == .full || next == .window {
      let on = next == .full
      if goal == nil || goal == on {
        // `asked`: Dart's own doing, not the green button's.
        channel?.invokeMethod("fullscreen", arguments: ["on": on, "asked": goal != nil])
        dropGoal()
      } else {
        // On the way to what was asked for: Dart need not know.
        pursue()
      }
      runAfterMove()
    }
    proceed()
  }

  private func runAfterMove() {
    let work = afterMove
    afterMove = []
    work.forEach { $0() }
  }

  func setFullscreen(_ on: Bool) {
    dropGoal()
    goal = on
    // The mini window cannot be full screen; ``leave()`` comes back here.
    guard saved == nil else { return }
    let limit = DispatchWorkItem { [weak self] in self?.missGoal() }
    goalLimit = limit
    DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: limit)
    pursue()
  }

  /// The next step to ``goal``, on a later turn like those of `enter`.
  private func pursue() {
    DispatchQueue.main.async { [weak self] in
      // The end of an animation comes back here.
      guard let self, let on = self.goal, let window = self.window,
        self.stage == .window || self.stage == .full
      else { return }
      guard window.styleMask.contains(.fullScreen) != on else { return self.dropGoal() }
      // Its notification may come later than the next press.
      self.stage = on ? .entering : .leaving
      window.toggleFullScreen(nil)
    }
  }

  private func dropGoal() {
    goalLimit?.cancel()
    goalLimit = nil
    goal = nil
  }

  /// macOS did not turn the window in time: Dart hears what it is.
  private func missGoal() {
    guard goal != nil else { return }
    dropGoal()
    let on = window?.styleMask.contains(.fullScreen) == true
    stage = on ? .full : .window
    channel?.invokeMethod("fullscreen", arguments: ["on": on, "asked": false])
    runAfterMove()
    proceed()
  }

  /// `leave` during an animation answers after it: only then can Dart ask
  /// for full screen again or for the way out of it.
  private func whenStill(_ work: @escaping () -> Void) {
    if stage == .entering || stage == .leaving {
      afterMove.append(work)
    } else {
      work()
    }
  }

  private func request(aspect: Double, _ result: @escaping FlutterResult) {
    guard window != nil else { return result(false) }
    guard saved == nil else { return result(true) }
    // It decides what the window becomes from here on.
    dropGoal()
    wanted = aspect
    waiting.append(result)
    if deadline == nil {
      let work = DispatchWorkItem { [weak self] in self?.giveUp() }
      deadline = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }
    proceed()
  }

  /// The next step of a waiting `enter`. Always on a later turn of the main
  /// loop: AppKit is done with its notification and Flutter with its message.
  private func proceed() {
    guard wanted != nil else { return }
    DispatchQueue.main.async { [weak self] in self?.step() }
  }

  private func step() {
    guard let aspect = wanted, let window else { return }
    switch stage {
    case .entering, .leaving:
      break  // The end of the animation comes back here.
    case .full:
      leaveFullScreen(window)
    case .window:
      // A window may have been full screen before anyone watched it.
      if window.styleMask.contains(.fullScreen) {
        leaveFullScreen(window)
      } else {
        enter(aspect: aspect)
        answer(true)
      }
    }
  }

  private func leaveFullScreen(_ window: NSWindow) {
    guard !askedToLeave else { return }
    askedToLeave = true
    window.toggleFullScreen(nil)
  }

  /// macOS did not let the window out of full screen in time.
  private func giveUp() {
    // A transition that failed has no notification: look at the window.
    stage = window?.styleMask.contains(.fullScreen) == true ? .full : .window
    answer(false)
    runAfterMove()
  }

  /// Ends a waiting `enter`, if there is one.
  private func answer(_ entered: Bool) {
    deadline?.cancel()
    deadline = nil
    wanted = nil
    askedToLeave = false
    let results = waiting
    waiting = []
    results.forEach { $0(entered) }
  }

  private func enter(aspect: Double) {
    guard let window, saved == nil else { return }
    saved = Saved(
      frame: window.frame, level: window.level, style: window.styleMask,
      behavior: window.collectionBehavior, minSize: window.minSize)
    keepFrame()
    window.styleMask.insert(.fullSizeContentView)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    setButtons(window, hidden: true)
    let width = aspect >= 1 ? 420.0 : 420.0 * aspect
    let size = NSSize(width: width, height: width / aspect)
    window.minSize = NSSize(width: size.width * 0.6, height: size.height * 0.6)
    window.contentAspectRatio = size
    let area = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.setFrame(
      NSRect(
        x: area.maxX - size.width - 20, y: area.minY + 20,
        width: size.width, height: size.height),
      display: true, animate: true)
  }

  private func leave() {
    guard let window, let saved else { return }
    self.saved = nil
    // Any size again: an aspect is taken back by setting increments.
    window.contentResizeIncrements = NSSize(width: 1, height: 1)
    window.minSize = saved.minSize
    window.level = saved.level
    window.collectionBehavior = saved.behavior
    window.styleMask = saved.style
    window.titlebarAppearsTransparent = false
    window.titleVisibility = .visible
    setButtons(window, hidden: false)
    window.setFrame(saved.frame, display: true, animate: true)
    keepFrame()
    window.makeKeyAndOrderFront(nil)
    if let goal { setFullscreen(goal) }
  }

  private func setButtons(_ window: NSWindow, hidden: Bool) {
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      window.standardWindowButton(kind)?.isHidden = hidden
    }
  }

  func dim(_ on: Bool) {
    dimmed = on
    layShades()
  }

  private func liftShades() {
    shades.forEach { $0.orderOut(nil) }
    shades = []
  }

  /// Once more with every change of the screens (BUG-263).
  private func layShades() {
    liftShades()
    guard dimmed, let window else { return }
    for frame in otherScreens(window) {
      let shade = NSWindow(
        contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
      shade.isReleasedWhenClosed = false
      shade.backgroundColor = .black
      shade.alphaValue = 0.85
      shade.level = .floating
      // What is under it can still be used.
      shade.ignoresMouseEvents = true
      shade.collectionBehavior = [.canJoinAllSpaces, .stationary]
      shade.setFrame(frame, display: true)
      shade.orderFrontRegardless()
      shades.append(shade)
    }
  }
}

/// DSN-031 (ADR-0232 №5): System Settings → Accessibility → Display →
/// «Reduce transparency» on the channel `app.kinolune/transparency`
/// (lib/platform/system_transparency.dart): `get` answers the flag,
/// `changed` sends a new one while the app runs.
final class SystemTransparency: NSObject {
  static let shared = SystemTransparency()

  private var channel: FlutterMethodChannel?
  private var observer: NSObjectProtocol?

  private static var reduce: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/transparency", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "get" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(Self.reduce)
    }
    self.channel = channel
    if observer == nil {
      // Posted to the workspace's own notification center.
      observer = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
        object: nil, queue: .main
      ) { [weak self] _ in
        self?.channel?.invokeMethod("changed", arguments: Self.reduce)
      }
    }
  }
}

/// BUG-211: VoiceOver and System Settings → Accessibility → Display → «Reduce
/// motion» on the channel `app.kinolune/accessibility`
/// (lib/platform/mac_accessibility.dart): `get` answers both, `changed` sends
/// new ones while the app runs. `fields` brings the text fields on the screen
/// (BUG-210, lib/platform/mac_field_names.dart).
final class SystemAccessibility: NSObject {
  static let shared = SystemAccessibility()

  private var channel: FlutterMethodChannel?
  private var display: NSObjectProtocol?
  private var voiceOver: NSKeyValueObservation?

  private static var flags: [String: Bool] {
    [
      "voiceOver": NSWorkspace.shared.isVoiceOverEnabled,
      "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
    ]
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/accessibility", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "get":
        result(Self.flags)
      case "fields":
        FieldNames.install
        FieldNames.fields = call.arguments as? [[String: Any]] ?? []
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    guard display == nil else { return }
    display = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil, queue: .main
    ) { [weak self] _ in self?.send() }
    voiceOver = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
      DispatchQueue.main.async { self?.send() }
    }
  }

  private func send() {
    channel?.invokeMethod("changed", arguments: Self.flags)
  }
}

/// BUG-210: Flutter shows VoiceOver a text field as an `NSTextField` of its
/// own class that knows neither the name nor the error, and keeps an old value.
/// It is made only when something asks, so the class gets answers of its own:
/// what Dart last said about the field at that place.
enum FieldNames {
  /// Places in points from the top left corner of the Flutter view.
  static var fields: [[String: Any]] = []

  /// Once; without the class (another Flutter) VoiceOver hears what it did.
  static let install: Void = {
    guard let field = NSClassFromString("FlutterTextField") else { return }
    for (selector, key) in [
      (#selector(NSView.accessibilityLabel), "label"),
      (#selector(NSView.accessibilityValue), "value"),
      (#selector(NSView.accessibilityHelp), "help"),
    ] {
      let answer: @convention(block) (NSView) -> Any? = { view in
        match(view)?[key] as? String
      }
      class_replaceMethod(field, selector, imp_implementationWithBlock(answer), "@@:")
    }
  }()

  private static func match(_ native: NSView) -> [String: Any]? {
    guard let view = native.superview else { return nil }
    // The frame of this class is in the window, whatever its superview.
    var place = view.convert(native.frame, from: nil)
    if !view.isFlipped { place.origin.y = view.bounds.height - place.maxY }
    return best(fields, at: place)
  }

  /// The field that covers most of `place`.
  static func best(_ fields: [[String: Any]], at place: NSRect) -> [String: Any]? {
    let covered = fields.map { (field: $0, area: overlap($0, place)) }
    guard let most = covered.max(by: { $0.area < $1.area }), most.area > 0 else { return nil }
    return most.field
  }

  private static func overlap(_ field: [String: Any], _ place: NSRect) -> CGFloat {
    let n = { (key: String) in (field[key] as? NSNumber)?.doubleValue ?? 0 }
    let common = NSRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
      .intersection(place)
    return common.isNull ? 0 : common.width * common.height
  }
}

/// UI-022 (ADR-0117): `kinolune://` links opened in macOS (Info.plist
/// `CFBundleURLTypes`) go to Dart on the channel `app.kinolune/links`
/// (lib/platform/app_links.dart): `open` with the links while Dart listens,
/// `take` for those that came before. LaunchServices keeps one copy of the
/// app running, so a link brings the open window to the front.
///
/// UI-079: files come the same way, as `file://` URIs: a double click, «Open
/// With» and a drop on the Dock icon (`CFBundleDocumentTypes`).
final class LaunchLinks: NSObject {
  static let shared = LaunchLinks()

  private var channel: FlutterMethodChannel?
  private weak var window: NSWindow?
  private var pending: [String] = []
  /// Dart has asked for `take`: it listens, and `open` reaches it.
  private var dartListens = false

  func attach(_ messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    dartListens = false
    let channel = FlutterMethodChannel(
      name: "app.kinolune/links", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "take", let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.dartListens = true
      result(self.pending)
      self.pending.removeAll()
    }
    self.channel = channel
    // The Apple Event of a URL open; installed before launching finishes,
    // so a link that starts the app is not lost.
    NSAppleEventManager.shared().setEventHandler(
      self,
      andSelector: #selector(handleGetURL(_:withReply:)),
      forEventClass: AEEventClass(kInternetEventClass),
      andEventID: AEEventID(kAEGetURL))
  }

  @objc private func handleGetURL(
    _ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor
  ) {
    guard
      let link = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?
        .stringValue
    else { return }
    show(link)
  }

  /// Opens a link in the window, also in a closed one.
  func show(_ link: String) {
    window?.makeKeyAndOrderFront(nil)
    open([link])
  }

  /// Files and links of one `application(_:open:)`: files chosen together
  /// arrive together and play one after another.
  func open(urls: [URL]) {
    if window?.isMiniaturized == true { window?.deminiaturize(nil) }
    window?.makeKeyAndOrderFront(nil)
    open(urls.map { (($0 as NSURL).filePathURL ?? $0).absoluteString })
  }

  func open(_ args: [String]) {
    guard !args.isEmpty else { return }
    guard let channel = channel, dartListens else {
      pending.append(contentsOf: args)
      return
    }
    // Dart answers true once it took them; otherwise they wait for `take`.
    channel.invokeMethod("open", arguments: args) { [weak self] result in
      if (result as? Bool) != true {
        self?.pending.append(contentsOf: args)
      }
    }
  }
}

/// PLAY-012 (ADR-0153): AirPlay on the channel `app.kinolune/cast`
/// (lib/cast/cast_platform.dart). media_kit/libmpv cannot send video over
/// AirPlay, so a cast hands the stream (the app's LAN relay of the file or
/// a media server's HLS) to an AVPlayer and routes that player:
///
/// - `startDiscovery`: AVRouteDetector; while it sees AirPlay routes, Dart
///   gets one device, «AirPlay»;
/// - `airPlay`: prepares the AVPlayer at the position, opens the system
///   route picker (AVRoutePickerView for this player) over the cast button,
///   and answers true once the player plays on an AirPlay device, false
///   when the picker closes without one;
/// - `status`, `play`, `pause`, `seek`, `stop` drive that player. If the
///   route goes back to this Mac, the session ends (no picture here).
final class AirPlayBridge: NSObject, AVRoutePickerViewDelegate {
  static let shared = AirPlayBridge()

  private var channel: FlutterMethodChannel?
  private weak var view: NSView?
  private let detector = AVRouteDetector()
  private var routesObserver: NSObjectProtocol?
  private var player: AVPlayer?
  private var picker: AVRoutePickerView?
  private var pending: FlutterResult?
  private var externalObserver: NSKeyValueObservation?
  private var endObserver: NSObjectProtocol?
  private var finished = false
  private var wasExternal = false

  func attach(_ messenger: FlutterBinaryMessenger, view: NSView) {
    self.view = view
    let channel = FlutterMethodChannel(
      name: "app.kinolune/cast", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result)
    }
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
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
      player?.play()
      result(nil)
    case "pause":
      player?.pause()
      result(nil)
    case "seek":
      let ms = (args["positionMs"] as? NSNumber)?.int64Value ?? 0
      player?.seek(to: CMTime(value: ms, timescale: 1000))
      result(nil)
    case "stop":
      end(notify: true)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: discovery

  private func startDiscovery() {
    if routesObserver == nil {
      routesObserver = NotificationCenter.default.addObserver(
        forName: .AVRouteDetectorMultipleRoutesDetectedDidChange,
        object: detector, queue: .main
      ) { [weak self] _ in self?.publish() }
    }
    detector.isRouteDetectionEnabled = true
    publish()
  }

  private func publish() {
    // «Multiple routes»: this Mac and at least one AirPlay device. The name
    // is left to Dart (localized «AirPlay»).
    let devices: [[String: Any]] =
      detector.multipleRoutesDetected
      ? [["id": "airplay", "name": "", "tech": "airPlay"]] : []
    channel?.invokeMethod("devices", arguments: devices)
  }

  // MARK: session

  private func airPlay(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let urlString = args["url"] as? String, let url = URL(string: urlString),
      let view = view
    else {
      result(false)
      return
    }
    end(notify: false)
    let player = AVPlayer(url: url)
    player.allowsExternalPlayback = true
    let start = (args["positionMs"] as? NSNumber)?.int64Value ?? 0
    if start > 0 {
      player.seek(to: CMTime(value: start, timescale: 1000))
    }
    self.player = player
    finished = false
    wasExternal = false
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main
    ) { [weak self] _ in self?.finished = true }
    pending = result
    externalObserver = player.observe(\.isExternalPlaybackActive, options: [.new]) {
      [weak self] player, _ in
      DispatchQueue.main.async { self?.externalChanged(player) }
    }

    // The picker sits over the cast button (Flutter's origin is top-left).
    let x = (args["x"] as? NSNumber)?.doubleValue ?? 0
    let y = (args["y"] as? NSNumber)?.doubleValue ?? 0
    let w = max((args["width"] as? NSNumber)?.doubleValue ?? 1, 1)
    let h = max((args["height"] as? NSNumber)?.doubleValue ?? 1, 1)
    let top = view.isFlipped ? y : view.bounds.height - y - h
    let picker = AVRoutePickerView(frame: NSRect(x: x, y: top, width: w, height: h))
    picker.player = player
    picker.delegate = self
    view.addSubview(picker)
    self.picker = picker
    // Without a button to press, the picker stays over the cast button: the
    // next click opens it.
    Self.firstButton(in: picker)?.performClick(nil)
  }

  private static func firstButton(in view: NSView) -> NSButton? {
    for sub in view.subviews {
      if let b = sub as? NSButton { return b }
      if let b = firstButton(in: sub) { return b }
    }
    return nil
  }

  private func externalChanged(_ player: AVPlayer) {
    guard player === self.player else { return }
    if player.isExternalPlaybackActive {
      wasExternal = true
      player.play()
      answer(true)
    } else if wasExternal {
      // Back to this Mac: the cast is over.
      end(notify: true)
    }
  }

  func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
    // A route takes a moment to become active after the picker closes.
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
      guard let self = self, self.pending != nil,
        self.player?.isExternalPlaybackActive != true
      else { return }
      self.end(notify: false)
    }
  }

  private func answer(_ ok: Bool) {
    let pending = self.pending
    self.pending = nil
    pending?(ok)
    picker?.removeFromSuperview()
    picker = nil
  }

  private func status() -> [String: Any]? {
    guard let player = player, pending == nil else { return nil }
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
    return [
      "state": state,
      "positionMs": ms(player.currentTime()),
      "durationMs": ms(player.currentItem?.duration ?? .invalid),
      "idleReason": idle,
    ]
  }

  private func end(notify: Bool) {
    if pending != nil { answer(false) }
    externalObserver?.invalidate()
    externalObserver = nil
    if let o = endObserver { NotificationCenter.default.removeObserver(o) }
    endObserver = nil
    let had = player != nil
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    picker?.removeFromSuperview()
    picker = nil
    if notify && had { channel?.invokeMethod("sessionEnded", arguments: nil) }
  }
}
