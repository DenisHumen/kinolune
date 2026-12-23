// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import WatchRemoteKit

@MainActor
private final class FakePhone: PhoneLink {
    var reachable = true
    var asked: [WatchRequest] = []
    var reply: WatchReply? = WatchReply(ok: true, state: nil)
    var during: (() -> Void)?

    func ask(_ request: WatchRequest, limit _: TimeInterval) async -> PhoneAnswer {
        asked.append(request)
        during?()
        guard let reply else { return reachable ? .timedOut : .unreachable }
        return .reply(reply)
    }
}

@MainActor
final class WatchRemoteTests: XCTestCase {
    private let phone = FakePhone()
    private var clock = Date(timeIntervalSince1970: 1000)
    private lazy var remote = WatchRemote(link: phone) { [unowned self] in clock }

    private func playing(
        _ playing: Bool = true, position: Int = 60000, volume: Int = 50, device: String = "ktv"
    ) -> WatchState {
        WatchState(
            player: WatchPlayer(
                device: device, name: "Big TV", title: "Harbor Lights", positionMs: position,
                durationMs: 100_000, playing: playing, volume: volume),
            devices: [
                WatchDevice(id: "ktv", name: "Big TV", kind: .tv, plays: true),
                WatchDevice(id: "kpc", name: "Desk", kind: .desktop, plays: false),
            ],
            at: clock)
    }

    func testAsksWhatPlays() async {
        XCTAssertEqual(remote.screen, .connecting)
        phone.reply = WatchReply(ok: true, state: WatchState(player: nil, at: clock))
        await remote.refresh()
        XCTAssertEqual(phone.asked, [.refresh])
        XCTAssertEqual(remote.screen, .idle)
        remote.received(playing())
        XCTAssertEqual(remote.player?.title, "Harbor Lights")
        XCTAssertEqual(remote.devices.count, 2)
    }

    func testThePhoneIsAwayAndComesBack() async {
        phone.reachable = false
        await remote.refresh()
        XCTAssertEqual(remote.screen, .phoneAway)
        XCTAssertTrue(phone.asked.isEmpty)
        phone.reachable = true
        phone.reply = WatchReply(ok: true, state: playing())
        await remote.reachabilityChanged()
        XCTAssertNotNil(remote.player)
        phone.reachable = false
        phone.reply = nil
        await remote.togglePlay()
        XCTAssertEqual(remote.screen, .phoneAway)
        XCTAssertTrue(remote.failed)
    }

    func testAStateLeftLongAgoIsNotShown() {
        let old = playing()
        clock += 3600
        remote.received(old)
        XCTAssertEqual(remote.screen, .connecting)
    }

    func testOnlyAnAnswerIsSure() async {
        // The iPhone left it before the film began.
        remote.received(WatchState(player: nil, at: clock))
        XCTAssertEqual(remote.screen, .idle)
        let replies: [(WatchReply?, Bool)] = [
            (nil, false),
            (WatchReply(ok: true, state: nil), false),
            (WatchReply(ok: true, state: WatchState(player: nil, known: false, at: clock)), false),
            (WatchReply(ok: false, state: WatchState(player: nil, at: clock)), false),
            (WatchReply(ok: true, state: WatchState(player: nil, at: clock)), true),
            (WatchReply(ok: true, state: playing()), true),
        ]
        for (i, (reply, sure)) in replies.enumerated() {
            phone.reply = reply
            let answer = await remote.refresh()
            XCTAssertEqual(answer, sure, "\(i)")
        }
        XCTAssertNotNil(remote.player)
        phone.reachable = false
        let away = await remote.refresh()
        XCTAssertFalse(away)
    }

    func testNotKnownIsNotNothing() async {
        remote.received(playing())
        clock += 1
        remote.received(WatchState(player: nil, known: false, at: clock))
        XCTAssertNotNil(remote.player)
        phone.reply = WatchReply(ok: true, state: WatchState(player: nil, known: false, at: clock))
        await remote.refresh()
        XCTAssertNotNil(remote.player)
        remote.received(WatchState(player: nil, at: clock))
        XCTAssertEqual(remote.screen, .idle)
    }

    func testAFilmTurnedOnFromTheWatch() {
        remote.received(playing())
        remote.started(nil)
        XCTAssertEqual(remote.player?.device, "ktv")
        clock += 1
        remote.started(playing(device: "kpc"))
        XCTAssertEqual(remote.player?.device, "kpc")
    }

    func testTheClockRunsOnUntilTheEnd() {
        remote.received(playing())
        XCTAssertEqual(remote.positionMs(at: clock + 5), 65000)
        XCTAssertEqual(remote.positionMs(at: clock + 500), 100_000)
        clock += 1
        remote.received(playing(false))
        XCTAssertEqual(remote.positionMs(at: clock + 5), 60000)
    }

    func testAKeyShowsAtOnceAndTheAnswerCorrectsIt() async {
        remote.received(playing())
        phone.during = { [unowned self] in
            XCTAssertEqual(remote.player?.playing, false)
            // On its way before the key: does not undo it.
            remote.received(playing())
            XCTAssertEqual(remote.player?.playing, false)
        }
        phone.reply = WatchReply(ok: false, state: playing())
        await remote.togglePlay()
        XCTAssertEqual(phone.asked, [.key(.pause, device: "ktv", times: 1)])
        XCTAssertEqual(remote.player?.playing, true)
        XCTAssertTrue(remote.failed)
        phone.during = nil
        phone.reply = WatchReply(ok: true, state: nil)
        await remote.press(.skipForward)
        XCTAssertFalse(remote.failed)
        XCTAssertEqual(remote.positionMs(at: clock), 70000)
        await remote.press(.skipBack)
        XCTAssertEqual(remote.positionMs(at: clock), 60000)
    }

    func testTheCrownSendsItsStepsTogether() async {
        remote.received(playing())
        remote.turnVolume(to: 53)
        XCTAssertEqual(remote.player?.volume, 50, "less than a step")
        remote.turnVolume(to: 55)
        remote.turnVolume(to: 65)
        XCTAssertEqual(remote.player?.volume, 65)
        XCTAssertTrue(phone.asked.isEmpty)
        await remote.sendCrown()
        XCTAssertEqual(phone.asked, [.key(.volumeUp, device: "ktv", times: 3)])
        remote.turnVolume(to: 0)
        await remote.sendCrown()
        XCTAssertEqual(phone.asked.last, .key(.volumeDown, device: "ktv", times: 13))
        XCTAssertEqual(remote.player?.volume, 0)
        // Nothing left for the timer.
        await remote.sendCrown()
        XCTAssertEqual(phone.asked.count, 2)
    }

    func testAnotherDeviceTakesTheTitle() async {
        remote.received(playing())
        phone.during = { [unowned self] in XCTAssertEqual(remote.moving, "kpc") }
        phone.reply = WatchReply(ok: true, state: playing(device: "kpc"))
        await remote.select(remote.devices[1])
        XCTAssertEqual(phone.asked, [.select(device: "kpc")])
        XCTAssertNil(remote.moving)
        XCTAssertEqual(remote.player?.device, "kpc")
        // The one already controlled: nothing to ask.
        await remote.select(remote.devices[1])
        XCTAssertEqual(phone.asked.count, 1)
        phone.during = nil
        phone.reply = WatchReply(ok: false, state: playing(device: "kpc"))
        await remote.select(remote.devices[0])
        XCTAssertTrue(remote.failed)
    }
}
