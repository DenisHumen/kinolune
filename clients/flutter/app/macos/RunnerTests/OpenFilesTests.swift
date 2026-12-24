// SPDX-License-Identifier: MPL-2.0
import Cocoa
import FlutterMacOS
import Testing
import UniformTypeIdentifiers

@testable import Kinolune

/// Dart on the other end of the channels.
private final class FakeDart: NSObject, FlutterBinaryMessenger {
  private(set) var calls: [FlutterMethodCall] = []
  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  private let codec = FlutterStandardMethodCodec.sharedInstance()

  func invoke(_ channel: String, _ method: String) -> Any? {
    var answer: Any?
    let call = FlutterMethodCall(methodName: method, arguments: nil)
    handlers[channel]?(codec.encode(call)) { data in
      if let data { answer = self.codec.decodeEnvelope(data) }
    }
    return answer
  }

  func send(onChannel channel: String, message: Data?) {
    if let message { calls.append(codec.decodeMethodCall(message)) }
  }

  func send(
    onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply? = nil
  ) {
    send(onChannel: channel, message: message)
    callback?(codec.encodeSuccessEnvelope(true))
  }

  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil
  ) -> FlutterBinaryMessengerConnection {
    handlers[channel] = handler
    return 0
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}

/// UI-079: files on their way to Dart.
@MainActor
struct OpenedFilesTests {
  private let dart = FakeDart()
  private let links = LaunchLinks()
  private let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
    backing: .buffered, defer: true)

  init() {
    window.isReleasedWhenClosed = false
  }

  private let files = [
    URL(fileURLWithPath: "/Films/Part 1.mkv"), URL(fileURLWithPath: "/Films/Part 2.mkv"),
  ]

  @Test func filesOfTheColdStartWaitForDart() {
    links.open(urls: files)
    links.attach(dart, window: window)
    #expect(dart.calls.isEmpty)
    let taken = dart.invoke("app.kinolune/links", "take") as? [String]
    #expect(taken == ["file:///Films/Part%201.mkv", "file:///Films/Part%202.mkv"])
    #expect((dart.invoke("app.kinolune/links", "take") as? [String])?.isEmpty == true)
    window.close()
  }

  @Test func filesBeforeTheFirstTakeWaitToo() {
    links.attach(dart, window: window)
    links.open(urls: files)
    #expect(dart.calls.isEmpty)
    #expect((dart.invoke("app.kinolune/links", "take") as? [String])?.count == 2)
    window.close()
  }

  @Test func filesChosenTogetherComeTogether() {
    links.attach(dart, window: window)
    _ = dart.invoke("app.kinolune/links", "take")
    links.open(urls: files)
    #expect(dart.calls.count == 1)
    #expect(dart.calls.first?.method == "open")
    #expect((dart.calls.first?.arguments as? [String])?.count == 2)
    window.close()
  }
}

/// UI-079: «Open Recent».
struct RecentFilesTests {
  private let defaults: UserDefaults
  private let root: URL

  init() throws {
    let name = "recent-\(UUID().uuidString)"
    defaults = try #require(UserDefaults(suiteName: name))
    root = FileManager.default.temporaryDirectory
      .resolvingSymlinksInPath().appendingPathComponent(name)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  private func file(_ name: String) throws -> String {
    let url = root.appendingPathComponent(name)
    try Data([1]).write(to: url)
    return url.path
  }

  private func names(_ profile: String = "a") -> [String] {
    RecentFiles(defaults: defaults).list(profile: profile).compactMap { $0["name"] }
  }

  @Test func theNewestIsFirstAndEveryFileIsThereOnce() throws {
    let recents = RecentFiles(defaults: defaults)
    recents.note(try file("one.mkv"), profile: "a")
    recents.note(try file("two.mkv"), profile: "a")
    recents.note(try file("one.mkv"), profile: "a")
    #expect(names() == ["one.mkv", "two.mkv"])
  }

  @Test func theListIsShort() throws {
    let recents = RecentFiles(defaults: defaults)
    for i in 0..<(RecentFiles.limit + 3) { recents.note(try file("\(i).mkv"), profile: "a") }
    #expect(names().count == RecentFiles.limit)
    #expect(names().first == "\(RecentFiles.limit + 2).mkv")
  }

  @Test func everyProfileHasItsOwn() throws {
    let recents = RecentFiles(defaults: defaults)
    recents.note(try file("one.mkv"), profile: "a")
    recents.note(try file("two.mkv"), profile: "b")
    recents.forget(profile: "a")
    #expect(names("a").isEmpty)
    #expect(names("b") == ["two.mkv"])
  }

  @Test func aFileOpensAfterARestartAndAMissingOneDoesNot() throws {
    let path = try file("one.mkv")
    RecentFiles(defaults: defaults).note(path, profile: "a")
    let next = RecentFiles(defaults: defaults)
    #expect(next.open(path, profile: "a")?.lastPathComponent == "one.mkv")
    #expect(next.open(path, profile: "b") == nil)
    try FileManager.default.removeItem(atPath: path)
    #expect(next.open(path, profile: "a") == nil)
    // Its disk may come back.
    #expect(names() == ["one.mkv"])
  }
}

/// UI-079: files of a share the Finder mounted.
struct MountedShareTests {
  @Test func thePlaceOnTheServer() {
    let place = MountedShare.place(
      of: "/Volumes/media/Films/a.mkv", volume: "/Volumes/media", share: "/media/")
    #expect(place == "/media/Films/a.mkv")
    #expect(MountedShare.place(of: "/Films/a.mkv", volume: "/Volumes/media", share: "/media") == nil)
  }

  @Test func namesAreComposed() throws {
    let place = try #require(
      MountedShare.place(of: "/Volumes/m/и\u{306}.mkv", volume: "/Volumes/m", share: "/m"))
    #expect(Array(place.unicodeScalars) == Array("/m/\u{439}.mkv".unicodeScalars))
  }

  @Test func aFileOfThisMacHasNone() {
    #expect(MountedShare.place(of: NSTemporaryDirectory()) == nil)
  }
}

/// UI-079: what the Finder reads in Info.plist.
struct DocumentTypesTests {
  @Test func everyTypeIsAnAlternate() throws {
    let types = try #require(
      Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
    #expect(types.count == 3)
    for type in types {
      #expect(type["LSHandlerRank"] as? String == "Alternate")
      #expect(type["CFBundleTypeRole"] as? String == "Viewer")
    }
  }

  @Test func thePanelTakesFilmsMusicAndSubtitles() throws {
    for name in ["mkv", "mp4", "webm", "mp3", "flac", "srt", "ass"] {
      let type = try #require(UTType(filenameExtension: name))
      #expect(OpenFiles.types.contains { type.conforms(to: $0) }, "\(name)")
    }
  }
}
