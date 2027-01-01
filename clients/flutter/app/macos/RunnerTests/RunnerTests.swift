// SPDX-License-Identifier: MPL-2.0
import Cocoa
import FlutterMacOS
import Testing

@testable import Kinolune

/// What the app says to Dart; Dart's answer to every question is ``answer``.
private final class FakeMessenger: NSObject, FlutterBinaryMessenger {
  var answer: Data?
  private var sent: [(channel: String, data: Data)] = []

  func calls(_ channel: String, _ codec: FlutterMethodCodec) -> [FlutterMethodCall] {
    sent.filter { $0.channel == channel }.map { codec.decodeMethodCall($0.data) }
  }

  /// The names on the channel of the mini window, with `on` where it has one.
  var pip: [String] {
    calls("app.kinolune/pip", FlutterStandardMethodCodec.sharedInstance()).map {
      guard let on = ($0.arguments as? [String: Any])?["on"] as? Bool else { return $0.method }
      return "\($0.method) \(on)"
    }
  }

  func send(onChannel channel: String, message: Data?) {
    if let message { sent.append((channel, message)) }
  }

  func send(
    onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply? = nil
  ) {
    send(onChannel: channel, message: message)
    if let answer { callback?(answer) }
  }

  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil
  ) -> FlutterBinaryMessengerConnection { 0 }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}

/// Counts the toggles; the test plays the animation.
private final class FakeWindow: NSWindow {
  private(set) var toggles = 0
  private var full = false

  static func make() -> FakeWindow {
    let window = FakeWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    return window
  }

  override var styleMask: NSWindow.StyleMask {
    get { full ? super.styleMask.union(.fullScreen) : super.styleMask }
    set { super.styleMask = newValue }
  }

  override func toggleFullScreen(_ sender: Any?) { toggles += 1 }

  func post(_ name: Notification.Name) {
    NotificationCenter.default.post(name: name, object: self)
  }

  func begin() {
    post(full ? NSWindow.willExitFullScreenNotification : NSWindow.willEnterFullScreenNotification)
  }

  func end() {
    full.toggle()
    post(full ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification)
  }
}

/// The work left for later turns of the main loop gets done.
private func turns(_ seconds: Double = 0.1) async throws {
  try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

/// BUG-263: Restart, Shut Down and Log Out.
@MainActor
struct SessionEndTests {
  private let messenger = FakeMessenger()
  private let end = SessionEnd()

  private func quit() -> NSAppleEventDescriptor {
    NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
  }

  @Test func onlyAQuitWithAReasonEndsTheSession() {
    let reason = NSAppleEventDescriptor(enumCode: OSType(kAERestart))
    let restart = quit()
    restart.setParam(reason, forKeyword: AEKeyword(kAEQuitReason))
    #expect(SessionEnd.isAsked(by: restart))
    #expect(!SessionEnd.isAsked(by: quit()))
    #expect(!SessionEnd.isAsked(by: nil))
  }

  @Test func theMacWaitsForDart() async throws {
    let codec = FlutterJSONMethodCodec.sharedInstance()
    var answers: [Bool] = []
    var asked = end.ask { answers.append($0) }
    #expect(!asked)
    end.attach(messenger)
    end.patience = 0.2
    for (response, quits) in [("exit", true), ("cancel", false)] {
      answers = []
      messenger.answer = codec.encodeSuccessEnvelope(["response": response])
      asked = end.ask { answers.append($0) }
      #expect(asked)
      try await turns(0.4)
      #expect(answers == [quits])
    }
    #expect(
      messenger.calls("flutter/platform", codec).map({ $0.method })
        == ["System.requestAppExit", "System.requestAppExit"])
  }

  @Test func aSilentDartDoesNotHoldTheMac() async throws {
    var answers: [Bool] = []
    end.attach(messenger)
    end.patience = 0.1
    let asked = end.ask { answers.append($0) }
    #expect(asked)
    #expect(answers.isEmpty)
    try await turns(0.4)
    #expect(answers == [true])
  }
}

/// BUG-263: what plays on the TV is over, and the app was kept for its remote.
@MainActor
struct RemotePanelEndTests {
  private let window = FakeWindow.make()
  private let messenger = FakeMessenger()

  /// Whether the app quits after [happened] and the end on the TV.
  private func quits(after happened: [Notification.Name]) async throws -> Bool {
    var quit = false
    let panel = RemotePanel()
    panel.patience = 0.1
    panel.terminate = { quit = true }
    panel.attach(messenger, window: window)
    for name in happened { window.post(name) }
    try await turns()
    panel.end()
    try await turns(0.4)
    return withExtendedLifetime(panel) { quit }
  }

  @Test func aHiddenWindowIsNotAClosedOne() async throws {
    // Never on the screen, as after ⌘H.
    #expect(!window.isVisible)
    let quit = try await quits(after: [])
    #expect(!quit)
  }

  @Test func aClosedWindowIs() async throws {
    let closed = try await quits(after: [NSWindow.willCloseNotification])
    #expect(closed)
    let reopened = try await quits(after: [
      NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification,
    ])
    #expect(!reopened)
  }
}

/// BUG-263: full screen, the closed window and the other monitors.
@MainActor
struct MiniWindowTests {
  private let window = FakeWindow.make()
  private let messenger = FakeMessenger()
  private let mini = MiniWindow()

  init() { mini.attach(messenger, window: window) }

  @Test func fullScreenTakenBackDuringTheAnimation() async throws {
    mini.setFullscreen(true)
    try await turns()
    #expect(window.toggles == 1)
    // Once before macOS tells of the animation, once during it.
    mini.setFullscreen(false)
    try await turns()
    window.begin()
    mini.setFullscreen(false)
    try await turns()
    #expect(window.toggles == 1)
    window.end()
    try await turns()
    #expect(window.toggles == 2)
    window.begin()
    window.end()
    try await turns()
    #expect(window.toggles == 2)
    #expect(!window.styleMask.contains(.fullScreen))
    // Dart hears only the end.
    #expect(messenger.pip == ["fullscreen false"])
  }

  @Test func onlyTheUsualWindowIsRemembered() async throws {
    // BUG-733
    let name = "kinolune-test-\(UUID().uuidString)"
    defer { NSWindow.removeFrame(usingName: name) }
    let window = FakeWindow.make()
    let mini = MiniWindow()
    window.setFrameAutosaveName(name)
    defer { window.setFrameAutosaveName("") }
    mini.attach(messenger, window: window)
    window.begin()
    window.end()
    try await turns()
    #expect(window.frameAutosaveName.isEmpty)
    window.begin()
    window.end()
    try await turns()
    #expect(window.frameAutosaveName == name)
  }

  @Test func theFirstWindowFitsTheScreen() {
    #expect(
      MainFlutterWindow.firstFrame(in: NSRect(x: 0, y: 50, width: 1920, height: 1000))
        == NSRect(x: 320, y: 150, width: 1280, height: 800))
    let small = NSRect(x: 0, y: 0, width: 1024, height: 700)
    #expect(MainFlutterWindow.firstFrame(in: small) == small)
  }

  @Test func theLastRequestWins() async throws {
    mini.setFullscreen(true)
    try await turns()
    window.begin()
    mini.setFullscreen(false)
    mini.setFullscreen(true)
    window.end()
    try await turns()
    #expect(window.toggles == 1)
    #expect(messenger.pip == ["fullscreen true"])
  }

  @Test func dartHearsThatTheWindowIsClosed() async throws {
    window.post(NSWindow.willMiniaturizeNotification)
    try await turns()
    #expect(messenger.pip.isEmpty)
    window.post(NSWindow.willCloseNotification)
    try await turns()
    #expect(messenger.pip == ["closed"])
    // It is back; the next time it becomes key says nothing.
    window.post(NSWindow.didBecomeKeyNotification)
    window.post(NSWindow.didBecomeKeyNotification)
    try await turns()
    #expect(messenger.pip == ["closed", "opened"])
  }

  @Test func theShadesFollowTheMonitors() async throws {
    let left = NSRect(x: 0, y: 0, width: 8, height: 8)
    let right = NSRect(x: 20, y: 0, width: 8, height: 8)
    mini.otherScreens = { _ in [left] }
    mini.dim(true)
    #expect(mini.shades.map({ $0.frame }) == [left])
    // Another monitor.
    mini.otherScreens = { _ in [left, right] }
    NotificationCenter.default.post(
      name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
    try await turns()
    #expect(mini.shades.map({ $0.frame }) == [left, right])
    // The film's own is gone, the window moves to the one that was dark.
    mini.otherScreens = { _ in [] }
    window.post(NSWindow.didChangeScreenNotification)
    try await turns()
    #expect(mini.shades.isEmpty)
    // Not dimmed: a new monitor stays bright.
    mini.dim(false)
    mini.otherScreens = { _ in [left] }
    window.post(NSWindow.didChangeScreenNotification)
    try await turns()
    #expect(mini.shades.isEmpty)
  }
}
