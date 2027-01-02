// SPDX-License-Identifier: MPL-2.0
// UI-050: the phones of this profile as a remote. While a title plays they
// see it (its name, the position, playing or paused) and send keys, which do
// here what the Siri Remote does. The frames go over the family's sync,
// sealed with its key (pa-ffi family.rs). «Control from a phone» in
// Settings turns it off.
// EXT-005: another device also asks to open a title here and hears how it
// went: `opening`, then `playing` or `no` with a reason
// (docs/design/watch/contract.md §7). One request at a time: the newest wins.
import AlphaPlayerKit
import Foundation
import PACore

@MainActor
final class RemoteLink {
    static let shared = RemoteLink()

    nonisolated static let allowedKey = "remoteAllowed"
    /// `pa_sync::remote::RESEND_MS`: a phone forgets a silent device.
    static let resend: Duration = .seconds(5)
    static let volumeStep = 5.0
    /// Who asked for a title hears the outcome within this time.
    nonisolated static let openLimit: Duration = .seconds(45)

    /// The family's sync; nil: the player closed.
    var tell: ((FamilyPlaying?) -> Void)?

    /// EXT-002: opens a title at a position; false: not now (a PIN or the
    /// profile picker is up).
    var open: (@MainActor (_ itemID: String, _ positionMs: UInt64) -> Bool)?

    /// EXT-005: the answer to the device that asked for a title. Goes the
    /// way of [tell], after it.
    var answer: ((FamilyAsk, FamilyOpenAnswer) -> Void)?
    /// Why no title may open now: `not_ready`, `picker`, `background` or
    /// `locked`; nil: it may.
    var gate: (@MainActor () -> String?)?
    /// Opens a title from its saved place. The outcome comes back through
    /// [loaded] and [failed].
    var openTitle: (@MainActor (_ itemID: String, _ ask: FamilyAsk) -> Void)?

    /// A title that opens and everybody who waits for it.
    private struct Opening {
        let itemID: String
        var asks: [(ask: FamilyAsk, limit: Task<Void, Never>)] = []
    }

    private var opening: Opening?
    /// Grows when what was asked for before is no longer wanted: whoever
    /// still prepares it stops.
    private(set) var turn = 0
    /// A «play it there» was accepted and its player is not here yet.
    private var taking = false
    /// The player that started last, before it has anything to tell.
    private weak var starter: PlayerModel?
    private let openLimit: Duration

    private let defaults: UserDefaults
    private let now: () -> Date
    private weak var player: PlayerModel?
    private var posterURL: String?
    private var sent: (state: FamilyPlaying, at: Date)?
    private var timer: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard, openLimit: Duration = RemoteLink.openLimit,
        now: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.openLimit = openLimit
        self.now = now
    }

    var allowed: Bool { defaults.object(forKey: Self.allowedKey) as? Bool ?? true }

    // MARK: Telling

    /// `player` prepares an item: the source may take its time.
    func preparing(_ player: PlayerModel) { starter = player }

    /// `player` started an item.
    func attach(_ player: PlayerModel, posterURL: String?) {
        self.player = player
        self.posterURL = posterURL
        taking = false
        sent = nil
        changed(player)
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.resend)
                guard !Task.isCancelled, let self else { return }
                self.send()
            }
        }
    }

    func detach(_ player: PlayerModel) {
        if starter === player {
            starter = nil
            // Closed before the file opened: by the user, or by a PIN pad.
            failed(itemID: player.itemID, why: gate?() ?? "failed")
        }
        guard self.player === player else { return }
        self.player = nil
        timer?.cancel()
        timer = nil
        end()
    }

    private func end() {
        guard sent != nil else { return }
        sent = nil
        tell?(nil)
    }

    /// The engine reported: told at once when it is not what the phone
    /// expects by itself (it runs the position on).
    func changed(_ player: PlayerModel) {
        guard self.player === player else { return }
        guard let sent else {
            // Without a duration only once the file has opened ([loaded]).
            if player.durationMs > 0 { send() }
            return
        }
        let was = sent.state
        let moved = was.playing ? now().timeIntervalSince(sent.at) * 1000 * was.rate : 0
        let jump = abs(Double(player.positionMs) - Double(was.positionMs) - moved)
        if was.playing != player.playing || was.rate != player.rate || was.durationMs != player.durationMs
            || abs(was.volume - player.volume) >= 1 || was.next != player.hasNext || jump > 1500
        {
            send()
        }
    }

    private func send() {
        guard let player else { return }
        guard allowed else { return end() }
        guard player.phase == .playing else { return }
        let state = FamilyPlaying(
            title: player.heading, subtitle: player.subheading, posterUrl: posterURL,
            positionMs: player.positionMs, durationMs: player.durationMs,
            playing: player.playing, rate: player.rate, volume: min(player.volume, 100),
            next: player.hasNext
        )
        sent = (state, now())
        tell?(state)
    }

    // MARK: Opening a title for another device

    /// The file of `itemID` opened. A file may not know its duration.
    func loaded(itemID: String) {
        let asked = opening?.itemID == itemID
        // The state first: who asked shows the player on «playing».
        if asked || sent == nil { send() }
        if asked { finish(.playing) }
    }

    /// `itemID` does not play here; only the first word about it counts.
    func failed(itemID: String, why: String) {
        if opening?.itemID == itemID { finish(.no(why: why)) }
    }

    /// Something newer than what was asked for before: a link, a title for
    /// another device.
    func newer() {
        finish(.no(why: "failed"))
        turn += 1
        if taking { takeFailed() }
    }

    /// App Lock, a PIN or the picker covers the app.
    func covered() {
        finish(.no(why: gate?() ?? "locked"))
    }

    /// The accepted «play it there» opens nothing.
    func takeFailed() {
        taking = false
        // What plays here, if anything, is told again at its next change.
        sent = nil
        tell?(nil)
    }

    private func finish(_ outcome: FamilyOpenAnswer) {
        guard let done = opening else { return }
        opening = nil
        turn += 1
        for (ask, limit) in done.asks {
            limit.cancel()
            answer?(ask, outcome)
        }
    }

    private func openFor(_ ask: FamilyAsk, profileOk: Bool, itemID: String?) {
        // The order of sync-protocol §7.7: a device that is locked does not
        // say what it has.
        guard allowed else { return refuse(ask, "disabled") }
        guard let openTitle else { return refuse(ask, "not_ready") }
        if let why = gate?() { return refuse(ask, why) }
        guard profileOk else { return refuse(ask, "profile") }
        guard let itemID else { return refuse(ask, "not_found") }
        answer?(ask, .opening)
        if opening?.itemID == itemID { return wait(ask) }
        newer()
        if let player, player.itemID == itemID, player.isOpen {
            player.setPlaying(true)
            send()
            answer?(ask, .playing)
            return
        }
        opening = Opening(itemID: itemID)
        wait(ask)
        // The user opens it here already: its outcome is the answer.
        if let starter, starter.itemID == itemID, starter.isOpening { return }
        starter = nil
        openTitle(itemID, ask)
    }

    private func refuse(_ ask: FamilyAsk, _ why: String) { answer?(ask, .no(why: why)) }

    private func wait(_ ask: FamilyAsk) {
        let limit = Task { [weak self, openLimit] in
            try? await Task.sleep(for: openLimit)
            guard !Task.isCancelled else { return }
            self?.late(ask)
        }
        opening?.asks.append((ask: ask, limit: limit))
    }

    private func late(_ ask: FamilyAsk) {
        guard let at = opening?.asks.firstIndex(where: { $0.ask.device == ask.device && $0.ask.id == ask.id })
        else { return }
        // The last one: nobody waits for the title any more.
        if opening?.asks.count == 1 { return finish(.no(why: "failed")) }
        opening?.asks.remove(at: at)
        refuse(ask, "failed")
    }

    // MARK: Doing

    /// A key of a phone. Only while something plays (the screens of the app
    /// follow the system's focus, which an app cannot move), but for «play
    /// it there» and «open this», which start a title.
    func run(_ command: FamilyRemoteCommand) {
        if case let .take(itemId, positionMs) = command {
            guard allowed else { return }
            guard let itemId, gate?() == nil else {
                tell?(nil)
                return
            }
            // The newest wins. An earlier take hears nothing: its «no» would
            // be read by this one too.
            taking = false
            newer()
            // The player that opens answers; nobody else can say «no».
            if open?(itemId, positionMs) == true { taking = true } else { tell?(nil) }
            return
        }
        if case let .open(ask, profileOk, itemId) = command {
            return openFor(ask, profileOk: profileOk, itemID: itemId)
        }
        guard allowed, let player, player.phase == .playing else { return }
        switch command {
        case .play: player.setPlaying(true)
        case .pause: player.setPlaying(false)
        case .left: player.move(.left)
        case .right: player.move(.right)
        // Down opens the panel with the Siri Remote; its list moves with the
        // system's focus, so here it only shows the bar.
        case .up: player.move(.up)
        case .down: player.move(player.bar == nil ? .up : .down)
        case .ok: player.select()
        case .back: if !player.menu() { player.onClose?() }
        case .home: player.onClose?()
        case .volumeUp: player.setVolume(player.volume + Self.volumeStep)
        case .volumeDown: player.setVolume(player.volume - Self.volumeStep)
        case let .seek(positionMs): player.jump(to: positionMs)
        case let .skip(byMs):
            let to = Int64(clamping: player.positionMs) + byMs
            player.jump(to: to > 0 ? UInt64(to) : 0)
        case .next: player.playNext()
        case .take, .open: break // Above: they need no player.
        }
        // The answer: the phone sees that the key arrived.
        send()
    }
}
