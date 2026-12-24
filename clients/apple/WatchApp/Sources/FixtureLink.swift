// SPDX-License-Identifier: MPL-2.0
// EXT-002: a made-up iPhone for a look at the screens in one simulator:
//   simctl launch <watch> app.kinolune.watchkitapp -WatchFixture playing
// (playing, idle, away). Debug builds only.
#if DEBUG
import Foundation
import WatchRemoteKit

@MainActor
final class FixtureLink: PhoneLink {
    let reachable: Bool
    private var player: WatchPlayer?
    private var at = Date()
    private var tv = "tv"

    init?(_ name: String?) {
        switch name {
        case "playing":
            reachable = true
            player = WatchPlayer(
                device: "tv", name: "Living Room", title: "Harbor Lights", subtitle: "S1 E2 · Low Tide",
                positionMs: 1_325_000, durationMs: 2_880_000, volume: 60, hasNext: true
            )
        case "idle": reachable = true
        case "away": reachable = false
        default: return nil
        }
    }

    func ask(_ request: WatchRequest) async -> WatchReply? {
        guard reachable else { return nil }
        if var p = player {
            let now = Date()
            if p.playing { p.positionMs += Int(now.timeIntervalSince(at) * 1000) }
            at = now
            switch request {
            case .refresh: break
            case let .select(device): (p.device, p.name) = (device, device == "tv" ? "Living Room" : "Desk")
            case let .key(key, _, times):
                switch key {
                case .play: p.playing = true
                case .pause: p.playing = false
                case .skipBack: p.positionMs = max(0, p.positionMs - 10000)
                case .skipForward: p.positionMs += 10000
                case .volumeUp: p.volume = min(100, p.volume + 5 * times)
                case .volumeDown: p.volume = max(0, p.volume - 5 * times)
                case .next: (p.subtitle, p.positionMs, p.hasNext) = ("S1 E3 · High Water", 0, false)
                }
            }
            player = p
        }
        return WatchReply(ok: true, state: WatchState(
            player: player,
            devices: player == nil ? [] : [
                WatchDevice(id: "tv", name: "Living Room", kind: .tv, plays: player?.device == "tv"),
                WatchDevice(id: "pc", name: "Desk", kind: .desktop, plays: player?.device == "pc"),
            ],
            at: at
        ))
    }
}
#endif
