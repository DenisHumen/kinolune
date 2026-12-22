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
    static let silence: TimeInterval = 10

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
    private var heard: [String: Date] = [:]

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    /// The player here.
    func beat(_ itemID: String, positionMs: UInt64, durationMs: UInt64, playing: Bool) {
        tell?(Beat(itemID: itemID, positionMs: positionMs, durationMs: durationMs, playing: playing))
    }

    /// Another device of the active profile.
    func hear(_ playback: FamilyPlayback) {
        let t = now()
        for (id, at) in heard where t.timeIntervalSince(at) > Self.silence {
            heard[id] = nil
            others[id] = nil
        }
        heard[playback.itemId] = t
        others[playback.itemId] = Beat(
            itemID: playback.itemId, positionMs: playback.positionMs,
            durationMs: playback.durationMs ?? 0, playing: playback.playing
        )
    }

    /// The library was read again: the stored progress is the newest, unless
    /// a device still plays.
    func libraryReloaded() {
        for (id, beat) in others where !beat.playing {
            others[id] = nil
            heard[id] = nil
        }
    }

    /// The part watched to show: live while another device is in the title.
    func progress(of itemID: String, stored: Double?) -> Double? {
        guard let beat = others[itemID], beat.durationMs > 0 else { return stored }
        return min(1, Double(beat.positionMs) / Double(beat.durationMs))
    }
}
