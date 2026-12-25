// SPDX-License-Identifier: MPL-2.0
// EXT-005: a made-up iPhone and library for a look at every screen in one
// simulator, without a phone:
//   simctl launch <watch> app.kinolune.watchkitapp -WatchFixture home
// The names are the cases of `Fixture`. Debug builds only.
#if DEBUG
import Foundation
import WatchRemoteKit

enum Fixture: String, CaseIterable {
    /// The library: unfinished titles; only sections; what plays on top;
    /// nothing at all.
    case home, menu, now, empty
    /// A section; without pictures; without titles.
    case films, tiles, nothing
    case search
    case searchNone = "search-none"
    /// Pages of a show and of a film.
    case title, movie
    case episodes, seasons
    /// Where to play: at home; also away; nobody is there.
    case devices
    case alone = "none"
    case devicesAway = "devices-away"
    /// Turning on, and the five answers why not.
    case start
    case failFile = "fail-file"
    case failOpen = "fail-open"
    case failThere = "fail-there"
    case failOff = "fail-off"
    case failSilent = "fail-silent"
    /// The remote; "play" goes there from the page of a title.
    case playing, volume, play
    case remoteDevices = "remote-devices"
    /// The iPhone: out of reach, silent, too old, locked, not heard yet.
    case away, closed, old, locked, connecting

    static let current: Fixture? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-WatchFixture"), i + 1 < arguments.count else { return nil }
        return Fixture(rawValue: arguments[i + 1])
    }()

    /// A new one each time: nothing comes from an earlier launch.
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("fixture-\(UUID().uuidString)", isDirectory: true)

    var plays: Bool {
        switch self {
        case .playing, .volume, .remoteDevices, .now: true
        default: false
        }
    }

    /// The word on the wire of a start that is refused.
    var why: String? {
        switch self {
        case .failFile: "not_found"
        case .failOpen: "source_off"
        case .failThere: "picker"
        case .failOff: "disabled"
        case .failSilent: "silent"
        default: nil
        }
    }

    /// Goes to the screen of this fixture as a person would.
    @MainActor
    func open(_ router: Router, _ library: WatchLibrary, _ remote: WatchRemote) async {
        let show = FixtureLibrary.harbor
        switch self {
        case .films, .tiles: router.path = [.list(.movies)]
        case .nothing: router.path = [.list(.favorites)]
        case .search, .searchNone: router.path = [.search(FixtureLibrary.query)]
        case .title: router.path = [.title(show)]
        case .movie: router.path = [.title(FixtureLibrary.dunes)]
        case .episodes, .seasons, .devices, .devicesAway, .alone, .start, .play, .failFile, .failOpen, .failThere,
             .failOff, .failSilent:
            await library.refreshHome()
            let model = TitleModel(card: show, library: library)
            await model.load()
            await model.loadDevices()
            router.path = [.title(show)]
            switch self {
            case .episodes: router.path.append(.episodes(model))
            case .seasons: router.path += [.episodes(model), .seasons(model)]
            case .devices, .devicesAway, .alone: router.path.append(.devices(model))
            default:
                if let play = model.page?.play { router.play(play, from: model) }
            }
        case .volume, .remoteDevices:
            while remote.player == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            router.path = self == .volume ? [.remote] : [.remote, .remoteDevices]
        case .home, .menu, .now, .empty, .playing, .away, .closed, .old, .locked, .connecting:
            break
        }
    }
}

@MainActor
final class FixtureLink: PhoneLink {
    private let fixture: Fixture
    private var player: WatchPlayer?
    private var at = Date()
    private var starts = 0

    var reachable: Bool { fixture != .away }

    init(_ fixture: Fixture) {
        self.fixture = fixture
        if fixture.plays { player = FixtureLibrary.player(on: FixtureLibrary.tv) }
    }

    func ask(_ request: WatchRequest, limit: TimeInterval) async -> PhoneAnswer {
        switch fixture {
        case .away:
            return .unreachable
        case .connecting:
            try? await Task.sleep(for: .seconds(limit))
            return .timedOut
        case .closed where !request.isRemote:
            return .reply(WatchReply(ok: false, no: .starting))
        case .locked where !request.isRemote:
            return .reply(WatchReply(ok: false, no: .locked))
        case .old where !request.isRemote:
            var reply = WatchReply(ok: false)
            reply.version = 1
            return .reply(reply)
        default:
            return .reply(await reply(to: request))
        }
    }

    private func reply(to request: WatchRequest) async -> WatchReply {
        switch request {
        case .refresh:
            break
        case let .select(device):
            let to = FixtureLibrary.devices.first { $0.id == device }
            run { p in if let to { (p.device, p.name) = (to.id, to.name) } }
        case let .key(key, _, times):
            run { p in Self.press(key, times, &p) }
        case let .start(_, device, _):
            return await start(on: device)
        default:
            guard let page = FixtureLibrary.page(request, fixture) else { return WatchReply(ok: false, no: .gone) }
            return WatchReply(ok: true, page: page)
        }
        run { _ in }
        return WatchReply(ok: true, state: state)
    }

    /// The film goes on between two questions.
    private func run(_ change: (inout WatchPlayer) -> Void) {
        let now = Date()
        if var p = player {
            if p.playing { p.positionMs += Int(now.timeIntervalSince(at) * 1000) }
            change(&p)
            player = p
        }
        at = now
    }

    private var state: WatchState {
        WatchState(
            player: player,
            devices: FixtureLibrary.devices.map { device in
                var device = device
                device.plays = device.id == player?.device
                return device
            },
            privacy: WatchPrivacy(scope: FixtureLibrary.scope, keep: false, locked: fixture == .locked),
            at: at)
    }

    private func start(on id: String) async -> WatchReply {
        if let why = fixture.why { return WatchReply(ok: false, no: .refused, why: why) }
        try? await Task.sleep(for: .seconds(1))
        starts += 1
        // "start" stays on its screen as a sleeping disk would.
        if fixture == .start || starts < 2 { return WatchReply(ok: false, no: .opening) }
        let device = FixtureLibrary.devices.first { $0.id == id } ?? FixtureLibrary.tv
        player = FixtureLibrary.player(on: device)
        at = Date()
        return WatchReply(ok: true, state: state)
    }

    private static func press(_ key: WatchKey, _ times: Int, _ p: inout WatchPlayer) {
        switch key {
        case .play: p.playing = true
        case .pause: p.playing = false
        case .skipBack: p.positionMs = max(0, p.positionMs - 10000)
        case .skipForward: p.positionMs += 10000
        case .volumeUp: p.volume = min(100, p.volume + 5 * times)
        case .volumeDown: p.volume = max(0, p.volume - 5 * times)
        case .next: (p.subtitle, p.positionMs, p.hasNext) = (FixtureLibrary.episodeName(3), 0, false)
        }
    }
}

private extension WatchRequest {
    /// Answered by an old iPhone app and under a lock too.
    var isRemote: Bool {
        switch self {
        case .refresh, .key, .select: true
        default: false
        }
    }
}
#endif
