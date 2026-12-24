// SPDX-License-Identifier: MPL-2.0
import Foundation
import Testing

@testable import Runner

/// BUG-262: a key of the island in a process without the app's engine.
struct RemoteKeyIntentTests {
  @available(iOS 17.0, *)
  @MainActor
  @Test func aKeyNobodyTakesEndsTheRemote() async throws {
    let press = RemoteKeyIntent.press
    let tries = RemoteKeyIntent.tries
    let unheard = RemoteKeyIntent.unheard
    defer {
      RemoteKeyIntent.press = press
      RemoteKeyIntent.tries = tries
      RemoteKeyIntent.unheard = unheard
    }
    var taken = 0
    var ended = 0
    RemoteKeyIntent.press = nil
    RemoteKeyIntent.tries = 0
    RemoteKeyIntent.unheard = { ended += 1 }
    _ = try await RemoteKeyIntent(device: "tv", key: "pause").perform()
    #expect(ended == 1)

    RemoteKeyIntent.press = { _, _ in taken += 1 }
    _ = try await RemoteKeyIntent(device: "tv", key: "pause").perform()
    #expect(taken == 1 && ended == 1)
  }
}

/// NET-022: what the download queue asks of the system.
struct DownloadPolicyTests {
  private func snapshot(_ map: [String: Any]) -> DownloadSnapshot { DownloadSnapshot(map) }

  @Test func readsTheReportOfDart() {
    let s = snapshot([
      "active": 3, "runnable": 2, "blockedByNetwork": 1, "jobId": 7, "title": "Film",
      "bytesDone": 5, "bytesTotal": NSNull(), "wifiOnly": true,
    ])
    #expect(s.active == 3 && s.runnable == 2 && s.blockedByNetwork == 1)
    #expect(s.jobId == 7 && s.title == "Film" && s.bytesDone == 5 && s.bytesTotal == nil)
  }

  @Test func keepsTheProcessOnlyWhileSomethingDownloads() {
    #expect(DownloadPolicy.keepsProcess(snapshot(["active": 2, "runnable": 1, "paused": 1])))
    #expect(!DownloadPolicy.keepsProcess(snapshot(["active": 1, "blockedByNetwork": 1])))
    #expect(!DownloadPolicy.keepsProcess(snapshot([:])))
  }

  @Test func asksForALaterLaunchUnlessTheUserPausedAll() {
    #expect(DownloadPolicy.needsKick(snapshot(["active": 1, "runnable": 1])))
    #expect(DownloadPolicy.needsKick(snapshot(["active": 1, "blockedByNetwork": 1])))
    #expect(DownloadPolicy.needsKick(snapshot(["active": 1, "held": 1])))
    #expect(!DownloadPolicy.needsKick(snapshot(["active": 1, "paused": 1])))
    #expect(!DownloadPolicy.needsKick(snapshot([:])))
  }

  @Test func saysHowMuchIsDone() {
    let en = Locale(identifier: "en_US")
    let one = snapshot(["runnable": 1, "bytesDone": 1_500_000_000, "bytesTotal": 4_000_000_000])
    #expect(DownloadPolicy.subtitle(one, locale: en) == "1.5 GB / 4 GB")
    let three = snapshot(["runnable": 3, "bytesDone": 2_000_000])
    #expect(DownloadPolicy.subtitle(three, locale: en) == "2 MB  +2")
  }

  @Test func progressGoesOnAcrossDownloads() {
    var p = DownloadProgress()
    p.update(snapshot(["active": 2, "jobId": 1, "bytesDone": 50, "bytesTotal": 100]))
    #expect(p.total == 2 * DownloadProgress.unit)
    #expect(p.completed == DownloadProgress.unit / 2)
    // The first is done, the second starts: one half of the whole.
    p.update(snapshot(["active": 1, "jobId": 2, "bytesDone": 0, "bytesTotal": 100]))
    #expect(p.total == 2 * DownloadProgress.unit)
    #expect(p.completed == DownloadProgress.unit)
    p.update(snapshot(["active": 1, "jobId": 2, "bytesDone": 100, "bytesTotal": 100]))
    #expect(p.completed == p.total)
  }

  @Test func progressMovesWithoutAKnownSize() {
    var p = DownloadProgress()
    p.update(snapshot(["active": 1, "jobId": 1, "bytesDone": 1_000_000]))
    let first = p.completed
    p.update(snapshot(["active": 1, "jobId": 1, "bytesDone": 900_000_000_000]))
    #expect(first > 0 && p.completed > first && p.completed < p.total)
  }
}
