// SPDX-License-Identifier: MPL-2.0
// UI-050: the phones of this profile as a remote. While a title plays they
// see it (its name, the position, playing or paused) and send keys, which do
// here what the Siri Remote does. The frames go over the family's sync,
// sealed with its key (pa-ffi family.rs). «Control from a phone» in
// Settings turns it off.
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

    /// The family's sync; nil: the player closed.
    var tell: ((FamilyPlaying?) -> Void)?

    /// EXT-002: opens a title at a position; false: not now (a PIN or the
    /// profile picker is up).
    var open: (@MainActor (_ itemID: String, _ positionMs: UInt64) -> Bool)?

    private let defaults: UserDefaults
    private let now: () -> Date
    private weak var player: PlayerModel?
    private var posterURL: String?
    private var sent: (state: FamilyPlaying, at: Date)?
    private var timer: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
    }

    var allowed: Bool { defaults.object(forKey: Self.allowedKey) as? Bool ?? true }

    // MARK: Telling

    /// `player` started an item.
    func attach(_ player: PlayerModel, posterURL: String?) {
        self.player = player
        self.posterURL = posterURL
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
        guard self.player === player, player.durationMs > 0 else { return }
        guard let sent else { return send() }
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

    // MARK: Doing

    /// A key of a phone. Only while something plays (the screens of the app
    /// follow the system's focus, which an app cannot move), but for «play
    /// it there», which starts a title.
    func run(_ command: FamilyRemoteCommand) {
        if case let .take(itemId, positionMs) = command {
            guard allowed else { return }
            // The player that opens answers; nobody else can say «no».
            if itemId.map({ open?($0, positionMs) ?? false }) != true { tell?(nil) }
            return
        }
        guard allowed, let player, player.phase == .playing else { return }
        switch command {
        case .play: player.setPlaying(true)
        case .pause: player.setPlaying(false)
        case .left: player.move(.left)
        case .right: player.move(.right)
        // Down opens the panel with the Siri Remote; its list moves with the
        // system's focus, so here it only shows the bar.
        case .up, .down: player.move(.up)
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
        case .take: break // Above: it needs no player.
        }
        // The answer: the phone sees that the key arrived.
        send()
    }
}
