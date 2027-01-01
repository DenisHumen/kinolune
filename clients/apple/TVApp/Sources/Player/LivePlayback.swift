// SPDX-License-Identifier: MPL-2.0
// SYNC-023: watching is live on every device of the family. The player here
// tells where it is every second (and at once on pause and stop); what
// another device plays moves the bars on these screens while it plays, not
// only after it stops. Nothing is stored here: the saved progress comes over
// the sync and the library is read again.
import Foundation
import PACore

@MainActor
final class LivePlayback: ObservableObject {
    static let shared = LivePlayback()

    /// A heartbeat comes every second: silent this long, the device is gone.
    nonisolated static let silence: TimeInterval = 10

    struct Beat: Equatable, Sendable {
        let itemID: String
        let positionMs: UInt64
        let durationMs: UInt64
        let playing: Bool
    }

    /// Title → where another device is in it.
    @Published private(set) var others: [String: Beat] = [:]
    /// The family's sync.
    var tell: ((Beat) -> Void)?

    private let now: () -> Date
    private let silence: TimeInterval
    private var heard: [String: Date] = [:]
    /// Looks for silent devices when no other heartbeat comes.
    private var expiry: Task<Void, Never>?

    init(now: @escaping () -> Date = Date.init, silence: TimeInterval = LivePlayback.silence) {
        self.now = now
        self.silence = silence
    }

    /// The player here: the newest in its title. A device that still plays it
    /// is heard again within a second.
    func beat(_ itemID: String, positionMs: UInt64, durationMs: UInt64, playing: Bool) {
        if others[itemID] != nil { forget(itemID) }
        tell?(Beat(itemID: itemID, positionMs: positionMs, durationMs: durationMs, playing: playing))
    }

    /// Another device of the active profile.
    func hear(_ playback: FamilyPlayback) {
        forgetSilent()
        heard[playback.itemId] = now()
        others[playback.itemId] = Beat(
            itemID: playback.itemId, positionMs: playback.positionMs,
            durationMs: playback.durationMs ?? 0, playing: playback.playing
        )
        watchForSilence()
    }

    /// BUG-734: a device that vanished says no «stopped»: its place must not
    /// hide the stored progress.
    func forgetSilent() {
        let t = now()
        for (id, at) in heard where t.timeIntervalSince(at) > silence { forget(id) }
    }

    private func forget(_ id: String) {
        heard[id] = nil
        others[id] = nil
    }

    private func watchForSilence() {
        expiry?.cancel()
        expiry = nil
        guard !heard.isEmpty else { return }
        // A little later than the limit, so that one look is enough.
        let wait = silence * 1.05
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.forgetSilent()
            self?.watchForSilence()
        }
    }

    /// The library was read again: the stored progress is the newest, unless
    /// a device still plays.
    func libraryReloaded() {
        for (id, beat) in others where !beat.playing { forget(id) }
        // The timer does not run while the app sleeps.
        forgetSilent()
    }

    /// The part watched to show: live while another device is in the title.
    func progress(of itemID: String, stored: Double?) -> Double? {
        guard let beat = others[itemID], beat.durationMs > 0 else { return stored }
        return min(1, Double(beat.positionMs) / Double(beat.durationMs))
    }
}
