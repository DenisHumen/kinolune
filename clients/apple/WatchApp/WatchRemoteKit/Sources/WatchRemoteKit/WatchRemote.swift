// SPDX-License-Identifier: MPL-2.0
// EXT-002: the remote on the watch without its screens. It shows a key at
// once and lets the answer of the iPhone correct it; a state that was on its
// way before the key does not undo it.
import Foundation

/// What became of a request. The reason matters: a too large answer is asked
/// for again in a smaller size, and an unknown outcome is not a refusal.
public enum PhoneAnswer: Equatable, Sendable {
    case reply(WatchReply)
    case timedOut
    case unreachable
    /// The code of a `WCError`.
    case failed(Int)
}

/// The way to the iPhone (WatchLink.swift; a fake in tests).
@MainActor
public protocol PhoneLink: AnyObject {
    /// The iPhone is near and its app can be woken.
    var reachable: Bool { get }
    func ask(_ request: WatchRequest, limit: TimeInterval) async -> PhoneAnswer
}

@MainActor
public final class WatchRemote: ObservableObject {
    public enum Screen: Equatable, Sendable {
        case connecting, phoneAway, idle
        case playing(WatchPlayer)
    }

    /// A step of the volume keys, in percent (`remoteVolumeStep` in Dart).
    public static let volumeStep = 5
    /// While the app is open it asks again this often.
    public static let refreshEvery: TimeInterval = 10
    /// An older state is not shown before the iPhone confirms it.
    static let freshFor: TimeInterval = 30
    /// Steps of the crown wait this long for more.
    static let crownPause: Duration = .milliseconds(250)
    /// States that left before a key was done come this late.
    static let settle: TimeInterval = 2

    @Published public private(set) var screen: Screen = .connecting
    @Published public private(set) var devices: [WatchDevice] = []
    /// The device asked to take the title.
    @Published public private(set) var moving: String?
    /// The last key or choice did nothing; goes with the next one.
    @Published public private(set) var failed = false

    /// Every answer, before the remote reads it: the privacy in its state goes
    /// to `WatchLibrary`.
    var onReply: (@MainActor (WatchReply) -> Void)?

    private let link: PhoneLink
    private let now: () -> Date
    private var state: WatchState?
    /// Requests on their way; their answer is newer than any other state.
    private var asking = 0
    /// What is shown came with an answer, and not from an earlier state.
    private var told = false
    private var pressedAt: Date?
    private var crownSteps = 0
    private var crownTask: Task<Void, Never>?

    public init(link: PhoneLink, now: @escaping () -> Date = Date.init) {
        self.link = link
        self.now = now
    }

    public var player: WatchPlayer? {
        if case let .playing(p) = screen { p } else { nil }
    }

    /// When the iPhone knew what is shown.
    var shownAt: Date? { state?.at }

    /// The position now: it runs on between two states.
    public func positionMs(at date: Date) -> Int {
        guard let state, let p = player else { return 0 }
        let moved = p.playing ? max(0, date.timeIntervalSince(state.at)) * 1000 * p.rate : 0
        let position = p.positionMs + Int(moved)
        return p.durationMs > 0 ? min(position, p.durationMs) : position
    }

    // MARK: From the iPhone

    /// A state it sent by itself, or the one it left while the app was shut.
    public func received(_ new: WatchState) {
        // Not known is not «nothing plays».
        guard new.known else { return }
        if let state, new.at < state.at { return }
        guard now().timeIntervalSince(new.at) < Self.freshFor || state != nil else { return }
        if asking > 0 || crownSteps != 0 { return }
        if let pressedAt, new.at.timeIntervalSince(pressedAt) < Self.settle, differs(new) { return }
        show(new)
    }

    /// A film was turned on from the watch: this is its player. Nil: the
    /// iPhone has not heard from it yet.
    public func started(_ new: WatchState?) {
        failed = false
        guard let new, new.known else { return }
        pressedAt = nil
        show(new)
    }

    /// Contradicts what was just pressed.
    private func differs(_ new: WatchState) -> Bool {
        guard let mine = player, let theirs = new.player else { return false }
        return mine.device == theirs.device && (mine.playing != theirs.playing || mine.volume != theirs.volume)
    }

    public func reachabilityChanged() async {
        if link.reachable { await refresh() } else { away() }
    }

    private func away() {
        screen = .phoneAway
        devices = []
        moving = nil
    }

    private func show(_ new: WatchState) {
        state = new
        devices = new.devices
        screen = new.player.map(Screen.playing) ?? .idle
    }

    // MARK: To the iPhone

    /// True: the iPhone has just said what plays, or that nothing does. A
    /// state it left earlier may be out of date.
    @discardableResult
    public func refresh() async -> Bool {
        guard link.reachable else {
            away()
            return false
        }
        if screen == .phoneAway { screen = .connecting }
        guard asking == 0 else { return false }
        told = false
        _ = await ask(.refresh)
        return told
    }

    public func togglePlay() async {
        guard let p = player else { return }
        await press(p.playing ? .pause : .play)
    }

    public func press(_ key: WatchKey, times: Int = 1) async {
        guard let p = player else { return }
        expect(key, times: times)
        failed = false
        pressedAt = now()
        failed = await !ask(.key(key, device: p.device, times: times))
    }

    /// The crown turned to `volume`: the steps go together once it rests.
    public func turnVolume(to volume: Int) {
        guard let p = player else { return }
        let steps = (volume - p.volume) / Self.volumeStep
        guard steps != 0 else { return }
        expect(steps > 0 ? .volumeUp : .volumeDown, times: abs(steps))
        crownSteps += steps
        crownTask?.cancel()
        crownTask = Task { [weak self] in
            try? await Task.sleep(for: Self.crownPause)
            guard !Task.isCancelled else { return }
            await self?.sendCrown()
        }
    }

    func sendCrown() async {
        let steps = crownSteps
        crownSteps = 0
        guard steps != 0, let p = player else { return }
        failed = false
        pressedAt = now()
        failed = await !ask(.key(steps > 0 ? .volumeUp : .volumeDown, device: p.device, times: abs(steps)))
    }

    public func select(_ device: WatchDevice) async {
        guard moving == nil, device.id != player?.device else { return }
        moving = device.id
        failed = false
        failed = await !ask(.select(device: device.id))
        moving = nil
    }

    private func ask(_ request: WatchRequest) async -> Bool {
        asking += 1
        let answer = await link.ask(request, limit: WatchWire.replyTimeout)
        asking -= 1
        guard case let .reply(reply) = answer else {
            // Out of reach, or an iPhone app too old to answer.
            if !link.reachable || state == nil { away() }
            return false
        }
        onReply?(reply)
        // While another key is on its way its answer is the newer one.
        if asking == 0, crownSteps == 0, let new = reply.state, new.known {
            show(new)
            told = reply.ok
        }
        return reply.ok
    }

    /// Shows what a key will do.
    private func expect(_ key: WatchKey, times: Int) {
        guard var p = player, let state else { return }
        let t = now()
        p.positionMs = positionMs(at: t)
        switch key {
        case .play: p.playing = true
        case .pause: p.playing = false
        case .skipBack: p.positionMs = max(0, p.positionMs - 10000)
        case .skipForward:
            p.positionMs += 10000
            if p.durationMs > 0 { p.positionMs = min(p.positionMs, p.durationMs) }
        case .volumeUp: p.volume = min(100, p.volume + Self.volumeStep * times)
        case .volumeDown: p.volume = max(0, p.volume - Self.volumeStep * times)
        case .next: break // The title is not known here.
        }
        self.state = WatchState(player: p, devices: state.devices, privacy: state.privacy, at: t)
        screen = .playing(p)
    }
}
