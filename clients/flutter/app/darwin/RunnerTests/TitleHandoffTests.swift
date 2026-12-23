// SPDX-License-Identifier: MPL-2.0
// UI-082: what is offered to the other devices over Handoff and how it comes
// back as a link, on an iPhone and a Mac. The system itself is a stand-in.
import Foundation
import Testing

#if os(macOS)
  import FlutterMacOS
  @testable import Kinolune
#else
  import Flutter
  @testable import Runner
#endif

/// An activity that never reaches the system.
private final class FakeActivity: NSUserActivity {
  var shown = 0
  var resigned = 0
  var over = false
  private var asks = false

  /// Of its own: the real one may tell the system.
  override var needsSave: Bool {
    get { asks }
    set { asks = newValue }
  }

  override func becomeCurrent() { shown += 1 }
  override func resignCurrent() { resigned += 1 }
  override func invalidate() { over = true }
}

private final class Log {
  var activities: [FakeActivity] = []
  var now = 1_000_000
}

struct TitleHandoffTests {
  private let log = Log()
  private let bridge: TitleHandoffBridge

  init() {
    let log = self.log
    bridge = TitleHandoffBridge(
      make: { type in
        let activity = FakeActivity(activityType: type)
        log.activities.append(activity)
        return activity
      },
      now: { log.now })
  }

  private func call(_ method: String, _ arguments: Any? = nil) -> Any? {
    var answer: Any?
    bridge.handle(FlutterMethodCall(methodName: method, arguments: arguments)) { answer = $0 }
    return answer
  }

  private func film(_ position: Int, playing: Bool = true, rate: Double = 1) -> [String: Any] {
    [
      "key": "tmdb:movie:7", "position": position, "at": log.now, "rate": rate,
      "playing": playing, "duration": 6_000_000,
    ]
  }

  @Test func aPageIsOfferedWithItsKeyAlone() throws {
    #expect(call("set", ["key": "tmdb:tv:42"]) == nil)
    let activity = try #require(log.activities.first)
    #expect(activity.activityType == HandoffTitle.activityType)
    #expect(activity.shown == 1)
    #expect(activity.userInfo as? [String: String] == ["key": "tmdb:tv:42"])
    #expect(activity.title == nil)
    #expect(activity.webpageURL == nil)
    #expect(activity.isEligibleForHandoff)
    #expect(!activity.isEligibleForSearch)
    #expect(!activity.isEligibleForPublicIndexing)
    #if os(iOS)
      #expect(!activity.isEligibleForPrediction)
    #endif
  }

  @Test func theSystemGetsThePositionOfTheMomentItAsks() throws {
    _ = call("set", film(60_000, rate: 2))
    let activity = try #require(log.activities.first)
    #expect(activity.needsSave)
    log.now += 5_000
    bridge.userActivityWillSave(activity)
    #expect(activity.userInfo?["position"] as? Int == 70_000)
    #expect(activity.userInfo?["at"] as? Int == log.now)

    // Paused: neither the position nor its time moves.
    _ = call("set", film(70_000, playing: false))
    let paused = log.now
    log.now += 600_000
    bridge.userActivityWillSave(activity)
    #expect(activity.userInfo?["position"] as? Int == 70_000)
    #expect(activity.userInfo?["at"] as? Int == paused)
    #expect(log.activities.count == 1)
    #expect(activity.shown == 1)
  }

  @Test func aSilentPlayerDoesNotRunOn() {
    let film = HandoffTitle.Film(
      position: 10_000, at: 0, rate: 1, playing: true, duration: 6_000_000)
    let (position, at) = film.moved(to: 3_600_000)
    #expect(position == 10_000 + HandoffTitle.Film.longest)
    #expect(at == HandoffTitle.Film.longest)
    let end = HandoffTitle.Film(position: 99, at: 0, rate: 1, playing: true, duration: 100)
    #expect(end.moved(to: 5_000).position == 100)
  }

  @Test func anotherTitleAndAFilmAfterItsPageStartAnew() {
    _ = call("set", ["key": "tmdb:movie:7"])
    _ = call("set", film(0))
    #expect(log.activities.map(\.over) == [true, false])
    _ = call("set", ["key": "tmdb:movie:8"])
    #expect(log.activities.map(\.over) == [true, true, false])
    #expect(call("clear") == nil)
    #expect(log.activities.map(\.over) == [true, true, true])
    #expect(call("set", ["position": 5]) is FlutterError)
    #expect(log.activities.count == 3)
  }

  @Test func aClosedWindowOffersNothing() throws {
    _ = call("set", ["key": "tmdb:movie:7"])
    bridge.setOnScreen(false)
    #expect(log.activities.first?.resigned == 1)
    _ = call("set", ["key": "tmdb:movie:8"])
    let next = try #require(log.activities.last)
    #expect(next.shown == 0)
    bridge.setOnScreen(true)
    #expect(next.shown == 1)
  }

  @Test func anActivityOfAnotherDeviceBecomesALink() {
    let page = NSUserActivity(activityType: HandoffTitle.activityType)
    page.userInfo = ["key": "tmdb:tv:42"]
    #expect(SystemLink.of(page) == "kinolune://handoff?key=tmdb:tv:42")
    let film = NSUserActivity(activityType: HandoffTitle.activityType)
    film.userInfo = ["key": "tmdb:movie:7", "position": 70_000, "at": 1_005_000]
    #expect(
      SystemLink.of(film) == "kinolune://handoff?key=tmdb:movie:7&t=70000&at=1005000")
    let empty = NSUserActivity(activityType: HandoffTitle.activityType)
    #expect(SystemLink.of(empty) == nil)
  }

  @Test func theActivityIsDeclared() {
    let types = Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String]
    #expect(types?.contains(HandoffTitle.activityType) == true)
  }
}
