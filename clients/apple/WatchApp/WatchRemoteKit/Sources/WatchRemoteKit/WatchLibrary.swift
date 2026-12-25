// SPDX-License-Identifier: MPL-2.0
// EXT-005: the library on the watch without its screens. The iPhone is the
// only source: the watch keeps a copy of the home screen and of the pictures,
// and drops it as soon as the iPhone says so. The words and the limits are in
// docs/design/watch/contract.md.
import Foundation

public enum WatchTrouble: Equatable, Sendable {
    case phoneAway
    /// The iPhone is near and does not answer.
    case openPhone
    /// An iPhone app that knows no library.
    case updatePhone
    /// The privacy lock of the iPhone.
    case locked
}

public enum WatchPhase: Equatable, Sendable { case connecting, ready, trouble(WatchTrouble) }

public enum WatchAnswer<Page: Equatable & Sendable>: Equatable, Sendable {
    case page(Page)
    /// Not there any more: close the page and read its list again.
    case gone
    case trouble(WatchTrouble)
}

/// The five reasons a person can do something about.
public enum WatchRefusal: Equatable, Sendable {
    case noFile, cannotOpen, openThere, disabled, silent

    public init(why: String?) {
        switch why {
        case "not_found", "no_key": self = .noFile
        case "background", "locked", "picker", "profile", "not_ready": self = .openThere
        case "disabled": self = .disabled
        case "offline", "silent": self = .silent
        default: self = .cannotOpen
        }
    }
}

public enum WatchStart: Equatable, Sendable {
    case idle
    case turningOn(WatchDevice)
    case started(WatchDevice)
    case refused(WatchRefusal, WatchDevice)
    case trouble(WatchTrouble)
}

@MainActor
public final class WatchLibrary: ObservableObject {
    /// The iPhone answered this recently: it is awake and answers fast.
    static let awakeFor: TimeInterval = 30
    static let pageTimeout: TimeInterval = 12
    /// From the tap to the last word.
    static let startTimeout: TimeInterval = 60
    /// Out of reach for this long is not a moment any more.
    static let awayFor: TimeInterval = 5
    /// After the film was turned on: until its player is known.
    static let playerWait: TimeInterval = 10
    static let playerAskEvery: TimeInterval = 2
    /// Cells that appear together ask together.
    static let artGather: TimeInterval = 0.05
    /// An answer without this picture: no room or no time. Not for ever.
    static let artTries = 3
    /// An error may have been a bad moment: then pictures are asked for in
    /// their full size again.
    static let artRecovery: TimeInterval = 300

    @Published public private(set) var phase: WatchPhase = .connecting
    @Published public private(set) var home: WatchHome?
    @Published public private(set) var start: WatchStart = .idle
    /// Grows when everything is wiped: open pages go back to Home.
    @Published public private(set) var epoch = 0
    /// Keys whose title has another picture by now: the page that shows one is
    /// read again, once. Home does it by itself.
    @Published public private(set) var staleArt: Set<String> = []

    private let link: PhoneLink
    private let remote: WatchRemote
    private let cache: WatchCache
    /// What the watch face shows (EXT-003); nil without the App Group.
    private let face: WatchNowStore?
    private let now: () -> Date
    /// Tests turn the clock instead.
    var sleep: @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    /// `home` came from the iPhone in this session.
    private var live = false
    private var restored = false
    private var heardAt: Date?
    private var homeTask: Task<Void, Never>?

    // What the iPhone allows.
    private var scope: String?
    private var keep: Bool?
    private var privacy: (rules: WatchPrivacy, at: Date)?
    /// Grows when the rules get stricter or the profile changes: an answer
    /// that was asked for before does not count.
    private var changes = 0

    /// One tap on the button. The next tap is another one, also for the same
    /// film: the answer to this one may be about a player that is closed by
    /// then. A device that is still opening the film does not open it twice.
    private struct Attempt {
        let title: String
        let device: String
        let id = UUID().uuidString
    }

    /// The tap the screen shows.
    private var running: Attempt?

    // Pictures.
    private struct Want {
        let ask: WatchArtAsk
        let shape: WatchShape
        var tries = 0
        var waiting: [UUID: CheckedContinuation<Data?, Never>]
    }

    private let memory: NSCache<NSString, NSData> = {
        let memory = NSCache<NSString, NSData>()
        memory.totalCostLimit = 8_000_000
        return memory
    }()

    private var wants: [Want] = []
    /// No picture until the app is opened anew: a tile with the title.
    private var without: Set<String> = []
    private var fetching = false
    private var budget = WatchRequest.artBytes.upperBound
    /// The last error that made `budget` smaller.
    private var shrunkAt: Date?
    /// One picture at a time after an error.
    private var single = false

    public init(
        link: PhoneLink, remote: WatchRemote, cache: WatchCache, face: WatchNowStore? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.link = link
        self.remote = remote
        self.cache = cache
        self.face = face
        self.now = now
        scope = cache.home?.scope
        remote.onReply = { [weak self] in self?.heard($0) }
    }

    // MARK: From WatchLink

    /// The session is up. `context`: the state the iPhone left meanwhile.
    public func activated(_ context: WatchState?) {
        // Before the first picture of the copy: it may be forbidden by now,
        // however old the state is.
        if let context {
            face?.take(context, confirmed: false, now: now())
            if let rules = context.privacy { apply(rules, at: context.at) }
        }
        if !restored {
            restored = true
            cache.prune(at: now())
            if home == nil, phase == .connecting, let kept = cache.home {
                home = kept
                phase = .ready
            }
        }
        if let context { remote.received(context) }
    }

    /// A state the iPhone sent by itself.
    public func received(_ state: WatchState) {
        face?.take(state, confirmed: false, now: now())
        if let rules = state.privacy, apply(rules, at: state.at) { Task { await refreshHome() } }
        remote.received(state)
    }

    public func reachabilityChanged() async {
        guard link.reachable else {
            await remote.reachabilityChanged()
            if home == nil, phase != .trouble(.locked) { phase = .trouble(.phoneAway) }
            return
        }
        async let player: Void = remote.reachabilityChanged()
        if live { fetch() } else { await refreshHome() }
        await player
    }

    // MARK: What the watch may keep

    private func heard(_ reply: WatchReply) {
        heardAt = now()
        guard let state = reply.state else { return }
        face?.take(state, confirmed: reply.ok, now: now())
        guard let rules = state.privacy else { return }
        if apply(rules, at: state.at) { Task { await refreshHome() } }
    }

    /// True: another profile or no lock any more, Home has to be asked for.
    @discardableResult
    private func apply(_ rules: WatchPrivacy, at: Date) -> Bool {
        if let privacy {
            // Told again: a lock that a reply reported since is newer.
            if at < privacy.at || at == privacy.at && rules == privacy.rules { return false }
        }
        privacy = (rules, at)
        if rules.locked {
            lock()
            return false
        }
        let unlocked = phase == .trouble(.locked)
        var moved = false
        if let new = rules.scope {
            moved = scope != nil && new != scope
            if moved { leaveProfile() }
            scope = new
        }
        if rules.keep {
            if live, let home { cache.save(home) }
        } else {
            if keep != false { changes += 1 }
            cache.wipe()
        }
        keep = rules.keep
        if unlocked {
            changes += 1
            phase = .connecting
        }
        return moved || unlocked
    }

    private func lock() {
        keep = false
        if phase == .trouble(.locked), home == nil {
            cache.wipe()
        } else {
            wipe()
            phase = .trouble(.locked)
        }
        scope = nil
    }

    private func leaveProfile() {
        wipe()
        phase = .connecting
        closeStart()
    }

    private func wipe() {
        cache.wipe()
        memory.removeAllObjects()
        home = nil
        live = false
        without = []
        staleArt = []
        let dropped = wants
        wants = []
        for want in dropped { want.waiting.values.forEach { $0.resume(returning: nil) } }
        changes += 1
        epoch += 1
    }

    // MARK: Pages

    private var pageLimit: TimeInterval {
        if let heardAt, now().timeIntervalSince(heardAt) < Self.awakeFor { return Self.pageTimeout }
        return WatchWire.replyTimeout
    }

    /// Asks a second time when the iPhone was not up or was silent.
    private func page(_ request: WatchRequest) async -> WatchAnswer<WatchPage> {
        let born = epoch
        var again = true
        while true {
            let asked = changes
            let answer = await link.ask(request, limit: pageLimit)
            // The page belongs to what was wiped. Home itself is asked anew.
            guard request == .home || epoch == born else { return .gone }
            switch answer {
            case .unreachable:
                return .trouble(.phoneAway)
            case let .reply(reply):
                heard(reply)
                if reply.version < 2, !reply.ok { return .trouble(.updatePhone) }
                if asked != changes { break }
                if let page = reply.page { return .page(page) }
                switch reply.no {
                case .locked:
                    face?.hide(now: now())
                    lock()
                    return .trouble(.locked)
                case .gone:
                    return .gone
                case .starting, .opening, .refused, nil:
                    break
                }
            case .timedOut, .failed:
                break
            }
            guard again, !Task.isCancelled else { return .trouble(.openPhone) }
            again = false
            if asked == changes { await sleep(1) }
        }
    }

    public func refreshHome() async {
        if homeTask == nil { homeTask = Task { await loadHome() } }
        await homeTask?.value
    }

    private func loadHome() async {
        if home == nil { phase = .connecting }
        switch await page(.home) {
        case let .page(.home(new)):
            // Another profile whose state has not come yet.
            if let scope, scope != new.scope { leaveProfile() }
            scope = new.scope
            keep = new.keep
            if home != new { home = new }
            live = true
            phase = .ready
            if new.keep { cache.save(new) } else { cache.wipe() }
            fetch()
        case let .trouble(trouble):
            // The copy stays on the screen; a lock has wiped it.
            if home == nil { phase = .trouble(trouble) }
        case .page, .gone:
            if home == nil { phase = .trouble(.openPhone) }
        }
        homeTask = nil
    }

    private func items(_ request: WatchRequest) async -> WatchAnswer<WatchItems> {
        switch await page(request) {
        case let .page(.items(page)): .page(page)
        case let .trouble(trouble): .trouble(trouble)
        case .page, .gone: .gone
        }
    }

    public func list(_ of: WatchList, offset: Int) async -> WatchAnswer<WatchItems> {
        await items(.list(of, offset: offset))
    }

    public func title(_ id: String) async -> WatchAnswer<WatchTitle> {
        switch await page(.title(id: id)) {
        case let .page(.title(page)): .page(page)
        case let .trouble(trouble): .trouble(trouble)
        case .page, .gone: .gone
        }
    }

    public func episodes(_ show: String, season: Int, offset: Int) async -> WatchAnswer<WatchItems> {
        await items(.episodes(id: show, season: season, offset: offset))
    }

    public func search(_ text: String) async -> WatchAnswer<WatchItems> {
        guard let query = WatchWire.query(text) else { return .page(WatchItems(items: [], offset: 0, total: 0)) }
        return await items(.search(query))
    }

    public func devices() async -> WatchAnswer<WatchDevices> {
        switch await page(.devices) {
        case let .page(.devices(page)): .page(page)
        case let .trouble(trouble): .trouble(trouble)
        case .page, .gone: .gone
        }
    }

    // MARK: Turning a film on

    /// `card`: from a page the iPhone has just sent (`title`, `episodes`).
    public func play(_ card: WatchCard, on device: WatchDevice) async {
        guard card.kind != .show else { return }
        if let running, running.title == card.id, running.device == device.id { return }
        let mine = Attempt(title: card.id, device: device.id)
        running = mine
        start = .turningOn(device)
        // Its own task: a page that closes does not end it.
        await Task { await turnOn(mine, on: device) }.value
    }

    /// The screen is closed. The film may turn on all the same.
    public func closeStart() {
        running = nil
        start = .idle
    }

    private func turnOn(_ mine: Attempt, on device: WatchDevice) async {
        let tap = now()
        var opening = false
        var awaySince: Date?
        while running?.id == mine.id {
            let left = Self.startTimeout - now().timeIntervalSince(tap)
            guard left > 0 else { return finish(mine, .refused(opening ? .cannotOpen : .silent, device)) }
            let answer = await link.ask(
                .start(id: mine.title, device: mine.device, attempt: mine.id),
                limit: min(WatchWire.replyTimeout, left))
            if answer != .unreachable { awaySince = nil }
            switch answer {
            case let .reply(reply):
                heard(reply)
                if reply.ok { return await showPlayer(reply.state, on: device, for: mine, since: tap) }
                if reply.version < 2 { return finish(mine, .trouble(.updatePhone)) }
                switch reply.no {
                case .refused:
                    return finish(mine, .refused(WatchRefusal(why: reply.why), device))
                case .gone:
                    return finish(mine, .refused(.noFile, device))
                case .locked:
                    // Not a word about the film: it may be opening.
                    face?.hide(now: now())
                    lock()
                    finish(mine, .trouble(.locked))
                    await remote.refresh()
                    return
                case .opening:
                    opening = true
                case .starting, nil:
                    break
                }
            case .unreachable:
                let since = awaySince ?? now()
                awaySince = since
                if now().timeIntervalSince(since) >= Self.awayFor { return finish(mine, .trouble(.phoneAway)) }
            case .timedOut, .failed:
                // The outcome is not known: ask for it with the same `try`.
                break
            }
            await sleep(1)
        }
    }

    private func finish(_ mine: Attempt, _ outcome: WatchStart) {
        guard running?.id == mine.id else { return }
        running = nil
        start = outcome
    }

    /// The film is on. Until its player is known the screen of the start
    /// stays: the remote would show nothing, or another device.
    private func showPlayer(
        _ state: WatchState?, on device: WatchDevice, for mine: Attempt, since tap: Date
    ) async {
        let known = state?.player?.device == device.id
        remote.started(known ? state : nil)
        let from = now()
        var askedAt = from
        while running?.id == mine.id, !known, now().timeIntervalSince(from) < Self.playerWait {
            // One from before the tap may be of the film that was replaced.
            if remote.player?.device == device.id, let at = remote.shownAt, at >= tap { break }
            if now().timeIntervalSince(askedAt) >= Self.playerAskEvery {
                askedAt = now()
                Task { await remote.refresh() }
            }
            await sleep(0.5)
        }
        finish(mine, .started(device))
    }

    // MARK: Pictures

    /// Nil: a tile with the title. Before the first live Home only what is
    /// kept is given, the rest waits: an old card may name another title.
    public func art(_ card: WatchCard, _ shape: WatchShape) async -> Data? {
        guard let key = card.picture(shape) else { return nil }
        if let data = memory.object(forKey: key as NSString) { return data as Data }
        if let data = cache.picture(key, at: now()) {
            remember(data, key)
            return data
        }
        if without.contains(key) || staleArt.contains(key) { return nil }
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                if let i = wants.firstIndex(where: { $0.ask.key == key }) {
                    wants[i].waiting[waiter] = done
                } else {
                    wants.append(
                        Want(ask: WatchArtAsk(id: card.id, key: key), shape: shape, waiting: [waiter: done]))
                }
                fetch()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.leave(key, waiter) }
        }
    }

    private func remember(_ data: Data, _ key: String) {
        memory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }

    /// The cell went off the screen.
    private func leave(_ key: String, _ waiter: UUID) {
        guard let i = wants.firstIndex(where: { $0.ask.key == key }),
              let done = wants[i].waiting.removeValue(forKey: waiter)
        else { return }
        if wants[i].waiting.isEmpty { wants.remove(at: i) }
        done.resume(returning: nil)
    }

    private func give(_ key: String, _ data: Data?) {
        guard let i = wants.firstIndex(where: { $0.ask.key == key }) else { return }
        wants.remove(at: i).waiting.values.forEach { $0.resume(returning: data) }
    }

    /// One request at a time: a key of the remote waits for no more than one.
    private func fetch() {
        guard live, !fetching, !wants.isEmpty else { return }
        fetching = true
        Task {
            await sleep(Self.artGather)
            var more = true
            while live, more { more = await fetchSome() }
            fetching = false
        }
    }

    /// False: nothing to ask for now.
    private func fetchSome() async -> Bool {
        guard let shape = wants.first?.shape else { return false }
        if let shrunkAt, now().timeIntervalSince(shrunkAt) >= Self.artRecovery { fullBudget() }
        let asks = wants.filter { $0.shape == shape }.prefix(single ? 1 : WatchRequest.artItems).map(\.ask)
        let born = epoch
        let answer = await link.ask(.art(asks, shape: shape, max: budget), limit: pageLimit)
        guard epoch == born else { return true }
        switch answer {
        case .unreachable:
            // They wait until the iPhone is near (`reachabilityChanged`).
            return false
        case .timedOut, .failed:
            guard link.reachable else { return false }
            // The iPhone never learns that its answer was too large.
            single = true
            budget /= 2
            shrunkAt = now()
            if budget < WatchRequest.artBytes.lowerBound {
                fullBudget()
                without.insert(asks[0].key)
                give(asks[0].key, nil)
            }
        case let .reply(reply):
            heard(reply)
            if case let .art(page)? = reply.page {
                take(page, for: asks)
            } else if reply.no == .locked {
                face?.hide(now: now())
                lock()
            } else if reply.no == .gone || reply.version < 2 {
                for ask in asks { give(ask.key, nil) }
            } else {
                missed(asks)
                await sleep(1)
            }
        }
        return true
    }

    private func fullBudget() {
        budget = WatchRequest.artBytes.upperBound
        shrunkAt = nil
    }

    private func take(_ page: WatchArtPage, for asks: [WatchArtAsk]) {
        var left: [WatchArtAsk] = [], homeIsOld = false
        for ask in asks {
            if let data = page.art[ask.key] {
                remember(data, ask.key)
                if keep == true { cache.store(data, key: ask.key, at: now()) }
                give(ask.key, data)
            } else if page.none.contains(ask.key) {
                without.insert(ask.key)
                give(ask.key, nil)
            } else if page.stale.contains(ask.key) {
                staleArt.insert(ask.key)
                give(ask.key, nil)
                if home?.continuing.contains(where: { $0.art == ask.key || $0.wide == ask.key }) == true {
                    homeIsOld = true
                }
            } else {
                left.append(ask)
            }
        }
        if keep == true { cache.flush() }
        single = false
        // Some fitted, the rest goes next. None did: not again and again.
        if left.count == asks.count { missed(left) }
        if homeIsOld { Task { await refreshHome() } }
    }

    private func missed(_ asks: [WatchArtAsk]) {
        single = true
        for ask in asks {
            guard let i = wants.firstIndex(where: { $0.ask.key == ask.key }) else { continue }
            wants[i].tries += 1
            guard wants[i].tries >= Self.artTries else { continue }
            without.insert(ask.key)
            give(ask.key, nil)
        }
    }
}
