// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing
import UserNotifications

@testable import Runner

/// EXT-003: what the buttons of our notifications mean, and which
/// notifications have to go.
struct NoticeActionsTests {
  private let film = "kinolune://item/m1?s=0123456789abcdef"
  private let open = WatchPrivacy(scope: "0123456789abcdef", keep: true, locked: false)

  @Test func buttonsOfATitle() {
    #expect(NoticePlan(action: "tv", payload: film) == .tv(id: "m1", scope: "0123456789abcdef"))
    #expect(NoticePlan(action: "later", payload: film) == .later)
    #expect(NoticePlan(action: "mute", payload: film) == nil)
  }

  @Test func buttonOfAChannel() {
    #expect(
      NoticePlan(action: "mute", payload: "kinolune://twitch/live/lunaforge")
        == .mute(login: "lunaforge"))
    #expect(NoticePlan(action: "tv", payload: "kinolune://twitch/live/lunaforge") == nil)
    #expect(NoticePlan(action: "mute", payload: "kinolune://twitch/live?c=a,b") == nil)
  }

  @Test(arguments: [
    nil, "", "twitch/channel/lunaforge", "kinolune://item", "kinolune://item/m1",
    "kinolune://item/m1/x?s=1", "https://item/m1?s=1", "kinolune://downloads",
  ] as [String?])
  func nothingElseIsOurs(payload: String?) {
    #expect(NoticePlan(action: "tv", payload: payload) == nil)
    #expect(NoticePlan(action: UNNotificationDefaultActionIdentifier, payload: payload) == nil)
  }

  @Test func aTapIsNotAButton() {
    #expect(NoticePlan(action: UNNotificationDefaultActionIdentifier, payload: film) == nil)
  }

  @Test func whatHasToGo() {
    #expect(!NoticeActions.stale(film, open))
    #expect(NoticeActions.stale(film, WatchPrivacy(scope: open.scope, keep: false, locked: false)))
    #expect(NoticeActions.stale(film, WatchPrivacy(scope: open.scope, keep: true, locked: true)))
    #expect(NoticeActions.stale(film, WatchPrivacy(scope: "another", keep: true, locked: false)))
    #expect(!NoticeActions.stale(film, WatchPrivacy(keep: true, locked: false)), "no news of a profile")
  }

  @Test func channelsAndDownloadsStay() {
    let locked = WatchPrivacy(keep: false, locked: true)
    #expect(!NoticeActions.stale("kinolune://twitch/live/lunaforge", locked))
    #expect(!NoticeActions.stale("kinolune://downloads", locked))
    #expect(!NoticeActions.stale(nil, locked))
  }

  private var shown: UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = "Harbor Lights"
    content.body = "Downloaded"
    content.categoryIdentifier = "title.tv"
    content.userInfo = ["payload": film, "NotificationId": 7]
    return content
  }

  @Test func aFailureKeepsTheTitleAndTheButtons() {
    let said = NoticeActions.failure(of: shown, say: "Big TV does not answer", bare: false)
    #expect(said.title == "Harbor Lights")
    #expect(said.body == "Big TV does not answer")
    #expect(said.categoryIdentifier == "title.tv")
    #expect(said.userInfo["payload"] as? String == film)
  }

  @Test func aBareFailureNamesNothing() {
    let said = NoticeActions.failure(of: shown, say: "Open Kinolune on iPhone", bare: true)
    #expect(said.title == "Kinolune")
    #expect(said.categoryIdentifier.isEmpty)
    #expect(said.userInfo["payload"] as? String == "")
    #expect(said.userInfo["NotificationId"] as? Int == 7)
  }
}
